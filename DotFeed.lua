local ADDON, ns = ...

--------------------------------------------------------------------------------
-- DotFeed — Stacked Keyed Periodic Tick & Post-Combat Exact Total Feed
--
-- Inherits MovableOverlay, row object pooling, and `OnUpdate` loop lifecycle
-- from `ns.FeedBase`, adding keyed in-place accumulation (`rowByKey`), tick
-- pulse scaling, and combat-aware idle hold/fade out.
--------------------------------------------------------------------------------

local FormatNumber    = ns.FormatNumber
local ApplyFontCached = ns.UI.ApplyFontCached
local FeedBase        = ns.FeedBase

local DOT_WIDTH     = 176
local DOT_HEIGHT    = 180
local MAX_LIVE_DOTS = 8

local DotFeedClass = FeedBase:Subclass("DotFeed")
ns.DotFeedClass = DotFeedClass

function DotFeedClass:Init()
    FeedBase.Init(self, {
        width      = DOT_WIDTH,
        height     = DOT_HEIGHT,
        featureKey = "feeds",
    })
    self.rowByKey = {} -- [key] = row
end

--------------------------------------------------------------------------------
-- Row Factory, Cleanup & Alignment
--------------------------------------------------------------------------------
function DotFeedClass:CreateRow()
    local row = self:CreateBaseRowFrame(self.width, 22)
    local defaultFont = ns.GetFontPath()
    local defaultOutline = ns.GetOutlineFlag()

    row.valueFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.valueFS:SetFont(defaultFont, 16, defaultOutline)
    row.valueFS:SetWordWrap(false)

    row.countFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.countFS:SetFont(defaultFont, 13, defaultOutline)
    row.countFS:SetWordWrap(false)
    row.countFS:Hide()

    row.labelFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.labelFS:SetFont(defaultFont, 13, defaultOutline)
    row.labelFS:SetWordWrap(false)
    row.labelFS:Hide()

    self:ResetRowFields(row)
    return row
end

function DotFeedClass:ResetRowFields(row)
    row.curAlpha           = 1
    row.curScale           = 1
    row.countFS:Hide()
    row.labelFS:Hide()
    row.valueFS:SetText("")
    row.countFS:SetText("")
    row.labelFS:SetText("")
    row.key                = nil
    row.dotName            = nil
    row.dotIcon            = nil
    row.schoolMask         = nil
    row.color              = nil
    row.accumulated        = 0
    row.ticks              = 0
    row.manaSpent          = 0
    row.isFinalized        = false
    row.showTickMultiplier = false
    row.pulseElapsed       = 1
    row.lastTick           = 0
end

function DotFeedClass:ClearActiveRows()
    wipe(self.rowByKey)
    FeedBase.ClearActiveRows(self)
end

function DotFeedClass:ClearAll()
    self:ClearActiveRows()
end

function DotFeedClass:GetBgAlpha()
    return (ns.db and ns.db.dotBgAlpha) or 0
end

function DotFeedClass:GetBgStyle()
    return (ns.db and ns.db.dotBgStyle) or "GRADIENT"
end

