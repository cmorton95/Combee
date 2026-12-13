local ADDON, ns = ...

--------------------------------------------------------------------------------
-- TimelineBuilder — View-Model Projector & Smoothed DPS Curve Modeler
--
-- Projects pure domain state from `CombatLedger` into UI-ready timeline
-- snapshots and Gaussian-KDE smoothed DPS curve models:
--   • `SetLastSnapshot` / `GetLastSnapshot`: holds latest recorded fight snapshot
--   • `BuildLocalSnapshot`: exact per-hit & per-miss local player tracks
--   • `BuildGroupTimelineFromEvents` / `BuildGroupActorSnapshot`: cast-profile
--     & cadence reconstruction for party/raid actors
--   • `BuildGraphModel` / `EvaluateCurveAt`: continuous rolling DPS curve +
--     0.05s micro-clustered action markers for `TimelineGraphView`
--------------------------------------------------------------------------------

local Clamp              = ns.Clamp
local CanonicalSpellName = ns.CanonicalSpellName
local SpellCatalog       = ns.SpellCatalog

local TimelineBuilderClass = ns.Class("TimelineBuilder")
ns.TimelineBuilderClass = TimelineBuilderClass

function TimelineBuilderClass:Init()
    self.lastSnapshot = nil
end

function TimelineBuilderClass:SetLastSnapshot(snapshot)
    self.lastSnapshot = snapshot
end

function TimelineBuilderClass:GetLastSnapshot()
    return self.lastSnapshot
end

--------------------------------------------------------------------------------
-- Internal Helpers: Hit Sorting & Group Timestamp Synthesis
--------------------------------------------------------------------------------
local function SortTimelineHits(a, b)
    if a.t ~= b.t then
        return a.t < b.t
    end
    return (not a.isMiss) and (b.isMiss == true)
end

local function CloneNumericArray(arr)
    local copy = {}
    for i = 1, #arr do
        copy[i] = arr[i]
    end
    return copy
