local ADDON_NAME, QDT = ...

-- Shared namespace. Other files receive the same table via `...`.
_G.QuestieDBTree = QDT
QDT.name = ADDON_NAME
QDT.CONTRACT = 7 -- QuestieDB contract version we are written against

-- Edge kinds. Lower number wins when two kinds describe the same pair.
QDT.EDGE = {
    REQUIRED   = 1, -- preQuestGroup: every listed quest must be done
    ONEOF      = 2, -- preQuestSingle: any one of the listed quests
    CHILD      = 3, -- parentQuest / childQuests: sub-quest of an active quest
    BREADCRUMB = 4, -- breadcrumbForQuestId: optional lead-in
    CHAIN      = 5, -- nextQuestInChain: implied successor
    EXCLUSIVE  = 6, -- exclusiveTo: taking one locks the others out
}

QDT.EDGE_NAME = {
    [1] = "Requires (all)",
    [2] = "Requires (any)",
    [3] = "Sub-quest of",
    [4] = "Breadcrumb to",
    [5] = "Continues into",
    [6] = "Locks out",
}

QDT.EDGE_COLOR = {
    [1] = { 0.62, 0.62, 0.70 },
    [2] = { 0.55, 0.70, 0.55 },
    [3] = { 0.70, 0.58, 0.85 },
    [4] = { 0.50, 0.50, 0.58 },
    [5] = { 0.62, 0.62, 0.70 },
    [6] = { 0.85, 0.35, 0.35 },
}

-- Layout metrics, in world units (1 world unit == 1 screen pixel at zoom 1.0)
QDT.M = {
    NODE_W       = 148,
    NODE_H       = 44,
    LAYER_DX     = 208,  -- horizontal pitch between prerequisite layers
    ROW_DY       = 58,   -- vertical pitch between sibling rows
    ZONE_PAD     = 80,   -- padding inside a zone block
    ZONE_HEADER  = 64,   -- room above a zone's contents for its title
    ZONE_GAP     = 240,  -- gap between zone blocks
    CLUSTER_GAP  = 64,   -- gap between chains inside a zone
    -- Room above a section's zones for its heading. The heading is drawn at a
    -- fixed size on screen, so this is a slice of the canvas width rather than
    -- an absolute distance (see UI:UpdateZoneLabels).
    SECTION_HEAD_RATIO = 0.05,
    SECTION_HEAD_MIN   = 140,
    SECTION_GAP        = 260, -- gap between the Questing and Skilling sections
}

-- Zoom levels at which the renderer changes what it draws. Below NODES every
-- quest is a dot, which keeps "scroll all the way out" affordable.
QDT.LOD = {
    LABELS = 0.60, -- >= this: quest titles are legible, so draw them
    NODES  = 0.30, -- >= this: node plaques instead of dots
    EDGES  = 0.15, -- >= this: connector lines
}

-- Zooming out stops once the whole tree fits the viewport. MIN_ZOOM is only a
-- hard floor for before the layout size is known.
QDT.MIN_ZOOM, QDT.MAX_ZOOM = 0.008, 1.60
QDT.FIT_MARGIN = 0.97 -- breathing room left around the tree at full zoom-out

local function maxPlayerLevel()
    local f = _G.GetMaxLevelForLatestExpansion
    return (f and f()) or 90
end

QDT.MaxLevel = maxPlayerLevel()

local DEFAULTS = {
    filterRace       = true,  -- only quests my race can pick up
    filterClass      = true,  -- only quests my class can pick up
    hideCompleted    = false,
    hideDaily        = false,
    showBreadcrumbs  = false, -- optional lead-in quests clutter the chains
    showExclusive    = false, -- red "these choices lock each other out" links
    minLevel         = 1,
    maxLevel         = QDT.MaxLevel,
    zoneFilter       = 0,     -- 0 == all zones
    startInCurrentZone = true, -- first open of a session filters to where you are
    trackerCollapsed = true,  -- left-hand quest log panel starts out of the way
    zoom             = 0.5,
    windowWidth      = 1180,
    windowHeight     = 760,
}

local DB_VERSION = 2

-- The settings that make up the "what do I see" filter set.
local FILTER_KEYS = {
    "filterRace", "filterClass", "hideCompleted", "hideDaily",
    "showBreadcrumbs", "showExclusive", "minLevel", "maxLevel",
}

