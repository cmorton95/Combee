local ADDON, ns = ...

--------------------------------------------------------------------------------
-- BuffImpact — Tooltip Effect Resolver & CombatLedger Buff Analyzer (OOP Class)
--
-- Parses offensive buff tooltips, queries player combat stats/talents, and
-- computes estimated buff damage contributions directly from `CombatLedger`'s
-- `DamageEvent` and `AuraEvent` objects.
--------------------------------------------------------------------------------

local Clamp = ns.Clamp
local CanonicalSpellName = ns.CanonicalSpellName
local SpellCatalog = ns.SpellCatalog
local DamageEvent = ns.DamageEvent

local CLASS_RATIOS = {
    HUNTER  = { strToMAP = 1, agiToMAP = 1, agiToRAP = 2, agiPerCrit = 53, intPerSpellCrit = 60.0 },
    WARRIOR = { strToMAP = 2, agiToMAP = 0, agiToRAP = 0, agiPerCrit = 20, intPerSpellCrit = 60.0 },
    ROGUE   = { strToMAP = 1, agiToMAP = 1, agiToRAP = 1, agiPerCrit = 29, intPerSpellCrit = 60.0 },
    PALADIN = { strToMAP = 2, agiToMAP = 0, agiToRAP = 0, agiPerCrit = 20, intPerSpellCrit = 54.0 },
    SHAMAN  = { strToMAP = 2, agiToMAP = 0, agiToRAP = 0, agiPerCrit = 20, intPerSpellCrit = 59.5 },
    DRUID   = { strToMAP = 2, agiToMAP = 1, agiToRAP = 0, agiPerCrit = 20, intPerSpellCrit = 60.0 },
    MAGE    = { strToMAP = 1, agiToMAP = 0, agiToRAP = 0, agiPerCrit = 20, intPerSpellCrit = 59.5 },
    WARLOCK = { strToMAP = 1, agiToMAP = 0, agiToRAP = 0, agiPerCrit = 20, intPerSpellCrit = 60.6 },
    PRIEST  = { strToMAP = 1, agiToMAP = 0, agiToRAP = 0, agiPerCrit = 20, intPerSpellCrit = 59.2 },
}

local TRACKING_TO_CREATURE = {
    ["Track Beasts"]     = "Beast",
    ["Track Demons"]     = "Demon",
    ["Sense Demons"]     = "Demon",
    ["Track Dragonkin"]  = "Dragonkin",
    ["Track Elementals"] = "Elemental",
    ["Track Giants"]     = "Giant",
    ["Track Humanoids"]  = "Humanoid",
    ["Track Undead"]     = "Undead",
    ["Sense Undead"]     = "Undead",
}

local TOOLTIP_CREATURE_PATTERNS = {
    { "against beasts",     "Beast" },
    { "against demons",     "Demon" },
    { "against dragonkin",  "Dragonkin" },
    { "against elementals", "Elemental" },
    { "against giants",     "Giant" },
    { "against humanoids",  "Humanoid" },
    { "against undead",     "Undead" },
}

local SCHOOL_PCT_PATTERNS = {
    { "holy damage[^%d%.]*(%d+%.?%d*)%%",   2 },
    { "fire damage[^%d%.]*(%d+%.?%d*)%%",   4 },
    { "nature damage[^%d%.]*(%d+%.?%d*)%%", 8 },
    { "frost damage[^%d%.]*(%d+%.?%d*)%%",  16 },
    { "shadow damage[^%d%.]*(%d+%.?%d*)%%", 32 },
    { "arcane damage[^%d%.]*(%d+%.?%d*)%%", 64 },
}

local ENEMY_UNITS = { "target", "softenemy" }

local function GetSafePlayerLevel()
    if UnitLevel then
        local ok, rawLvl = pcall(UnitLevel, "player")
        local lvl = ok and ns.SafeNumber(rawLvl) or nil
        if lvl and lvl > 0 then
            return lvl
        end
    end
    return 60
end

local BuffImpactClass = ns.Class("BuffImpact")
ns.BuffImpactClass = BuffImpactClass

function BuffImpactClass:Init()
    self.baseSpellEffectCache    = {} -- [spellID | buffName] = parsed GetSpellByID fallback effects (or false)
    self.cachedTalents           = {} -- [talentName] = { rank = n, icon = tex }
    self.lastHostileCreatureType = nil
end

--------------------------------------------------------------------------------
-- Tooltip Parsing & Offensive Effect Extraction
--------------------------------------------------------------------------------
local function HasAnyOffensiveEffect(e)
    if not e then return false end
    if (e.str or 0) > 0
        or (e.agi or 0) > 0
        or (e.int or 0) > 0
        or (e.map or 0) > 0
        or (e.rap or 0) > 0
        or (e.sp or 0) > 0
        or (e.meleeHaste or 0) > 0
        or (e.rangedHaste or 0) > 0
        or (e.spellHaste or 0) > 0
        or (e.physCrit or 0) > 0
        or (e.spellCrit or 0) > 0
        or (e.dmgPct or 0) > 0
        or (e.mapPct or 0) > 0
        or (e.rapPct or 0) > 0
        or (e.statPct or 0) > 0 then
        return true
    end
    if e.schoolDmgPct then
        for _, v in pairs(e.schoolDmgPct) do
            if v and v > 0 then return true end
        end
    end
    return false
