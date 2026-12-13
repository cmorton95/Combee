local ADDON, ns = ...

--------------------------------------------------------------------------------
-- CooldownFeed & UpcomingCooldownQueue — Pure Views Over `ns.CooldownTracker`
--
--   • `UpcomingCooldownQueue`: Pre-shows upcoming cooldowns below the feed
--     with live `.1s` countdowns and warm final-1.5s urgency ramping.
--   • `CooldownFeed`: Continuous velocity-scrolled `"<Ability> ready!"` feed
--     inheriting from `ns.ScrollingFeed` and forwarding `CombatController`
--     lifecycle hooks to `ns.CooldownTracker`.
--------------------------------------------------------------------------------

local Clamp           = ns.Clamp
local ApplyFontCached = ns.UI.ApplyFontCached
local ScrollingFeed   = ns.ScrollingFeed

local CD_WIDTH          = 260
local CD_HEIGHT         = 150
local MAX_UPCOMING_ROWS = 6

local function GetCooldownColor()
    local c = (ns.db and ns.db.colors and ns.db.colors.cooldown) or ns.DEFAULTS.colors.cooldown
    return c[1], c[2], c[3]
end

--------------------------------------------------------------------------------
-- UpcomingCooldownQueue — Pre-Shown Countdown Component Below Feed
--------------------------------------------------------------------------------
local UpcomingCooldownQueue = ns.Class("UpcomingCooldownQueue")
ns.UpcomingCooldownQueue = UpcomingCooldownQueue

function UpcomingCooldownQueue:Init(width)
    self.width               = width or CD_WIDTH
    self.frame               = nil
    self.rows                = {}
    self.timerWidthCacheFont = nil
    self.timerWidthCachePx   = 42
end

function UpcomingCooldownQueue:Attach(parentContainer)
    if self.frame then return self.frame end
    local f = CreateFrame("Frame", nil, parentContainer)
    f:SetSize(self.width, 120)
    f:SetPoint("TOP", parentContainer, "BOTTOM", 0, -4)
    f:EnableMouse(false)
    f:Hide()
    self.frame = f
    return f
end

function UpcomingCooldownQueue:Hide()
    for i = 1, #self.rows do
        local r = self.rows[i]
        r.lastBgStyle = nil
        r:Hide()
    end
    if self.frame then
        self.frame:Hide()
    end
end

function UpcomingCooldownQueue:IsVisible()
    return self.frame ~= nil and self.frame:IsShown() == true
end

function UpcomingCooldownQueue:GetVisibleHeight()
    if not self:IsVisible() then return 0 end
    return (self.frame:GetHeight() or 0) + 4
end

function UpcomingCooldownQueue:InvalidateLayout()
    for i = 1, #self.rows do
        local r = self.rows[i]
        r.lastAlign      = nil
        r.lastBgStyle    = nil
        r.lastBgAlpha    = nil
        r.lastRoundedRem = nil
        r.cachedNameW    = nil
    end
    self.timerWidthCacheFont = nil
end

function UpcomingCooldownQueue:GetOrCreateRow(idx)
    local row = self.rows[idx]
    if row then return row end

    row = CreateFrame("Frame", nil, self.frame)
    row:SetSize(self.width, 20)
    row:EnableMouse(false)
    row:Hide()

    row.inner = CreateFrame("Frame", nil, row)
    row.inner:SetSize(self.width, 20)
    row.inner:EnableMouse(false)

    row.icon = row.inner:CreateTexture(nil, "ARTWORK")
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.icon:Hide()

    local defaultFont = ns.GetFontPath()
    local defaultOutline = ns.GetOutlineFlag()

    row.nameFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.nameFS:SetFont(defaultFont, 14, defaultOutline)
    row.nameFS:SetWordWrap(false)

    row.timerFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.timerFS:SetFont(defaultFont, 14, defaultOutline)
    row.timerFS:SetWordWrap(false)

    self.rows[idx] = row
    return row
end