function DotFeedClass:LayoutRow(row)
    if not self.container or not ns.db then return end
    local db = ns.db
    local align = db.dotAlign or "LEFT"
    local sourceStyle = db.damageSourceStyle or "ICON"
    local baseSize = math.max(10, math.floor((db.fontSize or 18) * 0.90 + 0.5))
    local subSize = math.max(9, math.floor(baseSize * 0.78 + 0.5))
    local fontPath = ns.GetFontPath()
    local outlineFlag = ns.GetOutlineFlag()

    ApplyFontCached(row.valueFS, "vFont", row, fontPath, baseSize, outlineFlag, db.shadow)
    ApplyFontCached(row.countFS, "cFont", row, fontPath, subSize, outlineFlag, db.shadow)
    ApplyFontCached(row.labelFS, "lFont", row, fontPath, subSize, outlineFlag, db.shadow)

    local defaultDotCol = (db.colors and db.colors.dot) or ns.DEFAULTS.colors.dot
    local col = row.color or defaultDotCol
    row.valueFS:SetTextColor(col[1], col[2], col[3], 1)
    row.countFS:SetTextColor(0.86, 0.90, 0.94, 0.92)
    row.labelFS:SetTextColor(0.88, 0.90, 0.93, 0.88)

    local showCount = (not row.isFinalized) and (row.ticks or 0) >= 2 and (row.showTickMultiplier == true)
    if showCount then
        row.countFS:SetText("x" .. row.ticks)
        row.countFS:Show()
    else
        row.countFS:SetText("")
        row.countFS:Hide()
    end

    local iconSize = math.max(12, math.floor(baseSize * 0.95 + 0.5))
    local showName = (sourceStyle == "TEXT") and row.dotName and row.dotName ~= ""
    local showIcon = (sourceStyle == "ICON") and not ns.IsSecret(row.dotIcon) and row.dotIcon ~= nil

    local labelText = showName and row.dotName or nil
    if db.dotShowManaCost == true and row.manaSpent and row.manaSpent > 0 then
        local manaTag = "|cff7fc8ff(-" .. (FormatNumber(row.manaSpent) or tostring(row.manaSpent)) .. " MP)|r"
        if labelText and labelText ~= "" then
            labelText = labelText .. " " .. manaTag
        else
            labelText = manaTag
        end
    end
    local showText = (labelText ~= nil and labelText ~= "")

    if showIcon then
        row.icon:SetTexture(row.dotIcon)
        row.icon:SetSize(iconSize, iconSize)
        row.icon:Show()
    else
        row.icon:Hide()
    end

    if showText then
        row.labelFS:SetText(labelText)
        row.labelFS:Show()
    else
        row.labelFS:SetText("")
        row.labelFS:Hide()
    end

    local gap = 5
    local h = math.max(baseSize + 4, showIcon and iconSize or 0)
    local cw = self.container:GetWidth()
    local rowW = (cw and cw > 0) and cw or self.width
    row.rowHeight = h
    row:SetSize(rowW, h)
    row.inner:ClearAllPoints()
    row.valueFS:ClearAllPoints()
    row.countFS:ClearAllPoints()
    row.icon:ClearAllPoints()
    row.labelFS:ClearAllPoints()

    local rawValW = self:SafeStringWidth(row.valueFS, baseSize * 2.5)
    local totalW = (rawValW > 0) and rawValW or (baseSize * 2.5)
    if showIcon then totalW = totalW + iconSize + gap end
    if showCount then totalW = totalW + self:SafeStringWidth(row.countFS, subSize * 1.6) + 3 end
    if showText then totalW = totalW + self:SafeStringWidth(row.labelFS, 0) + gap end

    self:UpdateRowBackdrop(row, align, math.min(rowW, totalW), h)

    if align == "RIGHT" then
        row.inner:SetSize(rowW, h)
        row.inner:SetPoint("RIGHT", row, "RIGHT", 0, 0)

        local prev = nil
        if showIcon then
            row.icon:SetPoint("RIGHT", row.inner, "RIGHT", 0, 0)
            prev = row.icon
        end

        if showCount then
            if prev then
                row.countFS:SetPoint("RIGHT", prev, "LEFT", -gap, -1)
            else
                row.countFS:SetPoint("RIGHT", row.inner, "RIGHT", 0, -1)
            end
            row.valueFS:SetPoint("RIGHT", row.countFS, "LEFT", -3, 1)
            prev = row.valueFS
        else
            if prev then
                row.valueFS:SetPoint("RIGHT", prev, "LEFT", -gap, 0)
            else
                row.valueFS:SetPoint("RIGHT", row.inner, "RIGHT", 0, 0)
            end
            prev = row.valueFS
        end

        if showText then
            row.labelFS:SetPoint("RIGHT", prev, "LEFT", -gap, 0)
        end
    elseif align == "CENTER" then
        row.inner:SetSize(math.max(10, totalW), h)
        row.inner:SetPoint("CENTER", row, "CENTER", 0, 0)

        local prev = nil
        if showIcon then
            row.icon:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
            prev = row.icon
        end
        if prev then
            row.valueFS:SetPoint("LEFT", prev, "RIGHT", gap, 0)
        else
            row.valueFS:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
        end
        prev = row.valueFS
        if showCount then
            row.countFS:SetPoint("LEFT", prev, "RIGHT", 3, -1)
            prev = row.countFS
        end
        if showText then
            row.labelFS:SetPoint("LEFT", prev, "RIGHT", gap, 0)
        end
    else
        row.inner:SetSize(rowW, h)
        row.inner:SetPoint("LEFT", row, "LEFT", 0, 0)

        local prev = nil
        if showIcon then
            row.icon:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
            prev = row.icon
        end

        if prev then
            row.valueFS:SetPoint("LEFT", prev, "RIGHT", gap, 0)
        else
            row.valueFS:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
        end
        prev = row.valueFS

        if showCount then
            row.countFS:SetPoint("LEFT", prev, "RIGHT", 3, -1)
            prev = row.countFS
        end

        if showText then
            row.labelFS:SetPoint("LEFT", prev, "RIGHT", gap, 0)
        end
    end
end

