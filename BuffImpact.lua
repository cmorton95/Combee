local ADDON, ns = ...

local BuffImpact = {}
ns.BuffImpact = BuffImpact

local Clamp = ns.Clamp
local CanonicalSpellName = ns.CanonicalSpellName

-- Class base stat conversion ratios (at level 60; agiPerCrit scales smoothly by level)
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

-- Fallback effects & durations for iconic cooldowns/procs (shared on `ns` so Tracker recognizes self-buff cooldowns)
ns.KNOWN_BUFF_DEFAULTS = {
    ["Rapid Fire"]                    = { meleeHaste = 0.40, rangedHaste = 0.40, duration = 15 },
    ["Quick Shots"]                   = { rangedHaste = 0.30, duration = 12 },
    ["Quick Strikes"]                 = { meleeHaste = 0.30, duration = 12 },
    ["Berserking"]                    = { meleeHaste = 0.20, rangedHaste = 0.20, spellHaste = 0.20, duration = 10 },
    ["Bloodlust"]                     = { meleeHaste = 0.30, rangedHaste = 0.30, spellHaste = 0.30, duration = 40 },
    ["Heroism"]                       = { meleeHaste = 0.30, rangedHaste = 0.30, spellHaste = 0.30, duration = 40 },
    ["Icy Veins"]                     = { spellHaste = 0.20, duration = 20 },
    ["Power Infusion"]                = { spellHaste = 0.20, dmgPct = 0.20, duration = 15 },
    ["Flurry"]                        = { meleeHaste = 0.30, duration = 15 },
    ["Slice and Dice"]                = { meleeHaste = 0.30, duration = 21 },
    ["Blade Flurry"]                  = { meleeHaste = 0.20, duration = 15 },
    ["Holy Strength"]                 = { str = 100, duration = 15 },
    ["Lightning Speed"]               = { agi = 120, meleeHaste = 0.02, duration = 15 },
    ["Mongoose"]                      = { agi = 120, meleeHaste = 0.02, duration = 15 },
    ["Death Wish"]                    = { dmgPct = 0.20, duration = 30 },
    ["Avenging Wrath"]                = { dmgPct = 0.20, duration = 20 },
    ["Arcane Power"]                  = { dmgPct = 0.30, duration = 15 },
    ["Enrage"]                        = { dmgPct = 0.15, duration = 12 },
    ["Vengeance"]                     = { dmgPct = 0.15, duration = 15 },
    ["Blood Fury"]                    = { mapPct = 0.25, duration = 15 },
    ["Warchief's Blessing"]           = { meleeHaste = 0.15 },
    ["Leader of the Pack"]            = { physCrit = 0.03 },
    ["Moonkin Aura"]                  = { spellCrit = 0.03 },
    ["Ferocious Inspiration"]         = { dmgPct = 0.03 },
    ["Fierce Inspiration"]            = { dmgPct = 0.03 },
    ["Sayge's Dark Fortune of Damage"] = { dmgPct = 0.10 },
    ["Unleashed Rage"]                = { mapPct = 0.10, rapPct = 0.10 },
    ["Blessing of Kings"]             = { statPct = 0.10 },
    ["Greater Blessing of Kings"]     = { statPct = 0.10 },
}
local KNOWN_BUFF_DEFAULTS = ns.KNOWN_BUFF_DEFAULTS

-- Shared ability classification tables (reused by Tracker for physical school=1 resolution)
local RANGED_AUTO = {
    ["Auto Shot"] = true,
    ["Shoot"]     = true,
    ["Throw"]     = true,
}
ns.RANGED_AUTO = RANGED_AUTO

-- Ranged shots scaling with RAP / Ranged Crit (includes magical-school Hunter shots!)
ns.RANGED_ABILITIES = {
    ["Aimed Shot"]     = 1,
    ["Multi-Shot"]     = 1,
    ["Steady Shot"]    = 1,
    ["Scatter Shot"]   = 1,
    ["Kill Shot"]      = 1,
    ["Chimera Shot"]   = 8,
    ["Silencing Shot"] = 1,
    ["Arcane Shot"]    = 64,
    ["Explosive Shot"] = 4,
    ["Serpent Sting"]  = 8,
    ["Black Arrow"]    = 32,
    ["Wyvern Sting"]   = 8,
}

local MELEE_AUTO = {
    ["Melee"]     = true,
    ["Main Hand"] = true,
    ["Off Hand"]  = true,
}

