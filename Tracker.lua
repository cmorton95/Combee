local ADDON, ns = ...

local Tracker = {}
ns.Tracker = Tracker

local CleanSpellName = ns.CleanSpellName
local SafeRegister = ns.SafeRegister
local SafeRegisterUnit = ns.SafeRegisterUnit

local frame
local softEnemyFrame
local petFrame
local playerCombatFrame
local targetAuraFrame
local skipFirstEnteringWorld = false
local inCombat = false
local isAutoAttacking = false
local lastPlayerActionTime = 0
local lastPlayerCastTime = 0
local lastPlayerHitTakenTime = 0
local lastPlayerBlockTime = 0
local lastPetCastTime = 0
local lastPetCastName = nil
local petAbilityPending = false
local lastExtraAttackTime = 0

-- Swing timer state for Main-Hand / Off-Hand, Pet & extra-attack detection
local mainSpeed = 2.0
local offSpeed = nil
local rangedSpeed = nil
local petSpeed = 2.0
local isDualWielding = false
local nextMH = 0
local nextOH = 0
local lastMHSwing = 0
local lastOHSwing = 0
local nextPetSwing = 0
local lastPetSwing = 0
local extraSwingCredits = 0
local extraSwingExpires = 0
local extraAttackGear = nil         -- { label = "Thrash", icon = ..., itemName = "Thrash Blade" }
local activeWeaponEnchants = {}     -- [schoolMask] = { name = ..., icon = ... }
local preCombatPlayerBuffNames = {} -- [name] = true (standing buffs present before pull)
local recentAddedAuraID = nil       -- { id = auraInstanceID, time = GetTime() } for secret-name linking
local recentSelfBuffCast = nil      -- { name = ..., time = GetTime() } for linking secret-name self-buff auras
local lastReadableHasteAuraTime = 0 -- suppresses HASTE_DELTA false-positives on Bloodlust/Heroism
local trackedProcInstanceIDs = {}   -- [auraInstanceID] = { name = ..., icon = ... }
local auraLedger = {
    player = {},                    -- [auraInstanceID] = { addedAt = t|nil, refreshes = { t1, ... }, removedAt = t|nil }
    resolvedProcs = {},             -- [procName] = true (prevents double-recording across frame-0 & unlocked reconcile)
    targetDots = {},                -- [auraInstanceID] = { spell = cleanName, targetKey = tk, castAt = t }
    pendingTargetDot = nil,         -- { spell = cleanName, targetKey = tk, castAt = t }
}
local STACK_CONSUMING_PROCS = {
    ["Flurry"]           = true,
    ["Maelstrom Weapon"] = true,
    ["Tidal Waves"]      = true,
    ["Serendipity"]      = true,
}
local currentFightEnemyName = nil
local lastCombatStartTime = 0
local lastCombatEndTime = 0
local postCombatProcsWereSecret = false
local outOfCombatAuraTimer = nil

local function CaptureActiveEnemyName()
    local u = ns.GetActiveEnemyUnit()
    if u then
        local n = ns.SafeUnitName(u)
        if n and n ~= "" then
            currentFightEnemyName = n
        end
    end
end

-- Known combat proc buffs — includes both damage AND non-damage/utility/resource procs
local KNOWN_PROC_AURAS = {
    -- Hunter
    ["Quick Strikes"]         = true,
    ["Quick Shots"]           = true,
    ["Resourcefulness"]       = true,
    ["Thrill of the Hunt"]    = true,
    ["Lock and Load"]         = true,
    ["Expose Weakness"]       = true,
    ["Master Tactician"]      = true,
    -- Warrior / Rogue
    ["Flurry"]                = true,
    ["Enrage"]                = true,
    ["Sudden Death"]          = true,
    ["Taste for Blood"]       = true,
    ["Sword and Board"]       = true,
    ["Relentless Strikes"]    = true,
    ["Ruthlessness"]          = true,
    ["Remorseless"]           = true,
    ["Find Weakness"]         = true,
    -- Paladin / Shaman / Druid
    ["Vengeance"]             = true,
    ["The Art of War"]        = true,
    ["Clearcasting"]          = true,
    ["Omen of Clarity"]       = true,
    ["Nature's Grace"]        = true,
    ["Predator's Swiftness"]  = true,
    ["Elemental Focus"]       = true,
    ["Maelstrom Weapon"]      = true,
    ["Tidal Waves"]           = true,
    ["Ancestral Fortitude"]   = true,
    ["Eclipse"]               = true,
    -- Mage / Warlock / Priest
    ["Shadow Trance"]         = true,
    ["Nightfall"]             = true,
    ["Backlash"]              = true,
    ["Molten Core"]           = true,
    ["Hot Streak"]            = true,
    ["Brain Freeze"]          = true,
    ["Fingers of Frost"]      = true,
    ["Impact"]                = true,
    ["Master of Elements"]    = true,
    ["Spirit Tap"]            = true,
    ["Focused Casting"]       = true,
    ["Surge of Light"]        = true,
    ["Inspiration"]           = true,
    ["Serendipity"]           = true,
    -- Enchants / Gear
    ["Holy Strength"]         = true,
    ["Crusader"]              = true,
    ["Mongoose"]              = true,
    ["Lightning Speed"]       = true,
    ["Unstable Power"]        = true,
}
ns.KNOWN_PROC_AURAS = KNOWN_PROC_AURAS

-- Known extra-attack items & proc spell names
local EXTRA_ATTACK_ITEMS = {
    { match = "Thrash Blade",    label = "Thrash",              swings = 1 },
    { match = "Flurry Axe",      label = "Flurry Axe",          swings = 1 },
    { match = "Ironfoe",         label = "Fury of Forgewright", swings = 2 },
    { match = "Hand of Justice", label = "Hand of Justice",     swings = 1 },
}

local EXTRA_ATTACK_PROC_SWINGS = {
    ["Thrash"]               = 1,
    ["Flurry Axe"]           = 1,
    ["Fury of Forgewright"]  = 2,
    ["Hand of Justice"]      = 1,
    ["Sword Specialization"] = 1,
    ["Windfury Attack"]      = 2,
    ["Windfury Weapon"]      = 2,
}

-- Tooltip patterns for scanning temporary/permanent on-hit weapon enchants, poisons & oils on slots 16/17
local WEAPON_ENCHANT_PATTERNS = {
    { match = "flametongue",    name = "Flametongue Weapon", school = 4  },
    { match = "fiery weapon",   name = "Fiery Weapon",       school = 4  },
    { match = "fiery blaze",    name = "Fiery Blaze",        school = 4  },
    { match = "instant poison", name = "Instant Poison",     school = 8  },
    { match = "wound poison",   name = "Wound Poison",       school = 8  },
    { match = "frostbrand",     name = "Frostbrand Weapon",  school = 16 },
    { match = "frost oil",      name = "Frost Oil",          school = 16 },
    { match = "shadow oil",     name = "Shadow Oil",         school = 32 },
}

-- Damage source tracking state
local dmTotals = {}                  -- [key] = last non-secret totalAmount from C_DamageMeter
local dmLockedInCombat = false       -- skips polling C_DamageMeter every hit once secret in current fight
local sawSessionUpdateInCombat = false
local lastSessionUpdateTime = 0
local lastFinalizedNativeSessionID = nil
local lastFinalizedGroupTotal = 0
local pendingPostFinalize = false
local postFinalizeTicker = nil
local postFinalizeAttempts = 0
local lastSummarySignature = nil
local pendingCasts = {}              -- FIFO queue of recent direct offensive UNIT_SPELLCAST_SUCCEEDED casts
local pendingNextMelee = nil         -- { name, icon, time, sawZeroTrigger } for on-next-melee abilities
local recentDotCasts = {}            -- [cleanName] = { [targetKey] = entry } (up to 4 targets per spell)
local lastDotAuraScanBySchool = {}   -- [schoolMask] = lastScanTimestamp (throttles raid UNIT_COMBAT aura scans)
local activeChannel = nil            -- { name, icon, school, period, nextTickAt, endTime, stoppedAt, phaseLocked }

-- On-next-melee abilities (commonly emit a 0-damage trigger WOUND right before the boosted swing)
local NEXT_MELEE_SPELLS = {
    ["Raptor Strike"] = true,
    ["Heroic Strike"] = true,
    ["Cleave"]        = true,
    ["Maul"]          = true,
}

-- Known DoT / Trap / Channel metadata:
-- school (1=Phys, 2=Holy, 4=Fire, 8=Nature, 16=Frost, 32=Shadow, 64=Arcane)
-- Note: Direct-primary spells with minor residual DoTs (Fireball, Pyroblast) stay in SPELL_SCHOOLS
-- so their hits/crits scroll in the main Feed and never steal Ignite ticks.
local DOT_SPELL_META = {
    -- Hunter
    ["Serpent Sting"]           = { school = 8,  period = 3.0, duration = 17 },
    ["Wyvern Sting"]            = { school = 8,  period = 2.0, duration = 14 },
    ["Explosive Shot"]          = { school = 4,  period = 1.0, duration = 3.5, hasDirectHit = true },
    ["Immolation Trap"]         = { school = 4,  period = 3.0, duration = 75, isTrap = true, isAoE = true },
    ["Immolation Trap Effect"]  = { school = 4,  period = 3.0, duration = 17, isTrap = true, isAoE = true },
    ["Explosive Trap"]          = { school = 4,  period = 2.0, duration = 75, isTrap = true, isAoE = true },
    ["Explosive Trap Effect"]   = { school = 4,  period = 2.0, duration = 22, isTrap = true, isAoE = true },
    ["Black Arrow"]             = { school = 32, period = 3.0, duration = 17 },
    ["Piercing Shots"]          = { school = 1,  period = 1.0, duration = 9  },
    -- Priest
    ["Shadow Word: Pain"]       = { school = 32, period = 3.0, duration = 26 },
    ["Devouring Plague"]        = { school = 32, period = 3.0, duration = 26 },
    ["Vampiric Touch"]          = { school = 32, period = 3.0, duration = 17 },
    ["Mind Flay"]               = { school = 32, period = 1.0, duration = 3.5, isChannel = true },
    ["Penance"]                 = { school = 2,  period = 1.0, duration = 2.5, isChannel = true },
    ["Holy Fire"]               = { school = 2,  period = 2.0, duration = 12,  hasDirectHit = true },
    ["Starshards"]              = { school = 64, period = 3.0, duration = 16 },
    -- Warlock
    ["Corruption"]              = { school = 32, period = 3.0, duration = 20 },
    ["Curse of Agony"]          = { school = 32, period = 2.0, duration = 26 },
    ["Curse of Doom"]           = { school = 32, period = 60.0, duration = 62 },
    ["Immolate"]                = { school = 4,  period = 3.0, duration = 17,  hasDirectHit = true },
    ["Siphon Life"]             = { school = 32, period = 3.0, duration = 32 },
    ["Drain Life"]              = { school = 32, period = 1.0, duration = 5.5, isChannel = true },
    ["Drain Soul"]              = { school = 32, period = 3.0, duration = 15.5, isChannel = true },
    ["Hellfire"]                = { school = 4,  period = 1.0, duration = 15.5, isChannel = true, isAoE = true },
    ["Rain of Fire"]            = { school = 4,  period = 2.0, duration = 8.5, isChannel = true, isAoE = true },
    ["Seed of Corruption"]      = { school = 32, period = 3.0, duration = 20, isAoE = true },
    ["Unstable Affliction"]     = { school = 32, period = 3.0, duration = 20 },
    ["Shadowflame"]             = { school = 4,  period = 2.0, duration = 9,   hasDirectHit = true },
    -- Warrior
    ["Rend"]                    = { school = 1,  period = 3.0, duration = 23 },
    ["Deep Wounds"]             = { school = 1,  period = 3.0, duration = 14 },
    -- Rogue
    ["Garrote"]                 = { school = 1,  period = 3.0, duration = 20 },
    ["Rupture"]                 = { school = 1,  period = 2.0, duration = 18 },
    ["Deadly Poison"]           = { school = 8,  period = 3.0, duration = 14 },
    -- Druid
    ["Moonfire"]                = { school = 64, period = 3.0, duration = 14,  hasDirectHit = true },
    ["Insect Swarm"]            = { school = 8,  period = 2.0, duration = 14 },
    ["Entangling Roots"]        = { school = 8,  period = 3.0, duration = 27 },
    ["Rake"]                    = { school = 1,  period = 3.0, duration = 11,  hasDirectHit = true },
    ["Rip"]                     = { school = 1,  period = 2.0, duration = 14 },
    ["Pounce Bleed"]            = { school = 1,  period = 3.0, duration = 20 },
    ["Lacerate"]                = { school = 1,  period = 3.0, duration = 17 },
    ["Hurricane"]               = { school = 8,  period = 1.0, duration = 10.5, isChannel = true, isAoE = true },
    ["Starfall"]                = { school = 64, period = 1.0, duration = 10.5, isAoE = true },
    -- Mage
    ["Ignite"]                  = { school = 4,  period = 2.0, duration = 6  },
    ["Flamestrike"]             = { school = 4,  period = 2.0, duration = 10,  hasDirectHit = true, isAoE = true },
    ["Blizzard"]                = { school = 16, period = 1.0, duration = 8.5, isChannel = true, isAoE = true },
    ["Arcane Missiles"]         = { school = 64, period = 1.0, duration = 5.5, isChannel = true },
    ["Living Bomb"]             = { school = 4,  period = 3.0, duration = 14 },
    -- Shaman
    ["Flame Shock"]             = { school = 4,  period = 3.0, duration = 14,  hasDirectHit = true },
    ["Searing Totem"]           = { school = 4,  period = 2.2, duration = 60, isAoE = true },
    ["Magma Totem"]             = { school = 4,  period = 2.0, duration = 22, isAoE = true },
    -- Paladin (periodic DoT debuffs applied by Seal of Vengeance / Seal of Corruption)
    ["Consecration"]            = { school = 2,  period = 1.0, duration = 10, isAoE = true },
    ["Holy Vengeance"]          = { school = 2,  period = 3.0, duration = 17 },
    ["Blood Corruption"]        = { school = 2,  period = 3.0, duration = 17 },
}

local DOT_NAME_PATTERNS = {
    { "Immolation Trap", { school = 4, period = 3.0, duration = 75, isTrap = true, isAoE = true } },
    { "Explosive Trap",  { school = 4, period = 2.0, duration = 75, isTrap = true, isAoE = true } },
    { "Serpent Sting",   { school = 8, period = 3.0, duration = 17 } },
    { "Deadly Poison",   { school = 8, period = 3.0, duration = 14 } },
    { "Deep Wound",      { school = 1, period = 3.0, duration = 14 } },
    { "Bleed",           { school = 1, period = 3.0, duration = 16 } },
}

-- Direct spell schools (DoTs & physical/ranged abilities are looked up dynamically via GetKnownSpellSchool)
local SPELL_SCHOOLS = {
    -- Paladin
    ["Holy Shock"]                 = 2,
    ["Judgement"]                  = 2,
    ["Judgement of Righteousness"] = 2,
    ["Judgement of Command"]       = 2,
    ["Judgement of Blood"]         = 2,
    ["Judgement of Vengeance"]     = 2,
    ["Judgement of the Martyr"]    = 2,
    ["Judgement of Light"]         = 2,
    ["Judgement of Wisdom"]        = 2,
    ["Judgement of Justice"]       = 2,
    ["Exorcism"]                   = 2,
    ["Hammer of Wrath"]            = 2,
    ["Holy Wrath"]                 = 2,
    ["Avenger's Shield"]           = 2,
    ["Holy Shield"]                = 2,
    ["Retribution Aura"]           = 2,
    ["Blessing of Sanctuary"]      = 2,
    ["Seal of Righteousness"]      = 2,
    ["Seal of Command"]            = 2,
    ["Seal of Vengeance"]          = 2,
    ["Seal of Corruption"]         = 2,
    ["Seal of Blood"]              = 2,
    ["Seal of the Martyr"]         = 2,
    -- Mage
    ["Fireball"]                   = 4,
    ["Pyroblast"]                  = 4,
    ["Fire Blast"]                 = 4,
    ["Scorch"]                     = 4,
    ["Blast Wave"]                 = 4,
    ["Dragon's Breath"]            = 4,
    ["Frostfire Bolt"]             = 4,
    ["Frostbolt"]                  = 16,
    ["Cone of Cold"]               = 16,
    ["Frost Nova"]                 = 16,
    ["Ice Lance"]                  = 16,
    ["Arcane Explosion"]           = 64,
    ["Arcane Blast"]               = 64,
    ["Arcane Barrage"]             = 64,
    -- Priest
    ["Smite"]                      = 2,
    ["Holy Nova"]                  = 2,
    ["Mind Blast"]                 = 32,
    ["Shadow Word: Death"]         = 32,
    -- Warlock
    ["Shadow Bolt"]                = 32,
    ["Shadowburn"]                 = 32,
    ["Death Coil"]                 = 32,
    ["Haunt"]                      = 32,
    ["Searing Pain"]               = 4,
    ["Soul Fire"]                  = 4,
    ["Incinerate"]                 = 4,
    ["Conflagrate"]                = 4,
    -- Shaman
    ["Lightning Bolt"]             = 8,
    ["Chain Lightning"]            = 8,
    ["Earth Shock"]                = 8,
    ["Lightning Shield"]           = 8,
    ["Thunderstorm"]               = 8,
    ["Lava Burst"]                 = 4,
    ["Fire Nova"]                  = 4,
    ["Flametongue Weapon"]         = 4,
    ["Frost Shock"]                = 16,
    ["Frostbrand Weapon"]          = 16,
    -- Druid
    ["Wrath"]                      = 8,
    ["Thorns"]                     = 8,
    ["Starfire"]                   = 64,
    -- Enchants / Poisons / Oils
    ["Instant Poison"]             = 8,
    ["Wound Poison"]               = 8,
    ["Fiery Weapon"]               = 4,
    ["Fiery Blaze"]                = 4,
    ["Frost Oil"]                  = 16,
    ["Shadow Oil"]                 = 32,
}

