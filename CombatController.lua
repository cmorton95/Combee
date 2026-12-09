local ADDON, ns = ...

--------------------------------------------------------------------------------
-- CombatController & ActorCombatState — Central OOP Event Hub & Module Bus
--
-- Responsibilities:
--   1. Ingests raw WoW combat/spell/aura/equipment events for the local player,
--      pet, active target, and tracked party/raid group members.
--   2. Delegates state calculations and causal attribution to `ActorCombatState`,
--      `CombatLedger`, and `CombatEvent` subclasses (`CastEvent`, `DoTEvent`,
--      `DamageEvent`, `DoTTickEvent`, `MissEvent`, `AuraEvent`, `ProcEvent`).
--   3. Records all events into a single primary `CombatLedger`.
--   4. Dispatches live `CombatEvent` instances and combat lifecycle hooks out
--      to dynamically registered feature modules (gated by feature toggles).
--------------------------------------------------------------------------------

local CleanSpellName = ns.CleanSpellName
local SafeRegister = ns.SafeRegister
local SafeRegisterUnit = ns.SafeRegisterUnit
local SpellCatalog = ns.SpellCatalog

local CombatSignal = ns.CombatSignal
local CastEvent    = ns.CastEvent
local DamageEvent  = ns.DamageEvent
local DoTTickEvent = ns.DoTTickEvent
local MissEvent    = ns.MissEvent
local CombatLedger = ns.CombatLedger

--------------------------------------------------------------------------------
-- Helper environmental predicates (secret-safe)
--------------------------------------------------------------------------------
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

local function IsInInstanceSafe()
    if IsInInstance then
        local ok, inInst, instType = pcall(IsInInstance)
        if ok and ns.SafeBool(inInst) then
            local t = ns.SafeString(instType)
            return t ~= nil and t ~= "none"
        end
    end
    return false
end

local function ShouldAcceptCombatUnit(unit)
    if unit ~= "target" and unit ~= "softenemy" then return false end
    if ns.IsUnitLiveHostile("target") then
        return unit == "target"
    end
    if ns.IsUnitLiveHostile("softenemy") then
        return unit == "softenemy"
    end
    if ns.IsUnitHostile("target") then
        return unit == "target"
    end
    return unit == "softenemy" and ns.IsUnitHostile("softenemy")
end

--------------------------------------------------------------------------------
-- ActorCombatState: Encapsulates live combat clocks, speeds & gear for an actor
--------------------------------------------------------------------------------
local ActorCombatState = ns.Class("ActorCombatState")
ns.ActorCombatState = ActorCombatState

function ActorCombatState:Init(actorKey, unit, isLocal)
    self.actorKey              = actorKey or "player"
    self.unit                  = unit or "player"
    self.petUnit               = isLocal and "pet" or nil
    self.isLocal               = (isLocal == true)
    self.guid                  = nil
    self.name                  = nil
    self.classFile             = nil
    self.level                 = nil

    -- Swing clocks & speeds
    self.isAutoAttacking       = false
    self.mainSpeed             = isLocal and 2.0 or 2.2
    self.offSpeed              = nil
    self.rangedSpeed           = nil
    self.petSpeed              = 2.0
    self.isDualWielding        = false
    self.nextMH                = 0
    self.nextOH                = 0
    self.lastMHSwing           = 0
    self.lastOHSwing           = 0
    self.nextPetSwing          = 0
    self.lastPetSwing          = 0
    self.extraSwingCredits     = 0
    self.extraSwingExpires     = 0
    self.lastExtraAttackTime   = 0

    -- Action & incoming-hit correlation timestamps
    self.lastPlayerActionTime  = 0
    self.lastPlayerCastTime    = 0
    self.lastPetCastTime       = 0
    self.lastHitTakenTime      = 0
    self.lastBlockTime         = 0
    self.lastReadableHasteTime = 0

    -- Group cast-duration correlation state
    self.activeCastStart       = nil
    self.activeCastStoppedAt   = nil
    self.lastCastEvent         = nil
    self.lastHelpfulAuraAt     = 0
    self.pendingAuraTimer      = nil

    -- Equipment, standing pre-combat buffs & reactive usability
    self.extraAttackGear       = nil
    self.activeWeaponEnchants  = {} -- [schoolMask] = { name = ..., icon = ... }
    self.preCombatBuffNames    = {} -- [buffName] = true
    self.preCombatBuffs        = {} -- [buffName] = scanned record
    self.hasPreCombatScan      = false
    self.recentSentByID        = {}
    self.recentSentByName      = {}
    self.lastSentTargetName    = nil
    self.knownReactiveSpells   = {}
    self.reactiveState         = {}
end

function ActorCombatState:CancelTimers()
    if self.pendingAuraTimer then
        self.pendingAuraTimer:Cancel()
        self.pendingAuraTimer = nil
    end
end

function ActorCombatState:ResetSwingTimers(now)
    local t = now or GetTime()
    self.nextMH            = t
    self.nextOH            = self.isDualWielding and (t + 0.05) or 0
    self.lastMHSwing       = 0
    self.lastOHSwing       = 0
    self.nextPetSwing      = t
    self.lastPetSwing      = 0
    self.extraSwingCredits = 0
    self.extraSwingExpires = 0
end

function ActorCombatState:AdvanceMainHandSwing(now)
    self.lastMHSwing = now
    self.nextMH = now + (self.mainSpeed or 2.0)
end

function ActorCombatState:GrantExtraSwings(count, now)
    local t = now or GetTime()
    if (t - self.lastExtraAttackTime) <= 0.20 then
        return false
    end
    self.lastExtraAttackTime = t
    local n = ns.SafeNumber(count) or 1
    if n < 1 then n = 1 end
    self.extraSwingCredits = math.min(4, (self.extraSwingCredits or 0) + n)
    self.extraSwingExpires = t + 0.65
    return true
end

function ActorCombatState:RecordSpellSent(spellID, targetName, now)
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

function ActorCombatState:WasManuallyCast(spellID, spellName, now)
    local t = now or GetTime()
    if spellID and self.recentSentByID[spellID] and (t - self.recentSentByID[spellID]) <= 2.5 then
        return true
    end
    if spellName and self.recentSentByName[spellName] and (t - self.recentSentByName[spellName]) <= 2.5 then
        return true
    end
    return false
end

function ActorCombatState:IsAutoAttacking()
    if self.isAutoAttacking then return true end
    if C_Spell and C_Spell.IsCurrentSpell then
        local ok, v = pcall(C_Spell.IsCurrentSpell, ns.SPELL_AUTO_ATTACK)
        if ok and ns.SafeBool(v) then return true end
    elseif IsCurrentSpell then
        local ok, v = pcall(IsCurrentSpell, ns.SPELL_AUTO_ATTACK)
        if ok and ns.SafeBool(v) then return true end
    end
    return false
end

function ActorCombatState:IsPetAttackingTarget()
    if not UnitExists then return false end
    local pUnit = self.petUnit or "pet"
    local okP, hasPet = pcall(UnitExists, pUnit)
    if not okP or not ns.SafeBool(hasPet) then return false end
    if UnitIsDeadOrGhost then
        local okD, dead = pcall(UnitIsDeadOrGhost, pUnit)
        if okD and ns.SafeBool(dead) then return false end
    end
    local enemyUnit = ns.GetActiveEnemyUnit()
    if enemyUnit and UnitIsUnit then
        local ptUnit = pUnit .. "target"
        local okPT, hasPT = pcall(UnitExists, ptUnit)
        if okPT and ns.SafeBool(hasPT) then
            local okU, same = pcall(UnitIsUnit, ptUnit, enemyUnit)
            if okU and not ns.IsSecret(same) then
                return same == true
            end
        end
    end
    return (GetTime() - self.lastPetCastTime) <= 2.5
end

function ActorCombatState:RefreshPetAttackSpeed()
    if not UnitAttackSpeed or not UnitExists then return end
    local pUnit = self.petUnit
    if not pUnit then return end
    local okPE, hasPet = pcall(UnitExists, pUnit)
    if not okPE or not ns.SafeBool(hasPet) then return end

    local prevPet = self.petSpeed
    local now = GetTime()
    local okP, pSpd = pcall(UnitAttackSpeed, pUnit)
    local ps = okP and ns.SafeNumber(pSpd)
    if ps and ps > 0 then
        self.petSpeed = ps
        if self.isLocal and prevPet and prevPet > 0 and prevPet ~= ps and self.nextPetSwing > now then
            self.nextPetSwing = now + (self.nextPetSwing - now) * (ps / prevPet)
        end
    end
end

function ActorCombatState:RefreshAttackSpeeds(inCombat, detectHasteProc, ledger)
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
                if self.isLocal and hasteRatio and self.nextMH > now then
                    self.nextMH = now + (self.nextMH - now) * hasteRatio
                end
            end
            if o and o > 0 then
                self.offSpeed = o
                self.isDualWielding = true
                if self.isLocal and prevOff and prevOff > 0 and prevOff ~= o and self.nextOH > now then
                    self.nextOH = now + (self.nextOH - now) * (o / prevOff)
                end
            elseif self.isLocal and (inCombat or ns.IsSecret(oh)) then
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
    if self.isLocal and detectHasteProc and inCombat and ledger then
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

function ActorCombatState:RefreshWeaponState(inCombat)
    if not self.isLocal then return end
    self.extraAttackGear = nil
    local foundEnchants = {}
    local sawReadableTooltip = false

    for _, slot in ipairs({ 16, 17, 13, 14 }) do
        local itemName = ns.GetEquippedItemName(slot)
        if itemName then
            for _, def in ipairs(SpellCatalog.EXTRA_ATTACK_ITEMS) do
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
                            for _, pat in ipairs(SpellCatalog.WEAPON_ENCHANT_PATTERNS) do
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

function ActorCombatState:UpdateStandingBuffFromCast(name, icon)
    if name:find("^Seal of ") then
        for bName in pairs(self.preCombatBuffNames) do
            if bName:find("^Seal of ") then self.preCombatBuffNames[bName] = nil end
        end
        self.preCombatBuffNames[name] = true
        return false
    elseif name == "Judgement" or name:find("^Judgement of ") then
        for bName in pairs(self.preCombatBuffNames) do
            if bName:find("^Seal of ") then self.preCombatBuffNames[bName] = nil end
        end
        return false
    elseif name:find(" Aura$") then
        for bName in pairs(self.preCombatBuffNames) do
            if bName:find(" Aura$") then self.preCombatBuffNames[bName] = nil end
        end
        self.preCombatBuffNames[name] = true
        return false
    elseif name:find("^Aspect of ") then
        for bName in pairs(self.preCombatBuffNames) do
            if bName:find("^Aspect of ") then self.preCombatBuffNames[bName] = nil end
        end
        self.preCombatBuffNames[name] = true
        return false
    elseif name == "Lightning Shield" or name == "Thorns" or name == "Fire Shield" or name == "Molten Armor" or name == "Holy Shield" then
        self.preCombatBuffNames[name] = true
        return false
    end

    local low = name:lower()
    for _, pat in ipairs(SpellCatalog.WEAPON_ENCHANT_PATTERNS) do
        if low:find(pat.match, 1, true) then
            self.activeWeaponEnchants[pat.school] = { name = pat.name, icon = icon }
            return true -- consumed as temporary weapon enchant apply
        end
    end
    return false
end

function ActorCombatState:RefreshKnownReactiveSpells()
    wipe(self.knownReactiveSpells)
    wipe(self.reactiveState)
    for _, spellName in ipairs(SpellCatalog.REACTIVE_SPELL_NAMES) do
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

function ActorCombatState:PollReactiveSpells(seedOnly, canEmit)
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

function ActorCombatState:FindReflectSource(schoolMask, now)
    local list = SpellCatalog.REFLECT_BUFFS_BY_SCHOOL[schoolMask]
    if not list then return nil, nil end
    local tookHitRecently = (now - self.lastHitTakenTime) <= 0.25
    local blockedRecently = (now - self.lastBlockTime) <= 0.25
    if not tookHitRecently and not blockedRecently then
        return nil, nil
    end
    for i = 1, #list do
        local entry = list[i]
        if self.preCombatBuffNames[entry.name] then
            if (not entry.requiresBlock) or blockedRecently then
                local _, icon = ns.GetSpellInfoSafe(entry.name)
                return entry.name, icon
            end
        end
    end
    return nil, nil
end

function ActorCombatState:FindOnHitSource(schoolMask, now)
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
    if ench then
        return ench.name, ench.icon
    end
    return nil, nil
end

local function CreateSignalImpactEvent(signal, spellName, icon, via, isPet)
    if signal.isMiss then
        return MissEvent:New({
            timestamp  = signal.timestamp,
            actorKey   = "player",
            actorUnit  = isPet and "pet" or "player",
            ownerUnit  = "player",
            isPet      = (isPet == true),
            targetUnit = signal.unitTarget,
            targetName = signal.targetName,
            targetKey  = signal.targetKey,
            targetType = signal.targetType,
            spellName  = spellName,
            icon       = icon,
            school     = signal.schoolMask or 1,
            missAction = signal.action,
            missType   = signal.missLabel,
            via        = via,
        })
    end
    return DamageEvent:New({
        timestamp  = signal.timestamp,
        actorKey   = "player",
        actorUnit  = isPet and "pet" or "player",
        ownerUnit  = "player",
        isPet      = (isPet == true),
        targetUnit = signal.unitTarget,
        targetName = signal.targetName,
        targetKey  = signal.targetKey,
        targetType = signal.targetType,
        spellName  = spellName,
        icon       = icon,
        school     = signal.schoolMask or 1,
        amount     = signal.amount,
        isCrit     = signal.isCrit,
        via        = via,
    })
end

