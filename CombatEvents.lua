local ADDON, ns = ...

--------------------------------------------------------------------------------
-- CombatEvents — Object-Oriented Combat Domain Event Hierarchy
--
-- Every combat occurrence is modeled as an instance of `CombatEvent` or one of
-- its specialized subclasses:
--   CombatEvent
--     ├── CastEvent      (player, pet & group member spell/ability casts & channels)
--     ├── DoTEvent       (active DoT debuffs, traps & channeled periodic effects)
--     ├── DamageEvent    (attributed direct hits: melee, ranged, spell, pet, on-hit, reflect)
--     │     └── DoTTickEvent (individual periodic tick linked to a parent DoTEvent)
--     ├── MissEvent      (attributed avoids/mitigations: Miss, Dodge, Parry, Resist, etc.)
--     ├── AuraEvent      (buff/aura lifecycle with intervals, auraInstanceID & secret unlock)
--     └── ProcEvent      (combat proc activations & extra-attack triggers)
--
-- Polymorphic Ledger & Projection Contracts (OCP / LSP):
--   • event:OnRecorded(ledger)                      -> updates causal ledger indexes
--   • event:OnAuraRemoved(ledger, unit, auraID, t)  -> handles UNIT_AURA removal
--   • event:IsPeriodic()                            -> boolean on all CombatEvent instances
--   • event:ToTimelineHit(t0, duration)             -> timeline hit point or nil
--   • event:DescribeFeed()                          -> live feed payload or nil
--------------------------------------------------------------------------------

local Clamp = ns.Clamp
local CleanSpellName = ns.CleanSpellName
local CanonicalSpellName = ns.CanonicalSpellName
local SpellCatalog = ns.SpellCatalog

local MAX_PENDING_CASTS = 8

--------------------------------------------------------------------------------
-- CombatSignal: Value object wrapping an incoming raw combat hit/miss signal
--------------------------------------------------------------------------------
local CombatSignal = ns.Class("CombatSignal")
ns.CombatSignal = CombatSignal

function CombatSignal:Init(spec)
    local act = ns.SafeString(spec.action)
    local desc = ns.SafeString(spec.descriptor) or ""
    local isSecretAmt = ns.IsSecret(spec.amount)
    local nonSecretAmt = nil
    if not isSecretAmt then
        nonSecretAmt = ns.SafeNumber(spec.amount)
    end

    local missLabel = act and SpellCatalog.MISS_LABELS[act] or nil
    local isMiss = (missLabel ~= nil)
    local schoolMask = ns.SafeNumber(spec.schoolMask)
    if isMiss and schoolMask == 0 then
        -- WoW often sends schoolMask=0 on MISS/DODGE/PARRY; treat as unspecified so
        -- NextMeleeSource & PendingCastSource match instead of falling through to PetSwingSource.
        schoolMask = nil
    end

    self.timestamp       = spec.timestamp or GetTime()
    self.unitTarget      = ns.SafeString(spec.unitTarget)
    self.isOffTarget     = (spec.isOffTarget == true)
    self.targetName      = ns.SafeString(spec.targetName)
    self.targetKey       = self.targetName or "_default"
    self.targetType      = ns.SafeString(spec.targetType)
    self.action          = act
    self.descriptor      = desc
    self.amount          = spec.amount -- may be a Forever 16001 secret value; keep opaque!
    self.isSecretAmount  = isSecretAmt
    self.nonSecretAmount = nonSecretAmt
    self.schoolMask      = schoolMask
    self.isCrit          = (desc == "CRITICAL")
    self.missLabel       = missLabel
    self.isMiss          = isMiss
end

-- Forever 16001 guardrail: Next-melee abilities (Raptor Strike, Heroic Strike, Cleave, Maul)
-- emit a secret-0 trigger WOUND right before the boosted weapon swing.
function CombatSignal:IsZeroTriggerCandidate()
    return self.isSecretAmount or (self.nonSecretAmount == nil or self.nonSecretAmount <= 0)
end

function CombatSignal:IsSpellOnlyMiss()
    return self.isMiss and (SpellCatalog.SPELL_ONLY_MISS_ACTIONS[self.action] == true)
end

function CombatSignal:IsWeaponAvoid()
    return self.isMiss and (SpellCatalog.WEAPON_AVOID_ACTIONS[self.action] == true)
end

function CombatSignal:IsAmbiguousMiss()
    return self.isMiss and (self.schoolMask == nil)
end

function CombatSignal:IsPhysical()
    if self:IsSpellOnlyMiss() then
        return false
    end
    return self.schoolMask == nil or self.schoolMask == 1
end

function CombatSignal:IsMagical()
    if self:IsSpellOnlyMiss() then
        return true
    end
    return self.schoolMask ~= nil and self.schoolMask > 1
end

--------------------------------------------------------------------------------
-- CombatEvent: Primary Base Class for all events in CombatLedger
--------------------------------------------------------------------------------
local CombatEvent = ns.Class("CombatEvent")
CombatEvent.kind = "BASE"
ns.CombatEvent = CombatEvent

function CombatEvent:Init(spec)
    spec = spec or {}
    self.id        = nil -- assigned sequentially by CombatLedger:Record(event)
    self.timestamp = spec.timestamp or GetTime()
    self.actorKey  = spec.actorKey or "player"
    self.actorUnit = ns.SafeString(spec.actorUnit) or "player"
    self.ownerUnit = ns.SafeString(spec.ownerUnit) or "player"
    self.actorGUID = ns.SafeString(spec.actorGUID)
    self.actorName = ns.SafeString(spec.actorName)
    if spec.isLocalPlayer ~= nil then
        self.isLocalPlayer = (spec.isLocalPlayer == true)
    else
        self.isLocalPlayer = (self.actorKey == "player")
    end
    self.isPet          = (spec.isPet == true)
    self.targetUnit     = ns.SafeString(spec.targetUnit)
    self.targetName     = ns.SafeString(spec.targetName)
    self.targetKey      = ns.SafeString(spec.targetKey) or self.targetName or "_default"
    self.targetType     = ns.SafeString(spec.targetType)
    self.auraInstanceID = ns.SafeNumber(spec.auraInstanceID)
    self.causeEventID   = ns.SafeNumber(spec.causeEventID)
    self.via            = ns.SafeString(spec.via)

    self:SetSpellIdentity(spec.spellName, spec.spellID, spec.icon, spec.school)
end

function CombatEvent:SetSpellIdentity(spellName, spellID, icon, school)
    local cleanName = ns.SafeString(spellName)
    if cleanName and cleanName ~= "" then
        self.spellName = cleanName
        self.canonicalName = CanonicalSpellName(cleanName)
    end
    local sid = ns.SafeNumber(spellID)
    if sid then
        self.spellID = sid
    end
    local cleanIcon = ns.SafeNumber(icon) or ns.SafeString(icon)
    if cleanIcon then
        self.icon = cleanIcon
    end
    local sch = ns.SafeNumber(school)
    if sch then
        self.school = sch
    end
end

function CombatEvent:BelongsToLocalPlayer()
    return self.isLocalPlayer == true
end

function CombatEvent:IsPeriodic()
    return false
end

function CombatEvent:ToTimelineHit(_, _)
    return nil
end

function CombatEvent:LinkAuraInstance(auraInstanceID)
    local id = ns.SafeNumber(auraInstanceID)
    if id then
        self.auraInstanceID = id
    end
    return self
end

function CombatEvent:OnRecorded(_)
end

function CombatEvent:OnAuraRemoved(_, _, _, _)
    return nil
end

function CombatEvent:DescribeFeed()
    return nil
end

--------------------------------------------------------------------------------
-- DamageEvent: Direct combat hit (melee, ranged, spell, next-melee, on-hit, reflect, pet)
--------------------------------------------------------------------------------
local DamageEvent = CombatEvent:Subclass("DamageEvent")
DamageEvent.kind = "DAMAGE"
ns.DamageEvent = DamageEvent

local SPELL_CRIT_BUCKETS = {
    castSpell       = true,
    periodicSpell   = true,
    meleeOnHitMagic = true,
    reflectMagic    = true,
}

