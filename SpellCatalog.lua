local ADDON, ns = ...

--------------------------------------------------------------------------------
-- SpellCatalog — Domain Knowledge & Pure Classification Service (OOP Class)
-- Centralizes spell schools, DoT/Trap/Channel cadence metadata, proc auras,
-- damage scaling buckets, and equipment on-hit/extra-attack rules.
--------------------------------------------------------------------------------
local CleanSpellName = ns.CleanSpellName

local SpellCatalogClass = ns.Class("SpellCatalog")
ns.SpellCatalogClass = SpellCatalogClass

SpellCatalogClass.KNOWN_PROC_AURAS = {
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

SpellCatalogClass.STACK_CONSUMING_PROCS = {
    ["Flurry"]           = true,
    ["Maelstrom Weapon"] = true,
    ["Tidal Waves"]      = true,
    ["Serendipity"]      = true,
}

-- Procs / buffs that reduce the next mana-spending spell's mana cost to 0
SpellCatalogClass.FREE_CAST_PROC_AURAS = {
    ["Clearcasting"]       = true,
    ["Omen of Clarity"]    = true,
    ["Inner Focus"]        = true,
    ["Focused Casting"]    = true,
    ["Shadow Trance"]      = true,
}

SpellCatalogClass.REACTIVE_SPELL_NAMES = {
    "Mongoose Bite",
    "Counterattack",
    "Overpower",
    "Revenge",
    "Riposte",
    "Victory Rush",
}

SpellCatalogClass.EXTRA_ATTACK_ITEMS = {
    { match = "Thrash Blade",    label = "Thrash",              swings = 1 },
    { match = "Flurry Axe",      label = "Flurry Axe",          swings = 1 },
    { match = "Ironfoe",         label = "Fury of Forgewright", swings = 2 },
    { match = "Hand of Justice", label = "Hand of Justice",     swings = 1 },
}

SpellCatalogClass.EXTRA_ATTACK_PROC_SWINGS = {
    ["Thrash"]               = 1,
    ["Flurry Axe"]           = 1,
    ["Fury of Forgewright"]  = 2,
    ["Hand of Justice"]      = 1,
    ["Sword Specialization"] = 1,
    ["Windfury Attack"]      = 2,
    ["Windfury Weapon"]      = 2,
}

SpellCatalogClass.WEAPON_ENCHANT_PATTERNS = {
    { match = "flametongue",    name = "Flametongue Weapon", school = 4  },
    { match = "fiery weapon",   name = "Fiery Weapon",       school = 4  },
    { match = "fiery blaze",    name = "Fiery Blaze",        school = 4  },
    { match = "instant poison", name = "Instant Poison",     school = 8  },
    { match = "wound poison",   name = "Wound Poison",       school = 8  },
    { match = "frostbrand",     name = "Frostbrand Weapon",  school = 16 },
    { match = "frost oil",      name = "Frost Oil",          school = 16 },
    { match = "shadow oil",     name = "Shadow Oil",         school = 32 },
}

SpellCatalogClass.ONHIT_TOTEM_BUFFS_BY_SCHOOL = {
    [4] = {
        { buff = "Flametongue Totem", name = "Flametongue Weapon" },
    },
}

SpellCatalogClass.NEXT_MELEE_SPELLS = {
    ["Raptor Strike"] = true,
    ["Heroic Strike"] = true,
    ["Cleave"]        = true,
    ["Maul"]          = true,
}

SpellCatalogClass.REFLECT_BUFFS_BY_SCHOOL = {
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

local REFLECT_BUFF_NAMES = {}
for _, list in pairs(SpellCatalogClass.REFLECT_BUFFS_BY_SCHOOL) do
    for i = 1, #list do
        REFLECT_BUFF_NAMES[list[i].name] = true
    end
end
SpellCatalogClass.REFLECT_BUFF_NAMES = REFLECT_BUFF_NAMES

SpellCatalogClass.ONHIT_SEAL_BUFFS = {
    "Seal of Righteousness",
    "Seal of Command",
    "Seal of Blood",
    "Seal of the Martyr",
    "Seal of Vengeance",
    "Seal of Corruption",
    "Seal of Justice",
}

local ONHIT_MAGIC_PROCS = {}
for i = 1, #SpellCatalogClass.WEAPON_ENCHANT_PATTERNS do
    ONHIT_MAGIC_PROCS[SpellCatalogClass.WEAPON_ENCHANT_PATTERNS[i].name] = true
end
for i = 1, #SpellCatalogClass.ONHIT_SEAL_BUFFS do
    ONHIT_MAGIC_PROCS[SpellCatalogClass.ONHIT_SEAL_BUFFS[i]] = true
end
SpellCatalogClass.ONHIT_MAGIC_PROCS = ONHIT_MAGIC_PROCS

local TRAP_SPELLS = {
    ["Immolation Trap"] = true,
    ["Explosive Trap"]  = true,
}
SpellCatalogClass.TRAP_SPELLS = TRAP_SPELLS

SpellCatalogClass.IGNORED_PROC_CASTS = {
    ["Attack"] = true,
    ["Wand"]   = true,
    ["Melee"]  = true,
}

SpellCatalogClass.NON_DAMAGING_PET_CASTS = {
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

-- 5-yard pet target abilities used to verify pet melee range and confirm arrival on target
SpellCatalogClass.PET_MELEE_RANGE_SPELLS = {
    ["Growl"]          = true,
    ["Bite"]           = true,
    ["Claw"]           = true,
    ["Gore"]           = true,
    ["Smack"]          = true,
    ["Ravage"]         = true,
    ["Screech"]        = true,
    ["Scorpid Poison"] = true,
    ["Cower"]          = true,
    ["Torment"]        = true,
    ["Lash of Pain"]   = true,
    ["Suffering"]      = true,
}

-- Self/gap-closer pet casts often used while sprinting toward an enemy from range
SpellCatalogClass.PET_RUN_IN_SPELLS = {
    ["Dash"]         = true,
    ["Dive"]         = true,
    ["Furious Howl"] = true,
    ["Prowl"]        = true,
}

SpellCatalogClass.MISS_LABELS = {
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

-- Miss actions that can only originate from magical/spell effects (never white melee/pet swings)
SpellCatalogClass.SPELL_ONLY_MISS_ACTIONS = {
    RESIST  = true,
    REFLECT = true,
}

-- Avoidance actions that can only originate from weapon/physical-delivered attacks (never ground traps or pure spells)
SpellCatalogClass.WEAPON_AVOID_ACTIONS = {
    DODGE = true,
    PARRY = true,
    BLOCK = true,
}

-- Miss actions an armed ground trap can emit when triggered with an ambiguous (0/nil or 1) schoolMask
SpellCatalogClass.TRAP_MISS_ACTIONS = {
    IMMUNE = true,
    RESIST = true,
    ABSORB = true,
}

local RANGED_AUTO = {
    ["Auto Shot"] = true,
    ["Shoot"]     = true,
    ["Throw"]     = true,
}
SpellCatalogClass.RANGED_AUTO = RANGED_AUTO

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
    ["Volley"]         = 64,
}
SpellCatalogClass.RANGED_ABILITIES = RANGED_ABILITIES

local MELEE_AUTO = {
    ["Melee"]     = true,
    ["Main Hand"] = true,
    ["Off Hand"]  = true,
}
SpellCatalogClass.MELEE_AUTO = MELEE_AUTO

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
    ["Shield Bash"]              = 1,
    ["Mocking Blow"]             = 1,
    ["Concussion Blow"]          = 1,
    ["Devastate"]                = 1,
    ["Shockwave"]                = 1,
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
    ["Ghostly Strike"]           = 1,
    ["Deadly Throw"]             = 1,
    ["Mutilate"]                 = 1,
    ["Shiv"]                     = 1,
    ["Fan of Knives"]            = 1,
    ["Envenom"]                  = 8,
    ["Crusader Strike"]          = 1,
    ["Divine Storm"]             = 1,
    ["Hammer of the Righteous"]  = 2,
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
    ["Swipe (Bear)"]             = 1,
    ["Swipe (Cat)"]              = 1,
    ["Lacerate"]                 = 1,
    ["Pounce Bleed"]             = 1,
    ["Mangle (Cat)"]             = 1,
    ["Mangle (Bear)"]            = 1,
}
SpellCatalogClass.MELEE_ABILITIES = MELEE_ABILITIES

SpellCatalogClass.KNOWN_BUFF_DEFAULTS = {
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

SpellCatalogClass.EXCLUSIVE_BUFF_GROUPS = {
    "^Aspect of ",
    " Aura$",
    "^Seal of ",
    " Stance$",
    " Form$",
    " Presence$",
}

-- Known DoT / Trap / Channel metadata:
-- school (1=Phys, 2=Holy, 4=Fire, 8=Nature, 16=Frost, 32=Shadow, 64=Arcane)
-- Note: Traps separate `armDuration` (ground placement TTL) from active burn `duration`.
local DOT_SPELL_META = {
    -- Hunter
    ["Serpent Sting"]           = { school = 8,  period = 3.0, duration = 17 },
    ["Wyvern Sting"]            = { school = 8,  period = 2.0, duration = 14 },
    ["Explosive Shot"]          = { school = 4,  period = 1.0, duration = 3.5, hasDirectHit = true },
    ["Immolation Trap"]         = { school = 4,  period = 3.0, duration = 17, armDuration = 75, isTrap = true },
    ["Immolation Trap Effect"]  = { school = 4,  period = 3.0, duration = 17, armDuration = 75, isTrap = true },
    ["Explosive Trap"]          = { school = 4,  period = 2.0, duration = 22, armDuration = 75, isTrap = true, isAoE = true },
    ["Explosive Trap Effect"]   = { school = 4,  period = 2.0, duration = 22, armDuration = 75, isTrap = true, isAoE = true },
    ["Freezing Trap"]           = { school = 16, period = 3.0, duration = 20, armDuration = 75, isTrap = true, missOnly = true },
    ["Frost Trap"]              = { school = 16, period = 3.0, duration = 30, armDuration = 75, isTrap = true, isAoE = true, missOnly = true },
    ["Snake Trap"]              = { school = 8,  period = 3.0, duration = 15, armDuration = 75, isTrap = true, isAoE = true, missOnly = true },
    ["Black Arrow"]             = { school = 32, period = 3.0, duration = 17 },
    ["Piercing Shots"]          = { school = 1,  period = 1.0, duration = 9  },
    ["Volley"]                  = { school = 64, period = 1.0, duration = 6.5, isChannel = true, isAoE = true },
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
    ["Fire Nova Totem"]         = { school = 4,  period = 4.0, duration = 2.0, armDuration = 6.5, isTrap = true, isAoE = true },
    -- Paladin
    ["Consecration"]            = { school = 2,  period = 1.0, duration = 10, isAoE = true },
    ["Holy Vengeance"]          = { school = 2,  period = 3.0, duration = 17 },
    ["Blood Corruption"]        = { school = 2,  period = 3.0, duration = 17 },
    -- Death Knight / Misc
    ["Death and Decay"]         = { school = 32, period = 1.0, duration = 11, isAoE = true },
    ["Mind Sear"]               = { school = 32, period = 1.0, duration = 5.5, isChannel = true, isAoE = true },
}

-- Instant / direct multi-target AoE spells (allowed to claim hits across multiple
-- enemy nameplates within a brief wave window after the cast).
local AOE_DIRECT_SPELLS = {
    ["Multi-Shot"]       = true,
    ["Whirlwind"]        = true,
    ["Cleave"]           = true,
    ["Thunder Clap"]     = true,
    ["Swipe"]            = true,
    ["Swipe (Bear)"]     = true,
    ["Swipe (Cat)"]      = true,
    ["Arcane Explosion"] = true,
    ["Blast Wave"]       = true,
    ["Cone of Cold"]     = true,
    ["Dragon's Breath"]  = true,
    ["Frost Nova"]       = true,
    ["Flamestrike"]      = true,
    ["Holy Nova"]        = true,
    ["Chain Lightning"]  = true,
    ["Fire Nova"]        = true,
    ["Holy Wrath"]       = true,
    ["Divine Storm"]     = true,
    ["Avenger's Shield"] = true,
    ["Shadowfury"]       = true,
    ["Shadowflame"]      = true,
    ["Fan of Knives"]    = true,
}
SpellCatalogClass.AOE_DIRECT_SPELLS = AOE_DIRECT_SPELLS

local DOT_NAME_PATTERNS = {
    { "Immolation Trap", { school = 4, period = 3.0, duration = 17, armDuration = 75, isTrap = true } },
    { "Explosive Trap",  { school = 4, period = 2.0, duration = 22, armDuration = 75, isTrap = true, isAoE = true } },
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
    ["Shadowfury"]                 = 32,
    ["Death Coil"]                 = 32,
    ["Haunt"]                      = 32,
    ["Searing Pain"]               = 4,
    ["Soul Fire"]                  = 4,
    ["Incinerate"]                 = 4,
    ["Conflagrate"]                = 4,
    ["Chaos Bolt"]                 = 4,
    -- Shaman
    ["Lightning Bolt"]             = 8,
    ["Chain Lightning"]            = 8,
    ["Earth Shock"]                = 8,
    ["Lightning Shield"]           = 8,
    ["Thunderstorm"]               = 8,
    ["Lava Burst"]                 = 4,
    ["Fire Nova"]                  = 4,
    ["Fire Nova Totem"]            = 4,
    ["Flametongue Weapon"]         = 4,
    ["Frost Shock"]                = 16,
    ["Frostbrand Weapon"]          = 16,
    -- Druid
    ["Wrath"]                      = 8,
    ["Thorns"]                     = 8,
    ["Typhoon"]                    = 8,
    ["Starfire"]                   = 64,
    -- Enchants / Poisons / Oils
    ["Instant Poison"]             = 8,
    ["Wound Poison"]               = 8,
    ["Fiery Weapon"]               = 4,
    ["Fiery Blaze"]                = 4,
    ["Frost Oil"]                  = 16,
    ["Shadow Oil"]                 = 32,
    ["Oil of Immolation"]          = 4,
    -- Pet Abilities (Hunter / Warlock)
    ["Bite"]                       = 1,
    ["Claw"]                       = 1,
    ["Gore"]                       = 1,
    ["Smack"]                      = 1,
    ["Screech"]                    = 1,
    ["Ravage"]                     = 1,
    ["Scorpid Poison"]             = 8,
    ["Lightning Breath"]           = 8,
    ["Fire Breath"]                = 4,
    ["Firebolt"]                   = 4,
    ["Fire Shield"]                = 4,
    ["Lash of Pain"]               = 32,
    ["Demonic Brand"]              = 32,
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
    ["Fire Nova Totem"]               = true,
}

local HEAL_SPELL_META = {
    -- Priest
    ["Lesser Heal"]           = { school = 2 },
    ["Heal"]                  = { school = 2 },
    ["Greater Heal"]          = { school = 2 },
    ["Flash Heal"]            = { school = 2 },
    ["Binding Heal"]          = { school = 2, isAoE = true },
    ["Desperate Prayer"]      = { school = 2, isSelfOnly = true },
    ["Prayer of Healing"]     = { school = 2, isAoE = true },
    ["Circle of Healing"]     = { school = 2, isAoE = true },
    ["Holy Nova"]             = { school = 2, isAoE = true },
    ["Prayer of Mending"]     = { school = 2, isAoE = true },
    ["Renew"]                 = { school = 2, isHoT = true, period = 3.0, duration = 16 },
    ["Penance"]               = { school = 2, isHoT = true, isChannel = true, period = 1.0, duration = 2.5 },
    ["Vampiric Embrace"]      = { school = 32, isSelfLeech = true },
    -- Druid
    ["Healing Touch"]         = { school = 8 },
    ["Nourish"]               = { school = 8 },
    ["Swiftmend"]             = { school = 8 },
    ["Rejuvenation"]          = { school = 8, isHoT = true, period = 3.0, duration = 14 },
    ["Regrowth"]              = { school = 8, isHoT = true, hasDirectHit = true, period = 3.0, duration = 22 },
    ["Lifebloom"]             = { school = 8, isHoT = true, period = 1.0, duration = 8 },
    ["Wild Growth"]           = { school = 8, isHoT = true, isAoE = true, period = 1.0, duration = 8 },
    ["Tranquility"]           = { school = 8, isHoT = true, isChannel = true, isAoE = true, period = 2.0, duration = 10.5 },
    ["Frenzied Regeneration"] = { school = 1, isHoT = true, isSelfOnly = true, period = 1.0, duration = 11 },
    -- Paladin
    ["Holy Light"]            = { school = 2 },
    ["Flash of Light"]        = { school = 2 },
    ["Holy Shock"]            = { school = 2 },
    ["Lay on Hands"]          = { school = 2 },
    ["Beacon of Light"]       = { school = 2, isAoE = true },
    -- Shaman
    ["Healing Wave"]          = { school = 8 },
    ["Lesser Healing Wave"]   = { school = 8 },
    ["Chain Heal"]            = { school = 8, isAoE = true },
    ["Riptide"]               = { school = 8, isHoT = true, hasDirectHit = true, period = 3.0, duration = 16 },
    ["Earth Shield"]          = { school = 8, isHoT = true, period = 3.5, duration = 60 },
    ["Healing Stream Totem"]  = { school = 8, isHoT = true, isAoE = true, period = 2.0, duration = 62 },
    ["Earthliving"]           = { school = 8, isHoT = true, period = 3.0, duration = 13 },
    -- Hunter / Warlock
    ["Mend Pet"]              = { school = 8, isHoT = true, isPetTarget = true, period = 3.0, duration = 16 },
    ["Health Funnel"]         = { school = 32, isHoT = true, isChannel = true, isPetTarget = true, period = 1.0, duration = 10.5 },
    ["Drain Life"]            = { school = 32, isSelfLeech = true },
    ["Siphon Life"]           = { school = 32, isSelfLeech = true },
    ["Devouring Plague"]      = { school = 32, isSelfLeech = true },
    -- General / Racials / Consumables
    ["First Aid"]             = { school = 1, isHoT = true, isChannel = true, period = 1.0, duration = 8.5 },
    ["Gift of the Naaru"]     = { school = 2, isHoT = true, period = 3.0, duration = 16 },
    ["Cannibalize"]           = { school = 32, isHoT = true, isChannel = true, isSelfOnly = true, period = 2.0, duration = 10.5 },
    ["Blood Craze"]           = { school = 1, isHoT = true, isSelfOnly = true, period = 2.0, duration = 7 },
    ["Enraged Regeneration"]  = { school = 1, isHoT = true, isSelfOnly = true, period = 1.0, duration = 11 },
    ["Healthstone"]           = { school = 1, isSelfOnly = true },
    ["Whipper Root Tuber"]    = { school = 1, isSelfOnly = true },
}
SpellCatalogClass.HEAL_SPELL_META = HEAL_SPELL_META

local HEAL_NAME_PATTERNS = {
    { "Bandage",             { school = 1, isHoT = true, isChannel = true, period = 1.0, duration = 8.5 } },
    { "Healing Potion",      { school = 1, isSelfOnly = true } },
    { "Rejuvenation Potion", { school = 1, isSelfOnly = true } },
    { "Healthstone",         { school = 1, isSelfOnly = true } },
    { "Healing Stream",      { school = 8, isHoT = true, isAoE = true, period = 2.0, duration = 62 } },
    { "Mend Pet",            { school = 8, isHoT = true, isPetTarget = true, period = 3.0, duration = 16 } },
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
    ["Bloodlust"] = true, ["Heroism"] = true,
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

-- Harmful CC / utility spells that deal no direct damage (kept in NON_DAMAGING_SPELLS)
-- but CAN emit IMMUNE / RESIST / MISS / DODGE / PARRY on enemies. Queued as missOnly casts.
local HARMFUL_NON_DAMAGING_SPELLS = {
    -- Hunter
    ["Concussive Shot"]     = 1,
    ["Hunter's Mark"]       = 1,
    ["Scorpid Sting"]       = 8,
    ["Viper Sting"]         = 8,
    ["Scare Beast"]         = 1,
    ["Tranquilizing Shot"]  = 1,
    ["Intimidation"]        = 1,
    -- Warrior
    ["Sunder Armor"]        = 1,
    ["Demoralizing Shout"]  = 1,
    ["Challenging Shout"]   = 1,
    ["Taunt"]               = 1,
    ["Intimidating Shout"]  = 1,
    ["Disarm"]              = 1,
    ["Piercing Howl"]       = 1,
    ["Pummel"]              = 1,
    -- Rogue
    ["Expose Armor"]        = 1,
    ["Sap"]                 = 1,
    ["Blind"]               = 1,
    ["Cheap Shot"]          = 1,
    ["Kidney Shot"]         = 1,
    ["Gouge"]               = 1,
    ["Kick"]                = 1,
    -- Druid
    ["Faerie Fire"]         = 8,
    ["Faerie Fire (Feral)"] = 8,
    ["Demoralizing Roar"]   = 1,
    ["Growl"]               = 1,
    ["Hibernate"]           = 8,
    ["Soothe Animal"]       = 8,
    ["Bash"]                = 1,
    ["Cyclone"]             = 8,
    -- Paladin
    ["Hammer of Justice"]   = 2,
    ["Repentance"]          = 2,
    ["Turn Evil"]           = 2,
    ["Turn Undead"]         = 2,
    -- Priest
    ["Psychic Scream"]      = 32,
    ["Mind Soothe"]         = 2,
    ["Shackle Undead"]      = 2,
    ["Silence"]             = 32,
    -- Mage
    ["Polymorph"]           = 64,
    ["Counterspell"]        = 64,
    ["Slow"]                = 64,
    -- Warlock
    ["Curse of the Elements"] = 32,
    ["Curse of Elements"]     = 32,
    ["Curse of Recklessness"] = 32,
    ["Curse of Weakness"]     = 32,
    ["Curse of Tongues"]      = 32,
    ["Curse of Shadow"]       = 32,
    ["Curse of Exhaustion"]   = 32,
    ["Fear"]                  = 32,
    ["Howl of Terror"]        = 32,
    ["Banish"]                = 32,
    -- Shaman / Racials
    ["Purge"]               = 8,
    ["Wind Shear"]          = 8,
    ["Hex"]                 = 8,
    ["War Stomp"]           = 1,
}
SpellCatalogClass.HARMFUL_NON_DAMAGING_SPELLS = HARMFUL_NON_DAMAGING_SPELLS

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

function SpellCatalogClass:Init()
    self.spellDotDescCache  = {}
    self.spellManaCostCache = {} -- [spellID | spellName] = { baseCost = N, costPerSec = M }
    self.spellHealDescCache = {} -- [spellID] = { directAvg = N, tickAvg = M } | false
end

local POWER_TYPE_MANA = (Enum and Enum.PowerType and Enum.PowerType.Mana) or 0

function SpellCatalogClass:GetSpellManaCost(spellID, spellName)
    local sid = ns.SafeNumber(spellID)
    local cleanName = spellName and (CleanSpellName(spellName) or spellName) or nil
    local cacheKey = sid or cleanName
    if not cacheKey then
        return 0, 0
    end

    local queryArg = sid or cleanName
    local costs = nil
    if C_Spell and C_Spell.GetSpellPowerCost then
        local ok, res = pcall(C_Spell.GetSpellPowerCost, queryArg)
        if ok and not ns.IsSecret(res) and type(res) == "table" then
            costs = res
        end
    elseif GetSpellPowerCost then
        local ok, res = pcall(GetSpellPowerCost, queryArg)
        if ok and not ns.IsSecret(res) and type(res) == "table" then
            costs = res
        end
    end

    if costs then
        local baseCost = 0
        local costPerSec = 0
        local sawSecret = false
        for i = 1, #costs do
            local info = costs[i]
            if ns.IsSecret(info) then
                sawSecret = true
                break
            elseif type(info) == "table" then
                if ns.IsSecret(info.type) or ns.IsSecret(info.cost) or ns.IsSecret(info.minCost) or ns.IsSecret(info.costPerSec) then
                    sawSecret = true
                    break
                end
                local pType = ns.SafeNumber(info.type)
                local pName = ns.SafeString(info.name)
                if pType == POWER_TYPE_MANA or pName == "MANA" then
                    local c = ns.SafeNumber(info.cost) or 0
                    local mc = ns.SafeNumber(info.minCost) or 0
                    local cps = ns.SafeNumber(info.costPerSec) or 0
                    baseCost = baseCost + math.max(c, mc)
                    costPerSec = costPerSec + math.max(0, cps)
                end
            end
        end
        if not sawSecret then
            local entry = { baseCost = baseCost, costPerSec = costPerSec }
            self.spellManaCostCache[cacheKey] = entry
            if sid and cleanName and not self.spellManaCostCache[cleanName] then
                self.spellManaCostCache[cleanName] = entry
            end
            return baseCost, costPerSec
        end
    end

    local cached = self.spellManaCostCache[cacheKey] or (cleanName and self.spellManaCostCache[cleanName])
    if cached then
        return cached.baseCost or 0, cached.costPerSec or 0
    end
    return 0, 0
end

function SpellCatalogClass:GetTooltipHealAverages(spellID, spellName)
    local sid = ns.SafeNumber(spellID)
    if not sid then return nil end
    local cached = self.spellHealDescCache[sid]
    if cached ~= nil then
        return cached ~= false and cached or nil
    end
    if not C_Spell or not C_Spell.GetSpellDescription then
        return nil
    end
    local ok, rawDesc = pcall(C_Spell.GetSpellDescription, sid)
    local desc = ok and ns.SafeString(rawDesc) or nil
    if not desc or desc == "" then
        return nil
    end

    local clean = desc:gsub(",", "")
    local low = clean:lower()
    local _, hMeta = self:ClassifyHeal(spellName, sid)

    local directAvg = nil
    local loStr, hiStr = low:match("heals? .-for (%d+) to (%d+)")
    if loStr and hiStr then
        directAvg = (tonumber(loStr) + tonumber(hiStr)) * 0.5
    else
        local flatStr = low:match("heals? .-for (%d+)")
        if flatStr and not low:find("for " .. flatStr .. ".-over %d+") then
            directAvg = tonumber(flatStr)
        end
    end

    local tickAvg = nil
    local hotTotStr, hotDurStr = low:match("(%d+)[^%.]-over (%d+)%s*sec")
    if hotTotStr and hotDurStr then
        local hotTot = tonumber(hotTotStr)
        local hotDur = tonumber(hotDurStr)
        local period = (hMeta and hMeta.period) or 3.0
        local nTicks = math.max(1, math.floor((hotDur / math.max(0.5, period)) + 0.5))
        tickAvg = hotTot / nTicks
    elseif hMeta and hMeta.isHoT and not hMeta.hasDirectHit and directAvg then
        tickAvg = directAvg
        directAvg = nil
    end

    if not directAvg and not tickAvg then
        self.spellHealDescCache[sid] = false
        return nil
    end
    local parsed = { directAvg = directAvg, tickAvg = tickAvg }
    self.spellHealDescCache[sid] = parsed
    return parsed
end

-- Physical-delivered non-damaging shots/strikes that CAN be dodged/blocked/missed (unlike pure spell marks)
local PHYSICAL_NON_DAMAGING_ABILITIES = {
    ["Concussive Shot"]    = "RANGED",
    ["Scorpid Sting"]      = "RANGED",
    ["Viper Sting"]        = "RANGED",
    ["Tranquilizing Shot"] = "RANGED",
    ["Sunder Armor"]       = "MELEE",
    ["Disarm"]             = "MELEE",
    ["Pummel"]             = "MELEE",
    ["Expose Armor"]       = "MELEE",
    ["Cheap Shot"]         = "MELEE",
    ["Kidney Shot"]        = "MELEE",
    ["Gouge"]              = "MELEE",
    ["Kick"]               = "MELEE",
    ["Bash"]               = "MELEE",
}

function SpellCatalogClass:IsAutoAttackName(spellName)
    if not spellName then return false end
    return MELEE_AUTO[spellName] == true or RANGED_AUTO[spellName] == true or spellName == "Pet" or spellName == "Pet: Attack"
end

function SpellCatalogClass:IsRangedAbility(spellName)
    if not spellName then return false end
    local clean = CleanSpellName(spellName) or spellName
    return RANGED_ABILITIES[clean] ~= nil
        or RANGED_AUTO[clean] == true
        or PHYSICAL_NON_DAMAGING_ABILITIES[clean] == "RANGED"
end

function SpellCatalogClass:IsPhysicalDeliveredAbility(spellName)
    if not spellName then return false end
    local clean = CleanSpellName(spellName) or spellName
    return MELEE_ABILITIES[clean] ~= nil
        or RANGED_ABILITIES[clean] ~= nil
        or MELEE_AUTO[clean] == true
        or RANGED_AUTO[clean] == true
        or PHYSICAL_NON_DAMAGING_ABILITIES[clean] ~= nil
end

function SpellCatalogClass:GetHarmfulNonDamagingSchool(spellName)
    if not spellName then return nil end
    local clean = CleanSpellName(spellName) or spellName
    return HARMFUL_NON_DAMAGING_SPELLS[spellName] or HARMFUL_NON_DAMAGING_SPELLS[clean]
end

function SpellCatalogClass:IsAoEDirectSpell(spellName)
    if not spellName then return false end
    local clean = CleanSpellName(spellName) or spellName
    return AOE_DIRECT_SPELLS[spellName] == true or AOE_DIRECT_SPELLS[clean] == true
end

function SpellCatalogClass:ClassifyHeal(spellName, _)
    if not spellName then return false, nil end
    local clean = CleanSpellName(spellName) or spellName
    local meta = HEAL_SPELL_META[spellName] or HEAL_SPELL_META[clean]
    if meta then
        return true, meta
    end
    for i = 1, #HEAL_NAME_PATTERNS do
        local pat = HEAL_NAME_PATTERNS[i]
        if spellName:find(pat[1], 1, true) then
            return true, pat[2]
        end
    end
    return false, nil
end

function SpellCatalogClass:GetDotMeta(spellName)
    if not spellName then return nil end
    local clean = CleanSpellName(spellName)
    if DOT_SPELL_META[spellName] then return DOT_SPELL_META[spellName] end
    if clean and DOT_SPELL_META[clean] then return DOT_SPELL_META[clean] end
    for i = 1, #DOT_NAME_PATTERNS do
        local pat = DOT_NAME_PATTERNS[i]
        if spellName:find(pat[1], 1, true) then
            return pat[2]
        end
    end
    return nil
end

function SpellCatalogClass:GetKnownSchool(spellName)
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

function SpellCatalogClass:ClassifyDamageBucket(canonName, school, isPeriodic, via)
    if MELEE_AUTO[canonName] then return "meleeAuto" end
    if RANGED_AUTO[canonName] then return "rangedAuto" end
    if TRAP_SPELLS[canonName] then return "rangedTrap" end
    if RANGED_ABILITIES[canonName] then return "rangedAbility" end
    if MELEE_ABILITIES[canonName] then return "meleeAbility" end
    if via == "reflect_buff" or REFLECT_BUFF_NAMES[canonName] then
        return "reflectMagic"
    end
    if via == "onhit_buff" or ONHIT_MAGIC_PROCS[canonName] then
        return "meleeOnHitMagic"
    end
    if (school or 1) > 1 then
        local dotMeta = self:GetDotMeta(canonName)
        if isPeriodic or (dotMeta and (not dotMeta.isChannel) and (not dotMeta.hasDirectHit)) then
            return "periodicSpell"
        end
        return "castSpell"
    end
    return "meleeAbility"
end

function SpellCatalogClass:IsNonDamaging(name)
    if not name then return true end
    if NON_DAMAGING_SPELLS[name] then return true end
    if name:find("^Blessing of ") or name:find("^Greater Blessing of ") then return true end
    if name:find("^Seal of ") or name:find(" Aura$") or name:find("^Aspect of ") then return true end
    if name:find("^Track ") or name:find("^Find ") or name:find("^Sense ") then return true end
    if name:find(" Stance$") or name:find(" Form$") or name:find(" Presence$") then return true end
    if name:find(" Armor$") or name:find(" Shout$") then return true end
    if name:find(" Totem$") and not (name:find("Searing", 1, true) or name:find("Magma", 1, true) or name:find("Fire Nova", 1, true)) then
        return true
    end
    return false
end

function SpellCatalogClass:InferDotMetaFromDescription(spellID)
    local sid = ns.SafeNumber(spellID)
    if not sid then return nil end
    local cached = self.spellDotDescCache[sid]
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
        self.spellDotDescCache[sid] = false
        return nil
    end

    local school = nil
    for i = 1, #DESC_SCHOOL_KEYWORDS do
        local kw = DESC_SCHOOL_KEYWORDS[i]
        if low:find(kw[1], 1, true) then
            school = kw[2]
            break
        end
    end
    if not school then
        self.spellDotDescCache[sid] = false
        return nil
    end

    local dur = tonumber(low:match("over (%d+)%s*sec")) or 18
    local period = tonumber(low:match("every (%d+)%s*sec")) or 3.0
    local meta = {
        school = school,
        period = math.max(1.0, math.min(6.0, period)),
        duration = math.max(6, math.min(60, dur + 2)),
    }
    self.spellDotDescCache[sid] = meta
    return meta
end

function SpellCatalogClass:ClassifyDot(spellName, spellID)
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

function SpellCatalogClass:GetTimelineMeta(spellName)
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

function SpellCatalogClass:IsPetDamageSpell(sp, spellName)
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

ns.SpellCatalog = SpellCatalogClass:New()
