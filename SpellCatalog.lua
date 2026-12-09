local ADDON, ns = ...

--------------------------------------------------------------------------------
-- SpellCatalog — Domain Knowledge & Pure Classification Service
-- Centralizes spell schools, DoT/Trap/Channel cadence metadata, proc auras,
-- equipment on-hit/extra-attack rules, and C_DamageMeter spell resolution.
--------------------------------------------------------------------------------
local SpellCatalog = {}
ns.SpellCatalog = SpellCatalog

local CleanSpellName = ns.CleanSpellName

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
SpellCatalog.KNOWN_PROC_AURAS = KNOWN_PROC_AURAS
ns.KNOWN_PROC_AURAS = KNOWN_PROC_AURAS

SpellCatalog.STACK_CONSUMING_PROCS = {
    ["Flurry"]           = true,
    ["Maelstrom Weapon"] = true,
    ["Tidal Waves"]      = true,
    ["Serendipity"]      = true,
}

SpellCatalog.REACTIVE_SPELL_NAMES = {
    "Mongoose Bite",
    "Counterattack",
    "Overpower",
    "Revenge",
    "Riposte",
    "Victory Rush",
}

SpellCatalog.EXTRA_ATTACK_ITEMS = {
    { match = "Thrash Blade",    label = "Thrash",              swings = 1 },
    { match = "Flurry Axe",      label = "Flurry Axe",          swings = 1 },
    { match = "Ironfoe",         label = "Fury of Forgewright", swings = 2 },
    { match = "Hand of Justice", label = "Hand of Justice",     swings = 1 },
}

SpellCatalog.EXTRA_ATTACK_PROC_SWINGS = {
    ["Thrash"]               = 1,
    ["Flurry Axe"]           = 1,
    ["Fury of Forgewright"]  = 2,
    ["Hand of Justice"]      = 1,
    ["Sword Specialization"] = 1,
    ["Windfury Attack"]      = 2,
    ["Windfury Weapon"]      = 2,
}

SpellCatalog.WEAPON_ENCHANT_PATTERNS = {
    { match = "flametongue",    name = "Flametongue Weapon", school = 4  },
    { match = "fiery weapon",   name = "Fiery Weapon",       school = 4  },
    { match = "fiery blaze",    name = "Fiery Blaze",        school = 4  },
    { match = "instant poison", name = "Instant Poison",     school = 8  },
    { match = "wound poison",   name = "Wound Poison",       school = 8  },
    { match = "frostbrand",     name = "Frostbrand Weapon",  school = 16 },
    { match = "frost oil",      name = "Frost Oil",          school = 16 },
    { match = "shadow oil",     name = "Shadow Oil",         school = 32 },
}

SpellCatalog.NEXT_MELEE_SPELLS = {
    ["Raptor Strike"] = true,
    ["Heroic Strike"] = true,
    ["Cleave"]        = true,
    ["Maul"]          = true,
}