function UpcomingCooldownQueue:GetFixedTimerSlotWidth(sampleFS, fontSig, fontSize)
    if self.timerWidthCacheFont == fontSig and self.timerWidthCachePx then
        return self.timerWidthCachePx
    end
    sampleFS:SetText("(15.0s)")
    local okW, w = pcall(sampleFS.GetStringWidth, sampleFS)
    local px = (okW and (not ns.IsSecret(w)) and type(w) == "number" and w > 0)
        and math.ceil(w + 2)
        or math.ceil(fontSize * 3.6)
    self.timerWidthCacheFont = fontSig
    self.timerWidthCachePx   = px
    return px
end

function UpcomingCooldownQueue:LayoutRow(row, item, fontPath, qFontSize, outlineFlag, shadow, align, showIcons, timerSlotW, baseR, baseG, baseB)
    ApplyFontCached(row.nameFS, "nameFontKey", row, fontPath, qFontSize, outlineFlag, shadow)
    ApplyFontCached(row.timerFS, "timerFontKey", row, fontPath, qFontSize, outlineFlag, shadow)

    local rem = item.rem or 0
    local roundedRem = math.floor(math.max(0, rem) * 10 + 0.5) / 10
    if row.lastRoundedRem ~= roundedRem then
        row.lastRoundedRem = roundedRem
        row.timerFS:SetText(string.format("(%.1fs)", roundedRem))
    end

    local displayName = item.name or "Ability"
    local nameChanged = (row.lastName ~= displayName)
    if nameChanged then
        row.nameFS:SetText(displayName)
        row.lastName = displayName
        row.cachedNameW = nil
    end

    local urgency = (rem < 1.5) and Clamp((1.5 - rem) / 1.5, 0, 1) or 0
    local nr = (baseR * 0.78 + 0.18) * (1 - urgency) + baseR * urgency
    local ng = (baseG * 0.78 + 0.18) * (1 - urgency) + baseG * urgency
    local nb = (baseB * 0.78 + 0.18) * (1 - urgency) + baseB * urgency
    row.nameFS:SetTextColor(nr, ng, nb, 0.78 + 0.20 * urgency)

    local tr = 0.84 * (1 - urgency) + 1.00 * urgency
    local tg = 0.89 * (1 - urgency) + 0.90 * urgency
    local tb = 0.94 * (1 - urgency) + 0.55 * urgency
    row.timerFS:SetTextColor(tr, tg, tb, 0.88 + 0.12 * urgency)

    local hasIcon = showIcons and (not ns.IsSecret(item.icon)) and (item.icon ~= nil)
    local iconSize = hasIcon and math.max(12, math.floor(qFontSize * 1.0 + 0.5)) or 0
    local h = math.max(qFontSize + 4, iconSize)
    local gap = 5

    if hasIcon then
        if row.lastIcon ~= item.icon then
            row.icon:SetTexture(item.icon)
            row.lastIcon = item.icon
        end
        row.icon:SetSize(iconSize, iconSize)
        row.icon:Show()
    else
        row.lastIcon = nil
        row.icon:Hide()
    end

    local bgStyle = (ns.db and ns.db.cdBgStyle) or "GRADIENT"
    local bgAlpha = (ns.db and ns.db.cdBgAlpha) or 0
    local wantRowGrad = (bgStyle == "ROW_GRADIENT" and bgAlpha > 0.005)
    local bgStateMismatch = (wantRowGrad and ((not row.bgTex) or (not row.bgTex:IsShown())))
        or ((not wantRowGrad) and (row.bgTex ~= nil and row.bgTex:IsShown()))

    -- Compare tuple fields directly (zero per-tick string.format allocations!)
    if nameChanged
        or bgStateMismatch
        or row.lastAlign ~= align
        or row.lastHasIcon ~= hasIcon
        or row.lastIconSize ~= iconSize
        or row.lastFontSize ~= qFontSize
        or row.lastBgStyle ~= bgStyle
        or row.lastBgAlpha ~= bgAlpha then

        row.lastAlign    = align
        row.lastHasIcon  = hasIcon
        row.lastIconSize = iconSize
        row.lastFontSize = qFontSize
        row.lastBgStyle  = bgStyle
        row.lastBgAlpha  = bgAlpha

        local rowW = self.width
        row:SetSize(rowW, h)
        row.inner:ClearAllPoints()
        row.icon:ClearAllPoints()
        row.nameFS:ClearAllPoints()
        row.timerFS:ClearAllPoints()

        local nameW = row.cachedNameW
        if not nameW then
            local okW, w = pcall(row.nameFS.GetStringWidth, row.nameFS)
            nameW = (okW and (not ns.IsSecret(w)) and type(w) == "number" and w > 0) and w or (qFontSize * 6.0)
            row.cachedNameW = nameW
        end
        local totalW = nameW + gap + timerSlotW + (hasIcon and (iconSize + gap) or 0)
        ns.UI.ApplyRowVignette(row, align, math.min(rowW, totalW), h, bgStyle, bgAlpha)

        if align == "RIGHT" then
            row.inner:SetSize(rowW, h)
            row.inner:SetPoint("RIGHT", row, "RIGHT", 0, 0)
            row.timerFS:SetJustifyH("RIGHT")
            row.nameFS:SetJustifyH("RIGHT")
            if hasIcon then
                row.icon:SetPoint("RIGHT", row.inner, "RIGHT", 0, 0)
                row.timerFS:SetPoint("RIGHT", row.icon, "LEFT", -gap, 0)
            else
                row.timerFS:SetPoint("RIGHT", row.inner, "RIGHT", 0, 0)
            end
            row.nameFS:SetPoint("RIGHT", row.timerFS, "LEFT", -gap, 0)
        elseif align == "CENTER" then
            row.inner:SetSize(math.max(1, totalW), h)
            row.inner:SetPoint("CENTER", row, "CENTER", 0, 0)
            row.nameFS:SetJustifyH("LEFT")
            row.timerFS:SetJustifyH("LEFT")
            if hasIcon then
                row.icon:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
                row.nameFS:SetPoint("LEFT", row.icon, "RIGHT", gap, 0)
            else
                row.nameFS:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
            end
            row.timerFS:SetPoint("LEFT", row.nameFS, "RIGHT", gap, 0)
        else
            row.inner:SetSize(rowW, h)
            row.inner:SetPoint("LEFT", row, "LEFT", 0, 0)
            row.nameFS:SetJustifyH("LEFT")
            row.timerFS:SetJustifyH("LEFT")
            if hasIcon then
                row.icon:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
                row.nameFS:SetPoint("LEFT", row.icon, "RIGHT", gap, 0)
            else
                row.nameFS:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
            end
            row.timerFS:SetPoint("LEFT", row.nameFS, "RIGHT", gap, 0)
        end
    end

    row.rowHeight = h
    return h