function DamageEvent:Init(spec)
    CombatEvent.Init(self, spec)
    local isSec = ns.IsSecret(spec.amount)
    local numAmt = nil
    if not isSec then
        numAmt = ns.SafeNumber(spec.amount)
    end

    self.amount             = spec.amount
    self.isSecretAmount     = isSec
    self.exactNumericAmount = numAmt
    self.resolvedDamage     = numAmt or 0
    self.isCrit             = (spec.isCrit == true)
    self.school             = self.school or 1
    self.manaCost           = ns.SafeNumber(spec.manaCost) or 0
    self.bucket             = SpellCatalog:ClassifyDamageBucket(self.canonicalName or "Melee", self.school, self:IsPeriodic(), self.via)
    local critMult          = SPELL_CRIT_BUCKETS[self.bucket] and 1.5 or 2.0
    self.baseWeight         = self.isCrit and critMult or 1.0
end

function DamageEvent:OnRecorded(ledger)
    ledger.lastAllocationCache[self.actorKey] = nil
end

function DamageEvent:ComputeEffectiveWeight(burstMultiplier)
    if self.isPet then
        return self.baseWeight
    end
    return self.baseWeight * (burstMultiplier or 1.0)
end

function DamageEvent:ComputeBuffContribution(effects, stats, addMAP, addRAP, addPhysCrit, addSpellCrit)
    if self.isPet or not effects then return 0 end
    local dmg = self.resolvedDamage or 0
    if dmg <= 0 then return 0 end

    if effects.targetType and self.targetType ~= effects.targetType then
        return 0
    end

    local b = self.bucket
    local est = 0

    if b == "meleeAuto" or b == "meleeAbility" then
        if addMAP > 0 then
            local apShare = Clamp((addMAP / 14) / stats.meleeDPS, 0, 0.60)
            est = est + (dmg * apShare)
        end
        if b == "meleeAuto" and (effects.meleeHaste or 0) > 0 then
            est = est + (dmg * (effects.meleeHaste / (1 + effects.meleeHaste)))
        end
        if addPhysCrit > 0 then
            est = est + (dmg * (addPhysCrit / (1 + stats.physCrit)))
        end
    elseif b == "rangedAuto" or b == "rangedAbility" then
        if addRAP > 0 then
            local rapShare = Clamp((addRAP / 14) / stats.rangedDPS, 0, 0.60)
            est = est + (dmg * rapShare)
        end
        if b == "rangedAuto" and (effects.rangedHaste or 0) > 0 then
            est = est + (dmg * (effects.rangedHaste / (1 + effects.rangedHaste)))
        end
        if addPhysCrit > 0 then
            est = est + (dmg * (addPhysCrit / (1 + stats.rangedCrit)))
        end
    elseif b == "rangedTrap" then
        if addRAP > 0 then
            local rapShare = Clamp((addRAP / 14) / stats.rangedDPS, 0, 0.55)
            est = est + (dmg * rapShare)
        end
    elseif b == "meleeOnHitMagic" then
        if (effects.meleeHaste or 0) > 0 then
            est = est + (dmg * (effects.meleeHaste / (1 + effects.meleeHaste)))
        end
        if addSpellCrit > 0 then
            est = est + (dmg * ((addSpellCrit * 0.5) / (1 + stats.spellCrit * 0.5)))
        end
        if (effects.sp or 0) > 0 then
            local spShare = Clamp((effects.sp * 0.35) / (180 + stats.spellPower), 0, 0.35)
            est = est + (dmg * spShare)
        end
    elseif b == "reflectMagic" then
        if (effects.sp or 0) > 0 then
            local spShare = Clamp((effects.sp * 0.30) / (180 + stats.spellPower), 0, 0.30)
            est = est + (dmg * spShare)
        end
    elseif b == "periodicSpell" then
        if self.isCrit and addSpellCrit > 0 then
            est = est + (dmg * ((addSpellCrit * 0.5) / (1 + stats.spellCrit * 0.5)))
        end
        if (effects.sp or 0) > 0 then
            local spShare = Clamp(effects.sp / (180 + stats.spellPower), 0, 0.55)
            est = est + (dmg * spShare)
        end
    elseif b == "castSpell" or b == "spell" then
        if (effects.spellHaste or 0) > 0 then
            est = est + (dmg * (effects.spellHaste / (1 + effects.spellHaste)))
        end
        if addSpellCrit > 0 then
            est = est + (dmg * ((addSpellCrit * 0.5) / (1 + stats.spellCrit * 0.5)))
        end
        if (effects.sp or 0) > 0 then
            local spShare = Clamp(effects.sp / (180 + stats.spellPower), 0, 0.55)
            est = est + (dmg * spShare)
        end
    end

    if effects.schoolDmgPct and self.school and effects.schoolDmgPct[self.school] then
        local pct = effects.schoolDmgPct[self.school]
        est = est + (dmg * (pct / (1 + pct)))
    end

    if (effects.dmgPct or 0) > 0 then
        est = est + (dmg * (effects.dmgPct / (1 + effects.dmgPct)))
    end

    return math.min(est, dmg)
end

function DamageEvent:DescribeFeed()
    if not self:BelongsToLocalPlayer() then return nil end
    return {
        feed      = "DAMAGE",
        amount    = self.amount,
        isCrit    = self.isCrit,
        school    = self.school,
        spellName = self.spellName,
        icon      = self.icon,
        manaCost  = (self.manaCost and self.manaCost > 0) and self.manaCost or nil,
    }
end

function DamageEvent:ToTimelineHit(t0, duration)
    return {
        t          = Clamp((self.timestamp or t0) - t0, 0, duration),
        damage     = math.floor((self.resolvedDamage or 0) + 0.5),
        rawAmount  = self.amount,
        isCrit     = self.isCrit and true or false,
        targetType = self.targetType,
    }
end

--------------------------------------------------------------------------------
-- DoTTickEvent: Individual periodic tick spawned by a parent DoTEvent
--------------------------------------------------------------------------------
local DoTTickEvent = DamageEvent:Subclass("DoTTickEvent")
DoTTickEvent.kind = "DOT_TICK"
ns.DoTTickEvent = DoTTickEvent

function DoTTickEvent:IsPeriodic()
    return true
end

