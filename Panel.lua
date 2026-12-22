-- QuestieDBTree :: Panel
-- Toolbar (search + zoom), sidebar (filters + quest detail) and status bar.

local ADDON_NAME, QDT = ...

local Panel = {}
QDT.Panel = Panel

local UI
local solid, panel, fontOf

--------------------------------------------------------------------------------
-- Widget helpers
--------------------------------------------------------------------------------

local function label(parent, text, size, r, g, b)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    fs:SetFont(fontOf(size or 11))
    fs:SetText(text)
    fs:SetTextColor(r or 0.75, g or 0.76, b or 0.82)
    return fs
end

local function checkbox(parent, text, getter, setter)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(22, 22)
    cb.label = label(cb, text, 11, 0.82, 0.84, 0.9)
    cb.label:SetPoint("LEFT", cb, "RIGHT", 2, 0)
    cb:SetChecked(getter())
    cb:SetScript("OnClick", function(self)
        setter(self:GetChecked() and true or false)
    end)
    cb.Refresh = function(self) self:SetChecked(getter()) end
    return cb
end

local function button(parent, text, width, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 20)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    if b.GetFontString and b:GetFontString() then
        b:GetFontString():SetFont(fontOf(11))
    end
    return b
end

--- Right-click empties a text box. `onCleared` does the work the box's own
--- OnTextChanged would, since SetText does not fire it on every client.
local function clearOnRightClick(box, onCleared)
    box:SetScript("OnMouseDown", function(self, button)
        if button ~= "RightButton" then return end
        if (self:GetText() or "") == "" then return end
        self:SetText("")
        self:SetFocus()
        if onCleared then onCleared(self) end
    end)
end

local function numberBox(parent, width, getter, setter)
    local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    e:SetSize(width, 18)
    e:SetAutoFocus(false)
    e:SetNumeric(true)
    e:SetMaxLetters(3)
    e:SetFont(fontOf(11))
    e:SetText(tostring(getter()))
    e:SetScript("OnEnterPressed", function(self)
        local v = tonumber(self:GetText()) or getter()
        setter(v)
        self:ClearFocus()
    end)
    e:SetScript("OnEscapePressed", function(self)
        self:SetText(tostring(getter()))
        self:ClearFocus()
    end)
    e.Refresh = function(self) self:SetText(tostring(getter())) end
    return e
end

--------------------------------------------------------------------------------
-- Build
--------------------------------------------------------------------------------

function Panel:Build(ui)
    UI = ui
    solid, panel, fontOf = UI.Solid, UI.Panel, UI.FontOf
    self:BuildToolbar()
    self:BuildTracker()
    self:BuildSidebar()
    self:BuildStatusBar()
end

--------------------------------------------------------------------------------
-- Quest log tracker (left)
--------------------------------------------------------------------------------

local TRACK_ROW_W = 210

function Panel:BuildTracker()
    local tr = UI.tracker

    local toggle = CreateFrame("Button", nil, tr)
    toggle:SetSize(18, 18)
    toggle:SetPoint("TOPLEFT", 3, -3)
    toggle.hl = solid(toggle, "BACKGROUND", 0.25, 0.45, 0.75, 0.45)
    toggle.hl:SetAllPoints()
    toggle.hl:Hide()
    toggle.text = label(toggle, "<", 12, 0.82, 0.84, 0.9)
    toggle.text:SetPoint("CENTER")
    toggle:SetScript("OnEnter", function(self)
        self.hl:Show()
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(QDT.db.trackerCollapsed and "Show your quest log" or "Hide your quest log", 1, 1, 1)
        GameTooltip:Show()
    end)
    toggle:SetScript("OnLeave", function(self) self.hl:Hide() GameTooltip:Hide() end)
    toggle:SetScript("OnClick", function()
        Panel:SetTrackerCollapsed(not QDT.db.trackerCollapsed)
    end)
    self.trackerToggle = toggle

    self.trackerTitle = label(tr, "Quest log", 11, 0.45, 0.65, 0.95)
    self.trackerTitle:SetPoint("LEFT", toggle, "RIGHT", 6, 0)

    local scroll = CreateFrame("ScrollFrame", nil, tr)
    scroll:SetPoint("TOPLEFT", 8, -26)
    scroll:SetPoint("BOTTOMRIGHT", -8, 8)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(TRACK_ROW_W, 10)
    scroll:SetScrollChild(content)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        local maxScroll = math.max(0, content:GetHeight() - self:GetHeight())
        self:SetVerticalScroll(math.max(0, math.min(maxScroll, self:GetVerticalScroll() - delta * 32)))
    end)
    self.trackerScroll = scroll
    self.trackerContent = content
    self.trackerRows = { free = {}, active = {} }

    self:SetTrackerCollapsed(QDT.db.trackerCollapsed)
end

function Panel:SetTrackerCollapsed(collapsed)
    collapsed = collapsed and true or false
    QDT.db.trackerCollapsed = collapsed

    UI.tracker:SetWidth(collapsed and UI.TRACKER_COLLAPSED_W or UI.TRACKER_W)
    self.trackerToggle.text:SetText(collapsed and ">" or "<")
    if collapsed then
        self.trackerTitle:Hide()
        self.trackerScroll:Hide()
    else
        self.trackerTitle:Show()
        self.trackerScroll:Show()
        self:RefreshTracker()
    end
    UI:OnViewportResized()
end

local function trackerRow(parent)
    local row = CreateFrame("Button", nil, parent)
    row:SetWidth(TRACK_ROW_W)
    row.text = row:CreateFontString(nil, "OVERLAY")
    row.text:SetFont(fontOf(11))
    row.text:SetPoint("TOPLEFT", 4, 0)
    row.text:SetWidth(TRACK_ROW_W - 8)
    row.text:SetJustifyH("LEFT")
    row.text:SetJustifyV("TOP")
    if row.text.SetWordWrap then row.text:SetWordWrap(true) end
    row.hl = solid(row, "BACKGROUND", 0.25, 0.45, 0.75, 0.45)
    row.hl:SetAllPoints()
    row.hl:Hide()
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    return row
end

