-- QuestieDBTree :: Data
-- Reads QuestieDB once and turns it into a directed graph of
-- "quest A unlocks quest B" relationships.

local ADDON_NAME, QDT = ...

local Data = {}
QDT.Data = Data

Data.ready = false -- graph has been built
Data.building = false
Data.count = 0

Data.nodes = {} -- [questId] = node
Data.ids = {}   -- sorted list of quest ids
Data.zones = {} -- [zoneOrSort] = { id, name, count }

--------------------------------------------------------------------------------
-- QuestieDB bridge
--------------------------------------------------------------------------------

--- Is QuestieDB present and holding quests?
function Data:SourceReady()
    local lib, err = QDT:GetLib()
    if not lib then
        return false, err
    end
    local ids = lib.Quest.GetAllIds()
    if not ids or #ids == 0 then
        return false, "QuestieDB reports no quests."
    end
    return true
end

-- Quest fields read for every node, in the order unpacked below.
local FIELDS = {
    "name", "questLevel", "requiredLevel", "zoneOrSort",
    "requiredRaces", "requiredClasses", "objectivesText", "startedBy",
    "preQuestSingle", "preQuestGroup", "childQuests", "exclusiveTo",
    "parentQuest", "nextQuestInChain", "breadcrumbForQuestId",
    "specialFlags", "questFlags",
}

--------------------------------------------------------------------------------
-- Zone naming
--------------------------------------------------------------------------------

local sortNames  -- negative zoneOrSort -> readable name
local skillSorts -- the subset that are professions

-- Matched against QuestieDB's sortKeys names rather than their numeric ids, so a
-- profession the current database does not use costs nothing.
local SKILL_SORT_KEYS = {
    ALCHEMY = true, ARCHAEOLOGY = true, BLACKSMITHING = true, COOKING = true,
    ENCHANTING = true, ENGINEERING = true, FIRST_AID = true, FISHING = true,
    HERBALISM = true, INSCRIPTION = true, JEWELCRAFTING = true,
    LEATHERWORKING = true, MINING = true, POISONS = true, RIDING = true,
    SKINNING = true, TAILORING = true,
}

-- sortKeys lives in QuestieDB's per-expansion constants. The path to the active
-- one is not part of the documented API, so look for it defensively.
local function findSortKeys(lib)
    local enum = lib and lib.Enum
    if type(enum) ~= "table" then return nil end
    if type(enum.sortKeys) == "table" then return enum.sortKeys end
    local byExpansion = enum.byExpansion
    if type(byExpansion) ~= "table" then return nil end
    local flavor = lib.flavor
    if type(flavor) == "table" then
        for _, key in ipairs({ flavor.expansion, flavor.rules }) do
            local set = byExpansion[key]
            if type(set) == "table" and type(set.sortKeys) == "table" then
                return set.sortKeys
            end
        end
    end
    -- Fall back to the largest sortKeys table available.
    local best, bestN
    for _, set in pairs(byExpansion) do
        if type(set) == "table" and type(set.sortKeys) == "table" then
            local n = 0
            for _ in pairs(set.sortKeys) do n = n + 1 end
            if not bestN or n > bestN then best, bestN = set.sortKeys, n end
        end
    end
    return best
end

local function prettyKey(key)
    -- SOME_KEY_NAME -> "Some Key Name"
    return (key:gsub("_", " "):lower():gsub("(%a)([%w]*)", function(a, b)
        return a:upper() .. b
    end))
end

local function buildSortNames()
    sortNames, skillSorts = {}, {}
    local sortKeys = findSortKeys(QDT.lib)
    if sortKeys then
        for key, value in pairs(sortKeys) do
            sortNames[value] = prettyKey(key)
            if SKILL_SORT_KEYS[key] then skillSorts[value] = true end
        end
    end
end

--- Is this quest category a profession rather than a place? Those get their own
--- section so they do not sort in among the zones by name.
function Data:IsSkillSort(zoneOrSort)
    if not zoneOrSort or zoneOrSort >= 0 then return false end
    if not skillSorts then buildSortNames() end
    return skillSorts[zoneOrSort] == true
end

local zoneNameCache = {}