local function GetDotMeta(spellName)
    if not spellName then return nil end
    local clean = CleanSpellName(spellName)
    if DOT_SPELL_META[spellName] then return DOT_SPELL_META[spellName] end
    if clean and DOT_SPELL_META[clean] then return DOT_SPELL_META[clean] end
    for _, pat in ipairs(DOT_NAME_PATTERNS) do
        if spellName:find(pat[1], 1, true) then
            return pat[2]
        end
    end
    return nil
end

local function GetKnownSpellSchool(spellName)
    if not spellName then return nil end
    local clean = CleanSpellName(spellName) or spellName
    local dotMeta = GetDotMeta(clean)
    if dotMeta and dotMeta.school then return dotMeta.school end
    if SPELL_SCHOOLS[clean] then return SPELL_SCHOOLS[clean] end
    if ns.MELEE_ABILITIES and ns.MELEE_ABILITIES[clean] then return ns.MELEE_ABILITIES[clean] end
    if ns.RANGED_ABILITIES and ns.RANGED_ABILITIES[clean] then return ns.RANGED_ABILITIES[clean] end
    if clean:find("^Judgement of ") then return 2 end
    return nil
end

-- Triggered / passive / reactive damage sources that do not originate from direct button-press casts
local PASSIVE_DAMAGE_SPELLS = {
    ["Deep Wounds"]                   = true,
    ["Piercing Shots"]                = true,
    ["Ignite"]                        = true,
    ["Deadly Poison"]                 = true,
    ["Instant Poison"]                = true,
    ["Wound Poison"]                  = true,
    ["Fiery Weapon"]                  = true,
    ["Fiery Blaze"]                   = true,
    ["Flametongue Weapon"]            = true,
    ["Frostbrand Weapon"]             = true,
    ["Windfury Weapon"]               = true,
    ["Windfury Attack"]               = true,
    ["Frost Oil"]                     = true,
    ["Shadow Oil"]                    = true,
    ["Oil of Immolation"]             = true,
    ["Seal of Righteousness"]         = true,
    ["Seal of Command"]               = true,
    ["Seal of Vengeance"]             = true,
    ["Seal of Corruption"]            = true,
    ["Seal of Blood"]                 = true,
    ["Seal of the Martyr"]            = true,
    ["Holy Vengeance"]                = true,
    ["Blood Corruption"]              = true,
    ["Retribution Aura"]              = true,
    ["Blessing of Sanctuary"]         = true,
    ["Greater Blessing of Sanctuary"] = true,
    ["Holy Shield"]                   = true,
    ["Thorns"]                        = true,
    ["Lightning Shield"]              = true,
    ["Fire Shield"]                   = true,
    ["Molten Armor"]                  = true,
    ["Searing Totem"]                 = true,
    ["Magma Totem"]                   = true,
}

function ns.GetSpellTimelineMeta(spellName)
    if not spellName then return nil end
    local clean = CleanSpellName(spellName) or spellName
    local dotMeta = GetDotMeta(clean)
    local isPassive = PASSIVE_DAMAGE_SPELLS[clean] == true
        or (clean:find("Deadly Poison", 1, true) ~= nil)
        or (clean:find("Instant Poison", 1, true) ~= nil)
        or (clean:find("Wound Poison", 1, true) ~= nil)
        or (clean:find("Deep Wound", 1, true) ~= nil)
    if not dotMeta and not isPassive then
        return nil
    end
    return {
        isChannel    = (dotMeta and dotMeta.isChannel) == true,
        isDot        = (dotMeta ~= nil and not dotMeta.isChannel),
        period       = dotMeta and dotMeta.period or nil,
        duration     = dotMeta and dotMeta.duration or nil,
        hasDirectHit = (dotMeta and dotMeta.hasDirectHit) == true,
        isTrap       = (dotMeta and dotMeta.isTrap) == true,
        isPassive    = isPassive,
    }
end

-- Non-damaging utility/heal/buff spells that should never be queued as damage sources
local NON_DAMAGING_SPELLS = {
    ["Flash of Light"] = true, ["Holy Light"] = true, ["Lay on Hands"] = true,
    ["Cleanse"] = true, ["Purify"] = true, ["Divine Shield"] = true, ["Divine Protection"] = true,
    ["Divine Favor"] = true, ["Divine Illumination"] = true, ["Avenging Wrath"] = true,
    ["Redemption"] = true, ["Hammer of Justice"] = true, ["Repentance"] = true,
    ["Turn Evil"] = true, ["Turn Undead"] = true,
    ["Heal"] = true, ["Lesser Heal"] = true, ["Greater Heal"] = true, ["Flash Heal"] = true,
    ["Renew"] = true, ["Prayer of Healing"] = true, ["Power Word: Shield"] = true,
    ["Power Word: Fortitude"] = true, ["Divine Spirit"] = true, ["Shadow Protection"] = true,
    ["Dispel Magic"] = true, ["Cure Disease"] = true, ["Abolish Disease"] = true, ["Fade"] = true,
    ["Psychic Scream"] = true, ["Mind Soothe"] = true, ["Shackle Undead"] = true, ["Silence"] = true,
    ["Power Infusion"] = true, ["Inner Focus"] = true,
    ["Healing Touch"] = true, ["Rejuvenation"] = true, ["Regrowth"] = true, ["Tranquility"] = true,
    ["Mark of the Wild"] = true, ["Gift of the Wild"] = true, ["Innervate"] = true, ["Barkskin"] = true,
    ["Remove Curse"] = true, ["Abolish Poison"] = true, ["Cure Poison"] = true,
    ["Faerie Fire"] = true, ["Faerie Fire (Feral)"] = true, ["Demoralizing Roar"] = true,
    ["Growl"] = true, ["Hibernate"] = true, ["Soothe Animal"] = true,
    ["Healing Wave"] = true, ["Lesser Healing Wave"] = true, ["Chain Heal"] = true,
    ["Water Shield"] = true, ["Earth Shield"] = true, ["Ghost Wolf"] = true,
    ["Bloodlust"] = true, ["Heroism"] = true, ["Fire Nova Totem"] = true,
    ["Arcane Intellect"] = true, ["Arcane Brilliance"] = true, ["Ice Barrier"] = true,
    ["Mana Shield"] = true, ["Ice Block"] = true, ["Blink"] = true, ["Evocation"] = true,
    ["Polymorph"] = true, ["Remove Lesser Curse"] = true, ["Presence of Mind"] = true, ["Arcane Power"] = true,
    ["Counterspell"] = true, ["Slow"] = true, ["Icy Veins"] = true, ["Combustion"] = true,
    ["Mend Pet"] = true, ["Feed Pet"] = true, ["Revive Pet"] = true, ["Call Pet"] = true,
    ["Dismiss Pet"] = true, ["Feign Death"] = true, ["Rapid Fire"] = true, ["Bestial Wrath"] = true,
    ["Intimidation"] = true, ["Deterrence"] = true, ["Readiness"] = true, ["Misdirection"] = true,
    ["Disengage"] = true, ["Hunter's Mark"] = true, ["Flare"] = true, ["Eyes of the Beast"] = true,
    ["Scorpid Sting"] = true, ["Viper Sting"] = true, ["Concussive Shot"] = true,
    ["Freezing Trap"] = true, ["Frost Trap"] = true, ["Snake Trap"] = true, ["Scare Beast"] = true, ["Tranquilizing Shot"] = true,
    ["Bloodrage"] = true, ["Berserker Rage"] = true, ["Battle Shout"] = true, ["Commanding Shout"] = true,
    ["Sunder Armor"] = true, ["Demoralizing Shout"] = true, ["Challenging Shout"] = true,
    ["Taunt"] = true, ["Intimidating Shout"] = true, ["Disarm"] = true, ["Piercing Howl"] = true,
    ["Shield Block"] = true, ["Shield Wall"] = true, ["Last Stand"] = true, ["Retaliation"] = true,
    ["Recklessness"] = true, ["Death Wish"] = true, ["Sweeping Strikes"] = true,
    ["Sprint"] = true, ["Evasion"] = true, ["Vanish"] = true, ["Stealth"] = true, ["Slice and Dice"] = true,
    ["Blade Flurry"] = true, ["Adrenaline Rush"] = true, ["Cold Blood"] = true, ["Preparation"] = true,
    ["Feint"] = true, ["Distract"] = true, ["Expose Armor"] = true, ["Sap"] = true, ["Blind"] = true,
    ["Life Tap"] = true, ["Dark Pact"] = true, ["Demon Armor"] = true, ["Demon Skin"] = true, ["Fel Armor"] = true,
    ["Curse of the Elements"] = true, ["Curse of Elements"] = true, ["Curse of Recklessness"] = true,
    ["Curse of Weakness"] = true, ["Curse of Tongues"] = true, ["Curse of Shadow"] = true,
    ["Curse of Exhaustion"] = true, ["Fear"] = true, ["Howl of Terror"] = true, ["Banish"] = true,
    ["Berserking"] = true, ["Blood Fury"] = true, ["Stoneform"] = true, ["Will of the Forsaken"] = true,
    ["Perception"] = true, ["Shadowmeld"] = true, ["War Stomp"] = true,
}

local function IsNonDamagingSpell(name)
    if not name then return true end
    if NON_DAMAGING_SPELLS[name] then return true end
    if name:find("^Blessing of ") or name:find("^Greater Blessing of ") then return true end
    if name:find("^Seal of ") or name:find(" Aura$") or name:find("^Aspect of ") then return true end
    if name:find("^Track ") or name:find("^Find ") or name:find("^Sense ") then return true end
    if name:find(" Stance$") or name:find(" Form$") or name:find(" Presence$") then return true end
    if name:find(" Armor$") or name:find(" Shout$") then return true end
    if name:find(" Totem$") and not (name:find("Searing", 1, true) or name:find("Magma", 1, true)) then
        return true
    end
    return false
end
ns.IsNonDamagingSpell = IsNonDamagingSpell

local spellDotDescCache = {}

local DESC_SCHOOL_KEYWORDS = {
    { "holy damage",     2 },
    { "fire damage",     4 },
    { "nature damage",   8 },
    { "frost damage",   16 },
    { "shadow damage",  32 },
    { "arcane damage",  64 },
    { "bleed",           1 },
    { "physical damage", 1 },
}

local function InferDotMetaFromDescription(spellID)
    local sid = ns.SafeNumber(spellID)
    if not sid then return nil end
    local cached = spellDotDescCache[sid]
    if cached ~= nil then
        return (cached ~= false) and cached or nil
    end

    local desc = nil
    if C_Spell and C_Spell.GetSpellDescription then
        local ok, d = pcall(C_Spell.GetSpellDescription, sid)
        if ok then desc = ns.SafeString(d) end
    end
    if not desc or desc == "" then
        return nil -- don't poison cache if description wasn't loaded/secret
    end

    local low = desc:lower()
    local isPeriodicDmg = low:find("damage over %d+")
        or low:find("damage every %d+")
        or low:find("additional .*damage over %d+")
        or low:find("burns? .*for .*damage over")
        or low:find("bleed.*damage over")
    if not isPeriodicDmg then
        spellDotDescCache[sid] = false
        return nil
    end

    local school = nil
    for _, kw in ipairs(DESC_SCHOOL_KEYWORDS) do
        if low:find(kw[1], 1, true) then
            school = kw[2]
            break
        end
    end
    if not school then
        spellDotDescCache[sid] = false
        return nil
    end

    local dur = tonumber(low:match("over (%d+)%s*sec")) or 18
    local period = tonumber(low:match("every (%d+)%s*sec")) or 3.0
    local meta = {
        school = school,
        period = math.max(1.0, math.min(6.0, period)),
        duration = math.max(6, math.min(60, dur + 2)),
    }
    spellDotDescCache[sid] = meta
    return meta
end

local function ClassifyDotSpell(spellName, spellID)
    if not spellName then return false, nil, nil end
    local meta = GetDotMeta(spellName)
    if meta then
        return true, meta.school, meta
    end
    if IsNonDamagingSpell(spellName) then
        return false, nil, nil
    end
    if spellID then
        local descMeta = InferDotMetaFromDescription(spellID)
        if descMeta then
            return true, descMeta.school, descMeta
        end
    end
    return false, nil, nil
end

local function RecordDotCast(name, icon, meta, phaseLocked)
    local clean = CleanSpellName(name)
    if not clean then return end
    local now = GetTime()
    local period = (meta and meta.period) or 3.0
    local ttl = (meta and meta.duration) or 24
    local school = (meta and meta.school) or nil
    local enemyUnit = ns.GetActiveEnemyUnit() or "target"
    local targetName = ns.SafeUnitName(enemyUnit)
    local isTrap = (meta and meta.isTrap) == true
    local isAoE = (meta and meta.isAoE) == true
    local targetKey = (isTrap or isAoE) and "_aoe" or (targetName or "_default")

    local byTarget = recentDotCasts[clean]
    if not byTarget then
        byTarget = {}
        recentDotCasts[clean] = byTarget
    else
        -- Prune expired & cap at 4 targets per DoT spell
        local count = 0
        local oldestKey, oldestTime = nil, math.huge
        for tk, ent in pairs(byTarget) do
            if now > ent.expiresAt then
                byTarget[tk] = nil
            elseif tk ~= targetKey then
                count = count + 1
                if (ent.castAt or 0) < oldestTime then
                    oldestTime = ent.castAt or 0
                    oldestKey = tk
                end
            end
        end
        if count >= 4 and oldestKey then
            byTarget[oldestKey] = nil
        end
    end

    local nextTickAt = nil
    if phaseLocked or not isTrap then
        nextTickAt = now + period
    end

    byTarget[targetKey] = {
        name = clean,
        icon = icon,
        school = school,
        period = period,
        castAt = now,
        nextTickAt = nextTickAt,
        expiresAt = now + ttl,
        targetName = targetName,
        isTrap = isTrap,
        isAoE = isAoE,
        phaseLocked = phaseLocked == true,
    }
    if school then
        lastDotAuraScanBySchool[school] = 0
    end
    if inCombat and not isTrap and not isAoE and not phaseLocked then
        auraLedger.pendingTargetDot = { spell = clean, targetKey = targetKey, castAt = now }
    end
end

local function FindDueDotOrChannelBySchool(schoolMask, now)
    local mask = ns.SafeNumber(schoolMask)
    if not mask then return nil, nil, nil end

    local enemyUnit = ns.GetActiveEnemyUnit() or "target"
    local curTargetName = ns.SafeUnitName(enemyUnit)
    local bestEntry = nil
    local bestKind = nil
    local bestScore = 9999

    -- 1. Active channeled spell (Mind Flay, Drain Life, Drain Soul, Blizzard, Arcane Missiles, Penance, etc.)
    if activeChannel then
        local expired = (activeChannel.stoppedAt and (now - activeChannel.stoppedAt) > 0.25)
            or (activeChannel.endTime and now > (activeChannel.endTime + 0.35))
        if expired then
            activeChannel = nil
        elseif activeChannel.school == mask then
            local chanPeriod = activeChannel.period or 1.0
            local err = math.abs(now - (activeChannel.nextTickAt or now))
            local chanTol = activeChannel.phaseLocked and math.max(0.50, chanPeriod * 0.50) or (chanPeriod + 0.35)
            if err <= chanTol then
                bestEntry = activeChannel
                bestKind = "channel"
                bestScore = err
            end
        end
    end

    -- 2. Active periodic DoTs / traps of the same school using phase-locked nextTickAt (per target)
    for k, byTarget in pairs(recentDotCasts) do
        local anyAlive = false
        for tk, entry in pairs(byTarget) do
            if now > entry.expiresAt then
                byTarget[tk] = nil
            else
                anyAlive = true
                if entry.school == mask then
                    local score
                    local maxTol
                    if entry.isTrap and not entry.nextTickAt then
                        score = 0.45
                        maxTol = 0.80
                    else
                        local period = entry.period or 3.0
                        while entry.nextTickAt and (now - entry.nextTickAt) > (period * 0.65) do
                            entry.nextTickAt = entry.nextTickAt + period
                        end
                        score = math.abs(now - (entry.nextTickAt or now))
                        if entry.phaseLocked then
                            maxTol = math.min(0.65, math.max(0.45, period * 0.35))
                        else
                            maxTol = math.min(0.95, math.max(0.60, period * 0.48))
                        end
                    end

                    if not entry.isAoE and not entry.isTrap and curTargetName and entry.targetName and entry.targetName ~= curTargetName then
                        score = score + 1.50
                    end

                    if score <= maxTol and score < bestScore then
                        bestScore = score
                        bestEntry = entry
                        bestKind = "dot"
                    end
                end
            end
        end
        if not anyAlive then
            recentDotCasts[k] = nil
        end
    end

    if bestEntry then
        if bestKind == "channel" then
            bestEntry.phaseLocked = true
            bestEntry.nextTickAt = now + (bestEntry.period or 1.0)
            return bestEntry.name, bestEntry.icon, "channel_tick"
        else
            bestEntry.phaseLocked = true
            bestEntry.nextTickAt = now + (bestEntry.period or 3.0)
            if bestEntry.isTrap then
                bestEntry.expiresAt = math.min(bestEntry.expiresAt, now + 22)
            end
            return bestEntry.name, bestEntry.icon, "dot_phase"
        end
    end

    return nil, nil, nil
end

-- Recent manually initiated player casts (so we can distinguish procs from manual presses)
local recentSentByID = {}
local recentSentByName = {}
local lastSentTargetName = nil

