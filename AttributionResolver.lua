local ADDON, ns = ...

--------------------------------------------------------------------------------
-- AttributionResolver & CausalSource Hierarchy — Polymorphic Signal Attribution
--
-- Ordered chain of single-responsibility `CausalSource` resolver objects.
-- Each `CausalSource` inspects a `CombatSignal` against a reusable per-signal
-- context (`ctx = { controller, ledger, actorState, meterBridge, isGrouped, inCombat }`)
-- and returns:
--   • "CLAIMED", combatEvent, viaTag  -> signal attributed & recorded in ledger
--   • "SUPPRESSED", nil, reasonTag    -> signal intentionally filtered/dropped
--   • "PASS", nil, nil                -> delegate to the next CausalSource
--------------------------------------------------------------------------------

local CleanSpellName = ns.CleanSpellName
local SpellCatalog   = ns.SpellCatalog
local DamageEvent    = ns.DamageEvent
local DoTTickEvent   = ns.DoTTickEvent
local HealEvent      = ns.HealEvent

--------------------------------------------------------------------------------
-- Base Class: CausalSource
--------------------------------------------------------------------------------
local CausalSource = ns.Class("CausalSource")
ns.CausalSource = CausalSource

function CausalSource:Init(spec)
    local s = spec or {}
    self.key      = s.key or "causal_source"
    self.priority = s.priority or 100
end

function CausalSource:CanEvaluate(_, _)
    return true
end

function CausalSource:TryClaimSignal(_, _)
    return "PASS", nil, nil
end

--------------------------------------------------------------------------------
-- 1. NextMeleeSource (Raptor Strike, Heroic Strike, Cleave, Maul)
--    Suppresses Forever 16001's 0-damage/secret-0 trigger WOUND without
--    advancing `nextMH`, and claims the immediately following boosted swing.
--------------------------------------------------------------------------------
local NextMeleeSource = CausalSource:Subclass("NextMeleeSource")

function NextMeleeSource:CanEvaluate(signal, _)
    return (not signal.isOffTarget) and (not signal:IsMagical())
end

function NextMeleeSource:TryClaimSignal(signal, ctx)
    local nmStatus, nmEv = ctx.ledger:EvaluateNextMelee("player", signal, ctx.actorState)
    if nmStatus == "SUPPRESS_ZERO_TRIGGER" then
        ns.Debug("UNIT_COMBAT WOUND suppressed 0-dmg next-melee trigger")
        return "SUPPRESSED", nil, "next_melee_zero"
    elseif nmStatus == "MATCHED" and nmEv then
        if (not signal.isMiss) and not ctx.meterBridge:IsLiveLocked(ctx.inCombat) then
            ctx.meterBridge:ResolveLivePlayerDelta(signal.amount, ctx.inCombat, signal.schoolMask, signal.timestamp, nmEv.spellID)
        end
        return "CLAIMED", nmEv, "next_melee"
    end
    return "PASS", nil, nil
end

--------------------------------------------------------------------------------
-- 2. NativeMeterDeltaSource (Server-verified C_DamageMeter delta when unlocked)
--------------------------------------------------------------------------------
local NativeMeterDeltaSource = CausalSource:Subclass("NativeMeterDeltaSource")

function NativeMeterDeltaSource:CanEvaluate(signal, _)
    return not signal.isMiss
end

