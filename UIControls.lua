local ADDON, ns = ...

--------------------------------------------------------------------------------
-- UIControls — Reusable Themed Form Widgets, Dropdown Menu & ColorPicker Host
--
-- Decoupled from `OptionsWindow` and `ns.db`:
--   • `ns.ThemeGroup`: per-host theme updater registry
--   • `ns.UIControls`: buttons, folder/modern tabs, checkboxes, sliders,
--     dropdowns, color swatches, section headings, notes, and card pairs
--   • Semantic `ns.THEMES` token rendering (`ctrlBg`, `ctrlHov`, `ctrlEdge`,
--     `ctrlLabel`, `sliderVal`, `menuHov`, `menuSel`, `ruleAlpha`)
--------------------------------------------------------------------------------

local UI            = ns.UI
local Clamp         = ns.Clamp
local Fill          = UI.Fill
local Border        = UI.Border
local SetEdgesColor = UI.SetEdgesColor
local MakeText      = UI.MakeText

--------------------------------------------------------------------------------
-- ThemeGroup — Scoped Theme Updater Collection
--------------------------------------------------------------------------------
local ThemeGroup = ns.Class("ThemeGroup")
ns.ThemeGroup = ThemeGroup

function ThemeGroup:Init()
    self.updaters = {}
end

