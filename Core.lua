local ADDON, ns = ...

-- Named engine constants shared across modules
ns.SPELL_AUTO_ATTACK  = 6603
ns.SPELL_AUTO_SHOT    = 75
ns.SUMMARY_NO_TIMEOUT = 61
ns.METER_NO_AUTOHIDE  = 185
ns.SOUND_PROC_READY   = 8959
ns.BUFF_COLOR         = { 1.00, 0.78, 0.30, 1.00 }

-- Built-in WoW fonts (always available, zero external dependencies)
ns.FONTS = {
    { key = "friz",     label = "Friz Quadrata", path = "Fonts\\FRIZQT__.TTF" },
    { key = "arialn",   label = "Arial Narrow",  path = "Fonts\\ARIALN.TTF" },
    { key = "skurri",   label = "Skurri",        path = "Fonts\\SKURRI.TTF" },
    { key = "morpheus", label = "Morpheus",      path = "Fonts\\MORPHEUS.TTF" },
}

ns.OUTLINES = {
    { key = "NONE",         label = "None",  flag = "" },
    { key = "OUTLINE",      label = "Thin",  flag = "OUTLINE" },
    { key = "THICKOUTLINE", label = "Thick", flag = "THICKOUTLINE" },
}

ns.THEME_OPTIONS = {
    { value = "DARK",     label = "Modern Dark" },
    { value = "BLIZZARD", label = "Blizzard" },
}

ns.TIMELINE_THRESHOLD_OPTIONS = {
    { value = "SELF",         label = "Just me" },
    { value = "5",            label = "<= 5 players" },
    { value = "10",           label = "<= 10 players" },
    { value = "20",           label = "<= 20 players" },
    { value = "40_INSTANCED", label = "<= 40 (Raids, no world)" },
    { value = "ALL",          label = "No threshold" },
}

ns.COOLDOWN_SOURCE_OPTIONS = {
    { value = "AUTO",          label = "Cooldown Mgr (or All)" },
    { value = "CDM_ALL",       label = "Cooldown Mgr: All" },
    { value = "CDM_ESSENTIAL", label = "Cooldown Mgr: Essential" },
    { value = "ALL",           label = "All Cast Abilities" },
}

-- Damage school colors & labels (WoW standard masks)
ns.SCHOOL_COLORS = {
    [1]  = { 1.00, 1.00, 1.00 }, -- Physical
    [2]  = { 1.00, 0.90, 0.50 }, -- Holy
    [4]  = { 1.00, 0.45, 0.15 }, -- Fire
    [8]  = { 0.35, 0.95, 0.35 }, -- Nature
    [16] = { 0.40, 0.82, 1.00 }, -- Frost
    [32] = { 0.68, 0.45, 1.00 }, -- Shadow
    [64] = { 1.00, 0.55, 0.95 }, -- Arcane
}

ns.SCHOOL_NAMES = {
    [1]  = "Physical",
    [2]  = "Holy",
    [4]  = "Fire",
    [8]  = "Nature",
    [16] = "Frost",
    [32] = "Shadow",
    [64] = "Arcane",
}

local MULTI_SCHOOL_PRIORITY = { 4, 16, 8, 32, 64, 2 }

ns.DEFAULTS = {
    -- Global per-feature load toggles (seeded dynamically via ns.RegisterFeature)
    features = {},

    -- Behavior
    hideBlizzardDamage = true,
    savedBlizzardFCTCVars = {},
    showMisses = true,
    showHealing = true,         -- show outgoing self, pet, and party heals in the Damage Feed
    showProcIcons = true,
    damageSourceStyle = "ICON", -- "OFF", "ICON", or "TEXT"
    showDamageFeed = true,
    showDotFeed = true,
    showCooldownFeed = true,
    feedShowManaCost = false,   -- show (-145 MP) mana cost tag on mana-spending hits/heals in live feed
    dotShowManaCost = false,    -- show (-145 MP) mana cost tag on mana-spending DoTs in live DoT feed
    showManaEfficiency = true,  -- show mana efficiency & overhealing in post-combat Summary & Timeline
    manaEfficiencyMode = "COST_PER_OUTPUT", -- "COST_PER_OUTPUT" (MP/Dmg, MP/HP) or "OUTPUT_PER_MANA" (Dmg/MP, HP/MP)
    dotHoldTime = 6.5,          -- seconds after last tick before fading out
    showBuffImpact = true,      -- estimate buff damage contributions in summaries & timelines
    showMinimapButton = true,
    minimapAngle = 235,
    uiTheme = "DARK",           -- "DARK" (Modern Dark) or "BLIZZARD"
    filterPetHits = false,      -- hide detected pet hits instead of showing pet icon as source
    colorBySchool = true,
    playProcSound = false,
    debug = false,

    -- Live Damage Meter & Saved Combat History
    showDamageMeter = true,
    meterMinimized = false,
    meterOpacity = 1.0,
    meterResetOnInstance = true,
    meterResetEachCombat = true,
    meterInstanceSegment = "OVERALL",        -- remembered dropdown choice ("OVERALL" or "CURRENT") inside instances
    meterWorldSegment = "OVERALL",           -- remembered dropdown choice when meterResetEachCombat is disabled
    meterTimelineThreshold = "40_INSTANCED", -- "SELF", "5", "10", "20", "40_INSTANCED", or "ALL"
    meterAutoHideSeconds = 60,               -- seconds out of combat in open world before auto-minimizing (185 = Never)
    meterPoint = "BOTTOMLEFT",
    meterRelPoint = "BOTTOMLEFT",
    meterX = 14,
    meterY = 14,
    meterWidth = 256,
    meterHeight = 182,

    -- Damage Feed Position & Layout (borderless container)
    point = "CENTER",
    relativePoint = "CENTER",
    x = 220,
    y = 40,
    width = 220,
    height = 220,
    bgAlpha = 0, -- 0 = completely transparent & borderless
    bgStyle = "GRADIENT", -- "SOLID", "GRADIENT", or "ROW_GRADIENT"

    -- Independent DoT Feed Position & Layout
    dotPoint = "CENTER",
    dotRelPoint = "CENTER",
    dotX = 405,
    dotY = 70,
    dotWidth = 176,
    dotHeight = 180,
    dotBgAlpha = 0,
    dotBgStyle = "GRADIENT", -- "SOLID", "GRADIENT", or "ROW_GRADIENT"
    dotDirection = "UP",   -- "UP" or "DOWN"
    dotAlign = "LEFT",     -- "LEFT", "CENTER", "RIGHT"

    -- Independent Combat Summary Popup Position & Layout
    summaryPoint = "CENTER",
    summaryRelPoint = "CENTER",
    summaryX = 405,
    summaryY = -55,
    summaryWidth = 228,
    summaryFontSize = 13,
    summaryOpacity = 1.0,
    summaryBgAlpha = 0.72,
    summaryHoldTime = 8.0,      -- seconds to display post-combat popup (61 = No timeout)
    summaryMaxAbilities = 8,
    summaryShowHealing = true,
    summaryShowProcs = true,
    summaryShowBuffs = true,
    summaryClickTimeline = true,
    summaryBeeAnim = true,
    timelineViewMode = "TRACKS", -- "TRACKS" (ability rows) or "DPS" (DPS line graph)

    -- Independent Cooldown Ready Feed Position & Behavior
    cdFeedSource = "AUTO",   -- "AUTO", "CDM_ALL", "CDM_ESSENTIAL", or "ALL"
    cdMinDuration = 3,       -- minimum ability cooldown (seconds) to announce
    cdShowUpcoming = true,   -- pre-show abilities about to come off cooldown below the feed
    cdUpcomingLeadTime = 5,  -- seconds before ready to enter the upcoming queue
    cdCombatOnly = false,
    cdShowIcons = true,
    cdPlaySound = false,
    cdPoint = "CENTER",
    cdRelPoint = "CENTER",
    cdX = 0,
    cdY = 145,
    cdWidth = 260,
    cdHeight = 150,
    cdFontSize = 16,
    cdDirection = "UP",      -- "UP" or "DOWN"
    cdAlign = "CENTER",      -- "LEFT", "CENTER", "RIGHT"
    cdScrollSpeed = 44,      -- pixels per second
    cdFadeTime = 0.60,       -- fade-out seconds near end of travel
    cdBgAlpha = 0,
    cdBgStyle = "GRADIENT",  -- "SOLID", "GRADIENT", or "ROW_GRADIENT"

    -- Scroll Motion
    direction = "UP",      -- "UP" or "DOWN"
    align = "LEFT",        -- "LEFT", "CENTER", "RIGHT"
    scrollSpeed = 48,      -- pixels per second
    fadeTime = 0.55,       -- fade-out seconds near end of travel
    lineSpacing = 4,       -- minimum pixel gap between entries
    maxEntries = 18,

    -- Typography
    font = "friz",
    fontSize = 18,
    critScale = 1.25,
    procScale = 1.15,
    outline = "OUTLINE",
    shadow = true,

    -- Colors { r, g, b }
    colors = {
        damage   = { 1.00, 0.96, 0.85 },
        crit     = { 1.00, 0.72, 0.18 },
        proc     = { 0.25, 0.92, 0.85 },
        dot      = { 0.72, 0.95, 0.45 },
        heal     = { 0.30, 0.94, 0.45 },
        miss     = { 0.65, 0.68, 0.72 },
        cooldown = { 0.45, 0.85, 1.00 },
    },
}

