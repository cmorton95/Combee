local ADDON, ns = ...

--------------------------------------------------------------------------------
-- ActorCombatState & PlayerCombatState — Per-Actor Live Combat Domain Hierarchy
--
-- • `ActorCombatState` (base class): Lean state for any combat actor (group/raid
--   members carry zero swing-timer, weapon-enchant, or reactive-usability tables):
--     - Identity (`actorKey`, `unit`, `petUnit`, `guid`, `name`, `classFile`, `level`)
--     - Cast-duration & channel correlation (`activeCastStart`, `lastCastEvent`)
--     - Out-of-combat helpful-aura baselines (`preCombatBuffNames`, `preCombatBuffs`)
--     - Attack speed queries (`mainSpeed`, `offSpeed`, `rangedSpeed`, `petSpeed`)
--
-- • `PlayerCombatState < ActorCombatState`: Full local-player combat state:
--     - Main-hand, off-hand, and pet swing clocks + haste rescaling
--     - Deadly Aspects secret-aura haste-delta detection (`Quick Strikes`/`Quick Shots`)
--     - Equipped extra-attack gear & temporary/permanent weapon enchant scanning
--     - Manual cast correlation (`UNIT_SPELLCAST_SENT`, cast-time aware for >2.5s casts)
--     - Known reactive spell usability polling & melee/pet swing evaluators
--------------------------------------------------------------------------------

local SpellCatalog = ns.SpellCatalog
local CombatEvent  = ns.CombatEvent

local EXTRA_ATTACK_SLOTS = { 16, 17, 13, 14 }
local WEAPON_SLOTS       = { 16, 17 }

local function IsCurrentAutoAttackSpell()
    if C_Spell and C_Spell.IsCurrentSpell then
        local ok, v = pcall(C_Spell.IsCurrentSpell, ns.SPELL_AUTO_ATTACK)
        if ok and ns.SafeBool(v) then return true end
    elseif IsCurrentSpell then
        local ok, v = pcall(IsCurrentSpell, ns.SPELL_AUTO_ATTACK)
        if ok and ns.SafeBool(v) then return true end
    end
    return false
end

--------------------------------------------------------------------------------
-- Base Class: ActorCombatState (Used directly for party/raid members)
--------------------------------------------------------------------------------
local ActorCombatState = ns.Class("ActorCombatState")
ns.ActorCombatState = ActorCombatState

function ActorCombatState:Init(actorKey, unit)
    self.actorKey            = actorKey or "player"
    self.unit                = unit or "player"
    self.petUnit             = nil
    self.isLocal             = false
    self.guid                = nil
    self.name                = nil
    self.classFile           = nil
    self.level               = nil

    self.mainSpeed           = 2.2
    self.offSpeed            = nil
    self.rangedSpeed         = nil
    self.petSpeed            = 2.0
    self.isDualWielding      = false
    self.lastPetCastTime     = 0

    self.activeCastStart     = nil
    self.activeCastStoppedAt = nil
    self.lastCastEvent       = nil
    self.lastHelpfulAuraAt   = 0
    self.pendingAuraTimer    = nil

    self.preCombatBuffNames  = {} -- [buffName] = true
    self.preCombatBuffs      = {} -- [buffName] = scanned record
    self.hasPreCombatScan    = false
end

function ActorCombatState:CancelTimers()
    if self.pendingAuraTimer then
        self.pendingAuraTimer:Cancel()
        self.pendingAuraTimer = nil
    end
end

function ActorCombatState:ResetCastCorrelationState()
    self.activeCastStart     = nil
    self.activeCastStoppedAt = nil
    self.lastCastEvent       = nil
    self.lastHelpfulAuraAt   = 0
end

function ActorCombatState:ConsumeMeasuredCastDuration(now)
    local castDur = 0
    if self.activeCastStart then
        if (not self.activeCastStoppedAt or (now - self.activeCastStoppedAt) <= 0.05) and (now - self.activeCastStart) <= 12.0 then
            castDur = math.max(0, now - self.activeCastStart)
        end
        self.activeCastStart = nil
        self.activeCastStoppedAt = nil
    end
    return castDur
end

function ActorCombatState:ScanHelpfulAurasBaseline(standingOnlyBaseline, preserveBaseline)
    if not ns.BuffImpact then return {}, false end
    local nameSetTarget = nil
    if not preserveBaseline then
        nameSetTarget = self.preCombatBuffNames
    end
    local _, offensiveBuffs, sawSecret = ns.BuffImpact:ScanUnitHelpfulAuras(
        self.unit,
        nameSetTarget,
        standingOnlyBaseline == true
    )
    if (not standingOnlyBaseline) and (not preserveBaseline) then
        local canCommit = self.isLocal
            and (not (sawSecret and next(offensiveBuffs) == nil))
            or (not sawSecret)
        if canCommit then
            self.hasPreCombatScan = true
            wipe(self.preCombatBuffs)
            for k, v in pairs(offensiveBuffs) do
                self.preCombatBuffs[k] = v
            end
        end
    end
    return offensiveBuffs, sawSecret
end

function ActorCombatState:ScheduleOutOfCombatAuraScan(canScanFn)
    if self.pendingAuraTimer then return end
    local delay = self.isLocal and 0.25 or 0.35
    if C_Timer and C_Timer.NewTimer then
        self.pendingAuraTimer = C_Timer.NewTimer(delay, function()
            self.pendingAuraTimer = nil
            if not canScanFn or canScanFn(self) then
                self:ScanHelpfulAurasBaseline(false)
            end
        end)
    elseif not canScanFn or canScanFn(self) then
        self:ScanHelpfulAurasBaseline(false)
    end
end

function ActorCombatState:ApplyPostCombatAuraSnapshot(allAuras, offensiveBuffs, sawSecret)
    if sawSecret then return end
    self.hasPreCombatScan = true
    wipe(self.preCombatBuffs)
    for k, v in pairs(offensiveBuffs) do
        self.preCombatBuffs[k] = v
    end
    wipe(self.preCombatBuffNames)
    for k in pairs(allAuras) do
        self.preCombatBuffNames[k] = true
    end