function ThemeGroup:Register(fn)
    if type(fn) ~= "function" then return end
    self.updaters[#self.updaters + 1] = fn
    fn(ns.GetTheme())
end

function ThemeGroup:ApplyAll(theme)
    local th = theme or ns.GetTheme()
    for i = 1, #self.updaters do
        self.updaters[i](th)
    end
end

--------------------------------------------------------------------------------
-- UIControls Class — Shared Dropdown Popup, ColorPicker & Widget Factories
--------------------------------------------------------------------------------
local UIControlsClass = ns.Class("UIControls")
ns.UIControlsClass = UIControlsClass

function UIControlsClass:Init()
    self.dropdownMenu = nil
    self.dropdownRows = {}
    self.activeDropdown = nil

    self.activeColorTarget      = nil
    self.activeColorOrig        = nil
    self.savedColorPickerStrata = nil
    self.hookedColorPickerHide  = false
end

local function RegisterOnGroup(themeGroup, fn)
    if themeGroup and themeGroup.Register then
        themeGroup:Register(fn)
    else
        fn(ns.GetTheme())
    end
end

local function PaintControlSurface(bg, edges, th, hovered)
    if hovered then
        local c = th.ctrlHov or th.btnHov
        bg:SetColorTexture(c[1], c[2], c[3], c[4] or 1)
        SetEdgesColor(edges, th.accent, 0.95)
    else
        local c = th.ctrlBg or th.btn
        bg:SetColorTexture(c[1], c[2], c[3], c[4] or 1)
        local edge = th.ctrlEdge or th.line
        SetEdgesColor(edges, edge, edge[4] or 1)
    end
end

--------------------------------------------------------------------------------
-- Shared Dropdown Popup Menu (Zero `UIDropDownMenu` or `UISpecialFrames` Taint)
--------------------------------------------------------------------------------
function UIControlsClass:CloseDropdown()
    self.activeDropdown = nil
    if self.dropdownMenu then
        self.dropdownMenu:Hide()
    end
end

function UIControlsClass:PaintDropdownRows(theme)
    local th = theme or ns.GetTheme()
    local selCol = th.menuSel
    for i = 1, #self.dropdownRows do
        local row = self.dropdownRows[i]
        if row:IsShown() then
            if row.isSelected then
                row.bg:SetColorTexture(selCol[1], selCol[2], selCol[3], selCol[4] or 0.85)
                row.text:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
            else
                row.bg:SetColorTexture(th.menu[1], th.menu[2], th.menu[3], 0)
                row.text:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
            end
        end
    end
end

function UIControlsClass:ApplyMenuTheme(theme)
    if not self.dropdownMenu then return end
    local th = theme or ns.GetTheme()
    ns.ApplyChrome(self.dropdownMenu, "menu")
    self:PaintDropdownRows(th)
end

function UIControlsClass:EnsureDropdownMenu()
    if self.dropdownMenu then return self.dropdownMenu end
    local ctrls = self

    -- Transient `TOOLTIP`-strata popup: intentionally NOT added to `UISpecialFrames`
    local menu = CreateFrame("Frame", "CombeeDropdownMenu", UIParent, "BackdropTemplate")
    self.dropdownMenu = menu
    menu:SetFrameStrata("TOOLTIP")
    menu:SetFrameLevel(10)
    menu:SetClampedToScreen(true)
    menu:SetScript("OnHide", function()
        ctrls.activeDropdown = nil
    end)
    menu:Hide()

    local closeFn = function()
        ctrls:CloseDropdown()
    end
    UI.AttachOutsideClickCloser(menu, closeFn, function()
        local dd = ctrls.activeDropdown
        return dd and dd.btn and UI.IsMouseOverSafe(dd.btn)
    end)
    UI.RegisterPopupMenu(menu, closeFn)
    ns.ApplyChrome(menu, "menu")
    return menu
end

function UIControlsClass:OpenDropdown(dd)
    local menu = self:EnsureDropdownMenu()
    UI.CloseAllPopupMenus(menu)
    if self.activeDropdown == dd and menu:IsShown() then
        self:CloseDropdown()
        return
    end
    self.activeDropdown = dd
    ns.ApplyChrome(menu, "menu")

    local cur   = ns.GetTheme()
    local items = dd.items or {}
    local rowH  = 22
    local btnW  = dd.btn:GetWidth()
    local menuW = (btnW and btnW > 0) and btnW or 140
    local menuH = (#items * rowH) + 10
    local ctrls = self

    menu:SetSize(menuW, menuH)
    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", dd.btn, "BOTTOMLEFT", 0, -2)

    for i = 1, math.max(#items, #self.dropdownRows) do
        local row = self.dropdownRows[i]
        if i <= #items then
            local item = items[i]
            if not row then
                row = CreateFrame("Button", nil, menu)
                row:SetHeight(rowH)
                row.bg   = Fill(row, cur.menu, 0)
                row.text = MakeText(row, 11, cur.text, "LEFT", true)
                row.text:SetPoint("LEFT", 8, 0)
                row.text:SetPoint("RIGHT", -8, 0)
                row:SetScript("OnEnter", function(r)
                    local th = ns.GetTheme()
                    local hov = th.menuHov
                    r.bg:SetColorTexture(hov[1], hov[2], hov[3], hov[4] or 0.85)
                end)
                row:SetScript("OnLeave", function(r)
                    local th = ns.GetTheme()
                    if r.isSelected then
                        local sel = th.menuSel
                        r.bg:SetColorTexture(sel[1], sel[2], sel[3], sel[4] or 0.85)
                    else
                        r.bg:SetColorTexture(th.menu[1], th.menu[2], th.menu[3], 0)
                    end
                end)
                self.dropdownRows[i] = row
            end

            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", menu, "TOPLEFT", 5, -5 - (i - 1) * rowH)
            row:SetPoint("TOPRIGHT", menu, "TOPRIGHT", -5, -5 - (i - 1) * rowH)
            row.text:SetText(item.label)
            row.isSelected = (dd.value == item.value)

            row:SetScript("OnClick", function()
                dd:SetValue(item.value)
                ctrls:CloseDropdown()
                if dd.onSelect then
                    dd.onSelect(item.value)
                end
            end)
            row:Show()
        elseif row then
            row:Hide()
        end
    end

    self:PaintDropdownRows(cur)
    menu:Show()
end

--------------------------------------------------------------------------------
-- Shared ColorPicker Lifecycle (Restores Original `ColorPickerFrame` Strata)
--------------------------------------------------------------------------------
function UIControlsClass:OpenColorPicker(colorTable, onChanged)
    self:CloseDropdown()
    if not ColorPickerFrame or type(colorTable) ~= "table" then return end

    local origR, origG, origB
    if ColorPickerFrame:IsShown() and self.activeColorTarget == colorTable and self.activeColorOrig then
        origR, origG, origB = self.activeColorOrig[1], self.activeColorOrig[2], self.activeColorOrig[3]
    else
        origR, origG, origB = colorTable[1], colorTable[2], colorTable[3]
    end

    local function applyColor()
        local r, g, b = ColorPickerFrame:GetColorRGB()
        colorTable[1], colorTable[2], colorTable[3] = r, g, b
        if onChanged then onChanged(r, g, b) end
    end

    local function cancelColor()
        colorTable[1], colorTable[2], colorTable[3] = origR, origG, origB
        if onChanged then onChanged(origR, origG, origB) end
    end

    local ctrls = self
    if not self.hookedColorPickerHide and ColorPickerFrame.HookScript then
        self.hookedColorPickerHide = true
        ColorPickerFrame:HookScript("OnHide", function()
            ctrls.activeColorTarget = nil
            ctrls.activeColorOrig   = nil
            if ctrls.savedColorPickerStrata and ColorPickerFrame.SetFrameStrata then
                local restore = ctrls.savedColorPickerStrata
                ctrls.savedColorPickerStrata = nil
                ColorPickerFrame:SetFrameStrata(restore)
            end
        end)
    end

    if not self.savedColorPickerStrata and ColorPickerFrame.GetFrameStrata then
        local curStrata = ColorPickerFrame:GetFrameStrata()
        if curStrata and curStrata ~= "FULLSCREEN_DIALOG" then
            self.savedColorPickerStrata = curStrata
        end
    end
    ColorPickerFrame:SetFrameStrata("FULLSCREEN_DIALOG")

    if ColorPickerFrame.SetupColorPickerAndShow then
        ColorPickerFrame:SetupColorPickerAndShow({
            r          = origR,
            g          = origG,
            b          = origB,
            hasOpacity = false,
            swatchFunc = applyColor,
            cancelFunc = cancelColor,
        })
    else
        ColorPickerFrame.hasOpacity     = false
        ColorPickerFrame.previousValues = { origR, origG, origB }
        ColorPickerFrame.func           = applyColor
        ColorPickerFrame.cancelFunc     = cancelColor
        ColorPickerFrame:SetColorRGB(origR, origG, origB)
        ColorPickerFrame:Hide()
        ColorPickerFrame:Show()
    end

    -- Assign AFTER SetupColorPickerAndShow / Hide()+Show() so internal OnHide does not wipe active state
    self.activeColorTarget = colorTable
    self.activeColorOrig   = { origR, origG, origB }
end

function UIControlsClass:RollbackActiveColorPicker()
    if ColorPickerFrame and ColorPickerFrame:IsShown() and self.activeColorTarget and self.activeColorOrig then
        self.activeColorTarget[1] = self.activeColorOrig[1]
        self.activeColorTarget[2] = self.activeColorOrig[2]
        self.activeColorTarget[3] = self.activeColorOrig[3]
        self.activeColorTarget = nil
        self.activeColorOrig   = nil
        ColorPickerFrame:Hide()
        return true
    end
    return false
end

--------------------------------------------------------------------------------
-- Themed Form Control Builders
--------------------------------------------------------------------------------
function UIControlsClass:CreateCheckIndicator(parent, anchorPoint, x, y)
    local cur = ns.GetTheme()
    local pt  = anchorPoint or "LEFT"
    local box = CreateFrame("Frame", nil, parent)
    box:SetSize(16, 16)
    box:SetPoint(pt, parent, pt, x or 0, y or 0)
    box.bg    = Fill(box, cur.ctrlBg or cur.btn)
    box.edges = Border(box, cur.ctrlEdge or cur.line)

    local fill = box:CreateTexture(nil, "ARTWORK")
    fill:SetPoint("TOPLEFT", 3, -3)
    fill:SetPoint("BOTTOMRIGHT", -3, 3)
    fill:SetColorTexture(cur.accent[1], cur.accent[2], cur.accent[3], 1)
    fill:Hide()
    box.fill = fill

    local blizzBox = box:CreateTexture(nil, "BACKGROUND", nil, 1)
    blizzBox:SetAllPoints(box)
    blizzBox:Hide()
    box.hasBlizzBoxAtlas = ns.TrySetAtlas(blizzBox, { "checkbox-minimal" }, false)
    box.blizzBox = blizzBox

    local hovGlow = box:CreateTexture(nil, "ARTWORK", nil, 1)
    hovGlow:SetPoint("TOPLEFT", 1, -1)
    hovGlow:SetPoint("BOTTOMRIGHT", -1, 1)
    hovGlow:SetColorTexture(1.00, 0.90, 0.72, 0.14)
    hovGlow:SetBlendMode("ADD")
    hovGlow:Hide()
    box.hovGlow = hovGlow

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
                self.blizzBox:SetVertexColor(1, 1, 1, 1)
                self.blizzBox:Show()
                self.hovGlow:SetShown(hovered == true)
            else
                self.blizzBox:Hide()
                self.hovGlow:Hide()
                self.bg:SetAlpha(1)
                PaintControlSurface(self.bg, self.edges, th, hovered == true)
            end
            self.blizzCheck:SetShown(checked == true)
        else
            self.blizzBox:Hide()
            self.blizzCheck:Hide()
            self.hovGlow:Hide()
            self.bg:SetAlpha(1)
            PaintControlSurface(self.bg, self.edges, th, hovered == true)
            self.fill:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 1)
            self.fill:SetShown(checked == true)
            if checked or hovered then
                SetEdgesColor(self.edges, th.accent, 0.95)
            end
        end
    end
    return box
end

function UIControlsClass:CreateButton(parent, width, height, label, onClick, blizzKind, themeGroup)
    local th = ns.GetTheme()
    local b  = CreateFrame("Button", nil, parent)
    b:SetSize(width, height)
    b.bg    = Fill(b, th.btn)
    b.edges = Border(b, th.line)
    b.label = MakeText(b, 11, th.btnText, "CENTER", true)
    b.label:SetPoint("CENTER")
    b.label:SetText(label)
    ns.EnsureBlizzButtonSkin(b, blizzKind or "red")

    b.selected = false
    b.isDown   = false
    function b:SetText(txt)
        self.label:SetText(txt)
    end

    function b:Paint(hovered)
        local cur   = ns.GetTheme()
        local isHov = (hovered == true) or (hovered == nil and UI.IsMouseOverSafe(self))
        local state = self.isDown and "pressed" or (isHov and "hover" or "normal")
        local skinApplied, hasBakedGlyph = ns.PaintBlizzButtonSkin(self, state, self.selected)
        if skinApplied then
            self.bg:SetAlpha(0)
            SetEdgesColor(self.edges, cur.line, 0)
            if hasBakedGlyph then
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
        self.selected = (sel == true)
        self:Paint()
    end

    b:SetScript("OnEnter", function(selfBtn) selfBtn:Paint(true) end)
    b:SetScript("OnLeave", function(selfBtn)
        selfBtn.isDown = false
        selfBtn:Paint(false)
    end)
    b:SetScript("OnMouseDown", function(selfBtn)
        selfBtn.isDown = true
        selfBtn:Paint(true)
    end)
    b:SetScript("OnMouseUp", function(selfBtn)
        selfBtn.isDown = false
        selfBtn:Paint(UI.IsMouseOverSafe(selfBtn))
    end)
    b:SetScript("OnClick", function(selfBtn)
        if onClick then onClick(selfBtn) end
    end)

    RegisterOnGroup(themeGroup, function() b:Paint(false) end)
    return b
end

function UIControlsClass:CreateDropdown(parent, totalWidth, label, items, onSelect, labelWidth, themeGroup)
    local cur    = ns.GetTheme()
    local ctrls  = self
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(totalWidth, 24)
    holder.items    = items
    holder.onSelect = onSelect
    holder.value    = nil

    local lbl = MakeText(holder, 11, cur.ctrlLabel or cur.dim, "LEFT", true)
    lbl:SetPoint("LEFT", holder, "LEFT", 0, 0)
    lbl:SetText(label)

    local btnW = totalWidth - (labelWidth or 82)
    local btn  = CreateFrame("Button", nil, holder)
    btn:SetSize(btnW, 22)
    btn:SetPoint("RIGHT", holder, "RIGHT", 0, 0)
    btn.bg    = Fill(btn, cur.ctrlBg or cur.btn)
    btn.edges = Border(btn, cur.ctrlEdge or cur.line)
    ns.EnsureBlizzButtonSkin(btn, "control")

    local valFS = MakeText(btn, 11, cur.text, "LEFT", true)
    valFS:SetPoint("LEFT", 8, 0)
    valFS:SetPoint("RIGHT", -20, 0)

    local arrow = MakeText(btn, 10, cur.dim, "RIGHT", true)
    arrow:SetPoint("RIGHT", -7, 0)
    arrow:SetText("v")

    local function paintState(hovered)
        local th     = ns.GetTheme()
        local lblCol = th.ctrlLabel or th.dim
        lbl:SetTextColor(lblCol[1], lblCol[2], lblCol[3], 1)

        local skinApplied = ns.PaintBlizzButtonSkin(btn, hovered and "hover" or "normal", false)
        if skinApplied then
            btn.bg:SetAlpha(0)
            SetEdgesColor(btn.edges, th.line, 0)
            valFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
            arrow:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
        else
            btn.bg:SetAlpha(1)
            PaintControlSurface(btn.bg, btn.edges, th, hovered)
            valFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
            local ac = (hovered or th.isBlizzard) and th.accent or th.dim
            arrow:SetTextColor(ac[1], ac[2], ac[3], 1)
        end
    end

    btn:SetScript("OnEnter", function() paintState(true) end)
    btn:SetScript("OnLeave", function() paintState(false) end)
    btn:SetScript("OnClick", function()
        ctrls:OpenDropdown(holder)
    end)

    RegisterOnGroup(themeGroup, function() paintState(false) end)

    holder.btn = btn
    function holder:SetValue(val)
        self.value = val
        local display = tostring(val or "")
        for _, item in ipairs(self.items or {}) do
            if item.value == val then
                display = item.label
                break
            end
        end
        valFS:SetText(display)
    end

    return holder
end

function UIControlsClass:CreateCheckbox(parent, width, label, onToggle, themeGroup)
    local cur   = ns.GetTheme()
    local ctrls = self
    local row   = CreateFrame("Button", nil, parent)
    row:SetSize(width, 21)

    local box = self:CreateCheckIndicator(row, "LEFT", 0, 0)

    local text = MakeText(row, 11, cur.label or cur.text, "LEFT", true)
    text:SetPoint("LEFT", box, "RIGHT", 8, 0)
    text:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    text:SetText(label)

    row.checked              = false
    row.disabled             = false
    row.disabledTooltip      = nil
    row.disabledTooltipTitle = nil

    function row:Paint(hovered)
        local th = ns.GetTheme()
        if self.disabled then
            text:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.48)
            box:SetAlpha(0.40)
            box:Paint(th, false, false)
        else
            local col = th.label or th.text
            text:SetTextColor(col[1], col[2], col[3], 1)
            box:SetAlpha(1)
            box:Paint(th, self.checked, hovered == true)
        end
    end

    function row:SetChecked(val)
        self.checked = (val == true)
        self:Paint(UI.IsMouseOverSafe(self))
    end

    function row:SetDisabled(disabled, tooltipText, tooltipTitle)
        self.disabled             = (disabled == true)
        self.disabledTooltip      = tooltipText
        self.disabledTooltipTitle = tooltipTitle
        self:Paint(UI.IsMouseOverSafe(self))
    end

    row:SetScript("OnEnter", function(selfRow)
        if selfRow.disabled then
            if selfRow.disabledTooltip and GameTooltip then
                GameTooltip:SetOwner(selfRow, "ANCHOR_RIGHT")
                GameTooltip:ClearLines()
                GameTooltip:AddLine(selfRow.disabledTooltipTitle or "Requires Live Damage Meter", 1.00, 0.82, 0.25)
                GameTooltip:AddLine(selfRow.disabledTooltip, 0.82, 0.86, 0.90, true)
                GameTooltip:Show()
            end
            return
        end
        selfRow:Paint(true)
    end)
    row:SetScript("OnLeave", function(selfRow)
        if selfRow.disabled then
            UI.HideTooltipIfOwned(selfRow)
            return
        end
        selfRow:Paint(false)
    end)
    row:SetScript("OnClick", function(selfRow)
        if selfRow.disabled then return end
        ctrls:CloseDropdown()
        selfRow:SetChecked(not selfRow.checked)
        if onToggle then onToggle(selfRow.checked) end
    end)

    RegisterOnGroup(themeGroup, function() row:Paint(false) end)
    return row
end

function UIControlsClass:CreateSlider(parent, width, label, minV, maxV, step, fmt, onChange, themeGroup)
    local cur    = ns.GetTheme()
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(width, 33)

    local title = MakeText(holder, 11, cur.ctrlLabel or cur.dim, "LEFT", true)
    title:SetPoint("TOPLEFT", 0, 0)
    title:SetText(label)

    local valText = MakeText(holder, 11, cur.sliderVal or cur.text, "RIGHT", true)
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
    local trackEdges = Border(trackFrame, cur.ctrlEdge or cur.line, 0)

    local thumb = slider:CreateTexture(nil, "OVERLAY")
    thumb:SetSize(12, 12)
    thumb:SetColorTexture(cur.accent[1], cur.accent[2], cur.accent[3], 1)
    slider:SetThumbTexture(thumb)

    local hasBlizzThumbAtlas = ns.HasAtlas("Minimal_Slider_Thumb") or ns.HasAtlas("minimal-slider-thumb")

    RegisterOnGroup(themeGroup, function(th)
        local lblCol = th.ctrlLabel or th.dim
        local valCol = th.sliderVal or th.text
        title:SetTextColor(lblCol[1], lblCol[2], lblCol[3], 1)
        valText:SetTextColor(valCol[1], valCol[2], valCol[3], 1)

        if th.isBlizzard then
            trackFrame:SetHeight(6)
            track:SetColorTexture(0.09, 0.08, 0.07, 0.96)
            SetEdgesColor(trackEdges, th.ctrlEdge or th.line, 0.85)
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
            trackFrame:SetHeight(4)
            track:SetColorTexture(th.track[1], th.track[2], th.track[3], 1)
            SetEdgesColor(trackEdges, th.line, 0)
            thumb:SetSize(12, 12)
            if thumb.SetRotation then thumb:SetRotation(0) end
            thumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 1)
        end
    end)

    local function snapStep(rawV)
        local safeStep = (step and step > 0) and step or 1
        local nSteps   = math.floor(((rawV - minV) / safeStep) + 0.5)
        local rawSnap  = Clamp(minV + (nSteps * safeStep), minV, maxV)
        return tonumber(string.format("%.6f", rawSnap)) or rawSnap
    end

    local silent = false
    function holder:SetValueSilent(v)
        local snapped = snapStep(v)
        silent = true
        slider:SetValue(snapped)
        valText:SetText(fmt(snapped))
        silent = false
    end

    slider:SetScript("OnValueChanged", function(_, v)
        local snapped = snapStep(v)
        valText:SetText(fmt(snapped))
        if (not silent) and onChange then
            onChange(snapped)
        end
    end)

    return holder