function Panel:RefreshTracker()
    if not self.trackerContent or QDT.db.trackerCollapsed then return end

    local pool = self.trackerRows
    for i = #pool.active, 1, -1 do
        local row = pool.active[i]
        row:Hide()
        row:EnableMouse(false)
        row:SetScript("OnClick", nil)
        row:SetScript("OnEnter", nil)
        row:SetScript("OnLeave", nil)
        row.hl:Hide()
        pool.free[#pool.free + 1] = row
        pool.active[i] = nil
    end

    local y, quests = 0, 0

    local function addRow(text, size, r, g, b, gap)
        local row = table.remove(pool.free) or trackerRow(self.trackerContent)
        pool.active[#pool.active + 1] = row
        row:EnableMouse(false)
        row.text:SetFont(fontOf(size))
        row.text:SetTextColor(r, g, b)
        row.text:SetText(text)
        local h = math.max(row.text:GetStringHeight(), size + 2)
        row:SetHeight(h)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 0, -y)
        row:Show()
        y = y + h + (gap or 2)
        return row
    end

    local log = QDT.player.log
    for i = 1, #log do
        local e = log[i]
        if e.header then
            if i > 1 then y = y + 4 end
            addRow(e.title, 11, 0.55, 0.57, 0.66, 3)
        else
            quests = quests + 1
            local node = QDT.Data.nodes and QDT.Data.nodes[e.id]
            local onCanvas = QDT.Layout.ready and QDT.Layout.visible[e.id] and QDT.Layout.px[e.id]

            local mark = e.complete and "|cff44cc55(done)|r " or ""
            local lvl = e.level > 0 and (" |cff6b7280" .. e.level .. "|r") or ""
            local row = addRow(("   %s%s%s"):format(mark, e.title, lvl), 11, 0.92, 0.82, 0.35, 2)

            if not onCanvas then
                row.text:SetTextColor(0.52, 0.48, 0.34)
            end

            row.questId = e.id
            row.onCanvas = onCanvas and true or false
            row.questTitle = e.title
            row.known = node and true or false
            row:EnableMouse(true)
            row:SetScript("OnEnter", function(self)
                self.hl:Show()
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:AddLine(self.questTitle, 1, 0.86, 0.3)
                if not self.known then
                    GameTooltip:AddLine("Not in the quest database.", 0.9, 0.5, 0.4, true)
                elseif not self.onCanvas then
                    GameTooltip:AddLine("Hidden by your current filters - it will be selected but not centred.",
                        0.8, 0.7, 0.4, true)
                else
                    GameTooltip:AddLine("Click to jump to it in the tree.", 0.5, 0.7, 0.5)
                end
                GameTooltip:Show()
            end)
            row:SetScript("OnLeave", function(self) self.hl:Hide() GameTooltip:Hide() end)
            row:SetScript("OnClick", function(self, button)
                if button == "RightButton" then
                    QDT.Menu:Open(self.questId, self.questTitle)
                    return
                end
                if not self.known then return end
                UI:Select(self.questId)
                if self.onCanvas then UI:CenterOn(self.questId, 0.7) end
            end)
        end
    end

    if quests == 0 then
        addRow("No quests in your log.", 11, 0.5, 0.52, 0.6, 2)
    end

    self.trackerTitle:SetText(("Quest log |cff6b7280(%d)|r"):format(quests))
    self.trackerContent:SetHeight(math.max(1, y))
end

--------------------------------------------------------------------------------
-- Toolbar
--------------------------------------------------------------------------------

function Panel:BuildToolbar()
    local tb = UI.toolbar
    solid(tb, "BACKGROUND", 0.07, 0.08, 0.11, 1):SetAllPoints()

    local search = CreateFrame("EditBox", nil, tb, "InputBoxTemplate")
    search:SetSize(230, 20)
    search:SetPoint("LEFT", 16, 0)
    search:SetAutoFocus(false)
    search:SetFont(fontOf(11))
    self.search = search

    local hint = label(tb, "Search quests by name or ID", 11, 0.4, 0.42, 0.5)
    hint:SetPoint("LEFT", search, "LEFT", 4, 0)
    self.searchHint = hint

    local counter = label(tb, "", 11, 0.6, 0.72, 0.95)
    counter:SetPoint("LEFT", search, "RIGHT", 10, 0)
    self.searchCounter = counter

    local function searchChanged(self)
        if self:GetText() == "" then hint:Show() else hint:Hide() end
        Panel:RunSearch(self:GetText())
    end
    search:SetScript("OnTextChanged", searchChanged)
    clearOnRightClick(search, searchChanged)
    -- Clicking back into the box brings a dismissed result list back.
    search:HookScript("OnMouseDown", function(self, button)
        if button == "LeftButton" then Panel:RunSearch(self:GetText()) end
    end)
    search:SetScript("OnEnterPressed", function() Panel:StepMatch(1) end)
    search:SetScript("OnEscapePressed", function(self)
        self:SetText("")
        self:ClearFocus()
    end)

    local prev = button(tb, "<", 24, function() Panel:StepMatch(-1) end)
    prev:SetPoint("LEFT", counter, "RIGHT", 8, 0)
    local nxt = button(tb, ">", 24, function() Panel:StepMatch(1) end)
    nxt:SetPoint("LEFT", prev, "RIGHT", 2, 0)

    -- Zoom controls, right-aligned
    local fit = button(tb, "Fit all", 60, function() UI:FitToView() end)
    fit:SetPoint("RIGHT", -12, 0)

    local zin = button(tb, "+", 24, function()
        UI:ZoomAt(1.25, UI.viewport:GetWidth() / 2, UI.viewport:GetHeight() / 2)
    end)
    zin:SetPoint("RIGHT", fit, "LEFT", -6, 0)

    local zout = button(tb, "-", 24, function()
        UI:ZoomAt(1 / 1.25, UI.viewport:GetWidth() / 2, UI.viewport:GetHeight() / 2)
    end)
    zout:SetPoint("RIGHT", zin, "LEFT", -2, 0)

    local zoomText = label(tb, "", 11, 0.6, 0.62, 0.7)
    zoomText:SetPoint("RIGHT", zout, "LEFT", -8, 0)
    self.zoomText = zoomText
end

--- Put the caret in the search box so the player can type straight away.
--- The caret goes to the end rather than selecting the text, so arriving via
--- `/qt <name>` does not lose the query to the next keystroke.
function Panel:FocusSearch()
    local box = self.search
    if not box then return end
    box:SetFocus()
    if box.SetCursorPosition then
        box:SetCursorPosition(#(box:GetText() or ""))
    end
end

function Panel:RunSearch(text)
    if not QDT.Data.ready or not QDT.Layout.ready then return end
    text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")

    if #text < 2 then
        self.matches, self.allMatches = nil, nil
        self.matchIndex = 0
        self.searchCounter:SetText("")
        self:HideSearchResults()
        UI:SetSearchMatches(nil)
        return
    end

    -- No limit here: cutting the list before filtering could drop every match
    -- in the selected zone.
    local results = QDT.Data:Search(text, math.huge)
    local zone = QDT.db.zoneFilter
    local set, list, all = {}, {}, {}
    for i = 1, #results do
        local id = results[i]
        local node = QDT.Data.nodes[id]
        if QDT.Layout:Passes(node, true) then
            all[#all + 1] = id
            if zone == 0 or node.zone == zone then
                set[id] = true
                list[#list + 1] = id
            end
        end
    end

    self.matches, self.allMatches = list, all
    self.matchIndex = 0
    -- Matches light up in place; Enter (or the arrows) walks through them, so
    -- the view does not jump around while you are still typing.
    if #all == 0 then
        self.searchCounter:SetText("|cffff8866no match|r")
    elseif zone == 0 then
        self.searchCounter:SetText(("%d found - press Enter"):format(#all))
    else
        self.searchCounter:SetText(("%d in zone, %d in all zones"):format(#list, #all))
    end
    UI:SetSearchMatches(#list > 0 and set or nil)
    self:ShowSearchResults()
end

--- Re-run the search after the tree has changed under it, without opening a
--- result list the player had dismissed.
function Panel:RefreshSearch()
    if not self.search or not self.matches then return end
    local open = self.results and self.results:IsShown()
    self:RunSearch(self.search:GetText())
    if not open then self:HideSearchResults() end
end

function Panel:StepMatch(dir)
    local list = self.matches
    if not list then return end
    if #list == 0 then
        -- Nothing in the selected zone: go to the best match elsewhere.
        local first = self.allMatches and self.allMatches[1]
        if first then
            self:HideSearchResults()
            UI:JumpTo(first)
        end
        return
    end
    self:HideSearchResults()
    self.matchIndex = ((self.matchIndex or 0) + dir - 1) % #list + 1
    local id = list[self.matchIndex]
    self.searchCounter:SetText(("%d / %d"):format(self.matchIndex, #list))
    UI:CenterOn(id, 0.55)
    UI:Select(id)
end

--------------------------------------------------------------------------------
-- Search results: the selected zone and all zones, side by side
--------------------------------------------------------------------------------

local COLUMN_W = 280
local RESULT_H = 18
local MAX_RESULTS = 100 -- rows built per column

local function resultRow(column)
    local b = CreateFrame("Button", nil, column.content)
    b:SetSize(COLUMN_W - 16, RESULT_H)
    b.text = b:CreateFontString(nil, "OVERLAY")
    b.text:SetFont(fontOf(11))
    b.text:SetPoint("LEFT", 4, 0)
    b.text:SetWidth(COLUMN_W - 24)
    b.text:SetJustifyH("LEFT")
    if b.text.SetWordWrap then b.text:SetWordWrap(false) end
    b.hl = solid(b, "BACKGROUND", 0.25, 0.45, 0.75, 0.5)
    b.hl:SetAllPoints()
    b.hl:Hide()
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:SetScript("OnEnter", function(self) self.hl:Show() end)
    b:SetScript("OnLeave", function(self) self.hl:Hide() end)
    b:SetScript("OnClick", function(self, button)
        if not self.questId then return end
        if button == "RightButton" then
            QDT.Menu:Open(self.questId, QDT.Data.nodes[self.questId].name)
            return
        end
        Panel:HideSearchResults()
        Panel.search:ClearFocus()
        UI:JumpTo(self.questId)
    end)
    return b
end

local function resultColumn(parent, x)
    local column = { rows = {} }
    column.title = label(parent, "", 11, 0.45, 0.65, 0.95)
    column.title:SetPoint("TOPLEFT", x + 12, -10)

    local scroll = CreateFrame("ScrollFrame", nil, parent)
    scroll:SetPoint("TOPLEFT", x + 8, -28)
    scroll:SetPoint("BOTTOMLEFT", x + 8, 8)
    scroll:SetWidth(COLUMN_W - 16)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(COLUMN_W - 16, 10)
    scroll:SetScrollChild(content)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        local maxScroll = math.max(0, content:GetHeight() - self:GetHeight())
        self:SetVerticalScroll(math.max(0, math.min(maxScroll, self:GetVerticalScroll() - delta * 40)))
    end)
    column.scroll, column.content = scroll, content
    return column
end

--- `withZone` appends each quest's zone, for the list that spans all of them.
local function fillColumn(column, title, ids, withZone)
    column.title:SetText(("%s |cff6b7280(%d)|r"):format(title, #ids))
    column.title:Show()
    column.scroll:Show()

    local used = 0
    local function place(questId, text)
        used = used + 1
        local row = column.rows[used]
        if not row then
            row = resultRow(column)
            column.rows[used] = row
        end
        row.questId = questId
        row.text:SetText(text)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 0, -(used - 1) * RESULT_H)
        row:Show()
    end

    for i = 1, math.min(#ids, MAX_RESULTS) do
        local node = QDT.Data.nodes[ids[i]]
        local lvl = node.level > 0 and node.level or node.reqLevel
        local c = QDT.STATUS_COLOR[QDT:GetStatus(node)]
        local text = ("|cff%02x%02x%02x%s|r"):format(
            math.floor(c[1] * 255), math.floor(c[2] * 255), math.floor(c[3] * 255), node.name)
        if lvl > 0 then text = text .. " |cff6b7280" .. lvl .. "|r" end
        if withZone then text = text .. " |cff7c8494- " .. QDT.Data:ZoneName(node.zone) .. "|r" end
        place(ids[i], text)
    end
    if #ids == 0 then
        place(nil, "|cff6b7280no match|r")
    elseif #ids > MAX_RESULTS then
        place(nil, ("|cff6b7280and %d more - type more to narrow it down|r"):format(#ids - MAX_RESULTS))
    end

    for i = used + 1, #column.rows do column.rows[i]:Hide() end
    column.shown = used
    column.content:SetHeight(math.max(1, used * RESULT_H))
    column.scroll:SetVerticalScroll(0)
end

function Panel:BuildSearchResults()
    local p = panel(UI.frame, 0.07, 0.08, 0.11, 0.99, 0.32, 0.35, 0.44, 1)
    p:SetPoint("TOPLEFT", self.search, "BOTTOMLEFT", -6, -4)
    p:SetFrameStrata("DIALOG")
    p:SetFrameLevel(UI.frame:GetFrameLevel() + 50)
    p:EnableMouse(true)
    p:Hide()
    self.results = p
    self.zoneResults = resultColumn(p, 0)
    self.allResults = resultColumn(p, COLUMN_W)
end

function Panel:ShowSearchResults()
    if not self.results then self:BuildSearchResults() end
    local zone = QDT.db.zoneFilter
    local zoneColumn, allColumn = self.zoneResults, self.allResults

    local rows
    if zone == 0 then
        -- The selected zone is all zones: one list says it all.
        zoneColumn.title:Hide()
        zoneColumn.scroll:Hide()
        fillColumn(allColumn, "All zones", self.allMatches, true)
        rows = allColumn.shown
    else
        fillColumn(zoneColumn, QDT.Truncate(QDT.Data:ZoneName(zone), 30), self.matches, false)
        fillColumn(allColumn, "All zones", self.allMatches, true)
        rows = math.max(zoneColumn.shown, allColumn.shown)
    end

    -- With a single column, move it to the left edge.
    local x = zone == 0 and 0 or COLUMN_W
    allColumn.title:ClearAllPoints()
    allColumn.title:SetPoint("TOPLEFT", x + 12, -10)
    allColumn.scroll:ClearAllPoints()
    allColumn.scroll:SetPoint("TOPLEFT", x + 8, -28)
    allColumn.scroll:SetPoint("BOTTOMLEFT", x + 8, 8)

    self.results:SetSize(x + COLUMN_W, 36 + math.min(rows, 16) * RESULT_H)
    self.results:Show()
end

function Panel:HideSearchResults()
    if self.results then self.results:Hide() end
end

--------------------------------------------------------------------------------
-- Sidebar: filters
--------------------------------------------------------------------------------

local function rebuild(refit)
    UI:RebuildLayout(refit)
end

function Panel:BuildSidebar()
    local sb = UI.sidebar
    local y = -10

    local head = label(sb, "FILTERS", 11, 0.45, 0.65, 0.95)
    head:SetPoint("TOPLEFT", 12, y)
    y = y - 20

    self.checks = {}
    local function addCheck(text, key, tip, noRebuild)
        local cb = checkbox(sb, text, function() return QDT.db[key] end, function(v)
            QDT.db[key] = v
            if not noRebuild then rebuild() end
        end)
        cb:SetPoint("TOPLEFT", 10, y)
        if tip then
            cb:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:AddLine(text, 1, 1, 1)
                GameTooltip:AddLine(tip, 0.8, 0.8, 0.8, true)
                GameTooltip:Show()
            end)
            cb:SetScript("OnLeave", function() GameTooltip:Hide() end)
        end
        self.checks[#self.checks + 1] = cb
        y = y - 23
        return cb
    end

    addCheck("Only my race / faction", "filterRace",
        "Hide quests your race can never pick up.")
    addCheck("Only my class", "filterClass",
        "Hide class quests belonging to other classes.")
    addCheck("Hide completed", "hideCompleted",
        "Drop quests you have already turned in.")
    addCheck("Hide daily quests", "hideDaily",
        "Drop quests that reset every day, such as the Isle of Quel'Danas and "
        .. "Netherwing dailies.")
    addCheck("Show breadcrumbs", "showBreadcrumbs",
        "Optional lead-in quests that point at a chain.")
    addCheck("Show exclusive links", "showExclusive",
        "Red links between quests that lock each other out.")
    addCheck("Open on my current zone", "startInCurrentZone",
        "When the window first opens in a session, show only the zone you are in. "
        .. "Pick All zones in the zone list to see everything.", true)

    y = y - 6

    -- Level range ---------------------------------------------------------
    local lvl = label(sb, "Level range", 11, 0.75, 0.76, 0.82)
    lvl:SetPoint("TOPLEFT", 12, y)
    y = y - 20

    self.minBox = numberBox(sb, 34, function() return QDT.db.minLevel end, function(v)
        QDT.db.minLevel = math.max(1, math.min(QDT.MaxLevel, v))
        rebuild()
    end)
    self.minBox:SetPoint("TOPLEFT", 16, y)

    local dash = label(sb, "to", 11, 0.5, 0.52, 0.6)
    dash:SetPoint("LEFT", self.minBox, "RIGHT", 8, 0)

    self.maxBox = numberBox(sb, 34, function() return QDT.db.maxLevel end, function(v)
        QDT.db.maxLevel = math.max(1, math.min(QDT.MaxLevel, v))
        rebuild()
    end)
    self.maxBox:SetPoint("LEFT", dash, "RIGHT", 8, 0)

    local resetLvl = button(sb, "Reset", 50, function()
        QDT.db.minLevel, QDT.db.maxLevel = 1, QDT.MaxLevel
        Panel.minBox:Refresh()
        Panel.maxBox:Refresh()
        rebuild()
    end)
    resetLvl:SetPoint("LEFT", self.maxBox, "RIGHT", 10, 0)
    y = y - 26

    -- Zone picker ---------------------------------------------------------
    local zoneLbl = label(sb, "Zone", 11, 0.75, 0.76, 0.82)
    zoneLbl:SetPoint("TOPLEFT", 12, y)
    y = y - 20

    self.zoneButton = button(sb, "All zones", 260, function() Panel:ToggleZonePicker() end)
    self.zoneButton:SetPoint("TOPLEFT", 14, y)
    y = y - 30

    local sep = solid(sb, "ARTWORK", 0.22, 0.24, 0.30, 1)
    sep:SetPoint("TOPLEFT", 10, y)
    sep:SetPoint("TOPRIGHT", -10, y)
    sep:SetHeight(1)
    y = y - 12

    -- Detail area ---------------------------------------------------------
    local detail = CreateFrame("ScrollFrame", nil, sb)
    detail:SetPoint("TOPLEFT", 8, y)
    detail:SetPoint("BOTTOMRIGHT", -8, 8)
    self.detail = detail

    local content = CreateFrame("Frame", nil, detail)
    content:SetSize(272, 10)
    detail:SetScrollChild(content)
    self.detailContent = content

    detail:EnableMouseWheel(true)
    detail:SetScript("OnMouseWheel", function(self, delta)
        local maxScroll = math.max(0, content:GetHeight() - self:GetHeight())
        local v = math.max(0, math.min(maxScroll, self:GetVerticalScroll() - delta * 32))
        self:SetVerticalScroll(v)
    end)

    self.rowPool = { free = {}, active = {} }
    self:ShowQuest(nil)
end

--------------------------------------------------------------------------------
-- Zone picker popup
--------------------------------------------------------------------------------

function Panel:ToggleZonePicker()
    self:HideSearchResults()
    if self.zonePicker and self.zonePicker:IsShown() then
        self.zonePicker:Hide()
        return
    end
    if not self.zonePicker then self:BuildZonePicker() end
    self:RefreshZones()
    self.zonePicker:Show()
end

function Panel:BuildZonePicker()
    local p = panel(UI.frame, 0.07, 0.08, 0.11, 0.99, 0.32, 0.35, 0.44, 1)
    p:SetSize(276, 340)
    p:SetPoint("TOPLEFT", self.zoneButton, "BOTTOMLEFT", 0, -2)
    -- The window itself is DIALOG now, so the picker needs an explicit level to
    -- stay above it rather than relying on strata alone.
    p:SetFrameStrata("DIALOG")
    p:SetFrameLevel(UI.frame:GetFrameLevel() + 50)
    p:EnableMouse(true)
    p:Hide()
    self.zonePicker = p

    local filter = CreateFrame("EditBox", nil, p, "InputBoxTemplate")
    filter:SetSize(230, 20)
    filter:SetPoint("TOPLEFT", 16, -10)
    filter:SetAutoFocus(false)
    filter:SetFont(fontOf(11))
    filter:SetScript("OnTextChanged", function() Panel:LayoutZoneList() end)
    clearOnRightClick(filter, function() Panel:LayoutZoneList() end)
    filter:SetScript("OnEscapePressed", function(self) self:SetText("") p:Hide() end)
    self.zoneFilterBox = filter

    local scroll = CreateFrame("ScrollFrame", nil, p)
    scroll:SetPoint("TOPLEFT", 8, -38)
    scroll:SetPoint("BOTTOMRIGHT", -8, 8)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(258, 10)
    scroll:SetScrollChild(content)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        local maxScroll = math.max(0, content:GetHeight() - self:GetHeight())
        self:SetVerticalScroll(math.max(0, math.min(maxScroll, self:GetVerticalScroll() - delta * 40)))
    end)
    self.zoneScroll = scroll
    self.zoneContent = content
    self.zoneRows = {}
end

local function zoneRow(parent, index)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(252, 18)
    b.text = b:CreateFontString(nil, "OVERLAY")
    b.text:SetFont(UI.FontOf(11))
    b.text:SetPoint("LEFT", 6, 0)
    b.text:SetJustifyH("LEFT")
    b.hl = UI.Solid(b, "BACKGROUND", 0.25, 0.45, 0.75, 0.5)
    b.hl:SetAllPoints()
    b.hl:Hide()
    b:SetScript("OnEnter", function(self) self.hl:Show() end)
    b:SetScript("OnLeave", function(self) self.hl:Hide() end)
    b:SetScript("OnClick", function(self)
        QDT.db.zoneFilter = self.zoneId
        Panel.zonePicker:Hide()
        Panel:UpdateZoneButton()
        -- Picking a zone changes how much world there is by a large factor, so
        -- start from a view of the whole of it rather than the old zoom.
        rebuild(true)
    end)
    return b
end

function Panel:RefreshZones()
    if not self.zonePicker then self:UpdateZoneButton() return end
    self.zoneList = QDT.Data:ZoneList()
    self:LayoutZoneList()
    self:UpdateZoneButton()
end

function Panel:LayoutZoneList()
    local list = self.zoneList or {}
    local needle = (self.zoneFilterBox:GetText() or ""):lower()
    local rows = self.zoneRows
    local y, used = 0, 0

    local function place(zoneId, text)
        used = used + 1
        local row = rows[used]
        if not row then
            row = zoneRow(self.zoneContent, used)
            rows[used] = row
        end
        row.zoneId = zoneId
        row.text:SetText(text)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 0, -y)
        row:Show()
        y = y + 18
    end

    place(0, "|cffffd200All zones|r")
    for i = 1, #list do
        local z = list[i]
        if needle == "" or z.name:lower():find(needle, 1, true) then
            place(z.id, ("%s |cff6b7280(%d)|r"):format(z.name, z.count))
        end
    end
    for i = used + 1, #rows do rows[i]:Hide() end
    self.zoneContent:SetHeight(math.max(1, y))
end

function Panel:UpdateZoneButton()
    if not self.zoneButton then return end
    local id = QDT.db.zoneFilter
    if id == 0 then
        self.zoneButton:SetText("All zones")
    else
        self.zoneButton:SetText(QDT.Truncate(QDT.Data:ZoneName(id), 34))
    end
end

--------------------------------------------------------------------------------
-- Sidebar: quest detail
--------------------------------------------------------------------------------

local ROW_W = 268

local function acquireRow(self)
    local row = table.remove(self.rowPool.free)
    if not row then
        row = CreateFrame("Button", nil, self.detailContent)
        row:SetWidth(ROW_W)
        row.text = row:CreateFontString(nil, "OVERLAY")
        -- Every row needs a font up front: not all callers go through addText,
        -- and SetText on a fontless FontString throws.
        row.text:SetFont(fontOf(11))
        row.text:SetPoint("TOPLEFT", 2, 0)
        row.text:SetWidth(ROW_W - 4)
        row.text:SetJustifyH("LEFT")
        row.text:SetJustifyV("TOP")
        row.hl = UI.Solid(row, "BACKGROUND", 0.25, 0.45, 0.75, 0.45)
        row.hl:SetAllPoints()
        row.hl:Hide()
    end
    self.rowPool.active[#self.rowPool.active + 1] = row
    return row
end

local function releaseRows(self)
    for i = #self.rowPool.active, 1, -1 do
        local row = self.rowPool.active[i]
        row:Hide()
        row:SetScript("OnClick", nil)
        row:SetScript("OnEnter", nil)
        row:SetScript("OnLeave", nil)
        row:EnableMouse(false)
        row:RegisterForClicks("LeftButtonUp")
        row.hl:Hide()
        -- The action row carries buttons; they must not reappear when the row
        -- is recycled as plain text.
        if row.centerBtn then row.centerBtn:Hide() row.linkBtn:Hide() end
        self.rowPool.free[#self.rowPool.free + 1] = row
        self.rowPool.active[i] = nil
    end
end

function Panel:ShowQuest(questId)
    releaseRows(self)
    local y = 0

    local function addText(text, size, r, g, b, extraGap)
        local row = acquireRow(self)
        row:EnableMouse(false)
        row.text:SetFont(fontOf(size))
        row.text:SetTextColor(r, g, b)
        row.text:SetText(text)
        local h = math.max(row.text:GetStringHeight(), size + 2)
        row:SetHeight(h)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 0, -y)
        row:Show()
        y = y + h + (extraGap or 3)
        return row
    end

    local function addQuestLink(id)
        local node = QDT.Data.nodes[id]
        if not node then return end
        local status = QDT:GetStatus(node)
        local c = QDT.STATUS_COLOR[status]
        local lvl = node.level > 0 and node.level or node.reqLevel
        local row = addText(("   %s%s|r  |cff6b7280%s|r"):format(
            ("|cff%02x%02x%02x"):format(math.floor(c[1] * 255), math.floor(c[2] * 255), math.floor(c[3] * 255)),
            node.name, lvl > 0 and ("Lv " .. lvl) or ""), 11, 1, 1, 1, 1)
        row:EnableMouse(true)
        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        row:SetScript("OnEnter", function(self) self.hl:Show() end)
        row:SetScript("OnLeave", function(self) self.hl:Hide() end)
        row:SetScript("OnClick", function(_, button)
            if button == "RightButton" then
                QDT.Menu:Open(id, node.name)
                return
            end
            UI:Select(id)
            UI:CenterOn(id, 0.55)
        end)
    end

    if not questId then
        addText("No quest selected", 12, 0.8, 0.82, 0.9, 8)
        addText("Click any node to trace its chain. The rest of the tree dims so you can follow what unlocks what.", 11, 0.55, 0.57, 0.65, 10)
        addText("Drag to pan  ·  scroll to zoom", 11, 0.45, 0.47, 0.55, 4)
        addText("Right-click empty space to clear the selection", 11, 0.45, 0.47, 0.55)
        self.detailContent:SetHeight(math.max(1, y))
        return
    end

    local node = QDT.Data.nodes[questId]
    if not node then return end

    addText(node.name, 13, 1, 0.86, 0.3, 4)

    local lvl = node.level > 0 and node.level or node.reqLevel
    local meta = {}
    if lvl > 0 then meta[#meta + 1] = "Level " .. lvl end
    if node.reqLevel > 0 then meta[#meta + 1] = "req " .. node.reqLevel end
    meta[#meta + 1] = QDT.Data:ZoneName(node.zone)
    meta[#meta + 1] = "#" .. node.id
    addText(table.concat(meta, "  ·  "), 11, 0.55, 0.57, 0.65, 6)

    local status, reason = QDT:GetStatus(node)
    local c = QDT.STATUS_COLOR[status]
    if reason then
        -- Questie's own wording, so the two agree about why it is off the table.
        addText(("%s: %s"):format(QDT.STATUS_NAME[status], reason), 11, c[1], c[2], c[3], 8)
    else
        addText(QDT.STATUS_NAME[status], 11, c[1], c[2], c[3], 8)
    end

    if node.daily then
        addText("Daily quest", 11, 0.6, 0.75, 0.55, 8)
    elseif node.repeatable then
        addText("Repeatable", 11, 0.6, 0.75, 0.55, 8)
    end

    if node.objText and node.objText[1] then
        addText(node.objText[1], 11, 0.78, 0.79, 0.84, 10)
    end

    -- Where to pick it up ---------------------------------------------------
    local givers = QDT.Data:QuestGivers(node)
    if #givers > 0 then
        addText("PICK UP FROM", 11, 0.45, 0.65, 0.95, 4)
        for i = 1, #givers do
            local g = givers[i]
            local line = "   " .. g.name
            if g.subName then
                line = line .. "  |cff7c8494<" .. g.subName .. ">|r"
            elseif g.kind == "object" then
                line = line .. "  |cff7c8494<object>|r"
            elseif g.kind == "item" then
                line = line .. "  |cff7c8494<item>|r"
            end
            addText(line, 11, 0.90, 0.87, 0.72, 1)

            for k = 1, #g.locations do
                local loc = g.locations[k]
                local row = addText(("      %s  |cff9fb4cc%.1f, %.1f|r"):format(loc.zone, loc.x, loc.y),
                    10, 0.58, 0.60, 0.68, 1)
                row.loc = loc
                row.giverName = g.name
                row:EnableMouse(true)
                row:SetScript("OnEnter", function(self)
                    self.hl:Show()
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:AddLine(self.giverName, 1, 0.86, 0.3)
                    GameTooltip:AddLine(("%s  %.1f, %.1f"):format(
                        self.loc.zone, self.loc.x, self.loc.y), 0.7, 0.75, 0.85)
                    GameTooltip:AddLine("Click to open the world map here", 0.5, 0.7, 0.5)
                    GameTooltip:Show()
                end)
                row:SetScript("OnLeave", function(self) self.hl:Hide() GameTooltip:Hide() end)
                row:SetScript("OnClick", function(self)
                    QDT.Map:Goto(self.loc.areaId, self.loc.x, self.loc.y,
                        self.giverName, self.loc.zone)
                end)
            end
            if g.extraZones > 0 then
                addText(("      and %d more area%s"):format(
                    g.extraZones, g.extraZones == 1 and "" or "s"), 10, 0.45, 0.47, 0.55, 1)
            elseif #g.locations == 0 and g.kind ~= "item" then
                addText("      no recorded location", 10, 0.45, 0.47, 0.55, 1)
            end
            y = y + 3
        end
        y = y + 4
    end

    -- Prerequisites -------------------------------------------------------
    local inList = {}
    for id, kind in pairs(node.inn) do inList[#inList + 1] = { id = id, kind = kind } end
    table.sort(inList, function(a, b) return a.id < b.id end)

    if #inList > 0 then
        addText("UNLOCKED BY", 11, 0.45, 0.65, 0.95, 4)
        local anyOf = node.preSingle and #node.preSingle > 1
        if anyOf then
            addText("   any one of these:", 10, 0.5, 0.52, 0.6, 2)
        end
        for i = 1, #inList do addQuestLink(inList[i].id) end
        y = y + 6
    end

    -- Unlocks -------------------------------------------------------------
    local outList = {}
    for id in pairs(node.out) do outList[#outList + 1] = id end
    table.sort(outList)

    if #outList > 0 then
        addText(("UNLOCKS (%d)"):format(#outList), 11, 0.45, 0.65, 0.95, 4)
        for i = 1, #outList do addQuestLink(outList[i]) end
        y = y + 6
    end

    -- Exclusive -----------------------------------------------------------
    if node.exclusive and #node.exclusive > 0 then
        addText("LOCKS OUT", 11, 0.85, 0.4, 0.4, 4)
        for i = 1, #node.exclusive do addQuestLink(node.exclusive[i]) end
        y = y + 6
    end

    if #inList == 0 and #outList == 0 then
        addText("This quest stands alone - nothing unlocks it and it unlocks nothing.",
            11, 0.5, 0.52, 0.6, 8)
    end

    -- Actions -------------------------------------------------------------
    local actions = acquireRow(self)
    actions:SetHeight(24)
    actions:ClearAllPoints()
    actions:SetPoint("TOPLEFT", 0, -y)
    actions.text:SetText("")
    actions:Show()

    if not actions.centerBtn then
        actions.centerBtn = button(actions, "Centre", 70, nil)
        actions.centerBtn:SetPoint("LEFT", 2, 0)
        actions.linkBtn = button(actions, "Link in chat", 100, nil)
        actions.linkBtn:SetPoint("LEFT", actions.centerBtn, "RIGHT", 6, 0)
    end
    actions.centerBtn:SetScript("OnClick", function() UI:CenterOn(questId, 0.7) end)
    actions.linkBtn:SetScript("OnClick", function()
        local link = QDT.QuestLink(node.id, node.name, lvl)
        -- Newer clients keep these on ChatFrameUtil; older ones as globals.
        local util = _G.ChatFrameUtil
        local insert = (util and util.InsertLink) or _G.ChatEdit_InsertLink
        if insert and insert(link) then return end
        local open = (util and util.OpenChat) or _G.ChatFrame_OpenChat
        if open then open(link) else QDT:Print(link) end
    end)
    actions.centerBtn:Show()
    actions.linkBtn:Show()
    y = y + 30

    self.detailContent:SetHeight(math.max(1, y))
    self.detail:SetVerticalScroll(0)
end

--------------------------------------------------------------------------------
-- Status bar
--------------------------------------------------------------------------------

function Panel:BuildStatusBar()
    local sb = UI.statusbar
    solid(sb, "BACKGROUND", 0.07, 0.08, 0.11, 1):SetAllPoints()

    self.statusText = label(sb, "", 11, 0.55, 0.57, 0.65)
    self.statusText:SetPoint("LEFT", 12, 0)

    -- Legend, right to left. Each entry is clickable: it is a deliberately
    -- undiscoverable way to recolour a status, so there is no visual affordance
    -- beyond the tooltip you get on hover.
    local order = { QDT.STATUS.COMPLETED, QDT.STATUS.SUPERSEDED, QDT.STATUS.ACTIVE,
                    QDT.STATUS.AVAILABLE, QDT.STATUS.LOCKED, QDT.STATUS.INELIGIBLE }
    local names = { "Done", "Superseded", "In log", "Available", "Locked", "Not yours" }

    self.legendEntries = {}
    local anchor = nil
    for i = #order, 1, -1 do
        local btn = CreateFrame("Button", nil, sb)
        btn:SetHeight(14)
        btn.status = order[i]

        btn.text = label(btn, names[i], 10, 0.6, 0.62, 0.7)
        btn.text:SetPoint("RIGHT", -1, 0)
        btn.swatch = solid(btn, "ARTWORK", 1, 1, 1, 1)
        btn.swatch:SetSize(8, 8)
        btn.swatch:SetPoint("RIGHT", btn.text, "LEFT", -4, 0)
        btn:SetWidth(btn.text:GetStringWidth() + 16)

        if anchor then
            btn:SetPoint("RIGHT", anchor, "LEFT", -10, 0)
        else
            btn:SetPoint("RIGHT", -12, 0)
        end

        btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        btn:SetScript("OnEnter", function(self)
            self.text:SetTextColor(0.95, 0.95, 1)
            GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
            GameTooltip:AddLine(QDT.STATUS_NAME[self.status], 1, 0.86, 0.3)
            GameTooltip:AddLine("Click to pick a colour", 0.6, 0.75, 0.6)
            GameTooltip:AddLine("Right-click to restore the default", 0.5, 0.55, 0.65)
            GameTooltip:Show()
        end)
        btn:SetScript("OnLeave", function(self)
            self.text:SetTextColor(0.6, 0.62, 0.7)
            GameTooltip:Hide()
        end)
        btn:SetScript("OnClick", function(self, button)
            if button == "RightButton" then
                QDT:ResetStatusColor(self.status)
                Panel:RefreshLegend()
                UI:RefreshStatuses()
            else
                Panel:OpenColorPicker(self.status)
            end
        end)

        self.legendEntries[#self.legendEntries + 1] = btn
        anchor = btn
    end

    self:RefreshLegend()
end

function Panel:RefreshLegend()
    if not self.legendEntries then return end
    for i = 1, #self.legendEntries do
        local btn = self.legendEntries[i]
        local c = QDT.STATUS_COLOR[btn.status]
        btn.swatch:SetVertexColor(c[1], c[2], c[3], 1)
    end
end

--- Blizzard's colour picker, raised above our window so it is not buried.
function Panel:OpenColorPicker(status)
    local picker = _G.ColorPickerFrame
    if not picker or not picker.SetColorRGB then
        QDT:Print("the colour picker is not available on this client.")
        return
    end

    local c = QDT.STATUS_COLOR[status]
    local r, g, b = c[1], c[2], c[3]

    local function apply()
        local nr, ng, nb = picker:GetColorRGB()
        QDT:SetStatusColor(status, nr, ng, nb)
        Panel:RefreshLegend()
        UI:RefreshStatuses()
    end

    local function restore()
        QDT:SetStatusColor(status, r, g, b)
        Panel:RefreshLegend()
        UI:RefreshStatuses()
    end

    picker:Hide() -- so it reopens cleanly even if it was already up
    if picker.SetFrameStrata then picker:SetFrameStrata("FULLSCREEN_DIALOG") end
    if picker.SetFrameLevel and UI.frame then
        picker:SetFrameLevel(UI.frame:GetFrameLevel() + 20)
    end
    if picker.SetClampedToScreen then picker:SetClampedToScreen(true) end

    if picker.SetupColorPickerAndShow then
        -- The reworked picker: its OK button calls swatchFunc, and setting the
        -- old .func alone leaves that nil and errors on OK.
        picker:SetupColorPickerAndShow({
            r = r, g = g, b = b,
            hasOpacity = false,
            swatchFunc = apply,
            cancelFunc = restore,
        })
    else
        picker.hasOpacity = false
        picker.func = apply
        picker.opacityFunc = apply
        picker.cancelFunc = restore
        picker.previousValues = { r, g, b }
        picker:SetColorRGB(r, g, b)
        picker:Show()
    end
end

function Panel:UpdateStatus()
    if not self.statusText then return end
    local total = QDT.Layout.count or 0
    local shown = UI.visibleCount or 0
    -- Mirrors the text tiers in UI:DrawNodes.
    local plaqueH = QDT.M.NODE_H * UI.zoom
    local mode
    if plaqueH >= 30 then mode = "detail"
    elseif plaqueH >= 21 then mode = "titles"
    elseif UI.zoom >= QDT.LOD.NODES then mode = "compact"
    else mode = "overview" end

    self.statusText:SetText(("%d quests in view  ·  %d drawn  ·  %s"):format(total, shown, mode))
    if self.zoomText then
        self.zoomText:SetText(("%d%%"):format(math.floor(UI.zoom * 100 + 0.5)))
    end
end
