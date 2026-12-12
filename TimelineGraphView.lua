local ADDON, ns = ...

--------------------------------------------------------------------------------
-- TimelineGraphView — Polymorphic Smoothed DPS Line Graph & Scrubber View
--
-- Implements the `TimelineView` contract for `TimelineWindow`:
--   • Y-axis DPS scale, fight-average reference line, edge-to-edge area fill,
--     CreateLine curve segments, and compacting action badges along `(t, DPS(t))`
--   • Zero-allocation hover scrubber (`OnUpdate` bound once, cursor-delta guard,
--     numeric `(hoverKind, hoverIndex)` comparison, lazy tooltip formatting)
--   • O(N) reverse neighbor-gap pass & pooled `visActionPool` (zero pan/zoom GC)
--------------------------------------------------------------------------------

local UI                 = ns.UI
local Clamp              = ns.Clamp
local FormatNumber       = ns.FormatNumber
local FormatIconTag      = ns.FormatIconTag
local HideTooltipIfOwned = UI.HideTooltipIfOwned

local DEFAULT_GRAPH_SECONDS = 20.0
local GRAPH_AXIS_WIDTH      = 56
local GRAPH_PLOT_WIDTH      = 640
local PLOT_HEIGHT           = 330
local GRAPH_PAD_BOTTOM      = 12
local GRAPH_PAD_TOP         = 14

local BUFF_COLOR = ns.BUFF_COLOR

local HOVER_NONE   = 0
local HOVER_ACTION = 1
local HOVER_TIME   = 2

local LAYOUT_SPEC = {
    mode                   = "DPS",
    labelWidth             = GRAPH_AXIS_WIDTH,
    plotWidth              = GRAPH_PLOT_WIDTH,
    plotHeight             = PLOT_HEIGHT,
    rulerAtTop             = false,
    cornerText             = "Time",
    cornerJustify          = "RIGHT",
    supportsVerticalScroll = false,
    supportsZoomFit        = true,
}

local function GetCritColor()
    return (ns.db and ns.db.colors and ns.db.colors.crit) or ns.DEFAULTS.colors.crit
end

local function GetProcColor()
    return (ns.db and ns.db.colors and ns.db.colors.proc) or ns.DEFAULTS.colors.proc
end

local function GetMissColor()
    return (ns.db and ns.db.colors and ns.db.colors.miss) or ns.DEFAULTS.colors.miss
end

local function GetHealColor()
    return (ns.db and ns.db.colors and ns.db.colors.heal) or ns.DEFAULTS.colors.heal
end

local function FormatAxisDPS(v)
    if v >= 10000 then
        return string.format("%.1fk", v / 1000.0)
    elseif v >= 1000 then
        local k = v / 1000.0
        if math.abs(k - math.floor(k + 0.5)) < 0.05 then
            return string.format("%dk", math.floor(k + 0.5))
        end
        return string.format("%.1fk", k)
    elseif v > 0 and v < 10 and math.abs(v - math.floor(v + 0.5)) > 0.05 then
        return string.format("%.1f", v)
    end
    return tostring(math.floor(v + 0.5))
end

local function FormatExtraActionLine(ex, critHex, missHex, procHex)
    local iconTag = FormatIconTag(ex.icon, 12)
    if ex.kind == "miss" then
        return string.format("Also: %s%s %s(%s)|r", iconTag, ex.name or "Attack", missHex, ex.missType or "Miss")
    elseif ex.kind == "proc" then
        return string.format("Also: %s%s %s(Proc)|r", iconTag, ex.name or "Proc", procHex)
    elseif ex.kind == "buff" then
        return string.format("Also: %s%s |cffffc74d(Buff)|r", iconTag, ex.name or "Buff")
    end
    local critTag = ex.isCrit and (" " .. critHex .. "(Crit)|r") or ""
    local cntTag = (ex.hitCount and ex.hitCount > 1) and string.format(" x%d", ex.hitCount) or ""
    local dmgTag = ((ex.damage or 0) > 0) and (" (~" .. (FormatNumber(ex.damage) or "0") .. ")") or ""
    return string.format("Also: %s%s%s%s%s", iconTag, ex.name or "Attack", cntTag, critTag, dmgTag)
end

local TimelineGraphView = ns.Class("TimelineGraphView")
ns.TimelineGraphView = TimelineGraphView

function TimelineGraphView:Init()
    self.window          = nil
    self.yAxisFrame      = nil
    self.yAxisHeaderFS   = nil
    self.graphCanvas     = nil
    self.hoverDriver     = nil
    self.hoverVLine      = nil
    self.hoverAnchor     = nil
    self.avgDpsLine      = nil
    self.avgDpsLabelFS   = nil

    self.snapshot        = nil
    self.actorLabel      = nil
    self.metricMode      = "DPS"
    self.builtGraph      = nil

    -- Pooled rendering & zero-allocation hover state
    self.yAxisTickLabels  = {}
    self.hGridLines       = {}
    self.graphAreaBars    = {}
    self.graphCurveLines  = {}
    self.graphActionNodes = {}
    self.graphNodeCount   = 0
    self.visActions       = {}
    self.visActionPool    = {}
    self.hasRenderedState = false
    self.renderedState    = {
        viewStart  = 0,
        pxPerSec   = 1,
        innerPlotW = GRAPH_PLOT_WIDTH - 2,
        innerPlotH = PLOT_HEIGHT - 2,
        usableH    = PLOT_HEIGHT - GRAPH_PAD_BOTTOM - GRAPH_PAD_TOP,
        yMax       = 100,
        dur        = 1,
    }

    self.hoverActive    = false
    self.lastCursorRawX = nil
    self.lastCursorRawY = nil
    self.lastHoverKind  = HOVER_NONE
    self.lastHoverIndex = nil

    local selfRef = self
    self._onHoverUpdateFn = function()
        selfRef:UpdateHover(false)
    end