function NativeMeterDeltaSource:TryClaimSignal(signal, ctx)
    local dmName, dmIcon, dmIsDot, dmFilteredPet, dmIsPet, dmSpellID, dmHasDirectHit =
        ctx.meterBridge:ResolveLivePlayerDelta(signal.amount, ctx.inCombat, signal.schoolMask, signal.timestamp)
    if dmFilteredPet then
        return "SUPPRESSED", nil, "dm_pet_filter"
    end
    if not dmName then
        return "PASS", nil, nil
    end

    local now = signal.timestamp
    local ps = ctx.actorState
    local ledger = ctx.ledger

    if dmIsPet then
        if dmSpellID == ns.SPELL_AUTO_ATTACK then
            ps:AdvancePetSwing(now)
        else
            local barePetSpell = dmName:gsub("^Pet:%s*", "")
            ledger:ConsumePendingDirectCastByName("player", barePetSpell, true, now)
        end
    elseif dmSpellID == ns.SPELL_AUTO_ATTACK then
        local swingEv, extraProcSpec = ps:EvaluateMeleeSwing(signal, ctx.isGrouped)
        if swingEv then
            if extraProcSpec then
                ctx.controller:EmitProc(extraProcSpec)
            end
            dmName = swingEv.spellName
            dmIcon = swingEv.icon
        else
            ps:AdvanceMainHandSwing(now)
        end
    elseif dmHasDirectHit then
        local consumedCast = ledger:ConsumePendingDirectCastByName("player", dmName, false, now)
        if consumedCast then
            dmIsDot = false
        else
            dmIsDot = true
            ledger:AdvanceActiveDotOnExternalTick("player", dmName, signal.targetName, now)
        end
    elseif dmIsDot then
        ledger:AdvanceActiveDotOnExternalTick("player", dmName, signal.targetName, now)
    else
        ledger:ConsumePendingDirectCastByName("player", dmName, false, now)
    end

    local via = dmIsPet and "dm_pet" or "dm"
    local evClass = dmIsDot and DoTTickEvent or DamageEvent
    local dmEv = evClass:New({
        timestamp     = now,
        actorKey      = "player",
        actorUnit     = dmIsPet and "pet" or "player",
        ownerUnit     = "player",
        isLocalPlayer = true,
        isPet         = (dmIsPet == true),
        targetUnit    = signal.unitTarget,
        targetName    = signal.targetName,
        targetKey     = signal.targetKey,
        targetType    = signal.targetType,
        spellID       = dmSpellID,
        spellName     = dmName,
        icon          = dmIcon,
        school        = signal.schoolMask or SpellCatalog:GetKnownSchool(dmName) or 1,
        amount        = signal.amount,
        isCrit        = signal.isCrit,
        via           = via,
    })
    ledger:Record(dmEv)
    return "CLAIMED", dmEv, via
end

--------------------------------------------------------------------------------
-- 3. PendingCastSource (FIFO direct player or pet CastEvents)
--------------------------------------------------------------------------------
local PendingCastSource = CausalSource:Subclass("PendingCastSource")

function PendingCastSource:Init(spec)
    CausalSource.Init(self, spec)
    local s = spec or {}
    self.strictSchool        = (s.strictSchool == true)
    self.isPet               = (s.isPet == true)
    self.physicalOnly        = (s.physicalOnly == true)
    self.upgradeNonHybridDot = (s.upgradeNonHybridDot == true)
end

function PendingCastSource:CanEvaluate(signal, _)
    if signal.isOffTarget and self.isPet then
        return false
    end
    if self.physicalOnly and signal:IsMagical() then
        return false
    end
    if self.strictSchool and not signal.schoolMask then
        return false
    end
    return true
end

function PendingCastSource:TryClaimSignal(signal, ctx)
    local impact = ctx.ledger:MatchPendingCast("player", signal, ctx.actorState, self.strictSchool, self.isPet)
    if not impact then
        return "PASS", nil, nil
    end

    if self.isPet and ns.db and ns.db.filterPetHits then
        return "SUPPRESSED", nil, "pet_ability_filter"
    end

    if self.upgradeNonHybridDot and not signal.isMiss then
        local isDot, _, dotMeta = SpellCatalog:ClassifyDot(impact.spellName)
        if isDot and not (dotMeta and dotMeta.hasDirectHit) then
            local tickUpgrade = DoTTickEvent:New({
                timestamp     = signal.timestamp,
                actorKey      = "player",
                actorUnit     = "player",
                ownerUnit     = "player",
                isLocalPlayer = true,
                targetUnit    = signal.unitTarget,
                targetName    = signal.targetName,
                targetKey     = signal.targetKey,
                targetType    = signal.targetType,
                spellID       = impact.spellID,
                spellName     = impact.spellName,
                icon          = impact.icon,
                school        = impact.school,
                amount        = signal.amount,
                isCrit        = signal.isCrit,
                causeEventID  = impact.causeEventID,
                via           = "cast",
            })
            ctx.ledger:ReplaceEvent(impact, tickUpgrade)
            return "CLAIMED", tickUpgrade, "cast"
        end
    end

    return "CLAIMED", impact, impact.via
