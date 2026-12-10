local ADDON, ns = ...

--------------------------------------------------------------------------------
-- MinimapButton — Standalone Minimap Icon, Orbit Dragging & Quick Menu
--
-- Memory-only `:Init()` at file load; lazily creates `CombeeMinimapButton`
-- on `:Bootstrap()` / `:UpdateVisibility()` only when `showMinimapButton` is on.
--------------------------------------------------------------------------------

local UI       = ns.UI
local Fill     = UI.Fill
local MakeText = UI.MakeText

local COMBEE_ICON_64 = "Interface\\AddOns\\" .. ADDON .. "\\Media\\CombeeIcon64"

local MINIMAP_ROUND = {
    ["ROUND"]                 = { true,  true,  true,  true  },
    ["SQUARE"]                = { false, false, false, false },
    ["CORNER-TOPRIGHT"]       = { true,  false, false, false },
    ["CORNER-TOPLEFT"]        = { false, true,  false, false },
    ["CORNER-BOTTOMLEFT"]     = { false, false, true,  false },
    ["CORNER-BOTTOMRIGHT"]    = { false, false, false, true  },
    ["SIDE-TOP"]              = { true,  true,  false, false },
    ["SIDE-LEFT"]             = { false, true,  true,  false },
    ["SIDE-BOTTOM"]           = { false, false, true,  true  },
    ["SIDE-RIGHT"]            = { true,  false, false, true  },
    ["TRICORNER-TOPRIGHT"]    = { true,  true,  false, true  },
    ["TRICORNER-TOPLEFT"]     = { true,  true,  true,  false },
    ["TRICORNER-BOTTOMLEFT"]  = { false, true,  true,  true  },
    ["TRICORNER-BOTTOMRIGHT"] = { true,  false, true,  true  },
}

local MinimapButtonClass = ns.Class("MinimapButton")
ns.MinimapButtonClass = MinimapButtonClass

function MinimapButtonClass:Init()
    self.btn               = nil
    self.menu              = nil
    self.rows              = {}
    self.hookedMinimapSize = false

    local selfRef = self
    self._onDragUpdateFn = function(btnFrame)
        selfRef:OnDragUpdate(btnFrame)
    end
    self._onSizeChangedFn = function()
        selfRef:UpdatePosition()
    end
    self._closeMenuFn = function()
        selfRef:CloseMenu()
    end
end

function MinimapButtonClass:CloseMenu()
    if self.menu then
        self.menu:Hide()
    end
end

function MinimapButtonClass:UpdatePosition()
    if not self.btn or not Minimap or not ns.db then return end
    local angle = math.rad(ns.db.minimapAngle or 235)
    local x, y  = math.cos(angle), math.sin(angle)
    local w     = (Minimap:GetWidth() / 2) + 5
    local h     = (Minimap:GetHeight() / 2) + 5
    local shape = (type(GetMinimapShape) == "function" and GetMinimapShape()) or "ROUND"
    local q     = (y >= 0) and (x >= 0 and 1 or 2) or (x < 0 and 3 or 4)
    local round = (MINIMAP_ROUND[shape] or MINIMAP_ROUND.ROUND)[q]
    if round then
        x, y = x * w, y * h
    else
        local d = math.sqrt(2)
        x = ns.Clamp(x * w * d, -w, w)
        y = ns.Clamp(y * h * d, -h, h)
    end
    self.btn:ClearAllPoints()
    self.btn:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

function MinimapButtonClass:OnDragUpdate(btnFrame)
    if IsMouseButtonDown then
        local okD, down = pcall(IsMouseButtonDown, "LeftButton")
        if okD and (not ns.SafeBool(down)) then
            btnFrame:SetScript("OnUpdate", nil)
            return
        end
    end
    if not Minimap or not ns.db then return end
    local rawMX, rawMY = Minimap:GetCenter()
    local mx    = ns.SafeNumber(rawMX)
    local my    = ns.SafeNumber(rawMY)
    local scale = ns.SafeNumber(Minimap:GetEffectiveScale())
    local rawX, rawY = GetCursorPosition()
    local cx = ns.SafeNumber(rawX)
    local cy = ns.SafeNumber(rawY)
    if mx and my and cx and cy and scale and scale > 0 then
        ns.db.minimapAngle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
        self:UpdatePosition()
    end
end

function MinimapButtonClass:BuildMenuItems()
    local items = {
        {
            label   = "Settings",
            onClick = function()
                if ns.Options then ns.Options:Toggle() end
            end,
        },
    }
    if ns.IsFeatureActive("damageMeter") then
        items[#items + 1] = {
            label   = "Toggle damage meter",
            onClick = function()
                if ns.DamageMeter then ns.DamageMeter:Toggle() end
            end,
        }
    end
    if ns.IsServiceActive("timeline") and ns.Timeline then
        items[#items + 1] = {
            label   = "Last combat timeline",
            onClick = function()
                if ns.Timeline then ns.Timeline:Open() end
            end,
        }
    end
    return items
end

function MinimapButtonClass:EnsureMenu()
    if self.menu then return self.menu end
    local selfRef = self

    -- Transient `TOOLTIP`-strata popup: intentionally NOT added to `UISpecialFrames`
    local menu = CreateFrame("Frame", "CombeeMinimapMenu", UIParent, "BackdropTemplate")
    self.menu = menu
    menu:SetSize(176, 82)
    menu:SetFrameStrata("TOOLTIP")
    menu:SetFrameLevel(12)
    menu:SetClampedToScreen(true)
    menu:Hide()

    UI.AttachOutsideClickCloser(menu, self._closeMenuFn, function()
        return selfRef.btn and UI.IsMouseOverSafe(selfRef.btn)
    end)
    UI.RegisterPopupMenu(menu, self._closeMenuFn)
    ns.ApplyChrome(menu, "menu")
    return menu