end

local function ApplyFallbackDefaults(e, fb)
    if not fb then return end
    if not HasAnyOffensiveEffect(e) then
        for k, v in pairs(fb) do
            if k ~= "duration" then
                e[k] = v
            end
        end
    end
    if not e.duration and fb.duration then
        e.duration = fb.duration
    end
end

local function ParseTooltipText(text, buffName)
    local e = {
        str = 0, agi = 0, int = 0,
        map = 0, rap = 0, sp = 0,
        meleeHaste = 0, rangedHaste = 0, spellHaste = 0,
        physCrit = 0, spellCrit = 0,
        dmgPct = 0, mapPct = 0, rapPct = 0, statPct = 0,
        schoolDmgPct = nil,
        targetType = nil,
        duration = nil,
    }

    local lower = (text or ""):lower()
    local fb = buffName and SpellCatalog.KNOWN_BUFF_DEFAULTS[buffName]

    local durSec = lower:match("for (%d+)%s*sec") or lower:match("lasts (%d+)%s*sec")
    if durSec then
        e.duration = tonumber(durSec)
    else
        local durMin = lower:match("for (%d+)%s*min") or lower:match("lasts (%d+)%s*min")
        if durMin then
            e.duration = (tonumber(durMin) or 0) * 60
        end
    end

    local mentionsPet = lower:find("your pet", 1, true) or lower:find("pet's ", 1, true)
    local withoutPet = lower:gsub("your pet's?", ""):gsub("pet's ", "")
    local mentionsPlayer = withoutPet:find("you ", 1, true)
        or withoutPet:find("your ", 1, true)
        or withoutPet:find("hunter", 1, true)
        or withoutPet:find("party", 1, true)
        or withoutPet:find("raid", 1, true)
    local isPetOnly = mentionsPet and not mentionsPlayer
    local isPenaltyOnly = (lower:find("reduces ", 1, true) or lower:find("decreased ", 1, true) or lower:find("less damage", 1, true))
        and not (lower:find("increases ", 1, true) or lower:find("increased ", 1, true) or lower:find("bonus", 1, true))
    if isPetOnly or isPenaltyOnly then
        ApplyFallbackDefaults(e, fb)
        return e
    end

    for i = 1, #TOOLTIP_CREATURE_PATTERNS do
        local pat = TOOLTIP_CREATURE_PATTERNS[i]
        if lower:find(pat[1], 1, true) then
            e.targetType = pat[2]
            break
        end
    end

    local allStats = lower:match("all attributes[^%d%.]*(%d+)")
        or lower:match("all stats[^%d%.]*(%d+)")
        or lower:match("all your stats[^%d%.]*(%d+)")
        or lower:match("attributes increased by (%d+)")
    if allStats
        and not lower:match("all attributes[^%d%.]*%d+%%")
        and not lower:match("all [a-z%s]*stats[^%d%.]*%d+%%") then
        local n = tonumber(allStats) or 0
        e.str = e.str + n
        e.agi = e.agi + n
        e.int = e.int + n
    end

    local str = lower:match("strength[^%d%.]*(%d+)")
    if str and not lower:match("strength[^%d%.]*%d+%%") then e.str = e.str + (tonumber(str) or 0) end

    local agi = lower:match("agility[^%d%.]*(%d+)")
    if agi and not lower:match("agility[^%d%.]*%d+%%") then e.agi = e.agi + (tonumber(agi) or 0) end

    local intel = lower:match("intellect[^%d%.]*(%d+)")
    if intel and not lower:match("intellect[^%d%.]*%d+%%") then e.int = e.int + (tonumber(intel) or 0) end

    local statPct = lower:match("total stats[^%d%.]*(%d+)%%")
        or lower:match("all attributes[^%d%.]*(%d+)%%")
        or lower:match("all stats[^%d%.]*(%d+)%%")
    if statPct then e.statPct = e.statPct + (tonumber(statPct) or 0) / 100 end

    local bothAP = lower:match("melee and ranged attack power[^%d%.]*(%d+)")
        or lower:match("ranged and melee attack power[^%d%.]*(%d+)")
    if bothAP and not lower:match("attack power[^%d%.]*%d+%%") then
        local n = tonumber(bothAP) or 0
        e.map = e.map + n
        e.rap = e.rap + n
    else
        local rap = lower:match("ranged attack power[^%d%.]*(%d+)")
        if rap and not lower:match("ranged attack power[^%d%.]*%d+%%") then
            e.rap = e.rap + (tonumber(rap) or 0)
        end

        local map = lower:match("melee attack power[^%d%.]*(%d+)")
        if map and not lower:match("melee attack power[^%d%.]*%d+%%") then
            e.map = e.map + (tonumber(map) or 0)
        end

        if not rap and not map then
            local genAP = lower:match("attack power[^%d%.]*(%d+)")
            if genAP and not lower:match("attack power[^%d%.]*%d+%%") then
                local n = tonumber(genAP) or 0
                e.map = e.map + n
                e.rap = e.rap + n
            end
        end
    end

    local bothApPct = lower:match("melee and ranged attack power[^%d%.]*(%d+)%%")
        or lower:match("ranged and melee attack power[^%d%.]*(%d+)%%")
    local rapPct = lower:match("ranged attack power[^%d%.]*(%d+)%%")
    local mapPct = lower:match("melee attack power[^%d%.]*(%d+)%%")
    if bothApPct then
        local p = (tonumber(bothApPct) or 0) / 100
        e.mapPct = e.mapPct + p
        e.rapPct = e.rapPct + p
    else
        if rapPct then
            e.rapPct = e.rapPct + (tonumber(rapPct) or 0) / 100
        end
        if mapPct then
            e.mapPct = e.mapPct + (tonumber(mapPct) or 0) / 100
        end
        if not rapPct and not mapPct then
            local genApPct = lower:match("attack power[^%d%.]*(%d+)%%")
            if genApPct then
                local p = (tonumber(genApPct) or 0) / 100
                e.mapPct = e.mapPct + p
                e.rapPct = e.rapPct + p
            end
        end
    end

    local sp = lower:match("damage and healing done by magical spells and effects[^%d%.]*(%d+)")
        or lower:match("damage done by magical spells and effects[^%d%.]*(%d+)")
        or lower:match("spell damage[^%d%.]*(%d+)")
        or lower:match("spell power[^%d%.]*(%d+)")
    if sp and not lower:match("spell damage[^%d%.]*%d+%%") then
        e.sp = e.sp + (tonumber(sp) or 0)
    end

    local explicitUnivHaste = lower:match("casting and attack speed[^%d%.]*(%d+)%%")
        or lower:match("attack and casting speed[^%d%.]*(%d+)%%")
        or lower:match("melee, ranged, and spell casting speed[^%d%.]*(%d+)%%")
    if explicitUnivHaste then
        local h = (tonumber(explicitUnivHaste) or 0) / 100
        e.meleeHaste = e.meleeHaste + h
        e.rangedHaste = e.rangedHaste + h
        e.spellHaste = e.spellHaste + h
    else
        local spHaste = lower:match("spell haste[^%d%.]*(%d+)%%")
            or lower:match("spell casting speed[^%d%.]*(%d+)%%")
            or lower:match("casting speed[^%d%.]*(%d+)%%")
        if spHaste then
            e.spellHaste = e.spellHaste + (tonumber(spHaste) or 0) / 100
        end

        local bothHaste = lower:match("melee and ranged attack speed[^%d%.]*(%d+)%%")
            or lower:match("ranged and melee attack speed[^%d%.]*(%d+)%%")
        if bothHaste then
            local h = (tonumber(bothHaste) or 0) / 100
            e.meleeHaste = e.meleeHaste + h
            e.rangedHaste = e.rangedHaste + h
        else
            local rHaste = lower:match("ranged attack speed[^%d%.]*(%d+)%%")
                or lower:match("ranged haste[^%d%.]*(%d+)%%")
            if rHaste then e.rangedHaste = e.rangedHaste + (tonumber(rHaste) or 0) / 100 end

            local mHaste = lower:match("melee attack speed[^%d%.]*(%d+)%%")
                or lower:match("melee haste[^%d%.]*(%d+)%%")
            if mHaste then e.meleeHaste = e.meleeHaste + (tonumber(mHaste) or 0) / 100 end

            if not rHaste and not mHaste then
                local genAtkHaste = lower:match("attack speed[^%d%.]*(%d+)%%")
                if genAtkHaste then
                    local h = (tonumber(genAtkHaste) or 0) / 100
                    e.meleeHaste = e.meleeHaste + h
                    e.rangedHaste = e.rangedHaste + h
                elseif not spHaste then
                    local genHaste = lower:match("haste[^%d%.]*(%d+)%%")
                    if genHaste then
                        local h = (tonumber(genHaste) or 0) / 100
                        e.meleeHaste = e.meleeHaste + h
                        e.rangedHaste = e.rangedHaste + h
                        e.spellHaste = e.spellHaste + h
                    end
                end
            end
        end
    end

    local spellCrit = lower:match("critical strike with spells[^%d%.]*(%d+%.?%d*)%%")
        or lower:match("spell critical strike chance[^%d%.]*(%d+%.?%d*)%%")
    if spellCrit then e.spellCrit = e.spellCrit + (tonumber(spellCrit) or 0) / 100 end

    local physCrit = lower:match("critical strike chance[^%d%.]*(%d+%.?%d*)%%")
        or lower:match("chance to get a critical strike[^%d%.]*(%d+%.?%d*)%%")
    if physCrit and not lower:match("critical strike with spells") then
        e.physCrit = e.physCrit + (tonumber(physCrit) or 0) / 100
    end

    if not lower:find("damage taken", 1, true) then
        local matchedSchool = false
        for i = 1, #SCHOOL_PCT_PATTERNS do
            local spPat = SCHOOL_PCT_PATTERNS[i]
            local val = lower:match(spPat[1])
            if val then
                local pct = (tonumber(val) or 0) / 100
                if pct > 0 then
                    e.schoolDmgPct = e.schoolDmgPct or {}
                    e.schoolDmgPct[spPat[2]] = (e.schoolDmgPct[spPat[2]] or 0) + pct
                    matchedSchool = true
                end
            end
        end

        if not matchedSchool then
            local dmgPct = lower:match("all damage[^%d%.]*(%d+%.?%d*)%%")
                or lower:match("damage done[^%d%.]*(%d+%.?%d*)%%")
                or lower:match("physical damage[^%d%.]*(%d+%.?%d*)%%")
                or lower:match("(%d+%.?%d*)%% melee damage")
                or lower:match("(%d+%.?%d*)%% bonus to .*damage")
            if dmgPct then e.dmgPct = e.dmgPct + (tonumber(dmgPct) or 0) / 100 end
        end
    end

    ApplyFallbackDefaults(e, fb)
    return e