end

function TimelineGraphView:GetLayoutSpec()
    return LAYOUT_SPEC
end

function TimelineGraphView:GetVisibleSeconds(snapshot, viewState)
    local dur = math.max(1.0, (snapshot and snapshot.duration) or DEFAULT_GRAPH_SECONDS)
    return Clamp(viewState.graphVisibleSec or DEFAULT_GRAPH_SECONDS, math.min(4.0, dur), dur)
end

function TimelineGraphView:GetLegendText(snapshot, th)
    if snapshot and snapshot.untrackedGroup then
        return "DPS Graph: fight average DPS line shown (per-hit group events skipped above threshold)"
    end
    local critHex = ns.ColorToHex(GetCritColor())
    local missHex = ns.ColorToHex(GetMissColor())
    local procHex = ns.ColorToHex(GetProcColor())
    return string.format(
        "%s━|r DPS   |cff9aa4b2─|r Avg   |cffffffff■|r Action   %s■|r Crit   %s□|r Miss   %s■|r Proc   •   Scroll: zoom • Drag / Shift+Scroll: pan",
        th.accentHex, critHex, missHex, procHex
    )
end

function TimelineGraphView:Attach(window)
    self.window = window
    if self.graphCanvas then return end

    local th = ns.GetTheme()
    local ui = window.ui

    local yAxisFrame = CreateFrame("Frame", nil, ui.labelInnerClip)
    self.yAxisFrame = yAxisFrame
    yAxisFrame:SetAllPoints()
    yAxisFrame:Hide()

    self.yAxisHeaderFS = UI.MakeText(yAxisFrame, 10, th.accent, "RIGHT", true)
    self.yAxisHeaderFS:SetPoint("TOPRIGHT", -5, -4)
    self.yAxisHeaderFS:SetText("DPS")

    local graphCanvas = CreateFrame("Frame", nil, ui.plotInnerClip)
    self.graphCanvas = graphCanvas
    graphCanvas:SetAllPoints()
    graphCanvas:Hide()

    self.hoverDriver = CreateFrame("Frame", nil, graphCanvas)

    self.hoverVLine = UI.SnapToPixelGrid(graphCanvas:CreateTexture(nil, "OVERLAY", nil, 1))
    self.hoverVLine:SetWidth(1)
    self.hoverVLine:Hide()

    local hoverAnchor = CreateFrame("Frame", nil, graphCanvas)
    self.hoverAnchor = hoverAnchor
    hoverAnchor:SetSize(12, 12)
    hoverAnchor:SetFrameLevel(graphCanvas:GetFrameLevel() + 4)
    hoverAnchor:EnableMouse(false)
    hoverAnchor.outer = UI.SnapToPixelGrid(hoverAnchor:CreateTexture(nil, "OVERLAY", nil, 2))
    hoverAnchor.outer:SetPoint("CENTER")
    hoverAnchor.inner = UI.SnapToPixelGrid(hoverAnchor:CreateTexture(nil, "OVERLAY", nil, 3))
    hoverAnchor.inner:SetPoint("CENTER")
    hoverAnchor:Hide()

    self.avgDpsLine = UI.SnapToPixelGrid(graphCanvas:CreateTexture(nil, "BORDER", nil, 1))
    self.avgDpsLine:SetHeight(1)
    self.avgDpsLine:Hide()

    self.avgDpsLabelFS = UI.MakeText(graphCanvas, 9, th.dim, "RIGHT", true)
    self.avgDpsLabelFS:Hide()
end

function TimelineGraphView:SetMetricMode(mode)
    local nextMode = (mode == "HPS") and "HPS" or "DPS"
    if self.metricMode ~= nextMode then
        self.metricMode = nextMode
        self.builtGraph = nil
        self.hasRenderedState = false
        self:StopHover()
    end
end

function TimelineGraphView:GetMetricAccent(th)
    if self.metricMode == "HPS" then
        return GetHealColor()
    end
    return th.accent
end

function TimelineGraphView:SetSnapshot(snapshot, actorLabel)
    self.snapshot         = snapshot
    self.actorLabel       = actorLabel
    self.builtGraph       = nil
    self.hasRenderedState = false
    self:StopHover()
end

function TimelineGraphView:InvalidateColors()
    -- Never wipe `self.builtGraph` on color/theme updates (avoids 144 Hz KDE recomputation)
    self.lastHoverKind  = HOVER_NONE
    self.lastHoverIndex = nil
end

function TimelineGraphView:Show()
    if self.yAxisFrame then self.yAxisFrame:Show() end
    if self.graphCanvas then self.graphCanvas:Show() end
end

function TimelineGraphView:Hide()
    self:StopHover()
    if self.graphCanvas then
        UI.HideTooltipIfDescendant(self.graphCanvas)
        self.graphCanvas:Hide()
    end
    if self.yAxisFrame then
        self.yAxisFrame:Hide()
    end
end