function DoTTickEvent:OnRecorded(ledger)
    if self.causeEventID then
        local parent = ledger.byID[self.causeEventID]
        if parent and parent.tickEventIDs then
            parent.tickEventIDs[#parent.tickEventIDs + 1] = self.id
        end
    end
    ledger.lastAllocationCache[self.actorKey] = nil
end

function DoTTickEvent:DescribeFeed()
    if not self:BelongsToLocalPlayer() then return nil end
    if ns.db and ns.db.showDotFeed then
        return {
            feed      = "DOT",
            key       = self.spellName,
            spellName = self.spellName,
            icon      = self.icon,
            amount    = self.amount,
            school    = self.school,
            manaCost  = (self.manaCost and self.manaCost > 0) and self.manaCost or nil,
        }
    end
    return DamageEvent.DescribeFeed(self)
end

--------------------------------------------------------------------------------
-- MissEvent: Attributed player or pet miss / dodge / parry / resist / block / etc.
--------------------------------------------------------------------------------
local MissEvent = CombatEvent:Subclass("MissEvent")
MissEvent.kind = "MISS"
ns.MissEvent = MissEvent

function MissEvent:Init(spec)
    CombatEvent.Init(self, spec)
    self.school     = self.school or 1
    self.missAction = ns.SafeString(spec.missAction) or "MISS"
    self.missType   = ns.SafeString(spec.missType) or SpellCatalog.MISS_LABELS[self.missAction] or "Miss"
end

function MissEvent:DescribeFeed()
    if not self:BelongsToLocalPlayer() then return nil end
    return {
        feed      = "MISS",
        missType  = self.missType,
        spellName = self.spellName,
        icon      = self.icon,
    }
end

function MissEvent:ToTimelineHit(t0, duration)
    return {
        t          = Clamp((self.timestamp or t0) - t0, 0, duration),
        damage     = 0,
        isCrit     = false,
        isMiss     = true,
        missType   = self.missType,
        targetType = self.targetType,
    }
end

-- Shared factory for building either a DamageEvent or MissEvent from a CombatSignal
function CombatEvent.NewImpactFromSignal(signal, spec)
    local payload = {
        timestamp      = signal.timestamp,
        actorKey       = spec.actorKey,
        actorUnit      = spec.actorUnit,
        ownerUnit      = spec.ownerUnit,
        actorGUID      = spec.actorGUID,
        actorName      = spec.actorName,
        isLocalPlayer  = spec.isLocalPlayer,
        isPet          = spec.isPet,
        targetUnit     = signal.unitTarget,
        targetName     = signal.targetName,
        targetKey      = signal.targetKey,
        targetType     = signal.targetType,
        spellID        = spec.spellID,
        spellName      = spec.spellName,
        icon           = spec.icon,
        school         = signal.schoolMask or spec.school or 1,
        auraInstanceID = spec.auraInstanceID,
        causeEventID   = spec.causeEventID,
        manaCost       = spec.manaCost,
        via            = spec.via,
    }
    if signal.isMiss then
        payload.missAction = signal.action
        payload.missType   = signal.missLabel
        return MissEvent:New(payload)
    end
    payload.amount = signal.amount
    payload.isCrit = signal.isCrit
    return DamageEvent:New(payload)
end

--------------------------------------------------------------------------------
-- CastEvent: Spell/ability cast or channel initiation (player, pet, or group actor)
--------------------------------------------------------------------------------
local CastEvent = CombatEvent:Subclass("CastEvent")
CastEvent.kind = "CAST"
ns.CastEvent = CastEvent

function CastEvent:Init(spec)
    CombatEvent.Init(self, spec)
    local now = self.timestamp
    self.rawSpellID       = spec.rawSpellID -- in-memory only (may unlock post-combat for group units)
    self.isManual         = (spec.isManual == true)
    self.castDuration     = ns.SafeNumber(spec.castDuration) or 0
    self.likelySelfBuff   = (spec.likelySelfBuff == true)
    self.isRangedAuto     = (spec.isRangedAuto == true)
    self.isNextMelee      = (spec.isNextMelee == true)
    self.sawZeroTrigger   = false
    self.isHeal           = (spec.isHeal == true)
    self.isPetTarget      = (spec.isPetTarget == true)
    self.isSelfOnly       = (spec.isSelfOnly == true)
    self.isChannel        = (spec.isChannel == true)
    self.channelStopAt    = ns.SafeNumber(spec.channelStopAt)
    self.isAoE            = (spec.isAoE == true)
    self.firstHitAt       = nil
    self.hitCount         = 0
    self.hitUnits         = nil
    self.isNonDamaging    = (spec.isNonDamaging == true)
    self.missOnly         = (spec.missOnly == true)
    self.expectsDirectHit = (spec.expectsDirectHit == true)
    self.impactConsumed   = false
    self.manaCost         = ns.SafeNumber(spec.manaCost) or 0
    self.manaCostPerSec   = ns.SafeNumber(spec.manaCostPerSec) or 0
    self.isFreeProc       = (spec.isFreeProc == true)
    self.manaTagConsumed  = false

    local window = 3.2
    if self.isHeal then
        window = self.isAoE and 1.25 or 0.90
    elseif self.missOnly then
        window = SpellCatalog:IsRangedAbility(self.spellName) and 0.85 or 0.40
    elseif self.isNextMelee then
        window = 0.35
    elseif self.isPet then
        window = 0.20
    end
    self.expiresAt = spec.expiresAt or (now + window)
end

function CastEvent:OnRecorded(ledger)
    if self.isHeal and self.expectsDirectHit then
        local q = ledger.pendingHealCasts
        ledger:PrunePendingHealCasts(self.timestamp)
        q[#q + 1] = self
        if #q > (MAX_PENDING_CASTS + 2) then
            table.remove(q, 1)
        end
        return
    end
    if self.expectsDirectHit then
        local q = ledger.pendingCasts[self.actorKey]
        if not q then
            q = {}
            ledger.pendingCasts[self.actorKey] = q
        end
        ledger:PrunePendingCasts(self.actorKey, self.timestamp)
        if self.isNextMelee then
            for i = #q, 1, -1 do
                if q[i].isNextMelee then
                    q[i].impactConsumed = true
                    table.remove(q, i)
                end
            end
        elseif self.isPet then
            for i = #q, 1, -1 do
                if q[i].isPet then
                    q[i].impactConsumed = true
                    table.remove(q, i)
                end
            end
        end
        q[#q + 1] = self
        if #q > (MAX_PENDING_CASTS + 2) then
            table.remove(q, 1)
        end
    end
    if self.isChannel and not self:BelongsToLocalPlayer() then
        local prevCh = ledger.activeChannels[self.actorKey]
        if prevCh and prevCh.StopChannel then
            prevCh:StopChannel(self.timestamp)
        end
        ledger.activeChannels[self.actorKey] = self
    end
end

function CastEvent:IsPendingImpact(now)
    return self.expectsDirectHit and (not self.impactConsumed) and (now <= self.expiresAt)
end

function CastEvent:StopChannel(now)
    if self.isChannel and not self.channelStopAt then
        self.channelStopAt = now or GetTime()
    end
end

function CastEvent:ResolveDynamicIcon()
    if self.isPet then
        return ns.GetPetIconSafe()
    end
    if self.spellName == "Auto Shot" or self.spellName == "Throw" then
        return ns.GetRangedIcon()
    end
    return self.icon
end

function CastEvent:SpawnImpactEvent(signal, viaOverride)
    if self.isAoE then
        self.hitUnits = self.hitUnits or {}
        local uKey = signal.unitTarget or signal.targetKey or "_hit"
        self.hitUnits[uKey] = true
        self.hitCount = (self.hitCount or 0) + 1
        if not self.firstHitAt then
            self.firstHitAt = signal.timestamp
            self.expiresAt = math.min(self.expiresAt, signal.timestamp + 0.30)
        end
        if self.hitCount >= 16 then
            self.impactConsumed = true
        end
    else
        self.impactConsumed = true
    end
    if signal.isMiss and self.linkedDotEvent and (not self.isAoE) then
        self.linkedDotEvent:Stop(signal.timestamp, true)
    end
    local tagMana = nil
    if (not signal.isMiss) and (not self.manaTagConsumed) and (self.manaCost or 0) > 0 then
        self.manaTagConsumed = true
        tagMana = self.manaCost
    end
    local baseClean = CleanSpellName(self.spellName) or self.spellName or "Attack"
    local dispName = self.isPet and ("Pet: " .. baseClean) or baseClean
    return CombatEvent.NewImpactFromSignal(signal, {
        actorKey      = self.actorKey,
        actorUnit     = self.actorUnit,
        ownerUnit     = self.ownerUnit,
        actorGUID     = self.actorGUID,
        actorName     = self.actorName,
        isLocalPlayer = self.isLocalPlayer,
        isPet         = self.isPet,
        spellID       = self.spellID,
        spellName     = dispName,
        icon          = self:ResolveDynamicIcon(),
        school        = self.school,
        causeEventID  = self.id,
        manaCost      = tagMana,
        via           = viaOverride or (self.isPet and "pet_ability" or "cast"),
    })
end

-- Encapsulates Forever 16001 on-next-melee state machine (Raptor Strike, Heroic Strike, Cleave, Maul)
function CastEvent:EvaluateNextMeleeSignal(signal, actorState)
    local now = signal.timestamp
    if now > self.expiresAt then
        self.impactConsumed = true
        return "EXPIRED", nil
    end
    if not signal:IsPhysical() then
        return "IGNORE", nil
    end
    if not signal.isMiss then
        if (not self.sawZeroTrigger) and (not signal.isCrit) and signal:IsZeroTriggerCandidate() then
            self.sawZeroTrigger = true
            return "SUPPRESS_ZERO_TRIGGER", nil
        end
    end

    if actorState then
        if actorState.ConsumeNextMeleeSwing then
            actorState:ConsumeNextMeleeSwing(now)
        elseif actorState.AdvanceMainHandSwing then
            actorState:AdvanceMainHandSwing(now)
        end
    end
    return "MATCHED", self:SpawnImpactEvent(signal, "next_melee")
end

function CastEvent:MatchesHealSignal(signal)
    local now = signal.timestamp
    if not self.isHeal or not self:IsPendingImpact(now) then
        return false
    end
    if self.isAoE and self.hitUnits and signal.unitTarget and self.hitUnits[signal.unitTarget] then
        return false
    end
    if self.isSelfOnly and signal.unitTarget ~= "player" then
        return false
    end
    if self.isPetTarget and signal.unitTarget ~= "pet" then
        return false
    end
    if (not self.isAoE) and (not self.isPetTarget) and self.targetName and signal.targetName then
        local wantShort = ns.ShortPlayerName(self.targetName) or self.targetName
        local gotShort = ns.ShortPlayerName(signal.targetName) or signal.targetName
        if wantShort ~= gotShort then
            return false
        end
    end
    local mask = signal.schoolMask
    if mask and mask > 0 and self.school and self.school ~= mask then
        return false
    end
    return true
end

function CastEvent:SpawnHealEvent(signal, viaOverride)
    if self.isAoE then
        self.hitUnits = self.hitUnits or {}
        local uKey = signal.unitTarget or signal.targetKey or "_heal"
        self.hitUnits[uKey] = true
        self.hitCount = (self.hitCount or 0) + 1
        if not self.firstHitAt then
            self.firstHitAt = signal.timestamp
            self.expiresAt = math.min(self.expiresAt, signal.timestamp + 0.35)
        end
        if self.hitCount >= 20 then
            self.impactConsumed = true
        end
    else
        self.impactConsumed = true
    end
    local tagMana = nil
    if (not self.manaTagConsumed) and (self.manaCost or 0) > 0 then
        self.manaTagConsumed = true
        tagMana = self.manaCost
    end
    local clean = CleanSpellName(self.spellName) or self.spellName or "Heal"
    return ns.HealEvent:New({
        timestamp     = signal.timestamp,
        actorKey      = self.actorKey,
        actorUnit     = self.actorUnit,
        ownerUnit     = self.ownerUnit,
        actorGUID     = self.actorGUID,
        actorName     = self.actorName,
        isLocalPlayer = true,
        targetUnit    = signal.unitTarget,
        targetName    = signal.targetName,
        targetKey     = signal.targetKey,
        spellID       = self.spellID,
        spellName     = clean,
        icon          = self.icon,
        school        = signal.schoolMask or self.school or 2,
        amount        = signal.amount,
        isCrit        = signal.isCrit,
        isPeriodic    = false,
        manaCost      = tagMana,
        causeEventID  = self.id,
        via           = viaOverride or (self.isAoE and "aoe_heal" or "heal_cast"),
    })
end

function CastEvent:MatchesDirectSignal(signal, actorState, strictSchoolOnly)
    local now = signal.timestamp
    if not self:IsPendingImpact(now) then
        return false
    end
    if self.missOnly and not signal.isMiss then
        return false
    end
    if signal.isOffTarget and not self.isAoE then
        return false
    end
    if self.isAoE and self.hitUnits and signal.unitTarget and self.hitUnits[signal.unitTarget] then
        return false
    end
    if self.isPet then
        if not actorState or not actorState:IsPetAttackingTarget() then
            return false
        end
    end

    if signal.isMiss then
        -- Ranged attacks can NEVER be parried in WoW (dodge/block/miss/immune only)
        if signal.action == "PARRY" and SpellCatalog:IsRangedAbility(self.spellName) then
            return false
        end
        if signal:IsSpellOnlyMiss() and self.school == 1 then
            return false
        end
        local isPhysDelivered = SpellCatalog:IsPhysicalDeliveredAbility(self.spellName)
        if signal:IsWeaponAvoid() and (not isPhysDelivered) then
            return false
        end
        -- Pure spell/mark missOnly casts (e.g. Hunter's Mark, Taunt, Fear) cannot emit a physical
        -- white MISS; only IMMUNE / RESIST / REFLECT / EVADE or an explicit magical school match.
        if self.missOnly and (not isPhysDelivered) and signal.action == "MISS" and (signal.schoolMask == nil or signal.schoolMask == 1) then
            return false
        end
    end

    local mask = signal.schoolMask
    if signal.isMiss and mask == 1 and self.school and self.school > 1
        and SpellCatalog:IsPhysicalDeliveredAbility(self.spellName) then
        return true
    end
    if strictSchoolOnly then
        return mask ~= nil and self.school ~= nil and self.school == mask
    end
    return (not mask) or (self.school == nil) or (self.school == mask)
end

-- Post-combat secret spellID unlock for group-unit CastEvents
function CastEvent:TryUnlockSpellIdentity()
    if self.spellName then
        return true
    end
    local sid = ns.SafeNumber(self.rawSpellID)
    if not sid then
        return false
    end
    local sName, sIcon = ns.GetSpellInfoSafe(sid)
    if not sName then
        return false
    end
    local display = self.isPet and ("Pet: " .. sName) or sName
    self:SetSpellIdentity(display, sid, sIcon, SpellCatalog:GetKnownSchool(sName))
    if self.isPet then
        self.isNonDamaging = SpellCatalog:IsNonDamaging(sName) or (SpellCatalog.NON_DAMAGING_PET_CASTS[sName] == true)
    else
        self.isNonDamaging = SpellCatalog:IsNonDamaging(sName)
    end
    return true
end

--------------------------------------------------------------------------------
-- DoTEvent: Active periodic damage lifecycle (DoTs, Traps, and Channeled spells)
--------------------------------------------------------------------------------
local DoTEvent = CombatEvent:Subclass("DoTEvent")
DoTEvent.kind = "DOT"
ns.DoTEvent = DoTEvent

function DoTEvent:Init(spec)
    CombatEvent.Init(self, spec)
    local meta = spec.meta or {}
    local now = self.timestamp
    local isChannel = (spec.isChannel == true) or (meta.isChannel == true)
    local isTrap = (spec.isTrap == true) or (meta.isTrap == true)
    local isAoE = (spec.isAoE == true) or (meta.isAoE == true)
    local rawPeriod = ns.SafeNumber(spec.period) or ns.SafeNumber(meta.period) or (isChannel and 1.0 or 3.0)
    local period = math.max(0.25, rawPeriod)
    local burnDuration = math.max(0.5, ns.SafeNumber(spec.duration) or ns.SafeNumber(meta.duration) or (isChannel and 3.5 or 24.0))
    local armDuration = math.max(burnDuration, ns.SafeNumber(meta.armDuration) or burnDuration)
    local phaseLocked = (spec.phaseLocked == true)
    local initialTTL = (isTrap and not phaseLocked) and armDuration or burnDuration

    self.school       = self.school or ns.SafeNumber(meta.school)
    self.period       = period
    self.duration     = burnDuration
    self.armDuration  = armDuration
    self.appliedAt    = now
    self.expiresAt    = ns.SafeNumber(spec.expiresAt) or (now + initialTTL)
    self.isChannel    = isChannel
    self.isTrap       = isTrap
    self.isAoE        = isAoE
    self.missOnly     = (spec.missOnly == true) or (meta.missOnly == true)
    self.hasDirectHit = (meta.hasDirectHit == true)
    self.phaseLocked   = phaseLocked
    self.stoppedAt     = nil
    self.lastPulseAt     = nil
    self.pulseHitUnits   = nil
    self.tickCount       = 0
    self.tickEventIDs    = {}
    self.manaCost        = ns.SafeNumber(spec.manaCost) or 0
    self.manaCostPerSec  = ns.SafeNumber(spec.manaCostPerSec) or 0
    self.manaTagConsumed = false

    if isTrap or isAoE then
        self.targetKey = "_aoe"
    end

    -- Traps placed on the ground wait for their first trigger tick (`nextTickAt = nil`)
    -- unless already phase-locked from an active target aura scan!
    if phaseLocked or not isTrap then
        self.nextTickAt = now + period
    else
        self.nextTickAt = nil
    end
end

function DoTEvent:OnRecorded(ledger)
    if self.isChannel then
        local prev = ledger.activeChannels[self.actorKey]
        if prev and prev.StopChannel then
            prev:StopChannel(self.timestamp)
        end
        ledger.activeChannels[self.actorKey] = self
    elseif self.spellName then
        local byActor = ledger.activeDots[self.actorKey]
        if not byActor then
            byActor = {}
            ledger.activeDots[self.actorKey] = byActor
        end
        local byTarget = byActor[self.spellName]
        if not byTarget then
            byTarget = {}
            byActor[self.spellName] = byTarget
        end
        byTarget[self.targetKey] = self
    end
    if self.auraInstanceID and self.targetUnit then
        ledger:IndexAura(self.targetUnit, self.auraInstanceID, self)
    end
end

function DoTEvent:OnAuraRemoved(ledger, _, _, now)
    self:Stop(now, true)
    local byActor = ledger.activeDots[self.actorKey]
    local byTarget = byActor and self.spellName and byActor[self.spellName]
    if byTarget and byTarget[self.targetKey] == self then
        byTarget[self.targetKey] = nil
    end
    return self
end

function DoTEvent:IsAlive(now)
    if self.isChannel then
        if self.stoppedAt and (now - self.stoppedAt) > 0.25 then
            return false
        end
        if self.expiresAt and now > (self.expiresAt + 0.35) then
            return false
        end
        return true
    end
    if self.stoppedAt and now >= self.stoppedAt then
        return false
    end
    return now <= (self.expiresAt or 0)
end

function DoTEvent:Stop(now, immediateExpire)
    local t = now or GetTime()
    self.stoppedAt = t
    if immediateExpire or not self.isChannel then
        self.expiresAt = math.min(self.expiresAt or t, t)
    end
end

function DoTEvent:StopChannel(now)
    self:Stop(now, false)
end

function DoTEvent:RefreshApplication(now, meta, icon, phaseLocked, explicitExpiresAt)
    meta = meta or {}
    local period = math.max(0.25, ns.SafeNumber(meta.period) or self.period or 3.0)
    local burnDuration = math.max(0.5, ns.SafeNumber(meta.duration) or self.duration or 24.0)
    local armDuration = math.max(burnDuration, ns.SafeNumber(meta.armDuration) or self.armDuration or burnDuration)
    local locked = (phaseLocked == true)
    local ttl = (self.isTrap and not locked) and armDuration or burnDuration

    self.appliedAt   = now
    self.period      = period
    self.duration    = burnDuration
    self.armDuration = armDuration
    self.expiresAt   = ns.SafeNumber(explicitExpiresAt) or (now + ttl)
    self.stoppedAt     = nil
    self.phaseLocked   = locked
    self.lastPulseAt   = nil
    if self.pulseHitUnits then wipe(self.pulseHitUnits) end
    if icon then
        self.icon = ns.SafeNumber(icon) or ns.SafeString(icon) or self.icon
    end
    if meta.school then
        self.school = ns.SafeNumber(meta.school) or self.school
    end
    if meta.manaCost ~= nil then
        self.manaCost        = ns.SafeNumber(meta.manaCost) or 0
        self.manaTagConsumed = (self.manaCost <= 0)
    end

    if locked or not self.isTrap then
        self.nextTickAt = now + period
    else
        self.nextTickAt = nil
    end
end

function DoTEvent:AdvanceTickPhase(now, signalUnit)
    local period = math.max(0.25, self.period or (self.isChannel and 1.0 or 3.0))
    local wasLocked = self.phaseLocked
    local inSameAoEWave = self.isAoE and self.lastPulseAt and (now - self.lastPulseAt) <= 0.45
    self.phaseLocked = true
    if not inSameAoEWave then
        self.lastPulseAt = now
        self.nextTickAt = now + period
        if self.pulseHitUnits then
            wipe(self.pulseHitUnits)
        end
    end
    if self.isAoE and signalUnit then
        self.pulseHitUnits = self.pulseHitUnits or {}
        self.pulseHitUnits[signalUnit] = true
    end
    if self.isTrap and not wasLocked then
        self.expiresAt = now + (self.duration or 22)
    end
    self.tickCount = (self.tickCount or 0) + 1
end

local function HasConfirmedPlayerHarmfulAura(unit, spellName)
    if not unit or not spellName or not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then
        return false
    end
    local cleanWant = CleanSpellName(spellName) or spellName
    for i = 1, 20 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HARMFUL|PLAYER")
        if not ok or ns.IsSecret(aura) or not aura then break end
        if not ns.IsSecret(aura.name) then
            local aName = ns.SafeString(aura.name)
            if aName then
                local cleanA = CleanSpellName(aName) or aName
                if cleanA == cleanWant or aName == spellName then
                    return true
                end
            end
        end
    end
    return false
end

function DoTEvent:ScoreInitialMiss(signal, activeTargetKey, now)
    if self.isChannel or self.phaseLocked or not self:IsAlive(now) then
        return nil
    end

    -- Armed ground traps (Immolation Trap, Explosive Trap, Fire Nova Totem, Freezing/Frost/Snake Trap)
    -- can sit armed for up to 60s+ and trigger IMMUNE / RESIST / ABSORB with schoolMask = school, 0 (nil), or 1.
    if self.isTrap then
        if signal:IsWeaponAvoid() then
            return nil
        end
        local mask = signal.schoolMask
        if mask and self.school and self.school == mask then
            -- Exact school match on non-weapon-avoid miss (IMMUNE, RESIST, ABSORB, MISS, etc.)
        elseif (mask == nil or mask == 1) and SpellCatalog.TRAP_MISS_ACTIONS[signal.action] then
            -- Ambiguous/physical-masked IMMUNE, RESIST, or ABSORB
        else
            return nil
        end
        local age = math.max(0, now - (self.appliedAt or self.timestamp or 0))
        return 0.50 + math.min(0.45, age * 0.005)
    end

    if self.targetKey ~= "_aoe" and self.targetKey ~= activeTargetKey then
        return nil
    end
    -- Ranged DoTs (Serpent Sting, Wyvern Sting, Black Arrow) can NEVER be parried
    if signal.action == "PARRY" and SpellCatalog:IsRangedAbility(self.spellName) then
        return nil
    end
    if signal:IsSpellOnlyMiss() and (self.school or 1) == 1 then
        return nil
    end
    local isPhysDelivered = SpellCatalog:IsPhysicalDeliveredAbility(self.spellName)
    if signal:IsWeaponAvoid() and (self.school or 1) > 1 and (not isPhysDelivered) then
        return nil
    end
    -- If the DoT debuff is already readable on the enemy, the application definitely succeeded!
    if signal.unitTarget and HasConfirmedPlayerHarmfulAura(signal.unitTarget, self.spellName) then
        return nil
    end
    local mask = signal.schoolMask
    if mask and self.school and self.school ~= mask then
        -- Ranged/melee-delivered magical DoTs (e.g. Serpent Sting, Wyvern Sting, Black Arrow)
        -- often emit IMMUNE / MISS / DODGE / PARRY / BLOCK with schoolMask=1 (Physical delivery).
        local act = signal.action
        local isPhysDeliveryAction = (act == "IMMUNE" or act == "MISS" or act == "DODGE" or act == "PARRY" or act == "BLOCK")
        local allowPhysDelivery = (mask == 1) and isPhysDeliveryAction and isPhysDelivered
        if not allowPhysDelivery then
            return nil
        end
    end
    local maxWindow = ((self.school or 1) == 1) and 0.45
        or (isPhysDelivered and 0.95 or math.min(1.80, (self.period or 3.0) * 0.70))
    local age = now - (self.appliedAt or self.timestamp or 0)
    if age >= -0.05 and age <= maxWindow then
        return age
    end
    return nil
end

function DoTEvent:SpawnInitialMissEvent(signal, now)
    if self.isTrap and self.isAoE then
        self:AdvanceTickPhase(now, signal.unitTarget)
    else
        self:Stop(now, true)
    end
    return MissEvent:New({
        timestamp      = now,
        actorKey       = self.actorKey,
        actorUnit      = self.actorUnit,
        ownerUnit      = self.ownerUnit,
        actorGUID      = self.actorGUID,
        actorName      = self.actorName,
        isLocalPlayer  = self.isLocalPlayer,
        targetUnit     = signal.unitTarget,
        targetName     = signal.targetName,
        targetKey      = signal.targetKey,
        targetType     = signal.targetType,
        spellID        = self.spellID,
        spellName      = self.spellName,
        icon           = self.icon,
        school         = signal.schoolMask or self.school or 1,
        missAction     = signal.action,
        missType       = signal.missLabel,
        auraInstanceID = self.auraInstanceID,
        causeEventID   = self.id,
        via            = self.isTrap and "trap_miss" or "dot_cast_miss",
    })
end

local function HasPlayerHarmfulAuraOrSecret(unit, spellName)
    if not unit or not spellName or not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then
        return true
    end
    local cleanWant = CleanSpellName(spellName) or spellName
    for i = 1, 20 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HARMFUL|PLAYER")
        if not ok then return true end
        if ns.IsSecret(aura) then return true end
        if not aura then break end
        if ns.IsSecret(aura.name) then return true end
        local aName = ns.SafeString(aura.name)
        if aName then
            local cleanA = CleanSpellName(aName) or aName
            if cleanA == cleanWant or aName == spellName then
                return true
            end
        end
    end
    return false
end

function DoTEvent:ScoreDueTick(schoolMask, activeTargetName, now, signalUnit, signal)
    if not self:IsAlive(now) then
        return nil
    end
    local isMiss = (signal ~= nil and signal.isMiss == true)
    if self.missOnly and not isMiss then
        return nil
    end
    if isMiss then
        if signal:IsSpellOnlyMiss() and (self.school or 1) == 1 then
            return nil
        end
        if signal:IsWeaponAvoid() and (self.school or 1) > 1 then
            return nil
        end
        if schoolMask and self.school and self.school ~= schoolMask then
            return nil
        end
        if (not schoolMask) and self.isTrap and (not self.nextTickAt) and not SpellCatalog.TRAP_MISS_ACTIONS[signal.action] then
            return nil
        end
    elseif self.school ~= schoolMask then
        return nil
    end

    -- Multi-target AoE wave: allow distinct enemy units hit in the same pulse (<= 0.45s)
    -- to match, while deduplicating per unit so party spells on the same target can't hijack it.
    if self.isAoE and self.lastPulseAt then
        local waveAge = now - self.lastPulseAt
        if waveAge >= 0 and waveAge <= 0.45 then
            if self.pulseHitUnits and signalUnit and self.pulseHitUnits[signalUnit] then
                return nil
            end
            return waveAge * 0.5
        end
    end

    if self.isChannel then
        local chanPeriod = math.max(0.25, self.period or 1.0)
        local err = math.abs(now - (self.nextTickAt or now))
        local chanTol = self.phaseLocked and math.max(0.50, chanPeriod * 0.50) or (chanPeriod + 0.35)
        if err <= chanTol then
            return err
        end
        return nil
    end

    local score
    local maxTol
    if self.isTrap and not self.nextTickAt then
        if (not isMiss) and (not self.isAoE) and signalUnit and not HasPlayerHarmfulAuraOrSecret(signalUnit, self.spellName) then
            return nil
        end
        score = 0.45
        maxTol = 0.80
    else
        local period = math.max(0.25, self.period or 3.0)
        while self.nextTickAt and (now - self.nextTickAt) > (period * 0.65) do
            self.nextTickAt = self.nextTickAt + period
        end
        if (not self.phaseLocked) and self.nextTickAt and now < (self.nextTickAt - 0.20) then
            return nil
        end
        score = math.abs(now - (self.nextTickAt or now))
        if self.phaseLocked then
            maxTol = math.min(0.65, math.max(0.45, period * 0.35))
        else
            maxTol = math.min(0.95, math.max(0.60, period * 0.48))
        end
    end

    if (not self.isAoE) and (not self.isTrap) then
        if signalUnit and self.targetUnit and self.targetUnit:find("^nameplate") and signalUnit:find("^nameplate") and self.targetUnit ~= signalUnit then
            score = score + 1.50
        elseif activeTargetName and self.targetName and self.targetName ~= activeTargetName then
            score = score + 1.50
        end
    end

    if score <= maxTol then
        return score
    end
    return nil
end

function DoTEvent:SpawnTickEvent(signal, now, viaOverride)
    self:AdvanceTickPhase(now, signal.unitTarget)
    if signal.isMiss then
        local via = viaOverride or (self.isChannel and "channel_miss" or "dot_tick_miss")
        return MissEvent:New({
            timestamp      = now,
            actorKey       = self.actorKey,
            actorUnit      = self.actorUnit,
            ownerUnit      = self.ownerUnit,
            actorGUID      = self.actorGUID,
            actorName      = self.actorName,
            isLocalPlayer  = self.isLocalPlayer,
            targetUnit     = signal.unitTarget,
            targetName     = signal.targetName or self.targetName,
            targetKey      = self.targetKey,
            targetType     = signal.targetType or self.targetType,
            spellID        = self.spellID,
            spellName      = self.spellName,
            icon           = self.icon,
            school         = signal.schoolMask or self.school or 1,
            missAction     = signal.action,
            missType       = signal.missLabel,
            auraInstanceID = self.auraInstanceID,
            causeEventID   = self.id,
            via            = via,
        })
    end
    local tagMana = nil
    if (not self.manaTagConsumed) and (self.manaCost or 0) > 0 and (not self.hasDirectHit) then
        self.manaTagConsumed = true
        tagMana = self.manaCost
    end
    local via = viaOverride or (self.isChannel and "channel_tick" or "dot_phase")
    return DoTTickEvent:New({
        timestamp      = now,
        actorKey       = self.actorKey,
        actorUnit      = self.actorUnit,
        ownerUnit      = self.ownerUnit,
        actorGUID      = self.actorGUID,
        actorName      = self.actorName,
        isLocalPlayer  = self.isLocalPlayer,
        targetUnit     = signal.unitTarget,
        targetName     = signal.targetName or self.targetName,
        targetKey      = self.targetKey,
        targetType     = signal.targetType or self.targetType,
        spellID        = self.spellID,
        spellName      = self.spellName,
        icon           = self.icon,
        school         = signal.schoolMask or self.school or 1,
        amount         = signal.amount,
        isCrit         = signal.isCrit,
        manaCost       = tagMana,
        auraInstanceID = self.auraInstanceID,
        causeEventID   = self.id,
        via            = via,
    })
end

--------------------------------------------------------------------------------
-- HealEvent: Attributed player healing (direct, AoE, HoT tick, self-heal, pet heal)
--------------------------------------------------------------------------------
local HealEvent = CombatEvent:Subclass("HealEvent")
HealEvent.kind = "HEAL"
ns.HealEvent = HealEvent

function HealEvent:Init(spec)
    CombatEvent.Init(self, spec)
    self.amount          = spec.amount -- may be a Forever 16001 secret value; keep opaque!
    self.isSecretAmount  = ns.IsSecret(spec.amount)
    self.isCrit          = (spec.isCrit == true)
    self.isPeriodic      = (spec.isPeriodic == true)
    self.isSelf          = (self.targetUnit == "player")
    self.manaCost        = ns.SafeNumber(spec.manaCost) or 0
    self.targetShortName = self.targetName and (ns.ShortPlayerName(self.targetName) or self.targetName) or nil

    local toppedOff = nil
    if self.targetUnit and UnitHealth and UnitHealthMax then
        local okH, rawHP = pcall(UnitHealth, self.targetUnit)
        local okM, rawMax = pcall(UnitHealthMax, self.targetUnit)
        local hp = okH and ns.SafeNumber(rawHP) or nil
        local maxHP = okM and ns.SafeNumber(rawMax) or nil
        if hp and maxHP and maxHP > 0 then
            toppedOff = (hp >= (maxHP - 1))
        end
    end
    self.targetToppedOff = toppedOff
end

function HealEvent:IsPeriodic()
    return self.isPeriodic == true
end

function HealEvent:DescribeFeed()
    if not self:BelongsToLocalPlayer() then return nil end
    return {
        feed        = "HEAL",
        amount      = self.amount,
        isCrit      = self.isCrit,
        spellName   = self.spellName,
        icon        = self.icon,
        targetLabel = (not self.isSelf) and self.targetShortName or nil,
        isPeriodic  = self.isPeriodic,
        manaCost    = (self.manaCost and self.manaCost > 0) and self.manaCost or nil,
    }
end

function HealEvent:ToTimelineHit(t0, duration)
    return {
        t          = Clamp((self.timestamp or t0) - t0, 0, duration),
        damage     = math.floor((self.resolvedHeal or 0) + 0.5),
        rawAmount  = self.amount,
        isCrit     = self.isCrit and true or false,
        isHeal     = true,
        targetName = self.targetShortName,
    }
end

--------------------------------------------------------------------------------
-- HoTEvent: Active friendly Heal-over-Time or channeled heal lifecycle
--------------------------------------------------------------------------------
local HoTEvent = DoTEvent:Subclass("HoTEvent")
HoTEvent.kind = "HOT"
ns.HoTEvent = HoTEvent

function HoTEvent:Init(spec)
    DoTEvent.Init(self, spec)
    local meta = spec.meta or {}
    self.isPetTarget = (spec.isPetTarget == true) or (meta.isPetTarget == true)
    self.isSelfOnly  = (spec.isSelfOnly == true) or (meta.isSelfOnly == true)
end

function HoTEvent:OnRecorded(ledger)
    if self.isChannel then
        local prev = ledger.activeHealChannel
        if prev and prev.StopChannel then
            prev:StopChannel(self.timestamp)
        end
        ledger.activeHealChannel = self
    elseif self.spellName then
        local byTarget = ledger.activeHots[self.spellName]
        if not byTarget then
            byTarget = {}
            ledger.activeHots[self.spellName] = byTarget
        end
        byTarget[self.targetKey] = self
    end
    if self.auraInstanceID and self.targetUnit then
        ledger:IndexAura(self.targetUnit, self.auraInstanceID, self)
    end
end

function HoTEvent:OnAuraRemoved(ledger, _, _, now)
    self:Stop(now, true)
    local byTarget = self.spellName and ledger.activeHots[self.spellName]
    if byTarget and byTarget[self.targetKey] == self then
        byTarget[self.targetKey] = nil
    end
    return self
end

function HoTEvent:ScoreDueHeal(signal, now)
    if not self:IsAlive(now) then
        return nil
    end
    local mask = signal.schoolMask
    if mask and mask > 0 and self.school and self.school ~= mask then
        return nil
    end
    if self.isSelfOnly and signal.unitTarget ~= "player" then
        return nil
    end
    if self.isPetTarget and signal.unitTarget ~= "pet" then
        return nil
    end
    if self.isAoE and self.lastPulseAt then
        local waveAge = now - self.lastPulseAt
        if waveAge >= 0 and waveAge <= 0.45 then
            if self.pulseHitUnits and signal.unitTarget and self.pulseHitUnits[signal.unitTarget] then
                return nil
            end
            return waveAge * 0.5
        end
    end
    if (not self.isAoE) and (not self.isPetTarget) and signal.unitTarget and self.targetUnit then
        if self.targetUnit ~= signal.unitTarget then
            local wantShort = self.targetName and (ns.ShortPlayerName(self.targetName) or self.targetName) or nil
            local gotShort = signal.targetName and (ns.ShortPlayerName(signal.targetName) or signal.targetName) or nil
            if not (wantShort and gotShort and wantShort == gotShort) then
                return nil
            end
        end
    end
    if self.isChannel then
        local chanPeriod = math.max(0.25, self.period or 1.0)
        local err = math.abs(now - (self.nextTickAt or now))
        local chanTol = self.phaseLocked and math.max(0.55, chanPeriod * 0.55) or (chanPeriod + 0.50)
        if err <= chanTol then return err end
        return nil
    end
    local period = math.max(0.25, self.period or 3.0)
    while self.nextTickAt and (now - self.nextTickAt) > (period * 0.65) do
        self.nextTickAt = self.nextTickAt + period
    end
    local err = math.abs(now - (self.nextTickAt or now))
    local maxTol = self.phaseLocked and math.min(0.75, math.max(0.45, period * 0.35))
        or math.min(1.10, math.max(0.65, period * 0.48))
    if err <= maxTol then
        return err
    end
    return nil
end

function HoTEvent:SpawnTickEvent(signal, now, viaOverride)
    self:AdvanceTickPhase(now, signal.unitTarget)
    local tagMana = nil
    if (not self.manaTagConsumed) and (self.manaCost or 0) > 0 and (not self.hasDirectHit) then
        self.manaTagConsumed = true
        tagMana = self.manaCost
    end
    local via = viaOverride or (self.isChannel and "heal_channel" or "hot_tick")
    return HealEvent:New({
        timestamp      = now,
        actorKey       = self.actorKey,
        actorUnit      = self.actorUnit,
        ownerUnit      = self.ownerUnit,
        actorGUID      = self.actorGUID,
        actorName      = self.actorName,
        isLocalPlayer  = true,
        targetUnit     = signal.unitTarget,
        targetName     = signal.targetName or self.targetName,
        targetKey      = signal.targetKey or self.targetKey,
        spellID        = self.spellID,
        spellName      = self.spellName,
        icon           = self.icon,
        school         = signal.schoolMask or self.school or 2,
        amount         = signal.amount,
        isCrit         = signal.isCrit,
        isPeriodic     = true,
        manaCost       = tagMana,
        auraInstanceID = self.auraInstanceID,
        causeEventID   = self.id,
        via            = via,
    })
end

--------------------------------------------------------------------------------
-- AuraEvent: Unified helpful buff / secret auraInstanceID lifecycle event
--------------------------------------------------------------------------------
local AuraEvent = CombatEvent:Subclass("AuraEvent")
AuraEvent.kind = "AURA"
ns.AuraEvent = AuraEvent

function AuraEvent:Init(spec)
    CombatEvent.Init(self, spec)
    self.isSecret      = (self.spellName == nil)
    self.isHarmful     = (spec.isHarmful == true)
    self.effects       = spec.effects
    self.auraDuration  = ns.SafeNumber(spec.auraDuration)
    self.addedAt       = ns.SafeNumber(spec.addedAt)
    self.refreshes     = {}
    self.removedAt     = nil
    self.intervals     = {}
    self.openIdx       = nil
    self.hasOpenAtEnd  = nil
    self.resumeStop    = nil
    self.instanceIDs   = {}
    self.isKnownProc   = (self.spellName ~= nil and SpellCatalog.KNOWN_PROC_AURAS[self.spellName] == true)
    self.isStanding    = (spec.isStanding == true)

    if self.auraInstanceID then
        self.instanceIDs[self.auraInstanceID] = true
    end

    if spec.openInterval then
        self:OpenOrExtendInterval(
            self.timestamp,
            spec.auraDuration,
            spec.effects,
            self.icon,
            spec.isStanding,
            spec.startLead
        )
    end
end

function AuraEvent:OnRecorded(ledger)
    if self.spellName and not self.isHarmful then
        local byActor = ledger.activeBuffs[self.actorKey]
        if not byActor then
            byActor = {}
            ledger.activeBuffs[self.actorKey] = byActor
        end
        byActor[self.spellName] = self
        ledger.lastAllocationCache[self.actorKey] = nil
    end
    if self.auraInstanceID then
        ledger:IndexAura(self.actorUnit, self.auraInstanceID, self)
    end
end

function AuraEvent:OnAuraRemoved(ledger, _, auraInstanceID, now)
    self:UnbindInstanceID(auraInstanceID)
    if next(self.instanceIDs) == nil then
        self:CloseInterval(now)
        ledger.lastAllocationCache[self.actorKey] = nil
    end
    return self
end

function AuraEvent:BindInstanceID(auraInstanceID)
    local id = ns.SafeNumber(auraInstanceID)
    if id then
        self.auraInstanceID = id
        self.instanceIDs[id] = true
    end
end

function AuraEvent:UnbindInstanceID(auraInstanceID)
    local id = ns.SafeNumber(auraInstanceID)
    if id then
        self.instanceIDs[id] = nil
        if self.auraInstanceID == id then
            self.auraInstanceID = next(self.instanceIDs)
        end
    end
end

function AuraEvent:RecordRefreshTimestamp(now)
    local lastT = self.refreshes[#self.refreshes] or self.addedAt or 0
    if (now - lastT) >= 0.45 and #self.refreshes < 40 then
        self.refreshes[#self.refreshes + 1] = now
        return true
    end
    return false
end

function AuraEvent:OpenOrExtendInterval(t, rawAuraDuration, usedEffects, icon, forceStanding, startLead)
    if usedEffects then
        self.effects = usedEffects
    end
    if icon and not self.icon then
        self.icon = ns.SafeNumber(icon) or ns.SafeString(icon)
    end

    local cleanName = self.spellName or ""
    local rawDur = ns.SafeNumber(rawAuraDuration)
    local isPermanentAura = (rawDur ~= nil and rawDur == 0)
    local explicitDur = (rawDur and rawDur > 0) and rawDur or nil
    if explicitDur then
        self.auraDuration = explicitDur
    end
    local isStanding = (forceStanding == true)
        or isPermanentAura
        or self.isStanding
        or (cleanName:find("^Aspect of ") ~= nil)
        or (cleanName:find(" Aura$") ~= nil)

    self.isStanding = isStanding
    local fallbackDur = (self.effects and self.effects.duration) or (isStanding and 3600 or 15)
    local dur = explicitDur or fallbackDur
    local effStart = isStanding and t or (t + (startLead or 0))
    local effStop = nil
    if isStanding then
        if explicitDur then
            effStop = t + explicitDur
        end
    else
        effStop = t + dur
    end

    local curIv = self.openIdx and self.intervals[self.openIdx]
    if curIv and (curIv.stop == nil or t <= curIv.stop + 0.1) then
        curIv.stop = effStop
    else
        self.intervals[#self.intervals + 1] = { start = effStart, stop = effStop }
        self.openIdx = #self.intervals
    end
end

function AuraEvent:CloseInterval(stopTime)
    self.removedAt = stopTime
    if not self.openIdx then return end
    local iv = self.intervals[self.openIdx]
    if iv then
        if iv.stop == nil or stopTime < iv.stop then
            iv.stop = stopTime
        end
    end
    self.openIdx = nil
end

function AuraEvent:PrepareForCombatResume()
    if self.hasOpenAtEnd and #self.intervals > 0 then
        local lastIv = self.intervals[#self.intervals]
        if self.isStanding then
            lastIv.stop = self.resumeStop
        elseif self.resumeStop ~= nil then
            lastIv.stop = self.resumeStop
        elseif self.auraDuration and self.auraDuration > 0 then
            lastIv.stop = math.max(lastIv.stop or 0, (lastIv.start or 0) + self.auraDuration)
        elseif self.effects and self.effects.duration and self.effects.duration > 0 then
            lastIv.stop = math.max(lastIv.stop or 0, (lastIv.start or 0) + self.effects.duration)
        else
            lastIv.stop = nil
        end
        self.openIdx = #self.intervals
    end
    self.hasOpenAtEnd = nil
    self.resumeStop = nil
end

function AuraEvent:FinalizeAtCombatEnd(stopT)
    local openIv = self.openIdx and self.intervals[self.openIdx]
    if openIv and (openIv.stop == nil or openIv.stop > stopT) then
        self.hasOpenAtEnd = true
        self.resumeStop = openIv.stop
    else
        self.hasOpenAtEnd = nil
        self.resumeStop = nil
    end
    for i = 1, #self.intervals do
        local iv = self.intervals[i]
        if iv.stop == nil or iv.stop > stopT then
            iv.stop = stopT
        end
    end
    self.openIdx = nil
end

function AuraEvent:IsActiveAt(t)
    if not t then return false end
    for i = 1, #self.intervals do
        local iv = self.intervals[i]
        if t >= iv.start and (iv.stop == nil or t <= iv.stop) then
            return true
        end
    end
    return false
end

function AuraEvent:GetUptimeFraction(t0, t1)
    local fightDur = math.max(0.5, (t1 or 0) - (t0 or 0))
    local total = 0
    for i = 1, #self.intervals do
        local iv = self.intervals[i]
        local s = math.max(t0, iv.start or t0)
        local e = math.min(t1, iv.stop or t1)
        if e > s then
            total = total + (e - s)
        end
    end
    return Clamp(total / fightDur, 0, 1)
end

-- Absorbs recorded mid-combat non-secret timestamps from a secret-name AuraEvent
function AuraEvent:MergeSecretTimelineFrom(secretEvent, t0, stopT)
    if not secretEvent or secretEvent == self then return end
    if secretEvent.addedAt and (not self.addedAt or secretEvent.addedAt < self.addedAt) then
        self.addedAt = secretEvent.addedAt
    end
    for i = 1, #(secretEvent.refreshes or {}) do
        self:RecordRefreshTimestamp(secretEvent.refreshes[i])
    end
    if secretEvent.auraInstanceID then
        self:BindInstanceID(secretEvent.auraInstanceID)
    end
    if self.addedAt and self.intervals[1] then
        local earliest = math.max(t0, math.min(stopT, self.addedAt))
        if earliest < (self.intervals[1].start or stopT) then
            self.intervals[1].start = earliest
        end
    end
end

-- Computes exact proc trigger timestamps from recorded secret `auraInstanceID` events once unlocked
function AuraEvent:BuildRecoveredProcTimestamps(procName, startFloor, endTime, rawExpiration, rawDuration, wasPreCombatBuff)
    local triggers = {}
    if self.addedAt and self.addedAt >= (startFloor - 0.15) and self.addedAt <= (endTime + 0.15) then
        triggers[#triggers + 1] = math.max(startFloor, math.min(endTime, self.addedAt))
    end
    if not SpellCatalog.STACK_CONSUMING_PROCS[procName] then
        for i = 1, #self.refreshes do
            local rt = self.refreshes[i]
            if rt >= (startFloor - 0.15) and rt <= (endTime + 0.15) then
                triggers[#triggers + 1] = math.max(startFloor, math.min(endTime, rt))
            end
        end
    end

    local rawTrig = nil
    if rawExpiration and rawDuration and rawDuration > 0 and rawExpiration > 0 then
        rawTrig = rawExpiration - rawDuration
    end
    if rawTrig ~= nil and rawTrig >= (startFloor - 0.25) and rawTrig <= (endTime + 0.25) then
        local clampedRaw = math.max(startFloor, math.min(endTime, rawTrig))
        if #triggers == 0 or math.abs(clampedRaw - triggers[#triggers]) > 0.45 then
            triggers[#triggers + 1] = clampedRaw
        end
    elseif #triggers == 0 and rawTrig == nil and not wasPreCombatBuff then
        triggers[#triggers + 1] = endTime
    end

    if #triggers > 1 then
        table.sort(triggers)
    end
    return triggers
end

--------------------------------------------------------------------------------
-- ProcEvent: Combat proc activation (damage, haste, utility, reactive, or extra swings)
--------------------------------------------------------------------------------
local ProcEvent = CombatEvent:Subclass("ProcEvent")
ProcEvent.kind = "PROC"
ns.ProcEvent = ProcEvent

function ProcEvent:Init(spec)
    CombatEvent.Init(self, spec)
    self.subText     = ns.SafeString(spec.subText)
    self.sourceTag   = ns.SafeString(spec.sourceTag) or "PROC"
    self.extraSwings = ns.SafeNumber(spec.extraSwings) or 0
    self.silentFeed  = (spec.silentFeed == true)
end

function ProcEvent:OnRecorded(ledger)
    if self.spellName then
        local byActor = ledger.recordedProcs[self.actorKey]
        if not byActor then
            byActor = {}
            ledger.recordedProcs[self.actorKey] = byActor
        end
        byActor[self.spellName] = true
    end
end

function ProcEvent:DescribeFeed()
    if self.silentFeed or not self:BelongsToLocalPlayer() then
        return nil
    end
    return {
        feed    = "PROC",
        text    = (self.spellName or "Proc") .. "!",
        icon    = self.icon,
        subText = self.subText,
    }
end

--------------------------------------------------------------------------------
-- ResourceEvent: Extensible power flow event (Mana/Rage/Energy/Focus SPEND | GAIN)
-- Powers post-combat mana efficiency & serves as the domain stream for future
-- Mana-Flow / Resource-Flow feeds (`eventKinds = { "RESOURCE" }`).
--------------------------------------------------------------------------------
local ResourceEvent = CombatEvent:Subclass("ResourceEvent")
ResourceEvent.kind = "RESOURCE"
ns.ResourceEvent = ResourceEvent

function ResourceEvent:Init(spec)
    CombatEvent.Init(self, spec)
    self.powerType      = ns.SafeNumber(spec.powerType) or 0 -- 0 = Enum.PowerType.Mana
    self.direction      = (spec.direction == "GAIN") and "GAIN" or "SPEND"
    self.amount         = ns.SafeNumber(spec.amount) or 0
    self.costPerSec     = ns.SafeNumber(spec.costPerSec) or 0
    self.isChannel      = (spec.isChannel == true)
    self.isFreeProc     = (spec.isFreeProc == true)
    self.linkedChannel  = spec.linkedChannel
end

function ResourceEvent:ResolveFinalAmount(endTimeFallback)
    if self.isFreeProc then
        return 0
    end
    local base = self.amount or 0
    local cps = self.costPerSec or 0
    if self.direction == "SPEND" and self.spellID then
        local resolvedBase, resolvedCPS = SpellCatalog:GetSpellManaCost(self.spellID, self.spellName)
        if resolvedBase > 0 then base = resolvedBase end
        if resolvedCPS > 0 then cps = resolvedCPS end
    end
    if self.isChannel and cps > 0 then
        local ch = self.linkedChannel
        local stopT = (ch and (ch.stoppedAt or ch.channelStopAt or ch.expiresAt)) or endTimeFallback or self.timestamp
        local dur = math.max(0, math.min(20, stopT - (self.timestamp or stopT)))
        return math.floor(base + (dur * cps) + 0.5)
    end
    return math.floor(base + 0.5)
end