end

local function ExtractTooltipLines(tooltipData)
    if ns.IsSecret(tooltipData) then return nil, true end
    if type(tooltipData) ~= "table" then return nil, false end
    local lines = tooltipData.lines
    if ns.IsSecret(lines) then return nil, true end
    if type(lines) ~= "table" then return nil, false end

    local parts = {}
    local sawSecretLine = false
    for i = 2, #lines do
        local line = lines[i]
        if ns.IsSecret(line) then
            sawSecretLine = true
        elseif type(line) == "table" then
            if ns.IsSecret(line.leftText) then
                sawSecretLine = true
            else
                local left = ns.SafeString(line.leftText)
                if left and left ~= "" then
                    parts[#parts + 1] = left
                end
            end
        end
    end
    if #parts == 0 then return nil, sawSecretLine end
    return table.concat(parts, " "), sawSecretLine
end

function BuffImpactClass:GetBuffEffectsForUnit(spellID, buffName, unit, buffIndex)
    if (not spellID) and buffName and (unit == nil or unit == "player") then
        local _, _, resolvedID = ns.GetSpellInfoSafe(buffName)
        spellID = resolvedID
    end

    -- Live unit-buff scans (`buffIndex ~= nil`) parse the actual unit aura tooltip directly so
    -- talented buffs (`Improved Blessing of Might`) and multi-stack buffs (`Vengeance`) are never
    -- shadowed by an untalented 1-stack `GetSpellByID` cache entry.
    if buffIndex and C_TooltipInfo and C_TooltipInfo.GetUnitBuff then
        local ok, data = pcall(C_TooltipInfo.GetUnitBuff, unit or "player", buffIndex)
        if ok then
            local liveText, liveSecret = ExtractTooltipLines(data)
            if liveText then
                local liveParsed = ParseTooltipText(liveText, buffName)
                if HasAnyOffensiveEffect(liveParsed) then
                    return liveParsed, false
                end
                return nil, liveSecret
            elseif liveSecret then
                local fb = buffName and SpellCatalog.KNOWN_BUFF_DEFAULTS[buffName]
                if fb then
                    local fbParsed = ParseTooltipText(nil, buffName)
                    if HasAnyOffensiveEffect(fbParsed) then
                        return fbParsed, false
                    end
                end
                return nil, true
            end
        end
    end

    local cacheKey = spellID or buffName
    if cacheKey and self.baseSpellEffectCache[cacheKey] ~= nil then
        local cached = self.baseSpellEffectCache[cacheKey]
        if cached ~= false then
            return cached, false
        end
        return nil, false
    end

    local text = nil
    local tooltipWasSecret = false
    if spellID and C_TooltipInfo and C_TooltipInfo.GetSpellByID then
        local ok, data = pcall(C_TooltipInfo.GetSpellByID, spellID)
        if ok then
            local t, sec = ExtractTooltipLines(data)
            text = t
            if sec then tooltipWasSecret = true end
        end
    end

    local parsed = ParseTooltipText(text, buffName)
    if HasAnyOffensiveEffect(parsed) then
        if cacheKey and text ~= nil and not tooltipWasSecret then
            self.baseSpellEffectCache[cacheKey] = parsed
        end
        return parsed, false
    end

    if cacheKey and text ~= nil and not tooltipWasSecret then
        self.baseSpellEffectCache[cacheKey] = false
    end
    return nil, tooltipWasSecret
end

function BuffImpactClass:ResolveActivatedBuffEffects(spellID, buffName, unit, buffIndex)
    local effects = self:GetBuffEffectsForUnit(spellID, buffName, unit, buffIndex)
    if not effects then return nil end

    if (unit == nil or unit == "player") and buffName == "Berserking" and UnitHealth and UnitHealthMax then
        local okH, hp = pcall(UnitHealth, "player")
        local okM, maxHp = pcall(UnitHealthMax, "player")
        local h = okH and ns.SafeNumber(hp)
        local m = okM and ns.SafeNumber(maxHp)
        if h and m and m > 0 then
            local pct = h / m
            local haste = Clamp(0.10 + (1.0 - pct) * (0.20 / 0.60), 0.10, 0.30)
            return {
                str = 0, agi = 0, int = 0, map = 0, rap = 0, sp = 0,
                meleeHaste = haste, rangedHaste = haste, spellHaste = haste,
                physCrit = 0, spellCrit = 0, dmgPct = 0, mapPct = 0, rapPct = 0, statPct = 0,
                duration = effects.duration or 10,
            }
        end
    end
    return effects
end

-- Scans readable helpful auras on any unit ("player", "party1..4", "raid1..40").
function BuffImpactClass:ScanUnitHelpfulAuras(unit, nameSetOut, standingOnlyBaseline)
    local targetUnit = unit or "player"
    local allAuras = {}
    local offensiveBuffs = {}
    local foundNames = {}
    local standingNames = {}
    local sawSecret = false

    if not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then
        if nameSetOut and not standingOnlyBaseline then wipe(nameSetOut) end
        return allAuras, offensiveBuffs, false, standingNames
    end

    for i = 1, 40 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, targetUnit, i, "HELPFUL")
        if not ok then break end
        if ns.IsSecret(aura) then
            sawSecret = true
            break
        end
        if not aura then break end
        if ns.IsSecret(aura.name) then
            sawSecret = true
        else
            local name = ns.SafeString(aura.name)
            if name then
                foundNames[name] = true
                local sid = ns.SafeNumber(aura.spellId)
                local icon = ns.SafeNumber(aura.icon)
                local instanceID = ns.SafeNumber(aura.auraInstanceID)
                local auraDur = ns.SafeNumber(aura.duration)
                local auraExp = ns.SafeNumber(aura.expirationTime)
                if auraDur == nil or auraDur == 0 or auraDur > 45 then
                    standingNames[name] = true
                end

                local effects, tipSecret = self:GetBuffEffectsForUnit(sid, name, targetUnit, i)
                if tipSecret and not effects then
                    sawSecret = true
                end

                local record = {
                    name           = name,
                    spellID        = sid,
                    icon           = icon,
                    instanceID     = instanceID,
                    auraDuration   = auraDur,
                    auraExpiration = auraExp,
                    effects        = effects,
                }
                allAuras[name] = record
                if effects then
                    offensiveBuffs[name] = record
                end
            end
        end
    end

    if nameSetOut and not sawSecret then
        if standingOnlyBaseline then
            for k in pairs(standingNames) do
                nameSetOut[k] = true
            end
        else
            wipe(nameSetOut)
            for k in pairs(foundNames) do
                nameSetOut[k] = true
            end
        end
    end
    return allAuras, offensiveBuffs, sawSecret, standingNames
