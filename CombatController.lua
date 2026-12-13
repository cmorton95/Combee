local ADDON, ns = ...

--------------------------------------------------------------------------------
-- CombatController — Central OOP Event Orchestrator & Pluggable Module Bus
--
-- Responsibilities:
--   1. Ingests WoW combat, spellcast, aura, and equipment events across a
--      unified `PlayerCombatState` + `ActorCombatState` pipeline.
--   2. Delegates UNIT_COMBAT attribution to `AttributionResolver` (`CausalSource`
--      chain) using a zero-allocation reusable `attribCtx` context.
--   3. Records all domain events into a single primary `CombatLedger`, enriches
--      persisted continuation history via `CombatHistory` before UI dispatch,
--      and projects timelines through `TimelineBuilder`.
--   4. Dispatches live `CombatEvent` objects (filtered by `eventKinds`) and
--      narrow lifecycle hooks outbound to registered feature modules.
--------------------------------------------------------------------------------

local CleanSpellName      = ns.CleanSpellName
local SafeRegister        = ns.SafeRegister
local SafeRegisterUnit    = ns.SafeRegisterUnit
local SpellCatalog        = ns.SpellCatalog

local CombatSignal        = ns.CombatSignal
local CastEvent           = ns.CastEvent
local MissEvent           = ns.MissEvent
local AuraEvent           = ns.AuraEvent
local ResourceEvent       = ns.ResourceEvent
local CombatLedger        = ns.CombatLedger
local ActorCombatState    = ns.ActorCombatState
local PlayerCombatState   = ns.PlayerCombatState
local NativeMeterBridge   = ns.NativeMeterBridge
local AttributionResolver = ns.AttributionResolver

--------------------------------------------------------------------------------
-- Secret-Safe Environmental Predicates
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

local function IsSameUnitSafe(u1, u2)
    if not UnitIsUnit or not u1 or not u2 then return false end
    local ok, same = pcall(UnitIsUnit, u1, u2)
    return ok and ns.SafeBool(same)
end

local function ShouldAcceptCombatUnit(unit)
    if not unit then return false, false end
    if unit == "target" or unit == "softenemy" then
        if ns.IsUnitLiveHostile("target") then
            return unit == "target", false
        end
        if ns.IsUnitLiveHostile("softenemy") then
            return unit == "softenemy", false
        end
        if ns.IsUnitHostile("target") then
            return unit == "target", false
        end
        return (unit == "softenemy" and ns.IsUnitHostile("softenemy")), false
    end
    if unit:find("^nameplate") then
        if not ns.IsUnitHostile(unit) then return false, false end
        if IsSameUnitSafe(unit, "target") then return false, false end
        if (not ns.IsUnitLiveHostile("target")) and IsSameUnitSafe(unit, "softenemy") then
            return false, false
        end
        return true, true
    end
    return false, false
end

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

--------------------------------------------------------------------------------
-- CombatController Class Definition
--------------------------------------------------------------------------------
local CombatControllerClass = ns.Class("CombatController")
ns.CombatControllerClass = CombatControllerClass

function CombatControllerClass:Init()
    self.ledger                      = CombatLedger:New()
    self.playerState                 = PlayerCombatState:New("player", "player")
    self.meterBridge                 = NativeMeterBridge
    self.attribution                 = AttributionResolver:New()

    -- Preallocated hot-path attribution context (reused in place on every UNIT_COMBAT)
    self.attribCtx = {
        controller  = self,
        ledger      = self.ledger,
        actorState  = self.playerState,
        meterBridge = self.meterBridge,
        isGrouped   = false,
        inCombat    = false,
    }

    -- Group ActorCombatState registry
    self.groupActors                 = {} -- [unitToken] = ActorCombatState
    self.guidToGroupUnit             = {} -- [guid] = unitToken
    self.shortNameToGroupUnit        = {} -- [shortName] = unitToken
    self.petUnitToOwnerUnit          = {} -- [petUnitToken] = ownerUnitToken
    self.groupTrackingActive         = false
    self.pendingPostCombatRosterSync = false

    -- Pluggable feature module bus
    self.modulesByKey                = {} -- [key] = spec
    self.moduleOrder                 = {} -- sorted array of specs

    -- Runtime lifecycle flags & WoW event listener frames
    self.inCombat                    = false
    self.nameplateFrames             = {} -- [nameplateUnitToken] = Frame
    self.eventsRegistered            = false
    self.skipFirstEnteringWorld      = false
    self.frames                      = {}
end

--------------------------------------------------------------------------------
-- Pluggable Module Registry & Outbound Event / Lifecycle Bus
--------------------------------------------------------------------------------
function CombatControllerClass:RegisterModule(spec)
    if type(spec) ~= "table" then return end
    if type(spec.eventKinds) == "table" and #spec.eventKinds > 0 then
        local kindSet = {}
        for i = 1, #spec.eventKinds do
            kindSet[spec.eventKinds[i]] = true
        end
        spec._eventKindSet = kindSet
    end
    ns.UpsertOrderedRegistry(self.modulesByKey, self.moduleOrder, spec)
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
    local evKind = combatEvent.kind
    local sharedFeedDesc = nil
    local computedFeedDesc = false

    for i = 1, #self.moduleOrder do
        local spec = self.moduleOrder[i]
        local kindSet = spec._eventKindSet
        if (not kindSet or (evKind and kindSet[evKind])) and self:IsModuleActive(spec) then
            local mod = spec.module
            if mod.OnCombatEvent then
                if not computedFeedDesc and spec.wantsFeedDesc then
                    sharedFeedDesc = combatEvent:DescribeFeed()
                    computedFeedDesc = true
                end
                mod:OnCombatEvent(combatEvent, self.ledger, sharedFeedDesc)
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
-- Combat State Predicates & Unified Actor Lookup
--------------------------------------------------------------------------------
function CombatControllerClass:IsInCombat()
    return self.inCombat
end

function CombatControllerClass:IsGroupTrackingActive()
    return self.groupTrackingActive == true
end

function CombatControllerClass:IsStrictlyInCombat()
    if IsOnTaxi() then return false end
    if self.inCombat or self.playerState.isAutoAttacking then return true end
    return ns.IsPlayerAffectingCombat()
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

function CombatControllerClass:ResolveActorForUnit(rawUnit)
    local unit = ns.SafeString(rawUnit)
    if not unit then return nil, false, nil end
    if unit == "player" then
        return self.playerState, false, "player"
    elseif unit == "pet" then
        return self.playerState, true, "pet"
    end
    local gst = self.groupActors[unit]
    if gst then
        return gst, false, unit
    end
    local ownerUnit = self.petUnitToOwnerUnit[unit]
    if ownerUnit and self.groupActors[ownerUnit] then
        return self.groupActors[ownerUnit], true, unit
    end
    return nil, false, unit
end

--------------------------------------------------------------------------------
-- Group Actor Roster Management
--------------------------------------------------------------------------------
function CombatControllerClass:SyncPartyHealRegistration()
    local pf = self.frames.partyHeal
    if not pf then return end
    pf:UnregisterAllEvents()
    if self.eventsRegistered and IsGrouped() and ns.db and ns.db.showHealing ~= false and ns.IsFeatureActive("feeds") then
        SafeRegister(pf, "UNIT_COMBAT")
    end
end

function CombatControllerClass:SyncGroupEventRegistration()
    self:SyncPartyHealRegistration()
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
                local gst = reused or ActorCombatState:New(guid or unit, unit)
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
                        gst:ScanHelpfulAurasBaseline(false)
                    elseif self.ledger.inFight then
                        self:ActivateLiveActorBuffs(gst, now, true)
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

function CombatControllerClass:ActivateLiveActorBuffs(actor, now, standingOnly)
    local liveBuffs = actor:ScanHelpfulAurasBaseline(standingOnly, actor.isLocal)
    for bName, b in pairs(liveBuffs) do
        local remDur = (b.auraExpiration and b.auraExpiration > now) and (b.auraExpiration - now) or b.auraDuration
        self.ledger:ActivateActorBuff({
            timestamp      = now,
            actorKey       = actor.actorKey,
            actorUnit      = actor.unit,
            actorGUID      = actor.guid,
            actorName      = actor.name,
            spellID        = b.spellID,
            spellName      = bName,
            icon           = b.icon,
            auraInstanceID = b.instanceID,
            auraDuration   = remDur,
            effects        = b.effects,
        })
    end
end

--------------------------------------------------------------------------------
-- Delegated UNIT_COMBAT Signal Attribution
--------------------------------------------------------------------------------
function CombatControllerClass:AttributeSignalToEvent(signal)
    local ctx = self.attribCtx
    ctx.isGrouped = IsGrouped()
    ctx.inCombat = self.inCombat
    return self.attribution:Resolve(signal, ctx)
end

