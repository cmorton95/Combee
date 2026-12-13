local ADDON, ns = ...

--------------------------------------------------------------------------------
-- TimelineTracksView — Polymorphic Ability / Buff / Proc Swimlane View
--
-- Implements the `TimelineView` contract for `TimelineWindow`:
--   • Left ability/buff/proc label rows + horizontal swimlane rows
--   • Pixel-snapped hit/crit/miss/proc markers & non-overlapping buff bars
--   • Lazy tooltip formatting inside `OnEnter` (zero per-pan string allocations)
--------------------------------------------------------------------------------

local UI                 = ns.UI
local Clamp              = ns.Clamp
local FormatNumber       = ns.FormatNumber
local HideTooltipIfOwned = UI.HideTooltipIfOwned

local VISIBLE_SECONDS = 10.0
local LABEL_WIDTH     = 196
local PLOT_WIDTH      = 500
local PLOT_HEIGHT     = 330
local ROW_HEIGHT      = 26
local HEADER_HEIGHT   = 22

local BUFF_COLOR     = ns.BUFF_COLOR
local BUFF_END_COLOR = { 1.00, 0.48, 0.22, 1.00 }

local LAYOUT_SPEC = {
    mode                   = "TRACKS",
    labelWidth             = LABEL_WIDTH,
    plotWidth              = PLOT_WIDTH,
    plotHeight             = PLOT_HEIGHT,
    rulerAtTop             = true,
    cornerText             = "Ability / Buff / Proc",
    cornerJustify          = "LEFT",
    supportsVerticalScroll = true,
    supportsZoomFit        = false,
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

local function SafeFSWidth(fs, fallback)
    if fs and fs.GetStringWidth then
        local ok, w = pcall(fs.GetStringWidth, fs)
        if ok and not ns.IsSecret(w) and type(w) == "number" and w > 0 then
            return w
        end
    end
    return fallback or 0
end

local TimelineTracksView = ns.Class("TimelineTracksView")
ns.TimelineTracksView = TimelineTracksView

function TimelineTracksView:Init()
    self.window         = nil
    self.labelContent   = nil
    self.plotContent    = nil
    self.snapshot       = nil
    self.builtTracks    = {}
    self.rowsDirty      = true
    self.labelRowFrames = {}
    self.plotRowFrames  = {}
    self.dotButtons     = {}
    self.buffBarButtons = {}
    self.dotCount       = 0
    self.barCount       = 0
end

function TimelineTracksView:GetLayoutSpec()
    return LAYOUT_SPEC
end

function TimelineTracksView:GetVisibleSeconds(_, _)
    return VISIBLE_SECONDS
end

function TimelineTracksView:GetLegendText(snapshot, _)
    if snapshot and snapshot.untrackedGroup then
        return "Summary view: ability damage totals recorded by C_DamageMeter (per-hit group events skipped above threshold)"
    end
    local procHex = ns.ColorToHex(GetProcColor())
    if snapshot and snapshot.limitedHits then
        return string.format(
            "|cffffffff■|r Cast / Hit   |cff9aa4b2■|r ~Cadence   |cffffc74d▬|r Buff Duration |cffff7a38▮|r End   %s■|r Proc   •   Scroll: rows • Drag / Shift+Scroll: pan",
            procHex
        )
    end
    local critHex = ns.ColorToHex(GetCritColor())
    local missHex = ns.ColorToHex(GetMissColor())
    return string.format(
        "|cffffffff■|r Hit   %s■|r Crit   %s□|r Miss   |cffffc74d▬|r Buff Duration |cffff7a38▮|r End   %s■|r Proc   •   Scroll: rows • Drag / Shift+Scroll: pan",
        critHex, missHex, procHex
    )
end

function TimelineTracksView:Attach(window)
    self.window = window
    if self.labelContent then return end

    self.labelContent = CreateFrame("Frame", nil, window.ui.labelInnerClip)
    self.labelContent:SetSize(LABEL_WIDTH, PLOT_HEIGHT)
    self.labelContent:SetPoint("TOPLEFT", window.ui.labelInnerClip, "TOPLEFT", 0, 0)

    self.plotContent = CreateFrame("Frame", nil, window.ui.plotInnerClip)
    self.plotContent:SetSize(PLOT_WIDTH, PLOT_HEIGHT)
    self.plotContent:SetPoint("TOPLEFT", window.ui.plotInnerClip, "TOPLEFT", 0, 0)
end

function TimelineTracksView:SetSnapshot(snapshot, _)
    self.snapshot  = snapshot
    self.rowsDirty = true
end

function TimelineTracksView:InvalidateColors()
    self.rowsDirty = true
end

function TimelineTracksView:Show()
    if self.labelContent then self.labelContent:Show() end
    if self.plotContent then self.plotContent:Show() end
end

function TimelineTracksView:Hide()
    if self.plotContent then
        UI.HideTooltipIfDescendant(self.plotContent)
        self.plotContent:Hide()
    end
    if self.labelContent then
        self.labelContent:Hide()
    end
end

function TimelineTracksView:Clear()
    self.snapshot  = nil
    self.rowsDirty = true
    wipe(self.builtTracks)
    for i = 1, #self.dotButtons do
        HideTooltipIfOwned(self.dotButtons[i])
        self.dotButtons[i]:Hide()
    end
    for i = 1, #self.buffBarButtons do
        HideTooltipIfOwned(self.buffBarButtons[i])
        self.buffBarButtons[i]:Hide()
    end
    for i = 1, #self.labelRowFrames do
        self.labelRowFrames[i]:Hide()
        if self.plotRowFrames[i] then self.plotRowFrames[i]:Hide() end
    end
    self.dotCount = 0
    self.barCount = 0
end

function TimelineTracksView:OnPlotEnter()
end

function TimelineTracksView:OnPlotLeave()
end

function TimelineTracksView:OnPanStateChanged(_)
end

function TimelineTracksView:OnMouseWheel(delta, isShift, isRuler, window)
    if isRuler or isShift then
        window:SetHorizontalScroll(window.state.scrollSec - delta * 1.5)
    else
        window:SetVerticalScroll(window.state.scrollY - delta * ROW_HEIGHT * 2)
    end
end

--------------------------------------------------------------------------------
-- Lazy Tooltip Rendering & Pooled Markers
--------------------------------------------------------------------------------
local function OnDotEnter(btn)
    if not GameTooltip or not btn.dotKind then return end
    GameTooltip:SetOwner(btn, "ANCHOR_TOP")
    GameTooltip:ClearLines()

    if btn.dotKind == "proc" then
        local pd = btn.procData
        if not pd then return end
        local procHex = ns.ColorToHex(GetProcColor())
        GameTooltip:AddLine((pd.name or "Proc") .. " " .. procHex .. "(Proc)|r", 1, 1, 1)
        GameTooltip:AddLine(string.format("Triggered at %.2fs", btn.procTime or 0), 0.85, 0.90, 0.95)
        GameTooltip:AddLine("Total in fight: x" .. tostring(pd.count or 1), 0.72, 0.78, 0.84)
        GameTooltip:Show()
        return
    end

    local hit = btn.hitData
    if not hit then return end
    local name = btn.trackName or "Attack"

    if hit.isMiss == true then
        local mLabel = hit.missType or "Miss"
        local missHex = ns.ColorToHex(GetMissColor())
        GameTooltip:AddLine(name .. " " .. missHex .. "(" .. mLabel .. ")|r", 1, 1, 1)
        GameTooltip:AddLine(string.format("Time: %.2fs", hit.t or 0), 0.85, 0.90, 0.95)
        GameTooltip:AddLine("Outcome: " .. mLabel .. " (0 damage)", 0.85, 0.90, 0.95)
        if hit.targetType then
            GameTooltip:AddLine("Target Type: " .. hit.targetType, 0.72, 0.78, 0.84)
        end
    elseif btn.dotKind == "heal" then
        local isCrit = (hit.isCrit == true)
        local critHex = ns.ColorToHex(GetCritColor())
        local healHex = ns.ColorToHex(GetHealColor())
        GameTooltip:AddLine(name .. (isCrit and (" " .. critHex .. "(Crit)|r") or (" " .. healHex .. "(Heal)|r")), 1, 1, 1)
        if hit.isEstimated == true then
            GameTooltip:AddLine(string.format("Time: ~%.1fs (est. cadence)", hit.t or 0), 0.85, 0.90, 0.95)
            GameTooltip:AddLine("Avg. Heal / Tick: ~" .. (FormatNumber(hit.damage or 0) or "0"), 0.85, 0.90, 0.95)
        else
            GameTooltip:AddLine(string.format("Time: %.2fs", hit.t or 0), 0.85, 0.90, 0.95)
            local fallback = "~" .. (FormatNumber(hit.damage or 0) or "0")
            UI.AddSecretSafeDoubleLine(GameTooltip, "Heal Amount:", hit.rawAmount, fallback, 0.85, 0.90, 0.95, 0.45, 0.96, 0.55)
        end
        if hit.targetName then
            GameTooltip:AddLine("Target: " .. hit.targetName, 0.72, 0.78, 0.84)
        end
    elseif hit.isEstimated == true then
        GameTooltip:AddLine(name, 1, 1, 1)
        GameTooltip:AddLine(string.format("Time: ~%.1fs (est. cadence)", hit.t or 0), 0.85, 0.90, 0.95)
        GameTooltip:AddLine("Avg. Hit / Tick: ~" .. (FormatNumber(hit.damage or 0) or "0"), 0.85, 0.90, 0.95)
        GameTooltip:AddLine("Estimated from swing/tick cadence (per-hit logs restricted for other players)", 0.72, 0.78, 0.84)
    else
        local isCrit = (hit.isCrit == true)
        local critHex = ns.ColorToHex(GetCritColor())
        GameTooltip:AddLine(name .. (isCrit and (" " .. critHex .. "(Crit)|r") or ""), 1, 1, 1)
        if btn.isGroupLimited then
            GameTooltip:AddLine(string.format("Time: %.2fs (observed cast)", hit.t or 0), 0.85, 0.90, 0.95)
            GameTooltip:AddLine("Avg. Cast / Tick: ~" .. (FormatNumber(hit.damage or 0) or "0"), 0.85, 0.90, 0.95)
        else
            GameTooltip:AddLine(string.format("Time: %.2fs", hit.t or 0), 0.85, 0.90, 0.95)
            local fallback = "~" .. (FormatNumber(hit.damage or 0) or "0")
            UI.AddSecretSafeDoubleLine(GameTooltip, "Hit Damage:", hit.rawAmount, fallback, 0.85, 0.90, 0.95, 1, 0.96, 0.85)
        end
        if hit.targetType then
            GameTooltip:AddLine("Target Type: " .. hit.targetType, 0.72, 0.78, 0.84)
        end
    end

    local td = btn.trackData
    if td and (ns.db == nil or ns.db.showManaEfficiency ~= false) then
        local isHeal = (btn.dotKind == "heal")
        if td.manaSpent and td.manaSpent > 0 then
            local effStr = ns.FormatManaEfficiency and ns.FormatManaEfficiency(td.total or 0, td.manaSpent, isHeal, false) or nil
            if effStr then
                GameTooltip:AddLine("Fight Mana: " .. (FormatNumber(td.manaSpent) or "0") .. " MP (" .. effStr .. ")", 0.48, 0.78, 1.0)
            else
                GameTooltip:AddLine("Fight Mana: " .. (FormatNumber(td.manaSpent) or "0") .. " MP", 0.48, 0.78, 1.0)
            end
        end
        if isHeal and td.overheal and td.overheal > 0 then
            local prefix = td.overhealEstimated and "~" or ""
            GameTooltip:AddLine(string.format("Overhealing: %s%s (%s%.0f%%)",
                prefix, FormatNumber(td.overheal) or "0", prefix, td.overhealPct or 0), 1.0, 0.72, 0.34)
            if td.wastedMana and td.wastedMana > 0 then
                GameTooltip:AddLine("Overheal Cost: " .. prefix .. (FormatNumber(td.wastedMana) or "0") .. " MP wasted", 1.0, 0.56, 0.36)
            end
        end
    end
    GameTooltip:Show()
end

local function OnLabelRowEnter(lr)
    if not GameTooltip or not lr.trackData then return end
    local td = lr.trackData
    local isHeal = (lr.trackKind == "heal")
    GameTooltip:SetOwner(lr, "ANCHOR_RIGHT")
    GameTooltip:ClearLines()
    GameTooltip:AddLine(td.name or (isHeal and "Heal" or "Attack"), 1, 1, 1)
    if isHeal then
        GameTooltip:AddLine("Effective Healing: " .. (FormatNumber(td.total or 0) or "0"), 0.45, 0.96, 0.55)
    else
        GameTooltip:AddLine("Total Damage: " .. (FormatNumber(td.total or 0) or "0"), 0.90, 0.93, 0.97)
    end
    if td.hits and #td.hits > 0 then
        GameTooltip:AddLine("Events: " .. tostring(#td.hits), 0.75, 0.80, 0.86)
    end
    if ns.db == nil or ns.db.showManaEfficiency ~= false then
        if td.manaSpent and td.manaSpent > 0 then
            local effStr = ns.FormatManaEfficiency and ns.FormatManaEfficiency(td.total or 0, td.manaSpent, isHeal, false) or nil
            if effStr then
                GameTooltip:AddLine("Mana Spent: " .. (FormatNumber(td.manaSpent) or "0") .. " MP (" .. effStr .. ")", 0.48, 0.78, 1.0)
            else
                GameTooltip:AddLine("Mana Spent: " .. (FormatNumber(td.manaSpent) or "0") .. " MP", 0.48, 0.78, 1.0)
            end
        end
        if isHeal and td.overheal and td.overheal > 0 then
            local prefix = td.overhealEstimated and "~" or ""
            GameTooltip:AddLine(string.format("Overhealing: %s%s (%s%.0f%%)",
                prefix, FormatNumber(td.overheal) or "0", prefix, td.overhealPct or 0), 1.0, 0.72, 0.34)
            if td.wastedMana and td.wastedMana > 0 then
                GameTooltip:AddLine("Overheal Cost: " .. prefix .. (FormatNumber(td.wastedMana) or "0") .. " MP wasted", 1.0, 0.56, 0.36)
            end
        end
    end
    GameTooltip:Show()
end

local function OnBuffBarEnter(bar)
    if not GameTooltip or not bar.buffData then return end
    local bd = bar.buffData
    local s = bar.intervalStart or 0
    local e = bar.intervalStop or s
    GameTooltip:SetOwner(bar, "ANCHOR_TOP")
    GameTooltip:ClearLines()
    GameTooltip:AddLine(bd.name or "Buff", 1, 0.85, 0.40)
    GameTooltip:AddLine(string.format("Active: %.2fs -> %.2fs (%.1fs)", s, e, math.max(0, e - s)), 0.88, 0.92, 0.96)
    if ns.db and ns.db.showBuffImpact and bd.estTotal and bd.estTotal > 0 then
        GameTooltip:AddLine("Est. Contribution: ~" .. (FormatNumber(bd.estTotal) or "0"), 0.75, 0.80, 0.86)
    end
    GameTooltip:Show()
end

local function OnPooledItemLeave(self)
    HideTooltipIfOwned(self)
end

function TimelineTracksView:AcquireDot()
    self.dotCount = self.dotCount + 1
    local b = self.dotButtons[self.dotCount]
    if not b then
        b = CreateFrame("Frame", nil, self.plotContent)
        b:SetFrameLevel(self.plotContent:GetFrameLevel() + 5)
        self.window:WirePlotMousePan(b)

        b.halo = UI.SnapToPixelGrid(b:CreateTexture(nil, "BACKGROUND"))
        b.halo:SetPoint("CENTER")

        b.dot = UI.SnapToPixelGrid(b:CreateTexture(nil, "ARTWORK"))
        b.dot:SetPoint("CENTER")

        b:SetScript("OnEnter", OnDotEnter)
        b:SetScript("OnLeave", OnPooledItemLeave)

        self.dotButtons[self.dotCount] = b
    end
    return b
end

function TimelineTracksView:AcquireBuffBar()
    self.barCount = self.barCount + 1
    local b = self.buffBarButtons[self.barCount]
    if not b then
        b = CreateFrame("Frame", nil, self.plotContent)
        b:SetFrameLevel(self.plotContent:GetFrameLevel() + 3)
        self.window:WirePlotMousePan(b)

        b.fill = UI.SnapToPixelGrid(b:CreateTexture(nil, "BACKGROUND"))
        b.fill:SetAllPoints()

        b.midLine = UI.SnapToPixelGrid(b:CreateTexture(nil, "ARTWORK"))
        b.midLine:SetHeight(2)
        b.midLine:SetPoint("LEFT", b, "LEFT", 0, 0)
        b.midLine:SetPoint("RIGHT", b, "RIGHT", 0, 0)

        b.startCap = UI.SnapToPixelGrid(b:CreateTexture(nil, "OVERLAY"))
        b.startCap:SetSize(2, 12)
        b.startCap:SetPoint("LEFT", b, "LEFT", 0, 0)

        -- Flush end-cap inside right edge (no overlapping translucent `endNode` protrusion)
        b.endTick = UI.SnapToPixelGrid(b:CreateTexture(nil, "OVERLAY"))
        b.endTick:SetSize(3, 12)
        b.endTick:SetPoint("RIGHT", b, "RIGHT", 0, 0)

        b:SetScript("OnEnter", OnBuffBarEnter)
        b:SetScript("OnLeave", OnPooledItemLeave)

        self.buffBarButtons[self.barCount] = b
    end
    return b
end

--------------------------------------------------------------------------------
-- Row Rebuild & Viewport Rendering
--------------------------------------------------------------------------------
function TimelineTracksView:RebuildRows(snapshot, viewState, th)
    wipe(self.builtTracks)
    self.rowsDirty = false
    if not snapshot or not self.labelContent then return end

    local pp = th.plot
    local procCol = GetProcColor()
    local y = 0

    local function pushSection(title, accentCol)
        self.builtTracks[#self.builtTracks + 1] = {
            kind  = "header",
            y     = y,
            title = title,
            color = accentCol,
        }
        y = y - HEADER_HEIGHT
    end

    if #(snapshot.damageTracks or {}) > 0 then
        pushSection("Damage", th.accent)
        for _, dt in ipairs(snapshot.damageTracks) do
            self.builtTracks[#self.builtTracks + 1] = { kind = "damage", y = y, data = dt }
            y = y - ROW_HEIGHT
        end
    end

    if #(snapshot.healTracks or {}) > 0 then
        pushSection("Healing", GetHealColor())
        for _, ht in ipairs(snapshot.healTracks) do
            self.builtTracks[#self.builtTracks + 1] = { kind = "heal", y = y, data = ht }
            y = y - ROW_HEIGHT
        end
    end

    if #(snapshot.buffTracks or {}) > 0 then
        pushSection("Buffs", BUFF_COLOR)
        for _, bt in ipairs(snapshot.buffTracks) do
            self.builtTracks[#self.builtTracks + 1] = { kind = "buff", y = y, data = bt }
            y = y - ROW_HEIGHT
        end
    end

    if #(snapshot.procTracks or {}) > 0 then
        pushSection("Procs", procCol)
        for _, pt in ipairs(snapshot.procTracks) do
            self.builtTracks[#self.builtTracks + 1] = { kind = "proc", y = y, data = pt }
            y = y - ROW_HEIGHT
        end
    end

    local pad = 1
    local innerLabelW = LABEL_WIDTH - pad * 2
    local innerPlotW  = PLOT_WIDTH - pad * 2
    local innerPlotH  = PLOT_HEIGHT - pad * 2
    local totalH = math.max(innerPlotH, -y + 8)
    self.labelContent:SetSize(innerLabelW, totalH)
    self.plotContent:SetSize(innerPlotW, totalH)

    viewState.maxScrollY = math.max(0, totalH - innerPlotH)
    viewState.scrollY = Clamp(viewState.scrollY, 0, viewState.maxScrollY)
    self.window:SyncVerticalSlider()

    local sectionRowIdx = 0
    local showEff = (ns.db == nil or ns.db.showManaEfficiency ~= false)
    for i, tr in ipairs(self.builtTracks) do
        local lr = self.labelRowFrames[i]
        if not lr then
            lr = CreateFrame("Frame", nil, self.labelContent)
            lr.bg = UI.Fill(lr, th.card, 0)
            lr.icon = lr:CreateTexture(nil, "ARTWORK")
            lr.icon:SetSize(16, 16)
            lr.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            lr.icon:SetPoint("LEFT", 6, 0)
            lr.nameFS = UI.MakeText(lr, 11, th.text, "LEFT", true)
            lr.valFS  = UI.MakeText(lr, 11, th.dim, "RIGHT", true)
            lr.valFS:SetPoint("RIGHT", -6, 0)
            lr.metaFS = UI.MakeText(lr, 9, th.dim, "RIGHT", true)
            lr.metaFS:Hide()
            lr:SetScript("OnEnter", OnLabelRowEnter)
            lr:SetScript("OnLeave", OnPooledItemLeave)
            self.labelRowFrames[i] = lr
        end

        local pr = self.plotRowFrames[i]
        if not pr then
            pr = CreateFrame("Frame", nil, self.plotContent)
            pr.bg = UI.Fill(pr, th.plotBg, 0)
            pr.baseLine = UI.SnapToPixelGrid(pr:CreateTexture(nil, "BORDER"))
            pr.baseLine:SetHeight(1)
            pr.baseLine:SetPoint("LEFT", 0, 0)
            pr.baseLine:SetPoint("RIGHT", 0, 0)
            self.plotRowFrames[i] = pr
        end

        lr:ClearAllPoints()
        pr:ClearAllPoints()

        if tr.kind == "header" then
            sectionRowIdx = 0
            lr.trackData = nil
            lr.trackKind = nil
            lr:EnableMouse(false)
            lr:SetSize(innerLabelW, HEADER_HEIGHT)
            lr:SetPoint("TOPLEFT", self.labelContent, "TOPLEFT", 0, tr.y)
            lr.bg:SetColorTexture(pp.hdrLblBg[1], pp.hdrLblBg[2], pp.hdrLblBg[3], pp.hdrLblBg[4])
            lr.icon:Hide()
            lr.valFS:SetText("")
            lr.metaFS:SetText("")
            lr.metaFS:Hide()
            lr.nameFS:ClearAllPoints()
            lr.nameFS:SetWidth(innerLabelW - 14)
            lr.nameFS:SetPoint("LEFT", 8, 0)
            lr.nameFS:SetTextColor(tr.color[1], tr.color[2], tr.color[3], 1)
            lr.nameFS:SetText(tr.title)

            pr:SetSize(innerPlotW, HEADER_HEIGHT)
            pr:SetPoint("TOPLEFT", self.plotContent, "TOPLEFT", 0, tr.y)
            pr.bg:SetColorTexture(pp.hdrPlotBg[1], pp.hdrPlotBg[2], pp.hdrPlotBg[3], pp.hdrPlotBg[4])
            pr.baseLine:Hide()
        else
            sectionRowIdx = sectionRowIdx + 1
            local isEvenRow = (sectionRowIdx % 2 == 0)
            local rowCol  = isEvenRow and pp.rowEven or pp.rowOdd
            local lineCol = isEvenRow and pp.trackEven or pp.trackOdd

            lr:SetSize(innerLabelW, ROW_HEIGHT)
            lr:SetPoint("TOPLEFT", self.labelContent, "TOPLEFT", 0, tr.y)
            lr.bg:SetColorTexture(rowCol[1], rowCol[2], rowCol[3], rowCol[4])

            local d = tr.data
            if tr.kind == "damage" or tr.kind == "heal" then
                lr.trackData = d
                lr.trackKind = tr.kind
                lr:EnableMouse(true)
            else
                lr.trackData = nil
                lr.trackKind = nil
                lr:EnableMouse(false)
            end

            local metaTxt = nil
            if tr.kind == "damage" then
                if (d.total or 0) <= 0 and d.hits and #d.hits > 0 then
                    local missCol = GetMissColor()
                    lr.valFS:SetTextColor(missCol[1], missCol[2], missCol[3], 0.95)
                    lr.valFS:SetText(string.format("0 (%d miss)", #d.hits))
                else
                    local col = ns.ResolveSchoolColor(d.school, th.text)
                    lr.valFS:SetTextColor(col[1], col[2], col[3], 1)
                    lr.valFS:SetText(FormatNumber(d.total or 0) or "0")
                    if showEff and (d.total or 0) > 0 and (d.manaSpent or 0) > 0 then
                        local eff = ns.FormatManaEfficiency and ns.FormatManaEfficiency(d.total, d.manaSpent, false, true) or nil
                        if eff then
                            metaTxt = "(" .. eff .. ")"
                        end
                    end
                end
            elseif tr.kind == "heal" then
                local healCol = GetHealColor()
                lr.valFS:SetTextColor(healCol[1], healCol[2], healCol[3], 1)
                lr.valFS:SetText(FormatNumber(d.total or 0) or "0")
                if showEff then
                    local parts = {}
                    if (d.total or 0) > 0 and (d.manaSpent or 0) > 0 then
                        local eff = ns.FormatManaEfficiency and ns.FormatManaEfficiency(d.total, d.manaSpent, true, true) or nil
                        if eff then
                            parts[#parts + 1] = eff
                        end
                    end
                    local oh = ns.SafeNumber(d.overheal) or 0
                    local ht = ns.SafeNumber(d.total) or 0
                    local ohP = (ht + oh > 0 and oh > 0) and math.floor((oh / (ht + oh)) * 100 + 0.5) or 0
                    if ohP > 0 then
                        parts[#parts + 1] = string.format("%d%% OH", ohP)
                    end
                    if #parts > 0 then
                        metaTxt = "(" .. table.concat(parts, ", ") .. ")"
                    end
                end
            elseif tr.kind == "buff" then
                lr.valFS:SetTextColor(BUFF_COLOR[1], BUFF_COLOR[2], BUFF_COLOR[3], 1)
                local showEst = ns.db and ns.db.showBuffImpact and d.estTotal and d.estTotal > 0
                lr.valFS:SetText(showEst and ("~" .. (FormatNumber(d.estTotal) or "0")) or "")
            else
                lr.valFS:SetTextColor(procCol[1], procCol[2], procCol[3], 1)
                lr.valFS:SetText("x" .. tostring(d.count or 1))
            end

            local hasMeta = (metaTxt ~= nil and metaTxt ~= "")
            lr.valFS:ClearAllPoints()
            if hasMeta then
                lr.valFS:SetPoint("TOPRIGHT", lr, "TOPRIGHT", -6, -2)
                lr.metaFS:ClearAllPoints()
                lr.metaFS:SetPoint("BOTTOMRIGHT", lr, "BOTTOMRIGHT", -6, 2)
                lr.metaFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.88)
                lr.metaFS:SetText(metaTxt)
                lr.metaFS:Show()
            else
                lr.metaFS:SetText("")
                lr.metaFS:Hide()
                lr.valFS:SetPoint("RIGHT", lr, "RIGHT", -6, 0)
            end

            local hasIcon = (not ns.IsSecret(d.icon)) and (d.icon ~= nil)
            local leftUsed
            lr.nameFS:ClearAllPoints()
            if hasIcon then
                lr.icon:SetTexture(d.icon)
                lr.icon:Show()
                lr.nameFS:SetPoint("LEFT", lr.icon, "RIGHT", 6, 0)
                leftUsed = 6 + 16 + 6
            else
                lr.icon:Hide()
                lr.nameFS:SetPoint("LEFT", 8, 0)
                leftUsed = 8
            end

            local valW = SafeFSWidth(lr.valFS, 28)
            local metaW = hasMeta and SafeFSWidth(lr.metaFS, 48) or 0
            local rightUsed = 6 + math.max(valW, metaW) + 6
            lr.nameFS:SetWidth(math.max(24, innerLabelW - leftUsed - rightUsed))
            lr.nameFS:SetTextColor(th.text[1], th.text[2], th.text[3], 0.95)
            lr.nameFS:SetText(d.name or "")

            pr:SetSize(innerPlotW, ROW_HEIGHT)
            pr:SetPoint("TOPLEFT", self.plotContent, "TOPLEFT", 0, tr.y)
            pr.bg:SetColorTexture(rowCol[1], rowCol[2], rowCol[3], rowCol[4])
            pr.baseLine:SetColorTexture(lineCol[1], lineCol[2], lineCol[3], lineCol[4])
            pr.baseLine:Show()
        end

        lr:Show()
        pr:Show()
    end

    for i = #self.builtTracks + 1, #self.labelRowFrames do
        HideTooltipIfOwned(self.labelRowFrames[i])
        self.labelRowFrames[i]:Hide()
        if self.plotRowFrames[i] then self.plotRowFrames[i]:Hide() end
    end
end

function TimelineTracksView:Render(snapshot, viewState, th, geom)
    if not snapshot or not self.plotContent then return end
    if self.rowsDirty then
        self:RebuildRows(snapshot, viewState, th)
    end

    local ui = self.window.ui
    self.labelContent:ClearAllPoints()
    self.labelContent:SetPoint("TOPLEFT", ui.labelInnerClip, "TOPLEFT", 0, viewState.scrollY)
    self.plotContent:ClearAllPoints()
    self.plotContent:SetPoint("TOPLEFT", ui.plotInnerClip, "TOPLEFT", 0, viewState.scrollY)

    local critCol = GetCritColor()
    local procCol = GetProcColor()
    local missCol = GetMissColor()
    local defaultDmgCol = (ns.db and ns.db.colors and ns.db.colors.damage) or ns.DEFAULTS.colors.damage
    local isGroupLimited = (snapshot.limitedHits == true)

    UI.HideTooltipIfDescendant(self.plotContent)
    self.dotCount = 0
    self.barCount = 0

    local _, px = UI.SnapPx(self.plotContent, 1)
    local function snap(v)
        return math.floor((v / px) + 0.5) * px
    end
    local function layoutSymmetricDot(b, dotSize, haloPad)
        local dSz = math.max(px * 2, snap(dotSize))
        b.dot:ClearAllPoints()
        b.dot:SetPoint("CENTER", b, "CENTER", 0, 0)
        b.dot:SetSize(dSz, dSz)
        if haloPad and haloPad > 0 then
            local padPx = math.max(px, snap(haloPad))
            b.halo:ClearAllPoints()
            b.halo:SetPoint("TOPLEFT", b.dot, "TOPLEFT", -padPx, padPx)
            b.halo:SetPoint("BOTTOMRIGHT", b.dot, "BOTTOMRIGHT", padPx, -padPx)
            b.halo:Show()
        else
            b.halo:Hide()
        end
    end

    local viewStart = geom.viewStart
    local viewEnd   = geom.viewEnd
    local pxPerSec  = geom.pxPerSec
    local barH      = math.max(px * 6, snap(12))

    for _, track in ipairs(self.builtTracks) do
        local centerY = snap(track.y - (ROW_HEIGHT * 0.5))

        if track.kind == "damage" or track.kind == "heal" then
            local td = track.data
            local isHealTrack = (track.kind == "heal")
            local col = isHealTrack and GetHealColor() or ns.ResolveSchoolColor(td.school, defaultDmgCol)

            for _, hit in ipairs(td.hits or {}) do
                if hit.t >= (viewStart - 0.15) and hit.t <= (viewEnd + 0.15) then
                    local x = snap((hit.t - viewStart) * pxPerSec)
                    local b = self:AcquireDot()
                    b:ClearAllPoints()
                    b:SetPoint("CENTER", self.plotContent, "TOPLEFT", x, centerY)

                    b.dotKind        = isHealTrack and "heal" or "damage"
                    b.trackName      = td.name
                    b.trackData      = td
                    b.hitData        = hit
                    b.isGroupLimited = isGroupLimited
                    b.procData       = nil

                    if hit.isMiss == true then
                        local hitSize = 8
                        b:SetSize(hitSize + 6, hitSize + 6)
                        local outerSz = math.max(px * 4, snap(hitSize))
                        local borderPx = math.max(px, snap(2))
                        b.halo:ClearAllPoints()
                        b.halo:SetPoint("CENTER", b, "CENTER", 0, 0)
                        b.halo:SetSize(outerSz, outerSz)
                        b.halo:SetColorTexture(missCol[1], missCol[2], missCol[3], 0.95)
                        b.halo:Show()
                        b.dot:ClearAllPoints()
                        b.dot:SetPoint("TOPLEFT", b.halo, "TOPLEFT", borderPx, -borderPx)
                        b.dot:SetPoint("BOTTOMRIGHT", b.halo, "BOTTOMRIGHT", -borderPx, borderPx)
                        b.dot:SetColorTexture(th.plotBg[1], th.plotBg[2], th.plotBg[3], 1)
                    elseif hit.isEstimated == true then
                        local hitSize = 6
                        b:SetSize(hitSize + 6, hitSize + 6)
                        layoutSymmetricDot(b, hitSize, 0)
                        b.dot:SetColorTexture(col[1], col[2], col[3], 0.62)
                    else
                        local isCrit = (hit.isCrit == true)
                        local hitSize = isCrit and 10 or 7
                        b:SetSize(hitSize + 6, hitSize + 6)
                        if isCrit then
                            layoutSymmetricDot(b, hitSize, 2)
                            b.halo:SetColorTexture(critCol[1], critCol[2], critCol[3], 0.35)
                            b.dot:SetColorTexture(critCol[1], critCol[2], critCol[3], 1)
                        else
                            layoutSymmetricDot(b, hitSize, 0)
                            b.dot:SetColorTexture(col[1], col[2], col[3], 1)
                        end
                    end
                    b:Show()
                end
            end

        elseif track.kind == "buff" then
            local bd = track.data
            for _, iv in ipairs(bd.intervals or {}) do
                local s = iv.start or 0
                local e = iv.stop or s
                if e >= viewStart and s <= viewEnd then
                    local clippedStart = math.max(s, viewStart)
                    local clippedEnd   = math.min(e, viewEnd)
                    local x1   = snap((clippedStart - viewStart) * pxPerSec)
                    local x2   = snap((clippedEnd - viewStart) * pxPerSec)
                    local barW = math.max(snap(4), x2 - x1)

                    local b = self:AcquireBuffBar()
                    b:SetSize(barW, barH)
                    b:ClearAllPoints()
                    b:SetPoint("LEFT", self.plotContent, "TOPLEFT", x1, centerY)

                    b.buffData      = bd
                    b.intervalStart = s
                    b.intervalStop  = e

                    b.fill:SetColorTexture(BUFF_COLOR[1], BUFF_COLOR[2], BUFF_COLOR[3], 0.24)
                    b.midLine:SetColorTexture(BUFF_COLOR[1], BUFF_COLOR[2], BUFF_COLOR[3], 0.85)

                    if s >= viewStart - 0.05 then
                        b.startCap:SetColorTexture(BUFF_COLOR[1], BUFF_COLOR[2], BUFF_COLOR[3], 0.95)
                        b.startCap:Show()
                    else
                        b.startCap:Hide()
                    end

                    if e <= viewEnd + 0.05 then
                        b.endTick:SetColorTexture(BUFF_END_COLOR[1], BUFF_END_COLOR[2], BUFF_END_COLOR[3], 1)
                        b.endTick:Show()
                    else
                        b.endTick:Hide()
                    end
                    b:Show()
                end
            end

        elseif track.kind == "proc" then
            local pd = track.data
            for _, pt in ipairs(pd.points or {}) do
                if pt >= (viewStart - 0.15) and pt <= (viewEnd + 0.15) then
                    local x = snap((pt - viewStart) * pxPerSec)
                    local b = self:AcquireDot()
                    b:SetSize(14, 14)
                    b:ClearAllPoints()
                    b:SetPoint("CENTER", self.plotContent, "TOPLEFT", x, centerY)

                    b.dotKind   = "proc"
                    b.procData  = pd
                    b.procTime  = pt
                    b.hitData   = nil
                    b.trackData = nil

                    layoutSymmetricDot(b, 8, 2)
                    b.halo:SetColorTexture(procCol[1], procCol[2], procCol[3], 0.32)
                    b.dot:SetColorTexture(procCol[1], procCol[2], procCol[3], 1)
                    b:Show()
                end
            end
        end
    end

    for i = self.dotCount + 1, #self.dotButtons do
        HideTooltipIfOwned(self.dotButtons[i])
        self.dotButtons[i]:Hide()
    end
    for i = self.barCount + 1, #self.buffBarButtons do
        HideTooltipIfOwned(self.buffBarButtons[i])
        self.buffBarButtons[i]:Hide()
    end
end
