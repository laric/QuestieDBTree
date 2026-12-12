-- QuestieDBTree :: Map
-- Opens the world map at a quest giver's location and drops a marker on it.
--
-- TomTom, if installed, additionally gets a waypoint so the arrow points the
-- way. The marker itself is ours, so this works with or without TomTom.

local ADDON_NAME, QDT = ...

local Map = {}
QDT.Map = Map

local PIN_ICON = "Interface\\GossipFrame\\AvailableQuestIcon"
local WHITE = "Interface\\Buttons\\WHITE8X8"

local pin

--------------------------------------------------------------------------------
-- Area id -> map id
--------------------------------------------------------------------------------

--- QuestieDB stores spawns against AreaTable ids; the map wants UiMapIDs.
--- The lookup table is reached through QuestieDB's ZoneDB support module. Its
--- internal layout is not documented, so every step is guarded.
local function areaTable()
    local lib = QDT.lib or QDT:GetLib()
    if not lib or not lib.Support or type(lib.Support.Get) ~= "function" then return nil end
    local ok, zdb = pcall(lib.Support.Get, "ZoneDB")
    if not ok or type(zdb) ~= "table" then return nil end
    local priv = zdb.private
    if type(priv) == "table" and type(priv.areaIdToUiMapId) == "table" then
        return priv.areaIdToUiMapId
    end
    return nil
end

local reverse -- [uiMapId] = areaId, built on first use

--- The reverse of UiMapId: which AreaTable id does a UiMapID correspond to?
function Map:AreaId(uiMapId)
    if not uiMapId then return nil end
    if not reverse then
        local tbl = areaTable()
        if not tbl then return nil end -- try again later; QuestieDB may not be ready
        reverse = {}
        for areaId, mapId in pairs(tbl) do
            if type(mapId) == "table" then mapId = mapId[1] end
            if type(mapId) == "number" and reverse[mapId] == nil then reverse[mapId] = areaId end
        end
    end
    return reverse[uiMapId]
end

function Map:UiMapId(areaId)
    if not areaId or areaId <= 0 then return nil end
    local tbl = areaTable()
    local uiMapId = tbl and tbl[areaId]
    if type(uiMapId) == "table" then uiMapId = uiMapId[1] end
    if type(uiMapId) == "number" and uiMapId > 0 then return uiMapId end
    return nil
end

--------------------------------------------------------------------------------
-- The marker
--------------------------------------------------------------------------------

local function mapCanvas()
    local wmf = _G.WorldMapFrame
    if not wmf then return nil end
    local container = wmf.ScrollContainer
    if container and container.Child then return container.Child end
    return container -- older layouts put the map straight on the container
end

-- The marker cannot drive its own updates: OnUpdate does not run on a hidden
-- frame, so the first time it hid itself (wrong map, canvas not sized yet) it
-- would never come back. A separate always-shown ticker owns the work.
local ticker = CreateFrame("Frame")
ticker:Hide()
local clock = 0

ticker:SetScript("OnUpdate", function(_, elapsed)
    clock = clock + elapsed
    Map:UpdatePin(clock)
end)

local function ensurePin()
    if pin and pin:GetParent() then return pin end
    local canvas = mapCanvas()
    if not canvas then return nil end

    pin = CreateFrame("Button", nil, canvas)
    Map.pin = pin -- handy for inspection and tests
    pin:SetSize(24, 24)
    -- The map stacks a lot of its own frames on this canvas; Questie uses the
    -- same trick to get its icons on top of them.
    pin:SetFrameStrata("FULLSCREEN")
    pin:SetFrameLevel(2100)

    pin.glow = pin:CreateTexture(nil, "BACKGROUND")
    pin.glow:SetTexture(WHITE)
    pin.glow:SetVertexColor(1, 0.82, 0.2)
    pin.glow:SetPoint("CENTER")
    pin.glow:SetSize(24, 24)

    pin.icon = pin:CreateTexture(nil, "ARTWORK")
    pin.icon:SetTexture(PIN_ICON)
    pin.icon:SetAllPoints()

    pin:EnableMouse(true)
    pin:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    pin:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(self.title or "Quest giver", 1, 0.86, 0.3)
        if self.zoneName then
            GameTooltip:AddLine(("%s  %.1f, %.1f"):format(self.zoneName, self.px or 0, self.py or 0),
                0.7, 0.75, 0.85)
        end
        GameTooltip:AddLine("Click to remove this marker", 0.5, 0.6, 0.5)
        GameTooltip:Show()
    end)
    pin:SetScript("OnLeave", function() GameTooltip:Hide() end)
    pin:SetScript("OnClick", function() Map:ClearPin() end)

    return pin
