-- QuestieDBTree :: Menu
--
-- The right-click menu on a quest, and the box its Wowhead link is copied from.

local ADDON_NAME, QDT = ...

local Menu = {}
QDT.Menu = Menu

local WOWHEAD_QUEST = "https://www.wowhead.com/forever/quest=%d"

function Menu:WowheadURL(questId)
    return WOWHEAD_QUEST:format(questId)
end

--- Addons cannot write to the clipboard, so the link is offered preselected in
--- an edit box for the player to copy with Ctrl+C.
function Menu:CreateLinkBox()
    local f = CreateFrame("Frame", nil, QDT.UI.frame)
    self.linkBox = f
    f:SetSize(380, 84)
    f:SetPoint("CENTER")
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    f:EnableMouse(true)
    f:Hide()

    local border = QDT.UI.Solid(f, "BACKGROUND", 0.30, 0.33, 0.40, 1)
    border:SetPoint("TOPLEFT", -1, 1)
    border:SetPoint("BOTTOMRIGHT", 1, -1)
    QDT.UI.Solid(f, "BORDER", 0.05, 0.055, 0.07, 1):SetAllPoints()

    local hint = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    hint:SetPoint("TOP", 0, -12)
    hint:SetText("Press Ctrl+C to copy, Escape to close")

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetSize(22, 22)
    close:SetPoint("TOPRIGHT", -2, -2)
    close:SetScript("OnClick", function() f:Hide() end)

    local edit = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    f.edit = edit
    edit:SetSize(344, 22)
    edit:SetPoint("BOTTOM", 2, 16)
    edit:SetAutoFocus(false)
    edit:SetScript("OnEscapePressed", function() f:Hide() end)
    edit:SetScript("OnEnterPressed", function() f:Hide() end)
    -- Typing over the link would leave a broken one to copy, so put it back.
    edit:SetScript("OnTextChanged", function(box, userInput)
        if not userInput then return end
        box:SetText(f.url)
        box:HighlightText()
    end)

    f:SetScript("OnHide", function()
        edit:ClearFocus()
        f:Hide() -- stay closed when the main window is reopened
    end)
end

function Menu:ShowLink(questId)
    if not self.linkBox then self:CreateLinkBox() end
    local f = self.linkBox
    f.url = self:WowheadURL(questId)
    f.edit:SetText(f.url)
    f:Show()
    f.edit:SetFocus()
    f.edit:HighlightText()
end

--- Open the context menu for a quest at the cursor. The window owns the menu
--- rather than the clicked widget, because those are pooled and can be redrawn
--- while the menu is open.
function Menu:Open(questId, name)
    GameTooltip:Hide()
    MenuUtil.CreateContextMenu(QDT.UI.frame, function(_, root)
        root:CreateTitle(name or ("Quest " .. questId))
        root:CreateButton("Copy Wowhead link", function() Menu:ShowLink(questId) end)
    end)
end