end

function ActorCombatState:RefreshPetAttackSpeed()
    if not UnitAttackSpeed or not UnitExists then return nil, nil end
    local pUnit = self.petUnit
    if not pUnit then return nil, nil end
    local okPE, hasPet = pcall(UnitExists, pUnit)
    if not okPE or not ns.SafeBool(hasPet) then return nil, nil end

    local prevPet = self.petSpeed
    local okP, pSpd = pcall(UnitAttackSpeed, pUnit)
    local ps = okP and ns.SafeNumber(pSpd)
    if ps and ps > 0 then
        self.petSpeed = ps
        return prevPet, ps
    end
    return prevPet, nil
end

function ActorCombatState:RefreshAttackSpeeds(_, _, _)
    if UnitAttackSpeed then
        local ok, mh, oh = pcall(UnitAttackSpeed, self.unit)
        if ok then
            local m = ns.SafeNumber(mh)
            local o = ns.SafeNumber(oh)
            if m and m > 0 then
                self.mainSpeed = m
            end
            if o and o > 0 then
                self.offSpeed = o
                self.isDualWielding = true
            elseif not ns.IsSecret(oh) then
                self.offSpeed = nil
                self.isDualWielding = false
            end
        end
        self:RefreshPetAttackSpeed()
    end

    if UnitRangedDamage then
        local okR, rSpd = pcall(UnitRangedDamage, self.unit)
        local r = okR and ns.SafeNumber(rSpd)
        if r and r > 0 then
            self.rangedSpeed = r
        end
    end
    return nil
end

function ActorCombatState:UpdateStandingBuffFromCast(name, _, ledger, now)
    if name == "Judgement" or name:find("^Judgement of ") then
        for bName in pairs(self.preCombatBuffNames) do
            if bName:find("^Seal of ") then
                self.preCombatBuffNames[bName] = nil
            end
        end
        if ledger then
            ledger:CloseActorBuffsMatching(self.actorKey, "^Seal of ", now)
        end
        return false
    end

    for i = 1, #SpellCatalog.EXCLUSIVE_BUFF_GROUPS do
        local pat = SpellCatalog.EXCLUSIVE_BUFF_GROUPS[i]
        if name:find(pat) then
            for bName in pairs(self.preCombatBuffNames) do
                if bName:find(pat) then
                    self.preCombatBuffNames[bName] = nil
                end
            end
            self.preCombatBuffNames[name] = true
            return false
        end
    end

    if SpellCatalog.REFLECT_BUFF_NAMES[name] then
        self.preCombatBuffNames[name] = true
        return false
    end

    return false
end

--------------------------------------------------------------------------------
-- Subclass: PlayerCombatState (Local Player Swing Clocks, Gear & Evaluators)
--------------------------------------------------------------------------------
local SWING_TYPE_MAIN_HAND = (Enum and Enum.PlayerSwingType and Enum.PlayerSwingType.MainHand) or 0
local SWING_TYPE_OFF_HAND  = (Enum and Enum.PlayerSwingType and Enum.PlayerSwingType.OffHand) or 1
local SWING_TYPE_RANGED    = (Enum and Enum.PlayerSwingType and Enum.PlayerSwingType.Ranged) or 2
-- PLAYER_SWING fires at swing-animation start; in 5-man AoE, UNIT_COMBAT portrait combat-text
-- staggering delays white hits/misses by up to ~0.85s-1.35s on heavily hit targets.
local NATIVE_SWING_TTL     = 1.40

local function SupportsNativePlayerSwing()
    if Enum and Enum.PlayerSwingType ~= nil then
        return true
    end
    if C_EventUtils and C_EventUtils.IsEventValid then
        local ok, valid = pcall(C_EventUtils.IsEventValid, "PLAYER_SWING")
        if ok and valid then
            return true
        end
    end
    return false
end

local PlayerCombatState = ActorCombatState:Subclass("PlayerCombatState")
ns.PlayerCombatState = PlayerCombatState

function PlayerCombatState:Init(actorKey, unit)
    ActorCombatState.Init(self, actorKey or "player", unit or "player")
    self.isLocal               = true
    self.petUnit               = "pet"
    self.mainSpeed             = 2.0

    self.isAutoAttacking       = false
    self.hasNativeSwingEvents  = SupportsNativePlayerSwing()
    self.lastNativeSwingAt     = 0
    self.lastNextMeleeConsumeAt = 0
    self.pendingNativeSwings   = {}
    self.nextMH                = 0
    self.nextOH                = 0
    self.lastMHSwing           = 0
    self.lastOHSwing           = 0
    self.nextPetSwing          = 0
    self.lastPetSwing          = 0
    self.lastPetMeleeCastTime  = 0
    self.petTargetEngageAt     = 0
    self.petConfirmedInMelee   = false
    self.petRangeSpellSlot     = nil
    self.petRangeSpellID       = nil
    self.petRangeSpellName     = nil
    self.extraSwingCredits     = 0
    self.extraSwingExpires     = 0
    self.lastExtraAttackTime   = 0

    self.lastPlayerActionTime  = 0
    self.lastPlayerCastTime    = 0
    self.lastHitTakenTime      = 0
    self.lastBlockTime         = 0
    self.reflectHitCredits     = {} -- [schoolMask] = remaining credits from incoming hits
    self.reflectBlockCredits   = {} -- [schoolMask] = remaining credits from incoming blocks
    self.lastWeaponEnchCheckAt = 0
    self.lastReadableHasteTime = 0

    self.extraAttackGear       = nil
    self.activeWeaponEnchants  = {} -- [schoolMask] = { name = ..., icon = ... }
    self.recentSentByID        = {}
    self.recentSentByName      = {}
    self.lastSentTargetName    = nil
    self.knownReactiveSpells   = {}
    self.reactiveState         = {}
end

