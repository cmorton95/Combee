local ADDON, ns = ...

local DotFeed = {}
ns.DotFeed = DotFeed

local FormatNumber = ns.FormatNumber
local ApplyFontCached = ns.UI.ApplyFontCached

local MAX_LIVE_DOTS = 8

local dotContainer
local overlay
local rows = {}      -- ordered array of active DoT row frames
local rowByKey = {}  -- [key] = row
local pool = {}
local dotUpdating = false

local function CreateDotRow()
    local row = CreateFrame("Frame", nil, dotContainer)
    row:SetSize(180, 22)
    row:EnableMouse(false)
    row:Hide()

    row.inner = CreateFrame("Frame", nil, row)
    row.inner:SetSize(180, 22)
    row.inner:EnableMouse(false)

    local defaultFont = ns.GetFontPath()
    local defaultOutline = ns.GetOutlineFlag()

    row.valueFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.valueFS:SetFont(defaultFont, 16, defaultOutline)
    row.valueFS:SetWordWrap(false)

    row.countFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.countFS:SetFont(defaultFont, 13, defaultOutline)
    row.countFS:SetWordWrap(false)
    row.countFS:Hide()

    row.icon = row.inner:CreateTexture(nil, "ARTWORK")
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.icon:Hide()

    row.labelFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.labelFS:SetFont(defaultFont, 13, defaultOutline)
    row.labelFS:SetWordWrap(false)
    row.labelFS:Hide()

    row.accumulated = 0
    row.ticks = 0
    row.isFinalized = false
    row.showTickMultiplier = false
    row.pulseElapsed = 1
    row.lastTick = 0
    row.curAlpha = 1
    row.curScale = 1

    return row
end

local function AcquireDotRow()
    local row = table.remove(pool)
    if not row then
        row = CreateDotRow()
    end
    return row
end

