-- Run from the addon root: lua5.1 tests/test_layout.lua
local failures = 0
local function check(cond, msg)
    if not cond then failures = failures + 1; io.stdout:write("FAIL: " .. msg .. "\n") end
end

_G.CreateFrame = function()
    return { RegisterEvent = function() end, UnregisterEvent = function() end,
             SetScript = function() end, Show = function() end, Hide = function() end }
end
_G.SlashCmdList = {}
_G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
_G.debugprofilestop = function() return 0 end
_G.print = function() end
_G.bit = _G.bit or { band = function(a, b)
    local r, v = 0, 1
    while a > 0 and b > 0 do
        if a % 2 == 1 and b % 2 == 1 then r = r + v end
        a, b, v = math.floor(a / 2), math.floor(b / 2), v * 2
    end
    return r
end }
_G.C_Map = { GetAreaInfo = function(id) return ({ [12] = "Elwynn Forest", [14] = "Durotar" })[id] end }

local ns = {}
local function load(file) assert(loadfile(file))("QuestieDBTree", ns) end
load("Core.lua"); load("Data.lua"); load("State.lua"); load("Layout.lua")

-- Run any queued task synchronously.
ns.RunTask = function(self, fn, onProgress, onDone, onError)
    local co = coroutine.create(fn)
    while true do
        local ok, err = coroutine.resume(co)
        if not ok then if onError then onError(err) end error(err) end
        if coroutine.status(co) == "dead" then break end
    end
    if onDone then onDone() end
end