function PlayerCombatState:BuildImpactEvent(signal, spellName, icon, via, isPet)
    local pUnit = isPet and (self.petUnit or "pet") or self.unit
    return CombatEvent.NewImpactFromSignal(signal, {
        actorKey      = self.actorKey,
        actorUnit     = pUnit,
        ownerUnit     = self.unit,
        actorGUID     = self.guid,
        actorName     = self.name,
        isLocalPlayer = true,
        isPet         = (isPet == true),
        spellName     = spellName,
        icon          = icon,
        via           = via,
    })
end

function PlayerCombatState:PrunePendingNativeSwings(now)
    local q = self.pendingNativeSwings
    if not q or #q == 0 then return end
    local t = now or GetTime()
    local write = 1
    for i = 1, #q do
        local entry = q[i]
        if entry and entry.expiresAt >= t then
            q[write] = entry
            write = write + 1
        end
    end
    for i = write, #q do
        q[i] = nil
    end
end

function PlayerCombatState:RecordNativeSwing(rawDuration, rawSwingType, now)
    local t = now or GetTime()
    local stype = ns.SafeNumber(rawSwingType)
    if stype == nil then return nil end
    local dur = ns.SafeNumber(rawDuration)

    if stype == SWING_TYPE_RANGED then
        if dur and dur > 0 then
            self.rangedSpeed = dur
        end
        return "ranged"
    end
    if stype ~= SWING_TYPE_MAIN_HAND and stype ~= SWING_TYPE_OFF_HAND then
        return nil
    end

    self.hasNativeSwingEvents = true
    self.lastNativeSwingAt = t
    self.lastPlayerActionTime = t

    local hand = (stype == SWING_TYPE_OFF_HAND) and "oh" or "mh"
    if hand == "mh" then
        if dur and dur > 0 then
            self.mainSpeed = dur
        end
        self.lastMHSwing = t
        self.nextMH = t + ((dur and dur > 0) and dur or (self.mainSpeed or 2.0))
        if (t - (self.lastNextMeleeConsumeAt or 0)) <= 0.12 then
            return "mh_nextmelee"
        end
    else
        self.isDualWielding = true
        if dur and dur > 0 then
            self.offSpeed = dur
        end
        self.lastOHSwing = t
        self.nextOH = t + ((dur and dur > 0) and dur or (self.offSpeed or 2.0))
    end

    self:PrunePendingNativeSwings(t)
    local q = self.pendingNativeSwings
    if #q >= 6 then
        table.remove(q, 1)
    end
    local swingTTL = math.max(1.30, math.min(1.55, ((dur and dur > 0) and dur or NATIVE_SWING_TTL) * 0.92))
    q[#q + 1] = {
        hand      = hand,
        timestamp = t,
        expiresAt = t + swingTTL,
        duration  = dur,
    }
    return hand
end

function PlayerCombatState:ConsumeNextMeleeSwing(now)
    local t = now or GetTime()
    self:AdvanceMainHandSwing(t)
    self.lastNextMeleeConsumeAt = t
    self:PrunePendingNativeSwings(t)
    local q = self.pendingNativeSwings
    for i = 1, #q do
        if q[i].hand == "mh" then
            table.remove(q, i)
            break
        end
    end
end

function PlayerCombatState:ResetSwingTimers(now)
    local t = now or GetTime()
    self:PrunePendingNativeSwings(t)
    self.nextMH            = t
    self.nextOH            = self.isDualWielding and (t + 0.05) or 0
    self.lastMHSwing       = 0
    self.lastOHSwing       = 0
    self.nextPetSwing      = t
    self.lastPetSwing      = 0
    self.extraSwingCredits = 0
    self.extraSwingExpires = 0
    self:RefreshPetMeleeRangeSpell()
    if self:CheckPetMeleeRange(ns.GetActiveEnemyUnit()) ~= true then
        self.petConfirmedInMelee = false
        self.petTargetEngageAt = 0
    end
end

function PlayerCombatState:AdvanceMainHandSwing(now)
    self.lastMHSwing = now
    self.nextMH = now + (self.mainSpeed or 2.0)
end

function PlayerCombatState:AdvanceOffHandSwing(now)
    self.lastOHSwing = now
    self.nextOH = now + (self.offSpeed or 2.0)
end

function PlayerCombatState:AdvancePetSwing(now)
    self.lastPetSwing = now
    self.nextPetSwing = now + (self.petSpeed or 2.0)
end

function PlayerCombatState:IsMeleeStalled(now)
    return self.lastMHSwing > 0 and (now - self.nextMH) > 0.45
end

function PlayerCombatState:GrantExtraSwings(count, now)
    local t = now or GetTime()
    if (t - self.lastExtraAttackTime) <= 0.25 then
        return false
    end
    self.lastExtraAttackTime = t
    local n = ns.SafeNumber(count) or 1
    if n < 1 then n = 1 end
    self.extraSwingCredits = math.min(4, (self.extraSwingCredits or 0) + n)
    self.extraSwingExpires = t + 0.65
    return true
end

function PlayerCombatState:RecordSpellSent(spellID, targetName, now)
    local t = now or GetTime()
    self.lastSentTargetName = ns.SafeString(targetName)
    local sid = ns.SafeNumber(spellID)
    if sid then
        self.recentSentByID[sid] = t
        local name = ns.GetSpellInfoSafe(sid)
        if name then
            self.recentSentByName[name] = t
            ns.Debug("SPELL_SENT id=%d name=%s target=%s", sid, name, tostring(self.lastSentTargetName))
        end
    end
end

function PlayerCombatState:WasManuallyCast(spellID, spellName, now, measuredCastDur)
    local t = now or GetTime()
    local _, _, _, baseCastMS = ns.GetSpellInfoSafe(spellID or spellName)
    local maxAge = math.max(
        2.5,
        (ns.SafeNumber(measuredCastDur) or 0) + 1.5,
        ((ns.SafeNumber(baseCastMS) or 0) / 1000) + 2.5
    )
    if spellID and self.recentSentByID[spellID] and (t - self.recentSentByID[spellID]) <= maxAge then
        return true
    end
    if spellName and self.recentSentByName[spellName] and (t - self.recentSentByName[spellName]) <= maxAge then
        return true
    end
    return false
end

