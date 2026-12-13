local ADDON, ns = ...

--------------------------------------------------------------------------------
-- TimelineWindow — Pure `self`-Method Window Chrome & Polymorphic View Host
--
-- Coordinates shared window chrome, time grid/ruler, horizontal & vertical
-- scroll/pan state, and view switching across Liskov-substitutable views:
--   • `TimelineTracksView` ("TRACKS")
--   • `TimelineGraphView`  ("DPS")
--------------------------------------------------------------------------------

local UI                 = ns.UI
local UIControls         = ns.UIControls
local Clamp              = ns.Clamp
local FormatNumber       = ns.FormatNumber
local HideTooltipIfOwned = UI.HideTooltipIfOwned

local VIEW_MODE_ITEMS = {
    { value = "TRACKS", label = "Tracks" },
    { value = "DPS",    label = "DPS Graph" },
    { value = "HPS",    label = "HPS Graph" },
}

local DEFAULT_GRAPH_SECONDS = 20.0
local DEFAULT_TRACK_SECONDS = 10.0
local RULER_HEIGHT          = 22
local PLOT_HEIGHT           = 330

local function ChooseTimeGridSteps(visSec)
    if visSec <= 16 then return 1, 5 end
    if visSec <= 35 then return 2, 10 end
    if visSec <= 75 then return 5, 15 end
    if visSec <= 160 then return 10, 30 end
    if visSec <= 320 then return 15, 60 end
    return 30, 60
end

local TimelineWindow = ns.Class("TimelineWindow")
ns.TimelineWindow = TimelineWindow

function TimelineWindow:Init()
    self.ui = {}
    self.state = {
        currentData       = nil,
        currentActorLabel = nil,
        viewMode          = "TRACKS",
        graphVisibleSec   = DEFAULT_GRAPH_SECONDS,
        scrollSec         = 0,
        maxScrollSec      = 0,
        scrollY           = 0,
        maxScrollY        = 0,
        draggingPan       = false,
        dragStartX        = 0,
        dragStartSec      = 0,
    }
    self.geomScratch = {
        dur         = 1.0,
        innerLabelW = 194,
        innerPlotW  = 498,
        pad         = 1,
        activePlotW = 500,
        viewStart   = 0,
        viewEnd     = 10.0,
        pxPerSec    = 49.8,
    }
    self.gridLines   = {}
    self.rulerLabels = {}

    self.themeGroup = ns.ThemeGroup:New()
    self.tracksView = ns.TimelineTracksView:New()
    self.graphView  = ns.TimelineGraphView:New()
    self.views = {
        TRACKS = self.tracksView,
        DPS    = self.graphView,
        HPS    = self.graphView,
    }
    self.activeView = self.tracksView

    local selfRef = self
    self._onPanUpdateFn = function()
        selfRef:OnPanUpdate()
    end
end

function TimelineWindow:GetActiveView()
    return self.views[self.state.viewMode] or self.tracksView
end

function TimelineWindow:GetActiveVisibleSeconds()
    return self:GetActiveView():GetVisibleSeconds(self.state.currentData, self.state)
end

function TimelineWindow:GetInnerWidths()
    local spec = self:GetActiveView():GetLayoutSpec()
    local pad  = 1
    local lw   = spec.labelWidth
    local pw   = spec.plotWidth
    return (lw - pad * 2), (pw - pad * 2), pad, lw, pw
end

--------------------------------------------------------------------------------
-- Pan Dragging, Scrolling & Zoom Helpers
--------------------------------------------------------------------------------
function TimelineWindow:OnPanUpdate()
    local st = self.state
    if not st.draggingPan then
        if self.ui.plotClip then self.ui.plotClip:SetScript("OnUpdate", nil) end
        return
    end
    if not IsMouseButtonDown then
        self:StopPanDrag()
        return
    end
    local okDown, isDown = pcall(IsMouseButtonDown, "LeftButton")
    if (not okDown) or (not ns.SafeBool(isDown)) then
        self:StopPanDrag()
        return
    end
    local scale = ns.SafeNumber(self.ui.plotClip:GetEffectiveScale()) or 1
    if scale <= 0 then scale = 1 end
    local rawX = GetCursorPosition()
    local cx = ns.SafeNumber(rawX) or 0
    local dx = (cx / scale) - st.dragStartX
    local _, innerPlotW = self:GetInnerWidths()
    local pxPerSec = innerPlotW / self:GetActiveVisibleSeconds()
    self:SetHorizontalScroll(st.dragStartSec - (dx / pxPerSec))
end

function TimelineWindow:StartPanDrag()
    local st = self.state
    if st.maxScrollSec <= 0 or not self.ui.plotClip then return end
    st.draggingPan  = true
    local scale     = ns.SafeNumber(self.ui.plotClip:GetEffectiveScale()) or 1
    if scale <= 0 then scale = 1 end
    local rawX      = GetCursorPosition()
    st.dragStartX   = (ns.SafeNumber(rawX) or 0) / scale
    st.dragStartSec = st.scrollSec
    self.ui.plotClip:SetScript("OnUpdate", self._onPanUpdateFn)
    self:GetActiveView():OnPanStateChanged(true)
