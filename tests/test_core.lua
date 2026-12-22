-- Run from the addon root: lua5.1 tests/test_core.lua
local failures = 0
local function check(cond, msg)
    if not cond then
        failures = failures + 1
        print("FAIL: " .. msg)
    end
end

-- Minimal WoW stubs
_G.CreateFrame = function()
    return { RegisterEvent = function() end, UnregisterEvent = function() end,
             SetScript = function() end, Show = function() end, Hide = function() end }
end
_G.debugprofilestop = function() return 0 end
_G.SlashCmdList = {}
local printed = {}
_G.print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end

local function load(file, ns)
    local chunk = assert(loadfile(file))
    chunk("QuestieDBTree", ns)
end

-- 1. QuestieDB missing: clear error, no crash
local ns = {}
load("Core.lua", ns)
local n, err = ns:QuestCount()
check(n == nil and err == "QuestieDB is not loaded.", "missing QuestieDB reports a reason")

-- 2. QuestieDB present: counts quests, requests contract 7 with our addon name
local askedContract, askedName
_G.GetLibQuestieDB = function(contract, name)
    askedContract, askedName = contract, name
    return { Quest = { GetAllIds = function() return { 1, 2, 3 } end } }
end
local ns2 = {}
load("Core.lua", ns2)
check(ns2:QuestCount() == 3, "counts quests from QuestieDB")
check(askedContract == 7 and askedName == "QuestieDBTree", "requests contract 7 as QuestieDBTree")

-- 2b. Defaults match the chosen filter set, and old saves are migrated once
local ns3 = {}
load("Core.lua", ns3)
load("State.lua", ns3)
_G.QuestieDBTreeDB = nil
ns3:InitDB()
local d = ns3.db
check(d.filterRace and d.filterClass, "race and class filters default on")
check(not d.hideCompleted and not d.hideDaily, "completed and daily default shown")
check(not d.showBreadcrumbs and not d.showExclusive, "breadcrumbs and exclusive links default off")
check(d.minLevel == 1 and d.maxLevel == ns3.MaxLevel, "level range defaults to 1..max")
check(d.startInCurrentZone and d.zoneFilter == 0, "starts in the current zone by default")

_G.QuestieDBTreeDB = { dbVersion = 1, showBreadcrumbs = true, showExclusive = true,
    hideCompleted = true, maxLevel = 30, zoom = 0.9 }
ns3:InitDB()
d = ns3.db
check(not d.showBreadcrumbs and not d.showExclusive and not d.hideCompleted and d.maxLevel == ns3.MaxLevel,
    "old saves have their filters reset to the new defaults")
check(d.zoom == 0.9, "non-filter settings survive the migration")
d.showBreadcrumbs = true
ns3:InitDB()
check(ns3.db.showBreadcrumbs == true, "later choices are left alone once migrated")

-- 3. Slash command prints without error
SlashCmdList["QUESTIEDBTREE"]("")
check(#printed > 0, "slash command prints something")

-- 4. QuestieDB older than contract 7, with or without the getter: say so and stop
local refused = function() return nil, "QuestieDB contract mismatch" end
for _, getter in ipairs({ refused, false }) do
    _G.GetLibQuestieDB = getter or nil
    local handlers, unregistered = {}, false
    local realCreateFrame = _G.CreateFrame
    _G.CreateFrame = function()
        local f = realCreateFrame()
        f.SetScript = function(_, name, fn) handlers[name] = fn end
        f.UnregisterAllEvents = function() unregistered = true end
        return f
    end
    local old = {}
    load("Core.lua", old)
    handlers = {}
    load("State.lua", old)
    _G.CreateFrame = realCreateFrame

    printed = {}
    handlers.OnEvent(nil, "PLAYER_LOGIN")
    check(printed[1] and printed[1]:find("contract 7 or newer", 1, true), "login says why it is disabled")
    check(unregistered and handlers.OnUpdate == nil, "and stops listening for quest events")

    local opened = false
    old.UI = { Toggle = function() opened = true end, OpenAndFind = function() opened = true end }
    printed = {}
    SlashCmdList["QUESTIEDBTREE"]("")
    SlashCmdList["QUESTIEDBTREE"]("some quest")
    old:Toggle()
    check(not opened and #printed == 3, "the window stays shut and each attempt says why")
end

if failures > 0 then
    print(failures .. " test(s) failed")
    os.exit(1)
end
io.stdout:write("all tests passed\n")