function ActorCombatState:MatchMeleeSwing(signal, isGrouped)
    if not self:IsAutoAttacking() then
        return nil, nil
    end
    local now = signal.timestamp
    local mhTol = math.min(0.22, math.max(0.15, (self.mainSpeed or 2.0) * 0.12))
    local mhDue = (self.lastMHSwing == 0) or (now >= (self.nextMH - mhTol))

    local ohDue = false
    if self.isDualWielding and self.offSpeed then
        local ohTol = math.min(0.22, math.max(0.15, self.offSpeed * 0.12))
        ohDue = (self.lastOHSwing == 0) or (now >= (self.nextOH - ohTol))
    end

    if self.extraSwingCredits > 0 and now <= self.extraSwingExpires and (not mhDue) and (not ohDue) then
        self.extraSwingCredits = self.extraSwingCredits - 1
        local label = (self.isDualWielding and ns.db and ns.db.trackOffHand) and "Main Hand" or "Melee"
        return CreateSignalImpactEvent(signal, label, ns.GetMainHandIcon(), "mh_extra", false), nil
    end

    local hasPet = false
    if UnitExists then
        local okP, p = pcall(UnitExists, "pet")
        hasPet = okP and ns.SafeBool(p)
    end
    if (not isGrouped) and self.extraAttackGear and (not hasPet) and self.lastMHSwing > 0
        and (now - self.lastMHSwing) <= 0.16 and (not ohDue) then
        if (now - self.lastExtraAttackTime) > 0.25 then
            self.lastExtraAttackTime = now
            local label = (self.isDualWielding and ns.db and ns.db.trackOffHand) and "Main Hand" or "Melee"
            local extraProcSpec = {
                timestamp   = now,
                actorKey    = "player",
                actorUnit   = "player",
                spellName   = self.extraAttackGear.label,
                icon        = self.extraAttackGear.icon,
                subText     = "+1 Attack",
                sourceTag   = "EXTRA_SWING",
                extraSwings = 1,
            }
            return CreateSignalImpactEvent(signal, label, ns.GetMainHandIcon(), "mh_extra", false), extraProcSpec
        end
    end

    if (not mhDue) and (not ohDue) then
        return nil, nil
    end

    if self.isDualWielding and self.offSpeed and ns.db and ns.db.trackOffHand then
        if mhDue and ohDue then
            if (now - self.nextMH) > 0.5 and (now - self.nextOH) > 0.5 then
                self.lastMHSwing = now
                self.nextMH = now + self.mainSpeed
                self.nextOH = now + math.min(0.35, self.offSpeed * 0.25)
                return CreateSignalImpactEvent(signal, "Main Hand", ns.GetMainHandIcon(), "mh", false), nil
            end
            if math.abs(now - self.nextOH) < math.abs(now - self.nextMH) then
                self.lastOHSwing = now
                self.nextOH = now + self.offSpeed
                return CreateSignalImpactEvent(signal, "Off Hand", ns.GetOffHandIcon(), "oh", false), nil
            else
                self.lastMHSwing = now
                self.nextMH = now + self.mainSpeed
                return CreateSignalImpactEvent(signal, "Main Hand", ns.GetMainHandIcon(), "mh", false), nil
            end
        elseif ohDue then
            self.lastOHSwing = now
            self.nextOH = now + self.offSpeed
            return CreateSignalImpactEvent(signal, "Off Hand", ns.GetOffHandIcon(), "oh", false), nil
        else
            self.lastMHSwing = now
            self.nextMH = now + self.mainSpeed
            return CreateSignalImpactEvent(signal, "Main Hand", ns.GetMainHandIcon(), "mh", false), nil
        end
    end

    if (not mhDue) and ohDue then
        self.lastOHSwing = now
        self.nextOH = now + self.offSpeed
        return CreateSignalImpactEvent(signal, "Melee", ns.GetOffHandIcon(), "oh", false), nil
    end

    self.lastMHSwing = now
    self.nextMH = now + self.mainSpeed
    return CreateSignalImpactEvent(signal, "Melee", ns.GetMainHandIcon(), "melee", false), nil
end

function ActorCombatState:MatchPetSwing(signal)
    if not self:IsPetAttackingTarget() then
        return nil, nil
    end
    local now = signal.timestamp
    local spd = self.petSpeed or 2.0
    local tol = math.min(0.40, math.max(0.24, spd * 0.22))
    if (self.lastPetSwing == 0) or (now >= (self.nextPetSwing - tol)) then
        self.lastPetSwing = now
        self.nextPetSwing = now + spd
        if ns.db and ns.db.filterPetHits then
            return nil, "pet_swing_filter"
        end
        return CreateSignalImpactEvent(signal, "Pet", ns.GetPetIconSafe(), "pet_swing", true), nil
    end
    return nil, nil
end

function ActorCombatState:MatchSoloHastedSwing(signal, isGrouped)
    if isGrouped then return nil, nil end
    local now = signal.timestamp
    local bestKind = nil
    local bestRatio = 0.62

    if self:IsAutoAttacking() then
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
        self.lastMHSwing = now
        self.nextMH = now + self.mainSpeed
        local label = (self.isDualWielding and ns.db and ns.db.trackOffHand) and "Main Hand" or "Melee"
        return CreateSignalImpactEvent(signal, label, ns.GetMainHandIcon(), "mh_haste", false), nil
    elseif bestKind == "oh" then
        self.lastOHSwing = now
        self.nextOH = now + self.offSpeed
        local label = (ns.db and ns.db.trackOffHand) and "Off Hand" or "Melee"
        return CreateSignalImpactEvent(signal, label, ns.GetOffHandIcon(), "oh_haste", false), nil
    elseif bestKind == "pet" then
        self.lastPetSwing = now
        self.nextPetSwing = now + (self.petSpeed or 2.0)
        if ns.db and ns.db.filterPetHits then
            return nil, "pet_swing_filter"
        end
        return CreateSignalImpactEvent(signal, "Pet", ns.GetPetIconSafe(), "pet_haste", true), nil
    end
    return nil, nil
end

function ActorCombatState:DebugMeleeSummary(now, isGrouped)
    local cur6603 = "nil"
    if C_Spell and C_Spell.IsCurrentSpell then
        local ok, v = pcall(C_Spell.IsCurrentSpell, ns.SPELL_AUTO_ATTACK)
        if ok then cur6603 = tostring(ns.SafeBool(v)) end
    elseif IsCurrentSpell then
        local ok, v = pcall(IsCurrentSpell, ns.SPELL_AUTO_ATTACK)
        if ok then cur6603 = tostring(ns.SafeBool(v)) end
    end
    local dMH = self.lastMHSwing > 0 and string.format("%.2f", now - self.nextMH) or "first"
    local dOH = (self.isDualWielding and self.offSpeed)
        and (self.lastOHSwing > 0 and string.format("%.2f", now - self.nextOH) or "first")
        or "none"
    local enemy = ns.GetActiveEnemyUnit() or "none"
    return string.format(
        "u=%s auto=%s cur6603=%s spd=%.2f/%s pSpd=%.2f dMH=%s dOH=%s petTgt=%s grp=%s",
        enemy,
        tostring(self.isAutoAttacking),
        cur6603,
        self.mainSpeed or 0,
        self.offSpeed and string.format("%.2f", self.offSpeed) or "-",
        self.petSpeed or 0,
        dMH,
        dOH,
        tostring(self:IsPetAttackingTarget()),
        tostring(isGrouped)
    )
end

--------------------------------------------------------------------------------
-- CombatController: Central Event Orchestrator & Pluggable Feature Module Bus
--------------------------------------------------------------------------------
local CombatControllerClass = ns.Class("CombatController")

function CombatControllerClass:Init()
    self.ledger                      = CombatLedger:New()
    self.playerState                 = ActorCombatState:New("player", "player", true)
    self.groupActors                 = {} -- [unitToken] = ActorCombatState
    self.guidToGroupUnit             = {} -- [guid] = unitToken
    self.shortNameToGroupUnit        = {} -- [shortName] = unitToken
    self.petUnitToOwnerUnit          = {} -- [petUnitToken] = ownerUnitToken
    self.groupTrackingActive         = false
    self.pendingPostCombatRosterSync = false

    -- Registered feature modules
    self.modulesByKey                = {} -- [key] = spec
    self.moduleOrder                 = {} -- sorted array of specs

    -- C_DamageMeter synchronization & post-combat finalization state
    self.inCombat                    = false
    self.eventsRegistered            = false
    self.skipFirstEnteringWorld      = false
    self.dmTotals                    = {} -- [spellKey] = last non-secret totalAmount
    self.dmLockedInCombat            = false
    self.sawSessionUpdateInCombat    = false
    self.lastSessionUpdateTime       = 0
    self.lastFinalizedNativeID       = nil
    self.lastFinalizedGroupTotal     = 0
    self.lastFinalizedPlayerPhase    = nil -- { id = nativeSessionID, entries = tbl }
    self.lastSummarySignature        = nil
    self.pendingPostFinalize         = false
    self.postFinalizeTicker          = nil
    self.postFinalizeAttempts        = 0
    self.outOfCombatAuraTimer        = nil
    self.lastDotAuraScanBySchool     = {}

    -- Dedicated WoW event listener frames (instantiated in :Start())
    self.frames                      = {}
end