end

function TimelineWindow:StopPanDrag()
    local wasDragging = self.state.draggingPan
    self.state.draggingPan = false
    if self.ui.plotClip then
        self.ui.plotClip:SetScript("OnUpdate", nil)
    end
    if wasDragging then
        self:GetActiveView():OnPanStateChanged(false)
    end
end

function TimelineWindow:WirePlotMousePan(frame)
    local win = self
    frame:EnableMouse(true)
    frame:SetScript("OnMouseDown", function(_, mouseBtn)
        if mouseBtn == "LeftButton" then
            win:StartPanDrag()
        end
    end)
    frame:SetScript("OnMouseUp", function()
        win:StopPanDrag()
    end)
end

function TimelineWindow:SetHorizontalScroll(sec)
    local st = self.state
    local nextSec = Clamp(sec, 0, st.maxScrollSec)
    if math.abs(nextSec - st.scrollSec) < 0.0005 then return end
    st.scrollSec = nextSec
    if self.ui.hSlider then
        self.ui.hSlider.silent = true
        self.ui.hSlider:SetValue(st.scrollSec)
        self.ui.hSlider.silent = false
    end
    self:RenderViewport()
end

function TimelineWindow:SetVerticalScroll(y)
    local st = self.state
    local nextY = Clamp(y, 0, st.maxScrollY)
    if math.abs(nextY - st.scrollY) < 0.005 then return end
    st.scrollY = nextY
    if self.ui.vSlider then
        self.ui.vSlider.silent = true
        self.ui.vSlider:SetValue(st.scrollY)
        self.ui.vSlider.silent = false
    end
    self:RenderViewport()
end

function TimelineWindow:SyncVerticalSlider()
    local ui = self.ui
    if not ui.vSlider then return end
    local st   = self.state
    local spec = self:GetActiveView():GetLayoutSpec()
    ui.vSlider.silent = true
    if st.maxScrollY > 0 then
        ui.vSlider:SetMinMaxValues(0, st.maxScrollY)
        ui.vSlider:SetValue(st.scrollY)
        ui.vSlider:SetShown(spec.supportsVerticalScroll == true)
    else
        ui.vSlider:SetMinMaxValues(0, 1)
        ui.vSlider:SetValue(0)
        ui.vSlider:Hide()
    end
    ui.vSlider.silent = false
end

function TimelineWindow:UpdateZoomFitButton()
    local ui = self.ui
    if not ui.zoomFitBtn then return end
    local spec = self:GetActiveView():GetLayoutSpec()
    local dur  = math.max(1.0, (self.state.currentData and self.state.currentData.duration) or 1.0)
    if spec.supportsZoomFit and dur > 10.5 then
        local isFull = (self:GetActiveVisibleSeconds() >= (dur - 0.1))
        ui.zoomFitLbl:SetText(isFull and (dur > 20.5 and "20s" or "10s") or "Full")
        ui.zoomFitBtn:Show()
    else
        ui.zoomFitBtn:Hide()
    end
end

function TimelineWindow:SyncHorizontalSlider()
    local st  = self.state
    local dur = math.max(1.0, (st.currentData and st.currentData.duration) or 1.0)
    st.maxScrollSec = math.max(0, dur - self:GetActiveVisibleSeconds())
    st.scrollSec    = Clamp(st.scrollSec, 0, st.maxScrollSec)
    local hSlider   = self.ui.hSlider
    if hSlider then
        hSlider.silent = true
        if st.maxScrollSec > 0.01 then
            hSlider:SetMinMaxValues(0, st.maxScrollSec)
            hSlider:SetValue(st.scrollSec)
            hSlider:Show()
        else
            hSlider:SetMinMaxValues(0, 1)
            hSlider:SetValue(0)
            hSlider:Hide()
        end
        hSlider.silent = false
    end
    self:UpdateZoomFitButton()
end

function TimelineWindow:GetCursorPlotFraction()
    local clip = self.ui.plotInnerClip
    if not clip then return 0.5 end
    local scale = ns.SafeNumber(clip:GetEffectiveScale()) or 1
    if scale <= 0 then scale = 1 end
    local rawX  = GetCursorPosition()
    local cx    = (ns.SafeNumber(rawX) or 0) / scale
    local left  = ns.SafeNumber(clip:GetLeft())
    local width = ns.SafeNumber(clip:GetWidth())
    if left and width and width > 0 and cx >= left and cx <= (left + width) then
        return Clamp((cx - left) / width, 0, 1)
    end
    return 0.5
end

function TimelineWindow:SetGraphVisibleWindow(nextVisSec, anchorFrac)
    local st      = self.state
    local dur     = math.max(1.0, (st.currentData and st.currentData.duration) or DEFAULT_GRAPH_SECONDS)
    local frac    = (anchorFrac ~= nil) and Clamp(anchorFrac, 0, 1) or 0.5
    local oldVis  = self:GetActiveVisibleSeconds()
    local anchorT = st.scrollSec + (oldVis * frac)
    st.graphVisibleSec = Clamp(nextVisSec, math.min(4.0, dur), dur)
    local newVis  = self:GetActiveVisibleSeconds()
    st.maxScrollSec = math.max(0, dur - newVis)
    st.scrollSec    = Clamp(anchorT - (newVis * frac), 0, st.maxScrollSec)
    self:SyncHorizontalSlider()
    self:RenderViewport()
