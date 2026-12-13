local ADDON, ns = ...

--------------------------------------------------------------------------------
-- Feed (DamageFeed) — Continuous Velocity-Scrolled Damage, Miss & Proc Feed
--
-- Inherits MovableOverlay, row object pooling, `OnUpdate` velocity scroll & fade
-- physics, and test-timer lifecycle from `ns.ScrollingFeed`.
--------------------------------------------------------------------------------

local FormatNumber    = ns.FormatNumber
local ApplyFontCached = ns.UI.ApplyFontCached
local ScrollingFeed   = ns.ScrollingFeed

local FEED_WIDTH  = 220
local FEED_HEIGHT = 220

local DamageFeedClass = ScrollingFeed:Subclass("DamageFeed")
ns.DamageFeedClass = DamageFeedClass

function DamageFeedClass:Init()
    ScrollingFeed.Init(self, {
        width        = FEED_WIDTH,
        height       = FEED_HEIGHT,
        featureKey   = "feeds",
        popDuration  = 0.14,
        fadeRatioCap = 0.35,
    })
end

--------------------------------------------------------------------------------
-- Row Factory, Cleanup & Alignment Overrides
--------------------------------------------------------------------------------
function DamageFeedClass:CreateRow()
    local row = self:CreateBaseRowFrame(self.width, 24)
    local defaultFont = ns.GetFontPath()
    local defaultOutline = ns.GetOutlineFlag()

    row.valueFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.valueFS:SetFont(defaultFont, 18, defaultOutline)
    row.valueFS:SetWordWrap(false)

    row.critFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.critFS:SetFont(defaultFont, 18, defaultOutline)
    row.critFS:SetWordWrap(false)

    row.subFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.subFS:SetFont(defaultFont, 14, defaultOutline)
    row.subFS:SetWordWrap(false)

    return row
end

function DamageFeedClass:ResetRowFields(row)
    row.valueFS:SetText("")
    row.critFS:SetText("")
    row.critFS:Hide()
    row.subFS:SetText("")
    row.subFS:Hide()
    row.hasCritMark  = false
    row.hasSub       = false
    row.colorRole    = nil
    row.subColorRole = nil
    row.schoolMask   = nil
    row.sizeScale    = 1
    row.forceIcon    = false
    row.rawIcon      = nil
    row.baseSubText  = nil
    row.manaCost     = nil
end

local function ResolveRowRoleColor(role, schoolMask)
    local colors = (ns.db and ns.db.colors) or ns.DEFAULTS.colors
    if role == "crit" then
        return colors.crit or ns.DEFAULTS.colors.crit
    elseif role == "proc" then
        return colors.proc or ns.DEFAULTS.colors.proc
    elseif role == "miss" then
        return colors.miss or ns.DEFAULTS.colors.miss
    elseif role == "heal" then
        return colors.heal or ns.DEFAULTS.colors.heal
    elseif role == "school" then
        return ns.ResolveSchoolColor(schoolMask, colors.damage or ns.DEFAULTS.colors.damage)
    end
    return colors.damage or ns.DEFAULTS.colors.damage
end

