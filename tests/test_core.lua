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

-- 2. QuestieDB present: counts quests, requests contract 6 with our addon name
local askedContract, askedName
_G.GetLibQuestieDB = function(contract, name)
    askedContract, askedName = contract, name
    return { Quest = { GetAllIds = function() return { 1, 2, 3 } end } }
end
local ns2 = {}
load("Core.lua", ns2)
check(ns2:QuestCount() == 3, "counts quests from QuestieDB")
check(askedContract == 6 and askedName == "QuestieDBTree", "requests contract 6 as QuestieDBTree")

-- 3. Slash command prints without error
SlashCmdList["QUESTIEDBTREE"]("")
check(#printed > 0, "slash command prints something")

if failures > 0 then
    print(failures .. " test(s) failed")
    os.exit(1)
end
io.stdout:write("all tests passed\n")
