-- QuestieDBTree :: Layout
--
-- Turns the quest graph into world coordinates.
--
--   1. filter the graph down to what the player wants to see
--   2. split it into connected chains (weakly connected components)
--   3. lay each chain out left-to-right: prerequisite depth is X, siblings are Y
--   4. pack chains into a block per zone, then pack the zone blocks into a world
--   5. build a coarse spatial grid so the renderer can cull to the viewport
--
-- Everything here runs inside a coroutine and yields progress.

local ADDON_NAME, QDT = ...

local Layout = {}
QDT.Layout = Layout

local M = QDT.M
local CELL = 512 -- spatial grid cell size, world units

Layout.ready = false
Layout.building = false
Layout.signature = nil

Layout.px = {}          -- [questId] = world x of the node's left edge
Layout.py = {}          -- [questId] = world y of the node's top edge
Layout.visible = {}     -- [questId] = true if the node survived filtering
Layout.ids = {}         -- array of visible quest ids
Layout.segs = {}        -- connector segments, see buildRoutes
Layout.zoneBlocks = {}  -- { name, x, y, w, h, count, level }
Layout.zoneOrder = {}   -- same blocks, biggest first: caption priority
Layout.sections = {}    -- { name, x, y, w, h, contentY, zones }
Layout.grid = {}        -- [cellKey] = array of quest ids
Layout.segGrid = {}     -- [cellKey] = array of segment indices
Layout.width, Layout.height = 0, 0

--------------------------------------------------------------------------------
-- Filtering
--------------------------------------------------------------------------------

local function passesFilter(node, anyZone)
    local db = QDT.db
    local p = QDT.player

    if db.filterRace and not QDT:RaceEligible(node) then return false end
    if db.filterClass and not QDT:ClassEligible(node) then return false end
    if db.hideCompleted and p.completed[node.id] then return false end
    if db.hideDaily and node.daily then return false end
    if (not db.showBreadcrumbs) and node.isBreadcrumb then return false end
    if not anyZone and db.zoneFilter ~= 0 and node.zone ~= db.zoneFilter then return false end

    local lvl = node.level > 0 and node.level or node.reqLevel
    if lvl > 0 and (lvl < db.minLevel or lvl > db.maxLevel) then return false end

    return true
end

--- Would this quest be on the canvas? `anyZone` ignores the zone filter.
function Layout:Passes(node, anyZone)
    return passesFilter(node, anyZone)
end

function Layout:Signature()
    local db = QDT.db
    return table.concat({
        db.filterRace and 1 or 0,
        db.filterClass and 1 or 0,
        db.hideCompleted and 1 or 0,
        db.hideDaily and 1 or 0,
        db.showBreadcrumbs and 1 or 0,
        db.showExclusive and 1 or 0,
        db.minLevel, db.maxLevel, db.zoneFilter,
    }, ":")
end

function Layout:Invalidate()
    self.ready = false
    self.signature = nil
end

--------------------------------------------------------------------------------
-- Per-chain layout
--------------------------------------------------------------------------------

