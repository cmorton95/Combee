local ADDON, ns = ...

--------------------------------------------------------------------------------
-- CombatLedger — Single Primary Combat Event Store & Query Model
--
-- Maintains one chronological stream of `CombatEvent` objects and delegates
-- index maintenance polymorphically to `event:OnRecorded(self)` and
-- `event:OnAuraRemoved(self, unit, auraInstanceID, now)`.
--------------------------------------------------------------------------------

local CleanSpellName = ns.CleanSpellName
local CanonicalSpellName = ns.CanonicalSpellName
local SpellCatalog = ns.SpellCatalog

local CastEvent    = ns.CastEvent
local DoTEvent     = ns.DoTEvent
local DamageEvent  = ns.DamageEvent
local DoTTickEvent = ns.DoTTickEvent
local HealEvent    = ns.HealEvent
local HoTEvent     = ns.HoTEvent
local MissEvent     = ns.MissEvent
local AuraEvent     = ns.AuraEvent
local ProcEvent     = ns.ProcEvent
local ResourceEvent = ns.ResourceEvent

local MAX_LEDGER_EVENTS          = 16000
local MAX_GROUP_TOTAL_EVENTS     = 8000
local MAX_GROUP_EVENTS_PER_ACTOR = 360
local MAX_DOT_TARGETS            = 4

local CombatLedger = ns.Class("CombatLedger")
ns.CombatLedger = CombatLedger

function CombatLedger:Init()
    self.events                = {} -- primary chronological stream of CombatEvent instances
    self.nextID                = 1
    self.byID                  = {} -- [event.id] = CombatEvent
    self.auraIndex             = {} -- [unitToken][auraInstanceID] = AuraEvent | DoTEvent
    self.activeBuffs           = {} -- [actorKey][buffName] = AuraEvent
    self.activeDots            = {} -- [actorKey][spellName][targetKey] = DoTEvent
    self.activeChannels        = {} -- [actorKey] = DoTEvent (local) | CastEvent (group)
    self.pendingCasts          = {} -- [actorKey] = { CastEvent, ... }
    self.pendingHealCasts      = {} -- { CastEvent (isHeal=true), ... }
    self.activeHots            = {} -- [spellName][targetKey] = HoTEvent
    self.activeHealChannel     = nil -- HoTEvent (isChannel=true)
    self.groupEventCounts      = {} -- [actorKey] = count
    self.totalGroupEvents      = 0
    self.lastProcAt            = {} -- [actorKey][lowerName] = timestamp
    self.recordedProcs         = {} -- [actorKey][procName] = true (O(1) lookup)
    self.resolvedSecretProcs   = {} -- [actorKey][procName] = true
    self.needsAuraReconcile    = {} -- [actorKey] = boolean
    self.lastAllocationCache   = {} -- [actorKey] = { entries = tbl, allocated = tbl, unmapped = tbl }

    self.inFight               = false
    self.startTime             = 0
    self.endTime               = 0
    self.enemyName             = nil
    self.lastTargetType        = nil
    self.pendingTargetDot      = nil -- single-target DoTEvent awaiting target UNIT_AURA auraInstanceID
    self.recentSecretAuraAdded = nil -- { event = AuraEvent, id = auraInstanceID, time = now }
    self.recentSelfBuffCast    = nil -- { name = spellName, time = now }
end

function CombatLedger:ClearAll()
    wipe(self.events)
    self.nextID = 1
    wipe(self.byID)
    wipe(self.auraIndex)
    wipe(self.activeBuffs)
    wipe(self.activeDots)
    wipe(self.activeChannels)
    wipe(self.pendingCasts)
    wipe(self.pendingHealCasts)
    wipe(self.activeHots)
    self.activeHealChannel = nil
    wipe(self.groupEventCounts)
    self.totalGroupEvents = 0
    wipe(self.lastProcAt)
    wipe(self.recordedProcs)
    wipe(self.resolvedSecretProcs)
    wipe(self.needsAuraReconcile)
    wipe(self.lastAllocationCache)
    self.inFight = false
    self.enemyName = nil
    self.lastTargetType = nil
    self.pendingTargetDot = nil
    self.recentSecretAuraAdded = nil
    self.recentSelfBuffCast = nil
end

function CombatLedger:IndexAura(unit, auraInstanceID, event)
    local u = ns.SafeString(unit)
    local id = ns.SafeNumber(auraInstanceID)
    if not u or not id or not event then return end
    local byUnit = self.auraIndex[u]
    if not byUnit then
        byUnit = {}
        self.auraIndex[u] = byUnit
    end
    byUnit[id] = event
end

function CombatLedger:UnindexAura(unit, auraInstanceID)
    local u = ns.SafeString(unit)
    local id = ns.SafeNumber(auraInstanceID)
    if not u or not id then return nil end
    local byUnit = self.auraIndex[u]
    if not byUnit then return nil end
    local ev = byUnit[id]
    byUnit[id] = nil
    return ev
end

function CombatLedger:ClearTargetAuraLinks()
    if self.auraIndex["target"] then
        wipe(self.auraIndex["target"])
    end
    self.pendingTargetDot = nil
end