--------------------------------------------------------------------------------
-- Secret-value & Forever (16001) safety helpers
-- Always check `issecretvalue` BEFORE any `== nil` or boolean test in Lua!
--------------------------------------------------------------------------------
local issecret = (type(issecretvalue) == "function") and issecretvalue or nil
local issecrettbl = (type(issecrettable) == "function") and issecrettable or nil

function ns.IsSecret(value)
    if issecret then
        local ok, res = pcall(issecret, value)
        if ok and res == true then return true end
    end
    if issecrettbl and type(value) == "table" then
        local ok, res = pcall(issecrettbl, value)
        if ok and res == true then return true end
    end
    return false
end

function ns.SafeString(value)
    if ns.IsSecret(value) or value == nil then return nil end
    if type(value) == "string" then return value end
    return tostring(value)
end

function ns.SafeNumber(value)
    if ns.IsSecret(value) or value == nil then return nil end
    if type(value) == "number" then return value end
    return tonumber(value)
end

function ns.SafeBool(value)
    if ns.IsSecret(value) or value == nil then return false end
    return value == true
end

function ns.IsInCombatLockdown()
    if InCombatLockdown then
        local ok, locked = pcall(InCombatLockdown)
        if ok and ns.SafeBool(locked) then return true end
    end
    return false
end

function ns.IsPlayerAffectingCombat()
    if UnitAffectingCombat then
        local ok, fighting = pcall(UnitAffectingCombat, "player")
        if ok and ns.SafeBool(fighting) then return true end
    end
    return false
end

-- Pre-register static top-level dialog names out of combat at file load so lazy
-- window creation during combat never mutates or taints global UISpecialFrames.
local function RegisterSpecialFrameSafe(frameName)
    if ns.IsInCombatLockdown() or type(UISpecialFrames) ~= "table" then return end
    for i = 1, #UISpecialFrames do
        if UISpecialFrames[i] == frameName then return end
    end
    table.insert(UISpecialFrames, frameName)
end
RegisterSpecialFrameSafe("CombeeOptions")
RegisterSpecialFrameSafe("CombeeTimeline")

--------------------------------------------------------------------------------
-- Lightweight Lua 5.1 OOP Class & Single-Inheritance Metatable Builder
--------------------------------------------------------------------------------
function ns.Class(className, baseClass)
    local cls = {}
    cls.__index = cls
    cls.__name = className
    cls.super = baseClass
    if baseClass then
        setmetatable(cls, { __index = baseClass })
    end

    function cls:New(...)
        local obj = setmetatable({}, self)
        if obj.Init then
            obj:Init(...)
        end
        return obj
    end

    function cls:Subclass(subName)
        return ns.Class(subName, self)
    end

    function cls:IsA(target)
        if target == nil then return false end
        local cur = (rawget(self, "__index") == self) and self or getmetatable(self)
        if type(target) == "string" then
            if self.kind == target then return true end
            while cur do
                if cur.__name == target or rawget(cur, "kind") == target then
                    return true
                end
                cur = cur.super
            end
            return false
        end
        while cur do
            if cur == target then return true end
            cur = cur.super
        end
        return false
    end

    return cls
end

--------------------------------------------------------------------------------
-- Shared math, formatting, sorting, entry-merging, spell-alias & unit helpers
--------------------------------------------------------------------------------
function ns.Clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

function ns.RoundTenth(n)
    local num = ns.SafeNumber(n)
    if not num or num <= 0 then return 0 end
    return math.floor(num * 10 + 0.5) / 10
end

function ns.FormatNumber(n)
    local num = ns.SafeNumber(n)
    if not num then return nil end
    local rounded = math.floor(num + 0.5)
    if rounded >= 1000 then
        local s = tostring(rounded)
        return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
    end
    return tostring(rounded)
end

function ns.FormatCompactNumber(n)
    local num = ns.SafeNumber(n)
    if not num then return nil end
    if num >= 1000000 then
        return string.format("%.2fM", num / 1000000)
    elseif num >= 10000 then
        return string.format("%.1fk", num / 1000)
    end
    return tostring(math.floor(num + 0.5))
end

function ns.FormatIconTag(icon, size)
    local clean = ns.SafeNumber(icon) or ns.SafeString(icon)
    if not clean then return "" end
    local sz = size or 12
    return string.format("|T%s:%d:%d:0:0:64:64:5:59:5:59|t ", tostring(clean), sz, sz)
end

ns.MANA_EFFICIENCY_MODE_OPTIONS = {
    { value = "COST_PER_OUTPUT", label = "Mana Cost (MP/Dmg, MP/HP)" },
    { value = "OUTPUT_PER_MANA", label = "Output per Mana (Dmg/MP, HP/MP)" },
}

ns.FEED_BG_STYLE_OPTIONS = {
    { value = "GRADIENT",     label = "Soft Gradient" },
    { value = "ROW_GRADIENT", label = "Row Gradient" },
    { value = "SOLID",        label = "Solid Box" },
}

function ns.FormatManaEfficiency(outputAmount, manaSpent, isHeal, compact)
    local outVal = ns.SafeNumber(outputAmount) or 0
    local manaVal = ns.SafeNumber(manaSpent) or 0
    if outVal <= 0 or manaVal <= 0 then
        return nil
    end
    local mode = (ns.db and ns.db.manaEfficiencyMode) or "COST_PER_OUTPUT"
    local unitLbl = isHeal and "HP" or "Dmg"
    if mode == "OUTPUT_PER_MANA" then
        local ratio = outVal / manaVal
        local fmt = (ratio >= 10) and "%.1f" or "%.2f"
        if compact then
            return string.format(fmt .. "/MP", ratio)
        end
        return string.format(fmt .. " %s/MP", ratio, unitLbl)
    else
        local ratio = manaVal / outVal
        local fmt = (ratio >= 10) and "%.1f" or "%.2f"
        if compact then
            return string.format(fmt .. " MP/%s", ratio, isHeal and "h" or "d")
        end
        return string.format(fmt .. " MP/%s", ratio, unitLbl)
    end
