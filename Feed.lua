local ADDON, ns = ...

local Feed = {}
ns.Feed = Feed

local FormatNumber = ns.FormatNumber
local ApplyFontCached = ns.UI.ApplyFontCached

local FEED_WIDTH  = 220
local FEED_HEIGHT = 220

local container
local overlay
local pool = {}
local active = {}
local isUpdating = false
local testTimers = {}

local function CreateRow()
    local row = CreateFrame("Frame", nil, container)
    row:SetSize(200, 24)
    row:EnableMouse(false)
    row:Hide()

    row.inner = CreateFrame("Frame", nil, row)
    row.inner:SetSize(200, 24)
    row.inner:EnableMouse(false)

    row.icon = row.inner:CreateTexture(nil, "ARTWORK")
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.icon:Hide()

    row.valueFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.valueFS:SetWordWrap(false)

    row.critFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.critFS:SetWordWrap(false)

    row.subFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.subFS:SetWordWrap(false)

    return row
end

local function AcquireRow()
    local row = table.remove(pool)
    if not row then
        row = CreateRow()
    end
    return row
end

local function ReleaseRow(row)
    row:Hide()
    row:SetAlpha(1)
    row:SetScale(1)
    row.icon:SetTexture(nil)
    row.icon:Hide()
    row.valueFS:SetText("")
    row.critFS:SetText("")
    row.critFS:Hide()
    row.subFS:SetText("")
    row.subFS:Hide()
    row.hasIcon = false
    row.hasCritMark = false
    row.hasSub = false
    row.popScale = 1
    row.elapsed = 0
    row.offset = 0
    pool[#pool + 1] = row
end

local function LayoutRow(row)
    local db = ns.db
    local align = db.align or "LEFT"
    local gap = 5
    local hasIcon = row.hasIcon
    local hasCritMark = row.hasCritMark
    local hasSub = row.hasSub
    local iconSize = row.iconSize or 16
    local finalSize = row.finalSize or (db.fontSize or 18)

    row.icon:ClearAllPoints()
    row.valueFS:ClearAllPoints()
    row.critFS:ClearAllPoints()
    row.subFS:ClearAllPoints()
    row.inner:ClearAllPoints()

    local h = math.max(row.rowHeight or 20, hasIcon and iconSize or 0)
    local rowW = FEED_WIDTH
    row:SetSize(rowW, h)

    if align == "RIGHT" then
        row.inner:SetSize(rowW, h)
        row.inner:SetPoint("RIGHT", row, "RIGHT", 0, 0)

        local prev = nil
        if hasIcon then
            row.icon:SetSize(iconSize, iconSize)
            row.icon:SetPoint("RIGHT", row.inner, "RIGHT", 0, 0)
            row.icon:Show()
            prev = row.icon
        else
            row.icon:Hide()
        end

        if hasCritMark then
            if prev then
                row.critFS:SetPoint("RIGHT", prev, "LEFT", -gap, 0)
            else
                row.critFS:SetPoint("RIGHT", row.inner, "RIGHT", 0, 0)
            end
            row.critFS:Show()
            row.valueFS:SetPoint("RIGHT", row.critFS, "LEFT", 0, 0)
            prev = row.valueFS
        else
            row.critFS:Hide()
            if prev then
                row.valueFS:SetPoint("RIGHT", prev, "LEFT", -gap, 0)
            else
                row.valueFS:SetPoint("RIGHT", row.inner, "RIGHT", 0, 0)
            end
            prev = row.valueFS
        end

        if hasSub then
            row.subFS:SetPoint("RIGHT", prev, "LEFT", -gap, 0)
            row.subFS:Show()
        else
            row.subFS:Hide()
        end
        return
    end

    if align == "CENTER" then
        local valW
        local okVW, w1 = pcall(row.valueFS.GetStringWidth, row.valueFS)
        if okVW and not ns.IsSecret(w1) and type(w1) == "number" then
            valW = w1
        else
            valW = finalSize * 3.0
        end

        local critW = 0
        if hasCritMark then
            local okCW, wc = pcall(row.critFS.GetStringWidth, row.critFS)
            if okCW and not ns.IsSecret(wc) and type(wc) == "number" then
                critW = wc
            else
                critW = finalSize * 0.5
            end
        end

        local subW = 0
        if hasSub then
            local okSW, w2 = pcall(row.subFS.GetStringWidth, row.subFS)
            if okSW and not ns.IsSecret(w2) and type(w2) == "number" then
                subW = w2
            end
        end

        local totalW = valW + critW
        if hasIcon then totalW = totalW + iconSize + gap end
        if hasSub and subW > 0 then totalW = totalW + subW + gap end

        row.inner:SetSize(math.max(totalW, 1), h)
        row.inner:SetPoint("CENTER", row, "CENTER", 0, 0)
    else
        row.inner:SetSize(rowW, h)
        row.inner:SetPoint("LEFT", row, "LEFT", 0, 0)
    end

    local prev = nil
    if hasIcon then
        row.icon:SetSize(iconSize, iconSize)
        row.icon:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
        row.icon:Show()
        prev = row.icon
    else
        row.icon:Hide()
    end

    if prev then
        row.valueFS:SetPoint("LEFT", prev, "RIGHT", gap, 0)
    else
        row.valueFS:SetPoint("LEFT", row.inner, "LEFT", 0, 0)
    end
    prev = row.valueFS

    if hasCritMark then
        row.critFS:SetPoint("LEFT", prev, "RIGHT", 0, 0)
        row.critFS:Show()
        prev = row.critFS
    else
        row.critFS:Hide()
    end

    if hasSub then
        row.subFS:SetPoint("LEFT", prev, "RIGHT", gap, 0)
        row.subFS:Show()
    else
        row.subFS:Hide()
    end
end

local function PositionRow(row)
    local db = ns.db
    row:ClearAllPoints()
    if db.direction == "DOWN" then
        row:SetPoint("TOP", container, "TOP", 0, -row.offset)
    else
        row:SetPoint("BOTTOM", container, "BOTTOM", 0, row.offset)
    end
end

local function PushOlderRows(minSpace)
    local required = minSpace
    local spacing = ns.db.lineSpacing or 4
    for i = #active, 1, -1 do
        local r = active[i]
        if r.offset < required then
            r.offset = required
            PositionRow(r)
        end
        required = r.offset + (r.rowHeight or 20) + spacing
    end
end

local function OnUpdate(_, dt)
    if #active == 0 then
        isUpdating = false
        container:SetScript("OnUpdate", nil)
        return
    end
    local db = ns.db
    local speed = math.max(10, db.scrollSpeed or 48)
    local maxTravel = math.max(40, FEED_HEIGHT - 10)
    local fadeTime = math.max(0.15, db.fadeTime or 0.55)
    local travelTime = maxTravel / speed
    local fadeStart = math.max(0.15, travelTime - fadeTime)
    local fadePx = math.min(maxTravel * 0.35, speed * fadeTime)

    local i = 1
    while i <= #active do
        local row = active[i]
        row.elapsed = row.elapsed + dt
        row.offset = row.offset + (speed * dt)

        if row.popScale and row.popScale > 1 then
            if row.elapsed < 0.14 then
                local t = row.elapsed / 0.14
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
            local remainingPx = maxTravel - row.offset
            if remainingPx < fadePx then
                alpha = math.min(alpha, math.max(0, remainingPx / math.max(1, fadePx)))
            end
        end

        if alpha <= 0.01 or row.offset >= maxTravel then
            table.remove(active, i)
            ReleaseRow(row)
        else
            row:SetAlpha(alpha)
            PositionRow(row)
            i = i + 1
        end
    end

    if #active == 0 then
        isUpdating = false
        container:SetScript("OnUpdate", nil)
    end
end

local function EnsureUpdating()
    if not isUpdating and container and #active > 0 then
        isUpdating = true
        container:SetScript("OnUpdate", OnUpdate)
    end
end

function Feed:Init()
    overlay = ns.UI.CreateMovableOverlay({
        key = "feed",
        featureKey = "feeds",
        frameName = "CombeeFeedFrame",
        guideText = "Damage Feed\n|cff99bbaaDrag to move  •  Right-click to lock|r",
        fillColor = { 0.10, 0.45, 0.42 },
        fillAlpha = 0.22,
        borderColor = { 0.25, 0.92, 0.85 },
        borderAlpha = 0.75,
        textColor = { 0.85, 0.98, 0.96, 0.95 },
        lockMsg = "Damage feed locked.",
        dbKeys = { point = "point", relPoint = "relativePoint", x = "x", y = "y" },
        onResetPosition = function() self:ApplyLayout() end,
    })
    container = overlay.frame
    self:ApplyLayout()
end

function Feed:ReflowActive()
    if not container or not ns.db then return end
    for i = 1, #active do
        LayoutRow(active[i])
        PositionRow(active[i])
    end
end

function Feed:ApplyLayout()
    if not overlay or not ns.db then return end
    local db = ns.db
    overlay:ApplyPosition(FEED_WIDTH, FEED_HEIGHT, db.bgAlpha or 0)
    if ns.IsFeatureActive("feeds") and db.showDamageFeed ~= false then
        container:Show()
    else
        self:SetUnlocked(false)
        for i = #active, 1, -1 do
            ReleaseRow(table.remove(active, i))
        end
        if isUpdating then
            isUpdating = false
            container:SetScript("OnUpdate", nil)
        end
        container:Hide()
    end
    self:ReflowActive()
end

function Feed:ResetPosition()
    if overlay then overlay:ResetPosition() end
end

function Feed:SetUnlocked(unlocked)
    if overlay then overlay:SetUnlocked(unlocked) end
end

-- Internal spawn routine: secret-value safe!
function Feed:PushEntry(mainValue, critMark, subText, color, subColor, icon, forceIcon, sizeScale, popScale)
    if not container or not ns.db or not ns.IsFeatureActive("feeds") or ns.db.showDamageFeed == false then return end
    local db = ns.db

    local maxEntries = db.maxEntries or 18
    while #active >= maxEntries do
        local oldest = table.remove(active, 1)
        ReleaseRow(oldest)
    end

    local row = AcquireRow()
    local fontPath = ns.GetFontPath()
    local outlineFlag = ns.GetOutlineFlag()
    local baseSize = db.fontSize or 18
    local finalSize = math.max(9, math.floor(baseSize * (sizeScale or 1) + 0.5))
    local subSize = math.max(9, math.floor(finalSize * 0.78 + 0.5))

    ApplyFontCached(row.valueFS, "vFont", row, fontPath, finalSize, outlineFlag, db.shadow)
    ApplyFontCached(row.critFS, "cFont", row, fontPath, finalSize, outlineFlag, db.shadow)
    ApplyFontCached(row.subFS, "sFont", row, fontPath, subSize, outlineFlag, db.shadow)

    local col = color or db.colors.damage
    row.valueFS:SetTextColor(col[1], col[2], col[3], 1)
    row.critFS:SetTextColor(col[1], col[2], col[3], 1)

    local sCol = subColor or col
    row.subFS:SetTextColor(sCol[1], sCol[2], sCol[3], 0.85)

    -- Pass mainValue straight to SetText so secret values render natively without Lua errors
    row.valueFS:SetText(mainValue)

    local hasCritMark = (critMark == true)
    row.critFS:SetText(hasCritMark and "!" or "")

    local safeSub = ns.SafeString(subText)
    local hasSub = (safeSub ~= nil and safeSub ~= "")
    row.subFS:SetText(hasSub and safeSub or "")

    -- Uniform icon width across normal hits, crits, misses, and procs so icons & numbers form clean columns
    local iconSize = math.max(12, math.floor(baseSize * 0.95 + 0.5))
    local allowIcon = forceIcon or db.showProcIcons
    local hasIcon = allowIcon and not ns.IsSecret(icon) and icon ~= nil
    if hasIcon then
        row.icon:SetTexture(icon)
    end

    row.hasIcon = hasIcon
    row.hasCritMark = hasCritMark
    row.hasSub = hasSub
    row.iconSize = iconSize
    row.finalSize = finalSize
    row.rowHeight = math.max(finalSize + 2, hasIcon and iconSize or 0)
    row.elapsed = 0
    row.offset = 0
    row.popScale = popScale or 1

    LayoutRow(row)
    PushOlderRows(row.rowHeight + (db.lineSpacing or 4))

    PositionRow(row)
    row:SetAlpha(0.05)
    row:Show()
    active[#active + 1] = row
    EnsureUpdating()
end

function Feed:PushDamage(amount, isCrit, schoolMask, sourceName, sourceIcon)
    if not ns.db or (not ns.IsSecret(amount) and amount == nil) then return end
    local db = ns.db
    local sourceStyle = db.damageSourceStyle or "ICON"

    local mainVal
    local critMark = false

    if ns.IsSecret(amount) then
        mainVal = amount
        critMark = isCrit and true or false
    else
        local num = ns.SafeNumber(amount)
        if not num or num <= 0 then return end
        local formatted = FormatNumber(num)
        mainVal = isCrit and (formatted .. "!") or formatted
    end

    local col
    if isCrit then
        col = db.colors.crit
    elseif db.colorBySchool and schoolMask then
        col = ns.GetSchoolColor(schoolMask)
    else
        col = db.colors.damage
    end

    local icon = (sourceStyle == "ICON") and sourceIcon or nil
    local subText = (sourceStyle == "TEXT") and sourceName or nil

    self:PushEntry(
        mainVal,
        critMark,
        subText,
        col,
        db.colors.damage,
        icon,
        sourceStyle == "ICON",
        isCrit and (db.critScale or 1.25) or 1,
        isCrit and 1.18 or 1
    )
end

function Feed:PushProc(label, icon, subText)
    if not ns.db or not label or label == "" then return end
    local db = ns.db

    self:PushEntry(
        label,
        false,
        subText,
        db.colors.proc,
        db.colors.damage,
        icon,
        false,
        db.procScale or 1.15,
        1.22
    )

    if db.playProcSound and PlaySound then
        local soundID = (SOUNDKIT and (SOUNDKIT.UI_POWER_AURA_GENERIC or SOUNDKIT.IG_QUEST_LIST_OPEN)) or 8959
        pcall(PlaySound, soundID, "Master")
    end
end

function Feed:PushMiss(missLabel, sourceName, sourceIcon)
    if not ns.db or not ns.db.showMisses then return end
    if not missLabel or missLabel == "" then return end

    local db = ns.db
    local sourceStyle = db.damageSourceStyle or "ICON"
    local icon = (sourceStyle == "ICON") and sourceIcon or nil
    local subText = (sourceStyle == "TEXT") and sourceName or nil

    self:PushEntry(
        missLabel,
        false,
        subText,
        db.colors.miss,
        db.colors.miss,
        icon,
        sourceStyle == "ICON",
        0.88,
        1
    )
end

function Feed:CancelTestTimers()
    local hadActive = (#testTimers > 0)
    for _, t in ipairs(testTimers) do
        if t and t.Cancel then t:Cancel() end
    end
    wipe(testTimers)
    if hadActive and ns.DotFeed and ns.DotFeed.ClearAll then
        ns.DotFeed:ClearAll()
    end
end

function Feed:RunTestBurst()
    if not ns.IsFeatureActive("feeds") then return end
    if ns.IsCombatActive() then
        ns.Print("Test preview disabled while in active combat.")
        return
    end

    self:CancelTestTimers()
    if ns.DotFeed and ns.DotFeed.ClearAll then
        ns.DotFeed:ClearAll()
    end

    local sample = ns.BuildSampleCombatPreview(false)
    local ic = sample.icons

    local samples = {
        { 0.00, function() Feed:PushDamage(118, false, 1, "Melee", ic.melee) end },
        { 0.25, function() if ns.DotFeed then ns.DotFeed:RecordTick("Serpent Sting", "Serpent Sting", ic.serpent, 131, 8, true) end end },
        { 0.35, function() Feed:PushDamage(247, true, 1, "Raptor Strike", ic.raptor) end },
        { 0.50, function() if sample.showPets then Feed:PushDamage(86, false, 1, "Pet: Claw", ic.pet) end end },
        { 0.65, function() Feed:PushProc("Thrash!", ic.thrash, "+1 Attack") end },
        { 0.80, function() if ns.DotFeed then ns.DotFeed:RecordTick("Immolation Trap", "Immolation Trap", ic.immo, 54, 4, true) end end },
        { 0.85, function() Feed:PushDamage(134, false, 1, "Melee", ic.melee) end },
        { 1.15, function() Feed:PushDamage(42, false, 4, "Fiery Weapon", ic.fiery) end },
        { 1.25, function() if ns.DotFeed then ns.DotFeed:RecordTick("Serpent Sting", "Serpent Sting", ic.serpent, 131, 8, true) end end },
        { 1.45, function() Feed:PushMiss("Dodge", "Off Hand", ic.offhand) end },
        { 1.65, function() Feed:PushProc("Mongoose Bite!", ic.mongoose) end },
        { 1.75, function() if ns.DotFeed then ns.DotFeed:RecordTick("Immolation Trap", "Immolation Trap", ic.immo, 54, 4, true) end end },
        { 2.00, function() Feed:PushDamage(312, true, 1, "Mongoose Bite", ic.mongoose) end },
        { 2.25, function() if ns.DotFeed then ns.DotFeed:RecordTick("Serpent Sting", "Serpent Sting", ic.serpent, 131, 8, true) end end },
        { 2.35, function() Feed:PushProc("Holy Strength!", ic.crusader) end },
        { 2.85, function()
            local endSample = ns.BuildSampleCombatPreview(true)
            if ns.DotFeed then
                ns.DotFeed:FinalizeTotal("Serpent Sting", "Serpent Sting", endSample.icons.serpent, 393, 8)
                ns.DotFeed:FinalizeTotal("Immolation Trap", "Immolation Trap", endSample.icons.immo, 108, 4)
            end
            if ns.IsFeatureActive("combatSummary") and ns.CombatSummary and ns.CombatSummary.Show then
                ns.CombatSummary:Show(
                    endSample.summaryEntries,
                    endSample.previewTotal,
                    endSample.procEntries,
                    endSample.buffEntries
                )
            end
        end },
    }

    for _, item in ipairs(samples) do
        if C_Timer and C_Timer.NewTimer then
            testTimers[#testTimers + 1] = C_Timer.NewTimer(item[1], item[2])
        elseif item[1] == 0 then
            item[2]()
        end
    end
end

function Feed:OnCombatStart()
    self:CancelTestTimers()
end

function Feed:OnCombatEvent(event)
    if not event or not ns.db or ns.db.showDamageFeed == false then return end
    local desc = event:DescribeFeed()
    if not desc then return end
    if desc.feed == "DAMAGE" then
        self:PushDamage(desc.amount, desc.isCrit, desc.school, desc.spellName, desc.icon)
    elseif desc.feed == "MISS" then
        self:PushMiss(desc.missType, desc.spellName, desc.icon)
    elseif desc.feed == "PROC" then
        self:PushProc(desc.text, desc.icon, desc.subText)
    end
end

function Feed:SetFeatureActive(activeFlag)
    if not activeFlag then
        self:CancelTestTimers()
        self:SetUnlocked(false)
        for i = #active, 1, -1 do
            ReleaseRow(table.remove(active, i))
        end
        if isUpdating and container then
            isUpdating = false
            container:SetScript("OnUpdate", nil)
        end
        if container then container:Hide() end
    else
        if container then
            container:Show()
            self:ApplyLayout()
        end
    end
end

ns.RegisterFeature({
    key = "feeds",
    order = 10,
    default = true,
    label = "Combat Feeds",
    summary = "Damage, DoT & Cooldown scrolling feeds.",
    description = "Independently movable scrolling Damage Feed, live DoT Feed, and Cooldown Ready Feed.",
    optionTabs = { "FEED" },
    modules = { "Feed", "DotFeed", "CooldownFeed" },
    services = { "tracker", "buffImpact", "timeline" },
    onInit = function()
        ns.ApplyBlizzardFCTSetting()
        if ns.Feed and ns.Feed.Init then ns.Feed:Init() end
        if ns.DotFeed and ns.DotFeed.Init then ns.DotFeed:Init() end
        if ns.CooldownFeed and ns.CooldownFeed.Init then ns.CooldownFeed:Init() end
        if ns.CombatController then
            if ns.Feed then
                ns.CombatController:RegisterModule({
                    key = "damageFeed",
                    featureKey = "feeds",
                    order = 20,
                    module = ns.Feed,
                })
            end
            if ns.DotFeed then
                ns.CombatController:RegisterModule({
                    key = "dotFeed",
                    featureKey = "feeds",
                    order = 25,
                    module = ns.DotFeed,
                })
            end
            if ns.CooldownFeed then
                ns.CombatController:RegisterModule({
                    key = "cooldownFeed",
                    featureKey = "feeds",
                    order = 28,
                    module = ns.CooldownFeed,
                })
            end
        end
    end,
    onSkipped = function()
        ns.RestoreBlizzardFCTIfSaved()
    end,
    onSetActive = function(activeFlag)
        ns.ApplyBlizzardFCTSetting()
        if ns.Feed and ns.Feed.SetFeatureActive then ns.Feed:SetFeatureActive(activeFlag) end
        if ns.DotFeed and ns.DotFeed.SetFeatureActive then ns.DotFeed:SetFeatureActive(activeFlag) end
        if ns.CooldownFeed and ns.CooldownFeed.SetFeatureActive then ns.CooldownFeed:SetFeatureActive(activeFlag) end
    end,
})