function QDT:InitDB()
    _G.QuestieDBTreeDB = _G.QuestieDBTreeDB or {}
    local db = _G.QuestieDBTreeDB
    -- Version 2 changed the filter defaults (breadcrumbs and exclusive links
    -- off). Reset the filters once so saved settings match; after the stamp,
    -- whatever the player chooses is left alone.
    if (db.dbVersion or 1) < 2 then
        for _, key in ipairs(FILTER_KEYS) do db[key] = nil end
    end
    db.dbVersion = DB_VERSION

    for k, v in pairs(DEFAULTS) do
        if db[k] == nil then db[k] = v end
    end

    -- Not in DEFAULTS: a table there would be shared by reference and the
    -- player's choices would end up written back into the defaults.
    db.statusColors = db.statusColors or {}

    self.db = db
    self:ApplyStatusColors()
end

--------------------------------------------------------------------------------
-- Status colours
--------------------------------------------------------------------------------

--- Rebuild the live colour table from the defaults plus any saved overrides.
function QDT:ApplyStatusColors()
    local saved = self.db and self.db.statusColors
    for status, base in pairs(self.STATUS_COLOR_DEFAULT) do
        local live = self.STATUS_COLOR[status]
        local override = saved and saved[status]
        if type(override) == "table" and #override >= 3 then
            live[1], live[2], live[3] = override[1], override[2], override[3]
        else
            live[1], live[2], live[3] = base[1], base[2], base[3]
        end
    end
end

function QDT:SetStatusColor(status, r, g, b)
    if not self.STATUS_COLOR_DEFAULT[status] or not self.db then return end
    self.db.statusColors[status] = { r, g, b }
    self:ApplyStatusColors()
end

function QDT:ResetStatusColor(status)
    if not self.db then return end
    self.db.statusColors[status] = nil
    self:ApplyStatusColors()
end

--------------------------------------------------------------------------------
-- Small shared helpers
--------------------------------------------------------------------------------

function QDT.Truncate(text, maxLen)
    if #text <= maxLen then return text end
    return text:sub(1, maxLen - 3) .. "..."
end

function QDT.QuestLink(id, name, level)
    return ("|cffffff00|Hquest:%d:%d|h[%s]|h|r"):format(id, level or 0, name or ("Quest " .. id))
end

--------------------------------------------------------------------------------
-- Cooperative task runner
--
-- Reading and laying out ~10k quests in one frame trips the "script ran too
-- long" watchdog, so the work runs in a coroutine given a time slice per frame.
--------------------------------------------------------------------------------

local BUDGET_MS = 12
local queue = {}
local runner = CreateFrame("Frame")
runner:Hide()

runner:SetScript("OnUpdate", function(self)
    local job = queue[1]
    if not job then
        self:Hide()
        return
    end
    local start = debugprofilestop()
    while debugprofilestop() - start < BUDGET_MS do
        local ok, progress, label = coroutine.resume(job.co)
        if not ok then
            table.remove(queue, 1)
            QDT:Print("|cffff5555error:|r " .. tostring(progress))
            if job.onError then job.onError(progress) end
            return
        end
        if coroutine.status(job.co) == "dead" then
            table.remove(queue, 1)
            if job.onDone then job.onDone() end
            return
        end
        if progress and job.onProgress then job.onProgress(progress, label) end
    end
end)