function Data:ZoneName(zoneOrSort)
    if not zoneOrSort or zoneOrSort == 0 then return "Unsorted" end
    local cached = zoneNameCache[zoneOrSort]
    if cached then return cached end

    local name
    if zoneOrSort < 0 then
        if not sortNames then buildSortNames() end
        name = sortNames[zoneOrSort]
    elseif C_Map and C_Map.GetAreaInfo then
        name = C_Map.GetAreaInfo(zoneOrSort)
    end

    name = name or ("Zone " .. tostring(zoneOrSort))
    zoneNameCache[zoneOrSort] = name
    return name
end

--------------------------------------------------------------------------------
-- Graph construction
--------------------------------------------------------------------------------

local function addEdge(parent, child, kind)
    if not parent or not child or parent == child then return end
    local existing = parent.out[child.id]
    if existing and existing <= kind then return end
    parent.out[child.id] = kind
    child.inn[parent.id] = kind
end

local function normalizeIdList(list)
    if type(list) ~= "table" then return nil end
    local out, n = {}, 0
    for i = 1, #list do
        local v = list[i]
        if type(v) == "number" and v ~= 0 then
            -- Negative entries are a Questie marker; the id is the absolute value.
            n = n + 1
            out[n] = v < 0 and -v or v
        end
    end
    if n == 0 then return nil end
    return out
end

function Data:Invalidate()
    self.ready = false
    self.building = false
    self.count = 0
    wipe(self.nodes)
    wipe(self.ids)
    wipe(self.zones)
    if QDT.Layout then QDT.Layout:Invalidate() end
end

--- Coroutine body: read every quest out of QuestieDB and wire up the graph.
local function buildGraph()
    local lib = QDT.lib
    local Quest = lib.Quest
    local nodes, ids, zones = Data.nodes, Data.ids, Data.zones
    wipe(nodes); wipe(ids); wipe(zones)

    -- Pass 1: collect quest ids so we can report meaningful progress.
    local source = Quest.GetAllIds()
    local all, total = {}, #source
    for i = 1, total do all[i] = source[i] end
    table.sort(all)
    coroutine.yield(0.02, "Reading quest database")

    -- Pass 2: read each quest's fields.
    local made = 0
    for i = 1, total do
        local questId = all[i]
        local v = Quest.GetAll(questId, FIELDS)
        local name = v and v[1]
        if name and name ~= "" then
            local specialFlags = v[16] or 0
            local questFlags = v[17] or 0
            local node = {
                id          = questId,
                name        = name,
                lname       = name:lower(), -- precomputed for search

                level       = v[2] or 0,
                reqLevel    = v[3] or 0,
                zone        = v[4] or 0,
                races       = v[5] or 0,
                classes     = v[6] or 0,
                objText     = v[7],
                startedBy   = v[8],
                preSingle   = normalizeIdList(v[9]),
                preGroup    = normalizeIdList(v[10]),
                childList   = normalizeIdList(v[11]),
                exclusive   = normalizeIdList(v[12]),
                parentQuest = v[13],
                nextInChain = v[14],
                crumbFor    = v[15],
                repeatable  = bit.band(specialFlags, 1) == 1,
                -- Bit 4096 of questFlags marks a daily.
                daily       = bit.band(questFlags, 4096) ~= 0,
                inn         = {},
                out         = {},
            }
            nodes[questId] = node
            made = made + 1
            ids[made] = questId

            local z = zones[node.zone]
            if not z then
                z = { id = node.zone, name = Data:ZoneName(node.zone), count = 0 }
                zones[node.zone] = z
            end
            z.count = z.count + 1
        end

        if i % 200 == 0 then
            coroutine.yield(0.02 + 0.68 * (i / total), ("Reading quests (%d / %d)"):format(i, total))
        end
    end

    coroutine.yield(0.72, "Linking quest chains")

    -- Pass 3: wire edges now that every endpoint exists.
    local EDGE = QDT.EDGE
    for i = 1, made do
        local node = nodes[ids[i]]

        if node.preGroup then
            for k = 1, #node.preGroup do
                addEdge(nodes[node.preGroup[k]], node, EDGE.REQUIRED)
            end
        end
        if node.preSingle then
            for k = 1, #node.preSingle do
                addEdge(nodes[node.preSingle[k]], node, EDGE.ONEOF)
            end
        end
        if node.parentQuest and node.parentQuest > 0 then
            addEdge(nodes[node.parentQuest], node, EDGE.CHILD)
        end
        if node.childList then
            for k = 1, #node.childList do
                addEdge(node, nodes[node.childList[k]], EDGE.CHILD)
            end
        end
        if node.crumbFor and node.crumbFor > 0 then
            node.isBreadcrumb = true
            addEdge(node, nodes[node.crumbFor], EDGE.BREADCRUMB)
        end
        -- nextQuestInChain only creates an edge when nothing stronger links the
        -- two quests already; otherwise it duplicates the prerequisite edge.
        -- (Its exact meaning in QuestieDB is still to be confirmed in-game.)
        if node.nextInChain and node.nextInChain > 0 then
            local nxt = nodes[node.nextInChain]
            if nxt and not node.out[nxt.id] and not nxt.out[node.id] then
                addEdge(node, nxt, EDGE.CHAIN)
            end
        end

        if i % 400 == 0 then
            coroutine.yield(0.72 + 0.26 * (i / made), "Linking quest chains")
        end
    end

    -- Precompute degree so the layout pass can spot isolated quests fast.
    for i = 1, made do
        local node = nodes[ids[i]]
        local inDeg, outDeg = 0, 0
        for _ in pairs(node.inn) do inDeg = inDeg + 1 end
        for _ in pairs(node.out) do outDeg = outDeg + 1 end
        node.inDeg, node.outDeg = inDeg, outDeg
    end

    Data.count = made
    Data.ready = true
    Data.building = false
    coroutine.yield(1.0, "Done")