--------------------------------------------------------------------------------
-- Pluggable Module Registry & Outbound Dispatch
--------------------------------------------------------------------------------
function CombatControllerClass:RegisterModule(spec)
    if type(spec) ~= "table" or type(spec.key) ~= "string" or spec.key == "" then
        return
    end
    if not self.modulesByKey[spec.key] then
        self.moduleOrder[#self.moduleOrder + 1] = spec
    else
        for i = 1, #self.moduleOrder do
            if self.moduleOrder[i].key == spec.key then
                self.moduleOrder[i] = spec
                break
            end
        end
    end
    self.modulesByKey[spec.key] = spec
    table.sort(self.moduleOrder, function(a, b)
        local oa, ob = a.order or 100, b.order or 100
        if oa ~= ob then return oa < ob end
        return (a.key or "") < (b.key or "")
    end)
end

function CombatControllerClass:IsModuleActive(spec)
    if not spec or not spec.module then return false end
    if spec.featureKey and not ns.IsFeatureActive(spec.featureKey) then
        return false
    end
    if spec.isEnabled and spec.isEnabled() == false then
        return false
    end
    return true
end

function CombatControllerClass:DispatchEvent(combatEvent)
    if not combatEvent then return end
    for i = 1, #self.moduleOrder do
        local spec = self.moduleOrder[i]
        if self:IsModuleActive(spec) then
            local mod = spec.module
            if mod.OnCombatEvent then
                mod:OnCombatEvent(combatEvent, self.ledger)
            end
        end
    end
end

function CombatControllerClass:DispatchLifecycle(hookName, ...)
    for i = 1, #self.moduleOrder do
        local spec = self.moduleOrder[i]
        if self:IsModuleActive(spec) then
            local mod = spec.module
            local fn = mod[hookName]
            if fn then
                fn(mod, ...)
            end
        end
    end
end

function CombatControllerClass:RecordAndDispatch(combatEvent)
    if not combatEvent then return nil end
    if not combatEvent.id then
        self.ledger:Record(combatEvent)
    end
    self:DispatchEvent(combatEvent)
    return combatEvent
end

function CombatControllerClass:EmitProc(spec)
    local procEv = self.ledger:TryRecordProc(spec)
    if not procEv then return nil end

    if procEv:BelongsToLocalPlayer() and not procEv.silentFeed then
        ns.Debug("PROC [%s]: %s%s", procEv.sourceTag or "?", procEv.spellName, procEv.subText and (" (" .. procEv.subText .. ")") or "")
        -- Activate buff interval when proc was detected via non-AURA signal (USABLE, GLOW, CTU_*, HASTE_DELTA, PROC_CAST)
        if procEv.sourceTag ~= "AURA" and procEv.sourceTag ~= "AURA_REFRESH" and ns.BuffImpact then
            local effects = spec.effects or ns.BuffImpact:ResolveActivatedBuffEffects(procEv.spellID, procEv.spellName, "player", nil)
            if effects then
                self.ledger:ActivateActorBuff({
                    timestamp      = procEv.timestamp,
                    actorKey       = "player",
                    actorUnit      = "player",
                    spellID        = procEv.spellID,
                    spellName      = procEv.spellName,
                    icon           = procEv.icon,
                    auraInstanceID = procEv.auraInstanceID,
                    effects        = effects,
                    startLead      = 0.05,
                })
            end
        end
    end

    self:DispatchEvent(procEv)
    return procEv
end

--------------------------------------------------------------------------------
-- Combat State Predicates & Out-of-Combat Baseline Scanning
--------------------------------------------------------------------------------
function CombatControllerClass:IsInCombat()
    return self.inCombat
end

function CombatControllerClass:IsStrictlyInCombat()
    if IsOnTaxi() then return false end
    if self.inCombat or self.playerState.isAutoAttacking then return true end
    if UnitAffectingCombat then
        local ok, c = pcall(UnitAffectingCombat, "player")
        if ok and ns.SafeBool(c) then return true end
    end
    return false
end

function CombatControllerClass:IsMyActiveCombat()
    if self:IsStrictlyInCombat() then return true end
    if IsOnTaxi() then return false end
    return (GetTime() - self.playerState.lastPlayerActionTime) <= 3.0
end

function CombatControllerClass:CaptureActiveEnemyContext()
    local u = ns.GetActiveEnemyUnit()
    local enemyName = u and ns.SafeUnitName(u) or nil
    local targetType = ns.BuffImpact and ns.BuffImpact:RefreshCurrentTargetCreatureType(false) or nil
    self.ledger:UpdateEnemyContext(enemyName, targetType)
    return enemyName, targetType
end

function CombatControllerClass:RefreshOutOfCombatPlayerBuffs()
    if self.inCombat or self.ledger.inFight then return end
    if ns.BuffImpact then
        local _, offensiveBuffs, sawSecret = ns.BuffImpact:ScanUnitHelpfulAuras("player", self.playerState.preCombatBuffNames, false)
        if not (sawSecret and next(offensiveBuffs) == nil) then
            wipe(self.playerState.preCombatBuffs)
            for k, v in pairs(offensiveBuffs) do
                self.playerState.preCombatBuffs[k] = v
            end
        end
    end
end

function CombatControllerClass:RequestOutOfCombatPlayerBuffRefresh()
    if self.outOfCombatAuraTimer then return end
    if C_Timer and C_Timer.NewTimer then
        self.outOfCombatAuraTimer = C_Timer.NewTimer(0.25, function()
            self.outOfCombatAuraTimer = nil
            if not self:IsStrictlyInCombat() then
                self:RefreshOutOfCombatPlayerBuffs()
            end
        end)
    else
        self:RefreshOutOfCombatPlayerBuffs()
    end
end

--------------------------------------------------------------------------------
-- Unified Group Actor Roster & Cast/Aura Ingestion
--------------------------------------------------------------------------------
local function IsGroupTimelineTrackingAllowed(totalMembers, inRaid)
    local mode = (ns.db and ns.db.meterTimelineThreshold) or "40_INSTANCED"
    if mode == "SELF" then
        return false
    elseif mode == "5" then
        return totalMembers <= 5
    elseif mode == "10" then
        return totalMembers <= 10
    elseif mode == "20" then
        return totalMembers <= 20
    elseif mode == "40_INSTANCED" then
        if IsInInstanceSafe() then
            return totalMembers <= 40
        end
        return (not inRaid) and (totalMembers <= 5)
    end
    return true -- "ALL"
end

function CombatControllerClass:SyncGroupEventRegistration()
    local gf = self.frames.group
    if not gf then return end
    gf:UnregisterAllEvents()
    if ns.IsFeatureActive("damageMeter") and next(self.groupActors) ~= nil then
        SafeRegister(gf, "UNIT_AURA")
        if self.inCombat then
            SafeRegister(gf, "UNIT_SPELLCAST_START")
            SafeRegister(gf, "UNIT_SPELLCAST_STOP")
            SafeRegister(gf, "UNIT_SPELLCAST_INTERRUPTED")
            SafeRegister(gf, "UNIT_SPELLCAST_SUCCEEDED")
            SafeRegister(gf, "UNIT_SPELLCAST_CHANNEL_START")
            SafeRegister(gf, "UNIT_SPELLCAST_CHANNEL_STOP")
        end
    end
end

function CombatControllerClass:ScanGroupActorHelpfulAuras(gst, standingOnlyBaseline)
    if not ns.BuffImpact then return {}, false end
    local _, offensiveBuffs, sawSecret = ns.BuffImpact:ScanUnitHelpfulAuras(
        gst.unit,
        gst.preCombatBuffNames,
        standingOnlyBaseline == true
    )
    if not sawSecret and not standingOnlyBaseline then
        gst.hasPreCombatScan = true
        wipe(gst.preCombatBuffs)
        for k, v in pairs(offensiveBuffs) do
            gst.preCombatBuffs[k] = v
        end
    end
    return offensiveBuffs, sawSecret
end

function CombatControllerClass:RefreshGroupRoster()
    local prevByGUID = {}
    local prevByUnit = {}
    for u, gst in pairs(self.groupActors) do
        prevByUnit[u] = gst
        if gst.guid then
            prevByGUID[gst.guid] = gst
        end
    end

    wipe(self.groupActors)
    wipe(self.guidToGroupUnit)
    wipe(self.shortNameToGroupUnit)
    wipe(self.petUnitToOwnerUnit)

    if not ns.IsFeatureActive("damageMeter") then
        self.groupTrackingActive = false
        self.pendingPostCombatRosterSync = false
        for _, gst in pairs(prevByUnit) do gst:CancelTimers() end
        self:SyncGroupEventRegistration()
        return
    end

    local inRaid = IsInRaid and ns.SafeBool(select(2, pcall(IsInRaid))) or false
    local inGroup = IsInGroup and ns.SafeBool(select(2, pcall(IsInGroup))) or false
    if not (inRaid or inGroup) then
        self.groupTrackingActive = false
        self.pendingPostCombatRosterSync = false
        for _, gst in pairs(prevByUnit) do gst:CancelTimers() end
        self:SyncGroupEventRegistration()
        return
    end

    local count = 0
    local totalMembers = 1
    local prefix = "party"
    if inRaid then
        prefix = "raid"
        local okN, n = pcall(GetNumGroupMembers or function() return 0 end)
        count = okN and (ns.SafeNumber(n) or 0) or 0
        totalMembers = math.max(1, count)
    else
        local okN, n = pcall(GetNumSubgroupMembers or function() return 4 end)
        count = math.min(4, okN and (ns.SafeNumber(n) or 4) or 4)
        totalMembers = 1 + math.max(0, count)
    end

    local wasTracking = self.groupTrackingActive
    local rawAllowed = IsGroupTimelineTrackingAllowed(totalMembers, inRaid)
    if self.inCombat and wasTracking and not rawAllowed then
        self.pendingPostCombatRosterSync = true
        self.groupTrackingActive = true
    else
        self.pendingPostCombatRosterSync = false
        self.groupTrackingActive = rawAllowed
    end

    if not self.groupTrackingActive then
        for _, gst in pairs(prevByUnit) do gst:CancelTimers() end
        self:SyncGroupEventRegistration()
        return
    end

    local now = self.inCombat and GetTime() or nil
    for i = 1, count do
        local unit = prefix .. i
        local okE, exists = pcall(UnitExists, unit)
        if okE and ns.SafeBool(exists) then
            local isMe = false
            if UnitIsUnit then
                local okU, same = pcall(UnitIsUnit, unit, "player")
                isMe = okU and ns.SafeBool(same)
            end
            if not isMe then
                local okG, rawGUID = pcall(UnitGUID, unit)
                local guid = okG and ns.SafeString(rawGUID) or nil
                local shortName = ns.ShortPlayerName(ns.SafeUnitName(unit))
                local classFile = nil
                if UnitClass then
                    local okC, _, cf = pcall(UnitClass, unit)
                    classFile = okC and ns.SafeString(cf) or nil
                end
                local level = nil
                if UnitLevel then
                    local okL, lvl = pcall(UnitLevel, unit)
                    level = okL and ns.SafeNumber(lvl) or nil
                end

                local reused = (guid and prevByGUID[guid]) or (self.inCombat and prevByUnit[unit]) or nil
                local gst = reused or ActorCombatState:New(guid or unit, unit, false)
                if (not reused) or ((not self.inCombat) and (not self.ledger.inFight)) then
                    gst.actorKey = guid or gst.guid or unit
                end
                gst.unit = unit
                gst.petUnit = inRaid and ("raidpet" .. i) or ("partypet" .. i)
                gst.guid = guid or gst.guid
                gst.name = shortName or gst.name
                gst.classFile = classFile or gst.classFile
                gst.level = level or gst.level

                self.petUnitToOwnerUnit[gst.petUnit] = unit
                if not self.inCombat then
                    gst:RefreshAttackSpeeds(false, false, nil)
                end

                self.groupActors[unit] = gst
                if gst.guid then self.guidToGroupUnit[gst.guid] = unit end
                if gst.name then self.shortNameToGroupUnit[gst.name] = unit end

                if not reused then
                    if not self.inCombat then
                        self:ScanGroupActorHelpfulAuras(gst, false)
                    elseif self.ledger.inFight then
                        local liveBuffs = self:ScanGroupActorHelpfulAuras(gst, true)
                        for bName, b in pairs(liveBuffs) do
                            local remDur = (b.auraExpiration and b.auraExpiration > now) and (b.auraExpiration - now) or b.auraDuration
                            self.ledger:ActivateActorBuff({
                                timestamp      = now,
                                actorKey       = gst.actorKey,
                                actorUnit      = unit,
                                actorGUID      = gst.guid,
                                actorName      = gst.name,
                                spellID        = b.spellID,
                                spellName      = bName,
                                icon           = b.icon,
                                auraInstanceID = b.instanceID,
                                auraDuration   = remDur,
                                effects        = b.effects,
                            })
                        end
                    end
                end
            end
        end
    end

    for u, oldGst in pairs(prevByUnit) do
        if self.groupActors[u] ~= oldGst then
            local kept = false
            for _, cur in pairs(self.groupActors) do
                if cur == oldGst then kept = true; break end
            end
            if not kept then oldGst:CancelTimers() end
        end
    end

    self:SyncGroupEventRegistration()
end

function CombatControllerClass:HandleGroupCastEvent(event, unit, rawSpellID)
    if not self.inCombat or not self.ledger.inFight then return end
    local now = GetTime()

    local ownerUnit = self.petUnitToOwnerUnit[unit]
    if ownerUnit then
        local gst = self.groupActors[ownerUnit]
        if not gst or event ~= "UNIT_SPELLCAST_SUCCEEDED" then return end
        local sid = ns.SafeNumber(rawSpellID)
        local pName, pIcon = nil, nil
        if sid then
            pName, pIcon = ns.GetSpellInfoSafe(sid)
            if pName and (SpellCatalog:IsNonDamaging(pName) or SpellCatalog.NON_DAMAGING_PET_CASTS[pName]) then
                return
            end
        else
            if (now - (gst.lastPetCastTime or 0)) < 0.08 then
                return
            end
            gst.lastPetCastTime = now
        end
        self.ledger:Record(CastEvent:New({
            timestamp     = now,
            actorKey      = gst.actorKey,
            actorUnit     = unit,
            ownerUnit     = ownerUnit,
            actorGUID     = gst.guid,
            actorName     = gst.name,
            isLocalPlayer = false,
            isPet         = true,
            rawSpellID    = rawSpellID,
            spellID       = sid,
            spellName     = pName and ("Pet: " .. pName) or nil,
            icon          = pIcon,
            school        = pName and SpellCatalog:GetKnownSchool(pName) or nil,
            isNonDamaging = false,
        }))
        return
    end

    local gst = self.groupActors[unit]
    if not gst then return end
    local actorKey = gst.actorKey

    if event == "UNIT_SPELLCAST_START" then
        gst.activeCastStart = now
        gst.activeCastStoppedAt = nil
        return
    elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_INTERRUPTED" then
        if gst.activeCastStart then
            gst.activeCastStoppedAt = now
        end
        return
    elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
        self.ledger:StopActiveChannel(actorKey, now)
        -- Retract same-frame SUCCEEDED fired by this group unit's channel initiation
        local prevCast = gst.lastCastEvent
        if prevCast and (not prevCast.isChannel) and (not prevCast.isPet) and (now - prevCast.timestamp) <= 0.12 then
            self.ledger:RetractGroupCastEvent(prevCast)
            gst.lastCastEvent = nil
        end

        local sid = ns.SafeNumber(rawSpellID)
        local name, icon = nil, nil
        if sid then
            name, icon = ns.GetSpellInfoSafe(sid)
            if name then
                if SpellCatalog.KNOWN_BUFF_DEFAULTS[name] and ns.BuffImpact then
                    local effects = ns.BuffImpact:GetBuffEffectsForUnit(sid, name, unit, nil)
                    if effects then
                        self.ledger:ActivateActorBuff({
                            timestamp = now,
                            actorKey  = actorKey,
                            actorUnit = unit,
                            actorGUID = gst.guid,
                            actorName = gst.name,
                            spellID   = sid,
                            spellName = name,
                            icon      = icon,
                            effects   = effects,
                        })
                    end
                end
                if SpellCatalog:IsNonDamaging(name) then
                    return
                end
            end
        end

        gst.lastCastEvent = self.ledger:Record(CastEvent:New({
            timestamp     = now,
            actorKey      = actorKey,
            actorUnit     = unit,
            ownerUnit     = unit,
            actorGUID     = gst.guid,
            actorName     = gst.name,
            isLocalPlayer = false,
            isChannel     = true,
            rawSpellID    = rawSpellID,
            spellID       = sid,
            spellName     = name,
            icon          = icon,
            school        = name and SpellCatalog:GetKnownSchool(name) or nil,
        }))
        return
    elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        self.ledger:StopActiveChannel(actorKey, now)
        return
    elseif event ~= "UNIT_SPELLCAST_SUCCEEDED" then
        return
    end

    local castDur = 0
    if gst.activeCastStart then
        if (not gst.activeCastStoppedAt or (now - gst.activeCastStoppedAt) <= 0.05) and (now - gst.activeCastStart) <= 12.0 then
            castDur = math.max(0, now - gst.activeCastStart)
        end
        gst.activeCastStart = nil
        gst.activeCastStoppedAt = nil
    end

    local activeCh = self.ledger.activeChannels[actorKey]
    if activeCh and (now - activeCh.timestamp) <= 0.12 then
        return
    end

    local sid = ns.SafeNumber(rawSpellID)
    if sid then
        local name, icon = ns.GetSpellInfoSafe(sid)
        if not name then return end
        if SpellCatalog.KNOWN_BUFF_DEFAULTS[name] and ns.BuffImpact then
            local effects = ns.BuffImpact:GetBuffEffectsForUnit(sid, name, unit, nil)
            if effects then
                self.ledger:ActivateActorBuff({
                    timestamp = now,
                    actorKey  = actorKey,
                    actorUnit = unit,
                    actorGUID = gst.guid,
                    actorName = gst.name,
                    spellID   = sid,
                    spellName = name,
                    icon      = icon,
                    effects   = effects,
                })
            end
        end
        if SpellCatalog:IsNonDamaging(name) then
            return
        end
        gst.lastCastEvent = self.ledger:Record(CastEvent:New({
            timestamp     = now,
            actorKey      = actorKey,
            actorUnit     = unit,
            ownerUnit     = unit,
            actorGUID     = gst.guid,
            actorName     = gst.name,
            isLocalPlayer = false,
            castDuration  = castDur,
            rawSpellID    = rawSpellID,
            spellID       = sid,
            spellName     = name,
            icon          = icon,
            school        = SpellCatalog:GetKnownSchool(name),
        }))
        return
    end

    -- Secret group spellID: record timestamp & observed cast duration per group actor
    local lastEv = gst.lastCastEvent
    if lastEv and (not lastEv.isChannel) and (not lastEv.isPet) and (not lastEv.spellName)
        and castDur == 0 and (lastEv.castDuration or 0) == 0
        and (now - lastEv.timestamp) < 0.06 then
        return
    end
    gst.lastCastEvent = self.ledger:Record(CastEvent:New({
        timestamp      = now,
        actorKey       = actorKey,
        actorUnit      = unit,
        ownerUnit      = unit,
        actorGUID      = gst.guid,
        actorName      = gst.name,
        isLocalPlayer  = false,
        castDuration   = castDur,
        rawSpellID     = rawSpellID,
        likelySelfBuff = (castDur == 0 and (now - (gst.lastHelpfulAuraAt or 0)) <= 0.08) or false,
    }))
end

function CombatControllerClass:ProcessGroupAuraEntry(unit, gst, aura, isRefresh, now)
    if ns.IsSecret(aura) or type(aura) ~= "table" then return end
    if ns.IsSecret(aura.isHarmful) or aura.isHarmful == true then return end

    local instID = ns.SafeNumber(aura.auraInstanceID)
    local name = ns.SafeString(aura.name)
    if not name then
        return
    end

    local actorKey = gst.actorKey
    local sid = ns.SafeNumber(aura.spellId)
    local icon = ns.SafeNumber(aura.icon)
    local dur = ns.SafeNumber(aura.duration)

    if ns.BuffImpact then
        local effects = ns.BuffImpact:GetBuffEffectsForUnit(sid, name, unit, nil)
        if effects then
            self.ledger:ActivateActorBuff({
                timestamp      = now,
                actorKey       = actorKey,
                actorUnit      = unit,
                actorGUID      = gst.guid,
                actorName      = gst.name,
                spellID        = sid,
                spellName      = name,
                icon           = icon,
                auraInstanceID = instID,
                auraDuration   = dur,
                effects        = effects,
            })
        end
    end

    local isKnownProc = SpellCatalog.KNOWN_PROC_AURAS[name] == true
    if isRefresh and not isKnownProc then return end
    if isKnownProc or ((not gst.preCombatBuffNames[name]) and dur and dur > 0 and dur <= 30) then
        if not (SpellCatalog.KNOWN_BUFF_DEFAULTS[name] and not isKnownProc) then
            self.ledger:TryRecordProc({
                timestamp      = now,
                actorKey       = actorKey,
                actorUnit      = unit,
                actorGUID      = gst.guid,
                actorName      = gst.name,
                spellID        = sid,
                spellName      = name,
                icon           = icon,
                auraInstanceID = instID,
                sourceTag      = isRefresh and "GROUP_AURA_REFRESH" or "GROUP_AURA",
                silentFeed     = true,
            })
        end
    end
end

function CombatControllerClass:HandleGroupUnitAura(unit, updateInfo)
    local gst = self.groupActors[unit]
    if not gst then return end

    if not self.inCombat then
        if not ns.IsSecret(updateInfo) and type(updateInfo) == "table" and not ns.SafeBool(updateInfo.isFullUpdate) then
            local hasAdd = not ns.IsSecret(updateInfo.addedAuras) and type(updateInfo.addedAuras) == "table" and #updateInfo.addedAuras > 0
            local hasRem = not ns.IsSecret(updateInfo.removedAuraInstanceIDs) and type(updateInfo.removedAuraInstanceIDs) == "table" and #updateInfo.removedAuraInstanceIDs > 0
            if not hasAdd and not hasRem then return end
        end
        if not gst.pendingAuraTimer then
            if C_Timer and C_Timer.NewTimer then
                gst.pendingAuraTimer = C_Timer.NewTimer(0.35, function()
                    gst.pendingAuraTimer = nil
                    if (not self.inCombat) and self.groupActors[unit] == gst then
                        self:ScanGroupActorHelpfulAuras(gst, false)
                    end
                end)
            else
                self:ScanGroupActorHelpfulAuras(gst, false)
            end
        end
        return
    end

    if ns.IsSecret(updateInfo) or type(updateInfo) ~= "table" then return end
    local now = GetTime()

    local removed = updateInfo.removedAuraInstanceIDs
    if not ns.IsSecret(removed) and type(removed) == "table" then
        for i = 1, #removed do
            local id = ns.SafeNumber(removed[i])
            if id then
                self.ledger:OnUnitAuraRemoved(unit, id, now)
            end
        end
    end

    local added = updateInfo.addedAuras
    if not ns.IsSecret(added) and type(added) == "table" then
        if #added > 0 then
            gst.lastHelpfulAuraAt = now
            local lastEv = gst.lastCastEvent
            if lastEv and (not lastEv.isChannel) and (not lastEv.isPet)
                and (lastEv.castDuration or 0) == 0 and math.abs(now - lastEv.timestamp) <= 0.08 then
                lastEv.likelySelfBuff = true
            end
        end
        for i = 1, #added do
            self:ProcessGroupAuraEntry(unit, gst, added[i], false, now)
        end
    end

    local updated = updateInfo.updatedAuraInstanceIDs
    if not ns.IsSecret(updated) and type(updated) == "table" and C_UnitAuras and C_UnitAuras.GetAuraDataByAuraInstanceID then
        for i = 1, #updated do
            local id = ns.SafeNumber(updated[i])
            if id then
                local ok, aura = pcall(C_UnitAuras.GetAuraDataByAuraInstanceID, unit, id)
                if ok and not ns.IsSecret(aura) and aura then
                    self:ProcessGroupAuraEntry(unit, gst, aura, true, now)
                end
            end
        end
    end
end

--------------------------------------------------------------------------------
-- C_DamageMeter Native Session & Delta Attribution Helpers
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

    local queryType = nil
    if not sessionIDOverride then
        queryType = curType
    end
    return ns.GetNativeSourceSpells(queryType, sessionIDOverride, playerGUID, playerCreatureID)
end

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

function CombatControllerClass:ResolveDamageMeterDelta(amount)
    if self.inCombat and self.dmLockedInCombat then
        return nil, nil, false, false
    end
    local combatSpells, spellsSecret = GetPlayerDamageMeterSpells()
    if spellsSecret then
        if self.inCombat then self.dmLockedInCombat = true end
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
            if self.inCombat then self.dmLockedInCombat = true end
            return nil, nil, false, false
        end
        if type(sp) == "table" then
            if ns.IsSecret(sp.spellID) or ns.IsSecret(sp.totalAmount) then
                if self.inCombat then self.dmLockedInCombat = true end
                return nil, nil, false, false
            end
            local sid = ns.SafeNumber(sp.spellID)
            local total = ns.SafeNumber(sp.totalAmount)
            if sid and total then
                local spName = ns.GetSpellInfoSafe(sid)
                local isPet = SpellCatalog:IsPetDamageSpell(sp, spName)
                local key = isPet and ("p:" .. sid) or sid
                local prev = self.dmTotals[key] or 0
                if total < prev then
                    prev = 0
                    self.dmTotals[key] = 0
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

    if chosenKey then
        if targetAmt and targetAmt > 0 and chosenDelta > (targetAmt + 1) then
            self.dmTotals[chosenKey] = (self.dmTotals[chosenKey] or 0) + targetAmt
        else
            self.dmTotals[chosenKey] = chosenTotal
        end
    end

    if chosenPet then
        if filterPets then
            return nil, nil, false, true, true, chosenID, false
        end
        if chosenID == ns.SPELL_AUTO_ATTACK then
            return "Pet", ns.GetPetIconSafe(), false, false, true, chosenID, false
        end
        local pName = CleanSpellName(ns.GetSpellInfoSafe(chosenID)) or "Attack"
        return "Pet: " .. pName, ns.GetPetIconSafe(), false, false, true, chosenID, false
    end

    if chosenID == ns.SPELL_AUTO_ATTACK then
        return "Melee", ns.GetMainHandIcon(), false, false, false, chosenID, false
    elseif chosenID == ns.SPELL_AUTO_SHOT then
        return "Auto Shot", ns.GetRangedIcon(), false, false, false, chosenID, false
    end

    local name, icon = ns.GetSpellInfoSafe(chosenID)
    local isDot, _, dotMeta = SpellCatalog:ClassifyDot(name, chosenID)
    local hasDirectHit = (isDot and dotMeta and dotMeta.hasDirectHit) == true
    return CleanSpellName(name), icon, isDot, false, false, chosenID, hasDirectHit
end

function CombatControllerClass:TrySeedTargetDotFromAura(signal, schoolOverride)
    if not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then return nil end
    local mask = schoolOverride or signal.schoolMask
    if not mask then return nil end
    local now = signal.timestamp
    local lastScan = self.lastDotAuraScanBySchool[mask] or 0
    if (now - lastScan) < 0.35 then
        return nil
    end
    self.lastDotAuraScanBySchool[mask] = now

    local enemyUnit = ns.GetActiveEnemyUnit()
    if not enemyUnit then return nil end
    local curTargetName = ns.SafeUnitName(enemyUnit)

    for i = 1, 20 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, enemyUnit, i, "HARMFUL|PLAYER")
        if not ok or ns.IsSecret(aura) or not aura then break end
        local name = ns.SafeString(aura.name)
        local icon = ns.SafeNumber(aura.icon)
        local sid = ns.SafeNumber(aura.spellId)
        local instID = ns.SafeNumber(aura.auraInstanceID)
        if name then
            local isDot, dotSchool, dotMeta = SpellCatalog:ClassifyDot(name, sid)
            local clean = CleanSpellName(name)
            if isDot and clean and dotSchool == mask then
                local targetKey = (dotMeta and (dotMeta.isTrap or dotMeta.isAoE)) and "_aoe" or (curTargetName or "_default")
                if not self.ledger:HasActiveDotForTarget("player", clean, targetKey, now) then
                    local dotEv = self.ledger:RecordOrRefreshDoT({
                        timestamp   = now,
                        actorKey    = "player",
                        actorUnit   = "player",
                        targetUnit  = enemyUnit,
                        targetName  = curTargetName,
                        targetType  = signal.targetType,
                        spellID     = sid,
                        spellName   = clean,
                        icon        = icon,
                        school      = mask,
                        meta        = dotMeta or { school = mask, period = 3.0, duration = 18 },
                        phaseLocked = true,
                    })
                    if dotEv then
                        if instID and enemyUnit == "target" and (not dotEv.isTrap) and (not dotEv.isAoE) then
                            dotEv:LinkAuraInstance(instID)
                            self.ledger:IndexAura("target", instID, dotEv)
                        end
                        local tickEv = dotEv:SpawnTickEvent(signal, now, "dot_aura")
                        self.ledger:Record(tickEv)
                        return tickEv
                    end
                end
            end
        end
    end
    return nil
