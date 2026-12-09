local ADDON, ns = ...

local O = {}
ns.Options = O

local UI = ns.UI
local Fill = UI.Fill
local Border = UI.Border
local SetEdgesColor = UI.SetEdgesColor
local MakeText = UI.MakeText

local COMBEE_ICON_64  = "Interface\\AddOns\\" .. ADDON .. "\\Media\\CombeeIcon64"
local COMBEE_ICON_128 = "Interface\\AddOns\\" .. ADDON .. "\\Media\\CombeeIcon128"

local win
local controls = {}
local themeUpdaters = {}
local tabButtons = {}
local tabPages = {}
local tabFeatureGates = {}
local activeTabKey = "GENERAL"
local dropdownMenu
local dropdownRows = {}
local activeDropdown = nil
local minimapBtn
local minimapMenu
local minimapRows = {}
local activeColorPickerTarget = nil
local activeColorPickerOrig = nil
local hookedColorPickerHide = false

local function RegisterThemed(fn)
    themeUpdaters[#themeUpdaters + 1] = fn
    fn(ns.GetTheme())
end

local function PaintControlSurface(bg, edges, th, hovered)
    if hovered then
        if th.isBlizzard then
            bg:SetColorTexture(0.18, 0.14, 0.10, 1)
        else
            bg:SetColorTexture(th.btnHov[1], th.btnHov[2], th.btnHov[3], 1)
        end
        SetEdgesColor(edges, th.accent, 0.95)
    else
        if th.isBlizzard then
            bg:SetColorTexture(0.11, 0.09, 0.07, 0.95)
        else
            bg:SetColorTexture(th.btn[1], th.btn[2], th.btn[3], 1)
        end
        SetEdgesColor(edges, th.line, 1)
    end
end

local function CreateCheckIndicator(parent, anchorPoint, x, y)
    local cur = ns.GetTheme()
    local pt = anchorPoint or "LEFT"
    local box = CreateFrame("Frame", nil, parent)
    box:SetSize(16, 16)
    box:SetPoint(pt, parent, pt, x or 0, y or 0)
    box.bg = Fill(box, cur.btn)
    box.edges = Border(box, cur.line)

    local fill = box:CreateTexture(nil, "ARTWORK")
    fill:SetPoint("TOPLEFT", 3, -3)
    fill:SetPoint("BOTTOMRIGHT", -3, 3)
    fill:SetColorTexture(cur.accent[1], cur.accent[2], cur.accent[3], 1)
    fill:Hide()
    box.fill = fill

    -- Blizzard native minimal checkbox box & crisp gold checkmark
    local blizzBox = box:CreateTexture(nil, "BACKGROUND", nil, 1)
    blizzBox:SetAllPoints(box)
    blizzBox:Hide()
    box.hasBlizzBoxAtlas = ns.TrySetAtlas(blizzBox, { "checkbox-minimal" }, false)
    box.blizzBox = blizzBox

    local blizzCheck = box:CreateTexture(nil, "OVERLAY", nil, 2)
    blizzCheck:SetPoint("CENTER", box, "CENTER", 0, 0)
    blizzCheck:SetSize(14, 14)
    if not ns.TrySetAtlas(blizzCheck, { "checkmark-minimal" }, false) then
        blizzCheck:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
        blizzCheck:SetSize(18, 18)
        blizzCheck:SetVertexColor(1.00, 0.86, 0.14, 1)
    end
    blizzCheck:Hide()
    box.blizzCheck = blizzCheck

    function box:Paint(th, checked, hovered)
        if th.isBlizzard then
            self.fill:Hide()
            if self.hasBlizzBoxAtlas then
                self.bg:SetAlpha(0)
                SetEdgesColor(self.edges, th.line, 0)
                self.blizzBox:SetVertexColor(hovered and 1.25 or 1, hovered and 1.20 or 1, hovered and 1.15 or 1, 1)
                self.blizzBox:Show()
            else
                self.blizzBox:Hide()
                self.bg:SetAlpha(1)
                self.bg:SetColorTexture(hovered and 0.16 or 0.08, hovered and 0.13 or 0.07, hovered and 0.10 or 0.06, 0.96)
                local edgeCol = hovered and th.accent or { 0.50, 0.41, 0.29 }
                SetEdgesColor(self.edges, edgeCol, 0.95)
            end
            self.blizzCheck:SetShown(checked == true)
        else
            self.blizzBox:Hide()
            self.blizzCheck:Hide()
            self.bg:SetAlpha(1)
            PaintControlSurface(self.bg, self.edges, th, hovered)
            self.fill:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 1)
            self.fill:SetShown(checked == true)
            if checked or hovered then
                SetEdgesColor(self.edges, th.accent, 0.95)
            end
        end
    end
    return box
end

local function MakeButton(parent, width, height, label, onClick, blizzKind)
    local th = ns.GetTheme()
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(width, height)
    b.bg = Fill(b, th.btn)
    b.edges = Border(b, th.line)
    b.label = MakeText(b, 11, th.btnText, "CENTER", true)
    b.label:SetPoint("CENTER")
    b.label:SetText(label)
    ns.EnsureBlizzButtonSkin(b, blizzKind or "red")

    b.selected = false
    b.isDown = false
    function b:SetText(txt)
        self.label:SetText(txt)
    end
    function b:Paint(hovered)
        local cur = ns.GetTheme()
        local isHov = (hovered == true) or (hovered == nil and self:IsMouseOver())
        if cur.isBlizzard then
            local state = self.isDown and "pressed" or (isHov and "hover" or "normal")
            local handled = ns.PaintBlizzButtonSkin(self, state, self.selected)
            self.bg:SetAlpha(0)
            SetEdgesColor(self.edges, cur.line, 0)
            if (blizzKind == "close") and handled then
                self.label:Hide()
            else
                self.label:Show()
                if self.selected or isHov then
                    self.label:SetTextColor(1.00, 0.96, 0.80, 1)
                else
                    self.label:SetTextColor(cur.btnText[1], cur.btnText[2], cur.btnText[3], 1)
                end
            end
            return
        end
        ns.PaintBlizzButtonSkin(self, "normal", false)
        self.bg:SetAlpha(1)
        self.label:Show()
        if self.selected then
            self.bg:SetColorTexture(cur.accent[1] * 0.28, cur.accent[2] * 0.28, cur.accent[3] * 0.28, 1)
            SetEdgesColor(self.edges, cur.accent, 0.95)
            self.label:SetTextColor(1, 1, 1, 1)
        elseif isHov then
            self.bg:SetColorTexture(cur.btnHov[1], cur.btnHov[2], cur.btnHov[3], 1)
            SetEdgesColor(self.edges, cur.line, 1)
            self.label:SetTextColor(cur.btnText[1], cur.btnText[2], cur.btnText[3], 1)
        else
            self.bg:SetColorTexture(cur.btn[1], cur.btn[2], cur.btn[3], 1)
            SetEdgesColor(self.edges, cur.line, 1)
            self.label:SetTextColor(cur.btnText[1], cur.btnText[2], cur.btnText[3], 1)
        end
    end

    function b:SetSelected(sel)
        self.selected = sel and true or false
        self:Paint()
    end

    b:SetScript("OnEnter", function(self) self:Paint(true) end)
    b:SetScript("OnLeave", function(self)
        self.isDown = false
        self:Paint(false)
    end)
    b:SetScript("OnMouseDown", function(self)
        self.isDown = true
        self:Paint(true)
    end)
    b:SetScript("OnMouseUp", function(self)
        self.isDown = false
        self:Paint(self:IsMouseOver())
    end)
    b:SetScript("OnClick", function(self)
        if onClick then onClick(self) end
    end)

    RegisterThemed(function() b:Paint(false) end)
    return b
end

--------------------------------------------------------------------------------
-- Custom sleek popup menus (themed live, zero UIDropDownMenu taint)
--------------------------------------------------------------------------------
local CloseMinimapMenu

local function CloseDropdown()
    activeDropdown = nil
    if dropdownMenu then dropdownMenu:Hide() end
end

CloseMinimapMenu = function()
    if minimapMenu then minimapMenu:Hide() end
end

local function PaintDropdownRows(th)
    for _, row in ipairs(dropdownRows) do
        if row:IsShown() then
            if row.isSelected then
                row.bg:SetColorTexture(th.accent[1] * 0.22, th.accent[2] * 0.22, th.accent[3] * 0.22, 1)
                row.text:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
            else
                row.bg:SetColorTexture(th.menu[1], th.menu[2], th.menu[3], 0)
                row.text:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
            end
        end
    end
end

local function EnsureDropdownMenu()
    if dropdownMenu then return end

    dropdownMenu = CreateFrame("Frame", "CombeeDropdownMenu", UIParent, "BackdropTemplate")
    dropdownMenu:SetFrameStrata("TOOLTIP")
    dropdownMenu:SetFrameLevel(10)
    dropdownMenu:SetClampedToScreen(true)
    dropdownMenu:SetScript("OnHide", function()
        activeDropdown = nil
    end)
    dropdownMenu:Hide()
    UI.AttachOutsideClickCloser(dropdownMenu, CloseDropdown, function()
        return activeDropdown and activeDropdown.btn and activeDropdown.btn:IsMouseOver()
    end)
    UI.RegisterPopupMenu(dropdownMenu, CloseDropdown)
    if UISpecialFrames then
        table.insert(UISpecialFrames, "CombeeDropdownMenu")
    end
    ns.ApplyChrome(dropdownMenu, "menu")
end