end

function TimelineWindow:HandleMouseWheel(delta, isRuler)
    local isShift = (IsShiftKeyDown and IsShiftKeyDown()) == true
    self:GetActiveView():OnMouseWheel(delta, isShift, isRuler == true, self)
end

--------------------------------------------------------------------------------
-- Shared Time Grid, Ruler & Viewport Rendering
--------------------------------------------------------------------------------
function TimelineWindow:RenderTimeGridAndRuler(viewStart, viewEnd, pxPerSec, innerPlotW, activePlotW, pad, th)
    local ui = self.ui
    local pp = th.plot
    local tickStep, majorStep = ChooseTimeGridSteps(viewEnd - viewStart)
    local firstSec = math.floor(viewStart / tickStep) * tickStep
    local lastSec  = math.ceil(viewEnd / tickStep) * tickStep
    local _, onePx = UI.SnapPx(ui.plotInnerClip, 1)
    local gIdx = 0

    for sec = firstSec, lastSec, tickStep do
        if sec >= 0 then
            local x = (sec - viewStart) * pxPerSec
            if x >= -2 and x <= innerPlotW + 2 then
                local snappedX = math.floor((x / onePx) + 0.5) * onePx
                gIdx = gIdx + 1

                local gl = self.gridLines[gIdx]
                if not gl then
                    gl = UI.SnapToPixelGrid(ui.plotInnerClip:CreateTexture(nil, "BACKGROUND"))
                    gl:SetWidth(1)
                    self.gridLines[gIdx] = gl
                end
                gl:ClearAllPoints()
                gl:SetPoint("TOPLEFT", ui.plotInnerClip, "TOPLEFT", snappedX, 0)
                gl:SetPoint("BOTTOMLEFT", ui.plotInnerClip, "BOTTOMLEFT", snappedX, 0)
                local isMajor = (sec % majorStep == 0)
                local gc = isMajor and pp.grid5 or pp.grid
                gl:SetColorTexture(gc[1], gc[2], gc[3], gc[4])
                gl:Show()

                local rl = self.rulerLabels[gIdx]
                if not rl then
                    rl = UI.MakeText(ui.rulerClip, 10, th.dim, "CENTER", true)
                    self.rulerLabels[gIdx] = rl
                end
                local rx = pad + snappedX
                rl:ClearAllPoints()
                if rx < 16 then
                    rl:SetJustifyH("LEFT")
                    rl:SetPoint("BOTTOMLEFT", ui.rulerClip, "BOTTOMLEFT", math.max(3, rx), 4)
                elseif rx > (activePlotW - 16) then
                    rl:SetJustifyH("RIGHT")
                    rl:SetPoint("BOTTOMRIGHT", ui.rulerClip, "BOTTOMLEFT", math.min(activePlotW - 3, rx), 4)
                else
                    rl:SetJustifyH("CENTER")
                    rl:SetPoint("BOTTOM", ui.rulerClip, "BOTTOMLEFT", rx, 4)
                end
                rl:SetText(sec .. "s")
                local tc = isMajor and th.text or th.dim
                rl:SetTextColor(tc[1], tc[2], tc[3], 1)
                rl:Show()
            end
        end
    end

    for i = gIdx + 1, #self.gridLines do
        self.gridLines[i]:Hide()
    end
    for i = gIdx + 1, #self.rulerLabels do
        self.rulerLabels[i]:Hide()
    end
end

function TimelineWindow:RenderViewport()
    local st = self.state
    local ui = self.ui
    if not st.currentData or not ui.win or not ui.win:IsShown() then return end

    local dur = math.max(1.0, st.currentData.duration or 1.0)
    local innerLabelW, innerPlotW, pad, _, activePlotW = self:GetInnerWidths()
    local visSec    = self:GetActiveVisibleSeconds()
    local pxPerSec  = innerPlotW / visSec
    local viewStart = st.scrollSec
    local viewEnd   = st.scrollSec + visSec

    ui.rangeFS:SetText(string.format("%.1fs - %.1fs  /  %.1fs", viewStart, math.min(dur, viewEnd), dur))

    local th = ns.GetTheme()
    self:RenderTimeGridAndRuler(viewStart, viewEnd, pxPerSec, innerPlotW, activePlotW, pad, th)

    local geom       = self.geomScratch
    geom.dur         = dur
    geom.innerLabelW = innerLabelW
    geom.innerPlotW  = innerPlotW
    geom.pad         = pad
    geom.activePlotW = activePlotW
    geom.viewStart   = viewStart
    geom.viewEnd     = viewEnd
    geom.pxPerSec    = pxPerSec

    self:GetActiveView():Render(st.currentData, st, th, geom)
end

--------------------------------------------------------------------------------
-- Window Chrome, View Toggle & Polymorphic Layout Application
--------------------------------------------------------------------------------
function TimelineWindow:UpdateLegendText()
    if not self.ui.legendFS then return end
    local th = ns.GetTheme()
    self.ui.legendFS:SetText(self:GetActiveView():GetLegendText(self.state.currentData, th))
