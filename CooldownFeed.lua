local ADDON, ns = ...

local CooldownFeed = {}
ns.CooldownFeed = CooldownFeed

local Clamp = ns.Clamp
local SafeRegister = ns.SafeRegister
local ApplyFontCached = ns.UI.ApplyFontCached

local CD_WIDTH             = 260
local CD_HEIGHT            = 150
local MAX_UPCOMING_ROWS    = 6
local READY_DEBOUNCE_SEC   = 1.0
local MIN_ARM_AGE_FOR_DONE = 0.75
local WATCHER_POLL_STEP    = 0.05
local WATCHER_FALLBACK_PAD = 0.35

-- Single UI & tracking state tables (keeps function upvalues well below Lua 5.1's 60 limit)
local ui = {
    overlay = nil,
    container = nil,
    queueFrame = nil,
    queueRows = {},
    evFrame = nil,
    watcherHost = nil,
    rowPool = {},
    activeRows = {},
    isScrolling = false,
    isPolling = false,
    pollAcc = 0,
    testTimers = {},
    testUpcoming = {},
    timerWidthCacheFont = nil,
    timerWidthCachePx = 42,
}

local state = {
    cdmSpells = {},         -- [spellID] = { cat = 0|1, cdID = number }
    cdmAliasToPrimary = {}, -- [overrideOrLinkedSpellID] = primarySpellID
    cdmNameToPrimary = {},  -- [spellName] = primarySpellID (handles Classic/Forever spell ranks)
    cdmOverrideID = {},     -- [primarySpellID] = overrideSpellID
    cdmCount = 0,
    cdmEssentialCount = 0,
    cdmUtilityCount = 0,
    knownCooldownSpells = {}, -- [spellID] = true (spellbook/cast discovered)
    baseCooldownSec = {},     -- [spellID] = seconds
    observedCooldownSec = {}, -- [spellID] = refined combat duration from OnCooldownDone
    armed = {},               -- [spellID] = { armedAt, readyAt, startTime, duration, castAt, isSecret, hasWatcher, name, icon }
    watchers = {},            -- [spellID] = Cooldown widget
    lastAnnouncedAt = {},     -- [spellID] = GetTime()
    recentCastAt = {},        -- [spellID] = GetTime()
    recentCastByName = {},    -- [spellName] = GetTime()
    usableState = {},         -- [spellID] = bool (last known IsSpellActivatable state)
    isConditionalSpell = {},  -- [spellID] = true (auto-detected proc/reactive/conditional spell)
    usableSuppressUntil = 0,  -- suppresses bulk usability flip announcements right after zone/stance/spec change
    wasBlockedControl = false,
    lastCastSpellID = nil,
    lastCastName = nil,
    lastCastAt = 0,
    usingFallback = false,
    upcomingScratch = {},     -- reused list for sorting upcoming cooldown rows
}

--------------------------------------------------------------------------------
-- Helpers: Spell Info, Base Cooldown & Cooldown Manager Discovery
--------------------------------------------------------------------------------
local function IsCooldownFeedActive()
    return ns.IsFeatureActive("feeds") and (ns.db == nil or ns.db.showCooldownFeed ~= false)
end

local function GetMinCooldownSec()
    return Clamp((ns.db and ns.db.cdMinDuration) or 3, 2, 30)
end

local function GetSourceMode()
    return (ns.db and ns.db.cdFeedSource) or "AUTO"
end

local function QueryBaseCooldownSec(spellID)
    if not spellID then return nil end
    local ms = nil
    if C_Spell and C_Spell.GetSpellBaseCooldown then
        local ok, v = pcall(C_Spell.GetSpellBaseCooldown, spellID)
        if ok then ms = ns.SafeNumber(v) end
    elseif GetSpellBaseCooldown then
        local ok, v = pcall(GetSpellBaseCooldown, spellID)
        if ok then ms = ns.SafeNumber(v) end
    end
    if ms and ms > 0 then
        local sec = ms / 1000.0
        state.baseCooldownSec[spellID] = sec
        return sec
    end
    return state.baseCooldownSec[spellID]
end

local function GetCooldownInfoSafe(spellID)
    if not spellID then return nil end
    if C_Spell and C_Spell.GetSpellCooldown then
        local ok, info = pcall(C_Spell.GetSpellCooldown, spellID)
        if ok and info ~= nil then
            return info
        end
    elseif GetSpellCooldown then
        local ok, startTime, duration, enabled, modRate = pcall(GetSpellCooldown, spellID)
        if ok then
            return {
                startTime = startTime,
                duration = duration,
                isEnabled = (enabled == 1 or enabled == true),
                modRate = modRate,
                isOnGCD = false,
            }
        end
    end
    return nil
end

local function GetChargeInfoSafe(spellID)
    if not spellID then return nil end
    if C_Spell and C_Spell.GetSpellCharges then
        local ok, info = pcall(C_Spell.GetSpellCharges, spellID)
        if ok and info ~= nil and not ns.IsSecret(info) and type(info) == "table" then
            return info
        end
    end
    return nil
end

local function IsSpellIDKnown(id)
    if not id or id <= 0 then return false end
    local checkedAny = false
    if C_SpellBook and C_SpellBook.IsSpellKnown then
        checkedAny = true
        local bank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
        local ok, k = pcall(C_SpellBook.IsSpellKnown, id, bank)
        if ok and ns.SafeBool(k) then return true end
        local ok2, k2 = pcall(C_SpellBook.IsSpellKnown, id)
        if ok2 and ns.SafeBool(k2) then return true end
    end
    if IsPlayerSpell then
        checkedAny = true
        local ok, k = pcall(IsPlayerSpell, id)
        if ok and ns.SafeBool(k) then return true end
    end
    if IsSpellKnown then
        checkedAny = true
        local ok, k = pcall(IsSpellKnown, id)
        if ok and ns.SafeBool(k) then return true end
    end
    return not checkedAny
end

local function IsPlayerKnownSpell(spellID, info)
    if not spellID or spellID <= 0 then return false end
    if type(info) == "table" and not ns.IsSecret(info) then
        if not ns.IsSecret(info.isKnown) and info.isKnown == false then
            return false
        end
        local ov = ns.SafeNumber(info.overrideSpellID)
        if ov and ov > 0 and IsSpellIDKnown(ov) then
            return true
        end
        if not ns.IsSecret(info.linkedSpellIDs) and type(info.linkedSpellIDs) == "table" then
            for i = 1, #info.linkedSpellIDs do
                local lid = ns.SafeNumber(info.linkedSpellIDs[i])
                if lid and lid > 0 and IsSpellIDKnown(lid) then
                    return true
                end
            end
        end
    end
    local ovCached = state.cdmOverrideID[spellID]
    if ovCached and IsSpellIDKnown(ovCached) then
        return true
    end
    if IsSpellIDKnown(spellID) then
        return true
    end
    -- Classic/Forever rank fallback: CDM may reference Rank 1 while player knows a higher rank
    local sName = ns.GetSpellInfoSafe(spellID)
    if sName then
        local _, _, learnedID = ns.GetSpellInfoSafe(sName)
        if learnedID and learnedID ~= spellID and IsSpellIDKnown(learnedID) then
            return true
        end
    end
    return false
end

local function RegisterCDMSpell(primaryID, catVal, cdID, info)
    if not primaryID or primaryID <= 0 then return end
    if not IsPlayerKnownSpell(primaryID, info) then return end
    if not state.cdmSpells[primaryID] then
        state.cdmCount = state.cdmCount + 1
        if catVal == 0 then
            state.cdmEssentialCount = state.cdmEssentialCount + 1
        else
            state.cdmUtilityCount = state.cdmUtilityCount + 1
        end
    end
    state.cdmSpells[primaryID] = { cat = catVal, cdID = cdID }
    state.cdmAliasToPrimary[primaryID] = primaryID
    local primaryName = ns.GetSpellInfoSafe(primaryID)
    if primaryName then
        state.cdmNameToPrimary[primaryName] = primaryID
    end
    QueryBaseCooldownSec(primaryID)

    if type(info) == "table" and not ns.IsSecret(info) then
        local ov = ns.SafeNumber(info.overrideSpellID)
        if ov and ov > 0 then
            state.cdmAliasToPrimary[ov] = primaryID
            state.cdmOverrideID[primaryID] = ov
            QueryBaseCooldownSec(ov)
        end
        if not ns.IsSecret(info.linkedSpellIDs) and type(info.linkedSpellIDs) == "table" then
            for i = 1, #info.linkedSpellIDs do
                local lid = ns.SafeNumber(info.linkedSpellIDs[i])
                if lid and lid > 0 then
                    state.cdmAliasToPrimary[lid] = primaryID
                end
            end
        end
    end
end

local function ScanCooldownManager()
    wipe(state.cdmSpells)
    wipe(state.cdmAliasToPrimary)
    wipe(state.cdmNameToPrimary)
    wipe(state.cdmOverrideID)
    state.cdmCount = 0
    state.cdmEssentialCount = 0
    state.cdmUtilityCount = 0

    local mode = GetSourceMode()
    if mode == "ALL" then
        state.usingFallback = false
        return
    end

    if C_CooldownViewer and C_CooldownViewer.GetCooldownViewerCategorySet then
        local catEnum = Enum and Enum.CooldownViewerCategory
        local essentialCat = (catEnum and catEnum.Essential ~= nil) and catEnum.Essential or 0
        local utilityCat = (catEnum and catEnum.Utility ~= nil) and catEnum.Utility or 1

        local cats = (mode == "CDM_ESSENTIAL") and { essentialCat } or { essentialCat, utilityCat }
        for cIdx = 1, #cats do
            local catVal = cats[cIdx]
            -- Pass allowUnlearned = false so unlearned talents (e.g. Counterattack) are excluded!
            local okSet, cdIDs = pcall(C_CooldownViewer.GetCooldownViewerCategorySet, catVal, false)
            if not okSet or ns.IsSecret(cdIDs) or type(cdIDs) ~= "table" then
                okSet, cdIDs = pcall(C_CooldownViewer.GetCooldownViewerCategorySet, catVal)
            end
            if okSet and not ns.IsSecret(cdIDs) and type(cdIDs) == "table" then
                for i = 1, #cdIDs do
                    local cdID = ns.SafeNumber(cdIDs[i])
                    if cdID and cdID > 0 then
                        local info = nil
                        if C_CooldownViewer.GetCooldownViewerCooldownInfo then
                            local okInfo, rawInfo = pcall(C_CooldownViewer.GetCooldownViewerCooldownInfo, cdID)
                            if okInfo and not ns.IsSecret(rawInfo) and type(rawInfo) == "table" then
                                info = rawInfo
                            end
                        end
                        local spellID = info and (ns.SafeNumber(info.overrideSpellID) or ns.SafeNumber(info.spellID)) or nil
                        local baseSpellID = info and ns.SafeNumber(info.spellID) or spellID
                        if baseSpellID and baseSpellID > 0 then
                            RegisterCDMSpell(baseSpellID, catVal, cdID, info)
                        end
                    end
                end
            end
        end
    end

    state.usingFallback = (mode == "AUTO" and state.cdmCount == 0)
end

local function ScanSpellbookCooldowns()
    wipe(state.knownCooldownSpells)
    if not C_SpellBook or not C_SpellBook.GetNumSpellBookSkillLines or not C_SpellBook.GetSpellBookSkillLineInfo then
        return
    end
    local bank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
    local futureType = Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.FutureSpell or nil
    local okN, numLines = pcall(C_SpellBook.GetNumSpellBookSkillLines)
    local nLines = okN and (ns.SafeNumber(numLines) or 0) or 0
    for lineIdx = 1, nLines do
        local okL, lineInfo = pcall(C_SpellBook.GetSpellBookSkillLineInfo, lineIdx)
        if okL and not ns.IsSecret(lineInfo) and type(lineInfo) == "table" then
            local offset = ns.SafeNumber(lineInfo.itemIndexOffset) or 0
            local count = ns.SafeNumber(lineInfo.numSpellBookItems) or 0
            for slot = offset + 1, offset + count do
                local okI, itemInfo = pcall(C_SpellBook.GetSpellBookItemInfo, slot, bank)
                if okI and not ns.IsSecret(itemInfo) and type(itemInfo) == "table" then
                    local sid = ns.SafeNumber(itemInfo.actionID) or ns.SafeNumber(itemInfo.spellID)
                    local isPassive = ns.SafeBool(itemInfo.isPassive)
                    local isOffSpec = ns.SafeBool(itemInfo.isOffSpec)
                    local isFuture = (futureType ~= nil and not ns.IsSecret(itemInfo.itemType) and itemInfo.itemType == futureType)
                    if sid and sid > 0 and not isPassive and not isOffSpec and not isFuture and IsSpellIDKnown(sid) then
                        local bcd = QueryBaseCooldownSec(sid)
                        if bcd and bcd >= 2.0 then
                            state.knownCooldownSpells[sid] = true
                        end
                    end
                end
            end
        end
    end
end

local function ResolveTrackedSpellID(rawSpellID)
    if not rawSpellID or rawSpellID <= 0 then return nil end
    local mode = GetSourceMode()
    if mode == "CDM_ALL" or mode == "CDM_ESSENTIAL" or (mode == "AUTO" and state.cdmCount > 0) then
        local mapped = state.cdmAliasToPrimary[rawSpellID]
        if mapped then return mapped end
        local sName = ns.GetSpellInfoSafe(rawSpellID)
        return sName and state.cdmNameToPrimary[sName] or nil
    end
    return rawSpellID
end

function CooldownFeed:GetSourceSummary()
    local mode = GetSourceMode()
    local minCD = GetMinCooldownSec()
    if mode == "ALL" then
        return string.format("Tracking all cast abilities (>= %ds cooldown).", minCD)
    elseif state.cdmCount > 0 then
        if mode == "CDM_ESSENTIAL" then
            return string.format("Hooked into Cooldown Manager: %d Essential spells.", state.cdmEssentialCount)
        end
        return string.format("Hooked into Cooldown Manager: %d spells (%d Essential, %d Utility).",
            state.cdmCount, state.cdmEssentialCount, state.cdmUtilityCount)
    elseif mode == "AUTO" then
        return string.format("Cooldown Manager has no spells configured — auto-tracking all cast abilities (>= %ds).", minCD)
    end
    return "Cooldown Manager has no spells configured for this spec."
end

--------------------------------------------------------------------------------
-- Scrolling Row Pool & Feed Rendering
--------------------------------------------------------------------------------
local function CreateRow()
    local row = CreateFrame("Frame", nil, ui.container)
    row:SetSize(240, 24)
    row:EnableMouse(false)
    row:Hide()

    row.inner = CreateFrame("Frame", nil, row)
    row.inner:SetSize(240, 24)
    row.inner:EnableMouse(false)

    row.icon = row.inner:CreateTexture(nil, "ARTWORK")
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.icon:Hide()

    row.textFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.textFS:SetWordWrap(false)

    return row
end

local function AcquireRow()
    local row = table.remove(ui.rowPool)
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
    row.textFS:SetText("")
    row.hasIcon = false
    row.popScale = 1
    row.elapsed = 0
    row.offset = 0
    ui.rowPool[#ui.rowPool + 1] = row
end

local function LayoutRow(row)
    local db = ns.db
    local align = db.cdAlign or "CENTER"
    local gap = 6
    local hasIcon = row.hasIcon
    local iconSize = row.iconSize or 16
    local fontSize = row.fontSize or (db.cdFontSize or 16)
    local rowW = CD_WIDTH
    local h = math.max(row.rowHeight or 20, hasIcon and iconSize or 0)

    row.icon:ClearAllPoints()
    row.textFS:ClearAllPoints()
    row.inner:ClearAllPoints()
    row:SetSize(rowW, h)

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
        local txtW
        local okW, w = pcall(row.textFS.GetStringWidth, row.textFS)
        if okW and not ns.IsSecret(w) and type(w) == "number" then
            txtW = w
        else
            txtW = fontSize * 8.0
        end
        local totalW = txtW + (hasIcon and (iconSize + gap) or 0)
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

local function PositionRow(row)
    local db = ns.db
    row:ClearAllPoints()
    if db.cdDirection == "DOWN" then
        row:SetPoint("TOP", ui.container, "TOP", 0, -row.offset)
    else
        row:SetPoint("BOTTOM", ui.container, "BOTTOM", 0, row.offset)
    end
end

local function PushOlderRows(minSpace)
    local required = minSpace
    local spacing = (ns.db and ns.db.lineSpacing) or 4
    for i = #ui.activeRows, 1, -1 do
        local r = ui.activeRows[i]
        if r.offset < required then
            r.offset = required
            PositionRow(r)
        end
        required = r.offset + (r.rowHeight or 20) + spacing
    end
end

local function OnScrollUpdate(_, dt)
    if #ui.activeRows == 0 then
        ui.isScrolling = false
        if ui.container then ui.container:SetScript("OnUpdate", nil) end
        return
    end

    local db = ns.db
    local speed = math.max(10, db.cdScrollSpeed or 44)
    local maxTravel = math.max(40, CD_HEIGHT - 10)
    local fadeTime = math.max(0.15, db.cdFadeTime or 0.60)
    local travelTime = maxTravel / speed
    local fadeStart = math.max(0.15, travelTime - fadeTime)
    local fadePx = math.min(maxTravel * 0.38, speed * fadeTime)

    local i = 1
    while i <= #ui.activeRows do
        local row = ui.activeRows[i]
        row.elapsed = row.elapsed + dt
        row.offset = row.offset + (speed * dt)

        if row.popScale and row.popScale > 1 then
            if row.elapsed < 0.16 then
                local t = row.elapsed / 0.16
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
            local remPx = maxTravel - row.offset
            local alphaPos = (remPx < fadePx) and (remPx / fadePx) or 1
            local alphaTime = (row.elapsed > fadeStart) and (1 - ((row.elapsed - fadeStart) / fadeTime)) or 1
            alpha = math.min(alphaPos, alphaTime)
        end

        if alpha <= 0.01 or row.offset >= maxTravel then
            table.remove(ui.activeRows, i)
            ReleaseRow(row)
        else
            row:SetAlpha(Clamp(alpha, 0, 1))
            PositionRow(row)
            i = i + 1
        end
    end
end

local function EnsureScrolling()
    if not ui.isScrolling and ui.container and #ui.activeRows > 0 then
        ui.isScrolling = true
        ui.container:SetScript("OnUpdate", OnScrollUpdate)
    end
end

local function GetCooldownColor()
    local c = (ns.db and ns.db.colors and ns.db.colors.cooldown) or ns.DEFAULTS.colors.cooldown
    return c[1], c[2], c[3]
end

function CooldownFeed:PushReady(spellName, spellIcon)
    if not ui.container or not ns.db or not IsCooldownFeedActive() then return end
    local db = ns.db
    local maxEntries = 10
    while #ui.activeRows >= maxEntries do
        local oldest = table.remove(ui.activeRows, 1)
        ReleaseRow(oldest)
    end

    local row = AcquireRow()
    local fontSize = Clamp(db.cdFontSize or 16, 10, 28)
    local fontPath = ns.GetFontPath()
    local outlineFlag = ns.GetOutlineFlag()
    local r, g, b = GetCooldownColor()

    ApplyFontCached(row.textFS, "textFontKey", row, fontPath, fontSize, outlineFlag, db.shadow)
    row.textFS:SetTextColor(r, g, b, 1)
    row.textFS:SetText((spellName or "Ability") .. " ready!")

    local showIcon = (db.cdShowIcons ~= false) and (not ns.IsSecret(spellIcon)) and (spellIcon ~= nil)
    if showIcon then
        row.icon:SetTexture(spellIcon)
        row.hasIcon = true
        row.iconSize = math.max(14, math.floor(fontSize * 1.05 + 0.5))
    else
        row.hasIcon = false
        row.iconSize = 0
    end

    row.fontSize = fontSize
    row.rowHeight = math.max(fontSize + 4, row.iconSize)
    row.popScale = 1.16
    row.elapsed = 0
    row.offset = 0

    LayoutRow(row)
    PushOlderRows(row.rowHeight + (db.lineSpacing or 4))

    row:SetAlpha(0.05)
    row:SetScale(row.popScale)
    PositionRow(row)
    row:Show()

    ui.activeRows[#ui.activeRows + 1] = row
    EnsureScrolling()

    if db.cdPlaySound and PlaySound then
        local kit = (SOUNDKIT and (SOUNDKIT.UI_BONUS_LOOT_ROLL_END or SOUNDKIT.IG_QUEST_LIST_COMPLETE)) or 8959
        pcall(PlaySound, kit, "SFX")
    end
end

--------------------------------------------------------------------------------
-- Upcoming Cooldown Queue (Pre-Shown Below Feed With Live .1s Countdown)
--------------------------------------------------------------------------------
local function HideUpcomingQueue()
    for i = 1, #ui.queueRows do
        ui.queueRows[i]:Hide()
    end
    if ui.queueFrame then
        ui.queueFrame:Hide()
    end
end

local function GetOrCreateQueueRow(idx)
    local row = ui.queueRows[idx]
    if row then return row end

    row = CreateFrame("Frame", nil, ui.queueFrame)
    row:SetSize(CD_WIDTH, 20)
    row:EnableMouse(false)
    row:Hide()

    row.inner = CreateFrame("Frame", nil, row)
    row.inner:SetSize(CD_WIDTH, 20)
    row.inner:EnableMouse(false)

    row.icon = row.inner:CreateTexture(nil, "ARTWORK")
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.icon:Hide()

    row.nameFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.nameFS:SetWordWrap(false)

    row.timerFS = row.inner:CreateFontString(nil, "OVERLAY")
    row.timerFS:SetWordWrap(false)

    ui.queueRows[idx] = row
    return row
end

local function GetFixedTimerSlotWidth(sampleFS, fontSig, fontSize)
    if ui.timerWidthCacheFont == fontSig and ui.timerWidthCachePx then
        return ui.timerWidthCachePx
    end
    sampleFS:SetText("(15.0s)")
    local okW, w = pcall(sampleFS.GetStringWidth, sampleFS)
    local px = (okW and not ns.IsSecret(w) and type(w) == "number" and w > 0) and math.ceil(w + 2) or math.ceil(fontSize * 3.6)
    ui.timerWidthCacheFont = fontSig
    ui.timerWidthCachePx = px
    return px
end

local function LayoutQueueRow(row, item, fontPath, qFontSize, outlineFlag, shadow, align, showIcons, timerSlotW, baseR, baseG, baseB)
    ApplyFontCached(row.nameFS, "nameFontKey", row, fontPath, qFontSize, outlineFlag, shadow)
    ApplyFontCached(row.timerFS, "timerFontKey", row, fontPath, qFontSize, outlineFlag, shadow)

    local rem = item.rem or 0
    local roundedRem = math.floor(math.max(0, rem) * 10 + 0.5) / 10
    local timerText = string.format("(%.1fs)", roundedRem)

    if row.lastName ~= item.name then
        row.nameFS:SetText(item.name or "Ability")
        row.lastName = item.name
        row.cachedNameW = nil
    end
    row.timerFS:SetText(timerText)

    -- Subtle visual warmth/brightness ramp during the final 1.5s before ready
    local urgency = (rem < 1.5) and Clamp((1.5 - rem) / 1.5, 0, 1) or 0
    local nr = (baseR * 0.78 + 0.18) * (1 - urgency) + baseR * urgency
    local ng = (baseG * 0.78 + 0.18) * (1 - urgency) + baseG * urgency
    local nb = (baseB * 0.78 + 0.18) * (1 - urgency) + baseB * urgency
    local alpha = 0.78 + 0.20 * urgency
    row.nameFS:SetTextColor(nr, ng, nb, alpha)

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

    local layoutSig = string.format("%s:%s:%d:%d:%s", align, tostring(hasIcon), iconSize, qFontSize, tostring(row.lastName))
    if row.lastLayoutSig ~= layoutSig then
        row.lastLayoutSig = layoutSig
        row:SetSize(CD_WIDTH, h)
        row.inner:ClearAllPoints()
        row.icon:ClearAllPoints()
        row.nameFS:ClearAllPoints()
        row.timerFS:ClearAllPoints()

        if align == "RIGHT" then
            row.inner:SetSize(CD_WIDTH, h)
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
            local nameW = row.cachedNameW
            if not nameW then
                local okW, w = pcall(row.nameFS.GetStringWidth, row.nameFS)
                nameW = (okW and not ns.IsSecret(w) and type(w) == "number" and w > 0) and w or (qFontSize * 6.0)
                row.cachedNameW = nameW
            end
            local totalW = nameW + gap + timerSlotW + (hasIcon and (iconSize + gap) or 0)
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
            row.inner:SetSize(CD_WIDTH, h)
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

local function CompareUpcoming(a, b)
    if a.rem ~= b.rem then
        return a.rem < b.rem
    end
    return (a.name or "") < (b.name or "")
end

--------------------------------------------------------------------------------
-- Activatable / Proc-Gated Usability Checks (IsSpellUsable — no hardcoded list!)
--------------------------------------------------------------------------------
local function IsPlayerInBlockedControlState(now)
    if now < (state.usableSuppressUntil or 0) then return true end
    if UnitIsDeadOrGhost then
        local ok, dead = pcall(UnitIsDeadOrGhost, "player")
        if ok and ns.SafeBool(dead) then return true end
    end
    if IsMounted then
        local ok, mounted = pcall(IsMounted)
        if ok and ns.SafeBool(mounted) then return true end
    end
    if UnitOnTaxi then
        local ok, taxi = pcall(UnitOnTaxi, "player")
        if ok and ns.SafeBool(taxi) then return true end
    end
    if HasFullControl then
        local ok, ctrl = pcall(HasFullControl)
        if ok and not ns.IsSecret(ctrl) and ctrl == false then return true end
    end
    return false
end

local function IsSpellOverlayedSafe(spellID)
    if not spellID or not C_SpellActivationOverlay or not C_SpellActivationOverlay.IsSpellOverlayed then
        return false
    end
    local ok, glow = pcall(C_SpellActivationOverlay.IsSpellOverlayed, spellID)
    return ok and ns.SafeBool(glow) or false
end

local function QuerySpellUsableSafe(query)
    if not query then return false, true end
    local ok, usable, noMana
    if C_Spell and C_Spell.IsSpellUsable then
        ok, usable, noMana = pcall(C_Spell.IsSpellUsable, query)
    elseif IsUsableSpell then
        ok, usable, noMana = pcall(IsUsableSpell, query)
    else
        return false, true
    end
    if not ok or ns.IsSecret(usable) then
        return false, true
    end
    if usable == true then
        return true, true
    end
    -- Temporarily out of mana/rage/energy/focus does NOT mean a proc/condition is missing
    if not ns.IsSecret(noMana) and noMana == true then
        return true, true
    end
    return true, false
end

local function IsSpellActivatable(spellID, spellName)
    if not spellID then return true end
    local checkID = state.cdmOverrideID[spellID] or spellID
    local _, act = QuerySpellUsableSafe(checkID)
    if act then return true end

    -- Classic/Forever rank fallback: CDM may store Rank 1 while player knows a higher rank
    local sName = spellName or ns.GetSpellInfoSafe(spellID)
    if sName then
        local _, _, learnedID = ns.GetSpellInfoSafe(sName)
        if learnedID and learnedID ~= checkID then
            local _, act2 = QuerySpellUsableSafe(learnedID)
            if act2 then return true end
        end
        local _, act3 = QuerySpellUsableSafe(sName)
        if act3 then return true end
    end
    return false
end

local function UpdateUpcomingQueue(now)
    if not ui.queueFrame or not ns.db or not IsCooldownFeedActive() or not ns.db.cdShowUpcoming then
        HideUpcomingQueue()
        return
    end

    local db = ns.db
    local hasTest = (#ui.testUpcoming > 0)
    if db.cdCombatOnly and not hasTest then
        local inCombat = UnitAffectingCombat and ns.SafeBool(select(2, pcall(UnitAffectingCombat, "player"))) or false
        if not inCombat then
            HideUpcomingQueue()
            return
        end
    end

    local leadSec = Clamp(db.cdUpcomingLeadTime or 5, 2, 15)
    local blocked = IsPlayerInBlockedControlState(now)
    local list = state.upcomingScratch
    wipe(list)

    for spellID, entry in pairs(state.armed) do
        if entry.readyAt then
            -- Hide proc-gated / non-activatable abilities (e.g. Mongoose Bite without dodge) until their proc is active!
            local canShow = blocked or IsSpellActivatable(spellID, entry.name)
            if canShow then
                local rem = entry.readyAt - now
                local effLead = state.isConditionalSpell[spellID] and math.max(leadSec, 8) or leadSec
                if rem <= effLead and rem > -WATCHER_FALLBACK_PAD then
                    local sName, sIcon = entry.name, entry.icon
                    if not sName then
                        sName, sIcon = ns.GetSpellInfoSafe(spellID)
                    end
                    list[#list + 1] = {
                        name = sName or "Ability",
                        icon = sIcon,
                        rem = (rem > 0) and rem or 0,
                    }
                end
            else
                state.isConditionalSpell[spellID] = true
            end
        end
    end

    for i = 1, #ui.testUpcoming do
        local item = ui.testUpcoming[i]
        local rem = item.readyAt - now
        if rem <= leadSec and rem > 0 then
            list[#list + 1] = {
                name = item.name,
                icon = item.icon,
                rem = rem,
            }
        end
    end

    local count = #list
    if count == 0 then
        HideUpcomingQueue()
        return
    end

    if count > 1 then
        table.sort(list, CompareUpcoming)
    end
    if count > MAX_UPCOMING_ROWS then
        count = MAX_UPCOMING_ROWS
    end

    local fontPath = ns.GetFontPath()
    local outlineFlag = ns.GetOutlineFlag()
    local baseSize = Clamp(db.cdFontSize or 16, 10, 28)
    local qFontSize = math.max(10, math.floor(baseSize * 0.86 + 0.5))
    local fontSig = fontPath .. ":" .. qFontSize .. ":" .. outlineFlag
    local align = db.cdAlign or "CENTER"
    local showIcons = (db.cdShowIcons ~= false)
    local spacing = math.max(2, (db.lineSpacing or 4) - 1)
    local r, g, b = GetCooldownColor()

    local firstRow = GetOrCreateQueueRow(1)
    ApplyFontCached(firstRow.timerFS, "timerFontKey", firstRow, fontPath, qFontSize, outlineFlag, db.shadow)
    local timerSlotW = GetFixedTimerSlotWidth(firstRow.timerFS, fontSig, qFontSize)

    local yOff = 0
    for i = 1, count do
        local row = GetOrCreateQueueRow(i)
        local h = LayoutQueueRow(row, list[i], fontPath, qFontSize, outlineFlag, db.shadow, align, showIcons, timerSlotW, r, g, b)
        row:ClearAllPoints()
        row:SetPoint("TOP", ui.queueFrame, "TOP", 0, -yOff)
        row:Show()
        yOff = yOff + h + spacing
    end
    for i = count + 1, #ui.queueRows do
        ui.queueRows[i]:Hide()
    end

    ui.queueFrame:SetHeight(math.max(20, yOff))
    ui.queueFrame:Show()
end

--------------------------------------------------------------------------------
-- Secret-Safe Cooldown Ready Engine (C++ OnCooldownDone + Non-Secret + Clock)
--------------------------------------------------------------------------------
local AnnounceReady

local function StopPollingIfIdle()
    if ui.isPolling and next(state.armed) == nil and #ui.testUpcoming == 0 and ui.evFrame then
        ui.isPolling = false
        ui.pollAcc = 0
        ui.evFrame:SetScript("OnUpdate", nil)
        HideUpcomingQueue()
    end
end

local function OnPollUpdate(_, dt)
    ui.pollAcc = ui.pollAcc + dt
    if ui.pollAcc < WATCHER_POLL_STEP then return end
    ui.pollAcc = 0

    if next(state.armed) == nil and #ui.testUpcoming == 0 then
        StopPollingIfIdle()
        return
    end

    local now = GetTime()
    local readyList = nil
    for spellID, entry in pairs(state.armed) do
        if entry.readyAt then
            local threshold = entry.hasWatcher and (entry.readyAt + WATCHER_FALLBACK_PAD) or entry.readyAt
            if now >= threshold then
                readyList = readyList or {}
                readyList[#readyList + 1] = spellID
            end
        end
    end
    if readyList then
        for i = 1, #readyList do
            AnnounceReady(readyList[i], "timer")
        end
    end

    if #ui.testUpcoming > 0 then
        local ti = 1
        while ti <= #ui.testUpcoming do
            local item = ui.testUpcoming[ti]
            if now >= item.readyAt then
                table.remove(ui.testUpcoming, ti)
                CooldownFeed:PushReady(item.name, item.icon)
            else
                ti = ti + 1
            end
        end
    end

    UpdateUpcomingQueue(now)
    StopPollingIfIdle()
end

local function EnsurePolling()
    if not ui.isPolling and ui.evFrame and (next(state.armed) ~= nil or #ui.testUpcoming > 0) then
        ui.isPolling = true
        ui.pollAcc = 0
        ui.evFrame:SetScript("OnUpdate", OnPollUpdate)
    end
end

local function ClearWatcher(spellID)
    local w = state.watchers[spellID]
    if w then
        w.armedForReady = false
        if w.Clear then
            pcall(w.Clear, w)
        else
            pcall(w.SetCooldown, w, 0, 0)
        end
    end
end

local function AcquireWatcher(spellID)
    local w = state.watchers[spellID]
    if w then return w end
    if not ui.watcherHost then
        local host = CreateFrame("Frame", nil, UIParent)
        host:SetSize(1, 1)
        host:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", 0, 0)
        host:SetAlpha(0)
        host:EnableMouse(false)
        host:Show()
        ui.watcherHost = host
    end
    w = CreateFrame("Cooldown", nil, ui.watcherHost, "CooldownFrameTemplate")
    w:SetAllPoints(ui.watcherHost)
    w:EnableMouse(false)
    if w.SetDrawSwipe then w:SetDrawSwipe(false) end
    if w.SetDrawEdge then w:SetDrawEdge(false) end
    if w.SetDrawBling then w:SetDrawBling(false) end
    if w.SetHideCountdownNumbers then w:SetHideCountdownNumbers(true) end
    w.spellID = spellID
    w.armedForReady = false
    w:SetScript("OnCooldownDone", function(self)
        if not self.armedForReady then return end
        local sid = self.spellID
        local entry = sid and state.armed[sid]
        if not entry then
            self.armedForReady = false
            return
        end
        if (GetTime() - (entry.armedAt or 0)) < MIN_ARM_AGE_FOR_DONE then
            return
        end
        -- Learn exact talented/hasted cooldown duration in combat for accurate .1s upcoming countdowns
        if entry.isSecret and entry.startTime and entry.startTime > 0 then
            local actualDur = GetTime() - entry.startTime
            local minCD = GetMinCooldownSec()
            local baseCD = state.baseCooldownSec[sid]
            if actualDur >= minCD and (not baseCD or (actualDur >= baseCD * 0.55 and actualDur <= baseCD * 1.15)) then
                state.observedCooldownSec[sid] = actualDur
            end
        end
        AnnounceReady(sid, "OnCooldownDone")
    end)
    state.watchers[spellID] = w
    return w
end

AnnounceReady = function(spellID, sourceTag)
    local entry = state.armed[spellID]
    if not entry then return end
    state.armed[spellID] = nil
    ClearWatcher(spellID)

    local now = GetTime()
    -- Suppress proc-gated abilities (e.g. Mongoose Bite, Overpower, Revenge) if they aren't actually activatable!
    if not IsPlayerInBlockedControlState(now) and not IsSpellActivatable(spellID, entry.name) then
        state.usableState[spellID] = false
        state.isConditionalSpell[spellID] = true
        UpdateUpcomingQueue(now)
        StopPollingIfIdle()
        ns.Debug("CooldownFeed: suppressed %s ready (not activatable)", tostring(entry.name or spellID))
        return
    end

    UpdateUpcomingQueue(now)
    StopPollingIfIdle()

    if state.lastAnnouncedAt[spellID] and (now - state.lastAnnouncedAt[spellID]) < READY_DEBOUNCE_SEC then
        return
    end
    state.lastAnnouncedAt[spellID] = now

    if ns.db and ns.db.cdCombatOnly then
        local inCombat = UnitAffectingCombat and ns.SafeBool(select(2, pcall(UnitAffectingCombat, "player"))) or false
        if not inCombat then
            return
        end
    end

    local name, icon = ns.GetSpellInfoSafe(spellID)
    name = name or entry.name or "Ability"
    icon = icon or entry.icon
    ns.Debug("CooldownFeed: %s ready! (via %s)", tostring(name), tostring(sourceTag or "cd"))
    CooldownFeed:PushReady(name, icon)
end

local function FeedSecretCooldownToWatcher(spellID, info)
    local w = AcquireWatcher(spellID)
    w.armedForReady = false
    local fed = false
    if C_Spell and C_Spell.GetSpellCooldownDuration and w.SetCooldownFromDurationObject then
        local okD, durObj = pcall(C_Spell.GetSpellCooldownDuration, spellID)
        if okD and (ns.IsSecret(durObj) or durObj ~= nil) then
            fed = pcall(w.SetCooldownFromDurationObject, w, durObj)
        end
    end
    if (not fed) and (not ns.IsSecret(info)) and type(info) == "table"
        and (ns.IsSecret(info.startTime) or info.startTime ~= nil)
        and (ns.IsSecret(info.duration) or info.duration ~= nil) then
        fed = pcall(w.SetCooldown, w, info.startTime, info.duration)
    end
    if fed then
        w.armedForReady = true
    end
    return fed
end

local function RecordPlayerCast(rawSpellID)
    if not rawSpellID or rawSpellID <= 0 then return end
    local now = GetTime()
    local resolved = ResolveTrackedSpellID(rawSpellID)
    state.recentCastAt[rawSpellID] = now
    if resolved then
        state.recentCastAt[resolved] = now
    end
    local sName = ns.GetSpellInfoSafe(resolved or rawSpellID) or ns.GetSpellInfoSafe(rawSpellID)
    if sName then
        state.recentCastByName[sName] = now
    end
    state.lastCastSpellID = resolved or rawSpellID
    state.lastCastName = sName
    state.lastCastAt = now
end

local function GetRecentCastTime(spellID, spellName)
    local t1 = spellID and state.recentCastAt[spellID] or 0
    local t2 = spellName and state.recentCastByName[spellName] or 0
    return (t1 > t2) and t1 or t2
end

local function WasRecentlyCast(spellID, spellName, now, windowSec)
    local ct = GetRecentCastTime(spellID, spellName)
    return ct > 0 and (now - ct) <= (windowSec or 0.75)
end

-- Resolves shared cooldown groups (e.g. Hunter Traps, Aimed Shot / Strider Kick):
-- returns true if `spellID` should be armed (disarming any older bystander sharing the same CD),
-- or false if `spellID` is a bystander of a more recently cast ability sharing this cooldown.
local function ReconcileSharedCooldownGroup(spellID, spellName, startTime, duration, now, fromCast)
    local myCastAt = GetRecentCastTime(spellID, spellName)
    local isMyCast = (fromCast == true) or (myCastAt > 0 and (now - myCastAt) <= 0.75)

    -- If another spell was just cast within 0.75s and THIS spell was NOT cast, it's a shared-CD bystander
    if not isMyCast and state.lastCastAt > 0 and (now - state.lastCastAt) <= 0.75 then
        local sameAsLast = (state.lastCastSpellID == spellID)
            or (spellName and state.lastCastName and spellName == state.lastCastName)
        if not sameAsLast then
            -- If cooldown started right around that other cast (or is secret), suppress this bystander!
            if not startTime or math.abs(startTime - state.lastCastAt) <= 0.75 then
                return false
            end
        end
    end

    -- Check against already-armed spells sharing the exact same (startTime, duration) bucket
    if startTime and duration and startTime > 0 and duration > 0 then
        local toDisarm = nil
        for otherID, other in pairs(state.armed) do
            if otherID ~= spellID and other.startTime and other.duration then
                if math.abs(other.startTime - startTime) <= 0.20 and math.abs(other.duration - duration) <= 0.20 then
                    local otherCastAt = other.castAt or GetRecentCastTime(otherID, other.name)
                    if myCastAt > otherCastAt + 0.01 then
                        -- This spell was cast more recently than the already-armed sibling: replace it!
                        toDisarm = toDisarm or {}
                        toDisarm[#toDisarm + 1] = otherID
                    elseif otherCastAt > myCastAt + 0.01 then
                        -- The already-armed sibling is the one the player actually used: suppress this one!
                        return false
                    else
                        -- Neither has a newer cast timestamp (e.g. post-/reload): keep the existing one to avoid duplicates
                        return false
                    end
                end
            end
        end
        if toDisarm then
            for i = 1, #toDisarm do
                local oldID = toDisarm[i]
                state.armed[oldID] = nil
                ClearWatcher(oldID)
            end
        end
    end

    return true
end

local function InspectSpellCooldown(rawSpellID, fromCast)
    local spellID = ResolveTrackedSpellID(rawSpellID)
    if not spellID then return end

    local minCD = GetMinCooldownSec()
    local now = GetTime()
    local info = GetCooldownInfoSafe(spellID)
    if not info then return end

    local infoSecret = ns.IsSecret(info)
    local isGCD = (not infoSecret) and (not ns.IsSecret(info.isOnGCD)) and (info.isOnGCD == true)
    local spellName, spellIcon = ns.GetSpellInfoSafe(spellID)

    -- Check charge-based spells safely (only track when 0 charges remain so multi-charge casts don't spam)
    local chargeInfo = GetChargeInfoSafe(spellID)
    if chargeInfo and not ns.IsSecret(chargeInfo.maxCharges) and not ns.IsSecret(chargeInfo.currentCharges) then
        local maxCh = ns.SafeNumber(chargeInfo.maxCharges) or 0
        local curCh = ns.SafeNumber(chargeInfo.currentCharges) or 0
        if maxCh > 1 then
            if curCh > 0 then
                if state.armed[spellID] and (now - (state.armed[spellID].armedAt or 0)) >= MIN_ARM_AGE_FOR_DONE then
                    AnnounceReady(spellID, "charge")
                end
                return
            elseif not ns.IsSecret(chargeInfo.cooldownStartTime) and not ns.IsSecret(chargeInfo.cooldownDuration) then
                local cStart = ns.SafeNumber(chargeInfo.cooldownStartTime) or 0
                local cDur = ns.SafeNumber(chargeInfo.cooldownDuration) or 0
                if cStart > 0 and cDur >= minCD then
                    if not ReconcileSharedCooldownGroup(spellID, spellName, cStart, cDur, now, fromCast) then
                        return
                    end
                    state.baseCooldownSec[spellID] = cDur
                    local existing = state.armed[spellID]
                    state.armed[spellID] = {
                        armedAt = (existing and existing.armedAt) or now,
                        readyAt = cStart + cDur,
                        startTime = cStart,
                        duration = cDur,
                        castAt = GetRecentCastTime(spellID, spellName),
                        isSecret = false,
                        name = spellName or (existing and existing.name),
                        icon = spellIcon or (existing and existing.icon),
                    }
                    EnsurePolling()
                    UpdateUpcomingQueue(now)
                end
                return
            end
        end
    end

    local isSecretTimer = infoSecret or ns.IsSecret(info.startTime) or ns.IsSecret(info.duration)

    if not isSecretTimer then
        local startTime = ns.SafeNumber(info.startTime) or 0
        local duration = ns.SafeNumber(info.duration) or 0
        local enabled = (not ns.IsSecret(info.isEnabled))
            and ((info.isEnabled == nil) or (info.isEnabled == true) or (info.isEnabled == 1))

        if enabled and (not isGCD) and startTime > 0 and duration >= minCD then
            if not ReconcileSharedCooldownGroup(spellID, spellName, startTime, duration, now, fromCast) then
                return
            end
            state.baseCooldownSec[spellID] = duration
            state.observedCooldownSec[spellID] = duration
            state.knownCooldownSpells[spellID] = true
            local existing = state.armed[spellID]
            state.armed[spellID] = {
                armedAt = (existing and existing.armedAt) or now,
                readyAt = startTime + duration,
                startTime = startTime,
                duration = duration,
                castAt = GetRecentCastTime(spellID, spellName),
                isSecret = false,
                hasWatcher = false,
                name = spellName or (existing and existing.name),
                icon = spellIcon or (existing and existing.icon),
            }
            ClearWatcher(spellID)
            EnsurePolling()
            UpdateUpcomingQueue(now)
        elseif state.armed[spellID] and (startTime == 0 or duration == 0 or isGCD) then
            local entry = state.armed[spellID]
            if (now - (entry.armedAt or 0)) >= MIN_ARM_AGE_FOR_DONE then
                AnnounceReady(spellID, "reset")
            end
        end
    else
        -- Secret cooldown values (Midnight 12.x combat/instance):
        -- Only arm spells the player actually cast (prevents shared-CD bystanders like other traps from firing!)
        if isGCD then return end
        local isMyCast = (fromCast == true) or WasRecentlyCast(spellID, spellName, now, 0.85)
        if not isMyCast then return end

        local cachedCD = QueryBaseCooldownSec(spellID)
        local effCD = state.observedCooldownSec[spellID] or cachedCD
        local eligible = (state.cdmSpells[spellID] ~= nil and (effCD == nil or effCD >= minCD))
            or (effCD ~= nil and effCD >= minCD)
        if not eligible then return end

        local existing = state.armed[spellID]
        if not existing or fromCast then
            local recentCast = GetRecentCastTime(spellID, spellName)
            local castStart = (recentCast > 0 and (now - recentCast) <= 0.35) and recentCast or now
            local fed = FeedSecretCooldownToWatcher(spellID, info)
            state.armed[spellID] = {
                armedAt = (existing and not fromCast and existing.armedAt) or now,
                readyAt = (effCD and effCD >= minCD) and (castStart + effCD) or nil,
                startTime = castStart,
                duration = effCD,
                castAt = recentCast,
                isSecret = true,
                hasWatcher = fed,
                name = spellName or (existing and existing.name),
                icon = spellIcon or (existing and existing.icon),
            }
            if state.armed[spellID].readyAt then
                EnsurePolling()
                UpdateUpcomingQueue(now)
            end
        end
    end
end

local function ScanAllActiveCooldowns()
    local checked = {}
    for sid in pairs(state.cdmSpells) do
        checked[sid] = true
        InspectSpellCooldown(sid, false)
    end
    for sid in pairs(state.armed) do
        if not checked[sid] then
            checked[sid] = true
            InspectSpellCooldown(sid, false)
        end
    end
    local mode = GetSourceMode()
    if mode == "ALL" or state.usingFallback then
        for sid in pairs(state.knownCooldownSpells) do
            if not checked[sid] then
                checked[sid] = true
                InspectSpellCooldown(sid, false)
            end
        end
    end
end

local function IsSpellOnRealCooldown(spellID, now)
    if state.armed[spellID] then
        return true
    end
    local info = GetCooldownInfoSafe(spellID)
    if not info or ns.IsSecret(info) then return false end
    if ns.IsSecret(info.startTime) or ns.IsSecret(info.duration) then return false end
    local isGCD = (not ns.IsSecret(info.isOnGCD)) and (info.isOnGCD == true)
    if isGCD then return false end
    local st = ns.SafeNumber(info.startTime) or 0
    local dur = ns.SafeNumber(info.duration) or 0
    if st > 0 and dur >= GetMinCooldownSec() and (st + dur) > (now + 0.10) then
        InspectSpellCooldown(spellID, false)
        return true
    end
    return false
end

local function CheckTrackedUsability(seedOnly)
    local now = GetTime()
    if IsPlayerInBlockedControlState(now) then
        state.wasBlockedControl = true
        return
    end
    if state.wasBlockedControl then
        state.wasBlockedControl = false
        seedOnly = true
    end

    local checked = {}
    local activated = nil
    local anyChanged = false

    local function checkOne(sid)
        if checked[sid] then return end
        checked[sid] = true
        if not IsPlayerKnownSpell(sid) then
            state.usableState[sid] = nil
            return
        end
        local nowAct = IsSpellActivatable(sid)
        local prevAct = state.usableState[sid]
        state.usableState[sid] = nowAct
        if not nowAct then
            state.isConditionalSpell[sid] = true
        end
        if prevAct ~= nil and prevAct ~= nowAct then
            anyChanged = true
            if (not seedOnly) and prevAct == false and nowAct == true then
                activated = activated or {}
                activated[#activated + 1] = sid
            end
        end
    end

    for sid in pairs(state.cdmSpells) do
        checkOne(sid)
    end
    for sid in pairs(state.armed) do
        checkOne(sid)
    end
    local mode = GetSourceMode()
    if mode == "ALL" or state.usingFallback then
        for sid in pairs(state.knownCooldownSpells) do
            checkOne(sid)
        end
    end

    -- Announce off-cooldown proc/reactive activations (ignore bulk >2 flips from stance/CC/mount)
    if activated and #activated <= 2 then
        local inCombat = UnitAffectingCombat and ns.SafeBool(select(2, pcall(UnitAffectingCombat, "player"))) or false
        for i = 1, #activated do
            local sid = activated[i]
            if not IsSpellOnRealCooldown(sid, now) then
                if inCombat or IsSpellOverlayedSafe(sid) then
                    if not (state.lastAnnouncedAt[sid] and (now - state.lastAnnouncedAt[sid]) < READY_DEBOUNCE_SEC) then
                        state.lastAnnouncedAt[sid] = now
                        local name, icon = ns.GetSpellInfoSafe(sid)
                        ns.Debug("CooldownFeed: %s ready! (via usable)", tostring(name or sid))
                        CooldownFeed:PushReady(name or "Ability", icon)
                    end
                end
            end
        end
    end

    if anyChanged or activated then
        UpdateUpcomingQueue(now)
    end
end

local function ClearAllArmed()
    for sid in pairs(state.armed) do
        ClearWatcher(sid)
    end
    wipe(state.armed)
    HideUpcomingQueue()
    StopPollingIfIdle()
end

--------------------------------------------------------------------------------
-- Public Lifecycle, Layout, Preview & Feature Registration
--------------------------------------------------------------------------------
function CooldownFeed:CancelTestTimers()
    for i = #ui.testTimers, 1, -1 do
        local t = ui.testTimers[i]
        if t and t.Cancel then t:Cancel() end
        ui.testTimers[i] = nil
    end
    if #ui.testUpcoming > 0 then
        wipe(ui.testUpcoming)
        UpdateUpcomingQueue(GetTime())
        StopPollingIfIdle()
    end
end

function CooldownFeed:RefreshUpcoming()
    for i = 1, #ui.queueRows do
        ui.queueRows[i].lastLayoutSig = nil
        ui.queueRows[i].cachedNameW = nil
    end
    ui.timerWidthCacheFont = nil
    UpdateUpcomingQueue(GetTime())
end

local RegisterCooldownEvents

function CooldownFeed:ApplyLayout()
    if not ui.overlay or not ns.db then return end
    local db = ns.db
    ui.overlay:ApplyPosition(CD_WIDTH, CD_HEIGHT, db.cdBgAlpha or 0)
    if IsCooldownFeedActive() then
        if ui.evFrame then RegisterCooldownEvents() end
        ui.container:Show()
    else
        self:CancelTestTimers()
        self:SetUnlocked(false)
        ClearAllArmed()
        for i = #ui.activeRows, 1, -1 do
            ReleaseRow(table.remove(ui.activeRows, i))
        end
        if ui.isScrolling and ui.container then
            ui.isScrolling = false
            ui.container:SetScript("OnUpdate", nil)
        end
        if ui.evFrame then ui.evFrame:UnregisterAllEvents() end
        ui.container:Hide()
    end
    self:ReflowActive()
end

function CooldownFeed:ReflowActive()
    if not ns.db then return end
    local db = ns.db
    local fontPath = ns.GetFontPath()
    local outlineFlag = ns.GetOutlineFlag()
    local fontSize = Clamp(db.cdFontSize or 16, 10, 28)
    local r, g, b = GetCooldownColor()
    for _, row in ipairs(ui.activeRows) do
        ApplyFontCached(row.textFS, "textFontKey", row, fontPath, fontSize, outlineFlag, db.shadow)
        row.textFS:SetTextColor(r, g, b, 1)
        row.fontSize = fontSize
        if row.hasIcon then
            row.iconSize = math.max(14, math.floor(fontSize * 1.05 + 0.5))
        end
        row.rowHeight = math.max(fontSize + 4, row.iconSize or 0)
        LayoutRow(row)
        PositionRow(row)
    end
    self:RefreshUpcoming()
end

function CooldownFeed:ResetPosition()
    if ui.overlay then ui.overlay:ResetPosition() end
end

function CooldownFeed:SetUnlocked(unlocked)
    if ui.overlay then ui.overlay:SetUnlocked(unlocked) end
end

function CooldownFeed:OnSourceChanged()
    ClearAllArmed()
    wipe(state.usableState)
    ScanCooldownManager()
    if GetSourceMode() == "ALL" or state.usingFallback then
        ScanSpellbookCooldowns()
    end
    ScanAllActiveCooldowns()
    CheckTrackedUsability(true)
end

function CooldownFeed:RunTestBurst()
    if not IsCooldownFeedActive() then return end
    self:CancelTestTimers()
    if ui.overlay and ui.overlay:IsUnlocked() then
        ui.overlay:SetUnlocked(false)
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
    end

    -- Prefer showing real abilities from the player's Cooldown Manager / Spellbook if available!
    local picks = {}
    for sid in pairs(state.cdmSpells) do
        local name, icon = ns.GetSpellInfoSafe(sid)
        if name then
            picks[#picks + 1] = { name = name, icon = icon }
            if #picks >= 3 then break end
        end
    end
    if #picks < 3 then
        for sid in pairs(state.knownCooldownSpells) do
            local name, icon = ns.GetSpellInfoSafe(sid)
            if name then
                local dup = false
                for i = 1, #picks do
                    if picks[i].name == name then dup = true; break end
                end
                if not dup then
                    picks[#picks + 1] = { name = name, icon = icon }
                    if #picks >= 3 then break end
                end
            end
        end
    end

    local fallbacks = {
        { name = "Rapid Fire",    icon = 132208 },
        { name = "Feign Death",   icon = 132293 },
        { name = "Bestial Wrath", icon = 132127 },
    }
    for i = 1, 3 do
        if not picks[i] then
            picks[i] = fallbacks[i]
        end
    end

    if ns.db and ns.db.cdShowUpcoming then
        -- Preview the upcoming queue counting down live and popping into the feed as each hits 0.0s!
        local now = GetTime()
        local lead = Clamp(ns.db.cdUpcomingLeadTime or 5, 2, 15)
        local testDelays = {
            math.min(1.4, lead * 0.45),
            math.min(2.8, lead * 0.72),
            math.min(4.2, lead * 0.95),
        }
        wipe(ui.testUpcoming)
        for i = 1, 3 do
            ui.testUpcoming[#ui.testUpcoming + 1] = {
                name = picks[i].name,
                icon = picks[i].icon,
                readyAt = now + testDelays[i],
            }
        end
        EnsurePolling()
        UpdateUpcomingQueue(now)
    else
        local delays = { 0.00, 0.55, 1.15 }
        for i = 1, 3 do
            local p = picks[i]
            local d = delays[i]
            if d == 0 or not (C_Timer and C_Timer.NewTimer) then
                self:PushReady(p.name, p.icon)
            else
                ui.testTimers[#ui.testTimers + 1] = C_Timer.NewTimer(d, function()
                    self:PushReady(p.name, p.icon)
                end)
            end
        end
    end
end

RegisterCooldownEvents = function()
    if not ui.evFrame then return end
    SafeRegister(ui.evFrame, "PLAYER_ENTERING_WORLD")
    SafeRegister(ui.evFrame, "SPELLS_CHANGED")
    SafeRegister(ui.evFrame, "PLAYER_SPECIALIZATION_CHANGED")
    SafeRegister(ui.evFrame, "TRAIT_CONFIG_UPDATED")
    SafeRegister(ui.evFrame, "PLAYER_TALENT_UPDATE")
    SafeRegister(ui.evFrame, "CHARACTER_POINTS_CHANGED")
    SafeRegister(ui.evFrame, "UPDATE_SHAPESHIFT_FORM")
    SafeRegister(ui.evFrame, "COOLDOWN_VIEWER_DATA_LOADED")
    SafeRegister(ui.evFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    SafeRegister(ui.evFrame, "SPELL_UPDATE_COOLDOWN")
    SafeRegister(ui.evFrame, "SPELL_UPDATE_CHARGES")
    SafeRegister(ui.evFrame, "SPELL_UPDATE_USABLE")
    SafeRegister(ui.evFrame, "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW")
    SafeRegister(ui.evFrame, "UNIT_SPELLCAST_SUCCEEDED")
    SafeRegister(ui.evFrame, "PLAYER_REGEN_DISABLED")
    SafeRegister(ui.evFrame, "PLAYER_REGEN_ENABLED")
end

function CooldownFeed:Init()
    ui.overlay = ns.UI.CreateMovableOverlay({
        key = "cooldown",
        featureKey = "feeds",
        frameName = "CombeeCooldownFeedFrame",
        hasBg = true,
        guideText = "Cooldown Feed\n|cff9cd8ffDrag to move  •  Right-click to lock|r",
        fillColor = { 0.12, 0.24, 0.42 },
        fillAlpha = 0.26,
        borderColor = { 0.45, 0.85, 1.00 },
        borderAlpha = 0.85,
        textColor = { 0.88, 0.96, 1.00, 0.96 },
        lockMsg = "Cooldown Feed position locked.",
        dbKeys = { point = "cdPoint", relPoint = "cdRelPoint", x = "cdX", y = "cdY" },
        onResetPosition = function() self:ApplyLayout() end,
    })
    ui.container = ui.overlay.frame

    ui.queueFrame = CreateFrame("Frame", nil, ui.container)
    ui.queueFrame:SetSize(CD_WIDTH, 120)
    ui.queueFrame:SetPoint("TOP", ui.container, "BOTTOM", 0, -4)
    ui.queueFrame:EnableMouse(false)
    ui.queueFrame:Hide()

    ui.evFrame = CreateFrame("Frame")
    ui.evFrame:SetScript("OnEvent", function(_, event, a1, _, a3)
        if not IsCooldownFeedActive() then return end

        if event == "UNIT_SPELLCAST_SUCCEEDED" then
            if ns.SafeString(a1) == "player" then
                local sid = ns.SafeNumber(a3)
                if sid and sid > 0 then
                    RecordPlayerCast(sid)
                    -- Delay 0.05s so C_Spell.GetSpellCooldown reflects the newly triggered cooldown!
                    if C_Timer and C_Timer.After then
                        C_Timer.After(0.05, function()
                            if IsCooldownFeedActive() then
                                InspectSpellCooldown(sid, true)
                            end
                        end)
                    else
                        InspectSpellCooldown(sid, true)
                    end
                end
            end
        elseif event == "SPELL_UPDATE_USABLE" or event == "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW" then
            CheckTrackedUsability(false)
        elseif event == "UPDATE_SHAPESHIFT_FORM" then
            state.usableSuppressUntil = GetTime() + 0.35
            CheckTrackedUsability(true)
        elseif event == "PLAYER_REGEN_DISABLED" then
            UpdateUpcomingQueue(GetTime())
        elseif event == "SPELL_UPDATE_COOLDOWN" or event == "SPELL_UPDATE_CHARGES" or event == "PLAYER_REGEN_ENABLED" then
            local sid = ns.SafeNumber(a1)
            if sid and sid > 0 then
                InspectSpellCooldown(sid, false)
            else
                ScanAllActiveCooldowns()
            end
            UpdateUpcomingQueue(GetTime())
        else
            -- PLAYER_ENTERING_WORLD / SPELLS_CHANGED / TRAIT_CONFIG_UPDATED / COOLDOWN_VIEWER_*
            state.usableSuppressUntil = GetTime() + 0.80
            ScanCooldownManager()
            if GetSourceMode() == "ALL" or state.usingFallback then
                ScanSpellbookCooldowns()
            end
            CheckTrackedUsability(true)
            if ns.Options and ns.Options.Refresh then
                ns.Options:Refresh()
            end
        end
    end)

    ScanCooldownManager()
    if GetSourceMode() == "ALL" or state.usingFallback then
        ScanSpellbookCooldowns()
    end
    CheckTrackedUsability(true)
    self:ApplyLayout()
end

function CooldownFeed:OnCombatStart()
    self:CancelTestTimers()
    UpdateUpcomingQueue(GetTime())
end

function CooldownFeed:SetFeatureActive(activeFlag)
    if not activeFlag then
        self:CancelTestTimers()
        self:SetUnlocked(false)
        ClearAllArmed()
        for i = #ui.activeRows, 1, -1 do
            ReleaseRow(table.remove(ui.activeRows, i))
        end
        if ui.isScrolling and ui.container then
            ui.isScrolling = false
            ui.container:SetScript("OnUpdate", nil)
        end
        if ui.evFrame then ui.evFrame:UnregisterAllEvents() end
        if ui.container then ui.container:Hide() end
    else
        ScanCooldownManager()
        if GetSourceMode() == "ALL" or state.usingFallback then
            ScanSpellbookCooldowns()
        end
        CheckTrackedUsability(true)
        self:ApplyLayout()
    end
end