end

--------------------------------------------------------------------------------
-- Delegated Signal Attribution Pipeline (Produces Concrete CombatEvent Objects!)
--------------------------------------------------------------------------------
function CombatControllerClass:AttributeSignalToEvent(signal)
    local mask = signal.schoolMask
    local now = signal.timestamp
    local ps = self.playerState
    local isGrouped = IsGrouped()

    -- Pre-Tier: On-next-melee state machine (Raptor Strike, Heroic Strike, Cleave, Maul)
    local nmStatus, nmEv = self.ledger:EvaluateNextMelee("player", signal, ps)
    if nmStatus == "SUPPRESS_ZERO_TRIGGER" then
        ns.Debug("UNIT_COMBAT WOUND suppressed 0-dmg next-melee trigger")
        return nil, "next_melee_zero"
    elseif nmStatus == "MATCHED" and nmEv then
        if (not signal.isMiss) and not (self.inCombat and self.dmLockedInCombat) then
            self:ResolveDamageMeterDelta(signal.amount)
        end
        return nmEv, "next_melee"
    end

    -- Tier 1: Server-verified C_DamageMeter delta (when unlocked & non-miss)
    if not signal.isMiss then
        local dmName, dmIcon, dmIsDot, dmFilteredPet, dmIsPet, dmSpellID, dmHasDirectHit =
            self:ResolveDamageMeterDelta(signal.amount)
        if dmFilteredPet then
            return nil, "dm_pet_filter"
        end
        if dmName then
            -- Keep swing clocks & pending CastEvents in lockstep with unlocked C_DamageMeter deltas!
            if dmIsPet then
                if dmSpellID == ns.SPELL_AUTO_ATTACK then
                    ps.lastPetSwing = now
                    ps.nextPetSwing = now + (ps.petSpeed or 2.0)
                else
                    local barePetSpell = dmName:gsub("^Pet:%s*", "")
                    self.ledger:ConsumePendingDirectCastByName("player", barePetSpell, true, now)
                end
            elseif dmSpellID == ns.SPELL_AUTO_ATTACK then
                local swingEv, extraProcSpec = ps:MatchMeleeSwing(signal, isGrouped)
                if swingEv then
                    if extraProcSpec then
                        self:EmitProc(extraProcSpec)
                    end
                    dmName = swingEv.spellName
                    dmIcon = swingEv.icon
                else
                    ps:AdvanceMainHandSwing(now)
                end
            elseif dmHasDirectHit then
                -- Distinguish hybrid spell's initial direct hit (pending CastEvent waiting) from its periodic ticks!
                local consumedCast = self.ledger:ConsumePendingDirectCastByName("player", dmName, false, now)
                if consumedCast then
                    dmIsDot = false
                else
                    dmIsDot = true
                    self.ledger:AdvanceActiveDotOnExternalTick("player", dmName, signal.targetName, now)
                end
            elseif dmIsDot then
                self.ledger:AdvanceActiveDotOnExternalTick("player", dmName, signal.targetName, now)
            else
                self.ledger:ConsumePendingDirectCastByName("player", dmName, false, now)
            end

            local via = dmIsPet and "dm_pet" or "dm"
            local evClass = dmIsDot and DoTTickEvent or DamageEvent
            local dmEv = evClass:New({
                timestamp  = now,
                actorKey   = "player",
                actorUnit  = dmIsPet and "pet" or "player",
                ownerUnit  = "player",
                isPet      = (dmIsPet == true),
                targetUnit = signal.unitTarget,
                targetName = signal.targetName,
                targetKey  = signal.targetKey,
                targetType = signal.targetType,
                spellID    = dmSpellID,
                spellName  = dmName,
                icon       = dmIcon,
                school     = mask or SpellCatalog:GetKnownSchool(dmName) or 1,
                amount     = signal.amount,
                isCrit     = signal.isCrit,
                via        = via,
            })
            self.ledger:Record(dmEv)
            return dmEv, via
        end
    end

    -- Tier 2: Direct player CastEvents matching exact school in FIFO order
    if mask then
        local exactCastImpact = self.ledger:MatchPendingCast("player", signal, ps, true, false)
        if exactCastImpact then
            return exactCastImpact, exactCastImpact.via
        end
    end

    -- Tier 2b: Freshly-cast DoTEvent whose initial application missed/resisted/dodged
    if signal.isMiss then
        local dotMissEv = self.ledger:MatchFreshMissedDot("player", signal)
        if dotMissEv then
            return dotMissEv, dotMissEv.via
        end
    end

    -- Tier 3: Phase-locked magical DoTEvents, Traps & active Channels
    if signal:IsMagical() then
        local dotTickEv = self.ledger:MatchDueDotOrChannel("player", signal)
        if dotTickEv then
            return dotTickEv, dotTickEv.via
        end
        if not signal.isMiss then
            local seededTickEv = self:TrySeedTargetDotFromAura(signal)
            if seededTickEv then
                return seededTickEv, seededTickEv.via
            end
        end
    end

    -- Tier 4: Remaining direct player CastEvents with unknown school (e.g. Wand Shoot)
    local anyCastImpact = self.ledger:MatchPendingCast("player", signal, ps, false, false)
    if anyCastImpact then
        local isDot, _, dotMeta = SpellCatalog:ClassifyDot(anyCastImpact.spellName)
        if isDot and (not (dotMeta and dotMeta.hasDirectHit)) and (not signal.isMiss) then
            local tickUpgrade = DoTTickEvent:New({
                timestamp    = now,
                actorKey     = "player",
                actorUnit    = "player",
                ownerUnit    = "player",
                targetUnit   = signal.unitTarget,
                targetName   = signal.targetName,
                targetKey    = signal.targetKey,
                targetType   = signal.targetType,
                spellID      = anyCastImpact.spellID,
                spellName    = anyCastImpact.spellName,
                icon         = anyCastImpact.icon,
                school       = anyCastImpact.school,
                amount       = signal.amount,
                isCrit       = signal.isCrit,
                causeEventID = anyCastImpact.causeEventID,
                via          = "cast",
            })
            self.ledger:ReplaceEvent(anyCastImpact, tickUpgrade)
            return tickUpgrade, "cast"
        end
        return anyCastImpact, anyCastImpact.via
    end

    -- Tier 5: Magical non-cast hits -> Reflect buffs, On-hit Seals/Imbues/Poisons, Magic Pet Abilities
    if signal:IsMagical() then
        local reflName, reflIcon = ps:FindReflectSource(mask, now)
        if reflName then
            local reflEv = CreateSignalImpactEvent(signal, reflName, reflIcon, "reflect_buff", false)
            self.ledger:Record(reflEv)
            return reflEv, "reflect_buff"
        end

        local onHitName, onHitIcon = ps:FindOnHitSource(mask, now)
        if onHitName then
            local onHitEv = CreateSignalImpactEvent(signal, onHitName, onHitIcon, "onhit_buff", false)
            self.ledger:Record(onHitEv)
            return onHitEv, "onhit_buff"
        end

        local petMagicImpact = self.ledger:MatchPendingCast("player", signal, ps, false, true)
        if petMagicImpact then
            if ns.db and ns.db.filterPetHits then
                return nil, "pet_ability_filter"
            end
            return petMagicImpact, petMagicImpact.via
        end

        if (not isGrouped) and ((now - ps.lastMHSwing) <= 0.22 or (now - ps.lastOHSwing) <= 0.22) then
            local fallbackLabel = ns.SCHOOL_NAMES[mask] or "Spell"
            local soloEv = CreateSignalImpactEvent(signal, fallbackLabel, nil, "solo_proc_school", false)
            self.ledger:Record(soloEv)
            return soloEv, "solo_proc_school"
        end
        return nil, "other_player_spell"
    end

    -- Tier 6: Physical hits -> Pet ability, Stalled Bleed, Player Melee Swing, Due Bleed, Pet Swing, Solo Haste Swing
    local petPhysImpact = self.ledger:MatchPendingCast("player", signal, ps, false, true)
    if petPhysImpact then
        if ns.db and ns.db.filterPetHits then
            return nil, "pet_ability_filter"
        end
        return petPhysImpact, petPhysImpact.via
    end

    local meleeStalled = (ps.lastMHSwing > 0 and (now - ps.nextMH) > 0.45)
    if meleeStalled and not signal.isMiss then
        local physDotTick = self.ledger:MatchDueDotOrChannel("player", signal, 1)
        if physDotTick then
            return physDotTick, physDotTick.via
        end
    end

    local swingEv, extraProcSpec = ps:MatchMeleeSwing(signal, isGrouped)
    if swingEv then
        if extraProcSpec then
            self:EmitProc(extraProcSpec)
        end
        self.ledger:Record(swingEv)
        return swingEv, swingEv.via
    end

    if not signal.isMiss then
        if not meleeStalled then
            local physDotTick = self.ledger:MatchDueDotOrChannel("player", signal, 1)
            if physDotTick then
                return physDotTick, physDotTick.via
            end
        end
        local seededPhysDot = self:TrySeedTargetDotFromAura(signal, 1)
        if seededPhysDot then
            return seededPhysDot, seededPhysDot.via
        end
    end

    local petSwingEv, petFilterReason = ps:MatchPetSwing(signal)
    if petFilterReason then
        return nil, petFilterReason
    elseif petSwingEv then
        self.ledger:Record(petSwingEv)
        return petSwingEv, petSwingEv.via
    end

    local hasteSwingEv, hasteFilterReason = ps:MatchSoloHastedSwing(signal, isGrouped)
    if hasteFilterReason then
        return nil, hasteFilterReason
    elseif hasteSwingEv then
        self.ledger:Record(hasteSwingEv)
        return hasteSwingEv, hasteSwingEv.via
    end

    return nil, "other_player_phys"
