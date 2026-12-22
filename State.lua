-- QuestieDBTree :: State
-- The player's side of the picture: who they are, what they have finished, what
-- is in the log, and from that the status of every quest node.

local ADDON_NAME, QDT = ...

--------------------------------------------------------------------------------
-- Status model
--------------------------------------------------------------------------------

QDT.STATUS = {
    COMPLETED  = 1,
    ACTIVE     = 2,
    AVAILABLE  = 3,
    LOCKED     = 4,
    INELIGIBLE = 5,
    SUPERSEDED = 6, -- can never be picked up now; effectively done with
}

QDT.STATUS_NAME = {
    [1] = "Completed",
    [2] = "In your quest log",
    [3] = "Available",
    [4] = "Locked (prerequisites unmet)",
    [5] = "Not available to your character",
    [6] = "Unavailable",
}

-- r, g, b for node borders / dots. Superseded is a muted green: it groups with
-- completed at a glance, since you are done with it either way, but stays
-- distinguishable close up.
QDT.STATUS_COLOR = {
    [1] = { 0.22, 0.74, 0.34 },
    [2] = { 1.00, 0.82, 0.16 },
    [3] = { 0.36, 0.66, 1.00 },
    [4] = { 0.46, 0.46, 0.52 },
    [5] = { 0.42, 0.26, 0.28 },
    [6] = { 0.34, 0.55, 0.40 },
}

-- Frozen copies. STATUS_COLOR is mutated in place when a colour is customised,
-- so every existing reference keeps working; this is what "reset" restores.
QDT.STATUS_COLOR_DEFAULT = {}
for status, c in pairs(QDT.STATUS_COLOR) do
    QDT.STATUS_COLOR_DEFAULT[status] = { c[1], c[2], c[3] }
end

-- Same wording Questie uses for unobtainable quests, so the two agree.
QDT.REASON = {
    LATER_QUEST = "Later quest completed or active",
    FOLLOW_UP   = "Follow up quest active or completed",
    EXCLUSIVE_DONE = "Exclusive quest completed",
    EXCLUSIVE_LOG  = "Exclusive quest in quest log",
}

--------------------------------------------------------------------------------
-- Masks
--
-- QuestieDB race masks carry bits above 32 (the Skyborne races), which the
-- client's 32-bit `bit` library silently truncates. Test bits arithmetically.
--------------------------------------------------------------------------------

--- Is the single-bit value `flag` set in `mask`? Safe above 2^32.
function QDT.HasFlag(mask, flag)
    if not mask or not flag or flag <= 0 then return false end
    return math.floor(mask / flag) % 2 == 1
end
local HasFlag = QDT.HasFlag

--------------------------------------------------------------------------------
-- Player
--------------------------------------------------------------------------------

QDT.player = {
    completed = {},
    inLog     = {},
    complete  = {}, -- in the log and ready to turn in
    log       = {}, -- quest log in its in-game order, headers included
    level     = 1,
    raceMask  = 0,  -- 0 when unknown: nothing is then ruled out by race
    classMask = 0,  -- likewise
    faction   = "Alliance",
}

function QDT:RefreshPlayer()
    local p = self.player
    p.level = UnitLevel("player") or 1
    p.faction = UnitFactionGroup("player") or "Alliance"

    local lib = self.lib or self:GetLib()
    local enum = lib and lib.Enum

    -- The third return of UnitRace is the numeric race id, which is what
    -- QuestieDB's raceMaskById is keyed by.
    local _, _, raceId = UnitRace("player")
    p.raceMask = (enum and enum.raceMaskById and raceId and enum.raceMaskById[raceId]) or 0

    -- classKeys names use underscores (DEATH_KNIGHT); the client's class file
    -- does not (DEATHKNIGHT). Compare with the underscores removed.
    p.classMask = 0
    local _, classFile = UnitClass("player")
    if classFile and enum and enum.classKeys then
        for key, value in pairs(enum.classKeys) do
            if key:gsub("_", "") == classFile and value > 0 then
                p.classMask = value
                break
            end
        end
    end
end