function DamageFeedClass:OnReflowRow(row)
    local db = ns.db
    if not db then return end

    local fontPath = ns.GetFontPath()
    local outlineFlag = ns.GetOutlineFlag()
    local baseSize = db.fontSize or 18
    local scale = row.sizeScale or 1
    if row.colorRole == "crit" then
        scale = db.critScale or 1.25
    elseif row.colorRole == "proc" then
        scale = db.procScale or 1.15
    end

    local finalSize = math.max(9, math.floor(baseSize * scale + 0.5))
    local subSize = math.max(9, math.floor(finalSize * 0.78 + 0.5))

    ApplyFontCached(row.valueFS, "vFont", row, fontPath, finalSize, outlineFlag, db.shadow)
    ApplyFontCached(row.critFS, "cFont", row, fontPath, finalSize, outlineFlag, db.shadow)
    ApplyFontCached(row.subFS, "sFont", row, fontPath, subSize, outlineFlag, db.shadow)

    local col = ResolveRowRoleColor(row.colorRole, row.schoolMask)
    row.valueFS:SetTextColor(col[1], col[2], col[3], 1)
    row.critFS:SetTextColor(col[1], col[2], col[3], 1)

    local sCol = row.subColorRole and ResolveRowRoleColor(row.subColorRole, nil) or col
    row.subFS:SetTextColor(sCol[1], sCol[2], sCol[3], 0.85)

    local displaySub = row.baseSubText
    if db.feedShowManaCost == true and row.manaCost and row.manaCost > 0 then
        local manaTag = "|cff7fc8ff(-" .. (FormatNumber(row.manaCost) or tostring(row.manaCost)) .. " MP)|r"
        if displaySub and displaySub ~= "" then
            displaySub = displaySub .. " " .. manaTag
        else
            displaySub = manaTag
        end
    end
    row.hasSub = (displaySub ~= nil and displaySub ~= "")
    row.subFS:SetText(row.hasSub and displaySub or "")

    local iconSize = math.max(12, math.floor(baseSize * 0.95 + 0.5))
    local allowIcon = row.forceIcon or db.showProcIcons
    local hasIcon = allowIcon and (not ns.IsSecret(row.rawIcon)) and (row.rawIcon ~= nil)
    if hasIcon then
        row.icon:SetTexture(row.rawIcon)
    end

    row.hasIcon   = hasIcon
    row.iconSize  = iconSize
    row.finalSize = finalSize
    row.rowHeight = math.max(finalSize + 2, hasIcon and iconSize or 0)
end

function DamageFeedClass:GetBgAlpha()
    return (ns.db and ns.db.bgAlpha) or 0
end

function DamageFeedClass:GetBgStyle()
    return (ns.db and ns.db.bgStyle) or "GRADIENT"
end

function DamageFeedClass:LayoutRow(row)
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
    local rowW = self.width
    row:SetSize(rowW, h)

    local rawValW = self:SafeStringWidth(row.valueFS, finalSize * 2.6)
    local valW = (rawValW > 0) and rawValW or (finalSize * 2.6)
    local critW = hasCritMark and self:SafeStringWidth(row.critFS, finalSize * 0.5) or 0
    local subW = hasSub and self:SafeStringWidth(row.subFS, 0) or 0
    local totalW = valW + critW
    if hasIcon then totalW = totalW + iconSize + gap end
    if hasSub and subW > 0 then totalW = totalW + subW + gap end

    self:UpdateRowBackdrop(row, align, math.min(rowW, totalW), h)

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

--------------------------------------------------------------------------------
-- Overlay Bootstrap & Layout Lifecycle
--------------------------------------------------------------------------------
function DamageFeedClass:Bootstrap()
    self:InitOverlay({
        key             = "feed",
        featureKey      = "feeds",
        frameName       = "CombeeFeedFrame",
        guideText       = "Damage Feed\n|cff99bbaaDrag to move  •  Right-click to lock|r",
        fillColor       = { 0.10, 0.45, 0.42 },
        fillAlpha       = 0.22,
        borderColor     = { 0.25, 0.92, 0.85 },
        borderAlpha     = 0.75,
        textColor       = { 0.85, 0.98, 0.96, 0.95 },
        lockMsg         = "Damage feed locked.",
        dbKeys          = { point = "point", relPoint = "relativePoint", x = "x", y = "y" },
        onUnlockChanged = function() self:ApplyLayout() end,
        onResetPosition = function() self:ApplyLayout() end,
    })
    self:ApplyLayout()
end

function DamageFeedClass:ApplyLayout()
    if not self.overlay or not ns.db then return end
    local db = ns.db
    local activeFeat = ns.IsFeatureActive("feeds")
    local unlocked = self:IsUnlocked()

    self._lastBgStyle = nil
    self.overlay:ApplyPosition(self.width, self.height)

    if (not activeFeat) or db.showDamageFeed == false then
        self:ClearActiveRows()
    end

    if activeFeat and (db.showDamageFeed ~= false or unlocked) then
        self.container:Show()
    else
        self:SetUnlocked(false)
        self.container:Hide()
    end
    self:ReflowActive()
    self:SyncContainerBackdrop()
end

