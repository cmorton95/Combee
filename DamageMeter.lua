local ADDON, ns = ...

--------------------------------------------------------------------------------
-- DamageMeterWindow — True Instance-Method OOP Live Damage Meter UI
--
-- Pure view/controller for the live party/raid damage bar window, actor hover
-- tooltips, and segment selection menu. All segment persistence, continuation
-- merging, timeline stitching, and instance-lockout rules live in `CombatHistory`.
--------------------------------------------------------------------------------

local UI                      = ns.UI
local Clamp                   = ns.Clamp
local RoundTenth              = ns.RoundTenth
local FormatNumber            = ns.FormatNumber
local FormatCompactNumber     = ns.FormatCompactNumber
local FormatIconTag           = ns.FormatIconTag
local FormatDuration          = ns.FormatDuration
local HideTooltipIfOwned      = UI.HideTooltipIfOwned
local HideTooltipIfDescendant = UI.HideTooltipIfDescendant

local HEADER_H_DARK          = 28
local HEADER_H_BLIZZ         = 34
local ROW_H                  = 19
local ROW_STEP               = 21
local MIN_WIDTH              = 210
local MAX_WIDTH              = 440
local MIN_HEIGHT             = 108
local MAX_HEIGHT             = 460
local LIVE_REFRESH_INTERVAL  = 0.25
local BUFF_GOLD              = ns.BUFF_COLOR

--------------------------------------------------------------------------------
-- Pure Stateless Secret-Safe StatusBar & FontString Helpers
--------------------------------------------------------------------------------
local function SetStatusBarSafe(bar, maxVal, curVal, smooth)
    local interp = smooth and Enum and Enum.StatusBarInterpolation and Enum.StatusBarInterpolation.ExponentialEaseOut or nil
    local maxIsSecret = ns.IsSecret(maxVal)
    local curIsSecret = ns.IsSecret(curVal)
    if maxIsSecret or curIsSecret then
        local safeMax = maxIsSecret and maxVal or math.max(1, ns.SafeNumber(maxVal) or 1)
        local okMin = false
        if interp then
            okMin = pcall(bar.SetMinMaxValues, bar, 0, safeMax, interp)
        end
        if not okMin then
            pcall(bar.SetMinMaxValues, bar, 0, safeMax)
        end
        local okVal = false
        if interp then
            okVal = pcall(bar.SetValue, bar, curVal, interp)
        end
        if not okVal then
            pcall(bar.SetValue, bar, curVal)
        end
    else
        local mx = math.max(1, ns.SafeNumber(maxVal) or 1)
        local cv = ns.SafeNumber(curVal) or 0
        bar:SetMinMaxValues(0, mx)
        bar:SetValue(Clamp(cv, 0, mx))
    end
end

local function SetAbbreviatedSecretText(fs, secretOrNum)
    if ns.IsSecret(secretOrNum) then
        if AbbreviateNumbers then
            local ok, abbr = pcall(AbbreviateNumbers, secretOrNum)
            if ok and (ns.IsSecret(abbr) or abbr ~= nil) then
                local okT = pcall(fs.SetText, fs, abbr)
                if okT then return end
            end
        end
        local okRaw = pcall(fs.SetText, fs, secretOrNum)
        if not okRaw then fs:SetText("") end
    else
        local n = ns.SafeNumber(secretOrNum)
        fs:SetText(n and (FormatCompactNumber(n) or "0") or "")
    end
end

local function FormatBarDPS(n)
    return string.format("(%.1f)", RoundTenth(n))
end

local function SetDPSTextSafe(fs, secretOrNum)
    if ns.IsSecret(secretOrNum) then
        if pcall(fs.SetFormattedText, fs, "(%.1f)", secretOrNum) then
            return
        end
        if pcall(fs.SetFormattedText, fs, "%.1f", secretOrNum) then
            return
        end
        SetAbbreviatedSecretText(fs, secretOrNum)
    else
        local n = ns.SafeNumber(secretOrNum)
        fs:SetText(n and FormatBarDPS(n) or "")
    end
end

local function ApplyActorIcon(tex, specIcon, classFile)
    local spec = ns.SafeNumber(specIcon)
    if spec and spec > 0 then
        tex:SetTexture(spec)
        tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        return
    end
    local cf = ns.SafeString(classFile)
    if cf and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[cf] then
        local coords = CLASS_ICON_TCOORDS[cf]
        tex:SetTexture("Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES")
        tex:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
        return
    end
    tex:SetTexture(135274)
    tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
end

local function PositionAndStyleBarRow(contentFrame, row, idx, th, classFile, specIcon, maxVal, curVal, smooth)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", contentFrame, "TOPLEFT", 0, -(idx - 1) * ROW_STEP)
    row:SetPoint("TOPRIGHT", contentFrame, "TOPRIGHT", 0, -(idx - 1) * ROW_STEP)

    row.trackBg:SetColorTexture(th.track[1], th.track[2], th.track[3], 0.45)
    row.bar:SetStatusBarTexture(th.isBlizzard and "Interface\\TargetingFrame\\UI-StatusBar" or "Interface\\Buttons\\WHITE8x8")
    local r, g, b = ns.GetClassColor(classFile)
    row.bar:SetStatusBarColor(r, g, b, 0.84)
    SetStatusBarSafe(row.bar, maxVal, curVal, smooth)
    ApplyActorIcon(row.icon, specIcon, classFile)

    row.rankFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    row.rankFS:SetText(idx .. ".")
    row.nameFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
    row.pctFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    row.dpsFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    row.valFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
end

local function SetUnlockedBarNumbers(row, total, dps, pct)
    row.pctFS:ClearAllPoints()
    row.pctFS:SetPoint("RIGHT", row.bar, "RIGHT", -4, 0)
    row.pctFS:SetText(string.format("%d%%", math.floor((pct or 0) + 0.5)))
    row.pctFS:Show()

    row.dpsFS:ClearAllPoints()
    row.dpsFS:SetPoint("RIGHT", row.pctFS, "LEFT", -4, 0)
    row.dpsFS:SetText(FormatBarDPS(dps))

    row.valFS:ClearAllPoints()
    row.valFS:SetPoint("RIGHT", row.dpsFS, "LEFT", -5, 0)
    row.valFS:SetText(FormatCompactNumber(total or 0) or "0")
end

--------------------------------------------------------------------------------
-- DamageMeterWindow Class Definition (Zero File-Level Singleton Aliases)
--------------------------------------------------------------------------------
local DamageMeterWindow = ns.Class("DamageMeterWindow")
ns.DamageMeterWindow = DamageMeterWindow

function DamageMeterWindow:Init(history)
    self.history = history
    self.ui = {
        win            = nil,
        header         = nil,
        folderBtn      = nil,
        segLabelFS     = nil,
        resetBtn       = nil,
        minBtn         = nil,
        clipFrame      = nil,
        contentFrame   = nil,
        emptyFS        = nil,
        resizeGrip     = nil,
        topResizeBar   = nil,
        segMenu        = nil,
        segMenuClip    = nil,
        segMenuContent = nil,
        segMenuRows    = {},
        barRows        = {},
    }
    self.rt = {
        viewMode                 = "CURRENT", -- "CURRENT" | "OVERALL" | "HISTORY"
        selectedHistoryID        = nil,
        segMenuScrollY           = 0,
        segMenuMaxScroll         = 0,
        lastShownRowCount        = 0,
        scrollY                  = 0,
        maxScrollY               = 0,
        inCombat                 = false,
        idleAutoMinimized        = false,
        combatStartTime          = 0,
        lastActiveTime           = 0,
        liveTicker               = nil,
        idleTicker               = nil,
        refreshThrottleTimer     = nil,
        refreshPending           = false,
        lastRefreshAt            = 0,
        sawDamageInCurrentCombat = false,
        lastSessionUpdateTime    = 0,
    }
end

--------------------------------------------------------------------------------
-- Smart Tooltip & Bar Row Construction
--------------------------------------------------------------------------------
function DamageMeterWindow:AnchorSmartTooltip(owner)
    local win = self.ui.win
    if not GameTooltip or not win then return end
    local cx = ns.SafeNumber(win:GetCenter())
    local uiW = (UIParent and ns.SafeNumber(UIParent:GetWidth())) or 1200
    if cx and cx > (uiW * 0.52) then
        GameTooltip:SetOwner(owner, "ANCHOR_LEFT", -6, 0)
    else
        GameTooltip:SetOwner(owner, "ANCHOR_RIGHT", 6, 0)
    end
end