end

--------------------------------------------------------------------------------
-- 4a. MissedDotSource (Initial resist/miss on freshly applied pure DoTs)
--------------------------------------------------------------------------------
local MissedDotSource = CausalSource:Subclass("MissedDotSource")

function MissedDotSource:CanEvaluate(signal, _)
    return (not signal.isOffTarget) and (signal.isMiss == true)
end

function MissedDotSource:TryClaimSignal(signal, ctx)
    local dotMissEv = ctx.ledger:MatchFreshMissedDot("player", signal)
    if dotMissEv then
        return "CLAIMED", dotMissEv, dotMissEv.via
    end
    return "PASS", nil, nil
end

--------------------------------------------------------------------------------
-- 4b. DuePeriodicSource (Predicate-configured DoT/Trap/Channel tick matcher)
--------------------------------------------------------------------------------
local DuePeriodicSource = CausalSource:Subclass("DuePeriodicSource")

function DuePeriodicSource:Init(spec)
    CausalSource.Init(self, spec)
    local s = spec or {}
    self.isPhysical     = (s.isPhysical == true)
    self.requireStalled = s.requireStalled -- true | false | nil
    self.allowAuraSeed  = (s.allowAuraSeed == true)
    self.resolver       = s.resolver
end

function DuePeriodicSource:CanEvaluate(signal, _)
    if signal.isOffTarget and self.requireStalled == true then
        return false
    end
    if self.isPhysical then
        return (not signal:IsMagical()) and (not signal.isMiss)
    end
    return signal:IsMagical()
end

function DuePeriodicSource:TryClaimSignal(signal, ctx)
    local schoolOverride = self.isPhysical and 1 or nil
    local canCheckDue = true
    if (not signal.isOffTarget) and self.requireStalled ~= nil then
        local stalled = ctx.actorState:IsMeleeStalled(signal.timestamp)
        canCheckDue = (stalled == self.requireStalled)
    end

    if canCheckDue then
        local dotTickEv = ctx.ledger:MatchDueDotOrChannel("player", signal, schoolOverride)
        if dotTickEv then
            return "CLAIMED", dotTickEv, dotTickEv.via
        end
    end

    if self.allowAuraSeed and (not signal.isMiss) and self.resolver then
        local seededTickEv = self.resolver:TrySeedTargetDotFromAura(signal, ctx, schoolOverride)
        if seededTickEv then
            return "CLAIMED", seededTickEv, seededTickEv.via
        end
    end

    return "PASS", nil, nil
end

--------------------------------------------------------------------------------
-- 5. ReactiveAuraSource (Reflect Shields, Seals/Weapon Enchants, Magic Pet/Solo)
--------------------------------------------------------------------------------
local ReactiveAuraSource = CausalSource:Subclass("ReactiveAuraSource")

function ReactiveAuraSource:CanEvaluate(signal, _)
    return (not signal.isOffTarget) and signal:IsMagical()
end