function PlayerCombatState:IsAutoAttacking()
    if self.isAutoAttacking then return true end
    return IsCurrentAutoAttackSpell()
end

function PlayerCombatState:RefreshPetMeleeRangeSpell()
    self.petRangeSpellSlot = nil
    self.petRangeSpellID   = nil
    self.petRangeSpellName = nil

    local petBank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Pet) or nil
    if petBank and C_SpellBook and C_SpellBook.GetSpellBookItemName then
        for i = 1, 24 do
            local ok, sName = pcall(C_SpellBook.GetSpellBookItemName, i, petBank)
            local clean = ok and ns.SafeString(sName) or nil
            if not clean or clean == "" then break end
            local base = ns.CleanSpellName(clean) or clean
            if SpellCatalog.PET_MELEE_RANGE_SPELLS[base] then
                self.petRangeSpellSlot = i
                self.petRangeSpellName = base
                if C_SpellBook.GetSpellBookItemInfo then
                    local okI, info = pcall(C_SpellBook.GetSpellBookItemInfo, i, petBank)
                    if okI and not ns.IsSecret(info) and type(info) == "table" then
                        self.petRangeSpellID = ns.SafeNumber(info.spellID)
                    end
                end
                return
            end
        end
    elseif GetSpellBookItemName then
        for i = 1, 24 do
            local ok, sName = pcall(GetSpellBookItemName, i, "pet")
            local clean = ok and ns.SafeString(sName) or nil
            if not clean or clean == "" then break end
            local base = ns.CleanSpellName(clean) or clean
            if SpellCatalog.PET_MELEE_RANGE_SPELLS[base] then
                self.petRangeSpellSlot = i
                self.petRangeSpellName = base
                return
            end
        end
    end

    if GetPetActionInfo then
        for i = 1, 10 do
            local ok, aName, _, isToken, _, _, _, aSpellID = pcall(GetPetActionInfo, i)
            if ok and not ns.SafeBool(isToken) then
                local clean = ns.SafeString(aName)
                local base = clean and (ns.CleanSpellName(clean) or clean) or nil
                if base and SpellCatalog.PET_MELEE_RANGE_SPELLS[base] then
                    self.petRangeSpellName = base
                    self.petRangeSpellID = ns.SafeNumber(aSpellID)
                    return
                end
            end
        end
    end
end

local function NormalizeSpellRangeResult(val)
    if ns.IsSecret(val) or val == nil then
        return nil
    end
    if val == true or val == 1 then
        return true
    end
    if val == false or val == 0 then
        return false
    end
    return nil
end

function PlayerCombatState:CheckPetMeleeRange(enemyUnit)
    local u = enemyUnit or ns.GetActiveEnemyUnit()
    if not u then return nil end
    if not self.petRangeSpellSlot and not self.petRangeSpellID and not self.petRangeSpellName then
        self:RefreshPetMeleeRangeSpell()
    end

    local petBank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Pet) or nil
    if self.petRangeSpellSlot then
        if petBank and C_SpellBook and C_SpellBook.IsSpellBookItemInRange then
            local ok, res = pcall(C_SpellBook.IsSpellBookItemInRange, self.petRangeSpellSlot, petBank, u)
            if ok then
                local norm = NormalizeSpellRangeResult(res)
                if norm ~= nil then return norm end
            end
        end
        if IsSpellInRange then
            local ok, res = pcall(IsSpellInRange, self.petRangeSpellSlot, "pet", u)
            if ok then
                local norm = NormalizeSpellRangeResult(res)
                if norm ~= nil then return norm end
            end
        end
    end

    local key = self.petRangeSpellID or self.petRangeSpellName
    if key then
        if C_Spell and C_Spell.IsSpellInRange then
            local ok, res = pcall(C_Spell.IsSpellInRange, key, u)
            if ok then
                local norm = NormalizeSpellRangeResult(res)
                if norm ~= nil then return norm end
            end
        end
        if IsSpellInRange and type(key) == "string" then
            local ok, res = pcall(IsSpellInRange, key, u)
            if ok then
                local norm = NormalizeSpellRangeResult(res)
                if norm ~= nil then return norm end
            end
        end
    end
    return nil
end

function PlayerCombatState:RecordPetCast(spellName, now)
    local t = now or GetTime()
    local base = spellName and (ns.CleanSpellName(spellName) or spellName) or nil
    if base and SpellCatalog.PET_RUN_IN_SPELLS[base] then
        -- Gap-closers / run-in buffs (Furious Howl, Dash, Dive, Prowl) do NOT prove melee range!
        return
    end
    self.lastPetCastTime = t
    if base and (SpellCatalog.PET_MELEE_RANGE_SPELLS[base] or not SpellCatalog.NON_DAMAGING_PET_CASTS[base]) then
        self.lastPetMeleeCastTime = t
        self.petConfirmedInMelee = true
    end
end