function DamageMeterWindow:ShowActorSummaryTooltip(owner, actor, segTitle)
    if not GameTooltip then return end
    local th = ns.GetTheme()
    self:AnchorSmartTooltip(owner)
    GameTooltip:ClearLines()

    if self.rt.inCombat or not actor then
        GameTooltip:AddLine("Combat in Progress", th.accent[1], th.accent[2], th.accent[3])
        GameTooltip:AddLine("Detailed breakdown & timeline unlock when combat ends.", 0.80, 0.85, 0.90, true)
        GameTooltip:Show()
        return
    end

    local cr, cg, cb = ns.GetClassColor(actor.classFile)
    GameTooltip:AddDoubleLine(
        actor.name or "Player",
        segTitle or "",
        cr, cg, cb,
        th.dim[1], th.dim[2], th.dim[3]
    )
    GameTooltip:AddLine(string.format(
        "Total: %s   •   %.1f DPS   •   %.1f%%",
        FormatNumber(actor.total or 0) or "0",
        RoundTenth(actor.dps),
        actor.pct or 0
    ), 0.88, 0.91, 0.95)

    local spells = actor.spells or {}
    if #spells > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Abilities / Attacks", th.accent[1], th.accent[2], th.accent[3])
        local maxShow = math.min(12, #spells)
        for i = 1, maxShow do
            local sp = spells[i]
            local col = ns.ResolveSchoolColor(sp.school, th.text)
            local pct = sp.pct or ((actor.total and actor.total > 0) and ((sp.total / actor.total) * 100) or 0)
            GameTooltip:AddDoubleLine(
                FormatIconTag(sp.icon, 13) .. (sp.name or "Attack"),
                string.format("%s  (%.1f%%)", FormatNumber(sp.total or 0) or "0", pct),
                col[1], col[2], col[3],
                0.92, 0.94, 0.96
            )
        end
        if #spells > maxShow then
            GameTooltip:AddLine(string.format("... +%d more abilities", #spells - maxShow), th.dim[1], th.dim[2], th.dim[3])
        end
    end

    local procs = actor.procs or {}
    if #procs > 0 then
        local procCol = (ns.db and ns.db.colors and ns.db.colors.proc) or ns.DEFAULTS.colors.proc
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Procs", procCol[1], procCol[2], procCol[3])
        for i = 1, math.min(8, #procs) do
            local p = procs[i]
            GameTooltip:AddDoubleLine(
                FormatIconTag(p.icon, 13) .. (p.name or "Proc"),
                "x" .. tostring(p.count or 1),
                0.90, 0.94, 0.96,
                procCol[1], procCol[2], procCol[3]
            )
        end
    end

    local buffs = (ns.db and ns.db.showBuffImpact) and (actor.buffs or {}) or nil
    if buffs and #buffs > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Buffs (est.)", BUFF_GOLD[1], BUFF_GOLD[2], BUFF_GOLD[3])
        for i = 1, math.min(8, #buffs) do
            local b = buffs[i]
            local pct = b.pct or ((actor.total and actor.total > 0) and ((b.total / actor.total) * 100) or 0)
            GameTooltip:AddDoubleLine(
                FormatIconTag(b.icon, 13) .. (b.name or "Buff"),
                string.format("~%s  (%d%%)", FormatNumber(b.total or 0) or "0", math.floor(pct + 0.5)),
                0.92, 0.90, 0.84,
                BUFF_GOLD[1], BUFF_GOLD[2], BUFF_GOLD[3]
            )
        end
    end

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Click bar to open Combat Timeline", th.dim[1], th.dim[2], th.dim[3])
    GameTooltip:Show()
end

--------------------------------------------------------------------------------
-- Idle Auto-Minimize & Throttled Combat Refresh Timers (zero idle overhead)
--------------------------------------------------------------------------------
function DamageMeterWindow:StopLiveTicker()
    if self.rt.liveTicker then
        self.rt.liveTicker:Cancel()
        self.rt.liveTicker = nil
    end
end

function DamageMeterWindow:StartLiveTicker()
    if self.rt.liveTicker or not C_Timer or not C_Timer.NewTicker then return end
    local meter = self
    self.rt.liveTicker = C_Timer.NewTicker(LIVE_REFRESH_INTERVAL, function()
        if not meter.rt.inCombat or not meter.ui.win or not meter.ui.win:IsShown() then
            meter:StopLiveTicker()
            return
        end
        meter.rt.lastRefreshAt = GetTime()
        meter:RefreshDisplay()
    end)
end

function DamageMeterWindow:StopRefreshThrottle()
    self.rt.refreshPending = false
    if self.rt.refreshThrottleTimer then
        self.rt.refreshThrottleTimer:Cancel()
        self.rt.refreshThrottleTimer = nil
    end
end

function DamageMeterWindow:RequestRefreshDisplay()
    local win = self.ui.win
    if not win or not win:IsShown() then return end
    if self.rt.liveTicker then return end
    local now = GetTime()
    if (now - self.rt.lastRefreshAt) >= LIVE_REFRESH_INTERVAL then
        self.rt.lastRefreshAt = now
        self:RefreshDisplay()
        return
    end
    if self.rt.refreshPending then return end
    self.rt.refreshPending = true
    if C_Timer and C_Timer.NewTimer then
        local meter = self
        local delay = math.max(0.05, LIVE_REFRESH_INTERVAL - (now - self.rt.lastRefreshAt))
        self.rt.refreshThrottleTimer = C_Timer.NewTimer(delay, function()
            meter.rt.refreshThrottleTimer = nil
            meter.rt.refreshPending = false
            if meter.ui.win and meter.ui.win:IsShown() then
                meter.rt.lastRefreshAt = GetTime()
                meter:RefreshDisplay()
            end
        end)
    end
end

function DamageMeterWindow:StopIdleTicker()
    if self.rt.idleTicker then
        self.rt.idleTicker:Cancel()
        self.rt.idleTicker = nil
    end
end

function DamageMeterWindow:TouchActivity()
    self.rt.lastActiveTime = GetTime()
end

function DamageMeterWindow:IsMinimized()
    return (ns.db ~= nil and ns.db.meterMinimized == true) or self.rt.idleAutoMinimized
end

function DamageMeterWindow:ShouldRunIdleAutoHide()
    local win = self.ui.win
    if not win or not win:IsShown() then return false end
    local inInst = self.history and self.history.inInstance
    if self.rt.inCombat or inInst or self:IsMinimized() then return false end
    local timeout = (ns.db and ns.db.meterAutoHideSeconds) or 60
    return timeout < ns.METER_NO_AUTOHIDE
end

function DamageMeterWindow:UpdateIdleAutoHideTimer()
    if not self:ShouldRunIdleAutoHide() then
        self:StopIdleTicker()
        return
    end
    if self.rt.idleTicker or not C_Timer or not C_Timer.NewTicker then return end
    if self.rt.lastActiveTime <= 0 then
        self.rt.lastActiveTime = GetTime()
    end

    local meter = self
    self.rt.idleTicker = C_Timer.NewTicker(1.0, function()
        if not meter:ShouldRunIdleAutoHide() then
            meter:StopIdleTicker()
            return
        end
        if UI.IsMouseOverSafe(meter.ui.win) or (meter.ui.segMenu and meter.ui.segMenu:IsShown()) then
            meter.rt.lastActiveTime = GetTime()
            return
        end
        local timeout = (ns.db and ns.db.meterAutoHideSeconds) or 60
        if (GetTime() - meter.rt.lastActiveTime) >= timeout then
            meter:StopIdleTicker()
            meter.rt.idleAutoMinimized = true
            meter:CloseSegmentMenu()
            meter:ApplyMinimizedLayout()
            meter:RefreshDisplay()
        end
    end)
end

--------------------------------------------------------------------------------
-- Bar Rows & Viewport Rendering
--------------------------------------------------------------------------------
function DamageMeterWindow:ResolveRowActorSnapshot(row)
    if row.actorData then
        return row.actorData, false
    end
    if row.overallSource and not self.rt.inCombat and self.history then
        local built, blockedBySecrets = self.history:BuildOverallActorSnapshot(row.overallSource, row.sessionDuration)
        if not blockedBySecrets and built then
            row.actorData = built
            return built, false
        end
        return nil, blockedBySecrets
    end
    return nil, self.rt.inCombat
end

function DamageMeterWindow:AcquireBarRow(index)
    local row = self.ui.barRows[index]
    if row then return row end

    local meter = self
    local th = ns.GetTheme()
    row = CreateFrame("Button", nil, self.ui.contentFrame)
    row:SetHeight(ROW_H)
    row:RegisterForClicks("LeftButtonUp")

    row.trackBg = row:CreateTexture(nil, "BACKGROUND")
    row.trackBg:SetAllPoints()

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ROW_H - 2, ROW_H - 2)
    row.icon:SetPoint("LEFT", row, "LEFT", 1, 0)

    local bar = CreateFrame("StatusBar", nil, row)
    bar:SetPoint("TOPLEFT", row, "TOPLEFT", ROW_H, -1)
    bar:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -1, 1)
    bar:SetStatusBarTexture(th.isBlizzard and "Interface\\TargetingFrame\\UI-StatusBar" or "Interface\\Buttons\\WHITE8x8")
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(0)
    row.bar = bar

    local textOverlay = CreateFrame("Frame", nil, bar)
    textOverlay:SetAllPoints(bar)
    textOverlay:SetFrameLevel(bar:GetFrameLevel() + 2)

    row.hl = textOverlay:CreateTexture(nil, "OVERLAY")
    row.hl:SetAllPoints(row)
    row.hl:SetColorTexture(1, 1, 1, 0)

    row.rankFS = UI.MakeText(textOverlay, 10, th.dim, "LEFT", true)
    row.rankFS:SetPoint("LEFT", textOverlay, "LEFT", 4, 0)
    ns.ApplyShadow(row.rankFS, true)

    row.pctFS = UI.MakeText(textOverlay, 10, th.dim, "RIGHT", true)
    row.pctFS:SetPoint("RIGHT", textOverlay, "RIGHT", -4, 0)
    ns.ApplyShadow(row.pctFS, true)

    row.dpsFS = UI.MakeText(textOverlay, 10, th.dim, "RIGHT", true)
    row.dpsFS:SetPoint("RIGHT", row.pctFS, "LEFT", -4, 0)
    ns.ApplyShadow(row.dpsFS, true)

    row.valFS = UI.MakeText(textOverlay, 11, th.text, "RIGHT", true)
    row.valFS:SetPoint("RIGHT", row.dpsFS, "LEFT", -5, 0)
    ns.ApplyShadow(row.valFS, true)

    row.nameFS = UI.MakeText(textOverlay, 11, th.text, "LEFT", true)
    row.nameFS:SetPoint("LEFT", row.rankFS, "RIGHT", 3, 0)
    row.nameFS:SetPoint("RIGHT", row.valFS, "LEFT", -4, 0)
    ns.ApplyShadow(row.nameFS, true)

    row:SetScript("OnEnter", function(r)
        meter:TouchActivity()
        r.hl:SetColorTexture(1, 1, 1, 0.10)
        local actor = meter:ResolveRowActorSnapshot(r)
        meter:ShowActorSummaryTooltip(r, actor, r.segmentTitle)
    end)

    row:SetScript("OnLeave", function(r)
        r.hl:SetColorTexture(1, 1, 1, 0)
        HideTooltipIfOwned(r)
    end)

    row:SetScript("OnClick", function(r)
        meter:TouchActivity()
        if meter.rt.inCombat then
            ns.Print("Combat Timeline unlocks once combat ends.")
            return
        end
        local actor, blocked = meter:ResolveRowActorSnapshot(r)
        if not actor then
            if blocked then
                ns.Print("Combat Timeline unlocks once combat ends.")
            end
            return
        end

        local tl
        if r.isOverallRow or actor._isOverallRow then
            tl = actor.timeline or meter.history:BuildOverallActorTimeline(actor, r.sessionDuration or 1.0)
            actor.timeline = tl
        else
            tl = r.liveTimeline or actor.timeline or meter.history:BuildFallbackTimelineFromActor(actor, r.sessionDuration or 1.0)
        end
        if ns.Timeline and ns.Timeline.Open then
            ns.Timeline:Open(tl, actor.name)
        end
    end)

    self.ui.barRows[index] = row
    return row
end

function DamageMeterWindow:SetScrollOffset(nextY)
    local contentFrame, clipFrame = self.ui.contentFrame, self.ui.clipFrame
    if not contentFrame or not clipFrame then return end
    self.rt.scrollY = Clamp(nextY, 0, self.rt.maxScrollY)
    contentFrame:ClearAllPoints()
    contentFrame:SetPoint("TOPLEFT", clipFrame, "TOPLEFT", 0, self.rt.scrollY)
    contentFrame:SetPoint("TOPRIGHT", clipFrame, "TOPRIGHT", 0, self.rt.scrollY)
end

function DamageMeterWindow:UpdateContentScrollBounds(visibleRows)
    self.rt.lastShownRowCount = visibleRows or self.rt.lastShownRowCount or 0
    local clipFrame, contentFrame = self.ui.clipFrame, self.ui.contentFrame
    if not clipFrame or not contentFrame then return end
    local contentH = math.max(1, self.rt.lastShownRowCount * ROW_STEP)
    local clipH = math.max(1, clipFrame:GetHeight() or 140)
    contentFrame:SetHeight(contentH)
    self.rt.maxScrollY = math.max(0, contentH - clipH)
    self:SetScrollOffset(self.rt.scrollY)
end

function DamageMeterWindow:HideUnusedBarRows(fromIdx)
    for i = fromIdx, #self.ui.barRows do
        local row = self.ui.barRows[i]
        HideTooltipIfOwned(row)
        row:Hide()
    end
end

function DamageMeterWindow:RenderSavedSegmentRows(seg, titleText, isOverallSaved)
    local th = ns.GetTheme()
    local actors = (seg and seg.actors) or {}
    local maxDmg = (seg and seg.maxDamage) or (actors[1] and actors[1].total) or 1
    local segID = seg and seg.id or nil

    for i = 1, #actors do
        local a = actors[i]
        local row = self:AcquireBarRow(i)
        PositionAndStyleBarRow(self.ui.contentFrame, row, i, th, a.classFile, a.specIcon, maxDmg, a.total or 0, false)
        row.nameFS:SetText(a.name or "Player")
        SetUnlockedBarNumbers(row, a.total or 0, a.dps or 0, a.pct or 0)

        row.actorData = a
        row.overallSource = nil
        row.isOverallRow = (isOverallSaved == true)
        row.liveTimeline = self.history and self.history:GetCachedActorTimeline(segID, a.guid or a.name, a.name) or nil
        row.sessionDuration = seg and seg.duration or 1.0
        row.segmentTitle = titleText
        row:Show()

        if UI.IsTooltipOwnedBy(row) then
            self:ShowActorSummaryTooltip(row, a, titleText)
        end
    end

    self:HideUnusedBarRows(#actors + 1)
    self.ui.emptyFS:SetShown(#actors == 0)
    self:UpdateContentScrollBounds(#actors)
end

function DamageMeterWindow:RenderNativeSessionRows(session, sessionType, titleText, buildHoverSnapshots)
    local th = ns.GetTheme()
    local sources = (session and not ns.IsSecret(session.combatSources) and type(session.combatSources) == "table")
        and session.combatSources or {}
    local topVal = 1
    if session then
        local rawMax = session.maxAmount
        if ns.IsSecret(rawMax) then
            topVal = rawMax
        else
            local nMax = ns.SafeNumber(rawMax)
            if nMax and nMax > 0 then
                topVal = nMax
            end
        end
    end
    local dur = ((not self.rt.inCombat) and self.history and self.history:GetNativeDuration(session, sessionType)) or 1.0

    local allUnlocked = (not self.rt.inCombat) and (not ns.IsSecret(topVal))
    if allUnlocked then
        for i = 1, #sources do
            local s = sources[i]
            if ns.IsSecret(s) or type(s) ~= "table"
                or ns.IsSecret(s.totalAmount) or ns.IsSecret(s.amountPerSecond)
                or ns.IsSecret(s.name) or ns.IsSecret(s.sourceGUID) or ns.IsSecret(s.isLocalPlayer) then
                allUnlocked = false
                break
            end
        end
    end

    if allUnlocked then
        local filterPets = ns.db and ns.db.filterPetHits == true
        local unlockedRows = {}
        local sumTotal = 0
        local maxUnlocked = 0

        for i = 1, #sources do
            local s = sources[i]
            local isLocal = ns.SafeBool(s.isLocalPlayer)
            local guid = ns.SafeString(s.sourceGUID)
            local creatureID = ns.SafeNumber(s.sourceCreatureID)
            local amt = math.floor((ns.SafeNumber(s.totalAmount) or 0) + 0.5)
            local dps = ns.SafeNumber(s.amountPerSecond) or (amt / dur)
            local preSpells = nil

            if filterPets then
                local rawSpells, spSecret = ns.NativeMeterBridge:GetSourceSpells(sessionType, nil, guid, creatureID)
                if not spSecret and rawSpells and #rawSpells > 0 then
                    local resolved, filteredAmt, _, resolveSecret = ns.NativeMeterBridge:ResolveNativeCombatSpells(rawSpells, amt, isLocal)
                    if not resolveSecret then
                        preSpells = resolved or {}
                        amt = filteredAmt or 0
                        dps = amt / dur
                    end
                end
            end

            if amt > 0 then
                sumTotal = sumTotal + amt
                if amt > maxUnlocked then maxUnlocked = amt end
                unlockedRows[#unlockedRows + 1] = {
                    guid       = guid,
                    creatureID = creatureID,
                    isLocal    = isLocal,
                    name       = ns.ShortPlayerName(s.name)
                        or (isLocal and ns.ShortPlayerName(ns.SafeUnitName("player")))
                        or "Player",
                    classFile  = ns.SafeString(s.classFilename),
                    specIcon   = ns.SafeNumber(s.specIconID),
                    amt        = amt,
                    dps        = dps,
                    preSpells  = preSpells,
                }
            end
        end

        if filterPets then
            table.sort(unlockedRows, function(a, b)
                if a.amt ~= b.amt then return a.amt > b.amt end
                return (a.name or "") < (b.name or "")
            end)
        end

        local barMax = math.max(1, maxUnlocked)
        local isOverallSession = (sessionType == (Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Overall))
        for idx = 1, #unlockedRows do
            local ur = unlockedRows[idx]
            local row = self:AcquireBarRow(idx)
            local pct = (sumTotal > 0) and ((ur.amt / sumTotal) * 100) or 0
            PositionAndStyleBarRow(self.ui.contentFrame, row, idx, th, ur.classFile, ur.specIcon, barMax, ur.amt, false)
            row.nameFS:SetText(ur.name)
            SetUnlockedBarNumbers(row, ur.amt, ur.dps, pct)

            row.actorData = nil
            row.isOverallRow = isOverallSession
            row.overallSource = buildHoverSnapshots and {
                sessionType       = sessionType,
                sourceGUID        = ur.guid,
                sourceCreatureID  = ur.creatureID,
                name              = ur.name,
                classFilename     = ur.classFile,
                specIconID        = ur.specIcon,
                isLocalPlayer     = ur.isLocal,
                totalAmount       = ur.amt,
                amountPerSecond   = ur.dps,
                computedPct       = pct,
                preResolvedSpells = ur.preSpells,
            } or nil
            row.liveTimeline = nil
            row.sessionDuration = dur
            row.segmentTitle = titleText
            row:Show()

            if UI.IsTooltipOwnedBy(row) and row.overallSource then
                local built = self:ResolveRowActorSnapshot(row)
                self:ShowActorSummaryTooltip(row, built, titleText)
            end
        end

        self:HideUnusedBarRows(#unlockedRows + 1)
        self.ui.emptyFS:SetShown(#unlockedRows == 0)
        self:UpdateContentScrollBounds(#unlockedRows)
        return
    end

    -- Secret-safe live combat rendering: zero table allocations & zero secret string concatenation
    local shown = 0
    for i = 1, #sources do
        local s = sources[i]
        if not ns.IsSecret(s) and type(s) == "table" then
            shown = shown + 1
            local row = self:AcquireBarRow(shown)
            local classFile = ns.SafeString(s.classFilename)
            local specIcon = ns.SafeNumber(s.specIconID)
            local isLocal = (not ns.IsSecret(s.isLocalPlayer)) and ns.SafeBool(s.isLocalPlayer) or false

            PositionAndStyleBarRow(self.ui.contentFrame, row, shown, th, classFile, specIcon, topVal, s.totalAmount, true)
            if isLocal then
                row.nameFS:SetText(ns.ShortPlayerName(ns.SafeUnitName("player")) or "You")
            elseif ns.IsSecret(s.name) then
                pcall(row.nameFS.SetText, row.nameFS, s.name)
            else
                row.nameFS:SetText(ns.ShortPlayerName(s.name) or "Player")
            end

            row.pctFS:SetText("")
            row.pctFS:Hide()

            row.dpsFS:ClearAllPoints()
            row.dpsFS:SetPoint("RIGHT", row.bar, "RIGHT", -4, 0)
            SetDPSTextSafe(row.dpsFS, s.amountPerSecond)

            row.valFS:ClearAllPoints()
            row.valFS:SetPoint("RIGHT", row.dpsFS, "LEFT", -6, 0)
            SetAbbreviatedSecretText(row.valFS, s.totalAmount)

            row.actorData = nil
            row.overallSource = nil
            row.isOverallRow = false
            row.liveTimeline = nil
            row.sessionDuration = dur
            row.segmentTitle = titleText
            row:Show()

            if UI.IsTooltipOwnedBy(row) then
                self:ShowActorSummaryTooltip(row, nil, titleText)
            end
        end
    end

    self:HideUnusedBarRows(shown + 1)
    self.ui.emptyFS:SetShown(shown == 0)
    self:UpdateContentScrollBounds(shown)
end

function DamageMeterWindow:GetHeaderHeight()
    local th = ns.GetTheme()
    return th.isBlizzard and HEADER_H_BLIZZ or HEADER_H_DARK
end

function DamageMeterWindow:GetCollapsedHeight()
    local th = ns.GetTheme()
    local edgePad = th.isBlizzard and 5 or 1
    return self:GetHeaderHeight() + edgePad * 2
end

function DamageMeterWindow:RefreshDisplay()
    local win = self.ui.win
    if not win or not win:IsShown() or not self.history then return end

    local desc = self.history:ResolveView(
        self.rt.viewMode,
        self.rt.selectedHistoryID,
        self.rt.inCombat,
        self.rt.combatStartTime,
        self.rt.sawDamageInCurrentCombat
    )
    if desc.correctedViewMode then
        self.rt.viewMode = desc.correctedViewMode
    end
    if desc.clearHistoryID then
        self.rt.selectedHistoryID = nil
    end

    self.ui.segLabelFS:SetText(desc.title or "Current Combat")
    if self:IsMinimized() then return end

    if desc.kind == "NATIVE" then
        self:RenderNativeSessionRows(desc.session, desc.sessionType, desc.tooltipTitle, desc.buildHoverSnapshots)
    else
        self:RenderSavedSegmentRows(desc.segment, desc.tooltipTitle, desc.isOverall)
    end
end

--------------------------------------------------------------------------------
-- Segment List Popup Menu
--------------------------------------------------------------------------------
function DamageMeterWindow:CloseSegmentMenu()
    if self.ui.segMenu then
        self.ui.segMenu:Hide()
    end
end

function DamageMeterWindow:SetSegMenuScroll(y)
    local content, clip = self.ui.segMenuContent, self.ui.segMenuClip
    if not content or not clip then return end
    self.rt.segMenuScrollY = Clamp(y, 0, self.rt.segMenuMaxScroll)
    content:ClearAllPoints()
    content:SetPoint("TOPLEFT", clip, "TOPLEFT", 0, self.rt.segMenuScrollY)
    content:SetPoint("TOPRIGHT", clip, "TOPRIGHT", 0, self.rt.segMenuScrollY)
end

function DamageMeterWindow:PaintSegMenuRows(th)
    for i = 1, #self.ui.segMenuRows do
        local row = self.ui.segMenuRows[i]
        if row:IsShown() then
            if row.isHeader then
                row.bg:SetColorTexture(th.line[1], th.line[2], th.line[3], 0.22)
                row.leftFS:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
            elseif row.isSelected then
                row.bg:SetColorTexture(th.menuSel[1], th.menuSel[2], th.menuSel[3], th.menuSel[4] or 1)
                row.leftFS:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
            else
                row.bg:SetColorTexture(th.menu[1], th.menu[2], th.menu[3], 0)
                row.leftFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
            end
            row.rightFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
        end
    end
end

function DamageMeterWindow:EnsureSegmentMenu()
    if self.ui.segMenu then return end

    local meter = self
    local menu = CreateFrame("Frame", "CombeeMeterMenu", UIParent, "BackdropTemplate")
    menu:SetFrameStrata("TOOLTIP")
    menu:SetFrameLevel(15)
    menu:SetClampedToScreen(true)
    menu:EnableMouse(true)
    menu:EnableMouseWheel(true)
    menu:SetScript("OnHide", function()
        meter:UpdateIdleAutoHideTimer()
    end)
    menu:SetScript("OnMouseWheel", function(_, delta)
        meter:SetSegMenuScroll(meter.rt.segMenuScrollY - delta * 44)
    end)
    menu:Hide()
    UI.AttachOutsideClickCloser(menu, function() meter:CloseSegmentMenu() end, function()
        return UI.IsMouseOverSafe(meter.ui.folderBtn)
    end)
    UI.RegisterPopupMenu(menu, function() meter:CloseSegmentMenu() end)
    self.ui.segMenu = menu

    local clip = CreateFrame("Frame", nil, menu)
    clip:SetPoint("TOPLEFT", 4, -4)
    clip:SetPoint("BOTTOMRIGHT", -4, 4)
    clip:SetClipsChildren(true)
    self.ui.segMenuClip = clip

    local content = CreateFrame("Frame", nil, clip)
    content:SetPoint("TOPLEFT", clip, "TOPLEFT", 0, 0)
    content:SetPoint("TOPRIGHT", clip, "TOPRIGHT", 0, 0)
    content:SetHeight(40)
    self.ui.segMenuContent = content
end

function DamageMeterWindow:ToggleSegmentMenu()
    self:TouchActivity()
    self:EnsureSegmentMenu()
    UI.CloseAllPopupMenus(self.ui.segMenu)
    if self.ui.segMenu:IsShown() then
        self:CloseSegmentMenu()
        return
    end

    local meter = self
    local hist = self.history
    local th = ns.GetTheme()
    ns.ApplyChrome(self.ui.segMenu, "menu")

    local latestSeg = hist and hist.latestCurrentSegment or nil
    local inInst = hist and hist.inInstance or false
    local instName = hist and hist.currentInstanceName or nil

    local items = {
        {
            label    = "Current Combat",
            right    = self.rt.inCombat and "LIVE" or (latestSeg and FormatDuration(latestSeg.duration) or ""),
            selected = (self.rt.viewMode == "CURRENT"),
            onClick  = function()
                meter.rt.viewMode = "CURRENT"
                meter.rt.selectedHistoryID = nil
                if ns.db then
                    if inInst then
                        ns.db.meterInstanceSegment = "CURRENT"
                    elseif not ns.db.meterResetEachCombat then
                        ns.db.meterWorldSegment = "CURRENT"
                    end
                end
            end,
        },
        {
            label    = "Overall Data",
            right    = inInst and (instName or "Instance") or "Session",
            selected = (self.rt.viewMode == "OVERALL"),
            onClick  = function()
                meter.rt.viewMode = "OVERALL"
                meter.rt.selectedHistoryID = nil
                if ns.db then
                    if inInst then
                        ns.db.meterInstanceSegment = "OVERALL"
                    elseif not ns.db.meterResetEachCombat then
                        ns.db.meterWorldSegment = "OVERALL"
                    end
                end
            end,
        },
    }

    local history = hist and hist:GetSavedSegments() or {}
    if #history > 0 then
        items[#items + 1] = { isHeader = true, label = string.format("Past Combats (%d)", #history) }
        for idx = 1, #history do
            local seg = history[idx]
            local segID = seg.id
            local timeTag = (seg.timeStr and seg.timeStr ~= "") and (seg.timeStr .. "  ") or ""
            items[#items + 1] = {
                label    = string.format("#%d  %s", idx, seg.label or "Combat"),
                right    = string.format("%s%s (%s)", timeTag, FormatCompactNumber(seg.totalDamage or 0) or "0", FormatDuration(seg.duration or 0)),
                selected = (self.rt.viewMode == "HISTORY" and self.rt.selectedHistoryID == segID),
                onClick  = function()
                    meter.rt.viewMode = "HISTORY"
                    meter.rt.selectedHistoryID = segID
                end,
            }
        end
    end

    local rowH = 21
    local y = 0
    for i = 1, math.max(#items, #self.ui.segMenuRows) do
        local row = self.ui.segMenuRows[i]
        if i <= #items then
            local item = items[i]
            if not row then
                row = CreateFrame("Button", nil, self.ui.segMenuContent)
                row:SetHeight(rowH)
                row.bg = UI.Fill(row, th.menu, 0)
                row.leftFS = UI.MakeText(row, 11, th.text, "LEFT", true)
                row.rightFS = UI.MakeText(row, 10, th.dim, "RIGHT", true)
                row.rightFS:SetPoint("RIGHT", -6, 0)
                row.leftFS:SetPoint("LEFT", 7, 0)
                row.leftFS:SetPoint("RIGHT", row.rightFS, "LEFT", -6, 0)
                self.ui.segMenuRows[i] = row
            end

            local h = item.isHeader and 18 or rowH
            row:SetHeight(h)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", self.ui.segMenuContent, "TOPLEFT", 0, -y)
            row:SetPoint("TOPRIGHT", self.ui.segMenuContent, "TOPRIGHT", 0, -y)
            y = y + h

            row.isHeader = (item.isHeader == true)
            row.isSelected = (item.selected == true)
            row.leftFS:SetText(item.label)
            row.rightFS:SetText(item.right or "")

            if row.isHeader then
                row:EnableMouse(false)
                row:SetScript("OnEnter", nil)
                row:SetScript("OnLeave", nil)
                row:SetScript("OnClick", nil)
            else
                row:EnableMouse(true)
                row:SetScript("OnEnter", function(r)
                    local cur = ns.GetTheme()
                    r.bg:SetColorTexture(cur.menuHov[1], cur.menuHov[2], cur.menuHov[3], cur.menuHov[4] or 0.88)
                end)
                row:SetScript("OnLeave", function(r)
                    local cur = ns.GetTheme()
                    if r.isSelected then
                        r.bg:SetColorTexture(cur.menuSel[1], cur.menuSel[2], cur.menuSel[3], cur.menuSel[4] or 1)
                    else
                        r.bg:SetColorTexture(cur.menu[1], cur.menu[2], cur.menu[3], 0)
                    end
                end)
                row:SetScript("OnClick", function()
                    item.onClick()
                    if meter.rt.idleAutoMinimized then
                        meter.rt.idleAutoMinimized = false
                        meter:ApplyMinimizedLayout()
                    end
                    meter:CloseSegmentMenu()
                    meter:SetScrollOffset(0)
                    meter:UpdateIdleAutoHideTimer()
                    meter:RefreshDisplay()
                end)
            end
            row:Show()
        elseif row then
            row:Hide()
        end
    end

    self:PaintSegMenuRows(th)

    local menuW = math.max(256, (self.ui.win and ns.SafeNumber(self.ui.win:GetWidth())) or 256)
    local visibleH = math.min(260, y)
    self.ui.segMenuContent:SetHeight(math.max(1, y))
    self.ui.segMenu:SetSize(menuW, visibleH + 8)
    self.rt.segMenuMaxScroll = math.max(0, y - visibleH)
    self:SetSegMenuScroll(0)

    self.ui.segMenu:ClearAllPoints()
    local wy = (self.ui.win and ns.SafeNumber(select(2, self.ui.win:GetCenter()))) or 100
    local uiH = (UIParent and ns.SafeNumber(UIParent:GetHeight())) or 768
    if wy < (uiH * 0.45) then
        self.ui.segMenu:SetPoint("BOTTOMLEFT", self.ui.win, "TOPLEFT", 0, 3)
    else
        self.ui.segMenu:SetPoint("TOPLEFT", self.ui.header, "BOTTOMLEFT", 0, -2)
    end

    self.ui.segMenu:Show()
end

--------------------------------------------------------------------------------
-- Window Construction, Header Buttons & Theme Application
--------------------------------------------------------------------------------
function DamageMeterWindow:SaveWindowPosition()
    local win = self.ui.win
    if not win or not ns.db then return end
    local left   = ns.SafeNumber(win:GetLeft())
    local bottom = ns.SafeNumber(win:GetBottom())
    local w      = ns.SafeNumber(win:GetWidth())
    local h      = ns.SafeNumber(win:GetHeight())
    local uiW    = (UIParent and ns.SafeNumber(UIParent:GetWidth())) or 1200
    local uiH    = (UIParent and ns.SafeNumber(UIParent:GetHeight())) or 768
    if left and bottom and w and h and uiW > 0 and uiH > 0 then
        local cx, cy = left + w * 0.5, bottom + h * 0.5
        local vHalf = (cy <= uiH * 0.5) and "BOTTOM" or "TOP"
        local hHalf = (cx <= uiW * 0.5) and "LEFT" or "RIGHT"
        local pt = vHalf .. hHalf
        local x = (hHalf == "LEFT") and left or ((left + w) - uiW)
        local y = (vHalf == "BOTTOM") and bottom or ((bottom + h) - uiH)

        ns.db.meterPoint = pt
        ns.db.meterRelPoint = pt
        ns.db.meterX = math.floor(x + 0.5)
        ns.db.meterY = math.floor(y + 0.5)
        ns.db.meterWidth = Clamp(math.floor(w + 0.5), MIN_WIDTH, MAX_WIDTH)
        if not self:IsMinimized() then
            ns.db.meterHeight = Clamp(math.floor(h + 0.5), MIN_HEIGHT, MAX_HEIGHT)
        end

        win:ClearAllPoints()
        win:SetSize(ns.db.meterWidth, self:IsMinimized() and self:GetCollapsedHeight() or (ns.db.meterHeight or 182))
        win:SetPoint(pt, UIParent, pt, ns.db.meterX, ns.db.meterY)
        return
    end

    local rawPt, _, rawRelPt, x, y = win:GetPoint(1)
    local pt = ns.SafeString(rawPt)
    if pt then
        ns.db.meterPoint = pt
        ns.db.meterRelPoint = ns.SafeString(rawRelPt) or ns.db.meterPoint
        ns.db.meterX = math.floor((ns.SafeNumber(x) or 0) + 0.5)
        ns.db.meterY = math.floor((ns.SafeNumber(y) or 0) + 0.5)
    end
end

function DamageMeterWindow:MakeHeaderIconBtn(parent, label, tooltipTitle, tooltipSub, onClick)
    local meter = self
    local th = ns.GetTheme()
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(22, 22)
    b.bg = UI.Fill(b, th.btn)
    b.edges = UI.Border(b, th.line)
    b.lbl = UI.MakeText(b, 11, th.btnText, "CENTER", true)
    b.lbl:SetPoint("CENTER", 0, 0)
    b.lbl:SetText(label)
    ns.EnsureBlizzButtonSkin(b, "redSquare")

    b.isDown = false
    function b:Paint(hovered)
        local cur = ns.GetTheme()
        local isHov = (hovered == true)
        if self.blizzKindFn then
            ns.EnsureBlizzButtonSkin(self, self.blizzKindFn())
        end
        if cur.isBlizzard then
            local btnState = self.isDown and "pressed" or (isHov and "hover" or "normal")
            local _, hasBakedGlyph = ns.PaintBlizzButtonSkin(self, btnState, false)
            self.bg:SetAlpha(0)
            UI.SetEdgesColor(self.edges, cur.line, 0)
            if self.blizzGlyphHidesContent then
                if self.icon then self.icon:SetShown((not hasBakedGlyph) and self.hasDarkIcon == true) end
                if self.lbl then self.lbl:SetShown((not hasBakedGlyph) and not (self.hasDarkIcon == true)) end
            end
            if isHov then
                self.lbl:SetTextColor(1.00, 0.96, 0.80, 1)
            else
                self.lbl:SetTextColor(cur.btnText[1], cur.btnText[2], cur.btnText[3], 1)
            end
            if self.iconTintByTheme and self.icon then
                if isHov then
                    self.icon:SetVertexColor(1.00, 0.95, 0.65, 1)
                else
                    self.icon:SetVertexColor(1.00, 0.86, 0.32, 1)
                end
            end
        else
            ns.PaintBlizzButtonSkin(self, "normal", false)
            self.bg:SetAlpha(1)
            local col = isHov and cur.btnHov or cur.btn
            self.bg:SetColorTexture(col[1], col[2], col[3], 1)
            UI.SetEdgesColor(self.edges, cur.line, 1)
            if self.blizzGlyphHidesContent then
                if self.icon then self.icon:SetShown(self.hasDarkIcon == true) end
                if self.lbl then self.lbl:SetShown(not (self.hasDarkIcon == true)) end
            end
            self.lbl:SetTextColor(cur.btnText[1], cur.btnText[2], cur.btnText[3], 1)
            if self.iconTintByTheme and self.icon then
                if isHov then
                    self.icon:SetVertexColor(cur.accent[1], cur.accent[2], cur.accent[3], 1)
                else
                    self.icon:SetVertexColor(cur.btnText[1], cur.btnText[2], cur.btnText[3], 1)
                end
            end
        end
    end

    b:SetScript("OnEnter", function(btn)
        meter:TouchActivity()
        btn:Paint(true)
        if GameTooltip then
            meter:AnchorSmartTooltip(btn)
            GameTooltip:ClearLines()
            local tTitle = (type(tooltipTitle) == "function") and tooltipTitle() or tooltipTitle
            local tSub = (type(tooltipSub) == "function") and tooltipSub() or tooltipSub
            if tTitle then GameTooltip:AddLine(tTitle, 1, 1, 1) end
            if tSub then GameTooltip:AddLine(tSub, 0.78, 0.83, 0.88) end
            GameTooltip:Show()
        end
    end)
    b:SetScript("OnLeave", function(btn)
        btn.isDown = false
        btn:Paint(false)
        HideTooltipIfOwned(btn)
    end)
    b:SetScript("OnMouseDown", function(btn)
        btn.isDown = true
        btn:Paint(true)
    end)
    b:SetScript("OnMouseUp", function(btn)
        btn.isDown = false
        btn:Paint(UI.IsMouseOverSafe(btn))
    end)
    b:SetScript("OnClick", function(btn)
        HideTooltipIfOwned(btn)
        btn:Paint(false)
        if onClick then onClick(btn) end
    end)
    return b
end

function DamageMeterWindow:ApplyMinimizedLayout()
    local ui = self.ui
    if not ui.win then return end
    local minimized = self:IsMinimized()
    local collapsedH = self:GetCollapsedHeight()
    local expandedH = Clamp((ns.db and ns.db.meterHeight) or 182, MIN_HEIGHT, MAX_HEIGHT)

    if ui.minBtn then
        if ui.minBtn.lbl then
            ui.minBtn.lbl:SetText(minimized and "+" or "-")
        end
        if ui.minBtn.icon then
            local okAtlas = ns.TrySetAtlas(
                ui.minBtn.icon,
                minimized and { "NPE_ArrowUp", "Minimal_Slider_Arrow" } or { "NPE_ArrowDown" },
                false
            )
            ui.minBtn.hasDarkIcon = okAtlas
            if okAtlas then
                ui.minBtn.icon:SetSize(12, 12)
            end
        end
        ui.minBtn:Paint(UI.IsMouseOverSafe(ui.minBtn))
    end
    if ui.header and ui.header.sep then
        ui.header.sep:SetShown(not minimized)
    end
    if ui.clipFrame then
        if minimized then
            HideTooltipIfDescendant(ui.clipFrame)
        end
        ui.clipFrame:SetShown(not minimized)
    end
    if ui.topResizeBar then ui.topResizeBar:SetShown(not minimized) end
    if ui.resizeGrip then ui.resizeGrip:SetShown(not minimized) end

    ui.win:SetResizable(not minimized)
    if ui.win.SetResizeBounds then
        ui.win:SetResizeBounds(MIN_WIDTH, minimized and collapsedH or MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
    end
    ui.win:SetHeight(minimized and collapsedH or expandedH)
end

function DamageMeterWindow:ClearIdleAutoMinimize()
    if not self.rt.idleAutoMinimized then return false end
    self.rt.idleAutoMinimized = false
    self:ApplyMinimizedLayout()
    return true
end

function DamageMeterWindow:SetMinimized(minimized)
    if not ns.db then return end
    self.rt.idleAutoMinimized = false
    ns.db.meterMinimized = minimized and true or false
    self:CloseSegmentMenu()
    self:ApplyMinimizedLayout()
    self:UpdateIdleAutoHideTimer()
    if self.ui.win and self.ui.win:IsShown() then
        self:RefreshDisplay()
    end
end

function DamageMeterWindow:ApplyMeterOpacity()
    if not self.ui.win then return end
    self.ui.win:SetAlpha(Clamp((ns.db and ns.db.meterOpacity) or 1.0, 0.15, 1.0))
end

function DamageMeterWindow:BuildWindow()
    local ui = self.ui
    if ui.win then return ui.win end
    local meter = self
    local th = ns.GetTheme()
    local db = ns.db or ns.DEFAULTS

    local win = CreateFrame("Frame", "CombeeMeter", UIParent, "BackdropTemplate")
    win:SetSize(
        Clamp(db.meterWidth or 256, MIN_WIDTH, MAX_WIDTH),
        Clamp(db.meterHeight or 182, MIN_HEIGHT, MAX_HEIGHT)
    )
    win:SetPoint(
        db.meterPoint or "BOTTOMLEFT",
        UIParent,
        db.meterRelPoint or "BOTTOMLEFT",
        db.meterX or 14,
        db.meterY or 14
    )
    win:SetFrameStrata("LOW")
    win:SetMovable(true)
    win:SetResizable(true)
    if win.SetResizeBounds then
        win:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
    end
    win:SetClampedToScreen(true)
    win:EnableMouse(true)
    win:Hide()
    ui.win = win

    win:SetScript("OnShow", function()
        meter:TouchActivity()
        if meter.rt.inCombat then meter:StartLiveTicker() end
        meter:UpdateIdleAutoHideTimer()
        meter:RefreshDisplay()
    end)
    win:SetScript("OnHide", function(w)
        meter:CloseSegmentMenu()
        meter:StopLiveTicker()
        meter:StopRefreshThrottle()
        meter:StopIdleTicker()
        HideTooltipIfDescendant(w)
        if ui.folderBtn then
            if ui.folderBtn.depositAnim then ui.folderBtn.depositAnim:Stop() end
            if ui.folderBtn.depositFlashAnim then ui.folderBtn.depositFlashAnim:Stop() end
            if ui.folderBtn.depositFlash then
                ui.folderBtn.depositFlash:SetAlpha(0)
                ui.folderBtn.depositFlash:Hide()
            end
        end
    end)
    win:SetScript("OnSizeChanged", function()
        meter:UpdateContentScrollBounds(meter.rt.lastShownRowCount)
    end)

    local header = CreateFrame("Frame", nil, win)
    header:SetHeight(self:GetHeaderHeight())
    header:EnableMouse(true)
    header:RegisterForDrag("LeftButton")
    header.bg = UI.Fill(header, th.card, 0.92)
    header.sep = header:CreateTexture(nil, "BORDER")
    header.sep:SetHeight(1)
    header.sep:SetPoint("BOTTOMLEFT", 0, 0)
    header.sep:SetPoint("BOTTOMRIGHT", 0, 0)
    header:SetScript("OnDragStart", function()
        meter:CloseSegmentMenu()
        win:StartMoving()
    end)
    header:SetScript("OnDragStop", function()
        win:StopMovingOrSizing()
        meter:SaveWindowPosition()
        meter:TouchActivity()
    end)
    ui.header = header

    ui.minBtn = self:MakeHeaderIconBtn(
        header,
        self:IsMinimized() and "+" or "-",
        function() return meter:IsMinimized() and "Expand Damage Meter" or "Minimize Damage Meter" end,
        function() return meter:IsMinimized() and "Restores player damage bars" or "Collapses bars to a compact titlebar" end,
        function()
            meter:TouchActivity()
            meter:SetMinimized(not meter:IsMinimized())
        end
    )
    ui.minBtn:SetPoint("RIGHT", header, "RIGHT", -3, 0)
    ui.minBtn.blizzKindFn = function()
        return meter:IsMinimized() and "expand" or "condense"
    end
    ui.minBtn.blizzGlyphHidesContent = true
    ui.minBtn.iconTintByTheme = true
    ui.minBtn.icon = ui.minBtn:CreateTexture(nil, "ARTWORK")
    ui.minBtn.icon:SetSize(12, 12)
    ui.minBtn.icon:SetPoint("CENTER", 0, 0)
    ui.minBtn.icon:Hide()

    ui.resetBtn = self:MakeHeaderIconBtn(header, "", "Reset Damage Data", "Clears live sessions & saved combat history", function()
        meter:ResetAllData(true)
    end)
    ui.resetBtn:SetPoint("RIGHT", ui.minBtn, "LEFT", -3, 0)
    ui.resetBtn.lbl:Hide()
    ui.resetBtn.blizzKindFn = function() return "refresh" end
    ui.resetBtn.blizzGlyphHidesContent = true
    ui.resetBtn.hasDarkIcon = true
    ui.resetBtn.iconTintByTheme = true
    ui.resetBtn.icon = ui.resetBtn:CreateTexture(nil, "ARTWORK")
    ui.resetBtn.icon:SetSize(13, 13)
    ui.resetBtn.icon:SetPoint("CENTER", 0, 0)
    ui.resetBtn.icon:SetTexture("Interface\\Buttons\\UI-RefreshButton")

    ui.folderBtn = self:MakeHeaderIconBtn(
        header,
        "",
        "Combat Encounters",
        "Switch between Current, Overall & past combats",
        function() meter:ToggleSegmentMenu() end
    )
    ui.folderBtn:SetPoint("LEFT", header, "LEFT", 3, 0)
    ui.folderBtn.lbl:Hide()
    ui.folderBtn.blizzKindFn = function() return "folder" end
    ui.folderBtn.blizzGlyphHidesContent = true
    ui.folderBtn.hasDarkIcon = true

    ui.folderBtn.icon = ui.folderBtn:CreateTexture(nil, "ARTWORK")
    ui.folderBtn.icon:SetSize(15, 15)
    ui.folderBtn.icon:SetPoint("CENTER", 0, 0)
    ui.folderBtn.icon:SetTexture("Interface\\Buttons\\UI-GuildButton-PublicNote-Up")

    ui.folderBtn.depositFlash = ui.folderBtn:CreateTexture(nil, "OVERLAY")
    ui.folderBtn.depositFlash:SetAllPoints()
    ui.folderBtn.depositFlash:SetBlendMode("ADD")
    ui.folderBtn.depositFlash:SetColorTexture(1.00, 0.82, 0.24, 1)
    ui.folderBtn.depositFlash:SetAlpha(0)
    ui.folderBtn.depositFlash:Hide()

    local depAnim = ui.folderBtn:CreateAnimationGroup()
    local scUp = depAnim:CreateAnimation("Scale")
    scUp:SetOrder(1)
    scUp:SetDuration(0.11)
    scUp:SetScaleFrom(1, 1)
    scUp:SetScaleTo(1.28, 1.28)
    scUp:SetOrigin("CENTER", 0, 0)
    scUp:SetSmoothing("OUT")

    local scDn = depAnim:CreateAnimation("Scale")
    scDn:SetOrder(2)
    scDn:SetDuration(0.18)
    scDn:SetScaleFrom(1.28, 1.28)
    scDn:SetScaleTo(1, 1)
    scDn:SetOrigin("CENTER", 0, 0)
    scDn:SetSmoothing("IN_OUT")
    ui.folderBtn.depositAnim = depAnim

    local flashAnim = ui.folderBtn.depositFlash:CreateAnimationGroup()
    local fIn = flashAnim:CreateAnimation("Alpha")
    fIn:SetOrder(1)
    fIn:SetDuration(0.09)
    fIn:SetFromAlpha(0)
    fIn:SetToAlpha(0.85)
    fIn:SetSmoothing("OUT")

    local fOut = flashAnim:CreateAnimation("Alpha")
    fOut:SetOrder(2)
    fOut:SetDuration(0.32)
    fOut:SetFromAlpha(0.85)
    fOut:SetToAlpha(0)
    fOut:SetSmoothing("IN")

    flashAnim:SetScript("OnPlay", function()
        ui.folderBtn.depositFlash:Show()
    end)
    flashAnim:SetScript("OnFinished", function()
        ui.folderBtn.depositFlash:SetAlpha(0)
        ui.folderBtn.depositFlash:Hide()
    end)
    ui.folderBtn.depositFlashAnim = flashAnim

    ui.segLabelFS = UI.MakeText(header, 11, th.text, "LEFT", true)
    ui.segLabelFS:SetPoint("LEFT", ui.folderBtn, "RIGHT", 6, 0)
    ui.segLabelFS:SetPoint("RIGHT", ui.resetBtn, "LEFT", -6, 0)
    ui.segLabelFS:SetText("Current Combat")

    ui.clipFrame = CreateFrame("Frame", nil, win)
    ui.clipFrame:SetClipsChildren(true)
    ui.clipFrame:EnableMouseWheel(true)
    ui.clipFrame:SetScript("OnMouseWheel", function(_, delta)
        meter:TouchActivity()
        meter:SetScrollOffset(meter.rt.scrollY - delta * ROW_STEP * 2)
    end)

    ui.contentFrame = CreateFrame("Frame", nil, ui.clipFrame)
    ui.contentFrame:SetPoint("TOPLEFT", ui.clipFrame, "TOPLEFT", 0, 0)
    ui.contentFrame:SetPoint("TOPRIGHT", ui.clipFrame, "TOPRIGHT", 0, 0)
    ui.contentFrame:SetHeight(120)

    ui.emptyFS = UI.MakeText(ui.clipFrame, 11, th.dim, "CENTER", false)
    ui.emptyFS:SetPoint("CENTER", ui.clipFrame, "CENTER", 0, 2)
    ui.emptyFS:SetText("Waiting for combat...")

    ui.topResizeBar = CreateFrame("Frame", nil, win)
    ui.topResizeBar:SetHeight(5)
    ui.topResizeBar:SetPoint("TOPLEFT", win, "TOPLEFT", 6, 1)
    ui.topResizeBar:SetPoint("TOPRIGHT", win, "TOPRIGHT", -6, 1)
    ui.topResizeBar:SetFrameLevel(win:GetFrameLevel() + 8)
    ui.topResizeBar:EnableMouse(true)
    ui.topResizeBar:SetScript("OnMouseDown", function(_, btn)
        if btn == "LeftButton" then
            meter:CloseSegmentMenu()
            win:StartSizing("TOP")
        end
    end)
    ui.topResizeBar:SetScript("OnMouseUp", function(_, btn)
        if btn ~= "LeftButton" then return end
        win:StopMovingOrSizing()
        meter:SaveWindowPosition()
        meter:RefreshDisplay()
    end)

    ui.resizeGrip = CreateFrame("Button", nil, win)
    ui.resizeGrip:SetSize(12, 12)
    ui.resizeGrip:SetFrameLevel(win:GetFrameLevel() + 8)
    ui.resizeGrip.tex = ui.resizeGrip:CreateTexture(nil, "OVERLAY")
    ui.resizeGrip.tex:SetAllPoints()
    ui.resizeGrip.tex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    ui.resizeGrip:SetScript("OnEnter", function(g)
        meter:TouchActivity()
        g.tex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    end)
    ui.resizeGrip:SetScript("OnLeave", function(g)
        g.tex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    end)
    ui.resizeGrip:SetScript("OnMouseDown", function(g, btn)
        if btn == "LeftButton" then
            meter:CloseSegmentMenu()
            g.tex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
            win:StartSizing("BOTTOMRIGHT")
        end
    end)
    ui.resizeGrip:SetScript("OnMouseUp", function(g, btn)
        if btn ~= "LeftButton" then return end
        win:StopMovingOrSizing()
        g.tex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
        meter:SaveWindowPosition()
        meter:RefreshDisplay()
    end)

    self:ApplyTheme()
    return win
end

function DamageMeterWindow:ApplyTheme()
    local ui = self.ui
    if not ui.win then return end
    local th = ns.GetTheme()
    ns.ApplyChrome(ui.win, "meter")

    local headerH = self:GetHeaderHeight()
    local edgePad = th.isBlizzard and 5 or 1
    local innerPad = th.isBlizzard and 7 or 5
    local btnSize = th.isBlizzard and 24 or 22
    local btnPad = th.isBlizzard and 5 or 3

    ui.header:SetHeight(headerH)
    ui.header:ClearAllPoints()
    ui.header:SetPoint("TOPLEFT", ui.win, "TOPLEFT", edgePad, -edgePad)
    ui.header:SetPoint("TOPRIGHT", ui.win, "TOPRIGHT", -edgePad, -edgePad)

    ui.minBtn:SetSize(btnSize, btnSize)
    ui.minBtn:ClearAllPoints()
    ui.minBtn:SetPoint("RIGHT", ui.header, "RIGHT", -btnPad, 0)

    ui.resetBtn:SetSize(btnSize, btnSize)
    ui.resetBtn:ClearAllPoints()
    ui.resetBtn:SetPoint("RIGHT", ui.minBtn, "LEFT", -3, 0)
    if ui.resetBtn.icon then
        ui.resetBtn.icon:SetSize(th.isBlizzard and 13 or 14, th.isBlizzard and 13 or 14)
    end

    ui.folderBtn:SetSize(btnSize, btnSize)
    ui.folderBtn:ClearAllPoints()
    ui.folderBtn:SetPoint("LEFT", ui.header, "LEFT", btnPad, 0)
    if ui.folderBtn.icon then
        ui.folderBtn.icon:SetSize(th.isBlizzard and 13 or 14, th.isBlizzard and 13 or 14)
    end

    ui.clipFrame:ClearAllPoints()
    ui.clipFrame:SetPoint("TOPLEFT", ui.win, "TOPLEFT", innerPad, -(headerH + edgePad + 3))
    ui.clipFrame:SetPoint("BOTTOMRIGHT", ui.win, "BOTTOMRIGHT", -innerPad, innerPad)

    ui.resizeGrip:ClearAllPoints()
    ui.resizeGrip:SetPoint("BOTTOMRIGHT", ui.win, "BOTTOMRIGHT", -edgePad, edgePad)

    if th.isBlizzard then
        ui.header.bg:SetColorTexture(0.14, 0.11, 0.08, 0.80)
        ui.header.sep:SetColorTexture(th.line[1], th.line[2], th.line[3], 0.82)
        ui.segLabelFS:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
    else
        ui.header.bg:SetColorTexture(th.card[1], th.card[2], th.card[3], 0.95)
        ui.header.sep:SetColorTexture(th.line[1], th.line[2], th.line[3], 0.85)
        ui.segLabelFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
    end
    ui.emptyFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.85)
    ui.folderBtn:Paint()
    ui.resetBtn:Paint()
    ui.minBtn:Paint()
    self:ApplyMeterOpacity()
    self:ApplyMinimizedLayout()
    if ui.segMenu then
        ns.ApplyChrome(ui.segMenu, "menu")
        self:PaintSegMenuRows(th)
    end
    if ui.win:IsShown() then
        self:RefreshDisplay()
    end
end

--------------------------------------------------------------------------------
-- Visibility, Zone Observer Callbacks & CombatController Lifecycle Hooks
--------------------------------------------------------------------------------
function DamageMeterWindow:ShowMeter()
    self:BuildWindow()
    self:TouchActivity()
    if not self.ui.win:IsShown() then
        self.ui.win:Show()
    else
        self:UpdateIdleAutoHideTimer()
        self:RefreshDisplay()
    end
end

function DamageMeterWindow:ApplyVisibility()
    if not ns.db or not ns.IsFeatureActive("damageMeter") then return end
    if ns.db.showDamageMeter then
        self:ShowMeter()
    else
        self.rt.idleAutoMinimized = false
        if self.ui.win then
            self:ApplyMinimizedLayout()
            self.ui.win:Hide()
        end
    end
end

function DamageMeterWindow:GetDepositTarget()
    if not ns.IsFeatureActive("damageMeter") then return nil end
    local win, folderBtn = self.ui.win, self.ui.folderBtn
    if not win or not win:IsShown() or not folderBtn or not folderBtn:IsShown() then
        return nil
    end
    return folderBtn
end

function DamageMeterWindow:PlayDepositPulse()
    local folderBtn = self.ui.folderBtn
    if not folderBtn or not folderBtn:IsShown() then return end
    if folderBtn.depositAnim then
        folderBtn.depositAnim:Stop()
        folderBtn.depositAnim:Play()
    end
    if folderBtn.depositFlashAnim then
        folderBtn.depositFlashAnim:Stop()
        folderBtn.depositFlashAnim:Play()
    end
end

function DamageMeterWindow:OnSettingsChanged(reason)
    if not ns.IsFeatureActive("damageMeter") then return end
    self:TouchActivity()
    if reason == nil or reason == "opacity" then
        self:ApplyMeterOpacity()
    end
    if reason == nil or reason == "timelineThreshold" then
        if ns.CombatController and ns.CombatController.RefreshGroupRoster then
            ns.CombatController:RefreshGroupRoster()
        end
    end
    local inInst = self.history and self.history.inInstance
    if (reason == nil or reason == "resetRule") and not inInst and ns.db and self.rt.viewMode ~= "HISTORY" then
        if ns.db.meterResetEachCombat and self.rt.viewMode == "OVERALL" and not self.rt.inCombat then
            self.rt.viewMode = "CURRENT"
        elseif not ns.db.meterResetEachCombat and self.history then
            self.rt.viewMode = self.history:GetPreferredWorldSegment()
        end
    end
    if reason == nil or reason == "autoHide" or reason == "resetRule" then
        if self.rt.idleAutoMinimized and ((ns.db and ns.db.meterAutoHideSeconds) or 60) >= ns.METER_NO_AUTOHIDE then
            self:ClearIdleAutoMinimize()
        end
        self:UpdateIdleAutoHideTimer()
    end
    if self.ui.win and self.ui.win:IsShown() then
        self:RefreshDisplay()
    end
end

function DamageMeterWindow:Toggle()
    if not ns.db or not ns.IsFeatureActive("damageMeter") then return end
    self:BuildWindow()
    ns.db.showDamageMeter = not self.ui.win:IsShown()
    if ns.Options and ns.Options.Refresh then
        ns.Options:Refresh()
    end
    self:ApplyVisibility()
end

function DamageMeterWindow:ResetPosition()
    if not ns.db then return end
    ns.db.meterPoint = ns.DEFAULTS.meterPoint
    ns.db.meterRelPoint = ns.DEFAULTS.meterRelPoint
    ns.db.meterX = ns.DEFAULTS.meterX
    ns.db.meterY = ns.DEFAULTS.meterY
    ns.db.meterWidth = ns.DEFAULTS.meterWidth
    ns.db.meterHeight = ns.DEFAULTS.meterHeight
    ns.db.meterMinimized = false
    self.rt.idleAutoMinimized = false
    if self.ui.win then
        self:ApplyMinimizedLayout()
        self.ui.win:ClearAllPoints()
        self.ui.win:SetSize(ns.db.meterWidth, ns.db.meterHeight)
        self.ui.win:SetPoint(ns.db.meterPoint, UIParent, ns.db.meterRelPoint, ns.db.meterX, ns.db.meterY)
        self:RefreshDisplay()
    end
end

function DamageMeterWindow:ResetAllData(announce)
    if self.history then
        self.history:ResetAllData()
    end
    self.rt.selectedHistoryID = nil
    self.rt.sawDamageInCurrentCombat = false
    self.rt.lastSessionUpdateTime = 0
    if self.rt.viewMode == "HISTORY" and self.history then
        self.rt.viewMode = self.history:GetPreferredDefaultSegment()
    end
    if self.ui.win and self.ui.win:IsShown() then
        self:SetScrollOffset(0)
        self:RefreshDisplay()
    end
    if announce then
        ns.Print("Damage meter & saved combat history cleared.")
    end
end

function DamageMeterWindow:HandleZoneTransition(info)
    if not ns.db or not info or not self.history then return end
    local action = info.action
    if action == "NEW_INSTANCE" then
        self:StopIdleTicker()
        self:ClearIdleAutoMinimize()
        self.rt.viewMode = self.history:GetPreferredInstanceSegment()
        self.rt.selectedHistoryID = nil
        if info.resetRequested then
            self:ResetAllData(false)
            if ns.db.showDamageMeter then
                local label = (info.instName and info.instName ~= "") and info.instName or "instance"
                ns.Print("Entered " .. label .. " — damage meter reset.")
            end
        end
        if ns.db.showDamageMeter then
            self:ShowMeter()
        end
    elseif action == "RESUME_INSTANCE" then
        self:StopIdleTicker()
        self:ClearIdleAutoMinimize()
        self.rt.viewMode = self.history:GetPreferredInstanceSegment()
        self.rt.selectedHistoryID = nil
        if ns.db.showDamageMeter then
            self:ShowMeter()
        end
    elseif action == "INSTANCE_REFRESH" then
        self:StopIdleTicker()
        if self:ClearIdleAutoMinimize() and self.ui.win and self.ui.win:IsShown() then
            self:RefreshDisplay()
        end
    elseif action == "WORLD_INIT" then
        self.rt.viewMode = self.history:GetPreferredWorldSegment()
        if ns.db.showDamageMeter then
            self:ShowMeter()
        end
        self:UpdateIdleAutoHideTimer()
        if self.ui.win and self.ui.win:IsShown() then
            self:RefreshDisplay()
        end
    elseif action == "LEFT_INSTANCE" then
        self:TouchActivity()
        if self.rt.viewMode ~= "HISTORY" then
            self.rt.viewMode = self.history:GetPreferredWorldSegment()
        end
        self:UpdateIdleAutoHideTimer()
        if self.ui.win and self.ui.win:IsShown() then
            self:RefreshDisplay()
        end
    else
        self:UpdateIdleAutoHideTimer()
        if self.ui.win and self.ui.win:IsShown() then
            self:RefreshDisplay()
        end
    end
end

function DamageMeterWindow:OnCombatStart(now)
    local t = now or GetTime()
    local wasAlreadyInCombat = self.rt.inCombat and self.rt.sawDamageInCurrentCombat
    self.rt.inCombat = true
    self.rt.combatStartTime = t
    self.rt.sawDamageInCurrentCombat = wasAlreadyInCombat or ((t - self.rt.lastSessionUpdateTime) <= 1.0)
    if self.history then
        self.history:OnCombatStart(t)
    end
    self:TouchActivity()
    self:StopIdleTicker()
    self:CloseSegmentMenu()
    self:ClearIdleAutoMinimize()

    local inInst = self.history and self.history.inInstance
    if inInst then
        if self.rt.viewMode == "HISTORY" then
            self.rt.viewMode = self.history:GetPreferredInstanceSegment()
            self.rt.selectedHistoryID = nil
        end
    elseif ns.db and ns.db.meterResetEachCombat then
        self.rt.viewMode = "CURRENT"
        self.rt.selectedHistoryID = nil
    elseif self.rt.viewMode == "HISTORY" and self.history then
        self.rt.viewMode = self.history:GetPreferredWorldSegment()
        self.rt.selectedHistoryID = nil
    end

    if ns.db and ns.db.showDamageMeter then
        self:ShowMeter()
    end
    if self.ui.win and self.ui.win:IsShown() then
        self:StartLiveTicker()
        self:RefreshDisplay()
    end
end

function DamageMeterWindow:OnCombatResume(now)
    local t = now or GetTime()
    self.rt.inCombat = true
    if self.rt.combatStartTime <= 0 then
        self.rt.combatStartTime = t
    end
    self.rt.sawDamageInCurrentCombat = true
    if self.history then
        self.history:OnCombatResume(t)
    end
    self:TouchActivity()
    self:StopIdleTicker()
    self:CloseSegmentMenu()
    self:ClearIdleAutoMinimize()

    if ns.db and ns.db.showDamageMeter then
        self:ShowMeter()
    end
    if self.ui.win and self.ui.win:IsShown() then
        self:StartLiveTicker()
        self:RefreshDisplay()
    end
end

function DamageMeterWindow:OnCombatEnd(endNow)
    local t = endNow or GetTime()
    self.rt.inCombat = false
    if self.history then
        self.history:OnCombatEnd(t)
    end
    self:TouchActivity()
    self:StopLiveTicker()
    self:UpdateIdleAutoHideTimer()
    if self.ui.win and self.ui.win:IsShown() then
        self:RefreshDisplay()
    end
end

function DamageMeterWindow:OnMeterSessionUpdated()
    self.rt.lastSessionUpdateTime = GetTime()
    if self.rt.inCombat then
        self.rt.sawDamageInCurrentCombat = true
    end
    if self.ui.win and self.ui.win:IsShown() and self.rt.viewMode ~= "HISTORY" then
        self:RequestRefreshDisplay()
    end
end

function DamageMeterWindow:OnMeterReset()
    self.rt.sawDamageInCurrentCombat = false
    self.rt.lastSessionUpdateTime = 0
    if self.ui.win and self.ui.win:IsShown() and self.rt.viewMode ~= "HISTORY" then
        self:RequestRefreshDisplay()
    end
end

-- Pure read-only UI refresh: `CombatHistory:RecordAndEnrichReport(report)` has already persisted
-- and enriched the segment in the domain layer before module dispatch!
function DamageMeterWindow:OnCombatFinalized()
    if self.ui.win and self.ui.win:IsShown() then
        self:RefreshDisplay()
    end
end

function DamageMeterWindow:SetFeatureActive(activeFlag)
    if not activeFlag then
        self:CloseSegmentMenu()
        self:StopLiveTicker()
        self:StopRefreshThrottle()
        self:StopIdleTicker()
        self.rt.inCombat = false
        self.rt.sawDamageInCurrentCombat = false
        self.rt.idleAutoMinimized = false
        if self.history then
            self.history:SetActive(false)
        end
        if self.ui.win then
            self.ui.win:Hide()
        end
    else
        self.rt.inCombat = ns.IsCombatActive()
        if self.rt.inCombat then
            self.rt.combatStartTime = GetTime()
            self.rt.sawDamageInCurrentCombat = true
        end
        if self.history then
            self.history:SetActive(true)
        end
        if ns.CombatController and ns.CombatController.RefreshGroupRoster then
            ns.CombatController:RefreshGroupRoster()
        end
        self:ApplyVisibility()
    end
end

function DamageMeterWindow:Bootstrap()
    if not ns.db then return end
    local meter = self
    if self.history then
        self.history:SetZoneObserver(function(info)
            meter:HandleZoneTransition(info)
        end)
        self.history:Bootstrap()
    end
    self.rt.inCombat = ns.IsCombatActive()
    if self.rt.inCombat then
        self.rt.combatStartTime = GetTime()
        self.rt.sawDamageInCurrentCombat = true
    end
    self:TouchActivity()
    self:BuildWindow()
end

ns.DamageMeter = DamageMeterWindow:New(ns.CombatHistory)

ns.RegisterFeature({
    key = "damageMeter",
    order = 20,
    default = true,
    label = "Live Damage Meter",
    summary = "Party/raid bars, combat history & timelines.",
    description = "Live party/raid damage bars, saved combat history, hover summaries, and per-player timelines.",
    optionTabs = { "METER" },
    modules = {
        "CombatHistoryClass",
        "CombatHistory",
        "DamageMeterWindow",
        "DamageMeter",
    },
    services = { "tracker", "buffImpact", "timeline" },
    onInit = function()
        if ns.DamageMeter and ns.DamageMeter.Bootstrap then
            ns.DamageMeter:Bootstrap()
        end
        if ns.CombatController and ns.DamageMeter then
            ns.CombatController:RegisterModule({
                key        = "damageMeter",
                featureKey = "damageMeter",
                order      = 10,
                module     = ns.DamageMeter,
            })
        end
    end,
    onSetActive = function(activeFlag)
        if ns.DamageMeter and ns.DamageMeter.SetFeatureActive then
            ns.DamageMeter:SetFeatureActive(activeFlag)
        end
    end,
    onSettingsChanged = function(kind)
        if (kind == "colors" or kind == "buffImpact" or kind == "petFilter")
            and ns.DamageMeter and ns.DamageMeter.OnSettingsChanged then
            ns.DamageMeter:OnSettingsChanged(kind)
        end
    end,
})
