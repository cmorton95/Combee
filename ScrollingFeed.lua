local ADDON, ns = ...

--------------------------------------------------------------------------------
-- FeedBase & ScrollingFeed — Shared OOP Hierarchy for Combat Feeds
--
-- Eliminates duplicated MovableOverlay wiring, row object pooling, `OnUpdate`
-- loop management, test-timer scheduling, pop-scale animation, and continuous
-- velocity scrolling across `Feed`, `DotFeed`, and `CooldownFeed`:
--   • `FeedBase`      -> shared overlay, row pool, timers, and `OnUpdate` host
--   • `ScrollingFeed` -> continuous `UP`/`DOWN` velocity scroll & fade physics
--------------------------------------------------------------------------------

local Clamp = ns.Clamp

--------------------------------------------------------------------------------
-- FeedBase: Shared Overlay, Row Pool, Update Loop & Test Timer Lifecycle
--------------------------------------------------------------------------------
local FeedBase = ns.Class("FeedBase")
ns.FeedBase = FeedBase

function FeedBase:Init(cfg)
    local c = cfg or {}
    self.width      = c.width or 220
    self.height     = c.height or 200
    self.featureKey = c.featureKey or "feeds"

    self.overlay    = nil
    self.container  = nil
    self.rowPool    = {}
    self.activeRows = {}
    self.isUpdating = false
    self.testTimers = {}

    local selfRef = self
    self._onUpdateFn = function(_, dt)
        selfRef:OnTick(dt)
    end
end

function FeedBase:InitOverlay(overlaySpec)
    self.overlay   = ns.UI.CreateMovableOverlay(overlaySpec)
    self.container = self.overlay.frame
    return self.overlay
end

function FeedBase:CreateBaseRowFrame(width, height)
    local w = width or self.width or 200
    local h = height or 24
    local row = CreateFrame("Frame", nil, self.container)
    row:SetSize(w, h)
    row:EnableMouse(false)
    row:Hide()

    row.inner = CreateFrame("Frame", nil, row)
    row.inner:SetSize(w, h)
    row.inner:EnableMouse(false)

    row.icon = row.inner:CreateTexture(nil, "ARTWORK")
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.icon:Hide()

    return row
end

function FeedBase:CreateRow()
    return self:CreateBaseRowFrame(self.width, 24)
end

function FeedBase:ResetRowFields(_)
end

function FeedBase:AcquireRow()
    local row = table.remove(self.rowPool)
    if not row then
        row = self:CreateRow()
    end
    return row
end

