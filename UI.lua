-- QuestieDBTree :: UI
--
-- The window, the pannable/zoomable canvas, and the renderer.
--
-- Coordinate model: the canvas frame holds every quest at fixed world
-- coordinates and carries the zoom as its frame scale, so panning and zooming
-- never move a single child. World point (wx, wy) lands at viewport pixel
--     sx = (panX + wx) * zoom          sy = (panY + wy) * zoom   (y grows down)
-- Only the set of *which* objects exist gets recomputed, and only when the
-- visible rectangle leaves the region that was last populated.

local ADDON_NAME, QDT = ...

local UI = {}
QDT.UI = UI

local M, LOD = QDT.M, QDT.LOD
local WHITE = "Interface\\Buttons\\WHITE8X8"

UI.zoom = 0.5
UI.panX, UI.panY = 0, 0
UI.selected = nil
UI.highlight = nil     -- set of quest ids connected to the selection
UI.searchMatch = nil   -- set of quest ids matching the search box

local MAX_DOTS = 9000
local MAX_SEGMENTS = 4000

--------------------------------------------------------------------------------
-- Small frame helpers
--------------------------------------------------------------------------------

local function solid(parent, layer, r, g, b, a)
    local t = parent:CreateTexture(nil, layer or "BACKGROUND")
    t:SetTexture(WHITE)
    t:SetVertexColor(r, g, b, a or 1)
    return t
end

--- Flat panel with a 1px border, used for every chrome surface in the window.
local function panel(parent, r, g, b, a, br, bg, bb, ba)
    local f = CreateFrame("Frame", nil, parent)
    f.bg = solid(f, "BACKGROUND", r, g, b, a)
    f.bg:SetAllPoints()
    if br then
        f.borders = {}
        for i = 1, 4 do
            local t = solid(f, "BORDER", br, bg, bb, ba or 1)
            f.borders[i] = t
        end
        f.borders[1]:SetPoint("TOPLEFT")     f.borders[1]:SetPoint("TOPRIGHT")    f.borders[1]:SetHeight(1)
        f.borders[2]:SetPoint("BOTTOMLEFT")  f.borders[2]:SetPoint("BOTTOMRIGHT") f.borders[2]:SetHeight(1)
        f.borders[3]:SetPoint("TOPLEFT")     f.borders[3]:SetPoint("BOTTOMLEFT")  f.borders[3]:SetWidth(1)
        f.borders[4]:SetPoint("TOPRIGHT")    f.borders[4]:SetPoint("BOTTOMRIGHT") f.borders[4]:SetWidth(1)
    end
    return f
end
UI.Panel = panel
UI.Solid = solid

local function fontOf(size, flags)
    local file = (GameFontNormal:GetFont())
    return file, size, flags or ""
end
UI.FontOf = fontOf

--------------------------------------------------------------------------------
-- Object pools
--------------------------------------------------------------------------------

local function newPool(create, reset)
    return { free = {}, active = {}, create = create, reset = reset }
end