local function OpenDropdown(dd)
    EnsureDropdownMenu()
    UI.CloseAllPopupMenus(dropdownMenu)
    if activeDropdown == dd and dropdownMenu:IsShown() then
        CloseDropdown()
        return
    end
    activeDropdown = dd
    ns.ApplyChrome(dropdownMenu, "menu")

    local cur = ns.GetTheme()
    local items = dd.items or {}
    local rowH = 22
    local menuW = dd.btn:GetWidth()
    local menuH = (#items * rowH) + 10

    dropdownMenu:SetSize(menuW, menuH)
    dropdownMenu:ClearAllPoints()
    dropdownMenu:SetPoint("TOPLEFT", dd.btn, "BOTTOMLEFT", 0, -2)

    for i = 1, math.max(#items, #dropdownRows) do
        local row = dropdownRows[i]
        if i <= #items then
            local item = items[i]
            if not row then
                row = CreateFrame("Button", nil, dropdownMenu)
                row:SetHeight(rowH)
                row.bg = Fill(row, cur.menu, 0)
                row.text = MakeText(row, 11, cur.text, "LEFT", true)
                row.text:SetPoint("LEFT", 8, 0)
                row.text:SetPoint("RIGHT", -8, 0)
                row:SetScript("OnEnter", function(self)
                    local th = ns.GetTheme()
                    if th.isBlizzard then
                        self.bg:SetColorTexture(0.32, 0.24, 0.14, 0.72)
                    else
                        self.bg:SetColorTexture(th.btnHov[1], th.btnHov[2], th.btnHov[3], 0.85)
                    end
                end)
                row:SetScript("OnLeave", function(self)
                    local th = ns.GetTheme()
                    if self.isSelected then
                        self.bg:SetColorTexture(th.accent[1] * 0.22, th.accent[2] * 0.22, th.accent[3] * 0.22, 0.85)
                    else
                        self.bg:SetColorTexture(th.menu[1], th.menu[2], th.menu[3], 0)
                    end
                end)
                dropdownRows[i] = row
            end

            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", dropdownMenu, "TOPLEFT", 5, -5 - (i - 1) * rowH)
            row:SetPoint("TOPRIGHT", dropdownMenu, "TOPRIGHT", -5, -5 - (i - 1) * rowH)
            row.text:SetText(item.label)
            row.isSelected = (dd.value == item.value)

            row:SetScript("OnClick", function()
                dd:SetValue(item.value)
                CloseDropdown()
                if dd.onSelect then
                    dd.onSelect(item.value)
                end
            end)
            row:Show()
        elseif row then
            row:Hide()
        end
    end

    PaintDropdownRows(cur)
    dropdownMenu:Show()
end

local function MakeDropdown(parent, totalWidth, label, items, onSelect, labelWidth)
    local cur = ns.GetTheme()
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(totalWidth, 24)
    holder.items = items
    holder.onSelect = onSelect
    holder.value = nil

    local lbl = MakeText(holder, 11, cur.dim, "LEFT", true)
    lbl:SetPoint("LEFT", holder, "LEFT", 0, 0)
    lbl:SetText(label)

    local btnW = totalWidth - (labelWidth or 82)
    local btn = CreateFrame("Button", nil, holder)
    btn:SetSize(btnW, 22)
    btn:SetPoint("RIGHT", holder, "RIGHT", 0, 0)
    btn.bg = Fill(btn, cur.btn)
    btn.edges = Border(btn, cur.line)
    ns.EnsureBlizzButtonSkin(btn, "control")

    local valFS = MakeText(btn, 11, cur.text, "LEFT", true)
    valFS:SetPoint("LEFT", 8, 0)
    valFS:SetPoint("RIGHT", -20, 0)

    local arrow = MakeText(btn, 10, cur.dim, "RIGHT", true)
    arrow:SetPoint("RIGHT", -7, 0)
    arrow:SetText("v")

    local function PaintState(hovered)
        local th = ns.GetTheme()
        local lblCol = th.isBlizzard and th.label or th.dim
        lbl:SetTextColor(lblCol[1], lblCol[2], lblCol[3], 1)
        if th.isBlizzard then
            ns.PaintBlizzButtonSkin(btn, hovered and "hover" or "normal", false)
            btn.bg:SetAlpha(0)
            SetEdgesColor(btn.edges, th.line, 0)
            valFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
            arrow:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
        else
            ns.PaintBlizzButtonSkin(btn, "normal", false)
            btn.bg:SetAlpha(1)
            PaintControlSurface(btn.bg, btn.edges, th, hovered)
            valFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
            local ac = hovered and th.accent or th.dim
            arrow:SetTextColor(ac[1], ac[2], ac[3], 1)
        end
    end

    btn:SetScript("OnEnter", function() PaintState(true) end)
    btn:SetScript("OnLeave", function() PaintState(false) end)
    btn:SetScript("OnClick", function()
        OpenDropdown(holder)
    end)

    RegisterThemed(function() PaintState(false) end)

    holder.btn = btn
    function holder:SetValue(val)
        self.value = val
        local display = tostring(val or "")
        for _, item in ipairs(self.items) do
            if item.value == val then
                display = item.label
                break
            end
        end
        valFS:SetText(display)
    end

    return holder
end

local function MakeCheckbox(parent, width, label, onToggle)
    local cur = ns.GetTheme()
    local row = CreateFrame("Button", nil, parent)
    row:SetSize(width, 21)

    local box = CreateCheckIndicator(row, "LEFT", 0, 0)

    local text = MakeText(row, 11, cur.text, "LEFT", true)
    text:SetPoint("LEFT", box, "RIGHT", 8, 0)
    text:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    text:SetText(label)

    row.checked = false
    row.disabled = false
    row.disabledTooltip = nil
    function row:Paint(hovered)
        local th = ns.GetTheme()
        if self.disabled then
            text:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.48)
            box:SetAlpha(0.40)
            box:Paint(th, false, false)
        else
            local col = th.isBlizzard and th.label or th.text
            text:SetTextColor(col[1], col[2], col[3], 1)
            box:SetAlpha(1)
            box:Paint(th, self.checked, hovered == true)
        end
    end

    function row:SetChecked(val)
        self.checked = val and true or false
        self:Paint(self:IsMouseOver())
    end

    function row:SetDisabled(disabled, tooltipText)
        self.disabled = disabled and true or false
        self.disabledTooltip = tooltipText
        self:Paint(self:IsMouseOver())
    end

    row:SetScript("OnEnter", function(self)
        if self.disabled then
            if self.disabledTooltip and GameTooltip then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:ClearLines()
                GameTooltip:AddLine("Requires Live Damage Meter", 1.00, 0.82, 0.25)
                GameTooltip:AddLine(self.disabledTooltip, 0.82, 0.86, 0.90, true)
                GameTooltip:Show()
            end
            return
        end
        self:Paint(true)
    end)
    row:SetScript("OnLeave", function(self)
        if self.disabled then
            UI.HideTooltipIfOwned(self)
            return
        end
        self:Paint(false)
    end)
    row:SetScript("OnClick", function(self)
        if self.disabled then return end
        CloseDropdown()
        self:SetChecked(not self.checked)
        if onToggle then onToggle(self.checked) end
    end)

    RegisterThemed(function() row:Paint(false) end)
    return row
end

local function MakeSlider(parent, width, label, minV, maxV, step, fmt, onChange)
    local cur = ns.GetTheme()
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(width, 33)

    local title = MakeText(holder, 11, cur.dim, "LEFT", true)
    title:SetPoint("TOPLEFT", 0, 0)
    title:SetText(label)

    local valText = MakeText(holder, 11, cur.text, "RIGHT", true)
    valText:SetPoint("TOPRIGHT", 0, 0)

    local slider = CreateFrame("Slider", nil, holder)
    slider:SetOrientation("HORIZONTAL")
    slider:SetSize(width, 14)
    slider:SetPoint("TOPLEFT", 0, -14)
    slider:SetMinMaxValues(minV, maxV)
    slider:SetValueStep(step)
    slider:SetObeyStepOnDrag(true)

    local trackFrame = CreateFrame("Frame", nil, holder)
    trackFrame:SetHeight(6)
    trackFrame:SetPoint("LEFT", slider, "LEFT", 0, 0)
    trackFrame:SetPoint("RIGHT", slider, "RIGHT", 0, 0)
    trackFrame:SetFrameLevel(holder:GetFrameLevel() + 1)
    trackFrame:EnableMouse(false)
    slider:SetFrameLevel(holder:GetFrameLevel() + 2)

    local track = trackFrame:CreateTexture(nil, "BACKGROUND")
    track:SetAllPoints(trackFrame)
    track:SetColorTexture(cur.track[1], cur.track[2], cur.track[3], 1)
    local trackEdges = Border(trackFrame, cur.line, 0)

    local thumb = slider:CreateTexture(nil, "OVERLAY")
    thumb:SetSize(12, 12)
    thumb:SetColorTexture(cur.accent[1], cur.accent[2], cur.accent[3], 1)
    slider:SetThumbTexture(thumb)

    local hasBlizzThumbAtlas = ns.HasAtlas("Minimal_Slider_Thumb") or ns.HasAtlas("minimal-slider-thumb")

    RegisterThemed(function(th)
        if th.isBlizzard then
            title:SetTextColor(th.label[1], th.label[2], th.label[3], 1)
            valText:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
            trackFrame:SetHeight(6)
            track:SetColorTexture(0.09, 0.08, 0.07, 0.96)
            SetEdgesColor(trackEdges, { 0.46, 0.37, 0.25 }, 0.85)
            if hasBlizzThumbAtlas then
                thumb:SetSize(14, 14)
                if thumb.SetRotation then thumb:SetRotation(0) end
                ns.TrySetAtlas(thumb, { "Minimal_Slider_Thumb", "minimal-slider-thumb" }, false)
                thumb:SetVertexColor(1, 1, 1, 1)
            else
                thumb:SetSize(10, 10)
                thumb:SetColorTexture(0.86, 0.68, 0.44, 1)
                if thumb.SetRotation then thumb:SetRotation(math.pi / 4) end
            end
        else
            title:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
            valText:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
            trackFrame:SetHeight(4)
            track:SetColorTexture(th.track[1], th.track[2], th.track[3], 1)
            SetEdgesColor(trackEdges, th.line, 0)
            thumb:SetSize(12, 12)
            if thumb.SetRotation then thumb:SetRotation(0) end
            thumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 1)
        end
    end)

    local silent = false
    function holder:SetValueSilent(v)
        silent = true
        slider:SetValue(v)
        valText:SetText(fmt(v))
        silent = false
    end

    slider:SetScript("OnValueChanged", function(_, v)
        local snapped = math.floor((v / step) + 0.5) * step
        valText:SetText(fmt(snapped))
        if not silent and onChange then
            onChange(snapped)
        end
    end)

    return holder
end

local function OpenColorPicker(colorTable, onChanged)
    CloseDropdown()
    if not ColorPickerFrame then return end

    -- Preserve original rollback RGB if clicking the same swatch again while ColorPickerFrame is already open!
    local origR, origG, origB
    if ColorPickerFrame:IsShown() and activeColorPickerTarget == colorTable and activeColorPickerOrig then
        origR, origG, origB = activeColorPickerOrig[1], activeColorPickerOrig[2], activeColorPickerOrig[3]
    else
        origR, origG, origB = colorTable[1], colorTable[2], colorTable[3]
    end

    local function applyColor()
        local r, g, b = ColorPickerFrame:GetColorRGB()
        colorTable[1], colorTable[2], colorTable[3] = r, g, b
        if onChanged then onChanged() end
        ns.NotifySettingsChanged("colors")
    end

    local function cancelColor()
        colorTable[1], colorTable[2], colorTable[3] = origR, origG, origB
        if onChanged then onChanged() end
        ns.NotifySettingsChanged("colors")
    end

    if not hookedColorPickerHide and ColorPickerFrame.HookScript then
        hookedColorPickerHide = true
        ColorPickerFrame:HookScript("OnHide", function()
            activeColorPickerTarget = nil
            activeColorPickerOrig = nil
        end)
    end

    ColorPickerFrame:SetFrameStrata("FULLSCREEN_DIALOG")

    if ColorPickerFrame.SetupColorPickerAndShow then
        ColorPickerFrame:SetupColorPickerAndShow({
            r = origR,
            g = origG,
            b = origB,
            hasOpacity = false,
            swatchFunc = applyColor,
            cancelFunc = cancelColor,
        })
    else
        ColorPickerFrame.hasOpacity = false
        ColorPickerFrame.previousValues = { origR, origG, origB }
        ColorPickerFrame.func = applyColor
        ColorPickerFrame.cancelFunc = cancelColor
        ColorPickerFrame:SetColorRGB(origR, origG, origB)
        ColorPickerFrame:Hide()
        ColorPickerFrame:Show()
    end

    -- Assign AFTER SetupColorPickerAndShow / Hide()+Show() so internal OnHide does not clear active tracking!
    activeColorPickerTarget = colorTable
    activeColorPickerOrig = { origR, origG, origB }