function QDT:RefreshQuestState()
    local p = self.player

    -- Completed quests: one call for the lot, with a per-quest fallback.
    wipe(p.completed)
    local done = C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs and C_QuestLog.GetAllCompletedQuestIDs()
    if type(done) == "table" then
        for i = 1, #done do p.completed[done[i]] = true end
    elseif C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted and self.Data then
        local ids = self.Data.ids
        for i = 1, #ids do
            if C_QuestLog.IsQuestFlaggedCompleted(ids[i]) then p.completed[ids[i]] = true end
        end
    end

    -- Quests currently in the log, in the game's own order so the tracker can
    -- reuse its zone headers rather than inventing its own grouping.
    wipe(p.inLog)
    wipe(p.complete)
    wipe(p.log)
    local log = p.log
    local n = C_QuestLog and C_QuestLog.GetNumQuestLogEntries and (C_QuestLog.GetNumQuestLogEntries()) or 0
    for i = 1, n do
        local info = C_QuestLog.GetInfo(i)
        if info then
            if info.isHeader then
                log[#log + 1] = { header = true, title = info.title or "" }
            elseif info.questID and info.questID > 0 then
                local id = info.questID
                p.inLog[id] = true
                local ready = C_QuestLog.IsComplete and C_QuestLog.IsComplete(id) or false
                if ready then p.complete[id] = true end
                if not info.isHidden then
                    log[#log + 1] = {
                        id = id,
                        title = info.title or ("Quest " .. id),
                        level = info.level or 0,
                        complete = ready and true or false,
                    }
                end
            end
        end
    end
end

--------------------------------------------------------------------------------
-- Quest status
--------------------------------------------------------------------------------

--- Are this quest's prerequisites satisfied right now?
function QDT:PrereqsMet(node)
    local p = self.player

    if node.preSingle and #node.preSingle > 0 then
        local any = false
        for i = 1, #node.preSingle do
            if p.completed[node.preSingle[i]] then any = true; break end
        end
        if not any then return false end
    end

    if node.preGroup and #node.preGroup > 0 then
        for i = 1, #node.preGroup do
            if not p.completed[node.preGroup[i]] then return false end
        end
    end

    -- A sub-quest needs its parent in hand, whether still active or finished.
    if node.parentQuest and node.parentQuest > 0 then
        if not (p.inLog[node.parentQuest] or p.completed[node.parentQuest]) then
            return false
        end
    end

    return true
end

--- Does the quest's race restriction allow this character? An unknown race
--- never rules a quest out.
function QDT:RaceEligible(node)
    local p = self.player
    if node.races and node.races > 0 and p.raceMask > 0 then
        return HasFlag(node.races, p.raceMask)
    end
    return true
end

--- Likewise for the class restriction.
function QDT:ClassEligible(node)
    local p = self.player
    if node.classes and node.classes > 0 and p.classMask > 0 then
        return HasFlag(node.classes, p.classMask)
    end
    return true
end

--- Can this character ever pick the quest up (race / class gate)?
function QDT:IsEligible(node)
    return self:RaceEligible(node) and self:ClassEligible(node)
end

--- Why this quest can never be picked up any more, or nil if it still can.
function QDT:UnobtainableReason(node)
    local p = self.player
    local R = self.REASON
    local function taken(id)
        return id and id > 0 and (p.completed[id] or p.inLog[id]) and true or false
    end

    -- Taking or finishing the next link closes off this one for good.
    if taken(node.nextInChain) then return R.LATER_QUEST end

    -- A breadcrumb is pointless once the quest it leads to is in hand.
    if taken(node.crumbFor) then return R.FOLLOW_UP end

    if node.exclusive then
        for i = 1, #node.exclusive do
            local other = node.exclusive[i]
            if other and other > 0 then
                if p.completed[other] then return R.EXCLUSIVE_DONE end
                if p.inLog[other] then return R.EXCLUSIVE_LOG end
            end
        end
    end

    return nil
end

--- Returns the status, plus the reason string when that status is SUPERSEDED.
function QDT:GetStatus(node)
    local p = self.player
    local S = self.STATUS
    if p.completed[node.id] then return S.COMPLETED end
    if p.inLog[node.id] then return S.ACTIVE end
    if not self:IsEligible(node) then return S.INELIGIBLE end

    local reason = self:UnobtainableReason(node)
    if reason then return S.SUPERSEDED, reason end

    if not self:PrereqsMet(node) then return S.LOCKED end
    return S.AVAILABLE
end

--- Tally statuses across the whole graph. Returns { [status] = count }.
function QDT:CountStatuses()
    local counts = { 0, 0, 0, 0, 0, 0 }
    local nodes, ids = self.Data.nodes, self.Data.ids
    for i = 1, #ids do
        local s = self:GetStatus(nodes[ids[i]])
        counts[s] = counts[s] + 1
    end
    return counts
end

--------------------------------------------------------------------------------
-- Change notification
--------------------------------------------------------------------------------

local listeners = {}

--- `fn()` runs after the player's state has been re-read.
function QDT:OnStateChanged(fn)
    listeners[#listeners + 1] = fn
end

local function refreshAll()
    QDT:RefreshPlayer()
    QDT:RefreshQuestState()
    for i = 1, #listeners do listeners[i]() end
end

--------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("QUEST_LOG_UPDATE")
events:RegisterEvent("QUEST_TURNED_IN")
events:RegisterEvent("QUEST_ACCEPTED")
events:RegisterEvent("QUEST_REMOVED")

local DEBOUNCE = 1.0 -- quest events arrive in bursts; coalesce them
local dirty, waited = false, 0

events:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" then
        if not QDT:CheckContract() then
            -- Without the database there is nothing to keep up to date.
            events:UnregisterAllEvents()
            events:SetScript("OnUpdate", nil)
            return
        end
        refreshAll()
    else
        dirty = true
    end
end)

events:SetScript("OnUpdate", function(_, elapsed)
    if not dirty then return end
    waited = waited + elapsed
    if waited < DEBOUNCE then return end
    waited, dirty = 0, false
    refreshAll()
end)