end

function TimelineWindow:UpdateViewToggleVisuals()
    local ui = self.ui
    if not ui.win then return end
    local th = ns.GetTheme()

    if ui.viewDropdown then
        ui.viewDropdown:SetValue(self.state.viewMode)
    end
    self.themeGroup:ApplyAll(th)

    if ui.zoomFitBtn then
        local fitSkinned = ns.PaintBlizzButtonSkin(ui.zoomFitBtn, "normal", false)
        if fitSkinned then
            ui.zoomFitBtn.bg:SetAlpha(0)
            UI.SetEdgesColor(ui.zoomFitBtn.edges, th.line, 0)
        else
            ui.zoomFitBtn.bg:SetAlpha(1)
            ui.zoomFitBtn.bg:SetColorTexture(th.btn[1], th.btn[2], th.btn[3], 1)
            UI.SetEdgesColor(ui.zoomFitBtn.edges, th.line, 1)
        end
        ui.zoomFitLbl:SetTextColor(th.btnText[1], th.btnText[2], th.btnText[3], 1)
    end
end

function TimelineWindow:ApplyViewLayout()
    local ui = self.ui
    if not ui.win then return end
    self:StopPanDrag()

    local activeView = self:GetActiveView()
    self.activeView  = activeView
    for _, v in pairs(self.views) do
        if v ~= activeView then
            v:Hide()
        end
    end

    local spec = activeView:GetLayoutSpec()
    local lw   = spec.labelWidth
    local pw   = spec.plotWidth
    local ph   = spec.plotHeight or PLOT_HEIGHT

    ui.corner:ClearAllPoints()
    ui.rulerClip:ClearAllPoints()
    ui.labelClip:ClearAllPoints()
    ui.plotClip:ClearAllPoints()

    ui.corner:SetSize(lw, RULER_HEIGHT)
    ui.rulerClip:SetSize(pw, RULER_HEIGHT)
    ui.labelClip:SetSize(lw, ph)
    ui.plotClip:SetSize(pw, ph)

    if spec.rulerAtTop then
        ui.corner:SetPoint("TOPLEFT", ui.win, "TOPLEFT", 20, -72)
        ui.rulerClip:SetPoint("LEFT", ui.corner, "RIGHT", 2, 0)
        ui.labelClip:SetPoint("TOPLEFT", ui.corner, "BOTTOMLEFT", 0, -2)
        ui.plotClip:SetPoint("LEFT", ui.labelClip, "RIGHT", 2, 0)
    else
        ui.labelClip:SetPoint("TOPLEFT", ui.win, "TOPLEFT", 20, -72)
        ui.plotClip:SetPoint("LEFT", ui.labelClip, "RIGHT", 2, 0)
        ui.corner:SetPoint("TOPLEFT", ui.labelClip, "BOTTOMLEFT", 0, -2)
        ui.rulerClip:SetPoint("LEFT", ui.corner, "RIGHT", 2, 0)
    end

    ui.cornerLbl:ClearAllPoints()
    if spec.cornerJustify == "RIGHT" then
        ui.cornerLbl:SetJustifyH("RIGHT")
        ui.cornerLbl:SetPoint("RIGHT", -6, 0)
    else
        ui.cornerLbl:SetJustifyH("LEFT")
        ui.cornerLbl:SetPoint("LEFT", 8, 0)
    end
    ui.cornerLbl:SetText(spec.cornerText or "")

    activeView:Show()
    self:SyncVerticalSlider()
    self:UpdateViewToggleVisuals()
    self:UpdateLegendText()
    self:SyncHorizontalSlider()
end

function TimelineWindow:SetViewMode(nextMode)
    local st   = self.state
    local mode = (nextMode == "DPS" or nextMode == "HPS") and nextMode or "TRACKS"
    if mode == st.viewMode then return end

    local oldVis  = self:GetActiveVisibleSeconds()
    local centerT = st.scrollSec + (oldVis * 0.5)
    st.viewMode   = mode
    if ns.db then
        ns.db.timelineViewMode = st.viewMode
    end

    if st.viewMode == "DPS" or st.viewMode == "HPS" then
        self.graphView:SetMetricMode(st.viewMode)
        if st.currentData then
            local dur = math.max(1.0, st.currentData.duration or 1.0)
            st.graphVisibleSec = Clamp(st.graphVisibleSec, math.min(4.0, dur), dur)
        end
    end

    local newVis = self:GetActiveVisibleSeconds()
    local dur    = math.max(1.0, (st.currentData and st.currentData.duration) or 1.0)
    st.scrollSec = Clamp(centerT - (newVis * 0.5), 0, math.max(0, dur - newVis))

    self:ApplyViewLayout()
    if st.currentData and self.ui.win and self.ui.win:IsShown() then
        self:RenderViewport()
    end
end