end

function UpcomingCooldownQueue:Render(list, count)
    if (not self.frame) or (not ns.db) or count <= 0 then
        self:Hide()
        return
    end

    local db = ns.db
    local fontPath    = ns.GetFontPath()
    local outlineFlag = ns.GetOutlineFlag()
    local baseSize    = Clamp(db.cdFontSize or 16, 10, 28)
    local qFontSize   = math.max(10, math.floor(baseSize * 0.86 + 0.5))
    local fontSig     = fontPath .. ":" .. qFontSize .. ":" .. outlineFlag
    local align       = db.cdAlign or "CENTER"
    local showIcons   = (db.cdShowIcons ~= false)
    local spacing     = math.max(2, (db.lineSpacing or 4) - 1)
    local r, g, b     = GetCooldownColor()

    local firstRow = self:GetOrCreateRow(1)
    ApplyFontCached(firstRow.timerFS, "timerFontKey", firstRow, fontPath, qFontSize, outlineFlag, db.shadow)
    if self.timerWidthCacheFont ~= fontSig then
        firstRow.lastRoundedRem = nil
    end
    local timerSlotW = self:GetFixedTimerSlotWidth(firstRow.timerFS, fontSig, qFontSize)

    local yOff = 0
    for i = 1, count do
        local row = self:GetOrCreateRow(i)
        local h = self:LayoutRow(row, list[i], fontPath, qFontSize, outlineFlag, db.shadow, align, showIcons, timerSlotW, r, g, b)
        row:ClearAllPoints()
        row:SetPoint("TOP", self.frame, "TOP", 0, -yOff)
        row:Show()
        yOff = yOff + h + spacing
    end
    for i = count + 1, #self.rows do
        self.rows[i]:Hide()
    end

    self.frame:SetHeight(math.max(20, yOff))
    self.frame:Show()
