-- Run from the addon root: lua5.1 tests/test_data.lua
local failures = 0
local function check(cond, msg)
    if not cond then failures = failures + 1; print("FAIL: " .. msg) end
end

-- Minimal WoW stubs
_G.CreateFrame = function()
    return { RegisterEvent = function() end, UnregisterEvent = function() end,
             SetScript = function() end, Show = function() end, Hide = function() end }
end
_G.SlashCmdList = {}
_G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
_G.debugprofilestop = function() return 0 end
-- Lua 5.1 has no bit library in stock builds; WoW provides one.
_G.bit = _G.bit or { band = function(a, b)
    local r, bitv = 0, 1
    while a > 0 and b > 0 do
        if a % 2 == 1 and b % 2 == 1 then r = r + bitv end
        a, b, bitv = math.floor(a / 2), math.floor(b / 2), bitv * 2
    end
    return r
end }

-- Fixture: 1 -> 2 -> 3 chain (required, then one-of), 4 child of 2,
-- 5 breadcrumb for 3, 6/7 mutually exclusive, 8 only chained to 1, 9 nameless.
local FIELDS = { "name", "questLevel", "requiredLevel", "zoneOrSort", "requiredRaces",
    "requiredClasses", "objectivesText", "startedBy", "preQuestSingle", "preQuestGroup",
    "childQuests", "exclusiveTo", "parentQuest", "nextQuestInChain", "breadcrumbForQuestId",
    "specialFlags", "questFlags" }