end

--------------------------------------------------------------------------------
-- Inbound WoW Event Handlers
--------------------------------------------------------------------------------
function CombatControllerClass:HandleUnitCombat(unitTarget, action, descriptor, amount, schoolMask)
    local unit = ns.SafeString(unitTarget)
    if not ShouldAcceptCombatUnit(unit) then return end
    if not self:IsMyActiveCombat() then
        if ns.IsDebug() then
            ns.Debug("UNIT_COMBAT ignored (not IsMyActiveCombat) u=%s act=%s school=%s",
                tostring(unit), tostring(ns.SafeString(action)), tostring(ns.SafeNumber(schoolMask)))
        end
        return
    end

    local act = ns.SafeString(action)
    if not act then return end
    if act ~= "WOUND" and not SpellCatalog.MISS_LABELS[act] then
        return
    end

    local targetName = ns.SafeUnitName(unit)
    local targetType = ns.BuffImpact and ns.BuffImpact:GetCurrentTargetCreatureType() or nil
    self.ledger:UpdateEnemyContext(targetName, targetType)

    local signal = CombatSignal:New({
        timestamp  = GetTime(),
        unitTarget = unit,
        targetName = targetName,
        targetType = targetType,
        action     = act,
        descriptor = descriptor,
        amount     = amount,
        schoolMask = schoolMask,
    })

    if act == "WOUND" and signal.schoolMask == 0 then
        if ns.IsDebug() then
            ns.Debug("UNIT_COMBAT WOUND (ignored school=0) desc=%s secretAmt=%s",
                signal.descriptor, tostring(signal.isSecretAmount))
        end
        return
    end

    local ev, viaReason = self:AttributeSignalToEvent(signal)
    if not ev then
        if viaReason ~= "next_melee_zero" and ns.IsDebug() then
            if signal.isMiss then
                ns.Debug("UNIT_COMBAT %s skipped (%s)", act, tostring(viaReason))
            else
                ns.Debug("UNIT_COMBAT WOUND skipped (%s) school=%s desc=%s %s",
                    tostring(viaReason), tostring(signal.schoolMask), signal.descriptor,
                    self.playerState:DebugMeleeSummary(signal.timestamp, IsGrouped()))
            end
        end
        return
    end

    if ns.IsDebug() then
        if ev:IsA(MissEvent) then
            ns.Debug("UNIT_COMBAT %s src=%s via=%s", act, tostring(ev.spellName), tostring(ev.via))
        else
            ns.Debug("UNIT_COMBAT WOUND desc=%s school=%s secretAmt=%s src=%s via=%s dot=%s %s",
                signal.descriptor,
                tostring(signal.schoolMask),
                tostring(signal.isSecretAmount),
                tostring(ev.spellName),
                tostring(ev.via),
                tostring(ev:IsPeriodic()),
                self.playerState:DebugMeleeSummary(signal.timestamp, IsGrouped()))
        end
    end

    self:DispatchEvent(ev)
end

function CombatControllerClass:HandleSpellSent(unit, targetName, _, spellID)
    if ns.SafeString(unit) ~= "player" then return end
    local now = GetTime()
    if self.inCombat or ns.GetActiveEnemyUnit() ~= nil then
        self.playerState.lastPlayerActionTime = now
    end
    self.playerState:RecordSpellSent(spellID, targetName, now)
end

function CombatControllerClass:ShouldQueueDirectPlayerCast(sid, name, manual)
    if SpellCatalog:IsNonDamaging(name) then return false end
    local harmful = ns.IsHarmfulSpellSafe(sid, name)
    if harmful == true then return true end
    if ns.GetActiveEnemyUnit() ~= nil then
        local myName = ns.SafeUnitName("player")
        if myName and self.playerState.lastSentTargetName and self.playerState.lastSentTargetName == myName then
            return false
        end
        return true
    end
    if not manual then return true end
    return false
end

function CombatControllerClass:HandleSpellSucceeded(unit, _, spellID)
    if ns.SafeString(unit) ~= "player" then return end
    local now = GetTime()
    local sid = ns.SafeNumber(spellID)
    if not sid then return end
    local name, icon = ns.GetSpellInfoSafe(sid)
    if not name then return end

    local ps = self.playerState
    local manual = ps:WasManuallyCast(sid, name, now)
    local isRangedAuto = (SpellCatalog.RANGED_AUTO[name] == true)
    local nonDamaging = (not isRangedAuto) and SpellCatalog:IsNonDamaging(name)

    if (manual and not nonDamaging) or isRangedAuto then
        ps.lastPlayerCastTime = now
        if self.inCombat or ns.GetActiveEnemyUnit() ~= nil then
            ps.lastPlayerActionTime = now
        end
    end

    if isRangedAuto then
        local rangedSchool = nil
        if name ~= "Shoot" then
            rangedSchool = 1
        end
        local castEv = CastEvent:New({
            timestamp        = now,
            actorKey         = "player",
            actorUnit        = "player",
            spellID          = sid,
            spellName        = name,
            icon             = icon,
            school           = rangedSchool,
            isManual         = manual,
            isRangedAuto     = true,
            expectsDirectHit = true,
        })
        self:RecordAndDispatch(castEv)
        return
    end

    if SpellCatalog.IGNORED_PROC_CASTS[name] then return end

    if ps:UpdateStandingBuffFromCast(name, icon) then
        return
    end

    -- Self-buff cooldowns & aspects in combat: activate buff interval immediately & arm secret auraInstanceID linker
    if self.inCombat and ns.BuffImpact then
        if SpellCatalog.KNOWN_BUFF_DEFAULTS[name] or name:find("^Aspect of ") then
            local effects = ns.BuffImpact:ResolveActivatedBuffEffects(sid, name, "player", nil)
            if effects then
                self.ledger.recentSelfBuffCast = { name = name, time = now }
                self.ledger:ActivateActorBuff({
                    timestamp = now,
                    actorKey  = "player",
                    actorUnit = "player",
                    spellID   = sid,
                    spellName = name,
                    icon      = icon,
                    effects   = effects,
                    startLead = 0.05,
                })
            end
        end
    end

    if SpellCatalog.NEXT_MELEE_SPELLS[name] then
        local nmCast = CastEvent:New({
            timestamp        = now,
            actorKey         = "player",
            actorUnit        = "player",
            spellID          = sid,
            spellName        = name,
            icon             = icon,
            school           = 1,
            isManual         = manual,
            isNextMelee      = true,
            expectsDirectHit = true,
        })
        self:RecordAndDispatch(nmCast)
        ns.Debug("SPELL_SUCCEEDED next-melee armed: id=%d name=%s", sid, name)
        return
    end

    local isDot, dotSchool, dotMeta = false, nil, nil
    local recordedCast = nil
    if not nonDamaging then
        isDot, dotSchool, dotMeta = SpellCatalog:ClassifyDot(name, sid)
        if isDot then
            if dotMeta and dotMeta.isChannel then
                ns.Debug("SPELL_SUCCEEDED channel cast handled via CHANNEL_START: %s", name)
            else
                local clean = CleanSpellName(name)
                local expectsDirect = (dotMeta and dotMeta.hasDirectHit) == true
                recordedCast = CastEvent:New({
                    timestamp        = now,
                    actorKey         = "player",
                    actorUnit        = "player",
                    spellID          = sid,
                    spellName        = clean,
                    icon             = icon,
                    school           = dotSchool or SpellCatalog:GetKnownSchool(name),
                    isManual         = manual,
                    expectsDirectHit = expectsDirect,
                })
                self:RecordAndDispatch(recordedCast)

                local enemyUnit = ns.GetActiveEnemyUnit() or "target"
                local dotEv = self.ledger:RecordOrRefreshDoT({
                    timestamp    = now,
                    actorKey     = "player",
                    actorUnit    = "player",
                    targetUnit   = enemyUnit,
                    targetName   = ns.SafeUnitName(enemyUnit),
                    spellID      = sid,
                    spellName    = clean,
                    icon         = icon,
                    school       = dotSchool,
                    meta         = dotMeta or { school = dotSchool, period = 3.0, duration = 20 },
                    causeEventID = recordedCast.id,
                })
                if expectsDirect and dotEv then
                    recordedCast.linkedDotEvent = dotEv
                end
                if dotSchool then
                    self.lastDotAuraScanBySchool[dotSchool] = 0
                end
            end
        elseif self:ShouldQueueDirectPlayerCast(sid, name, manual) then
            recordedCast = CastEvent:New({
                timestamp        = now,
                actorKey         = "player",
                actorUnit        = "player",
                spellID          = sid,
                spellName        = CleanSpellName(name),
                icon             = icon,
                school           = SpellCatalog:GetKnownSchool(name),
                isManual         = manual,
                expectsDirectHit = true,
            })
            self:RecordAndDispatch(recordedCast)
        end
    end

    ns.Debug("SPELL_SUCCEEDED id=%d name=%s manual=%s dot=%s", sid, name, tostring(manual), tostring(isDot))

    if (not manual) and self:IsStrictlyInCombat() then
        local extraSwings = SpellCatalog.EXTRA_ATTACK_PROC_SWINGS[name]
        if extraSwings then
            local prevTime = ps.lastExtraAttackTime
            ps:GrantExtraSwings(extraSwings, now)
            if (now - prevTime) <= 0.25 then
                return
            end
        end
        self:EmitProc({
            timestamp    = now,
            actorKey     = "player",
            actorUnit    = "player",
            spellID      = sid,
            spellName    = name,
            icon         = icon,
            extraSwings  = extraSwings,
            causeEventID = recordedCast and recordedCast.id or nil,
            sourceTag    = "PROC_CAST",
        })
    end
end

function CombatControllerClass:HandlePetSpellSucceeded(spellID)
    local now = GetTime()
    self.playerState.lastPetCastTime = now
    local sid = ns.SafeNumber(spellID)
    local pName, pIcon = nil, nil
    if sid then
        pName, pIcon = ns.GetSpellInfoSafe(sid)
    end
    if pName and not SpellCatalog.NON_DAMAGING_PET_CASTS[pName] then
        local petCast = CastEvent:New({
            timestamp        = now,
            actorKey         = "player",
            actorUnit        = "pet",
            ownerUnit        = "player",
            isPet            = true,
            spellID          = sid,
            spellName        = pName,
            icon             = pIcon,
            school           = SpellCatalog:GetKnownSchool(pName),
            expectsDirectHit = true,
        })
        self:RecordAndDispatch(petCast)
    end
    ns.Debug("PET_CAST: %s", tostring(pName or "?"))
end

function CombatControllerClass:HandleChannelStart(unit, _, spellID)
    if ns.SafeString(unit) ~= "player" then return end
    local now = GetTime()
    local sid = ns.SafeNumber(spellID)
    local name, icon = nil, nil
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

    local meta = SpellCatalog:GetDotMeta(name)
    local school = (meta and meta.school) or SpellCatalog:GetKnownSchool(name)
    local period = (meta and meta.period) or 1.0
    local dur = (meta and meta.duration) or 3.5

    local chanEv = self.ledger:RecordOrRefreshDoT({
        timestamp = now,
        actorKey  = "player",
        actorUnit = "player",
        spellID   = sid,
        spellName = CleanSpellName(name),
        icon      = icon,
        school    = school,
        meta      = { school = school, period = period, duration = dur, isChannel = true },
        isChannel = true,
        expiresAt = endTime or (now + dur),
    })
    if chanEv then
        ns.Debug("CHANNEL_START: %s school=%s period=%.1fs", chanEv.spellName, tostring(school), period)
    end
end

function CombatControllerClass:HandleChannelStop(unit)
    if ns.SafeString(unit) ~= "player" then return end
    local ch = self.ledger:StopActiveChannel("player", GetTime())
    if ch then
        ns.Debug("CHANNEL_STOP: %s", tostring(ch.spellName))
    end
end