function FeedBase:ReleaseRow(row)
    if not row then return end
    row:Hide()
    row:SetAlpha(1)
    row:SetScale(1)
    if row.icon then
        row.icon:SetTexture(nil)
        row.icon:Hide()
    end
    if row.bgTex then
        row.bgTex:Hide()
    end
    row.hasIcon  = false
    row.popScale = 1
    row.elapsed  = 0
    row.offset   = 0
    self:ResetRowFields(row)
    self.rowPool[#self.rowPool + 1] = row
end

function FeedBase:ClearActiveRows()
    for i = #self.activeRows, 1, -1 do
        self:ReleaseRow(table.remove(self.activeRows, i))
    end
    self:StopUpdating()
    self:SyncContainerBackdrop(0)
end

function FeedBase:GetBgAlpha()
    return 0
end

function FeedBase:GetBgStyle()
    return "GRADIENT"
end

function FeedBase:GetExtraBackdropBottom()
    return 0
end

function FeedBase:HasSecondaryActiveContent()
    return false
end

function FeedBase:UpdateRowBackdrop(row, align, contentW, rowH)
    ns.UI.ApplyRowVignette(row, align, contentW, rowH, self:GetBgStyle(), self:GetBgAlpha())
end

function FeedBase:SyncContainerBackdrop(peakRowAlpha)
    if not self.overlay or not ns.db then return end
    local baseAlpha = Clamp(ns.SafeNumber(self:GetBgAlpha()) or 0, 0, 0.95)
    local style = self:GetBgStyle() or "GRADIENT"
    local extraBot = math.max(0, ns.SafeNumber(self:GetExtraBackdropBottom()) or 0)

    local effectiveAlpha = 0
    if style ~= "ROW_GRADIENT" and baseAlpha > 0.005 then
        if style == "SOLID" or self:IsUnlocked() or self:HasSecondaryActiveContent() then
            effectiveAlpha = baseAlpha
        else
            local vis = peakRowAlpha
            if vis == nil then
                vis = 0
                for i = 1, #self.activeRows do
                    local r = self.activeRows[i]
                    local a = r.curAlpha or (r.GetAlpha and r:GetAlpha()) or 1
                    if a > vis then vis = a end
                end
            end
            effectiveAlpha = baseAlpha * Clamp(vis, 0, 1)
        end
    end

    if self._lastBgStyle == style
        and self._lastBgExtraBot == extraBot
        and self._lastBgAlpha ~= nil
        and math.abs(self._lastBgAlpha - effectiveAlpha) < 0.004 then
        return
    end

    self._lastBgStyle    = style
    self._lastBgExtraBot = extraBot
    self._lastBgAlpha    = effectiveAlpha
    self.overlay:ApplyBackdrop(effectiveAlpha, style, extraBot)
end

function FeedBase:EnsureUpdating()
    if (not self.isUpdating) and self.container and #self.activeRows > 0 then
        self.isUpdating = true
        self.container:SetScript("OnUpdate", self._onUpdateFn)
    end
end

function FeedBase:StopUpdating()
    if self.isUpdating and self.container then
        self.isUpdating = false
        self.container:SetScript("OnUpdate", nil)
    end
    if #self.activeRows == 0 then
        self:SyncContainerBackdrop(0)
    end
end

function FeedBase:StopUpdatingIfIdle()
    if self.isUpdating and #self.activeRows == 0 then
        self:StopUpdating()
    end
end

function FeedBase:OnTick(_)
    self:StopUpdatingIfIdle()
end

function FeedBase:ScheduleTestTimer(delaySec, fn)
    if delaySec and delaySec > 0 and C_Timer and C_Timer.NewTimer then
        self.testTimers[#self.testTimers + 1] = C_Timer.NewTimer(delaySec, fn)
    else
        fn()
    end
end

function FeedBase:CancelTestTimers()
    local hadActive = (#self.testTimers > 0)
    for i = #self.testTimers, 1, -1 do
        local t = self.testTimers[i]
        if t and t.Cancel then t:Cancel() end
        self.testTimers[i] = nil
    end
    return hadActive
end

function FeedBase:ResetPosition()
    if self.overlay then self.overlay:ResetPosition() end
end

function FeedBase:SetUnlocked(unlocked)
    if self.overlay then self.overlay:SetUnlocked(unlocked) end
end

function FeedBase:IsUnlocked()
    return (self.overlay and self.overlay:IsUnlocked()) == true
end

function FeedBase:ApplyLayout()
end

function FeedBase:ReflowActive()
end

function FeedBase:SetFeatureActive(activeFlag)
    if not activeFlag then
        self:CancelTestTimers()
        self:SetUnlocked(false)
        self:ClearActiveRows()
        if self.container then
            self.container:Hide()
        end
    else
        self:ApplyLayout()
    end
end

function FeedBase:SafeStringWidth(fs, fallbackPx)
    if fs and fs.GetStringWidth then
        local ok, w = pcall(fs.GetStringWidth, fs)
        if ok and not ns.IsSecret(w) and type(w) == "number" then
            return w
        end
    end
    return fallbackPx or 0
end

--------------------------------------------------------------------------------
-- ScrollingFeed: Continuous Velocity-Scrolled Feed (`Feed` & `CooldownFeed`)
--------------------------------------------------------------------------------
local ScrollingFeed = FeedBase:Subclass("ScrollingFeed")
ns.ScrollingFeed = ScrollingFeed

function ScrollingFeed:Init(cfg)
    FeedBase.Init(self, cfg)
    local c = cfg or {}
    self.popDuration  = c.popDuration or 0.14
    self.fadeRatioCap = c.fadeRatioCap or 0.35
end

function ScrollingFeed:GetDirection()
    return (ns.db and ns.db.direction) or "UP"
end

function ScrollingFeed:GetScrollSpeed()
    return math.max(10, (ns.db and ns.db.scrollSpeed) or 48)
end

function ScrollingFeed:GetFadeTime()
    return math.max(0.15, (ns.db and ns.db.fadeTime) or 0.55)
end

function ScrollingFeed:GetLineSpacing()
    return (ns.db and ns.db.lineSpacing) or 4
end

function ScrollingFeed:PositionRow(row)
    if not self.container then return end
    row:ClearAllPoints()
    if self:GetDirection() == "DOWN" then
        row:SetPoint("TOP", self.container, "TOP", 0, -(row.offset or 0))
    else
        row:SetPoint("BOTTOM", self.container, "BOTTOM", 0, row.offset or 0)
    end
end

function ScrollingFeed:PushOlderRows(minSpace)
    local required = minSpace
    local spacing = self:GetLineSpacing()
    for i = #self.activeRows, 1, -1 do
        local r = self.activeRows[i]
        if r.offset < required then
            r.offset = required
            self:PositionRow(r)
        end
        required = r.offset + (r.rowHeight or 20) + spacing
    end
end

function ScrollingFeed:EnforceMaxEntries(maxEntries)
    local cap = maxEntries or 18
    while #self.activeRows >= cap do
        local oldest = table.remove(self.activeRows, 1)
        self:ReleaseRow(oldest)
    end
end

function ScrollingFeed:LayoutRow(_)
end

function ScrollingFeed:OnReflowRow(_)
end

function ScrollingFeed:SpawnPreparedRow(row)
    self:LayoutRow(row)
    self:PushOlderRows((row.rowHeight or 20) + self:GetLineSpacing())
    row:SetAlpha(0.05)
    row:SetScale(row.popScale or 1)
    self:PositionRow(row)
    row:Show()
    self.activeRows[#self.activeRows + 1] = row
    self:EnsureUpdating()
end

function ScrollingFeed:ReflowActiveRows()
    if not self.container or not ns.db then return end
    for i = 1, #self.activeRows do
        local row = self.activeRows[i]
        self:OnReflowRow(row)
        self:LayoutRow(row)
        self:PositionRow(row)
    end
end

function ScrollingFeed:ReflowActive()
    self:ReflowActiveRows()
end

function ScrollingFeed:OnTick(dt)
    if #self.activeRows == 0 then
        self:StopUpdating()
        return
    end

    local speed = self:GetScrollSpeed()
    local maxTravel = math.max(40, self.height - 10)
    local fadeTime = self:GetFadeTime()
    local travelTime = maxTravel / speed
    local fadeStart = math.max(0.15, travelTime - fadeTime)
    local fadePx = math.min(maxTravel * self.fadeRatioCap, speed * fadeTime)
    local popDur = self.popDuration

    local i = 1
    local peakAlpha = 0
    while i <= #self.activeRows do
        local row = self.activeRows[i]
        row.elapsed = (row.elapsed or 0) + dt
        row.offset = (row.offset or 0) + (speed * dt)

        if row.popScale and row.popScale > 1 then
            if row.elapsed < popDur then
                local t = row.elapsed / popDur
                row:SetScale(row.popScale - (row.popScale - 1) * t)
            else
                row:SetScale(1)
                row.popScale = 1
            end
        end

        local alpha = 1
        if row.elapsed < 0.08 then
            alpha = row.elapsed / 0.08
        elseif row.offset >= maxTravel then
            alpha = 0
        else
            if row.elapsed > fadeStart then
                alpha = math.min(alpha, 1 - ((row.elapsed - fadeStart) / fadeTime))
            end
            local remPx = maxTravel - row.offset
            if remPx < fadePx then
                alpha = math.min(alpha, math.max(0, remPx / math.max(1, fadePx)))
            end
        end

        if alpha <= 0.01 or row.offset >= maxTravel then
            table.remove(self.activeRows, i)
            self:ReleaseRow(row)
        else
            local clamped = Clamp(alpha, 0, 1)
            if clamped > peakAlpha then peakAlpha = clamped end
            row:SetAlpha(clamped)
            self:PositionRow(row)
            i = i + 1
        end
    end

    self:SyncContainerBackdrop(peakAlpha)
    self:StopUpdatingIfIdle()
end