function TimelineWindow:ApplyWindowChrome()
    local ui = self.ui
    if not ui.win then return end
    local th = ns.GetTheme()
    local st = self.state

    ns.ApplyChrome(ui.win, "window")
    ns.ApplyChrome(ui.corner, "card")
    ns.ApplyChrome(ui.rulerClip, "card")
    ns.ApplyChrome(ui.labelClip, "card")
    ns.ApplyChrome(ui.plotClip, "plot")

    local pad = 1
    if ui.labelInnerClip then
        ui.labelInnerClip:ClearAllPoints()
        ui.labelInnerClip:SetPoint("TOPLEFT", ui.labelClip, "TOPLEFT", pad, -pad)
        ui.labelInnerClip:SetPoint("BOTTOMRIGHT", ui.labelClip, "BOTTOMRIGHT", -pad, pad)
    end
    if ui.plotInnerClip then
        ui.plotInnerClip:ClearAllPoints()
        ui.plotInnerClip:SetPoint("TOPLEFT", ui.plotClip, "TOPLEFT", pad, -pad)
        ui.plotInnerClip:SetPoint("BOTTOMRIGHT", ui.plotClip, "BOTTOMRIGHT", -pad, pad)
    end

    ui.titleFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
    local dimHex = ns.ColorToHex(th.dim)
    local suffix = (st.currentActorLabel and st.currentActorLabel ~= "") and ("  " .. dimHex .. "— " .. st.currentActorLabel .. "|r") or ""
    ui.titleFS:SetText("Combat " .. th.accentHex .. "Timeline|r" .. suffix)
    ui.statsFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    ui.legendFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    self:UpdateLegendText()
    ui.cornerLbl:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    ui.rangeFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)

    local closeSkinned, hasCloseGlyph = ns.PaintBlizzButtonSkin(ui.closeBtn, "normal", false)
    if closeSkinned then
        ui.closeBtn.bg:SetAlpha(0)
        UI.SetEdgesColor(ui.closeBtn.edges, th.line, 0)
        ui.closeLbl:SetShown(not hasCloseGlyph)
    else
        ui.closeBtn.bg:SetAlpha(1)
        ui.closeBtn.bg:SetColorTexture(th.btn[1], th.btn[2], th.btn[3], 1)
        UI.SetEdgesColor(ui.closeBtn.edges, th.line, 1)
        ui.closeLbl:Show()
    end
    ui.closeLbl:SetTextColor(th.btnText[1], th.btnText[2], th.btnText[3], 1)

    self:UpdateViewToggleVisuals()

    ui.vBg:SetColorTexture(th.card[1], th.card[2], th.card[3], th.card[4] or 1)
    ui.vThumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.85)
    ui.hTrack:SetColorTexture(th.track[1], th.track[2], th.track[3], 1)
    ui.hThumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.90)
end