end

function Map:ClearPin()
    ticker:Hide()
    if pin then
        pin:Hide()
        pin.mapId = nil
    end
end

--- Keep the marker on its spot and blinking, and out of sight when the map is
--- closed or showing somewhere else.
function Map:UpdatePin(t)
    if not pin or not pin.mapId then return end

    local wmf = _G.WorldMapFrame
    if not wmf or not wmf:IsShown() then pin:Hide() return end

    if wmf.GetMapID then
        local shown = wmf:GetMapID()
        if shown and shown ~= pin.mapId then pin:Hide() return end
    end

    -- The canvas has no size for a frame or two after the map opens.
    local canvas = pin:GetParent()
    local w, h = canvas:GetWidth(), canvas:GetHeight()
    if not w or w <= 0 or not h or h <= 0 then pin:Hide() return end

    pin:ClearAllPoints()
    pin:SetPoint("CENTER", canvas, "TOPLEFT", pin.nx * w, -pin.ny * h)
    pin:Show()

    if t then
        -- A ring pinging outwards, and the icon itself blinking under it.
        local ping = (t * 1.5) % 1
        local size = 22 + 30 * ping
        pin.glow:SetSize(size, size)
        pin.glow:SetAlpha(0.55 * (1 - ping))
        pin.icon:SetAlpha(0.45 + 0.55 * (math.sin(t * 5) * 0.5 + 0.5))
    end
end

function Map:SetPin(uiMapId, x, y, title, zoneName)
    local p = ensurePin()
    if not p then
        QDT:Print("|cffff8866could not attach a marker to the world map on this client.|r")
        return false
    end
    p.mapId = uiMapId
    p.nx, p.ny = x / 100, y / 100
    p.px, p.py = x, y
    p.title = title
    p.zoneName = zoneName
    clock = 0
    ticker:Show()
    self:UpdatePin(clock)
    return true
end

--------------------------------------------------------------------------------
-- Keeping out of the map's way
--------------------------------------------------------------------------------

local hooked = false

--- Watch the world map opening and closing so the QuestieDBTree window can drop
--- below it and come back. Installed lazily: on some clients the map frame is
--- only created when it is first used.
function Map:EnsureHooks()
    if hooked then return end
    local wmf = _G.WorldMapFrame
    if not wmf or type(wmf.HookScript) ~= "function" then return end
    hooked = true
    wmf:HookScript("OnShow", function() QDT.UI:YieldToMap(true) end)
    wmf:HookScript("OnHide", function() QDT.UI:YieldToMap(false) end)
end

--------------------------------------------------------------------------------
-- Public entry point
--------------------------------------------------------------------------------

--- Open the world map at `areaId` and mark (x, y). Coordinates are 0-100.
function Map:Goto(areaId, x, y, title, zoneName)
    local uiMapId = self:UiMapId(areaId)
    if not uiMapId then
        QDT:Print(("No world map is known for %s."):format(zoneName or "that area"))
        return false
    end

    -- TomTom gives the crazy arrow and a minimap dot when it is installed.
    if _G.TomTom and TomTom.AddWaypoint then
        pcall(TomTom.AddWaypoint, TomTom, uiMapId, x / 100, y / 100, {
            title = title,
            from = "QuestieDBTree",
            persistent = false,
            crazy = true,
        })
    end

    self:EnsureHooks()

    local wmf = _G.WorldMapFrame
    if wmf then
        if not wmf:IsShown() then
            if _G.ShowUIPanel then ShowUIPanel(wmf) else wmf:Show() end
        end
        if wmf.SetMapID then wmf:SetMapID(uiMapId) end
        -- OnShow only fires on a transition; the map may already have been open.
        QDT.UI:YieldToMap(true)
    end

    self:SetPin(uiMapId, x, y, title, zoneName)
    return true
end
