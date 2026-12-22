-- Smoke test: loads the whole addon against a permissive widget stub and drives
-- the window through create, open, build, zoom, search and select. It cannot
-- judge looks; it catches nil calls, typos and broken wiring.
-- Run from the addon root: lua5.1 tests/test_ui_smoke.lua
local failures = 0
local function check(cond, msg)
    if not cond then failures = failures + 1; io.stdout:write("FAIL: " .. msg .. "\n") end
end

local NUMERIC = { Width = 400, Height = 300, Left = 0, Right = 400, Top = 300, Bottom = 0,
    Scale = 1, EffectiveScale = 1, FrameLevel = 5, Alpha = 1, StringWidth = 60, StringHeight = 12,
    VerticalScroll = 0, HorizontalScroll = 0, Value = 0, NumLines = 1, TextHeight = 12 }

local shown = {}
local function newObject(kind)
    local obj = { __kind = kind, __scripts = {}, __text = "", __shown = true }
    return setmetatable(obj, { __index = function(self, key)
        if type(key) ~= "string" then return nil end
        -- Widget methods are CapitalCase; lowercase keys are the addon's own fields.
        if key:match("^%l") or key:match("^__") then return nil end
        if key == "GetText" then return function(s) return s.__text end end
        if key == "SetText" then return function(s, t) s.__text = t or "" end end
        if key == "SetScript" then return function(s, n, fn) s.__scripts[n] = fn end end
        if key == "GetScript" then return function(s, n) return s.__scripts[n] end end
        if key == "HookScript" then return function(s, n, fn) s.__scripts["hook" .. n] = fn end end
        if key == "IsShown" or key == "IsVisible" then return function(s) return s.__shown end end
        if key == "Show" then return function(s) s.__shown = true end end
        if key == "Hide" then return function(s) s.__shown = false end end
        if key == "GetName" then return function() return nil end end
        if key == "GetParent" then return function(s) return s end end
        if key == "GetFont" then return function() return "Fonts\\\\FRIZQT__.TTF", 12, "" end end
        if key == "GetPoint" then return function() return "TOPLEFT", nil, "TOPLEFT", 0, 0 end end
        if key == "GetCenter" then return function() return 200, 150 end end
        if key == "GetRect" then return function() return 0, 0, 400, 300 end end
        if key == "GetBounds" then return function() return 0, 0, 400, 300 end end
        if key == "GetChecked" then return function(s) return s.__checked end end
        if key == "SetChecked" then return function(s, v) s.__checked = v end end
        if key == "GetNumber" then return function(s) return tonumber(s.__text) or 0 end end
        if key == "CreateTexture" or key == "CreateFontString" or key == "CreateLine"
            or key == "CreateAnimationGroup" or key == "CreateAnimation" or key == "CreateMaskTexture" then
            return function(s) return newObject(key) end
        end
        for name, val in pairs(NUMERIC) do
            if key == "Get" .. name then return function() return val end end
        end
        if key:match("^Get") and key:match("RGB") then return function() return 1, 1, 1 end end
        if key:match("^Is") or key:match("^Has") then return function() return false end end
        local fn = function(s, ...) return s end
        rawset(self, key, fn)
        return fn
    end })
end

_G.CreateFrame = function(kind, name, parent, template)
    local f = newObject(kind)
    if name then _G[name] = f end
    return f
end
_G.LibStub = setmetatable({}, { __call = function(_, name)
    return { NewDataObject = function(_, n, obj) return obj end }
end, __index = function() return function(_, name)
    return { NewDataObject = function(_, n, obj) return obj end }
end end })
_G.UIParent = newObject("Frame")
_G.GameTooltip = newObject("GameTooltip")
_G.GameFontNormal = newObject("Font")
_G.WorldMapFrame = newObject("Frame"); WorldMapFrame.__shown = false
WorldMapFrame.ScrollContainer = newObject("Frame"); WorldMapFrame.ScrollContainer.Child = newObject("Frame")
_G.ColorPickerFrame = newObject("Frame")
_G.UISpecialFrames = {}
_G.tinsert = table.insert
_G.SlashCmdList = {}
_G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
_G.debugprofilestop = function() return 0 end
_G.GetCursorPosition = function() return 200, 150 end
_G.GetTime = function() return 0 end
local timers = {}
_G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
local function runTimers()
    local due = timers
    timers = {}
    for _, fn in ipairs(due) do fn() end