function TimelineWindow:BuildWindow()
    local ui = self.ui
    if ui.win then return ui.win end

    local th      = ns.GetTheme()
    local selfWin = self

    -- Note: "CombeeTimeline" is pre-registered in `UISpecialFrames` safely out of combat in `Core.lua`
    local win = CreateFrame("Frame", "CombeeTimeline", UIParent, "BackdropTemplate")
    ui.win = win
    win:SetSize(756, 476)
    win:SetPoint("CENTER")
    win:SetFrameStrata("DIALOG")
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    win:SetScript("OnDragStop", win.StopMovingOrSizing)
    win:SetScript("OnHide", function(f)
        selfWin:StopPanDrag()
        selfWin.graphView:StopHover()
        if UIControls and UIControls.CloseDropdownMenu then
            UIControls:CloseDropdownMenu()
        end
        UI.HideTooltipIfDescendant(f)
    end)
    win:SetClampedToScreen(true)
    win:Hide()

    ui.titleFS = UI.MakeText(win, 15, th.text, "LEFT", true)
    ui.titleFS:SetPoint("TOPLEFT", 20, -14)

    local closeBtn = CreateFrame("Button", nil, win)
    ui.closeBtn = closeBtn
    closeBtn:SetSize(22, 22)
    closeBtn:SetPoint("TOPRIGHT", -16, -13)
    closeBtn.bg    = UI.Fill(closeBtn, th.btn)
    closeBtn.edges = UI.Border(closeBtn, th.line)
    ui.closeLbl    = UI.MakeText(closeBtn, 11, th.btnText, "CENTER", true)
    ui.closeLbl:SetPoint("CENTER")
    ui.closeLbl:SetText("X")
    ns.EnsureBlizzButtonSkin(closeBtn, "close")
    closeBtn:SetScript("OnEnter", function(btn)
        local cur = ns.GetTheme()
        if not ns.PaintBlizzButtonSkin(btn, "hover", false) then
            btn.bg:SetColorTexture(cur.btnHov[1], cur.btnHov[2], cur.btnHov[3], 1)
        end
    end)
    closeBtn:SetScript("OnLeave", function(btn)
        local cur = ns.GetTheme()
        if not ns.PaintBlizzButtonSkin(btn, "normal", false) then
            btn.bg:SetColorTexture(cur.btn[1], cur.btn[2], cur.btn[3], 1)
            UI.SetEdgesColor(btn.edges, cur.line, 1)
        end
    end)
    closeBtn:SetScript("OnClick", function() win:Hide() end)

    local viewDropdown = UIControls:CreateDropdown(
        win,
        148,
        "View",
        VIEW_MODE_ITEMS,
        function(val)
            selfWin:SetViewMode(val)
        end,
        36,
        self.themeGroup
    )
    ui.viewDropdown = viewDropdown
    viewDropdown:SetPoint("RIGHT", closeBtn, "LEFT", -8, 0)
    viewDropdown:SetValue(self.state.viewMode)

    ui.titleFS:SetPoint("RIGHT", viewDropdown, "LEFT", -10, 0)

    ui.statsFS = UI.MakeText(win, 11, th.dim, "LEFT", true)
    ui.statsFS:SetPoint("TOPLEFT", 20, -35)
    ui.statsFS:SetPoint("RIGHT", win, "RIGHT", -20, 0)

    ui.legendFS = UI.MakeText(win, 10, th.dim, "LEFT", true)
    ui.legendFS:SetPoint("TOPLEFT", 20, -52)

    local defaultSpec = self.tracksView:GetLayoutSpec()

    local corner = CreateFrame("Frame", nil, win, "BackdropTemplate")
    ui.corner = corner
    corner:SetSize(defaultSpec.labelWidth, RULER_HEIGHT)
    corner:SetPoint("TOPLEFT", 20, -72)
    ui.cornerLbl = UI.MakeText(corner, 10, th.dim, "LEFT", true)
    ui.cornerLbl:SetPoint("LEFT", 8, 0)
    ui.cornerLbl:SetText(defaultSpec.cornerText)

    local rulerClip = CreateFrame("Frame", nil, win, "BackdropTemplate")
    ui.rulerClip = rulerClip
    rulerClip:SetSize(defaultSpec.plotWidth, RULER_HEIGHT)
    rulerClip:SetPoint("LEFT", corner, "RIGHT", 2, 0)
    rulerClip:SetClipsChildren(true)
    rulerClip:EnableMouseWheel(true)
    rulerClip:SetScript("OnMouseWheel", function(_, delta)
        selfWin:HandleMouseWheel(delta, true)
    end)

    local labelClip = CreateFrame("Frame", nil, win, "BackdropTemplate")
    ui.labelClip = labelClip
    labelClip:SetSize(defaultSpec.labelWidth, PLOT_HEIGHT)
    labelClip:SetPoint("TOPLEFT", corner, "BOTTOMLEFT", 0, -2)
    labelClip:EnableMouseWheel(true)
    labelClip:SetScript("OnMouseWheel", function(_, delta)
        selfWin:HandleMouseWheel(delta, false)
    end)

    local labelInnerClip = CreateFrame("Frame", nil, labelClip)
    ui.labelInnerClip = labelInnerClip
    labelInnerClip:SetPoint("TOPLEFT", 1, -1)
    labelInnerClip:SetPoint("BOTTOMRIGHT", -1, 1)
    labelInnerClip:SetClipsChildren(true)

    local plotClip = CreateFrame("Frame", nil, win, "BackdropTemplate")
    ui.plotClip = plotClip
    plotClip:SetSize(defaultSpec.plotWidth, PLOT_HEIGHT)
    plotClip:SetPoint("LEFT", labelClip, "RIGHT", 2, 0)
    plotClip:EnableMouse(true)
    plotClip:EnableMouseWheel(true)

    local plotInnerClip = CreateFrame("Frame", nil, plotClip)
    ui.plotInnerClip = plotInnerClip
    plotInnerClip:SetPoint("TOPLEFT", 1, -1)
    plotInnerClip:SetPoint("BOTTOMRIGHT", -1, 1)
    plotInnerClip:SetClipsChildren(true)

    self.tracksView:Attach(self)
    self.graphView:Attach(self)

    plotClip:SetScript("OnEnter", function()
        selfWin:GetActiveView():OnPlotEnter()
    end)
    plotClip:SetScript("OnLeave", function()
        selfWin:GetActiveView():OnPlotLeave()
    end)
    plotClip:SetScript("OnMouseWheel", function(_, delta)
        selfWin:HandleMouseWheel(delta, false)
    end)
    self:WirePlotMousePan(plotClip)

    local vSlider = CreateFrame("Slider", nil, win)
    ui.vSlider = vSlider
    vSlider:SetOrientation("VERTICAL")
    vSlider:SetSize(12, PLOT_HEIGHT)
    vSlider:SetPoint("LEFT", plotClip, "RIGHT", 6, 0)
    vSlider:SetMinMaxValues(0, 1)
    vSlider:SetValueStep(1)
    ui.vBg    = UI.Fill(vSlider, th.card)
    ui.vThumb = vSlider:CreateTexture(nil, "OVERLAY")
    ui.vThumb:SetSize(10, 36)
    ui.vThumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.85)
    vSlider:SetThumbTexture(ui.vThumb)
    vSlider:SetScript("OnValueChanged", function(s, v)
        if not s.silent then
            selfWin:SetVerticalScroll(v)
        end
    end)
    vSlider:Hide()

    ui.rangeFS = UI.MakeText(win, 11, th.dim, "LEFT", true)
    ui.rangeFS:SetPoint("TOPLEFT", win, "TOPLEFT", 24, -438)

    local zoomFitBtn = CreateFrame("Button", nil, win)
    ui.zoomFitBtn = zoomFitBtn
    zoomFitBtn:SetSize(44, 16)
    zoomFitBtn:SetPoint("TOPLEFT", win, "TOPLEFT", 164, -436)
    zoomFitBtn.bg    = UI.Fill(zoomFitBtn, th.btn)
    zoomFitBtn.edges = UI.Border(zoomFitBtn, th.line)
    ui.zoomFitLbl    = UI.MakeText(zoomFitBtn, 10, th.btnText, "CENTER", true)
    ui.zoomFitLbl:SetPoint("CENTER")
    ui.zoomFitLbl:SetText("Full")
    ns.EnsureBlizzButtonSkin(zoomFitBtn, "red")
    zoomFitBtn:SetScript("OnEnter", function(btn)
        local cur = ns.GetTheme()
        if not ns.PaintBlizzButtonSkin(btn, "hover", false) then
            btn.bg:SetColorTexture(cur.btnHov[1], cur.btnHov[2], cur.btnHov[3], 1)
        end
    end)
    zoomFitBtn:SetScript("OnLeave", function(btn)
        local cur = ns.GetTheme()
        if not ns.PaintBlizzButtonSkin(btn, "normal", false) then
            btn.bg:SetColorTexture(cur.btn[1], cur.btn[2], cur.btn[3], 1)
            UI.SetEdgesColor(btn.edges, cur.line, 1)
        end
    end)
    zoomFitBtn:SetScript("OnClick", function()
        local dur = math.max(1.0, (selfWin.state.currentData and selfWin.state.currentData.duration) or DEFAULT_GRAPH_SECONDS)
        if selfWin:GetActiveVisibleSeconds() >= (dur - 0.1) then
            selfWin:SetGraphVisibleWindow(math.min(dur, dur > 20.5 and DEFAULT_GRAPH_SECONDS or DEFAULT_TRACK_SECONDS))
        else
            selfWin:SetGraphVisibleWindow(dur)
        end
    end)
    zoomFitBtn:Hide()

    local hSlider = CreateFrame("Slider", nil, win)
    ui.hSlider = hSlider
    hSlider:SetOrientation("HORIZONTAL")
    hSlider:SetSize(defaultSpec.plotWidth, 14)
    hSlider:SetPoint("TOPLEFT", win, "TOPLEFT", 218, -436)
    hSlider:SetMinMaxValues(0, 1)
    hSlider:SetValueStep(0.1)
    ui.hTrack = hSlider:CreateTexture(nil, "BACKGROUND")
    ui.hTrack:SetHeight(6)
    ui.hTrack:SetPoint("LEFT", 0, 0)
    ui.hTrack:SetPoint("RIGHT", 0, 0)
    ui.hTrack:SetColorTexture(th.track[1], th.track[2], th.track[3], 1)
    ui.hThumb = hSlider:CreateTexture(nil, "OVERLAY")
    ui.hThumb:SetSize(48, 12)
    ui.hThumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.90)
    hSlider:SetThumbTexture(ui.hThumb)
    hSlider:SetScript("OnValueChanged", function(s, v)
        if not s.silent then
            selfWin:SetHorizontalScroll(v)
        end
    end)

    self:ApplyWindowChrome()
    return win