end

local function MakeColorSwatch(parent, width, label, colorKey)
    local cur = ns.GetTheme()
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(width, 24)
    btn.bg = Fill(btn, cur.btn)
    btn.edges = Border(btn, cur.line)
    ns.EnsureBlizzButtonSkin(btn, "control")

    local swatch = btn:CreateTexture(nil, "ARTWORK")
    swatch:SetSize(16, 14)
    swatch:SetPoint("LEFT", 6, 0)

    local lbl = MakeText(btn, 11, cur.text, "LEFT", true)
    lbl:SetPoint("LEFT", swatch, "RIGHT", 8, 0)
    lbl:SetText(label)

    local function PaintState(hovered)
        local th = ns.GetTheme()
        if th.isBlizzard then
            ns.PaintBlizzButtonSkin(btn, hovered and "hover" or "normal", false)
            btn.bg:SetAlpha(0)
            SetEdgesColor(btn.edges, th.line, 0)
            lbl:SetTextColor(th.label[1], th.label[2], th.label[3], 1)
        else
            ns.PaintBlizzButtonSkin(btn, "normal", false)
            btn.bg:SetAlpha(1)
            PaintControlSurface(btn.bg, btn.edges, th, hovered)
            lbl:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
        end
    end

    RegisterThemed(function() PaintState(false) end)

    btn:SetScript("OnEnter", function() PaintState(true) end)
    btn:SetScript("OnLeave", function() PaintState(false) end)

    function btn:RefreshColor()
        local col = ns.db and ns.db.colors and ns.db.colors[colorKey]
        if col then
            swatch:SetColorTexture(col[1], col[2], col[3], 1)
        end
    end

    btn:SetScript("OnClick", function(self)
        local col = ns.db and ns.db.colors and ns.db.colors[colorKey]
        if not col then return end
        OpenColorPicker(col, function()
            self:RefreshColor()
        end)
    end)

    return btn
end

local function AddSectionHeading(parent, y, txt)
    local h = MakeText(parent, 12, ns.GetTheme().heading or ns.GetTheme().accent, "LEFT", true)
    h:SetPoint("TOPLEFT", 14, y)
    h:SetText(txt)

    local rule = parent:CreateTexture(nil, "BORDER")
    rule:SetHeight(1)
    rule:SetPoint("TOPLEFT", parent, "TOPLEFT", 14, y - 16)
    rule:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -14, y - 16)
    rule:Hide()

    RegisterThemed(function(th)
        local col = th.heading or th.accent
        h:SetTextColor(col[1], col[2], col[3], 1)
        if th.isBlizzard then
            rule:SetColorTexture(th.line[1], th.line[2], th.line[3], 0.58)
            rule:Show()
        else
            rule:Hide()
        end
    end)
    return y - 24
end

local function MakeNote(parent, width, y, txt)
    local fs = MakeText(parent, 10, ns.GetTheme().dim, "LEFT", false)
    fs:SetWidth(width)
    fs:SetPoint("TOPLEFT", 14, y)
    if fs.SetSpacing then fs:SetSpacing(2) end
    fs:SetText(txt)
    RegisterThemed(function(th) fs:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.92) end)
    return fs
end

local function MakeTabButton(parent, width, height, label, onClick)
    local th = ns.GetTheme()
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(width, height)
    b.bg = Fill(b, th.btn)
    b.edges = Border(b, th.line)
    b.accentBar = b:CreateTexture(nil, "OVERLAY")
    b.accentBar:SetHeight(2)
    b.accentBar:SetPoint("BOTTOMLEFT", 1, 1)
    b.accentBar:SetPoint("BOTTOMRIGHT", -1, 1)
    b.label = MakeText(b, 11, th.dim, "CENTER", true)
    b.label:SetPoint("CENTER", 0, 1)
    b.label:SetText(label)
    b.active = false

    function b:Paint()
        local cur = ns.GetTheme()
        self.accentBar:ClearAllPoints()
        if self.edges[2] then self.edges[2]:SetAlpha(1) end
        if cur.isBlizzard then
            -- Match Blizzard Options top folder tabs (Game / AddOns)
            self.accentBar:SetPoint("TOPLEFT", 1, -1)
            self.accentBar:SetPoint("TOPRIGHT", -1, -1)
            self.accentBar:SetHeight(1)
            self.accentBar:SetColorTexture(0.95, 0.78, 0.30, 0.85)
            if self.active then
                self.accentBar:Show()
                self.bg:SetColorTexture(0.18, 0.14, 0.11, 0.96)
                SetEdgesColor(self.edges, { 0.54, 0.43, 0.28 }, 0.95)
                if self.edges[2] then self.edges[2]:SetAlpha(0) end -- open bottom edge into panel
                self.label:SetTextColor(1.00, 0.97, 0.88, 1)
            else
                self.accentBar:Hide()
                self.bg:SetColorTexture(0.09, 0.07, 0.06, 0.78)
                SetEdgesColor(self.edges, cur.line, 0.70)
                self.label:SetTextColor(0.84, 0.73, 0.52, 1)
            end
        else
            self.accentBar:SetPoint("BOTTOMLEFT", 1, 1)
            self.accentBar:SetPoint("BOTTOMRIGHT", -1, 1)
            self.accentBar:SetHeight(2)
            self.accentBar:SetColorTexture(cur.accent[1], cur.accent[2], cur.accent[3], 1)
            if self.active then
                self.accentBar:Show()
                self.bg:SetColorTexture(cur.accent[1] * 0.20, cur.accent[2] * 0.20, cur.accent[3] * 0.20, 1)
                SetEdgesColor(self.edges, cur.accent, 0.85)
                self.label:SetTextColor(1, 1, 1, 1)
            else
                self.accentBar:Hide()
                self.bg:SetColorTexture(cur.card[1], cur.card[2], cur.card[3], 0.95)
                SetEdgesColor(self.edges, cur.line, 0.9)
                self.label:SetTextColor(cur.dim[1], cur.dim[2], cur.dim[3], 1)
            end
        end
    end

    b:SetScript("OnEnter", function(self)
        if not self.active then
            local cur = ns.GetTheme()
            if cur.isBlizzard then
                self.bg:SetColorTexture(0.15, 0.12, 0.09, 0.90)
                self.label:SetTextColor(1.00, 0.90, 0.58, 1)
            else
                self.bg:SetColorTexture(cur.btnHov[1], cur.btnHov[2], cur.btnHov[3], 0.9)
                self.label:SetTextColor(cur.text[1], cur.text[2], cur.text[3], 1)
            end
        end
    end)
    b:SetScript("OnLeave", function(self)
        self:Paint()
    end)
    b:SetScript("OnClick", function(self)
        if onClick then onClick(self) end
    end)

    RegisterThemed(function() b:Paint() end)
    return b
end

function O:SelectTab(tabKey)
    if not tabKey or not tabPages[tabKey] then return end
    CloseDropdown()
    activeTabKey = tabKey
    for k, page in pairs(tabPages) do
        page:SetShown(k == tabKey)
    end
    for k, btn in pairs(tabButtons) do
        btn.active = (k == tabKey)
        btn:Paint()
    end
end

local function MakeFeatureToggleRow(parent, width, spec)
    local cur = ns.GetTheme()
    local holder = CreateFrame("Button", nil, parent)
    holder:SetSize(width, 38)

    local box = CreateCheckIndicator(holder, "TOPLEFT", 0, -2)

    local statusFS = MakeText(holder, 10, cur.dim, "RIGHT", true)
    statusFS:SetPoint("TOPRIGHT", holder, "TOPRIGHT", 0, -3)

    local titleFS = MakeText(holder, 11, cur.text, "LEFT", true)
    titleFS:SetPoint("LEFT", box, "RIGHT", 8, 0)
    titleFS:SetPoint("RIGHT", statusFS, "LEFT", -6, 0)
    titleFS:SetText(spec.label or spec.key)

    local descFS = MakeText(holder, 9, cur.dim, "LEFT", true)
    descFS:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 23, -2)
    descFS:SetPoint("RIGHT", holder, "RIGHT", 0, 0)
    descFS:SetText(spec.summary or spec.description or "")

    holder.checked = true
    function holder:Paint(hovered)
        local th = ns.GetTheme()
        local state, enabled = ns.GetFeatureState(spec.key)
        self.checked = enabled

        local titleCol = th.isBlizzard and th.label or th.text
        titleFS:SetTextColor(titleCol[1], titleCol[2], titleCol[3], 1)
        descFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.88)
        box:Paint(th, enabled, hovered == true)

        if state == "LOADED" then
            statusFS:SetText("|cff48d888Loaded|r")
        elseif state == "PENDING_LOAD" or state == "PAUSED" then
            statusFS:SetText("|cfff0b840Reload UI|r")
        else
            statusFS:SetText("|cff88929eUnloaded|r")
        end
    end

    holder:SetScript("OnEnter", function(self)
        self:Paint(true)
    end)
    holder:SetScript("OnLeave", function(self)
        self:Paint(false)
    end)
    holder:SetScript("OnClick", function()
        CloseDropdown()
        ns.SetFeatureEnabled(spec.key, not ns.IsFeatureEnabled(spec.key))
    end)

    RegisterThemed(function() holder:Paint(false) end)
    return holder
end

