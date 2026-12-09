local ADDON, ns = ...

--------------------------------------------------------------------------------
-- CombatLedger — Single Primary Combat Event Store & Query Model
--
-- Replaces all scattered arrays and maps (`pendingCasts`, `pendingNextMelee`,
-- `recentDotCasts`, `activeChannel`, `auraLedger`, `trackedProcInstanceIDs`,
-- `combatProcs`, `combatTimeline`, `missTimeline`, `procTimeline`, `fightBuffs`,
-- `buffNameByInstanceID`, and `DamageMeter`'s `groupUnits` cast/aura ledgers)
-- with ONE chronological stream of `CombatEvent` objects and automatic indexes.
--------------------------------------------------------------------------------

local Clamp = ns.Clamp
local CleanSpellName = ns.CleanSpellName
local CanonicalSpellName = ns.CanonicalSpellName
local SpellCatalog = ns.SpellCatalog

local CastEvent    = ns.CastEvent
local DoTEvent     = ns.DoTEvent
local DamageEvent  = ns.DamageEvent
local DoTTickEvent = ns.DoTTickEvent
local MissEvent    = ns.MissEvent
local AuraEvent    = ns.AuraEvent
local ProcEvent    = ns.ProcEvent

local MAX_LEDGER_EVENTS          = 16000
local MAX_GROUP_TOTAL_EVENTS     = 8000
local MAX_GROUP_EVENTS_PER_ACTOR = 360
local MAX_PENDING_CASTS          = 8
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
    self.groupEventCounts      = {} -- [actorKey] = count
    self.totalGroupEvents      = 0
    self.lastProcAt            = {} -- [actorKey][lowerName] = timestamp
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
    wipe(self.groupEventCounts)
    self.totalGroupEvents = 0
    wipe(self.lastProcAt)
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

    -- Always maintain live causal indexes even if event stream history cap is reached!

    if event:IsA(CastEvent) then
        if event.expectsDirectHit then
            local q = self.pendingCasts[event.actorKey]
            if not q then
                q = {}
                self.pendingCasts[event.actorKey] = q
            end
            self:PrunePendingCasts(event.actorKey, event.timestamp)
            if event.isNextMelee then
                -- Supersede any previous unconsumed next-melee cast
                for i = #q, 1, -1 do
                    if q[i].isNextMelee then
                        q[i].impactConsumed = true
                        table.remove(q, i)
                    end
                end
            elseif event.isPet then
                for i = #q, 1, -1 do
                    if q[i].isPet then
                        q[i].impactConsumed = true
                        table.remove(q, i)
                    end
                end
            end
            q[#q + 1] = event
            if #q > (MAX_PENDING_CASTS + 2) then
                table.remove(q, 1)
            end
        end
        if event.isChannel and not event:BelongsToLocalPlayer() then
            local prevCh = self.activeChannels[event.actorKey]
            if prevCh and prevCh.StopChannel then
                prevCh:StopChannel(event.timestamp)
            end
            self.activeChannels[event.actorKey] = event
        end
    elseif event:IsA(DoTEvent) then
        if event.isChannel then
            local prev = self.activeChannels[event.actorKey]
            if prev and prev.Stop then
                prev:Stop(event.timestamp, false)
            end
            self.activeChannels[event.actorKey] = event
        elseif event.spellName then
            local byActor = self.activeDots[event.actorKey]
            if not byActor then
                byActor = {}
                self.activeDots[event.actorKey] = byActor
            end
            local byTarget = byActor[event.spellName]
            if not byTarget then
                byTarget = {}
                byActor[event.spellName] = byTarget
            end
            byTarget[event.targetKey] = event
        end
        if event.auraInstanceID and event.targetUnit then
            self:IndexAura(event.targetUnit, event.auraInstanceID, event)
        end
    elseif event:IsA(DoTTickEvent) then
        if event.causeEventID then
            local parent = self.byID[event.causeEventID]
            if parent and parent.tickEventIDs then
                parent.tickEventIDs[#parent.tickEventIDs + 1] = id
            end
        end
        self.lastAllocationCache[event.actorKey] = nil
    elseif event:IsA(DamageEvent) then
        self.lastAllocationCache[event.actorKey] = nil
    elseif event:IsA(AuraEvent) then
        if event.spellName and not event.isHarmful then
            local byActor = self.activeBuffs[event.actorKey]
            if not byActor then
                byActor = {}
                self.activeBuffs[event.actorKey] = byActor
            end
            byActor[event.spellName] = event
        end
        if event.auraInstanceID then
            self:IndexAura(event.actorUnit, event.auraInstanceID, event)
        end
    end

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

    -- Carry over pre-pull placed traps, fresh opening DoTs (<= 2.0s), and in-flight pre-pull casts (<= 2.4s)
    local carryEvents = {}
    local playerDots = self.activeDots["player"]
    if playerDots then
        for _, byTarget in pairs(playerDots) do
            for _, dotEv in pairs(byTarget) do
                if dotEv:IsAlive(t) and (dotEv.isTrap or (t - (dotEv.appliedAt or 0)) <= 2.0) then
                    carryEvents[#carryEvents + 1] = dotEv
                end
            end
        end
    end
    local playerCasts = self.pendingCasts["player"]
    if playerCasts then
        for i = 1, #playerCasts do
            local castEv = playerCasts[i]
            if not castEv.isNextMelee and castEv:IsPendingImpact(t) then
                carryEvents[#carryEvents + 1] = castEv
            end
        end
    end

    self:ClearAll()
    self.inFight = true
    self.startTime = t
    self.endTime = t
    self.enemyName = ns.SafeString(enemyName)
    self.lastTargetType = ns.SafeString(targetType)

    for i = 1, #carryEvents do
        local ev = carryEvents[i]
        ev.auraInstanceID = nil
        self:Record(ev)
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

    -- Close any open group channel windows at combat end
    for actorKey, ch in pairs(self.activeChannels) do
        if actorKey ~= "player" and ch and ch.StopChannel then
            ch:StopChannel(t)
        end
    end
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
                table.remove(q, i)
                if signal.isMiss and ev.linkedDotEvent then
                    self:CancelLinkedDot(ev, signal.timestamp)
                end
                local via = strictSchoolOnly and (ev.isPet and "pet_ability" or "cast_school")
                    or (ev.isPet and "pet_ability" or "cast")
                local impactEv = ev:SpawnImpactEvent(signal, via)
                self:Record(impactEv)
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
        chan.phaseLocked = true
        chan.nextTickAt = now + (chan.period or 1.0)
        chan.tickCount = (chan.tickCount or 0) + 1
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
        local wasLocked = dotEv.phaseLocked
        dotEv.phaseLocked = true
        dotEv.nextTickAt = now + (dotEv.period or 3.0)
        if dotEv.isTrap and not wasLocked then
            dotEv.expiresAt = now + 22
        end
        dotEv.tickCount = (dotEv.tickCount or 0) + 1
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
            timestamp    = now,
            actorKey     = actorKey,
            actorUnit    = spec.actorUnit or "player",
            ownerUnit    = spec.ownerUnit or "player",
            targetUnit   = spec.targetUnit,
            targetName   = spec.targetName,
            targetType   = spec.targetType or self.lastTargetType,
            spellID      = spec.spellID,
            spellName    = clean,
            icon         = spec.icon,
            school       = spec.school or meta.school,
            meta         = meta,
            isChannel    = true,
            expiresAt    = spec.expiresAt,
            causeEventID = spec.causeEventID,
        })
        self:Record(chanEv)
        return chanEv
    end

    local isTrap = (meta.isTrap == true)
    local isAoE = (meta.isAoE == true)
    local targetKey = (isTrap or isAoE) and "_aoe" or (ns.SafeString(spec.targetName) or "_default")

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
            existing:RefreshApplication(now, meta, spec.icon, spec.phaseLocked)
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
        phaseLocked  = spec.phaseLocked,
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
    local ch = self.activeChannels[actorKey]
    if not ch then return nil end
    if ch.Stop then
        ch:Stop(now, false)
    elseif ch.StopChannel then
        ch:StopChannel(now)
        self.activeChannels[actorKey] = nil
    end
    return ch
end

function CombatLedger:MatchFreshMissedDot(actorKey, signal)
    local byActor = self.activeDots[actorKey]
    if not byActor then return nil end
    local now = signal.timestamp
    local bestDot, bestSpell, bestTargetKey, bestAge = nil, nil, nil, math.huge

    for spellName, byTarget in pairs(byActor) do
        for tk, dotEv in pairs(byTarget) do
            local age = dotEv:ScoreInitialMiss(signal, signal.targetKey, now)
            if age and age < bestAge then
                bestDot = dotEv
                bestSpell = spellName
                bestTargetKey = tk
                bestAge = age
            end
        end
    end

    if bestDot then
        if bestSpell and bestTargetKey and byActor[bestSpell] then
            byActor[bestSpell][bestTargetKey] = nil
        end
        if self.pendingTargetDot == bestDot then
            self.pendingTargetDot = nil
        end
        local missEv = bestDot:SpawnInitialMissEvent(signal, now)
        self:Record(missEv)
        return missEv
    end
    return nil
end

function CombatLedger:MatchDueDotOrChannel(actorKey, signal, schoolOverride)
    local mask = schoolOverride or signal.schoolMask
    if not mask then return nil end
    local now = signal.timestamp
    local bestDot = nil
    local bestScore = 9999

    local chan = self.activeChannels[actorKey]
    if chan and chan:IsA(DoTEvent) then
        if not chan:IsAlive(now) then
            self.activeChannels[actorKey] = nil
        else
            local cScore = chan:ScoreDueTick(mask, signal.targetName, now)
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
                    local score = dotEv:ScoreDueTick(mask, signal.targetName, now)
                    if score and score < bestScore then
                        bestScore = score
                        bestDot = dotEv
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
        -- Link just-cast self-buff cooldown (`Rapid Fire`, `Slice and Dice`, `Aspect of ...`) to its secret auraInstanceID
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

-- Enriches a recently-added secret AuraEvent when an unambiguous signal (e.g. HASTE_DELTA) identifies it mid-combat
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

    if ev:IsA(DoTEvent) then
        ev:Stop(now, true)
        local byActor = self.activeDots[ev.actorKey]
        local byTarget = byActor and ev.spellName and byActor[ev.spellName]
        if byTarget and byTarget[ev.targetKey] == ev then
            byTarget[ev.targetKey] = nil
        end
        return ev
    end

    if ev:IsA(AuraEvent) then
        ev:UnbindInstanceID(auraInstanceID)
        if next(ev.instanceIDs) == nil then
            ev:CloseInterval(now)
        end
        return ev
    end
    return nil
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
    for i = 1, #self.events do
        local ev = self.events[i]
        if ev.actorKey == actorKey and ev:IsA(ProcEvent) and ev.spellName == procName then
            return true
        end
    end
    return false
end

function CombatLedger:ReconcileActorPostCombatAuras(actorKey, unit, scannedAuras, sawSecret, preCombatBuffNames, stopT)
    local endT = stopT or self.endTime or GetTime()
    local startFloor = (self.startTime > 0) and self.startTime or endT
    self.needsAuraReconcile[actorKey] = (sawSecret == true)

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

        -- 1. Recover any KNOWN_PROC_AURAS that were hidden behind secret aura names mid-combat
        if SpellCatalog.KNOWN_PROC_AURAS[name] and (not resolvedMap[name]) and (not self:HasRecordedProcForActor(actorKey, name)) then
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

        -- 2. Reconcile offensive buff intervals & tooltip effects
        if a.effects then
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
                    local startT
                    local addedAt = buffEv.addedAt or (secretEv and secretEv.addedAt)
                    if addedAt then
                        startT = math.max(startFloor, math.min(endT, addedAt))
                    elseif a.auraExpiration and a.auraDuration and a.auraDuration > 0 and a.auraExpiration > 0 then
                        startT = math.max(startFloor - 1.0, a.auraExpiration - a.auraDuration)
                    else
                        local dur = (actorKey == "player") and a.effects.duration or nil
                        startT = dur and math.max(startFloor, endT - dur) or (startFloor - 1.0)
                    end
                    local stopVal = (buffEv.removedAt and buffEv.removedAt > startT) and math.min(endT, buffEv.removedAt) or endT
                    if startT < stopVal then
                        buffEv.intervals[1] = { start = startT, stop = stopVal }
                    end
                else
                    local lastIv = buffEv.intervals[#buffEv.intervals]
                    if lastIv and (buffEv.hasOpenAtEnd or buffEv.openIdx ~= nil or (lastIv.stop and lastIv.stop > endT - 0.5)) then
                        lastIv.stop = endT
                    end
                end
            else
                local startT
                if secretEv and secretEv.addedAt then
                    startT = math.max(startFloor, math.min(endT, secretEv.addedAt))
                elseif secretEv and #secretEv.refreshes > 0 then
                    startT = startFloor - 1.0
                elseif a.auraExpiration and a.auraDuration and a.auraDuration > 0 and a.auraExpiration > 0 then
                    startT = math.max(startFloor - 1.0, a.auraExpiration - a.auraDuration)
                else
                    local dur = (actorKey == "player") and a.effects.duration or nil
                    startT = dur and math.max(startFloor, endT - dur) or (startFloor - 1.0)
                end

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
function CombatLedger:GetDamageEvents(actorKey)
    local out = {}
    for i = 1, #self.events do
        local ev = self.events[i]
        if ev.actorKey == actorKey and ev:IsA(DamageEvent) then
            out[#out + 1] = ev
        end
    end
    return out
end

function CombatLedger:GetMissEvents(actorKey)
    local out = {}
    for i = 1, #self.events do
        local ev = self.events[i]
        if ev.actorKey == actorKey and ev:IsA(MissEvent) then
            out[#out + 1] = ev
        end
    end
    return out
end

function CombatLedger:GetMissCount(actorKey)
    local n = 0
    for i = 1, #self.events do
        local ev = self.events[i]
        if ev.actorKey == actorKey and ev:IsA(MissEvent) then
            n = n + 1
        end
    end
    return n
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
    table.sort(list, function(a, b)
        if a.count ~= b.count then
            return a.count > b.count
        end
        return (a.name or "") < (b.name or "")
    end)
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
            -- Synthesize a single unmapped DamageEvent so buff contribution math remains 100% OOP!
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

--------------------------------------------------------------------------------
-- Shared Timeline Builders (Local Exact Hits & Group Cast-Profile Reconstruction)
--------------------------------------------------------------------------------
function CombatLedger.BuildBuffAndProcTracksFromData(buffMap, buffEntries, procEvents, procEntries, t0, t1, duration)
    local buffEstByName = {}
    for i = 1, #(buffEntries or {}) do
        local be = buffEntries[i]
        buffEstByName[be.name] = be.total or 0
    end

    local buffTracks = {}
    if buffMap then
        for _, auraEv in pairs(buffMap) do
            local bName = auraEv.spellName or auraEv.name
            local intervals = {}
            for i = 1, #(auraEv.intervals or {}) do
                local iv = auraEv.intervals[i]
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
            if bName and #intervals > 0 then
                buffTracks[#buffTracks + 1] = {
                    name      = bName,
                    icon      = ns.SafeNumber(auraEv.icon) or ns.SafeString(auraEv.icon),
                    estTotal  = buffEstByName[bName] or 0,
                    intervals = intervals,
                }
            end
        end
    elseif buffEntries then
        for i = 1, #buffEntries do
            local be = buffEntries[i]
            buffTracks[#buffTracks + 1] = {
                name      = be.name,
                icon      = ns.SafeNumber(be.icon) or ns.SafeString(be.icon),
                estTotal  = be.total or 0,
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
    for i = 1, #(procEvents or {}) do
        local pe = procEvents[i]
        local pName = pe.spellName or pe.name
        local pTime = pe.timestamp or pe.time or t0
        if pName then
            local list = procPointsByName[pName]
            if not list then
                list = {}
                procPointsByName[pName] = list
            end
            list[#list + 1] = Clamp(pTime - t0, 0, duration)
        end
    end

    local procTracks = {}
    for i = 1, #(procEntries or {}) do
        local pe = procEntries[i]
        local pts = procPointsByName[pe.name] or {}
        table.sort(pts)
        procTracks[#procTracks + 1] = {
            name   = pe.name,
            icon   = ns.SafeNumber(pe.icon) or ns.SafeString(pe.icon),
            count  = pe.count or #pts,
            points = pts,
        }
    end

    return buffTracks, procTracks
end

local function SortTimelineHits(a, b)
    if a.t ~= b.t then
        return a.t < b.t
    end
    return (not a.isMiss) and (b.isMiss == true)
end

function CombatLedger:BuildLocalTimelineSnapshot(damageEntries, grandTotal, procEntries, buffEntries)
    local t0 = self.startTime or 0
    local t1 = self.endTime or t0
    if t1 <= t0 then
        local maxT = t0 + 1.0
        for i = 1, #self.events do
            local ev = self.events[i]
            if ev.actorKey == "player" and (ev:IsA(DamageEvent) or ev:IsA(MissEvent)) then
                if ev.timestamp and ev.timestamp > maxT then
                    maxT = ev.timestamp
                end
            end
        end
        t1 = maxT
    end
    local duration = math.max(1.0, t1 - t0)

    local allocatedEvents = self:AllocateDamageTotals("player", damageEntries or {})
    local hitsBySpell = {}
    for i = 1, #allocatedEvents do
        local ev = allocatedEvents[i]
        local canon = ev.canonicalName or "Melee"
        local list = hitsBySpell[canon]
        if not list then
            list = {}
            hitsBySpell[canon] = list
        end
        list[#list + 1] = ev:ToTimelineHit(t0, duration)
    end

    local filterPets = ns.db and ns.db.filterPetHits == true
    local missesByCanon = {}
    local missMetaByCanon = {}
    local missEvents = self:GetMissEvents("player")
    for i = 1, #missEvents do
        local ev = missEvents[i]
        if not (filterPets and ev.isPet) then
            local canon = ev.canonicalName or "Melee"
            local list = missesByCanon[canon]
            if not list then
                list = {}
                missesByCanon[canon] = list
                missMetaByCanon[canon] = {
                    displayName = ev.spellName or canon,
                    icon        = ev.icon,
                    school      = ev.school or 1,
                }
            else
                local meta = missMetaByCanon[canon]
                if not meta.icon and ev.icon then
                    meta.icon = ev.icon
                end
                if (meta.school or 1) <= 1 and (ev.school or 1) > 1 then
                    meta.school = ev.school
                end
            end
            list[#list + 1] = ev:ToTimelineHit(t0, duration)
        end
    end

    local damageTracks = {}
    local consumedHitCanons = {}
    for i = 1, #(damageEntries or {}) do
        local e = damageEntries[i]
        local canon = CanonicalSpellName(e.name)
        local hits = {}
        if not consumedHitCanons[canon] and (hitsBySpell[canon] or missesByCanon[canon]) then
            consumedHitCanons[canon] = true
            local dmgList = hitsBySpell[canon]
            local missList = missesByCanon[canon]
            if dmgList then
                for j = 1, #dmgList do hits[#hits + 1] = dmgList[j] end
            end
            if missList then
                for j = 1, #missList do hits[#hits + 1] = missList[j] end
            end
            table.sort(hits, SortTimelineHits)
        end
        damageTracks[#damageTracks + 1] = {
            name   = e.name,
            icon   = e.icon,
            total  = e.total or 0,
            school = e.school or 1,
            hits   = hits,
        }
    end

    -- Include 0-damage rows for abilities whose casts all missed/dodged/resisted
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
                name   = meta.displayName or canon,
                icon   = icon,
                total  = 0,
                school = meta.school or 1,
                hits   = mHits,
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

    local _, _, procEvents = self:GetProcSummary("player")
    local buffTracks, procTracks = CombatLedger.BuildBuffAndProcTracksFromData(
        self:GetBuffMap("player"),
        buffEntries,
        procEvents,
        procEntries,
        t0,
        t1,
        duration
    )

    return {
        duration     = duration,
        grandTotal   = grandTotal or 0,
        damageTracks = damageTracks,
        buffTracks   = buffTracks,
        procTracks   = procTracks,
    }
end

--------------------------------------------------------------------------------
-- Group Actor Cast-Profile & Cadence Timeline Reconstruction (from Ledger CastEvents!)
--------------------------------------------------------------------------------
local function DistributeTimestampsByWeight(timestamps, buckets)
    local nEvents = #timestamps
    local nBuckets = #buckets
    if nEvents == 0 or nBuckets == 0 then return end
    if nBuckets == 1 then
        local out = buckets[1].assigned
        for i = 1, nEvents do
            out[#out + 1] = timestamps[i]
        end
        return
    end

    local quotas = {}
    local totalWeight = 0
    for j = 1, nBuckets do
        totalWeight = totalWeight + math.max(0.01, buckets[j].weight or 1)
    end

    local allocated = 0
    local remainders = {}
    for j = 1, nBuckets do
        local exact = nEvents * (math.max(0.01, buckets[j].weight or 1) / totalWeight)
        local base = (nEvents >= nBuckets) and math.max(1, math.floor(exact)) or math.floor(exact)
        if buckets[j].maxQuota and base > buckets[j].maxQuota then
            base = buckets[j].maxQuota
        end
        quotas[j] = base
        allocated = allocated + base
        remainders[j] = { idx = j, rem = exact - math.floor(exact) }
    end

    while allocated > nEvents do
        local trimIdx, bestQ = nil, 1
        for j = nBuckets, 1, -1 do
            if quotas[j] > bestQ then
                bestQ = quotas[j]
                trimIdx = j
            end
        end
        if not trimIdx then break end
        quotas[trimIdx] = quotas[trimIdx] - 1
        allocated = allocated - 1
    end

    table.sort(remainders, function(a, b) return a.rem > b.rem end)
    local rCursor = 1
    while allocated < nEvents do
        local placed = false
        for k = 1, nBuckets do
            local slot = remainders[((rCursor + k - 2) % nBuckets) + 1].idx
            if not buckets[slot].maxQuota or quotas[slot] < buckets[slot].maxQuota then
                quotas[slot] = quotas[slot] + 1
                allocated = allocated + 1
                rCursor = ((rCursor + k - 1) % nBuckets) + 1
                placed = true
                break
            end
        end
        if not placed then
            quotas[1] = quotas[1] + 1
            allocated = allocated + 1
        end
    end

    local accum = {}
    local counts = {}
    for j = 1, nBuckets do
        accum[j] = 0
        counts[j] = 0
    end

    for i = 1, nEvents do
        local bestJ, bestScore = nil, -1
        for j = 1, nBuckets do
            if counts[j] < quotas[j] then
                accum[j] = accum[j] + quotas[j]
                if accum[j] > bestScore then
                    bestScore = accum[j]
                    bestJ = j
                end
            end
        end
        if not bestJ then bestJ = 1 end
        accum[bestJ] = accum[bestJ] - nEvents
        counts[bestJ] = counts[bestJ] + 1
        local out = buckets[bestJ].assigned
        out[#out + 1] = timestamps[i]
    end
end

local function BuildHitsFromCastTimes(castTimes, totalDmg, t0, t1, dur, isDot, dotPeriod, dotDuration, hasDirectHit)
    local hits = {}
    if not castTimes or #castTimes == 0 then return hits end
    table.sort(castTimes)

    if not isDot then
        local perHit = math.floor(((totalDmg or 0) / #castTimes) + 0.5)
        for i = 1, #castTimes do
            hits[#hits + 1] = {
                t      = Clamp((castTimes[i] or t0) - t0, 0, dur),
                damage = perHit,
                isCrit = false,
            }
        end
        return hits
    end

    local period = math.max(0.5, dotPeriod or 3.0)
    local maxDur = math.max(period, dotDuration or 15.0)
    local rawPoints = {}
    for i = 1, #castTimes do
        local ct = castTimes[i] or t0
        local nextCast = castTimes[i + 1]
        local winEnd = math.min(t1, ct + maxDur)
        if nextCast and nextCast < winEnd then
            winEnd = nextCast
        end
        if hasDirectHit then
            rawPoints[#rawPoints + 1] = { t = Clamp(ct - t0, 0, dur), isEstimated = nil }
        end
        local tickT = ct + period
        local addedTick = false
        while tickT <= (winEnd + 0.15) and #rawPoints < 180 do
            rawPoints[#rawPoints + 1] = { t = Clamp(tickT - t0, 0, dur), isEstimated = true }
            addedTick = true
            tickT = tickT + period
        end
        if not hasDirectHit and not addedTick and #rawPoints < 180 then
            rawPoints[#rawPoints + 1] = {
                t = Clamp((math.min(t1, ct + math.min(period, math.max(0.35, t1 - ct)))) - t0, 0, dur),
                isEstimated = true,
            }
        end
    end

    if #rawPoints == 0 then return hits end
    local perTick = math.floor(((totalDmg or 0) / #rawPoints) + 0.5)
    for i = 1, #rawPoints do
        hits[#hits + 1] = {
            t           = rawPoints[i].t,
            damage      = perTick,
            isCrit      = false,
            isEstimated = rawPoints[i].isEstimated,
        }
    end
    table.sort(hits, function(a, b) return a.t < b.t end)
    return hits
end

local function BuildHitsFromChannels(intervals, totalDmg, t0, t1, dur, periodSec)
    local hits = {}
    if not intervals or #intervals == 0 then return hits end
    local period = math.max(0.5, periodSec or 1.0)
    local pts = {}
    for i = 1, #intervals do
        local iv = intervals[i]
        local s = math.max(t0, iv.start or t0)
        local e = math.min(t1, iv.stop or t1)
        if e < s then e = s end
        local tickT = s + period
        local emitted = false
        while tickT <= (e + 0.20) and #pts < 180 do
            pts[#pts + 1] = Clamp(tickT - t0, 0, dur)
            emitted = true
            tickT = tickT + period
        end
        if not emitted and #pts < 180 then
            pts[#pts + 1] = Clamp(math.min(e, s + 0.45) - t0, 0, dur)
        end
    end
    if #pts == 0 then return hits end
    table.sort(pts)
    local perTick = math.floor(((totalDmg or 0) / #pts) + 0.5)
    for i = 1, #pts do
        hits[#hits + 1] = {
            t      = pts[i],
            damage = perTick,
            isCrit = false,
        }
    end
    return hits
end

local function BuildEstimatedCadenceHits(totalDmg, activeStart, activeEnd, dur, stepSec, maxCount, phaseShift)
    local hits = {}
    if (totalDmg or 0) <= 0 then return hits end
    local step = math.max(0.6, stepSec or 2.5)
    local span = math.max(0.2, activeEnd - activeStart)
    local rawCount = math.max(1, math.floor((span / step) + 0.85))
    local count = Clamp(maxCount and math.min(rawCount, maxCount) or rawCount, 1, 120)

    if count == 1 then
        local mid = Clamp(activeStart + span * Clamp(0.35 + (phaseShift or 0), 0.15, 0.85), 0.1, dur)
        hits[1] = { t = mid, damage = math.floor(totalDmg + 0.5), isCrit = false, isEstimated = true }
        return hits
    end

    local effStep = (count > 1) and math.min(step, span / math.max(1, count - 0.35)) or step
    local startT = Clamp(activeStart + math.min(effStep * 0.65, (phaseShift or 0) * effStep), 0.05, math.max(0.05, activeEnd - 0.05))
    local perHit = math.floor((totalDmg / count) + 0.5)
    for k = 0, count - 1 do
        local pt = startT + k * effStep
        if pt > (activeEnd + 0.05) then break end
        hits[#hits + 1] = {
            t           = Clamp(pt, 0, dur),
            damage      = perHit,
            isCrit      = false,
            isEstimated = true,
        }
    end
    if #hits == 0 then
        hits[1] = { t = Clamp(activeStart, 0, dur), damage = math.floor(totalDmg + 0.5), isCrit = false, isEstimated = true }
    end
    return hits
end

function CombatLedger.BuildGroupTimelineFromEvents(spec)
    local dur = math.max(1.0, spec.duration or 1.0)
    local t0 = spec.t0 or 0
    local t1 = (spec.t1 and spec.t1 > t0) and spec.t1 or (t0 + dur)
    local spells = spec.spells or {}
    local actorState = spec.actorState
    local canEstimate = (actorState ~= nil) or (spec.allowCadenceEstimate == true)

    local directCastsByCanon = {}
    local pendingCastTime = {}
    local pendingInstants = {}
    local pendingPetTimes = {}
    local channelsByCanon = {}
    local pendingChannels = {}
    local minObsRel, maxObsRel = math.huge, -1

    local function noteObserved(absT)
        if not absT then return end
        local rel = Clamp(absT - t0, 0, dur)
        if rel < minObsRel then minObsRel = rel end
        if rel > maxObsRel then maxObsRel = rel end
    end

    local function pushDirect(canon, absT)
        local list = directCastsByCanon[canon]
        if not list then
            list = {}
            directCastsByCanon[canon] = list
        end
        local prev = list[#list]
        if prev and math.abs(absT - prev) < 0.12 then
            return
        end
        list[#list + 1] = absT
        noteObserved(absT)
    end

    for i = 1, #(spec.castEvents or {}) do
        local ev = spec.castEvents[i]
        noteObserved(ev.timestamp)
        ev:TryUnlockSpellIdentity()

        if ev.isChannel then
            if ev.channelStopAt then noteObserved(ev.channelStopAt) end
            if not ev.isNonDamaging then
                local iv = { start = ev.timestamp or t0, stop = ev.channelStopAt or t1 }
                if ev.canonicalName then
                    channelsByCanon[ev.canonicalName] = channelsByCanon[ev.canonicalName] or {}
                    channelsByCanon[ev.canonicalName][#channelsByCanon[ev.canonicalName] + 1] = iv
                else
                    pendingChannels[#pendingChannels + 1] = iv
                end
            end
        elseif ev.isPet then
            if ev.canonicalName then
                if not ev.isNonDamaging then
                    pushDirect(ev.canonicalName, ev.timestamp)
                end
            else
                pendingPetTimes[#pendingPetTimes + 1] = ev.timestamp
            end
        elseif ev.canonicalName then
            if not ev.isNonDamaging then
                pushDirect(ev.canonicalName, ev.timestamp)
            end
        else
            if (ev.castDuration or 0) >= 0.30 then
                pendingCastTime[#pendingCastTime + 1] = ev
            else
                pendingInstants[#pendingInstants + 1] = ev
            end
        end
    end

    for i = 1, #(spec.procEvents or {}) do
        noteObserved(spec.procEvents[i].timestamp)
    end

    local canonTotals = {}
    for i = 1, #spells do
        local sp = spells[i]
        local c = CanonicalSpellName(sp.name)
        canonTotals[c] = (canonTotals[c] or 0) + (sp.total or 0)
    end

    local hitsByCanon = {}
    local seenCanon = {}
    local unmatchedChannels = {}
    local unmatchedPets = {}
    local unmatchedCastTime = {}
    local unmatchedInstants = {}
    local cadenceFallbacks = {}

    for idx = 1, #spells do
        local sp = spells[idx]
        local canon = CanonicalSpellName(sp.name)
        local cTotal = canonTotals[canon] or sp.total or 0
        if not seenCanon[canon] and cTotal > 0 then
            seenCanon[canon] = true
            local meta = SpellCatalog:GetTimelineMeta(sp.name)
            local isChannel = (meta and meta.isChannel) == true
            local isDot = (meta and meta.isDot) == true or (sp.isDot == true and not isChannel)
            local dotPeriod = (meta and meta.period) or 3.0
            local dotDuration = (meta and meta.duration) or 15.0
            local hasDirectHit = (meta and meta.hasDirectHit) == true
            local isPassive = (meta and meta.isPassive) == true
            local isMeleeAuto = (canon == "Melee" or canon == "Main Hand" or canon == "Off Hand")
            local isRangedAuto = (SpellCatalog.RANGED_AUTO[canon] == true) or canon == "Auto Shot" or canon == "Shoot"
            local isPetAuto = (canon == "Pet" or canon == "Pet: Attack")
            local isPetAbility = (not isPetAuto) and ((sp.isPet == true) or (canon:find("^Pet: ") ~= nil))
            local _, _, _, castTimeMS = ns.GetSpellInfoSafe(sp.name)
            local baseCastSec = (castTimeMS and castTimeMS > 0) and (castTimeMS / 1000.0) or 0

            local info = {
                canon         = canon,
                name          = sp.name,
                total         = cTotal,
                order         = idx,
                isChannel     = isChannel,
                isDot         = isDot,
                dotPeriod     = dotPeriod,
                dotDuration   = dotDuration,
                hasDirectHit  = hasDirectHit,
                isPassive     = isPassive,
                isMeleeAuto   = isMeleeAuto,
                isRangedAuto  = isRangedAuto,
                isPetAuto     = isPetAuto,
                isPetAbility  = isPetAbility,
                baseCastSec   = baseCastSec,
                channelPeriod = (meta and meta.period) or 1.0,
                assigned      = {},
            }

            if channelsByCanon[canon] and #channelsByCanon[canon] > 0 then
                hitsByCanon[canon] = BuildHitsFromChannels(channelsByCanon[canon], cTotal, t0, t1, dur, info.channelPeriod)
            elseif directCastsByCanon[canon] and #directCastsByCanon[canon] > 0 then
                hitsByCanon[canon] = BuildHitsFromCastTimes(
                    directCastsByCanon[canon], cTotal, t0, t1, dur, isDot, dotPeriod, dotDuration, hasDirectHit
                )
            elseif isMeleeAuto or isRangedAuto or isPetAuto or isPassive then
                cadenceFallbacks[#cadenceFallbacks + 1] = info
            elseif isChannel then
                unmatchedChannels[#unmatchedChannels + 1] = info
            elseif isPetAbility then
                info.weight = cTotal
                unmatchedPets[#unmatchedPets + 1] = info
            elseif baseCastSec >= 0.50 then
                if isDot then
                    info.maxQuota = math.max(1, math.ceil(dur / math.max(4.0, dotDuration * 0.75)))
                end
                info.weight = isDot and (cTotal * 0.45) or cTotal
                unmatchedCastTime[#unmatchedCastTime + 1] = info
            else
                if isDot then
                    info.maxQuota = math.max(1, math.ceil(dur / math.max(4.0, dotDuration * 0.75)))
                end
                info.weight = isDot and (cTotal * 0.40) or cTotal
                unmatchedInstants[#unmatchedInstants + 1] = info
            end
        end
    end

    if #unmatchedChannels > 0 and #pendingChannels > 0 then
        for i = 1, #unmatchedChannels do
            unmatchedChannels[i].weight = unmatchedChannels[i].total
        end
        DistributeTimestampsByWeight(pendingChannels, unmatchedChannels)
        for i = 1, #unmatchedChannels do
            local info = unmatchedChannels[i]
            if #info.assigned > 0 then
                hitsByCanon[info.canon] = BuildHitsFromChannels(info.assigned, info.total, t0, t1, dur, info.channelPeriod)
            else
                cadenceFallbacks[#cadenceFallbacks + 1] = info
            end
        end
    else
        for i = 1, #unmatchedChannels do
            cadenceFallbacks[#cadenceFallbacks + 1] = unmatchedChannels[i]
        end
    end

    if #unmatchedPets > 0 and #pendingPetTimes > 0 then
        DistributeTimestampsByWeight(pendingPetTimes, unmatchedPets)
        for i = 1, #unmatchedPets do
            local info = unmatchedPets[i]
            if #info.assigned > 0 then
                hitsByCanon[info.canon] = BuildHitsFromCastTimes(info.assigned, info.total, t0, t1, dur, false)
            else
                cadenceFallbacks[#cadenceFallbacks + 1] = info
            end
        end
    else
        for i = 1, #unmatchedPets do
            cadenceFallbacks[#cadenceFallbacks + 1] = unmatchedPets[i]
        end
    end

    if #unmatchedCastTime > 0 and #pendingCastTime > 0 then
        if #unmatchedCastTime == 1 then
            local only = unmatchedCastTime[1]
            for i = 1, #pendingCastTime do
                only.assigned[#only.assigned + 1] = pendingCastTime[i].timestamp
            end
        else
            local minBase, maxBase = math.huge, 0
            local weightedBase, wSum = 0, 0
            for i = 1, #unmatchedCastTime do
                local info = unmatchedCastTime[i]
                if info.baseCastSec < minBase then minBase = info.baseCastSec end
                if info.baseCastSec > maxBase then maxBase = info.baseCastSec end
                weightedBase = weightedBase + info.baseCastSec * info.weight
                wSum = wSum + info.weight
            end

            if (maxBase - minBase) >= 0.30 and wSum > 0 then
                local avgObs = 0
                for i = 1, #pendingCastTime do
                    avgObs = avgObs + (pendingCastTime[i].castDuration or 1.5)
                end
                avgObs = avgObs / #pendingCastTime
                local hasteMult = Clamp(avgObs / math.max(0.5, weightedBase / wSum), 0.55, 1.15)

                local idxPool = {}
                for i = 1, #pendingCastTime do idxPool[i] = i end
                DistributeTimestampsByWeight(idxPool, unmatchedCastTime)
                local targetCount = {}
                for j = 1, #unmatchedCastTime do
                    targetCount[j] = #unmatchedCastTime[j].assigned
                    wipe(unmatchedCastTime[j].assigned)
                end

                local order = {}
                for j = 1, #unmatchedCastTime do order[j] = j end
                table.sort(order, function(a, b) return targetCount[a] < targetCount[b] end)

                local claimed = {}
                for _, j in ipairs(order) do
                    local info = unmatchedCastTime[j]
                    local expectedDur = info.baseCastSec * hasteMult
                    local candidates = {}
                    for i = 1, #pendingCastTime do
                        if not claimed[i] then
                            candidates[#candidates + 1] = {
                                idx  = i,
                                diff = math.abs((pendingCastTime[i].castDuration or expectedDur) - expectedDur),
                            }
                        end
                    end
                    table.sort(candidates, function(a, b)
                        if math.abs(a.diff - b.diff) > 0.04 then return a.diff < b.diff end
                        return a.idx < b.idx
                    end)
                    local take = math.min(targetCount[j], #candidates)
                    for k = 1, take do
                        local cIdx = candidates[k].idx
                        claimed[cIdx] = true
                        info.assigned[#info.assigned + 1] = pendingCastTime[cIdx].timestamp
                    end
                end
            else
                local times = {}
                for i = 1, #pendingCastTime do times[i] = pendingCastTime[i].timestamp end
                DistributeTimestampsByWeight(times, unmatchedCastTime)
            end
        end

        for i = 1, #unmatchedCastTime do
            local info = unmatchedCastTime[i]
            if #info.assigned > 0 then
                hitsByCanon[info.canon] = BuildHitsFromCastTimes(
                    info.assigned, info.total, t0, t1, dur, info.isDot, info.dotPeriod, info.dotDuration, info.hasDirectHit
                )
            else
                unmatchedInstants[#unmatchedInstants + 1] = info
            end
        end
    else
        for i = 1, #unmatchedCastTime do
            if #pendingInstants > 0 then
                unmatchedInstants[#unmatchedInstants + 1] = unmatchedCastTime[i]
            else
                cadenceFallbacks[#cadenceFallbacks + 1] = unmatchedCastTime[i]
            end
        end
    end

    if #unmatchedInstants > 0 and #pendingInstants > 0 then
        local nonBuffTimes = {}
        local allTimes = {}
        for i = 1, #pendingInstants do
            local ev = pendingInstants[i]
            allTimes[#allTimes + 1] = ev.timestamp
            if not ev.likelySelfBuff then
                nonBuffTimes[#nonBuffTimes + 1] = ev.timestamp
            end
        end
        local chosenPool = (#nonBuffTimes >= #unmatchedInstants) and nonBuffTimes or allTimes
        DistributeTimestampsByWeight(chosenPool, unmatchedInstants)
        for i = 1, #unmatchedInstants do
            local info = unmatchedInstants[i]
            if #info.assigned > 0 then
                hitsByCanon[info.canon] = BuildHitsFromCastTimes(
                    info.assigned, info.total, t0, t1, dur, info.isDot, info.dotPeriod, info.dotDuration, info.hasDirectHit
                )
            else
                cadenceFallbacks[#cadenceFallbacks + 1] = info
            end
        end
    else
        for i = 1, #unmatchedInstants do
            cadenceFallbacks[#cadenceFallbacks + 1] = unmatchedInstants[i]
        end
    end

    if canEstimate and #cadenceFallbacks > 0 then
        local activeStart, activeEnd
        if maxObsRel >= 0 and minObsRel < math.huge then
            activeStart = Clamp(math.min(minObsRel, 1.2), 0.15, math.max(0.15, dur - 0.4))
            activeEnd = Clamp(math.max(maxObsRel + 0.5, dur - 0.25), math.min(dur, activeStart + 0.35), dur)
        else
            activeStart = math.min(0.55, dur * 0.18)
            activeEnd = math.max(activeStart + 0.25, dur - 0.20)
        end

        local mh = (actorState and actorState.mainSpeed) or 2.2
        local oh = actorState and actorState.offSpeed or nil
        local rng = (actorState and actorState.rangedSpeed) or 2.6
        local petSpd = (actorState and actorState.petSpeed) or 2.0
        local safeActorTotal = math.max(1, spec.actorTotal or 1)

        for idx = 1, #cadenceFallbacks do
            local info = cadenceFallbacks[idx]
            local stepSec = 2.5
            local maxCount = nil
            local phaseShift = ((idx - 1) % 5) * 0.17

            if info.isMeleeAuto then
                if info.canon == "Off Hand" then
                    stepSec = Clamp(oh or 1.8, 0.9, 3.6)
                elseif oh and info.canon == "Melee" then
                    stepSec = Clamp(1.0 / ((1.0 / mh) + (1.0 / oh)), 0.75, 3.6)
                else
                    stepSec = Clamp(mh, 1.0, 3.8)
                end
            elseif info.isRangedAuto then
                stepSec = Clamp(rng, 1.2, 3.8)
            elseif info.isPetAuto then
                stepSec = Clamp(petSpd, 1.0, 3.2)
            elseif info.isDot then
                stepSec = Clamp(info.dotPeriod or 3.0, 1.0, 6.0)
            elseif info.isChannel then
                stepSec = Clamp(info.channelPeriod or 1.0, 0.8, 3.0)
                local share = Clamp((info.total / safeActorTotal) * 1.8, 0.15, 0.95)
                maxCount = math.max(2, math.floor(((activeEnd - activeStart) / stepSec) * share + 0.5))
            elseif info.isPassive then
                local isEverySwing = (info.canon == "Seal of Righteousness" or info.canon == "Flametongue Weapon")
                stepSec = isEverySwing and Clamp(mh, 1.3, 3.6) or Clamp(mh * 1.85, 2.4, 6.0)
                local share = Clamp((info.total / safeActorTotal) * 3.0, 0.20, 1.0)
                maxCount = math.max(1, math.floor(((activeEnd - activeStart) / stepSec) * share + 0.5))
            else
                stepSec = Clamp((info.baseCastSec >= 0.5) and (info.baseCastSec + 0.4) or 3.2, 1.8, 6.5)
                local share = Clamp((info.total / safeActorTotal) * 2.4, 0.18, 1.0)
                maxCount = math.max(1, math.floor(((activeEnd - activeStart) / stepSec) * share + 0.5))
            end

            hitsByCanon[info.canon] = BuildEstimatedCadenceHits(
                info.total, activeStart, activeEnd, dur, stepSec, maxCount, phaseShift
            )
        end
    end

    local damageTracks = {}
    local consumedCanon = {}
    for i = 1, #spells do
        local sp = spells[i]
        local canon = CanonicalSpellName(sp.name)
        local hits = {}
        if not consumedCanon[canon] and hitsByCanon[canon] then
            consumedCanon[canon] = true
            hits = hitsByCanon[canon]
        end
        damageTracks[#damageTracks + 1] = {
            name   = sp.name,
            icon   = sp.icon,
            total  = sp.total or 0,
            school = sp.school or 1,
            hits   = hits,
        }
    end

    local buffTracks, procTracks = CombatLedger.BuildBuffAndProcTracksFromData(
        spec.buffMap,
        spec.buffList,
        spec.procEvents,
        spec.procList,
        t0,
        t1,
        dur
    )

    return {
        actorName    = spec.actorName,
        limitedHits  = true,
        duration     = dur,
        grandTotal   = spec.actorTotal or 0,
        damageTracks = damageTracks,
        buffTracks   = buffTracks,
        procTracks   = procTracks,
    }
end

function CombatLedger:BuildGroupActorTimelineSnapshot(actorKey, actorName, actorState, duration, actorTotal, spells, procList, buffList, t0, t1)
    local castEvents = {}
    local procEvents = {}
    for i = 1, #self.events do
        local ev = self.events[i]
        if ev.actorKey == actorKey then
            if ev:IsA(CastEvent) then
                castEvents[#castEvents + 1] = ev
            elseif ev:IsA(ProcEvent) then
                procEvents[#procEvents + 1] = ev
            end
        end
    end

    return CombatLedger.BuildGroupTimelineFromEvents({
        actorName  = actorName,
        actorState = actorState,
        duration   = duration,
        actorTotal = actorTotal,
        spells     = spells,
        castEvents = castEvents,
        procEvents = procEvents,
        procList   = procList,
        buffMap    = self:GetBuffMap(actorKey),
        buffList   = buffList,
        t0         = t0 or self.startTime,
        t1         = t1 or self.endTime,
    })
end