end

--------------------------------------------------------------------------------
-- Public API (`ApplyTheme`, `RefreshColors`, `Open`, `Toggle`, `Clear`)
--------------------------------------------------------------------------------
function TimelineWindow:ApplyTheme()
    if not self.ui.win then return end
    self.tracksView:InvalidateColors()
    self.graphView:InvalidateColors()
    self:ApplyWindowChrome()
    self:ApplyViewLayout()
    if self.state.currentData and self.ui.win:IsShown() then
        self:RenderViewport()
    end
end

function TimelineWindow:RefreshColors()
    if not self.ui.win then return end
    self.tracksView:InvalidateColors()
    self.graphView:InvalidateColors()
    self:UpdateLegendText()
    self:RefreshStatsBar()
    if self.state.currentData and self.ui.win:IsShown() then
        self:RenderViewport()
    end
end

function TimelineWindow:RefreshStatsBar()
    local data = self.state.currentData
    if not data or not self.ui.statsFS then return end
    local dur     = math.max(1.0, data.duration or 1.0)
    local total   = data.grandTotal or 0
    local dps     = ns.RoundTenth(total / dur)
    local hTotal  = data.healTotal or 0
    local dimHex  = ns.ColorToHex(ns.GetTheme().dim)
    local showEff = not (ns.db and ns.db.showManaEfficiency == false)
    local mStats  = data.manaStats

    local dmgMana = mStats and ns.SafeNumber(mStats.dmgManaTotal) or nil
    if not dmgMana and data.damageTracks then
        dmgMana = 0
        for i = 1, #data.damageTracks do
            dmgMana = dmgMana + (ns.SafeNumber(data.damageTracks[i].manaSpent) or 0)
        end
    end
    local dmgEffPart = ""
    if showEff and dmgMana and dmgMana > 0 and total > 0 then
        local eff = ns.FormatManaEfficiency(total, dmgMana, false, false)
        if eff then
            dmgEffPart = " • |cff7fc8ff" .. eff .. "|r"
        end
    end

    local healPart = ""
    if hTotal > 0 then
        local hps = ns.RoundTenth(hTotal / dur)
        local hExtra = ""
        if showEff then
            local hMana = mStats and ns.SafeNumber(mStats.healManaTotal) or nil
            local ohTot = mStats and ns.SafeNumber(mStats.overhealTotal) or nil
            local wMana = mStats and ns.SafeNumber(mStats.wastedManaTotal) or nil
            if (not hMana or not ohTot or not wMana) and data.healTracks then
                hMana, ohTot, wMana = 0, 0, 0
                for i = 1, #data.healTracks do
                    local ht = data.healTracks[i]
                    hMana = hMana + (ns.SafeNumber(ht.manaSpent) or 0)
                    ohTot = ohTot + (ns.SafeNumber(ht.overheal) or 0)
                    wMana = wMana + (ns.SafeNumber(ht.wastedMana) or 0)
                end
            end
            if (ohTot or 0) > 0 then
                local ohPct = math.floor(((ohTot / (hTotal + ohTot)) * 100) + 0.5)
                local lostTxt = ((wMana or 0) > 0) and (", -" .. (FormatNumber(wMana) or "0") .. " MP") or ""
                hExtra = hExtra .. string.format(" • |cffe6b86a%d%% OH%s|r", ohPct, lostTxt)
            end
            if (hMana or 0) > 0 then
                local hEff = ns.FormatManaEfficiency(hTotal, hMana, true, false)
                if hEff then
                    hExtra = hExtra .. " • |cff7fc8ff" .. hEff .. "|r"
                end
            end
        end
        healPart = string.format("   •   Healing: %s (%.1f HPS%s)", FormatNumber(hTotal) or "0", hps, hExtra)
    end

    local note = ""
    if data.untrackedGroup then
        note = "   •   " .. dimHex .. "(ability totals only — group size above timeline threshold)|r"
    elseif data.limitedHits then
        note = "   •   " .. dimHex .. "(observed casts & ~cadence — per-hit logs restricted for other players)|r"
    end
    self.ui.statsFS:SetText(string.format("Duration: %.1fs   •   Damage: %s (%.1f DPS%s)%s%s",
        dur, FormatNumber(total) or "0", dps, dmgEffPart, healPart, note))