function DotFeedClass:ReflowStackedRows()
    if not self.container or not ns.db then return end
    local db = ns.db
    local spacing = math.max(2, db.lineSpacing or 4)
    local dir = db.dotDirection or "UP"
    local offset = 0

    for i = 1, #self.activeRows do
        local row = self.activeRows[i]
        row:ClearAllPoints()
        if dir == "DOWN" then
            row:SetPoint("TOP", self.container, "TOP", 0, -offset)
        else
            row:SetPoint("BOTTOM", self.container, "BOTTOM", 0, offset)
        end
        offset = offset + (row.rowHeight or 20) + spacing
    end
end

function DotFeedClass:ReflowActive()
    if not self.container or not ns.db then return end
    local defaultDotCol = (ns.db.colors and ns.db.colors.dot) or ns.DEFAULTS.colors.dot
    for i = 1, #self.activeRows do
        local r = self.activeRows[i]
        r.color = ns.ResolveSchoolColor(r.schoolMask, defaultDotCol)
        self:LayoutRow(r)
    end
    self:ReflowStackedRows()
end

--------------------------------------------------------------------------------
-- Keyed Row Acquisition & Idle Hold/Pulse `OnTick` Loop
--------------------------------------------------------------------------------
function DotFeedClass:GetOrCreateKeyedRow(key, name, icon, schoolMask)
    local db = ns.db
    local row = self.rowByKey[key]
    local isNew = false

    if not row then
        if #self.activeRows >= MAX_LIVE_DOTS then
            local oldest = table.remove(self.activeRows, 1)
            if oldest.key then self.rowByKey[oldest.key] = nil end
            self:ReleaseRow(oldest)
        end
        row = self:AcquireRow()
        row.key = key
        self.rowByKey[key] = row
        self.activeRows[#self.activeRows + 1] = row
        isNew = true
    end

    row.dotName = name or row.dotName or "DoT"
    if not ns.IsSecret(icon) and icon ~= nil then
        row.dotIcon = icon
    end
    row.schoolMask = ns.SafeNumber(schoolMask) or row.schoolMask
    row.color = ns.ResolveSchoolColor(row.schoolMask, (db.colors and db.colors.dot) or ns.DEFAULTS.colors.dot)

    return row, isNew
end

function DotFeedClass:OnTick(dt)
    if #self.activeRows == 0 then
        self:StopUpdating()
        return
    end

    local db = ns.db
    local now = GetTime()
    local holdTime = ns.IsCombatActive() and math.max(2.0, (db and db.dotHoldTime) or 6.5) or 3.0
    local fadeDuration = 0.65
    local changed = false

    local i = 1
    local peakAlpha = 0
    while i <= #self.activeRows do
        local row = self.activeRows[i]

        local pulse = row.pulseElapsed or 1
        if pulse < 0.16 then
            pulse = pulse + dt
            row.pulseElapsed = pulse
            local s = 1.16 - 0.16 * math.min(1, pulse / 0.16)
            row:SetScale(s)
            row.curScale = s
        elseif row.curScale ~= 1 then
            row:SetScale(1)
            row.curScale = 1
        end

        local idle = now - (row.lastTick or now)
        if idle > (holdTime + fadeDuration) then
            table.remove(self.activeRows, i)
            if row.key then self.rowByKey[row.key] = nil end
            self:ReleaseRow(row)
            changed = true
        elseif idle > holdTime then
            local alpha = math.max(0, 1 - ((idle - holdTime) / fadeDuration))
            row:SetAlpha(alpha)
            row.curAlpha = alpha
            if alpha > peakAlpha then peakAlpha = alpha end
            i = i + 1
        else
            if row.curAlpha ~= 1 then
                row:SetAlpha(1)
                row.curAlpha = 1
            end
            peakAlpha = 1
            i = i + 1
        end
    end

    if changed then
        self:ReflowStackedRows()
    end
    self:SyncContainerBackdrop(peakAlpha)
    self:StopUpdatingIfIdle()
end

--------------------------------------------------------------------------------
-- Overlay Bootstrap, Layout & CombatController Hooks
--------------------------------------------------------------------------------
function DotFeedClass:Bootstrap()
    self:InitOverlay({
        key             = "dot",
        featureKey      = "feeds",
        frameName       = "CombeeDotFrame",
        guideText       = "DoT Feed\n|cff99aa88Drag to move  •  Right-click to lock|r",
        fillColor       = { 0.24, 0.44, 0.14 },
        fillAlpha       = 0.24,
        borderColor     = { 0.72, 0.95, 0.45 },
        borderAlpha     = 0.80,
        textColor       = { 0.88, 0.98, 0.78, 0.95 },
        lockMsg         = "DoT feed locked.",
        dbKeys          = { point = "dotPoint", relPoint = "dotRelPoint", x = "dotX", y = "dotY" },
        onUnlockChanged = function() self:ApplyLayout() end,
        onResetPosition = function() self:ApplyLayout() end,
    })
    self:ApplyLayout()
end

function DotFeedClass:ApplyLayout()
    if not self.overlay or not ns.db then return end
    local db = ns.db
    local unlocked = self:IsUnlocked()
    local activeFeat = ns.IsFeatureActive("feeds")

    self._lastBgStyle = nil
    self.overlay:ApplyPosition(self.width, self.height)

    if (not db.showDotFeed) or (not activeFeat) then
        self:ClearActiveRows()
    end

    if (db.showDotFeed or unlocked) and activeFeat then
        self.container:Show()
    else
        self:SetUnlocked(false)
        self.container:Hide()
    end

    self:ReflowActive()
    self:SyncContainerBackdrop()
end

function DotFeedClass:OnCombatEnd()
    if #self.activeRows > 0 then
        local now = GetTime()
        for i = 1, #self.activeRows do
            local r = self.activeRows[i]
            if r.lastTick and (now - r.lastTick) > 3.0 then
                r.lastTick = now - 3.0
            end
        end
    end
end

function DotFeedClass:RecordTick(key, name, icon, tickAmount, schoolMask, forceTickCounter, manaCost)
    if not self.container or not ns.db or not ns.db.showDotFeed or not ns.IsFeatureActive("feeds") then return end
    local safeKey = ns.SafeString(key)
    if not safeKey or (not ns.IsSecret(tickAmount) and tickAmount == nil) then return end

    local secret = ns.IsSecret(tickAmount)
    local num = nil
    if not secret then
        num = ns.SafeNumber(tickAmount)
        if not num or num <= 0 then return end
    end

    local row, isNew = self:GetOrCreateKeyedRow(safeKey, ns.SafeString(name), icon, schoolMask)

    if row.isFinalized then
        row.accumulated = 0
        row.ticks = 0
        row.manaSpent = 0
        row.isFinalized = false
    end

    local mc = ns.SafeNumber(manaCost)
    if mc and mc > 0 then
        row.manaSpent = (row.manaSpent or 0) + mc
    end

    row.ticks = (row.ticks or 0) + 1

    if secret or forceTickCounter then
        row.showTickMultiplier = true
        row.valueFS:SetText(secret and tickAmount or FormatNumber(num))
    else
        row.showTickMultiplier = false
        row.accumulated = (row.accumulated or 0) + num
        row.valueFS:SetText(FormatNumber(row.accumulated))
    end

    self:LayoutRow(row)

    row.lastTick = GetTime()
    row.pulseElapsed = 0
    row.curAlpha = 1
    row:SetAlpha(1)
    row:Show()

    if isNew then
        self:ReflowStackedRows()
    end
    self:SyncContainerBackdrop(1)
    self:EnsureUpdating()
end

function DotFeedClass:FinalizeTotal(key, name, icon, exactTotal, schoolMask, totalManaSpent)
    if not self.container or not ns.db or not ns.db.showDotFeed or not ns.IsFeatureActive("feeds") then return end
    local safeKey = ns.SafeString(key)
    local num = ns.SafeNumber(exactTotal)
    if not safeKey or not num or num <= 0 then return end

    local row, isNew = self:GetOrCreateKeyedRow(safeKey, ns.SafeString(name), icon, schoolMask)
    row.isFinalized = true
    row.showTickMultiplier = false
    row.accumulated = num
    local mc = ns.SafeNumber(totalManaSpent)
    if mc and mc > 0 then
        row.manaSpent = mc
    end

    row.valueFS:SetText(FormatNumber(num))
    self:LayoutRow(row)

    row.lastTick = GetTime()
    row.pulseElapsed = 0
    row.curAlpha = 1
    row:SetAlpha(1)
    row:Show()

    if isNew then
        self:ReflowStackedRows()
    end
    self:SyncContainerBackdrop(1)
    self:EnsureUpdating()
end

function DotFeedClass:OnCombatEvent(event, _, sharedFeedDesc)
    if not event or not ns.db or not ns.db.showDotFeed then return end
    local desc = sharedFeedDesc or event:DescribeFeed()
    if desc and desc.feed == "DOT" then
        self:RecordTick(desc.key, desc.spellName, desc.icon, desc.amount, desc.school, nil, desc.manaCost)
    end
end

function DotFeedClass:OnCombatFinalized(report)
    if not report or not report.hasLocalActivity or not ns.db or not ns.db.showDotFeed then
        return
    end
    for _, entry in ipairs(report.entries or {}) do
        if entry.isDot then
            self:FinalizeTotal(entry.name, entry.name, entry.icon, entry.total, entry.school, entry.manaSpent)
        end
    end
end

local DotFeed = DotFeedClass:New()
ns.DotFeed = DotFeed