function CombatControllerClass:HandleTargetUnitAura(unit, updateInfo)
    if (not self.inCombat) or ns.SafeString(unit) ~= "target" then return end
    if ns.IsSecret(updateInfo) or type(updateInfo) ~= "table" then return end
    local now = GetTime()

    local removed = updateInfo.removedAuraInstanceIDs
    if not ns.IsSecret(removed) and type(removed) == "table" then
        for i = 1, #removed do
            local id = ns.SafeNumber(removed[i])
            if id then
                local removedEv = self.ledger:OnUnitAuraRemoved("target", id, now)
                if removedEv and removedEv.spellName then
                    ns.Debug("TARGET_DOT_REMOVED: %s (auraID=%d)", removedEv.spellName, id)
                end
            end
        end
    end

    if self.ledger.pendingTargetDot then
        if (now - (self.ledger.pendingTargetDot.appliedAt or 0)) > 0.25 then
            self.ledger.pendingTargetDot = nil
        else
            local added = updateInfo.addedAuras
            if not ns.IsSecret(added) and type(added) == "table" then
                for i = 1, #added do
                    local aura = added[i]
                    if not ns.IsSecret(aura) and type(aura) == "table" then
                        local isHarmful = aura.isHarmful
                        local notHelpful = ns.IsSecret(isHarmful) or (isHarmful ~= false)
                        local id = notHelpful and ns.SafeNumber(aura.auraInstanceID) or nil
                        if id and self.ledger:BindPendingTargetDotAura(id, now) then
                            break
                        end
                    end
                end
            end
        end
    end
end

function CombatControllerClass:ProcessPlayerAuraEntry(aura, isRefresh, now)
    if ns.IsSecret(aura) or type(aura) ~= "table" then return false end
    if ns.SafeBool(aura.isHarmful) then return false end

    local instanceID = ns.SafeNumber(aura.auraInstanceID)
    local name = ns.SafeString(aura.name)
    if not name then
        if instanceID then
            self.ledger:RecordSecretAuraActivity("player", "player", instanceID, isRefresh, now)
        end
        return false
    end

    if self.ledger.recentSelfBuffCast and self.ledger.recentSelfBuffCast.name == name then
        self.ledger.recentSelfBuffCast = nil
    end

    local sid = ns.SafeNumber(aura.spellId)
    local icon = ns.SafeNumber(aura.icon)
    local dur = ns.SafeNumber(aura.duration)

    local knownDef = SpellCatalog.KNOWN_BUFF_DEFAULTS[name]
    if knownDef and ((knownDef.meleeHaste or 0) > 0 or (knownDef.rangedHaste or 0) > 0) then
        self.playerState.lastReadableHasteTime = now
    end

    local auraEv = nil
    if ns.BuffImpact then
        local effects = ns.BuffImpact:ResolveActivatedBuffEffects(sid, name, "player", nil)
        if effects then
            auraEv = self.ledger:ActivateActorBuff({
                timestamp      = now,
                actorKey       = "player",
                actorUnit      = "player",
                spellID        = sid,
                spellName      = name,
                icon           = icon,
                auraInstanceID = instanceID,
                auraDuration   = dur,
                effects        = effects,
                startLead      = 0.05,
            })
        end
    end

    if self.playerState:WasManuallyCast(sid, name, now) then
        return false
    end

    local existingIndexed = instanceID and self.ledger.auraIndex["player"] and self.ledger.auraIndex["player"][instanceID] or nil
    local isKnownProc = SpellCatalog.KNOWN_PROC_AURAS[name] == true
    local isTrackedRefresh = isRefresh and existingIndexed ~= nil and existingIndexed.isKnownProc == true
    if isRefresh and (not isKnownProc) and (not isTrackedRefresh) then
        return false
    end

    local shouldEmitProc = false
    if isKnownProc or isTrackedRefresh then
        shouldEmitProc = true
    elseif not self.playerState.preCombatBuffNames[name] then
        if (dur == nil) or (dur > 0 and dur <= 45) then
            shouldEmitProc = true
        end
    end

    if shouldEmitProc then
        if not auraEv and instanceID then
            auraEv = ns.AuraEvent:New({
                timestamp      = now,
                actorKey       = "player",
                actorUnit      = "player",
                spellID        = sid,
                spellName      = name,
                icon           = icon,
                auraInstanceID = instanceID,
                auraDuration   = dur,
                addedAt        = (not isRefresh) and now or nil,
            })
            auraEv.isKnownProc = true
            self.ledger:Record(auraEv)
        elseif auraEv then
            auraEv.isKnownProc = true
        end

        self:EmitProc({
            timestamp      = now,
            actorKey       = "player",
            actorUnit      = "player",
            spellID        = sid,
            spellName      = name,
            icon           = icon,
            auraInstanceID = instanceID,
            causeEventID   = auraEv and auraEv.id or nil,
            sourceTag      = isRefresh and "AURA_REFRESH" or "AURA",
        })
        return true
    end
    return false
end

function CombatControllerClass:HandlePlayerUnitAura(unit, updateInfo)
    if ns.SafeString(unit) ~= "player" then return end
    if not self:IsStrictlyInCombat() then
        if not ns.IsSecret(updateInfo) and type(updateInfo) == "table" and not ns.SafeBool(updateInfo.isFullUpdate) then
            local hasAdd = not ns.IsSecret(updateInfo.addedAuras) and type(updateInfo.addedAuras) == "table" and #updateInfo.addedAuras > 0
            local hasRem = not ns.IsSecret(updateInfo.removedAuraInstanceIDs) and type(updateInfo.removedAuraInstanceIDs) == "table" and #updateInfo.removedAuraInstanceIDs > 0
            if not hasAdd and not hasRem then return end
        end
        self:RequestOutOfCombatPlayerBuffRefresh()
        return
    end
    if ns.IsSecret(updateInfo) or type(updateInfo) ~= "table" then return end

    local now = GetTime()
    local removed = updateInfo.removedAuraInstanceIDs
    if not ns.IsSecret(removed) and type(removed) == "table" then
        for i = 1, #removed do
            local id = ns.SafeNumber(removed[i])
            if id then
                self.ledger:OnUnitAuraRemoved("player", id, now)
            end
        end
    end

    local added = updateInfo.addedAuras
    if not ns.IsSecret(added) and type(added) == "table" then
        for i = 1, #added do
            self:ProcessPlayerAuraEntry(added[i], false, now)
        end
    end

    local updated = updateInfo.updatedAuraInstanceIDs
    if not ns.IsSecret(updated) and type(updated) == "table" then
        for i = 1, #updated do
            local id = ns.SafeNumber(updated[i])
            local handled = false
            local auraWasSecret = false
            if id and C_UnitAuras and C_UnitAuras.GetAuraDataByAuraInstanceID then
                local ok, aura = pcall(C_UnitAuras.GetAuraDataByAuraInstanceID, "player", id)
                if ok and not ns.IsSecret(aura) and aura then
                    handled = self:ProcessPlayerAuraEntry(aura, true, now)
                elseif ok and ns.IsSecret(aura) then
                    auraWasSecret = true
                end
            end
            if (not handled) and id then
                local trackedEv = self.ledger.auraIndex["player"] and self.ledger.auraIndex["player"][id] or nil
                if trackedEv and (not trackedEv.isSecret) and trackedEv.isKnownProc and trackedEv.spellName then
                    trackedEv:RecordRefreshTimestamp(now)
                    self:EmitProc({
                        timestamp      = now,
                        actorKey       = "player",
                        actorUnit      = "player",
                        spellName      = trackedEv.spellName,
                        icon           = trackedEv.icon,
                        auraInstanceID = id,
                        causeEventID   = trackedEv.id,
                        sourceTag      = "AURA_ID_REFRESH",
                    })
                elseif auraWasSecret then
                    self.ledger:RecordSecretAuraActivity("player", "player", id, true, now)
                end
            end
        end
    end
end

function CombatControllerClass:HandleCombatTextUpdate()
    if not GetCurrentCombatTextEventInfo then return end
    local ok, combatTextType, arg2 = pcall(GetCurrentCombatTextEventInfo)
    if not ok then return end
    local ctype = ns.SafeString(combatTextType)
    if not ctype then return end

    ns.Debug("COMBAT_TEXT_UPDATE type=%s a2=%s", ctype, tostring(ns.SafeString(arg2)))
    local now = GetTime()

    if ctype == "SPELL_ACTIVE" then
        local spellName = ns.SafeString(arg2)
        if spellName then
            local _, icon = ns.GetSpellInfoSafe(spellName)
            self:EmitProc({
                timestamp = now,
                actorKey  = "player",
                actorUnit = "player",
                spellName = spellName,
                icon      = icon,
                sourceTag = "CTU_ACTIVE",
            })
        end
    elseif ctype == "EXTRA_ATTACKS" then
        local extra = ns.SafeNumber(arg2) or 1
        local prevTime = self.playerState.lastExtraAttackTime
        self.playerState:GrantExtraSwings(extra, now)
        if (now - prevTime) > 0.25 then
            local gear = self.playerState.extraAttackGear
            local label = (gear and gear.label) or "Extra Attack"
            local icon = (gear and gear.icon) or 135328
            local sub = "+" .. extra .. (extra == 1 and " Attack" or " Attacks")
            self:EmitProc({
                timestamp   = now,
                actorKey    = "player",
                actorUnit   = "player",
                spellName   = label,
                icon        = icon,
                subText     = sub,
                extraSwings = extra,
                sourceTag   = "CTU_EXTRA",
            })
        end
    elseif ctype == "AURA_START" or ctype == "SPELL_AURA_START" then
        if self:IsStrictlyInCombat() then
            local auraName = ns.SafeString(arg2)
            if auraName and not self.playerState:WasManuallyCast(nil, auraName, now) then
                local _, icon = ns.GetSpellInfoSafe(auraName)
                self:EmitProc({
                    timestamp = now,
                    actorKey  = "player",
                    actorUnit = "player",
                    spellName = auraName,
                    icon      = icon,
                    sourceTag = "CTU_AURA",
                })
            end
        end
    end
end

function CombatControllerClass:HandleSpellGlowShow(spellID)
    if not self:IsStrictlyInCombat() then return end
    local sid = ns.SafeNumber(spellID)
    if not sid then return end
    local name, icon = ns.GetSpellInfoSafe(sid)
    if name then
        self:EmitProc({
            timestamp = GetTime(),
            actorKey  = "player",
            actorUnit = "player",
            spellID   = sid,
            spellName = name,
            icon      = icon,
            sourceTag = "GLOW",
        })
    end
end

function CombatControllerClass:PollReactiveSpells(seedOnly)
    local triggered = self.playerState:PollReactiveSpells(seedOnly, self:IsMyActiveCombat())
    if not triggered then return end
    local now = GetTime()
    for i = 1, #triggered do
        local sp = triggered[i]
        self:EmitProc({
            timestamp = now,
            actorKey  = "player",
            actorUnit = "player",
            spellID   = sp.id,
            spellName = sp.name,
            icon      = sp.icon,
            sourceTag = "USABLE",
        })
    end
end

--------------------------------------------------------------------------------
-- Combat Session Lifecycle, Post-Combat Secret Unlock & Report Finalization
--------------------------------------------------------------------------------
function CombatControllerClass:StopPostFinalizeTicker()
    if self.postFinalizeTicker then
        self.postFinalizeTicker:Cancel()
        self.postFinalizeTicker = nil
    end
    self.postFinalizeAttempts = 0
end

function CombatControllerClass:StartPostFinalizeWatcher()
    self:StopPostFinalizeTicker()
    if not C_Timer or not C_Timer.NewTicker then return end
    self.postFinalizeAttempts = 0
    self.postFinalizeTicker = C_Timer.NewTicker(0.25, function()
        if self.inCombat or not self.pendingPostFinalize then
            self:StopPostFinalizeTicker()
            return
        end
        self.postFinalizeAttempts = self.postFinalizeAttempts + 1
        local _, blockedBySecrets = self:FinalizeCombatSession(false)
        if (not blockedBySecrets) or self.postFinalizeAttempts >= 200 then
            self.pendingPostFinalize = false
            self:StopPostFinalizeTicker()
            if ns.FlushCombatDebugLog then ns.FlushCombatDebugLog() end
        end
    end)
end

function CombatControllerClass:ReconcileAllPostCombatAuras(stopT)
    if not ns.BuffImpact then return end
    local endT = stopT or self.ledger.endTime or GetTime()

    -- 1. Reconcile local player auras & post-combat proc triggers
    local allPlayerAuras, playerOffensiveBuffs, playerSecret = ns.BuffImpact:ScanUnitHelpfulAuras("player", nil, false)
    self.ledger:ReconcileActorPostCombatAuras(
        "player",
        "player",
        allPlayerAuras,
        playerSecret,
        self.playerState.preCombatBuffNames,
        endT
    )
    if not playerSecret then
        wipe(self.playerState.preCombatBuffs)
        for k, v in pairs(playerOffensiveBuffs) do
            self.playerState.preCombatBuffs[k] = v
        end
        wipe(self.playerState.preCombatBuffNames)
        for k in pairs(allPlayerAuras) do
            self.playerState.preCombatBuffNames[k] = true
        end
    end

    -- 2. Reconcile tracked group member auras & post-combat proc triggers
    for unit, gst in pairs(self.groupActors) do
        local allGroupAuras, groupOffensiveBuffs, groupSecret = ns.BuffImpact:ScanUnitHelpfulAuras(unit, nil, false)
        self.ledger:ReconcileActorPostCombatAuras(
            gst.actorKey,
            unit,
            allGroupAuras,
            groupSecret,
            gst.preCombatBuffNames,
            endT
        )
        if not groupSecret then
            gst.hasPreCombatScan = true
            wipe(gst.preCombatBuffs)
            for k, v in pairs(groupOffensiveBuffs) do
                gst.preCombatBuffs[k] = v
            end
            wipe(gst.preCombatBuffNames)
            for k in pairs(allGroupAuras) do
                gst.preCombatBuffNames[k] = true
            end
        end
    end
end

function CombatControllerClass:BuildGroupActorBundle(guid, shortName, classFile, phaseSpells, phaseTotal, tlDur, t0, t1)
    local unit = (guid and self.guidToGroupUnit[guid]) or (shortName and self.shortNameToGroupUnit[shortName]) or nil
    local gst = unit and self.groupActors[unit] or nil
    if not gst then
        return false, classFile, {}, {}, nil
    end

    local actorKey = gst.actorKey
    local resolvedClass = classFile or gst.classFile
    local procs = self.ledger:GetProcSummary(actorKey)
    local buffs = {}
    if phaseTotal > 0 and ns.BuffImpact then
        local estBuffs = ns.BuffImpact:EstimateGroupActorContributions(
            self.ledger, actorKey, resolvedClass, gst.level, phaseSpells, phaseTotal, t0, t1
        )
        for i = 1, #estBuffs do
            local b = estBuffs[i]
            buffs[#buffs + 1] = {
                name  = b.name,
                icon  = ns.SafeNumber(b.icon) or ns.SafeString(b.icon),
                total = b.total,
            }
        end
    end

    local liveTL = self.ledger:BuildGroupActorTimelineSnapshot(
        actorKey,
        shortName,
        gst,
        tlDur,
        phaseTotal,
        phaseSpells,
        procs,
        buffs,
        t0,
        t1
    )
    return true, resolvedClass, procs, buffs, liveTL