local function acquire(pool, ...)
    local obj = table.remove(pool.free)
    if not obj then obj = pool.create(...) end
    pool.active[#pool.active + 1] = obj
    return obj
end

local function releaseAll(pool)
    local active = pool.active
    for i = 1, #active do
        local obj = active[i]
        pool.reset(obj)
        pool.free[#pool.free + 1] = obj
        active[i] = nil
    end
end

--------------------------------------------------------------------------------
-- Node plaques
--------------------------------------------------------------------------------

local ICON_AVAILABLE = "Interface\\GossipFrame\\AvailableQuestIcon"
local ICON_ACTIVE    = "Interface\\GossipFrame\\ActiveQuestIcon"
local ICON_DONE      = "Interface\\Buttons\\UI-CheckBox-Check"

local function createNode()
    local b = CreateFrame("Button", nil, UI.nodeLayer)
    b:SetSize(M.NODE_W, M.NODE_H)

    b.glow = solid(b, "BACKGROUND", 1, 0.85, 0.2, 0.55)
    b.glow:SetPoint("TOPLEFT", -3, 3)
    b.glow:SetPoint("BOTTOMRIGHT", 3, -3)
    b.glow:Hide()

    b.bg = solid(b, "BORDER", 0.09, 0.10, 0.13, 0.95)
    b.bg:SetAllPoints()

    b.edges = {}
    for i = 1, 4 do b.edges[i] = solid(b, "ARTWORK", 1, 1, 1, 1) end
    b.edges[1]:SetPoint("TOPLEFT")    b.edges[1]:SetPoint("TOPRIGHT")    b.edges[1]:SetHeight(2)
    b.edges[2]:SetPoint("BOTTOMLEFT") b.edges[2]:SetPoint("BOTTOMRIGHT") b.edges[2]:SetHeight(2)
    b.edges[3]:SetPoint("TOPLEFT")    b.edges[3]:SetPoint("BOTTOMLEFT")  b.edges[3]:SetWidth(2)
    b.edges[4]:SetPoint("TOPRIGHT")   b.edges[4]:SetPoint("BOTTOMRIGHT") b.edges[4]:SetWidth(2)

    b.icon = b:CreateTexture(nil, "OVERLAY")
    b.icon:SetSize(20, 20)
    b.icon:SetPoint("LEFT", 8, 0)

    b.title = b:CreateFontString(nil, "OVERLAY")
    b.title:SetFont(fontOf(10))
    b.title:SetPoint("TOPLEFT", 34, -5)
    b.title:SetPoint("BOTTOMRIGHT", -5, 12)
    b.title:SetJustifyH("LEFT")
    b.title:SetJustifyV("TOP")
    b.title:SetTextColor(0.92, 0.92, 0.95)
    if b.title.SetWordWrap then b.title:SetWordWrap(true) end
    if b.title.SetMaxLines then b.title:SetMaxLines(2) end

    b.sub = b:CreateFontString(nil, "OVERLAY")
    b.sub:SetFont(fontOf(9))
    b.sub:SetPoint("BOTTOMLEFT", 34, 3)
    b.sub:SetJustifyH("LEFT")
    b.sub:SetTextColor(0.58, 0.58, 0.66)

    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:SetScript("OnEnter", function(self) UI:ShowTooltip(self) end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b:SetScript("OnClick", function(self, button)
        if button == "RightButton" then
            local node = QDT.Data.nodes[self.questId]
            QDT.Menu:Open(self.questId, node and node.name)
        else
            UI:Select(self.questId)
        end
    end)
    return b
end

local function resetNode(b)
    b:Hide()
    b.questId = nil
end

-- Node text is inside the scaled canvas, so a fixed point size shrinks with the
-- zoom and becomes unreadable long before the plaques do. Scale the font the
-- other way instead, so it stays about NODE_TEXT_PX on screen at any zoom, and
-- drop detail as the plaque runs out of room rather than going blank.
local NODE_TEXT_PX = 11
local TIER_FULL_H  = 30 -- plaque height in screen px that also fits the level
local TIER_TWO_H   = 21 -- ...that fits a two-line title

local function applyNodeTier(b, tier, fontSize)
    if b.tier == tier and b.fontSize == fontSize then return end
    b.tier, b.fontSize = tier, fontSize

    b.title:SetFont(fontOf(fontSize))
    b.title:ClearAllPoints()

    if tier == 3 then
        b.icon:Show()
        b.title:SetPoint("TOPLEFT", 34, -5)
        b.title:SetPoint("BOTTOMRIGHT", -5, 12)
        b.title:SetJustifyV("TOP")
        if b.title.SetWordWrap then b.title:SetWordWrap(true) end
        if b.title.SetMaxLines then b.title:SetMaxLines(2) end
        b.sub:SetFont(fontOf(math.max(7, fontSize - 2)))
        b.sub:Show()
    elseif tier == 2 then
        -- The border colour already carries the status, so give the whole
        -- plaque over to the title.
        b.icon:Hide()
        b.title:SetPoint("TOPLEFT", 6, -4)
        b.title:SetPoint("BOTTOMRIGHT", -6, 4)
        b.title:SetJustifyV("MIDDLE")
        if b.title.SetWordWrap then b.title:SetWordWrap(true) end
        if b.title.SetMaxLines then b.title:SetMaxLines(2) end
        b.sub:Hide()
    else
        b.icon:Hide()
        b.title:SetPoint("TOPLEFT", 5, -3)
        b.title:SetPoint("BOTTOMRIGHT", -5, 3)
        b.title:SetJustifyV("MIDDLE")
        -- One clipped line. A partial name plus the tooltip beats a blank box.
        if b.title.SetWordWrap then b.title:SetWordWrap(false) end
        if b.title.SetMaxLines then b.title:SetMaxLines(1) end
        b.sub:Hide()
    end
end

--------------------------------------------------------------------------------
-- Frame construction
--------------------------------------------------------------------------------

local SIDEBAR_W = 300
local TITLE_H, TOOLBAR_H, STATUS_H = 28, 36, 24
local PAD = 8

UI.TRACKER_W = 232          -- left-hand quest log panel, expanded
UI.TRACKER_COLLAPSED_W = 24 -- ...and reduced to just its toggle

UI.BASE_STRATA = "DIALOG"

local STRATA_ORDER = { "BACKGROUND", "LOW", "MEDIUM", "HIGH", "DIALOG",
                       "FULLSCREEN", "FULLSCREEN_DIALOG", "TOOLTIP" }
local STRATA_INDEX = {}
for i = 1, #STRATA_ORDER do STRATA_INDEX[STRATA_ORDER[i]] = i end

--- Sitting above the action bars means sitting above the world map too, which
--- is wrong when the player has just asked to be shown something on it. Drop
--- below the map while it is open and come back afterwards, rather than
--- restratifying one of Blizzard's own frames.
function UI:YieldToMap(mapOpen)
    if not self.frame then return end

    if not mapOpen then
        self.frame:SetFrameStrata(self.BASE_STRATA)
        return
    end

    local wmf = _G.WorldMapFrame
    local mapStrata = (wmf and wmf.GetFrameStrata and wmf:GetFrameStrata()) or "HIGH"
    local index = (STRATA_INDEX[mapStrata] or STRATA_INDEX.HIGH) - 1
    if index < 1 then index = 1 end
    if index > STRATA_INDEX[self.BASE_STRATA] then index = STRATA_INDEX[self.BASE_STRATA] end
    self.frame:SetFrameStrata(STRATA_ORDER[index])
end

function UI:Create()
    if self.frame then return end

    local f = CreateFrame("Frame", "QuestieDBTreeFrame", UIParent)
    self.frame = f
    f:SetSize(QDT.db.windowWidth, QDT.db.windowHeight)
    f:SetPoint("CENTER")
    -- Above the action bars and anything sitting at HIGH, which is where most
    -- bar addons and WeakAuras displays live. Toplevel so clicking it raises it
    -- over other windows in the same strata.
    f:SetFrameStrata(self.BASE_STRATA)
    f:SetToplevel(true)
    f:SetMovable(true)
    f:SetResizable(true)
    f:EnableMouse(true)
    f:SetClampedToScreen(true)
    f:Hide()

    if f.SetResizeBounds then
        f:SetResizeBounds(760, 480)
    elseif f.SetMinResize then
        f:SetMinResize(760, 480)
    end

    f.bg = solid(f, "BACKGROUND", 0.05, 0.055, 0.07, 0.96)
    f.bg:SetAllPoints()
    local outline = panel(f, 0, 0, 0, 0, 0.30, 0.33, 0.40, 1)
    outline:SetAllPoints()
    outline:SetFrameLevel(f:GetFrameLevel())

    -- Title bar -----------------------------------------------------------
    local title = CreateFrame("Frame", nil, f)
    title:SetHeight(TITLE_H)
    title:SetPoint("TOPLEFT", 1, -1)
    title:SetPoint("TOPRIGHT", -1, -1)
    title:EnableMouse(true)
    title:RegisterForDrag("LeftButton")
    title:SetScript("OnDragStart", function() f:StartMoving() end)
    title:SetScript("OnDragStop", function() f:StopMovingOrSizing() end)
    solid(title, "BACKGROUND", 0.10, 0.12, 0.16, 1):SetAllPoints()

    local titleText = title:CreateFontString(nil, "OVERLAY")
    titleText:SetFont(fontOf(13))
    titleText:SetPoint("LEFT", 10, 0)
    titleText:SetText("|cff56b6ffQuestieDBTree|r  |cff6b7280Quest unlock tree|r")

    local close = CreateFrame("Button", nil, title, "UIPanelCloseButton")
    close:SetSize(26, 26)
    close:SetPoint("RIGHT", -2, 0)
    close:SetScript("OnClick", function() UI:Hide() end)

    -- Resize grip ---------------------------------------------------------
    local grip = CreateFrame("Button", nil, f)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", -2, 2)
    local gripTex = grip:CreateTexture(nil, "OVERLAY")
    gripTex:SetAllPoints()
    gripTex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetScript("OnMouseDown", function() f:StartSizing("BOTTOMRIGHT") end)
    grip:SetScript("OnMouseUp", function()
        f:StopMovingOrSizing()
        QDT.db.windowWidth, QDT.db.windowHeight = f:GetWidth(), f:GetHeight()
        UI:OnViewportResized()
    end)

    -- Toolbar (populated by Panel.lua) ------------------------------------
    self.toolbar = CreateFrame("Frame", nil, f)
    self.toolbar:SetHeight(TOOLBAR_H)
    self.toolbar:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, 0)
    self.toolbar:SetPoint("TOPRIGHT", title, "BOTTOMRIGHT", 0, 0)

    -- Status bar ----------------------------------------------------------
    self.statusbar = CreateFrame("Frame", nil, f)
    self.statusbar:SetHeight(STATUS_H)
    self.statusbar:SetPoint("BOTTOMLEFT", 1, 1)
    self.statusbar:SetPoint("BOTTOMRIGHT", -1, 1)

    -- Sidebar (populated by Panel.lua) ------------------------------------
    self.sidebar = panel(f, 0.075, 0.08, 0.10, 1, 0.20, 0.22, 0.28, 1)
    self.sidebar:SetWidth(SIDEBAR_W)
    self.sidebar:SetPoint("TOPRIGHT", self.toolbar, "BOTTOMRIGHT", -PAD, -PAD)
    self.sidebar:SetPoint("BOTTOM", self.statusbar, "TOP", 0, PAD)

    -- Quest log tracker (populated by Panel.lua) ---------------------------
    self.tracker = panel(f, 0.075, 0.08, 0.10, 1, 0.20, 0.22, 0.28, 1)
    self.tracker:SetWidth(QDT.db.trackerCollapsed and self.TRACKER_COLLAPSED_W or self.TRACKER_W)
    self.tracker:SetPoint("TOPLEFT", self.toolbar, "BOTTOMLEFT", PAD, -PAD)
    self.tracker:SetPoint("BOTTOM", self.statusbar, "TOP", 0, PAD)

    -- Viewport ------------------------------------------------------------
    local vp = panel(f, 0.025, 0.03, 0.045, 1, 0.18, 0.20, 0.26, 1)
    self.viewport = vp
    vp:SetPoint("TOPLEFT", self.tracker, "TOPRIGHT", PAD, 0)
    vp:SetPoint("BOTTOMRIGHT", self.sidebar, "BOTTOMLEFT", -PAD, 0)
    if vp.SetClipsChildren then
        vp:SetClipsChildren(true)
    else
        QDT:Print("|cffff8866this client cannot clip frames; the tree may draw outside its panel.|r")
    end
    vp:EnableMouse(true)
    vp:EnableMouseWheel(true)

    local canvas = CreateFrame("Frame", nil, vp)
    self.canvas = canvas
    canvas:SetPoint("TOPLEFT")
    canvas:SetSize(100, 100)

    -- Draw order: zone tints, then connectors, then dots/plaques on top.
    local base = canvas:GetFrameLevel()

    self.zoneLayer = CreateFrame("Frame", nil, canvas)
    self.zoneLayer:SetAllPoints()
    self.zoneLayer:SetFrameLevel(base + 1)

    self.edgeLayer = CreateFrame("Frame", nil, canvas)
    self.edgeLayer:SetAllPoints()
    self.edgeLayer:SetFrameLevel(base + 2)

    self.dotLayer = CreateFrame("Frame", nil, canvas)
    self.dotLayer:SetAllPoints()
    self.dotLayer:SetFrameLevel(base + 3)

    self.nodeLayer = CreateFrame("Frame", nil, canvas)
    self.nodeLayer:SetAllPoints()
    self.nodeLayer:SetFrameLevel(base + 4)

    -- Overlay lives outside the canvas so it is never scaled: zone captions
    -- stay readable no matter how far out you scroll.
    self.overlay = CreateFrame("Frame", nil, vp)
    self.overlay:SetAllPoints()
    self.overlay:SetFrameLevel(vp:GetFrameLevel() + 20)

    self:SetupInput()
    self:SetupProgress()

    self.nodePool = newPool(createNode, resetNode)
    self.dotPool  = newPool(function()
        local t = self.dotLayer:CreateTexture(nil, "ARTWORK")
        t:SetTexture(WHITE)
        return t
    end, function(t) t:Hide() end)
    self.segPool = newPool(function()
        local t = self.edgeLayer:CreateTexture(nil, "ARTWORK")
        t:SetTexture(WHITE)
        return t
    end, function(t) t:Hide() end)
    self.zoneBoxPool = newPool(function()
        local t = self.zoneLayer:CreateTexture(nil, "BACKGROUND")
        t:SetTexture(WHITE)
        return t
    end, function(t) t:Hide() end)
    self.labelPool = newPool(function()
        local fs = self.overlay:CreateFontString(nil, "OVERLAY")
        fs:SetFont(fontOf(12, "OUTLINE"))
        fs:SetJustifyH("LEFT")
        return fs
    end, function(fs) fs:Hide() end)

    self.sectionPool = newPool(function()
        local fs = self.overlay:CreateFontString(nil, "OVERLAY")
        fs:SetFont(fontOf(21, "OUTLINE"))
        fs:SetJustifyH("LEFT")
        fs:SetTextColor(0.96, 0.91, 0.70)
        return fs
    end, function(fs) fs:Hide() end)

    self.rulePool = newPool(function()
        local t = self.overlay:CreateTexture(nil, "ARTWORK")
        t:SetTexture(WHITE)
        return t
    end, function(t) t:Hide() end)

    -- Off-screen strings used only to measure text widths before deciding
    -- whether a caption fits without colliding.
    self.measureFS = self.overlay:CreateFontString(nil, "OVERLAY")
    self.measureFS:SetFont(fontOf(12, "OUTLINE"))
    self.measureFS:Hide()
    self.measureSectionFS = self.overlay:CreateFontString(nil, "OVERLAY")
    self.measureSectionFS:SetFont(fontOf(21, "OUTLINE"))
    self.measureSectionFS:Hide()
    self.placedLabels = {}

    f:SetScript("OnSizeChanged", function() UI:OnViewportResized() end)

    -- Covers every way the window can close, including Escape via
    -- UISpecialFrames: a focused but invisible edit box would eat keystrokes.
    f:SetScript("OnHide", function()
        if QDT.Panel and QDT.Panel.search then
            QDT.Panel.search:ClearFocus()
            QDT.Panel:HideSearchResults()
        end
    end)

    tinsert(UISpecialFrames, "QuestieDBTreeFrame") -- Escape closes the window

    if QDT.Panel then QDT.Panel:Build(self) end
end

function UI:OnViewportResized()
    if not self.frame or not self.frame:IsShown() then return end
    -- A bigger window raises the zoom-out floor (more pixels to fill), so the
    -- current zoom may now sit below it.
    self:ClampZoom()
    self:ClampPan()
    self:ApplyTransform()
    self:Invalidate()
    self:UpdateView(true)
end

--------------------------------------------------------------------------------
-- Progress overlay
--------------------------------------------------------------------------------

function UI:SetupProgress()
    local p = panel(self.viewport, 0.04, 0.05, 0.07, 0.94)
    p:SetPoint("CENTER")
    p:SetSize(420, 92)
    p:SetFrameLevel(self.viewport:GetFrameLevel() + 40)
    self.progress = p

    p.text = p:CreateFontString(nil, "OVERLAY")
    p.text:SetFont(fontOf(12))
    p.text:SetPoint("TOP", 0, -16)
    p.text:SetWidth(384)
    p.text:SetJustifyH("CENTER")
    p.text:SetTextColor(0.9, 0.9, 0.95)

    local track = panel(p, 0.14, 0.15, 0.19, 1)
    track:SetPoint("BOTTOMLEFT", 24, 26)
    track:SetPoint("BOTTOMRIGHT", -24, 26)
    track:SetHeight(10)
    p.fill = solid(track, "ARTWORK", 0.34, 0.70, 1.0, 1)
    p.fill:SetPoint("TOPLEFT", 1, -1)
    p.fill:SetPoint("BOTTOMLEFT", 1, 1)
    p.fill:SetWidth(1)
    p.track = track
    p:Hide()
end

function UI:ShowProgress(fraction, label)
    local p = self.progress
    p:Show()
    p.text:SetText(label or "Working...")
    local w = math.max(1, (p.track:GetWidth() - 2) * math.max(0, math.min(1, fraction or 0)))
    p.fill:SetWidth(w)
end

function UI:ShowMessage(text)
    local p = self.progress
    p:Show()
    p.text:SetText(text)
    p.fill:SetWidth(1)
end

function UI:HideProgress()
    self.progress:Hide()
end

--------------------------------------------------------------------------------
-- Input: drag to pan, wheel to zoom
--------------------------------------------------------------------------------

local function cursorInViewport(vp)
    local scale = vp:GetEffectiveScale()
    local cx, cy = GetCursorPosition()
    cx, cy = cx / scale, cy / scale
    return cx - vp:GetLeft(), vp:GetTop() - cy -- y grows downward
end

function UI:SetupInput()
    local vp = self.viewport
    local dragging, lastX, lastY, movedBy

    vp:SetScript("OnMouseDown", function(self, button)
        if QDT.Panel and QDT.Panel.zonePicker then QDT.Panel.zonePicker:Hide() end
        if button ~= "LeftButton" then return end
        dragging = true
        movedBy = 0
        lastX, lastY = cursorInViewport(vp)
    end)

    vp:SetScript("OnMouseUp", function(self, button)
        if button == "RightButton" then
            UI:Select(nil)
            return
        end
        dragging = false
        UI:UpdateView()
    end)

    vp:SetScript("OnHide", function() dragging = false end)

    vp:SetScript("OnUpdate", function()
        if not dragging then return end
        local cx, cy = cursorInViewport(vp)
        local dx, dy = cx - lastX, cy - lastY
        if dx == 0 and dy == 0 then return end
        lastX, lastY = cx, cy
        movedBy = movedBy + math.abs(dx) + math.abs(dy)
        UI.panX = UI.panX + dx / UI.zoom
        UI.panY = UI.panY + dy / UI.zoom
        UI:ClampPan()
        UI:ApplyTransform()
        UI:UpdateView()
    end)

    vp:SetScript("OnMouseWheel", function(self, delta)
        UI:ZoomAtCursor(delta > 0 and 1.18 or (1 / 1.18))
    end)
end

--- Zoom in/out keeping the world point under the cursor pinned in place.
function UI:ZoomAtCursor(factor)
    local vp = self.viewport
    local cx, cy = cursorInViewport(vp)
    if cx < 0 or cy < 0 or cx > vp:GetWidth() or cy > vp:GetHeight() then
        cx, cy = vp:GetWidth() / 2, vp:GetHeight() / 2
    end
    self:ZoomAt(factor, cx, cy)
end

--- Furthest you are allowed to zoom out: the point where the whole tree is on
--- screen. Depends on both the layout size and the current viewport size, so it
--- is recomputed rather than stored.
function UI:MinZoom()
    local L = QDT.Layout
    if not L.ready or L.width <= 0 or L.height <= 0 then return QDT.MIN_ZOOM end
    local vp = self.viewport
    local vw, vh = vp:GetWidth(), vp:GetHeight()
    if vw <= 0 or vh <= 0 then return QDT.MIN_ZOOM end
    local fit = math.min(vw / L.width, vh / L.height) * QDT.FIT_MARGIN
    return math.max(QDT.MIN_ZOOM, math.min(fit, QDT.MAX_ZOOM))
end

function UI:ZoomAt(factor, cx, cy)
    local old = self.zoom
    local new = math.max(self:MinZoom(), math.min(QDT.MAX_ZOOM, old * factor))
    if new == old then return end

    -- world point under (cx, cy) must not move
    self.panX = cx / new - cx / old + self.panX
    self.panY = cy / new - cy / old + self.panY
    self.zoom = new
    QDT.db.zoom = new

    self:ClampPan()
    self:ApplyTransform()
    self:Invalidate()
    self:UpdateView()
    if QDT.Panel then QDT.Panel:UpdateStatus() end
end

--- Pull the current zoom back up if it sits below the zoom-out limit, which
--- happens when the layout grows or the window shrinks.
function UI:ClampZoom()
    local lo = self:MinZoom()
    if self.zoom < lo then
        self.zoom = lo
        QDT.db.zoom = lo
        return true
    end
    return false
end

function UI:ClampPan()
    local L = QDT.Layout
    if not L.ready then return end
    local vp = self.viewport
    local vw = vp:GetWidth() / self.zoom
    local vh = vp:GetHeight() / self.zoom

    local function clamp(pan, world, view)
        if world <= view then
            return (view - world) / 2 -- centre when it all fits
        end
        local minPan = -(world - view * 0.2)
        local maxPan = view * 0.8
        if pan < minPan then return minPan end
        if pan > maxPan then return maxPan end
        return pan
    end

    self.panX = clamp(self.panX, L.width, vw)
    self.panY = clamp(self.panY, L.height, vh)
end

function UI:ApplyTransform()
    local c = self.canvas
    c:SetScale(self.zoom)
    c:ClearAllPoints()
    c:SetPoint("TOPLEFT", self.viewport, "TOPLEFT", self.panX, -self.panY)
    -- Zone captions live on the unscaled overlay, so unlike everything else on
    -- the canvas they do not move themselves. They have to be re-projected on
    -- every transform change, not just when the culling rect is rebuilt.
    if QDT.Layout.ready then self:UpdateZoneLabels() end
end

--- Fit the whole quest world into the viewport. This is also the zoom-out
--- limit, so "Fit all" and scrolling out as far as you can land in the same place.
function UI:FitToView()
    local L = QDT.Layout
    if not L.ready or L.width <= 0 then return end
    local vp = self.viewport
    self.zoom = self:MinZoom()
    QDT.db.zoom = self.zoom
    self.panX = (vp:GetWidth() / self.zoom - L.width) / 2
    self.panY = (vp:GetHeight() / self.zoom - L.height) / 2
    self:ApplyTransform()
    self:Invalidate()
    self:UpdateView(true)
    if QDT.Panel then QDT.Panel:UpdateStatus() end
end

--- Put a quest in the middle of the viewport, zooming in if we are far out.
function UI:CenterOn(questId, minZoom)
    local L = QDT.Layout
    if not L.ready or not L.px[questId] then return end
    if minZoom and self.zoom < minZoom then
        self.zoom = minZoom
        QDT.db.zoom = self.zoom
    end
    local vp = self.viewport
    self.panX = vp:GetWidth() / (2 * self.zoom) - (L.px[questId] + M.NODE_W / 2)
    self.panY = vp:GetHeight() / (2 * self.zoom) - (L.py[questId] + M.NODE_H / 2)
    self:ClampPan()
    self:ApplyTransform()
    self:Invalidate()
    self:UpdateView(true)
end

--------------------------------------------------------------------------------
-- Rendering
--------------------------------------------------------------------------------

local queryBuf = {}

function UI:Invalidate()
    self.lastRect = nil
end

--- Rebuild the set of drawn objects, if the visible rect has left the region
--- that was last populated.
function UI:UpdateView(force)
    local L = QDT.Layout
    if not L.ready or not self.frame or not self.frame:IsShown() then return end

    local vp = self.viewport
    local zoom = self.zoom
    local x0 = -self.panX
    local y0 = -self.panY
    local w = vp:GetWidth() / zoom
    local h = vp:GetHeight() / zoom

    local last = self.lastRect
    if (not force) and last and last.zoom == zoom
        and x0 >= last.x and y0 >= last.y
        and x0 + w <= last.x + last.w and y0 + h <= last.y + last.h then
        return
    end

    -- Populate a margin around the viewport so small pans do not re-cull.
    local mx, my = w * 0.25, h * 0.25
    local rx, ry, rw, rh = x0 - mx, y0 - my, w + mx * 2, h + my * 2
    self.lastRect = { x = rx, y = ry, w = rw, h = rh, zoom = zoom }

    local dotMode = zoom < LOD.NODES
    local showEdges = zoom >= LOD.EDGES

    releaseAll(self.nodePool)
    releaseAll(self.dotPool)
    releaseAll(self.segPool)
    releaseAll(self.zoneBoxPool)

    self:DrawZoneBoxes(rx, ry, rw, rh)
    if showEdges then self:DrawEdges(rx, ry, rw, rh) end

    L:Query(L.grid, rx, ry, rw, rh, queryBuf)
    if dotMode then
        self:DrawDots(queryBuf)
    else
        self:DrawNodes(queryBuf)
    end

    self:UpdateZoneLabels()
    self.visibleCount = #queryBuf
    if QDT.Panel then QDT.Panel:UpdateStatus() end
end

-- How much of a quest shows when it is not part of the search or traced chain.
-- Low enough that the match stands out, high enough that the rest stays
-- readable: at the old 0.16-0.20 the whole canvas looked like fog.
local DIM_SEARCH = 0.45
local DIM_TRACE  = 0.40

local function dimFor(id, highlight, searchMatch)
    if searchMatch and next(searchMatch) then
        return searchMatch[id] and 1 or DIM_SEARCH
    end
    if highlight then
        return highlight[id] and 1 or DIM_TRACE
    end
    return 1
end

function UI:DrawNodes(ids)
    local L = QDT.Layout
    local nodes = QDT.Data.nodes
    local pool = self.nodePool
    local highlight, searchMatch = self.highlight, self.searchMatch
    local selected = self.selected

    local zoom = self.zoom
    local plaqueH = M.NODE_H * zoom
    local tier = (plaqueH >= TIER_FULL_H) and 3 or ((plaqueH >= TIER_TWO_H) and 2 or 1)
    local fontSize = math.max(8, math.min(34, NODE_TEXT_PX / zoom))

    for i = 1, #ids do
        local id = ids[i]
        local node = nodes[id]
        local x, y = L.px[id], L.py[id]
        if node and x then
            local b = acquire(pool)
            b.questId = id
            b:ClearAllPoints()
            b:SetPoint("TOPLEFT", self.nodeLayer, "TOPLEFT", x, -y)

            local status = QDT:GetStatus(node)
            local col = QDT.STATUS_COLOR[status]
            for e = 1, 4 do b.edges[e]:SetVertexColor(col[1], col[2], col[3], 1) end

            applyNodeTier(b, tier, fontSize)

            if tier == 3 then
                if status == QDT.STATUS.COMPLETED or status == QDT.STATUS.SUPERSEDED then
                    b.icon:SetTexture(ICON_DONE)
                elseif status == QDT.STATUS.ACTIVE then
                    b.icon:SetTexture(ICON_ACTIVE)
                else
                    b.icon:SetTexture(ICON_AVAILABLE)
                end
                b.icon:SetVertexColor(col[1], col[2], col[3], 1)
                local lvl = node.level > 0 and node.level or node.reqLevel
                b.sub:SetText(lvl > 0 and ("Lv " .. lvl) or "")
            end

            b.title:SetText(node.name)
            b.title:Show()

            if id == selected then
                b.glow:SetVertexColor(0.35, 0.75, 1, 0.75)
                b.glow:Show()
            elseif searchMatch and searchMatch[id] then
                b.glow:SetVertexColor(1, 0.82, 0.2, 0.6)
                b.glow:Show()
            else
                b.glow:Hide()
            end

            b:SetAlpha(dimFor(id, highlight, searchMatch))
            b:Show()
        end
    end
end

function UI:DrawDots(ids)
    local L = QDT.Layout
    local nodes = QDT.Data.nodes
    local pool = self.dotPool
    local highlight, searchMatch = self.highlight, self.searchMatch

    -- Keep dots at least ~3 screen pixels across however far out we are.
    local size = math.max(14, 3.2 / self.zoom)
    local n = math.min(#ids, MAX_DOTS)

    for i = 1, n do
        local id = ids[i]
        local node = nodes[id]
        local x, y = L.px[id], L.py[id]
        if node and x then
            local t = acquire(pool)
            t:SetSize(size, size)
            t:ClearAllPoints()
            t:SetPoint("CENTER", self.dotLayer, "TOPLEFT", x + M.NODE_W / 2, -(y + M.NODE_H / 2))
            local col = QDT.STATUS_COLOR[QDT:GetStatus(node)]
            local a = dimFor(id, highlight, searchMatch)
            if searchMatch and searchMatch[id] then
                t:SetVertexColor(1, 0.85, 0.25, 1)
            else
                t:SetVertexColor(col[1], col[2], col[3], a)
            end
            t:Show()
        end
    end
end

local segBuf = {}

function UI:DrawEdges(rx, ry, rw, rh)
    local L = QDT.Layout
    L:Query(L.segGrid, rx, ry, rw, rh, segBuf)

    local pool = self.segPool
    local highlight, searchMatch = self.highlight, self.searchMatch
    local dimmed = (highlight ~= nil) or (searchMatch and next(searchMatch) ~= nil)
    local fade = self.zoom < LOD.NODES and 0.5 or 0.85
    local n = math.min(#segBuf, MAX_SEGMENTS)

    for i = 1, n do
        local s = L.segs[segBuf[i]]
        local t = acquire(pool)
        t:ClearAllPoints()
        t:SetPoint("TOPLEFT", self.edgeLayer, "TOPLEFT", s.x, -s.y)
        t:SetSize(s.w, s.h)
        local col = QDT.EDGE_COLOR[s.k]

        local a = fade
        if dimmed then
            local lit
            if highlight then
                lit = highlight[s.p] and highlight[s.c]
            else
                lit = searchMatch[s.p] or searchMatch[s.c]
            end
            a = lit and 1 or 0.12
        end
        t:SetVertexColor(col[1], col[2], col[3], a)
        t:Show()
    end
end

function UI:DrawZoneBoxes(rx, ry, rw, rh)
    local L = QDT.Layout
    local pool = self.zoneBoxPool
    for i = 1, #L.zoneBlocks do
        local z = L.zoneBlocks[i]
        if z.x < rx + rw and z.x + z.w > rx and z.y < ry + rh and z.y + z.h > ry then
            local t = acquire(pool)
            t:ClearAllPoints()
            t:SetPoint("TOPLEFT", self.zoneLayer, "TOPLEFT", z.x, -z.y)
            t:SetSize(z.w, z.h)
            t:SetVertexColor(0.10, 0.12, 0.17, 0.55)
            t:Show()
        end
    end
end

--- Zone captions, drawn on the unscaled overlay so they stay readable at any
--- zoom. Two rules make the zoomed-out view legible:
---
---  * a caption is kept inside its own zone's visible region, so it never drifts
---    away from the block it names;
---  * captions are placed biggest-zone-first and any that would collide with one
---    already placed is dropped, so they never overlap into an unreadable mess.
---    Zooming in makes room, and the smaller zones' captions reappear.
local LABEL_H, LABEL_PAD_X, LABEL_PAD_Y = 15, 10, 3
local SECTION_H = 26           -- screen height of the heading text
local SECTION_BLOCK = SECTION_H + 12 -- heading plus its rule and padding

function UI:UpdateZoneLabels()
    local L = QDT.Layout
    releaseAll(self.labelPool)
    releaseAll(self.sectionPool)
    releaseAll(self.rulePool)

    local order = L.zoneOrder
    if not order or #order == 0 then return end

    local vp = self.viewport
    local vw, vh = vp:GetWidth(), vp:GetHeight()
    local zoom, panX, panY = self.zoom, self.panX, self.panY
    local showCount = zoom < LOD.LABELS
    local measure = self.measureFS

    local placed = self.placedLabels
    wipe(placed)
    local n = 0

    -- Section headings first, so a zone caption never covers one. They are an
    -- overview landmark; once you are zoomed in far enough to read quest titles
    -- the zone name is the more useful thing in that corner.
    if showCount then
        for i = 1, #L.sections do
            local s = L.sections[i]
            local sx = (panX + s.x) * zoom
            local sy = (panY + s.y) * zoom
            local sw, sh = s.w * zoom, s.h * zoom
            local ix1, iy1 = math.max(0, sx), math.max(0, sy)
            local ix2, iy2 = math.min(vw, sx + sw), math.min(vh, sy + sh)

            -- The heading is a fixed size on screen, but the gap reserved above
            -- the section's cards is fixed in world units, so the two only
            -- agree at one zoom. Pin the heading's bottom to the top of the
            -- cards, and drop it entirely when there is no room above them,
            -- rather than letting it print across the first row.
            local contentTop = (panY + s.contentY) * zoom
            local ly = sy + 10
            if ly + SECTION_BLOCK > contentTop then ly = contentTop - SECTION_BLOCK end
            if ly < 2 then ly = 2 end

            local fits = ly + SECTION_BLOCK <= contentTop + 0.5
            if ix2 - ix1 >= 70 and iy2 > iy1 and ly < vh and fits then
                if not s.titleW then
                    self.measureSectionFS:SetText(s.name)
                    s.titleW = self.measureSectionFS:GetStringWidth()
                end

                local lx = sx + 16
                local loX, hiX = ix1 + 8, ix2 - s.titleW - 8
                if hiX < loX then hiX = loX end
                if lx < loX then lx = loX elseif lx > hiX then lx = hiX end

                local fs = acquire(self.sectionPool)
                fs:SetText(s.name)
                fs:ClearAllPoints()
                fs:SetPoint("TOPLEFT", self.overlay, "TOPLEFT", lx, -ly)
                fs:Show()

                -- Rule under the heading, spanning the visible width of the
                -- section, as a divider between the two.
                local ruleY = ly + SECTION_H + 3
                local rx1, rx2 = math.max(ix1 + 8, 0), math.min(ix2 - 8, vw)
                if rx2 - rx1 > 24 and ruleY < vh - 1 then
                    local t = acquire(self.rulePool)
                    t:ClearAllPoints()
                    t:SetPoint("TOPLEFT", self.overlay, "TOPLEFT", rx1, -ruleY)
                    t:SetSize(rx2 - rx1, 2)
                    t:SetVertexColor(0.86, 0.79, 0.47, 0.40)
                    t:Show()
                end

                -- Reserve the title only. Zone captions may cross the thin rule.
                placed[n + 1], placed[n + 2] = lx - 6, ly - 4
                placed[n + 3], placed[n + 4] = lx + s.titleW + 8, ruleY + 4
                n = n + 4
            end
        end
    end

    for i = 1, #order do
        local z = order[i]
        local sx = (panX + z.x) * zoom
        local sy = (panY + z.y) * zoom
        local sw, sh = z.w * zoom, z.h * zoom

        -- The part of this zone that is actually on screen.
        local ix1, iy1 = math.max(0, sx), math.max(0, sy)
        local ix2, iy2 = math.min(vw, sx + sw), math.min(vh, sy + sh)

        -- Only skip slivers. Everything else competes, and the collision pass
        -- below decides how many actually fit.
        if ix2 - ix1 >= 24 and iy2 - iy1 >= LABEL_H then
            -- Strings and their widths never change, so measure once per zone.
            if not z.fullLabel then
                z.tinyLabel = ("|cffbfd4ff%s|r"):format(z.name)
                z.shortLabel = ("|cffbfd4ff%s|r |cff6b7280%d|r"):format(z.name, z.count)
                z.fullLabel = ("|cffbfd4ff%s|r  |cff6b7280%d quests%s|r"):format(
                    z.name, z.count, z.level > 0 and ("  ·  from level " .. z.level) or "")
                measure:SetText(z.fullLabel)
                z.fullLabelW = measure:GetStringWidth()
                measure:SetText(z.shortLabel)
                z.shortLabelW = measure:GetStringWidth()
                measure:SetText(z.tinyLabel)
                z.tinyLabelW = measure:GetStringWidth()
            end
            -- Shorter captions at low zoom: the name alone is what you need in
            -- the overview, and it lets far more of them survive the collision
            -- pass.
            local text, textW
            if not showCount then
                text, textW = z.fullLabel, z.fullLabelW
            elseif zoom >= LOD.NODES then
                text, textW = z.shortLabel, z.shortLabelW
            else
                text, textW = z.tinyLabel, z.tinyLabelW
            end

            -- Sit at the block's top-left, held inside the visible part of the
            -- block, then inside the viewport.
            local lx, ly = sx + 10, sy + 6
            local loX, hiX = ix1 + 4, ix2 - textW - 4
            if hiX < loX then hiX = loX end
            if lx < loX then lx = loX elseif lx > hiX then lx = hiX end
            local loY, hiY = iy1 + 2, iy2 - LABEL_H - 2
            if hiY < loY then hiY = loY end
            if ly < loY then ly = loY elseif ly > hiY then ly = hiY end
            if lx > vw - textW - 4 then lx = vw - textW - 4 end
            if lx < 4 then lx = 4 end
            if ly > vh - LABEL_H - 2 then ly = vh - LABEL_H - 2 end
            if ly < 2 then ly = 2 end

            local clear = true
            for p = 1, n, 4 do
                if lx - LABEL_PAD_X < placed[p + 2] and lx + textW + LABEL_PAD_X > placed[p]
                    and ly - LABEL_PAD_Y < placed[p + 3] and ly + LABEL_H + LABEL_PAD_Y > placed[p + 1] then
                    clear = false
                    break
                end
            end

            if clear then
                placed[n + 1], placed[n + 2] = lx, ly
                placed[n + 3], placed[n + 4] = lx + textW, ly + LABEL_H
                n = n + 4

                local fs = acquire(self.labelPool)
                if fs.labelText ~= text then
                    fs:SetText(text)
                    fs.labelText = text
                end
                fs:ClearAllPoints()
                fs:SetPoint("TOPLEFT", self.overlay, "TOPLEFT", lx, -ly)
                fs:Show()
            end
        end
    end
end

--------------------------------------------------------------------------------
-- Selection, tooltip, search
--------------------------------------------------------------------------------

function UI:Select(questId)
    if questId and not QDT.Data.nodes[questId] then questId = nil end
    self.selected = questId
    self.highlight = questId and QDT.Data:Connected(questId) or nil
    self:Invalidate()
    self:UpdateView(true)
    if QDT.Panel then QDT.Panel:ShowQuest(questId) end
end

function UI:SetSearchMatches(set)
    self.searchMatch = set
    self:Invalidate()
    self:UpdateView(true)
end

--- Select a quest and centre on it, switching the zone filter first when the
--- quest is outside the selected zone.
function UI:JumpTo(questId)
    local node = QDT.Data.nodes[questId]
    if not node then return end
    local zone = QDT.db.zoneFilter
    if zone ~= 0 and node.zone ~= zone then
        QDT.db.zoneFilter = node.zone
        if QDT.Panel then QDT.Panel:UpdateZoneButton() end
        self.pendingJump = questId
        self:RebuildLayout(true)
        return
    end
    self:Select(questId)
    self:CenterOn(questId, 0.55)
end

function UI:RefreshStatuses()
    self:Invalidate()
    self:UpdateView(true)
    if QDT.Panel then
        QDT.Panel:RefreshTracker()
        if self.selected then QDT.Panel:ShowQuest(self.selected) end
    end
end

function UI:ShowTooltip(button)
    local node = QDT.Data.nodes[button.questId]
    if not node then return end

    GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
    GameTooltip:AddLine(node.name, 1, 0.86, 0.3)

    local lvl = node.level > 0 and node.level or node.reqLevel
    local meta = {}
    if lvl > 0 then meta[#meta + 1] = "Level " .. lvl end
    if node.reqLevel > 0 and node.reqLevel ~= lvl then meta[#meta + 1] = "requires " .. node.reqLevel end
    meta[#meta + 1] = QDT.Data:ZoneName(node.zone)
    GameTooltip:AddLine(table.concat(meta, "  ·  "), 0.6, 0.6, 0.7)

    local status, reason = QDT:GetStatus(node)
    local col = QDT.STATUS_COLOR[status]
    if reason then
        GameTooltip:AddLine(QDT.STATUS_NAME[status] .. ": " .. reason, col[1], col[2], col[3], true)
    else
        GameTooltip:AddLine(QDT.STATUS_NAME[status], col[1], col[2], col[3])
    end

    if node.objText and node.objText[1] then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(QDT.Truncate(node.objText[1], 220), 0.85, 0.85, 0.85, true)
    end

    local inCount, outCount = 0, 0
    for _ in pairs(node.inn) do inCount = inCount + 1 end
    for _ in pairs(node.out) do outCount = outCount + 1 end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(("Unlocked by %d  ·  unlocks %d"):format(inCount, outCount), 0.5, 0.7, 1)
    GameTooltip:AddLine("Quest ID " .. node.id, 0.4, 0.4, 0.5)
    GameTooltip:AddLine("Click to trace this chain, right-click for options", 0.4, 0.6, 0.4)
    GameTooltip:Show()
end

--------------------------------------------------------------------------------
-- Open / close and the build pipeline
--------------------------------------------------------------------------------

function UI:Toggle()
    self:Create()
    if self.frame:IsShown() then self:Hide() else self:Show() end
end

function UI:Show()
    self:Create()
    self.retry = 0
    self.frame:Show()
    QDT.Map:EnsureHooks()
    -- The map may already be open when the window is summoned.
    self:YieldToMap(_G.WorldMapFrame and WorldMapFrame:IsShown())
    if QDT.Panel then QDT.Panel:FocusSearch() end
    QDT:RefreshPlayer()
    QDT:RefreshQuestState()
    self:Ensure()
end

function UI:Hide()
    if self.frame then self.frame:Hide() end
end

--- Open the window and jump to a quest by name or id. The graph may still be
--- building, so the lookup is queued and runs once the layout is ready.
function UI:OpenAndFind(query)
    self.pendingFind = query
    self:Show()
    if QDT.Data.ready and QDT.Layout:IsCurrent() then
        self:RunPendingFind()
    end
end

function UI:RunPendingFind()
    local query = self.pendingFind
    self.pendingFind = nil
    if not query or query == "" then return end

    local results = QDT.Data:Search(query, 100)
    if #results == 0 then
        QDT:Print(("no quest matches |cffffffff%s|r"):format(query))
        return
    end

    -- Drive the search box, so the matches light up exactly as if it had been
    -- typed there and the arrows can step through them afterwards.
    local panel = QDT.Panel
    if panel and panel.search then
        panel.search:SetText(query)
        panel:RunSearch(query) -- explicit: SetText does not fire OnTextChanged everywhere
        if panel.matches and #panel.matches > 0 then
            panel:StepMatch(1)
            panel:FocusSearch()
            return
        end
        -- Matches in other zones only: leave the list open to pick from.
        if panel.allMatches and #panel.allMatches > 0 then
            panel:FocusSearch()
            return
        end
    end

    -- Nothing matching is on the canvas; still select it so the panel can
    -- explain what it is and why it is not shown.
    local id = results[1]
    local node = QDT.Data.nodes[id]
    self:Select(id)
    QDT:Print(("|cffffffff%s|r is hidden by your current filters."):format(
        node and node.name or query))
end

--- `refit` re-fits the view once the new layout is ready. Worth doing when the
--- canvas is about to change size dramatically — switching back to all zones
--- otherwise leaves you zoomed into what is now a small corner of a huge tree.
function UI:RebuildLayout(refit)
    self.refitOnReady = refit and true or false
    if not QDT.Data.ready then self:Ensure() return end
    QDT.Layout:Invalidate()
    self:Ensure()
end

--- QuestieDB republished some of its data: drop what was derived from it.
--- A closed window rebuilds on its next open.
function UI:ReloadData(changed)
    local Data = QDT.Data
    if not Data.ready then return end

    if changed.Quest then
        self.reselect = self.selected
        Data:Invalidate()
        if self.frame and self.frame:IsShown() then self:Ensure() end
    else
        -- Only quest givers are read from the other entity types.
        for _, node in pairs(Data.nodes) do node.givers = nil end
        if self.selected and QDT.Panel then QDT.Panel:ShowQuest(self.selected) end
    end
end

--- Walk the pipeline: Questie ready -> graph built -> layout built -> draw.
function UI:Ensure()
    if QDT.Data.building or QDT.Layout.building then return end

    if not QDT.Data.ready then
        local ok, why = QDT.Data:SourceReady()
        if not ok then
            self:ShowMessage("|cffff8866" .. why .. "|r\n\nQuestieDBTree reads its quest data from Questie.")
            self.retry = (self.retry or 0) + 1
            if self.retry < 30 then
                C_Timer.After(1, function()
                    if self.frame and self.frame:IsShown() then self:Ensure() end
                end)
            end
            return
        end
        self:ShowProgress(0, "Reading quest database")
        QDT.Data:Build(
            function(p, label) self:ShowProgress(p * 0.55, label) end,
            function() self:Ensure() end,
            function(err) self:ShowMessage("|cffff5555Failed to read quest data:|r\n" .. tostring(err)) end)
        return
    end

    -- First open of the session: start on the zone the player is standing in.
    if not self.zoneDefaulted then
        self.zoneDefaulted = true
        if QDT.db.startInCurrentZone then
            local zoneId = QDT.Data:CurrentZoneId()
            if zoneId then QDT.db.zoneFilter = zoneId end
        end
    end

    if not QDT.Layout:IsCurrent() then
        self:ShowProgress(0.55, "Building the tree")
        QDT.Layout:Build(
            function(p, label) self:ShowProgress(0.55 + p * 0.45, label) end,
            function() self:OnLayoutReady() end,
            function(err) self:ShowMessage("|cffff5555Layout failed:|r\n" .. tostring(err)) end)
        return
    end

    self:OnLayoutReady()
end

function UI:OnLayoutReady()
    self:HideProgress()
    self.canvas:SetSize(math.max(1, QDT.Layout.width), math.max(1, QDT.Layout.height))

    if not self.hasViewed then
        self.hasViewed = true
        self:FitToView()
    elseif self.refitOnReady then
        self.refitOnReady = false
        self:FitToView()
    else
        -- A filter change can grow the world, which raises the zoom-out floor.
        self:ClampZoom()
        self:ClampPan()
        self:ApplyTransform()
        self:Invalidate()
        self:UpdateView(true)
    end

    if QDT.Panel then
        QDT.Panel:RefreshZones()
        QDT.Panel:RefreshTracker()
        QDT.Panel:UpdateStatus()
        QDT.Panel:RefreshSearch()
    end

    if self.pendingJump then
        local id = self.pendingJump
        self.pendingJump = nil
        self:JumpTo(id)
    end

    if self.reselect then
        local id = self.reselect
        self.reselect = nil
        self:Select(id)
    end

    if self.pendingFind then self:RunPendingFind() end
end

-- Re-colour the tree when quests are accepted, turned in or abandoned.
QDT:OnStateChanged(function()
    if UI.frame and UI.frame:IsShown() and QDT.Data.ready then
        UI:RefreshStatuses()
    end
end)