end

--------------------------------------------------------------------------------
-- Talent, Tracking & Creature-Type Context Helpers
--------------------------------------------------------------------------------
function BuffImpactClass:RefreshTalents()
    wipe(self.cachedTalents)
    if not GetNumTalentTabs or not GetTalentInfo then return end

    local okTabs, numTabs = pcall(GetNumTalentTabs)
    numTabs = okTabs and ns.SafeNumber(numTabs) or 0
    for tab = 1, numTabs do
        local okNum, numTalents = pcall(GetNumTalents, tab)
        numTalents = okNum and ns.SafeNumber(numTalents) or 0
        for idx = 1, numTalents do
            local okT, name, icon, _, _, rank = pcall(GetTalentInfo, tab, idx)
            if okT then
                local tName = ns.SafeString(name)
                local tRank = ns.SafeNumber(rank)
                local tIcon = ns.SafeNumber(icon) or ns.SafeString(icon)
                if tName and tRank and tRank > 0 then
                    self.cachedTalents[tName] = { rank = tRank, icon = tIcon }
                end
            end
        end
    end
end

local function GetActiveTrackedCreatureTypes()
    local tracked = {}
    local trackedIcon = nil

    if C_Minimap and C_Minimap.GetNumTrackingTypes and C_Minimap.GetTrackingInfo then
        local okN, n = pcall(C_Minimap.GetNumTrackingTypes)
        n = okN and ns.SafeNumber(n) or 0
        for i = 1, n do
            local okI, r1, r2, r3 = pcall(C_Minimap.GetTrackingInfo, i)
            if okI then
                local tName, tTex, tActive
                if not ns.IsSecret(r1) and type(r1) == "table" then
                    tName = ns.SafeString(r1.name)
                    tTex = ns.SafeNumber(r1.texture) or ns.SafeString(r1.texture)
                    tActive = ns.SafeBool(r1.active)
                else
                    tName = ns.SafeString(r1)
                    tTex = ns.SafeNumber(r2) or ns.SafeString(r2)
                    tActive = ns.SafeBool(r3)
                end

                if tActive and tName and TRACKING_TO_CREATURE[tName] then
                    tracked[TRACKING_TO_CREATURE[tName]] = true
                    trackedIcon = trackedIcon or tTex
                end
            end
        end
    end

    if not next(tracked) and GetTrackingTexture then
        local okTex, tex = pcall(GetTrackingTexture)
        if okTex and not ns.IsSecret(tex) and tex then
            for trackName, cType in pairs(TRACKING_TO_CREATURE) do
                local _, sIcon = ns.GetSpellInfoSafe(trackName)
                if sIcon and sIcon == tex then
                    tracked[cType] = true
                    trackedIcon = tex
                    break
                end
            end
        end
    end

    return tracked, trackedIcon