end

-- Returns (didFinalize, blockedBySecrets)
function CombatControllerClass:FinalizeCombatSession(isRapidRecombatFlush)
    if not ns.db then return false, false end

    local latestAvailID, availSecret = GetLatestAvailableSessionID()
    if availSecret then
        return false, true
    end

    local curType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    local session, usedSessionID = nil, nil
    local isSameAlreadyFinalizedID = (latestAvailID ~= nil and latestAvailID == self.lastFinalizedNativeID)
    local candidateNewSession = (not isSameAlreadyFinalizedID) and (
        self.sawSessionUpdateInCombat or (latestAvailID ~= nil and latestAvailID ~= self.lastFinalizedNativeID)
    )

    if curType then
        local curSession, curSecret = ns.GetNativeDamageSession(curType)
        if curSecret then return false, true end
        local curSources = curSession and curSession.combatSources
        if ns.IsSecret(curSources) then return false, true end
        if curSession and ns.IsSecret(curSession.maxAmount) then return false, true end
        local curGroupSum, curSumSecret = SumSessionSourcesTotal(curSources)
        if curSumSecret then return false, true end

        local grewOnSameSession = (isSameAlreadyFinalizedID and curGroupSum > (self.lastFinalizedGroupTotal + 0.5))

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
                        if sid and sid ~= self.lastFinalizedNativeID then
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

    local groupSourceCount = 0
    local groupTotalAmount = 0
    if session then
        if ns.IsSecret(session.maxAmount) or ns.IsSecret(session.durationSeconds) then
            return false, true
        end
        local sources = session.combatSources
        if ns.IsSecret(sources) then return false, true end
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
        if spellsSecret then return false, true end
        local resolvedEntries, filteredTotal, _, resolveSecret = SpellCatalog:ResolveNativeCombatSpells(combatSpells, nil, true)
        if resolveSecret then return false, true end
        entries = resolvedEntries or {}
        grandTotal = filteredTotal or 0
    end

    if self.ledger:NeedsPostCombatReconcile() then
        local endT = (self.ledger.endTime > 0) and self.ledger.endTime or GetTime()
        self:ReconcileAllPostCombatAuras(endT)
    end

    local procEntries, totalProcs = self.ledger:GetProcSummary("player")
    local missCount = self.ledger:GetMissCount("player")
    local hasLocalActivity = (grandTotal > 0 or totalProcs > 0 or missCount > 0)
    local hasGroupDamage = (session ~= nil and groupSourceCount > 0 and groupTotalAmount > 0)

    if (not hasLocalActivity) and (not hasGroupDamage) then
        self.pendingPostFinalize = false
        self:StopPostFinalizeTicker()
        return false, false
    end

    local resolvedID = usedSessionID or latestAvailID
    local sigSessionKey = session and tostring(resolvedID or "cur") or "nodmg"
    local sig = string.format(
        "%s:%d:%d:%s:%d:%d:%d:%d",
        sigSessionKey,
        math.floor(grandTotal + 0.5),
        #entries,
        entries[1] and entries[1].name or "",
        totalProcs,
        missCount,
        groupSourceCount,
        math.floor(groupTotalAmount + 0.5)
    )
    if sig == self.lastSummarySignature then
        self.pendingPostFinalize = false
        self:StopPostFinalizeTicker()
        return false, false
    end
    self.lastSummarySignature = sig
    if hasGroupDamage then
        if resolvedID then
            self.lastFinalizedNativeID = resolvedID
        end
        self.lastFinalizedGroupTotal = groupTotalAmount
    end
    self.pendingPostFinalize = false
    self:StopPostFinalizeTicker()
    wipe(self.dmTotals)

    local prevPhase = (resolvedID and self.lastFinalizedPlayerPhase and self.lastFinalizedPlayerPhase.id == resolvedID)
        and self.lastFinalizedPlayerPhase or nil
    local phaseEntries, phaseTotal = entries, grandTotal
    if prevPhase and ns.ComputeDeltaSpells then
        phaseEntries, phaseTotal = ns.ComputeDeltaSpells(entries, prevPhase.entries)
    end

    local buffEntries = {}
    local timelineSnapshot = nil
    if hasLocalActivity and ns.BuffImpact then
        if phaseTotal > 0 then
            buffEntries = ns.BuffImpact:CalculatePlayerContributions(self.ledger, phaseEntries, phaseTotal)
        end
        if phaseTotal > 0 or missCount > 0 or prevPhase ~= nil or not ns.BuffImpact:GetLastTimelineSnapshot() then
            timelineSnapshot = self.ledger:BuildLocalTimelineSnapshot(phaseEntries, phaseTotal, procEntries, buffEntries)
            ns.BuffImpact:SetLastTimelineSnapshot(timelineSnapshot)
        end
    end

    -- Fallback continuation merge for procs & buffs when DamageMeter feature is disabled
    local fallbackMergedProcs = nil
    local fallbackMergedBuffs = nil
    if prevPhase then
        local pAcc = {}
        local function addProcs(list)
            for i = 1, #(list or {}) do
                local p = list[i]
                local c = ns.SafeNumber(p.count) or 0
                if p.name and c > 0 then
                    local cur = pAcc[p.name]
                    if not cur then
                        pAcc[p.name] = { name = p.name, icon = p.icon, count = c }
                    else
                        cur.count = cur.count + c
                        if not cur.icon and p.icon then cur.icon = p.icon end
                    end
                end
            end
        end
        addProcs(prevPhase.procs)
        addProcs(procEntries)
        fallbackMergedProcs = {}
        for _, p in pairs(pAcc) do fallbackMergedProcs[#fallbackMergedProcs + 1] = p end
        table.sort(fallbackMergedProcs, function(a, b)
            if a.count ~= b.count then return a.count > b.count end
            return (a.name or "") < (b.name or "")
        end)

        local bAcc = {}
        local function addBuffs(list)
            for i = 1, #(list or {}) do
                local b = list[i]
                local t = ns.SafeNumber(b.total) or 0
                if b.name and t > 0 then
                    local cur = bAcc[b.name]
                    if not cur then
                        bAcc[b.name] = { name = b.name, icon = b.icon, total = t }
                    else
                        cur.total = cur.total + t
                        if not cur.icon and b.icon then cur.icon = b.icon end
                    end
                end
            end
        end
        addBuffs(prevPhase.buffs)
        addBuffs(buffEntries)
        fallbackMergedBuffs = {}
        for _, b in pairs(bAcc) do
            if grandTotal > 0 and b.total > grandTotal then b.total = grandTotal end
            fallbackMergedBuffs[#fallbackMergedBuffs + 1] = b
        end
        table.sort(fallbackMergedBuffs, function(a, b)
            if a.total ~= b.total then return a.total > b.total end
            return (a.name or "") < (b.name or "")
        end)
    end

    local controller = self
    local report = {
        enemyName         = self.ledger.enemyName,
        entries           = entries,
        grandTotal        = grandTotal,
        procEntries       = procEntries,
        totalProcs        = totalProcs,
        buffEntries       = buffEntries,
        mergedProcEntries = fallbackMergedProcs,
        mergedBuffEntries = fallbackMergedBuffs,
        missCount         = missCount,
        timeline          = timelineSnapshot,
        hasLocalActivity  = hasLocalActivity,
        hasGroupDamage    = hasGroupDamage,
        resolvedSession   = session,
        resolvedSessionID = usedSessionID,
        nativeSessionID   = resolvedID,
        BuildGroupActorBundle = function(_, guid, shortName, classFile, pSpells, pTotal, tlDur, t0, t1)
            return controller:BuildGroupActorBundle(guid, shortName, classFile, pSpells, pTotal, tlDur, t0, t1)
        end,
    }

    self:DispatchLifecycle("OnCombatFinalized", report, self.ledger)

    if resolvedID and hasGroupDamage then
        self.lastFinalizedPlayerPhase = {
            id      = resolvedID,
            entries = entries,
            procs   = report.mergedProcEntries or procEntries,
            buffs   = report.mergedBuffEntries or buffEntries,
        }
    end

    if self.pendingPostCombatRosterSync and not self.inCombat then
        self.pendingPostCombatRosterSync = false
        self:RefreshGroupRoster()
    end

    if hasLocalActivity then
        local shownProcs = report.mergedProcEntries or report.procEntries
        local shownBuffs = report.mergedBuffEntries or report.buffEntries
        local shownProcSum = 0
        for i = 1, #shownProcs do
            shownProcSum = shownProcSum + (shownProcs[i].count or 0)
        end
        ns.Debug("DM_SUMMARY: %d abilities (total=%d), %d procs, %d buffs",
            #entries, math.floor(grandTotal + 0.5), shownProcSum, #shownBuffs)
    end

    return true, false
end

function CombatControllerClass:BeginCombatSession(now)
    self:StopPostFinalizeTicker()

    local continuingEncounter = false
    if self.pendingPostFinalize then
        local didFinalize, blockedBySecrets = self:FinalizeCombatSession(true)
        self.pendingPostFinalize = false
        continuingEncounter = (not didFinalize) and blockedBySecrets
    end

    self.inCombat = true
    self.dmLockedInCombat = false
    wipe(self.lastDotAuraScanBySchool)
    self.playerState.lastPlayerActionTime = now

    if ns.UI.SetOverlaysUnlocked(false) and ns.Options and ns.Options.Refresh then
        ns.Options:Refresh()
    end
    ns.UI.CloseAllPopupMenus()

    if ns.BuffImpact then
        ns.BuffImpact:RefreshCurrentTargetCreatureType(not continuingEncounter)
    end
    local enemyUnit = ns.GetActiveEnemyUnit()
    local enemyName = enemyUnit and ns.SafeUnitName(enemyUnit) or nil
    local targetType = ns.BuffImpact and ns.BuffImpact:GetCurrentTargetCreatureType() or nil

    if continuingEncounter then
        self.sawSessionUpdateInCombat = true
        self.ledger:ResumeSession(now, targetType)
        if enemyName then self.ledger:UpdateEnemyContext(enemyName, targetType) end

        -- Reopen any active player & group buffs after Feign Death / Vanish resume
        if ns.BuffImpact then
            local _, livePlayerBuffs = ns.BuffImpact:ScanUnitHelpfulAuras("player", nil, true)
            for bName, b in pairs(livePlayerBuffs) do
                local remDur = (b.auraExpiration and b.auraExpiration > now) and (b.auraExpiration - now) or b.auraDuration
                self.ledger:ActivateActorBuff({
                    timestamp      = now,
                    actorKey       = "player",
                    actorUnit      = "player",
                    spellID        = b.spellID,
                    spellName      = bName,
                    icon           = b.icon,
                    auraInstanceID = b.instanceID,
                    auraDuration   = remDur,
                    effects        = b.effects,
                })
            end
        end

        self:RefreshGroupRoster()
        for unit, gst in pairs(self.groupActors) do
            local liveGroupBuffs = self:ScanGroupActorHelpfulAuras(gst, true)
            for bName, b in pairs(liveGroupBuffs) do
                local remDur = (b.auraExpiration and b.auraExpiration > now) and (b.auraExpiration - now) or b.auraDuration
                self.ledger:ActivateActorBuff({
                    timestamp      = now,
                    actorKey       = gst.actorKey,
                    actorUnit      = unit,
                    actorGUID      = gst.guid,
                    actorName      = gst.name,
                    spellID        = b.spellID,
                    spellName      = bName,
                    icon           = b.icon,
                    auraInstanceID = b.instanceID,
                    auraDuration   = remDur,
                    effects        = b.effects,
                })
            end
        end
    else
        self.sawSessionUpdateInCombat = ((now - self.lastSessionUpdateTime) <= 1.0)
        wipe(self.dmTotals)
        self.lastSummarySignature = nil
        if ns.StartCombatDebugLog then
            ns.StartCombatDebugLog(now)
        end

        self.ledger:StartSession(now, enemyName, targetType)

        -- Seed standing player buffs at combat start (`now - 1.0`)
        local playerSeed = self.playerState.preCombatBuffs
        local usedFreshPlayerScan = false
        if ns.BuffImpact then
            local _, livePlayerBuffs = ns.BuffImpact:ScanUnitHelpfulAuras("player", nil, false)
            if next(livePlayerBuffs) ~= nil then
                playerSeed = livePlayerBuffs
                usedFreshPlayerScan = true
            end
        end
        self.ledger:SeedStandingBuffs("player", "player", playerSeed, now - 1.0, usedFreshPlayerScan)

        -- Refresh group roster & seed standing group buffs at combat start (`now - 1.0`)
        self:RefreshGroupRoster()
        for unit, gst in pairs(self.groupActors) do
            gst.activeCastStart = nil
            gst.activeCastStoppedAt = nil
            gst.lastCastEvent = nil
            gst.lastHelpfulAuraAt = 0
            local groupSeed = gst.preCombatBuffs
            local usedFreshGroupScan = false
            if not gst.hasPreCombatScan then
                local liveGroupBuffs = self:ScanGroupActorHelpfulAuras(gst, false)
                if next(liveGroupBuffs) ~= nil then
                    groupSeed = liveGroupBuffs
                    usedFreshGroupScan = true
                end
            end
            self.ledger:SeedStandingBuffs(gst.actorKey, unit, groupSeed, now - 1.0, usedFreshGroupScan)
        end
    end

    self.playerState:RefreshAttackSpeeds(true, false, self.ledger)
    self.playerState:ResetSwingTimers(now)
    if ns.IsDebug() then
        ns.Debug("EVENT PLAYER_REGEN_DISABLED %s", self.playerState:DebugMeleeSummary(now, IsGrouped()))
    end

    if continuingEncounter then
        self:DispatchLifecycle("OnCombatResume", now, self.ledger)
    else
        self:DispatchLifecycle("OnCombatStart", now, self.ledger)
    end
    self:PollReactiveSpells(true)
end

function CombatControllerClass:EndCombatSession(endNow)
    local now = endNow or GetTime()
    self.inCombat = false
    self.dmLockedInCombat = false
    self.ledger:EndSession(now)
    self:SyncGroupEventRegistration()

    if ns.IsDebug() then
        ns.Debug("EVENT PLAYER_REGEN_ENABLED %s", self.playerState:DebugMeleeSummary(now, IsGrouped()))
    end

    self:ReconcileAllPostCombatAuras(now)
    self:DispatchLifecycle("OnCombatEnd", now, self.ledger)

    self.pendingPostFinalize = true
    local _, blockedBySecrets = self:FinalizeCombatSession(false)
    if self.pendingPostFinalize and blockedBySecrets then
        self:StartPostFinalizeWatcher()
    elseif C_Timer and C_Timer.After then
        C_Timer.After(0.20, function()
            if (not self.inCombat) and ns.FlushCombatDebugLog then
                ns.FlushCombatDebugLog()
            end
        end)
    elseif ns.FlushCombatDebugLog then
        ns.FlushCombatDebugLog()
    end
end

function CombatControllerClass:OnMeterReset()
    wipe(self.dmTotals)
    self.lastSessionUpdateTime = 0
    self.sawSessionUpdateInCombat = false
    self.lastFinalizedNativeID = nil
    self.lastFinalizedGroupTotal = 0
    self.lastFinalizedPlayerPhase = nil
    self.lastSummarySignature = nil
end

--------------------------------------------------------------------------------
-- Service Bootstrap, Event Registration & Lifecycle
--------------------------------------------------------------------------------
function CombatControllerClass:RefreshAllPlayerState()
    self.playerState:RefreshAttackSpeeds(self.inCombat, false, self.ledger)
    self.playerState:RefreshWeaponState(self.inCombat)
    self:RefreshOutOfCombatPlayerBuffs()
    if ns.BuffImpact then
        ns.BuffImpact:RefreshTalents()
    end
    self.playerState:RefreshKnownReactiveSpells()
    self:RefreshGroupRoster()
end

function CombatControllerClass:BootstrapCombatState()
    local fighting = UnitAffectingCombat and ns.SafeBool(select(2, pcall(UnitAffectingCombat, "player"))) or false
    if fighting then
        self.playerState.isAutoAttacking = self.playerState:IsAutoAttacking()
        self:BeginCombatSession(GetTime())
        self.sawSessionUpdateInCombat = true
    else
        self.inCombat = false
        self.playerState.isAutoAttacking = false
        self.lastFinalizedNativeID = select(1, GetLatestAvailableSessionID())
        local curType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
        local preSess = curType and select(1, ns.GetNativeDamageSession(curType)) or nil
        if preSess then
            local preSum, preSecret = SumSessionSourcesTotal(preSess.combatSources)
            if not preSecret then
                self.lastFinalizedGroupTotal = preSum
            end
        end
    end
end

function CombatControllerClass:RegisterEvents()
    if self.eventsRegistered or not self.frames.main then return end
    self.eventsRegistered = true

    local main = self.frames.main
    SafeRegister(main, "PLAYER_ENTERING_WORLD")
    SafeRegister(main, "ZONE_CHANGED_NEW_AREA")
    SafeRegister(main, "GROUP_ROSTER_UPDATE")
    SafeRegister(main, "PLAYER_REGEN_DISABLED")
    SafeRegister(main, "PLAYER_REGEN_ENABLED")
    SafeRegister(main, "PLAYER_ENTER_COMBAT")
    SafeRegister(main, "PLAYER_LEAVE_COMBAT")

    -- WoW Forever (16001) safe combat & proc sources (CLEU is strictly forbidden)
    SafeRegisterUnit(main, "UNIT_COMBAT", "target")
    SafeRegister(main, "COMBAT_TEXT_UPDATE")
    SafeRegister(main, "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW")
    SafeRegisterUnit(main, "UNIT_SPELLCAST_SENT", "player")
    SafeRegisterUnit(main, "UNIT_SPELLCAST_SUCCEEDED", "player")
    SafeRegisterUnit(main, "UNIT_SPELLCAST_CHANNEL_START", "player")
    SafeRegisterUnit(main, "UNIT_SPELLCAST_CHANNEL_STOP", "player")
    SafeRegisterUnit(main, "UNIT_AURA", "player")
    SafeRegisterUnit(main, "UNIT_INVENTORY_CHANGED", "player")
    SafeRegister(main, "SPELL_UPDATE_USABLE")
    SafeRegister(main, "DAMAGE_METER_COMBAT_SESSION_UPDATED")
    SafeRegister(main, "DAMAGE_METER_RESET")
    SafeRegisterUnit(main, "UNIT_ATTACK_SPEED", "player")
    SafeRegister(main, "PLAYER_EQUIPMENT_CHANGED")
    SafeRegister(main, "PLAYER_TARGET_CHANGED")
    SafeRegister(main, "PLAYER_SOFT_ENEMY_CHANGED")
    SafeRegister(main, "CHARACTER_POINTS_CHANGED")
    SafeRegister(main, "PLAYER_TALENT_UPDATE")

    if self.frames.softEnemy then
        SafeRegisterUnit(self.frames.softEnemy, "UNIT_COMBAT", "softenemy")
    end
    if self.frames.pet then
        SafeRegisterUnit(self.frames.pet, "UNIT_SPELLCAST_SUCCEEDED", "pet")
        SafeRegisterUnit(self.frames.pet, "UNIT_ATTACK_SPEED", "pet")
        SafeRegisterUnit(self.frames.pet, "UNIT_PET", "player")
    end
    if self.frames.playerCombat then
        SafeRegisterUnit(self.frames.playerCombat, "UNIT_COMBAT", "player")
    end
    if self.frames.targetAura then
        SafeRegisterUnit(self.frames.targetAura, "UNIT_AURA", "target")
    end
    self:SyncGroupEventRegistration()
end

function CombatControllerClass:UnregisterEvents()
    if not self.eventsRegistered then return end
    self.eventsRegistered = false
    self:StopPostFinalizeTicker()
    self.pendingPostFinalize = false
    if self.outOfCombatAuraTimer then
        self.outOfCombatAuraTimer:Cancel()
        self.outOfCombatAuraTimer = nil
    end
    for _, gst in pairs(self.groupActors) do
        gst:CancelTimers()
    end
    for _, f in pairs(self.frames) do
        f:UnregisterAllEvents()
    end

    self.inCombat = false
    self.playerState.isAutoAttacking = false
    self.dmLockedInCombat = false
    self.sawSessionUpdateInCombat = false
    wipe(self.lastDotAuraScanBySchool)
    wipe(self.dmTotals)
    self.ledger:ClearAll()
end

function CombatControllerClass:SyncFeatureState()
    if ns.IsServiceActive("tracker") then
        local wasOff = not self.eventsRegistered
        self:RegisterEvents()
        if wasOff then
            self:RefreshAllPlayerState()
            self:BootstrapCombatState()
        else
            self:RefreshGroupRoster()
        end
    else
        self:UnregisterEvents()
    end
end

function CombatControllerClass:InitFrames()
    if self.frames.main then return end
    local ctrl = self

    self.frames.main = CreateFrame("Frame")
    self.frames.softEnemy = CreateFrame("Frame")
    self.frames.pet = CreateFrame("Frame")
    self.frames.playerCombat = CreateFrame("Frame")
    self.frames.targetAura = CreateFrame("Frame")
    self.frames.group = CreateFrame("Frame")

    self.frames.softEnemy:SetScript("OnEvent", function(_, _, unit, a2, a3, a4, a5)
        if ns.SafeString(unit) == "softenemy" then
            ctrl:HandleUnitCombat(unit, a2, a3, a4, a5)
        end
    end)

    self.frames.pet:SetScript("OnEvent", function(_, event, unit, _, spellID)
        if event == "UNIT_ATTACK_SPEED" then
            if ns.SafeString(unit) == "pet" then
                ctrl.playerState:RefreshPetAttackSpeed()
            end
        elseif event == "UNIT_PET" then
            ctrl.playerState:RefreshPetAttackSpeed()
        elseif event == "UNIT_SPELLCAST_SUCCEEDED" and ns.SafeString(unit) == "pet" then
            ctrl:HandlePetSpellSucceeded(spellID)
        end
    end)

    self.frames.playerCombat:SetScript("OnEvent", function(_, _, unit, act, desc)
        if ns.SafeString(unit) ~= "player" then return end
        local a = ns.SafeString(act)
        local d = ns.SafeString(desc)
        local now = GetTime()
        if a == "WOUND" or a == "ABSORB" then
            ctrl.playerState.lastHitTakenTime = now
            if d == "BLOCK" then
                ctrl.playerState.lastBlockTime = now
            end
        elseif a == "BLOCK" then
            ctrl.playerState.lastHitTakenTime = now
            ctrl.playerState.lastBlockTime = now
        end
    end)

    self.frames.targetAura:SetScript("OnEvent", function(_, _, unit, updateInfo)
        ctrl:HandleTargetUnitAura(unit, updateInfo)
    end)

    self.frames.group:SetScript("OnEvent", function(_, event, unit, a2, a3)
        local u = ns.SafeString(unit)
        if not u then return end
        if event == "UNIT_AURA" then
            if ctrl.groupActors[u] then
                ctrl:HandleGroupUnitAura(u, a2)
            end
        elseif ctrl.groupActors[u] or ctrl.petUnitToOwnerUnit[u] then
            ctrl:HandleGroupCastEvent(event, u, a3)
        end
    end)

    self.frames.main:SetScript("OnEvent", function(_, event, a1, a2, a3, a4, a5)
        if event == "PLAYER_ENTERING_WORLD" then
            if ctrl.skipFirstEnteringWorld then
                ctrl.skipFirstEnteringWorld = false
            else
                ctrl:RefreshAllPlayerState()
            end
        elseif event == "ZONE_CHANGED_NEW_AREA" or event == "GROUP_ROSTER_UPDATE" then
            ctrl:RefreshGroupRoster()
        elseif event == "CHARACTER_POINTS_CHANGED" or event == "PLAYER_TALENT_UPDATE" then
            if ns.BuffImpact then
                ns.BuffImpact:RefreshTalents()
            end
            ctrl.playerState:RefreshKnownReactiveSpells()
        elseif event == "PLAYER_TARGET_CHANGED" or event == "PLAYER_SOFT_ENEMY_CHANGED" then
            wipe(ctrl.lastDotAuraScanBySchool)
            if event == "PLAYER_TARGET_CHANGED" then
                ctrl.ledger:ClearTargetAuraLinks()
            end
            if ctrl.inCombat then
                ctrl:CaptureActiveEnemyContext()
            elseif ns.BuffImpact then
                ns.BuffImpact:RefreshCurrentTargetCreatureType(false)
            end
        elseif event == "UNIT_ATTACK_SPEED" then
            local hasteProcSpec = ctrl.playerState:RefreshAttackSpeeds(ctrl.inCombat, true, ctrl.ledger)
            if hasteProcSpec then
                ctrl:EmitProc(hasteProcSpec)
            end
        elseif event == "PLAYER_EQUIPMENT_CHANGED" then
            ctrl.playerState:RefreshAttackSpeeds(ctrl.inCombat, false, ctrl.ledger)
            ctrl.playerState:RefreshWeaponState(ctrl.inCombat)
        elseif event == "UNIT_INVENTORY_CHANGED" then
            if (not ctrl.inCombat) and ns.SafeString(a1) == "player" then
                ctrl.playerState:RefreshWeaponState(false)
            end
        elseif event == "PLAYER_REGEN_DISABLED" then
            ctrl:BeginCombatSession(GetTime())
        elseif event == "PLAYER_REGEN_ENABLED" then
            ctrl:EndCombatSession(GetTime())
        elseif event == "PLAYER_ENTER_COMBAT" then
            local now = GetTime()
            ctrl.playerState.isAutoAttacking = true
            ctrl.playerState.lastPlayerActionTime = now
            ctrl.playerState:RefreshAttackSpeeds(ctrl.inCombat, false, ctrl.ledger)
            ctrl.playerState:ResetSwingTimers(now)
            if ns.IsDebug() then
                ns.Debug("EVENT PLAYER_ENTER_COMBAT %s", ctrl.playerState:DebugMeleeSummary(now, IsGrouped()))
            end
        elseif event == "PLAYER_LEAVE_COMBAT" then
            ctrl.playerState.isAutoAttacking = false
            if ns.IsDebug() then
                ns.Debug("EVENT PLAYER_LEAVE_COMBAT %s", ctrl.playerState:DebugMeleeSummary(GetTime(), IsGrouped()))
            end
        elseif event == "DAMAGE_METER_COMBAT_SESSION_UPDATED" then
            if ns.IsDamageDoneSessionUpdate(a1, a2) then
                ctrl.lastSessionUpdateTime = GetTime()
                if ctrl.inCombat then
                    ctrl.sawSessionUpdateInCombat = true
                end
                ctrl:DispatchLifecycle("OnMeterSessionUpdated")
            end
            if (not ctrl.inCombat) and ctrl.pendingPostFinalize then
                local _, blockedBySecrets = ctrl:FinalizeCombatSession(false)
                if not blockedBySecrets then
                    ctrl.pendingPostFinalize = false
                    ctrl:StopPostFinalizeTicker()
                    if ns.FlushCombatDebugLog then ns.FlushCombatDebugLog() end
                end
            end
        elseif event == "DAMAGE_METER_RESET" then
            ctrl:OnMeterReset()
            ctrl:DispatchLifecycle("OnMeterReset")
        elseif event == "UNIT_COMBAT" then
            if ns.SafeString(a1) == "target" then
                ctrl:HandleUnitCombat(a1, a2, a3, a4, a5)
            end
        elseif event == "COMBAT_TEXT_UPDATE" then
            ctrl:HandleCombatTextUpdate()
        elseif event == "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW" then
            ctrl:HandleSpellGlowShow(a1)
        elseif event == "UNIT_SPELLCAST_SENT" then
            ctrl:HandleSpellSent(a1, a2, a3, a4)
        elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
            ctrl:HandleSpellSucceeded(a1, a2, a3)
        elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
            ctrl:HandleChannelStart(a1, a2, a3)
        elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
            ctrl:HandleChannelStop(a1)
        elseif event == "UNIT_AURA" then
            ctrl:HandlePlayerUnitAura(a1, a2)
        elseif event == "SPELL_UPDATE_USABLE" then
            ctrl:PollReactiveSpells(false)
        end
    end)

    self:RegisterEvents()
    self:RefreshAllPlayerState()
    self.skipFirstEnteringWorld = true
    self:BootstrapCombatState()
end

local CombatController = CombatControllerClass:New()
ns.CombatController = CombatController
ns.Tracker = CombatController -- backwards-compatible service facade

ns.RegisterService({
    key = "tracker",
    order = 30,
    exports = {
        "SpellCatalog",
        "CombatSignal",
        "CombatEvent",
        "CastEvent",
        "DoTEvent",
        "DamageEvent",
        "DoTTickEvent",
        "MissEvent",
        "AuraEvent",
        "ProcEvent",
        "CombatLedger",
        "ActorCombatState",
        "CombatController",
        "Tracker",
        "KNOWN_PROC_AURAS",
        "KNOWN_BUFF_DEFAULTS",
        "RANGED_AUTO",
        "RANGED_ABILITIES",
        "MELEE_ABILITIES",
        "IsNonDamagingSpell",
        "ResolveNativeCombatSpells",
        "GetSpellTimelineMeta",
    },
    onInit = function()
        if ns.CombatController then
            ns.CombatController:InitFrames()
        end
    end,
    onSetActive = function()
        if ns.CombatController then
            ns.CombatController:SyncFeatureState()
        end
    end,
})