function TimelineGraphView:Clear()
    self:StopHover()
    self.snapshot         = nil
    self.actorLabel       = nil
    self.builtGraph       = nil
    self.hasRenderedState = false
    wipe(self.visActions)
    for i = 1, #self.graphActionNodes do
        self.graphActionNodes[i]:Hide()
    end
    for i = 1, #self.graphAreaBars do
        self.graphAreaBars[i]:Hide()
    end
    for i = 1, #self.graphCurveLines do
        self.graphCurveLines[i]:Hide()
    end
    self.graphNodeCount = 0
end

function TimelineGraphView:OnPlotEnter()
    self:StartHover(true)
end

function TimelineGraphView:OnPlotLeave()
    self:StopHover()
end

function TimelineGraphView:OnPanStateChanged(isPanning)
    if isPanning then
        self:HideHoverOverlay()
    elseif self.window and self.window.ui and UI.IsMouseOverSafe(self.window.ui.plotClip) then
        self:StartHover(true)
    end
end

function TimelineGraphView:OnMouseWheel(delta, isShift, _, window)
    if isShift then
        local step = math.max(1.0, self:GetVisibleSeconds(self.snapshot, window.state) * 0.12)
        window:SetHorizontalScroll(window.state.scrollSec - delta * step)
    else
        local factor = (delta > 0) and 0.80 or 1.25
        local curVis = self:GetVisibleSeconds(self.snapshot, window.state)
        window:SetGraphVisibleWindow(curVis * factor, window:GetCursorPlotFraction())
    end
end