local function AttachFeatureGate(page, tabKey, leftCard, rightCard, activeRoot)
    local feat = tabKey and ns.GetFeatureForTab and ns.GetFeatureForTab(tabKey) or nil
    if not feat then return end

    local gateCard = CreateFrame("Frame", nil, page, "BackdropTemplate")
    gateCard:SetAllPoints(page)
    gateCard:Hide()
    RegisterThemed(function() ns.ApplyChrome(gateCard, "card") end)

    local gTitle = MakeText(gateCard, 14, ns.GetTheme().accent, "CENTER", true)
    gTitle:SetPoint("TOP", gateCard, "TOP", 0, -108)
    gTitle:SetText(feat.label or feat.key)
    RegisterThemed(function(th) gTitle:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1) end)

    local gDesc = MakeText(gateCard, 11, ns.GetTheme().dim, "CENTER", false)
    gDesc:SetWidth(380)
    gDesc:SetPoint("TOP", gTitle, "BOTTOM", 0, -10)
    if gDesc.SetSpacing then gDesc:SetSpacing(3) end
    RegisterThemed(function(th) gDesc:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.95) end)

    local gActionBtn = MakeButton(gateCard, 230, 28, "Enable Feature", nil)
    gActionBtn:SetPoint("TOP", gDesc, "BOTTOM", 0, -22)
    gActionBtn:SetSelected(true)

    local gate = {
        spec = feat,
        activeRoot = activeRoot,
        leftCard = leftCard,
        rightCard = rightCard,
        gateCard = gateCard,
        descFS = gDesc,
        actionBtn = gActionBtn,
        state = "LOADED",
    }
    gActionBtn:SetScript("OnClick", function()
        if gate.state == "PENDING_LOAD" then
            if ReloadUI then ReloadUI() end
        elseif gate.state == "PAUSED" then
            ns.SetFeatureEnabled(feat.key, true)
        elseif gate.state == "UNLOADED" then
            ns.SetFeatureEnabled(feat.key, true)
            if ReloadUI then ReloadUI() end
        end
    end)
    tabFeatureGates[tabKey] = gate
end

local function MakeCardPair(parent, height)
    local h = height or 424
    local leftCard = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    leftCard:SetSize(258, h)
    leftCard:SetPoint("TOPLEFT", 0, 0)
    RegisterThemed(function() ns.ApplyChrome(leftCard, "card") end)

    local rightCard = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    rightCard:SetSize(258, h)
    rightCard:SetPoint("TOPRIGHT", 0, 0)
    RegisterThemed(function() ns.ApplyChrome(rightCard, "card") end)

    return leftCard, rightCard
end

local function MakeTabCards(page, tabKey)
    local leftCard, rightCard = MakeCardPair(page, 424)
    AttachFeatureGate(page, tabKey, leftCard, rightCard, nil)
    return leftCard, rightCard
end

local UNLOCK_SPECS = {
    all = {
        keys = nil,
        features = { "feeds", "combatSummary" },
        warnLabel = "Combat Feeds / Summary",
        unlockText = "Unlock Overlays",
        lockText = "Lock Overlays",
    },
    feed = {
        keys = { "feed" },
        features = { "feeds" },
        warnLabel = "Combat Feeds",
        unlockText = "Unlock",
        lockText = "Lock",
    },
    dot = {
        keys = { "dot" },
        features = { "feeds" },
        warnLabel = "Combat Feeds",
        unlockText = "Unlock DoT",
        lockText = "Lock DoT",
    },
    summary = {
        keys = { "summary" },
        features = { "combatSummary" },
        warnLabel = "Combat Summary Popup",
        unlockText = "Unlock",
        lockText = "Lock",
    },
    cooldown = {
        keys = { "cooldown" },
        features = { "feeds" },
        warnLabel = "Combat Feeds",
        unlockText = "Unlock",
        lockText = "Lock",
    },
}

local function ToggleOverlayUnlock(specKey)
    CloseDropdown()
    local spec = UNLOCK_SPECS[specKey]
    if not spec then return end

    local anyActive = false
    for i = 1, #spec.features do
        if ns.IsFeatureActive(spec.features[i]) then
            anyActive = true
            break
        end
    end
    if not anyActive then
        ns.WarnFeaturesInactive(spec.features, spec.warnLabel)
        return
    end

    local nextState = not UI.AreOverlaysUnlocked(spec.keys)
    UI.SetOverlaysUnlocked(nextState, spec.keys)
    O:Refresh()
end