end

function UIControlsClass:CreateColorSwatch(parent, width, label, getColorFn, onColorChanged, themeGroup)
    local cur   = ns.GetTheme()
    local ctrls = self
    local btn   = CreateFrame("Button", nil, parent)
    btn:SetSize(width, 24)
    btn.bg    = Fill(btn, cur.ctrlBg or cur.btn)
    btn.edges = Border(btn, cur.ctrlEdge or cur.line)
    ns.EnsureBlizzButtonSkin(btn, "control")

    local swatch = btn:CreateTexture(nil, "ARTWORK")
    swatch:SetSize(16, 14)
    swatch:SetPoint("LEFT", 6, 0)

    local lbl = MakeText(btn, 11, cur.label or cur.text, "LEFT", true)
    lbl:SetPoint("LEFT", swatch, "RIGHT", 8, 0)
    lbl:SetText(label)

    local function paintState(hovered)
        local th     = ns.GetTheme()
        local txtCol = th.label or th.text
        lbl:SetTextColor(txtCol[1], txtCol[2], txtCol[3], 1)
        if ns.PaintBlizzButtonSkin(btn, hovered and "hover" or "normal", false) then
            btn.bg:SetAlpha(0)
            SetEdgesColor(btn.edges, th.line, 0)
        else
            btn.bg:SetAlpha(1)
            PaintControlSurface(btn.bg, btn.edges, th, hovered)
        end
    end

    RegisterOnGroup(themeGroup, function() paintState(false) end)

    btn:SetScript("OnEnter", function() paintState(true) end)
    btn:SetScript("OnLeave", function() paintState(false) end)

    function btn:RefreshColor()
        local col = getColorFn and getColorFn() or nil
        if col then
            swatch:SetColorTexture(col[1], col[2], col[3], 1)
        end
    end

    btn:SetScript("OnClick", function(selfBtn)
        local col = getColorFn and getColorFn() or nil
        if not col then return end
        ctrls:OpenColorPicker(col, function()
            selfBtn:RefreshColor()
            if onColorChanged then onColorChanged(col) end
        end)
    end)

    return btn