local function ReleaseDotRow(row)
    row:Hide()
    row:SetAlpha(1)
    row:SetScale(1)
    row.curAlpha = 1
    row.curScale = 1
    row.icon:SetTexture(nil)
    row.icon:Hide()
    row.countFS:Hide()
    row.labelFS:Hide()
    row.valueFS:SetText("")
    row.countFS:SetText("")
    row.labelFS:SetText("")
    row.key = nil
    row.dotName = nil
    row.dotIcon = nil
    row.color = nil
    row.accumulated = 0
    row.ticks = 0
    row.isFinalized = false
    row.showTickMultiplier = false
    row.pulseElapsed = 1
    row.lastTick = 0
    pool[#pool + 1] = row
end

local function LayoutDotRow(row)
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

    local col = row.color or (db.colors and db.colors.dot) or ns.DEFAULTS.colors.dot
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
    local showText = (sourceStyle == "TEXT") and row.dotName and row.dotName ~= ""
    local showIcon = (sourceStyle == "ICON") and not ns.IsSecret(row.dotIcon) and row.dotIcon ~= nil

    if showIcon then
        row.icon:SetTexture(row.dotIcon)
        row.icon:SetSize(iconSize, iconSize)
        row.icon:Show()
    else
        row.icon:Hide()
    end

    if showText then
        row.labelFS:SetText(row.dotName)
        row.labelFS:Show()
    else
        row.labelFS:SetText("")
        row.labelFS:Hide()
    end

    local gap = 5
    local h = math.max(baseSize + 4, showIcon and iconSize or 0)
    local rowW = dotContainer:GetWidth()
    row.rowHeight = h
    row:SetSize(rowW, h)
    row.inner:ClearAllPoints()
    row.valueFS:ClearAllPoints()
    row.countFS:ClearAllPoints()
    row.icon:ClearAllPoints()
    row.labelFS:ClearAllPoints()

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
        local totalW = row.valueFS:GetStringWidth() or 0
        if showIcon then totalW = totalW + iconSize + gap end
        if showCount then totalW = totalW + (row.countFS:GetStringWidth() or 0) + 3 end
        if showText then totalW = totalW + (row.labelFS:GetStringWidth() or 0) + gap end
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

local function ReflowDotRows()
    if not dotContainer or not ns.db then return end
    local db = ns.db
    local spacing = math.max(2, db.lineSpacing or 4)
    local dir = db.dotDirection or "UP"
    local offset = 0

    for i = 1, #rows do
        local row = rows[i]
        row:ClearAllPoints()
        if dir == "DOWN" then
            row:SetPoint("TOP", dotContainer, "TOP", 0, -offset)
        else
            row:SetPoint("BOTTOM", dotContainer, "BOTTOM", 0, offset)
        end
        offset = offset + (row.rowHeight or 20) + spacing
    end
end

local function StopDotUpdatingIfIdle()
    if dotUpdating and #rows == 0 and dotContainer then
        dotUpdating = false
        dotContainer:SetScript("OnUpdate", nil)
    end
end

local function OnDotUpdate(_, dt)
    if #rows == 0 then
        StopDotUpdatingIfIdle()
        return
    end

    local db = ns.db
    local now = GetTime()
    local holdTime = ns.IsCombatActive() and math.max(2.0, (db and db.dotHoldTime) or 6.5) or 3.0
    local fadeDuration = 0.65
    local changed = false

    local i = 1
    while i <= #rows do
        local row = rows[i]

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
            table.remove(rows, i)
            if row.key then rowByKey[row.key] = nil end
            ReleaseDotRow(row)
            changed = true
        elseif idle > holdTime then
            local alpha = math.max(0, 1 - ((idle - holdTime) / fadeDuration))
            row:SetAlpha(alpha)
            row.curAlpha = alpha
            i = i + 1
        else
            if row.curAlpha ~= 1 then
                row:SetAlpha(1)
                row.curAlpha = 1
            end
            i = i + 1
        end
    end

    if changed then
        ReflowDotRows()
    end
    StopDotUpdatingIfIdle()
end

local function EnsureDotUpdating()
    if not dotUpdating and dotContainer and #rows > 0 then
        dotUpdating = true
        dotContainer:SetScript("OnUpdate", OnDotUpdate)
    end
end

local function GetOrCreateDotRow(key, name, icon, schoolMask)
    local db = ns.db
    local row = rowByKey[key]
    local isNew = false

    if not row then
        if #rows >= MAX_LIVE_DOTS then
            local oldest = table.remove(rows, 1)
            if oldest.key then rowByKey[oldest.key] = nil end
            ReleaseDotRow(oldest)
        end
        row = AcquireDotRow()
        row.key = key
        rowByKey[key] = row
        rows[#rows + 1] = row
        isNew = true
    end

    row.dotName = name or row.dotName or "DoT"
    if not ns.IsSecret(icon) and icon ~= nil then
        row.dotIcon = icon
    end
    local mask = ns.SafeNumber(schoolMask)
    if db.colorBySchool and mask and mask > 1 then
        row.color = ns.GetSchoolColor(mask)
    else
        row.color = (db.colors and db.colors.dot) or ns.DEFAULTS.colors.dot
    end

    return row, isNew
end

function DotFeed:Init()
    overlay = ns.UI.CreateMovableOverlay({
        key = "dot",
        featureKey = "feeds",
        frameName = "CombeeDotFrame",
        guideText = "DoT Feed\n|cff99aa88Drag to move  •  Right-click to lock|r",
        fillColor = { 0.24, 0.44, 0.14 },
        fillAlpha = 0.24,
        borderColor = { 0.72, 0.95, 0.45 },
        borderAlpha = 0.80,
        textColor = { 0.88, 0.98, 0.78, 0.95 },
        lockMsg = "DoT feed locked.",
        dbKeys = { point = "dotPoint", relPoint = "dotRelPoint", x = "dotX", y = "dotY" },
        onUnlockChanged = function() self:ApplyLayout() end,
        onResetPosition = function() self:ApplyLayout() end,
    })
    dotContainer = overlay.frame
    self:ApplyLayout()
end

function DotFeed:ClearAll()
    for i = #rows, 1, -1 do
        local r = table.remove(rows, i)
        if r.key then rowByKey[r.key] = nil end
        ReleaseDotRow(r)
    end
    StopDotUpdatingIfIdle()
end

function DotFeed:ApplyLayout()
    if not overlay or not ns.db then return end
    local db = ns.db
    local unlocked = overlay:IsUnlocked()
    local activeFeat = ns.IsFeatureActive("feeds")

    overlay:ApplyPosition(176, 180, db.dotBgAlpha or 0)

    if not db.showDotFeed or not activeFeat then
        self:ClearAll()
    end

    if (db.showDotFeed or unlocked) and activeFeat then
        dotContainer:Show()
    else
        dotContainer:Hide()
    end

    for _, row in ipairs(rows) do
        LayoutDotRow(row)
    end
    ReflowDotRows()
end

function DotFeed:ResetPosition()
    if overlay then overlay:ResetPosition() end
end

function DotFeed:SetUnlocked(unlocked)
    if overlay then overlay:SetUnlocked(unlocked) end
end

function DotFeed:OnCombatEnd()
    -- Smooth out post-combat hold transition so rows idle for 3.0-6.5s fade gracefully instead of 1-frame snapping
    if #rows > 0 then
        local now = GetTime()
        for i = 1, #rows do
            local r = rows[i]
            if r.lastTick and (now - r.lastTick) > 3.0 then
                r.lastTick = now - 3.0
            end
        end
    end
end

function DotFeed:RecordTick(key, name, icon, tickAmount, schoolMask, forceTickCounter)
    if not dotContainer or not ns.db or not ns.db.showDotFeed or not ns.IsFeatureActive("feeds") then return end
    local safeKey = ns.SafeString(key)
    if not safeKey or (not ns.IsSecret(tickAmount) and tickAmount == nil) then return end

    local secret = ns.IsSecret(tickAmount)
    local num = nil
    if not secret then
        num = ns.SafeNumber(tickAmount)
        if not num or num <= 0 then return end
    end

    local row, isNew = GetOrCreateDotRow(safeKey, ns.SafeString(name), icon, schoolMask)

    if row.isFinalized then
        row.accumulated = 0
        row.ticks = 0
        row.isFinalized = false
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

    LayoutDotRow(row)

    row.lastTick = GetTime()
    row.pulseElapsed = 0
    row.curAlpha = 1
    row:SetAlpha(1)
    row:Show()

    if isNew then
        ReflowDotRows()
    end
    EnsureDotUpdating()
end

function DotFeed:FinalizeTotal(key, name, icon, exactTotal, schoolMask)
    if not dotContainer or not ns.db or not ns.db.showDotFeed or not ns.IsFeatureActive("feeds") then return end
    local safeKey = ns.SafeString(key)
    local num = ns.SafeNumber(exactTotal)
    if not safeKey or not num or num <= 0 then return end

    local row, isNew = GetOrCreateDotRow(safeKey, ns.SafeString(name), icon, schoolMask)
    row.isFinalized = true
    row.showTickMultiplier = false
    row.accumulated = num

    row.valueFS:SetText(FormatNumber(num))
    LayoutDotRow(row)

    row.lastTick = GetTime()
    row.pulseElapsed = 0
    row.curAlpha = 1
    row:SetAlpha(1)
    row:Show()

    if isNew then
        ReflowDotRows()
    end
    EnsureDotUpdating()
end

function DotFeed:OnCombatEvent(event)
    if not event or not ns.db or not ns.db.showDotFeed then return end
    local desc = event:DescribeFeed()
    if desc and desc.feed == "DOT" then
        self:RecordTick(desc.key, desc.spellName, desc.icon, desc.amount, desc.school)
    end
end

function DotFeed:OnCombatFinalized(report)
    if not report or not report.hasLocalActivity or not ns.db or not ns.db.showDotFeed then
        return
    end
    for _, entry in ipairs(report.entries or {}) do
        if entry.isDot then
            self:FinalizeTotal(entry.name, entry.name, entry.icon, entry.total, entry.school)
        end
    end
end

function DotFeed:SetFeatureActive(activeFlag)
    if not activeFlag then
        self:SetUnlocked(false)
    else
        self:ApplyLayout()
    end
end