-- Deduplication map for procs (key -> last timestamp) and per-combat proc counter
local recentProcs = {}
local combatProcs = {} -- [cleanName] = { name, icon, count }

-- Pre-resolved known reactive abilities for SPELL_UPDATE_USABLE (zero per-event GetSpellInfo allocations!)
local REACTIVE_SPELL_NAMES = {
    "Mongoose Bite",
    "Counterattack",
    "Overpower",
    "Revenge",
    "Riposte",
    "Victory Rush",
}
local knownReactiveSpells = {} -- array of { id, name, icon }
local reactiveState = {}

-- Mundane non-proc spells to ignore on UNIT_SPELLCAST_SUCCEEDED
local IGNORED_PROC_CASTS = {
    ["Attack"] = true,
    ["Wand"]   = true,
    ["Melee"]  = true,
}

-- Non-damaging Hunter/Warlock pet utility casts that should never arm petAbilityPending
local NON_DAMAGING_PET_CASTS = {
    ["Growl"]               = true,
    ["Furious Howl"]        = true,
    ["Dash"]                = true,
    ["Dive"]                = true,
    ["Cower"]               = true,
    ["Prowl"]               = true,
    ["Shell Shield"]        = true,
    ["Roar of Sacrifice"]   = true,
    ["Roar of Recovery"]    = true,
    ["Call of the Wild"]    = true,
    ["Rabid"]               = true,
    ["Phase Shift"]         = true,
    ["Fire Shield"]         = true,
    ["Blood Pact"]          = true,
    ["Sacrifice"]           = true,
    ["Consume Shadows"]     = true,
    ["Torment"]             = true,
    ["Suffering"]           = true,
    ["Lesser Invisibility"] = true,
    ["Paranoia"]            = true,
    ["Spell Lock"]          = true,
    ["Devour Magic"]        = true,
    ["Seduction"]           = true,
}

local MISS_LABELS = {
    MISS    = "Miss",
    DODGE   = "Dodge",
    PARRY   = "Parry",
    BLOCK   = "Block",
    RESIST  = "Resist",
    IMMUNE  = "Immune",
    EVADE   = "Evade",
    DEFLECT = "Deflect",
    ABSORB  = "Absorb",
    REFLECT = "Reflect",
}

local function IsTargetHostile()
    return ns.GetActiveEnemyUnit() ~= nil
end

local function IsOnTaxi()
    if UnitOnTaxi then
        local ok, taxi = pcall(UnitOnTaxi, "player")
        if ok and ns.SafeBool(taxi) then return true end
    end
    return false
end

local function IsGrouped()
    if IsInGroup then
        local ok, g = pcall(IsInGroup)
        if ok and ns.SafeBool(g) then return true end
    end
    if IsInRaid then
        local ok, r = pcall(IsInRaid)
        if ok and ns.SafeBool(r) then return true end
    end
    return false
end

local function IsPlayerAutoAttacking()
    if isAutoAttacking then return true end
    if C_Spell and C_Spell.IsCurrentSpell then
        local ok, v = pcall(C_Spell.IsCurrentSpell, ns.SPELL_AUTO_ATTACK)
        if ok and ns.SafeBool(v) then return true end
    elseif IsCurrentSpell then
        local ok, v = pcall(IsCurrentSpell, ns.SPELL_AUTO_ATTACK)
        if ok and ns.SafeBool(v) then return true end
    end
    return false
end

local function IsStrictlyInCombat()
    if IsOnTaxi() then return false end
    if inCombat or isAutoAttacking then return true end
    if UnitAffectingCombat then
        local ok, c = pcall(UnitAffectingCombat, "player")
        if ok and ns.SafeBool(c) then return true end
    end
    return false
end

local function IsMyActiveCombat()
    if IsStrictlyInCombat() then return true end
    if IsOnTaxi() then return false end
    return (GetTime() - lastPlayerActionTime) <= 3.0
end

local function WasManuallyCast(spellID, spellName)
    local now = GetTime()
    if spellID and recentSentByID[spellID] and (now - recentSentByID[spellID]) <= 2.5 then
        return true
    end
    if spellName and recentSentByName[spellName] and (now - recentSentByName[spellName]) <= 2.5 then
        return true
    end
    return false
end

local function EmitProc(name, icon, subText, sourceTag, instanceID)
    local cleanName = ns.SafeString(name)
    if not cleanName or cleanName == "" then return end

    local now = GetTime()
    local key = cleanName:lower()
    if recentProcs[key] and (now - recentProcs[key]) < 0.35 then
        return
    end
    recentProcs[key] = now

    if not icon then
        local _, foundIcon = ns.GetSpellInfoSafe(cleanName)
        icon = foundIcon
    end

    local pc = combatProcs[cleanName]
    if not pc then
        combatProcs[cleanName] = { name = cleanName, icon = icon, count = 1 }
    else
        pc.count = pc.count + 1
        if not pc.icon and icon then pc.icon = icon end
    end

    ns.Debug("PROC [%s]: %s%s", sourceTag or "?", cleanName, subText and (" (" .. subText .. ")") or "")
    if ns.BuffImpact then
        if ns.BuffImpact.RecordProcEvent then
            ns.BuffImpact:RecordProcEvent(now, cleanName, icon)
        end
        -- Skip redundant OnBuffActivated when ProcessPlayerAuraEntry already recorded exact aura.duration & spellId!
        if sourceTag ~= "AURA" and sourceTag ~= "AURA_REFRESH" and ns.BuffImpact.OnBuffActivated then
            ns.BuffImpact:OnBuffActivated(nil, cleanName, icon, now, instanceID)
        end
    end
    if ns.Feed and ns.Feed.PushProc then
        ns.Feed:PushProc(cleanName .. "!", icon, subText)
    end
end

--------------------------------------------------------------------------------
-- Reactive spell usability edge detection (pre-resolved, zero hot-path overhead)
--------------------------------------------------------------------------------
local function RefreshKnownReactiveSpells()
    wipe(knownReactiveSpells)
    wipe(reactiveState)
    for _, spellName in ipairs(REACTIVE_SPELL_NAMES) do
        local name, icon, spellID = ns.GetSpellInfoSafe(spellName)
        if spellID then
            local known = false
            if IsPlayerSpell then
                local okK, k = pcall(IsPlayerSpell, spellID)
                known = okK and ns.SafeBool(k)
            elseif IsSpellKnown then
                local okK, k = pcall(IsSpellKnown, spellID)
                known = okK and ns.SafeBool(k)
            end
            if known then
                knownReactiveSpells[#knownReactiveSpells + 1] = {
                    id = spellID,
                    name = name or spellName,
                    icon = icon,
                }
            end
        end
    end
    if C_Spell and C_Spell.IsSpellUsable then
        for i = 1, #knownReactiveSpells do
            local sp = knownReactiveSpells[i]
            local okU, usable = pcall(C_Spell.IsSpellUsable, sp.id)
            reactiveState[sp.id] = okU and ns.SafeBool(usable)
        end
    end
end

local function CheckReactiveSpells(seedOnly)
    if #knownReactiveSpells == 0 or not C_Spell or not C_Spell.IsSpellUsable then return end
    for i = 1, #knownReactiveSpells do
        local sp = knownReactiveSpells[i]
        local okU, usable = pcall(C_Spell.IsSpellUsable, sp.id)
        local nowUsable = okU and ns.SafeBool(usable)
        local prev = reactiveState[sp.id]
        reactiveState[sp.id] = nowUsable

        if not seedOnly and prev == false and nowUsable == true and IsMyActiveCombat() then
            EmitProc(sp.name, sp.icon, nil, "USABLE")
        end
    end
end