local function BuildWindow()
    if win then return win end
    local cur = ns.GetTheme()

    win = CreateFrame("Frame", "CombeeOptions", UIParent, "BackdropTemplate")
    win:SetSize(568, 534)
    win:SetPoint("CENTER")
    win:SetFrameStrata("DIALOG")
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", function(self)
        CloseDropdown()
        self:StartMoving()
    end)
    win:SetScript("OnDragStop", win.StopMovingOrSizing)
    win:SetScript("OnHide", function()
        CloseDropdown()
        if ColorPickerFrame and ColorPickerFrame:IsShown() and activeColorPickerTarget and activeColorPickerOrig then
            activeColorPickerTarget[1] = activeColorPickerOrig[1]
            activeColorPickerTarget[2] = activeColorPickerOrig[2]
            activeColorPickerTarget[3] = activeColorPickerOrig[3]
            activeColorPickerTarget = nil
            activeColorPickerOrig = nil
            O:Refresh()
            ns.NotifySettingsChanged("colors")
            ColorPickerFrame:Hide()
        end
    end)
    win:SetClampedToScreen(true)
    win:Hide()

    if UISpecialFrames then
        table.insert(UISpecialFrames, "CombeeOptions")
    end

    RegisterThemed(function() ns.ApplyChrome(win, "window") end)

    local titleIcon = win:CreateTexture(nil, "ARTWORK")
    titleIcon:SetTexture(COMBEE_ICON_128)
    titleIcon:SetSize(34, 34)
    titleIcon:SetPoint("TOPLEFT", 18, -12)

    local title = MakeText(win, 15, cur.text, "LEFT", true)
    title:SetPoint("TOPLEFT", titleIcon, "TOPRIGHT", 8, -2)
    RegisterThemed(function(th)
        title:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
        title:SetText(th.accentHex .. "Combee|r")
    end)

    local sub = MakeText(win, 11, cur.dim, "LEFT", true)
    sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -2)
    sub:SetText("Scrolling combat feed, live damage meter & timeline  •  /combee")
    RegisterThemed(function(th)
        sub:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    end)

    local closeBtn = MakeButton(win, 24, 24, "X", function() win:Hide() end, "close")
    closeBtn:SetPoint("TOPRIGHT", -16, -15)

    local tabRule = win:CreateTexture(nil, "BORDER")
    tabRule:SetHeight(1)
    tabRule:SetPoint("TOPLEFT", win, "TOPLEFT", 14, -82)
    tabRule:SetPoint("TOPRIGHT", win, "TOPRIGHT", -14, -82)
    tabRule:Hide()
    RegisterThemed(function(th)
        if th.isBlizzard then
            tabRule:SetColorTexture(th.line[1], th.line[2], th.line[3], 0.72)
            tabRule:Show()
        else
            tabRule:Hide()
        end
    end)

    ----------------------------------------------------------------------------
    -- Tab Navigation Bar (5 tabs across 528px content width)
    ----------------------------------------------------------------------------
    local tabDefs = {
        { key = "GENERAL",    label = "General",      width = 103 },
        { key = "FEED",       label = "Combat Feeds", width = 103 },
        { key = "SUMMARY",    label = "Summary",      width = 102 },
        { key = "METER",      label = "Damage Meter", width = 102 },
        { key = "APPEARANCE", label = "Appearance",   width = 102 },
    }
    local prevTabBtn = nil
    for _, td in ipairs(tabDefs) do
        local tb = MakeTabButton(win, td.width, 28, td.label, function()
            O:SelectTab(td.key)
        end)
        if not prevTabBtn then
            tb:SetPoint("TOPLEFT", win, "TOPLEFT", 20, -54)
        else
            tb:SetPoint("LEFT", prevTabBtn, "RIGHT", 4, 0)
        end
        tabButtons[td.key] = tb
        prevTabBtn = tb

        local page = CreateFrame("Frame", nil, win)
        page:SetPoint("TOPLEFT", win, "TOPLEFT", 20, -92)
        page:SetSize(528, 424)
        page:Hide()
        tabPages[td.key] = page
    end

    controls.unlockBtns = {}
    controls.featureRows = {}
    controls.lastFeatureRow = nil
    controls.reloadFeaturesBtn = nil
    controls.checks = {}
    controls.dropdowns = {}
    controls.sliders = {}
    controls.swatches = {}

    local function MakeUnlockButton(parent, width, height, specKey)
        local spec = UNLOCK_SPECS[specKey]
        local btn = MakeButton(parent, width, height, spec.unlockText, function()
            ToggleOverlayUnlock(specKey)
        end)
        controls.unlockBtns[#controls.unlockBtns + 1] = { btn = btn, spec = spec }
        return btn
    end

    local CARD_INNER_W = 230

    local function AddCheckList(parent, startY, stepY, defs)
        local cy = startY
        for _, def in ipairs(defs) do
            local cb = MakeCheckbox(parent, CARD_INNER_W, def.label, function(checked)
                ns.db[def.key] = checked
                if def.cb then def.cb(checked) end
            end)
            cb:SetPoint("TOPLEFT", 14, cy)
            controls.checks[def.key] = cb
            cy = cy - stepY
        end
        return cy
    end

    local function AddSliderList(parent, startY, stepY, defs)
        local cy = startY
        for _, s in ipairs(defs) do
            local sl = MakeSlider(parent, CARD_INNER_W, s.label, s.min, s.max, s.step, s.fmt, function(val)
                ns.db[s.key] = val
                if s.on then s.on(val) end
            end)
            sl:SetPoint("TOPLEFT", 14, cy)
            controls.sliders[s.key] = sl
            cy = cy - stepY
        end
        return cy
    end

    ----------------------------------------------------------------------------
    -- TAB 1: GENERAL (Global Features, Shared Rules & Quick Actions)
    ----------------------------------------------------------------------------
    do
        local genLeft, genRight = MakeTabCards(tabPages["GENERAL"], "GENERAL")

        local ly = AddSectionHeading(genLeft, -14, "Global Features")
        local lastFeatureRow = nil
        for _, feat in ipairs(ns.GetFeatures()) do
            local fRow = MakeFeatureToggleRow(genLeft, CARD_INNER_W, feat)
            fRow:SetPoint("TOPLEFT", 14, ly)
            controls.featureRows[feat.key] = fRow
            lastFeatureRow = fRow
            ly = ly - 37
        end
        controls.lastFeatureRow = lastFeatureRow

        local reloadBtn = MakeButton(genLeft, CARD_INNER_W, 24, "Reload UI (/reload) to Apply", function()
            CloseDropdown()
            if ReloadUI then ReloadUI() end
        end)
        if lastFeatureRow then
            reloadBtn:SetPoint("TOPLEFT", lastFeatureRow, "BOTTOMLEFT", 0, -2)
        else
            reloadBtn:SetPoint("TOPLEFT", 14, ly - 2)
        end
        reloadBtn:SetSelected(true)
        reloadBtn:Hide()
        controls.reloadFeaturesBtn = reloadBtn

        local rulesGroup = CreateFrame("Frame", nil, genLeft)
        rulesGroup:SetSize(258, 150)
        if lastFeatureRow then
            rulesGroup:SetPoint("TOPLEFT", lastFeatureRow, "BOTTOMLEFT", -14, -6)
        else
            rulesGroup:SetPoint("TOPLEFT", genLeft, "TOPLEFT", 0, ly - 4)
        end
        controls.rulesGroup = rulesGroup

        local rgy = AddSectionHeading(rulesGroup, 0, "Shared Rules")

        AddCheckList(rulesGroup, rgy, 22, {
            { key = "hideBlizzardDamage", label = "Hide Blizzard floating damage",     cb = function() ns.ApplyBlizzardFCTSetting() end },
            { key = "filterPetHits",      label = "Filter out pet hits",               cb = function() ns.NotifySettingsChanged("petFilter") end },
            { key = "showBuffImpact",     label = "Show buff contribution (est.)",     cb = function() ns.NotifySettingsChanged("buffImpact") end },
            { key = "showMinimapButton",  label = "Show minimap button",               cb = function() O:UpdateMinimapButton() end },
            { key = "debug",              label = "Debug events in chat (/combee debug)", cb = function(checked)
                if not checked and ns.db then
                    ns.db.lastDebugLog = nil
                end
            end },
        })

        local ry = AddSectionHeading(genRight, -14, "Quick Actions")

        local genUnlockBtn = MakeUnlockButton(genRight, 111, 26, "all")
        genUnlockBtn:SetPoint("TOPLEFT", 14, ry)

        local genTestBtn = MakeButton(genRight, 111, 26, "Test Preview", function()
            CloseDropdown()
            ns.RunTestPreview()
        end)
        genTestBtn:SetPoint("LEFT", genUnlockBtn, "RIGHT", 8, 0)
        ry = ry - 34

        local genMeterBtn = MakeButton(genRight, 111, 26, "Toggle Meter", function()
            CloseDropdown()
            if not ns.IsFeatureActive("damageMeter") then
                ns.WarnFeaturesInactive("damageMeter", "Live Damage Meter")
                return
            end
            if ns.DamageMeter then ns.DamageMeter:Toggle() end
        end)
        genMeterBtn:SetPoint("TOPLEFT", 14, ry)

        local genTimelineBtn = MakeButton(genRight, 111, 26, "Last Timeline", function()
            CloseDropdown()
            if not ns.IsServiceActive("timeline") or not ns.Timeline then
                ns.WarnFeaturesInactive({ "feeds", "combatSummary", "damageMeter" }, "Combat Timeline")
                return
            end
            ns.Timeline:Open()
        end)
        genTimelineBtn:SetPoint("LEFT", genMeterBtn, "RIGHT", 8, 0)
        ry = ry - 34

        local genLogBtn = MakeButton(genRight, CARD_INNER_W, 26, "Print Last Debug Log", function()
            CloseDropdown()
            if ns.PrintLastDebugLog then ns.PrintLastDebugLog() end
        end)
        genLogBtn:SetPoint("TOPLEFT", 14, ry)
        ry = ry - 40

        ry = AddSectionHeading(genRight, ry, "Slash Commands")
        MakeNote(genRight, CARD_INNER_W, ry - 2,
            "/combee  •  Open settings (or /cb)\n" ..
            "/combee meter / clear  •  Damage meter controls\n" ..
            "/combee summary / cd  •  Preview summary / cooldowns\n" ..
            "/combee timeline  •  Open last combat timeline\n" ..
            "/combee unlock / lock / reset  •  Move overlays\n" ..
            "/combee test  •  Run sample combat preview\n" ..
            "/combee debug / log  •  Combat event diagnostics\n\n" ..
            "Disabled features are completely skipped at login (zero frames, hooks, or CVar changes) for maximum addon compatibility.")
    end

    ----------------------------------------------------------------------------
    -- TAB 2: COMBAT FEEDS (Damage Feed, DoT Feed & Cooldown Feed sub-sections)
    ----------------------------------------------------------------------------
    do
        local feedPage = tabPages["FEED"]
        local feedRoot = CreateFrame("Frame", nil, feedPage)
        feedRoot:SetAllPoints(feedPage)
        AttachFeatureGate(feedPage, "FEED", nil, nil, feedRoot)

        local subDefs = {
            { key = "DAMAGE",   label = "Damage Feed" },
            { key = "DOT",      label = "DoT Feed" },
            { key = "COOLDOWN", label = "Cooldown Feed" },
        }
        local subBtns = {}
        local subPages = {}
        local activeFeedSub = "DAMAGE"

        local function SelectFeedSub(subKey)
            CloseDropdown()
            activeFeedSub = subKey
            for k, sp in pairs(subPages) do
                sp:SetShown(k == subKey)
            end
            for k, sb in pairs(subBtns) do
                sb:SetSelected(k == subKey)
            end
        end

        local prevSubBtn = nil
        for _, sd in ipairs(subDefs) do
            local sb = MakeButton(feedRoot, 172, 24, sd.label, function()
                SelectFeedSub(sd.key)
            end)
            if not prevSubBtn then
                sb:SetPoint("TOPLEFT", feedRoot, "TOPLEFT", 0, 0)
            else
                sb:SetPoint("LEFT", prevSubBtn, "RIGHT", 6, 0)
            end
            subBtns[sd.key] = sb
            prevSubBtn = sb

            local sp = CreateFrame("Frame", nil, feedRoot)
            sp:SetPoint("TOPLEFT", feedRoot, "TOPLEFT", 0, -32)
            sp:SetSize(528, 392)
            sp:Hide()
            subPages[sd.key] = sp
        end

        -- Sub-section 2A: Damage Feed
        do
            local dmgLeft, dmgRight = MakeCardPair(subPages["DAMAGE"], 392)

            local ly = AddSectionHeading(dmgLeft, -14, "Damage Feed")
            ly = AddCheckList(dmgLeft, ly, 23, {
                { key = "showDamageFeed", label = "Show live damage feed",       cb = function() if ns.Feed then ns.Feed:ApplyLayout() end end },
                { key = "trackOffHand",   label = "Estimate Main Hand / Off Hand" },
                { key = "showMisses",     label = "Show misses / dodges / parries" },
                { key = "showProcIcons",  label = "Show proc alert icons" },
                { key = "playProcSound",  label = "Play subtle sound on proc" },
            })

            ly = ly - 6
            local srcDD = MakeDropdown(dmgLeft, CARD_INNER_W, "Source Tag", {
                { value = "OFF",  label = "Off" },
                { value = "ICON", label = "Icon" },
                { value = "TEXT", label = "Text" },
            }, function(val)
                ns.db.damageSourceStyle = val
                if ns.DotFeed then ns.DotFeed:ApplyLayout() end
            end, 82)
            srcDD:SetPoint("TOPLEFT", 14, ly)
            controls.dropdowns["damageSourceStyle"] = srcDD
            ly = ly - 34

            MakeNote(dmgLeft, CARD_INNER_W, ly,
                "Scrolls direct hits, crits, misses, and procs independently from the DoT and Cooldown feeds.")

            local feedUnlockBtn = MakeUnlockButton(dmgLeft, 82, 26, "feed")
            feedUnlockBtn:SetPoint("BOTTOMLEFT", 14, 14)

            local feedTestBtn = MakeButton(dmgLeft, 66, 26, "Test", function()
                CloseDropdown()
                if ns.Feed then ns.Feed:RunTestBurst() end
            end)
            feedTestBtn:SetPoint("LEFT", feedUnlockBtn, "RIGHT", 6, 0)

            local feedResetBtn = MakeButton(dmgLeft, 70, 26, "Reset Pos", function()
                CloseDropdown()
                if ns.Feed then ns.Feed:ResetPosition() end
            end)
            feedResetBtn:SetPoint("LEFT", feedTestBtn, "RIGHT", 6, 0)

            local ry = AddSectionHeading(dmgRight, -14, "Layout & Motion")

            local dirDD = MakeDropdown(dmgRight, CARD_INNER_W, "Direction", {
                { value = "UP",   label = "Up" },
                { value = "DOWN", label = "Down" },
            }, function(val)
                ns.db.direction = val
                if ns.Feed and ns.Feed.ReflowActive then ns.Feed:ReflowActive() end
            end, 82)
            dirDD:SetPoint("TOPLEFT", 14, ry)
            controls.dropdowns["direction"] = dirDD
            ry = ry - 28

            local alignDD = MakeDropdown(dmgRight, CARD_INNER_W, "Alignment", {
                { value = "LEFT",   label = "Left" },
                { value = "CENTER", label = "Center" },
                { value = "RIGHT",  label = "Right" },
            }, function(val)
                ns.db.align = val
                if ns.Feed and ns.Feed.ReflowActive then ns.Feed:ReflowActive() end
            end, 82)
            alignDD:SetPoint("TOPLEFT", 14, ry)
            controls.dropdowns["align"] = alignDD
            ry = ry - 32

            AddSliderList(dmgRight, ry, 42, {
                { key = "scrollSpeed", label = "Scroll Speed",       min = 20,   max = 120,  step = 4,    fmt = function(v) return v .. " px/s" end },
                { key = "fadeTime",    label = "Fade Out Time",      min = 0.20, max = 1.50, step = 0.05, fmt = function(v) return string.format("%.2fs", v) end },
                { key = "bgAlpha",     label = "Background Opacity", min = 0,    max = 0.8,  step = 0.05, fmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end, on = function() if ns.Feed then ns.Feed:ApplyLayout() end end },
            })
        end

        -- Sub-section 2B: DoT Feed
        do
            local dotLeft, dotRight = MakeCardPair(subPages["DOT"], 392)

            local ly = AddSectionHeading(dotLeft, -14, "DoT Feed")
            ly = AddCheckList(dotLeft, ly, 25, {
                { key = "showDotFeed", label = "Show live DoT feed", cb = function() if ns.DotFeed then ns.DotFeed:ApplyLayout() end end },
            })

            ly = ly - 8
            ly = AddSliderList(dotLeft, ly, 38, {
                { key = "dotHoldTime", label = "Active Hold Time", min = 2.0, max = 12.0, step = 0.5, fmt = function(v) return string.format("%.1fs", v) end },
            })

            MakeNote(dotLeft, CARD_INNER_W, ly - 4,
                "Accumulates active damage-over-time and trap ticks in real time. Unlock to drag it independently from the Damage and Cooldown feeds, then right-click its guide box to lock.")

            local dotUnlockBtn = MakeUnlockButton(dotLeft, 111, 26, "dot")
            dotUnlockBtn:SetPoint("BOTTOMLEFT", 14, 14)

            local dotResetBtn = MakeButton(dotLeft, 111, 26, "Reset DoT Pos", function()
                CloseDropdown()
                if ns.DotFeed then ns.DotFeed:ResetPosition() end
            end)
            dotResetBtn:SetPoint("LEFT", dotUnlockBtn, "RIGHT", 8, 0)

            local ry = AddSectionHeading(dotRight, -14, "Layout & Styling")

            local dotDirDD = MakeDropdown(dotRight, CARD_INNER_W, "Direction", {
                { value = "UP",   label = "Up" },
                { value = "DOWN", label = "Down" },
            }, function(val)
                ns.db.dotDirection = val
                if ns.DotFeed then ns.DotFeed:ApplyLayout() end
            end, 82)
            dotDirDD:SetPoint("TOPLEFT", 14, ry)
            controls.dropdowns["dotDirection"] = dotDirDD
            ry = ry - 28

            local dotAlignDD = MakeDropdown(dotRight, CARD_INNER_W, "Alignment", {
                { value = "LEFT",   label = "Left" },
                { value = "CENTER", label = "Center" },
                { value = "RIGHT",  label = "Right" },
            }, function(val)
                ns.db.dotAlign = val
                if ns.DotFeed then ns.DotFeed:ApplyLayout() end
            end, 82)
            dotAlignDD:SetPoint("TOPLEFT", 14, ry)
            controls.dropdowns["dotAlign"] = dotAlignDD
            ry = ry - 32

            AddSliderList(dotRight, ry, 42, {
                { key = "dotBgAlpha", label = "Background Opacity", min = 0, max = 0.8, step = 0.05, fmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end, on = function() if ns.DotFeed then ns.DotFeed:ApplyLayout() end end },
            })
        end

        -- Sub-section 2C: Cooldown Feed
        do
            local cdLeft, cdRight = MakeCardPair(subPages["COOLDOWN"], 392)

            local ly = AddSectionHeading(cdLeft, -14, "Cooldown Feed")
            ly = AddCheckList(cdLeft, ly, 21, {
                { key = "showCooldownFeed", label = "Show live cooldown feed",      cb = function() if ns.CooldownFeed then ns.CooldownFeed:ApplyLayout() end end },
                { key = "cdShowUpcoming",   label = "Pre-show upcoming cooldowns",  cb = function() if ns.CooldownFeed then ns.CooldownFeed:RefreshUpcoming() end end },
                { key = "cdShowIcons",      label = "Show ability icons",           cb = function() if ns.CooldownFeed then ns.CooldownFeed:ReflowActive() end end },
                { key = "cdCombatOnly",     label = "Only announce during combat",  cb = function() if ns.CooldownFeed then ns.CooldownFeed:RefreshUpcoming() end end },
                { key = "cdPlaySound",      label = "Play subtle chime when ready" },
            })

            ly = ly - 4
            local cdSrcDD = MakeDropdown(cdLeft, CARD_INNER_W, "Source", ns.COOLDOWN_SOURCE_OPTIONS, function(val)
                ns.db.cdFeedSource = val
                if ns.CooldownFeed then ns.CooldownFeed:OnSourceChanged() end
                O:Refresh()
            end, 56)
            cdSrcDD:SetPoint("TOPLEFT", 14, ly)
            controls.dropdowns["cdFeedSource"] = cdSrcDD
            ly = ly - 28

            ly = AddSliderList(cdLeft, ly, 36, {
                { key = "cdMinDuration", label = "Minimum Cooldown", min = 2,  max = 30,  step = 1, fmt = function(v) return v .. "s" end, on = function() if ns.CooldownFeed then ns.CooldownFeed:OnSourceChanged() end O:Refresh() end },
                { key = "cdScrollSpeed", label = "Scroll Speed",     min = 20, max = 100, step = 4, fmt = function(v) return v .. " px/s" end },
            })

            controls.cdStatusNote = MakeNote(cdLeft, CARD_INNER_W, ly - 2,
                "Hooks Blizzard's Cooldown Manager (Essential & Utility) and automatically falls back to all cast abilities if none are configured.")

            local cdUnlockBtn = MakeUnlockButton(cdLeft, 82, 26, "cooldown")
            cdUnlockBtn:SetPoint("BOTTOMLEFT", 14, 14)

            local cdTestBtn = MakeButton(cdLeft, 66, 26, "Test", function()
                CloseDropdown()
                if ns.CooldownFeed then ns.CooldownFeed:RunTestBurst() end
            end)
            cdTestBtn:SetPoint("LEFT", cdUnlockBtn, "RIGHT", 6, 0)

            local cdResetBtn = MakeButton(cdLeft, 70, 26, "Reset Pos", function()
                CloseDropdown()
                if ns.CooldownFeed then ns.CooldownFeed:ResetPosition() end
            end)
            cdResetBtn:SetPoint("LEFT", cdTestBtn, "RIGHT", 6, 0)

            local ry = AddSectionHeading(cdRight, -14, "Layout & Styling")

            local cdDirDD = MakeDropdown(cdRight, CARD_INNER_W, "Direction", {
                { value = "UP",   label = "Up" },
                { value = "DOWN", label = "Down" },
            }, function(val)
                ns.db.cdDirection = val
                if ns.CooldownFeed then ns.CooldownFeed:ReflowActive() end
            end, 82)
            cdDirDD:SetPoint("TOPLEFT", 14, ry)
            controls.dropdowns["cdDirection"] = cdDirDD
            ry = ry - 28

            local cdAlignDD = MakeDropdown(cdRight, CARD_INNER_W, "Alignment", {
                { value = "LEFT",   label = "Left" },
                { value = "CENTER", label = "Center" },
                { value = "RIGHT",  label = "Right" },
            }, function(val)
                ns.db.cdAlign = val
                if ns.CooldownFeed then ns.CooldownFeed:ReflowActive() end
            end, 82)
            cdAlignDD:SetPoint("TOPLEFT", 14, ry)
            controls.dropdowns["cdAlign"] = cdAlignDD
            ry = ry - 30

            ry = AddSliderList(cdRight, ry, 38, {
                { key = "cdUpcomingLeadTime", label = "Upcoming Lead Time", min = 2,    max = 15,   step = 1,    fmt = function(v) return v .. "s" end, on = function() if ns.CooldownFeed then ns.CooldownFeed:RefreshUpcoming() end end },
                { key = "cdFontSize",         label = "Font Size",          min = 12,   max = 26,   step = 1,    fmt = function(v) return v .. " pt" end, on = function() if ns.CooldownFeed then ns.CooldownFeed:ReflowActive() end end },
                { key = "cdFadeTime",         label = "Fade Out Time",      min = 0.25, max = 1.50, step = 0.05, fmt = function(v) return string.format("%.2fs", v) end },
                { key = "cdBgAlpha",          label = "Background Opacity", min = 0,    max = 0.80, step = 0.05, fmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end, on = function() if ns.CooldownFeed then ns.CooldownFeed:ApplyLayout() end end },
            })

            MakeNote(cdRight, CARD_INNER_W, ry - 4,
                "Customize alert color under Appearance -> Colors (Cooldown Ready).")
        end

        SelectFeedSub(activeFeedSub)
    end

    ----------------------------------------------------------------------------
    -- TAB 3: COMBAT SUMMARY POPUP (Decoupled Post-Combat Breakdown)
    ----------------------------------------------------------------------------
    do
        local sumLeft, sumRight = MakeTabCards(tabPages["SUMMARY"], "SUMMARY")

        local ly = AddSectionHeading(sumLeft, -14, "Content & Behavior")
        ly = AddCheckList(sumLeft, ly, 23, {
            { key = "summaryShowProcs",     label = "Show proc counts section",         cb = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
            { key = "summaryShowBuffs",     label = "Show buff contributions section",  cb = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
            { key = "summaryClickTimeline", label = "Click popup to open Timeline",     cb = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
            { key = "summaryBeeAnim",       label = "Combee delivery animation" },
        })

        local beeNote = MakeText(sumLeft, 10, ns.GetTheme().dim, "LEFT", false)
        beeNote:SetPoint("TOPLEFT", 14 + 23, ly + 2)
        beeNote:SetWidth(CARD_INNER_W - 23)
        beeNote:SetJustifyV("TOP")
        beeNote:SetSpacing(2)
        beeNote:SetText("Scoops the summary into the Damage Meter's folder on dismiss (falls back to fade if hidden).")
        RegisterThemed(function(th)
            beeNote:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.90)
        end)

        ly = ly - 44
        ly = AddSliderList(sumLeft, ly, 38, {
            { key = "summaryHoldTime",     label = "Popup Timeout",       min = 2, max = ns.SUMMARY_NO_TIMEOUT, step = 1, fmt = function(v) return (v >= ns.SUMMARY_NO_TIMEOUT) and "No timeout" or (v .. "s") end },
            { key = "summaryMaxAbilities", label = "Max Abilities Shown", min = 3, max = 12, step = 1, fmt = function(v) return tostring(v) end, on = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
        })

        MakeNote(sumLeft, CARD_INNER_W, ly - 4,
            "Hovering the popup pauses dismissal. Right-clicking passes straight through so camera turning is never interrupted.")

        local sumUnlockBtn = MakeUnlockButton(sumLeft, 82, 26, "summary")
        sumUnlockBtn:SetPoint("BOTTOMLEFT", 14, 14)

        local sumPreviewBtn = MakeButton(sumLeft, 66, 26, "Preview", function()
            CloseDropdown()
            if ns.CombatSummary then ns.CombatSummary:RunTestPreview() end
        end)
        sumPreviewBtn:SetPoint("LEFT", sumUnlockBtn, "RIGHT", 6, 0)

        local sumResetBtn = MakeButton(sumLeft, 70, 26, "Reset Pos", function()
            CloseDropdown()
            if ns.CombatSummary then ns.CombatSummary:ResetPosition() end
        end)
        sumResetBtn:SetPoint("LEFT", sumPreviewBtn, "RIGHT", 6, 0)

        local ry = AddSectionHeading(sumRight, -14, "Layout & Styling")
        ry = AddSliderList(sumRight, ry, 39, {
            { key = "summaryWidth",    label = "Popup Width",      min = 160,  max = 360,  step = 8,    fmt = function(v) return v .. " px" end, on = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
            { key = "summaryFontSize", label = "Row Font Size",    min = 10,   max = 18,   step = 1,    fmt = function(v) return v .. " pt" end, on = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
            { key = "summaryOpacity",  label = "Popup Opacity",    min = 0.15, max = 1.00, step = 0.05, fmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end, on = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
            { key = "summaryBgAlpha",  label = "Backdrop Opacity", min = 0,    max = 0.95, step = 0.05, fmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end, on = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
        })

        MakeNote(sumRight, CARD_INNER_W, ry - 6,
            "Combat Summary Popup is a standalone feature: you can position it anywhere on screen or disable it completely under General -> Global Features without affecting your Damage or DoT feeds.")
    end

    ----------------------------------------------------------------------------
    -- TAB 4: DAMAGE METER (Visibility, Reset Rules, Auto-Hide & Timelines)
    ----------------------------------------------------------------------------
    do
        local meterLeft, meterRight = MakeTabCards(tabPages["METER"], "METER")

        local ly = AddSectionHeading(meterLeft, -14, "Display & Reset Rules")
        ly = AddCheckList(meterLeft, ly, 25, {
            { key = "showDamageMeter",      label = "Show damage meter window",          cb = function() if ns.DamageMeter then ns.DamageMeter:ApplyVisibility() end end },
            { key = "meterResetOnInstance", label = "Reset all data on instance entry" },
            { key = "meterResetEachCombat", label = "Reset display each combat (world)", cb = function() if ns.DamageMeter then ns.DamageMeter:OnSettingsChanged("resetRule") end end },
        })

        ly = ly - 8
        ly = AddSliderList(meterLeft, ly, 40, {
            {
                key = "meterOpacity",
                label = "Meter Opacity",
                min = 0.15, max = 1.00, step = 0.05,
                fmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end,
                on = function() if ns.DamageMeter then ns.DamageMeter:OnSettingsChanged("opacity") end end,
            },
            {
                key = "meterAutoHideSeconds",
                label = "World Idle Auto-Minimize",
                min = 10, max = ns.METER_NO_AUTOHIDE, step = 5,
                fmt = function(v) return (v >= ns.METER_NO_AUTOHIDE) and "Never" or (v .. "s") end,
                on = function() if ns.DamageMeter then ns.DamageMeter:OnSettingsChanged("autoHide") end end,
            },
        })

        MakeNote(meterLeft, CARD_INNER_W, ly - 4,
            "Instances default to Overall Data and remember if you pick Current Combat from the meter folder menu.\n\nUse [-] on the meter header (or the idle timer outside instances) to collapse bars to a compact titlebar.")

        local resetMeterPosBtn = MakeButton(meterLeft, 111, 26, "Reset Meter Pos", function()
            CloseDropdown()
            if ns.DamageMeter then ns.DamageMeter:ResetPosition() end
        end)
        resetMeterPosBtn:SetPoint("BOTTOMLEFT", 14, 14)

        local clearMeterBtn = MakeButton(meterLeft, 111, 26, "Clear Meter Data", function()
            CloseDropdown()
            if ns.DamageMeter then ns.DamageMeter:ResetAllData(true) end
        end)
        clearMeterBtn:SetPoint("LEFT", resetMeterPosBtn, "RIGHT", 8, 0)

        local ry = AddSectionHeading(meterRight, -14, "Timelines & Performance")

        local tlThreshDD = MakeDropdown(meterRight, CARD_INNER_W, "Timelines", ns.TIMELINE_THRESHOLD_OPTIONS, function(val)
            ns.db.meterTimelineThreshold = val
            if ns.DamageMeter then ns.DamageMeter:OnSettingsChanged("timelineThreshold") end
        end, 68)
        tlThreshDD:SetPoint("TOPLEFT", 14, ry)
        controls.dropdowns["meterTimelineThreshold"] = tlThreshDD
        ry = ry - 34

        MakeNote(meterRight, CARD_INNER_W, ry,
            "Sets the maximum group size for recording party/raid cast, proc & buff intervals on click-to-open Combat Timelines.\n\n" ..
            "• Live bars & hover ability breakdowns always work for all 40 players via C_DamageMeter.\n" ..
            "• Groups above your threshold skip group aura listeners for zero raid/world-boss overhead.\n" ..
            "• Up to 25 past combats are saved in the dropdown.")

        local openLastTLBtn = MakeButton(meterRight, CARD_INNER_W, 26, "Open Last Combat Timeline", function()
            CloseDropdown()
            if ns.IsServiceActive("timeline") and ns.Timeline then
                ns.Timeline:Open()
            end
        end)
        openLastTLBtn:SetPoint("BOTTOMLEFT", 14, 14)
    end

    ----------------------------------------------------------------------------
    -- TAB 5: APPEARANCE (Theme, Typography & Colors)
    ----------------------------------------------------------------------------
    do
        local appLeft, appRight = MakeTabCards(tabPages["APPEARANCE"], "APPEARANCE")

        local ly = AddSectionHeading(appLeft, -14, "Theme")
        local themeDD = MakeDropdown(appLeft, CARD_INNER_W, "UI Theme", ns.THEME_OPTIONS, function(val)
            ns.db.uiTheme = val
            ns.ApplyThemeAll()
        end, 74)
        themeDD:SetPoint("TOPLEFT", 14, ly)
        controls.dropdowns["uiTheme"] = themeDD
        ly = ly - 38

        ly = AddSectionHeading(appLeft, ly, "Typography")

        local fontItems = {}
        for _, f in ipairs(ns.FONTS) do
            fontItems[#fontItems + 1] = { value = f.key, label = f.label }
        end
        local fontDD = MakeDropdown(appLeft, CARD_INNER_W, "Font", fontItems, function(val)
            ns.db.font = val
            ns.NotifySettingsChanged("typography")
        end, 74)
        fontDD:SetPoint("TOPLEFT", 14, ly)
        controls.dropdowns["font"] = fontDD
        ly = ly - 30

        local outlineItems = {}
        for _, o in ipairs(ns.OUTLINES) do
            outlineItems[#outlineItems + 1] = { value = o.key, label = o.label }
        end
        local outlineDD = MakeDropdown(appLeft, CARD_INNER_W, "Outline", outlineItems, function(val)
            ns.db.outline = val
            ns.NotifySettingsChanged("typography")
        end, 74)
        outlineDD:SetPoint("TOPLEFT", 14, ly)
        controls.dropdowns["outline"] = outlineDD
        ly = ly - 32

        ly = AddCheckList(appLeft, ly, 28, {
            { key = "shadow", label = "Drop shadow behind text", cb = function()
                ns.NotifySettingsChanged("typography")
            end },
        })

        AddSliderList(appLeft, ly - 4, 40, {
            { key = "fontSize",    label = "Base Font Size", min = 11,  max = 32,   step = 1,    fmt = function(v) return v .. " pt" end, on = function() ns.NotifySettingsChanged("typography") end },
            { key = "critScale",   label = "Crit Size",      min = 1.0, max = 1.75, step = 0.05, fmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end },
            { key = "procScale",   label = "Proc Size",      min = 1.0, max = 1.60, step = 0.05, fmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end },
            { key = "lineSpacing", label = "Line Spacing",   min = 0,   max = 16,   step = 1,    fmt = function(v) return v .. " px" end, on = function() ns.NotifySettingsChanged("typography") end },
        })

        local ry = AddSectionHeading(appRight, -14, "Colors")
        ry = AddCheckList(appRight, ry, 28, {
            { key = "colorBySchool", label = "Color damage by spell school", cb = function() ns.NotifySettingsChanged("colors") end },
        })

        ry = ry - 4
        local colorDefs = {
            { key = "damage",   label = "Physical / Default Damage" },
            { key = "crit",     label = "Critical Hit" },
            { key = "proc",     label = "Proc / Effect" },
            { key = "dot",      label = "DoT Default" },
            { key = "miss",     label = "Miss / Dodge / Parry" },
            { key = "cooldown", label = "Cooldown Ready" },
        }
        for i, cd in ipairs(colorDefs) do
            local sw = MakeColorSwatch(appRight, CARD_INNER_W, cd.label, cd.key)
            sw:SetPoint("TOPLEFT", 14, ry - (i - 1) * 29)
            controls.swatches[cd.key] = sw
        end

        MakeNote(appRight, CARD_INNER_W, ry - (#colorDefs * 29) - 8,
            "When spell-school coloring is enabled, magical hits use their school color while physical hits use Physical / Default Damage.")
    end

    O:SelectTab(activeTabKey)
    return win
end

function O:ApplyTheme()
    local th = ns.GetTheme()
    for _, fn in ipairs(themeUpdaters) do
        fn(th)
    end
    if dropdownMenu then
        ns.ApplyChrome(dropdownMenu, "menu")
        PaintDropdownRows(th)
    end
    if minimapMenu then
        ns.ApplyChrome(minimapMenu, "menu")
        for _, row in ipairs(minimapRows) do
            row.bg:SetColorTexture(th.menu[1], th.menu[2], th.menu[3], 0)
            row.text:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
        end
    end
end

function O:Refresh()
    if not win or not ns.db then return end
    local db = ns.db

    if controls.featureRows then
        for _, fRow in pairs(controls.featureRows) do
            fRow:Paint(fRow:IsMouseOver())
        end
    end
    local needsReload = ns.NeedsFeatureReload and ns.NeedsFeatureReload() or false
    if controls.reloadFeaturesBtn then
        controls.reloadFeaturesBtn:SetShown(needsReload)
    end
    if controls.rulesGroup and controls.lastFeatureRow then
        controls.rulesGroup:ClearAllPoints()
        if needsReload and controls.reloadFeaturesBtn then
            controls.rulesGroup:SetPoint("TOPLEFT", controls.reloadFeaturesBtn, "BOTTOMLEFT", -14, -8)
        else
            controls.rulesGroup:SetPoint("TOPLEFT", controls.lastFeatureRow, "BOTTOMLEFT", -14, -8)
        end
    end

    for _, gate in pairs(tabFeatureGates) do
        local fKey = gate.spec.key
        local fLabel = gate.spec.label or fKey
        local state, _, _, active = ns.GetFeatureState(fKey)
        gate.state = state

        if gate.activeRoot then
            gate.activeRoot:SetShown(active)
        else
            if gate.leftCard then gate.leftCard:SetShown(active) end
            if gate.rightCard then gate.rightCard:SetShown(active) end
        end
        gate.gateCard:SetShown(not active)

        if not active then
            if state == "PENDING_LOAD" then
                gate.descFS:SetText((gate.spec.description or "") ..
                    "\n\n" .. fLabel .. " is enabled and ready to load — reload your UI to initialize it.")
                gate.actionBtn:SetText("Reload UI (/reload)")
            elseif state == "PAUSED" then
                gate.descFS:SetText((gate.spec.description or "") ..
                    "\n\n" .. fLabel .. " is paused for this session. Reload your UI to completely unload it, or click below to resume.")
                gate.actionBtn:SetText("Resume " .. fLabel)
            else
                gate.descFS:SetText((gate.spec.description or "") ..
                    "\n\nThis feature is globally disabled and completely unloaded in memory to maximize compatibility.")
                gate.actionBtn:SetText("Enable " .. fLabel .. " & Reload UI")
            end
        end
    end

    for _, entry in ipairs(controls.unlockBtns or {}) do
        local unlocked = UI.AreOverlaysUnlocked(entry.spec.keys)
        entry.btn:SetText(unlocked and entry.spec.lockText or entry.spec.unlockText)
        entry.btn:SetSelected(unlocked)
    end

    for k, cb in pairs(controls.checks) do
        cb:SetChecked(db[k])
    end

    if controls.checks.summaryBeeAnim then
        local meterEnabled = ns.IsFeatureEnabled("damageMeter")
        local meterActive = ns.IsFeatureActive("damageMeter")
        if not meterEnabled then
            controls.checks.summaryBeeAnim:SetDisabled(true, "Enable Live Damage Meter under General -> Global Features to use this animation.")
        elseif not meterActive then
            controls.checks.summaryBeeAnim:SetDisabled(true, "Reload UI (/reload) to finish enabling Live Damage Meter.")
        else
            controls.checks.summaryBeeAnim:SetDisabled(false, nil)
        end
    end

    for k, dd in pairs(controls.dropdowns) do
        dd:SetValue(db[k])
    end

    for k, sl in pairs(controls.sliders) do
        if db[k] ~= nil then
            sl:SetValueSilent(db[k])
        end
    end

    for _, sw in pairs(controls.swatches) do
        sw:RefreshColor()
    end

    if controls.cdStatusNote and ns.CooldownFeed and ns.CooldownFeed.GetSourceSummary then
        controls.cdStatusNote:SetText(ns.CooldownFeed:GetSourceSummary())
    end
end

function O:Toggle()
    UI.CloseAllPopupMenus()
    local f = BuildWindow()
    if f:IsShown() then
        f:Hide()
    else
        self:ApplyTheme()
        self:Refresh()
        f:Show()
    end
end

--------------------------------------------------------------------------------
-- Minimap Button & Dropdown Menu
--------------------------------------------------------------------------------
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

local function PlaceMinimapButton()
    if not minimapBtn or not Minimap or not ns.db then return end
    local angle = math.rad(ns.db.minimapAngle or 235)
    local x, y = math.cos(angle), math.sin(angle)
    local w = (Minimap:GetWidth() / 2) + 5
    local h = (Minimap:GetHeight() / 2) + 5
    local shape = (type(GetMinimapShape) == "function" and GetMinimapShape()) or "ROUND"
    local q = (y >= 0) and (x >= 0 and 1 or 2) or (x < 0 and 3 or 4)
    local round = (MINIMAP_ROUND[shape] or MINIMAP_ROUND.ROUND)[q]
    if round then
        x, y = x * w, y * h
    else
        local d = math.sqrt(2)
        x = ns.Clamp(x * w * d, -w, w)
        y = ns.Clamp(y * h * d, -h, h)
    end
    minimapBtn:ClearAllPoints()
    minimapBtn:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

local function BuildMinimapMenuItems()
    local items = {
        { label = "Settings", onClick = function() O:Toggle() end },
    }
    if ns.IsFeatureActive("damageMeter") then
        items[#items + 1] = {
            label = "Toggle damage meter",
            onClick = function() if ns.DamageMeter then ns.DamageMeter:Toggle() end end,
        }
    end
    if ns.IsServiceActive("timeline") and ns.Timeline then
        items[#items + 1] = {
            label = "Last combat timeline",
            onClick = function() if ns.Timeline then ns.Timeline:Open() end end,
        }
    end
    return items
end

local function EnsureMinimapMenu()
    if minimapMenu then return end

    minimapMenu = CreateFrame("Frame", "CombeeMinimapMenu", UIParent, "BackdropTemplate")
    minimapMenu:SetSize(176, 82)
    minimapMenu:SetFrameStrata("TOOLTIP")
    minimapMenu:SetFrameLevel(12)
    minimapMenu:SetClampedToScreen(true)
    minimapMenu:Hide()
    UI.AttachOutsideClickCloser(minimapMenu, CloseMinimapMenu, function()
        return minimapBtn and minimapBtn:IsMouseOver()
    end)
    UI.RegisterPopupMenu(minimapMenu, CloseMinimapMenu)
    if UISpecialFrames then
        table.insert(UISpecialFrames, "CombeeMinimapMenu")
    end
    ns.ApplyChrome(minimapMenu, "menu")
end

local function ToggleMinimapMenu()
    EnsureMinimapMenu()
    UI.CloseAllPopupMenus(minimapMenu)
    if minimapMenu:IsShown() then
        CloseMinimapMenu()
        return
    end

    local th = ns.GetTheme()
    ns.ApplyChrome(minimapMenu, "menu")

    local menuItems = BuildMinimapMenuItems()
    for i = 1, math.max(#menuItems, #minimapRows) do
        local row = minimapRows[i]
        if i <= #menuItems then
            local item = menuItems[i]
            if not row then
                row = CreateFrame("Button", nil, minimapMenu)
                row:SetHeight(24)
                row.bg = Fill(row, th.menu, 0)
                row.text = MakeText(row, 11, th.text, "LEFT", true)
                row.text:SetPoint("LEFT", 10, 0)
                row.text:SetPoint("RIGHT", -8, 0)
                row:SetScript("OnEnter", function(self)
                    local cur = ns.GetTheme()
                    self.bg:SetColorTexture(cur.btnHov[1], cur.btnHov[2], cur.btnHov[3], 0.85)
                    self.text:SetTextColor(cur.accent[1], cur.accent[2], cur.accent[3], 1)
                end)
                row:SetScript("OnLeave", function(self)
                    local cur = ns.GetTheme()
                    self.bg:SetColorTexture(cur.menu[1], cur.menu[2], cur.menu[3], 0)
                    self.text:SetTextColor(cur.text[1], cur.text[2], cur.text[3], 1)
                end)
                row:SetScript("OnClick", function(self)
                    CloseMinimapMenu()
                    if self.onClick then self.onClick() end
                end)
                minimapRows[i] = row
            end
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", minimapMenu, "TOPLEFT", 4, -5 - (i - 1) * 24)
            row:SetPoint("TOPRIGHT", minimapMenu, "TOPRIGHT", -4, -5 - (i - 1) * 24)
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

    minimapMenu:SetSize(176, (#menuItems * 24) + 10)
    minimapMenu:ClearAllPoints()
    minimapMenu:SetPoint("TOPRIGHT", minimapBtn, "BOTTOMLEFT", 4, -2)
    minimapMenu:Show()
end

local function InitMinimapButton()
    if minimapBtn or not Minimap then return end

    minimapBtn = CreateFrame("Button", "CombeeMinimapButton", Minimap)
    minimapBtn:SetSize(31, 31)
    minimapBtn:SetFrameStrata("MEDIUM")
    minimapBtn:SetFrameLevel(8)
    minimapBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    minimapBtn:RegisterForDrag("LeftButton")

    local bg = minimapBtn:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(20, 20)
    bg:SetPoint("TOPLEFT", 7.5, -6)

    local icon = minimapBtn:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(COMBEE_ICON_64)
    icon:SetTexCoord(0.14, 0.90, 0.10, 0.86)
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER", bg, "CENTER", 0, 0)

    local border = minimapBtn:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    minimapBtn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local function OnDragUpdate(self)
        if IsMouseButtonDown and not IsMouseButtonDown("LeftButton") then
            self:SetScript("OnUpdate", nil)
            return
        end
        local mx, my = Minimap:GetCenter()
        local scale = Minimap:GetEffectiveScale()
        local cx, cy = GetCursorPosition()
        if mx and my and scale and scale > 0 and ns.db then
            ns.db.minimapAngle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
            PlaceMinimapButton()
        end
    end

    minimapBtn:SetScript("OnDragStart", function(self)
        CloseMinimapMenu()
        self:SetScript("OnUpdate", OnDragUpdate)
    end)
    minimapBtn:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    minimapBtn:SetScript("OnHide", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    minimapBtn:SetScript("OnClick", function(self)
        UI.HideTooltipIfOwned(self)
        ToggleMinimapMenu()
    end)
    minimapBtn:SetScript("OnEnter", function(self)
        if not GameTooltip or (minimapMenu and minimapMenu:IsShown()) then return end
        local th = ns.GetTheme()
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine(th.accentHex .. "Combee|r", 1, 1, 1)
        GameTooltip:AddLine("Click: open menu", 0.85, 0.90, 0.95)
        GameTooltip:AddLine("Drag: move button", 0.65, 0.70, 0.76)
        GameTooltip:Show()
    end)
    minimapBtn:SetScript("OnLeave", function(self)
        UI.HideTooltipIfOwned(self)
    end)

    if Minimap.HookScript then
        Minimap:HookScript("OnSizeChanged", PlaceMinimapButton)
    end

    O:UpdateMinimapButton()
end

function O:UpdateMinimapButton()
    if not minimapBtn then return end
    if ns.db and ns.db.showMinimapButton ~= false then
        PlaceMinimapButton()
        minimapBtn:Show()
    else
        CloseMinimapMenu()
        minimapBtn:Hide()
    end
end

function O:OnLogin()
    InitMinimapButton()
    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local panel = CreateFrame("Frame")
        local th = ns.GetTheme()
        local panelIcon = panel:CreateTexture(nil, "ARTWORK")
        panelIcon:SetTexture(COMBEE_ICON_128)
        panelIcon:SetSize(28, 28)
        panelIcon:SetPoint("TOPLEFT", 16, -12)

        local header = MakeText(panel, 16, th.text, "LEFT", true)
        header:SetPoint("LEFT", panelIcon, "RIGHT", 8, 0)

        local desc = MakeText(panel, 12, th.dim, "LEFT", false)
        desc:SetPoint("TOPLEFT", panelIcon, "BOTTOMLEFT", 0, -8)
        desc:SetText("Scrolling combat numbers, proc alerts, live damage meter, post-combat summaries & timeline viewer.")

        RegisterThemed(function(cur)
            header:SetTextColor(cur.text[1], cur.text[2], cur.text[3], 1)
            header:SetText(cur.accentHex .. "Combee|r")
            desc:SetTextColor(cur.dim[1], cur.dim[2], cur.dim[3], 1)
        end)

        local openBtn = MakeButton(panel, 180, 28, "Open Options (/combee)", function()
            O:Toggle()
        end)
        openBtn:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -16)

        local ok, category = pcall(Settings.RegisterCanvasLayoutCategory, panel, "Combee")
        if ok and category then
            pcall(Settings.RegisterAddOnCategory, category)
        end
    end
end