function PlayerCombatState:IsPetAttackingTarget()
    if not UnitExists then return false end
    local pUnit = self.petUnit or "pet"
    local okP, hasPet = pcall(UnitExists, pUnit)
    if not okP or not ns.SafeBool(hasPet) then
        self.petTargetEngageAt = 0
        self.petConfirmedInMelee = false
        return false
    end
    if UnitIsDeadOrGhost then
        local okD, dead = pcall(UnitIsDeadOrGhost, pUnit)
        if okD and ns.SafeBool(dead) then
            self.petTargetEngageAt = 0
            self.petConfirmedInMelee = false
            return false
        end
    end

    local now = GetTime()
    local enemyUnit = ns.GetActiveEnemyUnit()
    local targetMatched = nil
    if enemyUnit and UnitIsUnit then
        local ptUnit = pUnit .. "target"
        local okPT, hasPT = pcall(UnitExists, ptUnit)
        if okPT and not ns.IsSecret(hasPT) then
            if not hasPT then
                self.petTargetEngageAt = 0
                self.petConfirmedInMelee = false
                return false
            end
            local okU, same = pcall(UnitIsUnit, ptUnit, enemyUnit)
            if okU and not ns.IsSecret(same) then
                if not same then
                    self.petTargetEngageAt = 0
                    self.petConfirmedInMelee = false
                    return false
                end
                targetMatched = true
                if self.petTargetEngageAt == 0 then
                    self.petTargetEngageAt = now
                end
            end
        end
    end

    if targetMatched == nil then
        local inPetCombat = false
        if UnitAffectingCombat then
            local okC, petInCombat = pcall(UnitAffectingCombat, pUnit)
            inPetCombat = okC and ns.SafeBool(petInCombat)
        end
        if (not inPetCombat) and ((now - self.lastPetMeleeCastTime) > 2.5) then
            return false
        end
    end

    -- Authoritative 5-yard pet melee spell range check when readable:
    local inMeleeRange = self:CheckPetMeleeRange(enemyUnit)
    if inMeleeRange == false then
        self.petConfirmedInMelee = false
        return false
    elseif inMeleeRange == true then
        self.petConfirmedInMelee = true
        return true
    end

    -- Fallback when range API returns nil/secret: if the pet just acquired the target while
    -- the player is at range, wait for a melee pet cast (Growl/Bite/Claw), player melee, or 1.85s run-in.
    if self.petConfirmedInMelee
        or self:IsAutoAttacking()
        or self.lastMHSwing > 0
        or ((now - self.lastPetMeleeCastTime) <= 4.0) then
        return true
    end
    if self.petTargetEngageAt > 0 and (now - self.petTargetEngageAt) < 1.85 then
        return false
    end
    return true
end

function PlayerCombatState:RefreshPetAttackSpeed()
    self:RefreshPetMeleeRangeSpell()
    local prevPet, ps = ActorCombatState.RefreshPetAttackSpeed(self)
    if ps and prevPet and prevPet > 0 and prevPet ~= ps then
        local now = GetTime()
        if self.nextPetSwing > now then
            self.nextPetSwing = now + (self.nextPetSwing - now) * (ps / prevPet)
        end
    end
    return prevPet, ps
end

function PlayerCombatState:RefreshAttackSpeeds(inCombat, detectHasteProc, ledger)
    local prevMain = self.mainSpeed
    local prevOff = self.offSpeed
    local prevRanged = self.rangedSpeed
    local now = GetTime()

    if UnitAttackSpeed then
        local ok, mh, oh = pcall(UnitAttackSpeed, self.unit)
        if ok then
            local m = ns.SafeNumber(mh)
            local o = ns.SafeNumber(oh)
            local hasteRatio = nil
            if prevMain and prevMain > 0 and m and m > 0 and prevMain ~= m then
                hasteRatio = m / prevMain
            end
            if m and m > 0 then
                self.mainSpeed = m
                if hasteRatio and self.nextMH > now then
                    self.nextMH = now + (self.nextMH - now) * hasteRatio
                end
            end
            if o and o > 0 then
                self.offSpeed = o
                self.isDualWielding = true
                if prevOff and prevOff > 0 and prevOff ~= o and self.nextOH > now then
                    self.nextOH = now + (self.nextOH - now) * (o / prevOff)
                end
            elseif ns.IsSecret(oh) then
                -- Keep dual-wield state only when off-hand speed is secret-locked;
                -- a readable `oh == nil` means an in-combat swap to 2H or shield!
                if self.isDualWielding and self.offSpeed and hasteRatio then
                    self.offSpeed = self.offSpeed * hasteRatio
                    if self.nextOH > now then
                        self.nextOH = now + (self.nextOH - now) * hasteRatio
                    end
                end
            else
                self.offSpeed = nil
                self.isDualWielding = false
            end
        end
        self:RefreshPetAttackSpeed()
    end

    if UnitRangedDamage then
        local okR, rSpd = pcall(UnitRangedDamage, self.unit)
        local r = okR and ns.SafeNumber(rSpd)
        if r and r > 0 then
            self.rangedSpeed = r
        end
    end

    -- Deadly Aspects secret-aura fallback detector (Quick Strikes / Quick Shots = +30% speed)
    if detectHasteProc and inCombat and ledger then
        local recentManualHaste = self:WasManuallyCast(nil, "Rapid Fire", now)
            or self:WasManuallyCast(nil, "Berserking", now)
            or self:WasManuallyCast(nil, "Slice and Dice", now)
            or self:WasManuallyCast(nil, "Blade Flurry", now)
            or ((now - self.lastReadableHasteTime) <= 0.30)

        if not recentManualHaste then
            local mhDropped = (prevMain and prevMain > 0 and self.mainSpeed and self.mainSpeed > 0)
                and ((self.mainSpeed / prevMain) >= 0.72 and (self.mainSpeed / prevMain) <= 0.81)
            local rngDropped = (prevRanged and prevRanged > 0 and self.rangedSpeed and self.rangedSpeed > 0)
                and ((self.rangedSpeed / prevRanged) >= 0.72 and (self.rangedSpeed / prevRanged) <= 0.81)
            local mhCandidate = mhDropped and (not rngDropped) and self.preCombatBuffNames["Aspect of the Beast"]
            local rngCandidate = rngDropped and (not mhDropped) and self.preCombatBuffNames["Aspect of the Hawk"]

            if mhCandidate or rngCandidate then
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
                                local def = SpellCatalog.KNOWN_BUFF_DEFAULTS[bName]
                                if def and ((def.meleeHaste or 0) >= 0.15 or (def.rangedHaste or 0) >= 0.15) then
                                    hasOtherReadableHaste = true
                                end
                            end
                        end
                    end
                end

                if sawSecretPlayerAura and not hasOtherReadableHaste then
                    local procName = mhCandidate and "Quick Strikes" or "Quick Shots"
                    local fallbackIcon = mhCandidate and 132111 or 132208
                    local _, spIcon = ns.GetSpellInfoSafe(procName)
                    local icon = spIcon or fallbackIcon
                    local effects = ns.BuffImpact and ns.BuffImpact:ResolveActivatedBuffEffects(nil, procName, "player", nil)
                    local linkedID = ledger:IdentifyRecentSecretAura(procName, icon, effects, now)
                    return {
                        timestamp      = now,
                        actorKey       = "player",
                        actorUnit      = "player",
                        spellName      = procName,
                        icon           = icon,
                        subText        = "+30% Speed",
                        sourceTag      = "HASTE_DELTA",
                        auraInstanceID = linkedID,
                        effects        = effects,
                    }
                end
            end
        end
    end
    return nil