--------------------------------------------------------------------------------
-- Damage source attribution & shared C_DamageMeter spell resolver (Forever 16001)
--------------------------------------------------------------------------------
local function GetLatestAvailableSessionID()
    if not C_DamageMeter or not C_DamageMeter.GetAvailableCombatSessions then
        return nil, false
    end
    local ok, avail = pcall(C_DamageMeter.GetAvailableCombatSessions)
    if not ok then return nil, false end
    if ns.IsSecret(avail) then return nil, true end
    if type(avail) ~= "table" or #avail == 0 then return nil, false end
    local newest = avail[#avail]
    if ns.IsSecret(newest) then return nil, true end
    if type(newest) ~= "table" then return nil, false end
    if ns.IsSecret(newest.sessionID) then return nil, true end
    return ns.SafeNumber(newest.sessionID), false
end

local function GetPlayerDamageMeterSpells(sessionOverride, sessionIDOverride)
    if not Enum or not Enum.DamageMeterSessionType then
        return nil, false
    end
    local curType = Enum.DamageMeterSessionType.Current
    local session, isSecret = sessionOverride, false
    if not session then
        session, isSecret = ns.GetNativeDamageSession(curType)
        if isSecret or not session then
            return nil, isSecret
        end
    end

    local sources = session.combatSources
    if ns.IsSecret(sources) then return nil, true end
    if type(sources) ~= "table" then return nil, false end

    local playerGUID, playerCreatureID = nil, nil
    for i = 1, #sources do
        local s = sources[i]
        if ns.IsSecret(s) then return nil, true end
        if type(s) == "table" and ns.SafeBool(s.isLocalPlayer) then
            if ns.IsSecret(s.sourceGUID) or ns.IsSecret(s.sourceCreatureID) then
                return nil, true
            end
            playerGUID = ns.SafeString(s.sourceGUID)
            playerCreatureID = ns.SafeNumber(s.sourceCreatureID)
            break
        end
    end
    if not playerGUID and not playerCreatureID then
        return nil, false
    end

    local queryType = (not sessionIDOverride) and curType or nil
    return ns.GetNativeSourceSpells(
        queryType,
        sessionIDOverride,
        playerGUID,
        playerCreatureID
    )
end

local function IsTrapOrTotemNonPet(creature, spellName)
    local c = creature or ""
    local s = spellName or ""
    if c:find("Elemental", 1, true) or c:find("Viper", 1, true) or c:find("Snake", 1, true) then
        return false
    end
    if c:find("Trap", 1, true) or c:find("Totem", 1, true)
        or s:find("Trap", 1, true) or s:find("Totem", 1, true)
        or s == "Searing Bolt" then
        return true
    end
    return false
end

local function IsPetDamageSpell(sp, spellName)
    local creature = ns.SafeString(sp.creatureName)
    if IsTrapOrTotemNonPet(creature, spellName) then
        return false
    end
    if not ns.IsSecret(sp.combatSpellDetails) and type(sp.combatSpellDetails) == "table" then
        if ns.SafeBool(sp.combatSpellDetails.isPet) then
            return true
        end
    end
    if creature and creature ~= "" then
        return true
    end
    return false
end

-- Single shared spell resolver used by both Tracker and DamageMeter (returns entries, filteredTotal, rawAllTotal, isSecret)
function ns.ResolveNativeCombatSpells(combatSpells, actorTotal, isLocalPlayer)
    if not combatSpells then
        return {}, 0, 0, false
    end
    local filterPets = ns.db and ns.db.filterPetHits == true
    local byName = {}
    local filteredSum = 0
    local rawAllSum = 0

    for i = 1, #combatSpells do
        local sp = combatSpells[i]
        if ns.IsSecret(sp) then
            return nil, 0, 0, true
        end
        if type(sp) == "table" then
            if ns.IsSecret(sp.spellID) or ns.IsSecret(sp.totalAmount) then
                return nil, 0, 0, true
            end
            local sid = ns.SafeNumber(sp.spellID)
            local total = ns.SafeNumber(sp.totalAmount)
            if sid and total and total > 0 then
                rawAllSum = rawAllSum + total
                local rawName, icon
                if sid == ns.SPELL_AUTO_ATTACK then
                    rawName = "Melee"
                    icon = isLocalPlayer and ns.GetMainHandIcon() or 135274
                elseif sid == ns.SPELL_AUTO_SHOT then
                    rawName = "Auto Shot"
                    icon = isLocalPlayer and ns.GetRangedIcon() or 135498
                else
                    rawName, icon = ns.GetSpellInfoSafe(sid)
                end

                if rawName then
                    local isPet = IsPetDamageSpell(sp, rawName)
                    if not (isPet and filterPets) then
                        local isDot, dotSchool, cleanName, school
                        if isPet then
                            isDot = false
                            local basePetName = CleanSpellName(rawName) or rawName
                            cleanName = (sid == ns.SPELL_AUTO_ATTACK or basePetName == "Melee") and "Pet" or ("Pet: " .. basePetName)
                            icon = isLocalPlayer and ns.GetPetIconSafe() or (icon or 132161)
                            school = GetKnownSpellSchool(basePetName) or 1
                        else
                            isDot, dotSchool = ClassifyDotSpell(rawName, sid)
                            cleanName = CleanSpellName(rawName) or rawName
                            school = dotSchool or GetKnownSpellSchool(cleanName) or 1
                        end

                        filteredSum = filteredSum + total
                        local cleanIcon = ns.SafeNumber(icon) or ns.SafeString(icon)
                        local bucket = byName[cleanName]
                        if not bucket then
                            byName[cleanName] = {
                                name = cleanName,
                                icon = cleanIcon,
                                total = total,
                                school = school,
                                isDot = isDot and true or false,
                                isPet = isPet and true or false,
                            }
                        else
                            bucket.total = bucket.total + total
                            if not bucket.icon and cleanIcon then bucket.icon = cleanIcon end
                            if isDot then bucket.isDot = true end
                        end
                    end
                end
            end
        end
    end

    local roundedFiltered = math.floor(filteredSum + 0.5)
    local denom = ((not filterPets) and actorTotal and actorTotal > 0) and actorTotal or roundedFiltered
    local entries = {}
    for _, entry in pairs(byName) do
        entry.total = math.floor(entry.total + 0.5)
        entry.pct = (denom > 0) and ((entry.total / denom) * 100) or 0
        entries[#entries + 1] = entry
    end
    table.sort(entries, function(a, b)
        if a.total ~= b.total then return a.total > b.total end
        return (a.name or "") < (b.name or "")
    end)

    return entries, roundedFiltered, math.floor(rawAllSum + 0.5), false
end

local function BuildSortedProcEntries()
    local list = {}
    local totalCount = 0
    for _, p in pairs(combatProcs) do
        if p.count and p.count > 0 then
            list[#list + 1] = { name = p.name, icon = p.icon, count = p.count }
            totalCount = totalCount + p.count
        end
    end
    table.sort(list, function(a, b)
        if a.count ~= b.count then
            return a.count > b.count
        end
        return (a.name or "") < (b.name or "")
    end)
    return list, totalCount
end

local function StopPostFinalizeTicker()
    if postFinalizeTicker then
        postFinalizeTicker:Cancel()
        postFinalizeTicker = nil
    end
    postFinalizeAttempts = 0
end

local CatchPostCombatProcAuras

local function SumSessionSourcesTotal(sources)
    if ns.IsSecret(sources) then return 0, true end
    if type(sources) ~= "table" then return 0, false end
    local sum = 0
    for i = 1, #sources do
        local s = sources[i]
        if ns.IsSecret(s) then return 0, true end
        if type(s) == "table" then
            if ns.IsSecret(s.totalAmount) then return 0, true end
            sum = sum + (ns.SafeNumber(s.totalAmount) or 0)
        end
    end
    return sum, false
end

-- Returns (didFinalize, blockedBySecrets)
local function FinalizeCombatDots(isRapidRecombatFlush)
    if not ns.db then return false, false end

    local latestAvailID, availSecret = GetLatestAvailableSessionID()
    if availSecret then
        return false, true
    end

    -- Detect 0-damage pulls (riding past aggroed mobs / immediate leash) while preserving opening-hit one-shots & Feign Death re-entries!
    local curType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    local session, usedSessionID = nil, nil
    local isSameAlreadyFinalizedID = (latestAvailID ~= nil and latestAvailID == lastFinalizedNativeSessionID)
    local candidateNewSession = (not isSameAlreadyFinalizedID) and (
        sawSessionUpdateInCombat or (latestAvailID ~= nil and latestAvailID ~= lastFinalizedNativeSessionID)
    )

    if curType then
        local curSession, curSecret = ns.GetNativeDamageSession(curType)
        if curSecret then
            return false, true
        end
        local curSources = curSession and curSession.combatSources
        if ns.IsSecret(curSources) then
            return false, true
        end
        if curSession and ns.IsSecret(curSession.maxAmount) then
            return false, true
        end
        local curGroupSum, curSumSecret = SumSessionSourcesTotal(curSources)
        if curSumSecret then
            return false, true
        end
        -- Recognize same-sessionID ongoing encounters (e.g. Feign Death re-entry or Target Dummy) where any actor's damage grew!
        local grewOnSameSession = (isSameAlreadyFinalizedID and curGroupSum > (lastFinalizedGroupTotal + 0.5))

        if (candidateNewSession or grewOnSameSession) and curSession and type(curSources) == "table" and #curSources > 0 and not isRapidRecombatFlush then
            session = curSession
        elseif (candidateNewSession or isRapidRecombatFlush) and C_DamageMeter and C_DamageMeter.GetAvailableCombatSessions then
            local okA, avail = pcall(C_DamageMeter.GetAvailableCombatSessions)
            if okA then
                if ns.IsSecret(avail) then return false, true end
                if type(avail) == "table" and #avail > 0 then
                    local minIdx = isRapidRecombatFlush and math.max(1, #avail - 1) or #avail
                    for idx = #avail, minIdx, -1 do
                        local item = avail[idx]
                        if ns.IsSecret(item) then return false, true end
                        local sid = (type(item) == "table" and not ns.IsSecret(item.sessionID)) and ns.SafeNumber(item.sessionID) or nil
                        if sid and sid ~= lastFinalizedNativeSessionID then
                            local byID, idSecret = ns.GetNativeDamageSessionByID(sid)
                            if idSecret then return false, true end
                            local idSources = byID and byID.combatSources
                            if ns.IsSecret(idSources) then return false, true end
                            if byID and type(idSources) == "table" and #idSources > 0 then
                                session = byID
                                usedSessionID = sid
                                break
                            end
                        end
                    end
                end
            end
        end
    end

    -- Verify every source in `session` has completely unlocked (amounts + identity!) before finalizing
    local groupSourceCount = 0
    local groupTotalAmount = 0
    if session then
        if ns.IsSecret(session.maxAmount) or ns.IsSecret(session.durationSeconds) then
            return false, true
        end
        local sources = session.combatSources
        if ns.IsSecret(sources) then
            return false, true
        end
        if type(sources) == "table" then
            for i = 1, #sources do
                local s = sources[i]
                if ns.IsSecret(s) then return false, true end
                if type(s) == "table" then
                    if ns.IsSecret(s.totalAmount) or ns.IsSecret(s.amountPerSecond)
                        or ns.IsSecret(s.sourceGUID) or ns.IsSecret(s.name) or ns.IsSecret(s.classFilename) then
                        return false, true
                    end
                    groupTotalAmount = groupTotalAmount + (ns.SafeNumber(s.totalAmount) or 0)
                end
            end
            groupSourceCount = #sources
        end
    end

    local entries, grandTotal = {}, 0
    if session then
        local combatSpells, spellsSecret = GetPlayerDamageMeterSpells(session, usedSessionID)
        if spellsSecret then
            return false, true
        end
        local resolvedEntries, filteredTotal, _, resolveSecret = ns.ResolveNativeCombatSpells(combatSpells, nil, true)
        if resolveSecret then
            return false, true
        end
        entries = resolvedEntries or {}
        grandTotal = filteredTotal or 0
    end

    -- If frame-0 post-combat aura scans were blocked by secrets, re-reconcile now that secrets have unlocked!
    if postCombatProcsWereSecret and CatchPostCombatProcAuras then
        CatchPostCombatProcAuras(lastCombatEndTime > 0 and lastCombatEndTime or GetTime())
    end
    if ns.BuffImpact and ns.BuffImpact.NeedsPostCombatReconcile and ns.BuffImpact:NeedsPostCombatReconcile() then
        ns.BuffImpact:ReconcilePostCombatAuras(lastCombatEndTime > 0 and lastCombatEndTime or GetTime(), auraLedger.player)
    end
    if ns.IsFeatureActive("damageMeter") and ns.DamageMeter and ns.DamageMeter.NeedsGroupPostCombatReconcile and ns.DamageMeter:NeedsGroupPostCombatReconcile() then
        ns.DamageMeter:ReconcileGroupPostCombatAuras(lastCombatEndTime > 0 and lastCombatEndTime or GetTime())
    end

    local procEntries, totalProcs = BuildSortedProcEntries()
    local missCount = (ns.BuffImpact and ns.BuffImpact.GetRecordedMissCount and ns.BuffImpact:GetRecordedMissCount()) or 0
    local hasLocalActivity = (grandTotal > 0 or totalProcs > 0 or missCount > 0)
    local hasGroupDamage = (session ~= nil and groupSourceCount > 0 and groupTotalAmount > 0)

    if not hasLocalActivity and not hasGroupDamage then
        pendingPostFinalize = false
        StopPostFinalizeTicker()
        return false, false
    end

    local resolvedID = usedSessionID or latestAvailID
    local sigSessionKey = session and tostring(resolvedID or "cur") or "nodmg"
    local sig = string.format("%s:%d:%d:%s:%d:%d:%d:%d",
        sigSessionKey,
        math.floor(grandTotal + 0.5),
        #entries,
        entries[1] and entries[1].name or "",
        totalProcs,
        missCount,
        groupSourceCount,
        math.floor(groupTotalAmount + 0.5)
    )
    if sig == lastSummarySignature then
        pendingPostFinalize = false
        StopPostFinalizeTicker()
        return false, false
    end
    lastSummarySignature = sig
    if hasGroupDamage then
        if resolvedID then
            lastFinalizedNativeSessionID = resolvedID
        end
        lastFinalizedGroupTotal = groupTotalAmount
    end
    pendingPostFinalize = false
    StopPostFinalizeTicker()
    wipe(dmTotals) -- reset cross-fight deltas cleanly once fight is finalized

    local meterActive = ns.IsFeatureActive("damageMeter") and ns.DamageMeter ~= nil
    local prevLocal = (meterActive and resolvedID and ns.DamageMeter.GetContinuationActor)
        and ns.DamageMeter:GetContinuationActor(resolvedID, true) or nil
    local phaseEntries, phaseTotal = entries, grandTotal
    if prevLocal and ns.ComputeDeltaSpells then
        phaseEntries, phaseTotal = ns.ComputeDeltaSpells(entries, prevLocal.spells)
    end

    local buffEntries = {}
    local timelineSnapshot = nil
    if hasLocalActivity and ns.BuffImpact then
        if phaseTotal > 0 and ns.BuffImpact.CalculateContributions then
            buffEntries = ns.BuffImpact:CalculateContributions(phaseEntries, phaseTotal)
        end
        -- Always build the Timeline snapshot for real fights, without overwriting the prior fight's timeline on a 0-damage leash proc!
        if ns.BuffImpact.BuildTimelineSnapshot and (phaseTotal > 0 or missCount > 0 or prevLocal ~= nil or not ns.BuffImpact:GetLastTimelineSnapshot()) then
            timelineSnapshot = ns.BuffImpact:BuildTimelineSnapshot(phaseEntries, phaseTotal, procEntries, buffEntries)
        end
    end

    -- Only record a combat segment in DamageMeter when actual group/local damage was dealt (never duplicate prior fight on 0-dmg proc!)
    if meterActive and (hasGroupDamage or grandTotal > 0) then
        if ns.DamageMeter.OnCombatFinalized then
            local mergedLocal = ns.DamageMeter:OnCombatFinalized({
                enemyName = currentFightEnemyName,
                entries = entries,
                grandTotal = grandTotal,
                procEntries = procEntries,
                buffEntries = buffEntries,
                timeline = timelineSnapshot,
                resolvedSession = session,
                resolvedSessionID = usedSessionID,
                nativeSessionID = resolvedID,
            })
            if mergedLocal then
                procEntries = mergedLocal.procs or procEntries
                buffEntries = mergedLocal.buffs or buffEntries
                totalProcs = 0
                for _, p in ipairs(procEntries) do
                    totalProcs = totalProcs + (p.count or 0)
                end
            end
        end
    end

    if not hasLocalActivity then
        return true, false
    end

    ns.Debug("DM_SUMMARY: %d abilities (total=%d), %d procs, %d buffs",
        #entries, math.floor(grandTotal + 0.5), totalProcs, #buffEntries)

    if ns.DotFeed and ns.db.showDotFeed then
        for _, entry in ipairs(entries) do
            if entry.isDot then
                ns.DotFeed:FinalizeTotal(entry.name, entry.name, entry.icon, entry.total, entry.school)
            end
        end
    end

    if ns.CombatSummary and ns.CombatSummary.Show then
        local shownProcs = (ns.db.summaryShowProcs ~= false) and procEntries or {}
        local shownBuffs = (ns.db.showBuffImpact and ns.db.summaryShowBuffs ~= false) and buffEntries or {}
        ns.CombatSummary:Show(entries, grandTotal, shownProcs, shownBuffs)
    end
    return true, false
end

local function ResolveDamageMeterDelta(amount)
    if inCombat and dmLockedInCombat then
        return nil, nil, false, false
    end
    local combatSpells, spellsSecret = GetPlayerDamageMeterSpells()
    if spellsSecret then
        if inCombat then dmLockedInCombat = true end
        return nil, nil, false, false
    end
    if not combatSpells then
        return nil, nil, false, false
    end

    local filterPets = ns.db and ns.db.filterPetHits == true
    local targetAmt = ns.SafeNumber(amount)
    local bestExactID, bestExactPet, bestExactKey, bestExactDelta, bestExactTotal = nil, false, nil, 0, 0
    local bestDeltaID, bestDeltaPet, bestDeltaKey, bestDeltaTotal = nil, false, nil, 0
    local bestDelta = 0

    for i = 1, #combatSpells do
        local sp = combatSpells[i]
        if ns.IsSecret(sp) then
            if inCombat then dmLockedInCombat = true end
            return nil, nil, false, false
        end
        if type(sp) == "table" then
            if ns.IsSecret(sp.spellID) or ns.IsSecret(sp.totalAmount) then
                if inCombat then dmLockedInCombat = true end
                return nil, nil, false, false
            end
            local sid = ns.SafeNumber(sp.spellID)
            local total = ns.SafeNumber(sp.totalAmount)
            if sid and total then
                local spName = ns.GetSpellInfoSafe(sid)
                local isPet = IsPetDamageSpell(sp, spName)
                local key = isPet and ("p:" .. sid) or sid
                local prev = dmTotals[key] or 0
                if total < prev then
                    prev = 0
                    dmTotals[key] = 0
                end
                local delta = total - prev

                if delta > 0 then
                    if targetAmt and targetAmt > 0 and math.abs(delta - targetAmt) < 1 then
                        bestExactID = sid
                        bestExactPet = isPet
                        bestExactKey = key
                        bestExactDelta = delta
                        bestExactTotal = total
                    end
                    if delta > bestDelta then
                        bestDelta = delta
                        bestDeltaID = sid
                        bestDeltaPet = isPet
                        bestDeltaKey = key
                        bestDeltaTotal = total
                    end
                end
            end
        end
    end

    local useExact = (bestExactID ~= nil)
    local chosenID = useExact and bestExactID or bestDeltaID
    if not chosenID then return nil, nil, false, false end

    local chosenPet = useExact and bestExactPet or bestDeltaPet
    local chosenKey = useExact and bestExactKey or bestDeltaKey
    local chosenTotal = useExact and bestExactTotal or bestDeltaTotal
    local chosenDelta = useExact and bestExactDelta or bestDelta

    -- Only advance dmTotals for the matched spell so multi-hit frames don't zero sibling spells' deltas!
    if chosenKey then
        if targetAmt and targetAmt > 0 and chosenDelta > (targetAmt + 1) then
            dmTotals[chosenKey] = (dmTotals[chosenKey] or 0) + targetAmt
        else
            dmTotals[chosenKey] = chosenTotal
        end
    end

    if chosenPet then
        if filterPets then
            return nil, nil, false, true
        end
        if chosenID == ns.SPELL_AUTO_ATTACK then
            return "Pet", ns.GetPetIconSafe(), false, false
        end
        local pName = CleanSpellName(ns.GetSpellInfoSafe(chosenID)) or "Attack"
        return "Pet: " .. pName, ns.GetPetIconSafe(), false, false
    end

    if chosenID == ns.SPELL_AUTO_ATTACK then
        return "Melee", ns.GetMainHandIcon(), false, false
    elseif chosenID == ns.SPELL_AUTO_SHOT then
        return "Auto Shot", ns.GetRangedIcon(), false, false
    end

    local name, icon = ns.GetSpellInfoSafe(chosenID)
    local isDot, _, dotMeta = ClassifyDotSpell(name, chosenID)
    -- Hybrid direct+DoT spells (Immolate, Moonfire, Flame Shock, Holy Fire, Rake) scroll their direct hit in Feed
    if isDot and dotMeta and dotMeta.hasDirectHit then
        isDot = false
    end
    return CleanSpellName(name), icon, isDot, false
end

local function PrunePendingCasts(now)
    local i = 1
    while i <= #pendingCasts do
        if (now - pendingCasts[i].time) > 2.4 then
            table.remove(pendingCasts, i)
        else
            i = i + 1
        end
    end
end

local function ConsumePendingCast(now, schoolMask, strictSchoolOnly)
    PrunePendingCasts(now)
    if #pendingCasts == 0 then return nil, nil end

    local mask = ns.SafeNumber(schoolMask)

    -- Pass 1 (FIFO): exact school match in cast launch order
    if mask then
        for i = 1, #pendingCasts do
            local entry = pendingCasts[i]
            if entry.school == mask then
                table.remove(pendingCasts, i)
                if entry.name == "Auto Shot" or entry.name == "Throw" then
                    return entry.name, ns.GetRangedIcon()
                end
                return entry.name, entry.icon
            end
        end
    end

    if strictSchoolOnly then
        return nil, nil
    end

    -- Pass 2 (FIFO): unknown-school cast fallback (never match a cast whose known school conflicts with mask!)
    for i = 1, #pendingCasts do
        local entry = pendingCasts[i]
        if not mask or entry.school == nil or entry.school == mask then
            table.remove(pendingCasts, i)
            if entry.name == "Auto Shot" or entry.name == "Throw" then
                return entry.name, ns.GetRangedIcon()
            end
            return entry.name, entry.icon
        end
    end

    return nil, nil
end

local function FindTargetPlayerDot(schoolMask)
    if not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then return nil, nil end
    local mask = ns.SafeNumber(schoolMask)
    if not mask then return nil, nil end
    local now = GetTime()
    local lastScan = lastDotAuraScanBySchool[mask] or 0
    if (now - lastScan) < 0.35 then
        return nil, nil
    end
    lastDotAuraScanBySchool[mask] = now

    local enemyUnit = ns.GetActiveEnemyUnit()
    if not enemyUnit then return nil, nil end
    local curTargetName = ns.SafeUnitName(enemyUnit)

    for i = 1, 20 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, enemyUnit, i, "HARMFUL|PLAYER")
        if not ok or ns.IsSecret(aura) or not aura then break end
        local name = ns.SafeString(aura.name)
        local icon = ns.SafeNumber(aura.icon)
        local sid = ns.SafeNumber(aura.spellId)
        if name then
            local isDot, dotSchool, dotMeta = ClassifyDotSpell(name, sid)
            local clean = CleanSpellName(name)
            if isDot and clean and dotSchool == mask then
                local byTarget = recentDotCasts[clean]
                local targetKey = (dotMeta and (dotMeta.isTrap or dotMeta.isAoE)) and "_aoe" or (curTargetName or "_default")
                local existing = byTarget and byTarget[targetKey]
                -- Seed passive/proc DoTs (Deep Wounds, Ignite, Deadly Poison) OR re-seed when switched to another dotted mob
                if not existing then
                    RecordDotCast(clean, icon, dotMeta or { school = mask, period = 3.0, duration = 18 }, true)
                    return clean, icon
                end
            end
        end
    end
    return nil, nil
end

local function RefreshOutOfCombatBuffState()
    if ns.BuffImpact and ns.BuffImpact.RefreshOutOfCombatBuffs then
        ns.BuffImpact:RefreshOutOfCombatBuffs(preCombatPlayerBuffNames)
    else
        wipe(preCombatPlayerBuffNames)
        if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
            for i = 1, 40 do
                local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
                if not ok or ns.IsSecret(aura) or not aura then break end
                local n = ns.SafeString(aura.name)
                if n then preCombatPlayerBuffNames[n] = true end
            end
        end
    end
end

local function RequestOutOfCombatBuffRefresh()
    if outOfCombatAuraTimer then return end
    if C_Timer and C_Timer.NewTimer then
        outOfCombatAuraTimer = C_Timer.NewTimer(0.25, function()
            outOfCombatAuraTimer = nil
            if not IsStrictlyInCombat() then
                RefreshOutOfCombatBuffState()
            end
        end)
    else
        RefreshOutOfCombatBuffState()
    end
end

local function RefreshWeaponState()
    extraAttackGear = nil
    local foundEnchants = {}
    local sawReadableTooltip = false

    for _, slot in ipairs({ 16, 17, 13, 14 }) do
        local itemName = ns.GetEquippedItemName(slot)
        if itemName then
            for _, def in ipairs(EXTRA_ATTACK_ITEMS) do
                if itemName:find(def.match, 1, true) then
                    local icon = (slot == 17) and ns.GetOffHandIcon() or ns.GetMainHandIcon()
                    if GetInventoryItemTexture then
                        local ok, tex = pcall(GetInventoryItemTexture, "player", slot)
                        if ok and not ns.IsSecret(tex) and tex then icon = tex end
                    end
                    extraAttackGear = {
                        label = def.label,
                        icon = icon,
                    }
                    break
                end
            end
            if extraAttackGear then break end
        end
    end

    -- Scan MH (16) and OH (17) tooltips for permanent enchants & temporary imbues/poisons/oils
    if C_TooltipInfo and C_TooltipInfo.GetInventoryItem then
        for _, slot in ipairs({ 16, 17 }) do
            local ok, data = pcall(C_TooltipInfo.GetInventoryItem, "player", slot)
            if ok and not ns.IsSecret(data) and type(data) == "table" and not ns.IsSecret(data.lines) and type(data.lines) == "table" then
                for i = 1, #data.lines do
                    local line = data.lines[i]
                    if not ns.IsSecret(line) and type(line) == "table" then
                        local txt = ns.SafeString(line.leftText)
                        if txt and txt ~= "" then
                            sawReadableTooltip = true
                            local low = txt:lower()
                            for _, pat in ipairs(WEAPON_ENCHANT_PATTERNS) do
                                if not foundEnchants[pat.school] and low:find(pat.match, 1, true) then
                                    local _, spIcon = ns.GetSpellInfoSafe(pat.name)
                                    foundEnchants[pat.school] = {
                                        name = pat.name,
                                        icon = spIcon or ((slot == 17) and ns.GetOffHandIcon() or ns.GetMainHandIcon()),
                                    }
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    -- Preserve activeWeaponEnchants during combat if inventory tooltips were secret/unreadable
    if not inCombat or sawReadableTooltip or next(foundEnchants) ~= nil then
        wipe(activeWeaponEnchants)
        for k, v in pairs(foundEnchants) do
            activeWeaponEnchants[k] = v
        end
    end
end

local function RefreshPetAttackSpeed()
    if not UnitAttackSpeed or not UnitExists then return end
    local okPE, hasPet = pcall(UnitExists, "pet")
    if not okPE or not ns.SafeBool(hasPet) then return end
    local prevPet = petSpeed
    local now = GetTime()
    local okP, pSpd = pcall(UnitAttackSpeed, "pet")
    local ps = okP and ns.SafeNumber(pSpd)
    if ps and ps > 0 then
        petSpeed = ps
        if prevPet and prevPet > 0 and prevPet ~= ps and nextPetSwing > now then
            nextPetSwing = now + (nextPetSwing - now) * (ps / prevPet)
        end
    end
end

local function RefreshAttackSpeeds(detectHasteProc)
    local prevMain = mainSpeed
    local prevOff = offSpeed
    local prevRanged = rangedSpeed
    local now = GetTime()

    if UnitAttackSpeed then
        local ok, mh, oh = pcall(UnitAttackSpeed, "player")
        if ok then
            local m = ns.SafeNumber(mh)
            local o = ns.SafeNumber(oh)
            local hasteRatio = (prevMain and prevMain > 0 and m and m > 0 and prevMain ~= m) and (m / prevMain) or nil
            if m and m > 0 then
                mainSpeed = m
                if hasteRatio and nextMH > now then
                    nextMH = now + (nextMH - now) * hasteRatio
                end
            end
            if o and o > 0 then
                offSpeed = o
                isDualWielding = true
                if prevOff and prevOff > 0 and prevOff ~= o and nextOH > now then
                    nextOH = now + (nextOH - now) * (o / prevOff)
                end
            elseif inCombat or ns.IsSecret(oh) then
                -- Preserve dual-wield state during combat (Forever may return secret/nil for OH speed in combat)
                if isDualWielding and offSpeed and hasteRatio then
                    offSpeed = offSpeed * hasteRatio
                    if nextOH > now then
                        nextOH = now + (nextOH - now) * hasteRatio
                    end
                end
            else
                offSpeed = nil
                isDualWielding = false
            end
        end

        RefreshPetAttackSpeed()
    end

    if UnitRangedDamage then
        local okR, rSpd = pcall(UnitRangedDamage, "player")
        local r = okR and ns.SafeNumber(rSpd)
        if r and r > 0 then
            rangedSpeed = r
        end
    end

    -- Fallback live detector for Deadly Aspects (Quick Strikes / Quick Shots = +30% speed -> ~0.769x swing time)
    if detectHasteProc and inCombat then
        local recentManualHaste = WasManuallyCast(nil, "Rapid Fire")
            or WasManuallyCast(nil, "Berserking")
            or WasManuallyCast(nil, "Slice and Dice")
            or WasManuallyCast(nil, "Blade Flurry")
            or ((now - lastReadableHasteAuraTime) <= 0.30)

        if not recentManualHaste then
            local mhDropped = (prevMain and prevMain > 0 and mainSpeed and mainSpeed > 0)
                and ((mainSpeed / prevMain) >= 0.72 and (mainSpeed / prevMain) <= 0.81)
            local rngDropped = (prevRanged and prevRanged > 0 and rangedSpeed and rangedSpeed > 0)
                and ((rangedSpeed / prevRanged) >= 0.72 and (rangedSpeed / prevRanged) <= 0.81)
            -- Universal haste (Bloodlust / Heroism / Berserking / Haste Potion) hastes BOTH melee and ranged speed;
            -- Quick Strikes ONLY hastes melee and Quick Shots ONLY hastes ranged!
            local mhCandidate = mhDropped and (not rngDropped) and preCombatPlayerBuffNames["Aspect of the Beast"]
            local rngCandidate = rngDropped and (not mhDropped) and preCombatPlayerBuffNames["Aspect of the Hawk"]

            if mhCandidate or rngCandidate then
                -- Cold-path check: only use HASTE_DELTA fallback when player auras are actually secret
                -- (prevents same-frame Bloodlust/Heroism UNIT_ATTACK_SPEED before UNIT_AURA from false-firing!)
                local sawSecretPlayerAura = false
                local hasOtherReadableHaste = false
                if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
                    for i = 1, 40 do
                        local okA, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
                        if not okA then break end
                        if ns.IsSecret(aura) then
                            sawSecretPlayerAura = true
                            break
                        end
                        if not aura then break end
                        if ns.IsSecret(aura.name) then
                            sawSecretPlayerAura = true
                        else
                            local bName = ns.SafeString(aura.name)
                            if bName and bName ~= "Quick Strikes" and bName ~= "Quick Shots" then
                                local def = ns.KNOWN_BUFF_DEFAULTS and ns.KNOWN_BUFF_DEFAULTS[bName]
                                if def and ((def.meleeHaste or 0) >= 0.15 or (def.rangedHaste or 0) >= 0.15) then
                                    hasOtherReadableHaste = true
                                end
                            end
                        end
                    end
                end

                if sawSecretPlayerAura and not hasOtherReadableHaste then
                    if mhCandidate then
                        local _, qsIcon = ns.GetSpellInfoSafe("Quick Strikes")
                        local icon = qsIcon or 132111
                        local linkedID = nil
                        if recentAddedAuraID and (now - recentAddedAuraID.time) <= 0.25 then
                            linkedID = recentAddedAuraID.id
                            trackedProcInstanceIDs[linkedID] = { name = "Quick Strikes", icon = icon }
                        end
                        EmitProc("Quick Strikes", icon, "+30% Speed", "HASTE_DELTA", linkedID)
                    end
                    if rngCandidate then
                        local _, qshIcon = ns.GetSpellInfoSafe("Quick Shots")
                        local icon = qshIcon or 132208
                        local linkedID = nil
                        if recentAddedAuraID and (now - recentAddedAuraID.time) <= 0.25 then
                            linkedID = recentAddedAuraID.id
                            trackedProcInstanceIDs[linkedID] = { name = "Quick Shots", icon = icon }
                        end
                        EmitProc("Quick Shots", icon, "+30% Speed", "HASTE_DELTA", linkedID)
                    end
                end
            end
        end
    end
end

local function ResetSwingTimers(now)
    nextMH = now
    nextOH = isDualWielding and (now + 0.05) or 0
    lastMHSwing = 0
    lastOHSwing = 0
    nextPetSwing = now
    lastPetSwing = 0
    extraSwingCredits = 0
    extraSwingExpires = 0
end

local function GrantExtraSwingCredits(count)
    local now = GetTime()
    if (now - lastExtraAttackTime) <= 0.20 then
        return -- avoid double-crediting when both EXTRA_ATTACKS and Thrash spellcast fire
    end
    lastExtraAttackTime = now
    local n = ns.SafeNumber(count) or 1
    if n < 1 then n = 1 end
    extraSwingCredits = math.min(4, (extraSwingCredits or 0) + n)
    extraSwingExpires = now + 0.65
end

local function IsPetAttackingTarget()
    if not UnitExists then return false end
    local okP, hasPet = pcall(UnitExists, "pet")
    if not okP or not ns.SafeBool(hasPet) then return false end
    if UnitIsDeadOrGhost then
        local okD, dead = pcall(UnitIsDeadOrGhost, "pet")
        if okD and ns.SafeBool(dead) then return false end
    end
    local enemyUnit = ns.GetActiveEnemyUnit()
    if enemyUnit and UnitIsUnit then
        local okPT, hasPT = pcall(UnitExists, "pettarget")
        if okPT and ns.SafeBool(hasPT) then
            local okU, same = pcall(UnitIsUnit, "pettarget", enemyUnit)
            if okU and not ns.IsSecret(same) then
                return same == true
            end
        end
    end
    return (GetTime() - lastPetCastTime) <= 2.5
end

local function AttributeMeleeHand(now)
    if not IsPlayerAutoAttacking() then
        return nil, nil, nil
    end

    local mhTol = math.min(0.22, math.max(0.15, (mainSpeed or 2.0) * 0.12))
    local mhDue = (lastMHSwing == 0) or (now >= (nextMH - mhTol))

    local ohDue = false
    if isDualWielding and offSpeed then
        local ohTol = math.min(0.22, math.max(0.15, offSpeed * 0.12))
        ohDue = (lastOHSwing == 0) or (now >= (nextOH - ohTol))
    end

    -- Explicit extra-attack proc credits (EXTRA_ATTACKS / Thrash / Windfury / HoJ / Sword Spec)
    if extraSwingCredits > 0 and now <= extraSwingExpires and not mhDue and not ohDue then
        extraSwingCredits = extraSwingCredits - 1
        return (isDualWielding and ns.db and ns.db.trackOffHand) and "Main Hand" or "Melee", ns.GetMainHandIcon(), "mh_extra"
    end

    -- Solo fallback for extra-attack gear if neither event fired
    local hasPet = false
    if UnitExists then
        local okP, p = pcall(UnitExists, "pet")
        hasPet = okP and ns.SafeBool(p)
    end
    if not IsGrouped() and extraAttackGear and not hasPet and lastMHSwing > 0 and (now - lastMHSwing) <= 0.16 and not ohDue then
        if (now - lastExtraAttackTime) > 0.25 then
            lastExtraAttackTime = now
            EmitProc(extraAttackGear.label, extraAttackGear.icon, "+1 Attack", "EXTRA_SWING")
            return (isDualWielding and ns.db and ns.db.trackOffHand) and "Main Hand" or "Melee", ns.GetMainHandIcon(), "mh_extra"
        end
    end

    if not mhDue and not ohDue then
        return nil, nil, nil
    end

    if isDualWielding and offSpeed and ns.db and ns.db.trackOffHand then
        if mhDue and ohDue then
            if (now - nextMH) > 0.5 and (now - nextOH) > 0.5 then
                lastMHSwing = now
                nextMH = now + mainSpeed
                nextOH = now + math.min(0.35, offSpeed * 0.25)
                return "Main Hand", ns.GetMainHandIcon(), "mh"
            end
            if math.abs(now - nextOH) < math.abs(now - nextMH) then
                lastOHSwing = now
                nextOH = now + offSpeed
                return "Off Hand", ns.GetOffHandIcon(), "oh"
            else
                lastMHSwing = now
                nextMH = now + mainSpeed
                return "Main Hand", ns.GetMainHandIcon(), "mh"
            end
        elseif ohDue then
            lastOHSwing = now
            nextOH = now + offSpeed
            return "Off Hand", ns.GetOffHandIcon(), "oh"
        else
            lastMHSwing = now
            nextMH = now + mainSpeed
            return "Main Hand", ns.GetMainHandIcon(), "mh"
        end
    end

    if not mhDue and ohDue then
        lastOHSwing = now
        nextOH = now + offSpeed
        return "Melee", ns.GetOffHandIcon(), "oh"
    end

    lastMHSwing = now
    nextMH = now + mainSpeed
    return "Melee", ns.GetMainHandIcon(), "melee"
end

local function AttributePetSwing(now)
    if not IsPetAttackingTarget() then
        return false
    end
    local spd = petSpeed or 2.0
    local tol = math.min(0.40, math.max(0.24, spd * 0.22))
    if (lastPetSwing == 0) or (now >= (nextPetSwing - tol)) then
        lastPetSwing = now
        nextPetSwing = now + spd
        return true
    end
    return false
end

-- Solo haste-proc fallback (Quick Strikes, Flurry, Frenzy when UnitAttackSpeed lags/secrets in combat):
-- Picks the closest due swing among MH / OH / Pet if its elapsed fraction is >= 62% of nominal speed.
local function AttributeSoloHastedSwing(now)
    if IsGrouped() then return nil, nil, nil end
    local bestKind = nil
    local bestRatio = 0.62

    if IsPlayerAutoAttacking() then
        if lastMHSwing > 0 and mainSpeed and mainSpeed > 0 then
            local r = (now - lastMHSwing) / mainSpeed
            if r >= bestRatio then
                bestRatio = r
                bestKind = "mh"
            end
        end
        if isDualWielding and offSpeed and offSpeed > 0 and lastOHSwing > 0 then
            local r = (now - lastOHSwing) / offSpeed
            if r >= bestRatio then
                bestRatio = r
                bestKind = "oh"
            end
        end
    end

    if IsPetAttackingTarget() and lastPetSwing > 0 then
        local pSpd = petSpeed or 2.0
        if pSpd > 0 then
            local r = (now - lastPetSwing) / pSpd
            if r >= bestRatio then
                bestRatio = r
                bestKind = "pet"
            end
        end
    end

    if bestKind == "mh" then
        lastMHSwing = now
        nextMH = now + mainSpeed
        local label = (isDualWielding and ns.db and ns.db.trackOffHand) and "Main Hand" or "Melee"
        return label, ns.GetMainHandIcon(), "mh_haste"
    elseif bestKind == "oh" then
        lastOHSwing = now
        nextOH = now + offSpeed
        local label = (ns.db and ns.db.trackOffHand) and "Off Hand" or "Melee"
        return label, ns.GetOffHandIcon(), "oh_haste"
    elseif bestKind == "pet" then
        lastPetSwing = now
        nextPetSwing = now + (petSpeed or 2.0)
        return "Pet", ns.GetPetIconSafe(), "pet_haste"
    end
    return nil, nil, nil
end

-- Standing reflect / reactive damage buffs on the player (triggered when enemy hits you)
local REFLECT_BUFFS_BY_SCHOOL = {
    [2] = { -- Holy
        { name = "Blessing of Sanctuary",         requiresBlock = true },
        { name = "Greater Blessing of Sanctuary", requiresBlock = true },
        { name = "Holy Shield",                   requiresBlock = true },
        { name = "Retribution Aura" },
    },
    [4] = { -- Fire
        { name = "Fire Shield" },
        { name = "Molten Armor" },
        { name = "Oil of Immolation" },
    },
    [8] = { -- Nature
        { name = "Lightning Shield" },
        { name = "Thorns" },
    },
}

-- Standing on-hit player unit buffs (Paladin Seals; weapon imbues/poisons/oils use `activeWeaponEnchants`)
local ONHIT_SEAL_BUFFS = {
    "Seal of Righteousness",
    "Seal of Command",
    "Seal of Blood",
    "Seal of the Martyr",
    "Seal of Vengeance",
    "Seal of Corruption",
    "Seal of Justice",
}

local function FindActivePlayerReflectBuff(schoolMask, now)
    local list = REFLECT_BUFFS_BY_SCHOOL[schoolMask]
    if not list then return nil, nil end
    local tookHitRecently = (now - lastPlayerHitTakenTime) <= 0.25
    local blockedRecently = (now - lastPlayerBlockTime) <= 0.25
    if not tookHitRecently and not blockedRecently then
        return nil, nil
    end

    for _, entry in ipairs(list) do
        if preCombatPlayerBuffNames[entry.name] then
            if (not entry.requiresBlock) or blockedRecently then
                local _, icon = ns.GetSpellInfoSafe(entry.name)
                return entry.name, icon
            end
        end
    end
    return nil, nil
end

local function FindActivePlayerOnHitBuff(schoolMask, now)
    local swungRecently = (now - lastMHSwing) <= 0.25 or (now - lastOHSwing) <= 0.25 or (now - lastPlayerCastTime) <= 0.25
    if not swungRecently then
        return nil, nil
    end

    if schoolMask == 2 then
        for _, sealName in ipairs(ONHIT_SEAL_BUFFS) do
            if preCombatPlayerBuffNames[sealName] then
                local _, icon = ns.GetSpellInfoSafe(sealName)
                return sealName, icon
            end
        end
    end

    local ench = activeWeaponEnchants[schoolMask]
    if ench then
        return ench.name, ench.icon
    end
    return nil, nil
end

local function ConsumePendingPetAbility(now)
    if petAbilityPending and IsPetAttackingTarget() and (now - lastPetCastTime) <= 0.20 and (now - lastPlayerCastTime) > 0.12 then
        petAbilityPending = false
        return lastPetCastName or "Attack"
    end
    return nil
end

local function ConsumeFreshMissedDotCast(schoolMask, now)
    local enemyUnit = ns.GetActiveEnemyUnit() or "target"
    local targetName = ns.SafeUnitName(enemyUnit)
    local activeKey = targetName or "_default"
    local bestSpell, bestTargetKey, bestEntry, bestAge = nil, nil, nil, math.huge

    for spellName, byTarget in pairs(recentDotCasts) do
        for tk, ent in pairs(byTarget) do
            if not ent.isTrap and not ent.phaseLocked and (tk == "_aoe" or tk == activeKey) then
                if not schoolMask or not ent.school or ent.school == schoolMask then
                    local maxWindow = ((ent.school or 1) == 1) and 0.35 or math.min(1.35, (ent.period or 3.0) * 0.70)
                    local age = now - (ent.castAt or 0)
                    if age >= -0.05 and age <= maxWindow and age < bestAge then
                        bestSpell = spellName
                        bestTargetKey = tk
                        bestEntry = ent
                        bestAge = age
                    end
                end
            end
        end
    end

    if bestSpell and bestTargetKey and bestEntry then
        recentDotCasts[bestSpell][bestTargetKey] = nil
        return bestEntry.name, bestEntry.icon
    end
    return nil, nil
end

local function AttributeDamageSource(amount, schoolMask, isMiss)
    local mask = ns.SafeNumber(schoolMask)
    local now = GetTime()

    -- Tier 1: Exact server-verified C_DamageMeter spell delta (skip on 0-damage MISS/DODGE/PARRY events!)
    if not isMiss then
        local dmName, dmIcon, dmIsDot, dmFilteredPet = ResolveDamageMeterDelta(amount)
        if dmFilteredPet then
            return nil, nil, "dm_pet_filter", false, true
        end
        if dmName then
            local via = (dmName == "Pet" or dmName:find("^Pet: ")) and "dm_pet" or "dm"
            return dmName, dmIcon, via, dmIsDot, false
        end
    end

    -- Tier 2: Direct casts matching this school (Auto Shot, Mind Blast, Immolate/Moonfire initial hit, etc.)
    if mask then
        local exactCastName, exactCastIcon = ConsumePendingCast(now, mask, true)
        if exactCastName then
            return CleanSpellName(exactCastName), exactCastIcon, "cast_school", false, false
        end
    end

    -- Tier 2b: Freshly-cast pure DoT whose initial application resisted/missed/dodged (e.g. Serpent Sting, Corruption, Rend)
    if isMiss then
        local missedDotName, missedDotIcon = ConsumeFreshMissedDotCast(mask, now)
        if missedDotName then
            return missedDotName, missedDotIcon, "dot_cast_miss", true, false
        end
    end

    -- Tier 3: Phase-locked DoTs & active channels of this school
    if mask and mask > 1 then
        local dotName, dotIcon, dotVia = FindDueDotOrChannelBySchool(mask, now)
        if dotName then
            return dotName, dotIcon, dotVia, true, false
        end
        if not isMiss then
            local auraDotName, auraDotIcon = FindTargetPlayerDot(mask)
            if auraDotName then
                return auraDotName, auraDotIcon, "dot_aura", true, false
            end
        end
    end

    -- Tier 4: Remaining direct offensive casts whose school was unknown (e.g. Wand Shoot or custom Forever ability)
    local castName, castIcon = ConsumePendingCast(now, mask, false)
    if castName then
        local isDot, _, dotMeta = ClassifyDotSpell(castName)
        if isDot and dotMeta and dotMeta.hasDirectHit then isDot = false end
        return CleanSpellName(castName), castIcon, "cast", isDot, false
    end

    -- Tier 5: Non-physical hits -> reflect buffs, on-hit seals/imbues/poisons/enchants, or magic pet abilities
    if mask and mask > 1 then
        local reflName, reflIcon = FindActivePlayerReflectBuff(mask, now)
        if reflName then
            return reflName, reflIcon, "reflect_buff", false, false
        end
        local onHitName, onHitIcon = FindActivePlayerOnHitBuff(mask, now)
        if onHitName then
            return onHitName, onHitIcon, "onhit_buff", false, false
        end
        local magicPetAbility = ConsumePendingPetAbility(now)
        if magicPetAbility then
            if ns.db and ns.db.filterPetHits then
                return nil, nil, "pet_ability_filter", false, true
            end
            return "Pet: " .. magicPetAbility, ns.GetPetIconSafe(), "pet_ability", false, false
        end
        if not IsGrouped() and ((now - lastMHSwing) <= 0.22 or (now - lastOHSwing) <= 0.22) then
            return ns.SCHOOL_NAMES[mask] or "Spell", nil, "solo_proc_school", false, false
        end
        return nil, nil, "other_player_spell", false, true
    end

    -- Tier 6: Physical hits ->
    -- 6a. Pet physical ability cast (Bite, Claw, Gore, Smack, etc.)
    local physPetAbility = ConsumePendingPetAbility(now)
    if physPetAbility then
        if ns.db and ns.db.filterPetHits then
            return nil, nil, "pet_ability_filter", false, true
        end
        return "Pet: " .. physPetAbility, ns.GetPetIconSafe(), "pet_ability", false, false
    end

    -- 6b/6c. Player melee auto-attack vs physical bleeds:
    -- When MH swing timer is stalled/overdue (>0.45s past nextMH, e.g. kiting/out of melee range), check due bleeds first!
    local meleeStalled = (lastMHSwing > 0 and (now - nextMH) > 0.45)
    if meleeStalled and not isMiss then
        local physDotName, physDotIcon, physDotVia = FindDueDotOrChannelBySchool(1, now)
        if physDotName then
            return physDotName, physDotIcon, physDotVia, true, false
        end
    end

    local handName, handIcon, handVia = AttributeMeleeHand(now)
    if handName then
        return handName, handIcon, handVia, false, false
    end

    if not isMiss then
        if not meleeStalled then
            local physDotName, physDotIcon, physDotVia = FindDueDotOrChannelBySchool(1, now)
            if physDotName then
                return physDotName, physDotIcon, physDotVia, true, false
            end
        end
        local physAuraName, physAuraIcon = FindTargetPlayerDot(1)
        if physAuraName then
            return physAuraName, physAuraIcon, "dot_aura", true, false
        end
    end

    -- 6d. Pet auto-attack (strictly gated by pet targeting our active enemy + pet swing timer)
    if AttributePetSwing(now) then
        if ns.db and ns.db.filterPetHits then
            return nil, nil, "pet_swing_filter", false, true
        end
        return "Pet", ns.GetPetIconSafe(), "pet_swing", false, false
    end

    -- 6e. Solo hasted-swing fallback (catches unannounced +30% haste procs like Quick Strikes / Pet Frenzy)
    local hasteName, hasteIcon, hasteVia = AttributeSoloHastedSwing(now)
    if hasteName then
        if hasteVia == "pet_haste" and ns.db and ns.db.filterPetHits then
            return nil, nil, "pet_swing_filter", false, true
        end
        return hasteName, hasteIcon, hasteVia, false, false
    end

    return nil, nil, "other_player_phys", false, true
end

--------------------------------------------------------------------------------
-- Event Handlers
--------------------------------------------------------------------------------
local function DebugMeleeState(now)
    local cur6603 = "nil"
    if C_Spell and C_Spell.IsCurrentSpell then
        local ok, v = pcall(C_Spell.IsCurrentSpell, ns.SPELL_AUTO_ATTACK)
        if ok then cur6603 = tostring(ns.SafeBool(v)) end
    elseif IsCurrentSpell then
        local ok, v = pcall(IsCurrentSpell, ns.SPELL_AUTO_ATTACK)
        if ok then cur6603 = tostring(ns.SafeBool(v)) end
    end
    local dMH = lastMHSwing > 0 and string.format("%.2f", now - nextMH) or "first"
    local dOH = (isDualWielding and offSpeed) and (lastOHSwing > 0 and string.format("%.2f", now - nextOH) or "first") or "none"
    local enemy = ns.GetActiveEnemyUnit() or "none"
    return string.format("u=%s auto=%s cur6603=%s spd=%.2f/%s pSpd=%.2f dMH=%s dOH=%s petTgt=%s grp=%s",
        enemy, tostring(isAutoAttacking), cur6603, mainSpeed or 0, offSpeed and string.format("%.2f", offSpeed) or "-",
        petSpeed or 0, dMH, dOH, tostring(IsPetAttackingTarget()), tostring(IsGrouped()))
end

local function ShouldAcceptCombatUnit(unit)
    if unit ~= "target" and unit ~= "softenemy" then return false end
    if ns.IsUnitLiveHostile("target") then
        return unit == "target"
    end
    if ns.IsUnitLiveHostile("softenemy") then
        return unit == "softenemy"
    end
    -- Killing-blow frame when enemy just died: prefer "target" if hostile so killing blows never fire twice!
    if ns.IsUnitHostile("target") then
        return unit == "target"
    end
    return unit == "softenemy" and ns.IsUnitHostile("softenemy")
end

local function HandleUnitCombat(unitTarget, action, descriptor, amount, schoolMask)
    local unit = ns.SafeString(unitTarget)
    if not ShouldAcceptCombatUnit(unit) then return end
    if not IsMyActiveCombat() then
        if ns.IsDebug() then
            ns.Debug("UNIT_COMBAT ignored (not IsMyActiveCombat) u=%s act=%s school=%s",
                tostring(unit), tostring(ns.SafeString(action)), tostring(ns.SafeNumber(schoolMask)))
        end
        return
    end

    local act = ns.SafeString(action)
    if not act then return end
    if not currentFightEnemyName then
        local uName = ns.SafeUnitName(unit)
        if uName and uName ~= "" then
            currentFightEnemyName = uName
        end
    end
    local desc = ns.SafeString(descriptor) or ""

    if act == "WOUND" then
        local mask = ns.SafeNumber(schoolMask)
        if mask == 0 then
            if ns.IsDebug() then
                ns.Debug("UNIT_COMBAT WOUND (ignored school=0) desc=%s secretAmt=%s", desc, tostring(ns.IsSecret(amount)))
            end
            return
        end

        local now = GetTime()
        local isCrit = (desc == "CRITICAL")

        -- Handle on-next-melee abilities (Raptor Strike, Heroic Strike, Cleave, Maul).
        -- IMPORTANT (Forever 16001): These spells ALWAYS emit a 0-damage spell-trigger WOUND (whose `amount`
        -- is a SECRET 0 in combat!) immediately before the boosted weapon swing WOUND. When `amount` is secret,
        -- the first non-crit WOUND must be suppressed as the 0-trigger so Feed doesn't render "0" and advance `nextMH`!
        if pendingNextMelee then
            if (now - pendingNextMelee.time) > 0.35 then
                pendingNextMelee = nil
            elseif not mask or mask == 1 then
                local isSecretAmt = ns.IsSecret(amount)
                local nonSecretAmt = (not isSecretAmt) and ns.SafeNumber(amount) or nil
                local isZeroTrigger = isSecretAmt or (nonSecretAmt == nil or nonSecretAmt <= 0)
                if not pendingNextMelee.sawZeroTrigger and not isCrit and isZeroTrigger then
                    pendingNextMelee.sawZeroTrigger = true
                    ns.Debug("UNIT_COMBAT WOUND suppressed 0-dmg next-melee trigger for %s", pendingNextMelee.name)
                    return
                else
                    local nmName = pendingNextMelee.name
                    local nmIcon = pendingNextMelee.icon
                    pendingNextMelee = nil
                    lastMHSwing = now
                    nextMH = now + mainSpeed
                    if not (inCombat and dmLockedInCombat) then
                        ResolveDamageMeterDelta(amount)
                    end
                    if ns.BuffImpact and ns.BuffImpact.RecordCombatEvent then
                        ns.BuffImpact:RecordCombatEvent(now, nmName, schoolMask, isCrit, amount)
                    end
                    ns.Debug("UNIT_COMBAT WOUND attributed boosted next-melee hit to %s", nmName)
                    if ns.Feed then
                        ns.Feed:PushDamage(amount, isCrit, schoolMask, nmName, nmIcon)
                    end
                    return
                end
            end
        end

        local srcName, srcIcon, srcVia, isDot, ignored = AttributeDamageSource(amount, schoolMask)
        if ignored then
            if ns.IsDebug() then
                ns.Debug("UNIT_COMBAT WOUND skipped (%s) school=%s desc=%s %s",
                    tostring(srcVia), tostring(mask), desc, DebugMeleeState(now))
            end
            return
        end

        local isPetHit = (srcVia == "pet_ability" or srcVia == "pet_swing" or srcVia == "pet_haste" or srcVia == "dm_pet")
        if ns.BuffImpact and ns.BuffImpact.RecordCombatEvent then
            ns.BuffImpact:RecordCombatEvent(now, srcName, schoolMask, isCrit, amount, isPetHit)
        end
        if ns.IsDebug() then
            ns.Debug("UNIT_COMBAT WOUND desc=%s school=%s secretAmt=%s src=%s via=%s dot=%s %s",
                desc, tostring(mask), tostring(ns.IsSecret(amount)), tostring(srcName), tostring(srcVia), tostring(isDot), DebugMeleeState(now))
        end

        if isDot and ns.db and ns.db.showDotFeed and ns.DotFeed then
            ns.DotFeed:RecordTick(srcName, srcName, srcIcon, amount, schoolMask)
        elseif ns.Feed then
            ns.Feed:PushDamage(amount, isCrit, schoolMask, srcName, srcIcon)
        end
    elseif MISS_LABELS[act] then
        local now = GetTime()
        local mask = ns.SafeNumber(schoolMask)
        local feedsActive = ns.IsFeatureActive("feeds") and ns.Feed ~= nil
        local recordMisses = ns.BuffImpact ~= nil and ns.BuffImpact.RecordMissEvent ~= nil
        local srcName, srcIcon, srcVia, ignored = nil, nil, nil, false

        if pendingNextMelee and (now - pendingNextMelee.time) <= 0.35 and (not mask or mask == 1) then
            srcName = pendingNextMelee.name
            srcIcon = pendingNextMelee.icon
            srcVia = "next_melee"
            pendingNextMelee = nil
            lastMHSwing = now
            nextMH = now + mainSpeed
        elseif feedsActive or recordMisses then
            local _dot
            srcName, srcIcon, srcVia, _dot, ignored = AttributeDamageSource(0, schoolMask, true)
        end

        if ignored or not srcName then
            if ignored then
                ns.Debug("UNIT_COMBAT %s skipped (%s)", act, tostring(srcVia))
            end
            return
        end

        local missLabel = MISS_LABELS[act]
        local isPetMiss = (srcVia == "pet_ability" or srcVia == "pet_swing" or srcVia == "pet_haste" or srcVia == "dm_pet")
        if recordMisses then
            ns.BuffImpact:RecordMissEvent(now, srcName, srcIcon, schoolMask, missLabel, isPetMiss)
        end
        ns.Debug("UNIT_COMBAT %s src=%s via=%s", act, tostring(srcName), tostring(srcVia))
        if feedsActive then
            ns.Feed:PushMiss(missLabel, srcName, srcIcon)
        end
    end
end

local function HandleCombatTextUpdate()
    if not GetCurrentCombatTextEventInfo then return end
    local ok, combatTextType, arg2 = pcall(GetCurrentCombatTextEventInfo)
    if not ok then return end

    local ctype = ns.SafeString(combatTextType)
    if not ctype then return end

    ns.Debug("COMBAT_TEXT_UPDATE type=%s a2=%s", ctype, tostring(ns.SafeString(arg2)))

    if ctype == "SPELL_ACTIVE" then
        local spellName = ns.SafeString(arg2)
        if spellName then
            local _, icon = ns.GetSpellInfoSafe(spellName)
            EmitProc(spellName, icon, nil, "CTU_ACTIVE")
        end

    elseif ctype == "EXTRA_ATTACKS" then
        local extra = ns.SafeNumber(arg2)
        local prevTime = lastExtraAttackTime
        GrantExtraSwingCredits(extra or 1)
        if (GetTime() - prevTime) > 0.25 then
            local label = (extraAttackGear and extraAttackGear.label) or "Extra Attack"
            local icon = (extraAttackGear and extraAttackGear.icon) or 135328
            local sub = extra and ("+" .. extra .. (extra == 1 and " Attack" or " Attacks")) or "+1 Attack"
            EmitProc(label, icon, sub, "CTU_EXTRA")
        end

    elseif ctype == "AURA_START" or ctype == "SPELL_AURA_START" then
        if IsStrictlyInCombat() then
            local auraName = ns.SafeString(arg2)
            if auraName and not WasManuallyCast(nil, auraName) then
                local _, icon = ns.GetSpellInfoSafe(auraName)
                EmitProc(auraName, icon, nil, "CTU_AURA")
            end
        end
    end
end

local function HandleSpellGlowShow(spellID)
    if not IsStrictlyInCombat() then return end
    local sid = ns.SafeNumber(spellID)
    if not sid then return end
    local name, icon = ns.GetSpellInfoSafe(sid)
    if name then
        EmitProc(name, icon, nil, "GLOW")
    end
end

local function ShouldQueueDamageCast(sid, name, manual)
    if IsNonDamagingSpell(name) then return false end

    local harmful = ns.IsHarmfulSpellSafe(sid, name)
    if harmful == true then return true end

    if IsTargetHostile() then
        local myName = ns.SafeUnitName("player")
        if myName and lastSentTargetName and lastSentTargetName == myName then
            return false
        end
        return true
    end

    if not manual then return true end
    return false
end

local function HandleSpellSent(unit, targetName, _, spellID)
    if ns.SafeString(unit) ~= "player" then return end
    local now = GetTime()
    if inCombat or IsTargetHostile() then
        lastPlayerActionTime = now
    end
    lastSentTargetName = ns.SafeString(targetName)

    local sid = ns.SafeNumber(spellID)
    if sid then
        recentSentByID[sid] = now
        local name = ns.GetSpellInfoSafe(sid)
        if name then
            recentSentByName[name] = now
            ns.Debug("SPELL_SENT id=%d name=%s target=%s", sid, name, tostring(lastSentTargetName))
        end
    end
end

local function QueuePendingCast(name, icon, school, now)
    PrunePendingCasts(now)
    pendingCasts[#pendingCasts + 1] = {
        name = name,
        icon = icon,
        school = school,
        time = now,
    }
    if #pendingCasts > 8 then
        table.remove(pendingCasts, 1)
    end
end

local function HandleSpellSucceeded(unit, _, spellID)
    if ns.SafeString(unit) ~= "player" then return end
    local now = GetTime()

    local sid = ns.SafeNumber(spellID)
    if not sid then return end

    local name, icon = ns.GetSpellInfoSafe(sid)
    if not name then return end

    local manual = WasManuallyCast(sid, name)
    local isRangedAuto = (ns.RANGED_AUTO and ns.RANGED_AUTO[name] == true)
    local nonDamaging = (not isRangedAuto) and IsNonDamagingSpell(name)

    if (manual and not nonDamaging) or isRangedAuto then
        lastPlayerCastTime = now
        if inCombat or IsTargetHostile() then
            lastPlayerActionTime = now
        end
    end

    if isRangedAuto then
        -- Auto Shot & Throw are Physical (1); Wand Shoot can be any magic school so leave nil
        local rangedSchool = (name ~= "Shoot") and 1 or nil
        QueuePendingCast(name, icon, rangedSchool, now)
        return
    end

    if IGNORED_PROC_CASTS[name] then return end

    -- Update active standing buffs & temporary weapon imbues/poisons if applied mid-session
    if name:find("^Seal of ") then
        for bName in pairs(preCombatPlayerBuffNames) do
            if bName:find("^Seal of ") then preCombatPlayerBuffNames[bName] = nil end
        end
        preCombatPlayerBuffNames[name] = true
    elseif name == "Judgement" or name:find("^Judgement of ") then
        -- Classic/TBC Judgement consumes active Seal
        for bName in pairs(preCombatPlayerBuffNames) do
            if bName:find("^Seal of ") then preCombatPlayerBuffNames[bName] = nil end
        end
    elseif name:find(" Aura$") then
        for bName in pairs(preCombatPlayerBuffNames) do
            if bName:find(" Aura$") then preCombatPlayerBuffNames[bName] = nil end
        end
        preCombatPlayerBuffNames[name] = true
    elseif name:find("^Aspect of ") then
        for bName in pairs(preCombatPlayerBuffNames) do
            if bName:find("^Aspect of ") then preCombatPlayerBuffNames[bName] = nil end
        end
        preCombatPlayerBuffNames[name] = true
    elseif name == "Lightning Shield" or name == "Thorns" or name == "Fire Shield" or name == "Molten Armor" or name == "Holy Shield" then
        preCombatPlayerBuffNames[name] = true
    else
        local low = name:lower()
        for _, pat in ipairs(WEAPON_ENCHANT_PATTERNS) do
            if low:find(pat.match, 1, true) then
                activeWeaponEnchants[pat.school] = { name = pat.name, icon = icon }
                return
            end
        end
    end

    -- Only notify BuffImpact directly on known player self-buff cooldowns/aspects (avoid polluting fightBuffs with enemy debuffs!)
    if inCombat and ns.BuffImpact and ns.BuffImpact.OnBuffActivated then
        if (ns.KNOWN_BUFF_DEFAULTS and ns.KNOWN_BUFF_DEFAULTS[name]) or name:find("^Aspect of ") then
            recentSelfBuffCast = { name = name, time = now }
            ns.BuffImpact:OnBuffActivated(sid, name, icon, now)
        end
    end

    if NEXT_MELEE_SPELLS[name] then
        pendingNextMelee = {
            name = name,
            icon = icon,
            time = now,
            sawZeroTrigger = false,
        }
        ns.Debug("SPELL_SUCCEEDED next-melee armed: id=%d name=%s", sid, name)
        return
    end

    local isDot, dotSchool, dotMeta = false, nil, nil
    if not nonDamaging then
        isDot, dotSchool, dotMeta = ClassifyDotSpell(name, sid)
        if isDot then
            if dotMeta and dotMeta.isChannel then
                ns.Debug("SPELL_SUCCEEDED channel cast handled via CHANNEL_START: %s", name)
            else
                RecordDotCast(name, icon, dotMeta or { school = dotSchool, period = 3.0, duration = 20 })
                -- Queue direct hit for hybrid spells (Immolate, Moonfire, Flame Shock, Holy Fire, Rake)
                if dotMeta and dotMeta.hasDirectHit then
                    QueuePendingCast(CleanSpellName(name), icon, dotSchool or GetKnownSpellSchool(name), now)
                end
            end
        elseif ShouldQueueDamageCast(sid, name, manual) then
            QueuePendingCast(CleanSpellName(name), icon, GetKnownSpellSchool(name), now)
        end
    end

    ns.Debug("SPELL_SUCCEEDED id=%d name=%s manual=%s dot=%s", sid, name, tostring(manual), tostring(isDot))

    if not manual and IsStrictlyInCombat() then
        local extraSwings = EXTRA_ATTACK_PROC_SWINGS[name]
        if extraSwings then
            local prevTime = lastExtraAttackTime
            GrantExtraSwingCredits(extraSwings)
            if (now - prevTime) <= 0.25 then
                return -- already emitted via EXTRA_ATTACKS
            end
        end
        EmitProc(name, icon, nil, "PROC_CAST")
    end
end

local function HandleChannelStart(unit, _, spellID)
    if ns.SafeString(unit) ~= "player" then return end
    local now = GetTime()
    local sid = ns.SafeNumber(spellID)
    local name, icon
    if sid then
        name, icon = ns.GetSpellInfoSafe(sid)
    end
    local endTime = nil
    if UnitChannelInfo then
        local ok, cName, _, cTex, _, cEndMS = pcall(UnitChannelInfo, "player")
        if ok then
            name = name or ns.SafeString(cName)
            icon = icon or ns.SafeNumber(cTex)
            local endMS = ns.SafeNumber(cEndMS)
            if endMS and endMS > 0 then
                endTime = endMS / 1000
            end
        end
    end
    if not name then return end

    local meta = GetDotMeta(name)
    local school = (meta and meta.school) or GetKnownSpellSchool(name)
    local period = (meta and meta.period) or 1.0
    local dur = (meta and meta.duration) or 3.5

    activeChannel = {
        name = CleanSpellName(name),
        icon = icon,
        school = school,
        period = period,
        nextTickAt = now + period,
        endTime = endTime or (now + dur),
        stoppedAt = nil,
        phaseLocked = false,
    }
    ns.Debug("CHANNEL_START: %s school=%s period=%.1fs", activeChannel.name, tostring(school), period)
end

local function HandleChannelStop(unit)
    if ns.SafeString(unit) ~= "player" then return end
    if activeChannel then
        activeChannel.stoppedAt = GetTime()
        ns.Debug("CHANNEL_STOP: %s", tostring(activeChannel.name))
    end
end

local function RecordSecretPlayerAuraEvent(instanceID, isRefresh, now)
    if not instanceID then return end
    local rec = auraLedger.player[instanceID]
    if not isRefresh then
        auraLedger.player[instanceID] = { addedAt = now, refreshes = {}, removedAt = nil }
        return
    end
    if not rec then
        rec = { addedAt = nil, refreshes = {}, removedAt = nil }
        auraLedger.player[instanceID] = rec
    end
    local refs = rec.refreshes
    local lastT = refs[#refs] or rec.addedAt or 0
    if (now - lastT) >= 0.45 and #refs < 40 then
        refs[#refs + 1] = now
    end
end

local function HandleTargetUnitAura(unit, updateInfo)
    if not inCombat or ns.SafeString(unit) ~= "target" then return end
    if ns.IsSecret(updateInfo) or type(updateInfo) ~= "table" then return end
    local now = GetTime()

    local removed = updateInfo.removedAuraInstanceIDs
    if not ns.IsSecret(removed) and type(removed) == "table" then
        for _, auraInstanceID in ipairs(removed) do
            local id = ns.SafeNumber(auraInstanceID)
            local link = id and auraLedger.targetDots[id]
            if link then
                auraLedger.targetDots[id] = nil
                local byTarget = recentDotCasts[link.spell]
                local ent = byTarget and byTarget[link.targetKey]
                if ent and ent.castAt == link.castAt then
                    byTarget[link.targetKey] = nil
                    ns.Debug("TARGET_DOT_REMOVED: %s (auraID=%d)", link.spell, id)
                end
            end
        end
    end

    local pending = auraLedger.pendingTargetDot
    if pending then
        if (now - pending.castAt) > 0.25 then
            auraLedger.pendingTargetDot = nil
        else
            local added = updateInfo.addedAuras
            if not ns.IsSecret(added) and type(added) == "table" then
                for _, aura in ipairs(added) do
                    if not ns.IsSecret(aura) and type(aura) == "table" then
                        local isHarmful = aura.isHarmful
                        local notHelpful = ns.IsSecret(isHarmful) or (isHarmful ~= false)
                        local id = notHelpful and ns.SafeNumber(aura.auraInstanceID) or nil
                        if id then
                            auraLedger.targetDots[id] = {
                                spell = pending.spell,
                                targetKey = pending.targetKey,
                                castAt = pending.castAt,
                            }
                            auraLedger.pendingTargetDot = nil
                            break
                        end
                    end
                end
            end
        end
    end
end

local function ProcessPlayerAuraEntry(aura, isRefresh, now)
    if ns.IsSecret(aura) or type(aura) ~= "table" then return false end
    if ns.SafeBool(aura.isHarmful) then return false end

    local instanceID = ns.SafeNumber(aura.auraInstanceID)
    local name = ns.SafeString(aura.name)
    if not name then
        -- Secret aura name mid-combat: record exact instanceID timeline + link just-cast self-buff cooldowns!
        if instanceID then
            RecordSecretPlayerAuraEvent(instanceID, isRefresh, now)
        end
        if not isRefresh and instanceID then
            if recentSelfBuffCast and (now - recentSelfBuffCast.time) <= 0.25 then
                if ns.BuffImpact and ns.BuffImpact.LinkAuraInstance then
                    ns.BuffImpact:LinkAuraInstance(recentSelfBuffCast.name, instanceID)
                end
                recentSelfBuffCast = nil
            else
                recentAddedAuraID = { id = instanceID, time = now }
            end
        end
        return false
    end

    if recentSelfBuffCast and recentSelfBuffCast.name == name then
        recentSelfBuffCast = nil
    end

    local sid = ns.SafeNumber(aura.spellId)
    local icon = ns.SafeNumber(aura.icon)
    local dur = ns.SafeNumber(aura.duration)

    local knownDef = ns.KNOWN_BUFF_DEFAULTS and ns.KNOWN_BUFF_DEFAULTS[name]
    if knownDef and ((knownDef.meleeHaste or 0) > 0 or (knownDef.rangedHaste or 0) > 0) then
        lastReadableHasteAuraTime = now
    end

    -- Always link player helpful auras (including manually cast cooldowns like Slice and Dice / Rapid Fire)
    -- to BuffImpact with their exact `auraInstanceID` and `dur` so early expirations close accurately!
    if ns.BuffImpact and ns.BuffImpact.OnBuffActivated then
        ns.BuffImpact:OnBuffActivated(sid, name, icon, now, instanceID, dur)
    end

    if WasManuallyCast(sid, name) then
        return false
    end

    local isKnownProc = KNOWN_PROC_AURAS[name] == true
    local isTrackedRefresh = isRefresh and instanceID and trackedProcInstanceIDs[instanceID] ~= nil
    if isRefresh and not isKnownProc and not isTrackedRefresh then return false end

    if isKnownProc or isTrackedRefresh then
        if instanceID then
            trackedProcInstanceIDs[instanceID] = { name = name, icon = icon }
        end
        EmitProc(name, icon, nil, isRefresh and "AURA_REFRESH" or "AURA", instanceID)
        return true
    elseif not preCombatPlayerBuffNames[name] then
        if (dur == nil) or (dur > 0 and dur <= 45) then
            if instanceID then
                trackedProcInstanceIDs[instanceID] = { name = name, icon = icon }
            end
            EmitProc(name, icon, nil, "AURA", instanceID)
            return true
        end
    end
    return false
end

local function HandleUnitAura(unit, updateInfo)
    if ns.SafeString(unit) ~= "player" then return end
    if not IsStrictlyInCombat() then
        -- Skip full 40-aura rescan on mere stack/duration refreshes out of combat
        if not ns.IsSecret(updateInfo) and type(updateInfo) == "table" and not ns.SafeBool(updateInfo.isFullUpdate) then
            local hasAdd = not ns.IsSecret(updateInfo.addedAuras) and type(updateInfo.addedAuras) == "table" and #updateInfo.addedAuras > 0
            local hasRem = not ns.IsSecret(updateInfo.removedAuraInstanceIDs) and type(updateInfo.removedAuraInstanceIDs) == "table" and #updateInfo.removedAuraInstanceIDs > 0
            if not hasAdd and not hasRem then return end
        end
        RequestOutOfCombatBuffRefresh()
        return
    end
    if ns.IsSecret(updateInfo) or type(updateInfo) ~= "table" then return end

    local now = GetTime()
    local removed = updateInfo.removedAuraInstanceIDs
    if not ns.IsSecret(removed) and type(removed) == "table" then
        for _, auraInstanceID in ipairs(removed) do
            local id = ns.SafeNumber(auraInstanceID)
            if id then
                trackedProcInstanceIDs[id] = nil
                if auraLedger.player[id] then
                    auraLedger.player[id].removedAt = now
                end
                if ns.BuffImpact and ns.BuffImpact.OnAuraRemoved then
                    ns.BuffImpact:OnAuraRemoved(id, now)
                end
            end
        end
    end

    local added = updateInfo.addedAuras
    if not ns.IsSecret(added) and type(added) == "table" then
        for _, aura in ipairs(added) do
            ProcessPlayerAuraEntry(aura, false, now)
        end
    end

    local updated = updateInfo.updatedAuraInstanceIDs
    if not ns.IsSecret(updated) and type(updated) == "table" then
        for _, auraInstanceID in ipairs(updated) do
            local id = ns.SafeNumber(auraInstanceID)
            local handled = false
            local auraWasSecret = false
            if id and C_UnitAuras and C_UnitAuras.GetAuraDataByAuraInstanceID then
                local ok, aura = pcall(C_UnitAuras.GetAuraDataByAuraInstanceID, "player", id)
                if ok and not ns.IsSecret(aura) and aura then
                    handled = ProcessPlayerAuraEntry(aura, true, now)
                elseif ok and ns.IsSecret(aura) then
                    auraWasSecret = true
                end
            end
            if not handled and id then
                if trackedProcInstanceIDs[id] then
                    local info = trackedProcInstanceIDs[id]
                    EmitProc(info.name, info.icon, nil, "AURA_ID_REFRESH", id)
                elseif auraWasSecret then
                    RecordSecretPlayerAuraEvent(id, true, now)
                end
            end
        end
    end
end

CatchPostCombatProcAuras = function(endTime)
    postCombatProcsWereSecret = false
    if not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then return end
    local startFloor = (lastCombatStartTime > 0) and lastCombatStartTime or endTime
    for i = 1, 40 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
        if not ok then break end
        if ns.IsSecret(aura) then
            postCombatProcsWereSecret = true
            break
        end
        if not aura then break end
        if ns.IsSecret(aura.name) then
            postCombatProcsWereSecret = true
        else
            local name = ns.SafeString(aura.name)
            if name and KNOWN_PROC_AURAS[name] and not combatProcs[name] and not auraLedger.resolvedProcs[name] then
                local auraExp = ns.SafeNumber(aura.expirationTime)
                local auraDur = ns.SafeNumber(aura.duration)
                local auraInstanceID = ns.SafeNumber(aura.auraInstanceID)
                local rawTrig = (auraExp and auraDur and auraDur > 0 and auraExp > 0) and (auraExp - auraDur) or nil
                local ledger = auraInstanceID and auraLedger.player[auraInstanceID] or nil

                local triggers = {}
                if ledger then
                    if ledger.addedAt and ledger.addedAt >= (startFloor - 0.15) and ledger.addedAt <= (endTime + 0.15) then
                        triggers[#triggers + 1] = math.max(startFloor, math.min(endTime, ledger.addedAt))
                    end
                    if not STACK_CONSUMING_PROCS[name] then
                        for _, rt in ipairs(ledger.refreshes) do
                            if rt >= (startFloor - 0.15) and rt <= (endTime + 0.15) then
                                triggers[#triggers + 1] = math.max(startFloor, math.min(endTime, rt))
                            end
                        end
                    end
                end

                if rawTrig ~= nil and rawTrig >= (startFloor - 0.25) and rawTrig <= (endTime + 0.25) then
                    local clampedRaw = math.max(startFloor, math.min(endTime, rawTrig))
                    if #triggers == 0 or math.abs(clampedRaw - triggers[#triggers]) > 0.45 then
                        triggers[#triggers + 1] = clampedRaw
                    end
                elseif #triggers == 0 and rawTrig == nil and not preCombatPlayerBuffNames[name] then
                    triggers[#triggers + 1] = endTime
                end

                if #triggers > 0 then
                    table.sort(triggers)
                    local icon = ns.SafeNumber(aura.icon)
                    auraLedger.resolvedProcs[name] = true
                    combatProcs[name] = { name = name, icon = icon, count = #triggers }
                    if ns.BuffImpact and ns.BuffImpact.RecordProcEvent then
                        for _, trigT in ipairs(triggers) do
                            ns.BuffImpact:RecordProcEvent(trigT, name, icon)
                        end
                    end
                    ns.Debug("POST_PROC_LEDGER: %s x%d (id=%s)", name, #triggers, tostring(auraInstanceID))
                end
            end
        end
    end
end

local function StartPostFinalizeWatcher()
    StopPostFinalizeTicker()
    if not C_Timer or not C_Timer.NewTicker then return end
    postFinalizeAttempts = 0
    postFinalizeTicker = C_Timer.NewTicker(0.25, function()
        if inCombat or not pendingPostFinalize then
            StopPostFinalizeTicker()
            return
        end
        postFinalizeAttempts = postFinalizeAttempts + 1
        local _, blockedBySecrets = FinalizeCombatDots(false)
        if not blockedBySecrets or postFinalizeAttempts >= 200 then
            pendingPostFinalize = false
            StopPostFinalizeTicker()
            if ns.FlushCombatDebugLog then ns.FlushCombatDebugLog() end
        end
    end)
end

local function BeginCombatSession(now)
    StopPostFinalizeTicker()
    -- If rapid re-combat occurred before previous fight's delayed summary ran, try finalizing first;
    -- if secrets are still locked (e.g. Hunter Feign Death / Rogue Vanish mid-boss while party/boss fight continues),
    -- resume the active encounter state without wiping Phase 1 procs, cooldown buffs, or timeline hits!
    local continuingEncounter = false
    if pendingPostFinalize then
        local didFinalize, blockedBySecrets = FinalizeCombatDots(true)
        pendingPostFinalize = false
        continuingEncounter = (not didFinalize and blockedBySecrets)
    end

    inCombat = true
    dmLockedInCombat = false
    if continuingEncounter then
        sawSessionUpdateInCombat = true
    else
        lastCombatStartTime = now
        -- Preserve opening-hit pulls where DAMAGE_METER_COMBAT_SESSION_UPDATED fired moments before PLAYER_REGEN_DISABLED!
        sawSessionUpdateInCombat = ((now - lastSessionUpdateTime) <= 1.0)
        wipe(dmTotals)
        currentFightEnemyName = nil
    end
    wipe(lastDotAuraScanBySchool)
    lastPlayerActionTime = now
    if not currentFightEnemyName then
        CaptureActiveEnemyName()
    end

    -- Safety: cancel test previews, auto-lock movable overlays & close popup menus so mouse clicks are never blocked in combat
    if ns.Feed and ns.Feed.CancelTestTimers then ns.Feed:CancelTestTimers() end
    if ns.UI.SetOverlaysUnlocked(false) and ns.Options and ns.Options.Refresh then
        ns.Options:Refresh()
    end
    ns.UI.CloseAllPopupMenus()

    if not continuingEncounter and ns.StartCombatDebugLog then
        ns.StartCombatDebugLog(now)
    end
    RefreshAttackSpeeds(false)
    ResetSwingTimers(now)
    if ns.IsDebug() then
        ns.Debug("EVENT PLAYER_REGEN_DISABLED %s", DebugMeleeState(now))
    end
    PrunePendingCasts(now)
    pendingNextMelee = nil
    activeChannel = nil
    for k, byTarget in pairs(recentDotCasts) do
        local anyAlive = false
        for tk, entry in pairs(byTarget) do
            if not entry.isTrap and (now - (entry.castAt or 0)) > 2.0 then
                byTarget[tk] = nil
            else
                anyAlive = true
            end
        end
        if not anyAlive then
            recentDotCasts[k] = nil
        end
    end
    if not continuingEncounter then
        wipe(combatProcs)
        wipe(auraLedger.player)
        wipe(auraLedger.resolvedProcs)
        lastSummarySignature = nil
    end
    wipe(auraLedger.targetDots)
    auraLedger.pendingTargetDot = nil
    wipe(trackedProcInstanceIDs)
    recentAddedAuraID = nil
    recentSelfBuffCast = nil
    postCombatProcsWereSecret = false
    if continuingEncounter then
        if ns.BuffImpact and ns.BuffImpact.OnCombatResume then
            ns.BuffImpact:OnCombatResume(now)
        end
        if ns.IsFeatureActive("damageMeter") and ns.DamageMeter and ns.DamageMeter.OnCombatResume then
            ns.DamageMeter:OnCombatResume(now)
        end
    else
        if ns.BuffImpact and ns.BuffImpact.OnCombatStart then
            ns.BuffImpact:OnCombatStart(now)
        end
        if ns.IsFeatureActive("damageMeter") and ns.DamageMeter and ns.DamageMeter.OnCombatStart then
            ns.DamageMeter:OnCombatStart(now)
        end
    end
    if ns.CombatSummary and ns.CombatSummary.OnCombatStart then
        ns.CombatSummary:OnCombatStart()
    end
    CheckReactiveSpells(true)
end

function Tracker:IsInCombat()
    return inCombat
end

function Tracker:OnMeterReset()
    wipe(dmTotals)
    lastSessionUpdateTime = 0
    sawSessionUpdateInCombat = false
    lastFinalizedNativeSessionID = nil
    lastFinalizedGroupTotal = 0
    lastSummarySignature = nil
end

local function RefreshAllPlayerState()
    RefreshAttackSpeeds(false)
    RefreshWeaponState()
    RefreshOutOfCombatBuffState()
    if ns.BuffImpact and ns.BuffImpact.RefreshTalents then
        ns.BuffImpact:RefreshTalents()
    end
    RefreshKnownReactiveSpells()
end

local trackerEventsRegistered = false

local function RegisterTrackerEvents()
    if trackerEventsRegistered or not frame then return end
    trackerEventsRegistered = true

    SafeRegister(frame, "PLAYER_ENTERING_WORLD")
    SafeRegister(frame, "PLAYER_REGEN_DISABLED")
    SafeRegister(frame, "PLAYER_REGEN_ENABLED")
    SafeRegister(frame, "PLAYER_ENTER_COMBAT")
    SafeRegister(frame, "PLAYER_LEAVE_COMBAT")

    -- WoW Forever (16001) safe combat & proc sources (CLEU is forbidden on Forever)
    SafeRegisterUnit(frame, "UNIT_COMBAT", "target")
    SafeRegister(frame, "COMBAT_TEXT_UPDATE")
    SafeRegister(frame, "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW")
    SafeRegisterUnit(frame, "UNIT_SPELLCAST_SENT", "player")
    SafeRegisterUnit(frame, "UNIT_SPELLCAST_SUCCEEDED", "player")
    SafeRegisterUnit(frame, "UNIT_SPELLCAST_CHANNEL_START", "player")
    SafeRegisterUnit(frame, "UNIT_SPELLCAST_CHANNEL_STOP", "player")
    SafeRegisterUnit(frame, "UNIT_AURA", "player")
    SafeRegisterUnit(frame, "UNIT_INVENTORY_CHANGED", "player")
    SafeRegister(frame, "SPELL_UPDATE_USABLE")
    SafeRegister(frame, "DAMAGE_METER_COMBAT_SESSION_UPDATED")
    SafeRegister(frame, "DAMAGE_METER_RESET")
    SafeRegisterUnit(frame, "UNIT_ATTACK_SPEED", "player")
    SafeRegister(frame, "PLAYER_EQUIPMENT_CHANGED")
    SafeRegister(frame, "PLAYER_TARGET_CHANGED")
    SafeRegister(frame, "PLAYER_SOFT_ENEMY_CHANGED")
    SafeRegister(frame, "CHARACTER_POINTS_CHANGED")
    SafeRegister(frame, "PLAYER_TALENT_UPDATE")

    if softEnemyFrame then SafeRegisterUnit(softEnemyFrame, "UNIT_COMBAT", "softenemy") end
    if petFrame then
        SafeRegisterUnit(petFrame, "UNIT_SPELLCAST_SUCCEEDED", "pet")
        SafeRegisterUnit(petFrame, "UNIT_ATTACK_SPEED", "pet")
        SafeRegisterUnit(petFrame, "UNIT_PET", "player")
    end
    if playerCombatFrame then SafeRegisterUnit(playerCombatFrame, "UNIT_COMBAT", "player") end
    if targetAuraFrame then SafeRegisterUnit(targetAuraFrame, "UNIT_AURA", "target") end
end

local function UnregisterTrackerEvents()
    if not trackerEventsRegistered then return end
    trackerEventsRegistered = false
    StopPostFinalizeTicker()
    pendingPostFinalize = false
    if outOfCombatAuraTimer then
        outOfCombatAuraTimer:Cancel()
        outOfCombatAuraTimer = nil
    end
    if frame then frame:UnregisterAllEvents() end
    if softEnemyFrame then softEnemyFrame:UnregisterAllEvents() end
    if petFrame then petFrame:UnregisterAllEvents() end
    if playerCombatFrame then playerCombatFrame:UnregisterAllEvents() end
    if targetAuraFrame then targetAuraFrame:UnregisterAllEvents() end

    inCombat = false
    isAutoAttacking = false
    dmLockedInCombat = false
    sawSessionUpdateInCombat = false
    pendingNextMelee = nil
    activeChannel = nil
    petAbilityPending = false
    recentAddedAuraID = nil
    recentSelfBuffCast = nil
    postCombatProcsWereSecret = false
    wipe(pendingCasts)
    wipe(recentProcs)
    wipe(recentDotCasts)
    wipe(lastDotAuraScanBySchool)
    wipe(trackedProcInstanceIDs)
    wipe(auraLedger.player)
    wipe(auraLedger.resolvedProcs)
    wipe(auraLedger.targetDots)
    auraLedger.pendingTargetDot = nil
    wipe(dmTotals)
    wipe(combatProcs)
end

local function BootstrapTrackerCombatState()
    inCombat = UnitAffectingCombat and ns.SafeBool(select(2, pcall(UnitAffectingCombat, "player"))) or false
    -- If already in combat on /reload or service resume, bootstrap active fight state immediately;
    -- otherwise seed lastFinalizedNativeSessionID from existing C_DamageMeter state so 0-dmg pulls don't re-read prior fights!
    if inCombat then
        isAutoAttacking = IsPlayerAutoAttacking()
        BeginCombatSession(GetTime())
        sawSessionUpdateInCombat = true
    else
        isAutoAttacking = false
        lastFinalizedNativeSessionID = select(1, GetLatestAvailableSessionID())
        local curType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
        local preSess = curType and select(1, ns.GetNativeDamageSession(curType)) or nil
        if preSess then
            local preSum, preSecret = SumSessionSourcesTotal(preSess.combatSources)
            if not preSecret then
                lastFinalizedGroupTotal = preSum
            end
        end
    end
end

function Tracker:SyncFeatureState()
    if ns.IsServiceActive("tracker") then
        local wasOff = not trackerEventsRegistered
        RegisterTrackerEvents()
        if wasOff then
            RefreshAllPlayerState()
            BootstrapTrackerCombatState()
        end
    else
        UnregisterTrackerEvents()
    end
end

function Tracker:Init()
    frame = CreateFrame("Frame")

    -- Dedicated soft-enemy listener for Action Targeting (ActionTargetForever)
    softEnemyFrame = CreateFrame("Frame")
    softEnemyFrame:SetScript("OnEvent", function(_, _, unit, a2, a3, a4, a5)
        if ns.SafeString(unit) == "softenemy" then
            HandleUnitCombat(unit, a2, a3, a4, a5)
        end
    end)

    -- Dedicated pet listener so pet offensive casts & attack speed changes are tracked cleanly
    petFrame = CreateFrame("Frame")
    petFrame:SetScript("OnEvent", function(_, event, unit, _, spellID)
        if event == "UNIT_ATTACK_SPEED" then
            if ns.SafeString(unit) == "pet" then
                RefreshPetAttackSpeed()
            end
        elseif event == "UNIT_PET" then
            RefreshPetAttackSpeed()
        elseif event == "UNIT_SPELLCAST_SUCCEEDED" and ns.SafeString(unit) == "pet" then
            lastPetCastTime = GetTime()
            local sid = ns.SafeNumber(spellID)
            local pName = sid and ns.GetSpellInfoSafe(sid) or nil
            lastPetCastName = pName
            if pName and not NON_DAMAGING_PET_CASTS[pName] then
                petAbilityPending = true
            end
            ns.Debug("PET_CAST: %s", tostring(pName or "?"))
        end
    end)

    -- Dedicated player incoming-hit timestamp listener (correlates reflect buffs like Retribution Aura / Thorns)
    playerCombatFrame = CreateFrame("Frame")
    playerCombatFrame:SetScript("OnEvent", function(_, _, unit, act, desc)
        if ns.SafeString(unit) ~= "player" then return end
        local a = ns.SafeString(act)
        local d = ns.SafeString(desc)
        local now = GetTime()
        if a == "WOUND" or a == "ABSORB" then
            lastPlayerHitTakenTime = now
            if d == "BLOCK" then
                lastPlayerBlockTime = now
            end
        elseif a == "BLOCK" then
            lastPlayerHitTakenTime = now
            lastPlayerBlockTime = now
        end
    end)

    -- Dedicated target aura listener for early DoT-removal cleanup via auraInstanceID
    targetAuraFrame = CreateFrame("Frame")
    targetAuraFrame:SetScript("OnEvent", function(_, _, unit, updateInfo)
        HandleTargetUnitAura(unit, updateInfo)
    end)

    frame:SetScript("OnEvent", function(_, event, a1, a2, a3, a4, a5)
        if event == "PLAYER_ENTERING_WORLD" then
            if skipFirstEnteringWorld then
                skipFirstEnteringWorld = false
            else
                RefreshAllPlayerState()
            end
        elseif event == "CHARACTER_POINTS_CHANGED" or event == "PLAYER_TALENT_UPDATE" then
            if ns.BuffImpact and ns.BuffImpact.RefreshTalents then
                ns.BuffImpact:RefreshTalents()
            end
            RefreshKnownReactiveSpells()
        elseif event == "PLAYER_TARGET_CHANGED" or event == "PLAYER_SOFT_ENEMY_CHANGED" then
            wipe(lastDotAuraScanBySchool)
            if event == "PLAYER_TARGET_CHANGED" then
                wipe(auraLedger.targetDots)
                auraLedger.pendingTargetDot = nil
            end
            if inCombat then
                CaptureActiveEnemyName()
            end
            if ns.BuffImpact and ns.BuffImpact.RecordTargetType then
                ns.BuffImpact:RecordTargetType()
            end
        elseif event == "UNIT_ATTACK_SPEED" then
            RefreshAttackSpeeds(true)
        elseif event == "PLAYER_EQUIPMENT_CHANGED" then
            RefreshAttackSpeeds(false)
            RefreshWeaponState()
        elseif event == "UNIT_INVENTORY_CHANGED" then
            if not inCombat and ns.SafeString(a1) == "player" then
                RefreshWeaponState()
            end
        elseif event == "PLAYER_REGEN_DISABLED" then
            BeginCombatSession(GetTime())
        elseif event == "PLAYER_REGEN_ENABLED" then
            local endNow = GetTime()
            lastCombatEndTime = endNow
            inCombat = false
            dmLockedInCombat = false
            if ns.IsDebug() then
                ns.Debug("EVENT PLAYER_REGEN_ENABLED %s", DebugMeleeState(endNow))
            end
            CatchPostCombatProcAuras(endNow)
            if ns.BuffImpact and ns.BuffImpact.OnCombatEnd then
                ns.BuffImpact:OnCombatEnd(endNow, auraLedger.player)
            end
            if ns.IsFeatureActive("damageMeter") and ns.DamageMeter and ns.DamageMeter.OnCombatEnd then
                ns.DamageMeter:OnCombatEnd(endNow)
            end
            if ns.DotFeed and ns.DotFeed.OnCombatEnd then
                ns.DotFeed:OnCombatEnd()
            end
            if ns.CombatSummary and ns.CombatSummary.OnCombatEnd then
                ns.CombatSummary:OnCombatEnd()
            end
            pendingPostFinalize = true
            local _, blockedBySecrets = FinalizeCombatDots(false)
            if pendingPostFinalize and blockedBySecrets then
                StartPostFinalizeWatcher()
            elseif C_Timer and C_Timer.After then
                C_Timer.After(0.20, function()
                    if not inCombat and ns.FlushCombatDebugLog then
                        ns.FlushCombatDebugLog()
                    end
                end)
            elseif ns.FlushCombatDebugLog then
                ns.FlushCombatDebugLog()
            end
            wipe(recentProcs)
            wipe(pendingCasts)
            wipe(auraLedger.targetDots)
            auraLedger.pendingTargetDot = nil
        elseif event == "PLAYER_ENTER_COMBAT" then
            isAutoAttacking = true
            local now = GetTime()
            lastPlayerActionTime = now
            RefreshAttackSpeeds(false)
            ResetSwingTimers(now)
            if ns.IsDebug() then
                ns.Debug("EVENT PLAYER_ENTER_COMBAT %s", DebugMeleeState(now))
            end
        elseif event == "PLAYER_LEAVE_COMBAT" then
            isAutoAttacking = false
            if ns.IsDebug() then
                ns.Debug("EVENT PLAYER_LEAVE_COMBAT %s", DebugMeleeState(GetTime()))
            end
        elseif event == "DAMAGE_METER_COMBAT_SESSION_UPDATED" then
            if ns.IsDamageDoneSessionUpdate(a1, a2) then
                lastSessionUpdateTime = GetTime()
                if inCombat then
                    sawSessionUpdateInCombat = true
                end
            end
            if not inCombat and pendingPostFinalize then
                local _, blockedBySecrets = FinalizeCombatDots(false)
                if not blockedBySecrets then
                    pendingPostFinalize = false
                    StopPostFinalizeTicker()
                    if ns.FlushCombatDebugLog then ns.FlushCombatDebugLog() end
                end
            end
        elseif event == "DAMAGE_METER_RESET" then
            Tracker:OnMeterReset()
        elseif event == "UNIT_COMBAT" then
            if ns.SafeString(a1) == "target" then
                HandleUnitCombat(a1, a2, a3, a4, a5)
            end
        elseif event == "COMBAT_TEXT_UPDATE" then
            HandleCombatTextUpdate()
        elseif event == "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW" then
            HandleSpellGlowShow(a1)
        elseif event == "UNIT_SPELLCAST_SENT" then
            HandleSpellSent(a1, a2, a3, a4)
        elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
            HandleSpellSucceeded(a1, a2, a3)
        elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
            HandleChannelStart(a1, a2, a3)
        elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
            HandleChannelStop(a1)
        elseif event == "UNIT_AURA" then
            HandleUnitAura(a1, a2)
        elseif event == "SPELL_UPDATE_USABLE" then
            CheckReactiveSpells(false)
        end
    end)

    RegisterTrackerEvents()
    RefreshAllPlayerState()
    skipFirstEnteringWorld = true
    BootstrapTrackerCombatState()
end

ns.RegisterService({
    key = "tracker",
    order = 30,
    exports = { "Tracker", "KNOWN_PROC_AURAS", "IsNonDamagingSpell", "ResolveNativeCombatSpells", "GetSpellTimelineMeta" },
    onInit = function()
        if ns.Tracker and ns.Tracker.Init then
            ns.Tracker:Init()
        end
    end,
    onSetActive = function()
        if ns.Tracker and ns.Tracker.SyncFeatureState then
            ns.Tracker:SyncFeatureState()
        end
    end,
})