-- Assign each node a layer: one deeper than the deepest prerequisite.
-- Iterative relaxation so cycles (which the quest data does contain in places)
-- terminate instead of recursing forever.
local function assignLayers(ids, inSet, nodes)
    local layerOf = {}
    for i = 1, #ids do layerOf[ids[i]] = 1 end

    local maxIter = math.min(64, #ids)
    for _ = 1, maxIter do
        local changed = false
        for i = 1, #ids do
            local id = ids[i]
            local base = layerOf[id] + 1
            for childId in pairs(nodes[id].out) do
                if inSet[childId] and layerOf[childId] < base then
                    layerOf[childId] = base
                    changed = true
                end
            end
        end
        if not changed then break end
    end
    return layerOf
end

-- Depth-first ordering from the roots gives a tidy starting arrangement that
-- crossing-reduction only has to nudge rather than discover.
local function seedOrder(ids, inSet, nodes, layerOf, layers)
    local sorted = {}
    for i = 1, #ids do sorted[i] = ids[i] end
    table.sort(sorted)

    local seen = {}
    local function visit(rootId)
        local stack = { rootId }
        while #stack > 0 do
            local id = table.remove(stack)
            if not seen[id] then
                seen[id] = true
                local L = layerOf[id]
                layers[L] = layers[L] or {}
                local bucket = layers[L]
                bucket[#bucket + 1] = id

                local kids = {}
                for childId in pairs(nodes[id].out) do
                    if inSet[childId] and not seen[childId] then kids[#kids + 1] = childId end
                end
                table.sort(kids, function(a, b) return a > b end) -- reversed: stack pops
                for k = 1, #kids do stack[#stack + 1] = kids[k] end
            end
        end
    end

    for i = 1, #sorted do
        local id = sorted[i]
        if not seen[id] and nodes[id].inDegView == 0 then visit(id) end
    end
    for i = 1, #sorted do -- anything left is inside a cycle
        if not seen[sorted[i]] then visit(sorted[i]) end
    end
end

local function barycenter(neighbours, inSet, slot)
    local sum, n = 0, 0
    for id in pairs(neighbours) do
        local s = inSet[id] and slot[id]
        if s then sum = sum + s n = n + 1 end
    end
    if n == 0 then return nil end
    return sum / n
end

-- Sweep back and forth reordering each layer by the average position of its
-- neighbours in the adjacent layer. Four passes is plenty for quest chains.
local function reduceCrossings(layers, maxLayer, inSet, nodes)
    local slot = {}
    local function reslot()
        for L = 1, maxLayer do
            local bucket = layers[L]
            if bucket then
                for i = 1, #bucket do slot[bucket[i]] = i end
            end
        end
    end
    reslot()

    local key = {}
    local function sortLayer(bucket, pick)
        for i = 1, #bucket do
            local id = bucket[i]
            key[id] = pick(id) or slot[id]
        end
        table.sort(bucket, function(a, b)
            if key[a] == key[b] then return a < b end
            return key[a] < key[b]
        end)
    end

    for _ = 1, 2 do
        for L = 2, maxLayer do
            local bucket = layers[L]
            if bucket and #bucket > 1 then
                sortLayer(bucket, function(id) return barycenter(nodes[id].inn, inSet, slot) end)
            end
        end
        reslot()
        for L = maxLayer - 1, 1, -1 do
            local bucket = layers[L]
            if bucket and #bucket > 1 then
                sortLayer(bucket, function(id) return barycenter(nodes[id].out, inSet, slot) end)
            end
        end
        reslot()
    end
end

-- Give every node a Y. Pull each node toward the average of its neighbours,
-- then push apart anything that ends up overlapping inside a layer.
local function assignRows(layers, maxLayer, inSet, nodes, y)
    for L = 1, maxLayer do
        local bucket = layers[L]
        if bucket then
            for i = 1, #bucket do y[bucket[i]] = (i - 1) * M.ROW_DY end
        end
    end

    local function pack(bucket, want)
        local cursor = -math.huge
        for i = 1, #bucket do
            local id = bucket[i]
            local target = want(id) or y[id]
            if target < cursor + M.ROW_DY then target = cursor + M.ROW_DY end
            y[id] = target
            cursor = target
        end
    end

    for _ = 1, 3 do
        for L = 2, maxLayer do
            local bucket = layers[L]
            if bucket then
                pack(bucket, function(id) return barycenter(nodes[id].inn, inSet, y) end)
            end
        end
        for L = maxLayer - 1, 1, -1 do
            local bucket = layers[L]
            if bucket then
                pack(bucket, function(id) return barycenter(nodes[id].out, inSet, y) end)
            end
        end
    end
end

--- Lay out one connected chain. Returns width, height and fills lx/ly.
local function layoutChain(ids, inSet, nodes, lx, ly)
    local layerOf = assignLayers(ids, inSet, nodes)

    local layers, maxLayer = {}, 0
    for i = 1, #ids do
        local L = layerOf[ids[i]]
        if L > maxLayer then maxLayer = L end
    end
    seedOrder(ids, inSet, nodes, layerOf, layers)
    reduceCrossings(layers, maxLayer, inSet, nodes)

    local y = {}
    assignRows(layers, maxLayer, inSet, nodes, y)

    local minY, maxY = math.huge, -math.huge
    for i = 1, #ids do
        local v = y[ids[i]]
        if v < minY then minY = v end
        if v > maxY then maxY = v end
    end
    if minY == math.huge then minY, maxY = 0, 0 end

    for i = 1, #ids do
        local id = ids[i]
        lx[id] = (layerOf[id] - 1) * M.LAYER_DX
        ly[id] = y[id] - minY
    end

    return (maxLayer - 1) * M.LAYER_DX + M.NODE_W, (maxY - minY) + M.NODE_H
end

--------------------------------------------------------------------------------
-- Connector routing
--------------------------------------------------------------------------------

local SEG_THICKNESS = 2

-- Connectors are drawn as plain rectangles, so a segment is only a *line* when
-- one of its dimensions is the thickness. Taking two arbitrary points and
-- filling their bounding box silently turns a diagonal into a solid block, so
-- the two axes get their own constructors and no caller can express a diagonal.

local function addHSeg(segs, x1, x2, y, kind, pid, cid)
    if x2 < x1 then x1, x2 = x2, x1 end
    local w = x2 - x1
    if w < SEG_THICKNESS then w = SEG_THICKNESS end
    segs[#segs + 1] = { x = x1, y = y, w = w, h = SEG_THICKNESS, k = kind, p = pid, c = cid }
end

local function addVSeg(segs, x, y1, y2, kind, pid, cid)
    if y2 < y1 then y1, y2 = y2, y1 end
    local h = y2 - y1
    if h < SEG_THICKNESS then h = SEG_THICKNESS end
    segs[#segs + 1] = { x = x, y = y1, w = SEG_THICKNESS, h = h, k = kind, p = pid, c = cid }
end

-- Three-segment elbow, the shape Minecraft's advancement screen uses: out of the
-- parent's right edge, across on a shared vertical trunk, into the child's left
-- edge. Routes to the same column overlap exactly, which reads as one bus.
local function routeEdge(segs, px, py, cx, cy, kind, pid, cid)
    local pRight = px + M.NODE_W
    local pMid   = py + M.NODE_H * 0.5
    local cMid   = cy + M.NODE_H * 0.5

    local trunk = (pRight + cx) * 0.5
    if trunk < pRight + 14 then trunk = pRight + 14 end -- back edge: bulge out right
    if trunk > cx - 14 and cx - 14 > pRight then trunk = cx - 14 end

    addHSeg(segs, pRight, trunk, pMid, kind, pid, cid)
    if math.abs(pMid - cMid) > 1 then
        addVSeg(segs, trunk, pMid, cMid, kind, pid, cid)
    end
    addHSeg(segs, trunk, cx, cMid, kind, pid, cid)
end

--- Link two quests that lock each other out. They are alternatives rather than
--- one leading to the other, so this drops out of the upper one, crosses, and
--- comes up into the lower one instead of running left to right.
local function routeExclusive(segs, ax, ay, bx, by, kind, aId, bId)
    -- Side by side on the same row: a straight hop between the facing edges.
    if math.abs(ay - by) < M.NODE_H then
        local left, right = ax, bx
        if bx < ax then left, right = bx, ax end
        if right > left + M.NODE_W then
            addHSeg(segs, left + M.NODE_W, right, ay + M.NODE_H * 0.5, kind, aId, bId)
        end
        return
    end

    local topX, topY = ax + M.NODE_W * 0.5, ay + M.NODE_H
    local botX, botY = bx + M.NODE_W * 0.5, by
    if by < ay then
        topX, topY = bx + M.NODE_W * 0.5, by + M.NODE_H
        botX, botY = ax + M.NODE_W * 0.5, ay
    end

    local midY = (topY + botY) * 0.5
    addVSeg(segs, topX, topY, midY, kind, aId, bId)
    if math.abs(topX - botX) > 1 then
        addHSeg(segs, topX, botX, midY, kind, aId, bId)
    end
    addVSeg(segs, botX, midY, botY, kind, aId, bId)
end

--------------------------------------------------------------------------------
-- Packing
--------------------------------------------------------------------------------

--- Shelf-pack a list of { w, h } boxes into `targetW`. Writes bx/by onto each
--- box and returns the used width and height.
local function shelfPack(boxes, targetW, gap)
    local x, y, shelfH, usedW = 0, 0, 0, 0
    for i = 1, #boxes do
        local b = boxes[i]
        if x > 0 and x + b.w > targetW then
            x = 0
            y = y + shelfH + gap
            shelfH = 0
        end
        b.bx, b.by = x, y
        x = x + b.w + gap
        if x - gap > usedW then usedW = x - gap end
        if b.h > shelfH then shelfH = b.h end
    end
    return usedW, y + shelfH
end

--------------------------------------------------------------------------------
-- Spatial grid
--------------------------------------------------------------------------------

local function cellKey(cx, cy) return cx * 100000 + cy end

local function gridInsert(grid, x, y, w, h, value)
    local x0, x1 = math.floor(x / CELL), math.floor((x + w) / CELL)
    local y0, y1 = math.floor(y / CELL), math.floor((y + h) / CELL)
    for cy = y0, y1 do
        for cx = x0, x1 do
            local k = cellKey(cx, cy)
            local bucket = grid[k]
            if not bucket then bucket = {} grid[k] = bucket end
            bucket[#bucket + 1] = value
        end
    end
end

--- Collect everything whose cell overlaps the given world rect.
function Layout:Query(grid, x, y, w, h, out)
    wipe(out)
    local seen = {}
    local x0, x1 = math.floor(x / CELL), math.floor((x + w) / CELL)
    local y0, y1 = math.floor(y / CELL), math.floor((y + h) / CELL)
    for cy = y0, y1 do
        for cx = x0, x1 do
            local bucket = grid[cellKey(cx, cy)]
            if bucket then
                for i = 1, #bucket do
                    local v = bucket[i]
                    if not seen[v] then
                        seen[v] = true
                        out[#out + 1] = v
                    end
                end
            end
        end
    end
    return out
end

--------------------------------------------------------------------------------
-- Build
--------------------------------------------------------------------------------

local function buildLayout()
    local nodes, allIds = QDT.Data.nodes, QDT.Data.ids
    local px, py, visible, ids = Layout.px, Layout.py, Layout.visible, Layout.ids
    local segs, zoneBlocks = Layout.segs, Layout.zoneBlocks
    local grid, segGrid = Layout.grid, Layout.segGrid

    wipe(px) wipe(py) wipe(visible) wipe(ids)
    wipe(segs) wipe(zoneBlocks) wipe(grid) wipe(segGrid)
    wipe(Layout.zoneOrder) wipe(Layout.sections)

    -- 1. filter -----------------------------------------------------------
    local count = 0
    for i = 1, #allIds do
        local node = nodes[allIds[i]]
        if passesFilter(node) then
            visible[node.id] = true
            count = count + 1
            ids[count] = node.id
        end
        if i % 1500 == 0 then
            coroutine.yield(0.05 * (i / #allIds), "Filtering quests")
        end
    end
    coroutine.yield(0.06, ("Laying out %d quests"):format(count))

    if count == 0 then
        Layout.width, Layout.height = 100, 100
        Layout.count = 0
        Layout.ready = true
        Layout.building = false
        coroutine.yield(1.0, "Done")
        return
    end

    -- In-degree restricted to the filtered view, used for root detection.
    for i = 1, count do
        local node = nodes[ids[i]]
        local d = 0
        for other in pairs(node.inn) do
            if visible[other] then d = d + 1 end
        end
        node.inDegView = d
    end

    -- 2. connected chains -------------------------------------------------
    local comp = {}      -- [id] = chain index
    local chains = {}    -- [index] = array of ids
    local singles = {}   -- quests with no links at all
    for i = 1, count do
        local id = ids[i]
        if not comp[id] then
            local node = nodes[id]
            local linked = false
            for other in pairs(node.inn) do if visible[other] then linked = true break end end
            if not linked then
                for other in pairs(node.out) do if visible[other] then linked = true break end end
            end

            if not linked then
                comp[id] = 0
                singles[#singles + 1] = id
            else
                local index = #chains + 1
                local members = { id }
                comp[id] = index
                local head = 1
                while head <= #members do
                    local cur = nodes[members[head]]
                    head = head + 1
                    for other in pairs(cur.inn) do
                        if visible[other] and not comp[other] then
                            comp[other] = index
                            members[#members + 1] = other
                        end
                    end
                    for other in pairs(cur.out) do
                        if visible[other] and not comp[other] then
                            comp[other] = index
                            members[#members + 1] = other
                        end
                    end
                end
                chains[index] = members
            end
        end
        if i % 800 == 0 then
            coroutine.yield(0.06 + 0.10 * (i / count), "Finding quest chains")
        end
    end

    -- 3. lay out each chain ----------------------------------------------
    local lx, ly = {}, {}
    local boxes = {} -- one per chain
    for c = 1, #chains do
        local members = chains[c]
        local w, h = layoutChain(members, visible, nodes, lx, ly)

        -- Which zone does this chain belong to, and how early is it?
        local tally, best, bestN = {}, nil, 0
        local minLevel = 999
        for i = 1, #members do
            local node = nodes[members[i]]
            local z = node.zone
            tally[z] = (tally[z] or 0) + 1
            if tally[z] > bestN then best, bestN = z, tally[z] end
            local lvl = node.level > 0 and node.level or node.reqLevel
            if lvl > 0 and lvl < minLevel then minLevel = lvl end
        end

        boxes[c] = { w = w, h = h, zone = best or 0, level = minLevel, members = members }
        if c % 60 == 0 then
            coroutine.yield(0.16 + 0.44 * (c / #chains), ("Laying out chains (%d / %d)"):format(c, #chains))
        end
    end
    coroutine.yield(0.62, "Grouping by zone")

    -- 4. group into zone blocks -------------------------------------------
    local byZone = {}
    local function zoneBucket(z)
        local b = byZone[z]
        if not b then
            local name = QDT.Data:ZoneName(z)
            b = {
                zone = z, chains = {}, singles = {}, level = 999,
                name = name,
                sortName = name:lower(), -- so case never breaks the ordering
            }
            byZone[z] = b
        end
        return b
    end

    for c = 1, #boxes do
        local b = boxes[c]
        local bucket = zoneBucket(b.zone)
        bucket.chains[#bucket.chains + 1] = b
        if b.level < bucket.level then bucket.level = b.level end
    end
    for i = 1, #singles do
        local node = nodes[singles[i]]
        local bucket = zoneBucket(node.zone)
        bucket.singles[#bucket.singles + 1] = singles[i]
        local lvl = node.level > 0 and node.level or node.reqLevel
        if lvl > 0 and lvl < bucket.level then bucket.level = lvl end
    end

    -- Alphabetical by zone name. Shelf packing below places blocks in this
    -- order, left to right and wrapping downwards, so A ends up top-left and Z
    -- bottom-right.
    local zoneList = {}
    for _, bucket in pairs(byZone) do zoneList[#zoneList + 1] = bucket end
    table.sort(zoneList, function(a, b)
        if a.sortName ~= b.sortName then return a.sortName < b.sortName end
        return a.zone < b.zone
    end)

    -- Lay out one zone's interior at a given content width: chains shelf-packed
    -- across the top, then the standalone quests filling the same width.
    local function measureZone(bucket, innerW)
        local usedW, chainsH = shelfPack(bucket.chains, innerW, M.CLUSTER_GAP)

        local nSingles = #bucket.singles
        local cols, singlesH = 0, 0
        if nSingles > 0 then
            cols = math.max(1, math.floor(innerW / M.LAYER_DX))
            if cols > nSingles then cols = nSingles end
            singlesH = math.ceil(nSingles / cols) * M.ROW_DY
            local gridW = cols * M.LAYER_DX - (M.LAYER_DX - M.NODE_W)
            if gridW > usedW then usedW = gridW end
        end

        local gap = (chainsH > 0 and nSingles > 0) and M.CLUSTER_GAP * 1.5 or 0
        bucket.cols = cols
        bucket.chainsH = chainsH
        bucket.singlesTop = chainsH + gap
        bucket.w = usedW + M.ZONE_PAD * 2
        bucket.h = chainsH + gap + singlesH + M.ZONE_PAD * 2 + M.ZONE_HEADER
        return bucket.w, bucket.h
    end

    local ZONE_ASPECT = 1.9

    local zoneBoxes = {}
    for zi = 1, #zoneList do
        local bucket = zoneList[zi]

        table.sort(bucket.chains, function(a, b)
            if a.h ~= b.h then return a.h > b.h end
            return a.members[1] < b.members[1]
        end)
        table.sort(bucket.singles, function(a, b)
            local na, nb = nodes[a], nodes[b]
            local la = na.level > 0 and na.level or na.reqLevel
            local lb = nb.level > 0 and nb.level or nb.reqLevel
            if la ~= lb then return la < lb end
            return na.name < nb.name
        end)

        local widest = 0
        for i = 1, #bucket.chains do
            if bucket.chains[i].w > widest then widest = bucket.chains[i].w end
        end

        -- Pick the content width that makes this zone roughly wide-screen. A
        -- fixed minimum width instead leaves a busy zone as a tall narrow
        -- column, which is unreadable on its own once a filter makes it the
        -- whole canvas.
        local minW = math.max(900, widest)
        local bestInner, bestScore = minW, nil
        for k = 0, 7 do
            local tryW = minW * (1 + k * 0.45)
            local w, h = measureZone(bucket, tryW)
            local aspect = h > 0 and (w / h) or ZONE_ASPECT
            local score = math.abs(math.log(aspect / ZONE_ASPECT))
            if not bestScore or score < bestScore then
                bestScore, bestInner = score, tryW
            end
        end
        measureZone(bucket, bestInner)
        zoneBoxes[zi] = bucket

        if zi % 8 == 0 then
            coroutine.yield(0.62 + 0.16 * (zi / #zoneList), "Grouping by zone")
        end
    end

    -- 5. pack zone blocks into the world ----------------------------------
    local totalArea, widestZone = 0, 0
    for i = 1, #zoneBoxes do
        totalArea = totalArea + zoneBoxes[i].w * zoneBoxes[i].h
        if zoneBoxes[i].w > widestZone then widestZone = zoneBoxes[i].w end
    end

    -- Places and professions are different kinds of thing, so they get their own
    -- headed sections stacked down the canvas rather than sorting in together.
    local sectionDefs = {
        { name = "Questing", blocks = {} },
        { name = "Skilling", blocks = {} },
    }
    for zi = 1, #zoneList do
        local bucket = zoneList[zi]
        local sec = QDT.Data:IsSkillSort(bucket.zone) and sectionDefs[2] or sectionDefs[1]
        sec.blocks[#sec.blocks + 1] = bucket -- zoneList is already alphabetical
    end

    -- Shelf-pack each section at the given width and stack the sections.
    local function packSections(width)
        -- First pass: pack horizontally to learn the canvas width the blocks
        -- actually need. `width` is only a target and can be far wider.
        local maxW = 0
        for s = 1, #sectionDefs do
            local sec = sectionDefs[s]
            if #sec.blocks > 0 then
                local w = shelfPack(sec.blocks, width, M.ZONE_GAP)
                if w > maxW then maxW = w end
            end
        end
        -- Size the heading band against the real canvas, so it stays a modest
        -- slice of it whether that is the whole game or a single filtered zone.
        local head = math.max(M.SECTION_HEAD_MIN, maxW * M.SECTION_HEAD_RATIO)

        -- Second pass: stack the sections, each under its heading band.
        local y = 0
        for s = 1, #sectionDefs do
            local sec = sectionDefs[s]
            sec.used = #sec.blocks > 0
            if sec.used then
                sec.y = y
                y = y + head
                sec.contentY = y
                local _, h = shelfPack(sec.blocks, width, M.ZONE_GAP)
                for i = 1, #sec.blocks do
                    sec.blocks[i].by = sec.blocks[i].by + y
                end
                sec.h = (y + h) - sec.y
                y = y + h + M.SECTION_GAP
            end
        end
        return maxW, math.max(0, y - M.SECTION_GAP)
    end

    -- Zone blocks vary enormously in size, so shelf packing wastes an amount of
    -- space that is hard to predict up front. Packing is cheap for ~80 boxes,
    -- so just try a spread of canvas widths and keep whichever comes out
    -- closest to a wide-screen shape. Zones stay in alphabetical order either way.
    local TARGET_ASPECT = 1.85
    local base = math.max(widestZone, math.sqrt(totalArea))
    local bestW, bestScore
    for step = 0, 11 do
        local tryW = base * (1 + step * 0.35)
        local w, h = packSections(tryW)
        local aspect = h > 0 and (w / h) or TARGET_ASPECT
        local score = math.abs(math.log(aspect / TARGET_ASPECT))
        if not bestScore or score < bestScore then
            bestScore, bestW = score, tryW
        end
    end
    local usedW, usedH = packSections(bestW)

    wipe(Layout.sections)
    for s = 1, #sectionDefs do
        local sec = sectionDefs[s]
        if sec.used then
            Layout.sections[#Layout.sections + 1] = {
                name = sec.name,
                x = 0, y = sec.y, w = usedW, h = sec.h,
                contentY = sec.contentY,
                zones = #sec.blocks,
            }
        end
    end

    Layout.width = usedW
    Layout.height = usedH
    Layout.count = count

    coroutine.yield(0.80, "Placing quests")

    -- 6. resolve absolute positions ---------------------------------------
    for zi = 1, #zoneBoxes do
        local bucket = zoneBoxes[zi]
        local originX = bucket.bx + M.ZONE_PAD
        local originY = bucket.by + M.ZONE_PAD + M.ZONE_HEADER

        for ci = 1, #bucket.chains do
            local chain = bucket.chains[ci]
            local baseX, baseY = originX + chain.bx, originY + chain.by
            local members = chain.members
            for i = 1, #members do
                local id = members[i]
                px[id] = baseX + lx[id]
                py[id] = baseY + ly[id]
            end
        end

        local cols = bucket.cols
        if cols > 0 then
            local baseY = originY + bucket.singlesTop
            for i = 1, #bucket.singles do
                local id = bucket.singles[i]
                local col = (i - 1) % cols
                local row = math.floor((i - 1) / cols)
                px[id] = originX + col * M.LAYER_DX
                py[id] = baseY + row * M.ROW_DY
            end
        end

        zoneBlocks[#zoneBlocks + 1] = {
            zone  = bucket.zone,
            name  = bucket.name,
            x = bucket.bx, y = bucket.by, w = bucket.w, h = bucket.h,
            count = #bucket.singles + (function()
                local n = 0
                for ci = 1, #bucket.chains do n = n + #bucket.chains[ci].members end
                return n
            end)(),
            level = bucket.level < 999 and bucket.level or 0,
        }

        if zi % 8 == 0 then
            coroutine.yield(0.80 + 0.08 * (zi / #zoneBoxes), "Placing quests")
        end
    end

    -- Caption priority: biggest block wins a contested slot. Ranking by the
    -- block's own area rather than how much of it is on screen keeps the order
    -- fixed, so captions do not flicker in and out while panning.
    local zoneOrder = Layout.zoneOrder
    for i = 1, #zoneBlocks do zoneOrder[i] = zoneBlocks[i] end
    table.sort(zoneOrder, function(a, b)
        local aa, bb = a.w * a.h, b.w * b.h
        if aa ~= bb then return aa > bb end
        return a.zone < b.zone
    end)

    coroutine.yield(0.88, "Drawing connections")

    -- 7. connector segments ------------------------------------------------
    local showExclusive = QDT.db.showExclusive
    local EXCLUSIVE = QDT.EDGE.EXCLUSIVE
    for i = 1, count do
        local id = ids[i]
        local node = nodes[id]
        local ax, ay = px[id], py[id]
        if ax then
            for childId, kind in pairs(node.out) do
                if visible[childId] and px[childId] then
                    routeEdge(segs, ax, ay, px[childId], py[childId], kind, id, childId)
                end
            end
            -- Mutually exclusive quests are only linked when they landed near
            -- each other; a line across half the canvas would be noise.
            if showExclusive and node.exclusive then
                for k = 1, #node.exclusive do
                    local other = node.exclusive[k]
                    if other > id and visible[other] and px[other] then
                        local dx, dy = px[other] - ax, py[other] - ay
                        if dx * dx + dy * dy < 700 * 700 then
                            routeExclusive(segs, ax, ay, px[other], py[other],
                                           EXCLUSIVE, id, other)
                        end
                    end
                end
            end
        end
        if i % 700 == 0 then
            coroutine.yield(0.88 + 0.07 * (i / count), "Drawing connections")
        end
    end

    -- 8. spatial index ------------------------------------------------------
    for i = 1, count do
        local id = ids[i]
        if px[id] then gridInsert(grid, px[id], py[id], M.NODE_W, M.NODE_H, id) end
        if i % 2000 == 0 then
            coroutine.yield(0.95 + 0.03 * (i / count), "Indexing")
        end
    end
    for i = 1, #segs do
        local s = segs[i]
        gridInsert(segGrid, s.x, s.y, s.w, s.h, i)
        if i % 4000 == 0 then
            coroutine.yield(0.98, "Indexing")
        end
    end

    Layout.signature = Layout:Signature()
    Layout.ready = true
    Layout.building = false
    coroutine.yield(1.0, "Done")
end

function Layout:Build(onProgress, onDone, onError)
    if self.building then return end
    self.building = true
    self.ready = false
    QDT:RunTask(buildLayout, onProgress, onDone, function(e)
        self.building = false
        if onError then onError(e) end
    end)
end

function Layout:IsCurrent()
    return self.ready and self.signature == self:Signature()
end