end

function UIControlsClass:CreateSectionHeading(parent, y, txt, themeGroup)
    local h = MakeText(parent, 12, ns.GetTheme().heading or ns.GetTheme().accent, "LEFT", true)
    h:SetPoint("TOPLEFT", 14, y)
    h:SetText(txt)

    local rule = UI.SnapToPixelGrid(parent:CreateTexture(nil, "BORDER"))
    rule:SetHeight(1)
    rule:SetPoint("TOPLEFT", parent, "TOPLEFT", 14, y - 16)
    rule:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -14, y - 16)
    rule:Hide()

    RegisterOnGroup(themeGroup, function(th)
        local col = th.heading or th.accent
        h:SetTextColor(col[1], col[2], col[3], 1)
        local rAlpha = th.ruleAlpha or 0
        if rAlpha > 0 then
            rule:SetColorTexture(th.line[1], th.line[2], th.line[3], rAlpha)
            rule:Show()
        else
            rule:Hide()
        end
    end)
    return y - 24
end

function UIControlsClass:CreateNote(parent, width, y, txt, themeGroup)
    local fs = MakeText(parent, 10, ns.GetTheme().dim, "LEFT", false)
    fs:SetWidth(width)
    fs:SetPoint("TOPLEFT", 14, y)
    if fs.SetSpacing then fs:SetSpacing(2) end
    fs:SetText(txt)
    RegisterOnGroup(themeGroup, function(th)
        fs:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.92)
    end)
    return fs