function ReactiveAuraSource:TryClaimSignal(signal, ctx)
    local ps = ctx.actorState
    local ledger = ctx.ledger
    local mask = signal.schoolMask
    local now = signal.timestamp

    local reflName, reflIcon = ps:FindReflectSource(mask, now)
    if reflName then
        local reflEv = ps:BuildImpactEvent(signal, reflName, reflIcon, "reflect_buff", false)
        ledger:Record(reflEv)
        return "CLAIMED", reflEv, "reflect_buff"
    end

    local onHitName, onHitIcon = ps:FindOnHitSource(mask, now)
    if onHitName then
        local onHitEv = ps:BuildImpactEvent(signal, onHitName, onHitIcon, "onhit_buff", false)
        ledger:Record(onHitEv)
        return "CLAIMED", onHitEv, "onhit_buff"
    end

    local petMagicImpact = ledger:MatchPendingCast("player", signal, ps, false, true)
    if petMagicImpact then
        if ns.db and ns.db.filterPetHits then
            return "SUPPRESSED", nil, "pet_ability_filter"
        end
        return "CLAIMED", petMagicImpact, petMagicImpact.via
    end

    if (not ctx.isGrouped) and ((now - ps.lastMHSwing) <= 0.22 or (now - ps.lastOHSwing) <= 0.22) then
        local fallbackLabel = ns.SCHOOL_NAMES[mask] or "Spell"
        local soloEv = ps:BuildImpactEvent(signal, fallbackLabel, nil, "solo_proc_school", false)
        ledger:Record(soloEv)
        return "CLAIMED", soloEv, "solo_proc_school"
    end

    return "SUPPRESSED", nil, "other_player_spell"
end

--------------------------------------------------------------------------------
-- 6. MeleeSwingSource (MH / OH / Extra Attack & Solo Unread Haste Fallback)
--------------------------------------------------------------------------------
local MeleeSwingSource = CausalSource:Subclass("MeleeSwingSource")

function MeleeSwingSource:Init(spec)
    CausalSource.Init(self, spec)
    self.hastedFallback = (spec and spec.hastedFallback == true)
end

function MeleeSwingSource:CanEvaluate(signal, _)
    return (not signal.isOffTarget) and (not signal:IsMagical())
end

function MeleeSwingSource:TryClaimSignal(signal, ctx)
    local ps = ctx.actorState
    if self.hastedFallback then
        local hasteSwingEv, hasteFilterReason = ps:EvaluateSoloHastedSwing(signal, ctx.isGrouped)
        if hasteFilterReason then
            return "SUPPRESSED", nil, hasteFilterReason
        elseif hasteSwingEv then
            ctx.ledger:Record(hasteSwingEv)
            return "CLAIMED", hasteSwingEv, hasteSwingEv.via
        end
        return "PASS", nil, nil
    end

    local swingEv, extraProcSpec = ps:EvaluateMeleeSwing(signal, ctx.isGrouped)
    if swingEv then
        if extraProcSpec then
            ctx.controller:EmitProc(extraProcSpec)
        end
        ctx.ledger:Record(swingEv)
        return "CLAIMED", swingEv, swingEv.via
    end
    return "PASS", nil, nil
end

--------------------------------------------------------------------------------
-- 7. PetSwingSource (Pet Auto-Attack Cadence Resolver)
--------------------------------------------------------------------------------
local PetSwingSource = CausalSource:Subclass("PetSwingSource")

function PetSwingSource:CanEvaluate(signal, _)
    return (not signal.isOffTarget) and (not signal:IsMagical())
end

function PetSwingSource:TryClaimSignal(signal, ctx)
    local petSwingEv, petFilterReason = ctx.actorState:EvaluatePetSwing(signal)
    if petFilterReason then
        return "SUPPRESSED", nil, petFilterReason
    elseif petSwingEv then
        ctx.ledger:Record(petSwingEv)
        return "CLAIMED", petSwingEv, petSwingEv.via
    end
    return "PASS", nil, nil
end

--------------------------------------------------------------------------------
-- Heal CausalSource Chain (Direct/AoE Heals, HoTs/Channels, Self-Leech/Solo)
--------------------------------------------------------------------------------
local PendingHealCastSource = CausalSource:Subclass("PendingHealCastSource")

function PendingHealCastSource:TryClaimSignal(signal, ctx)
    local healEv = ctx.ledger:MatchPendingHealCast(signal)
    if healEv then
        return "CLAIMED", healEv, healEv.via
    end
    return "PASS", nil, nil
end

local DueHoTSource = CausalSource:Subclass("DueHoTSource")

function DueHoTSource:Init(spec)
    CausalSource.Init(self, spec)
    self.resolver = spec and spec.resolver or nil
end