end

function ns.ColorToHex(col)
    if type(col) ~= "table" then return "|cffffffff" end
    local r = ns.Clamp(math.floor((col[1] or 1) * 255 + 0.5), 0, 255)
    local g = ns.Clamp(math.floor((col[2] or 1) * 255 + 0.5), 0, 255)
    local b = ns.Clamp(math.floor((col[3] or 1) * 255 + 0.5), 0, 255)
    return string.format("|cff%02x%02x%02x", r, g, b)
end

function ns.FormatDuration(seconds)
    local s = math.max(0, math.floor((ns.SafeNumber(seconds) or 0) + 0.5))
    return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

function ns.SortByTotalDesc(a, b)
    if a.total ~= b.total then
        return (a.total or 0) > (b.total or 0)
    end
    return (a.name or "") < (b.name or "")
end

function ns.SortByCountDesc(a, b)
    if a.count ~= b.count then
        return (a.count or 0) > (b.count or 0)
    end
    return (a.name or "") < (b.name or "")
end

function ns.MergeProcEntries(...)
    local acc = {}
    local nLists = select("#", ...)
    for idx = 1, nLists do
        local list = select(idx, ...)
        if type(list) == "table" then
            for i = 1, #list do
                local p = list[i]
                local name = p and ns.SafeString(p.name)
                local count = p and ns.SafeNumber(p.count) or 0
                if name and count > 0 then
                    local icon = ns.SafeNumber(p.icon) or ns.SafeString(p.icon)
                    local cur = acc[name]
                    if not cur then
                        acc[name] = { name = name, icon = icon, count = math.floor(count + 0.5) }
                    else
                        cur.count = cur.count + math.floor(count + 0.5)
                        if not cur.icon and icon then cur.icon = icon end
                    end
                end
            end
        end
    end
    local out = {}
    for _, entry in pairs(acc) do
        out[#out + 1] = entry
    end
    table.sort(out, ns.SortByCountDesc)
    return out
end

function ns.MergeBuffEntries(capTotal, ...)
    local cap = ns.SafeNumber(capTotal)
    local acc = {}
    local nLists = select("#", ...)
    for idx = 1, nLists do
        local list = select(idx, ...)
        if type(list) == "table" then
            for i = 1, #list do
                local b = list[i]
                local name = b and ns.SafeString(b.name)
                local total = b and ns.SafeNumber(b.total) or 0
                if name and total > 0 then
                    local icon = ns.SafeNumber(b.icon) or ns.SafeString(b.icon)
                    local cur = acc[name]
                    if not cur then
                        acc[name] = { name = name, icon = icon, total = math.floor(total + 0.5) }
                    else
                        cur.total = cur.total + math.floor(total + 0.5)
                        if not cur.icon and icon then cur.icon = icon end
                    end
                end
            end
        end
    end
    local out = {}
    for _, entry in pairs(acc) do
        if cap and cap > 0 then
            if entry.total > cap then entry.total = math.floor(cap + 0.5) end
            entry.pct = (entry.total / cap) * 100
        end
        out[#out + 1] = entry
    end
    table.sort(out, ns.SortByTotalDesc)
    return out
end

local FALLBACK_CLASS_COLOR = { 0.52, 0.58, 0.66 }

function ns.GetClassColor(classFile)
    local cf = ns.SafeString(classFile)
    if cf then
        if C_ClassColor and C_ClassColor.GetClassColor then
            local ok, c = pcall(C_ClassColor.GetClassColor, cf)
            if ok and not ns.IsSecret(c) and c then
                local r, g, b = ns.SafeNumber(c.r), ns.SafeNumber(c.g), ns.SafeNumber(c.b)
                if r and g and b then return r, g, b end
            end
        end
        if RAID_CLASS_COLORS and RAID_CLASS_COLORS[cf] then
            local c = RAID_CLASS_COLORS[cf]
            return c.r or 0.52, c.g or 0.58, c.b or 0.66
        end
    end
    return FALLBACK_CLASS_COLOR[1], FALLBACK_CLASS_COLOR[2], FALLBACK_CLASS_COLOR[3]
end

function ns.ShortPlayerName(name)
    local s = ns.SafeString(name)
    if not s or s == "" then return nil end
    if Ambiguate then
        local ok, amb = pcall(Ambiguate, s, "short")
        local clean = ok and ns.SafeString(amb) or nil
        if clean and clean ~= "" then return clean end
    end
    return (s:match("^([^%-]+)")) or s
end

local SPELL_DISPLAY_ALIASES = {
    ["Flametongue Attack"]   = "Flametongue Weapon",
    ["Frostbrand Attack"]    = "Frostbrand Weapon",
    ["Windfury Attack"]      = "Windfury Weapon",
    ["Stormstrike Off-Hand"] = "Stormstrike",
    ["Searing Bolt"]         = "Searing Totem",
}

function ns.CleanSpellName(name)
    local s = ns.SafeString(name)
    if not s then return nil end
    s = s:gsub("%s+Effect$", "")
    return SPELL_DISPLAY_ALIASES[s] or s
end

-- Canonical name used to match live combat events against C_DamageMeter totals
function ns.CanonicalSpellName(name)
    local s = ns.CleanSpellName(name)
    if not s then return "Melee" end
    if s == "Main Hand" or s == "Off Hand" then
        return "Melee"
    end
    if s:find("^Judgement of ") then
        return "Judgement"
    end
    return s
end

function ns.SafeUnitName(unit)
    if not unit or not UnitName then return nil end
    local ok, name = pcall(UnitName, unit)
    if not ok then return nil end
    return ns.SafeString(name)
end

function ns.IsUnitHostile(unit)
    if not unit or not UnitExists then return false end
    local okE, exists = pcall(UnitExists, unit)
    if not okE or not ns.SafeBool(exists) then return false end
    if UnitCanAttack then
        local okA, canAttack = pcall(UnitCanAttack, "player", unit)
        if okA and not ns.IsSecret(canAttack) then
            return canAttack == true
        end
    end
    return true
end

function ns.IsUnitLiveHostile(unit)
    if not ns.IsUnitHostile(unit) then return false end
    if UnitIsDeadOrGhost then
        local okD, dead = pcall(UnitIsDeadOrGhost, unit)
        if okD and ns.SafeBool(dead) then return false end
    end
    return true
end

function ns.GetActiveEnemyUnit()
    if ns.IsUnitLiveHostile("target") then return "target" end
    if ns.IsUnitLiveHostile("softenemy") then return "softenemy" end
    if ns.IsUnitHostile("target") then return "target" end
    if ns.IsUnitHostile("softenemy") then return "softenemy" end
    return nil
end

--------------------------------------------------------------------------------
-- Shared UI & Event primitives
--------------------------------------------------------------------------------
function ns.SafeRegister(f, event)
    if f then pcall(f.RegisterEvent, f, event) end
end

function ns.SafeRegisterUnit(f, event, unit)
    if not f then return end
    local ok = pcall(f.RegisterUnitEvent, f, event, unit)
    if not ok then
        pcall(f.RegisterEvent, f, event)
    end
end

--------------------------------------------------------------------------------
-- Equipment, Spell & CVar safe lookups
--------------------------------------------------------------------------------
local function GetSafeInventoryTexture(slot, fallback)
    if GetInventoryItemTexture then
        local ok, tex = pcall(GetInventoryItemTexture, "player", slot)
        if ok and not ns.IsSecret(tex) and tex ~= nil then
            return tex
        end
    end
    return fallback
end

function ns.GetMainHandIcon()
    return GetSafeInventoryTexture(16, 135274) -- classic sword fallback
end

function ns.GetOffHandIcon()
    return GetSafeInventoryTexture(17, 135328) -- classic offhand dagger fallback
end

function ns.GetRangedIcon()
    return GetSafeInventoryTexture(18, 135498) -- classic bow fallback
end

function ns.GetEquippedItemName(slot)
    if GetInventoryItemLink then
        local ok, link = pcall(GetInventoryItemLink, "player", slot)
        local s = ok and ns.SafeString(link) or nil
        if s then
            local name = s:match("%[(.-)%]")
            if name then return name end
        end
    end
    return nil
end

function ns.GetPetIconSafe()
    if GetPetIcon then
        local ok, tex = pcall(GetPetIcon)
        if ok and not ns.IsSecret(tex) and tex ~= nil then
            return tex
        end
    end
    return 132161 -- classic beast paw fallback
end

function ns.IsHarmfulSpellSafe(spellID, spellName)
    local query = ns.SafeNumber(spellID) or ns.SafeString(spellName)
    if not query then return nil end
    if C_Spell and C_Spell.IsSpellHarmful then
        local ok, res = pcall(C_Spell.IsSpellHarmful, query)
        if ok and not ns.IsSecret(res) and res ~= nil then
            return res == true
        end
    end
    return nil
end

function ns.IsMountSpellSafe(spellID)
    local sid = ns.SafeNumber(spellID)
    if not sid then return false end
    if C_MountJournal and C_MountJournal.GetMountFromSpell then
        local ok, mountID = pcall(C_MountJournal.GetMountFromSpell, sid)
        if ok and not ns.IsSecret(mountID) and mountID ~= nil then
            return true
        end
    end
    return false
end

local spellInfoCache = {}     -- [numericSpellID] = { name, icon, spellID, castTime }
local spellNameInfoCache = {} -- [spellName]      = { name, icon, spellID, castTime }

function ns.GetSpellInfoSafe(spellIdentifier)
    if ns.IsSecret(spellIdentifier) or spellIdentifier == nil then
        return nil, nil, nil, nil
    end
    local idType = type(spellIdentifier)
    if idType == "number" then
        local cached = spellInfoCache[spellIdentifier]
        if cached then
            return cached[1], cached[2], cached[3], cached[4]
        end
    elseif idType == "string" then
        local cached = spellNameInfoCache[spellIdentifier]
        if cached then
            return cached[1], cached[2], cached[3], cached[4]
        end
    end

    local name, icon, spellID, castTime
    if C_Spell and C_Spell.GetSpellInfo then
        local ok, info = pcall(C_Spell.GetSpellInfo, spellIdentifier)
        if ok and not ns.IsSecret(info) and type(info) == "table" then
            name = ns.SafeString(info.name)
            icon = ns.SafeNumber(info.iconID)
            spellID = ns.SafeNumber(info.spellID)
            castTime = ns.SafeNumber(info.castTime)
        end
    elseif GetSpellInfo then
        local ok, n, _, ic, ct, _, _, sid = pcall(GetSpellInfo, spellIdentifier)
        if ok then
            name = ns.SafeString(n)
            icon = ns.SafeNumber(ic)
            spellID = ns.SafeNumber(sid)
            castTime = ns.SafeNumber(ct)
        end
    end

    if name and spellID then
        local entry = { name, icon, spellID, castTime }
        spellInfoCache[spellID] = entry
        if idType == "string" then
            spellNameInfoCache[spellIdentifier] = entry
        end
        spellNameInfoCache[name] = entry
    end
    return name, icon, spellID, castTime
end

function ns.GetCVarSafe(name)
    if C_CVar and C_CVar.GetCVar then
        local ok, val = pcall(C_CVar.GetCVar, name)
        if ok and not ns.IsSecret(val) then return val end
    elseif GetCVar then
        local ok, val = pcall(GetCVar, name)
        if ok and not ns.IsSecret(val) then return val end
    end
    return nil
end

function ns.SetCVarSafe(name, value)
    local valStr = tostring(value)
    if C_CVar and C_CVar.SetCVar then
        pcall(C_CVar.SetCVar, name, valStr)
    elseif SetCVar then
        pcall(SetCVar, name, valStr)
    end
end

function ns.GetFontPath()
    local key = ns.db and ns.db.font or "friz"
    for _, f in ipairs(ns.FONTS) do
        if f.key == key then
            return f.path
        end
    end
    return "Fonts\\FRIZQT__.TTF"
end

function ns.GetOutlineFlag()
    local key = ns.db and ns.db.outline or "OUTLINE"
    for _, o in ipairs(ns.OUTLINES) do
        if o.key == key then
            return o.flag
        end
    end
    return "OUTLINE"
end

function ns.GetSchoolColor(schoolMask)
    local defaultDmg = (ns.db and ns.db.colors and ns.db.colors.damage) or ns.DEFAULTS.colors.damage
    local mask = ns.SafeNumber(schoolMask)
    if not mask or mask <= 1 then
        return defaultDmg
    end
    if ns.SCHOOL_COLORS[mask] then
        return ns.SCHOOL_COLORS[mask]
    end
    if bit and bit.band then
        for _, flag in ipairs(MULTI_SCHOOL_PRIORITY) do
            if bit.band(mask, flag) ~= 0 then
                return ns.SCHOOL_COLORS[flag]
            end
        end
    end
    return defaultDmg
end

function ns.ResolveSchoolColor(schoolMask, fallback)
    local mask = ns.SafeNumber(schoolMask)
    if ns.db and ns.db.colorBySchool and mask and mask > 1 then
        return ns.GetSchoolColor(mask)
    end
    return fallback or ((ns.db and ns.db.colors and ns.db.colors.damage) or ns.DEFAULTS.colors.damage)
end

--------------------------------------------------------------------------------
-- SavedVariables deep-merge
--------------------------------------------------------------------------------
local function CopyDefaults(dst, src)
    if type(dst) ~= "table" then dst = {} end
    for k, v in pairs(src) do
        if type(v) == "table" then
            dst[k] = CopyDefaults(dst[k], v)
        elseif dst[k] == nil or type(dst[k]) ~= type(v) then
            dst[k] = v
        end
    end
    return dst
end

--------------------------------------------------------------------------------
-- Extensible Feature Registry & Zero-Footprint Module Loader
--------------------------------------------------------------------------------
local featureRegistry = {} -- [key] = spec
local featureOrder = {}    -- sorted array of specs
local serviceRegistry = {} -- [serviceKey] = { key, order, exports, onInit, onSetActive, onSettingsChanged }
local serviceOrder = {}    -- sorted array of service specs
local loadedFeatures = {}  -- [key] = true if initialized in current session
local loadedServices = {}  -- [serviceKey] = true if initialized in current session

local function SortRegistrySpecs(a, b)
    local oa, ob = a.order or 100, b.order or 100
    if oa ~= ob then return oa < ob end
    return (a.key or "") < (b.key or "")
end

function ns.UpsertOrderedRegistry(byKey, orderedList, spec)
    if type(spec) ~= "table" or type(spec.key) ~= "string" or spec.key == "" then
        return false
    end
    if not byKey[spec.key] then
        orderedList[#orderedList + 1] = spec
    else
        for i = 1, #orderedList do
            if orderedList[i].key == spec.key then
                orderedList[i] = spec
                break
            end
        end
    end
    byKey[spec.key] = spec
    table.sort(orderedList, SortRegistrySpecs)
    return true
end

function ns.RegisterService(spec)
    ns.UpsertOrderedRegistry(serviceRegistry, serviceOrder, spec)
end

function ns.RegisterFeature(spec)
    if type(spec) ~= "table" or type(spec.key) ~= "string" or spec.key == "" then
        return
    end
    ns.DEFAULTS.features[spec.key] = (spec.default ~= false)
    ns.UpsertOrderedRegistry(featureRegistry, featureOrder, spec)
end

function ns.GetFeatures()
    return featureOrder
end

function ns.GetFeatureForTab(tabKey)
    if not tabKey then return nil end
    for i = 1, #featureOrder do
        local spec = featureOrder[i]
        for _, tk in ipairs(spec.optionTabs or {}) do
            if tk == tabKey then
                return spec
            end
        end
    end
    return nil
end

function ns.IsFeatureEnabled(key)
    local spec = key and featureRegistry[key]
    local def = (not spec) or (spec.default ~= false)
    if not ns.db or type(ns.db.features) ~= "table" then
        return def
    end
    local val = ns.db.features[key]
    if val == nil then return def end
    return val == true
end

function ns.IsFeatureLoaded(key)
    return loadedFeatures[key] == true
end

function ns.IsFeatureActive(key)
    return loadedFeatures[key] == true and ns.IsFeatureEnabled(key)
end

-- Returns stateKey ("LOADED" | "PENDING_LOAD" | "PAUSED" | "UNLOADED"), enabled, loaded, active
function ns.GetFeatureState(key)
    local enabled = ns.IsFeatureEnabled(key)
    local loaded = ns.IsFeatureLoaded(key)
    if enabled and loaded then
        return "LOADED", true, true, true
    elseif enabled and not loaded then
        return "PENDING_LOAD", true, false, false
    elseif not enabled and loaded then
        return "PAUSED", false, true, false
    end
    return "UNLOADED", false, false, false
end

function ns.IsServiceActive(serviceKey)
    if not loadedServices[serviceKey] then return false end
    for i = 1, #featureOrder do
        local spec = featureOrder[i]
        if ns.IsFeatureActive(spec.key) then
            for _, svc in ipairs(spec.services or {}) do
                if svc == serviceKey then
                    return true
                end
            end
        end
    end
    return false
end

function ns.NeedsFeatureReload()
    for i = 1, #featureOrder do
        local k = featureOrder[i].key
        if ns.IsFeatureEnabled(k) ~= ns.IsFeatureLoaded(k) then
            return true
        end
    end
    return false
end

function ns.SetFeatureEnabled(key, enabled)
    if not ns.db or not featureRegistry[key] then return end
    ns.db.features = ns.db.features or {}
    local nextVal = enabled and true or false
    ns.db.features[key] = nextVal

    local spec = featureRegistry[key]
    if loadedFeatures[key] and spec.onSetActive then
        spec.onSetActive(nextVal)
    end
    for i = 1, #serviceOrder do
        local svc = serviceOrder[i]
        if loadedServices[svc.key] and svc.onSetActive then
            svc.onSetActive(ns.IsServiceActive(svc.key))
        end
    end
    if ns.Options and ns.Options.Refresh then
        ns.Options:Refresh()
    end
end

function ns.IsCombatActive()
    if ns.CombatController and ns.CombatController.eventsRegistered and ns.CombatController.IsInCombat then
        return ns.CombatController:IsInCombat()
    end
    return ns.IsPlayerAffectingCombat()
end

function ns.NotifySettingsChanged(kind)
    for i = 1, #featureOrder do
        local spec = featureOrder[i]
        if ns.IsFeatureActive(spec.key) and spec.onSettingsChanged then
            spec.onSettingsChanged(kind)
        end
    end
    for i = 1, #serviceOrder do
        local svc = serviceOrder[i]
        if ns.IsServiceActive(svc.key) and svc.onSettingsChanged then
            svc.onSettingsChanged(kind)
        end
    end
end

-- Single shared sample combat dataset consumed by Feed:RunTestBurst() and CombatSummary:RunTestPreview()
function ns.BuildSampleCombatPreview(seedTimelineIfEmpty)
    local function iconOr(name, fallback)
        local _, ic = ns.GetSpellInfoSafe(name)
        return ic or fallback
    end

    local icons = {
        mongoose = iconOr("Mongoose Bite", 132212),
        raptor   = iconOr("Raptor Strike", 132223),
        fiery    = iconOr("Fiery Weapon", 135818),
        crusader = iconOr("Holy Strength", 135940),
        serpent  = iconOr("Serpent Sting", 132204),
        immo     = iconOr("Immolation Trap", 135813),
        rapid    = iconOr("Rapid Fire", 132208),
        might    = iconOr("Blessing of Might", 135906),
        motw     = iconOr("Mark of the Wild", 136078),
        qs       = iconOr("Quick Strikes", 132111),
        melee    = ns.GetMainHandIcon(),
        offhand  = ns.GetOffHandIcon(),
        pet      = ns.GetPetIconSafe(),
        thrash   = 135328,
    }

    local showPets = not (ns.db and ns.db.filterPetHits)
    local previewTotal = showPets and 1440 or 1354

    local summaryEntries = {
        { name = "Serpent Sting",   icon = icons.serpent,  total = 393, school = 8, manaSpent = 145 },
        { name = "Mongoose Bite",   icon = icons.mongoose, total = 312, school = 1, manaSpent = 70  },
        { name = "Melee",           icon = icons.melee,    total = 252, school = 1, manaSpent = 0   },
        { name = "Raptor Strike",   icon = icons.raptor,   total = 247, school = 1, manaSpent = 110 },
        { name = "Immolation Trap", icon = icons.immo,     total = 108, school = 4, manaSpent = 160 },
    }
    if showPets then
        summaryEntries[#summaryEntries + 1] = { name = "Pet: Claw", icon = icons.pet, total = 86, school = 1, manaSpent = 0 }
    end
    summaryEntries[#summaryEntries + 1] = { name = "Fiery Weapon", icon = icons.fiery, total = 42, school = 4, manaSpent = 0 }

    local healEntries = {
        { name = "Mend Pet",             icon = icons.pet, total = 372, manaSpent = 240, overheal = 124, rawTotal = 496, overhealPct = 25.0, wastedMana = 60 },
        { name = "Major Healing Potion", icon = 134834,    total = 215, manaSpent = 0,   overheal = 35,  rawTotal = 250, overhealPct = 14.0, wastedMana = 0  },
    }
    local healTotal = 587
    local manaStats = {
        dmgManaTotal    = 485,
        healManaTotal   = 240,
        totalManaSpent  = 725,
        overhealTotal   = 159,
        wastedManaTotal = 60,
    }
    local procEntries = {
        { name = "Thrash",        icon = icons.thrash,   count = 2 },
        { name = "Quick Strikes", icon = icons.qs,       count = 2 },
        { name = "Mongoose Bite", icon = icons.mongoose, count = 1 },
        { name = "Holy Strength", icon = icons.crusader, count = 1 },
    }
    local buffEntries = {
        { name = "Rapid Fire",        icon = icons.rapid, total = 218 },
        { name = "Blessing of Might", icon = icons.might, total = 142 },
        { name = "Quick Strikes",     icon = icons.qs,    total = 95  },
        { name = "Mark of the Wild",  icon = icons.motw,  total = 64  },
    }

    if seedTimelineIfEmpty and ns.TimelineBuilder and ns.TimelineBuilder.GetLastSnapshot and not ns.TimelineBuilder:GetLastSnapshot() then
        local dmgTracks = {
            {
                name = "Serpent Sting", icon = icons.serpent, total = 393, school = 8, manaSpent = 145,
                hits = {
                    { t = 3.0, damage = 131, isCrit = false, targetType = "Beast" },
                    { t = 6.0, damage = 131, isCrit = false, targetType = "Beast" },
                    { t = 9.0, damage = 131, isCrit = false, targetType = "Beast" },
                },
            },
            {
                name = "Mongoose Bite", icon = icons.mongoose, total = 312, school = 1, manaSpent = 70,
                hits = {
                    { t = 5.4, damage = 104, isCrit = false, targetType = "Beast" },
                    { t = 12.1, damage = 208, isCrit = true, targetType = "Beast" },
                },
            },
            {
                name = "Melee", icon = icons.melee, total = 252, school = 1, manaSpent = 0,
                hits = {
                    { t = 0.8,  damage = 36, isCrit = false, targetType = "Beast" },
                    { t = 3.2,  damage = 36, isCrit = false, targetType = "Beast" },
                    { t = 5.0,  damage = 72, isCrit = true,  targetType = "Beast" },
                    { t = 7.1,  damage = 36, isCrit = false, targetType = "Beast" },
                    { t = 11.4, damage = 36, isCrit = false, targetType = "Beast" },
                    { t = 13.6, damage = 0,  isCrit = false, isMiss = true, missType = "Dodge", targetType = "Beast" },
                    { t = 15.8, damage = 36, isCrit = false, targetType = "Beast" },
                },
            },
            {
                name = "Raptor Strike", icon = icons.raptor, total = 247, school = 1, manaSpent = 110,
                hits = {
                    { t = 2.1, damage = 112, isCrit = false, targetType = "Beast" },
                    { t = 9.4, damage = 135, isCrit = true,  targetType = "Beast" },
                },
            },
            {
                name = "Immolation Trap", icon = icons.immo, total = 108, school = 4, manaSpent = 160,
                hits = {
                    { t = 4.5, damage = 54, isCrit = false, targetType = "Beast" },
                    { t = 7.5, damage = 54, isCrit = false, targetType = "Beast" },
                },
            },
        }
        if showPets then
            dmgTracks[#dmgTracks + 1] = {
                name = "Pet: Claw", icon = icons.pet, total = 86, school = 1,
                hits = { { t = 3.8, damage = 86, isCrit = false, targetType = "Beast" } },
            }
        end
        dmgTracks[#dmgTracks + 1] = {
            name = "Fiery Weapon", icon = icons.fiery, total = 42, school = 4,
            hits = { { t = 5.0, damage = 42, isCrit = false, targetType = "Beast" } },
        }
        ns.TimelineBuilder:SetLastSnapshot({
            duration = 18.0,
            grandTotal = previewTotal,
            healTotal = healTotal,
            manaStats = manaStats,
            damageTracks = dmgTracks,
            healTracks = {
                {
                    name = "Mend Pet", icon = icons.pet, total = 372, manaSpent = 240, overheal = 124, overhealPct = 25.0, wastedMana = 60,
                    hits = {
                        { t = 4.0, damage = 186, isCrit = false, isHeal = true, targetName = "Bjork" },
                        { t = 7.0, damage = 186, isCrit = false, isHeal = true, targetName = "Bjork" },
                    },
                },
                {
                    name = "Major Healing Potion", icon = 134834, total = 215, manaSpent = 0, overheal = 35, overhealPct = 14.0, wastedMana = 0,
                    hits = {
                        { t = 10.5, damage = 215, isCrit = false, isHeal = true },
                    },
                },
            },
            buffTracks = {
                { name = "Rapid Fire",        icon = icons.rapid, estTotal = 218, intervals = { { start = 0.5, stop = 15.5 } } },
                { name = "Blessing of Might", icon = icons.might, estTotal = 142, intervals = { { start = 0.0, stop = 18.0 } } },
                { name = "Quick Strikes",     icon = icons.qs,    estTotal = 95,  intervals = { { start = 3.3, stop = 15.3 } } },
                { name = "Mark of the Wild",  icon = icons.motw,  estTotal = 64,  intervals = { { start = 0.0, stop = 18.0 } } },
            },
            procTracks = {
                { name = "Thrash",        icon = icons.thrash,   count = 2, points = { 5.0, 11.4 } },
                { name = "Quick Strikes", icon = icons.qs,       count = 2, points = { 3.2, 8.9 } },
                { name = "Mongoose Bite", icon = icons.mongoose, count = 1, points = { 5.2 } },
                { name = "Holy Strength", icon = icons.crusader, count = 1, points = { 11.8 } },
            },
        })
    end

    return {
        icons = icons,
        showPets = showPets,
        previewTotal = previewTotal,
        summaryEntries = summaryEntries,
        healEntries = healEntries,
        healTotal = healTotal,
        manaStats = manaStats,
        procEntries = procEntries,
        buffEntries = buffEntries,
    }
end

local BLIZZARD_DAMAGE_FCT_CVARS = {
    "floatingCombatTextCombatDamage_v2",
    "floatingCombatTextCombatLogPeriodicSpells_v2",
    "floatingCombatTextPetMeleeDamage_v2",
    "floatingCombatTextPetSpellDamage_v2",
    "floatingCombatTextPetSpellDamage",
    "floatingCombatTextCombatDamage",
    "floatingCombatTextCombatLogPeriodicSpells",
    "floatingCombatTextPetMeleeDamage",
}

local fctDeferFrame = nil

local function DeferBlizzardFCTApply()
    if not fctDeferFrame then
        fctDeferFrame = CreateFrame("Frame")
        fctDeferFrame:SetScript("OnEvent", function(f)
            if not ns.IsInCombatLockdown() then
                f:UnregisterEvent("PLAYER_REGEN_ENABLED")
                ns.ApplyBlizzardFCTSetting()
            end
        end)
    end
    ns.SafeRegister(fctDeferFrame, "PLAYER_REGEN_ENABLED")
end

-- Restores Blizzard FCT CVars ONLY if Combee previously modified & saved them
function ns.RestoreBlizzardFCTIfSaved()
    local db = ns.db
    if not db or type(db.savedBlizzardFCTCVars) ~= "table" or next(db.savedBlizzardFCTCVars) == nil then
        return
    end
    if ns.IsInCombatLockdown() then
        DeferBlizzardFCTApply()
        return
    end
    for _, cvar in ipairs(BLIZZARD_DAMAGE_FCT_CVARS) do
        local saved = db.savedBlizzardFCTCVars[cvar]
        if saved ~= nil and ns.GetCVarSafe(cvar) ~= nil then
            ns.SetCVarSafe(cvar, saved)
        end
    end
    wipe(db.savedBlizzardFCTCVars)
end

function ns.ApplyBlizzardFCTSetting()
    local db = ns.db
    if not db then return end
    if type(db.savedBlizzardFCTCVars) ~= "table" then
        db.savedBlizzardFCTCVars = {}
    end
    if ns.IsInCombatLockdown() then
        DeferBlizzardFCTApply()
        return
    end

    -- Never hide or overwrite Blizzard FCT CVars when the Combat Feeds feature is disabled!
    if not ns.IsFeatureActive("feeds") then
        ns.RestoreBlizzardFCTIfSaved()
        return
    end

    if db.hideBlizzardDamage then
        for _, cvar in ipairs(BLIZZARD_DAMAGE_FCT_CVARS) do
            local cur = ns.GetCVarSafe(cvar)
            if cur ~= nil and cur ~= "0" then
                if db.savedBlizzardFCTCVars[cvar] == nil then
                    db.savedBlizzardFCTCVars[cvar] = cur
                end
                ns.SetCVarSafe(cvar, "0")
            end
        end
    else
        ns.RestoreBlizzardFCTIfSaved()
    end
end

function ns.Print(msg)
    if DEFAULT_CHAT_FRAME then
        local hex = ns.GetTheme().accentHex
        DEFAULT_CHAT_FRAME:AddMessage(hex .. "[Combee]|r " .. tostring(msg))
    end
end

--------------------------------------------------------------------------------
-- End-of-combat buffered debug logger (zero hot-path overhead when disabled)
--------------------------------------------------------------------------------
local debugInCombat = false
local debugCombatStart = 0
local debugBuffer = {}
local debugPrePull = {}
local lastDebugLogLines = {}

function ns.IsDebug()
    return ns.db ~= nil and ns.db.debug == true
end

function ns.FlushCombatDebugLog()
    debugInCombat = false
    if not ns.IsDebug() then
        wipe(debugBuffer)
        return
    end
    if #debugBuffer == 0 then return end

    wipe(lastDebugLogLines)
    local t0 = debugCombatStart
    if t0 <= 0 then t0 = debugBuffer[1].t end
    local hex = ns.GetTheme().accentHex

    ns.Print(string.format("%s=== Combat Debug Log (%d events) ===|r", hex, #debugBuffer))
    for _, item in ipairs(debugBuffer) do
        local line = string.format("[%+.2fs] %s", item.t - t0, item.msg)
        lastDebugLogLines[#lastDebugLogLines + 1] = line
        ns.Print("|cff99aabb" .. line .. "|r")
    end
    ns.Print(hex .. "=== End Combat Debug Log ===|r")

    if ns.db then
        ns.db.lastDebugLog = table.concat(lastDebugLogLines, "\n")
    end
    wipe(debugBuffer)
end

function ns.StartCombatDebugLog(now)
    if #debugBuffer > 0 and ns.IsDebug() then
        ns.FlushCombatDebugLog()
    end
    debugInCombat = true
    debugCombatStart = now or GetTime()
    wipe(debugBuffer)
    for _, item in ipairs(debugPrePull) do
        if (debugCombatStart - item.t) <= 2.0 then
            debugBuffer[#debugBuffer + 1] = item
        end
    end
    wipe(debugPrePull)
end

function ns.PrintLastDebugLog()
    if #lastDebugLogLines == 0 and ns.db and type(ns.db.lastDebugLog) == "string" and ns.db.lastDebugLog ~= "" then
        for line in ns.db.lastDebugLog:gmatch("[^\r\n]+") do
            lastDebugLogLines[#lastDebugLogLines + 1] = line
        end
    end
    local hex = ns.GetTheme().accentHex
    if #lastDebugLogLines == 0 then
        ns.Print("No combat debug log recorded yet (enable " .. hex .. "/combee debug|r and finish a fight).")
        return
    end
    ns.Print(string.format("%s=== Last Combat Debug Log (%d events) ===|r", hex, #lastDebugLogLines))
    for _, line in ipairs(lastDebugLogLines) do
        ns.Print("|cff99aabb" .. line .. "|r")
    end
    ns.Print(hex .. "=== End Combat Debug Log ===|r")
end

function ns.Debug(fmt, ...)
    if not ns.IsDebug() then return end
    local now = GetTime()
    local text
    if select("#", ...) > 0 then
        text = string.format(tostring(fmt), ...)
    else
        text = tostring(fmt)
    end
    if debugInCombat then
        if #debugBuffer < 400 then
            debugBuffer[#debugBuffer + 1] = { t = now, msg = text }
        end
    else
        debugPrePull[#debugPrePull + 1] = { t = now, msg = text }
        while #debugPrePull > 25 or (#debugPrePull > 0 and (now - debugPrePull[1].t) > 2.5) do
            table.remove(debugPrePull, 1)
        end
    end
end

--------------------------------------------------------------------------------
-- Bootstrap & Slash Commands
--------------------------------------------------------------------------------
local boot = CreateFrame("Frame")
boot:RegisterEvent("ADDON_LOADED")
boot:RegisterEvent("PLAYER_LOGIN")

local function MigrateLegacySavedState(rawDB)
    if type(rawDB) ~= "table" then return end
    if rawDB.showCombatSummary == false then
        rawDB.features = (type(rawDB.features) == "table") and rawDB.features or {}
        if rawDB.features.combatSummary == nil then
            rawDB.features.combatSummary = false
        end
    end
    if rawDB.x ~= nil and rawDB.dotX == nil then
        local basePt = (type(rawDB.point) == "string" and rawDB.point) or "CENTER"
        local baseRel = (type(rawDB.relativePoint) == "string" and rawDB.relativePoint) or basePt
        local baseX = (type(rawDB.x) == "number" and rawDB.x) or 220
        local baseY = (type(rawDB.y) == "number" and rawDB.y) or 40
        local baseW = (type(rawDB.width) == "number" and rawDB.width) or 220
        local wasLeft = (rawDB.dotFeedSide == "LEFT")
        local offsetX = wasLeft and -(math.floor(baseW * 0.5) + 102) or (math.floor(baseW * 0.5) + 102)

        rawDB.dotPoint = basePt
        rawDB.dotRelPoint = baseRel
        rawDB.dotX = baseX + offsetX
        rawDB.dotY = baseY + 30
        rawDB.dotAlign = wasLeft and "RIGHT" or "LEFT"

        if rawDB.summaryX == nil then
            rawDB.summaryPoint = basePt
            rawDB.summaryRelPoint = baseRel
            rawDB.summaryX = baseX + offsetX
            rawDB.summaryY = baseY - 75
        end
    end
    if rawDB.lastInstance == nil and type(rawDB.lastInstanceKey) == "string" then
        local mStr, dStr, rest = rawDB.lastInstanceKey:match("^(%d+):(%d+):(.+)$")
        if mStr then
            local mNum = tonumber(mStr) or 0
            local dNum = tonumber(dStr) or 0
            local isKnownType = (rest == "party" or rest == "raid" or rest == "scenario" or rest == "pvp" or rest == "arena")
            rawDB.lastInstance = {
                mapID = mNum,
                diffID = dNum,
                instType = isKnownType and rest or "party",
                name = (not isKnownType and rest ~= "none") and rest or nil,
            }
        end
    end
end

local function CleanLegacySavedKeys(db)
    if type(db) ~= "table" then return end
    db.savedBlizzardDamageCVar = nil
    db.includePet = nil
    db.iconSize = nil
    db.showSpellNamesOnProcs = nil
    db.showCombatSummary = nil
    db.dotFeedSide = nil
    db.lastInstanceKey = nil
    db.lastInstanceExitTime = nil
    if type(db.colors) == "table" then
        db.colors.pet = nil
    end
    if not db.debug then
        db.lastDebugLog = nil
    end
end

local function EnsureDBInitialized()
    if ns.db then return end
    MigrateLegacySavedState(CombeeDB)
    CombeeDB = CopyDefaults(CombeeDB, ns.DEFAULTS)
    CleanLegacySavedKeys(CombeeDB)
    ns.db = CombeeDB
end

local function BootstrapFeatures()
    local neededServices = {}
    local unmountedAny = false

    for i = 1, #featureOrder do
        local spec = featureOrder[i]
        if ns.IsFeatureEnabled(spec.key) then
            loadedFeatures[spec.key] = true
            for _, svc in ipairs(spec.services or {}) do
                neededServices[svc] = true
            end
        else
            loadedFeatures[spec.key] = false
            if spec.onSkipped then
                spec.onSkipped()
            end
            for _, modName in ipairs(spec.modules or {}) do
                ns[modName] = nil
                unmountedAny = true
            end
        end
    end

    for i = 1, #serviceOrder do
        local svc = serviceOrder[i]
        if neededServices[svc.key] then
            loadedServices[svc.key] = true
        else
            loadedServices[svc.key] = false
            for _, expName in ipairs(svc.exports or {}) do
                ns[expName] = nil
                unmountedAny = true
            end
        end
    end

    for i = 1, #featureOrder do
        local spec = featureOrder[i]
        if loadedFeatures[spec.key] and spec.onInit then
            spec.onInit()
        end
    end

    for i = 1, #serviceOrder do
        local svc = serviceOrder[i]
        if loadedServices[svc.key] and svc.onInit then
            svc.onInit()
        end
    end

    if unmountedAny and collectgarbage then
        collectgarbage("collect")
    end
end

boot:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        EnsureDBInitialized()
    elseif event == "PLAYER_LOGIN" then
        EnsureDBInitialized()
        BootstrapFeatures()
        if ns.MinimapButton and ns.MinimapButton.Bootstrap then ns.MinimapButton:Bootstrap() end
        if ns.Options and ns.Options.Bootstrap then ns.Options:Bootstrap() end
    end
end)

function ns.WarnFeaturesInactive(featureKeys, label)
    local hex = ns.GetTheme().accentHex
    local keys = (type(featureKeys) == "table") and featureKeys or { featureKeys }
    for i = 1, #keys do
        if ns.GetFeatureState(keys[i]) == "PENDING_LOAD" then
            ns.Print(label .. " is enabled pending reload — click " .. hex .. "Reload UI|r (" .. hex .. "/reload|r) to load it.")
            return
        end
    end
    ns.Print(label .. " is disabled — enable it in " .. hex .. "/combee|r (General -> Global Features).")
end

function ns.RunTestPreview()
    local feedsOn = ns.IsFeatureActive("feeds")
    local sumOn = ns.IsFeatureActive("combatSummary")
    if not feedsOn and not sumOn then
        ns.WarnFeaturesInactive({ "feeds", "combatSummary" }, "Combat Feeds / Summary")
        return false
    end
    if feedsOn and ns.Feed then
        ns.Feed:RunTestBurst()
    elseif sumOn and ns.CombatSummary then
        ns.CombatSummary:RunTestPreview()
    end
    if feedsOn and ns.db and ns.db.showCooldownFeed ~= false and ns.CooldownFeed then
        ns.CooldownFeed:RunTestBurst()
    end
    return true
end

SLASH_COMBEE1 = "/combee"
SLASH_COMBEE2 = "/cb"
SlashCmdList["COMBEE"] = function(raw)
    local cmd = (raw or ""):match("^%s*(%S*)") or ""
    cmd = cmd:lower()
    local hex = ns.GetTheme().accentHex

    if cmd == "" or cmd == "options" or cmd == "config" then
        if ns.Options then ns.Options:Toggle() end
    elseif cmd == "unlock" or cmd == "move" then
        if ns.IsInCombatLockdown() or ns.IsCombatActive() then
            ns.Print("Cannot unlock overlays during combat.")
            return
        end
        if not ns.IsFeatureActive("feeds") and not ns.IsFeatureActive("combatSummary") then
            ns.WarnFeaturesInactive({ "feeds", "combatSummary" }, "Combat Feeds / Summary")
            return
        end
        ns.UI.SetOverlaysUnlocked(true)
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
        ns.Print("Overlays unlocked. Drag each frame independently, then right-click or type " .. hex .. "/combee lock|r.")
    elseif cmd == "lock" then
        ns.UI.SetOverlaysUnlocked(false)
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
        ns.Print("Overlays locked.")
    elseif cmd == "test" then
        ns.RunTestPreview()
    elseif cmd == "cd" or cmd == "cooldown" or cmd == "cooldowns" then
        if not ns.IsFeatureActive("feeds") then
            ns.WarnFeaturesInactive("feeds", "Combat Feeds")
            return
        end
        if ns.db and ns.db.showCooldownFeed == false then
            ns.Print("Cooldown Feed is toggled off — enable 'Show live cooldown feed' in " .. hex .. "/combee|r (Combat Feeds -> Cooldown Feed).")
            return
        end
        if ns.CooldownFeed then ns.CooldownFeed:RunTestBurst() end
    elseif cmd == "summary" then
        if not ns.IsFeatureActive("combatSummary") then
            ns.WarnFeaturesInactive("combatSummary", "Combat Summary Popup")
            return
        end
        if ns.CombatSummary then ns.CombatSummary:RunTestPreview() end
    elseif cmd == "timeline" or cmd == "tl" then
        if not ns.IsServiceActive("timeline") or not ns.Timeline then
            ns.WarnFeaturesInactive({ "feeds", "combatSummary", "damageMeter" }, "Combat Timeline")
            return
        end
        ns.Timeline:Toggle()
    elseif cmd == "meter" or cmd == "dm" then
        if not ns.IsFeatureActive("damageMeter") then
            ns.WarnFeaturesInactive("damageMeter", "Live Damage Meter")
            return
        end
        if ns.DamageMeter then ns.DamageMeter:Toggle() end
    elseif cmd == "clear" then
        if not ns.IsFeatureActive("damageMeter") then
            ns.WarnFeaturesInactive("damageMeter", "Live Damage Meter")
            return
        end
        if ns.DamageMeter then ns.DamageMeter:ResetAllData(true) end
    elseif cmd == "reset" then
        if not ns.UI.ResetOverlayPositions() then
            ns.WarnFeaturesInactive({ "feeds", "combatSummary" }, "Combat Feeds / Summary")
            return
        end
        ns.Print("Overlay positions reset.")
    elseif cmd == "debug" then
        ns.db.debug = not ns.db.debug
        if not ns.db.debug then
            ns.db.lastDebugLog = nil
            wipe(lastDebugLogLines)
        end
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
        ns.Print("Debug logging " .. (ns.db.debug and "|cff44ee88ON|r (dumps full event log when combat ends)" or "|cffee6655OFF|r") .. ".")
    elseif cmd == "log" then
        ns.PrintLastDebugLog()
    elseif cmd == "blizz" then
        if not ns.IsFeatureActive("feeds") then
            ns.WarnFeaturesInactive("feeds", "Combat Feeds")
            return
        end
        ns.db.hideBlizzardDamage = not ns.db.hideBlizzardDamage
        ns.ApplyBlizzardFCTSetting()
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
        ns.Print("Blizzard floating damage numbers: " .. (ns.db.hideBlizzardDamage and "|cffee6655Hidden|r" or "|cff44ee88Shown|r"))
    else
        ns.Print(string.format(
            "Commands: %s/combee|r (options), %s/combee meter|r, %s/combee clear|r, %s/combee summary|r, %s/combee cd|r, %s/combee timeline|r, %s/combee unlock|r, %s/combee lock|r, %s/combee test|r, %s/combee reset|r, %s/combee blizz|r, %s/combee debug|r, %s/combee log|r",
            hex, hex, hex, hex, hex, hex, hex, hex, hex, hex, hex, hex, hex
        ))
    end
end