-- Melee abilities scaling with MAP / Melee Crit (value = damage school)
ns.MELEE_ABILITIES = {
    ["Raptor Strike"]            = 1,
    ["Mongoose Bite"]            = 1,
    ["Counterattack"]            = 1,
    ["Wing Clip"]                = 1,
    ["Strider Kick"]             = 1,
    ["Heroic Strike"]            = 1,
    ["Mortal Strike"]            = 1,
    ["Bloodthirst"]              = 1,
    ["Whirlwind"]                = 1,
    ["Cleave"]                   = 1,
    ["Overpower"]                = 1,
    ["Execute"]                  = 1,
    ["Revenge"]                  = 1,
    ["Rend"]                     = 1,
    ["Deep Wounds"]              = 1,
    ["Shield Slam"]              = 1,
    ["Slam"]                     = 1,
    ["Thunder Clap"]             = 1,
    ["Sinister Strike"]          = 1,
    ["Backstab"]                 = 1,
    ["Eviscerate"]               = 1,
    ["Ambush"]                   = 1,
    ["Garrote"]                  = 1,
    ["Rupture"]                  = 1,
    ["Riposte"]                  = 1,
    ["Hemorrhage"]               = 1,
    ["Mutilate"]                 = 1,
    ["Shiv"]                     = 1,
    ["Fan of Knives"]            = 1,
    ["Envenom"]                  = 8,
    ["Crusader Strike"]          = 1,
    ["Divine Storm"]             = 1,
    ["Shield of Righteousness"]  = 2,
    ["Stormstrike"]              = 1,
    ["Lava Lash"]                = 4,
    ["Maul"]                     = 1,
    ["Shred"]                    = 1,
    ["Claw"]                     = 1,
    ["Rake"]                     = 1,
    ["Rip"]                      = 1,
    ["Ferocious Bite"]           = 1,
    ["Swipe"]                    = 1,
    ["Lacerate"]                 = 1,
    ["Pounce Bleed"]             = 1,
    ["Mangle (Cat)"]             = 1,
    ["Mangle (Bear)"]            = 1,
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

-- Caches & per-fight timeline state
local effectCache = {}            -- [cacheKey] = parsed effects table (or false when verified non-offensive)
local preCombatBuffs = {}         -- [buffName] = { name, icon, spellID, instanceID, effects }
local fightBuffs = {}             -- [buffName] = { name, icon, spellID, effects, standing, intervals, openIdx }
local buffNameByInstanceID = {}   -- [auraInstanceID] = buffName
local combatTimeline = {}         -- array of { time, name, bucket, school, weight, isCrit, targetType, rawAmount }
local missTimeline = {}           -- array of { time, name, displayName, icon, school, missType, isPet, targetType }
local procTimeline = {}           -- array of { time, name, icon }
local lastTimelineSnapshot = nil  -- preserved snapshot for Timeline viewer
local combatStartTime = 0
local combatEndTime = 0
local inFight = false
local needsPostCombatReconcile = false
local lastWeightedBuild = nil -- { entries = <tbl>, weighted = <tbl> }

local lastHostileCreatureType = nil
local cachedTalents = {}          -- [talentName] = { rank = n, icon = tex }

local function ClassifyBucket(name, school)
    if MELEE_AUTO[name] then return "meleeAuto" end
    if RANGED_AUTO[name] then return "rangedAuto" end
    if ns.RANGED_ABILITIES[name] then return "rangedAbility" end
    if ns.MELEE_ABILITIES[name] then return "meleeAbility" end
    if (school or 1) > 1 then return "spell" end
    return "meleeAbility"
end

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
    local fb = buffName and KNOWN_BUFF_DEFAULTS[buffName]

    -- Duration hint ("for 15 sec", "lasts 40 sec", "for 2 min", "lasts 30 min")
    local durSec = lower:match("for (%d+)%s*sec") or lower:match("lasts (%d+)%s*sec")
    if durSec then
        e.duration = tonumber(durSec)
    else
        local durMin = lower:match("for (%d+)%s*min") or lower:match("lasts (%d+)%s*min")
        if durMin then
            e.duration = (tonumber(durMin) or 0) * 60
        end
    end

    -- Ignore purely pet-targeted buffs or defensive/penalty tooltips unless explicitly in KNOWN_BUFF_DEFAULTS
    local mentionsPet = lower:find("your pet", 1, true) or lower:find("pet's ", 1, true)
    local mentionsPlayer = lower:find("you ", 1, true) or lower:find("your attack", 1, true)
        or lower:find("hunter", 1, true) or lower:find("party", 1, true) or lower:find("raid", 1, true)
    local isPetOnly = mentionsPet and not mentionsPlayer
    local isPenaltyOnly = (lower:find("reduces ", 1, true) or lower:find("decreased ", 1, true) or lower:find("less damage", 1, true))
        and not (lower:find("increases ", 1, true) or lower:find("increased ", 1, true) or lower:find("bonus", 1, true))
    if isPetOnly or isPenaltyOnly then
        ApplyFallbackDefaults(e, fb)
        return e
    end

    -- Creature-type condition (e.g. "against demons", "against undead")
    for _, pat in ipairs(TOOLTIP_CREATURE_PATTERNS) do
        if lower:find(pat[1], 1, true) then
            e.targetType = pat[2]
            break
        end
    end

    -- All stats / attributes (exclude percentage boosts like Blessing of Kings / Spirit of Zandalar)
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

    -- Individual primary stats
    local str = lower:match("strength[^%d%.]*(%d+)")
    if str and not lower:match("strength[^%d%.]*%d+%%") then e.str = e.str + (tonumber(str) or 0) end

    local agi = lower:match("agility[^%d%.]*(%d+)")
    if agi and not lower:match("agility[^%d%.]*%d+%%") then e.agi = e.agi + (tonumber(agi) or 0) end

    local intel = lower:match("intellect[^%d%.]*(%d+)")
    if intel and not lower:match("intellect[^%d%.]*%d+%%") then e.int = e.int + (tonumber(intel) or 0) end

    -- Percentage stat boosts (Blessing of Kings)
    local statPct = lower:match("total stats[^%d%.]*(%d+)%%")
        or lower:match("all attributes[^%d%.]*(%d+)%%")
        or lower:match("all stats[^%d%.]*(%d+)%%")
    if statPct then e.statPct = e.statPct + (tonumber(statPct) or 0) / 100 end

    -- Attack Power (distinguish melee+ranged, ranged-only, melee-only, or generic)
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

    local mapPct = lower:match("melee attack power[^%d%.]*(%d+)%%")
    local genApPct = lower:match("attack power[^%d%.]*(%d+)%%")
    if mapPct then
        e.mapPct = e.mapPct + (tonumber(mapPct) or 0) / 100
    elseif genApPct then
        local p = (tonumber(genApPct) or 0) / 100
        e.mapPct = e.mapPct + p
        e.rapPct = e.rapPct + p
    end

    -- Spell Power / Spell Damage
    local sp = lower:match("damage and healing done by magical spells and effects[^%d%.]*(%d+)")
        or lower:match("damage done by magical spells and effects[^%d%.]*(%d+)")
        or lower:match("spell damage[^%d%.]*(%d+)")
        or lower:match("spell power[^%d%.]*(%d+)")
    if sp and not lower:match("spell damage[^%d%.]*%d+%%") then
        e.sp = e.sp + (tonumber(sp) or 0)
    end

    -- Attack & casting speed (Haste)
    local univHaste = lower:match("casting and attack speed[^%d%.]*(%d+)%%")
        or lower:match("attack and casting speed[^%d%.]*(%d+)%%")
        or lower:match("melee, ranged, and spell casting speed[^%d%.]*(%d+)%%")
        or lower:match("haste[^%d%.]*(%d+)%%")
    if univHaste then
        local h = (tonumber(univHaste) or 0) / 100
        e.meleeHaste = e.meleeHaste + h
        e.rangedHaste = e.rangedHaste + h
        e.spellHaste = e.spellHaste + h
    else
        local bothHaste = lower:match("melee and ranged attack speed[^%d%.]*(%d+)%%")
            or lower:match("ranged and melee attack speed[^%d%.]*(%d+)%%")
        if bothHaste then
            local h = (tonumber(bothHaste) or 0) / 100
            e.meleeHaste = e.meleeHaste + h
            e.rangedHaste = e.rangedHaste + h
        else
            local rHaste = lower:match("ranged attack speed[^%d%.]*(%d+)%%")
            if rHaste then e.rangedHaste = e.rangedHaste + (tonumber(rHaste) or 0) / 100 end

            local mHaste = lower:match("melee attack speed[^%d%.]*(%d+)%%")
            if mHaste then e.meleeHaste = e.meleeHaste + (tonumber(mHaste) or 0) / 100 end

            if not rHaste and not mHaste then
                local genHaste = lower:match("attack speed[^%d%.]*(%d+)%%")
                if genHaste then
                    local h = (tonumber(genHaste) or 0) / 100
                    e.meleeHaste = e.meleeHaste + h
                    e.rangedHaste = e.rangedHaste + h
                end
            end
        end
    end

    -- Critical Strike Chance
    local spellCrit = lower:match("critical strike with spells[^%d%.]*(%d+%.?%d*)%%")
        or lower:match("spell critical strike chance[^%d%.]*(%d+%.?%d*)%%")
    if spellCrit then e.spellCrit = e.spellCrit + (tonumber(spellCrit) or 0) / 100 end

    local physCrit = lower:match("critical strike chance[^%d%.]*(%d+%.?%d*)%%")
        or lower:match("chance to get a critical strike[^%d%.]*(%d+%.?%d*)%%")
    if physCrit and not lower:match("critical strike with spells") then
        e.physCrit = e.physCrit + (tonumber(physCrit) or 0) / 100
    end

    -- Flat % Damage Done & School-Specific % Damage (exclude "damage taken")
    if not lower:find("damage taken", 1, true) then
        local matchedSchool = false
        for _, spPat in ipairs(SCHOOL_PCT_PATTERNS) do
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
    for i = 2, #lines do -- skip line 1 (buff title)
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

local function GetBuffEffects(spellID, buffName, buffIndex, unit)
    if not spellID and buffName then
        local _, _, resolvedID = ns.GetSpellInfoSafe(buffName)
        spellID = resolvedID
    end

    local cacheKey = spellID or buffName
    if cacheKey and effectCache[cacheKey] ~= nil then
        return effectCache[cacheKey] or nil, false
    end

    local text = nil
    local tooltipWasSecret = false
    if C_TooltipInfo then
        if buffIndex and C_TooltipInfo.GetUnitBuff then
            local ok, data = pcall(C_TooltipInfo.GetUnitBuff, unit or "player", buffIndex)
            if ok then
                local t, sec = ExtractTooltipLines(data)
                text = t
                if sec then tooltipWasSecret = true end
            end
        end
        if not text and spellID and C_TooltipInfo.GetSpellByID then
            local ok, data = pcall(C_TooltipInfo.GetSpellByID, spellID)
            if ok then
                local t, sec = ExtractTooltipLines(data)
                text = t
                if sec then tooltipWasSecret = true end
            end
        end
    end

    local parsed = ParseTooltipText(text, buffName)
    if HasAnyOffensiveEffect(parsed) then
        if cacheKey and text ~= nil and not tooltipWasSecret then
            effectCache[cacheKey] = parsed
        end
        return parsed, false
    end

    -- Only memoize `false` when a real non-secret tooltip was actually read!
    if cacheKey and text ~= nil and not tooltipWasSecret then
        effectCache[cacheKey] = false
    end
    return nil, tooltipWasSecret
end

function BuffImpact:GetBuffEffectsForUnit(spellID, buffName, unit, buffIndex)
    return GetBuffEffects(spellID, buffName, buffIndex, unit)
end

function BuffImpact:ScanPlayerBuffsAndNames(nameSetOut)
    local buffsOut = {}
    local foundNames = {}
    local sawSecret = false
    if not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then
        if nameSetOut then wipe(nameSetOut) end
        return buffsOut, false
    end

    for i = 1, 40 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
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
                local effects, tipSecret = GetBuffEffects(sid, name, i)
                if effects then
                    buffsOut[name] = {
                        name = name,
                        icon = icon,
                        instanceID = instanceID,
                        auraDuration = auraDur,
                        auraExpiration = auraExp,
                        effects = effects,
                    }
                elseif tipSecret then
                    sawSecret = true
                end
            end
        end
    end

    if nameSetOut and not sawSecret then
        wipe(nameSetOut)
        for k in pairs(foundNames) do
            nameSetOut[k] = true
        end
    end
    return buffsOut, sawSecret
end

local function ScanPlayerBuffs(intoTable)
    wipe(intoTable)
    local scanned, sawSecret = BuffImpact:ScanPlayerBuffsAndNames(nil)
    for k, v in pairs(scanned) do
        intoTable[k] = v
    end
    return sawSecret
end

function BuffImpact:RefreshTalents()
    wipe(cachedTalents)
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
                    cachedTalents[tName] = { rank = tRank, icon = tIcon }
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

local ENEMY_UNITS = { "target", "softenemy" }

local function RefreshCurrentTargetCreatureType()
    if not UnitCreatureType then return lastHostileCreatureType end
    for i = 1, #ENEMY_UNITS do
        local unit = ENEMY_UNITS[i]
        if ns.IsUnitLiveHostile(unit) then
            local okCT, cType = pcall(UnitCreatureType, unit)
            cType = okCT and ns.SafeString(cType) or nil
            if cType and cType ~= "" then
                lastHostileCreatureType = cType
                return cType
            end
        end
    end
    return lastHostileCreatureType
end

--------------------------------------------------------------------------------
-- Shared Buff Interval Helpers & Timeline Recording
--------------------------------------------------------------------------------
local function CloseBuffInterval(rec, stopTime)
    if not rec or not rec.openIdx then return end
    local iv = rec.intervals[rec.openIdx]
    if iv then
        if iv.stop == nil or stopTime < iv.stop then
            iv.stop = stopTime
        end
    end
    rec.openIdx = nil
end

function BuffImpact:CloseBuffInterval(rec, stopTime)
    CloseBuffInterval(rec, stopTime)
end

-- Shared open/extend logic used for both local player (`fightBuffs`) and party/raid members (`st.buffs`)
function BuffImpact:OpenOrExtendBuffRecord(map, cleanName, icon, usedEffects, t, rawAuraDuration, forceStanding, startLead)
    local existing = map[cleanName]
    local rawDur = ns.SafeNumber(rawAuraDuration)
    local isPermanentAura = (rawDur ~= nil and rawDur == 0)
    local explicitDur = (rawDur and rawDur > 0) and rawDur or nil
    local isStanding = forceStanding or isPermanentAura or (existing and existing.standing)
        or (cleanName:find("^Aspect of ") ~= nil) or (cleanName:find(" Aura$") ~= nil)

    local dur = explicitDur or usedEffects.duration or (isStanding and 3600 or 15)
    local effStart = isStanding and t or (t + (startLead or 0))
    local effStop = isStanding and (explicitDur and (t + explicitDur) or nil) or (t + dur)

    if not existing then
        local rec = {
            name = cleanName,
            icon = icon,
            effects = usedEffects,
            standing = isStanding,
            intervals = { { start = effStart, stop = effStop } },
            openIdx = 1,
        }
        map[cleanName] = rec
        return rec
    else
        existing.effects = usedEffects
        if isStanding then existing.standing = true end
        if not existing.icon and icon then existing.icon = icon end

        local curIv = existing.openIdx and existing.intervals[existing.openIdx]
        if curIv and (curIv.stop == nil or t <= curIv.stop + 0.1) then
            curIv.stop = effStop
        else
            existing.intervals[#existing.intervals + 1] = { start = effStart, stop = effStop }
            existing.openIdx = #existing.intervals
        end
        return existing
    end
end

function BuffImpact:RefreshOutOfCombatBuffs(nameSetOut)
    if inFight then return end
    local scanned, sawSecret = self:ScanPlayerBuffsAndNames(nameSetOut)
    if sawSecret and next(scanned) == nil then
        return
    end
    wipe(preCombatBuffs)
    for k, v in pairs(scanned) do
        preCombatBuffs[k] = v
    end
end

function BuffImpact:OnCombatStart(now)
    inFight = true
    needsPostCombatReconcile = false
    lastWeightedBuild = nil
    combatStartTime = now or GetTime()
    combatEndTime = combatStartTime
    wipe(fightBuffs)
    wipe(buffNameByInstanceID)
    wipe(combatTimeline)
    wipe(missTimeline)
    wipe(procTimeline)
    lastHostileCreatureType = nil
    RefreshCurrentTargetCreatureType()

    local current = {}
    ScanPlayerBuffs(current)
    local source = next(current) and current or preCombatBuffs

    for name, b in pairs(source) do
        local rec = {
            name = b.name,
            icon = b.icon,
            effects = b.effects,
            standing = true,
            intervals = { { start = combatStartTime - 1.0, stop = nil } },
            openIdx = 1,
        }
        fightBuffs[name] = rec
        if b.instanceID then
            buffNameByInstanceID[b.instanceID] = name
        end
    end
end

-- Resume tracking after mid-encounter personal combat drop (e.g. Feign Death / Vanish while boss/party fight continues)
function BuffImpact:OnCombatResume(now)
    inFight = true
    needsPostCombatReconcile = false
    lastWeightedBuild = nil
    local t = now or GetTime()
    if combatStartTime <= 0 then
        combatStartTime = t
    end
    combatEndTime = t
    RefreshCurrentTargetCreatureType()

    for _, rec in pairs(fightBuffs) do
        rec.hasOpenAtEnd = nil
    end

    local current = {}
    ScanPlayerBuffs(current)
    for name, b in pairs(current) do
        local remDur = (b.auraExpiration and b.auraExpiration > t) and (b.auraExpiration - t) or b.auraDuration
        self:OpenOrExtendBuffRecord(fightBuffs, name, b.icon, b.effects, t, remDur, false, 0)
        if b.instanceID then
            buffNameByInstanceID[b.instanceID] = name
        end
    end
end

function BuffImpact:RecordTargetType()
    RefreshCurrentTargetCreatureType()
end

-- Record a combat hit/tick on the fight timeline (pet hits are tagged `isPet` so Timeline plots them while player buff estimates ignore them)
function BuffImpact:RecordCombatEvent(timestamp, spellName, schoolMask, isCrit, rawAmount, isPet)
    if not inFight or #combatTimeline >= 4000 then return end
    local canon = CanonicalSpellName(spellName)
    local sch = ns.SafeNumber(schoolMask) or 1
    local bucket = ClassifyBucket(canon, sch)
    local critWeight = (bucket == "spell") and 1.5 or 2.0
    local cType = lastHostileCreatureType or RefreshCurrentTargetCreatureType()

    combatTimeline[#combatTimeline + 1] = {
        time = timestamp or GetTime(),
        name = canon,
        bucket = bucket,
        school = sch,
        weight = isCrit and critWeight or 1.0,
        isCrit = isCrit and true or false,
        isPet = isPet and true or false,
        targetType = cType,
        rawAmount = rawAmount, -- may be a secret value; display-passthrough only
    }
end

-- Record an attributed player/pet miss (Miss, Dodge, Parry, Resist, Block, Immune, Absorb, Evade, Deflect, Reflect)
function BuffImpact:RecordMissEvent(timestamp, spellName, icon, schoolMask, missLabel, isPet)
    if not inFight or #missTimeline >= 500 then return end
    local rawName = ns.SafeString(spellName)
    if not rawName or rawName == "" then return end
    local canon = CanonicalSpellName(rawName)
    local sch = ns.SafeNumber(schoolMask) or 1
    local cleanIcon = ns.SafeNumber(icon) or ns.SafeString(icon)
    local mType = ns.SafeString(missLabel) or "Miss"
    local cType = lastHostileCreatureType or RefreshCurrentTargetCreatureType()

    missTimeline[#missTimeline + 1] = {
        time = timestamp or GetTime(),
        name = canon,
        displayName = rawName,
        icon = cleanIcon,
        school = sch,
        missType = mType,
        isPet = isPet and true or false,
        targetType = cType,
    }
end

function BuffImpact:HasRecordedMisses()
    return #missTimeline > 0
end

function BuffImpact:GetRecordedMissCount()
    return #missTimeline
end

-- Record any proc trigger timestamp on the fight timeline (damage or utility)
function BuffImpact:RecordProcEvent(timestamp, name, icon)
    if #procTimeline >= 500 then return end
    local clean = ns.SafeString(name)
    if not clean then return end
    local t = timestamp or GetTime()
    if not inFight and combatEndTime <= 0 then return end
    procTimeline[#procTimeline + 1] = {
        time = t,
        name = clean,
        icon = icon,
    }
end

function BuffImpact:LinkAuraInstance(name, instanceID)
    if not inFight then return end
    local clean = ns.SafeString(name)
    local id = ns.SafeNumber(instanceID)
    if clean and id then
        buffNameByInstanceID[id] = clean
    end
end

local EXCLUSIVE_BUFF_GROUPS = {
    "^Aspect of ",
    " Aura$",
    "^Seal of ",
    " Stance$",
    " Form$",
    " Presence$",
}

function BuffImpact:OnBuffActivated(spellID, name, icon, now, instanceID, auraDuration)
    if not inFight then return end
    local cleanName = ns.SafeString(name)
    if not cleanName then return end
    local t = now or GetTime()

    -- Mutually exclusive Aspects / Auras / Seals / Stances / Forms: switching closes the previous one immediately
    for i = 1, #EXCLUSIVE_BUFF_GROUPS do
        local pat = EXCLUSIVE_BUFF_GROUPS[i]
        if cleanName:find(pat) then
            for bName, rec in pairs(fightBuffs) do
                if bName ~= cleanName and bName:find(pat) then
                    CloseBuffInterval(rec, t)
                end
            end
            break
        end
    end

    local effects = GetBuffEffects(spellID, cleanName, nil)
    if not effects then return end

    -- Clone effects if Berserking so we can tailor haste to cast-time HP% when readable
    local usedEffects = effects
    if cleanName == "Berserking" and UnitHealth and UnitHealthMax then
        local okH, hp = pcall(UnitHealth, "player")
        local okM, maxHp = pcall(UnitHealthMax, "player")
        local h = okH and ns.SafeNumber(hp)
        local m = okM and ns.SafeNumber(maxHp)
        if h and m and m > 0 then
            local pct = h / m
            local haste = Clamp(0.10 + (1.0 - pct) * (0.20 / 0.60), 0.10, 0.30)
            usedEffects = {
                str = 0, agi = 0, int = 0, map = 0, rap = 0, sp = 0,
                meleeHaste = haste, rangedHaste = haste, spellHaste = haste,
                physCrit = 0, spellCrit = 0, dmgPct = 0, mapPct = 0, rapPct = 0, statPct = 0,
                duration = effects.duration or 10,
            }
        end
    end

    self:OpenOrExtendBuffRecord(fightBuffs, cleanName, icon, usedEffects, t, auraDuration, false, 0.05)

    local id = ns.SafeNumber(instanceID)
    if id then
        buffNameByInstanceID[id] = cleanName
    end
end

function BuffImpact:OnAuraRemoved(auraInstanceID, now)
    if not inFight then return end
    local id = ns.SafeNumber(auraInstanceID)
    if not id then return end
    local bName = buffNameByInstanceID[id]
    if not bName then return end
    buffNameByInstanceID[id] = nil

    local rec = fightBuffs[bName]
    if rec then
        CloseBuffInterval(rec, now or GetTime())
    end
end

function BuffImpact:ReconcilePostCombatAuras(endTime, secretAuraLedger)
    local stopT = endTime or combatEndTime or GetTime()
    local postBuffs = {}
    local sawSecret = ScanPlayerBuffs(postBuffs)
    needsPostCombatReconcile = sawSecret

    -- Refresh tooltip effects cleanly now that we're out of combat & reconcile still-active buffs
    for name, b in pairs(postBuffs) do
        local ledger = (secretAuraLedger and b.instanceID) and secretAuraLedger[b.instanceID] or nil
        local rec = fightBuffs[name]
        if rec then
            if b.effects then rec.effects = b.effects end
            if not rec.icon and b.icon then rec.icon = b.icon end
            if ledger and ledger.addedAt and rec.intervals[1] then
                local earliest = math.max(combatStartTime, math.min(stopT, ledger.addedAt))
                if earliest < (rec.intervals[1].start or stopT) then
                    rec.intervals[1].start = earliest
                end
            end
            local lastIv = rec.intervals[#rec.intervals]
            if lastIv and (rec.hasOpenAtEnd or rec.openIdx ~= nil or (lastIv.stop and lastIv.stop > stopT - 0.5)) then
                lastIv.stop = stopT
            end
        else
            local startT
            if ledger and ledger.addedAt then
                startT = math.max(combatStartTime, math.min(stopT, ledger.addedAt))
            elseif ledger and ledger.refreshes and #ledger.refreshes > 0 then
                startT = combatStartTime - 1.0
            elseif b.auraExpiration and b.auraDuration and b.auraDuration > 0 and b.auraExpiration > 0 then
                startT = math.max(combatStartTime - 1.0, b.auraExpiration - b.auraDuration)
            else
                local dur = b.effects and b.effects.duration
                startT = dur and math.max(combatStartTime, stopT - dur) or (combatStartTime - 1.0)
            end
            -- Skip buffs applied AFTER the player personally left combat (e.g. post-Feign-Death group buffs)
            if startT < stopT then
                fightBuffs[name] = {
                    name = b.name,
                    icon = b.icon,
                    effects = b.effects,
                    standing = (b.auraDuration == nil or b.auraDuration == 0 or b.auraDuration > 120),
                    intervals = { { start = startT, stop = stopT } },
                    openIdx = nil,
                }
            end
        end
    end

    for _, rec in pairs(fightBuffs) do
        if rec.openIdx ~= nil then
            rec.hasOpenAtEnd = true
        end
        for _, iv in ipairs(rec.intervals) do
            if iv.stop == nil or iv.stop > stopT then
                iv.stop = stopT
            end
        end
        rec.openIdx = nil
    end

    -- Never wipe preCombatBuffs when frame-0 post-combat scan was blocked by secrets!
    if not sawSecret then
        wipe(preCombatBuffs)
        for k, v in pairs(postBuffs) do
            preCombatBuffs[k] = v
        end
    end
    return not sawSecret
end

function BuffImpact:NeedsPostCombatReconcile()
    return needsPostCombatReconcile == true
end

function BuffImpact:OnCombatEnd(now, secretAuraLedger)
    if not inFight then return end
    inFight = false
    combatEndTime = now or GetTime()
    self:ReconcilePostCombatAuras(combatEndTime, secretAuraLedger)
end

local function IsBuffActiveAt(rec, t)
    if not rec or not rec.intervals then return false end
    for _, iv in ipairs(rec.intervals) do
        if t >= iv.start and (iv.stop == nil or t <= iv.stop) then
            return true
        end
    end
    return false
end

local function GetBuffUptimeFraction(rec)
    local fightDur = math.max(0.5, combatEndTime - combatStartTime)
    if not rec or not rec.intervals then return 0 end
    local total = 0
    for _, iv in ipairs(rec.intervals) do
        local s = math.max(combatStartTime, iv.start)
        local e = math.min(combatEndTime, iv.stop or combatEndTime)
        if e > s then
            total = total + (e - s)
        end
    end
    return Clamp(total / fightDur, 0, 1)
end

local function GetPlayerCombatStats()
    local rawClass = nil
    if UnitClass then
        local okC, _, cf = pcall(UnitClass, "player")
        rawClass = okC and ns.SafeString(cf) or nil
    end
    local ratios = (rawClass and CLASS_RATIOS[rawClass]) or CLASS_RATIOS.HUNTER

    local okL, rawLvl = pcall(UnitLevel or tostring, "player")
    local level = (UnitLevel and okL and ns.SafeNumber(rawLvl)) or 60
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
        ratios = ratios,
        agiPerCrit = agiPerCrit,
        intPerSpellCrit = intPerSpellCrit,
        meleeDPS = meleeDPS,
        rangedDPS = rangedDPS,
        baseMAP = baseMAP,
        baseRAP = baseRAP,
        totalStr = totalStr,
        totalAgi = totalAgi,
        totalInt = totalInt,
        physCrit = physCrit,
        rangedCrit = rangedCrit,
        spellCrit = spellCrit,
        spellPower = spellPower,
    }
end

local function GetActiveBurstWeightMultiplier(t, school)
    if not t then return 1.0 end
    local mult = 1.0
    for _, rec in pairs(fightBuffs) do
        local e = rec.effects
        if not rec.standing and e and IsBuffActiveAt(rec, t) then
            if (e.dmgPct or 0) > 0 then
                mult = mult * (1.0 + e.dmgPct)
            end
            if e.schoolDmgPct and school and e.schoolDmgPct[school] and e.schoolDmgPct[school] > 0 then
                mult = mult * (1.0 + e.schoolDmgPct[school])
            end
        end
    end
    return mult
end

-- Allocate exact C_DamageMeter spell totals onto the recorded timeline events
local function BuildWeightedDamageEvents(damageEntries)
    local eventsByName = {}
    local effWeightsByName = {}
    local weightByName = {}
    local rawSumByName = {}
    local allRawReadable = {}

    for _, ev in ipairs(combatTimeline) do
        local list = eventsByName[ev.name]
        local wList = effWeightsByName[ev.name]
        if not list then
            list = {}
            wList = {}
            eventsByName[ev.name] = list
            effWeightsByName[ev.name] = wList
            weightByName[ev.name] = 0
            rawSumByName[ev.name] = 0
            allRawReadable[ev.name] = true
        end
        list[#list + 1] = ev
        local burstMult = ev.isPet and 1.0 or GetActiveBurstWeightMultiplier(ev.time, ev.school)
        local effW = (ev.weight or 1) * burstMult
        wList[#wList + 1] = effW
        weightByName[ev.name] = weightByName[ev.name] + effW

        local exactRaw = ns.SafeNumber(ev.rawAmount)
        if exactRaw and exactRaw > 0 then
            rawSumByName[ev.name] = rawSumByName[ev.name] + exactRaw
        else
            allRawReadable[ev.name] = false
        end
    end

    local weightedEvents = {}
    local unmappedEntries = {}

    -- Sum total C_DamageMeter damage per canonical name first (in case multiple ranks/Judgements map to one canon)
    local canonEntryTotals = {}
    for _, entry in ipairs(damageEntries) do
        local canon = CanonicalSpellName(entry.name)
        canonEntryTotals[canon] = (canonEntryTotals[canon] or 0) + (entry.total or 0)
    end
    local emittedCanons = {}

    for _, entry in ipairs(damageEntries) do
        local canon = CanonicalSpellName(entry.name)
        local sch = entry.school or 1
        local bucket = ClassifyBucket(canon, sch)
        local matched = eventsByName[canon]
        local wList = effWeightsByName[canon]
        local sumW = weightByName[canon] or 0

        if matched and #matched > 0 and sumW > 0 then
            if not emittedCanons[canon] then
                emittedCanons[canon] = true
                local total = canonEntryTotals[canon] or entry.total or 0
                local useExactRaw = allRawReadable[canon] and (rawSumByName[canon] or 0) > 0
                local rawTotal = rawSumByName[canon] or 1
                for idx, ev in ipairs(matched) do
                    local share
                    if useExactRaw then
                        share = (ns.SafeNumber(ev.rawAmount) or 0) / rawTotal
                    else
                        share = ((wList and wList[idx]) or ev.weight or 1) / sumW
                    end
                    weightedEvents[#weightedEvents + 1] = {
                        time = ev.time,
                        name = canon,
                        bucket = bucket,
                        school = (ev.school and ev.school > 1) and ev.school or sch,
                        damage = total * share,
                        rawAmount = ev.rawAmount,
                        isCrit = ev.isCrit and true or false,
                        isPet = (entry.isPet or ev.isPet) and true or false,
                        targetType = ev.targetType or lastHostileCreatureType,
                    }
                end
            end
        else
            unmappedEntries[#unmappedEntries + 1] = {
                name = canon,
                bucket = bucket,
                school = sch,
                damage = entry.total or 0,
                isPet = entry.isPet and true or false,
                targetType = lastHostileCreatureType,
            }
        end
    end

    return weightedEvents, unmappedEntries
end

local function ComputeEventBuffContribution(ev, e, stats, addMAP, addRAP, addPhysCrit, addSpellCrit)
    if ev.isPet then return 0 end
    local dmg = ev.damage or 0
    if dmg <= 0 then return 0 end

    if e.targetType and ev.targetType ~= e.targetType then
        return 0
    end

    local b = ev.bucket
    local est = 0

    if b == "meleeAuto" or b == "meleeAbility" then
        if addMAP > 0 then
            local apShare = Clamp((addMAP / 14) / stats.meleeDPS, 0, 0.60)
            est = est + (dmg * apShare)
        end
        if b == "meleeAuto" and (e.meleeHaste or 0) > 0 then
            est = est + (dmg * (e.meleeHaste / (1 + e.meleeHaste)))
        end
        if addPhysCrit > 0 then
            est = est + (dmg * (addPhysCrit / (1 + stats.physCrit)))
        end

    elseif b == "rangedAuto" or b == "rangedAbility" then
        if addRAP > 0 then
            local rapShare = Clamp((addRAP / 14) / stats.rangedDPS, 0, 0.60)
            est = est + (dmg * rapShare)
        end
        if b == "rangedAuto" and (e.rangedHaste or 0) > 0 then
            est = est + (dmg * (e.rangedHaste / (1 + e.rangedHaste)))
        end
        if addPhysCrit > 0 then
            est = est + (dmg * (addPhysCrit / (1 + stats.rangedCrit)))
        end

    elseif b == "spell" then
        if (e.spellHaste or 0) > 0 then
            est = est + (dmg * (e.spellHaste / (1 + e.spellHaste)))
        end
        if addSpellCrit > 0 then
            est = est + (dmg * ((addSpellCrit * 0.5) / (1 + stats.spellCrit * 0.5)))
        end
        if (e.sp or 0) > 0 then
            local spShare = Clamp(e.sp / (180 + stats.spellPower), 0, 0.55)
            est = est + (dmg * spShare)
        end
    end

    if e.schoolDmgPct and ev.school and e.schoolDmgPct[ev.school] then
        local pct = e.schoolDmgPct[ev.school]
        est = est + (dmg * (pct / (1 + pct)))
    end

    if (e.dmgPct or 0) > 0 then
        est = est + (dmg * (e.dmgPct / (1 + e.dmgPct)))
    end

    return math.min(est, dmg)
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

function BuffImpact:CalculateContributions(damageEntries, grandTotal)
    if type(damageEntries) ~= "table" or not grandTotal or grandTotal <= 0 then return {} end

    local stats = GetPlayerCombatStats()
    local weightedEvents, unmappedEntries = BuildWeightedDamageEvents(damageEntries)
    lastWeightedBuild = { entries = damageEntries, weighted = weightedEvents }

    local results = {}

    for _, rec in pairs(fightBuffs) do
        local e = rec.effects
        if e then
            local addMAP, addRAP, addPhysCrit, addSpellCrit = ComputeBuffStatBonuses(e, stats)

            local est = 0
            for _, ev in ipairs(weightedEvents) do
                if IsBuffActiveAt(rec, ev.time) then
                    est = est + ComputeEventBuffContribution(ev, e, stats, addMAP, addRAP, addPhysCrit, addSpellCrit)
                end
            end

            if #unmappedEntries > 0 then
                local u = GetBuffUptimeFraction(rec)
                if u > 0.01 then
                    for _, uev in ipairs(unmappedEntries) do
                        est = est + (ComputeEventBuffContribution(uev, e, stats, addMAP, addRAP, addPhysCrit, addSpellCrit) * u)
                    end
                end
            end

            local rounded = math.floor(est + 0.5)
            if rounded >= 1 then
                results[#results + 1] = {
                    name = rec.name,
                    icon = rec.icon,
                    total = rounded,
                }
            end
        end
    end

    local function AddConditionalBonus(label, icon, bonusPct, matchingTypeSet)
        if not bonusPct or bonusPct <= 0 then return end
        local matchingDmg = 0
        for _, ev in ipairs(weightedEvents) do
            if not ev.isPet and ev.targetType and matchingTypeSet[ev.targetType] then
                matchingDmg = matchingDmg + (ev.damage or 0)
            end
        end
        for _, uev in ipairs(unmappedEntries) do
            if not uev.isPet and uev.targetType and matchingTypeSet[uev.targetType] then
                matchingDmg = matchingDmg + (uev.damage or 0)
            end
        end
        if matchingDmg <= 0 then return end
        local est = math.floor((matchingDmg * (bonusPct / (1 + bonusPct))) + 0.5)
        if est >= 1 then
            results[#results + 1] = {
                name = label,
                icon = icon,
                total = est,
            }
        end
    end

    local impTrack = cachedTalents["Improved Tracking"]
    if impTrack and impTrack.rank > 0 then
        local trackedTypes, trackedIcon = GetActiveTrackedCreatureTypes()
        if next(trackedTypes) then
            AddConditionalBonus("Improved Tracking", impTrack.icon or trackedIcon or 132328, impTrack.rank * 0.01, trackedTypes)
        end
    end

    local monsterSlay = cachedTalents["Monster Slaying"]
    if monsterSlay and monsterSlay.rank > 0 then
        AddConditionalBonus("Monster Slaying", monsterSlay.icon or 134154, monsterSlay.rank * 0.01, {
            Beast = true, Giant = true, Dragonkin = true,
        })
    end
    local humanoidSlay = cachedTalents["Humanoid Slaying"]
    if humanoidSlay and humanoidSlay.rank > 0 then
        AddConditionalBonus("Humanoid Slaying", humanoidSlay.icon or 135942, humanoidSlay.rank * 0.01, {
            Humanoid = true,
        })
    end

    local crusade = cachedTalents["Crusade"]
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

    table.sort(results, function(a, b)
        if a.total ~= b.total then
            return a.total > b.total
        end
        return (a.name or "") < (b.name or "")
    end)

    return results
end

-- Estimate buff damage contributions for a party/raid actor from observed non-secret aura intervals
function BuffImpact:EstimateActorBuffContributions(classFile, unitLevel, damageEntries, grandTotal, buffRecords, t0, t1)
    if type(damageEntries) ~= "table" or type(buffRecords) ~= "table" or not grandTotal or grandTotal <= 0 then
        return {}
    end

    local ratios = (classFile and CLASS_RATIOS[classFile]) or CLASS_RATIOS.WARRIOR
    local level = ns.SafeNumber(unitLevel)
    if not level or level <= 0 then
        local okL, rawLvl = pcall(UnitLevel or tostring, "player")
        level = (UnitLevel and okL and ns.SafeNumber(rawLvl)) or 60
    end
    local lvlScale = Clamp(level / 60, 0.35, 1.0)
    local stats = {
        ratios = ratios,
        agiPerCrit = math.max(10, ratios.agiPerCrit * lvlScale),
        intPerSpellCrit = math.max(20, ratios.intPerSpellCrit * lvlScale),
        meleeDPS = math.max(18, 55 * lvlScale),
        rangedDPS = math.max(18, 50 * lvlScale),
        baseMAP = 650 * lvlScale,
        baseRAP = 650 * lvlScale,
        totalStr = 160 * lvlScale,
        totalAgi = 160 * lvlScale,
        totalInt = 180 * lvlScale,
        physCrit = 0.15,
        rangedCrit = 0.15,
        spellCrit = 0.12,
        spellPower = 220 * lvlScale,
    }

    local pseudoEvents = {}
    for _, entry in ipairs(damageEntries) do
        local canon = CanonicalSpellName(entry.name)
        local sch = entry.school or 1
        pseudoEvents[#pseudoEvents + 1] = {
            name = canon,
            bucket = ClassifyBucket(canon, sch),
            school = sch,
            damage = entry.total or 0,
            isPet = entry.isPet and true or false,
            targetType = lastHostileCreatureType,
        }
    end

    local startT = t0 or combatStartTime or 0
    local endT = t1 or combatEndTime or (startT + 1.0)
    local fightDur = math.max(0.5, endT - startT)
    local results = {}

    for _, rec in pairs(buffRecords) do
        local e = rec.effects
        if e then
            local activeDur = 0
            for _, iv in ipairs(rec.intervals or {}) do
                local s = math.max(startT, iv.start or startT)
                local stop = math.min(endT, iv.stop or endT)
                if stop > s then
                    activeDur = activeDur + (stop - s)
                end
            end
            local u = Clamp(activeDur / fightDur, 0, 1)
            if u > 0.01 then
                local addMAP, addRAP, addPhysCrit, addSpellCrit = ComputeBuffStatBonuses(e, stats)

                local est = 0
                for _, pev in ipairs(pseudoEvents) do
                    est = est + (ComputeEventBuffContribution(pev, e, stats, addMAP, addRAP, addPhysCrit, addSpellCrit) * u)
                end

                local rounded = math.floor(est + 0.5)
                if rounded >= 1 then
                    results[#results + 1] = {
                        name = rec.name,
                        icon = rec.icon,
                        total = rounded,
                    }
                end
            end
        end
    end

    table.sort(results, function(a, b)
        if a.total ~= b.total then
            return a.total > b.total
        end
        return (a.name or "") < (b.name or "")
    end)

    return results
end

-- Shared builder for buffTracks & procTracks (used by both local player and group actors)
function BuffImpact:BuildBuffAndProcTracks(buffRecords, buffEntries, procEvents, procEntries, t0, t1, duration)
    local buffEstByName = {}
    for _, be in ipairs(buffEntries or {}) do
        buffEstByName[be.name] = be.total or 0
    end

    local buffTracks = {}
    if buffRecords then
        for _, rec in pairs(buffRecords) do
            local intervals = {}
            for _, iv in ipairs(rec.intervals or {}) do
                local rawStart = iv.start or t0
                local rawStop = iv.stop or t1
                if rawStart < t1 and rawStop >= t0 then
                    local s = Clamp(rawStart - t0, 0, duration)
                    local e = Clamp(rawStop - t0, 0, duration)
                    if e >= s then
                        intervals[#intervals + 1] = { start = s, stop = e }
                    end
                end
            end
            if #intervals > 0 then
                buffTracks[#buffTracks + 1] = {
                    name = rec.name,
                    icon = ns.SafeNumber(rec.icon) or ns.SafeString(rec.icon),
                    estTotal = buffEstByName[rec.name] or 0,
                    intervals = intervals,
                }
            end
        end
    elseif buffEntries then
        -- Fallback when only summary buffEntries exist (e.g. reconstructed raid actor after /reload)
        for _, be in ipairs(buffEntries) do
            buffTracks[#buffTracks + 1] = {
                name = be.name,
                icon = ns.SafeNumber(be.icon) or ns.SafeString(be.icon),
                estTotal = be.total or 0,
                intervals = { { start = 0, stop = duration } },
            }
        end
    end
    table.sort(buffTracks, function(a, b)
        if a.estTotal ~= b.estTotal then
            return a.estTotal > b.estTotal
        end
        return (a.name or "") < (b.name or "")
    end)

    local procPointsByName = {}
    for _, pe in ipairs(procEvents or {}) do
        local list = procPointsByName[pe.name]
        if not list then
            list = {}
            procPointsByName[pe.name] = list
        end
        list[#list + 1] = Clamp((pe.time or t0) - t0, 0, duration)
    end

    local procTracks = {}
    for _, pe in ipairs(procEntries or {}) do
        local pts = procPointsByName[pe.name] or {}
        table.sort(pts)
        procTracks[#procTracks + 1] = {
            name = pe.name,
            icon = ns.SafeNumber(pe.icon) or ns.SafeString(pe.icon),
            count = pe.count or #pts,
            points = pts,
        }
    end

    return buffTracks, procTracks
end

-- Build and store a complete, self-contained timeline snapshot of the finished fight
function BuffImpact:BuildTimelineSnapshot(damageEntries, grandTotal, procEntries, buffEntries)
    local t0 = combatStartTime or 0
    local t1 = combatEndTime or t0
    if t1 <= t0 then
        local maxT = t0 + 1.0
        for _, ev in ipairs(combatTimeline) do
            if ev.time and ev.time > maxT then maxT = ev.time end
        end
        for _, ev in ipairs(missTimeline) do
            if ev.time and ev.time > maxT then maxT = ev.time end
        end
        t1 = maxT
    end
    local duration = math.max(1.0, t1 - t0)

    local weightedEvents
    if lastWeightedBuild and lastWeightedBuild.entries == damageEntries then
        weightedEvents = lastWeightedBuild.weighted
    else
        weightedEvents = BuildWeightedDamageEvents(damageEntries or {})
    end
    local hitsBySpell = {}
    for _, ev in ipairs(weightedEvents) do
        local list = hitsBySpell[ev.name]
        if not list then
            list = {}
            hitsBySpell[ev.name] = list
        end
        list[#list + 1] = {
            t = Clamp((ev.time or t0) - t0, 0, duration),
            damage = math.floor((ev.damage or 0) + 0.5),
            rawAmount = ev.rawAmount,
            isCrit = ev.isCrit and true or false,
            targetType = ev.targetType,
        }
    end

    local filterPets = ns.db and ns.db.filterPetHits == true
    local missesByCanon = {}
    local missMetaByCanon = {}
    for _, ev in ipairs(missTimeline) do
        if not (filterPets and ev.isPet) then
            local list = missesByCanon[ev.name]
            if not list then
                list = {}
                missesByCanon[ev.name] = list
                missMetaByCanon[ev.name] = {
                    displayName = ev.displayName or ev.name or "Attack",
                    icon = ev.icon,
                    school = ev.school or 1,
                }
            else
                local meta = missMetaByCanon[ev.name]
                if not meta.icon and ev.icon then
                    meta.icon = ev.icon
                end
                if (meta.school or 1) <= 1 and (ev.school or 1) > 1 then
                    meta.school = ev.school
                end
            end
            list[#list + 1] = {
                t = Clamp((ev.time or t0) - t0, 0, duration),
                damage = 0,
                isCrit = false,
                isMiss = true,
                missType = ev.missType or "Miss",
                targetType = ev.targetType,
            }
        end
    end

    local function SortTimelineHits(a, b)
        if a.t ~= b.t then
            return a.t < b.t
        end
        return (not a.isMiss) and (b.isMiss == true)
    end

    local damageTracks = {}
    local consumedHitCanons = {}
    for _, e in ipairs(damageEntries or {}) do
        local canon = CanonicalSpellName(e.name)
        local hits = {}
        if not consumedHitCanons[canon] and (hitsBySpell[canon] or missesByCanon[canon]) then
            consumedHitCanons[canon] = true
            local dmgList = hitsBySpell[canon]
            local missList = missesByCanon[canon]
            if dmgList then
                for i = 1, #dmgList do
                    hits[#hits + 1] = dmgList[i]
                end
            end
            if missList then
                for i = 1, #missList do
                    hits[#hits + 1] = missList[i]
                end
            end
            table.sort(hits, SortTimelineHits)
        end
        damageTracks[#damageTracks + 1] = {
            name = e.name,
            icon = e.icon,
            total = e.total or 0,
            school = e.school or 1,
            hits = hits,
        }
    end

    -- Include 0-damage rows for abilities whose casts all missed/dodged/resisted (omitted from C_DamageMeter)
    local missedOnlyTracks = {}
    for canon, mHits in pairs(missesByCanon) do
        if not consumedHitCanons[canon] and #mHits > 0 then
            table.sort(mHits, SortTimelineHits)
            local meta = missMetaByCanon[canon] or {}
            local icon = meta.icon
            if not icon then
                local _, spIcon = ns.GetSpellInfoSafe(meta.displayName or canon)
                icon = spIcon
            end
            missedOnlyTracks[#missedOnlyTracks + 1] = {
                name = meta.displayName or canon,
                icon = icon,
                total = 0,
                school = meta.school or 1,
                hits = mHits,
            }
        end
    end
    if #missedOnlyTracks > 1 then
        table.sort(missedOnlyTracks, function(a, b)
            if #a.hits ~= #b.hits then return #a.hits > #b.hits end
            return (a.name or "") < (b.name or "")
        end)
    end
    for i = 1, #missedOnlyTracks do
        damageTracks[#damageTracks + 1] = missedOnlyTracks[i]
    end

    local buffTracks, procTracks = self:BuildBuffAndProcTracks(
        fightBuffs, buffEntries, procTimeline, procEntries, t0, t1, duration
    )

    lastTimelineSnapshot = {
        duration = duration,
        grandTotal = grandTotal or 0,
        damageTracks = damageTracks,
        buffTracks = buffTracks,
        procTracks = procTracks,
    }
    return lastTimelineSnapshot
end

function BuffImpact:SetLastTimelineSnapshot(snapshot)
    lastTimelineSnapshot = snapshot
end

function BuffImpact:GetLastTimelineSnapshot()
    return lastTimelineSnapshot
end

ns.RegisterService({
    key = "buffImpact",
    order = 10,
    exports = { "BuffImpact", "KNOWN_BUFF_DEFAULTS", "RANGED_AUTO", "RANGED_ABILITIES", "MELEE_ABILITIES" },
    onSetActive = function(activeFlag)
        if not activeFlag then
            inFight = false
            needsPostCombatReconcile = false
            lastWeightedBuild = nil
            wipe(fightBuffs)
            wipe(buffNameByInstanceID)
            wipe(combatTimeline)
            wipe(missTimeline)
            wipe(procTimeline)
        end
    end,
})