--------------------------------------------------------------------------------
-- Entry Spawning (Secret-Value Safe!)
--------------------------------------------------------------------------------
function DamageFeedClass:PushEntry(mainValue, critMark, subText, colorRole, schoolMask, subColorRole, icon, forceIcon, sizeScale, popScale, manaCost)
    if not self.container or not ns.db or not ns.IsFeatureActive("feeds") or ns.db.showDamageFeed == false then return end
    local db = ns.db

    self:EnforceMaxEntries(db.maxEntries or 18)

    local row = self:AcquireRow()
    row.colorRole    = colorRole
    row.schoolMask   = ns.SafeNumber(schoolMask)
    row.subColorRole = subColorRole
    row.sizeScale    = sizeScale or 1
    row.forceIcon    = (forceIcon == true)
    row.rawIcon      = (not ns.IsSecret(icon)) and icon or nil
    row.baseSubText  = ns.SafeString(subText)
    local mc         = ns.SafeNumber(manaCost)
    row.manaCost     = (mc and mc > 0) and mc or nil

    local hasCritMark = (critMark == true)
    row.hasCritMark = hasCritMark
    row.elapsed     = 0
    row.offset      = 0
    row.popScale    = popScale or 1

    -- Apply font, dynamic subText/mana tag & styling BEFORE SetText so FontString always has an active font
    self:OnReflowRow(row)

    -- Pass mainValue straight to SetText so secret values render natively without Lua errors
    row.valueFS:SetText(mainValue)
    row.critFS:SetText(hasCritMark and "!" or "")

    self:SpawnPreparedRow(row)
end

function DamageFeedClass:PushDamage(amount, isCrit, schoolMask, sourceName, sourceIcon, manaCost)
    if not ns.db or (not ns.IsSecret(amount) and amount == nil) then return end
    local db = ns.db
    local sourceStyle = db.damageSourceStyle or "ICON"
    local crit = ns.SafeBool(isCrit)

    local mainVal
    local critMark = false

    if ns.IsSecret(amount) then
        mainVal = amount
        critMark = crit
    else
        local num = ns.SafeNumber(amount)
        if not num or num <= 0 then return end
        local formatted = FormatNumber(num)
        mainVal = crit and (formatted .. "!") or formatted
    end

    local colorRole = crit and "crit" or "school"
    local icon = (sourceStyle == "ICON") and sourceIcon or nil
    local subText = (sourceStyle == "TEXT") and sourceName or nil

    self:PushEntry(
        mainVal,
        critMark,
        subText,
        colorRole,
        schoolMask,
        "damage",
        icon,
        sourceStyle == "ICON",
        crit and (db.critScale or 1.25) or 1,
        crit and 1.18 or 1,
        manaCost
    )
end

function DamageFeedClass:PushHeal(amount, isCrit, sourceName, sourceIcon, targetLabel, manaCost)
    if not ns.db or ns.db.showHealing == false or (not ns.IsSecret(amount) and amount == nil) then return end
    local db = ns.db
    local sourceStyle = db.damageSourceStyle or "ICON"
    local crit = ns.SafeBool(isCrit)

    local mainVal
    local critMark = false

    if ns.IsSecret(amount) then
        mainVal = amount
        critMark = crit
    else
        local num = ns.SafeNumber(amount)
        if not num or num <= 0 then return end
        local formatted = FormatNumber(num)
        mainVal = crit and ("+" .. formatted .. "!") or ("+" .. formatted)
    end

    local icon = (sourceStyle == "ICON") and sourceIcon or nil
    local safeTarget = ns.SafeString(targetLabel)
    local safeSource = ns.SafeString(sourceName)
    local subText = nil
    if safeTarget and safeTarget ~= "" then
        if sourceStyle == "TEXT" and safeSource and safeSource ~= "" then
            subText = "(" .. safeTarget .. ") " .. safeSource
        else
            subText = "(" .. safeTarget .. ")"
        end
    elseif sourceStyle == "TEXT" and safeSource and safeSource ~= "" then
        subText = safeSource
    end

    self:PushEntry(
        mainVal,
        critMark,
        subText,
        "heal",
        nil,
        "heal",
        icon,
        sourceStyle == "ICON",
        crit and (db.critScale or 1.25) or 1,
        crit and 1.18 or 1,
        manaCost
    )
end