end
local publish -- the addon's corrections listener
_G.C_Map = { GetAreaInfo = function(id) return "Area " .. id end }
_G.GetRealZoneText = function() return "Area 12" end
_G.ShowUIPanel = function(f) f.__shown = true end
_G.IsShiftKeyDown = function() return false end
_G.IsControlKeyDown = function() return false end
_G.print = function() end
_G.bit = { band = function(a, b)
    local r, v = 0, 1
    while a > 0 and b > 0 do
        if a % 2 == 1 and b % 2 == 1 then r = r + v end
        a, b, v = math.floor(a / 2), math.floor(b / 2), v * 2
    end
    return r
end }

_G.UnitLevel = function() return 20 end
_G.UnitFactionGroup = function() return "Alliance" end
_G.UnitRace = function() return "Human", "Human", 1 end
_G.UnitClass = function() return "Warrior", "WARRIOR" end
_G.C_QuestLog = {
    GetAllCompletedQuestIDs = function() return { 1 } end,
    GetNumQuestLogEntries = function() return 2, 1 end,
    GetInfo = function(i)
        if i == 1 then return { title = "Elwynn Forest", isHeader = true } end
        return { title = "A2", questID = 2, level = 6 }
    end,
    IsComplete = function() return false end,
}

-- Quest fixture: a chain, a child, a lone quest and a profession pair.
local Q = {
    [1] = { name = "A1", zoneOrSort = 12, questLevel = 5, startedBy = { { 100 } } },
    [2] = { name = "A2", zoneOrSort = 12, questLevel = 6, preQuestGroup = { 1 }, childQuests = { 4 } },
    [3] = { name = "A3", zoneOrSort = 12, questLevel = 7, preQuestSingle = { 2 } },
    [4] = { name = "A4", zoneOrSort = 12, questLevel = 6, parentQuest = 2 },
    [10] = { name = "Lone", zoneOrSort = 12, questLevel = 3 },
    [30] = { name = "Alch1", zoneOrSort = -181, questLevel = 10 },
    [31] = { name = "Alch2", zoneOrSort = -181, questLevel = 11, preQuestGroup = { 30 } },
}
local idList = {}
for id in pairs(Q) do idList[#idList + 1] = id end
_G.GetLibQuestieDB = function()
    return {
        RegisterCorrectionsChangedCallback = function(_, fn) publish = fn end,
        Enum = { sortKeys = { ALCHEMY = -181 }, raceMaskById = { [1] = 1 }, classKeys = { WARRIOR = 1 } },
        Support = { Get = function() return { private = { areaIdToUiMapId = { [12] = 37 } } } end },
        Quest = {
            GetAllIds = function() return idList end,
            GetAll = function(id, keys)
                local q = Q[id]; if not q then return nil end
                local v = { n = #keys }
                for i, k in ipairs(keys) do v[i] = q[k] end
                return v
            end,
        },
        Npc = { name = function() return "Marshal Dughan" end, subName = function() return "Marshal" end,
                spawns = function() return { [12] = { { 40, 60 }, { 42, 62 } } } end },
        Object = { name = function() end, spawns = function() end },
        Item = { name = function() end },
    }
end

-- Run queued tasks synchronously.
local ns = {}
local function load(file)
    local chunk, err = loadfile(file)
    assert(chunk, err)
    chunk("QuestieDBTree", ns)
end

local function try(label, fn, ...)
    local ok, err = pcall(fn, ...)
    check(ok, label .. ": " .. tostring(err))
    return ok
end

for _, f in ipairs({ "Core", "Data", "State", "Layout", "Map", "UI", "Menu", "Panel", "Broker" }) do
    try("load " .. f, load, f .. ".lua")
end
ns.RunTask = function(self, fn, onProgress, onDone, onError)
    local co = coroutine.create(fn)
    while true do
        local ok, a, b = coroutine.resume(co)
        if not ok then if onError then onError(a) end error(a) end
        if coroutine.status(co) == "dead" then break end
        if onProgress then onProgress(a, b) end
    end
    if onDone then onDone() end
end

try("InitDB", ns.InitDB, ns)
ns.lib = nil
local UI, Panel = ns.UI, ns.Panel
check(UI and Panel and ns.Layout and ns.Map and ns.broker, "all modules registered")

try("UI:Create", UI.Create, UI)
check(UI.frame ~= nil, "window frame created")
check(ns.db.zoneFilter == 0, "starts unfiltered before the first open")
try("UI:Show builds and draws", UI.Show, UI)
check(ns.db.zoneFilter == 12, "first open filters to the current zone (got " .. tostring(ns.db.zoneFilter) .. ")")
check(ns.Layout.visible[1] and not ns.Layout.visible[30], "only the current zone's quests are laid out")
check(ns.Data.ready and ns.Layout.ready, "graph and layout built through the window")
check(UI.frame.__shown, "window is shown")

try("UpdateView", UI.UpdateView, UI, true)
check((UI.visibleCount or 0) > 0, "nodes were drawn (visibleCount=" .. tostring(UI.visibleCount) .. ")")
try("zoom in", UI.ZoomAt, UI, 1.18, 200, 150)
try("zoom out", UI.ZoomAt, UI, 1 / 1.18, 200, 150)
try("FitToView", UI.FitToView, UI)
try("Select", UI.Select, UI, 2)
check(UI.selected == 2, "selecting a quest records it")
try("Select none", UI.Select, UI, nil)
try("RefreshStatuses", UI.RefreshStatuses, UI)
try("RunSearch", Panel.RunSearch, Panel, "a2")
try("StepMatch", Panel.StepMatch, Panel, 1)
try("ShowQuest", Panel.ShowQuest, Panel, 1)
try("RefreshZones", Panel.RefreshZones, Panel)
try("RefreshTracker", Panel.RefreshTracker, Panel)
try("UpdateStatus", Panel.UpdateStatus, Panel)
try("RefreshLegend", Panel.RefreshLegend, Panel)
try("OpenColorPicker", Panel.OpenColorPicker, Panel, ns.STATUS.AVAILABLE)
try("CenterOn", UI.CenterOn, UI, 3, 0.7)
try("OpenAndFind", UI.OpenAndFind, UI, "Alch")
-- Search lists the selected zone and all zones separately
ns.db.zoneFilter = 12
try("zone filter", UI.RebuildLayout, UI)
try("search two scopes", Panel.RunSearch, Panel, "al")
check(#Panel.matches == 0 and #Panel.allMatches == 2,
    "other zones' quests are only in the all-zones list")
check(Panel.results.__shown, "the result list opens")
try("search in zone", Panel.RunSearch, Panel, "a2")
check(#Panel.matches == 1 and #Panel.allMatches == 1, "a zone quest is in both lists")
check(Panel.zoneResults.rows[1].questId == 2 and Panel.allResults.rows[1].questId == 2,
    "both columns list it")
Panel.search:SetText("alch1")
try("search elsewhere", Panel.RunSearch, Panel, "alch1")
local row = Panel.allResults.rows[1]
try("pick a result from another zone", row.__scripts.OnClick, row, "LeftButton")
check(ns.db.zoneFilter == -181 and UI.selected == 30, "picking it switches zone and selects it")
check(not Panel.results.__shown, "picking closes the list")
check(#Panel.matches == 1, "the search follows the new zone")
ns.db.zoneFilter = 12
try("zone filter", UI.RebuildLayout, UI)
try("search elsewhere", Panel.RunSearch, Panel, "alch")
try("Enter with no zone match", Panel.StepMatch, Panel, 1)
check(ns.db.zoneFilter == -181, "Enter goes to the best match in another zone")
try("clear search", Panel.RunSearch, Panel, "")
check(not Panel.results.__shown, "clearing the search closes the list")
-- The choice sticks: later opens leave the player's filter alone
ns.db.zoneFilter = 0
try("UI:Hide", UI.Hide, UI)
try("UI:Show again", UI.Show, UI)
check(ns.db.zoneFilter == 0, "a later open does not re-apply the current zone")
try("UI:Hide", UI.Hide, UI)
try("UI:Toggle", UI.Toggle, UI)

-- Right-click menu and the Wowhead link box
local entries = {}
_G.MenuUtil = { CreateContextMenu = function(owner, generator)
    entries = {}
    generator(owner, {
        CreateTitle = function(_, text) entries.title = text end,
        CreateButton = function(_, text, fn) entries[text] = fn end,
    })
end }
try("Menu:Open", ns.Menu.Open, ns.Menu, 2, "A2")
check(entries.title == "A2", "menu is titled with the quest name")
try("copy link", entries["Copy Wowhead link"])
check(ns.Menu.linkBox.__shown, "link box is shown")
check(ns.Menu.linkBox.edit.__text == "https://www.wowhead.com/forever/quest=2",
    "link box holds the quest's Wowhead URL")

try("expand tracker", Panel.SetTrackerCollapsed, Panel, false)
local tracked
for _, row in ipairs(Panel.trackerRows.active) do
    if row.questId == 2 then tracked = row end
end
UI:Select(nil)
entries = {}
try("tracker right-click", tracked.__scripts.OnClick, tracked, "RightButton")
check(entries.title == "A2" and UI.selected == nil, "right-click opens the menu without selecting")

-- Givers and the map
local givers = ns.Data:QuestGivers(ns.Data.nodes[1])
check(#givers == 1 and givers[1].name == "Marshal Dughan" and givers[1].locations[1].areaId == 12,
    "quest giver resolved with a location")
check(ns.Map:UiMapId(12) == 37 and ns.Map:UiMapId(999) == nil, "area id maps to a ui map id")
try("Map:Goto", ns.Map.Goto, ns.Map, 12, 40, 60, "Alpha", "Elwynn")

-- Slash commands and broker
try("slash toggle", SlashCmdList["QUESTIEDBTREE"], "")
try("slash find", SlashCmdList["QUESTIEDBTREE"], "A3")
try("slash help", SlashCmdList["QUESTIEDBTREE"], "help")
try("slash status", SlashCmdList["QUESTIEDBTREE"], "status")
try("slash rebuild", SlashCmdList["QUESTIEDBTREE"], "rebuild")
try("broker click", ns.broker.OnClick, ns.broker, "LeftButton")
try("broker tooltip", ns.broker.OnTooltipShow, newObject("GameTooltip"))

-- Corrections published by QuestieDB or another addon
ns.db.zoneFilter = 0
try("show for corrections", UI.Show, UI)
try("rebuild all zones", UI.RebuildLayout, UI)
UI:Select(2)
check(publish ~= nil, "subscribed to correction changes")
Q[2].name = "A2 corrected"
timers = {}
try("publish quest change", publish, { Quest = true })
try("publish again", publish, { Npc = true })
check(ns.Data.nodes[2].name == "A2", "nothing is re-read inside the callback")
check(#timers == 1, "a burst of publications queues one reload")
try("run reload", runTimers)
check(ns.Data.nodes[2].name == "A2 corrected", "graph rebuilt with the corrected quest")
check(UI.selected == 2, "the selection survives the rebuild")
local node = ns.Data.nodes[1]
ns.Data:QuestGivers(node)
try("publish npc change", publish, { Npc = true })
try("run reload", runTimers)
check(ns.Data.nodes[1] == node, "an NPC change keeps the graph")

if failures > 0 then io.stdout:write(failures .. " check(s) failed\n"); os.exit(1) end
io.stdout:write("all ui smoke tests passed\n")