end

function BuffImpactClass:RefreshCurrentTargetCreatureType(resetCached)
    if resetCached then
        self.lastHostileCreatureType = nil
    end
    if not UnitCreatureType then
        return self.lastHostileCreatureType
    end
    for i = 1, #ENEMY_UNITS do
        local unit = ENEMY_UNITS[i]
        if ns.IsUnitLiveHostile(unit) then
            local okCT, cType = pcall(UnitCreatureType, unit)
            cType = okCT and ns.SafeString(cType) or nil
            if cType and cType ~= "" then
                self.lastHostileCreatureType = cType
                return cType
            end
        end
    end
    return self.lastHostileCreatureType
end

function BuffImpactClass:GetCurrentTargetCreatureType()
    return self.lastHostileCreatureType or self:RefreshCurrentTargetCreatureType(false)
end

--------------------------------------------------------------------------------
-- Player & Actor Stat Models + CombatLedger Contribution Calculators
--------------------------------------------------------------------------------
local function GetPlayerCombatStats()
    local rawClass = nil
    if UnitClass then
        local okC, _, cf = pcall(UnitClass, "player")
        rawClass = okC and ns.SafeString(cf) or nil
    end
    local ratios = (rawClass and CLASS_RATIOS[rawClass]) or CLASS_RATIOS.HUNTER

    local level = GetSafePlayerLevel()
    local lvlScale = Clamp(level / 60, 0.35, 1.0)
    local agiPerCrit = math.max(10, ratios.agiPerCrit * lvlScale)
    local intPerSpellCrit = math.max(20, ratios.intPerSpellCrit * lvlScale)

    local meleeDPS = 40
    if UnitDamage and UnitAttackSpeed then
        local okD, minD, maxD = pcall(UnitDamage, "player")
        local okS, mhSpd = pcall(UnitAttackSpeed, "player")
        local mn = okD and ns.SafeNumber(minD)
        local mx = okD and ns.SafeNumber(maxD)
        local sp = okS and ns.SafeNumber(mhSpd)
        if mn and mx and sp and sp > 0 then
            meleeDPS = math.max(15, ((mn + mx) * 0.5) / sp)
        end
    end

    local rangedDPS = 40
    if UnitRangedDamage then
        local okR, rSpd, rMin, rMax = pcall(UnitRangedDamage, "player")
        local sp = okR and ns.SafeNumber(rSpd)
        local mn = okR and ns.SafeNumber(rMin)
        local mx = okR and ns.SafeNumber(rMax)
        if mn and mx and sp and sp > 0 then
            rangedDPS = math.max(15, ((mn + mx) * 0.5) / sp)
        end
    end

    local baseMAP = 0
    if UnitAttackPower then
        local okA, bAP, posAP, negAP = pcall(UnitAttackPower, "player")
        if okA then
            baseMAP = math.max(0, (ns.SafeNumber(bAP) or 0) + (ns.SafeNumber(posAP) or 0) + (ns.SafeNumber(negAP) or 0))
        end
    end

    local baseRAP = baseMAP
    if UnitRangedAttackPower then
        local okRA, rAP, posRAP, negRAP = pcall(UnitRangedAttackPower, "player")
        if okRA and ns.SafeNumber(rAP) then
            baseRAP = math.max(0, (ns.SafeNumber(rAP) or 0) + (ns.SafeNumber(posRAP) or 0) + (ns.SafeNumber(negRAP) or 0))
        end
    end

    local totalStr, totalAgi, totalInt = 0, 0, 0
    if UnitStat then
        local ok1, s1 = pcall(UnitStat, "player", 1)
        local ok2, s2 = pcall(UnitStat, "player", 2)
        local ok4, s4 = pcall(UnitStat, "player", 4)
        totalStr = (ok1 and ns.SafeNumber(s1)) or 0
        totalAgi = (ok2 and ns.SafeNumber(s2)) or 0
        totalInt = (ok4 and ns.SafeNumber(s4)) or 0
    end

    local physCrit = 0.10
    if GetCritChance then
        local okC, c = pcall(GetCritChance)
        local cn = okC and ns.SafeNumber(c)
        if cn then physCrit = Clamp(cn / 100, 0, 0.95) end
    end

    local rangedCrit = physCrit
    if GetRangedCritChance then
        local okRC, rc = pcall(GetRangedCritChance)
        local rcn = okRC and ns.SafeNumber(rc)
        if rcn then rangedCrit = Clamp(rcn / 100, 0, 0.95) end
    end

    local spellCrit = 0.08
    if GetSpellCritChance then
        local best = 0
        for school = 2, 7 do
            local okSC, sc = pcall(GetSpellCritChance, school)
            local scn = okSC and ns.SafeNumber(sc)
            if scn and scn > best then best = scn end
        end
        if best > 0 then spellCrit = Clamp(best / 100, 0, 0.95) end
    end

    local spellPower = 0
    if GetSpellBonusDamage then
        for school = 2, 7 do
            local okSP, sp = pcall(GetSpellBonusDamage, school)
            local spn = okSP and ns.SafeNumber(sp)
            if spn and spn > spellPower then spellPower = spn end
        end
    end

    return {
        ratios          = ratios,
        agiPerCrit      = agiPerCrit,
        intPerSpellCrit = intPerSpellCrit,
        meleeDPS        = meleeDPS,
        rangedDPS       = rangedDPS,
        baseMAP         = baseMAP,
        baseRAP         = baseRAP,
        totalStr        = totalStr,
        totalAgi        = totalAgi,
        totalInt        = totalInt,
        physCrit        = physCrit,
        rangedCrit      = rangedCrit,
        spellCrit       = spellCrit,
        spellPower      = spellPower,
    }