function DueHoTSource:TryClaimSignal(signal, ctx)
    local hotTickEv = ctx.ledger:MatchDueHoT(signal)
    if hotTickEv then
        return "CLAIMED", hotTickEv, hotTickEv.via
    end
    if self.resolver then
        local seededEv = self.resolver:TrySeedFriendlyHoTFromAura(signal, ctx)
        if seededEv then
            return "CLAIMED", seededEv, seededEv.via
        end
    end
    return "PASS", nil, nil
end

local SelfLeechHealSource = CausalSource:Subclass("SelfLeechHealSource")

function SelfLeechHealSource:TryClaimSignal(signal, ctx)
    local unit = signal.unitTarget
    local now = signal.timestamp
    local ledger = ctx.ledger

    if unit == "player" then
        -- Active self-leech channels/DoTs (Drain Life, Siphon Life, Devouring Plague)
        local chan = ledger.activeChannels["player"]
        if chan and chan:IsAlive(now) and chan.spellName then
            local _, hMeta = SpellCatalog:ClassifyHeal(chan.spellName)
            if hMeta and hMeta.isSelfLeech then
                local ev = HealEvent:New({
                    timestamp     = now,
                    actorKey      = "player",
                    actorUnit     = "player",
                    ownerUnit     = "player",
                    isLocalPlayer = true,
                    targetUnit    = "player",
                    targetName    = signal.targetName,
                    spellID       = chan.spellID,
                    spellName     = chan.spellName,
                    icon          = chan.icon,
                    school        = signal.schoolMask or chan.school or 32,
                    amount        = signal.amount,
                    isCrit        = signal.isCrit,
                    isPeriodic    = true,
                    via           = "self_leech",
                })
                ledger:Record(ev)
                return "CLAIMED", ev, "self_leech"
            end
        end

        -- Crusader / Holy Strength / Touch of the Grave / solo self-heals
        if not ctx.isGrouped then
            local ev = HealEvent:New({
                timestamp     = now,
                actorKey      = "player",
                actorUnit     = "player",
                ownerUnit     = "player",
                isLocalPlayer = true,
                targetUnit    = "player",
                targetName    = signal.targetName,
                spellName     = "Self Heal",
                icon          = 135915,
                school        = signal.schoolMask or 2,
                amount        = signal.amount,
                isCrit        = signal.isCrit,
                isPeriodic    = false,
                via           = "solo_self_heal",
            })
            ledger:Record(ev)
            return "CLAIMED", ev, "solo_self_heal"
        end
    elseif unit == "pet" and (not ctx.isGrouped) then
        local ev = HealEvent:New({
            timestamp     = now,
            actorKey      = "player",
            actorUnit     = "player",
            ownerUnit     = "player",
            isLocalPlayer = true,
            targetUnit    = "pet",
            targetName    = signal.targetName,
            spellName     = "Pet Heal",
            icon          = ns.GetPetIconSafe(),
            school        = signal.schoolMask or 8,
            amount        = signal.amount,
            isCrit        = signal.isCrit,
            isPeriodic    = false,
            via           = "solo_pet_heal",
        })
        ledger:Record(ev)
        return "CLAIMED", ev, "solo_pet_heal"
    end

    return "PASS", nil, nil
end

--------------------------------------------------------------------------------
-- AttributionResolver: Ordered CausalSource Chain Coordinator
--------------------------------------------------------------------------------
local AttributionResolver = ns.Class("AttributionResolver")
ns.AttributionResolver = AttributionResolver

