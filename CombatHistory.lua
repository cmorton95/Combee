local ADDON, ns = ...

--------------------------------------------------------------------------------
-- CombatHistory — Persisted Segment Store, Epoch Aggregator & Instance Tracker
--
-- Extracted from `DamageMeter.lua` so domain persistence, continuation merging,
-- multi-fight timeline stitching, and instance-lockout epoch rules are cleanly
-- separated from `DamageMeterWindow` presentation:
--   • Persists non-secret combat segments (`ns.db.combatHistory`, capped at 25)
--   • Keeps full-fidelity per-session timelines in RAM (`self.sessionTimelines`)
--   • Enriches `report` (`mergedProcEntries`, `mergedBuffEntries`, `timeline`)
--     BEFORE UI module dispatch so `DamageMeterWindow` and `CombatSummaryWindow`
--     have zero hidden dispatch-order dependencies
--   • Tracks dungeon/raid lockouts, disjoint-party resets, and session epochs
--------------------------------------------------------------------------------

local RoundTenth    = ns.RoundTenth
local FormatDuration = ns.FormatDuration
local SafeRegister  = ns.SafeRegister

local MAX_SAVED_COMBATS          = 25
local MAX_PERSISTED_HITS         = 150
local MAX_STITCHED_HITS          = 600
local MAX_PERSISTED_PARTY_ACTORS = 5

local CombatHistoryClass = ns.Class("CombatHistory")
ns.CombatHistoryClass = CombatHistoryClass

function CombatHistoryClass:Init()
    self.sessionTimelines       = {} -- [segmentID] = { [actorKey] = fullTimelineSnapshot }
    self.latestCurrentSegment   = nil
    self.reloggedWithSavedEpoch = false
    self.lastFinalizedSessionID = nil
    self.pendingNativeReset     = false

    self.inCombat               = false
    self.combatStartTime        = 0
    self.combatEndTime          = 0

    self.inInstance             = false
    self.lastKnownInstanceType  = "none"
    self.checkedZoneThisSession = false
    self.pendingLFGInstanceEntry = false
    self.currentInstanceName    = nil

    self.evFrame                = nil
    self.resetSuccessPattern    = nil
    self.onZoneTransition       = nil
end

function CombatHistoryClass:SetZoneObserver(callback)
    self.onZoneTransition = callback
end

function CombatHistoryClass:NotifyZoneObserver(payload)
    if self.onZoneTransition then
        self.onZoneTransition(payload)
    end
end

function CombatHistoryClass:GetActiveOverallEpoch()
    return (ns.db and ns.db.overallEpoch) or 1
end

function CombatHistoryClass:GetNativeDuration(session, sessionType)
    if session and not ns.IsSecret(session.durationSeconds) then
        local d = ns.SafeNumber(session.durationSeconds)
        if d and d > 0 then return d end
    end
    if sessionType and C_DamageMeter and C_DamageMeter.GetSessionDurationSeconds then
        local ok, d = pcall(C_DamageMeter.GetSessionDurationSeconds, sessionType)
        local num = ok and ns.SafeNumber(d)
        if num and num > 0 then return num end
    end
    return nil
end