end

local function ComputeBuffStatBonuses(e, stats)
    local r = stats.ratios
    local addStr = (e.str or 0) + ((e.statPct or 0) * stats.totalStr / (1 + (e.statPct or 0)))
    local addAgi = (e.agi or 0) + ((e.statPct or 0) * stats.totalAgi / (1 + (e.statPct or 0)))
    local addInt = (e.int or 0) + ((e.statPct or 0) * stats.totalInt / (1 + (e.statPct or 0)))

    local addMAP = (e.map or 0)
        + (addStr * r.strToMAP)
        + (addAgi * r.agiToMAP)
        + ((e.mapPct or 0) * stats.baseMAP)
    local addRAP = (e.rap or 0)
        + (addAgi * r.agiToRAP)
        + ((e.rapPct or 0) * stats.baseRAP)

    local addPhysCrit = (e.physCrit or 0) + (addAgi / stats.agiPerCrit) / 100
    local addSpellCrit = (e.spellCrit or 0) + (addInt / stats.intPerSpellCrit) / 100
    return addMAP, addRAP, addPhysCrit, addSpellCrit
end

-- Computes player buff & conditional passive contributions directly from `CombatLedger`
function BuffImpactClass:CalculatePlayerContributions(ledger, damageEntries, grandTotal)
    if not ledger or type(damageEntries) ~= "table" or not grandTotal or grandTotal <= 0 then
        return {}
    end

    local stats = GetPlayerCombatStats()
    local allocatedEvents, unmappedEvents = ledger:AllocateDamageTotals("player", damageEntries)
    local buffMap = ledger:GetBuffMap("player")
    local t0 = ledger.startTime or 0
    local t1 = (ledger.endTime and ledger.endTime > t0) and ledger.endTime or (t0 + 1.0)
    local results = {}

    for _, auraEv in pairs(buffMap) do
        local e = auraEv.effects
        if e then
            local addMAP, addRAP, addPhysCrit, addSpellCrit = ComputeBuffStatBonuses(e, stats)
            local est = 0

            for i = 1, #allocatedEvents do
                local ev = allocatedEvents[i]
                if auraEv:IsActiveAt(ev.timestamp) then
                    est = est + ev:ComputeBuffContribution(e, stats, addMAP, addRAP, addPhysCrit, addSpellCrit)
                end
            end

            if #unmappedEvents > 0 then
                local u = auraEv:GetUptimeFraction(t0, t1)
                if u > 0.01 then
                    for i = 1, #unmappedEvents do
                        local uev = unmappedEvents[i]
                        est = est + (uev:ComputeBuffContribution(e, stats, addMAP, addRAP, addPhysCrit, addSpellCrit) * u)
                    end
                end
            end

            local rounded = math.floor(est + 0.5)
            if rounded >= 1 then
                results[#results + 1] = {
                    name  = auraEv.spellName,
                    icon  = auraEv.icon,
                    total = rounded,
                }
            end
        end
    end

    local function AddConditionalBonus(label, icon, bonusPct, matchingTypeSet)
        if not bonusPct or bonusPct <= 0 then return end
        local matchingDmg = 0
        for i = 1, #allocatedEvents do
            local ev = allocatedEvents[i]
            if not ev.isPet and ev.targetType and matchingTypeSet[ev.targetType] then
                matchingDmg = matchingDmg + (ev.resolvedDamage or 0)
            end
        end
        for i = 1, #unmappedEvents do
            local uev = unmappedEvents[i]
            if not uev.isPet and uev.targetType and matchingTypeSet[uev.targetType] then
                matchingDmg = matchingDmg + (uev.resolvedDamage or 0)
            end
        end
        if matchingDmg <= 0 then return end
        local est = math.floor((matchingDmg * (bonusPct / (1 + bonusPct))) + 0.5)
        if est >= 1 then
            results[#results + 1] = {
                name  = label,
                icon  = icon,
                total = est,
            }
        end
    end

    local impTrack = self.cachedTalents["Improved Tracking"]
    if impTrack and impTrack.rank > 0 then
        local trackedTypes, trackedIcon = GetActiveTrackedCreatureTypes()
        if next(trackedTypes) then
            AddConditionalBonus("Improved Tracking", impTrack.icon or trackedIcon or 132328, impTrack.rank * 0.01, trackedTypes)
        end
    end

    local monsterSlay = self.cachedTalents["Monster Slaying"]
    if monsterSlay and monsterSlay.rank > 0 then
        AddConditionalBonus("Monster Slaying", monsterSlay.icon or 134154, monsterSlay.rank * 0.01, {
            Beast = true, Giant = true, Dragonkin = true,
        })
    end

    local humanoidSlay = self.cachedTalents["Humanoid Slaying"]
    if humanoidSlay and humanoidSlay.rank > 0 then
        AddConditionalBonus("Humanoid Slaying", humanoidSlay.icon or 135942, humanoidSlay.rank * 0.01, {
            Humanoid = true,
        })
    end

    local crusade = self.cachedTalents["Crusade"]
    if crusade and crusade.rank > 0 then
        AddConditionalBonus("Crusade", crusade.icon or 135889, crusade.rank * 0.01, {
            Humanoid = true, Demon = true, Undead = true, Elemental = true,
        })
    end

    if UnitRace then
        local okR, _, raceFile = pcall(UnitRace, "player")
        if okR and ns.SafeString(raceFile) == "Troll" then
            local _, bsIcon = ns.GetSpellInfoSafe("Beast Slaying")
            AddConditionalBonus("Beast Slaying", bsIcon or 132270, 0.05, { Beast = true })
        end
    end

    table.sort(results, ns.SortByTotalDesc)
    return results