end

function PlayerCombatState:RefreshWeaponState(inCombat)
    self.extraAttackGear = nil
    local foundEnchants = {}
    local sawReadableTooltip = false

    for s = 1, #EXTRA_ATTACK_SLOTS do
        local slot = EXTRA_ATTACK_SLOTS[s]
        local itemName = ns.GetEquippedItemName(slot)
        if itemName then
            for i = 1, #SpellCatalog.EXTRA_ATTACK_ITEMS do
                local def = SpellCatalog.EXTRA_ATTACK_ITEMS[i]
                if itemName:find(def.match, 1, true) then
                    local icon = (slot == 17) and ns.GetOffHandIcon() or ns.GetMainHandIcon()
                    if GetInventoryItemTexture then
                        local ok, tex = pcall(GetInventoryItemTexture, "player", slot)
                        if ok and not ns.IsSecret(tex) and tex then icon = tex end
                    end
                    self.extraAttackGear = {
                        label  = def.label,
                        icon   = icon,
                        swings = def.swings or 1,
                    }
                    break
                end
            end
            if self.extraAttackGear then break end
        end
    end

    if C_TooltipInfo and C_TooltipInfo.GetInventoryItem then
        for s = 1, #WEAPON_SLOTS do
            local slot = WEAPON_SLOTS[s]
            local ok, data = pcall(C_TooltipInfo.GetInventoryItem, "player", slot)
            if ok and not ns.IsSecret(data) and type(data) == "table" and not ns.IsSecret(data.lines) and type(data.lines) == "table" then
                for i = 1, #data.lines do
                    local line = data.lines[i]
                    if not ns.IsSecret(line) and type(line) == "table" then
                        local txt = ns.SafeString(line.leftText)
                        if txt and txt ~= "" then
                            sawReadableTooltip = true
                            local low = txt:lower()
                            for p = 1, #SpellCatalog.WEAPON_ENCHANT_PATTERNS do
                                local pat = SpellCatalog.WEAPON_ENCHANT_PATTERNS[p]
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

    if not inCombat or sawReadableTooltip or next(foundEnchants) ~= nil then
        wipe(self.activeWeaponEnchants)
        for k, v in pairs(foundEnchants) do
            self.activeWeaponEnchants[k] = v
        end
    end
end

function PlayerCombatState:UpdateStandingBuffFromCast(name, icon, ledger, now)
    ActorCombatState.UpdateStandingBuffFromCast(self, name, icon, ledger, now)
    local low = name:lower()
    for i = 1, #SpellCatalog.WEAPON_ENCHANT_PATTERNS do
        local pat = SpellCatalog.WEAPON_ENCHANT_PATTERNS[i]
        if low:find(pat.match, 1, true) then
            self.activeWeaponEnchants[pat.school] = { name = pat.name, icon = icon }
            return true -- consumed as temporary weapon enchant apply
        end
    end
    return false
end

function PlayerCombatState:RefreshKnownReactiveSpells()
    wipe(self.knownReactiveSpells)
    wipe(self.reactiveState)
    for i = 1, #SpellCatalog.REACTIVE_SPELL_NAMES do
        local spellName = SpellCatalog.REACTIVE_SPELL_NAMES[i]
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
                self.knownReactiveSpells[#self.knownReactiveSpells + 1] = {
                    id   = spellID,
                    name = name or spellName,
                    icon = icon,
                }
            end
        end
    end
    if C_Spell and C_Spell.IsSpellUsable then
        for i = 1, #self.knownReactiveSpells do
            local sp = self.knownReactiveSpells[i]
            local okU, usable = pcall(C_Spell.IsSpellUsable, sp.id)
            self.reactiveState[sp.id] = okU and ns.SafeBool(usable)
        end
    end
end