function AttributionResolver:Init()
    self.lastDotAuraScanBySchool = {}
    self.lastHotAuraScanByUnit   = {}
    self.sources = {
        NextMeleeSource:New({ key = "next_melee", priority = 10 }),
        NativeMeterDeltaSource:New({ key = "native_meter_delta", priority = 20 }),
        PendingCastSource:New({ key = "cast_exact_school", priority = 30, strictSchool = true, isPet = false }),
        MissedDotSource:New({ key = "dot_fresh_miss", priority = 35 }),
        DuePeriodicSource:New({ key = "dot_magical_due", priority = 40, isPhysical = false, allowAuraSeed = true, resolver = self }),
        PendingCastSource:New({ key = "cast_any_school", priority = 50, strictSchool = false, isPet = false, upgradeNonHybridDot = true }),
        ReactiveAuraSource:New({ key = "reactive_magical", priority = 60 }),
        PendingCastSource:New({ key = "pet_phys_cast", priority = 70, strictSchool = false, isPet = true, physicalOnly = true }),
        DuePeriodicSource:New({ key = "bleed_stalled_melee", priority = 75, isPhysical = true, requireStalled = true }),
        MeleeSwingSource:New({ key = "melee_swing", priority = 80, hastedFallback = false }),
        DuePeriodicSource:New({ key = "bleed_active_melee", priority = 85, isPhysical = true, requireStalled = false, allowAuraSeed = true, resolver = self }),
        PetSwingSource:New({ key = "pet_swing", priority = 90 }),
        MeleeSwingSource:New({ key = "solo_hasted_swing", priority = 95, hastedFallback = true }),
    }
    self.healSources = {
        PendingHealCastSource:New({ key = "heal_cast", priority = 10 }),
        DueHoTSource:New({ key = "hot_due", priority = 20, resolver = self }),
        SelfLeechHealSource:New({ key = "self_leech_heal", priority = 30 }),
    }
end

function AttributionResolver:ResetTargetAuraScans()
    wipe(self.lastDotAuraScanBySchool)
end