SpellCatalog.REFLECT_BUFFS_BY_SCHOOL = {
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

SpellCatalog.ONHIT_SEAL_BUFFS = {
    "Seal of Righteousness",
    "Seal of Command",
    "Seal of Blood",
    "Seal of the Martyr",
    "Seal of Vengeance",
    "Seal of Corruption",
    "Seal of Justice",
}

SpellCatalog.IGNORED_PROC_CASTS = {
    ["Attack"] = true,
    ["Wand"]   = true,
    ["Melee"]  = true,
}

SpellCatalog.NON_DAMAGING_PET_CASTS = {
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

SpellCatalog.MISS_LABELS = {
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

local RANGED_AUTO = {
    ["Auto Shot"] = true,
    ["Shoot"]     = true,
    ["Throw"]     = true,
}
SpellCatalog.RANGED_AUTO = RANGED_AUTO
ns.RANGED_AUTO = RANGED_AUTO

local RANGED_ABILITIES = {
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
SpellCatalog.RANGED_ABILITIES = RANGED_ABILITIES
ns.RANGED_ABILITIES = RANGED_ABILITIES

local MELEE_AUTO = {
    ["Melee"]     = true,
    ["Main Hand"] = true,
    ["Off Hand"]  = true,
}
SpellCatalog.MELEE_AUTO = MELEE_AUTO

local MELEE_ABILITIES = {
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
SpellCatalog.MELEE_ABILITIES = MELEE_ABILITIES
ns.MELEE_ABILITIES = MELEE_ABILITIES

local KNOWN_BUFF_DEFAULTS = {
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
SpellCatalog.KNOWN_BUFF_DEFAULTS = KNOWN_BUFF_DEFAULTS
ns.KNOWN_BUFF_DEFAULTS = KNOWN_BUFF_DEFAULTS

SpellCatalog.EXCLUSIVE_BUFF_GROUPS = {
    "^Aspect of ",
    " Aura$",
    "^Seal of ",
    " Stance$",
    " Form$",
    " Presence$",
}

-- Known DoT / Trap / Channel metadata:
-- school (1=Phys, 2=Holy, 4=Fire, 8=Nature, 16=Frost, 32=Shadow, 64=Arcane)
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
    -- Paladin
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

local spellDotDescCache = {}

function SpellCatalog:GetDotMeta(spellName)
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

function SpellCatalog:GetKnownSchool(spellName)
    if not spellName then return nil end
    local clean = CleanSpellName(spellName) or spellName
    local dotMeta = self:GetDotMeta(clean)
    if dotMeta and dotMeta.school then return dotMeta.school end
    if SPELL_SCHOOLS[clean] then return SPELL_SCHOOLS[clean] end
    if MELEE_ABILITIES[clean] then return MELEE_ABILITIES[clean] end
    if RANGED_ABILITIES[clean] then return RANGED_ABILITIES[clean] end
    if clean:find("^Judgement of ") then return 2 end
    return nil
end

function SpellCatalog:ClassifyDamageBucket(canonName, school)
    if MELEE_AUTO[canonName] then return "meleeAuto" end
    if RANGED_AUTO[canonName] then return "rangedAuto" end
    if RANGED_ABILITIES[canonName] then return "rangedAbility" end
    if MELEE_ABILITIES[canonName] then return "meleeAbility" end
    if (school or 1) > 1 then return "spell" end
    return "meleeAbility"
end

function SpellCatalog:IsNonDamaging(name)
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

function SpellCatalog:InferDotMetaFromDescription(spellID)
    local sid = ns.SafeNumber(spellID)
    if not sid then return nil end
    local cached = spellDotDescCache[sid]
    if cached ~= nil then
        if cached ~= false then
            return cached
        end
        return nil
    end

    local desc = nil
    if C_Spell and C_Spell.GetSpellDescription then
        local ok, d = pcall(C_Spell.GetSpellDescription, sid)
        if ok then desc = ns.SafeString(d) end
    end
    if not desc or desc == "" then
        return nil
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

function SpellCatalog:ClassifyDot(spellName, spellID)
    if not spellName then return false, nil, nil end
    local meta = self:GetDotMeta(spellName)
    if meta then
        return true, meta.school, meta
    end
    if self:IsNonDamaging(spellName) then
        return false, nil, nil
    end
    if spellID then
        local descMeta = self:InferDotMetaFromDescription(spellID)
        if descMeta then
            return true, descMeta.school, descMeta
        end
    end
    return false, nil, nil
end

function SpellCatalog:GetTimelineMeta(spellName)
    if not spellName then return nil end
    local clean = CleanSpellName(spellName) or spellName
    local dotMeta = self:GetDotMeta(clean)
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

function SpellCatalog:IsPetDamageSpell(sp, spellName)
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

function SpellCatalog:ResolveNativeCombatSpells(combatSpells, actorTotal, isLocalPlayer)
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
                    local isPet = self:IsPetDamageSpell(sp, rawName)
                    if not (isPet and filterPets) then
                        local isDot, dotSchool, cleanName, school
                        if isPet then
                            isDot = false
                            local basePetName = CleanSpellName(rawName) or rawName
                            cleanName = (sid == ns.SPELL_AUTO_ATTACK or basePetName == "Melee") and "Pet" or ("Pet: " .. basePetName)
                            icon = isLocalPlayer and ns.GetPetIconSafe() or (icon or 132161)
                            school = self:GetKnownSchool(basePetName) or 1
                        else
                            isDot, dotSchool = self:ClassifyDot(rawName, sid)
                            cleanName = CleanSpellName(rawName) or rawName
                            school = dotSchool or self:GetKnownSchool(cleanName) or 1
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

-- Namespace convenience delegates (listed in service exports for clean feature unmount)
function ns.IsNonDamagingSpell(name)
    return SpellCatalog:IsNonDamaging(name)
end

function ns.GetSpellTimelineMeta(spellName)
    return SpellCatalog:GetTimelineMeta(spellName)
end

function ns.ResolveNativeCombatSpells(combatSpells, actorTotal, isLocalPlayer)
    return SpellCatalog:ResolveNativeCombatSpells(combatSpells, actorTotal, isLocalPlayer)
end