end

--------------------------------------------------------------------------------
-- CooldownFeed — Scrolling `"<Ability> ready!"` View
--------------------------------------------------------------------------------
local CooldownFeedClass = ScrollingFeed:Subclass("CooldownFeed")
ns.CooldownFeedClass = CooldownFeedClass

function CooldownFeedClass:Init()
    ScrollingFeed.Init(self, {
        width        = CD_WIDTH,
        height       = CD_HEIGHT,
        featureKey   = "feeds",
        popDuration  = 0.16,
        fadeRatioCap = 0.38,
    })
    self.tracker       = ns.CooldownTracker
    self.upcomingQueue = UpcomingCooldownQueue:New(CD_WIDTH)
end

function CooldownFeedClass:IsActive()
    return ns.IsFeatureActive("feeds") and (ns.db == nil or ns.db.showCooldownFeed ~= false)
end

function CooldownFeedClass:GetSourceSummary()
    return self.tracker:GetSourceSummary()
end

function CooldownFeedClass:GetDirection()
    return (ns.db and ns.db.cdDirection) or "UP"
end

function CooldownFeedClass:GetScrollSpeed()
    return math.max(10, (ns.db and ns.db.cdScrollSpeed) or 44)
end

function CooldownFeedClass:GetFadeTime()
    return math.max(0.15, (ns.db and ns.db.cdFadeTime) or 0.60)
end

function CooldownFeedClass:GetBgAlpha()
    return (ns.db and ns.db.cdBgAlpha) or 0
end

function CooldownFeedClass:GetBgStyle()
    return (ns.db and ns.db.cdBgStyle) or "GRADIENT"
end

function CooldownFeedClass:HasSecondaryActiveContent()
    return (self.upcomingQueue and self.upcomingQueue:IsVisible()) == true
end

function CooldownFeedClass:GetExtraBackdropBottom()
    return (self.upcomingQueue and self.upcomingQueue:GetVisibleHeight()) or 0
end

function CooldownFeedClass:CreateRow()
    local row = self:CreateBaseRowFrame(240, 24)
    row.textFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.textFS:SetFont(ns.GetFontPath(), 16, ns.GetOutlineFlag())
    row.textFS:SetWordWrap(false)
    return row
end

function CooldownFeedClass:ResetRowFields(row)
    row.textFS:SetText("")
    row.rawIcon = nil
end

