-- Run from the addon root: lua5.1 tests/test_state.lua
local failures = 0
local function check(cond, msg)
    if not cond then failures = failures + 1; io.stdout:write("FAIL: " .. msg .. "\n") end
end

-- Frame stub that records scripts so the test can fire events itself.
local frames = {}
_G.CreateFrame = function()
    local f = { scripts = {} }
    f.RegisterEvent = function() end
    f.UnregisterEvent = function() end
    f.SetScript = function(self, name, fn) self.scripts[name] = fn end
    f.Show = function() end
    f.Hide = function() end
    frames[#frames + 1] = f
    return f
end
_G.SlashCmdList = {}
_G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
_G.debugprofilestop = function() return 0 end
_G.print = function() end

-- Player and API stubs
local raceId, classFile = 1, "WARRIOR"
_G.UnitLevel = function() return 42 end
_G.UnitFactionGroup = function() return "Alliance" end
_G.UnitRace = function() return "Human", "Human", raceId end
_G.UnitClass = function() return "Warrior", classFile end

local completedList = { 100, 101 }
local logEntries = {
    { title = "Elwynn Forest", isHeader = true },
    { title = "Active One", questID = 200, level = 10 },
    { title = "Ready One", questID = 201, level = 11 },
    { title = "Hidden One", questID = 202, level = 12, isHidden = true },
}
local readyIds = { [201] = true }
_G.C_QuestLog = {
    GetAllCompletedQuestIDs = function() return completedList end,
    GetNumQuestLogEntries = function() return #logEntries, 3 end,
    GetInfo = function(i) return logEntries[i] end,
    IsComplete = function(id) return readyIds[id] or false end,
}

local ns = {}
local function load(file) assert(loadfile(file))("QuestieDBTree", ns) end
load("Core.lua"); load("State.lua")

ns.lib = {
    Enum = {
        raceMaskById = { [1] = 1, [2] = 2, [95] = 4294967296 },
        classKeys = { WARRIOR = 1, DEATH_KNIGHT = 32, DRUID = 1024, ALL_CLASSES = 1503 },
    },
}
local S = ns.STATUS

-- HasFlag is safe above 32 bits
local SKY = 4294967296
check(ns.HasFlag(SKY + 1, SKY), "bit 32 detected in a wide mask")
check(ns.HasFlag(SKY + 1, 1), "low bit detected in a wide mask")
check(not ns.HasFlag(SKY, 1), "low bit absent from a wide-only mask")
check(not ns.HasFlag(1, SKY), "wide bit absent from a low-only mask")
check(not ns.HasFlag(nil, 1) and not ns.HasFlag(5, 0), "nil mask / zero flag are false")

-- Player refresh
ns:RefreshPlayer()
local p = ns.player
check(p.level == 42 and p.faction == "Alliance", "level and faction read")
check(p.raceMask == 1, "race mask from race id")
check(p.classMask == 1, "class mask from class file")
classFile = "DEATHKNIGHT"
ns:RefreshPlayer()
check(p.classMask == 32, "DEATHKNIGHT matches DEATH_KNIGHT key")
raceId = 95
ns:RefreshPlayer()
check(p.raceMask == SKY, "Skyborne race id maps to the >32-bit mask")
raceId = 999
ns:RefreshPlayer()
check(p.raceMask == 0, "unknown race id leaves the mask unknown")

-- Quest state
ns:RefreshQuestState()
check(p.completed[100] and p.completed[101] and not p.completed[102], "completed set read")
check(p.inLog[200] and p.inLog[201] and p.inLog[202], "all non-header log quests marked in log")
check(p.complete[201] and not p.complete[200], "turn-in ready quests tracked")
check(#p.log == 3 and p.log[1].header and p.log[2].id == 200 and p.log[3].complete,
    "log keeps header + visible quests in order, hidden skipped")

-- Fallback when the bulk call is missing
local bulk = C_QuestLog.GetAllCompletedQuestIDs
C_QuestLog.GetAllCompletedQuestIDs = nil
C_QuestLog.IsQuestFlaggedCompleted = function(id) return id == 7 end
ns.Data = { ids = { 5, 7, 9 }, nodes = {} }
ns:RefreshQuestState()
check(p.completed[7] and not p.completed[5] and not p.completed[100], "per-quest fallback used without the bulk API")
C_QuestLog.GetAllCompletedQuestIDs = bulk
ns:RefreshQuestState()

-- Eligibility
raceId, classFile = 1, "WARRIOR"
ns:RefreshPlayer()
check(ns:IsEligible({ id = 1, races = 0, classes = 0 }), "no restrictions is eligible")
check(ns:IsEligible({ id = 1, races = 1 + 2, classes = 0 }), "race in mask is eligible")
check(not ns:IsEligible({ id = 1, races = 2, classes = 0 }), "race not in mask is ineligible")
check(not ns:IsEligible({ id = 1, races = 0, classes = 1024 }), "class not in mask is ineligible")
check(ns:IsEligible({ id = 1, races = 0, classes = 1 + 4 }), "class in mask is eligible")
raceId = 95; ns:RefreshPlayer()
check(ns:IsEligible({ id = 1, races = SKY + 1, classes = 0 }), "Skyborne in a wide mask is eligible")
check(not ns:IsEligible({ id = 1, races = 1 + 2, classes = 0 }), "Skyborne not in a low-only mask is ineligible")
raceId, classFile = 999, "SOMETHING"; ns:RefreshPlayer()
check(ns:IsEligible({ id = 1, races = 2, classes = 1024 }), "unknown race/class never rules a quest out")
raceId, classFile = 1, "WARRIOR"; ns:RefreshPlayer()

-- Prerequisites
check(ns:PrereqsMet({ id = 1 }), "no prerequisites is met")
check(ns:PrereqsMet({ id = 1, preGroup = { 100, 101 } }), "all of group completed")
check(not ns:PrereqsMet({ id = 1, preGroup = { 100, 555 } }), "one of group missing")
check(ns:PrereqsMet({ id = 1, preSingle = { 555, 101 } }), "any of single completed")
check(not ns:PrereqsMet({ id = 1, preSingle = { 555, 556 } }), "none of single completed")
check(ns:PrereqsMet({ id = 1, parentQuest = 200 }), "parent in the log counts")
check(ns:PrereqsMet({ id = 1, parentQuest = 100 }), "parent completed counts")
check(not ns:PrereqsMet({ id = 1, parentQuest = 555 }), "parent absent blocks")

-- Superseded reasons use Questie's wording
local R = ns.REASON
check(ns:UnobtainableReason({ id = 1, nextInChain = 101 }) == R.LATER_QUEST, "later quest completed")
check(ns:UnobtainableReason({ id = 1, nextInChain = 200 }) == R.LATER_QUEST, "later quest active")
check(ns:UnobtainableReason({ id = 1, crumbFor = 201 }) == R.FOLLOW_UP, "breadcrumb destination in hand")
check(ns:UnobtainableReason({ id = 1, exclusive = { 555, 100 } }) == R.EXCLUSIVE_DONE, "exclusive completed")
check(ns:UnobtainableReason({ id = 1, exclusive = { 200 } }) == R.EXCLUSIVE_LOG, "exclusive in log")
check(ns:UnobtainableReason({ id = 1, nextInChain = 555, exclusive = { 556 } }) == nil, "nothing taken -> still obtainable")
check(R.LATER_QUEST == "Later quest completed or active", "wording matches Questie")

-- Status precedence
check(ns:GetStatus({ id = 100 }) == S.COMPLETED, "completed")
check(ns:GetStatus({ id = 200 }) == S.ACTIVE, "active")
check(ns:GetStatus({ id = 100, races = 2 }) == S.COMPLETED, "completed beats ineligible")
check(ns:GetStatus({ id = 300, races = 2 }) == S.INELIGIBLE, "ineligible")
local st, why = ns:GetStatus({ id = 300, nextInChain = 100, preGroup = { 555 } })
check(st == S.SUPERSEDED and why == R.LATER_QUEST, "superseded beats locked, with reason")
check(ns:GetStatus({ id = 300, preGroup = { 555 } }) == S.LOCKED, "locked")
check(ns:GetStatus({ id = 300, preGroup = { 100 } }) == S.AVAILABLE, "available")
check(ns:GetStatus({ id = 300, races = 2, nextInChain = 100 }) == S.INELIGIBLE, "ineligible beats superseded")

-- CountStatuses
ns.Data = { ids = { 100, 200, 300, 301 }, nodes = {
    [100] = { id = 100 }, [200] = { id = 200 },
    [300] = { id = 300, preGroup = { 555 } }, [301] = { id = 301 } } }
local c = ns:CountStatuses()
check(c[S.COMPLETED] == 1 and c[S.ACTIVE] == 1 and c[S.LOCKED] == 1 and c[S.AVAILABLE] == 1, "counts by status")

-- Colours are frozen separately from the live table
ns.STATUS_COLOR[1][1] = 0.9
check(ns.STATUS_COLOR_DEFAULT[1][1] == 0.22, "default colours survive customisation")

-- Events: bursts are coalesced into one refresh after the debounce
local events
for _, f in ipairs(frames) do
    if f.scripts.OnEvent and f.scripts.OnUpdate then events = f end
end
check(events ~= nil, "state event frame registered")
local notified = 0
ns:OnStateChanged(function() notified = notified + 1 end)

events.scripts.OnEvent(events, "PLAYER_LOGIN")
check(notified == 1, "login refreshes immediately")

events.scripts.OnUpdate(events, 5)
check(notified == 1, "no refresh without a quest event")

events.scripts.OnEvent(events, "QUEST_LOG_UPDATE")
events.scripts.OnEvent(events, "QUEST_ACCEPTED")
events.scripts.OnEvent(events, "QUEST_TURNED_IN")
events.scripts.OnUpdate(events, 0.4)
check(notified == 1, "refresh waits out the debounce")
events.scripts.OnUpdate(events, 0.7)
check(notified == 2, "burst coalesced into a single refresh")
events.scripts.OnUpdate(events, 5)
check(notified == 2, "no repeat refresh once clean")

if failures > 0 then io.stdout:write(failures .. " test(s) failed\n"); os.exit(1) end
io.stdout:write("all state tests passed\n")