function CombatLedger:Record(event)
    if not event then return nil end

    local isLocal = event:BelongsToLocalPlayer()
    local allowStore = (#self.events < MAX_LEDGER_EVENTS)
    if not isLocal then
        local c = (self.groupEventCounts[event.actorKey] or 0)
        if self.totalGroupEvents >= MAX_GROUP_TOTAL_EVENTS or c >= MAX_GROUP_EVENTS_PER_ACTOR then
            allowStore = false
        end
    end

    local id = self.nextID
    self.nextID = id + 1
    event.id = id

    if allowStore then
        self.events[#self.events + 1] = event
        self.byID[id] = event
        if not isLocal then
            self.groupEventCounts[event.actorKey] = (self.groupEventCounts[event.actorKey] or 0) + 1
            self.totalGroupEvents = self.totalGroupEvents + 1
        end
    end

    -- Always maintain live causal indexes polymorphically even if event history cap is reached!
    event:OnRecorded(self)
    return event
end

function CombatLedger:ReplaceEvent(oldEvent, newEvent)
    if not newEvent then return nil end
    local id = oldEvent and oldEvent.id or nil
    if id then
        newEvent.id = id
        if self.byID[id] ~= nil then
            self.byID[id] = newEvent
        end
    else
        newEvent.id = self.nextID
        self.nextID = newEvent.id + 1
    end

    if oldEvent then
        local n = #self.events
        local floorIdx = math.max(1, n - 16)
        for i = n, floorIdx, -1 do
            if self.events[i] == oldEvent then
                self.events[i] = newEvent
                break
            end
        end
    end
    self.lastAllocationCache[newEvent.actorKey] = nil
    return newEvent
end

function CombatLedger:RetractGroupCastEvent(castEv)
    if not castEv then return end
    castEv.isNonDamaging = true
    castEv.impactConsumed = true
    if castEv.id and self.byID[castEv.id] == castEv then
        self.byID[castEv.id] = nil
    end
    local n = #self.events
    local floorIdx = math.max(1, n - 32)
    for i = n, floorIdx, -1 do
        if self.events[i] == castEv then
            table.remove(self.events, i)
            local ak = castEv.actorKey
            if ak and (self.groupEventCounts[ak] or 0) > 0 then
                self.groupEventCounts[ak] = self.groupEventCounts[ak] - 1
            end
            if self.totalGroupEvents > 0 then
                self.totalGroupEvents = self.totalGroupEvents - 1
            end
            break
        end
    end
end

--------------------------------------------------------------------------------
-- Session Lifecycle (Start, Feign-Death/Vanish Resume, End)
--------------------------------------------------------------------------------
function CombatLedger:StartSession(now, enemyName, targetType)
    local t = now or GetTime()

    -- Carry over in-flight pre-pull casts (including armed next-melee casts <= 0.35s!)
    -- BEFORE placed traps and fresh opening DoTs (<= 2.0s) so causal IDs stay ordered.
    local carryCasts = {}
    local playerCasts = self.pendingCasts["player"]
    if playerCasts then
        for i = 1, #playerCasts do
            local castEv = playerCasts[i]
            if castEv:IsPendingImpact(t) then
                carryCasts[#carryCasts + 1] = castEv
            end
        end
    end

    local carryDots = {}
    local playerDots = self.activeDots["player"]
    if playerDots then
        for _, byTarget in pairs(playerDots) do
            for _, dotEv in pairs(byTarget) do
                if dotEv:IsAlive(t) and (dotEv.isTrap or (t - (dotEv.appliedAt or 0)) <= 2.0) then
                    carryDots[#carryDots + 1] = dotEv
                end
            end
        end
    end

    local carryHeals = {}
    for i = 1, #self.pendingHealCasts do
        local hc = self.pendingHealCasts[i]
        if hc:IsPendingImpact(t) then
            carryHeals[#carryHeals + 1] = hc
        end
    end
    local carryHots = {}
    for _, byTarget in pairs(self.activeHots) do
        for _, hotEv in pairs(byTarget) do
            if hotEv:IsAlive(t) then
                carryHots[#carryHots + 1] = hotEv
            end
        end
    end
    local carryHealChan = (self.activeHealChannel and self.activeHealChannel:IsAlive(t)) and self.activeHealChannel or nil

    local carriedByOldID = {}
    for i = 1, #carryCasts do
        if carryCasts[i].id then carriedByOldID[carryCasts[i].id] = carryCasts[i] end
    end
    for i = 1, #carryDots do
        if carryDots[i].id then carriedByOldID[carryDots[i].id] = carryDots[i] end
    end
    for i = 1, #carryHeals do
        if carryHeals[i].id then carriedByOldID[carryHeals[i].id] = carryHeals[i] end
    end
    for i = 1, #carryHots do
        if carryHots[i].id then carriedByOldID[carryHots[i].id] = carryHots[i] end
    end
    if carryHealChan and carryHealChan.id then
        carriedByOldID[carryHealChan.id] = carryHealChan
    end

    local carryResources = {}
    local carryResLinkedCause = {}
    for i = 1, #self.events do
        local ev = self.events[i]
        if ev and ev.kind == "RESOURCE" then
            local linked = ev.causeEventID and carriedByOldID[ev.causeEventID] or nil
            if linked or (t - (ev.timestamp or 0)) <= 2.0 then
                carryResources[#carryResources + 1] = ev
                carryResLinkedCause[#carryResources] = linked
            end
        end
    end

    self:ClearAll()
    self.inFight = true
    self.startTime = t
    self.endTime = t
    self.enemyName = ns.SafeString(enemyName)
    self.lastTargetType = ns.SafeString(targetType)

    for i = 1, #carryCasts do
        local castEv = carryCasts[i]
        castEv.auraInstanceID = nil
        self:Record(castEv)
    end
    for i = 1, #carryDots do
        local dotEv = carryDots[i]
        dotEv.auraInstanceID = nil
        self:Record(dotEv)
        if (not dotEv.isTrap) and (not dotEv.isAoE) and (not dotEv.phaseLocked) and (t - (dotEv.appliedAt or t)) <= 0.25 then
            self.pendingTargetDot = dotEv
        end
    end
    for i = 1, #carryCasts do
        local castEv = carryCasts[i]
        if castEv.linkedDotEvent and castEv.linkedDotEvent.id then
            castEv.linkedDotEvent.causeEventID = castEv.id
        end
    end
    for i = 1, #carryHeals do
        self:Record(carryHeals[i])
    end
    for i = 1, #carryHots do
        self:Record(carryHots[i])
    end
    if carryHealChan then
        self:Record(carryHealChan)
    end
    for i = 1, #carryResources do
        local resEv = carryResources[i]
        local linked = carryResLinkedCause[i]
        resEv.causeEventID = (linked and linked.id) or nil
        self:Record(resEv)
    end
end

function CombatLedger:ResumeSession(now, targetType)
    local t = now or GetTime()
    self.inFight = true
    if self.startTime <= 0 then
        self.startTime = t
    end
    self.endTime = t
    if targetType then
        self.lastTargetType = ns.SafeString(targetType)
    end
    wipe(self.needsAuraReconcile)
    wipe(self.lastAllocationCache)
    self:ClearTargetAuraLinks()
    self.recentSecretAuraAdded = nil
    self.recentSelfBuffCast = nil

    for _, byBuff in pairs(self.activeBuffs) do
        for _, auraEv in pairs(byBuff) do
            auraEv:PrepareForCombatResume()
        end
    end
end

function CombatLedger:EndSession(endNow)
    local t = endNow or GetTime()
    self.inFight = false
    self.endTime = t
    wipe(self.pendingCasts)
    wipe(self.lastProcAt)
    self:ClearTargetAuraLinks()

    -- Close all open channel windows uniformly (both local DoTEvent and group CastEvent)
    for _, ch in pairs(self.activeChannels) do
        if ch and ch.StopChannel then
            ch:StopChannel(t)
        end
    end
    wipe(self.activeChannels)
end

function CombatLedger:UpdateEnemyContext(enemyName, targetType)
    if enemyName and enemyName ~= "" and not self.enemyName then
        self.enemyName = enemyName
    end
    if targetType and targetType ~= "" then
        self.lastTargetType = targetType
    end
end

--------------------------------------------------------------------------------
-- Delegated Event Matching & Lifecycle Mutation Methods
--------------------------------------------------------------------------------
function CombatLedger:PrunePendingCasts(actorKey, now)
    local q = self.pendingCasts[actorKey]
    if not q then return end
    local i = 1
    while i <= #q do
        if not q[i]:IsPendingImpact(now) then
            table.remove(q, i)
        else
            i = i + 1
        end
    end
end

function CombatLedger:EvaluateNextMelee(actorKey, signal, actorState)
    local q = self.pendingCasts[actorKey]
    if not q then return nil, nil end
    for i = 1, #q do
        local ev = q[i]
        if ev.isNextMelee then
            local status, impactEv = ev:EvaluateNextMeleeSignal(signal, actorState)
            if ev.impactConsumed then
                table.remove(q, i)
            end
            if impactEv then
                self:Record(impactEv)
            end
            return status, impactEv
        end
    end
    return nil, nil
end

function CombatLedger:CancelLinkedDot(castEv, now)
    if not castEv or not castEv.linkedDotEvent then return end
    local dotEv = castEv.linkedDotEvent
    castEv.linkedDotEvent = nil
    dotEv:Stop(now, true)

    local byActor = self.activeDots[dotEv.actorKey]
    local byTarget = byActor and dotEv.spellName and byActor[dotEv.spellName]
    if byTarget and byTarget[dotEv.targetKey] == dotEv then
        byTarget[dotEv.targetKey] = nil
    end
    if self.pendingTargetDot == dotEv then
        self.pendingTargetDot = nil
    end
    if dotEv.auraInstanceID then
        self:UnindexAura("target", dotEv.auraInstanceID)
    end
end

function CombatLedger:MatchPendingCast(actorKey, signal, actorState, strictSchoolOnly, wantPet)
    self:PrunePendingCasts(actorKey, signal.timestamp)
    local q = self.pendingCasts[actorKey]
    if not q or #q == 0 then return nil end

    for i = 1, #q do
        local ev = q[i]
        if not ev.isNextMelee and (wantPet == nil or ev.isPet == wantPet) then
            if ev:MatchesDirectSignal(signal, actorState, strictSchoolOnly) then
                if signal.isMiss and ev.linkedDotEvent and (not ev.isAoE) then
                    self:CancelLinkedDot(ev, signal.timestamp)
                end
                local via = strictSchoolOnly and (ev.isPet and "pet_ability" or (ev.isAoE and "aoe_cast" or "cast_school"))
                    or (ev.isPet and "pet_ability" or (ev.isAoE and "aoe_cast" or "cast"))
                local impactEv = ev:SpawnImpactEvent(signal, via)
                if ev.impactConsumed then
                    table.remove(q, i)
                end
                local suppressPet = ev.isPet and actorKey == "player" and ns.db and ns.db.filterPetHits
                if not suppressPet then
                    self:Record(impactEv)
                end
                return impactEv
            end
        end
    end
    return nil
end

function CombatLedger:ConsumePendingDirectCastByName(actorKey, spellName, wantPet, now)
    self:PrunePendingCasts(actorKey, now)
    local q = self.pendingCasts[actorKey]
    if not q or #q == 0 or not spellName then return nil end
    local wantCanon = CanonicalSpellName(spellName)

    for i = 1, #q do
        local ev = q[i]
        if (not ev.isNextMelee) and (ev.isPet == (wantPet == true)) then
            if ev.spellName == spellName or ev.canonicalName == wantCanon then
                ev.impactConsumed = true
                table.remove(q, i)
                return ev
            end
        end
    end
    return nil
end

function CombatLedger:AdvanceActiveDotOnExternalTick(actorKey, spellName, activeTargetName, now)
    local chan = self.activeChannels[actorKey]
    if chan and chan:IsA(DoTEvent) and chan.spellName == spellName and chan:IsAlive(now) then
        chan:AdvanceTickPhase(now)
        return chan
    end

    local byActor = self.activeDots[actorKey]
    local byTarget = byActor and byActor[spellName]
    if not byTarget then return nil end

    local targetKey = activeTargetName or "_default"
    local dotEv = byTarget[targetKey] or byTarget["_aoe"]
    if not dotEv then
        for _, candidate in pairs(byTarget) do
            if candidate:IsAlive(now) then
                dotEv = candidate
                break
            end
        end
    end
    if dotEv and dotEv:IsAlive(now) then
        dotEv:AdvanceTickPhase(now)
        return dotEv
    end
    return nil
end

function CombatLedger:RecordOrRefreshDoT(spec)
    local clean = CleanSpellName(spec.spellName)
    if not clean then return nil end
    local now = spec.timestamp or GetTime()
    local actorKey = spec.actorKey or "player"
    local meta = spec.meta or {}
    local isChannel = (spec.isChannel == true) or (meta.isChannel == true)

    if isChannel then
        local chanEv = DoTEvent:New({
            timestamp      = now,
            actorKey       = actorKey,
            actorUnit      = spec.actorUnit or "player",
            ownerUnit      = spec.ownerUnit or "player",
            targetUnit     = spec.targetUnit,
            targetName     = spec.targetName,
            targetType     = spec.targetType or self.lastTargetType,
            spellID        = spec.spellID,
            spellName      = clean,
            icon           = spec.icon,
            school         = spec.school or meta.school,
            meta           = meta,
            isChannel      = true,
            expiresAt      = spec.expiresAt,
            manaCost       = spec.manaCost,
            manaCostPerSec = spec.manaCostPerSec,
            causeEventID   = spec.causeEventID,
        })
        self:Record(chanEv)
        return chanEv
    end

    local isTrap = (meta.isTrap == true)
    local isAoE = (meta.isAoE == true)
    local targetKey = (isTrap or isAoE) and "_aoe"
        or ns.SafeString(spec.targetKey)
        or (ns.SafeString(spec.targetName) or "_default")

    local byActor = self.activeDots[actorKey]
    local byTarget = byActor and byActor[clean]
    if byTarget then
        local count = 0
        local oldestKey, oldestTime = nil, math.huge
        for tk, ent in pairs(byTarget) do
            if not ent:IsAlive(now) then
                byTarget[tk] = nil
            elseif tk ~= targetKey then
                count = count + 1
                local appT = ent.appliedAt or ent.timestamp or 0
                if appT < oldestTime then
                    oldestTime = appT
                    oldestKey = tk
                end
            end
        end
        if count >= MAX_DOT_TARGETS and oldestKey then
            byTarget[oldestKey] = nil
        end

        local existing = byTarget[targetKey]
        if existing and existing:IsAlive(now) then
            existing:RefreshApplication(now, meta, spec.icon, spec.phaseLocked, spec.expiresAt)
            if spec.manaCost ~= nil then
                existing.manaCost = ns.SafeNumber(spec.manaCost) or 0
                existing.manaTagConsumed = (existing.manaCost <= 0)
            end
            if spec.causeEventID then
                existing.causeEventID = spec.causeEventID
            end
            if self.inFight and actorKey == "player" and (not isTrap) and (not isAoE) and (not spec.phaseLocked) then
                self.pendingTargetDot = existing
            end
            return existing
        end
    end

    local dotEv = DoTEvent:New({
        timestamp    = now,
        actorKey     = actorKey,
        actorUnit    = spec.actorUnit or "player",
        ownerUnit    = spec.ownerUnit or "player",
        targetUnit   = spec.targetUnit,
        targetName   = spec.targetName,
        targetKey    = targetKey,
        targetType   = spec.targetType or self.lastTargetType,
        spellID      = spec.spellID,
        spellName    = clean,
        icon         = spec.icon,
        school       = spec.school or meta.school,
        meta         = meta,
        expiresAt    = spec.expiresAt,
        phaseLocked  = spec.phaseLocked,
        manaCost     = spec.manaCost,
        causeEventID = spec.causeEventID,
    })
    self:Record(dotEv)

    if self.inFight and actorKey == "player" and (not isTrap) and (not isAoE) and (not spec.phaseLocked) then
        self.pendingTargetDot = dotEv
    end
    return dotEv
end

function CombatLedger:HasActiveDotForTarget(actorKey, spellName, targetKey, now)
    local byActor = self.activeDots[actorKey]
    local byTarget = byActor and byActor[spellName]
    local ev = byTarget and byTarget[targetKey]
    return ev ~= nil and ev:IsAlive(now or GetTime())
end

function CombatLedger:StopActiveChannel(actorKey, now)
    if actorKey == "player" and self.activeHealChannel then
        if self.activeHealChannel.StopChannel then
            self.activeHealChannel:StopChannel(now)
        end
    end
    local ch = self.activeChannels[actorKey]
    if not ch then return nil end
    if ch.StopChannel then
        ch:StopChannel(now)
    end
    if not ch:IsA(DoTEvent) then
        self.activeChannels[actorKey] = nil
    end
    return ch
end

function CombatLedger:PrunePendingHealCasts(now)
    local q = self.pendingHealCasts
    if not q or #q == 0 then return end
    local t = now or GetTime()
    local write = 1
    for i = 1, #q do
        local ev = q[i]
        if ev and ev:IsPendingImpact(t) then
            q[write] = ev
            write = write + 1
        end
    end
    for i = write, #q do
        q[i] = nil
    end
end

function CombatLedger:MatchPendingHealCast(signal)
    self:PrunePendingHealCasts(signal.timestamp)
    local q = self.pendingHealCasts
    for i = 1, #q do
        local ev = q[i]
        if ev:MatchesHealSignal(signal) then
            local healEv = ev:SpawnHealEvent(signal)
            if ev.impactConsumed then
                table.remove(q, i)
            end
            self:Record(healEv)
            return healEv
        end
    end
    return nil
end

function CombatLedger:RecordOrRefreshHoT(spec)
    local clean = CleanSpellName(spec.spellName)
    if not clean then return nil end
    local now = spec.timestamp or GetTime()
    local meta = spec.meta or {}
    local isChannel = (spec.isChannel == true) or (meta.isChannel == true)

    if isChannel then
        local chanEv = HoTEvent:New({
            timestamp      = now,
            actorKey       = "player",
            actorUnit      = "player",
            ownerUnit      = "player",
            targetUnit     = spec.targetUnit,
            targetName     = spec.targetName,
            spellID        = spec.spellID,
            spellName      = clean,
            icon           = spec.icon,
            school         = spec.school or meta.school or 2,
            meta           = meta,
            isChannel      = true,
            expiresAt      = spec.expiresAt,
            manaCost       = spec.manaCost,
            manaCostPerSec = spec.manaCostPerSec,
            causeEventID   = spec.causeEventID,
        })
        self:Record(chanEv)
        return chanEv
    end

    local isAoE = (meta.isAoE == true)
    local isPet = (meta.isPetTarget == true)
    local targetKey = isAoE and "_aoe"
        or (isPet and "pet")
        or ns.SafeString(spec.targetKey)
        or ns.SafeString(spec.targetUnit)
        or (ns.SafeString(spec.targetName) or "player")

    local byTarget = self.activeHots[clean]
    if byTarget then
        local existing = byTarget[targetKey]
        if existing and existing:IsAlive(now) then
            existing:RefreshApplication(now, meta, spec.icon, spec.phaseLocked, spec.expiresAt)
            if spec.manaCost ~= nil then
                existing.manaCost = ns.SafeNumber(spec.manaCost) or 0
                existing.manaTagConsumed = (existing.manaCost <= 0)
            end
            if spec.targetUnit then existing.targetUnit = spec.targetUnit end
            if spec.targetName then existing.targetName = spec.targetName end
            if spec.causeEventID then existing.causeEventID = spec.causeEventID end
            return existing
        end
    end

    local hotEv = HoTEvent:New({
        timestamp    = now,
        actorKey     = "player",
        actorUnit    = "player",
        ownerUnit    = "player",
        targetUnit   = spec.targetUnit,
        targetName   = spec.targetName,
        targetKey    = targetKey,
        spellID      = spec.spellID,
        spellName    = clean,
        icon         = spec.icon,
        school       = spec.school or meta.school or 2,
        meta         = meta,
        expiresAt    = spec.expiresAt,
        phaseLocked  = spec.phaseLocked,
        manaCost     = spec.manaCost,
        causeEventID = spec.causeEventID,
    })
    self:Record(hotEv)
    return hotEv
end

function CombatLedger:HasActiveHoTForTarget(spellName, targetKey, now)
    local byTarget = self.activeHots[spellName]
    local ev = byTarget and byTarget[targetKey]
    return ev ~= nil and ev:IsAlive(now or GetTime())
end

function CombatLedger:MatchDueHoT(signal)
    local now = signal.timestamp
    local bestHot = nil
    local bestScore = 9999

    local chan = self.activeHealChannel
    if chan then
        if not chan:IsAlive(now) then
            self.activeHealChannel = nil
        else
            local cScore = chan:ScoreDueHeal(signal, now)
            if cScore and cScore < bestScore then
                bestScore = cScore
                bestHot = chan
            end
        end
    end

    for spellName, byTarget in pairs(self.activeHots) do
        local anyAlive = false
        for tk, hotEv in pairs(byTarget) do
            if not hotEv:IsAlive(now) then
                byTarget[tk] = nil
            else
                anyAlive = true
                local score = hotEv:ScoreDueHeal(signal, now)
                if score and score < bestScore then
                    bestScore = score
                    bestHot = hotEv
                end
            end
        end
        if not anyAlive then
            self.activeHots[spellName] = nil
        end
    end

    if bestHot then
        local tickEv = bestHot:SpawnTickEvent(signal, now)
        self:Record(tickEv)
        return tickEv
    end
    return nil
end

function CombatLedger:CloseActorBuffsMatching(actorKey, pattern, now)
    local byActor = self.activeBuffs[actorKey]
    if not byActor then return end
    local closedAny = false
    local t = now or GetTime()
    for bName, auraEv in pairs(byActor) do
        if bName:find(pattern) then
            auraEv:CloseInterval(t)
            closedAny = true
        end
    end
    if closedAny then
        self.lastAllocationCache[actorKey] = nil
    end
end

function CombatLedger:MatchFreshMissedDot(actorKey, signal)
    local byActor = self.activeDots[actorKey]
    if not byActor then return nil end
    local now = signal.timestamp
    local bestDot, bestSpell, bestTargetKey, bestAge = nil, nil, nil, math.huge

    for spellName, byTarget in pairs(byActor) do
        for tk, dotEv in pairs(byTarget) do
            if (not signal.isOffTarget) or dotEv.isAoE or dotEv.isTrap then
                local age = dotEv:ScoreInitialMiss(signal, signal.targetKey, now)
                if age and age < bestAge then
                    bestDot = dotEv
                    bestSpell = spellName
                    bestTargetKey = tk
                    bestAge = age
                end
            end
        end
    end

    if bestDot then
        local missEv = bestDot:SpawnInitialMissEvent(signal, now)
        if not bestDot:IsAlive(now) then
            if bestSpell and bestTargetKey and byActor[bestSpell] then
                byActor[bestSpell][bestTargetKey] = nil
            end
            if self.pendingTargetDot == bestDot then
                self.pendingTargetDot = nil
            end
        end
        self:Record(missEv)
        return missEv
    end
    return nil
end

function CombatLedger:MatchDueDotOrChannel(actorKey, signal, schoolOverride)
    local mask = schoolOverride or signal.schoolMask
    if (not mask) and (not signal.isMiss) then return nil end
    local now = signal.timestamp
    local bestDot = nil
    local bestScore = 9999

    local chan = self.activeChannels[actorKey]
    if chan and chan:IsA(DoTEvent) then
        if not chan:IsAlive(now) then
            self.activeChannels[actorKey] = nil
        elseif (not signal.isOffTarget) or chan.isAoE then
            local cScore = chan:ScoreDueTick(mask, signal.targetName, now, signal.unitTarget, signal)
            if cScore and cScore < bestScore then
                bestScore = cScore
                bestDot = chan
            end
        end
    end

    local byActor = self.activeDots[actorKey]
    if byActor then
        for spellName, byTarget in pairs(byActor) do
            local anyAlive = false
            for tk, dotEv in pairs(byTarget) do
                if not dotEv:IsAlive(now) then
                    byTarget[tk] = nil
                else
                    anyAlive = true
                    local allowOffTarget = (not signal.isOffTarget)
                        or dotEv.isAoE
                        or dotEv.isTrap
                        or (dotEv.targetUnit ~= nil and dotEv.targetUnit == signal.unitTarget)
                        or (signal.targetName ~= nil and dotEv.targetName == signal.targetName)
                    if allowOffTarget then
                        local score = dotEv:ScoreDueTick(mask, signal.targetName, now, signal.unitTarget, signal)
                        if score and score < bestScore then
                            bestScore = score
                            bestDot = dotEv
                        end
                    end
                end
            end
            if not anyAlive then
                byActor[spellName] = nil
            end
        end
    end

    if bestDot then
        local tickEv = bestDot:SpawnTickEvent(signal, now)
        self:Record(tickEv)
        return tickEv
    end
    return nil
end

function CombatLedger:BindPendingTargetDotAura(auraInstanceID, now)
    local pending = self.pendingTargetDot
    if not pending then return false end
    if (now - (pending.appliedAt or pending.timestamp or 0)) > 0.25 then
        self.pendingTargetDot = nil
        return false
    end
    local id = ns.SafeNumber(auraInstanceID)
    if not id then return false end
    pending:LinkAuraInstance(id)
    pending.targetUnit = "target"
    self:IndexAura("target", id, pending)
    self.pendingTargetDot = nil
    return true
end

function CombatLedger:ActivateActorBuff(spec)
    local cleanName = ns.SafeString(spec.spellName)
    if not cleanName then return nil end
    local actorKey = spec.actorKey or "player"
    local unit = spec.actorUnit or "player"
    local now = spec.timestamp or GetTime()
    local instID = ns.SafeNumber(spec.auraInstanceID)

    local byActor = self.activeBuffs[actorKey]
    if not byActor then
        byActor = {}
        self.activeBuffs[actorKey] = byActor
    end
    self.lastAllocationCache[actorKey] = nil

    -- Mutually exclusive Aspects / Auras / Seals / Stances / Forms: close sibling immediately
    for i = 1, #SpellCatalog.EXCLUSIVE_BUFF_GROUPS do
        local pat = SpellCatalog.EXCLUSIVE_BUFF_GROUPS[i]
        if cleanName:find(pat) then
            for bName, sibEv in pairs(byActor) do
                if bName ~= cleanName and bName:find(pat) then
                    sibEv:CloseInterval(now)
                end
            end
            break
        end
    end

    local prevSecret = nil
    if instID and self.auraIndex[unit] then
        local indexed = self.auraIndex[unit][instID]
        if indexed and indexed:IsA(AuraEvent) and indexed.isSecret then
            prevSecret = indexed
        end
    end

    local existing = byActor[cleanName]
    if existing then
        existing:OpenOrExtendInterval(
            now,
            spec.auraDuration,
            spec.effects,
            spec.icon,
            spec.isStanding,
            spec.startLead
        )
        if instID then
            existing:BindInstanceID(instID)
            self:IndexAura(unit, instID, existing)
        end
        if prevSecret then
            existing:MergeSecretTimelineFrom(prevSecret, self.startTime, now)
        end
        return existing
    end

    local auraEv = AuraEvent:New({
        timestamp      = now,
        actorKey       = actorKey,
        actorUnit      = unit,
        ownerUnit      = unit,
        actorGUID      = spec.actorGUID,
        actorName      = spec.actorName,
        isLocalPlayer  = (actorKey == "player"),
        spellID        = spec.spellID,
        spellName      = cleanName,
        icon           = spec.icon,
        auraInstanceID = instID,
        auraDuration   = spec.auraDuration,
        addedAt        = (not spec.isStanding) and now or nil,
        effects        = spec.effects,
        isStanding     = spec.isStanding,
        startLead      = spec.startLead,
        openInterval   = true,
    })
    self:Record(auraEv)
    if prevSecret then
        auraEv:MergeSecretTimelineFrom(prevSecret, self.startTime, now)
    end
    return auraEv
end

function CombatLedger:SeedStandingBuffs(actorKey, unit, buffMap, startOffsetTime, hasFreshInstanceIDs)
    if not buffMap then return end
    local pullTime = startOffsetTime + 1.0
    for name, b in pairs(buffMap) do
        local rawDur = ns.SafeNumber(b.auraDuration)
        local rawExp = ns.SafeNumber(b.auraExpiration)
        local isShortBurst = (rawDur ~= nil and rawDur > 0 and rawDur <= 60)
        local isStanding = not isShortBurst
        local stopTime = nil
        if isShortBurst then
            if rawExp and rawExp > pullTime then
                stopTime = rawExp
            else
                stopTime = pullTime + rawDur
            end
        end

        local auraEv = AuraEvent:New({
            timestamp      = startOffsetTime,
            actorKey       = actorKey,
            actorUnit      = unit,
            ownerUnit      = unit,
            isLocalPlayer  = (actorKey == "player"),
            spellID        = b.spellID,
            spellName      = b.name or name,
            icon           = b.icon,
            auraInstanceID = hasFreshInstanceIDs and b.instanceID or nil,
            auraDuration   = rawDur,
            effects        = b.effects,
            isStanding     = isStanding,
            openInterval   = false,
        })
        auraEv.intervals[1] = { start = startOffsetTime, stop = stopTime }
        auraEv.openIdx = 1
        self:Record(auraEv)
    end
end

function CombatLedger:RecordSecretAuraActivity(actorKey, unit, auraInstanceID, isRefresh, now)
    local id = ns.SafeNumber(auraInstanceID)
    if not id then return nil end

    local existing = self.auraIndex[unit] and self.auraIndex[unit][id] or nil
    if not isRefresh then
        if actorKey == "player" and self.recentSelfBuffCast and (now - self.recentSelfBuffCast.time) <= 0.25 then
            local byActor = self.activeBuffs["player"]
            local selfBuffEv = byActor and byActor[self.recentSelfBuffCast.name]
            self.recentSelfBuffCast = nil
            if selfBuffEv then
                selfBuffEv:BindInstanceID(id)
                selfBuffEv.addedAt = selfBuffEv.addedAt or now
                self:IndexAura(unit, id, selfBuffEv)
                return selfBuffEv
            end
        end

        local secretEv = AuraEvent:New({
            timestamp      = now,
            actorKey       = actorKey,
            actorUnit      = unit,
            ownerUnit      = unit,
            isLocalPlayer  = (actorKey == "player"),
            auraInstanceID = id,
            addedAt        = now,
        })
        self:Record(secretEv)
        if actorKey == "player" then
            self.recentSecretAuraAdded = { event = secretEv, id = id, time = now }
        end
        return secretEv
    end

    if existing and existing:IsA(AuraEvent) then
        existing:RecordRefreshTimestamp(now)
        return existing
    end

    local refreshedSecret = AuraEvent:New({
        timestamp      = now,
        actorKey       = actorKey,
        actorUnit      = unit,
        ownerUnit      = unit,
        isLocalPlayer  = (actorKey == "player"),
        auraInstanceID = id,
        addedAt        = nil,
    })
    refreshedSecret:RecordRefreshTimestamp(now)
    self:Record(refreshedSecret)
    return refreshedSecret
end

function CombatLedger:IdentifyRecentSecretAura(spellName, icon, effects, now)
    local rec = self.recentSecretAuraAdded
    if not rec or (now - rec.time) > 0.25 then
        return nil
    end
    self.recentSecretAuraAdded = nil
    local id = rec.id
    local secretEv = rec.event

    if effects then
        local buffEv = self:ActivateActorBuff({
            timestamp      = rec.time,
            actorKey       = "player",
            actorUnit      = "player",
            spellName      = spellName,
            icon           = icon,
            auraInstanceID = id,
            effects        = effects,
            startLead      = 0.05,
        })
        if buffEv then
            buffEv.isKnownProc = SpellCatalog.KNOWN_PROC_AURAS[spellName] == true
        end
        return id
    end

    if secretEv then
        secretEv:SetSpellIdentity(spellName, nil, icon, nil)
        secretEv.isSecret = false
        secretEv.isKnownProc = SpellCatalog.KNOWN_PROC_AURAS[spellName] == true
    end
    return id
end

function CombatLedger:OnUnitAuraRemoved(unit, auraInstanceID, now)
    local ev = self:UnindexAura(unit, auraInstanceID)
    if not ev then return nil end
    return ev:OnAuraRemoved(self, unit, auraInstanceID, now)
end

function CombatLedger:TryRecordProc(spec)
    local cleanName = ns.SafeString(spec.spellName)
    if not cleanName or cleanName == "" then return nil end
    local actorKey = spec.actorKey or "player"
    local now = spec.timestamp or GetTime()

    if not spec.bypassDedup then
        local byActor = self.lastProcAt[actorKey]
        if not byActor then
            byActor = {}
            self.lastProcAt[actorKey] = byActor
        end
        local key = cleanName:lower()
        local dedupWin = (actorKey == "player") and 0.35 or 0.40
        if byActor[key] and (now - byActor[key]) < dedupWin then
            return nil
        end
        byActor[key] = now
    end

    local icon = spec.icon
    if not icon then
        local _, foundIcon = ns.GetSpellInfoSafe(cleanName)
        icon = foundIcon
    end

    local procEv = ProcEvent:New({
        timestamp      = now,
        actorKey       = actorKey,
        actorUnit      = spec.actorUnit or actorKey,
        ownerUnit      = spec.ownerUnit or actorKey,
        actorGUID      = spec.actorGUID,
        actorName      = spec.actorName,
        isLocalPlayer  = (actorKey == "player"),
        spellID        = spec.spellID,
        spellName      = cleanName,
        icon           = icon,
        auraInstanceID = spec.auraInstanceID,
        causeEventID   = spec.causeEventID,
        subText        = spec.subText,
        sourceTag      = spec.sourceTag,
        extraSwings    = spec.extraSwings,
        silentFeed     = spec.silentFeed,
        via            = spec.sourceTag,
    })
    self:Record(procEv)
    return procEv
end

--------------------------------------------------------------------------------
-- Post-Combat Secret Unlock Reconciliation (Player & Group Actors Unified)
--------------------------------------------------------------------------------
function CombatLedger:NeedsPostCombatReconcile(actorKey)
    if actorKey then
        return self.needsAuraReconcile[actorKey] == true
    end
    for _, needed in pairs(self.needsAuraReconcile) do
        if needed then return true end
    end
    return false
end

function CombatLedger:HasRecordedProcForActor(actorKey, procName)
    local byActor = self.recordedProcs[actorKey]
    return byActor ~= nil and byActor[procName] == true
end

local function InferPostCombatBuffStart(actorKey, a, secretEv, addedAt, startFloor, endT)
    if addedAt then
        return math.max(startFloor, math.min(endT, addedAt))
    elseif secretEv and #secretEv.refreshes > 0 then
        return startFloor - 1.0
    elseif a.auraExpiration and a.auraDuration and a.auraDuration > 0 and a.auraExpiration > 0 then
        return math.max(startFloor - 1.0, a.auraExpiration - a.auraDuration)
    end
    local dur = (actorKey == "player" and a.effects) and a.effects.duration or nil
    return dur and math.max(startFloor, endT - dur) or (startFloor - 1.0)
end

function CombatLedger:RecoverUnlockedActorProc(actorKey, unit, name, a, secretEv, resolvedMap, preCombatBuffNames, startFloor, endT)
    if not SpellCatalog.KNOWN_PROC_AURAS[name] or resolvedMap[name] or self:HasRecordedProcForActor(actorKey, name) then
        return
    end
    local wasPre = preCombatBuffNames and preCombatBuffNames[name] == true
    local triggers
    if secretEv then
        triggers = secretEv:BuildRecoveredProcTimestamps(name, startFloor, endT, a.auraExpiration, a.auraDuration, wasPre)
    else
        local rawTrig = (a.auraExpiration and a.auraDuration and a.auraDuration > 0 and a.auraExpiration > 0)
            and (a.auraExpiration - a.auraDuration) or nil
        if rawTrig ~= nil and rawTrig >= (startFloor - 0.25) and rawTrig <= (endT + 0.25) then
            triggers = { math.max(startFloor, math.min(endT, rawTrig)) }
        elseif rawTrig == nil and not wasPre then
            triggers = { endT }
        end
    end

    if triggers and #triggers > 0 then
        resolvedMap[name] = true
        for i = 1, #triggers do
            self:TryRecordProc({
                timestamp      = triggers[i],
                actorKey       = actorKey,
                actorUnit      = unit,
                ownerUnit      = unit,
                spellID        = a.spellID,
                spellName      = name,
                icon           = a.icon,
                auraInstanceID = a.instanceID,
                causeEventID   = secretEv and secretEv.id or nil,
                sourceTag      = "POST_AURA_UNLOCK",
                silentFeed     = true,
                bypassDedup    = true,
            })
        end
        if actorKey == "player" then
            ns.Debug("POST_PROC_LEDGER: %s x%d (id=%s)", name, #triggers, tostring(a.instanceID))
        end
    end
end

function CombatLedger:ReconcileUnlockedActorBuff(actorKey, unit, name, a, secretEv, startFloor, endT)
    if not a.effects then return end
    local byActor = self.activeBuffs[actorKey]
    local buffEv = byActor and byActor[name] or nil

    if buffEv then
        buffEv.effects = a.effects
        if not buffEv.icon and a.icon then
            buffEv.icon = a.icon
        end
        if secretEv then
            buffEv:MergeSecretTimelineFrom(secretEv, startFloor, endT)
        end
        if #buffEv.intervals == 0 then
            local startT = InferPostCombatBuffStart(actorKey, a, secretEv, buffEv.addedAt or (secretEv and secretEv.addedAt), startFloor, endT)
            local stopVal = (buffEv.removedAt and buffEv.removedAt > startT) and math.min(endT, buffEv.removedAt) or endT
            if startT < stopVal then
                buffEv.intervals[1] = { start = startT, stop = stopVal }
            end
        else
            local lastIv = buffEv.intervals[#buffEv.intervals]
            if lastIv then
                local stillOpen = buffEv.hasOpenAtEnd
                    or (buffEv.openIdx ~= nil and (lastIv.stop == nil or lastIv.stop > endT - 0.5))
                    or (lastIv.stop == nil or lastIv.stop > endT - 0.5)
                if stillOpen then
                    lastIv.stop = endT
                else
                    -- Aura expired earlier in the fight and re-procced near combat end: append a new interval!
                    local newStart = InferPostCombatBuffStart(actorKey, a, secretEv, secretEv and secretEv.addedAt, math.max(startFloor, lastIv.stop), endT)
                    newStart = math.max(lastIv.stop + 0.05, newStart)
                    if newStart < endT then
                        buffEv.intervals[#buffEv.intervals + 1] = { start = newStart, stop = endT }
                    end
                end
            end
        end
    else
        local startT = InferPostCombatBuffStart(actorKey, a, secretEv, secretEv and secretEv.addedAt, startFloor, endT)
        if startT < endT then
            local newBuffEv = AuraEvent:New({
                timestamp      = startT,
                actorKey       = actorKey,
                actorUnit      = unit,
                ownerUnit      = unit,
                isLocalPlayer  = (actorKey == "player"),
                spellID        = a.spellID,
                spellName      = name,
                icon           = a.icon,
                auraInstanceID = a.instanceID,
                effects        = a.effects,
                isStanding     = (a.auraDuration == nil or a.auraDuration == 0 or a.auraDuration > 120),
                openInterval   = false,
            })
            newBuffEv.intervals[1] = { start = startT, stop = endT }
            newBuffEv.openIdx = nil
            self:Record(newBuffEv)
        end
    end
end

function CombatLedger:ReconcileActorPostCombatAuras(actorKey, unit, scannedAuras, sawSecret, preCombatBuffNames, stopT)
    local endT = stopT or self.endTime or GetTime()
    local startFloor = (self.startTime > 0) and self.startTime or endT
    self.needsAuraReconcile[actorKey] = (sawSecret == true)
    self.lastAllocationCache[actorKey] = nil

    local resolvedMap = self.resolvedSecretProcs[actorKey]
    if not resolvedMap then
        resolvedMap = {}
        self.resolvedSecretProcs[actorKey] = resolvedMap
    end

    for name, a in pairs(scannedAuras or {}) do
        local secretEv = nil
        if a.instanceID and self.auraIndex[unit] then
            local idxEv = self.auraIndex[unit][a.instanceID]
            if idxEv and idxEv:IsA(AuraEvent) then
                secretEv = idxEv
            end
        end
        self:RecoverUnlockedActorProc(actorKey, unit, name, a, secretEv, resolvedMap, preCombatBuffNames, startFloor, endT)
        self:ReconcileUnlockedActorBuff(actorKey, unit, name, a, secretEv, startFloor, endT)
    end

    local byActor = self.activeBuffs[actorKey]
    if byActor then
        for _, buffEv in pairs(byActor) do
            buffEv:FinalizeAtCombatEnd(endT)
        end
    end

    return not sawSecret
end

--------------------------------------------------------------------------------
-- Queries & Projections ("Everything Else Falls Out in the Wash")
--------------------------------------------------------------------------------
function CombatLedger:CollectActorEvents(actorKey, cls)
    local out = {}
    for i = 1, #self.events do
        local ev = self.events[i]
        if ev.actorKey == actorKey and ev:IsA(cls) then
            out[#out + 1] = ev
        end
    end
    return out
end

function CombatLedger:GetMissEvents(actorKey)
    return self:CollectActorEvents(actorKey, MissEvent)
end

function CombatLedger:GetMissCount(actorKey)
    local filterLocalPets = (actorKey == "player") and ns.db and (ns.db.filterPetHits == true)
    local n = 0
    for i = 1, #self.events do
        local ev = self.events[i]
        if ev.actorKey == actorKey and ev:IsA(MissEvent) and not (filterLocalPets and ev.isPet) then
            n = n + 1
        end
    end
    return n
end

function CombatLedger:GetCastEvents(actorKey)
    return self:CollectActorEvents(actorKey, CastEvent)
end

function CombatLedger:GetProcEvents(actorKey)
    return self:CollectActorEvents(actorKey, ProcEvent)
end

function CombatLedger:GetEffectiveBounds(actorKey)
    local key = actorKey or "player"
    local t0 = self.startTime or 0
    local t1 = self.endTime or t0
    if t1 <= t0 then
        local maxT = t0 + 1.0
        for i = 1, #self.events do
            local ev = self.events[i]
            if ev.actorKey == key and (ev:IsA(DamageEvent) or ev:IsA(MissEvent) or ev:IsA(CastEvent)) then
                if ev.timestamp and ev.timestamp > maxT then
                    maxT = ev.timestamp
                end
            end
        end
        t1 = maxT
    end
    return t0, t1, math.max(1.0, t1 - t0)
end

function CombatLedger:GetBuffMap(actorKey)
    return self.activeBuffs[actorKey] or {}
end

function CombatLedger:GetProcSummary(actorKey)
    local byName = {}
    local procEvents = {}
    local totalCount = 0

    for i = 1, #self.events do
        local ev = self.events[i]
        if ev.actorKey == actorKey and ev:IsA(ProcEvent) and ev.spellName then
            procEvents[#procEvents + 1] = ev
            totalCount = totalCount + 1
            local bucket = byName[ev.spellName]
            if not bucket then
                byName[ev.spellName] = {
                    name  = ev.spellName,
                    icon  = ev.icon,
                    count = 1,
                }
            else
                bucket.count = bucket.count + 1
                if not bucket.icon and ev.icon then
                    bucket.icon = ev.icon
                end
            end
        end
    end

    table.sort(procEvents, function(a, b)
        return (a.timestamp or 0) < (b.timestamp or 0)
    end)

    local list = {}
    for _, p in pairs(byName) do
        list[#list + 1] = p
    end
    table.sort(list, ns.SortByCountDesc)
    return list, totalCount, procEvents
end

function CombatLedger:GetActiveBurstMultiplier(actorKey, timestamp, school)
    if not timestamp then return 1.0 end
    local byActor = self.activeBuffs[actorKey]
    if not byActor then return 1.0 end
    local mult = 1.0
    for _, auraEv in pairs(byActor) do
        local e = auraEv.effects
        if (not auraEv.isStanding) and e and auraEv:IsActiveAt(timestamp) then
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

-- Allocates server-authoritative C_DamageMeter totals onto recorded DamageEvent / DoTTickEvent instances
function CombatLedger:AllocateDamageTotals(actorKey, damageEntries)
    local cached = self.lastAllocationCache[actorKey]
    if cached and cached.entries == damageEntries then
        return cached.allocated, cached.unmapped
    end

    local eventsByCanon = {}
    local effWeightsByCanon = {}
    local weightSumByCanon = {}
    local rawSumByCanon = {}
    local allRawReadable = {}

    for i = 1, #self.events do
        local ev = self.events[i]
        if ev.actorKey == actorKey and ev:IsA(DamageEvent) then
            local canon = ev.canonicalName or "Melee"
            local list = eventsByCanon[canon]
            local wList = effWeightsByCanon[canon]
            if not list then
                list = {}
                wList = {}
                eventsByCanon[canon] = list
                effWeightsByCanon[canon] = wList
                weightSumByCanon[canon] = 0
                rawSumByCanon[canon] = 0
                allRawReadable[canon] = true
            end
            list[#list + 1] = ev
            local burstMult = self:GetActiveBurstMultiplier(actorKey, ev.timestamp, ev.school)
            local effW = ev:ComputeEffectiveWeight(burstMult)
            wList[#wList + 1] = effW
            weightSumByCanon[canon] = weightSumByCanon[canon] + effW

            local exactNum = ev.exactNumericAmount
            if exactNum and exactNum > 0 then
                rawSumByCanon[canon] = rawSumByCanon[canon] + exactNum
            else
                allRawReadable[canon] = false
            end
        end
    end

    local canonEntryTotals = {}
    for i = 1, #(damageEntries or {}) do
        local entry = damageEntries[i]
        local canon = CanonicalSpellName(entry.name)
        canonEntryTotals[canon] = (canonEntryTotals[canon] or 0) + (entry.total or 0)
    end

    local allocatedEvents = {}
    local unmappedPseudoEvents = {}
    local emittedCanons = {}

    for i = 1, #(damageEntries or {}) do
        local entry = damageEntries[i]
        local canon = CanonicalSpellName(entry.name)
        local sch = entry.school or 1
        local matched = eventsByCanon[canon]
        local wList = effWeightsByCanon[canon]
        local sumW = weightSumByCanon[canon] or 0

        if matched and #matched > 0 and sumW > 0 then
            if not emittedCanons[canon] then
                emittedCanons[canon] = true
                local total = canonEntryTotals[canon] or entry.total or 0
                local useExactRaw = allRawReadable[canon] and (rawSumByCanon[canon] or 0) > 0
                local rawTotal = rawSumByCanon[canon] or 1

                for idx = 1, #matched do
                    local ev = matched[idx]
                    local share
                    if useExactRaw then
                        share = (ev.exactNumericAmount or 0) / rawTotal
                    else
                        share = ((wList and wList[idx]) or ev.baseWeight or 1) / sumW
                    end
                    ev.resolvedDamage = total * share
                    if (ev.school or 1) <= 1 and sch > 1 then
                        ev.school = sch
                    end
                    if entry.isPet then
                        ev.isPet = true
                    end
                    if not ev.targetType then
                        ev.targetType = self.lastTargetType
                    end
                    allocatedEvents[#allocatedEvents + 1] = ev
                end
            end
        else
            local pseudo = DamageEvent:New({
                timestamp      = self.startTime,
                actorKey       = actorKey,
                isLocalPlayer  = (actorKey == "player"),
                isPet          = (entry.isPet == true),
                targetType     = self.lastTargetType,
                spellName      = canon,
                school         = sch,
                amount         = entry.total or 0,
            })
            pseudo.resolvedDamage = entry.total or 0
            unmappedPseudoEvents[#unmappedPseudoEvents + 1] = pseudo
        end
    end

    self.lastAllocationCache[actorKey] = {
        entries   = damageEntries,
        allocated = allocatedEvents,
        unmapped  = unmappedPseudoEvents,
    }
    return allocatedEvents, unmappedPseudoEvents
end

-- Enriches post-combat damage & heal entries with unlocked mana spent & overhealing telemetry
function CombatLedger:EnrichPostCombatManaAndOverheal(damageEntries, healEntries, endTimeOverride)
    local t0 = (self.startTime and self.startTime > 0) and (self.startTime - 1.5) or 0
    local t1 = (endTimeOverride and endTimeOverride > 0) and endTimeOverride
        or ((self.endTime and self.endTime > 0) and self.endTime or GetTime())

    local manaByCanon = {}
    local healEventsByCanon = {}

    for i = 1, #self.events do
        local ev = self.events[i]
        if ev:BelongsToLocalPlayer() and (ev.timestamp or 0) >= t0 and (ev.timestamp or 0) <= (t1 + 0.5) then
            if ev.kind == "RESOURCE" and ev.powerType == 0 and ev.direction == "SPEND" then
                local amt = ev:ResolveFinalAmount(t1)
                if amt > 0 and ev.canonicalName then
                    manaByCanon[ev.canonicalName] = (manaByCanon[ev.canonicalName] or 0) + amt
                end
            elseif ev.kind == "HEAL" and ev.canonicalName then
                local list = healEventsByCanon[ev.canonicalName]
                if not list then
                    list = {}
                    healEventsByCanon[ev.canonicalName] = list
                end
                list[#list + 1] = ev
            end
        end
    end

    local dmgCanons = {}
    for i = 1, #(damageEntries or {}) do
        local de = damageEntries[i]
        dmgCanons[CanonicalSpellName(de.name)] = de
    end
    local healCanons = {}
    for i = 1, #(healEntries or {}) do
        local he = healEntries[i]
        healCanons[CanonicalSpellName(he.name)] = he
    end

    local dmgManaTotal = 0
    for i = 1, #(damageEntries or {}) do
        local de = damageEntries[i]
        local canon = CanonicalSpellName(de.name)
        local m = manaByCanon[canon] or 0
        if m > 0 and healCanons[canon] then
            local dTot = de.total or 0
            local hTot = healCanons[canon].total or 0
            local combined = dTot + hTot
            m = (combined > 0) and math.floor(m * (dTot / combined) + 0.5) or math.floor(m * 0.5 + 0.5)
        end
        de.manaSpent = m
        dmgManaTotal = dmgManaTotal + m
    end

    local healManaTotal = 0
    local overhealTotal = 0
    local wastedManaTotal = 0

    for i = 1, #(healEntries or {}) do
        local he = healEntries[i]
        local canon = CanonicalSpellName(he.name)
        local m = manaByCanon[canon] or 0
        if m > 0 and dmgCanons[canon] then
            local dTot = dmgCanons[canon].total or 0
            local hTot = he.total or 0
            local combined = dTot + hTot
            m = (combined > 0) and math.floor(m * (hTot / combined) + 0.5) or math.floor(m * 0.5 + 0.5)
        elseif m == 0 and he.spellID then
            local fallbackCost = SpellCatalog:GetSpellManaCost(he.spellID, he.name)
            local observed = healEventsByCanon[canon]
            if fallbackCost > 0 and observed and #observed > 0 then
                local _, hMeta = SpellCatalog:ClassifyHeal(he.name, he.spellID)
                if not (hMeta and (hMeta.isHoT or hMeta.isAoE)) then
                    m = fallbackCost * #observed
                else
                    m = fallbackCost
                end
            end
        end
        he.manaSpent = m
        healManaTotal = healManaTotal + m

        local effHeal = he.total or 0
        local overheal = math.floor((ns.SafeNumber(he.overheal) or 0) + 0.5)
        if overheal <= 0 and he.spellID then
            local observed = healEventsByCanon[canon]
            if observed and #observed > 0 then
                local anyToppedOrUnknown = false
                for j = 1, #observed do
                    if observed[j].targetToppedOff ~= false then
                        anyToppedOrUnknown = true
                        break
                    end
                end
                if anyToppedOrUnknown then
                    local parsed = SpellCatalog:GetTooltipHealAverages(he.spellID, he.name)
                    if parsed then
                        local estRaw = 0
                        for j = 1, #observed do
                            local oEv = observed[j]
                            local baseVal = oEv.isPeriodic and (parsed.tickAvg or parsed.directAvg) or (parsed.directAvg or parsed.tickAvg)
                            if baseVal and baseVal > 0 then
                                estRaw = estRaw + (baseVal * (oEv.isCrit and 1.5 or 1.0))
                            end
                        end
                        if estRaw > (effHeal + 1) then
                            overheal = math.floor(estRaw - effHeal + 0.5)
                            he.overhealEstimated = true
                        end
                    end
                end
            end
        end

        he.overheal = math.max(0, overheal)
        he.rawTotal = effHeal + he.overheal
        he.overhealPct = (he.rawTotal > 0) and ((he.overheal / he.rawTotal) * 100) or 0
        he.wastedMana = (m > 0 and he.rawTotal > 0 and he.overheal > 0)
            and math.floor((m * (he.overheal / he.rawTotal)) + 0.5)
            or 0

        overhealTotal = overhealTotal + he.overheal
        wastedManaTotal = wastedManaTotal + he.wastedMana
    end

    return {
        dmgManaTotal    = dmgManaTotal,
        healManaTotal   = healManaTotal,
        totalManaSpent  = dmgManaTotal + healManaTotal,
        overhealTotal   = overhealTotal,
        wastedManaTotal = wastedManaTotal,
    }
end