function CombatControllerClass:ResolveFriendlyUnitByName(targetName)
    if not targetName then return nil end
    local wantShort = ns.ShortPlayerName(targetName) or targetName
    local myName = ns.SafeUnitName("player")
    if myName and (ns.ShortPlayerName(myName) or myName) == wantShort then
        return "player"
    end
    local petName = ns.SafeUnitName("pet")
    if petName and (ns.ShortPlayerName(petName) or petName) == wantShort then
        return "pet"
    end
    for i = 1, 4 do
        local pu = "party" .. i
        local pn = ns.SafeUnitName(pu)
        if pn and (ns.ShortPlayerName(pn) or pn) == wantShort then
            return pu
        end
        local ppu = "partypet" .. i
        local ppn = ns.SafeUnitName(ppu)
        if ppn and (ns.ShortPlayerName(ppn) or ppn) == wantShort then
            return ppu
        end
    end
    return nil
end

function CombatControllerClass:HandleFriendlyHealCombat(unitTarget, action, descriptor, amount, schoolMask)
    if not ns.db or ns.db.showHealing == false or not ns.IsFeatureActive("feeds") then return end
    local act = ns.SafeString(action)
    if act ~= "HEAL" then return end
    local unit = ns.SafeString(unitTarget)
    if not unit then return end
    local isValid = (unit == "player" or unit == "pet" or unit:find("^party") ~= nil or unit:find("^raid") ~= nil)
    if not isValid then return end
    if unit:find("^raid") then
        if IsSameUnitSafe(unit, "player") or IsSameUnitSafe(unit, "pet") then
            return
        end
    end

    local targetName = ns.SafeUnitName(unit)
    local signal = CombatSignal:New({
        timestamp  = GetTime(),
        unitTarget = unit,
        targetName = targetName,
        action     = "HEAL",
        descriptor = descriptor,
        amount     = amount,
        schoolMask = schoolMask,
    })

    local ctx = self.attribCtx
    ctx.isGrouped = IsGrouped()
    ctx.inCombat = self.inCombat
    local ev = self.attribution:ResolveHeal(signal, ctx)
    if not ev then return end

    if ns.IsDebug() then
        ns.Debug("UNIT_COMBAT HEAL u=%s target=%s src=%s via=%s crit=%s",
            unit, tostring(targetName), tostring(ev.spellName), tostring(ev.via), tostring(signal.isCrit))
    end
    self:DispatchEvent(ev)
end

function CombatControllerClass:HandleUnitCombat(unitTarget, action, descriptor, amount, schoolMask)
    local unit = ns.SafeString(unitTarget)
    local accepted, isOffTarget = ShouldAcceptCombatUnit(unit)
    if not accepted then return end
    if not self:IsMyActiveCombat() then
        if (not isOffTarget) and ns.IsDebug() then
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
    local targetType = (not isOffTarget) and ns.BuffImpact and ns.BuffImpact:GetCurrentTargetCreatureType() or nil
    if (not isOffTarget) or (not self.ledger.enemyName) then
        self.ledger:UpdateEnemyContext(targetName, targetType)
    end

    local signal = CombatSignal:New({
        timestamp   = GetTime(),
        unitTarget  = unit,
        isOffTarget = isOffTarget,
        targetName  = targetName,
        targetType  = targetType,
        action      = act,
        descriptor  = descriptor,
        amount      = amount,
        schoolMask  = schoolMask,
    })

    if act == "WOUND" and signal.schoolMask == 0 then
        if (not isOffTarget) and ns.IsDebug() then
            ns.Debug("UNIT_COMBAT WOUND (ignored school=0) desc=%s secretAmt=%s",
                signal.descriptor, tostring(signal.isSecretAmount))
        end
        return
    end

    local ev, viaReason = self:AttributeSignalToEvent(signal)
    if not ev then
        if (not isOffTarget) and viaReason ~= "next_melee_zero" and ns.IsDebug() then
            if signal.isMiss then
                ns.Debug("UNIT_COMBAT %s skipped (%s)", act, tostring(viaReason))
            else
                ns.Debug("UNIT_COMBAT WOUND skipped (%s) school=%s desc=%s %s",
                    tostring(viaReason), tostring(signal.schoolMask), signal.descriptor,
                    self.playerState:DebugMeleeSummary(signal.timestamp, self.attribCtx.isGrouped))
            end
        end
        return
    end

    if ns.IsDebug() then
        if ev:IsA(MissEvent) then
            ns.Debug("UNIT_COMBAT %s u=%s src=%s via=%s", act, tostring(unit), tostring(ev.spellName), tostring(ev.via))
        else
            ns.Debug("UNIT_COMBAT WOUND u=%s desc=%s school=%s secretAmt=%s src=%s via=%s dot=%s %s",
                tostring(unit),
                signal.descriptor,
                tostring(signal.schoolMask),
                tostring(signal.isSecretAmount),
                tostring(ev.spellName),
                tostring(ev.via),
                tostring(ev:IsPeriodic()),
                self.playerState:DebugMeleeSummary(signal.timestamp, self.attribCtx.isGrouped))
        end
    end

    self:DispatchEvent(ev)
end

--------------------------------------------------------------------------------
-- Unified Player & Group Cast / Channel Ingestion Pipeline
--------------------------------------------------------------------------------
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
    if ns.IsMountSpellSafe(sid) then return false end
    local harmful = ns.IsHarmfulSpellSafe(sid, name)
    if harmful == true then return true end
    if SpellCatalog:IsAoEDirectSpell(name) or SpellCatalog:GetKnownSchool(name) ~= nil then
        return true
    end
    if harmful == false then return false end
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

function CombatControllerClass:TryActivateSelfBuffFromCast(actor, sid, name, icon, now)
    if not ns.BuffImpact or not name then return end
    if actor.isLocal then
        if self.inCombat and (SpellCatalog.KNOWN_BUFF_DEFAULTS[name] or name:find("^Aspect of ")) then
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
    elseif SpellCatalog.KNOWN_BUFF_DEFAULTS[name] then
        local effects = ns.BuffImpact:GetBuffEffectsForUnit(sid, name, actor.unit, nil)
        if effects then
            self.ledger:ActivateActorBuff({
                timestamp = now,
                actorKey  = actor.actorKey,
                actorUnit = actor.unit,
                actorGUID = actor.guid,
                actorName = actor.name,
                spellID   = sid,
                spellName = name,
                icon      = icon,
                effects   = effects,
            })
        end
    end
end