function AttributionResolver:InvalidateSchoolAuraScan(schoolMask)
    if schoolMask then
        local suffix = ":" .. tostring(schoolMask)
        for k in pairs(self.lastDotAuraScanBySchool) do
            if k == schoolMask or (type(k) == "string" and k:sub(-#suffix) == suffix) then
                self.lastDotAuraScanBySchool[k] = 0
            end
        end
    end
end

function AttributionResolver:TrySeedTargetDotFromAura(signal, ctx, schoolOverride)
    if not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then return nil end
    local mask = schoolOverride or signal.schoolMask
    if not mask then return nil end
    local enemyUnit = signal.unitTarget or ns.GetActiveEnemyUnit()
    if not enemyUnit then return nil end
    local now = signal.timestamp
    local scanKey = enemyUnit .. ":" .. tostring(mask)
    local lastScan = self.lastDotAuraScanBySchool[scanKey] or 0
    if (now - lastScan) < 0.35 then
        return nil
    end
    self.lastDotAuraScanBySchool[scanKey] = now

    local curTargetName = signal.targetName or ns.SafeUnitName(enemyUnit)
    local ledger = ctx.ledger

    for i = 1, 20 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, enemyUnit, i, "HARMFUL|PLAYER")
        if not ok or ns.IsSecret(aura) or not aura then break end
        local name = ns.SafeString(aura.name)
        local icon = ns.SafeNumber(aura.icon)
        local sid = ns.SafeNumber(aura.spellId)
        local instID = ns.SafeNumber(aura.auraInstanceID)
        local rawExp = ns.SafeNumber(aura.expirationTime)
        if name then
            local isDot, dotSchool, dotMeta = SpellCatalog:ClassifyDot(name, sid)
            local clean = CleanSpellName(name)
            if isDot and clean and dotSchool == mask then
                local isAoEDot = (dotMeta and (dotMeta.isTrap or dotMeta.isAoE)) == true
                local targetKey = isAoEDot and "_aoe"
                    or (signal.isOffTarget and (enemyUnit .. ":" .. (curTargetName or "_mob")) or (curTargetName or "_default"))
                if not ledger:HasActiveDotForTarget("player", clean, targetKey, now) then
                    local dotEv = ledger:RecordOrRefreshDoT({
                        timestamp   = now,
                        actorKey    = "player",
                        actorUnit   = "player",
                        targetUnit  = enemyUnit,
                        targetName  = curTargetName,
                        targetKey   = targetKey,
                        targetType  = signal.targetType,
                        spellID     = sid,
                        spellName   = clean,
                        icon        = icon,
                        school      = mask,
                        meta        = dotMeta or { school = mask, period = 3.0, duration = 18 },
                        expiresAt   = (rawExp and rawExp > now) and rawExp or nil,
                        phaseLocked = true,
                    })
                    if dotEv then
                        if instID and (not dotEv.isTrap) and (not dotEv.isAoE) then
                            dotEv:LinkAuraInstance(instID)
                            ledger:IndexAura(enemyUnit, instID, dotEv)
                        end
                        local tickEv = dotEv:SpawnTickEvent(signal, now, signal.isOffTarget and "np_dot_aura" or "dot_aura")
                        ledger:Record(tickEv)
                        return tickEv
                    end
                end
            end
        end
    end
    return nil
end

function AttributionResolver:TrySeedFriendlyHoTFromAura(signal, ctx)
    if not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then return nil end
    local unit = signal.unitTarget
    if not unit then return nil end
    local now = signal.timestamp
    local lastScan = self.lastHotAuraScanByUnit[unit] or 0
    if (now - lastScan) < 0.35 then
        return nil
    end
    self.lastHotAuraScanByUnit[unit] = now

    local mask = signal.schoolMask
    local targetName = signal.targetName or ns.SafeUnitName(unit)
    local ledger = ctx.ledger

    for i = 1, 32 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HELPFUL|PLAYER")
        if not ok or ns.IsSecret(aura) or not aura then break end
        local name = ns.SafeString(aura.name)
        local icon = ns.SafeNumber(aura.icon)
        local sid = ns.SafeNumber(aura.spellId)
        local instID = ns.SafeNumber(aura.auraInstanceID)
        local rawExp = ns.SafeNumber(aura.expirationTime)
        if name then
            local isHeal, hMeta = SpellCatalog:ClassifyHeal(name, sid)
            local clean = CleanSpellName(name) or name
            if isHeal and hMeta and hMeta.isHoT then
                local schoolOk = (not mask) or (mask == 0) or (not hMeta.school) or (hMeta.school == mask)
                if schoolOk then
                    local targetKey = hMeta.isAoE and "_aoe" or (hMeta.isPetTarget and "pet" or unit)
                    if not ledger:HasActiveHoTForTarget(clean, targetKey, now) then
                        local hotEv = ledger:RecordOrRefreshHoT({
                            timestamp   = now,
                            targetUnit  = unit,
                            targetName  = targetName,
                            targetKey   = targetKey,
                            spellID     = sid,
                            spellName   = clean,
                            icon        = icon,
                            school      = hMeta.school or mask or 2,
                            meta        = hMeta,
                            expiresAt   = (rawExp and rawExp > now) and rawExp or nil,
                            phaseLocked = true,
                        })
                        if hotEv then
                            if instID and (not hotEv.isAoE) then
                                hotEv:LinkAuraInstance(instID)
                                ledger:IndexAura(unit, instID, hotEv)
                            end
                            local tickEv = hotEv:SpawnTickEvent(signal, now, "hot_aura")
                            ledger:Record(tickEv)
                            return tickEv
                        end
                    end
                end
            end
        end
    end
    return nil
end

function AttributionResolver:ResolveHeal(signal, ctx)
    for i = 1, #self.healSources do
        local src = self.healSources[i]
        if src:CanEvaluate(signal, ctx) then
            local status, ev, reason = src:TryClaimSignal(signal, ctx)
            if status == "CLAIMED" and ev then
                return ev, reason or ev.via
            elseif status == "SUPPRESSED" then
                return nil, reason
            end
        end
    end
    return nil, "other_healer"
end

function AttributionResolver:Resolve(signal, ctx)
    for i = 1, #self.sources do
        local src = self.sources[i]
        if src:CanEvaluate(signal, ctx) then
            local status, ev, reason = src:TryClaimSignal(signal, ctx)
            if status == "CLAIMED" and ev then
                return ev, reason or ev.via
            elseif status == "SUPPRESSED" then
                return nil, reason
            end
        end
    end
    return nil, signal:IsMagical() and "other_player_spell" or "other_player_phys"
end