function PlayerCombatState:PollReactiveSpells(seedOnly, canEmit)
    if #self.knownReactiveSpells == 0 or not C_Spell or not C_Spell.IsSpellUsable then
        return nil
    end
    local triggered = nil
    for i = 1, #self.knownReactiveSpells do
        local sp = self.knownReactiveSpells[i]
        local okU, usable = pcall(C_Spell.IsSpellUsable, sp.id)
        local nowUsable = okU and ns.SafeBool(usable)
        local prev = self.reactiveState[sp.id]
        self.reactiveState[sp.id] = nowUsable

        if (not seedOnly) and canEmit and prev == false and nowUsable == true then
            triggered = triggered or {}
            triggered[#triggered + 1] = sp
        end
    end
    return triggered
end

function PlayerCombatState:RecordIncomingHitTaken(isBlock, now)
    local t = now or GetTime()
    if (t - self.lastHitTakenTime) > 0.25 then
        wipe(self.reflectHitCredits)
    end
    self.lastHitTakenTime = t
    for school in pairs(SpellCatalog.REFLECT_BUFFS_BY_SCHOOL) do
        self.reflectHitCredits[school] = math.min(4, (self.reflectHitCredits[school] or 0) + 1)
    end
    if isBlock then
        if (t - self.lastBlockTime) > 0.25 then
            wipe(self.reflectBlockCredits)
        end
        self.lastBlockTime = t
        for school in pairs(SpellCatalog.REFLECT_BUFFS_BY_SCHOOL) do
            self.reflectBlockCredits[school] = math.min(4, (self.reflectBlockCredits[school] or 0) + 1)
        end
    end
end

function PlayerCombatState:FindReflectSource(schoolMask, now)
    local list = SpellCatalog.REFLECT_BUFFS_BY_SCHOOL[schoolMask]
    if not list then return nil, nil end
    local tookHitRecently = ((now - self.lastHitTakenTime) <= 0.25) and ((self.reflectHitCredits[schoolMask] or 0) > 0)
    local blockedRecently = ((now - self.lastBlockTime) <= 0.25) and ((self.reflectBlockCredits[schoolMask] or 0) > 0)
    if not tookHitRecently and not blockedRecently then
        return nil, nil
    end
    for i = 1, #list do
        local entry = list[i]
        if self.preCombatBuffNames[entry.name] then
            if entry.requiresBlock then
                if blockedRecently then
                    self.reflectBlockCredits[schoolMask] = self.reflectBlockCredits[schoolMask] - 1
                    if (self.reflectHitCredits[schoolMask] or 0) > 0 then
                        self.reflectHitCredits[schoolMask] = self.reflectHitCredits[schoolMask] - 1
                    end
                    local _, icon = ns.GetSpellInfoSafe(entry.name)
                    return entry.name, icon
                end
            elseif tookHitRecently or blockedRecently then
                if (self.reflectHitCredits[schoolMask] or 0) > 0 then
                    self.reflectHitCredits[schoolMask] = self.reflectHitCredits[schoolMask] - 1
                elseif (self.reflectBlockCredits[schoolMask] or 0) > 0 then
                    self.reflectBlockCredits[schoolMask] = self.reflectBlockCredits[schoolMask] - 1
                end
                local _, icon = ns.GetSpellInfoSafe(entry.name)
                return entry.name, icon
            end
        end
    end
    return nil, nil
end

local function PlayerHasReadableHelpfulAura(wantName)
    if not wantName or not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then
        return false
    end
    for i = 1, 40 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
        if not ok or ns.IsSecret(aura) or not aura then break end
        local aName = ns.SafeString(aura.name)
        if aName and (aName == wantName or (ns.CleanSpellName(aName) == wantName)) then
            return true
        end
    end
    return false
end

function PlayerCombatState:FindOnHitSource(schoolMask, now)
    local swungRecently = (now - self.lastMHSwing) <= 0.25
        or (now - self.lastOHSwing) <= 0.25
        or (now - self.lastPlayerCastTime) <= 0.25
    if not swungRecently then
        return nil, nil
    end
    if schoolMask == 2 then
        for i = 1, #SpellCatalog.ONHIT_SEAL_BUFFS do
            local sealName = SpellCatalog.ONHIT_SEAL_BUFFS[i]
            if self.preCombatBuffNames[sealName] then
                local _, icon = ns.GetSpellInfoSafe(sealName)
                return sealName, icon
            end
        end
    end
    local ench = self.activeWeaponEnchants[schoolMask]
    if not ench and (now - self.lastWeaponEnchCheckAt) >= 1.50 then
        self.lastWeaponEnchCheckAt = now
        if GetWeaponEnchantInfo then
            local okE, hasMH, _, _, _, hasOH = pcall(GetWeaponEnchantInfo)
            if okE and (ns.SafeBool(hasMH) or ns.SafeBool(hasOH)) then
                self:RefreshWeaponState(true)
                ench = self.activeWeaponEnchants[schoolMask]
            end
        end
    end
    if ench then
        return ench.name, ench.icon
    end
    local totemList = SpellCatalog.ONHIT_TOTEM_BUFFS_BY_SCHOOL[schoolMask]
    if totemList then
        for i = 1, #totemList do
            local tDef = totemList[i]
            if self.preCombatBuffNames[tDef.buff] or PlayerHasReadableHelpfulAura(tDef.buff) then
                local _, icon = ns.GetSpellInfoSafe(tDef.name)
                return tDef.name, icon or ns.GetMainHandIcon()
            end
        end
    end
    return nil, nil
end

function PlayerCombatState:EvaluateMeleeSwing(signal, isGrouped)
    if signal and signal:IsSpellOnlyMiss() then
        return nil, nil
    end
    local now = signal.timestamp

    -- Authoritative native path (WoW Forever PLAYER_SWING event)
    if self.hasNativeSwingEvents then
        self:PrunePendingNativeSwings(now)
        local q = self.pendingNativeSwings
        if #q > 0 then
            local entry = table.remove(q, 1)
            if entry.hand == "oh" then
                return self:BuildImpactEvent(signal, "Off Hand", ns.GetOffHandIcon(), "native_oh", false), nil
            else
                local label = self.isDualWielding and "Main Hand" or "Melee"
                return self:BuildImpactEvent(signal, label, ns.GetMainHandIcon(), "native_mh", false), nil
            end
        end
        if self.extraSwingCredits > 0 and now <= self.extraSwingExpires then
            self.extraSwingCredits = self.extraSwingCredits - 1
            local label = self.isDualWielding and "Main Hand" or "Melee"
            return self:BuildImpactEvent(signal, label, ns.GetMainHandIcon(), "mh_extra", false), nil
        end
        return nil, nil
    end

    if not self:IsAutoAttacking() then
        return nil, nil
    end
    local mhTol = math.min(0.22, math.max(0.15, (self.mainSpeed or 2.0) * 0.12))
    local mhDue = (self.lastMHSwing == 0) or (now >= (self.nextMH - mhTol))

    local ohDue = false
    if self.isDualWielding and self.offSpeed then
        local ohTol = math.min(0.22, math.max(0.15, self.offSpeed * 0.12))
        ohDue = (self.lastOHSwing == 0) or (now >= (self.nextOH - ohTol))
    end

    if self.extraSwingCredits > 0 and now <= self.extraSwingExpires and (not mhDue) and (not ohDue) then
        self.extraSwingCredits = self.extraSwingCredits - 1
        local label = self.isDualWielding and "Main Hand" or "Melee"
        return self:BuildImpactEvent(signal, label, ns.GetMainHandIcon(), "mh_extra", false), nil
    end

    local hasPet = false
    if UnitExists then
        local okP, p = pcall(UnitExists, self.petUnit or "pet")
        hasPet = okP and ns.SafeBool(p)
    end
    if (not isGrouped) and self.extraAttackGear and (not hasPet) and self.lastMHSwing > 0
        and (now - self.lastMHSwing) <= 0.16 and (not ohDue) then
        if (now - self.lastExtraAttackTime) > 0.25 then
            self.lastExtraAttackTime = now
            local label = self.isDualWielding and "Main Hand" or "Melee"
            local extraProcSpec = {
                timestamp   = now,
                actorKey    = self.actorKey,
                actorUnit   = self.unit,
                spellName   = self.extraAttackGear.label,
                icon        = self.extraAttackGear.icon,
                subText     = "+1 Attack",
                sourceTag   = "EXTRA_SWING",
                extraSwings = 1,
            }
            return self:BuildImpactEvent(signal, label, ns.GetMainHandIcon(), "mh_extra", false), extraProcSpec
        end
    end

    if (not mhDue) and (not ohDue) then
        return nil, nil
    end

    if self.isDualWielding and self.offSpeed then
        if mhDue and ohDue then
            if (now - self.nextMH) > 0.5 and (now - self.nextOH) > 0.5 then
                self:AdvanceMainHandSwing(now)
                self.nextOH = now + math.min(0.35, self.offSpeed * 0.25)
                return self:BuildImpactEvent(signal, "Main Hand", ns.GetMainHandIcon(), "mh", false), nil
            end
            if math.abs(now - self.nextOH) < math.abs(now - self.nextMH) then
                self:AdvanceOffHandSwing(now)
                return self:BuildImpactEvent(signal, "Off Hand", ns.GetOffHandIcon(), "oh", false), nil
            else
                self:AdvanceMainHandSwing(now)
                return self:BuildImpactEvent(signal, "Main Hand", ns.GetMainHandIcon(), "mh", false), nil
            end
        elseif ohDue then
            self:AdvanceOffHandSwing(now)
            return self:BuildImpactEvent(signal, "Off Hand", ns.GetOffHandIcon(), "oh", false), nil
        else
            self:AdvanceMainHandSwing(now)
            return self:BuildImpactEvent(signal, "Main Hand", ns.GetMainHandIcon(), "mh", false), nil
        end
    end

    self:AdvanceMainHandSwing(now)
    return self:BuildImpactEvent(signal, "Melee", ns.GetMainHandIcon(), "melee", false), nil
end

function PlayerCombatState:EvaluatePetSwing(signal)
    if (signal and signal:IsSpellOnlyMiss()) or (not self:IsPetAttackingTarget()) then
        return nil, nil
    end
    local now = signal.timestamp
    local spd = self.petSpeed or 2.0
    local tol = math.min(0.40, math.max(0.24, spd * 0.22))
    if (self.lastPetSwing == 0) or (now >= (self.nextPetSwing - tol)) then
        self:AdvancePetSwing(now)
        if ns.db and ns.db.filterPetHits then
            return nil, "pet_swing_filter"
        end
        return self:BuildImpactEvent(signal, "Pet", ns.GetPetIconSafe(), "pet_swing", true), nil
    end
    return nil, nil
end

function PlayerCombatState:EvaluateSoloHastedSwing(signal, isGrouped)
    if isGrouped or (signal and signal:IsSpellOnlyMiss()) then return nil, nil end
    local now = signal.timestamp
    local bestKind = nil
    local bestRatio = 0.62

    if (not self.hasNativeSwingEvents) and self:IsAutoAttacking() then
        if self.lastMHSwing > 0 and self.mainSpeed and self.mainSpeed > 0 then
            local r = (now - self.lastMHSwing) / self.mainSpeed
            if r >= bestRatio then
                bestRatio = r
                bestKind = "mh"
            end
        end
        if self.isDualWielding and self.offSpeed and self.offSpeed > 0 and self.lastOHSwing > 0 then
            local r = (now - self.lastOHSwing) / self.offSpeed
            if r >= bestRatio then
                bestRatio = r
                bestKind = "oh"
            end
        end
    end

    if self:IsPetAttackingTarget() and self.lastPetSwing > 0 then
        local pSpd = self.petSpeed or 2.0
        if pSpd > 0 then
            local r = (now - self.lastPetSwing) / pSpd
            if r >= bestRatio then
                bestRatio = r
                bestKind = "pet"
            end
        end
    end

    if bestKind == "mh" then
        self:AdvanceMainHandSwing(now)
        local label = self.isDualWielding and "Main Hand" or "Melee"
        return self:BuildImpactEvent(signal, label, ns.GetMainHandIcon(), "mh_haste", false), nil
    elseif bestKind == "oh" then
        self:AdvanceOffHandSwing(now)
        return self:BuildImpactEvent(signal, "Off Hand", ns.GetOffHandIcon(), "oh_haste", false), nil
    elseif bestKind == "pet" then
        self:AdvancePetSwing(now)
        if ns.db and ns.db.filterPetHits then
            return nil, "pet_swing_filter"
        end
        return self:BuildImpactEvent(signal, "Pet", ns.GetPetIconSafe(), "pet_haste", true), nil
    end
    return nil, nil
end

function PlayerCombatState:DebugMeleeSummary(now, isGrouped)
    local cur6603 = tostring(IsCurrentAutoAttackSpell())
    local dMH = self.lastMHSwing > 0 and string.format("%.2f", now - self.nextMH) or "first"
    local dOH = (self.isDualWielding and self.offSpeed)
        and (self.lastOHSwing > 0 and string.format("%.2f", now - self.nextOH) or "first")
        or "none"
    local enemy = ns.GetActiveEnemyUnit() or "none"
    local pRng = self:CheckPetMeleeRange(enemy ~= "none" and enemy or nil)
    return string.format(
        "u=%s auto=%s cur6603=%s native=%s q=%d spd=%.2f/%s pSpd=%.2f dMH=%s dOH=%s petTgt=%s petRng=%s grp=%s",
        enemy,
        tostring(self.isAutoAttacking),
        cur6603,
        tostring(self.hasNativeSwingEvents),
        #(self.pendingNativeSwings or {}),
        self.mainSpeed or 0,
        self.offSpeed and string.format("%.2f", self.offSpeed) or "-",
        self.petSpeed or 0,
        dMH,
        dOH,
        tostring(self:IsPetAttackingTarget()),
        pRng == nil and "?" or tostring(pRng),
        tostring(isGrouped)
    )
end