--------------------------------------------------------------------------------
-- Lazy Action Tooltip & Zero-Allocation Hover Scrubber
--------------------------------------------------------------------------------
function TimelineGraphView:PopulateActionTooltip(act)
    if not GameTooltip or not act then return end
    local critHex = ns.ColorToHex(GetCritColor())
    local missHex = ns.ColorToHex(GetMissColor())
    local procHex = ns.ColorToHex(GetProcColor())
    local isHPS = (self.metricMode == "HPS")
    local rateLbl = isHPS and "HPS" or "DPS"
    local isGroupLimited = (self.snapshot and self.snapshot.limitedHits == true)
    local showBuffEst = (ns.db and ns.db.showBuffImpact == true)
    local cntSuffix = (act.hitCount and act.hitCount > 1) and string.format(" x%d", act.hitCount) or ""

    GameTooltip:ClearLines()

    if act.kind == "miss" then
        local mLabel = act.missType or "Miss"
        GameTooltip:AddLine((act.name or "Attack") .. cntSuffix .. " " .. missHex .. "(" .. mLabel .. ")|r", 1, 1, 1)
        GameTooltip:AddLine(string.format("Time: %.2fs", act.t or 0), 0.85, 0.90, 0.95)
        GameTooltip:AddLine(string.format("%s: %.1f   (Running Avg: %.1f)",
            rateLbl, ns.RoundTenth(act.dps or 0), ns.RoundTenth(act.cumDPS or 0)), 0.55, 0.92, 0.86)
        GameTooltip:AddLine("Outcome: " .. mLabel .. " (0 damage)", 0.85, 0.90, 0.95)
    elseif act.kind == "proc" then
        GameTooltip:AddLine((act.name or "Proc") .. " " .. procHex .. "(Proc)|r", 1, 1, 1)
        GameTooltip:AddLine(string.format("Triggered at %.2fs", act.t or 0), 0.85, 0.90, 0.95)
        GameTooltip:AddLine(string.format("%s: %.1f   (Running Avg: %.1f)",
            rateLbl, ns.RoundTenth(act.dps or 0), ns.RoundTenth(act.cumDPS or 0)), 0.55, 0.92, 0.86)
        GameTooltip:AddLine("Total in fight: x" .. tostring(act.count or 1), 0.85, 0.90, 0.95)
    elseif act.kind == "buff" then
        GameTooltip:AddLine((act.name or "Buff") .. " |cffffc74d(Buff Activated)|r", 1, 1, 1)
        GameTooltip:AddLine(string.format("Activated at %.2fs (%.1fs duration)", act.t or 0, act.buffDur or 0), 0.85, 0.90, 0.95)
        GameTooltip:AddLine(string.format("%s: %.1f   (Running Avg: %.1f)",
            rateLbl, ns.RoundTenth(act.dps or 0), ns.RoundTenth(act.cumDPS or 0)), 0.55, 0.92, 0.86)
        if showBuffEst and act.estTotal and act.estTotal > 0 then
            GameTooltip:AddLine("Est. Fight Contribution: ~" .. (FormatNumber(act.estTotal) or "0"), 0.85, 0.90, 0.95)
        end
    else
        local isHealAct = (act.kind == "heal")
        GameTooltip:AddLine((act.name or (isHealAct and "Heal" or "Attack")) .. cntSuffix .. (act.isCrit and (" " .. critHex .. "(Crit)|r") or ""), 1, 1, 1)
        if act.isEstimated then
            GameTooltip:AddLine(string.format("Time: ~%.1fs (est. cadence)", act.t or 0), 0.85, 0.90, 0.95)
        elseif isGroupLimited then
            GameTooltip:AddLine(string.format("Time: %.2fs (observed cast)", act.t or 0), 0.85, 0.90, 0.95)
        else
            GameTooltip:AddLine(string.format("Time: %.2fs", act.t or 0), 0.85, 0.90, 0.95)
        end
        GameTooltip:AddLine(string.format("%s: %.1f   (Running Avg: %.1f)",
            rateLbl, ns.RoundTenth(act.dps or 0), ns.RoundTenth(act.cumDPS or 0)), 0.55, 0.92, 0.86)

        if act.isEstimated then
            GameTooltip:AddLine((isHealAct and "Avg. Heal / Tick: ~" or "Avg. Hit / Tick: ~") .. (FormatNumber(act.damage or 0) or "0"), 0.85, 0.90, 0.95)
        elseif isGroupLimited then
            GameTooltip:AddLine("Avg. Cast / Tick: ~" .. (FormatNumber(act.damage or 0) or "0"), 0.85, 0.90, 0.95)
        elseif act.hitCount and act.hitCount > 1 then
            GameTooltip:AddLine((isHealAct and "Combined Healing: ~" or "Combined Damage: ~") .. (FormatNumber(act.damage or 0) or "0"), 0.85, 0.90, 0.95)
        else
            local fallback = "~" .. (FormatNumber(act.damage or 0) or "0")
            if isHealAct then
                UI.AddSecretSafeDoubleLine(GameTooltip, "Heal Amount:", act.rawAmount, fallback, 0.85, 0.90, 0.95, 0.45, 0.96, 0.55)
            else
                UI.AddSecretSafeDoubleLine(GameTooltip, "Hit Damage:", act.rawAmount, fallback, 0.85, 0.90, 0.95, 1, 0.96, 0.85)
            end
        end
        if act.targetName then
            GameTooltip:AddLine("Target: " .. act.targetName, 0.68, 0.74, 0.80)
        end
    end

    if act.extras and #act.extras > 0 then
        local cap = math.min(5, #act.extras)
        for k = 1, cap do
            GameTooltip:AddLine(FormatExtraActionLine(act.extras[k], critHex, missHex, procHex), 0.74, 0.80, 0.86)
        end
        if #act.extras > cap then
            GameTooltip:AddLine(string.format("... +%d more at %.2fs", #act.extras - cap, act.t or 0), 0.74, 0.80, 0.86)
        end
    end

    if act.targetType then
        GameTooltip:AddLine("Target Type: " .. act.targetType, 0.68, 0.74, 0.80)
    end
    GameTooltip:Show()
end

function TimelineGraphView:HideHoverOverlay()
    self.lastHoverKind  = HOVER_NONE
    self.lastHoverIndex = nil
    self.lastCursorRawX = nil
    self.lastCursorRawY = nil
    if self.hoverVLine then
        self.hoverVLine:Hide()
    end
    if self.hoverAnchor then
        HideTooltipIfOwned(self.hoverAnchor)
        self.hoverAnchor:Hide()
    end
end

function TimelineGraphView:StopHover()
    self.hoverActive = false
    if self.hoverDriver then
        self.hoverDriver:SetScript("OnUpdate", nil)
    end
    self:HideHoverOverlay()
end

function TimelineGraphView:StartHover(forceRefresh)
    if not self.window or not self.hoverDriver or not self.graphCanvas or not self.graphCanvas:IsShown() then
        return
    end
    if not self.hoverActive then
        self.hoverActive = true
        self.hoverDriver:SetScript("OnUpdate", self._onHoverUpdateFn)
    end
    self:UpdateHover(forceRefresh == true)
end

function TimelineGraphView:UpdateHover(forceRefresh)
    local win = self.window
    if (not win) or (not self.snapshot) or (not self.builtGraph) or (not self.hasRenderedState)
        or (not win.ui.win) or (not win.ui.win:IsShown()) or (not win.ui.plotInnerClip) then
        self:StopHover()
        return
    end

    if win.state.draggingPan then
        self:HideHoverOverlay()
        return
    end

    local rawX, rawY = GetCursorPosition()
    local numX = ns.SafeNumber(rawX)
    local numY = ns.SafeNumber(rawY)
    if not numX or not numY then
        self:StopHover()
        return
    end

    if (not forceRefresh) and numX == self.lastCursorRawX and numY == self.lastCursorRawY then
        return
    end
    self.lastCursorRawX = numX
    self.lastCursorRawY = numY

    local clip = win.ui.plotInnerClip
    local scale  = ns.SafeNumber(clip:GetEffectiveScale()) or 1
    if scale <= 0 then scale = 1 end
    local cx     = numX / scale
    local cy     = numY / scale
    local left   = ns.SafeNumber(clip:GetLeft())
    local bottom = ns.SafeNumber(clip:GetBottom())
    local width  = ns.SafeNumber(clip:GetWidth())
    local height = ns.SafeNumber(clip:GetHeight())

    if not left or not bottom or not width or not height or width <= 0 or height <= 0 then
        self:StopHover()
        return
    end
    if cx < left or cx > (left + width) or cy < bottom or cy > (bottom + height) then
        self:StopHover()
        return
    end

    local localX = Clamp(cx - left, 0, width)
    local st = self.renderedState
    local gd = self.builtGraph
    local th = ns.GetTheme()

    local bestIdx, bestDist = nil, 11.5
    local visActions = self.visActions
    for i = 1, #visActions do
        local d = math.abs(localX - visActions[i].x)
        if d <= bestDist then
            bestDist = d
            bestIdx  = i
        end
    end

    if bestIdx then
        local v = visActions[bestIdx]
        local snappedX = UI.SnapPx(self.graphCanvas, v.x)
        self.hoverVLine:ClearAllPoints()
        self.hoverVLine:SetPoint("TOPLEFT", self.graphCanvas, "TOPLEFT", snappedX, 0)
        self.hoverVLine:SetPoint("BOTTOMLEFT", self.graphCanvas, "BOTTOMLEFT", snappedX, 0)
        self.hoverVLine:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.36)
        self.hoverVLine:Show()

        local ringSz = (v.boxSize or 10) + 6
        self.hoverAnchor:ClearAllPoints()
        self.hoverAnchor:SetPoint("CENTER", self.graphCanvas, "BOTTOMLEFT", v.x, v.y)
        self.hoverAnchor:SetSize(ringSz, ringSz)
        self.hoverAnchor.outer:SetSize(ringSz, ringSz)
        self.hoverAnchor.outer:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.52)
        self.hoverAnchor.inner:Hide()
        self.hoverAnchor:Show()

        if forceRefresh or self.lastHoverKind ~= HOVER_ACTION or self.lastHoverIndex ~= bestIdx then
            self.lastHoverKind  = HOVER_ACTION
            self.lastHoverIndex = bestIdx
            if GameTooltip then
                GameTooltip:SetOwner(self.hoverAnchor, "ANCHOR_TOP", 0, 6)
                self:PopulateActionTooltip(v.act)
            end
        end
        return
    end

    local hoverT = Clamp(st.viewStart + (localX / st.pxPerSec), 0, st.dur)
    local curveX = Clamp((hoverT - st.viewStart) * st.pxPerSec, 0, st.innerPlotW)
    local snappedCurveX = UI.SnapPx(self.graphCanvas, curveX)
    local dps, cumDPS = ns.TimelineBuilder:EvaluateCurveAt(gd, hoverT)
    local curveY = GRAPH_PAD_BOTTOM + Clamp(dps / st.yMax, 0, 1) * st.usableH

    self.hoverVLine:ClearAllPoints()
    self.hoverVLine:SetPoint("TOPLEFT", self.graphCanvas, "TOPLEFT", snappedCurveX, 0)
    self.hoverVLine:SetPoint("BOTTOMLEFT", self.graphCanvas, "BOTTOMLEFT", snappedCurveX, 0)
    self.hoverVLine:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.28)
    self.hoverVLine:Show()

    self.hoverAnchor:ClearAllPoints()
    self.hoverAnchor:SetPoint("CENTER", self.graphCanvas, "BOTTOMLEFT", curveX, curveY)
    self.hoverAnchor:SetSize(12, 12)
    self.hoverAnchor.outer:SetSize(9, 9)
    self.hoverAnchor.outer:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.95)
    self.hoverAnchor.inner:SetSize(3, 3)
    self.hoverAnchor.inner:SetColorTexture(1, 1, 1, 1)
    self.hoverAnchor.inner:Show()
    self.hoverAnchor:Show()

    local bucket = math.floor(hoverT * 20 + 0.5)
    if forceRefresh or self.lastHoverKind ~= HOVER_TIME or self.lastHoverIndex ~= bucket then
        self.lastHoverKind  = HOVER_TIME
        self.lastHoverIndex = bucket
        if GameTooltip then
            GameTooltip:SetOwner(self.hoverAnchor, "ANCHOR_TOP", 0, 6)
            GameTooltip:ClearLines()
            local rateLbl = (self.metricMode == "HPS") and "HPS" or "DPS"
            local title = (self.actorLabel and self.actorLabel ~= "") and (self.actorLabel .. " — " .. rateLbl) or (rateLbl .. " Curve")
            GameTooltip:AddLine(title, 1, 1, 1)
            GameTooltip:AddLine(string.format("Time: %.2fs", hoverT), 0.85, 0.90, 0.95)
            GameTooltip:AddLine(string.format("%s: %.1f   (Running Avg: %.1f)",
                rateLbl, ns.RoundTenth(dps), ns.RoundTenth(cumDPS)), 0.55, 0.92, 0.86)
            if gd.avgDPS and gd.avgDPS > 0 then
                GameTooltip:AddLine(string.format("Fight Average: %.1f %s", ns.RoundTenth(gd.avgDPS), rateLbl), 0.72, 0.78, 0.84)
            end
            GameTooltip:Show()
        end
    end
