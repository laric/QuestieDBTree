local ADDON_NAME, QDT = ...

-- Shared namespace. Other files receive the same table via `...`.
_G.QuestieDBTree = QDT
QDT.name = ADDON_NAME
QDT.CONTRACT = 6 -- QuestieDB contract version we are written against

local DEFAULTS = {
    dbVersion = 1,
}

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
        QDT:Print("/qdt  - open or close the tree")
    else
        QDT:Toggle()
    end
end
