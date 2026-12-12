local ADDON_NAME, QDT = ...

-- Shared namespace. Other files receive the same table via `...`.
_G.QuestieDBTree = QDT
QDT.name = ADDON_NAME
QDT.CONTRACT = 6 -- QuestieDB contract version we are written against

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

local DEFAULTS = {
    dbVersion = 1,
}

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

local function applyDefaults(db, defaults)
    for k, v in pairs(defaults) do
        if db[k] == nil then
            db[k] = v
        end
    end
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
    return lib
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
    -- The tree window arrives in a later milestone.
    local n, err = self:QuestCount()
    if n then
        self:Print(("QuestieDB ready, %d quests known. The tree window is not built yet."):format(n))
    else
        self:Print(err)
    end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:SetScript("OnEvent", function(_, event, name)
    if event == "ADDON_LOADED" and name == ADDON_NAME then
        _G.QuestieDBTreeDB = _G.QuestieDBTreeDB or {}
        applyDefaults(_G.QuestieDBTreeDB, DEFAULTS)
        QDT.db = _G.QuestieDBTreeDB
        frame:UnregisterEvent("ADDON_LOADED")
    end
end)

SLASH_QUESTIEDBTREE1 = "/qdt"
SLASH_QUESTIEDBTREE2 = "/questietree"
SlashCmdList["QUESTIEDBTREE"] = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    if msg == "help" then
        QDT:Print("/qdt        - open or close the tree")
        QDT:Print("/qdt build  - rebuild the quest graph and print its size")
        QDT:Print("/qdt status - count quests by status for this character")
    elseif msg == "build" then
        QDT:DebugBuild()
    elseif msg == "status" then
        QDT:DebugStatus()
    else
        QDT:Toggle()
    end
end