end

--------------------------------------------------------------------------------
-- Pooled Action Node Acquisition & Graph Viewport Rendering
--------------------------------------------------------------------------------
function TimelineGraphView:AcquireGraphNode()
    self.graphNodeCount = self.graphNodeCount + 1
    local n = self.graphActionNodes[self.graphNodeCount]
    if not n then
        n = CreateFrame("Frame", nil, self.graphCanvas)
        n:EnableMouse(false)

        n.halo = UI.SnapToPixelGrid(n:CreateTexture(nil, "BACKGROUND"))
        n.halo:SetPoint("CENTER")

        n.border = UI.SnapToPixelGrid(n:CreateTexture(nil, "BORDER"))
        n.border:SetPoint("CENTER")

        n.inner = UI.SnapToPixelGrid(n:CreateTexture(nil, "ARTWORK"))
        n.inner:SetPoint("CENTER")

        n.icon = n:CreateTexture(nil, "OVERLAY")
        n.icon:SetPoint("CENTER")
        n.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

        self.graphActionNodes[self.graphNodeCount] = n
    end
    return n
end

function TimelineGraphView:AcquireVisActionSlot(idx, act, x, y)
    local slot = self.visActionPool[idx]
    if not slot then
        slot = {}
        self.visActionPool[idx] = slot
    end
    slot.act     = act
    slot.x       = x
    slot.y       = y
    slot.minGap  = 0
    slot.keyGap  = 0
    slot.boxSize = 10
    slot.node    = nil
    return slot