end

function MinimapButtonClass:ToggleMenu()
    local menu = self:EnsureMenu()
    UI.CloseAllPopupMenus(menu)
    if menu:IsShown() then
        self:CloseMenu()
        return
    end

    local th = ns.GetTheme()
    ns.ApplyChrome(menu, "menu")

    local menuItems = self:BuildMenuItems()
    local selfRef   = self
    for i = 1, math.max(#menuItems, #self.rows) do
        local row = self.rows[i]
        if i <= #menuItems then
            local item = menuItems[i]
            if not row then
                row = CreateFrame("Button", nil, menu)
                row:SetHeight(24)
                row.bg   = Fill(row, th.menu, 0)
                row.text = MakeText(row, 11, th.text, "LEFT", true)
                row.text:SetPoint("LEFT", 10, 0)
                row.text:SetPoint("RIGHT", -8, 0)
                row:SetScript("OnEnter", function(r)
                    local cur = ns.GetTheme()
                    local hov = cur.menuHov
                    r.bg:SetColorTexture(hov[1], hov[2], hov[3], hov[4] or 0.85)
                    r.text:SetTextColor(cur.accent[1], cur.accent[2], cur.accent[3], 1)
                end)
                row:SetScript("OnLeave", function(r)
                    local cur = ns.GetTheme()
                    r.bg:SetColorTexture(cur.menu[1], cur.menu[2], cur.menu[3], 0)
                    r.text:SetTextColor(cur.text[1], cur.text[2], cur.text[3], 1)
                end)
                row:SetScript("OnClick", function(r)
                    selfRef:CloseMenu()
                    if r.onClick then r.onClick() end
                end)
                self.rows[i] = row
            end
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", menu, "TOPLEFT", 4, -5 - (i - 1) * 24)
            row:SetPoint("TOPRIGHT", menu, "TOPRIGHT", -4, -5 - (i - 1) * 24)
            row.bg:SetColorTexture(th.menu[1], th.menu[2], th.menu[3], 0)
            row.text:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
            row.text:SetText(item.label)
            row.onClick = item.onClick
            row:Show()
        elseif row then
            row.onClick = nil
            row:Hide()
        end
    end

    menu:SetSize(176, (#menuItems * 24) + 10)
    menu:ClearAllPoints()
    menu:SetPoint("TOPRIGHT", self.btn, "BOTTOMLEFT", 4, -2)
    menu:Show()
end

function MinimapButtonClass:EnsureButton()
    if self.btn or not Minimap then return self.btn end
    local selfRef = self

    local btn = CreateFrame("Button", "CombeeMinimapButton", Minimap)
    self.btn = btn
    btn:SetSize(31, 31)
    btn:SetFrameStrata("MEDIUM")
    btn:SetFrameLevel(8)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:RegisterForDrag("LeftButton")

    local bg = btn:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(20, 20)
    bg:SetPoint("TOPLEFT", 7, -6)

    local icon = btn:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(COMBEE_ICON_64)
    icon:SetTexCoord(0.14, 0.90, 0.10, 0.86)
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER", bg, "CENTER", 0, 0)

    local border = btn:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    btn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    btn:SetScript("OnDragStart", function(b)
        selfRef:CloseMenu()
        b:SetScript("OnUpdate", selfRef._onDragUpdateFn)
    end)
    btn:SetScript("OnDragStop", function(b)
        b:SetScript("OnUpdate", nil)
    end)
    btn:SetScript("OnHide", function(b)
        b:SetScript("OnUpdate", nil)
    end)
    btn:SetScript("OnClick", function(b)
        UI.HideTooltipIfOwned(b)
        selfRef:ToggleMenu()
    end)
    btn:SetScript("OnEnter", function(b)
        if not GameTooltip or (selfRef.menu and selfRef.menu:IsShown()) then return end
        local th = ns.GetTheme()
        GameTooltip:SetOwner(b, "ANCHOR_LEFT")
        GameTooltip:AddLine(th.accentHex .. "Combee|r", 1, 1, 1)
        GameTooltip:AddLine("Click: open menu", 0.85, 0.90, 0.95)
        GameTooltip:AddLine("Drag: move button", 0.65, 0.70, 0.76)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function(b)
        UI.HideTooltipIfOwned(b)
    end)

    if (not self.hookedMinimapSize) and Minimap.HookScript then
        self.hookedMinimapSize = true
        Minimap:HookScript("OnSizeChanged", self._onSizeChangedFn)
    end

    return btn
end

function MinimapButtonClass:UpdateVisibility()
    if ns.db and ns.db.showMinimapButton ~= false then
        local btn = self:EnsureButton()
        if btn then
            self:UpdatePosition()
            btn:Show()
        end
    else
        self:CloseMenu()
        if self.btn then
            self.btn:Hide()
        end
    end
end

function MinimapButtonClass:ApplyTheme()
    if not self.menu then return end
    local th = ns.GetTheme()
    ns.ApplyChrome(self.menu, "menu")
    for i = 1, #self.rows do
        local row = self.rows[i]
        row.bg:SetColorTexture(th.menu[1], th.menu[2], th.menu[3], 0)
        row.text:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
    end
end

function MinimapButtonClass:Bootstrap()
    self:UpdateVisibility()
end

local MinimapButton = MinimapButtonClass:New()
ns.MinimapButton = MinimapButton