end

-- Estimates buff damage contributions for a party/raid actor from `CombatLedger`'s `AuraEvent` intervals
function BuffImpactClass:EstimateGroupActorContributions(ledger, actorKey, classFile, unitLevel, damageEntries, grandTotal, t0, t1)
    if not ledger or not actorKey or type(damageEntries) ~= "table" or not grandTotal or grandTotal <= 0 then
        return {}
    end
    local buffMap = ledger:GetBuffMap(actorKey)
    if not buffMap or next(buffMap) == nil then
        return {}
    end

    local ratios = (classFile and CLASS_RATIOS[classFile]) or CLASS_RATIOS.WARRIOR
    local level = ns.SafeNumber(unitLevel)
    if not level or level <= 0 then
        level = GetSafePlayerLevel()
    end
    local lvlScale = Clamp(level / 60, 0.35, 1.0)
    local stats = {
        ratios          = ratios,
        agiPerCrit      = math.max(10, ratios.agiPerCrit * lvlScale),
        intPerSpellCrit = math.max(20, ratios.intPerSpellCrit * lvlScale),
        meleeDPS        = math.max(18, 55 * lvlScale),
        rangedDPS       = math.max(18, 50 * lvlScale),
        baseMAP         = 650 * lvlScale,
        baseRAP         = 650 * lvlScale,
        totalStr        = 160 * lvlScale,
        totalAgi        = 160 * lvlScale,
        totalInt        = 180 * lvlScale,
        physCrit        = 0.15,
        rangedCrit      = 0.15,
        spellCrit       = 0.12,
        spellPower      = 220 * lvlScale,
    }

    local pseudoEvents = {}
    local targetType = ledger.lastTargetType or self.lastHostileCreatureType
    for i = 1, #damageEntries do
        local entry = damageEntries[i]
        local canon = CanonicalSpellName(entry.name)
        local sch = entry.school or 1
        local pev = DamageEvent:New({
            timestamp     = t0 or ledger.startTime or 0,
            actorKey      = actorKey,
            isLocalPlayer = false,
            isPet         = (entry.isPet == true),
            targetType    = targetType,
            spellName     = canon,
            school        = sch,
            amount        = entry.total or 0,
            via           = entry.isDot and "dot_phase" or nil,
        })
        if entry.isDot and sch > 1 and pev.bucket == "castSpell" then
            pev.bucket = "periodicSpell"
        end
        pev.resolvedDamage = entry.total or 0
        pseudoEvents[#pseudoEvents + 1] = pev
    end

    local startT = t0 or ledger.startTime or 0
    local endT = t1 or ledger.endTime or (startT + 1.0)
    local results = {}

    for _, auraEv in pairs(buffMap) do
        local e = auraEv.effects
        if e then
            local u = auraEv:GetUptimeFraction(startT, endT)
            if u > 0.01 then
                local addMAP, addRAP, addPhysCrit, addSpellCrit = ComputeBuffStatBonuses(e, stats)
                local est = 0
                for i = 1, #pseudoEvents do
                    est = est + (pseudoEvents[i]:ComputeBuffContribution(e, stats, addMAP, addRAP, addPhysCrit, addSpellCrit) * u)
                end
                local rounded = math.floor(est + 0.5)
                if rounded >= 1 then
                    results[#results + 1] = {
                        name  = auraEv.spellName,
                        icon  = auraEv.icon,
                        total = rounded,
                    }
                end
            end
        end
    end

    table.sort(results, ns.SortByTotalDesc)
    return results
end

ns.BuffImpact = BuffImpactClass:New()

ns.RegisterService({
    key = "buffImpact",
    order = 10,
    exports = { "BuffImpactClass", "BuffImpact" },
})