end

function TimelineGraphView:Render(snapshot, _, th, geom)
    if not snapshot or not self.graphCanvas then return end
    if not self.builtGraph then
        self.builtGraph = ns.TimelineBuilder:BuildGraphModel(snapshot, self.metricMode)
    end
    local gd = self.builtGraph
    if not gd then return end
    local accentCol = self:GetMetricAccent(th)

    local pp         = th.plot
    local dur        = geom.dur
    local innerPlotW = geom.innerPlotW
    local pad        = geom.pad
    local viewStart  = geom.viewStart
    local viewEnd    = geom.viewEnd
    local pxPerSec   = geom.pxPerSec

    local innerPlotH = PLOT_HEIGHT - pad * 2
    local usableH    = math.max(20, innerPlotH - GRAPH_PAD_BOTTOM - GRAPH_PAD_TOP)
    local yMax       = math.max(1, gd.yMax or 100)
    local _, onePx   = UI.SnapPx(self.graphCanvas, 1)
    local function snap(v)
        return math.floor((v / onePx) + 0.5) * onePx
    end
    local function dpsToY(dpsVal)
        return GRAPH_PAD_BOTTOM + Clamp((dpsVal or 0) / yMax, 0, 1) * usableH
    end

    -- 1. Left DPS/HPS Y-Axis labels & pixel-snapped horizontal gridlines
    self.yAxisHeaderFS:SetText(self.metricMode == "HPS" and "HPS" or "DPS")
    self.yAxisHeaderFS:SetTextColor(accentCol[1], accentCol[2], accentCol[3], 0.95)
    local yTicks = gd.yTicks or { 0, yMax }
    local hUsed = 0
    for i = 1, #yTicks do
        local val = yTicks[i]
        local y = snap(dpsToY(val))
        local hideTopLabel = (y > (innerPlotH - 18))
        hUsed = hUsed + 1

        local hg = self.hGridLines[hUsed]
        if not hg then
            hg = UI.SnapToPixelGrid(self.graphCanvas:CreateTexture(nil, "BACKGROUND", nil, 1))
            hg:SetHeight(1)
            self.hGridLines[hUsed] = hg
        end
        hg:ClearAllPoints()
        hg:SetPoint("BOTTOMLEFT", self.graphCanvas, "BOTTOMLEFT", 0, y)
        hg:SetPoint("BOTTOMRIGHT", self.graphCanvas, "BOTTOMRIGHT", 0, y)
        local gc = (val == 0) and pp.grid5 or pp.grid
        hg:SetColorTexture(gc[1], gc[2], gc[3], gc[4])
        hg:Show()

        local yl = self.yAxisTickLabels[hUsed]
        if not yl then
            yl = UI.MakeText(self.yAxisFrame, 10, th.dim, "RIGHT", true)
            self.yAxisTickLabels[hUsed] = yl
        end
        if hideTopLabel then
            yl:Hide()
        else
            yl:ClearAllPoints()
            yl:SetPoint("RIGHT", self.yAxisFrame, "BOTTOMRIGHT", -5, y)
            yl:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.95)
            yl:SetText(FormatAxisDPS(val))
            yl:Show()
        end
    end
    for i = hUsed + 1, #self.hGridLines do
        self.hGridLines[i]:Hide()
    end
    for i = hUsed + 1, #self.yAxisTickLabels do
        self.yAxisTickLabels[i]:Hide()
    end

    -- 2. Fight Average DPS reference line
    if gd.avgDPS and gd.avgDPS > 0 then
        local avgY = snap(dpsToY(gd.avgDPS))
        self.avgDpsLine:ClearAllPoints()
        self.avgDpsLine:SetPoint("BOTTOMLEFT", self.graphCanvas, "BOTTOMLEFT", 0, avgY)
        self.avgDpsLine:SetPoint("BOTTOMRIGHT", self.graphCanvas, "BOTTOMRIGHT", 0, avgY)
        self.avgDpsLine:SetColorTexture(th.dim[1], th.dim[2], th.dim[3], 0.42)
        self.avgDpsLine:Show()

        self.avgDpsLabelFS:ClearAllPoints()
        self.avgDpsLabelFS:SetPoint("BOTTOMRIGHT", self.avgDpsLine, "TOPRIGHT", -4, 2)
        self.avgDpsLabelFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.85)
        self.avgDpsLabelFS:SetText(string.format("Avg %.1f", ns.RoundTenth(gd.avgDPS)))
        self.avgDpsLabelFS:Show()
    else
        self.avgDpsLine:Hide()
        self.avgDpsLabelFS:Hide()
    end

    -- 3. Soft translucent area fill under the visible DPS curve (chained edge-to-edge with zero overlap seams)
    local visSpan  = math.max(0.1, viewEnd - viewStart)
    local maxPlotT = math.min(dur, viewEnd)
    local areaUsed = 0
    if maxPlotT > viewStart then
        local maxPlotX    = Clamp(((maxPlotT - viewStart) / visSpan) * innerPlotW, 0, innerPlotW)
        local totalPhysPx = math.floor((maxPlotX / onePx) + 0.5)
        if totalPhysPx >= 1 then
            local nCols     = Clamp(math.floor(totalPhysPx / 4), 1, 128)
            local prevBar   = nil
            local prevPx    = 0
            local fillAlpha = pp.areaAlpha or 0.10

            for c = 1, nCols do
                local curPx = math.floor(((c * totalPhysPx) / nCols) + 0.5)
                if curPx > prevPx then
                    local xR   = math.min(innerPlotW, curPx * onePx)
                    local xMid = ((prevPx + curPx) * 0.5) * onePx
                    local midT = Clamp(viewStart + (xMid / math.max(1, innerPlotW)) * visSpan, 0, dur)
                    local cDps = ns.TimelineBuilder:EvaluateCurveAt(gd, midT)
                    local topY = math.max(GRAPH_PAD_BOTTOM + onePx, dpsToY(cDps))

                    areaUsed = areaUsed + 1
                    local bar = self.graphAreaBars[areaUsed]
                    if not bar then
                        bar = self.graphCanvas:CreateTexture(nil, "BACKGROUND", nil, 3)
                        if bar.SetTexelSnappingBias then
                            bar:SetTexelSnappingBias(0)
                        end
                        self.graphAreaBars[areaUsed] = bar
                    end
                    bar:ClearAllPoints()
                    if prevBar then
                        bar:SetPoint("BOTTOMLEFT", prevBar, "BOTTOMRIGHT", 0, 0)
                    else
                        bar:SetPoint("BOTTOMLEFT", self.graphCanvas, "BOTTOMLEFT", 0, GRAPH_PAD_BOTTOM)
                    end
                    bar:SetPoint("TOPRIGHT", self.graphCanvas, "BOTTOMLEFT", xR, topY)
                    bar:SetColorTexture(accentCol[1], accentCol[2], accentCol[3], fillAlpha)
                    bar:Show()

                    prevBar = bar
                    prevPx  = curPx
                end
            end
        end
    end
    for i = areaUsed + 1, #self.graphAreaBars do
        self.graphAreaBars[i]:Hide()
    end

    -- 4. Continuous DPS curve line segments
    local lineUsed = 0
    if self.graphCanvas.CreateLine and maxPlotT > viewStart and #gd.samples >= 2 then
        local samples  = gd.samples
        local nS       = #samples
        local sDt      = gd.sampleDt
        local startIdx = (sDt > 0) and Clamp(math.floor(viewStart / sDt) + 1, 1, nS - 1) or 1
        local endIdx   = (sDt > 0) and Clamp(math.ceil(maxPlotT / sDt) + 1, startIdx + 1, nS) or nS

        for idx = startIdx, endIdx - 1 do
            local p1 = samples[idx]
            local p2 = samples[idx + 1]
            if p2.t >= viewStart and p1.t <= viewEnd then
                local tA, dpsA = p1.t, p1.dps
                local tB, dpsB = p2.t, p2.dps
                local span = tB - tA
                if span > 0.0001 then
                    if tA < viewStart then
                        local f = (viewStart - tA) / span
                        dpsA = dpsA + (dpsB - dpsA) * f
                        tA = viewStart
                    end
                    if tB > maxPlotT then
                        local f = (maxPlotT - p1.t) / span
                        dpsB = p1.dps + (p2.dps - p1.dps) * f
                        tB = maxPlotT
                    end
                end
                if tB >= tA then
                    local x1 = Clamp((tA - viewStart) * pxPerSec, 0, innerPlotW)
                    local y1 = dpsToY(dpsA)
                    local x2 = Clamp((tB - viewStart) * pxPerSec, 0, innerPlotW)
                    local y2 = dpsToY(dpsB)

                    lineUsed = lineUsed + 1
                    local ln = self.graphCurveLines[lineUsed]
                    if not ln then
                        ln = self.graphCanvas:CreateLine(nil, "ARTWORK", nil, 2)
                        ln:SetThickness(2.4)
                        self.graphCurveLines[lineUsed] = ln
                    end
                    ln:SetColorTexture(accentCol[1], accentCol[2], accentCol[3], 0.96)
                    ln:SetStartPoint("BOTTOMLEFT", self.graphCanvas, x1, y1)
                    ln:SetEndPoint("BOTTOMLEFT", self.graphCanvas, x2, y2)
                    ln:Show()
                end
            end
        end
    end
    for i = lineUsed + 1, #self.graphCurveLines do
        self.graphCurveLines[i]:Hide()
    end

    -- 5. Pooled visible action markers & O(N) forward/reverse neighbor-gap measurement
    self.graphNodeCount = 0
    local critCol       = GetCritColor()
    local procCol       = GetProcColor()
    local missCol       = GetMissColor()
    local defaultDmgCol = (ns.db and ns.db.colors and ns.db.colors.damage) or ns.DEFAULTS.colors.damage
    local baseLevel     = self.graphCanvas:GetFrameLevel() + 5

    local visActions = self.visActions
    wipe(visActions)
    local visCount = 0
    for _, act in ipairs(gd.actions or {}) do
        if act.t >= (viewStart - 0.15) and act.t <= (viewEnd + 0.15) then
            visCount = visCount + 1
            visActions[visCount] = self:AcquireVisActionSlot(
                visCount,
                act,
                (act.t - viewStart) * pxPerSec,
                dpsToY(act.dps)
            )
        end
    end

    -- Reverse pass computes `nextKeyX` in O(N) instead of O(N^2)
    local nextKeyX = innerPlotW + 999
    for i = visCount, 1, -1 do
        local v = visActions[i]
        v._nextKeyX = nextKeyX
        if not v.act.isRoutine then
            nextKeyX = v.x
        end
    end

    local prevKeyX = -999
    for i = 1, visCount do
        local v     = visActions[i]
        local prevX = (i > 1) and visActions[i - 1].x or -999
        local nextX = (i < visCount) and visActions[i + 1].x or (innerPlotW + 999)
        v.minGap = math.min(v.x - prevX, nextX - v.x)
        if not v.act.isRoutine then
            v.keyGap = math.min(v.x - prevKeyX, v._nextKeyX - v.x)
            prevKeyX = v.x
        else
            v.keyGap = v.minGap
        end
    end

    for i = 1, visCount do
        local v   = visActions[i]
        local act = v.act
        local n   = self:AcquireGraphNode()
        n:ClearAllPoints()
        n:SetPoint("CENTER", self.graphCanvas, "BOTTOMLEFT", v.x, v.y)

        local borderCol  = defaultDmgCol
        local levelBoost = 1
        if act.kind == "miss" then
            borderCol  = missCol
            levelBoost = 4
        elseif act.kind == "proc" then
            borderCol  = procCol
            levelBoost = 4
        elseif act.kind == "buff" then
            borderCol  = BUFF_COLOR
            levelBoost = 3
        else
            borderCol = ns.ResolveSchoolColor(act.school, defaultDmgCol)
            if act.isCrit then
                borderCol  = critCol
                levelBoost = 5
            elseif not act.isRoutine then
                levelBoost = 3
            end
        end
        n:SetFrameLevel(baseLevel + levelBoost)

        local hasIcon = (not ns.IsSecret(act.icon)) and (act.icon ~= nil)
        local showBadge
        if act.isRoutine then
            showBadge = hasIcon and (v.minGap >= 22)
        else
            showBadge = hasIcon and ((v.keyGap or v.minGap) >= 9 or act.isCrit)
        end

        if showBadge then
            local boxSize  = act.isCrit and 18 or (act.isRoutine and 13 or 15)
            local iconSize = boxSize - 4
            v.boxSize = boxSize
            n:SetSize(boxSize + 6, boxSize + 6)

            if act.isCrit then
                n.halo:SetSize(boxSize + 5, boxSize + 5)
                n.halo:SetColorTexture(critCol[1], critCol[2], critCol[3], 0.34)
                n.halo:Show()
            elseif act.kind == "proc" then
                n.halo:SetSize(boxSize + 4, boxSize + 4)
                n.halo:SetColorTexture(procCol[1], procCol[2], procCol[3], 0.26)
                n.halo:Show()
            else
                n.halo:Hide()
            end

            n.border:SetSize(boxSize, boxSize)
            n.border:SetColorTexture(borderCol[1], borderCol[2], borderCol[3], act.isEstimated and 0.75 or 0.98)
            n.border:Show()

            n.inner:SetSize(boxSize - 2, boxSize - 2)
            n.inner:SetColorTexture(th.plotBg[1], th.plotBg[2], th.plotBg[3], 1)
            n.inner:Show()

            n.icon:SetSize(iconSize, iconSize)
            n.icon:SetTexture(act.icon)
            if n.icon.SetDesaturated then
                n.icon:SetDesaturated(act.kind == "miss")
            end
            if act.kind == "miss" then
                n.icon:SetVertexColor(0.76, 0.79, 0.84, 0.85)
            elseif act.isEstimated then
                n.icon:SetVertexColor(1, 1, 1, 0.78)
            else
                n.icon:SetVertexColor(1, 1, 1, 1)
            end
            n.icon:Show()
        else
            n.icon:Hide()
            if act.kind == "miss" then
                local sz = 8
                v.boxSize = sz + 2
                n:SetSize(14, 14)
                n.halo:Hide()
                n.border:SetSize(sz, sz)
                n.border:SetColorTexture(missCol[1], missCol[2], missCol[3], 0.95)
                n.border:Show()
                n.inner:SetSize(sz - 4, sz - 4)
                n.inner:SetColorTexture(th.plotBg[1], th.plotBg[2], th.plotBg[3], 1)
                n.inner:Show()
            else
                local sz = act.isCrit and 9 or (act.isRoutine and 6 or 8)
                v.boxSize = sz + 2
                n:SetSize(sz + 6, sz + 6)
                if act.isCrit or act.kind == "proc" then
                    n.halo:SetSize(sz + 4, sz + 4)
                    n.halo:SetColorTexture(borderCol[1], borderCol[2], borderCol[3], 0.32)
                    n.halo:Show()
                else
                    n.halo:Hide()
                end
                n.border:SetSize(sz, sz)
                n.border:SetColorTexture(borderCol[1], borderCol[2], borderCol[3], act.isEstimated and 0.65 or 0.98)
                n.border:Show()
                n.inner:Hide()
            end
        end

        v.node = n
        n:Show()
    end

    for i = self.graphNodeCount + 1, #self.graphActionNodes do
        self.graphActionNodes[i]:Hide()
    end

    local st = self.renderedState
    st.viewStart  = viewStart
    st.pxPerSec   = pxPerSec
    st.innerPlotW = innerPlotW
    st.innerPlotH = innerPlotH
    st.usableH    = usableH
    st.yMax       = yMax
    st.dur        = dur
    self.hasRenderedState = true

    if self.window and self.window.ui and UI.IsMouseOverSafe(self.window.ui.plotClip) then
        self:StartHover(true)
    end
end