function CooldownFeedClass:LayoutRow(row)
    local db = ns.db
    local align = db.cdAlign or "CENTER"
    local gap = 6
    local hasIcon = row.hasIcon
    local iconSize = row.iconSize or 16
    local fontSize = row.fontSize or (db.cdFontSize or 16)
    local rowW = self.width
    local h = math.max(row.rowHeight or 20, hasIcon and iconSize or 0)

    row.icon:ClearAllPoints()
    row.textFS:ClearAllPoints()
    row.inner:ClearAllPoints()
    row:SetSize(rowW, h)

    local txtW = self:SafeStringWidth(row.textFS, fontSize * 8.0)
    local totalW = txtW + (hasIcon and (iconSize + gap) or 0)
    self:UpdateRowBackdrop(row, align, math.min(rowW, totalW), h)

    if align == "RIGHT" then
        row.inner:SetSize(rowW, h)
        row.inner:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        if hasIcon then
            row.icon:SetSize(iconSize, iconSize)
            row.icon:SetPoint("RIGHT", row.inner, "RIGHT", 0, 0)
            row.icon:Show()
            row.textFS:SetPoint("RIGHT", row.icon, "LEFT", -gap, 0)
        else
            row.icon:Hide()
            row.textFS:SetPoint("RIGHT", row.inner, "RIGHT", 0, 0)
        end
        return
    end

    if align == "CENTER" then
        row.inner:SetSize(math.max(1, totalW), h)
        row.inner:SetPoint("CENTER", row, "CENTER", 0, 0)
    else
        row.inner:SetSize(rowW, h)
        row.inner:SetPoint("LEFT", row, "LEFT", 0, 0)
    end

    if hasIcon then
        row.icon:SetSize(iconSize, iconSize)
        row.icon:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
        row.icon:Show()
        row.textFS:SetPoint("LEFT", row.icon, "RIGHT", gap, 0)
    else
        row.icon:Hide()
        row.textFS:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
    end
end

function CooldownFeedClass:OnReflowRow(row)
    local db = ns.db
    local fontSize = Clamp(db.cdFontSize or 16, 10, 28)
    local r, g, b = GetCooldownColor()
    ApplyFontCached(row.textFS, "textFontKey", row, ns.GetFontPath(), fontSize, ns.GetOutlineFlag(), db.shadow)
    row.textFS:SetTextColor(r, g, b, 1)
    row.fontSize = fontSize

    local showIcon = (db.cdShowIcons ~= false) and (row.rawIcon ~= nil)
    if showIcon then
        row.icon:SetTexture(row.rawIcon)
        row.hasIcon  = true
        row.iconSize = math.max(14, math.floor(fontSize * 1.05 + 0.5))
    else
        row.hasIcon  = false
        row.iconSize = 0
    end
    row.rowHeight = math.max(fontSize + 4, row.iconSize)
end

function CooldownFeedClass:PushReady(spellName, spellIcon)
    if not self.container or not ns.db or not self:IsActive() then return end
    local db = ns.db
    self:EnforceMaxEntries(10)

    local row = self:AcquireRow()
    row.rawIcon  = (not ns.IsSecret(spellIcon)) and spellIcon or nil
    row.popScale = 1.16
    row.elapsed  = 0
    row.offset   = 0

    self:OnReflowRow(row)
    row.textFS:SetText((ns.SafeString(spellName) or "Ability") .. " ready!")
    self:SpawnPreparedRow(row)

    if db.cdPlaySound and PlaySound then
        local kit = (SOUNDKIT and (SOUNDKIT.UI_BONUS_LOOT_ROLL_END or SOUNDKIT.IG_QUEST_LIST_COMPLETE)) or ns.SOUND_PROC_READY
        pcall(PlaySound, kit, "SFX")
    end
end

function CooldownFeedClass:UpdateUpcomingView(now)
    if not self.upcomingQueue.frame or not self:IsActive() then
        self.upcomingQueue:Hide()
        self:SyncContainerBackdrop()
        return
    end
    local list, count = self.tracker:CollectUpcomingEntries(now or GetTime(), MAX_UPCOMING_ROWS)
    self.upcomingQueue:Render(list, count)
    self:SyncContainerBackdrop()
end

function CooldownFeedClass:RefreshUpcoming()
    self.upcomingQueue:InvalidateLayout()
    self:UpdateUpcomingView(GetTime())
end

function CooldownFeedClass:ReflowActive()
    if not ns.db then return end
    self:ReflowActiveRows()
    self:RefreshUpcoming()
end

function CooldownFeedClass:CancelTestTimers()
    local hadActive = ScrollingFeed.CancelTestTimers(self)
    if self.tracker:ClearTestUpcoming() then
        hadActive = true
    end
    return hadActive
end