local Q = {
    [1] = { name = "Alpha", zoneOrSort = 12, nextQuestInChain = 8 },
    [2] = { name = "Beta", zoneOrSort = 12, preQuestGroup = { 1 }, childQuests = { 4 } },
    [3] = { name = "Gamma", zoneOrSort = 12, preQuestSingle = { 2, -1 } },
    [4] = { name = "Delta", zoneOrSort = 12, parentQuest = 2 },
    [5] = { name = "Crumb", zoneOrSort = -181, breadcrumbForQuestId = 3 },
    [6] = { name = "Left", zoneOrSort = 14, exclusiveTo = { 7 }, questFlags = 4096 },
    [7] = { name = "Right", zoneOrSort = 14, exclusiveTo = { 6 }, specialFlags = 1 },
    [8] = { name = "Eta", zoneOrSort = 12 },
    [9] = { name = "", zoneOrSort = 12 },
    [10] = { name = "Betat", zoneOrSort = 12 },
    [11] = { name = "Alphabeta", zoneOrSort = 12 },
}
_G.GetLibQuestieDB = function()
    return {
        Enum = { sortKeys = { ALCHEMY = -181, DRUID = -263 } },
        Quest = {
            GetAllIds = function() return { 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1 } end, -- unsorted on purpose
            GetAll = function(id, keys)
                local q = Q[id]
                if not q then return nil end
                local v = { n = #keys }
                for i, k in ipairs(keys) do v[i] = q[k] end
                return v
            end,
        },
    }
end
_G.C_Map = { GetAreaInfo = function(id) return id == 12 and "Elwynn Forest" or nil end }

local ns = {}
local function load(file) assert(loadfile(file))("QuestieDBTree", ns) end
load("Core.lua"); load("Data.lua")
local Data, EDGE = ns.Data, ns.EDGE

-- Run the queued task to completion, driving the coroutine directly.
local done, failed = false, nil
local origRun = ns.RunTask
ns.RunTask = function(self, fn, _, onDone, onError)
    local co = coroutine.create(fn)
    while true do
        local ok, err = coroutine.resume(co)
        if not ok then failed = err; if onError then onError(err) end return end
        if coroutine.status(co) == "dead" then break end
    end
    done = true
    if onDone then onDone() end
end

check(select(1, Data:SourceReady()), "source is ready with the stub")
Data:Build()
check(done and not failed, "build completes without error: " .. tostring(failed))
check(Data.count == 10, "nameless quest skipped, 10 nodes (got " .. tostring(Data.count) .. ")")
check(Data.ids[1] == 1 and Data.ids[10] == 11, "ids sorted ascending")

local n = Data.nodes
check(n[1].out[2] == EDGE.REQUIRED and n[2].inn[1] == EDGE.REQUIRED, "preQuestGroup -> REQUIRED edge")
check(n[2].out[3] == EDGE.ONEOF, "preQuestSingle -> ONEOF edge")
check(n[1].out[3] == EDGE.ONEOF, "negative id in a list is taken as its absolute value")
check(n[2].out[4] == EDGE.CHILD, "childQuests/parentQuest -> one CHILD edge")
check(n[5].out[3] == EDGE.BREADCRUMB and n[5].isBreadcrumb, "breadcrumb edge")
check(n[1].out[8] == EDGE.CHAIN, "nextQuestInChain adds a CHAIN edge when nothing stronger links")
check(n[6].exclusive[1] == 7, "exclusiveTo kept on the node")
check(next(n[6].out) == nil, "exclusive links are not graph edges")
check(n[6].daily and not n[6].repeatable, "daily flag from questFlags bit 4096")
check(n[7].repeatable and not n[7].daily, "repeatable flag from specialFlags bit 1")
check(n[3].inDeg == 3 and n[3].outDeg == 0, "degrees precomputed")

-- Connected component and search
local c = Data:Connected(4)
check(c[1] and c[2] and c[3] and c[4] and c[5] and c[8] and not c[6], "Connected follows links both ways")
local r = Data:Search("beta")
check(r[1] == 2, "search finds by name")
check(Data:Search("3")[1] == 3, "search finds by id")
check(Data:Search("a")[1] ~= nil, "partial search returns results")
-- Exact name beats prefix beats substring ("Beta" / "Betat" / "Alphabeta")
local ranked = Data:Search("beta")
check(ranked[1] == 2 and ranked[2] == 10 and ranked[3] == 11 and #ranked == 3,
    "search ranks exact, then prefix, then substring")

-- Zones
check(Data:ZoneName(12) == "Elwynn Forest", "positive zone uses C_Map.GetAreaInfo")
check(Data:ZoneName(99) == "Zone 99", "unknown zone falls back")
check(Data:ZoneName(-181) == "Alchemy", "sort key name is prettified")
check(Data:IsSkillSort(-181) and not Data:IsSkillSort(-263) and not Data:IsSkillSort(12), "profession sorts detected")
check(Data:ZoneName(0) == "Unsorted", "zone 0 is Unsorted")
local zl = Data:ZoneList()
check(#zl == 3 and zl[1].name <= zl[2].name, "zone list sorted by name")

-- Current zone: by map id when QuestieDB can translate it, else by zone name
ns.Map = { AreaId = function(_, uiMapId) return ({ [37] = 12, [999] = 4242 })[uiMapId] end }
_G.C_Map.GetBestMapForUnit = function() return 37 end
check(Data:CurrentZoneId() == 12, "current zone found through the map id")
_G.C_Map.GetBestMapForUnit = function() return 999 end -- area with no quests in the graph
_G.GetRealZoneText = function() return "Elwynn Forest" end
check(Data:CurrentZoneId() == 12, "falls back to the zone name when the map id has no quests")
_G.C_Map.GetBestMapForUnit = nil
check(Data:CurrentZoneId() == 12, "name match works without the map API")
_G.GetRealZoneText = function() return "Atlantis" end
check(Data:CurrentZoneId() == nil, "unknown zone gives nil")
_G.GetRealZoneText = function() return "" end
check(Data:CurrentZoneId() == nil, "blank zone gives nil")
ns.Map = nil

-- Invalidate
Data:Invalidate()
check(not Data.ready and Data.count == 0 and next(Data.nodes) == nil, "invalidate clears the graph")

-- Missing QuestieDB: build reports an error instead of crashing
_G.GetLibQuestieDB = nil
local ns2 = {}
ns = ns2
local function load2(file) assert(loadfile(file))("QuestieDBTree", ns2) end
load2("Core.lua"); load2("Data.lua")
local gotErr
ns2.Data:Build(nil, nil, function(e) gotErr = e end)
check(gotErr == "QuestieDB is not loaded.", "build reports missing QuestieDB")

if failures > 0 then print(failures .. " test(s) failed") os.exit(1) end
io.stdout:write("all data tests passed\n")