--------------------------------------------------------------------------------
-- Non-Secret Timeline Sanitization, Fallback & Multi-Slice Stitching
--------------------------------------------------------------------------------
function CombatHistoryClass:SanitizeTimelineForSave(tl)
    if type(tl) ~= "table" then return nil end
    local cleanDamage = {}
    for i = 1, #(tl.damageTracks or {}) do
        local dt = tl.damageTracks[i]
        local srcHits = dt.hits or {}
        local step = (#srcHits > MAX_PERSISTED_HITS) and math.ceil(#srcHits / MAX_PERSISTED_HITS) or 1
        local hits = {}
        for idx = 1, #srcHits, step do
            local h = srcHits[idx]
            hits[#hits + 1] = {
                t           = ns.SafeNumber(h.t) or 0,
                damage      = ns.SafeNumber(h.damage) or 0,
                isCrit      = ns.SafeBool(h.isCrit),
                isMiss      = ns.SafeBool(h.isMiss) or nil,
                missType    = ns.SafeString(h.missType),
                isEstimated = ns.SafeBool(h.isEstimated) or nil,
                targetType  = ns.SafeString(h.targetType),
                -- h.rawAmount is omitted so secret values never touch SavedVariables
            }
        end
        cleanDamage[#cleanDamage + 1] = {
            name      = ns.SafeString(dt.name) or "Attack",
            icon      = ns.SafeNumber(dt.icon) or ns.SafeString(dt.icon),
            total     = ns.SafeNumber(dt.total) or 0,
            school    = ns.SafeNumber(dt.school) or 1,
            manaSpent = ns.SafeNumber(dt.manaSpent),
            hits      = hits,
        }
    end

    local cleanHeals = {}
    for i = 1, #(tl.healTracks or {}) do
        local ht = tl.healTracks[i]
        local srcHits = ht.hits or {}
        local step = (#srcHits > MAX_PERSISTED_HITS) and math.ceil(#srcHits / MAX_PERSISTED_HITS) or 1
        local hits = {}
        for idx = 1, #srcHits, step do
            local h = srcHits[idx]
            hits[#hits + 1] = {
                t           = ns.SafeNumber(h.t) or 0,
                damage      = ns.SafeNumber(h.damage) or 0,
                isCrit      = ns.SafeBool(h.isCrit),
                isEstimated = ns.SafeBool(h.isEstimated) or nil,
                targetName  = ns.SafeString(h.targetName),
                -- h.rawAmount is omitted so secret values never touch SavedVariables
            }
        end
        cleanHeals[#cleanHeals + 1] = {
            name              = ns.SafeString(ht.name) or "Heal",
            icon              = ns.SafeNumber(ht.icon) or ns.SafeString(ht.icon),
            total             = ns.SafeNumber(ht.total) or 0,
            manaSpent         = ns.SafeNumber(ht.manaSpent),
            overheal          = ns.SafeNumber(ht.overheal),
            overhealPct       = ns.SafeNumber(ht.overhealPct),
            wastedMana        = ns.SafeNumber(ht.wastedMana),
            overhealEstimated = ns.SafeBool(ht.overhealEstimated) or nil,
            hits              = hits,
        }
    end

    local cleanManaStats = nil
    if type(tl.manaStats) == "table" then
        local ms = tl.manaStats
        cleanManaStats = {
            dmgManaTotal      = ns.SafeNumber(ms.dmgManaTotal) or 0,
            healManaTotal     = ns.SafeNumber(ms.healManaTotal) or 0,
            totalManaSpent    = ns.SafeNumber(ms.totalManaSpent) or 0,
            overhealTotal     = ns.SafeNumber(ms.overhealTotal) or 0,
            overhealEstimated = ns.SafeBool(ms.overhealEstimated) or nil,
            wastedManaTotal   = ns.SafeNumber(ms.wastedManaTotal) or 0,
        }
    end

    local cleanBuffs = {}
    for i = 1, #(tl.buffTracks or {}) do
        local bt = tl.buffTracks[i]
        local ivs = {}
        for j = 1, #(bt.intervals or {}) do
            local iv = bt.intervals[j]
            ivs[#ivs + 1] = {
                start = ns.SafeNumber(iv.start) or 0,
                stop  = ns.SafeNumber(iv.stop) or 0,
            }
        end
        cleanBuffs[#cleanBuffs + 1] = {
            name      = ns.SafeString(bt.name) or "Buff",
            icon      = ns.SafeNumber(bt.icon) or ns.SafeString(bt.icon),
            estTotal  = ns.SafeNumber(bt.estTotal) or 0,
            intervals = ivs,
        }
    end

    local cleanProcs = {}
    for i = 1, #(tl.procTracks or {}) do
        local pt = tl.procTracks[i]
        local pts = {}
        for j = 1, #(pt.points or {}) do
            local num = ns.SafeNumber(pt.points[j])
            if num then pts[#pts + 1] = num end
        end
        cleanProcs[#cleanProcs + 1] = {
            name   = ns.SafeString(pt.name) or "Proc",
            icon   = ns.SafeNumber(pt.icon) or ns.SafeString(pt.icon),
            count  = ns.SafeNumber(pt.count) or #pts,
            points = pts,
        }
    end

    return {
        actorName    = ns.SafeString(tl.actorName),
        limitedHits  = ns.SafeBool(tl.limitedHits),
        duration     = ns.SafeNumber(tl.duration) or 1.0,
        grandTotal   = ns.SafeNumber(tl.grandTotal) or 0,
        healTotal    = ns.SafeNumber(tl.healTotal) or 0,
        damageTracks = cleanDamage,
        healTracks   = cleanHeals,
        buffTracks   = cleanBuffs,
        procTracks   = cleanProcs,
        manaStats    = cleanManaStats,
    }
end

function CombatHistoryClass:BuildFallbackTimelineFromActor(actor, duration)
    local dur = math.max(1.0, duration or 1.0)
    local isUntracked = (not actor.isLocal) and (actor.untrackedGroup == true)
    if not ns.TimelineBuilder or not ns.TimelineBuilder.BuildGroupTimelineFromEvents then
        return nil
    end
    local tl = ns.TimelineBuilder:BuildGroupTimelineFromEvents({
        actorName            = actor.name,
        duration             = dur,
        actorTotal           = actor.total or 0,
        spells               = actor.spells or {},
        procList             = actor.procs or {},
        buffList             = actor.buffs or {},
        t0                   = 0,
        t1                   = dur,
        allowCadenceEstimate = (not isUntracked),
    })
    if isUntracked and tl then
        tl.untrackedGroup = true
    end
    return tl
end

-- Unified multi-slice timeline stitcher shared by Overall multi-fight views and
-- same-`nativeSessionID` continuation merges (`slices = { { tl = ..., shift = ... }, ... }`).
function CombatHistoryClass:StitchTimelineSlices(slices, actorName, actorTotal, spells, buffs, procs, isLocal, totalDuration)
    local hitsBySpell = {}
    local metaBySpell = {}
    local extraSpellOrder = {}
    local healBySpell = {}
    local healSpellOrder = {}
    local healTotalSum = 0
    local buffIvsByName = {}
    local procPtsByName = {}
    local stitchedManaStats = nil
    local anyLimited = (not isLocal)
    local allUntracked = (not isLocal)

    for sIdx = 1, #slices do
        local slice = slices[sIdx]
        local tl = slice.tl
        local shift = slice.shift or 0
        if tl then
            if tl.limitedHits then anyLimited = true end
            if not tl.untrackedGroup then allUntracked = false end
            healTotalSum = healTotalSum + (ns.SafeNumber(tl.healTotal) or 0)

            if type(tl.manaStats) == "table" then
                local ms = tl.manaStats
                if not stitchedManaStats then
                    stitchedManaStats = {
                        dmgManaTotal      = 0,
                        healManaTotal     = 0,
                        totalManaSpent    = 0,
                        overhealTotal     = 0,
                        overhealEstimated = false,
                        wastedManaTotal   = 0,
                    }
                end
                stitchedManaStats.dmgManaTotal    = stitchedManaStats.dmgManaTotal + (ns.SafeNumber(ms.dmgManaTotal) or 0)
                stitchedManaStats.healManaTotal   = stitchedManaStats.healManaTotal + (ns.SafeNumber(ms.healManaTotal) or 0)
                stitchedManaStats.totalManaSpent  = stitchedManaStats.totalManaSpent + (ns.SafeNumber(ms.totalManaSpent) or 0)
                stitchedManaStats.overhealTotal   = stitchedManaStats.overhealTotal + (ns.SafeNumber(ms.overhealTotal) or 0)
                stitchedManaStats.wastedManaTotal = stitchedManaStats.wastedManaTotal + (ns.SafeNumber(ms.wastedManaTotal) or 0)
                if ms.overhealEstimated then
                    stitchedManaStats.overhealEstimated = true
                end
            end

            for i = 1, #(tl.damageTracks or {}) do
                local dt = tl.damageTracks[i]
                local hList = hitsBySpell[dt.name]
                local meta = metaBySpell[dt.name]
                if not hList then
                    hList = {}
                    hitsBySpell[dt.name] = hList
                    meta = { icon = dt.icon, school = dt.school or 1, manaSpent = 0 }
                    metaBySpell[dt.name] = meta
                    extraSpellOrder[#extraSpellOrder + 1] = dt.name
                elseif not meta.icon and dt.icon then
                    meta.icon = dt.icon
                end
                meta.manaSpent = (meta.manaSpent or 0) + (ns.SafeNumber(dt.manaSpent) or 0)
                local srcHits = dt.hits or {}
                for j = 1, #srcHits do
                    if #hList >= MAX_STITCHED_HITS then break end
                    local h = srcHits[j]
                    hList[#hList + 1] = {
                        t           = shift + (ns.SafeNumber(h.t) or 0),
                        damage      = h.damage,
                        rawAmount   = h.rawAmount,
                        isCrit      = h.isCrit,
                        isMiss      = h.isMiss,
                        missType    = h.missType,
                        isEstimated = h.isEstimated,
                        targetType  = h.targetType,
                    }
                end
            end

            for i = 1, #(tl.healTracks or {}) do
                local ht = tl.healTracks[i]
                local hName = ht.name or "Heal"
                local hEntry = healBySpell[hName]
                if not hEntry then
                    hEntry = {
                        name              = hName,
                        icon              = ht.icon,
                        total             = 0,
                        manaSpent         = 0,
                        overheal          = 0,
                        wastedMana        = 0,
                        overhealEstimated = false,
                        hits              = {},
                    }
                    healBySpell[hName] = hEntry
                    healSpellOrder[#healSpellOrder + 1] = hName
                elseif not hEntry.icon and ht.icon then
                    hEntry.icon = ht.icon
                end
                hEntry.total      = hEntry.total + (ns.SafeNumber(ht.total) or 0)
                hEntry.manaSpent  = hEntry.manaSpent + (ns.SafeNumber(ht.manaSpent) or 0)
                hEntry.overheal   = hEntry.overheal + (ns.SafeNumber(ht.overheal) or 0)
                hEntry.wastedMana = hEntry.wastedMana + (ns.SafeNumber(ht.wastedMana) or 0)
                if ht.overhealEstimated then
                    hEntry.overhealEstimated = true
                end
                local srcHits = ht.hits or {}
                local hList = hEntry.hits
                for j = 1, #srcHits do
                    if #hList >= MAX_STITCHED_HITS then break end
                    local h = srcHits[j]
                    hList[#hList + 1] = {
                        t           = shift + (ns.SafeNumber(h.t) or 0),
                        damage      = h.damage,
                        rawAmount   = h.rawAmount,
                        isCrit      = h.isCrit,
                        isEstimated = h.isEstimated,
                        targetName  = h.targetName,
                    }
                end
            end

            for i = 1, #(tl.buffTracks or {}) do
                local bt = tl.buffTracks[i]
                local bEntry = buffIvsByName[bt.name]
                if not bEntry then
                    bEntry = { icon = bt.icon, intervals = {} }
                    buffIvsByName[bt.name] = bEntry
                end
                local srcIvs = bt.intervals or {}
                for j = 1, #srcIvs do
                    local iv = srcIvs[j]
                    bEntry.intervals[#bEntry.intervals + 1] = {
                        start = shift + (ns.SafeNumber(iv.start) or 0),
                        stop  = shift + (ns.SafeNumber(iv.stop) or 0),
                    }
                end
            end

            for i = 1, #(tl.procTracks or {}) do
                local pt = tl.procTracks[i]
                local pList = procPtsByName[pt.name]
                if not pList then
                    pList = {}
                    procPtsByName[pt.name] = pList
                end
                local srcPts = pt.points or {}
                for j = 1, #srcPts do
                    local num = ns.SafeNumber(srcPts[j])
                    if num then
                        pList[#pList + 1] = shift + num
                    end
                end
            end
        end
    end

    local damageTracks = {}
    local emittedSpell = {}
    for i = 1, #(spells or {}) do
        local sp = spells[i]
        emittedSpell[sp.name] = true
        local m = metaBySpell[sp.name]
        local spMana = (m and m.manaSpent and m.manaSpent > 0) and m.manaSpent or ns.SafeNumber(sp.manaSpent)
        damageTracks[#damageTracks + 1] = {
            name      = sp.name,
            icon      = sp.icon,
            total     = sp.total,
            school    = sp.school or 1,
            manaSpent = (spMana and spMana > 0) and spMana or nil,
            hits      = hitsBySpell[sp.name] or {},
        }
    end
    for i = 1, #extraSpellOrder do
        local sName = extraSpellOrder[i]
        if not emittedSpell[sName] and hitsBySpell[sName] and #hitsBySpell[sName] > 0 then
            emittedSpell[sName] = true
            local m = metaBySpell[sName] or {}
            damageTracks[#damageTracks + 1] = {
                name      = sName,
                icon      = m.icon,
                total     = 0,
                school    = m.school or 1,
                manaSpent = (m.manaSpent and m.manaSpent > 0) and m.manaSpent or nil,
                hits      = hitsBySpell[sName],
            }
        end
    end

    local healTracks = {}
    for i = 1, #healSpellOrder do
        local hEntry = healBySpell[healSpellOrder[i]]
        if hEntry then
            local rawTotal = (hEntry.total or 0) + (hEntry.overheal or 0)
            healTracks[#healTracks + 1] = {
                name              = hEntry.name,
                icon              = hEntry.icon,
                total             = hEntry.total,
                manaSpent         = (hEntry.manaSpent > 0) and hEntry.manaSpent or nil,
                overheal          = (hEntry.overheal > 0) and hEntry.overheal or nil,
                overhealPct       = (rawTotal > 0 and hEntry.overheal > 0) and ((hEntry.overheal / rawTotal) * 100) or nil,
                wastedMana        = (hEntry.wastedMana > 0) and hEntry.wastedMana or nil,
                overhealEstimated = hEntry.overhealEstimated or nil,
                hits              = hEntry.hits,
            }
        end
    end
    table.sort(healTracks, ns.SortByTotalDesc)

    local buffTracks = {}
    for i = 1, #(buffs or {}) do
        local b = buffs[i]
        local bEntry = buffIvsByName[b.name]
        if bEntry and #bEntry.intervals > 0 then
            buffTracks[#buffTracks + 1] = {
                name      = b.name,
                icon      = b.icon or bEntry.icon,
                estTotal  = b.total,
                intervals = bEntry.intervals,
            }
        end
    end

    local procTracks = {}
    for i = 1, #(procs or {}) do
        local p = procs[i]
        procTracks[#procTracks + 1] = {
            name   = p.name,
            icon   = p.icon,
            count  = p.count,
            points = procPtsByName[p.name] or {},
        }
    end

    return {
        actorName      = actorName,
        limitedHits    = anyLimited,
        untrackedGroup = allUntracked or nil,
        duration       = math.max(1.0, totalDuration or 1.0),
        grandTotal     = actorTotal or 0,
        healTotal      = healTotalSum,
        damageTracks   = damageTracks,
        healTracks     = healTracks,
        buffTracks     = buffTracks,
        procTracks     = procTracks,
        manaStats      = stitchedManaStats,
    }
end

--------------------------------------------------------------------------------
-- Segment Queries & Overall-Epoch Aggregation
--------------------------------------------------------------------------------
function CombatHistoryClass:GetSegmentByID(id)
    local history = (ns.db and ns.db.combatHistory) or {}
    for i = 1, #history do
        local seg = history[i]
        if seg.id == id then
            return seg, i
        end
    end
    return nil, nil
end

function CombatHistoryClass:GetSavedSegments()
    return (ns.db and ns.db.combatHistory) or {}
end

function CombatHistoryClass:GetCachedActorTimeline(segID, actorKey, fallbackName)
    if not segID then return nil end
    local memMap = self.sessionTimelines[segID]
    if not memMap then return nil end
    return (actorKey and memMap[actorKey]) or (fallbackName and memMap[fallbackName]) or nil
end

function CombatHistoryClass:FindHistoryActorMatch(seg, guid, shortName, isLocal)
    local actors = (seg and seg.actors) or {}
    for i = 1, #actors do
        local a = actors[i]
        if isLocal and a.isLocal then
            return a
        end
        if guid and a.guid then
            if a.guid == guid then return a end
        elseif shortName and a.name == shortName then
            return a
        end
    end
    return nil
end

function CombatHistoryClass:CollectMatchingEpochFights(guid, shortName, isLocal)
    local history = self:GetSavedSegments()
    local activeEpoch = self:GetActiveOverallEpoch()
    local matching = {}
    for i = #history, 1, -1 do
        local seg = history[i]
        if seg.epoch == activeEpoch then
            local ha = self:FindHistoryActorMatch(seg, guid, shortName, isLocal)
            if ha then
                matching[#matching + 1] = { seg = seg, actor = ha }
            end
        end
    end
    return matching
end

-- Fast hover snapshot for Overall / Native Current rows (never caches secret-blocked spells!)
-- Returns: actorSnapshot | nil, blockedBySecrets (bool)
function CombatHistoryClass:BuildOverallActorSnapshot(source, sessionDuration)
    local guid = ns.SafeString(source.sourceGUID)
    local creatureID = ns.SafeNumber(source.sourceCreatureID)
    local isLocal = ns.SafeBool(source.isLocalPlayer)
    local shortName = ns.ShortPlayerName(source.name)
        or (isLocal and ns.ShortPlayerName(ns.SafeUnitName("player")))
        or "Player"
    local classFile = ns.SafeString(source.classFilename)
    local specIcon = ns.SafeNumber(source.specIconID)
    local dur = math.max(1.0, sessionDuration or 1.0)
    local total = math.floor((ns.SafeNumber(source.totalAmount) or 0) + 0.5)
    local dps = ns.SafeNumber(source.amountPerSecond) or (total / dur)

    local overallType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Overall
    local querySessionType = (source.sessionType ~= nil) and source.sessionType or overallType
    local isOverallQuery = (source.isSavedFallback == true) or (querySessionType == overallType)

    local spells = source.preResolvedSpells
    if not spells then
        local rawSpells, spSecret = ns.NativeMeterBridge:GetSourceSpells(querySessionType, nil, guid, creatureID)
        if spSecret then
            return nil, true
        end
        local resolved, filteredTotal, _, resolveSecret = ns.NativeMeterBridge:ResolveNativeCombatSpells(rawSpells, total, isLocal)
        if resolveSecret then
            return nil, true
        end
        spells = resolved or {}
        if ns.db and ns.db.filterPetHits and rawSpells and #rawSpells > 0 then
            total = filteredTotal or 0
            dps = total / dur
        end
    end

    local matchingFights = isOverallQuery
        and self:CollectMatchingEpochFights(guid, shortName, isLocal)
        or {}
    local procLists = {}
    local buffLists = {}
    local allUntracked = (not isLocal) and (#matchingFights > 0)

    for i = 1, #matchingFights do
        local ha = matchingFights[i].actor
        if not ha.untrackedGroup then
            allUntracked = false
        end
        if ha.procs then procLists[#procLists + 1] = ha.procs end
        if ha.buffs then buffLists[#buffLists + 1] = ha.buffs end
    end

    local untrackedGroup = nil
    if not isLocal then
        if #matchingFights > 0 then
            untrackedGroup = allUntracked or nil
        elseif not (ns.CombatController and ns.CombatController:IsGroupTrackingActive()) then
            untrackedGroup = true
        end
    end

    local procs = ns.MergeProcEntries(unpack(procLists))
    local buffs = ns.MergeBuffEntries(total, unpack(buffLists))

    return {
        guid                    = guid,
        name                    = shortName,
        classFile               = classFile,
        specIcon                = specIcon,
        isLocal                 = isLocal,
        untrackedGroup          = untrackedGroup,
        total                   = total,
        dps                     = RoundTenth(dps),
        pct                     = ns.SafeNumber(source.computedPct) or 0,
        spells                  = spells,
        procs                   = procs,
        buffs                   = buffs,
        _isSavedOverallFallback = (source.isSavedFallback == true),
    }, false
end

function CombatHistoryClass:BuildOverallActorTimeline(actor, sessionDuration)
    local matchingFights = self:CollectMatchingEpochFights(actor.guid, actor.name, actor.isLocal)

    if #matchingFights == 1 then
        local mf = matchingFights[1]
        local memTL = self:GetCachedActorTimeline(mf.seg.id, actor.guid or actor.name, mf.actor.name)
        return memTL or mf.actor.timeline or self:BuildFallbackTimelineFromActor(mf.actor, mf.seg.duration)
    elseif #matchingFights > 1 then
        local offset = 0
        local slices = {}
        for i = 1, #matchingFights do
            local mf = matchingFights[i]
            local fDur = math.max(1.0, mf.seg.duration or 1.0)
            local tl = self:GetCachedActorTimeline(mf.seg.id, actor.guid or actor.name, mf.actor.name)
                or mf.actor.timeline
                or self:BuildFallbackTimelineFromActor(mf.actor, fDur)
            if tl then
                slices[#slices + 1] = { tl = tl, shift = offset }
                offset = offset + fDur + 1.0
            end
        end
        if #slices > 0 then
            local totalStitchedDur = math.max(1.0, offset > 1.0 and (offset - 1.0) or (sessionDuration or 1.0))
            return self:StitchTimelineSlices(
                slices,
                (actor.name or "Player") .. " (Overall)",
                actor.total or 0,
                actor.spells,
                actor.buffs,
                actor.procs,
                actor.isLocal,
                totalStitchedDur
            )
        end
    end

    return self:BuildFallbackTimelineFromActor(actor, sessionDuration or 1.0)
end

function CombatHistoryClass:BuildSavedHistoryOverallSegment()
    local history = self:GetSavedSegments()
    if #history == 0 then return nil end

    local activeEpoch = self:GetActiveOverallEpoch()
    local filterPets = ns.db and ns.db.filterPetHits == true
    local actorMap = {}
    local totalDur = 0

    for i = #history, 1, -1 do
        local seg = history[i]
        if seg.epoch == activeEpoch then
            totalDur = totalDur + (seg.duration or 0)
            local segActors = seg.actors or {}
            for aIdx = 1, #segActors do
                local a = segActors[aIdx]
                local key = (a.isLocal and "_LOCAL_") or a.guid or ("n:" .. (a.name or "Player"))
                local acc = actorMap[key]
                if not acc then
                    acc = {
                        guid      = a.guid,
                        name      = a.name,
                        classFile = a.classFile,
                        specIcon  = a.specIcon,
                        isLocal   = a.isLocal,
                        total     = 0,
                        spellMap  = {},
                    }
                    actorMap[key] = acc
                end
                acc.classFile = acc.classFile or a.classFile
                acc.specIcon = acc.specIcon or a.specIcon

                local aSpells = a.spells or {}
                if #aSpells > 0 then
                    for sIdx = 1, #aSpells do
                        local sp = aSpells[sIdx]
                        if not (filterPets and sp.isPet) then
                            local stot = sp.total or 0
                            acc.total = acc.total + stot
                            local sm = acc.spellMap[sp.name]
                            if not sm then
                                acc.spellMap[sp.name] = {
                                    name   = sp.name,
                                    icon   = sp.icon,
                                    total  = stot,
                                    school = sp.school or 1,
                                    isPet  = sp.isPet,
                                }
                            else
                                sm.total = sm.total + stot
                                if not sm.icon and sp.icon then sm.icon = sp.icon end
                            end
                        end
                    end
                else
                    acc.total = acc.total + (a.total or 0)
                end
            end
        end
    end

    if next(actorMap) == nil then
        return nil
    end

    totalDur = math.max(1.0, totalDur)
    local actors = {}
    local groupSum = 0
    local maxActor = 0
    for _, acc in pairs(actorMap) do
        if acc.total > 0 then
            groupSum = groupSum + acc.total
            if acc.total > maxActor then maxActor = acc.total end
            local spells = {}
            for _, sp in pairs(acc.spellMap) do
                sp.pct = (acc.total > 0) and ((sp.total / acc.total) * 100) or 0
                spells[#spells + 1] = sp
            end
            table.sort(spells, ns.SortByTotalDesc)

            local built = self:BuildOverallActorSnapshot({
                sourceGUID        = acc.guid,
                name              = acc.name,
                classFilename     = acc.classFile,
                specIconID        = acc.specIcon,
                isLocalPlayer     = acc.isLocal,
                totalAmount       = acc.total,
                amountPerSecond   = acc.total / totalDur,
                preResolvedSpells = spells,
                isSavedFallback   = true,
            }, totalDur)
            if built then
                built._isOverallRow = true
                actors[#actors + 1] = built
            end
        end
    end

    table.sort(actors, ns.SortByTotalDesc)
    for i = 1, #actors do
        actors[i].pct = (groupSum > 0) and ((actors[i].total / groupSum) * 100) or 0
    end

    return {
        label       = "Overall (Saved)",
        duration    = totalDur,
        totalDamage = groupSum,
        maxDamage   = math.max(1, maxActor),
        actors      = actors,
    }
end

--------------------------------------------------------------------------------
-- Segment View Resolution (Normalized Descriptor for DamageMeterWindow)
--------------------------------------------------------------------------------
function CombatHistoryClass:GetPreferredInstanceSegment()
    if ns.db and ns.db.meterInstanceSegment == "CURRENT" then
        return "CURRENT"
    end
    return "OVERALL"
end

function CombatHistoryClass:GetPreferredWorldSegment()
    if ns.db and ns.db.meterResetEachCombat == false then
        return (ns.db.meterWorldSegment == "CURRENT") and "CURRENT" or "OVERALL"
    end
    return "CURRENT"
end

function CombatHistoryClass:GetPreferredDefaultSegment()
    return self.inInstance and self:GetPreferredInstanceSegment() or self:GetPreferredWorldSegment()
end

function CombatHistoryClass:ResolveView(viewMode, selectedHistoryID, inCombat, combatStartTime, sawDamageInCurrentCombat)
    local mode = viewMode or "CURRENT"
    local correctedMode = nil
    local clearHistoryID = false

    if mode == "HISTORY" and selectedHistoryID then
        local seg, idx = self:GetSegmentByID(selectedHistoryID)
        if seg then
            local timeSuffix = (seg.timeStr and seg.timeStr ~= "") and (" • " .. seg.timeStr) or ""
            local title = string.format("#%d %s (%s)", idx, seg.label or "Combat", FormatDuration(seg.duration or 0))
            return {
                kind         = "SAVED",
                title        = title,
                tooltipTitle = title .. timeSuffix,
                segment      = seg,
                isOverall    = false,
            }
        end
        mode = self:GetPreferredDefaultSegment()
        correctedMode = mode
        clearHistoryID = true
    end

    if mode == "OVERALL" then
        local overallType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Overall
        local session = overallType and select(1, ns.NativeMeterBridge:GetSession(overallType)) or nil
        local dur = (not inCombat) and self:GetNativeDuration(session, overallType) or nil
        local hasNativeSources = session and not ns.IsSecret(session.combatSources)
            and type(session.combatSources) == "table" and #session.combatSources > 0

        if (hasNativeSources and not (self.reloggedWithSavedEpoch and not inCombat)) or inCombat then
            local title = dur and string.format("Overall (%s)", FormatDuration(dur)) or "Overall Data"
            return {
                kind                = "NATIVE",
                title               = title,
                tooltipTitle        = title,
                session             = session,
                sessionType         = overallType,
                buildHoverSnapshots = (not inCombat),
                correctedViewMode   = correctedMode,
                clearHistoryID      = clearHistoryID,
            }
        end

        local savedOverall = self:BuildSavedHistoryOverallSegment()
        if not savedOverall and hasNativeSources then
            local title = dur and string.format("Overall (%s)", FormatDuration(dur)) or "Overall Data"
            return {
                kind                = "NATIVE",
                title               = title,
                tooltipTitle        = title,
                session             = session,
                sessionType         = overallType,
                buildHoverSnapshots = true,
                correctedViewMode   = correctedMode,
                clearHistoryID      = clearHistoryID,
            }
        end

        local title = savedOverall and string.format("Overall (%s)", FormatDuration(savedOverall.duration or 0)) or "Overall Data"
        return {
            kind              = "SAVED",
            title             = title,
            tooltipTitle      = title,
            segment           = savedOverall,
            isOverall         = true,
            correctedViewMode = correctedMode,
            clearHistoryID    = clearHistoryID,
        }
    end

    local curType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    if inCombat then
        local elapsed = (combatStartTime and combatStartTime > 0) and math.max(0, GetTime() - combatStartTime) or 0
        local title = string.format("Current (%s)", FormatDuration(elapsed))
        if not sawDamageInCurrentCombat then
            return {
                kind              = "SAVED",
                title             = title,
                tooltipTitle      = title,
                segment           = nil,
                isOverall         = false,
                correctedViewMode = correctedMode,
                clearHistoryID    = clearHistoryID,
            }
        end
        return {
            kind                = "NATIVE",
            title               = title,
            tooltipTitle        = title,
            session             = curType and select(1, ns.NativeMeterBridge:GetSession(curType)) or nil,
            sessionType         = curType,
            buildHoverSnapshots = false,
            correctedViewMode   = correctedMode,
            clearHistoryID      = clearHistoryID,
        }
    end

    local seg = self.latestCurrentSegment
    if seg then
        local title = string.format("%s (%s)", seg.label or "Current Combat", FormatDuration(seg.duration or 0))
        return {
            kind              = "SAVED",
            title             = title,
            tooltipTitle      = title,
            segment           = seg,
            isOverall         = false,
            correctedViewMode = correctedMode,
            clearHistoryID    = clearHistoryID,
        }
    end

    if sawDamageInCurrentCombat then
        return {
            kind                = "NATIVE",
            title               = "Current Combat",
            tooltipTitle        = "Current Combat",
            session             = curType and select(1, ns.NativeMeterBridge:GetSession(curType)) or nil,
            sessionType         = curType,
            buildHoverSnapshots = true,
            correctedViewMode   = correctedMode,
            clearHistoryID      = clearHistoryID,
        }
    end

    return {
        kind              = "SAVED",
        title             = "Current Combat",
        tooltipTitle      = "Current Combat",
        segment           = nil,
        isOverall         = false,
        correctedViewMode = correctedMode,
        clearHistoryID    = clearHistoryID,
    }
end

--------------------------------------------------------------------------------
-- Domain Continuation Merging & Segment Persistence (Pre-UI Dispatch)
--------------------------------------------------------------------------------
function CombatHistoryClass:PackLocalActor(localData, guid, shortName, classFile, specIcon, total, dps, duration, curType, usedSessionID)
    local spells, procs, buffs = {}, {}, {}

    if localData and #(localData.entries or {}) > 0 then
        if ns.db and ns.db.filterPetHits and localData.grandTotal ~= nil then
            total = math.floor(localData.grandTotal + 0.5)
            dps = total / duration
        end
        for i = 1, #localData.entries do
            local e = localData.entries[i]
            local et = math.floor((ns.SafeNumber(e.total) or 0) + 0.5)
            spells[#spells + 1] = {
                name      = ns.SafeString(e.name) or "Attack",
                icon      = ns.SafeNumber(e.icon) or ns.SafeString(e.icon),
                total     = et,
                pct       = (total > 0) and ((et / total) * 100) or 0,
                school    = ns.SafeNumber(e.school) or 1,
                isPet     = ns.SafeBool(e.isPet),
                manaSpent = ns.SafeNumber(e.manaSpent),
            }
        end
    elseif total > 0 then
        local spellSessionType = (not usedSessionID) and curType or nil
        local rawSpells = ns.NativeMeterBridge:GetSourceSpells(spellSessionType, usedSessionID, guid, nil)
        local resolvedSpells, filteredTotal, _, resolveSecret = ns.NativeMeterBridge:ResolveNativeCombatSpells(rawSpells, total, true)
        spells = resolvedSpells or {}
        if (not resolveSecret) and ns.db and ns.db.filterPetHits and rawSpells and #rawSpells > 0 then
            total = filteredTotal or 0
            dps = total / duration
        end
    end

    for i = 1, #((localData and localData.procEntries) or {}) do
        local p = localData.procEntries[i]
        procs[#procs + 1] = {
            name  = ns.SafeString(p.name) or "Proc",
            icon  = ns.SafeNumber(p.icon) or ns.SafeString(p.icon),
            count = ns.SafeNumber(p.count) or 1,
        }
    end
    for i = 1, #((localData and localData.buffEntries) or {}) do
        local b = localData.buffEntries[i]
        local bt = math.floor((ns.SafeNumber(b.total) or 0) + 0.5)
        buffs[#buffs + 1] = {
            name  = ns.SafeString(b.name) or "Buff",
            icon  = ns.SafeNumber(b.icon) or ns.SafeString(b.icon),
            total = bt,
            pct   = (total > 0) and ((bt / total) * 100) or 0,
        }
    end

    local liveTL = localData and localData.timeline or nil
    if liveTL then
        liveTL.actorName = shortName
    end

    return {
        guid      = guid,
        name      = shortName,
        classFile = classFile,
        specIcon  = specIcon,
        isLocal   = true,
        total     = total,
        dps       = RoundTenth(dps),
        pct       = 0,
        spells    = spells,
        procs     = procs,
        buffs     = buffs,
        timeline  = self:SanitizeTimelineForSave(liveTL),
    }, liveTL
end

function CombatHistoryClass:GetContinuationActor(nativeSessionID, isLocal, guid, shortName)
    if not nativeSessionID or not ns.db or type(ns.db.combatHistory) ~= "table" then
        return nil, nil
    end
    local head = ns.db.combatHistory[1]
    if not head or head.nativeSessionID ~= nativeSessionID or head.epoch ~= self:GetActiveOverallEpoch() then
        return nil, nil
    end
    local prevActor = self:FindHistoryActorMatch(head, guid, shortName, isLocal)
    if not prevActor then
        return nil, nil
    end
    local prevTL = self:GetCachedActorTimeline(head.id, guid or shortName, prevActor.name) or prevActor.timeline
    return prevActor, prevTL
end

function CombatHistoryClass:MergeContinuationTimelines(prevTL, phaseTL, actorRec, fullDuration, prevDuration, subDuration)
    if not prevTL and not phaseTL then return nil end
    if not prevTL then
        phaseTL.duration = math.max(fullDuration, phaseTL.duration or 1.0)
        phaseTL.grandTotal = actorRec.total
        phaseTL.actorName = actorRec.name
        return phaseTL
    end
    local prevDur = math.max(1.0, prevDuration or prevTL.duration or 1.0)
    local subDur = math.max(1.0, subDuration or (phaseTL and phaseTL.duration) or 1.0)
    local offset = math.max(prevDur, fullDuration - subDur)
    local mergedDur = math.max(fullDuration, offset + subDur)

    local slices = { { tl = prevTL, shift = 0 } }
    if phaseTL then
        slices[#slices + 1] = { tl = phaseTL, shift = offset }
    end
    return self:StitchTimelineSlices(
        slices,
        actorRec.name,
        actorRec.total,
        actorRec.spells,
        actorRec.buffs,
        actorRec.procs,
        actorRec.isLocal,
        mergedDur
    )
end

function CombatHistoryClass:MergeContinuationActor(prevActor, prevTL, actorRec, liveTL, duration, prevDuration, subDur)
    actorRec.procs = ns.MergeProcEntries(prevActor.procs, actorRec.procs)
    actorRec.buffs = ns.MergeBuffEntries(actorRec.total, prevActor.buffs, actorRec.buffs)
    actorRec.untrackedGroup = ((not actorRec.isLocal) and (prevActor.untrackedGroup == true) and (actorRec.untrackedGroup == true)) or nil
    local mergedTL = self:MergeContinuationTimelines(prevTL, liveTL, actorRec, duration, prevDuration, subDur)
    actorRec.timeline = actorRec.isLocal and self:SanitizeTimelineForSave(mergedTL) or mergedTL
    return mergedTL
end

-- Invoked by `CombatController:FinalizeCombatSession` BEFORE UI module dispatch!
function CombatHistoryClass:RecordAndEnrichReport(report)
    if not ns.db or not report then return nil end
    if (not report.hasGroupDamage) and ((report.grandTotal or 0) <= 0) then
        return nil
    end
    ns.db.combatHistory = ns.db.combatHistory or {}

    local nativeID = report.nativeSessionID
    local curType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    local session = report.resolvedSession or (curType and select(1, ns.NativeMeterBridge:GetSession(curType))) or nil
    local usedSessionID = report.resolvedSessionID

    local t0 = (self.combatStartTime > 0) and self.combatStartTime or (GetTime() - 1.0)
    local t1 = (self.combatEndTime >= t0) and self.combatEndTime or GetTime()
    local subDur = math.max(1.0, t1 - t0)
    local durSessionType = (not usedSessionID) and curType or nil
    local duration = self:GetNativeDuration(session, durSessionType)
        or (report.timeline and ns.SafeNumber(report.timeline.duration))
        or subDur
    duration = math.max(1.0, duration)

    local history = ns.db.combatHistory
    local head = history[1]
    local isContinuation = (nativeID ~= nil
        and head ~= nil
        and head.nativeSessionID == nativeID
        and head.epoch == self:GetActiveOverallEpoch())

    local sources = (session and not ns.IsSecret(session.combatSources) and type(session.combatSources) == "table")
        and session.combatSources or {}

    local actors = {}
    local memTimelineMap = {}
    local groupTotal = 0
    local maxActorTotal = 0
    local sawLocal = false
    local mergedLocalActor = nil
    local mergedLocalLiveTL = nil

    for i = 1, #sources do
        local s = sources[i]
        if not ns.IsSecret(s) and type(s) == "table" and not ns.IsSecret(s.totalAmount) then
            local isLocal = ns.SafeBool(s.isLocalPlayer)
            local guid = ns.SafeString(s.sourceGUID)
            local creatureID = ns.SafeNumber(s.sourceCreatureID)
            local shortName = ns.ShortPlayerName(s.name)
                or (isLocal and ns.ShortPlayerName(ns.SafeUnitName("player")))
                or "Player"
            local classFile = ns.SafeString(s.classFilename)
            local specIcon = ns.SafeNumber(s.specIconID)
            local total = math.floor((ns.SafeNumber(s.totalAmount) or 0) + 0.5)
            local dps = ns.SafeNumber(s.amountPerSecond) or (total / duration)
            local prevActor, prevTL = nil, nil
            if isContinuation then
                prevActor, prevTL = self:GetContinuationActor(nativeID, isLocal, guid, shortName)
            end

            local actorRec, liveTL
            if isLocal then
                sawLocal = true
                actorRec, liveTL = self:PackLocalActor(report, guid, shortName, classFile, specIcon, total, dps, duration, curType, usedSessionID)
            else
                local spellSessionType = (not usedSessionID) and curType or nil
                local rawSpells = ns.NativeMeterBridge:GetSourceSpells(spellSessionType, usedSessionID, guid, creatureID)
                local resolvedSpells, filteredTotal, _, resolveSecret = ns.NativeMeterBridge:ResolveNativeCombatSpells(rawSpells, total, false)
                local spells = resolvedSpells or {}
                if (not resolveSecret) and ns.db and ns.db.filterPetHits and rawSpells and #rawSpells > 0 then
                    total = filteredTotal or 0
                    dps = total / duration
                end

                local phaseSpells, phaseTotal = spells, total
                if prevActor then
                    phaseSpells, phaseTotal = ns.NativeMeterBridge:ComputeDeltaSpells(spells, prevActor.spells)
                end

                local tlDur = isContinuation and subDur or duration
                local trackedGroupMember, resolvedClass, rawProcs, rawBuffs, groupTL = false, classFile, nil, nil, nil
                if report.BuildGroupActorBundle then
                    trackedGroupMember, resolvedClass, rawProcs, rawBuffs, groupTL =
                        report:BuildGroupActorBundle(guid, shortName, classFile, phaseSpells, phaseTotal, tlDur, t0, t1)
                end
                classFile = resolvedClass or classFile

                local procs, buffs = {}, {}
                for pIdx = 1, #(rawProcs or {}) do
                    local p = rawProcs[pIdx]
                    if p.count and p.count > 0 then
                        procs[#procs + 1] = {
                            name  = p.name,
                            icon  = ns.SafeNumber(p.icon) or ns.SafeString(p.icon),
                            count = p.count,
                        }
                    end
                end
                for bIdx = 1, #(rawBuffs or {}) do
                    local b = rawBuffs[bIdx]
                    buffs[#buffs + 1] = {
                        name  = b.name,
                        icon  = ns.SafeNumber(b.icon) or ns.SafeString(b.icon),
                        total = b.total,
                        pct   = (total > 0) and ((b.total / total) * 100) or 0,
                    }
                end
                liveTL = groupTL

                actorRec = {
                    guid           = guid,
                    name           = shortName,
                    classFile      = classFile,
                    specIcon       = specIcon,
                    isLocal        = false,
                    untrackedGroup = (not trackedGroupMember) or nil,
                    total          = total,
                    dps            = RoundTenth(dps),
                    pct            = 0,
                    spells         = spells,
                    procs          = procs,
                    buffs          = buffs,
                    timeline       = liveTL,
                }
            end

            if isContinuation and prevActor and actorRec then
                liveTL = self:MergeContinuationActor(prevActor, prevTL, actorRec, liveTL, duration, head.duration, subDur)
            end

            if actorRec and actorRec.total > 0 then
                if actorRec.isLocal then
                    mergedLocalActor = actorRec
                    mergedLocalLiveTL = liveTL
                end
                groupTotal = groupTotal + actorRec.total
                if actorRec.total > maxActorTotal then maxActorTotal = actorRec.total end
                actors[#actors + 1] = actorRec
                if liveTL then
                    memTimelineMap[actorRec.guid or actorRec.name] = liveTL
                    memTimelineMap[actorRec.name] = liveTL
                end
            end
        end
    end

    if not sawLocal and (report.grandTotal or 0) > 0 then
        local myName = ns.ShortPlayerName(ns.SafeUnitName("player")) or "You"
        local myGUID = UnitGUID and ns.SafeString(select(2, pcall(UnitGUID, "player"))) or nil
        local myClass = UnitClass and ns.SafeString(select(3, pcall(UnitClass, "player"))) or nil
        local myTotal = math.floor((report.grandTotal or 0) + 0.5)
        local actorRec, liveTL = self:PackLocalActor(report, myGUID, myName, myClass, nil, myTotal, myTotal / duration, duration, curType, usedSessionID)
        if isContinuation then
            local prevActor, prevTL = self:GetContinuationActor(nativeID, true, myGUID, myName)
            if prevActor then
                liveTL = self:MergeContinuationActor(prevActor, prevTL, actorRec, liveTL, duration, head.duration, subDur)
            end
        end
        if actorRec.total > 0 then
            mergedLocalActor = actorRec
            mergedLocalLiveTL = liveTL
            groupTotal = groupTotal + actorRec.total
            if actorRec.total > maxActorTotal then maxActorTotal = actorRec.total end
            actors[#actors + 1] = actorRec
            if liveTL then
                if myGUID then memTimelineMap[myGUID] = liveTL end
                memTimelineMap[myName] = liveTL
            end
        end
    end

    if #actors == 0 or groupTotal <= 0 then return nil end

    local updateInPlace = false
    if isContinuation then
        if groupTotal > (head.totalDamage or 0) then
            updateInPlace = true
        else
            return nil
        end
    elseif nativeID and nativeID == self.lastFinalizedSessionID then
        return nil
    end
    if nativeID then
        self.lastFinalizedSessionID = nativeID
    end

    table.sort(actors, ns.SortByTotalDesc)
    local persistAllActorTimelines = (#actors <= MAX_PERSISTED_PARTY_ACTORS)
    for i = 1, #actors do
        local a = actors[i]
        a.pct = (groupTotal > 0) and ((a.total / groupTotal) * 100) or 0
        if not persistAllActorTimelines and not a.isLocal then
            a.timeline = nil
        elseif not a.isLocal and a.timeline then
            a.timeline = self:SanitizeTimelineForSave(a.timeline)
        end
    end

    local segLabel = ns.SafeString(report.enemyName)
        or (session and ns.SafeString(session.name))
        or (isContinuation and head and head.label)
        or self.currentInstanceName
        or "Combat"
    if segLabel == "" then segLabel = "Combat" end

    local segID
    if updateInPlace and head then
        segID = head.id
    else
        segID = (time and time() or 0) * 1000 + math.floor((GetTime() * 100) % 1000)
        if head and head.id == segID then
            segID = segID + 1
        end
    end

    local segment = {
        id              = segID,
        nativeSessionID = nativeID,
        epoch           = self:GetActiveOverallEpoch(),
        label           = segLabel,
        timeStr         = (updateInPlace and head and head.timeStr) or (date and date("%H:%M")) or "",
        duration        = math.floor(duration * 10 + 0.5) / 10,
        totalDamage     = groupTotal,
        maxDamage       = math.max(1, maxActorTotal),
        actors          = actors,
    }

    self.latestCurrentSegment = segment
    self.sessionTimelines[segID] = memTimelineMap
    if updateInPlace then
        history[1] = segment
    else
        table.insert(history, 1, segment)
    end

    while #history > MAX_SAVED_COMBATS do
        local dropped = table.remove(history)
        if dropped and dropped.id then
            self.sessionTimelines[dropped.id] = nil
        end
    end

    if isContinuation and mergedLocalActor then
        report.mergedProcEntries = mergedLocalActor.procs
        report.mergedBuffEntries = mergedLocalActor.buffs
        if mergedLocalLiveTL then
            report.timeline = mergedLocalLiveTL
        end
    elseif mergedLocalLiveTL then
        report.timeline = mergedLocalLiveTL
    end

    return segment
end

--------------------------------------------------------------------------------
-- Data Reset, Combat Lifecycle & Instance Lockout / Disjoint-Party Tracking
--------------------------------------------------------------------------------
function CombatHistoryClass:ResetAllData()
    if ns.db then
        if type(ns.db.combatHistory) == "table" then
            wipe(ns.db.combatHistory)
        end
        ns.db.overallEpoch = (ns.db.overallEpoch or 1) + 1
    end
    wipe(self.sessionTimelines)
    self.reloggedWithSavedEpoch = false
    self.latestCurrentSegment = nil
    self.lastFinalizedSessionID = nil

    if C_DamageMeter and C_DamageMeter.ResetAllCombatSessions then
        if self.inCombat then
            local ok = pcall(C_DamageMeter.ResetAllCombatSessions)
            if not ok then
                self.pendingNativeReset = true
            end
        else
            pcall(C_DamageMeter.ResetAllCombatSessions)
        end
    end
    if ns.CombatController and ns.CombatController.OnMeterReset then
        ns.CombatController:OnMeterReset()
    end
end

function CombatHistoryClass:OnCombatStart(now)
    self.inCombat = true
    self.combatStartTime = now or GetTime()
    self.latestCurrentSegment = nil
end

function CombatHistoryClass:OnCombatResume(now)
    self.inCombat = true
    if self.combatStartTime <= 0 then
        self.combatStartTime = now or GetTime()
    end
end

function CombatHistoryClass:OnCombatEnd(endNow)
    self.inCombat = false
    self.combatEndTime = endNow or GetTime()

    if self.pendingNativeReset and C_DamageMeter and C_DamageMeter.ResetAllCombatSessions then
        self.pendingNativeReset = false
        pcall(C_DamageMeter.ResetAllCombatSessions)
        if ns.CombatController and ns.CombatController.OnMeterReset then
            ns.CombatController:OnMeterReset()
        end
    end
end

function CombatHistoryClass:OnMeterReset()
    if ns.db then
        ns.db.overallEpoch = (ns.db.overallEpoch or 1) + 1
    end
    self.reloggedWithSavedEpoch = false
    self.latestCurrentSegment = nil
    self.lastFinalizedSessionID = nil
end

local function CollectCurrentTeammateGUIDs()
    local inRaid = IsInRaid and ns.SafeBool(select(2, pcall(IsInRaid))) or false
    local inGroup = IsInGroup and ns.SafeBool(select(2, pcall(IsInGroup))) or false
    if not inRaid and not inGroup then
        return false, nil
    end
    local prefix = inRaid and "raid" or "party"
    local count = 0
    if inRaid then
        local okN, n = pcall(GetNumGroupMembers or function() return 0 end)
        count = okN and (ns.SafeNumber(n) or 0) or 0
    else
        local okN, n = pcall(GetNumSubgroupMembers or function() return 4 end)
        count = math.min(4, okN and (ns.SafeNumber(n) or 4) or 4)
    end
    local guids = nil
    for i = 1, count do
        local unit = prefix .. i
        local okE, exists = pcall(UnitExists, unit)
        if okE and ns.SafeBool(exists) then
            local isMe = UnitIsUnit and ns.SafeBool(select(2, pcall(UnitIsUnit, unit, "player"))) or false
            if not isMe and UnitGUID then
                local okG, g = pcall(UnitGUID, unit)
                local guid = okG and ns.SafeString(g) or nil
                if guid and guid ~= "" then
                    guids = guids or {}
                    guids[guid] = true
                end
            end
        end
    end
    return true, guids
end

local function GetActiveSavedLockoutID(instName, diffID)
    if not instName or instName == "" or not GetNumSavedInstances or not GetSavedInstanceInfo then
        return nil
    end
    local okN, num = pcall(GetNumSavedInstances)
    local n = okN and (ns.SafeNumber(num) or 0) or 0
    local matchedAnyDiff = nil
    for i = 1, n do
        local okS, name, lockoutID, _, savedDiff, locked, extended = pcall(GetSavedInstanceInfo, i)
        if okS and (ns.SafeBool(locked) or ns.SafeBool(extended)) then
            local sName = ns.SafeString(name)
            local sID = ns.SafeNumber(lockoutID)
            local sDiff = ns.SafeNumber(savedDiff) or 0
            if sName == instName and sID and sID > 0 then
                if diffID and diffID > 0 and sDiff > 0 and sDiff == diffID then
                    return sID
                end
                matchedAnyDiff = matchedAnyDiff or sID
            end
        end
    end
    return matchedAnyDiff
end

function CombatHistoryClass:IsSameUnresetInstance(prev, instType, mapID, diffID, instName, lockoutID)
    if type(prev) ~= "table" then return false end
    if prev.instType and instType and prev.instType ~= instType then
        return false
    end

    local prevMap = ns.SafeNumber(prev.mapID) or 0
    if prevMap > 0 and mapID > 0 then
        if prevMap ~= mapID then return false end
    elseif prev.name and prev.name ~= "" and instName and instName ~= "" then
        if prev.name ~= instName then return false end
    end

    local prevDiff = ns.SafeNumber(prev.diffID) or 0
    if prevDiff > 0 and diffID > 0 and prevDiff ~= diffID then
        return false
    end

    local prevLockout = ns.SafeNumber(prev.lockoutID)
    if prevLockout and prevLockout > 0 and lockoutID and lockoutID > 0 then
        return prevLockout == lockoutID
    end

    if prev.wasGrouped and type(prev.memberGUIDs) == "table" and next(prev.memberGUIDs) ~= nil then
        local curGrouped, curGUIDs = CollectCurrentTeammateGUIDs()
        if curGrouped and curGUIDs and next(curGUIDs) ~= nil then
            local anyShared = false
            for g in pairs(curGUIDs) do
                if prev.memberGUIDs[g] then
                    anyShared = true
                    break
                end
            end
            if not anyShared then
                return false
            end
        end
    end

    return true
end

function CombatHistoryClass:EnrichLastInstanceRecord(instType, mapID, diffID, instName, lockoutID)
    if not ns.db then return end
    local rec = ns.db.lastInstance
    if type(rec) ~= "table" then
        rec = {}
        ns.db.lastInstance = rec
    end
    if instType and instType ~= "none" then rec.instType = instType end
    if mapID and mapID > 0 then rec.mapID = mapID end
    if diffID and diffID > 0 then rec.diffID = diffID end
    if instName and instName ~= "" and (not rec.mapID or rec.mapID == 0 or mapID == rec.mapID) then
        rec.name = instName
    end
    if lockoutID and lockoutID > 0 then rec.lockoutID = lockoutID end

    local curGrouped, curGUIDs = CollectCurrentTeammateGUIDs()
    if curGrouped then
        rec.wasGrouped = true
        if curGUIDs then
            rec.memberGUIDs = type(rec.memberGUIDs) == "table" and rec.memberGUIDs or {}
            for g in pairs(curGUIDs) do
                rec.memberGUIDs[g] = true
            end
        end
    end
end

function CombatHistoryClass:CheckZoneAndInstance(event, isInitialLogin, isReloadingUi)
    if not ns.db or not IsInInstance then return end

    local okI, rawIn, rawType = pcall(IsInInstance)
    local instType = okI and ns.SafeString(rawType) or "none"
    local nowInInst = okI and ns.SafeBool(rawIn) and instType ~= "none"
        and (instType == "party" or instType == "raid" or instType == "scenario" or instType == "pvp" or instType == "arena")

    local instName, diffID, mapID = nil, 0, 0
    if nowInInst and GetInstanceInfo then
        local okInfo, name, _, dID, _, _, _, _, mID = pcall(GetInstanceInfo)
        if okInfo then
            instName = ns.SafeString(name)
            diffID = ns.SafeNumber(dID) or 0
            mapID = ns.SafeNumber(mID) or 0
        end
    end

    local lockoutID = nowInInst and GetActiveSavedLockoutID(instName, diffID) or nil
    local sameUnreset = nowInInst
        and (not self.pendingLFGInstanceEntry)
        and self:IsSameUnresetInstance(ns.db.lastInstance, instType, mapID, diffID, instName, lockoutID)

    -- Fix P1-1: On a fresh game login (`isInitialLogin and not isReloadingUi`), ONLY preserve
    -- `overallEpoch` / `reloggedWithSavedEpoch` when actually logging in inside the same unreset
    -- instance; logging in out in the world starts a clean epoch for the new game session!
    if event == "PLAYER_ENTERING_WORLD" and isInitialLogin and not isReloadingUi then
        self.latestCurrentSegment = nil
        self.lastFinalizedSessionID = nil
        if nowInInst and sameUnreset then
            self.reloggedWithSavedEpoch = true
        else
            ns.db.overallEpoch = (ns.db.overallEpoch or 1) + 1
            self.reloggedWithSavedEpoch = false
        end
    end

    local wasInInstanceNow = self.inInstance
    local prevInstType = self.lastKnownInstanceType
    local firstSessionCheck = not self.checkedZoneThisSession
    self.checkedZoneThisSession = true
    self.inInstance = nowInInst
    self.lastKnownInstanceType = nowInInst and instType or "none"
    self.currentInstanceName = instName

    if nowInInst then
        if not wasInInstanceNow and RequestRaidInfo then
            pcall(RequestRaidInfo)
        end
        self.pendingLFGInstanceEntry = false

        local isNewInstanceEntry = not sameUnreset
        if isNewInstanceEntry then
            ns.db.lastInstance = nil
        end
        self:EnrichLastInstanceRecord(instType, mapID, diffID, instName, lockoutID)

        if isNewInstanceEntry then
            self:NotifyZoneObserver({
                action         = "NEW_INSTANCE",
                instName       = instName,
                resetRequested = (ns.db.meterResetOnInstance == true),
            })
        elseif firstSessionCheck or not wasInInstanceNow then
            self:NotifyZoneObserver({
                action   = "RESUME_INSTANCE",
                instName = instName,
            })
        else
            self:NotifyZoneObserver({
                action   = "INSTANCE_REFRESH",
                instName = instName,
            })
        end
    else
        if wasInInstanceNow and (prevInstType == "pvp" or prevInstType == "arena") then
            ns.db.lastInstance = nil
        end
        if firstSessionCheck then
            self:NotifyZoneObserver({ action = "WORLD_INIT" })
        elseif wasInInstanceNow then
            self:NotifyZoneObserver({ action = "LEFT_INSTANCE" })
        else
            self:NotifyZoneObserver({ action = "WORLD_REFRESH" })
        end
    end
end

function CombatHistoryClass:RegisterEvents()
    if not self.evFrame then return end
    SafeRegister(self.evFrame, "PLAYER_ENTERING_WORLD")
    SafeRegister(self.evFrame, "ZONE_CHANGED_NEW_AREA")
    SafeRegister(self.evFrame, "GROUP_ROSTER_UPDATE")
    SafeRegister(self.evFrame, "CHAT_MSG_SYSTEM")
    SafeRegister(self.evFrame, "LFG_PROPOSAL_SUCCEEDED")
    SafeRegister(self.evFrame, "UPDATE_INSTANCE_INFO")
end

function CombatHistoryClass:SetActive(activeFlag)
    if not activeFlag then
        self.inCombat = false
        self.pendingNativeReset = false
        self.pendingLFGInstanceEntry = false
        if self.evFrame then
            self.evFrame:UnregisterAllEvents()
        end
    else
        self.inCombat = ns.IsCombatActive()
        if self.inCombat then
            self.combatStartTime = GetTime()
        end
        self.checkedZoneThisSession = false
        self:RegisterEvents()
        self:CheckZoneAndInstance("ZONE_SYNC", false, false)
    end
end

function CombatHistoryClass:Bootstrap()
    if not ns.db then return end
    if type(ns.db.combatHistory) ~= "table" then
        ns.db.combatHistory = {}
    end
    ns.db.overallEpoch = ns.db.overallEpoch or 1

    self.latestCurrentSegment = ns.db.combatHistory[1] or nil
    self.inCombat = ns.IsCombatActive()
    if self.inCombat then
        self.combatStartTime = GetTime()
    else
        self.lastFinalizedSessionID = select(1, ns.NativeMeterBridge:GetLatestSessionID())
    end

    if not self.resetSuccessPattern and type(INSTANCE_RESET_SUCCESS) == "string" and INSTANCE_RESET_SUCCESS ~= "" then
        local tokStart, tokEnd = INSTANCE_RESET_SUCCESS:find("%%%d*%$?s")
        if tokStart and tokEnd then
            local pre = INSTANCE_RESET_SUCCESS:sub(1, tokStart - 1)
            local post = INSTANCE_RESET_SUCCESS:sub(tokEnd + 1)
            local function esc(s)
                return (s:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
            end
            self.resetSuccessPattern = "^" .. esc(pre) .. "(.+)" .. esc(post) .. "$"
        end
    end

    if not self.evFrame then
        local hist = self
        self.evFrame = CreateFrame("Frame")
        self.evFrame:SetScript("OnEvent", function(_, event, a1, a2)
            if event == "PLAYER_ENTERING_WORLD" then
                hist:CheckZoneAndInstance(event, ns.SafeBool(a1), ns.SafeBool(a2))
            elseif event == "ZONE_CHANGED_NEW_AREA" then
                hist:CheckZoneAndInstance(event, false, false)
            elseif event == "GROUP_ROSTER_UPDATE" then
                if hist.inInstance and ns.db and type(ns.db.lastInstance) == "table" then
                    hist:EnrichLastInstanceRecord(nil, nil, nil, nil, nil)
                end
            elseif event == "LFG_PROPOSAL_SUCCEEDED" then
                hist.pendingLFGInstanceEntry = true
            elseif event == "UPDATE_INSTANCE_INFO" then
                if hist.inInstance and ns.db and type(ns.db.lastInstance) == "table" then
                    local lid = GetActiveSavedLockoutID(hist.currentInstanceName or ns.db.lastInstance.name, ns.db.lastInstance.diffID)
                    if lid then
                        ns.db.lastInstance.lockoutID = lid
                    end
                end
            elseif event == "CHAT_MSG_SYSTEM" then
                local msg = ns.SafeString(a1)
                if msg and hist.resetSuccessPattern and ns.db and type(ns.db.lastInstance) == "table" then
                    local resetName = msg:match(hist.resetSuccessPattern)
                    if resetName then
                        resetName = resetName:match("^%s*(.-)%s*$") or resetName
                        local savedName = ns.db.lastInstance.name
                        if not savedName or savedName == "" or savedName:lower() == resetName:lower() then
                            ns.db.lastInstance = nil
                        end
                    end
                end
            end
        end)
    end

    self:RegisterEvents()
end

ns.CombatHistory = CombatHistoryClass:New()