end

function UIControlsClass:CreateTabButton(parent, width, height, label, onClick, themeGroup)
    local th = ns.GetTheme()
    local b  = CreateFrame("Button", nil, parent)
    b:SetSize(width, height)
    b.bg        = Fill(b, th.btn)
    b.edges     = Border(b, th.line)
    b.accentBar = UI.SnapToPixelGrid(b:CreateTexture(nil, "OVERLAY"))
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
            self.accentBar:SetPoint("TOPLEFT", 1, -1)
            self.accentBar:SetPoint("TOPRIGHT", -1, -1)
            self.accentBar:SetHeight(1)
            self.accentBar:SetColorTexture(0.95, 0.78, 0.30, 0.85)
            if self.active then
                self.accentBar:Show()
                self.bg:SetColorTexture(0.18, 0.14, 0.11, 0.96)
                SetEdgesColor(self.edges, { 0.54, 0.43, 0.28 }, 0.95)
                if self.edges[2] then self.edges[2]:SetAlpha(0) end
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

    b:SetScript("OnEnter", function(selfBtn)
        if not selfBtn.active then
            local cur = ns.GetTheme()
            if cur.isBlizzard then
                selfBtn.bg:SetColorTexture(0.15, 0.12, 0.09, 0.90)
                selfBtn.label:SetTextColor(1.00, 0.90, 0.58, 1)
            else
                selfBtn.bg:SetColorTexture(cur.btnHov[1], cur.btnHov[2], cur.btnHov[3], 0.9)
                selfBtn.label:SetTextColor(cur.text[1], cur.text[2], cur.text[3], 1)
            end
        end
    end)
    b:SetScript("OnLeave", function(selfBtn)
        selfBtn:Paint()
    end)
    b:SetScript("OnClick", function(selfBtn)
        if onClick then onClick(selfBtn) end
    end)

    RegisterOnGroup(themeGroup, function() b:Paint() end)
    return b
end

function UIControlsClass:CreateCardPair(parent, height, themeGroup)
    local h = height or 424
    local leftCard = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    leftCard:SetSize(258, h)
    leftCard:SetPoint("TOPLEFT", 0, 0)
    RegisterOnGroup(themeGroup, function() ns.ApplyChrome(leftCard, "card") end)

    local rightCard = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    rightCard:SetSize(258, h)
    rightCard:SetPoint("TOPRIGHT", 0, 0)
    RegisterOnGroup(themeGroup, function() ns.ApplyChrome(rightCard, "card") end)

    return leftCard, rightCard
end

local UIControls = UIControlsClass:New()
ns.UIControls = UIControls