end

--- Kick off the graph build. Callbacks mirror QDT:RunTask.
function Data:Build(onProgress, onDone, onError)
    if self.building then return end
    local ok, err = self:SourceReady()
    if not ok then
        if onError then onError(err) end
        return
    end
    self.building = true
    QDT:RunTask(buildGraph, onProgress, onDone, function(e)
        self.building = false
        if onError then onError(e) end
    end)
end

--------------------------------------------------------------------------------
-- Queries used by the UI
--------------------------------------------------------------------------------

function Data:Get(questId)
    return self.nodes[questId]
end

--- Sorted list of { id, name, count } for the zone filter dropdown.
function Data:ZoneList()
    local list = {}
    for id, z in pairs(self.zones) do
        list[#list + 1] = { id = id, name = z.name, count = z.count }
    end
    table.sort(list, function(a, b)
        if a.name == b.name then return a.id < b.id end
        return a.name < b.name
    end)
    return list
end

--- Every quest reachable from `questId` in either direction.
function Data:Connected(questId, out)
    out = out or {}
    local nodes = self.nodes
    local stack = { questId }
    out[questId] = true
    while #stack > 0 do
        local id = table.remove(stack)
        local node = nodes[id]
        if node then
            for other in pairs(node.inn) do
                if not out[other] then out[other] = true; stack[#stack + 1] = other end
            end
            for other in pairs(node.out) do
                if not out[other] then out[other] = true; stack[#stack + 1] = other end
            end
        end
    end
    return out
end

--- The zone the player is standing in, as a zoneOrSort id that has quests in
--- the graph, or nil if it cannot be worked out. Tries the map id first (exact),
--- then falls back to matching the zone's name.
function Data:CurrentZoneId()
    if C_Map and C_Map.GetBestMapForUnit and QDT.Map then
        local uiMapId = C_Map.GetBestMapForUnit("player")
        local areaId = uiMapId and QDT.Map:AreaId(uiMapId)
        if areaId and self.zones[areaId] then return areaId end
    end

    local name = (GetRealZoneText and GetRealZoneText()) or (GetZoneText and GetZoneText())
    if name and name ~= "" then
        local best
        for id, z in pairs(self.zones) do
            if id > 0 and z.name == name and (not best or z.count > self.zones[best].count) then
                best = id
            end
        end
        return best
    end
    return nil
end

--- Substring / id search across quest names, best match first: an exact name,
--- then names starting with the text, then names containing it anywhere.
--- Returns a list of quest ids.
function Data:Search(text, limit)
    local results = {}
    if not text or text == "" then return results end
    limit = limit or 500

    local asId = tonumber(text)
    if asId and self.nodes[asId] then results[#results + 1] = asId end

    local needle = text:lower()
    local exact, prefix, anywhere = nil, {}, {}
    local ids = self.ids
    for i = 1, #ids do
        local node = self.nodes[ids[i]]
        if node and node.id ~= asId then
            local at = node.lname:find(needle, 1, true)
            if at then
                if (not exact) and node.lname == needle then
                    exact = node.id
                elseif at == 1 then
                    if #prefix < limit then prefix[#prefix + 1] = node.id end
                elseif #anywhere < limit then
                    anywhere[#anywhere + 1] = node.id
                end
            end
        end
    end

    if exact then results[#results + 1] = exact end
    for i = 1, #prefix do
        if #results >= limit then return results end
        results[#results + 1] = prefix[i]
    end
    for i = 1, #anywhere do
        if #results >= limit then return results end
        results[#results + 1] = anywhere[i]
    end
    return results
end

--------------------------------------------------------------------------------
-- Quest givers
--------------------------------------------------------------------------------

local MAX_LOCATIONS = 3 -- zones listed per giver
local MAX_GIVERS = 4

--- Reduce a spawn table to one representative point per zone, busiest zone first.
local function pickSpawnZones(spawns)
    local zones = {}
    for zoneId, points in pairs(spawns) do
        if type(points) == "table" then
            local valid, n, sx, sy = {}, 0, 0, 0
            for i = 1, #points do
                local p = points[i]
                -- {-1,-1} marks a spawn with no map position (instance presence)
                if type(p) == "table" and type(p[1]) == "number" and type(p[2]) == "number"
                    and p[1] >= 0 and p[2] >= 0 then
                    n = n + 1
                    valid[n] = p
                    sx, sy = sx + p[1], sy + p[2]
                end
            end
            if n > 0 then
                -- The real spawn point nearest the middle of the cluster: a bare
                -- centroid can land off the path a patrolling NPC actually walks.
                local cx, cy = sx / n, sy / n
                local best, bestD
                for i = 1, n do
                    local p = valid[i]
                    local dx, dy = p[1] - cx, p[2] - cy
                    local dist = dx * dx + dy * dy
                    if not bestD or dist < bestD then bestD, best = dist, p end
                end
                zones[#zones + 1] = { zoneId = zoneId, count = n, x = best[1], y = best[2] }
            end
        end
    end
    table.sort(zones, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.zoneId < b.zoneId
    end)
    return zones
end

Data.PickSpawnZones = pickSpawnZones

--- Who (or what) hands this quest out, and where they are.
--- Returns a list of { kind, id, name, subName, locations = {{areaId,zone,x,y,count}}, extraZones }.
function Data:QuestGivers(node)
    if node.givers then return node.givers end

    local out = {}
    node.givers = out

    local sb = node.startedBy
    if type(sb) ~= "table" then return out end
    local lib = QDT.lib or QDT:GetLib()
    if not lib then return out end

    local function add(entity, id, kind)
        if #out >= MAX_GIVERS or type(entity) ~= "table" or type(id) ~= "number" then return end
        local name = entity.name(id)
        if not name or name == "" then return end

        local entry = { kind = kind, id = id, name = name, locations = {}, extraZones = 0 }
        if kind == "npc" then
            local sub = entity.subName(id)
            if sub and sub ~= "" then entry.subName = sub end
        end
        if kind ~= "item" then -- items have no map position of their own
            local spawns = entity.spawns(id)
            if type(spawns) == "table" then
                local zones = pickSpawnZones(spawns)
                for i = 1, math.min(#zones, MAX_LOCATIONS) do
                    local z = zones[i]
                    entry.locations[i] = {
                        areaId = z.zoneId, -- kept so the map can be opened here
                        zone = self:ZoneName(z.zoneId), x = z.x, y = z.y, count = z.count,
                    }
                end
                entry.extraZones = math.max(0, #zones - MAX_LOCATIONS)
            end
        end
        out[#out + 1] = entry
    end

    local creatures, objects, items = sb[1], sb[2], sb[3]
    if type(creatures) == "table" then
        for i = 1, #creatures do add(lib.Npc, creatures[i], "npc") end
    end
    if type(objects) == "table" then
        for i = 1, #objects do add(lib.Object, objects[i], "object") end
    end
    if type(items) == "table" then
        for i = 1, #items do add(lib.Item, items[i], "item") end
    end

    return out
end