-- Fixture: chain 1->2->3 (+4 child of 2) in zone 12; singles 10,11 in zone 12;
-- a 2-cycle 20<->21 in zone 14; a profession chain 30->31 in sort -181.
local Q = {
    [1] = { name = "A1", zoneOrSort = 12, questLevel = 5 },
    [2] = { name = "A2", zoneOrSort = 12, questLevel = 6, preQuestGroup = { 1 }, childQuests = { 4 } },
    [3] = { name = "A3", zoneOrSort = 12, questLevel = 7, preQuestSingle = { 2 } },
    [4] = { name = "A4", zoneOrSort = 12, questLevel = 6, parentQuest = 2 },
    [10] = { name = "Lone1", zoneOrSort = 12, questLevel = 3 },
    [11] = { name = "Lone2", zoneOrSort = 12, questLevel = 4, requiredRaces = 2 },
    [20] = { name = "Cyc1", zoneOrSort = 14, questLevel = 8, preQuestGroup = { 21 } },
    [21] = { name = "Cyc2", zoneOrSort = 14, questLevel = 8, preQuestGroup = { 20 } },
    [30] = { name = "Alch1", zoneOrSort = -181, questLevel = 10 },
    [31] = { name = "Alch2", zoneOrSort = -181, questLevel = 11, preQuestGroup = { 30 } },
    [40] = { name = "Excl1", zoneOrSort = 14, questLevel = 9, exclusiveTo = { 41 } },
    [41] = { name = "Excl2", zoneOrSort = 14, questLevel = 9, exclusiveTo = { 40 } },
}
local idList = {}
for id in pairs(Q) do idList[#idList + 1] = id end
_G.GetLibQuestieDB = function()
    return {
        Enum = { sortKeys = { ALCHEMY = -181 }, raceMaskById = { [1] = 1 }, classKeys = { WARRIOR = 1 } },
        Quest = {
            GetAllIds = function() return idList end,
            GetAll = function(id, keys)
                local q = Q[id]; if not q then return nil end
                local v = { n = #keys }
                for i, k in ipairs(keys) do v[i] = q[k] end
                return v
            end,
        },
    }
end

-- Player: a Human warrior, level 20
_G.UnitLevel = function() return 20 end
_G.UnitFactionGroup = function() return "Alliance" end
_G.UnitRace = function() return "Human", "Human", 1 end
_G.UnitClass = function() return "Warrior", "WARRIOR" end
_G.C_QuestLog = { GetAllCompletedQuestIDs = function() return {} end,
                  GetNumQuestLogEntries = function() return 0, 0 end }

ns:InitDB()
ns.db.maxLevel = 90
ns:RefreshPlayer()
ns:RefreshQuestState()

local Data, Layout, M = ns.Data, ns.Layout, ns.M
local dataDone, layoutDone = false, false
Data:Build(nil, function() dataDone = true end)
check(dataDone and Data.ready, "graph builds")
Layout:Build(nil, function() layoutDone = true end, function(e) check(false, "layout error: " .. tostring(e)) end)
check(layoutDone and Layout.ready, "layout builds")
check(Layout:IsCurrent(), "layout is current right after building")

-- Filtering: Lone2 is Orc-only, so a Human never sees it
check(Layout.visible[1] and Layout.visible[10], "normal quests are visible")
check(not Layout.visible[11], "race-restricted quest filtered out")
check(#Layout.ids == 11, "11 of 12 quests laid out (got " .. #Layout.ids .. ")")

-- Layering: prerequisites sit left of what they unlock
local px, py = Layout.px, Layout.py
check(px[1] < px[2] and px[2] < px[3], "chain runs left to right")
check(px[4] > px[2], "sub-quest sits right of its parent")
check(px[31] > px[30], "profession chain runs left to right")
for _, id in ipairs(Layout.ids) do
    check(px[id] and py[id] and px[id] == px[id] and py[id] == py[id], "finite position for " .. id)
end

-- No two plaques overlap
local overlaps = 0
for i = 1, #Layout.ids do
    for j = i + 1, #Layout.ids do
        local a, b = Layout.ids[i], Layout.ids[j]
        if px[a] < px[b] + M.NODE_W and px[b] < px[a] + M.NODE_W
            and py[a] < py[b] + M.NODE_H and py[b] < py[a] + M.NODE_H then
            overlaps = overlaps + 1
        end
    end
end
check(overlaps == 0, overlaps .. " overlapping node pairs")

-- Everything stays inside the canvas
check(Layout.width > 0 and Layout.height > 0, "canvas has a size")
for _, id in ipairs(Layout.ids) do
    check(px[id] >= 0 and py[id] >= 0 and px[id] + M.NODE_W <= Layout.width and py[id] + M.NODE_H <= Layout.height,
        "node " .. id .. " inside the canvas")
end

-- Zones and sections
check(#Layout.zoneBlocks == 3, "three zone blocks (got " .. #Layout.zoneBlocks .. ")")
local names = {}
for _, z in ipairs(Layout.zoneBlocks) do names[z.name] = true end
check(names["Elwynn Forest"] and names["Durotar"] and names["Alchemy"], "zone block names")
check(#Layout.sections == 2, "Questing and Skilling sections (got " .. #Layout.sections .. ")")
check(#Layout.zoneOrder == #Layout.zoneBlocks, "caption priority list covers every block")
for i = 2, #Layout.zoneOrder do
    local a, b = Layout.zoneOrder[i - 1], Layout.zoneOrder[i]
    check(a.w * a.h >= b.w * b.h, "captions ordered largest zone first")
end

-- Connectors and the spatial grid
check(#Layout.segs > 0, "connector segments were routed")
local found = Layout:Query(Layout.grid, 0, 0, Layout.width, Layout.height, {})
local n = 0
for _ in pairs(found) do n = n + 1 end
check(n >= #Layout.ids, "grid query over the whole canvas returns every node")
local tiny = Layout:Query(Layout.grid, -5000, -5000, 10, 10, {})
local t = 0
for _ in pairs(tiny) do t = t + 1 end
check(t == 0, "grid query far off canvas returns nothing")

-- A filter change makes the layout stale, and rebuilding picks it up
ns.db.filterRace = false
check(not Layout:IsCurrent(), "changing a filter invalidates the layout")
Layout:Build()
check(Layout.visible[11], "with the race filter off the Orc quest appears")
ns.db.hideCompleted = false
ns.db.zoneFilter = 14
Layout:Build()
check(Layout.visible[20] and not Layout.visible[1], "zone filter keeps only that zone")
check(#Layout.zoneBlocks == 1, "a single zone gives a single block")

-- Level filter
ns.db.zoneFilter = 0
ns.db.minLevel, ns.db.maxLevel = 8, 9
Layout:Build()
check(Layout.visible[20] and Layout.visible[40] and not Layout.visible[1] and not Layout.visible[31],
    "level range keeps only matching quests")

-- Empty result does not crash
ns.db.minLevel, ns.db.maxLevel = 80, 90
Layout:Build()
check(#Layout.ids == 0, "empty filter result lays out nothing")

if failures > 0 then io.stdout:write(failures .. " test(s) failed\n"); os.exit(1) end
io.stdout:write("all layout tests passed\n")