function DamageFeedClass:PushProc(label, icon, subText)
    local safeLabel = ns.SafeString(label)
    if not ns.db or not safeLabel or safeLabel == "" then return end
    local db = ns.db

    self:PushEntry(
        safeLabel,
        false,
        subText,
        "proc",
        nil,
        "damage",
        icon,
        false,
        db.procScale or 1.15,
        1.22
    )

    if db.playProcSound and PlaySound then
        local soundID = (SOUNDKIT and (SOUNDKIT.UI_POWER_AURA_GENERIC or SOUNDKIT.IG_QUEST_LIST_OPEN)) or ns.SOUND_PROC_READY
        pcall(PlaySound, soundID, "Master")
    end
end

function DamageFeedClass:PushMiss(missLabel, sourceName, sourceIcon)
    if not ns.db or not ns.db.showMisses then return end
    local safeMiss = ns.SafeString(missLabel)
    if not safeMiss or safeMiss == "" then return end

    local db = ns.db
    local sourceStyle = db.damageSourceStyle or "ICON"
    local icon = (sourceStyle == "ICON") and sourceIcon or nil
    local subText = (sourceStyle == "TEXT") and sourceName or nil

    self:PushEntry(
        safeMiss,
        false,
        subText,
        "miss",
        nil,
        "miss",
        icon,
        sourceStyle == "ICON",
        0.88,
        1
    )
end

--------------------------------------------------------------------------------
-- Preview Burst & CombatController Module Hooks
--------------------------------------------------------------------------------
function DamageFeedClass:CancelTestTimers()
    local hadActive = ScrollingFeed.CancelTestTimers(self)
    if hadActive and ns.DotFeed and ns.DotFeed.ClearAll then
        ns.DotFeed:ClearAll()
    end
    return hadActive
end

function DamageFeedClass:RunTestBurst()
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
    local feed = self

    local samples = {
        { 0.00, function() feed:PushDamage(118, false, 1, "Melee", ic.melee) end },
        { 0.25, function() if ns.DotFeed then ns.DotFeed:RecordTick("Serpent Sting", "Serpent Sting", ic.serpent, 131, 8, true, 115) end end },
        { 0.35, function() feed:PushDamage(247, true, 1, "Raptor Strike", ic.raptor, 80) end },
        { 0.50, function() if sample.showPets then feed:PushDamage(86, false, 1, "Pet: Claw", ic.pet) end end },
        { 0.65, function() feed:PushProc("Thrash!", ic.thrash, "+1 Attack") end },
        { 0.80, function() if ns.DotFeed then ns.DotFeed:RecordTick("Immolation Trap", "Immolation Trap", ic.immo, 54, 4, true, 135) end end },
        { 0.85, function() feed:PushDamage(134, false, 1, "Melee", ic.melee) end },
        { 1.15, function() feed:PushDamage(42, false, 4, "Fiery Weapon", ic.fiery) end },
        { 1.25, function() if ns.DotFeed then ns.DotFeed:RecordTick("Serpent Sting", "Serpent Sting", ic.serpent, 131, 8, true) end end },
        { 1.45, function() feed:PushMiss("Dodge", "Off Hand", ic.offhand) end },
        { 1.55, function() feed:PushHeal(186, false, "Mend Pet", ic.pet, "Bjork", 180) end },
        { 1.65, function() feed:PushProc("Mongoose Bite!", ic.mongoose) end },
        { 1.75, function() if ns.DotFeed then ns.DotFeed:RecordTick("Immolation Trap", "Immolation Trap", ic.immo, 54, 4, true) end end },
        { 2.00, function() feed:PushDamage(312, true, 1, "Mongoose Bite", ic.mongoose, 50) end },
        { 2.25, function() if ns.DotFeed then ns.DotFeed:RecordTick("Serpent Sting", "Serpent Sting", ic.serpent, 131, 8, true) end end },
        { 2.35, function() feed:PushProc("Holy Strength!", ic.crusader) end },
        { 2.85, function()
            local endSample = ns.BuildSampleCombatPreview(true)
            if ns.DotFeed then
                ns.DotFeed:FinalizeTotal("Serpent Sting", "Serpent Sting", endSample.icons.serpent, 393, 8, 115)
                ns.DotFeed:FinalizeTotal("Immolation Trap", "Immolation Trap", endSample.icons.immo, 108, 4, 135)
            end
            if ns.IsFeatureActive("combatSummary") and ns.CombatSummary and ns.CombatSummary.Show then
                ns.CombatSummary:Show(
                    endSample.summaryEntries,
                    endSample.previewTotal,
                    endSample.procEntries,
                    endSample.buffEntries,
                    endSample.healEntries,
                    endSample.healTotal,
                    endSample.manaStats
                )
            end
        end },
    }

    for _, item in ipairs(samples) do
        self:ScheduleTestTimer(item[1], item[2])
    end