end

function TimelineWindow:Clear()
    self:StopPanDrag()
    self.state.currentData       = nil
    self.state.currentActorLabel = nil
    self.tracksView:Clear()
    self.graphView:Clear()
    if self.ui.win and self.ui.win:IsShown() then
        self.ui.win:Hide()
    end
end

function TimelineWindow:Open(snapshot, actorLabel)
    local data = snapshot or (ns.TimelineBuilder and ns.TimelineBuilder:GetLastSnapshot())
    if not data then
        local hex = ns.GetTheme().accentHex
        ns.Print("No combat timeline recorded yet—finish a fight or run " .. hex .. "/combee test|r first.")
        return
    end

    local st = self.state
    local savedMode = ns.db and ns.db.timelineViewMode
    st.viewMode          = (savedMode == "DPS" or savedMode == "HPS") and savedMode or "TRACKS"
    st.currentActorLabel = ns.SafeString(actorLabel) or ns.SafeString(data.actorName)
    st.currentData       = data

    local dur = math.max(1.0, data.duration or 1.0)
    st.graphVisibleSec = Clamp(dur, math.min(4.0, dur), DEFAULT_GRAPH_SECONDS)
    st.scrollSec       = 0
    st.scrollY         = 0

    self:BuildWindow()
    self.tracksView:SetSnapshot(data, st.currentActorLabel)
    self.graphView:SetSnapshot(data, st.currentActorLabel)
    if st.viewMode == "DPS" or st.viewMode == "HPS" then
        self.graphView:SetMetricMode(st.viewMode)
    end
    self:ApplyWindowChrome()
    self:RefreshStatsBar()

    -- Prebuild rows once when opening on TRACKS so maxScrollY is ready for ApplyViewLayout
    if st.viewMode == "TRACKS" then
        self.tracksView:RebuildRows(data, st, ns.GetTheme())
    end
    self:ApplyViewLayout()
    self.ui.win:Show()
    self:RenderViewport()
end

function TimelineWindow:Toggle()
    if self.ui.win and self.ui.win:IsShown() then
        self.ui.win:Hide()
    else
        self:Open()
    end
end

local Timeline = TimelineWindow:New()
ns.Timeline = Timeline

ns.RegisterService({
    key = "timeline",
    order = 20,
    exports = {
        "TimelineBuilderClass",
        "TimelineBuilder",
        "TimelineTracksView",
        "TimelineGraphView",
        "TimelineWindow",
        "Timeline",
    },
    onSetActive = function(activeFlag)
        if not activeFlag and ns.Timeline then
            ns.Timeline:Clear()
        end
    end,
    onSettingsChanged = function(kind)
        if (kind == nil or kind == "colors" or kind == "buffImpact" or kind == "manaEfficiency") and ns.Timeline then
            ns.Timeline:RefreshColors()
        end
    end,
})
