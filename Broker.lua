local ADDON_NAME, QDT = ...

-- LibDataBroker launcher, shown by Bazooka, Titan Panel and other display addons.
local LDB = LibStub and LibStub:GetLibrary("LibDataBroker-1.1", true)
if not LDB then
    return
end

local broker = LDB:NewDataObject("QuestieDBTree", {
    type = "launcher",
    label = "QuestieDB Tree",
    text = "Quest Tree",
    icon = "Interface\\GossipFrame\\AvailableQuestIcon",
    OnClick = function(_, button)
        if button == "LeftButton" then
            QDT:Toggle()
        elseif button == "RightButton" and QDT.UI and QDT.UI.Select then
            QDT.UI:Select(nil) -- clear the traced chain
        end
    end,
    OnTooltipShow = function(tooltip)
        tooltip:AddLine("QuestieDB Tree")
        local n = QDT:QuestCount()
        if n then
            tooltip:AddLine(("%d quests in QuestieDB"):format(n), 1, 1, 1)
        else
            tooltip:AddLine("QuestieDB unavailable", 1, 0.3, 0.3)
        end
        tooltip:AddLine("|cffffff00Left-click|r to open the tree", 0.8, 0.8, 0.8)
        tooltip:AddLine("|cffffff00Right-click|r to clear the traced chain", 0.8, 0.8, 0.8)
    end,
})

QDT.broker = broker

-- Show how many quests are in the log. Cheap, and works before the graph exists.
QDT:OnStateChanged(function()
    local n = 0
    for _ in pairs(QDT.player.inLog) do n = n + 1 end
    broker.text = ("%d in log"):format(n)
end)