end

function DamageFeedClass:OnCombatStart()
    self:CancelTestTimers()
end

local FEED_EVENT_HANDLERS = {
    DAMAGE = function(self, desc)
        self:PushDamage(desc.amount, desc.isCrit, desc.school, desc.spellName, desc.icon, desc.manaCost)
    end,
    HEAL = function(self, desc)
        self:PushHeal(desc.amount, desc.isCrit, desc.spellName, desc.icon, desc.targetLabel, desc.manaCost)
    end,
    MISS = function(self, desc)
        self:PushMiss(desc.missType, desc.spellName, desc.icon)
    end,
    PROC = function(self, desc)
        self:PushProc(desc.text, desc.icon, desc.subText)
    end,
}

function DamageFeedClass:OnCombatEvent(event, _, sharedFeedDesc)
    if not event or not ns.db or ns.db.showDamageFeed == false then return end
    local desc = sharedFeedDesc or event:DescribeFeed()
    if not desc then return end
    local handler = FEED_EVENT_HANDLERS[desc.feed]
    if handler then
        handler(self, desc)
    end
end

local Feed = DamageFeedClass:New()
ns.Feed = Feed

ns.RegisterFeature({
    key = "feeds",
    order = 10,
    default = true,
    label = "Combat Feeds",
    summary = "Damage, DoT & Cooldown scrolling feeds.",
    description = "Independently movable scrolling Damage Feed, live DoT Feed, and Cooldown Ready Feed.",
    optionTabs = { "FEED" },
    modules = {
        "FeedBase",
        "ScrollingFeed",
        "DamageFeedClass",
        "Feed",
        "DotFeedClass",
        "DotFeed",
        "CooldownTrackerClass",
        "CooldownTracker",
        "UpcomingCooldownQueue",
        "CooldownFeedClass",
        "CooldownFeed",
    },
    services = { "tracker", "buffImpact", "timeline" },
    onInit = function()
        ns.ApplyBlizzardFCTSetting()
        if ns.Feed and ns.Feed.Bootstrap then ns.Feed:Bootstrap() end
        if ns.DotFeed and ns.DotFeed.Bootstrap then ns.DotFeed:Bootstrap() end
        if ns.CooldownFeed and ns.CooldownFeed.Bootstrap then ns.CooldownFeed:Bootstrap() end
        if ns.CombatController then
            if ns.Feed then
                ns.CombatController:RegisterModule({
                    key           = "damageFeed",
                    featureKey    = "feeds",
                    order         = 20,
                    eventKinds    = { "DAMAGE", "DOT_TICK", "HEAL", "MISS", "PROC" },
                    wantsFeedDesc = true,
                    module        = ns.Feed,
                })
            end
            if ns.DotFeed then
                ns.CombatController:RegisterModule({
                    key           = "dotFeed",
                    featureKey    = "feeds",
                    order         = 25,
                    eventKinds    = { "DOT_TICK" },
                    wantsFeedDesc = true,
                    module        = ns.DotFeed,
                })
            end
            if ns.CooldownFeed then
                ns.CombatController:RegisterModule({
                    key        = "cooldownFeed",
                    featureKey = "feeds",
                    order      = 28,
                    eventKinds = {},
                    module     = ns.CooldownFeed,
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
    onSettingsChanged = function(kind)
        if kind == nil or kind == "colors" or kind == "typography" then
            if ns.Feed and ns.Feed.ReflowActive then ns.Feed:ReflowActive() end
            if ns.DotFeed and ns.DotFeed.ReflowActive then ns.DotFeed:ReflowActive() end
            if ns.CooldownFeed and ns.CooldownFeed.ReflowActive then ns.CooldownFeed:ReflowActive() end
        end
    end,
})