function CombatControllerClass:HandlePetCastSucceeded(actor, petUnit, rawSpellID, now)
    local sid = ns.SafeNumber(rawSpellID)
    local pName, pIcon = nil, nil
    if sid then
        pName, pIcon = ns.GetSpellInfoSafe(sid)
    end

    if actor.isLocal then
        actor:RecordPetCast(pName, now)
        if pName and not SpellCatalog.NON_DAMAGING_PET_CASTS[pName] then
            local petCast = CastEvent:New({
                timestamp        = now,
                actorKey         = actor.actorKey,
                actorUnit        = petUnit,
                ownerUnit        = actor.unit,
                isLocalPlayer    = true,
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
        return
    end

    if sid then
        if pName and (SpellCatalog:IsNonDamaging(pName) or SpellCatalog.NON_DAMAGING_PET_CASTS[pName]) then
            return
        end
    else
        if (now - (actor.lastPetCastTime or 0)) < 0.08 then
            return
        end
        actor.lastPetCastTime = now
    end

    self.ledger:Record(CastEvent:New({
        timestamp     = now,
        actorKey      = actor.actorKey,
        actorUnit     = petUnit,
        ownerUnit     = actor.unit,
        actorGUID     = actor.guid,
        actorName     = actor.name,
        isLocalPlayer = false,
        isPet         = true,
        rawSpellID    = rawSpellID,
        spellID       = sid,
        spellName     = pName and ("Pet: " .. pName) or nil,
        icon          = pIcon,
        school        = pName and SpellCatalog:GetKnownSchool(pName) or nil,
        isNonDamaging = false,
    }))
end

function CombatControllerClass:HandleActorChannelStart(actor, rawSpellID, now)
    local sid = ns.SafeNumber(rawSpellID)
    local name, icon = nil, nil
    if sid then
        name, icon = ns.GetSpellInfoSafe(sid)
    end

    if actor.isLocal then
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

        local isFreeCast = self:HasActivePlayerFreeCastProc(now)
        local rawBaseMana, rawManaPerSec = SpellCatalog:GetSpellManaCost(sid, name)
        local chanBaseMana = isFreeCast and 0 or rawBaseMana
        local chanManaPerSec = isFreeCast and 0 or rawManaPerSec
        local recordedChanEv = nil

        local isHeal, healMeta = SpellCatalog:ClassifyHeal(name, sid)
        if isHeal and healMeta and (healMeta.isChannel or healMeta.isHoT) then
            local hTargetName = healMeta.isSelfOnly and ns.SafeUnitName("player")
                or (healMeta.isPetTarget and ns.SafeUnitName("pet"))
                or actor.lastSentTargetName
                or ns.SafeUnitName("player")
            local hTargetUnit = healMeta.isSelfOnly and "player"
                or (healMeta.isPetTarget and "pet")
                or self:ResolveFriendlyUnitByName(hTargetName)
                or "player"
            local hDur = (healMeta.duration or 8.5)
            recordedChanEv = self.ledger:RecordOrRefreshHoT({
                timestamp      = now,
                targetUnit     = hTargetUnit,
                targetName     = hTargetName,
                spellID        = sid,
                spellName      = CleanSpellName(name),
                icon           = icon,
                school         = healMeta.school or 2,
                meta           = healMeta,
                isChannel      = true,
                manaCost       = chanBaseMana,
                manaCostPerSec = chanManaPerSec,
                expiresAt      = endTime or (now + hDur),
            })
            if SpellCatalog:IsNonDamaging(name) then
                if sid and (rawBaseMana > 0 or rawManaPerSec > 0) then
                    self:RecordAndDispatch(ResourceEvent:New({
                        timestamp     = now,
                        actorKey      = "player",
                        actorUnit     = "player",
                        spellID       = sid,
                        spellName     = CleanSpellName(name),
                        icon          = icon,
                        powerType     = 0,
                        direction     = "SPEND",
                        amount        = chanBaseMana,
                        costPerSec    = chanManaPerSec,
                        isChannel     = true,
                        isFreeProc    = isFreeCast,
                        linkedChannel = recordedChanEv,
                        causeEventID  = recordedChanEv and recordedChanEv.id or nil,
                    }))
                end
                return
            end
        end

        local meta = SpellCatalog:GetDotMeta(name)
        local school = (meta and meta.school) or SpellCatalog:GetKnownSchool(name)
        local period = (meta and meta.period) or 1.0
        local dur = (meta and meta.duration) or 3.5

        local chanEv = self.ledger:RecordOrRefreshDoT({
            timestamp      = now,
            actorKey       = actor.actorKey,
            actorUnit      = actor.unit,
            spellID        = sid,
            spellName      = CleanSpellName(name),
            icon           = icon,
            school         = school,
            meta           = { school = school, period = period, duration = dur, isChannel = true },
            isChannel      = true,
            manaCost       = chanBaseMana,
            manaCostPerSec = chanManaPerSec,
            expiresAt      = endTime or (now + dur),
        })
        if sid and (rawBaseMana > 0 or rawManaPerSec > 0) then
            self:RecordAndDispatch(ResourceEvent:New({
                timestamp     = now,
                actorKey      = "player",
                actorUnit     = "player",
                spellID       = sid,
                spellName     = CleanSpellName(name),
                icon          = icon,
                powerType     = 0,
                direction     = "SPEND",
                amount        = chanBaseMana,
                costPerSec    = chanManaPerSec,
                isChannel     = true,
                isFreeProc    = isFreeCast,
                linkedChannel = chanEv or recordedChanEv,
                causeEventID  = chanEv and chanEv.id or nil,
            }))
        end
        if chanEv then
            ns.Debug("CHANNEL_START: %s school=%s period=%.1fs", chanEv.spellName, tostring(school), period)
        end
        return
    end

    self.ledger:StopActiveChannel(actor.actorKey, now)
    local prevCast = actor.lastCastEvent
    if prevCast and (not prevCast.isChannel) and (not prevCast.isPet) and (now - prevCast.timestamp) <= 0.12 then
        self.ledger:RetractGroupCastEvent(prevCast)
        actor.lastCastEvent = nil
    end

    if name then
        self:TryActivateSelfBuffFromCast(actor, sid, name, icon, now)
        if SpellCatalog:IsNonDamaging(name) then
            return
        end
    end

    actor.lastCastEvent = self.ledger:Record(CastEvent:New({
        timestamp     = now,
        actorKey      = actor.actorKey,
        actorUnit     = actor.unit,
        ownerUnit     = actor.unit,
        actorGUID     = actor.guid,
        actorName     = actor.name,
        isLocalPlayer = false,
        isChannel     = true,
        rawSpellID    = rawSpellID,
        spellID       = sid,
        spellName     = name,
        icon          = icon,
        school        = name and SpellCatalog:GetKnownSchool(name) or nil,
    }))
end

function CombatControllerClass:HandleGroupSpellSucceeded(actor, rawSpellID, sid, castDur, now)
    local activeCh = self.ledger.activeChannels[actor.actorKey]
    if activeCh and (now - activeCh.timestamp) <= 0.12 then
        return
    end
    if sid then
        local name, icon = ns.GetSpellInfoSafe(sid)
        if not name then return end
        self:TryActivateSelfBuffFromCast(actor, sid, name, icon, now)
        if SpellCatalog:IsNonDamaging(name) then
            return
        end
        actor.lastCastEvent = self.ledger:Record(CastEvent:New({
            timestamp     = now,
            actorKey      = actor.actorKey,
            actorUnit     = actor.unit,
            ownerUnit     = actor.unit,
            actorGUID     = actor.guid,
            actorName     = actor.name,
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

    local lastEv = actor.lastCastEvent
    if lastEv and (not lastEv.isChannel) and (not lastEv.isPet) and (not lastEv.spellName)
        and castDur == 0 and (lastEv.castDuration or 0) == 0
        and (now - lastEv.timestamp) < 0.06 then
        return
    end
    actor.lastCastEvent = self.ledger:Record(CastEvent:New({
        timestamp      = now,
        actorKey       = actor.actorKey,
        actorUnit      = actor.unit,
        ownerUnit      = actor.unit,
        actorGUID      = actor.guid,
        actorName      = actor.name,
        isLocalPlayer  = false,
        castDuration   = castDur,
        rawSpellID     = rawSpellID,
        likelySelfBuff = (castDur == 0 and (now - (actor.lastHelpfulAuraAt or 0)) <= 0.08) or false,
    }))
end

function CombatControllerClass:HasActivePlayerFreeCastProc(now)
    local byPlayer = self.ledger and self.ledger.activeBuffs and self.ledger.activeBuffs["player"]
    if byPlayer then
        for procName in pairs(SpellCatalog.FREE_CAST_PROC_AURAS) do
            local auraEv = byPlayer[procName]
            if auraEv and auraEv:IsActiveAt(now) then
                return true
            end
        end
    end
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        for i = 1, 40 do
            local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
            if not ok or ns.IsSecret(aura) or not aura then break end
            local aName = ns.SafeString(aura.name)
            if aName and SpellCatalog.FREE_CAST_PROC_AURAS[aName] then
                return true
            end
        end
    end
    return false
end

function CombatControllerClass:RecordPlayerManaSpend(sid, spellName, icon, manaCost, isFreeProc, causeID, now)
    if not sid then return end
    local rawCost = SpellCatalog:GetSpellManaCost(sid, spellName)
    if (manaCost or 0) <= 0 and rawCost <= 0 then
        return
    end
    self:RecordAndDispatch(ResourceEvent:New({
        timestamp    = now,
        actorKey     = "player",
        actorUnit    = "player",
        spellID      = sid,
        spellName    = CleanSpellName(spellName) or spellName,
        icon         = icon,
        powerType    = 0,
        direction    = "SPEND",
        amount       = isFreeProc and 0 or (manaCost or rawCost),
        isFreeProc   = isFreeProc,
        causeEventID = causeID,
    }))
end

function CombatControllerClass:HandleLocalSpellSucceeded(actor, sid, castDur, now)
    if not sid then return end
    self:DispatchLifecycle("OnPlayerSpellSucceeded", sid, now)

    local name, icon = ns.GetSpellInfoSafe(sid)
    if not name then return end

    local manual = actor:WasManuallyCast(sid, name, now, castDur)
    local isRangedAuto = (SpellCatalog.RANGED_AUTO[name] == true)
    local nonDamaging = (not isRangedAuto) and SpellCatalog:IsNonDamaging(name)

    if (manual and not nonDamaging) or isRangedAuto then
        actor.lastPlayerCastTime = now
        if self.inCombat or ns.GetActiveEnemyUnit() ~= nil then
            actor.lastPlayerActionTime = now
        end
    end

    if isRangedAuto then
        local rangedSchool = (name ~= "Shoot") and 1 or nil
        self:RecordAndDispatch(CastEvent:New({
            timestamp        = now,
            actorKey         = "player",
            actorUnit        = "player",
            spellID          = sid,
            spellName        = name,
            icon             = icon,
            school           = rangedSchool,
            isManual         = manual,
            castDuration     = castDur,
            isRangedAuto     = true,
            expectsDirectHit = true,
        }))
        return
    end

    if SpellCatalog.IGNORED_PROC_CASTS[name] then return end
    if actor:UpdateStandingBuffFromCast(name, icon, self.ledger, now) then return end

    local isFreeCast = (not manual) or self:HasActivePlayerFreeCastProc(now)
    local rawManaCost = SpellCatalog:GetSpellManaCost(sid, name)
    local effectiveManaCost = isFreeCast and 0 or rawManaCost
    local recordedManaSpend = false

    local isHeal, healMeta = SpellCatalog:ClassifyHeal(name, sid)
    if isHeal and healMeta and (not healMeta.isSelfLeech) then
        local cleanHeal = CleanSpellName(name) or name
        local hTargetName = healMeta.isSelfOnly and ns.SafeUnitName("player")
            or (healMeta.isPetTarget and ns.SafeUnitName("pet"))
            or actor.lastSentTargetName
            or ((not ns.IsUnitHostile("target")) and ns.SafeUnitName("target"))
            or ns.SafeUnitName("player")
        local hTargetUnit = healMeta.isSelfOnly and "player"
            or (healMeta.isPetTarget and "pet")
            or self:ResolveFriendlyUnitByName(hTargetName)
            or "player"
        local healCastEv = nil
        if (not healMeta.isHoT) or healMeta.hasDirectHit then
            healCastEv = self.ledger:Record(CastEvent:New({
                timestamp        = now,
                actorKey         = "player",
                actorUnit        = "player",
                spellID          = sid,
                spellName        = cleanHeal,
                icon             = icon,
                school           = healMeta.school or 2,
                targetUnit       = hTargetUnit,
                targetName       = hTargetName,
                isManual         = manual,
                castDuration     = castDur,
                isHeal           = true,
                isAoE            = (healMeta.isAoE == true),
                isPetTarget      = (healMeta.isPetTarget == true),
                isSelfOnly       = (healMeta.isSelfOnly == true),
                manaCost         = effectiveManaCost,
                isFreeProc       = isFreeCast,
                expectsDirectHit = true,
            }))
        end
        if healMeta.isHoT and (not healMeta.isChannel) then
            local hotEv = self.ledger:RecordOrRefreshHoT({
                timestamp  = now,
                targetUnit = hTargetUnit,
                targetName = hTargetName,
                spellID    = sid,
                spellName  = cleanHeal,
                icon       = icon,
                school     = healMeta.school or 2,
                manaCost   = (not healMeta.hasDirectHit) and effectiveManaCost or 0,
                meta       = healMeta,
            })
            if not healCastEv then
                healCastEv = hotEv
            end
        end
        if manual and not healMeta.isChannel then
            self:RecordPlayerManaSpend(sid, cleanHeal, icon, effectiveManaCost, isFreeCast, healCastEv and healCastEv.id or nil, now)
            recordedManaSpend = true
        end
        if SpellCatalog:IsNonDamaging(name) then
            return
        end
    end

    self:TryActivateSelfBuffFromCast(actor, sid, name, icon, now)

    if SpellCatalog.NEXT_MELEE_SPELLS[name] then
        local nmCast = self:RecordAndDispatch(CastEvent:New({
            timestamp        = now,
            actorKey         = "player",
            actorUnit        = "player",
            spellID          = sid,
            spellName        = name,
            icon             = icon,
            school           = 1,
            isManual         = manual,
            castDuration     = castDur,
            isNextMelee      = true,
            manaCost         = effectiveManaCost,
            isFreeProc       = isFreeCast,
            expectsDirectHit = true,
        }))
        if manual and not recordedManaSpend then
            self:RecordPlayerManaSpend(sid, name, icon, effectiveManaCost, isFreeCast, nmCast and nmCast.id or nil, now)
        end
        ns.Debug("SPELL_SUCCEEDED next-melee armed: id=%d name=%s", sid, name)
        return
    end

    local isDot, dotSchool, dotMeta = false, nil, nil
    local recordedCast = nil
    local extraSwings = SpellCatalog.EXTRA_ATTACK_PROC_SWINGS[name]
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
                    castDuration     = castDur,
                    isAoE            = SpellCatalog:IsAoEDirectSpell(name),
                    manaCost         = expectsDirect and effectiveManaCost or 0,
                    isFreeProc       = isFreeCast,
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
                    manaCost     = (not expectsDirect) and effectiveManaCost or 0,
                    meta         = dotMeta or { school = dotSchool, period = 3.0, duration = 20 },
                    causeEventID = recordedCast.id,
                })
                if expectsDirect and dotEv then
                    recordedCast.linkedDotEvent = dotEv
                end
                if manual and not recordedManaSpend then
                    local spendCauseID = ((not expectsDirect) and dotEv and dotEv.id) or recordedCast.id
                    self:RecordPlayerManaSpend(sid, clean, icon, effectiveManaCost, isFreeCast, spendCauseID, now)
                    recordedManaSpend = true
                end
                self.attribution:InvalidateSchoolAuraScan(dotSchool)
            end
        elseif (not extraSwings) and self:ShouldQueueDirectPlayerCast(sid, name, manual) then
            recordedCast = CastEvent:New({
                timestamp        = now,
                actorKey         = "player",
                actorUnit        = "player",
                spellID          = sid,
                spellName        = CleanSpellName(name),
                icon             = icon,
                school           = SpellCatalog:GetKnownSchool(name),
                isManual         = manual,
                castDuration     = castDur,
                isAoE            = SpellCatalog:IsAoEDirectSpell(name),
                manaCost         = effectiveManaCost,
                isFreeProc       = isFreeCast,
                expectsDirectHit = true,
            })
            self:RecordAndDispatch(recordedCast)
            if manual and not recordedManaSpend then
                self:RecordPlayerManaSpend(sid, name, icon, effectiveManaCost, isFreeCast, recordedCast.id, now)
                recordedManaSpend = true
            end
        end
    else
        -- Non-damaging harmful CC / traps (e.g. Freezing Trap, Frost Trap, Concussive Shot,
        -- Taunt, Fear, Polymorph) can still emit IMMUNE / RESIST / MISS on enemies.
        local trapMeta = SpellCatalog:GetDotMeta(name)
        if trapMeta and trapMeta.missOnly and trapMeta.isTrap then
            local clean = CleanSpellName(name)
            local enemyUnit = ns.GetActiveEnemyUnit() or "target"
            self.ledger:RecordOrRefreshDoT({
                timestamp  = now,
                actorKey   = "player",
                actorUnit  = "player",
                targetUnit = enemyUnit,
                targetName = ns.SafeUnitName(enemyUnit),
                spellID    = sid,
                spellName  = clean,
                icon       = icon,
                school     = trapMeta.school,
                meta       = trapMeta,
            })
        else
            local ccSchool = SpellCatalog:GetHarmfulNonDamagingSchool(name)
            if ccSchool then
                self:RecordAndDispatch(CastEvent:New({
                    timestamp        = now,
                    actorKey         = "player",
                    actorUnit        = "player",
                    spellID          = sid,
                    spellName        = CleanSpellName(name),
                    icon             = icon,
                    school           = ccSchool,
                    isManual         = manual,
                    castDuration     = castDur,
                    isNonDamaging    = true,
                    missOnly         = true,
                    expectsDirectHit = true,
                }))
            end
        end
    end

    ns.Debug("SPELL_SUCCEEDED id=%d name=%s manual=%s dot=%s", sid, name, tostring(manual), tostring(isDot))

    if (not manual) and self:IsStrictlyInCombat() then
        if extraSwings then
            if actor.hasNativeSwingEvents then
                if (now - (actor.lastExtraAttackTime or 0)) <= 0.25 then
                    return
                end
                actor.lastExtraAttackTime = now
            elseif not actor:GrantExtraSwings(extraSwings, now) then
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

function CombatControllerClass:HandleActorSpellSucceeded(actor, rawSpellID, castDur, now)
    local sid = ns.SafeNumber(rawSpellID)
    if not actor.isLocal then
        self:HandleGroupSpellSucceeded(actor, rawSpellID, sid, castDur, now)
    else
        self:HandleLocalSpellSucceeded(actor, sid, castDur, now)
    end
end

function CombatControllerClass:HandleUnitCastLifecycle(event, rawUnit, rawSpellID)
    local actor, isPetUnit, unit = self:ResolveActorForUnit(rawUnit)
    if not actor then return end
    if (not actor.isLocal) and ((not self.inCombat) or (not self.ledger.inFight)) then
        return
    end

    local now = GetTime()
    if isPetUnit then
        if event == "UNIT_SPELLCAST_SUCCEEDED" then
            self:HandlePetCastSucceeded(actor, unit, rawSpellID, now)
        end
        return
    end

    if event == "UNIT_SPELLCAST_START" then
        actor.activeCastStart = now
        actor.activeCastStoppedAt = nil
    elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_INTERRUPTED" then
        if actor.activeCastStart then
            actor.activeCastStoppedAt = now
        end
    elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
        self:HandleActorChannelStart(actor, rawSpellID, now)
    elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        local ch = self.ledger:StopActiveChannel(actor.actorKey, now)
        if actor.isLocal and ch then
            ns.Debug("CHANNEL_STOP: %s", tostring(ch.spellName))
        end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local castDur = actor:ConsumeMeasuredCastDuration(now)
        self:HandleActorSpellSucceeded(actor, rawSpellID, castDur, now)
    end
end

--------------------------------------------------------------------------------
-- Unified Helpful & Target Aura Ingestion Pipeline
--------------------------------------------------------------------------------
function CombatControllerClass:HandleEnemyUnitAura(unit, updateInfo)
    local safeUnit = ns.SafeString(unit)
    if (not self.inCombat) or (not safeUnit) then return end
    local isPrimary = (safeUnit == "target")
    if (not isPrimary) and (not safeUnit:find("^nameplate")) then return end
    if ns.IsSecret(updateInfo) or type(updateInfo) ~= "table" then return end
    local now = GetTime()

    local removed = updateInfo.removedAuraInstanceIDs
    if not ns.IsSecret(removed) and type(removed) == "table" then
        for i = 1, #removed do
            local id = ns.SafeNumber(removed[i])
            if id then
                local removedEv = self.ledger:OnUnitAuraRemoved(safeUnit, id, now)
                if removedEv and removedEv.spellName then
                    ns.Debug("ENEMY_DOT_REMOVED: u=%s %s (auraID=%d)", safeUnit, removedEv.spellName, id)
                end
            end
        end
    end

    if isPrimary and self.ledger.pendingTargetDot then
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

function CombatControllerClass:AttachNameplateUnit(rawUnit)
    local unit = ns.SafeString(rawUnit)
    if not unit or not unit:find("^nameplate") then return end
    if not ns.IsUnitHostile(unit) then
        self:DetachNameplateUnit(unit)
        return
    end
    local f = self.nameplateFrames[unit]
    if not f then
        local ctrl = self
        f = CreateFrame("Frame")
        f:SetScript("OnEvent", function(_, event, u, a2, a3, a4, a5)
            if event == "UNIT_COMBAT" then
                ctrl:HandleUnitCombat(u, a2, a3, a4, a5)
            elseif event == "UNIT_AURA" then
                ctrl:HandleEnemyUnitAura(u, a2)
            end
        end)
        self.nameplateFrames[unit] = f
    end
    f:UnregisterAllEvents()
    SafeRegisterUnit(f, "UNIT_COMBAT", unit)
    SafeRegisterUnit(f, "UNIT_AURA", unit)
end

function CombatControllerClass:DetachNameplateUnit(rawUnit)
    local unit = ns.SafeString(rawUnit)
    if not unit then return end
    local f = self.nameplateFrames[unit]
    if f then
        f:UnregisterAllEvents()
    end
    if self.ledger and self.ledger.auraIndex and self.ledger.auraIndex[unit] then
        wipe(self.ledger.auraIndex[unit])
    end
end

function CombatControllerClass:SyncAllVisibleNameplates()
    for _, f in pairs(self.nameplateFrames) do
        f:UnregisterAllEvents()
    end
    if not C_NamePlate or not C_NamePlate.GetNamePlates then return end
    local ok, plates = pcall(C_NamePlate.GetNamePlates)
    if not ok or ns.IsSecret(plates) or type(plates) ~= "table" then return end
    for i = 1, #plates do
        local plate = plates[i]
        if plate and not ns.IsSecret(plate) then
            local u = ns.SafeString(plate.namePlateUnitToken)
            if not u and plate.UnitFrame and not ns.IsSecret(plate.UnitFrame) then
                u = ns.SafeString(plate.UnitFrame.unit)
            end
            if u then
                self:AttachNameplateUnit(u)
            end
        end
    end
end

function CombatControllerClass:ProcessActorHelpfulAura(actor, aura, isRefresh, now)
    if ns.IsSecret(aura) or type(aura) ~= "table" then return false end
    if ns.SafeBool(aura.isHarmful) then return false end

    local instanceID = ns.SafeNumber(aura.auraInstanceID)
    local name = ns.SafeString(aura.name)
    if not name then
        if actor.isLocal and instanceID then
            self.ledger:RecordSecretAuraActivity("player", "player", instanceID, isRefresh, now)
        end
        return false
    end
    if ns.IsSecret(aura.isHarmful) then return false end

    if actor.isLocal and self.ledger.recentSelfBuffCast and self.ledger.recentSelfBuffCast.name == name then
        self.ledger.recentSelfBuffCast = nil
    end

    local sid = ns.SafeNumber(aura.spellId)
    local icon = ns.SafeNumber(aura.icon)
    local dur = ns.SafeNumber(aura.duration)

    if actor.isLocal then
        local knownDef = SpellCatalog.KNOWN_BUFF_DEFAULTS[name]
        if knownDef and ((knownDef.meleeHaste or 0) > 0 or (knownDef.rangedHaste or 0) > 0) then
            actor.lastReadableHasteTime = now
        end
    end

    local auraEv = nil
    if ns.BuffImpact then
        local effects
        if actor.isLocal then
            effects = ns.BuffImpact:ResolveActivatedBuffEffects(sid, name, "player", nil)
        else
            effects = ns.BuffImpact:GetBuffEffectsForUnit(sid, name, actor.unit, nil)
        end
        if effects then
            auraEv = self.ledger:ActivateActorBuff({
                timestamp      = now,
                actorKey       = actor.actorKey,
                actorUnit      = actor.unit,
                actorGUID      = actor.guid,
                actorName      = actor.name,
                spellID        = sid,
                spellName      = name,
                icon           = icon,
                auraInstanceID = instanceID,
                auraDuration   = dur,
                effects        = effects,
                startLead      = actor.isLocal and 0.05 or nil,
            })
        end
    end

    if actor.isLocal and actor:WasManuallyCast(sid, name, now) then
        return false
    end

    local isKnownProc = SpellCatalog.KNOWN_PROC_AURAS[name] == true
    local existingIndexed = (actor.isLocal and instanceID and self.ledger.auraIndex["player"])
        and self.ledger.auraIndex["player"][instanceID] or nil
    local isTrackedRefresh = (actor.isLocal and isRefresh and existingIndexed ~= nil and existingIndexed.isKnownProc == true)

    if isRefresh and (not isKnownProc) and (not isTrackedRefresh) then
        return false
    end

    local shouldEmitProc = false
    if isKnownProc or isTrackedRefresh then
        shouldEmitProc = true
    elseif not actor.preCombatBuffNames[name] then
        if actor.isLocal then
            if (dur == nil) or (dur > 0 and dur <= 45) then
                shouldEmitProc = true
            end
        elseif dur and dur > 0 and dur <= 30 and not SpellCatalog.KNOWN_BUFF_DEFAULTS[name] then
            shouldEmitProc = true
        end
    end

    if not shouldEmitProc then
        return false
    end

    if actor.isLocal then
        if not auraEv and instanceID then
            auraEv = AuraEvent:New({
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
    end

    self:EmitProc({
        timestamp      = now,
        actorKey       = actor.actorKey,
        actorUnit      = actor.unit,
        actorGUID      = actor.guid,
        actorName      = actor.name,
        spellID        = sid,
        spellName      = name,
        icon           = icon,
        auraInstanceID = instanceID,
        causeEventID   = auraEv and auraEv.id or nil,
        sourceTag      = actor.isLocal and (isRefresh and "AURA_REFRESH" or "AURA") or (isRefresh and "GROUP_AURA_REFRESH" or "GROUP_AURA"),
        silentFeed     = (not actor.isLocal),
    })
    return true
end

function CombatControllerClass:HandleActorUnitAura(rawUnit, updateInfo)
    local actor, isPetUnit = self:ResolveActorForUnit(rawUnit)
    if not actor or isPetUnit then return end

    local activeCombat = actor.isLocal and self:IsStrictlyInCombat() or self.inCombat
    if not activeCombat then
        if not ns.IsSecret(updateInfo) and type(updateInfo) == "table" and not ns.SafeBool(updateInfo.isFullUpdate) then
            local hasAdd = not ns.IsSecret(updateInfo.addedAuras) and type(updateInfo.addedAuras) == "table" and #updateInfo.addedAuras > 0
            local hasRem = not ns.IsSecret(updateInfo.removedAuraInstanceIDs) and type(updateInfo.removedAuraInstanceIDs) == "table" and #updateInfo.removedAuraInstanceIDs > 0
            if not hasAdd and not hasRem then return end
        end
        local ctrl = self
        actor:ScheduleOutOfCombatAuraScan(function(st)
            if st.isLocal then
                return (not ctrl:IsStrictlyInCombat()) and (not ctrl.ledger.inFight)
            end
            return (not ctrl.inCombat) and (ctrl.groupActors[st.unit] == st)
        end)
        return
    end

    if ns.IsSecret(updateInfo) or type(updateInfo) ~= "table" then return end
    local now = GetTime()

    local removed = updateInfo.removedAuraInstanceIDs
    if not ns.IsSecret(removed) and type(removed) == "table" then
        for i = 1, #removed do
            local id = ns.SafeNumber(removed[i])
            if id then
                self.ledger:OnUnitAuraRemoved(actor.unit, id, now)
            end
        end
    end

    local added = updateInfo.addedAuras
    if not ns.IsSecret(added) and type(added) == "table" then
        if (not actor.isLocal) and #added > 0 then
            actor.lastHelpfulAuraAt = now
            local lastEv = actor.lastCastEvent
            if lastEv and (not lastEv.isChannel) and (not lastEv.isPet)
                and (lastEv.castDuration or 0) == 0 and math.abs(now - lastEv.timestamp) <= 0.08 then
                lastEv.likelySelfBuff = true
            end
        end
        for i = 1, #added do
            self:ProcessActorHelpfulAura(actor, added[i], false, now)
        end
    end

    local updated = updateInfo.updatedAuraInstanceIDs
    if not ns.IsSecret(updated) and type(updated) == "table" then
        for i = 1, #updated do
            local id = ns.SafeNumber(updated[i])
            local handled = false
            local auraWasSecret = false
            if id and C_UnitAuras and C_UnitAuras.GetAuraDataByAuraInstanceID then
                local ok, aura = pcall(C_UnitAuras.GetAuraDataByAuraInstanceID, actor.unit, id)
                if ok and not ns.IsSecret(aura) and aura then
                    handled = self:ProcessActorHelpfulAura(actor, aura, true, now)
                elseif ok and ns.IsSecret(aura) then
                    auraWasSecret = true
                end
            end
            if actor.isLocal and (not handled) and id then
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

--------------------------------------------------------------------------------
-- Native Player Swing Ingestion (WoW Forever 16001 PLAYER_SWING)
--------------------------------------------------------------------------------
function CombatControllerClass:HandlePlayerSwing(rawDuration, rawSwingType)
    local now = GetTime()
    local hand = self.playerState:RecordNativeSwing(rawDuration, rawSwingType, now)
    if hand and ns.IsDebug() then
        ns.Debug("PLAYER_SWING hand=%s dur=%.3f q=%d",
            hand, ns.SafeNumber(rawDuration) or 0, #(self.playerState.pendingNativeSwings or {}))
    end
end

--------------------------------------------------------------------------------
-- Local Reactive / Overlay / CombatText Proc Ingestion
--------------------------------------------------------------------------------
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
        if self.playerState:GrantExtraSwings(extra, now) then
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
    local sid = ns.SafeNumber(spellID)
    if sid then
        self:DispatchLifecycle("OnSpellGlowShow", sid)
    end
    if not self:IsStrictlyInCombat() or not sid then return end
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
-- Combat Session Lifecycle, Post-Combat Reconciliation & Finalization
--------------------------------------------------------------------------------
function CombatControllerClass:ReconcileActorAuras(actor, stopT)
    if not ns.BuffImpact then return end
    local allAuras, offensiveBuffs, sawSecret = ns.BuffImpact:ScanUnitHelpfulAuras(actor.unit, nil, false)
    self.ledger:ReconcileActorPostCombatAuras(
        actor.actorKey,
        actor.unit,
        allAuras,
        sawSecret,
        actor.preCombatBuffNames,
        stopT
    )
    actor:ApplyPostCombatAuraSnapshot(allAuras, offensiveBuffs, sawSecret)
end

function CombatControllerClass:ReconcileAllPostCombatAuras(stopT)
    if not ns.BuffImpact then return end
    local endT = stopT or self.ledger.endTime or GetTime()
    self:ReconcileActorAuras(self.playerState, endT)
    for _, gst in pairs(self.groupActors) do
        self:ReconcileActorAuras(gst, endT)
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

    local liveTL = nil
    if ns.TimelineBuilder then
        liveTL = ns.TimelineBuilder:BuildGroupActorSnapshot(
            self.ledger,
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
    end
    return true, resolvedClass, procs, buffs, liveTL
end

-- Returns: didFinalize (bool), blockedBySecrets (bool)
function CombatControllerClass:FinalizeCombatSession(isRapidRecombatFlush)
    if not ns.db then return false, false end

    local resolved, blockedBySecrets = self.meterBridge:ResolveFinalSession(isRapidRecombatFlush)
    if blockedBySecrets or not resolved then
        return false, blockedBySecrets
    end

    if self.ledger:NeedsPostCombatReconcile() then
        local endT = (self.ledger.endTime > 0) and self.ledger.endTime or GetTime()
        self:ReconcileAllPostCombatAuras(endT)
        -- If C_DamageMeter unlocked 1 frame before C_UnitAuras, wait up to 2.0s (8 ticks)
        -- so secret-locked procs and buff tooltips aren't permanently dropped.
        if self.ledger:NeedsPostCombatReconcile()
            and (not isRapidRecombatFlush)
            and (self.meterBridge.postFinalizeAttempts or 0) < 8 then
            return false, true
        end
    end

    local entries = resolved.entries
    local grandTotal = resolved.grandTotal
    local healEntries = resolved.healEntries or {}
    local healTotal = resolved.healTotal or 0
    local procEntries, totalProcs = self.ledger:GetProcSummary("player")
    local missCount = self.ledger:GetMissCount("player")
    local hasLocalActivity = (grandTotal > 0 or healTotal > 0 or totalProcs > 0 or missCount > 0)
    local hasGroupDamage = (resolved.session ~= nil and resolved.groupSourceCount > 0 and resolved.groupTotalAmount > 0)

    if (not hasLocalActivity) and (not hasGroupDamage) then
        self.meterBridge.pendingPostFinalize = false
        self.meterBridge:StopUnlockWatcher()
        return false, false
    end

    if not self.meterBridge:CheckAndRecordSummarySignature(resolved, totalProcs, missCount, hasGroupDamage) then
        return false, false
    end

    local prevPhase = self.meterBridge:GetPreviousPlayerPhase(resolved.resolvedID)
    local phaseEntries, phaseTotal = entries, grandTotal
    if prevPhase then
        phaseEntries, phaseTotal = self.meterBridge:ComputeDeltaSpells(entries, prevPhase.entries)
    end

    local endTimeForMana = (self.ledger.endTime > 0) and self.ledger.endTime or GetTime()
    local manaStats = nil
    if hasLocalActivity then
        manaStats = self.ledger:EnrichPostCombatManaAndOverheal(phaseEntries, healEntries, endTimeForMana)
        if phaseEntries ~= entries then
            for i = 1, #phaseEntries do
                local pe = phaseEntries[i]
                for j = 1, #entries do
                    if entries[j].name == pe.name then
                        entries[j].manaSpent = pe.manaSpent
                        break
                    end
                end
            end
        end
    end

    local buffEntries = {}
    local timelineSnapshot = nil
    if hasLocalActivity then
        if phaseTotal > 0 and ns.BuffImpact then
            buffEntries = ns.BuffImpact:CalculatePlayerContributions(self.ledger, phaseEntries, phaseTotal)
        end
        if ns.TimelineBuilder and (phaseTotal > 0 or healTotal > 0 or missCount > 0 or prevPhase ~= nil or not ns.TimelineBuilder:GetLastSnapshot()) then
            timelineSnapshot = ns.TimelineBuilder:BuildLocalSnapshot(self.ledger, phaseEntries, phaseTotal, procEntries, buffEntries, healEntries, healTotal, manaStats)
        end
    end

    local fallbackMergedProcs, fallbackMergedBuffs =
        self.meterBridge:BuildContinuationFallbackMerges(prevPhase, procEntries, buffEntries, grandTotal)

    local controller = self
    local report = {
        enemyName         = self.ledger.enemyName,
        entries           = entries,
        grandTotal        = grandTotal,
        healEntries       = healEntries,
        healTotal         = healTotal,
        manaStats         = manaStats,
        procEntries       = procEntries,
        totalProcs        = totalProcs,
        buffEntries       = buffEntries,
        mergedProcEntries = fallbackMergedProcs,
        mergedBuffEntries = fallbackMergedBuffs,
        missCount         = missCount,
        timeline          = timelineSnapshot,
        hasLocalActivity  = hasLocalActivity,
        hasGroupDamage    = hasGroupDamage,
        resolvedSession   = resolved.session,
        resolvedSessionID = resolved.usedSessionID,
        nativeSessionID   = resolved.resolvedID,
        BuildGroupActorBundle = function(_, guid, shortName, classFile, pSpells, pTotal, tlDur, t0, t1)
            return controller:BuildGroupActorBundle(guid, shortName, classFile, pSpells, pTotal, tlDur, t0, t1)
        end,
    }

    -- Enrich report & persist combat history in the domain layer BEFORE UI module dispatch
    -- so UI subscribers (`DamageMeterWindow`, `CombatSummaryWindow`, `DotFeed`) have zero
    -- order-dependent side effects on each other.
    if ns.CombatHistory and ns.IsFeatureActive("damageMeter") then
        ns.CombatHistory:RecordAndEnrichReport(report)
    end

    if report.timeline and ns.TimelineBuilder then
        ns.TimelineBuilder:SetLastSnapshot(report.timeline)
    end

    self:DispatchLifecycle("OnCombatFinalized", report, self.ledger)

    self.meterBridge:CommitPlayerPhaseWatermark(
        resolved.resolvedID,
        hasGroupDamage,
        entries,
        report.mergedProcEntries or procEntries,
        report.mergedBuffEntries or buffEntries
    )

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
    self.meterBridge:StopUnlockWatcher()

    local continuingEncounter = false
    if self.meterBridge.pendingPostFinalize then
        local didFinalize, blockedBySecrets = self:FinalizeCombatSession(true)
        self.meterBridge.pendingPostFinalize = false
        continuingEncounter = (not didFinalize) and blockedBySecrets
    end

    self.inCombat = true
    self.meterBridge:OnCombatStart(now, continuingEncounter)
    self.attribution:ResetTargetAuraScans()
    self.playerState.lastPlayerActionTime = now

    if ns.BuffImpact then
        ns.BuffImpact:RefreshCurrentTargetCreatureType(not continuingEncounter)
    end
    local enemyUnit = ns.GetActiveEnemyUnit()
    local enemyName = enemyUnit and ns.SafeUnitName(enemyUnit) or nil
    local targetType = ns.BuffImpact and ns.BuffImpact:GetCurrentTargetCreatureType() or nil

    if continuingEncounter then
        self.ledger:ResumeSession(now, targetType)
        if enemyName then self.ledger:UpdateEnemyContext(enemyName, targetType) end

        self:ActivateLiveActorBuffs(self.playerState, now, true)
        self:RefreshGroupRoster()
        for _, gst in pairs(self.groupActors) do
            self:ActivateLiveActorBuffs(gst, now, true)
        end
    else
        if ns.StartCombatDebugLog then
            ns.StartCombatDebugLog(now)
        end

        self.ledger:StartSession(now, enemyName, targetType)

        local playerSeed = self.playerState.preCombatBuffs
        local usedFreshPlayerScan = false
        local livePlayerBuffs, playerSawSecret = self.playerState:ScanHelpfulAurasBaseline(false, true)
        if ((not playerSawSecret) and next(livePlayerBuffs) ~= nil) or (next(playerSeed) == nil and next(livePlayerBuffs) ~= nil) then
            playerSeed = livePlayerBuffs
            usedFreshPlayerScan = true
        end
        self.ledger:SeedStandingBuffs("player", "player", playerSeed, now - 1.0, usedFreshPlayerScan)

        self:RefreshGroupRoster()
        for unit, gst in pairs(self.groupActors) do
            gst:ResetCastCorrelationState()
            local groupSeed = gst.preCombatBuffs
            local usedFreshGroupScan = false
            if not gst.hasPreCombatScan then
                local liveGroupBuffs = gst:ScanHelpfulAurasBaseline(false)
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
    self.meterBridge:OnCombatEnd()
    self.ledger:EndSession(now)
    self:SyncGroupEventRegistration()

    if ns.IsDebug() then
        ns.Debug("EVENT PLAYER_REGEN_ENABLED %s", self.playerState:DebugMeleeSummary(now, IsGrouped()))
    end

    self:ReconcileAllPostCombatAuras(now)
    self:DispatchLifecycle("OnCombatEnd", now, self.ledger)

    local _, blockedBySecrets = self:FinalizeCombatSession(false)
    if self.meterBridge.pendingPostFinalize and blockedBySecrets then
        local ctrl = self
        self.meterBridge:StartUnlockWatcher(
            function() return ctrl.inCombat end,
            function() return ctrl:FinalizeCombatSession(false) end,
            function()
                if ns.FlushCombatDebugLog then ns.FlushCombatDebugLog() end
            end
        )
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
    self.meterBridge:ResetAll()
end

--------------------------------------------------------------------------------
-- Service Bootstrap, Event Dispatch Table & Lifecycle
--------------------------------------------------------------------------------
function CombatControllerClass:RefreshAllPlayerState()
    self.playerState:RefreshAttackSpeeds(self.inCombat, false, self.ledger)
    self.playerState:RefreshWeaponState(self.inCombat)
    if not self.inCombat and not self.ledger.inFight then
        self.playerState:ScanHelpfulAurasBaseline(false)
    end
    if ns.BuffImpact then
        ns.BuffImpact:RefreshTalents()
    end
    self.playerState:RefreshKnownReactiveSpells()
    self:RefreshGroupRoster()
end

function CombatControllerClass:BootstrapCombatState()
    if ns.IsPlayerAffectingCombat() then
        self.playerState.isAutoAttacking = self.playerState:IsAutoAttacking()
        self:BeginCombatSession(GetTime())
        self.meterBridge.sawSessionUpdateInCombat = true
    else
        self.inCombat = false
        self.playerState.isAutoAttacking = false
        self.meterBridge:PrimePreCombatWatermark()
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
    SafeRegister(main, "PLAYER_SWING")
    SafeRegister(main, "COMBAT_TEXT_UPDATE")
    SafeRegister(main, "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW")
    SafeRegisterUnit(main, "UNIT_SPELLCAST_SENT", "player")
    SafeRegisterUnit(main, "UNIT_SPELLCAST_START", "player")
    SafeRegisterUnit(main, "UNIT_SPELLCAST_STOP", "player")
    SafeRegisterUnit(main, "UNIT_SPELLCAST_INTERRUPTED", "player")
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
    SafeRegister(main, "NAME_PLATE_UNIT_ADDED")
    SafeRegister(main, "NAME_PLATE_UNIT_REMOVED")
    SafeRegister(main, "CHARACTER_POINTS_CHANGED")
    SafeRegister(main, "PLAYER_TALENT_UPDATE")

    if self.frames.softEnemy then
        SafeRegisterUnit(self.frames.softEnemy, "UNIT_COMBAT", "softenemy")
    end
    if self.frames.pet then
        SafeRegisterUnit(self.frames.pet, "UNIT_SPELLCAST_SUCCEEDED", "pet")
        SafeRegisterUnit(self.frames.pet, "UNIT_ATTACK_SPEED", "pet")
        SafeRegisterUnit(self.frames.pet, "UNIT_COMBAT", "pet")
        SafeRegisterUnit(self.frames.pet, "UNIT_PET", "player")
        SafeRegister(self.frames.pet, "PET_BAR_UPDATE")
    end
    if self.frames.playerCombat then
        SafeRegisterUnit(self.frames.playerCombat, "UNIT_COMBAT", "player")
    end
    if self.frames.targetAura then
        SafeRegisterUnit(self.frames.targetAura, "UNIT_AURA", "target")
    end
    self:SyncGroupEventRegistration()
    self:SyncAllVisibleNameplates()
end

function CombatControllerClass:UnregisterEvents()
    if not self.eventsRegistered then return end
    self.eventsRegistered = false
    self.meterBridge:ClearLiveState()
    self.playerState:CancelTimers()
    for _, gst in pairs(self.groupActors) do
        gst:CancelTimers()
    end
    for _, f in pairs(self.frames) do
        f:UnregisterAllEvents()
    end
    for _, f in pairs(self.nameplateFrames) do
        f:UnregisterAllEvents()
    end

    self.inCombat = false
    self.playerState.isAutoAttacking = false
    self.attribution:ResetTargetAuraScans()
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

local function OnTalentsUpdated(ctrl)
    if ns.BuffImpact then
        ns.BuffImpact:RefreshTalents()
    end
    ctrl.playerState:RefreshKnownReactiveSpells()
    ctrl:DispatchLifecycle("OnPlayerTalentsChanged")
end

local function OnEnemySelectionChanged(ctrl, event)
    ctrl.attribution:ResetTargetAuraScans()
    if event == "PLAYER_TARGET_CHANGED" then
        ctrl.ledger:ClearTargetAuraLinks()
        wipe(ctrl.playerState.pendingNativeSwings)
    end
    if ctrl.playerState:CheckPetMeleeRange(ns.GetActiveEnemyUnit()) ~= true then
        ctrl.playerState.petConfirmedInMelee = false
        ctrl.playerState.petTargetEngageAt = 0
    end
    if ctrl.inCombat then
        ctrl:CaptureActiveEnemyContext()
    elseif ns.BuffImpact then
        ns.BuffImpact:RefreshCurrentTargetCreatureType(false)
    end
end

local function OnCastLifecycleWithSpell(ctrl, event, a1, _, a3)
    ctrl:HandleUnitCastLifecycle(event, a1, a3)
end

local function OnCastLifecycleNoSpell(ctrl, event, a1)
    ctrl:HandleUnitCastLifecycle(event, a1, nil)
end

local MAIN_EVENT_HANDLERS = {
    PLAYER_ENTERING_WORLD = function(ctrl)
        if ctrl.skipFirstEnteringWorld then
            ctrl.skipFirstEnteringWorld = false
        else
            ctrl:RefreshAllPlayerState()
        end
    end,
    ZONE_CHANGED_NEW_AREA = function(ctrl)
        ctrl:RefreshGroupRoster()
    end,
    GROUP_ROSTER_UPDATE = function(ctrl)
        ctrl:RefreshGroupRoster()
    end,
    CHARACTER_POINTS_CHANGED = OnTalentsUpdated,
    PLAYER_TALENT_UPDATE     = OnTalentsUpdated,
    PLAYER_TARGET_CHANGED    = OnEnemySelectionChanged,
    PLAYER_SOFT_ENEMY_CHANGED = OnEnemySelectionChanged,
    NAME_PLATE_UNIT_ADDED = function(ctrl, _, a1)
        ctrl:AttachNameplateUnit(a1)
    end,
    NAME_PLATE_UNIT_REMOVED = function(ctrl, _, a1)
        ctrl:DetachNameplateUnit(a1)
    end,
    UNIT_ATTACK_SPEED = function(ctrl)
        local hasteProcSpec = ctrl.playerState:RefreshAttackSpeeds(ctrl.inCombat, true, ctrl.ledger)
        if hasteProcSpec then
            ctrl:EmitProc(hasteProcSpec)
        end
    end,
    PLAYER_EQUIPMENT_CHANGED = function(ctrl)
        ctrl.playerState:RefreshAttackSpeeds(ctrl.inCombat, false, ctrl.ledger)
        ctrl.playerState:RefreshWeaponState(ctrl.inCombat)
    end,
    UNIT_INVENTORY_CHANGED = function(ctrl, _, a1)
        if (not ctrl.inCombat) and ns.SafeString(a1) == "player" then
            ctrl.playerState:RefreshWeaponState(false)
        end
    end,
    PLAYER_REGEN_DISABLED = function(ctrl)
        ctrl:BeginCombatSession(GetTime())
    end,
    PLAYER_REGEN_ENABLED = function(ctrl)
        ctrl:EndCombatSession(GetTime())
    end,
    PLAYER_ENTER_COMBAT = function(ctrl)
        local now = GetTime()
        ctrl.playerState.isAutoAttacking = true
        ctrl.playerState.lastPlayerActionTime = now
        ctrl.playerState:RefreshAttackSpeeds(ctrl.inCombat, false, ctrl.ledger)
        ctrl.playerState:ResetSwingTimers(now)
        if ns.IsDebug() then
            ns.Debug("EVENT PLAYER_ENTER_COMBAT %s", ctrl.playerState:DebugMeleeSummary(now, IsGrouped()))
        end
    end,
    PLAYER_LEAVE_COMBAT = function(ctrl)
        ctrl.playerState.isAutoAttacking = false
        if ns.IsDebug() then
            ns.Debug("EVENT PLAYER_LEAVE_COMBAT %s", ctrl.playerState:DebugMeleeSummary(GetTime(), IsGrouped()))
        end
    end,
    DAMAGE_METER_COMBAT_SESSION_UPDATED = function(ctrl, _, a1, a2)
        if ctrl.meterBridge:IsDamageDoneSessionUpdate(a1, a2) then
            ctrl.meterBridge:OnSessionUpdated(ctrl.inCombat)
            ctrl:DispatchLifecycle("OnMeterSessionUpdated")
        end
        if (not ctrl.inCombat) and ctrl.meterBridge.pendingPostFinalize then
            local _, blockedBySecrets = ctrl:FinalizeCombatSession(false)
            if not blockedBySecrets then
                ctrl.meterBridge.pendingPostFinalize = false
                ctrl.meterBridge:StopUnlockWatcher()
                if ns.FlushCombatDebugLog then ns.FlushCombatDebugLog() end
            end
        end
    end,
    DAMAGE_METER_RESET = function(ctrl)
        ctrl:OnMeterReset()
        if ns.CombatHistory and ns.IsFeatureActive("damageMeter") then
            ns.CombatHistory:OnMeterReset()
        end
        ctrl:DispatchLifecycle("OnMeterReset")
    end,
    UNIT_COMBAT = function(ctrl, _, a1, a2, a3, a4, a5)
        if ns.SafeString(a1) == "target" then
            ctrl:HandleUnitCombat(a1, a2, a3, a4, a5)
        end
    end,
    PLAYER_SWING = function(ctrl, _, a1, a2)
        ctrl:HandlePlayerSwing(a1, a2)
    end,
    COMBAT_TEXT_UPDATE = function(ctrl)
        ctrl:HandleCombatTextUpdate()
    end,
    SPELL_ACTIVATION_OVERLAY_GLOW_SHOW = function(ctrl, _, a1)
        ctrl:HandleSpellGlowShow(a1)
    end,
    UNIT_SPELLCAST_SENT = function(ctrl, _, a1, a2, a3, a4)
        ctrl:HandleSpellSent(a1, a2, a3, a4)
    end,
    UNIT_SPELLCAST_START         = OnCastLifecycleWithSpell,
    UNIT_SPELLCAST_SUCCEEDED     = OnCastLifecycleWithSpell,
    UNIT_SPELLCAST_CHANNEL_START = OnCastLifecycleWithSpell,
    UNIT_SPELLCAST_STOP          = OnCastLifecycleNoSpell,
    UNIT_SPELLCAST_INTERRUPTED   = OnCastLifecycleNoSpell,
    UNIT_SPELLCAST_CHANNEL_STOP  = OnCastLifecycleNoSpell,
    UNIT_AURA = function(ctrl, _, a1, a2)
        ctrl:HandleActorUnitAura(a1, a2)
    end,
    SPELL_UPDATE_USABLE = function(ctrl)
        ctrl:PollReactiveSpells(false)
        ctrl:DispatchLifecycle("OnSpellUsableChanged")
    end,
}

function CombatControllerClass:InitFrames()
    if self.frames.main then return end
    local ctrl = self

    self.frames.main = CreateFrame("Frame")
    self.frames.softEnemy = CreateFrame("Frame")
    self.frames.pet = CreateFrame("Frame")
    self.frames.playerCombat = CreateFrame("Frame")
    self.frames.targetAura = CreateFrame("Frame")
    self.frames.group = CreateFrame("Frame")
    self.frames.partyHeal = CreateFrame("Frame")

    self.frames.softEnemy:SetScript("OnEvent", function(_, _, unit, a2, a3, a4, a5)
        if ns.SafeString(unit) == "softenemy" then
            ctrl:HandleUnitCombat(unit, a2, a3, a4, a5)
        end
    end)

    self.frames.pet:SetScript("OnEvent", function(_, event, unit, a2, a3, a4, a5)
        if event == "UNIT_ATTACK_SPEED" then
            if ns.SafeString(unit) == "pet" then
                ctrl.playerState:RefreshPetAttackSpeed()
            end
        elseif event == "UNIT_PET" then
            ctrl.playerState:RefreshPetAttackSpeed()
        elseif event == "PET_BAR_UPDATE" then
            ctrl.playerState:RefreshPetMeleeRangeSpell()
        elseif event == "UNIT_COMBAT" and ns.SafeString(unit) == "pet" then
            ctrl:HandleFriendlyHealCombat(unit, a2, a3, a4, a5)
        elseif event == "UNIT_SPELLCAST_SUCCEEDED" and ns.SafeString(unit) == "pet" then
            ctrl:HandleUnitCastLifecycle(event, unit, a3)
        end
    end)

    self.frames.playerCombat:SetScript("OnEvent", function(_, _, unit, act, desc, amt, school)
        if ns.SafeString(unit) ~= "player" then return end
        local a = ns.SafeString(act)
        if a == "HEAL" then
            ctrl:HandleFriendlyHealCombat(unit, act, desc, amt, school)
            return
        end
        local d = ns.SafeString(desc)
        local now = GetTime()
        if a == "WOUND" or a == "ABSORB" then
            ctrl.playerState:RecordIncomingHitTaken(d == "BLOCK", now)
        elseif a == "BLOCK" then
            ctrl.playerState:RecordIncomingHitTaken(true, now)
        end
    end)

    self.frames.partyHeal:SetScript("OnEvent", function(_, _, unit, act, desc, amt, school)
        local u = ns.SafeString(unit)
        if u and (u:find("^party") or u:find("^raid")) then
            ctrl:HandleFriendlyHealCombat(u, act, desc, amt, school)
        end
    end)

    self.frames.targetAura:SetScript("OnEvent", function(_, _, unit, updateInfo)
        ctrl:HandleEnemyUnitAura(unit, updateInfo)
    end)

    self.frames.group:SetScript("OnEvent", function(_, event, rawUnit, a2, a3)
        local u = ns.SafeString(rawUnit)
        if not u then return end
        if event == "UNIT_AURA" then
            if ctrl.groupActors[u] then
                ctrl:HandleActorUnitAura(u, a2)
            end
        elseif ctrl.groupActors[u] or ctrl.petUnitToOwnerUnit[u] then
            ctrl:HandleUnitCastLifecycle(event, u, a3)
        end
    end)

    self.frames.main:SetScript("OnEvent", function(_, event, a1, a2, a3, a4, a5)
        local handler = MAIN_EVENT_HANDLERS[event]
        if handler then
            handler(ctrl, event, a1, a2, a3, a4, a5)
        end
    end)

    self:RegisterEvents()
    self:RefreshAllPlayerState()
    self.skipFirstEnteringWorld = true
    self:BootstrapCombatState()
end

ns.CombatController = CombatControllerClass:New()

ns.RegisterService({
    key = "tracker",
    order = 30,
    exports = {
        "SpellCatalogClass",
        "SpellCatalog",
        "CombatSignal",
        "CombatEvent",
        "CastEvent",
        "DoTEvent",
        "DamageEvent",
        "DoTTickEvent",
        "HealEvent",
        "HoTEvent",
        "MissEvent",
        "AuraEvent",
        "ProcEvent",
        "ResourceEvent",
        "CombatLedger",
        "ActorCombatState",
        "PlayerCombatState",
        "NativeMeterBridgeClass",
        "NativeMeterBridge",
        "CausalSource",
        "AttributionResolver",
        "CombatControllerClass",
        "CombatController",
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