end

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
    local sortedTimes = (#castTimes > 1) and CloneNumericArray(castTimes) or castTimes
    if #sortedTimes > 1 then
        table.sort(sortedTimes)
    end

    if not isDot then
        local perHit = math.floor(((totalDmg or 0) / #sortedTimes) + 0.5)
        for i = 1, #sortedTimes do
            hits[#hits + 1] = {
                t      = Clamp((sortedTimes[i] or t0) - t0, 0, dur),
                damage = perHit,
                isCrit = false,
            }
        end
        return hits
    end

    local period = math.max(0.5, dotPeriod or 3.0)
    local maxDur = math.max(period, dotDuration or 15.0)
    local rawPoints = {}
    for i = 1, #sortedTimes do
        local ct = sortedTimes[i] or t0
        local nextCast = sortedTimes[i + 1]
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

--------------------------------------------------------------------------------
-- Shared Buff & Proc Track Builder
--------------------------------------------------------------------------------
function TimelineBuilderClass:BuildBuffAndProcTracks(buffMap, buffEntries, procEvents, procEntries, t0, t1, duration)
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

--------------------------------------------------------------------------------
-- Local Player Exact Timeline Snapshot (Queries CombatLedger)
--------------------------------------------------------------------------------
function TimelineBuilderClass:BuildLocalSnapshot(ledger, damageEntries, grandTotal, procEntries, buffEntries, healEntries, healTotal, manaStats)
    local t0, t1, duration = ledger:GetEffectiveBounds("player")

    local allocatedEvents = ledger:AllocateDamageTotals("player", damageEntries or {})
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
    local missEvents = ledger:GetMissEvents("player")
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
            name      = e.name,
            icon      = e.icon,
            total     = e.total or 0,
            school    = e.school or 1,
            manaSpent = ns.SafeNumber(e.manaSpent) or 0,
            hits      = hits,
        }
    end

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

    local healHitsByCanon = {}
    for i = 1, #ledger.events do
        local ev = ledger.events[i]
        if ev.kind == "HEAL" and ev:BelongsToLocalPlayer() and (ev.timestamp or 0) >= (t0 - 0.5) and (ev.timestamp or 0) <= (t1 + 0.5) then
            local canon = CanonicalSpellName(ev.spellName)
            local list = healHitsByCanon[canon]
            if not list then
                list = {}
                healHitsByCanon[canon] = list
            end
            list[#list + 1] = ev
        end
    end

    local healTracks = {}
    local consumedHealCanons = {}
    for i = 1, #(healEntries or {}) do
        local he = healEntries[i]
        local canon = CanonicalSpellName(he.name)
        local tot = he.total or 0
        local hits = {}
        local rawList = (not consumedHealCanons[canon]) and healHitsByCanon[canon] or nil
        if rawList and #rawList > 0 then
            consumedHealCanons[canon] = true
            local weightSum = 0
            for j = 1, #rawList do
                weightSum = weightSum + (rawList[j].isCrit and 1.5 or 1.0)
            end
            for j = 1, #rawList do
                local ev = rawList[j]
                local w = ev.isCrit and 1.5 or 1.0
                ev.resolvedHeal = (weightSum > 0) and (tot * (w / weightSum)) or 0
                hits[#hits + 1] = ev:ToTimelineHit(t0, duration)
            end
            table.sort(hits, SortTimelineHits)
        elseif tot > 0 then
            local _, hMeta = SpellCatalog:ClassifyHeal(he.name)
            local step = (hMeta and hMeta.period) or 3.0
            hits = BuildEstimatedCadenceHits(tot, 0, duration, duration, step, nil, (i - 1) * 0.13)
            for j = 1, #hits do
                hits[j].isHeal = true
            end
        end
        healTracks[#healTracks + 1] = {
            name              = he.name,
            icon              = he.icon,
            total             = tot,
            manaSpent         = ns.SafeNumber(he.manaSpent) or 0,
            overheal          = ns.SafeNumber(he.overheal) or 0,
            overhealPct       = ns.SafeNumber(he.overhealPct) or 0,
            wastedMana        = ns.SafeNumber(he.wastedMana) or 0,
            overhealEstimated = (he.overhealEstimated == true) or nil,
            hits              = hits,
        }
    end

    local _, _, procEvents = ledger:GetProcSummary("player")
    local buffTracks, procTracks = self:BuildBuffAndProcTracks(
        ledger:GetBuffMap("player"),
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
        healTotal    = healTotal or 0,
        manaStats    = manaStats,
        damageTracks = damageTracks,
        healTracks   = healTracks,
        buffTracks   = buffTracks,
        procTracks   = procTracks,
    }
end

--------------------------------------------------------------------------------
-- Group Actor Cast-Profile & Cadence Timeline Reconstruction
--------------------------------------------------------------------------------
function TimelineBuilderClass:BuildGroupTimelineFromEvents(spec)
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
                            local diff = math.abs((pendingCastTime[i].castDuration or expectedDur) - expectedDur)
                            candidates[#candidates + 1] = {
                                idx    = i,
                                bucket = math.floor(diff * 25 + 0.5), -- strictly transitive 0.04s buckets!
                            }
                        end
                    end
                    table.sort(candidates, function(a, b)
                        if a.bucket ~= b.bucket then return a.bucket < b.bucket end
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

    local buffTracks, procTracks = self:BuildBuffAndProcTracks(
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

function TimelineBuilderClass:BuildGroupActorSnapshot(ledger, actorKey, actorName, actorState, duration, actorTotal, spells, procList, buffList, t0, t1)
    return self:BuildGroupTimelineFromEvents({
        actorName  = actorName,
        actorState = actorState,
        duration   = duration,
        actorTotal = actorTotal,
        spells     = spells,
        castEvents = ledger:GetCastEvents(actorKey),
        procEvents = ledger:GetProcEvents(actorKey),
        procList   = procList,
        buffMap    = ledger:GetBuffMap(actorKey),
        buffList   = buffList,
        t0         = t0 or ledger.startTime,
        t1         = t1 or ledger.endTime,
    })
end

--------------------------------------------------------------------------------
-- Smoothed Gaussian-KDE DPS Curve & Micro-Clustered Action Graph Model
--------------------------------------------------------------------------------
local function ApproxNormalCDF(z)
    if z <= -8 then return 0 end
    if z >= 8 then return 1 end
    return 1.0 / (1.0 + math.exp(-1.702 * z))
end

local function EvaluateSamplesAt(samples, sampleDt, dur, t)
    local n = #samples
    if n == 0 then return 0, 0 end
    if n == 1 or sampleDt <= 0 then
        return samples[1].dps or 0, samples[1].cumDPS or 0
    end
    local clamped = Clamp(t, 0, dur)
    local pos = (clamped / sampleDt) + 1.0
    local idx = Clamp(math.floor(pos), 1, n - 1)
    local frac = Clamp(pos - idx, 0, 1)
    local s1 = samples[idx]
    local s2 = samples[idx + 1]
    local dps = s1.dps + (s2.dps - s1.dps) * frac
    local cum = s1.cumDPS + (s2.cumDPS - s1.cumDPS) * frac
    return dps, cum
end

function TimelineBuilderClass:EvaluateCurveAt(graphModel, t)
    if not graphModel or not graphModel.samples then return 0, 0 end
    return EvaluateSamplesAt(graphModel.samples, graphModel.sampleDt or 0, graphModel.duration or 1, t)
end

local function MergeClusterExtra(cur, extra)
    if not cur.extras then
        cur.extras = { extra }
        return
    end
    for i = 1, #cur.extras do
        local ex = cur.extras[i]
        if ex.kind == extra.kind and ex.name == extra.name then
            ex.hitCount = (ex.hitCount or 1) + (extra.hitCount or 1)
            ex.damage = (ex.damage or 0) + (extra.damage or 0)
            if extra.isCrit then ex.isCrit = true end
            return
        end
    end
    cur.extras[#cur.extras + 1] = extra
end

function TimelineBuilderClass:BuildGraphModel(data, metricMode)
    if not data then return nil end
    local isHPS = (metricMode == "HPS")
    local dur = math.max(1.0, data.duration or 1.0)
    local totalVal = isHPS and (data.healTotal or 0) or (data.grandTotal or 0)
    local avgDPS = totalVal / dur

    local impulses = {}
    local rawEvents = {}
    local procTimesByName = {}

    local sourceTracks = isHPS and (data.healTracks or {}) or (data.damageTracks or {})
    for _, dt in ipairs(sourceTracks) do
        local name = dt.name or (isHPS and "Heal" or "Attack")
        local meta = (not isHPS) and SpellCatalog:GetTimelineMeta(name) or nil
        local isAuto = (not isHPS) and SpellCatalog:IsAutoAttackName(name)
        local isPassiveOrPureDot = (meta and (meta.isPassive or (meta.isDot and not meta.hasDirectHit))) == true

        for _, hit in ipairs(dt.hits or {}) do
            local t = Clamp(ns.SafeNumber(hit.t) or 0, 0, dur)
            local dmg = ns.SafeNumber(hit.damage) or 0
            local isMiss = (not isHPS) and (hit.isMiss == true)
            local isCrit = (not isMiss) and (hit.isCrit == true)
            local isEst = (hit.isEstimated == true)

            if (not isMiss) and dmg > 0 then
                impulses[#impulses + 1] = { t = t, dmg = dmg }
            end

            local isRoutine = (not isCrit) and (not isMiss) and (isAuto or isEst or isPassiveOrPureDot)
            local prio
            if isCrit then
                prio = (isAuto or isPassiveOrPureDot) and 4.4 or 6.0
            elseif isMiss then
                prio = isAuto and 3.4 or 5.2
            elseif not isRoutine then
                prio = 5.0
            elseif isAuto and not isEst then
                prio = 2.0
            else
                prio = 1.0
            end

            rawEvents[#rawEvents + 1] = {
                t           = t,
                tBucket     = math.floor(t * 2000 + 0.5),
                kind        = isHPS and "heal" or (isMiss and "miss" or "damage"),
                name        = name,
                icon        = dt.icon,
                school      = dt.school or 1,
                damage      = dmg,
                rawAmount   = hit.rawAmount,
                isCrit      = isCrit,
                isMiss      = isMiss,
                missType    = hit.missType,
                isEstimated = isEst,
                isRoutine   = isRoutine,
                targetType  = hit.targetType,
                targetName  = hit.targetName,
                priority    = prio,
                seq         = #rawEvents + 1,
            }
        end
    end

    for _, pt in ipairs(data.procTracks or {}) do
        local pName = pt.name or "Proc"
        local pList = procTimesByName[pName]
        if not pList then
            pList = {}
            procTimesByName[pName] = pList
        end
        for _, ptTime in ipairs(pt.points or {}) do
            local t = Clamp(ns.SafeNumber(ptTime) or 0, 0, dur)
            pList[#pList + 1] = t
            rawEvents[#rawEvents + 1] = {
                t         = t,
                tBucket   = math.floor(t * 2000 + 0.5),
                kind      = "proc",
                name      = pName,
                icon      = pt.icon,
                count     = pt.count or 1,
                damage    = 0,
                isRoutine = false,
                priority  = 4.7,
                seq       = #rawEvents + 1,
            }
        end
    end

    for _, bt in ipairs(data.buffTracks or {}) do
        local bName = bt.name or "Buff"
        local pList = procTimesByName[bName]
        for _, iv in ipairs(bt.intervals or {}) do
            local s = ns.SafeNumber(iv.start) or 0
            local e = ns.SafeNumber(iv.stop) or dur
            if s > 0.08 and s <= dur then
                local dupProc = false
                if pList then
                    for k = 1, #pList do
                        if math.abs(pList[k] - s) <= 0.15 then
                            dupProc = true
                            break
                        end
                    end
                end
                if not dupProc then
                    local clampedS = Clamp(s, 0, dur)
                    rawEvents[#rawEvents + 1] = {
                        t         = clampedS,
                        tBucket   = math.floor(clampedS * 2000 + 0.5),
                        kind      = "buff",
                        name      = bName,
                        icon      = bt.icon,
                        buffDur   = math.max(0, e - s),
                        estTotal  = bt.estTotal,
                        damage    = 0,
                        isRoutine = false,
                        priority  = 4.5,
                        seq       = #rawEvents + 1,
                    }
                end
            end
        end
    end

    table.sort(impulses, function(a, b) return a.t < b.t end)

    local targetStep = Clamp(dur / 260.0, 0.05, 0.25)
    local nSteps = math.max(12, math.ceil(dur / targetStep))
    local sampleDt = dur / nSteps
    local samples = {}

    if data.untrackedGroup or #impulses == 0 then
        local flat = (totalVal > 0) and avgDPS or 0
        for k = 0, nSteps do
            samples[k + 1] = { t = k * sampleDt, dps = flat, cumDPS = flat }
        end
    else
        -- Tight Gaussian kernel (~0.82s FWHM): peaks directly on hits/crits without
        -- the boxcar aliasing ("ghost spikes in gaps / troughs on hits") of a flat 1s window.
        local sigma = 0.35
        local padEdge = 0.65 * sigma
        local cutoff = 3.6 * sigma
        local invNorm = 1.0 / (2.5066282746 * sigma)
        local inv2Sig2 = 0.5 / (sigma * sigma)

        local leftIdx = 1
        local cumIdx = 1
        local cumDmg = 0
        local nImp = #impulses

        for k = 0, nSteps do
            local tk = k * sampleDt
            while cumIdx <= nImp and impulses[cumIdx].t <= (tk + 0.0001) do
                cumDmg = cumDmg + impulses[cumIdx].dmg
                cumIdx = cumIdx + 1
            end
            while leftIdx <= nImp and impulses[leftIdx].t < (tk - cutoff) do
                leftIdx = leftIdx + 1
            end

            local sumK = 0
            for j = leftIdx, nImp do
                local imp = impulses[j]
                local d = tk - imp.t
                if d < -cutoff then break end
                sumK = sumK + imp.dmg * invNorm * math.exp(-(d * d) * inv2Sig2)
            end

            local mass = ApproxNormalCDF((dur + padEdge - tk) / sigma) - ApproxNormalCDF((-padEdge - tk) / sigma)
            local denomT = math.max(0.50, tk)
            samples[k + 1] = {
                t      = tk,
                dps    = sumK / math.max(0.50, mass),
                cumDPS = (tk > 0.05 or cumDmg > 0) and (cumDmg / denomT) or 0,
            }
        end

        local area = 0
        for k = 1, nSteps do
            area = area + 0.5 * (samples[k].dps + samples[k + 1].dps) * sampleDt
        end
        local refTotal = (totalVal > 0) and totalVal or cumDmg
        if area > 0.01 and refTotal > 0 then
            local scale = refTotal / area
            for k = 1, #samples do
                samples[k].dps = samples[k].dps * scale
            end
        end
    end

    -- Strictly transitive sort using quantized 0.5ms integer buckets (`tBucket`)
    table.sort(rawEvents, function(a, b)
        if a.tBucket ~= b.tBucket then
            return a.tBucket < b.tBucket
        end
        if a.priority ~= b.priority then
            return (a.priority or 0) > (b.priority or 0)
        end
        return a.seq < b.seq
    end)

    local actions = {}
    local cur = nil
    for i = 1, #rawEvents do
        local ev = rawEvents[i]
        if not cur or (ev.t - cur.anchorT) > 0.05 then
            cur = {
                anchorT     = ev.t,
                t           = ev.t,
                kind        = ev.kind,
                name        = ev.name,
                icon        = ev.icon,
                school      = ev.school or 1,
                damage      = ev.damage or 0,
                rawAmount   = ev.rawAmount,
                hitCount    = 1,
                isCrit      = ev.isCrit == true,
                isMiss      = ev.isMiss == true,
                missType    = ev.missType,
                isEstimated = ev.isEstimated == true,
                isRoutine   = ev.isRoutine == true,
                targetType  = ev.targetType,
                count       = ev.count,
                buffDur     = ev.buffDur,
                estTotal    = ev.estTotal,
                priority    = ev.priority or 1,
                extras      = nil,
            }
            actions[#actions + 1] = cur
        else
            if ev.kind == cur.kind and ev.name == cur.name and (ev.kind == "damage" or ev.kind == "miss") then
                cur.hitCount = cur.hitCount + 1
                cur.damage = cur.damage + (ev.damage or 0)
                cur.rawAmount = nil
                if ev.isCrit then
                    cur.isCrit = true
                    cur.isRoutine = false
                end
                if (ev.priority or 0) > cur.priority then
                    cur.priority = ev.priority
                end
            elseif (ev.priority or 0) > cur.priority then
                MergeClusterExtra(cur, {
                    kind     = cur.kind,
                    name     = cur.name,
                    icon     = cur.icon,
                    damage   = cur.damage,
                    hitCount = cur.hitCount,
                    isCrit   = cur.isCrit,
                    isMiss   = cur.isMiss,
                    missType = cur.missType,
                })
                cur.t           = ev.t
                cur.kind        = ev.kind
                cur.name        = ev.name
                cur.icon        = ev.icon
                cur.school      = ev.school or 1
                cur.damage      = ev.damage or 0
                cur.rawAmount   = ev.rawAmount
                cur.hitCount    = 1
                cur.isCrit      = ev.isCrit == true
                cur.isMiss      = ev.isMiss == true
                cur.missType    = ev.missType
                cur.isEstimated = ev.isEstimated == true
                cur.isRoutine   = ev.isRoutine == true
                cur.targetType  = ev.targetType
                cur.count       = ev.count
                cur.buffDur     = ev.buffDur
                cur.estTotal    = ev.estTotal
                cur.priority    = ev.priority or 1
            else
                MergeClusterExtra(cur, {
                    kind     = ev.kind,
                    name     = ev.name,
                    icon     = ev.icon,
                    damage   = ev.damage,
                    hitCount = 1,
                    isCrit   = ev.isCrit,
                    isMiss   = ev.isMiss,
                    missType = ev.missType,
                })
            end
        end
    end

    for i = 1, #actions do
        local act = actions[i]
        act.dps, act.cumDPS = EvaluateSamplesAt(samples, sampleDt, dur, act.t)
    end

    local peakDPS = avgDPS
    for i = 1, #samples do
        if samples[i].dps > peakDPS then
            peakDPS = samples[i].dps
        end
    end

    local yMax, yStep = 100, 25
    if peakDPS > 0 then
        local targetMax = math.max(4.0, peakDPS * 1.13)
        local rawStep = targetMax / 4.0
        local mag = 10 ^ math.floor(math.log(rawStep) / math.log(10))
        local mults = { 1, 2, 2.5, 5, 10 }
        yStep = 10 * mag
        for i = 1, #mults do
            local cand = mults[i] * mag
            if cand >= rawStep then
                yStep = cand
                break
            end
        end
        local nTicks = Clamp(math.ceil(targetMax / yStep), 2, 6)
        yMax = nTicks * yStep
    end

    local yTicks = {}
    local nTickSteps = math.floor((yMax / yStep) + 0.5)
    for i = 0, nTickSteps do
        yTicks[#yTicks + 1] = i * yStep
    end

    return {
        metricMode = isHPS and "HPS" or "DPS",
        duration   = dur,
        avgDPS     = avgDPS,
        peakDPS    = peakDPS,
        yMax       = yMax,
        yTicks     = yTicks,
        samples    = samples,
        sampleDt   = sampleDt,
        actions    = actions,
    }
end

TimelineBuilderClass.BuildGraphData = TimelineBuilderClass.BuildGraphModel

local TimelineBuilder = TimelineBuilderClass:New()
ns.TimelineBuilder = TimelineBuilder