function CooldownFeedClass:ApplyLayout()
    if not self.overlay or not ns.db then return end
    local db = ns.db
    local activeFeat = ns.IsFeatureActive("feeds")
    local unlocked = self:IsUnlocked()

    self._lastBgStyle = nil
    self.overlay:ApplyPosition(self.width, self.height)
    self.tracker:SyncActiveState()

    if not self:IsActive() then
        self:CancelTestTimers()
        self:ClearActiveRows()
        self.upcomingQueue:Hide()
    end

    if activeFeat and (db.showCooldownFeed ~= false or unlocked) then
        self.container:Show()
    else
        self:SetUnlocked(false)
        self.container:Hide()
    end

    self:ReflowActive()
    self:SyncContainerBackdrop()
end

function CooldownFeedClass:OnSourceChanged()
    self.tracker:OnSourceChanged()
end

function CooldownFeedClass:RunTestBurst()
    if not self:IsActive() then return end
    self:CancelTestTimers()
    if self:IsUnlocked() then
        self:SetUnlocked(false)
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
    end

    local picks = self.tracker:CollectSampleAbilities(3)
    if ns.db and ns.db.cdShowUpcoming then
        self.tracker:StartTestUpcoming(picks, ns.db.cdUpcomingLeadTime or 5)
    else
        local delays = { 0.00, 0.55, 1.15 }
        local feed = self
        for i = 1, 3 do
            local p = picks[i]
            self:ScheduleTestTimer(delays[i], function()
                feed:PushReady(p.name, p.icon)
            end)
        end
    end
end

function CooldownFeedClass:Bootstrap()
    self:InitOverlay({
        key             = "cooldown",
        featureKey      = "feeds",
        frameName       = "CombeeCooldownFeedFrame",
        hasBg           = true,
        guideText       = "Cooldown Feed\n|cff9cd8ffDrag to move  •  Right-click to lock|r",
        fillColor       = { 0.12, 0.24, 0.42 },
        fillAlpha       = 0.26,
        borderColor     = { 0.45, 0.85, 1.00 },
        borderAlpha     = 0.85,
        textColor       = { 0.88, 0.96, 1.00, 0.96 },
        lockMsg         = "Cooldown Feed position locked.",
        dbKeys          = { point = "cdPoint", relPoint = "cdRelPoint", x = "cdX", y = "cdY" },
        onUnlockChanged = function() self:ApplyLayout() end,
        onResetPosition = function() self:ApplyLayout() end,
    })

    self.upcomingQueue:Attach(self.container)

    local feed = self
    self.tracker:SetCallbacks(
        function(spellName, spellIcon)
            feed:PushReady(spellName, spellIcon)
        end,
        function(now)
            feed:UpdateUpcomingView(now)
        end
    )
    self.tracker:Bootstrap()
    self:ApplyLayout()
end

--------------------------------------------------------------------------------
-- CombatController Lifecycle Forwarding
--------------------------------------------------------------------------------
function CooldownFeedClass:OnPlayerSpellSucceeded(sid, now)
    self.tracker:OnPlayerSpellSucceeded(sid, now)
end

function CooldownFeedClass:OnSpellUsableChanged()
    self.tracker:OnSpellUsableChanged()
end

function CooldownFeedClass:OnSpellGlowShow(sid)
    self.tracker:OnSpellGlowShow(sid)
end

function CooldownFeedClass:OnPlayerTalentsChanged()
    self.tracker:OnPlayerTalentsChanged()
end

function CooldownFeedClass:OnCombatStart()
    self:CancelTestTimers()
    self.tracker:OnCombatStart()
end

function CooldownFeedClass:OnCombatResume()
    self.tracker:OnCombatResume()
end

function CooldownFeedClass:OnCombatEnd()
    self.tracker:OnCombatEnd()
end

function CooldownFeedClass:SetFeatureActive(activeFlag)
    ScrollingFeed.SetFeatureActive(self, activeFlag)
    if not activeFlag then
        self.tracker:SyncActiveState()
        self.upcomingQueue:Hide()
    end
end

local CooldownFeed = CooldownFeedClass:New()
ns.CooldownFeed = CooldownFeed