--- Run `fn` as a coroutine that yields (progress 0..1, label) periodically.
function QDT:RunTask(fn, onProgress, onDone, onError)
    local job = {
        co = coroutine.create(fn),
        onProgress = onProgress,
        onDone = onDone,
        onError = onError,
    }
    queue[#queue + 1] = job
    runner:Show()
    return job
end

function QDT:Print(...)
    print("|cff66ccffQuestieDBTree:|r", ...)
end

-- Returns the QuestieDB library handle, or nil plus a reason.
function QDT:GetLib()
    if self.lib then
        return self.lib
    end
    if type(_G.GetLibQuestieDB) ~= "function" then
        return nil, "QuestieDB is not loaded."
    end
    local lib, err = _G.GetLibQuestieDB(self.CONTRACT, ADDON_NAME)
    if not lib then
        return nil, err or "QuestieDB refused the contract request."
    end
    self.lib = lib
    -- Other addons can publish corrections after we have read the database.
    if lib.RegisterCorrectionsChangedCallback then
        lib.RegisterCorrectionsChangedCallback(ADDON_NAME, function(changed)
            self:OnCorrectionsChanged(changed)
        end)
    end
    return lib
end

local RELOAD_DELAY = 0.5 -- corrections tend to arrive in bursts
local pending, reloadQueued = {}, false

local function reload()
    local Data, Layout = QDT.Data, QDT.Layout
    -- Wiping the graph under a running build would corrupt it; wait it out.
    if Data.building or (Layout and Layout.building) then
        C_Timer.After(RELOAD_DELAY, reload)
        return
    end
    local changed = pending
    pending, reloadQueued = {}, false
    if QDT.UI then QDT.UI:ReloadData(changed) end
end

--- QuestieDB calls this from inside the publisher's write, so only note what
--- changed and do the work later.
function QDT:OnCorrectionsChanged(changed)
    for datatype in pairs(changed) do pending[datatype] = true end
    if not reloadQueued then
        reloadQueued = true
        C_Timer.After(RELOAD_DELAY, reload)
    end
end

--- Can we run against the installed QuestieDB? Says why in chat when not.
function QDT:CheckContract()
    if self:GetLib() then return true end
    self:Print(("|cffff5555disabled:|r QuestieDB contract %d or newer is needed "
        .. "(QuestieDB 1.1.16 or newer). Please update QuestieDB."):format(self.CONTRACT))
    return false
end

function QDT:QuestCount()
    local lib, err = self:GetLib()
    if not lib then
        return nil, err
    end
    local ids = lib.Quest.GetAllIds()
    return ids and #ids or 0
end

--- Build the graph and report its size. Debug aid until the window exists.
function QDT:DebugBuild()
    local Data = self.Data
    Data:Invalidate()
    Data:Build(nil, function()
        local edges = 0
        for _, node in pairs(Data.nodes) do
            for _ in pairs(node.out) do edges = edges + 1 end
        end
        local zones = 0
        for _ in pairs(Data.zones) do zones = zones + 1 end
        self:Print(("graph built: %d quests, %d links, %d zones/categories"):format(Data.count, edges, zones))
    end, function(err)
        self:Print("|cffff5555build failed:|r " .. tostring(err))
    end)
end

--- Print how many quests sit in each status. Debug aid until the window exists.
function QDT:DebugStatus()
    if not self.Data.ready then
        self:Print("Graph not built yet; run /qdt build first.")
        return
    end
    self:RefreshPlayer()
    self:RefreshQuestState()
    local c = self:CountStatuses()
    local p = self.player
    self:Print(("level %d, race mask %d, class mask %d"):format(p.level, p.raceMask, p.classMask))
    for status = 1, #c do
        self:Print(("  %-32s %d"):format(self.STATUS_NAME[status], c[status]))
    end
end

function QDT:Toggle()
    if not self:CheckContract() then return end
    if not self.UI then
        self:Print("The tree window is not loaded.")
        return
    end
    self.UI:Toggle()
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:SetScript("OnEvent", function(_, event, name)
    if event == "ADDON_LOADED" and name == ADDON_NAME then
        QDT:InitDB()
        frame:UnregisterEvent("ADDON_LOADED")
    end
end)

SLASH_QUESTIEDBTREE1 = "/qdt"
SLASH_QUESTIEDBTREE2 = "/questietree"
SlashCmdList["QUESTIEDBTREE"] = function(msg)
    -- Keep the original case: it is shown back and put in the search box.
    local raw = (msg or ""):match("^%s*(.-)%s*$")
    msg = raw:lower()
    if not QDT:CheckContract() then return end
    if msg == "help" then
        QDT:Print("/qdt              - open or close the tree")
        QDT:Print("/qdt <name or id> - open it and jump to that quest")
        QDT:Print("/qdt rebuild      - discard the cached graph")
        QDT:Print("/qdt build  - rebuild the quest graph and print its size")
        QDT:Print("/qdt status - count quests by status for this character")
    elseif msg == "build" then
        QDT:DebugBuild()
    elseif msg == "status" then
        QDT:DebugStatus()
    elseif msg == "rebuild" or msg == "reload" then
        QDT.Data:Invalidate()
        QDT:Print("Quest graph cleared; it will rebuild on next open.")
    elseif raw ~= "" and QDT.UI then
        QDT.UI:OpenAndFind(raw)
    else
        QDT:Toggle()
    end
end
