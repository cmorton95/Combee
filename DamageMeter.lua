local ADDON, ns = ...

local DamageMeter = {}
ns.DamageMeter = DamageMeter

local UI = ns.UI
local Clamp = ns.Clamp
local RoundTenth = ns.RoundTenth
local FormatNumber = ns.FormatNumber
local FormatDuration = ns.FormatDuration
local CanonicalSpellName = ns.CanonicalSpellName
local SafeRegister = ns.SafeRegister
local HideTooltipIfOwned = UI.HideTooltipIfOwned
local HideTooltipIfDescendant = UI.HideTooltipIfDescendant

local MAX_SAVED_COMBATS  = 25
local MAX_PERSISTED_HITS = 150
local HEADER_H_DARK      = 28
local HEADER_H_BLIZZ     = 34
local ROW_H              = 19
local ROW_STEP           = 21
local MIN_WIDTH          = 210
local MAX_WIDTH          = 440
local MIN_HEIGHT         = 108
local MAX_HEIGHT         = 460
local BUFF_GOLD          = ns.BUFF_COLOR

-- View modes:
--   "CURRENT" : active/most-recent single combat
--   "OVERALL" : cumulative session across combats
--   "HISTORY" : pinned historical combat (selectedHistoryID)
local viewMode = "CURRENT"
local selectedHistoryID = nil

-- Runtime state
local win
local header
local folderBtn
local segLabelFS
local resetBtn
local minBtn
local clipFrame
local contentFrame
local emptyFS
local resizeGrip
local topResizeBar
local segMenu
local segMenuClip
local segMenuContent
local segMenuRows = {}
local segMenuScrollY = 0
local segMenuMaxScroll = 0

local barRows = {}
local lastShownRowCount = 0
local scrollY = 0
local maxScrollY = 0
local inCombat = false
local inInstance = false
local lastKnownInstanceType = "none"
local checkedZoneThisSession = false
local idleAutoMinimized = false
local pendingLFGInstanceEntry = false
local reloggedWithSavedEpoch = false
local currentInstanceName = nil
local combatStartTime = 0
local combatEndTime = 0
local lastActiveTime = 0
local liveTicker = nil
local idleTicker = nil
local refreshThrottleTimer = nil
local refreshPending = false
local lastRefreshAt = 0
local pendingNativeReset = false
local sawDamageInCurrentCombat = false
local lastSessionUpdateTime = 0
local lastFinalizedSessionID = nil

-- Current-session memory caches (never persisted directly to SavedVariables)
local latestCurrentSegment = nil
local sessionTimelines = {} -- [segmentID] = { [actorKey] = fullTimelineSnapshot }

--------------------------------------------------------------------------------
-- Safe formatting & StatusBar helpers
--------------------------------------------------------------------------------
local function FormatCompactNumber(n)
    local num = ns.SafeNumber(n)
    if not num then return "0" end
    if num >= 1000000 then
        return string.format("%.2fM", num / 1000000)
    elseif num >= 100000 then
        return string.format("%.1fK", num / 1000)
    end
    return FormatNumber(num) or "0"
end

local function FormatIconTag(icon)
    if ns.IsSecret(icon) or icon == nil then return "" end
    local clean = ns.SafeNumber(icon) or ns.SafeString(icon)
    if not clean or clean == "" then return "" end
    return string.format("|T%s:13:13:0:0:64:64:5:59:5:59|t ", tostring(clean))
end

local function SetStatusBarSafe(bar, maxVal, curVal, smooth)
    local interp = smooth and Enum and Enum.StatusBarInterpolation and Enum.StatusBarInterpolation.ExponentialEaseOut or nil
    if ns.IsSecret(maxVal) or ns.IsSecret(curVal) then
        local okMin = false
        if interp then
            okMin = pcall(bar.SetMinMaxValues, bar, 0, maxVal, interp)
        end
        if not okMin then
            pcall(bar.SetMinMaxValues, bar, 0, maxVal)
        end
        local okVal = false
        if interp then
            okVal = pcall(bar.SetValue, bar, curVal, interp)
        end
        if not okVal then
            pcall(bar.SetValue, bar, curVal)
        end
    else
        local mx = ns.SafeNumber(maxVal) or 0
        local cv = ns.SafeNumber(curVal) or 0
        if mx <= 0 then mx = 1 end
        bar:SetMinMaxValues(0, mx)
        bar:SetValue(Clamp(cv, 0, mx))
    end
end

local function SetAbbreviatedSecretText(fs, secretOrNum)
    if ns.IsSecret(secretOrNum) then
        if AbbreviateNumbers then
            local ok, abbr = pcall(AbbreviateNumbers, secretOrNum)
            if ok and (ns.IsSecret(abbr) or abbr ~= nil) then
                local okT = pcall(fs.SetText, fs, abbr)
                if okT then return end
            end
        end
        local okRaw = pcall(fs.SetText, fs, secretOrNum)
        if not okRaw then fs:SetText("") end
    else
        local n = ns.SafeNumber(secretOrNum)
        fs:SetText(n and FormatCompactNumber(n) or "")
    end
end

local function FormatBarDPS(n)
    return string.format("(%.1f)", RoundTenth(n))
end

local function SetDPSTextSafe(fs, secretOrNum)
    if ns.IsSecret(secretOrNum) then
        -- FontString:SetFormattedText is a C++ widget sink in WoW 12.x (Forever 16001)
        -- that formats secret floats directly on the widget without Lua arithmetic.
        if pcall(fs.SetFormattedText, fs, "(%.1f)", secretOrNum) then
            return
        end
        if pcall(fs.SetFormattedText, fs, "%.1f", secretOrNum) then
            return
        end
        SetAbbreviatedSecretText(fs, secretOrNum)
    else
        local n = ns.SafeNumber(secretOrNum)
        fs:SetText(n and FormatBarDPS(n) or "")
    end
end

local function ApplyActorIcon(tex, specIcon, classFile)
    local spec = ns.SafeNumber(specIcon)
    if spec and spec > 0 then
        tex:SetTexture(spec)
        tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        return
    end
    local cf = ns.SafeString(classFile)
    if cf and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[cf] then
        local coords = CLASS_ICON_TCOORDS[cf]
        tex:SetTexture("Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES")
        tex:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
        return
    end
    tex:SetTexture(135274)
    tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
end

local function GetNativeDuration(session, sessionType)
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

local evFrame

--------------------------------------------------------------------------------
-- Actor / Timeline / Serialization Builders (100% non-secret)
--------------------------------------------------------------------------------
local function SanitizeTimelineForSave(tl)
    if type(tl) ~= "table" then return nil end
    local cleanDamage = {}
    for _, dt in ipairs(tl.damageTracks or {}) do
        local srcHits = dt.hits or {}
        local step = (#srcHits > MAX_PERSISTED_HITS) and math.ceil(#srcHits / MAX_PERSISTED_HITS) or 1
        local hits = {}
        for idx = 1, #srcHits, step do
            local h = srcHits[idx]
            hits[#hits + 1] = {
                t = ns.SafeNumber(h.t) or 0,
                damage = ns.SafeNumber(h.damage) or 0,
                isCrit = ns.SafeBool(h.isCrit),
                isMiss = ns.SafeBool(h.isMiss) or nil,
                missType = ns.SafeString(h.missType),
                isEstimated = ns.SafeBool(h.isEstimated) or nil,
                targetType = ns.SafeString(h.targetType),
                -- h.rawAmount is omitted so secret values never touch SavedVariables
            }
        end
        cleanDamage[#cleanDamage + 1] = {
            name = ns.SafeString(dt.name) or "Attack",
            icon = ns.SafeNumber(dt.icon) or ns.SafeString(dt.icon),
            total = ns.SafeNumber(dt.total) or 0,
            school = ns.SafeNumber(dt.school) or 1,
            hits = hits,
        }
    end

    local cleanBuffs = {}
    for _, bt in ipairs(tl.buffTracks or {}) do
        local ivs = {}
        for _, iv in ipairs(bt.intervals or {}) do
            ivs[#ivs + 1] = {
                start = ns.SafeNumber(iv.start) or 0,
                stop = ns.SafeNumber(iv.stop) or 0,
            }
        end
        cleanBuffs[#cleanBuffs + 1] = {
            name = ns.SafeString(bt.name) or "Buff",
            icon = ns.SafeNumber(bt.icon) or ns.SafeString(bt.icon),
            estTotal = ns.SafeNumber(bt.estTotal) or 0,
            intervals = ivs,
        }
    end

    local cleanProcs = {}
    for _, pt in ipairs(tl.procTracks or {}) do
        local pts = {}
        for _, p in ipairs(pt.points or {}) do
            local num = ns.SafeNumber(p)
            if num then pts[#pts + 1] = num end
        end
        cleanProcs[#cleanProcs + 1] = {
            name = ns.SafeString(pt.name) or "Proc",
            icon = ns.SafeNumber(pt.icon) or ns.SafeString(pt.icon),
            count = ns.SafeNumber(pt.count) or #pts,
            points = pts,
        }
    end

    return {
        actorName = ns.SafeString(tl.actorName),
        limitedHits = ns.SafeBool(tl.limitedHits),
        duration = ns.SafeNumber(tl.duration) or 1.0,
        grandTotal = ns.SafeNumber(tl.grandTotal) or 0,
        damageTracks = cleanDamage,
        buffTracks = cleanBuffs,
        procTracks = cleanProcs,
    }
end

local function BuildFallbackTimelineFromActor(actor, duration)
    local dur = math.max(1.0, duration or 1.0)
    local isUntracked = (not actor.isLocal) and (actor.untrackedGroup == true)
    if not ns.CombatLedger or not ns.CombatLedger.BuildGroupTimelineFromEvents then
        return nil
    end
    local tl = ns.CombatLedger.BuildGroupTimelineFromEvents({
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

local function FindHistoryActorMatch(seg, guid, shortName, isLocal)
    for _, a in ipairs(seg.actors or {}) do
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

local function GetActiveOverallEpoch()
    return (ns.db and ns.db.overallEpoch) or 1
end

local function CollectMatchingEpochFights(guid, shortName, isLocal)
    local history = (ns.db and ns.db.combatHistory) or {}
    local activeEpoch = GetActiveOverallEpoch()
    local matching = {}
    for i = #history, 1, -1 do
        local seg = history[i]
        if seg.epoch == activeEpoch then
            local ha = FindHistoryActorMatch(seg, guid, shortName, isLocal)
            if ha then
                matching[#matching + 1] = { seg = seg, actor = ha }
            end
        end
    end
    return matching
end

-- Fast hover snapshot for Overall / Native Current rows (does NOT stitch timelines on hover!)
local function BuildOverallActorSnapshot(source, sessionDuration)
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
        local rawSpells = ns.GetNativeSourceSpells(querySessionType, nil, guid, creatureID)
        local resolved, filteredTotal = ns.ResolveNativeCombatSpells(rawSpells, total, isLocal)
        spells = resolved or {}
        if ns.db and ns.db.filterPetHits and rawSpells and #rawSpells > 0 then
            total = filteredTotal or 0
            dps = total / dur
        end
    end

    local matchingFights = isOverallQuery
        and CollectMatchingEpochFights(guid, shortName, isLocal)
        or {}
    local procAcc = {}
    local buffAcc = {}
    local allUntracked = (not isLocal) and (#matchingFights > 0)

    for _, mf in ipairs(matchingFights) do
        local ha = mf.actor
        if not ha.untrackedGroup then
            allUntracked = false
        end
        for _, p in ipairs(ha.procs or {}) do
            local cur = procAcc[p.name]
            if not cur then
                procAcc[p.name] = { name = p.name, icon = p.icon, count = p.count or 0 }
            else
                cur.count = cur.count + (p.count or 0)
                if not cur.icon and p.icon then cur.icon = p.icon end
            end
        end
        for _, b in ipairs(ha.buffs or {}) do
            local cur = buffAcc[b.name]
            if not cur then
                buffAcc[b.name] = { name = b.name, icon = b.icon, total = b.total or 0 }
            else
                cur.total = cur.total + (b.total or 0)
                if not cur.icon and b.icon then cur.icon = b.icon end
            end
        end
    end

    local untrackedGroup = nil
    if not isLocal then
        if #matchingFights > 0 then
            untrackedGroup = allUntracked or nil
        elseif not (ns.CombatController and ns.CombatController.groupTrackingActive) then
            untrackedGroup = true
        end
    end

    local procs = {}
    for _, p in pairs(procAcc) do
        if p.count > 0 then procs[#procs + 1] = p end
    end
    table.sort(procs, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return (a.name or "") < (b.name or "")
    end)

    local buffs = {}
    for _, b in pairs(buffAcc) do
        if b.total > 0 then
            b.pct = (total > 0) and ((b.total / total) * 100) or 0
            buffs[#buffs + 1] = b
        end
    end
    table.sort(buffs, function(a, b)
        if a.total ~= b.total then return a.total > b.total end
        return (a.name or "") < (b.name or "")
    end)

    return {
        guid = guid,
        name = shortName,
        classFile = classFile,
        specIcon = specIcon,
        isLocal = isLocal,
        untrackedGroup = untrackedGroup,
        total = total,
        dps = RoundTenth(dps),
        pct = ns.SafeNumber(source.computedPct) or 0,
        spells = spells,
        procs = procs,
        buffs = buffs,
        _isSavedOverallFallback = source.isSavedFallback == true,
    }
end

-- Lazy multi-fight timeline builder (ONLY invoked when clicking a bar in Overall mode!)
local function BuildOverallActorTimeline(actor, sessionDuration)
    local matchingFights = CollectMatchingEpochFights(
        actor.guid,
        actor.name,
        actor.isLocal
    )

    if #matchingFights == 1 then
        local mf = matchingFights[1]
        local memMap = sessionTimelines[mf.seg.id]
        local memTL = memMap and (memMap[actor.guid or actor.name] or memMap[mf.actor.name])
        return memTL or mf.actor.timeline or BuildFallbackTimelineFromActor(mf.actor, mf.seg.duration)
    elseif #matchingFights > 1 then
        local offset = 0
        local hitsBySpell = {}
        local metaBySpell = {}
        local extraSpellOrder = {}
        local buffIvsByName = {}
        local procPtsByName = {}
        local anyLimited = not actor.isLocal
        local allUntracked = not actor.isLocal

        for _, mf in ipairs(matchingFights) do
            local fDur = math.max(1.0, mf.seg.duration or 1.0)
            local memMap = sessionTimelines[mf.seg.id]
            local tl = (memMap and (memMap[actor.guid or actor.name] or memMap[mf.actor.name]))
                or mf.actor.timeline
                or BuildFallbackTimelineFromActor(mf.actor, fDur)
            if tl then
                if tl.limitedHits then anyLimited = true end
                if not tl.untrackedGroup then allUntracked = false end
                for _, dt in ipairs(tl.damageTracks or {}) do
                    local hList = hitsBySpell[dt.name]
                    if not hList then
                        hList = {}
                        hitsBySpell[dt.name] = hList
                        metaBySpell[dt.name] = { icon = dt.icon, school = dt.school or 1 }
                        extraSpellOrder[#extraSpellOrder + 1] = dt.name
                    elseif not metaBySpell[dt.name].icon and dt.icon then
                        metaBySpell[dt.name].icon = dt.icon
                    end
                    for _, h in ipairs(dt.hits or {}) do
                        if #hList < 600 then
                            hList[#hList + 1] = {
                                t = offset + (h.t or 0),
                                damage = h.damage,
                                rawAmount = h.rawAmount,
                                isCrit = h.isCrit,
                                isMiss = h.isMiss,
                                missType = h.missType,
                                isEstimated = h.isEstimated,
                                targetType = h.targetType,
                            }
                        end
                    end
                end
                for _, bt in ipairs(tl.buffTracks or {}) do
                    local bEntry = buffIvsByName[bt.name]
                    if not bEntry then
                        bEntry = { name = bt.name, icon = bt.icon, intervals = {} }
                        buffIvsByName[bt.name] = bEntry
                    end
                    for _, iv in ipairs(bt.intervals or {}) do
                        bEntry.intervals[#bEntry.intervals + 1] = {
                            start = offset + (iv.start or 0),
                            stop = offset + (iv.stop or 0),
                        }
                    end
                end
                for _, pt in ipairs(tl.procTracks or {}) do
                    local pList = procPtsByName[pt.name]
                    if not pList then
                        pList = {}
                        procPtsByName[pt.name] = pList
                    end
                    for _, pTime in ipairs(pt.points or {}) do
                        pList[#pList + 1] = offset + pTime
                    end
                end
                offset = offset + fDur + 1.0
            end
        end

        local totalStitchedDur = math.max(1.0, offset > 1.0 and (offset - 1.0) or (sessionDuration or 1.0))
        local dmgTracks = {}
        local emittedSpell = {}
        for _, sp in ipairs(actor.spells or {}) do
            emittedSpell[sp.name] = true
            dmgTracks[#dmgTracks + 1] = {
                name = sp.name,
                icon = sp.icon,
                total = sp.total,
                school = sp.school or 1,
                hits = hitsBySpell[sp.name] or {},
            }
        end
        for _, sName in ipairs(extraSpellOrder) do
            if not emittedSpell[sName] and hitsBySpell[sName] and #hitsBySpell[sName] > 0 then
                emittedSpell[sName] = true
                local m = metaBySpell[sName] or {}
                dmgTracks[#dmgTracks + 1] = {
                    name = sName,
                    icon = m.icon,
                    total = 0,
                    school = m.school or 1,
                    hits = hitsBySpell[sName],
                }
            end
        end
        local bTracks = {}
        for _, b in ipairs(actor.buffs or {}) do
            local bEntry = buffIvsByName[b.name]
            if bEntry and #bEntry.intervals > 0 then
                bTracks[#bTracks + 1] = {
                    name = b.name,
                    icon = b.icon or bEntry.icon,
                    estTotal = b.total,
                    intervals = bEntry.intervals,
                }
            end
        end
        local pTracks = {}
        for _, p in ipairs(actor.procs or {}) do
            pTracks[#pTracks + 1] = {
                name = p.name,
                icon = p.icon,
                count = p.count,
                points = procPtsByName[p.name] or {},
            }
        end
        return {
            actorName = (actor.name or "Player") .. " (Overall)",
            limitedHits = anyLimited,
            untrackedGroup = allUntracked or nil,
            duration = totalStitchedDur,
            grandTotal = actor.total or 0,
            damageTracks = dmgTracks,
            buffTracks = bTracks,
            procTracks = pTracks,
        }
    end

    return BuildFallbackTimelineFromActor(actor, sessionDuration or 1.0)
end

-- Aggregated Overall fallback after /reload when native C_DamageMeter Overall is empty
local function BuildSavedHistoryOverallSegment()
    local history = (ns.db and ns.db.combatHistory) or {}
    if #history == 0 then return nil end

    local activeEpoch = GetActiveOverallEpoch()
    local filterPets = ns.db and ns.db.filterPetHits == true
    local actorMap = {}
    local totalDur = 0
    for i = #history, 1, -1 do
        local seg = history[i]
        if seg.epoch == activeEpoch then
            totalDur = totalDur + (seg.duration or 0)
            for _, a in ipairs(seg.actors or {}) do
                local key = (a.isLocal and "_LOCAL_") or a.guid or ("n:" .. (a.name or "Player"))
                local acc = actorMap[key]
                if not acc then
                    acc = {
                        guid = a.guid,
                        name = a.name,
                        classFile = a.classFile,
                        specIcon = a.specIcon,
                        isLocal = a.isLocal,
                        total = 0,
                        spellMap = {},
                    }
                    actorMap[key] = acc
                end
                acc.classFile = acc.classFile or a.classFile
                acc.specIcon = acc.specIcon or a.specIcon

                local aSpells = a.spells or {}
                if #aSpells > 0 then
                    for _, sp in ipairs(aSpells) do
                        if not (filterPets and sp.isPet) then
                            local stot = sp.total or 0
                            acc.total = acc.total + stot
                            local sm = acc.spellMap[sp.name]
                            if not sm then
                                acc.spellMap[sp.name] = {
                                    name = sp.name,
                                    icon = sp.icon,
                                    total = stot,
                                    school = sp.school or 1,
                                    isPet = sp.isPet,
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
            table.sort(spells, function(x, y) return x.total > y.total end)

            local built = BuildOverallActorSnapshot({
                sourceGUID = acc.guid,
                name = acc.name,
                classFilename = acc.classFile,
                specIconID = acc.specIcon,
                isLocalPlayer = acc.isLocal,
                totalAmount = acc.total,
                amountPerSecond = acc.total / totalDur,
                preResolvedSpells = spells,
                isSavedFallback = true,
            }, totalDur)
            built._isOverallRow = true
            actors[#actors + 1] = built
        end
    end

    table.sort(actors, function(x, y)
        if x.total ~= y.total then return x.total > y.total end
        return (x.name or "") < (y.name or "")
    end)
    for _, a in ipairs(actors) do
        a.pct = (groupSum > 0) and ((a.total / groupSum) * 100) or 0
    end

    return {
        label = "Overall (Saved)",
        duration = totalDur,
        totalDamage = groupSum,
        maxDamage = math.max(1, maxActor),
        actors = actors,
    }
end

--------------------------------------------------------------------------------
-- Tooltip & Click Actions
--------------------------------------------------------------------------------
local function AnchorSmartTooltip(owner)
    if not GameTooltip or not win then return end
    local cx = win:GetCenter()
    local uiW = (UIParent and UIParent:GetWidth()) or 1200
    if cx and cx > (uiW * 0.52) then
        GameTooltip:SetOwner(owner, "ANCHOR_LEFT", -6, 0)
    else
        GameTooltip:SetOwner(owner, "ANCHOR_RIGHT", 6, 0)
    end
end

local function ShowActorSummaryTooltip(owner, actor, segTitle)
    if not GameTooltip then return end
    local th = ns.GetTheme()
    AnchorSmartTooltip(owner)
    GameTooltip:ClearLines()

    if inCombat or not actor then
        GameTooltip:AddLine("Combat in Progress", th.accent[1], th.accent[2], th.accent[3])
        GameTooltip:AddLine("Detailed breakdown & timeline unlock when combat ends.", 0.80, 0.85, 0.90, true)
        GameTooltip:Show()
        return
    end

    local cr, cg, cb = ns.GetClassColor(actor.classFile)
    GameTooltip:AddDoubleLine(
        actor.name or "Player",
        segTitle or "",
        cr, cg, cb,
        th.dim[1], th.dim[2], th.dim[3]
    )
    GameTooltip:AddLine(string.format(
        "Total: %s   •   %.1f DPS   •   %.1f%%",
        FormatNumber(actor.total or 0) or "0",
        RoundTenth(actor.dps),
        actor.pct or 0
    ), 0.88, 0.91, 0.95)

    local spells = actor.spells or {}
    if #spells > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Abilities / Attacks", th.accent[1], th.accent[2], th.accent[3])
        local maxShow = math.min(12, #spells)
        local colorBySchool = ns.db and ns.db.colorBySchool
        for i = 1, maxShow do
            local sp = spells[i]
            local col = (colorBySchool and sp.school and sp.school > 1)
                and ns.GetSchoolColor(sp.school) or th.text
            local pct = sp.pct or ((actor.total and actor.total > 0) and ((sp.total / actor.total) * 100) or 0)
            GameTooltip:AddDoubleLine(
                FormatIconTag(sp.icon) .. (sp.name or "Attack"),
                string.format("%s  (%.1f%%)", FormatNumber(sp.total or 0) or "0", pct),
                col[1], col[2], col[3],
                0.92, 0.94, 0.96
            )
        end
        if #spells > maxShow then
            GameTooltip:AddLine(string.format("... +%d more abilities", #spells - maxShow), th.dim[1], th.dim[2], th.dim[3])
        end
    end

    local procs = actor.procs or {}
    if #procs > 0 then
        local procCol = (ns.db and ns.db.colors and ns.db.colors.proc) or ns.DEFAULTS.colors.proc
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Procs", procCol[1], procCol[2], procCol[3])
        for i = 1, math.min(8, #procs) do
            local p = procs[i]
            GameTooltip:AddDoubleLine(
                FormatIconTag(p.icon) .. (p.name or "Proc"),
                "x" .. tostring(p.count or 1),
                0.90, 0.94, 0.96,
                procCol[1], procCol[2], procCol[3]
            )
        end
    end

    local buffs = (ns.db and ns.db.showBuffImpact) and (actor.buffs or {}) or nil
    if buffs and #buffs > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Buffs (est.)", BUFF_GOLD[1], BUFF_GOLD[2], BUFF_GOLD[3])
        for i = 1, math.min(8, #buffs) do
            local b = buffs[i]
            local pct = b.pct or ((actor.total and actor.total > 0) and ((b.total / actor.total) * 100) or 0)
            GameTooltip:AddDoubleLine(
                FormatIconTag(b.icon) .. (b.name or "Buff"),
                string.format("~%s  (%d%%)", FormatNumber(b.total or 0) or "0", math.floor(pct + 0.5)),
                0.92, 0.90, 0.84,
                BUFF_GOLD[1], BUFF_GOLD[2], BUFF_GOLD[3]
            )
        end
    end

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Click bar to open Combat Timeline", th.dim[1], th.dim[2], th.dim[3])
    GameTooltip:Show()
end

--------------------------------------------------------------------------------
-- Idle Auto-Minimize & Throttled Combat Refresh Timers (zero idle overhead!)
--------------------------------------------------------------------------------
local RefreshDisplay
local IsMinimized
local ApplyMinimizedLayout
local CloseSegmentMenu

local function StopLiveTicker()
    if liveTicker then
        liveTicker:Cancel()
        liveTicker = nil
    end
end

local function StartLiveTicker()
    if liveTicker or not C_Timer or not C_Timer.NewTicker then return end
    liveTicker = C_Timer.NewTicker(0.25, function()
        if not inCombat or not win or not win:IsShown() then
            StopLiveTicker()
            return
        end
        lastRefreshAt = GetTime()
        RefreshDisplay()
    end)
end

local function StopRefreshThrottle()
    refreshPending = false
    if refreshThrottleTimer then
        refreshThrottleTimer:Cancel()
        refreshThrottleTimer = nil
    end
end

-- Coalesces high-frequency DAMAGE_METER_COMBAT_SESSION_UPDATED bursts (50+/sec in raids) to <= 4 Hz
local function RequestRefreshDisplay()
    if not win or not win:IsShown() then return end
    if liveTicker then return end
    local now = GetTime()
    if (now - lastRefreshAt) >= 0.25 then
        lastRefreshAt = now
        RefreshDisplay()
        return
    end
    if refreshPending then return end
    refreshPending = true
    if C_Timer and C_Timer.NewTimer then
        local delay = math.max(0.05, 0.25 - (now - lastRefreshAt))
        refreshThrottleTimer = C_Timer.NewTimer(delay, function()
            refreshThrottleTimer = nil
            refreshPending = false
            if win and win:IsShown() then
                lastRefreshAt = GetTime()
                RefreshDisplay()
            end
        end)
    end
end

local function StopIdleTicker()
    if idleTicker then
        idleTicker:Cancel()
        idleTicker = nil
    end
end

local function TouchActivity()
    lastActiveTime = GetTime()
end

local function ShouldRunIdleAutoHide()
    if not win or not win:IsShown() then return false end
    if inCombat or inInstance or IsMinimized() then return false end
    local timeout = (ns.db and ns.db.meterAutoHideSeconds) or 60
    return timeout < ns.METER_NO_AUTOHIDE
end

local function UpdateIdleAutoHideTimer()
    if not ShouldRunIdleAutoHide() then
        StopIdleTicker()
        return
    end
    if idleTicker or not C_Timer or not C_Timer.NewTicker then return end
    if lastActiveTime <= 0 then
        lastActiveTime = GetTime()
    end

    idleTicker = C_Timer.NewTicker(1.0, function()
        if not ShouldRunIdleAutoHide() then
            StopIdleTicker()
            return
        end
        if (win:IsMouseOver()) or (segMenu and segMenu:IsShown()) then
            lastActiveTime = GetTime()
            return
        end
        local timeout = (ns.db and ns.db.meterAutoHideSeconds) or 60
        if (GetTime() - lastActiveTime) >= timeout then
            StopIdleTicker()
            idleAutoMinimized = true
            CloseSegmentMenu()
            ApplyMinimizedLayout()
            RefreshDisplay()
        end
    end)
end

--------------------------------------------------------------------------------
-- Segment Menu & Bar Rows Rendering
--------------------------------------------------------------------------------
CloseSegmentMenu = function()
    if segMenu then segMenu:Hide() end
end

local function GetHistorySegmentByID(id)
    local history = (ns.db and ns.db.combatHistory) or {}
    for i, seg in ipairs(history) do
        if seg.id == id then
            return seg, i
        end
    end
    return nil, nil
end

local function AcquireBarRow(index)
    local row = barRows[index]
    if row then return row end

    local th = ns.GetTheme()
    row = CreateFrame("Button", nil, contentFrame)
    row:SetHeight(ROW_H)
    row:RegisterForClicks("LeftButtonUp")

    row.trackBg = row:CreateTexture(nil, "BACKGROUND")
    row.trackBg:SetAllPoints()

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ROW_H - 2, ROW_H - 2)
    row.icon:SetPoint("LEFT", row, "LEFT", 1, 0)

    local bar = CreateFrame("StatusBar", nil, row)
    bar:SetPoint("TOPLEFT", row, "TOPLEFT", ROW_H, -1)
    bar:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -1, 1)
    bar:SetStatusBarTexture(th.isBlizzard and "Interface\\TargetingFrame\\UI-StatusBar" or "Interface\\Buttons\\WHITE8x8")
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(0)
    row.bar = bar

    local textOverlay = CreateFrame("Frame", nil, bar)
    textOverlay:SetAllPoints(bar)
    textOverlay:SetFrameLevel(bar:GetFrameLevel() + 2)

    row.hl = textOverlay:CreateTexture(nil, "OVERLAY")
    row.hl:SetAllPoints(row)
    row.hl:SetColorTexture(1, 1, 1, 0)

    row.rankFS = UI.MakeText(textOverlay, 10, th.dim, "LEFT", true)
    row.rankFS:SetPoint("LEFT", textOverlay, "LEFT", 4, 0)
    ns.ApplyShadow(row.rankFS, true)

    row.pctFS = UI.MakeText(textOverlay, 10, th.dim, "RIGHT", true)
    row.pctFS:SetPoint("RIGHT", textOverlay, "RIGHT", -4, 0)
    ns.ApplyShadow(row.pctFS, true)

    row.dpsFS = UI.MakeText(textOverlay, 10, th.dim, "RIGHT", true)
    row.dpsFS:SetPoint("RIGHT", row.pctFS, "LEFT", -4, 0)
    ns.ApplyShadow(row.dpsFS, true)

    row.valFS = UI.MakeText(textOverlay, 11, th.text, "RIGHT", true)
    row.valFS:SetPoint("RIGHT", row.dpsFS, "LEFT", -5, 0)
    ns.ApplyShadow(row.valFS, true)

    row.nameFS = UI.MakeText(textOverlay, 11, th.text, "LEFT", true)
    row.nameFS:SetPoint("LEFT", row.rankFS, "RIGHT", 3, 0)
    row.nameFS:SetPoint("RIGHT", row.valFS, "LEFT", -4, 0)
    ns.ApplyShadow(row.nameFS, true)

    row:SetScript("OnEnter", function(self)
        TouchActivity()
        self.hl:SetColorTexture(1, 1, 1, 0.10)
        local actor = self.actorData
        if not actor and self.overallSource and not inCombat then
            actor = BuildOverallActorSnapshot(self.overallSource, self.sessionDuration)
            self.actorData = actor
        end
        ShowActorSummaryTooltip(self, actor, self.segmentTitle)
    end)

    row:SetScript("OnLeave", function(self)
        self.hl:SetColorTexture(1, 1, 1, 0)
        HideTooltipIfOwned(self)
    end)

    row:SetScript("OnClick", function(self)
        TouchActivity()
        if inCombat then
            ns.Print("Combat Timeline unlocks once combat ends.")
            return
        end
        local actor = self.actorData
        if not actor and self.overallSource then
            actor = BuildOverallActorSnapshot(self.overallSource, self.sessionDuration)
            self.actorData = actor
        end
        if not actor then return end

        local tl
        if self.isOverallRow or actor._isOverallRow then
            tl = actor.timeline or BuildOverallActorTimeline(actor, self.sessionDuration or 1.0)
            actor.timeline = tl
        else
            tl = self.liveTimeline or actor.timeline or BuildFallbackTimelineFromActor(actor, self.sessionDuration or 1.0)
        end
        if ns.Timeline and ns.Timeline.Open then
            ns.Timeline:Open(tl, actor.name)
        end
    end)

    barRows[index] = row
    return row
end

local function SetScrollOffset(nextY)
    if not contentFrame or not clipFrame then return end
    scrollY = Clamp(nextY, 0, maxScrollY)
    contentFrame:ClearAllPoints()
    contentFrame:SetPoint("TOPLEFT", clipFrame, "TOPLEFT", 0, scrollY)
    contentFrame:SetPoint("TOPRIGHT", clipFrame, "TOPRIGHT", 0, scrollY)
end

local function UpdateContentScrollBounds(visibleRows)
    lastShownRowCount = visibleRows or lastShownRowCount or 0
    if not clipFrame or not contentFrame then return end
    local contentH = math.max(1, lastShownRowCount * ROW_STEP)
    local clipH = math.max(1, clipFrame:GetHeight() or 140)
    contentFrame:SetHeight(contentH)
    maxScrollY = math.max(0, contentH - clipH)
    SetScrollOffset(scrollY)
end

local function HideUnusedBarRows(fromIdx)
    for i = fromIdx, #barRows do
        HideTooltipIfOwned(barRows[i])
        barRows[i]:Hide()
    end
end

local function PositionAndStyleBarRow(row, idx, th, classFile, specIcon, maxVal, curVal, smooth)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", contentFrame, "TOPLEFT", 0, -(idx - 1) * ROW_STEP)
    row:SetPoint("TOPRIGHT", contentFrame, "TOPRIGHT", 0, -(idx - 1) * ROW_STEP)

    row.trackBg:SetColorTexture(th.track[1], th.track[2], th.track[3], 0.45)
    row.bar:SetStatusBarTexture(th.isBlizzard and "Interface\\TargetingFrame\\UI-StatusBar" or "Interface\\Buttons\\WHITE8x8")
    local r, g, b = ns.GetClassColor(classFile)
    row.bar:SetStatusBarColor(r, g, b, 0.84)
    SetStatusBarSafe(row.bar, maxVal, curVal, smooth)
    ApplyActorIcon(row.icon, specIcon, classFile)

    row.rankFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    row.rankFS:SetText(idx .. ".")
    row.nameFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
    row.pctFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    row.dpsFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    row.valFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
end

local function SetUnlockedBarNumbers(row, total, dps, pct)
    row.pctFS:ClearAllPoints()
    row.pctFS:SetPoint("RIGHT", row.bar, "RIGHT", -4, 0)
    row.pctFS:SetText(string.format("%d%%", math.floor((pct or 0) + 0.5)))
    row.pctFS:Show()

    row.dpsFS:ClearAllPoints()
    row.dpsFS:SetPoint("RIGHT", row.pctFS, "LEFT", -4, 0)
    row.dpsFS:SetText(FormatBarDPS(dps))

    row.valFS:ClearAllPoints()
    row.valFS:SetPoint("RIGHT", row.dpsFS, "LEFT", -5, 0)
    row.valFS:SetText(FormatCompactNumber(total or 0))
end

local function RenderSavedSegmentRows(seg, titleText, isOverallSaved)
    local th = ns.GetTheme()
    local actors = (seg and seg.actors) or {}
    local maxDmg = (seg and seg.maxDamage) or (actors[1] and actors[1].total) or 1
    local memTimelines = seg and seg.id and sessionTimelines[seg.id] or nil

    for i = 1, #actors do
        local a = actors[i]
        local row = AcquireBarRow(i)
        PositionAndStyleBarRow(row, i, th, a.classFile, a.specIcon, maxDmg, a.total or 0, false)
        row.nameFS:SetText(a.name or "Player")
        SetUnlockedBarNumbers(row, a.total or 0, a.dps or 0, a.pct or 0)

        row.actorData = a
        row.overallSource = nil
        row.isOverallRow = isOverallSaved == true
        row.liveTimeline = memTimelines and (memTimelines[a.guid or a.name] or memTimelines[a.name]) or nil
        row.sessionDuration = seg and seg.duration or 1.0
        row.segmentTitle = titleText
        row:Show()

        if GameTooltip and GameTooltip:IsOwned(row) then
            ShowActorSummaryTooltip(row, a, titleText)
        end
    end

    HideUnusedBarRows(#actors + 1)
    emptyFS:SetShown(#actors == 0)
    UpdateContentScrollBounds(#actors)
end

local function RenderNativeSessionRows(session, sessionType, titleText, buildHoverSnapshots)
    local th = ns.GetTheme()
    local sources = (session and not ns.IsSecret(session.combatSources) and type(session.combatSources) == "table")
        and session.combatSources or {}
    local topVal = 1
    if session then
        local rawMax = session.maxAmount
        if ns.IsSecret(rawMax) then
            topVal = rawMax
        else
            local nMax = ns.SafeNumber(rawMax)
            if nMax and nMax > 0 then
                topVal = nMax
            end
        end
    end
    local dur = (not inCombat) and (GetNativeDuration(session, sessionType) or 1.0) or 1.0

    -- Verify ALL source fields are non-secret (protects out-of-combat player watching raid still in combat!)
    local allUnlocked = (not inCombat) and (not ns.IsSecret(topVal))
    if allUnlocked then
        for i = 1, #sources do
            local s = sources[i]
            if ns.IsSecret(s) or type(s) ~= "table"
                or ns.IsSecret(s.totalAmount) or ns.IsSecret(s.amountPerSecond)
                or ns.IsSecret(s.name) or ns.IsSecret(s.sourceGUID) then
                allUnlocked = false
                break
            end
        end
    end

    -- When unlocked out of combat, resolve pet-filtered totals so bars & tooltips always agree 100%
    if allUnlocked then
        local filterPets = ns.db and ns.db.filterPetHits == true
        local unlockedRows = {}
        local sumTotal = 0
        local maxUnlocked = 0

        for i = 1, #sources do
            local s = sources[i]
            local isLocal = ns.SafeBool(s.isLocalPlayer)
            local guid = ns.SafeString(s.sourceGUID)
            local creatureID = ns.SafeNumber(s.sourceCreatureID)
            local amt = math.floor((ns.SafeNumber(s.totalAmount) or 0) + 0.5)
            local dps = ns.SafeNumber(s.amountPerSecond) or (amt / dur)
            local preSpells = nil

            if filterPets then
                local rawSpells, spSecret = ns.GetNativeSourceSpells(sessionType, nil, guid, creatureID)
                if not spSecret and rawSpells and #rawSpells > 0 then
                    local resolved, filteredAmt = ns.ResolveNativeCombatSpells(rawSpells, amt, isLocal)
                    preSpells = resolved or {}
                    amt = filteredAmt or 0
                    dps = amt / dur
                end
            end

            if amt > 0 then
                sumTotal = sumTotal + amt
                if amt > maxUnlocked then maxUnlocked = amt end
                unlockedRows[#unlockedRows + 1] = {
                    raw = s,
                    guid = guid,
                    creatureID = creatureID,
                    isLocal = isLocal,
                    name = ns.ShortPlayerName(s.name)
                        or (isLocal and ns.ShortPlayerName(ns.SafeUnitName("player")))
                        or "Player",
                    classFile = ns.SafeString(s.classFilename),
                    specIcon = ns.SafeNumber(s.specIconID),
                    amt = amt,
                    dps = dps,
                    preSpells = preSpells,
                }
            end
        end

        if filterPets then
            table.sort(unlockedRows, function(a, b)
                if a.amt ~= b.amt then return a.amt > b.amt end
                return (a.name or "") < (b.name or "")
            end)
        end

        local barMax = math.max(1, maxUnlocked)
        local isOverallSession = (sessionType == (Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Overall))
        for idx, ur in ipairs(unlockedRows) do
            local row = AcquireBarRow(idx)
            local pct = (sumTotal > 0) and ((ur.amt / sumTotal) * 100) or 0
            PositionAndStyleBarRow(row, idx, th, ur.classFile, ur.specIcon, barMax, ur.amt, false)
            row.nameFS:SetText(ur.name)
            SetUnlockedBarNumbers(row, ur.amt, ur.dps, pct)

            row.actorData = nil
            row.isOverallRow = isOverallSession
            row.overallSource = buildHoverSnapshots and {
                sessionType = sessionType,
                sourceGUID = ur.guid,
                sourceCreatureID = ur.creatureID,
                name = ur.name,
                classFilename = ur.classFile,
                specIconID = ur.specIcon,
                isLocalPlayer = ur.isLocal,
                totalAmount = ur.amt,
                amountPerSecond = ur.dps,
                computedPct = pct,
                preResolvedSpells = ur.preSpells,
            } or nil
            row.liveTimeline = nil
            row.sessionDuration = dur
            row.segmentTitle = titleText
            row:Show()

            if GameTooltip and GameTooltip:IsOwned(row) and row.overallSource then
                local built = BuildOverallActorSnapshot(row.overallSource, dur)
                row.actorData = built
                ShowActorSummaryTooltip(row, built, titleText)
            end
        end

        HideUnusedBarRows(#unlockedRows + 1)
        emptyFS:SetShown(#unlockedRows == 0)
        UpdateContentScrollBounds(#unlockedRows)
        return
    end

    -- Secret-safe live combat rendering: zero table allocations & zero secret string concatenation!
    local shown = 0
    for i = 1, #sources do
        local s = sources[i]
        if not ns.IsSecret(s) and type(s) == "table" then
            shown = shown + 1
            local row = AcquireBarRow(shown)
            local classFile = ns.SafeString(s.classFilename)
            local specIcon = ns.SafeNumber(s.specIconID)
            local isLocal = ns.SafeBool(s.isLocalPlayer)

            PositionAndStyleBarRow(row, shown, th, classFile, specIcon, topVal, s.totalAmount, true)
            if isLocal then
                row.nameFS:SetText(ns.ShortPlayerName(ns.SafeUnitName("player")) or "You")
            elseif ns.IsSecret(s.name) then
                pcall(row.nameFS.SetText, row.nameFS, s.name)
            else
                row.nameFS:SetText(ns.ShortPlayerName(s.name) or "Player")
            end

            row.pctFS:SetText("")
            row.pctFS:Hide()

            row.dpsFS:ClearAllPoints()
            row.dpsFS:SetPoint("RIGHT", row.bar, "RIGHT", -4, 0)
            SetDPSTextSafe(row.dpsFS, s.amountPerSecond)

            row.valFS:ClearAllPoints()
            row.valFS:SetPoint("RIGHT", row.dpsFS, "LEFT", -6, 0)
            SetAbbreviatedSecretText(row.valFS, s.totalAmount)

            row.actorData = nil
            row.overallSource = nil
            row.isOverallRow = false
            row.liveTimeline = nil
            row.sessionDuration = dur
            row.segmentTitle = titleText
            row:Show()

            if GameTooltip and GameTooltip:IsOwned(row) then
                ShowActorSummaryTooltip(row, nil, titleText)
            end
        end
    end

    HideUnusedBarRows(shown + 1)
    emptyFS:SetShown(shown == 0)
    UpdateContentScrollBounds(shown)
end

IsMinimized = function()
    return (ns.db ~= nil and ns.db.meterMinimized == true) or idleAutoMinimized
end

local function GetHeaderHeight()
    local th = ns.GetTheme()
    return th.isBlizzard and HEADER_H_BLIZZ or HEADER_H_DARK
end

local function GetCollapsedHeight()
    local th = ns.GetTheme()
    local edgePad = th.isBlizzard and 5 or 1
    return GetHeaderHeight() + edgePad * 2
end

local function GetPreferredInstanceSegment()
    if ns.db and ns.db.meterInstanceSegment == "CURRENT" then
        return "CURRENT"
    end
    return "OVERALL"
end

local function GetPreferredWorldSegment()
    if ns.db and ns.db.meterResetEachCombat == false then
        return (ns.db.meterWorldSegment == "CURRENT") and "CURRENT" or "OVERALL"
    end
    return "CURRENT"
end

RefreshDisplay = function()
    if not win or not win:IsShown() then return end
    local minimized = IsMinimized()

    if viewMode == "HISTORY" and selectedHistoryID then
        local seg, idx = GetHistorySegmentByID(selectedHistoryID)
        if seg then
            local timeSuffix = (seg.timeStr and seg.timeStr ~= "") and (" • " .. seg.timeStr) or ""
            local title = string.format("#%d %s (%s)", idx, seg.label or "Combat", FormatDuration(seg.duration or 0))
            segLabelFS:SetText(title)
            if not minimized then
                RenderSavedSegmentRows(seg, title .. timeSuffix, false)
            end
            return
        end
        viewMode = inInstance and GetPreferredInstanceSegment() or GetPreferredWorldSegment()
        selectedHistoryID = nil
    end

    if viewMode == "OVERALL" then
        local overallType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Overall
        local session = overallType and select(1, ns.GetNativeDamageSession(overallType)) or nil
        local dur = (not inCombat) and GetNativeDuration(session, overallType) or nil
        local hasNativeSources = session and not ns.IsSecret(session.combatSources)
            and type(session.combatSources) == "table" and #session.combatSources > 0

        if (hasNativeSources and not (reloggedWithSavedEpoch and not inCombat)) or inCombat then
            local title = dur and string.format("Overall (%s)", FormatDuration(dur)) or "Overall Data"
            segLabelFS:SetText(title)
            if not minimized then
                RenderNativeSessionRows(session, overallType, title, not inCombat)
            end
            return
        end

        local savedOverall = BuildSavedHistoryOverallSegment()
        if not savedOverall and hasNativeSources then
            local title = dur and string.format("Overall (%s)", FormatDuration(dur)) or "Overall Data"
            segLabelFS:SetText(title)
            if not minimized then
                RenderNativeSessionRows(session, overallType, title, true)
            end
            return
        end
        local title = savedOverall and string.format("Overall (%s)", FormatDuration(savedOverall.duration or 0)) or "Overall Data"
        segLabelFS:SetText(title)
        if not minimized then
            RenderSavedSegmentRows(savedOverall, title, true)
        end
        return
    end

    -- Default: "CURRENT"
    local curType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    if inCombat then
        local elapsed = (combatStartTime > 0) and math.max(0, GetTime() - combatStartTime) or 0
        local title = string.format("Current (%s)", FormatDuration(elapsed))
        segLabelFS:SetText(title)
        if minimized then return end
        if not sawDamageInCurrentCombat then
            -- Do not render previous fight's stale C_DamageMeter Current session before first hit lands!
            RenderSavedSegmentRows(nil, title, false)
        else
            RenderNativeSessionRows(curType and select(1, ns.GetNativeDamageSession(curType)) or nil, curType, title, false)
        end
        return
    end

    local seg = latestCurrentSegment
    if seg then
        local title = string.format("%s (%s)", seg.label or "Current Combat", FormatDuration(seg.duration or 0))
        segLabelFS:SetText(title)
        if not minimized then
            RenderSavedSegmentRows(seg, title, false)
        end
    else
        segLabelFS:SetText("Current Combat")
        if minimized then return end
        if sawDamageInCurrentCombat then
            RenderNativeSessionRows(curType and select(1, ns.GetNativeDamageSession(curType)) or nil, curType, "Current Combat", true)
        else
            RenderSavedSegmentRows(nil, "Current Combat", false)
        end
    end
end

--------------------------------------------------------------------------------
-- Segment List Popup Menu
--------------------------------------------------------------------------------
local function SetSegMenuScroll(y)
    if not segMenuContent or not segMenuClip then return end
    segMenuScrollY = Clamp(y, 0, segMenuMaxScroll)
    segMenuContent:ClearAllPoints()
    segMenuContent:SetPoint("TOPLEFT", segMenuClip, "TOPLEFT", 0, segMenuScrollY)
    segMenuContent:SetPoint("TOPRIGHT", segMenuClip, "TOPRIGHT", 0, segMenuScrollY)
end

local function PaintSegMenuRows(th)
    for _, row in ipairs(segMenuRows) do
        if row:IsShown() then
            if row.isHeader then
                row.bg:SetColorTexture(th.line[1], th.line[2], th.line[3], 0.22)
                row.leftFS:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
            elseif row.isSelected then
                row.bg:SetColorTexture(th.accent[1] * 0.22, th.accent[2] * 0.22, th.accent[3] * 0.22, 1)
                row.leftFS:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
            else
                row.bg:SetColorTexture(th.menu[1], th.menu[2], th.menu[3], 0)
                row.leftFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
            end
            row.rightFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
        end
    end
end

local function EnsureSegmentMenu()
    if segMenu then return end

    segMenu = CreateFrame("Frame", "CombeeMeterMenu", UIParent, "BackdropTemplate")
    segMenu:SetFrameStrata("TOOLTIP")
    segMenu:SetFrameLevel(15)
    segMenu:SetClampedToScreen(true)
    segMenu:EnableMouse(true)
    segMenu:EnableMouseWheel(true)
    segMenu:SetScript("OnHide", function()
        UpdateIdleAutoHideTimer()
    end)
    segMenu:SetScript("OnMouseWheel", function(_, delta)
        SetSegMenuScroll(segMenuScrollY - delta * 44)
    end)
    segMenu:Hide()
    UI.AttachOutsideClickCloser(segMenu, CloseSegmentMenu, function()
        return folderBtn and folderBtn:IsMouseOver()
    end)
    UI.RegisterPopupMenu(segMenu, CloseSegmentMenu)
    if UISpecialFrames then
        table.insert(UISpecialFrames, "CombeeMeterMenu")
    end

    segMenuClip = CreateFrame("Frame", nil, segMenu)
    segMenuClip:SetPoint("TOPLEFT", 4, -4)
    segMenuClip:SetPoint("BOTTOMRIGHT", -4, 4)
    segMenuClip:SetClipsChildren(true)

    segMenuContent = CreateFrame("Frame", nil, segMenuClip)
    segMenuContent:SetPoint("TOPLEFT", segMenuClip, "TOPLEFT", 0, 0)
    segMenuContent:SetPoint("TOPRIGHT", segMenuClip, "TOPRIGHT", 0, 0)
    segMenuContent:SetHeight(40)
end

local function ToggleSegmentMenu()
    TouchActivity()
    EnsureSegmentMenu()
    UI.CloseAllPopupMenus(segMenu)
    if segMenu:IsShown() then
        CloseSegmentMenu()
        return
    end

    local th = ns.GetTheme()
    ns.ApplyChrome(segMenu, "menu")

    local items = {
        {
            label = "Current Combat",
            right = inCombat and "LIVE" or (latestCurrentSegment and FormatDuration(latestCurrentSegment.duration) or ""),
            selected = (viewMode == "CURRENT"),
            onClick = function()
                viewMode = "CURRENT"
                selectedHistoryID = nil
                if ns.db then
                    if inInstance then
                        ns.db.meterInstanceSegment = "CURRENT"
                    elseif not ns.db.meterResetEachCombat then
                        ns.db.meterWorldSegment = "CURRENT"
                    end
                end
            end,
        },
        {
            label = "Overall Data",
            right = inInstance and (currentInstanceName or "Instance") or "Session",
            selected = (viewMode == "OVERALL"),
            onClick = function()
                viewMode = "OVERALL"
                selectedHistoryID = nil
                if ns.db then
                    if inInstance then
                        ns.db.meterInstanceSegment = "OVERALL"
                    elseif not ns.db.meterResetEachCombat then
                        ns.db.meterWorldSegment = "OVERALL"
                    end
                end
            end,
        },
    }

    local history = (ns.db and ns.db.combatHistory) or {}
    if #history > 0 then
        items[#items + 1] = { isHeader = true, label = string.format("Past Combats (%d)", #history) }
        for idx, seg in ipairs(history) do
            local segID = seg.id
            local timeTag = (seg.timeStr and seg.timeStr ~= "") and (seg.timeStr .. "  ") or ""
            items[#items + 1] = {
                label = string.format("#%d  %s", idx, seg.label or "Combat"),
                right = string.format("%s%s (%s)", timeTag, FormatCompactNumber(seg.totalDamage or 0), FormatDuration(seg.duration or 0)),
                selected = (viewMode == "HISTORY" and selectedHistoryID == segID),
                onClick = function()
                    viewMode = "HISTORY"
                    selectedHistoryID = segID
                end,
            }
        end
    end

    local rowH = 21
    local y = 0
    for i = 1, math.max(#items, #segMenuRows) do
        local row = segMenuRows[i]
        if i <= #items then
            local item = items[i]
            if not row then
                row = CreateFrame("Button", nil, segMenuContent)
                row:SetHeight(rowH)
                row.bg = UI.Fill(row, th.menu, 0)
                row.leftFS = UI.MakeText(row, 11, th.text, "LEFT", true)
                row.rightFS = UI.MakeText(row, 10, th.dim, "RIGHT", true)
                row.rightFS:SetPoint("RIGHT", -6, 0)
                row.leftFS:SetPoint("LEFT", 7, 0)
                row.leftFS:SetPoint("RIGHT", row.rightFS, "LEFT", -6, 0)
                segMenuRows[i] = row
            end

            local h = item.isHeader and 18 or rowH
            row:SetHeight(h)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", segMenuContent, "TOPLEFT", 0, -y)
            row:SetPoint("TOPRIGHT", segMenuContent, "TOPRIGHT", 0, -y)
            y = y + h

            row.isHeader = item.isHeader == true
            row.isSelected = item.selected == true
            row.leftFS:SetText(item.label)
            row.rightFS:SetText(item.right or "")

            if row.isHeader then
                row:EnableMouse(false)
                row:SetScript("OnEnter", nil)
                row:SetScript("OnLeave", nil)
                row:SetScript("OnClick", nil)
            else
                row:EnableMouse(true)
                row:SetScript("OnEnter", function(self)
                    local cur = ns.GetTheme()
                    self.bg:SetColorTexture(cur.btnHov[1], cur.btnHov[2], cur.btnHov[3], 0.88)
                end)
                row:SetScript("OnLeave", function(self)
                    local cur = ns.GetTheme()
                    if self.isSelected then
                        self.bg:SetColorTexture(cur.accent[1] * 0.22, cur.accent[2] * 0.22, cur.accent[3] * 0.22, 1)
                    else
                        self.bg:SetColorTexture(cur.menu[1], cur.menu[2], cur.menu[3], 0)
                    end
                end)
                row:SetScript("OnClick", function()
                    item.onClick()
                    if idleAutoMinimized then
                        idleAutoMinimized = false
                        ApplyMinimizedLayout()
                    end
                    CloseSegmentMenu()
                    SetScrollOffset(0)
                    UpdateIdleAutoHideTimer()
                    RefreshDisplay()
                end)
            end
            row:Show()
        elseif row then
            row:Hide()
        end
    end

    PaintSegMenuRows(th)

    local menuW = math.max(256, (win and win:GetWidth()) or 256)
    local visibleH = math.min(260, y)
    segMenuContent:SetHeight(math.max(1, y))
    segMenu:SetSize(menuW, visibleH + 8)
    segMenuMaxScroll = math.max(0, y - visibleH)
    SetSegMenuScroll(0)

    segMenu:ClearAllPoints()
    local wy = win and select(2, win:GetCenter()) or 100
    local uiH = (UIParent and UIParent:GetHeight()) or 768
    if wy < (uiH * 0.45) then
        segMenu:SetPoint("BOTTOMLEFT", win, "TOPLEFT", 0, 3)
    else
        segMenu:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -2)
    end

    segMenu:Show()
end

--------------------------------------------------------------------------------
-- Window Construction & Theme
--------------------------------------------------------------------------------
local function SaveWindowPosition()
    if not win or not ns.db then return end
    -- Normalize anchor to nearest screen quadrant corner so BOTTOMLEFT meters continue growing upward cleanly!
    local left, bottom, w, h = win:GetLeft(), win:GetBottom(), win:GetWidth(), win:GetHeight()
    local uiW = (UIParent and UIParent:GetWidth()) or 1200
    local uiH = (UIParent and UIParent:GetHeight()) or 768
    if left and bottom and w and h and uiW > 0 and uiH > 0 then
        local cx, cy = left + w * 0.5, bottom + h * 0.5
        local vHalf = (cy <= uiH * 0.5) and "BOTTOM" or "TOP"
        local hHalf = (cx <= uiW * 0.5) and "LEFT" or "RIGHT"
        local pt = vHalf .. hHalf
        local x = (hHalf == "LEFT") and left or ((left + w) - uiW)
        local y = (vHalf == "BOTTOM") and bottom or ((bottom + h) - uiH)

        ns.db.meterPoint = pt
        ns.db.meterRelPoint = pt
        ns.db.meterX = math.floor((ns.SafeNumber(x) or 0) + 0.5)
        ns.db.meterY = math.floor((ns.SafeNumber(y) or 0) + 0.5)
        ns.db.meterWidth = Clamp(math.floor((ns.SafeNumber(w) or 256) + 0.5), MIN_WIDTH, MAX_WIDTH)
        if not IsMinimized() then
            ns.db.meterHeight = Clamp(math.floor((ns.SafeNumber(h) or 182) + 0.5), MIN_HEIGHT, MAX_HEIGHT)
        end

        win:ClearAllPoints()
        win:SetSize(ns.db.meterWidth, IsMinimized() and GetCollapsedHeight() or (ns.db.meterHeight or 182))
        win:SetPoint(pt, UIParent, pt, ns.db.meterX, ns.db.meterY)
        return
    end

    local pt, _, relPt, x, y = win:GetPoint(1)
    if pt then
        ns.db.meterPoint = ns.SafeString(pt) or "BOTTOMLEFT"
        ns.db.meterRelPoint = ns.SafeString(relPt) or ns.db.meterPoint
        ns.db.meterX = math.floor((ns.SafeNumber(x) or 0) + 0.5)
        ns.db.meterY = math.floor((ns.SafeNumber(y) or 0) + 0.5)
    end
end

local function MakeHeaderIconBtn(parent, label, tooltipTitle, tooltipSub, onClick)
    local th = ns.GetTheme()
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(22, 22)
    b.bg = UI.Fill(b, th.btn)
    b.edges = UI.Border(b, th.line)
    b.lbl = UI.MakeText(b, 11, th.btnText, "CENTER", true)
    b.lbl:SetPoint("CENTER", 0, 0)
    b.lbl:SetText(label)
    ns.EnsureBlizzButtonSkin(b, "redSquare")

    b.isDown = false
    function b:Paint(hovered)
        local cur = ns.GetTheme()
        local isHov = (hovered == true)
        if self.blizzKindFn then
            ns.EnsureBlizzButtonSkin(self, self.blizzKindFn())
        end
        if cur.isBlizzard then
            local state = self.isDown and "pressed" or (isHov and "hover" or "normal")
            local _, hasBakedGlyph = ns.PaintBlizzButtonSkin(self, state, false)
            self.bg:SetAlpha(0)
            UI.SetEdgesColor(self.edges, cur.line, 0)
            if self.blizzGlyphHidesContent then
                if self.icon then self.icon:SetShown((not hasBakedGlyph) and self.hasDarkIcon == true) end
                if self.lbl then self.lbl:SetShown((not hasBakedGlyph) and not (self.hasDarkIcon == true)) end
            end
            if isHov then
                self.lbl:SetTextColor(1.00, 0.96, 0.80, 1)
            else
                self.lbl:SetTextColor(cur.btnText[1], cur.btnText[2], cur.btnText[3], 1)
            end
            if self.iconTintByTheme and self.icon then
                if isHov then
                    self.icon:SetVertexColor(1.00, 0.95, 0.65, 1)
                else
                    self.icon:SetVertexColor(1.00, 0.86, 0.32, 1)
                end
            end
        else
            ns.PaintBlizzButtonSkin(self, "normal", false)
            self.bg:SetAlpha(1)
            local col = isHov and cur.btnHov or cur.btn
            self.bg:SetColorTexture(col[1], col[2], col[3], 1)
            UI.SetEdgesColor(self.edges, cur.line, 1)
            if self.blizzGlyphHidesContent then
                if self.icon then self.icon:SetShown(self.hasDarkIcon == true) end
                if self.lbl then self.lbl:SetShown(not (self.hasDarkIcon == true)) end
            end
            self.lbl:SetTextColor(cur.btnText[1], cur.btnText[2], cur.btnText[3], 1)
            if self.iconTintByTheme and self.icon then
                if isHov then
                    self.icon:SetVertexColor(cur.accent[1], cur.accent[2], cur.accent[3], 1)
                else
                    self.icon:SetVertexColor(cur.btnText[1], cur.btnText[2], cur.btnText[3], 1)
                end
            end
        end
    end

    b:SetScript("OnEnter", function(self)
        TouchActivity()
        self:Paint(true)
        if GameTooltip then
            AnchorSmartTooltip(self)
            GameTooltip:ClearLines()
            local tTitle = (type(tooltipTitle) == "function") and tooltipTitle() or tooltipTitle
            local tSub = (type(tooltipSub) == "function") and tooltipSub() or tooltipSub
            if tTitle then GameTooltip:AddLine(tTitle, 1, 1, 1) end
            if tSub then GameTooltip:AddLine(tSub, 0.78, 0.83, 0.88) end
            GameTooltip:Show()
        end
    end)
    b:SetScript("OnLeave", function(self)
        self.isDown = false
        self:Paint(false)
        HideTooltipIfOwned(self)
    end)
    b:SetScript("OnMouseDown", function(self)
        self.isDown = true
        self:Paint(true)
    end)
    b:SetScript("OnMouseUp", function(self)
        self.isDown = false
        self:Paint(self:IsMouseOver())
    end)
    b:SetScript("OnClick", function(self)
        HideTooltipIfOwned(self)
        self:Paint(false)
        if onClick then onClick(self) end
    end)
    return b
end

ApplyMinimizedLayout = function()
    if not win then return end
    local minimized = IsMinimized()
    local collapsedH = GetCollapsedHeight()
    local expandedH = Clamp((ns.db and ns.db.meterHeight) or 182, MIN_HEIGHT, MAX_HEIGHT)

    if minBtn then
        if minBtn.lbl then
            minBtn.lbl:SetText(minimized and "+" or "-")
        end
        if minBtn.icon then
            local okAtlas = ns.TrySetAtlas(
                minBtn.icon,
                minimized and { "NPE_ArrowUp", "Minimal_Slider_Arrow" } or { "NPE_ArrowDown" },
                false
            )
            minBtn.hasDarkIcon = okAtlas
            if okAtlas then
                minBtn.icon:SetSize(12, 12)
            end
        end
        minBtn:Paint(minBtn:IsMouseOver())
    end
    if header and header.sep then
        header.sep:SetShown(not minimized)
    end
    if clipFrame then
        if minimized then
            HideTooltipIfDescendant(clipFrame)
        end
        clipFrame:SetShown(not minimized)
    end
    if topResizeBar then topResizeBar:SetShown(not minimized) end
    if resizeGrip then resizeGrip:SetShown(not minimized) end

    win:SetResizable(not minimized)
    if win.SetResizeBounds then
        win:SetResizeBounds(MIN_WIDTH, minimized and collapsedH or MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
    end
    win:SetHeight(minimized and collapsedH or expandedH)
end

local function ClearIdleAutoMinimize()
    if not idleAutoMinimized then return false end
    idleAutoMinimized = false
    ApplyMinimizedLayout()
    return true
end

local function SetMinimized(minimized)
    if not ns.db then return end
    idleAutoMinimized = false
    ns.db.meterMinimized = minimized and true or false
    CloseSegmentMenu()
    ApplyMinimizedLayout()
    UpdateIdleAutoHideTimer()
    if win and win:IsShown() then
        RefreshDisplay()
    end
end

local function ApplyMeterOpacity()
    if not win then return end
    win:SetAlpha(Clamp((ns.db and ns.db.meterOpacity) or 1.0, 0.15, 1.0))
end

local function BuildWindow()
    if win then return win end
    local th = ns.GetTheme()
    local db = ns.db or ns.DEFAULTS

    win = CreateFrame("Frame", "CombeeMeter", UIParent, "BackdropTemplate")
    win:SetSize(
        Clamp(db.meterWidth or 256, MIN_WIDTH, MAX_WIDTH),
        Clamp(db.meterHeight or 182, MIN_HEIGHT, MAX_HEIGHT)
    )
    win:SetPoint(
        db.meterPoint or "BOTTOMLEFT",
        UIParent,
        db.meterRelPoint or "BOTTOMLEFT",
        db.meterX or 14,
        db.meterY or 14
    )
    win:SetFrameStrata("LOW")
    win:SetMovable(true)
    win:SetResizable(true)
    if win.SetResizeBounds then
        win:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
    end
    win:SetClampedToScreen(true)
    win:EnableMouse(true)
    win:Hide()

    win:SetScript("OnShow", function()
        TouchActivity()
        if inCombat then StartLiveTicker() end
        UpdateIdleAutoHideTimer()
        RefreshDisplay()
    end)
    win:SetScript("OnHide", function(self)
        CloseSegmentMenu()
        StopLiveTicker()
        StopRefreshThrottle()
        StopIdleTicker()
        HideTooltipIfDescendant(self)
        if folderBtn then
            if folderBtn.depositAnim then folderBtn.depositAnim:Stop() end
            if folderBtn.depositFlashAnim then folderBtn.depositFlashAnim:Stop() end
            if folderBtn.depositFlash then
                folderBtn.depositFlash:SetAlpha(0)
                folderBtn.depositFlash:Hide()
            end
        end
    end)
    win:SetScript("OnSizeChanged", function()
        UpdateContentScrollBounds(lastShownRowCount)
    end)

    header = CreateFrame("Frame", nil, win)
    header:SetHeight(GetHeaderHeight())
    header:EnableMouse(true)
    header:RegisterForDrag("LeftButton")
    header.bg = UI.Fill(header, th.card, 0.92)
    header.sep = header:CreateTexture(nil, "BORDER")
    header.sep:SetHeight(1)
    header.sep:SetPoint("BOTTOMLEFT", 0, 0)
    header.sep:SetPoint("BOTTOMRIGHT", 0, 0)

    local function StartDrag()
        CloseSegmentMenu()
        win:StartMoving()
    end
    local function StopDrag()
        win:StopMovingOrSizing()
        SaveWindowPosition()
        TouchActivity()
    end
    header:SetScript("OnDragStart", StartDrag)
    header:SetScript("OnDragStop", StopDrag)

    minBtn = MakeHeaderIconBtn(
        header,
        IsMinimized() and "+" or "-",
        function() return IsMinimized() and "Expand Damage Meter" or "Minimize Damage Meter" end,
        function() return IsMinimized() and "Restores player damage bars" or "Collapses bars to a compact titlebar" end,
        function()
            TouchActivity()
            SetMinimized(not IsMinimized())
        end
    )
    minBtn:SetPoint("RIGHT", header, "RIGHT", -3, 0)
    minBtn.blizzKindFn = function()
        return IsMinimized() and "expand" or "condense"
    end
    minBtn.blizzGlyphHidesContent = true
    minBtn.iconTintByTheme = true
    minBtn.icon = minBtn:CreateTexture(nil, "ARTWORK")
    minBtn.icon:SetSize(12, 12)
    minBtn.icon:SetPoint("CENTER", 0, 0)
    minBtn.icon:Hide()

    resetBtn = MakeHeaderIconBtn(header, "", "Reset Damage Data", "Clears live sessions & saved combat history", function()
        DamageMeter:ResetAllData(true)
    end)
    resetBtn:SetPoint("RIGHT", minBtn, "LEFT", -3, 0)
    resetBtn.lbl:Hide()
    resetBtn.blizzKindFn = function() return "refresh" end
    resetBtn.blizzGlyphHidesContent = true
    resetBtn.hasDarkIcon = true
    resetBtn.iconTintByTheme = true
    resetBtn.icon = resetBtn:CreateTexture(nil, "ARTWORK")
    resetBtn.icon:SetSize(13, 13)
    resetBtn.icon:SetPoint("CENTER", 0, 0)
    resetBtn.icon:SetTexture("Interface\\Buttons\\UI-RefreshButton")

    folderBtn = MakeHeaderIconBtn(
        header,
        "",
        "Combat Encounters",
        "Switch between Current, Overall & past combats",
        ToggleSegmentMenu
    )
    folderBtn:SetPoint("LEFT", header, "LEFT", 3, 0)
    folderBtn.lbl:Hide()
    folderBtn.blizzKindFn = function() return "folder" end
    folderBtn.blizzGlyphHidesContent = true
    folderBtn.hasDarkIcon = true

    folderBtn.icon = folderBtn:CreateTexture(nil, "ARTWORK")
    folderBtn.icon:SetSize(15, 15)
    folderBtn.icon:SetPoint("CENTER", 0, 0)
    folderBtn.icon:SetTexture("Interface\\Buttons\\UI-GuildButton-PublicNote-Up")

    folderBtn.depositFlash = folderBtn:CreateTexture(nil, "OVERLAY")
    folderBtn.depositFlash:SetAllPoints()
    folderBtn.depositFlash:SetBlendMode("ADD")
    folderBtn.depositFlash:SetColorTexture(1.00, 0.82, 0.24, 1)
    folderBtn.depositFlash:SetAlpha(0)
    folderBtn.depositFlash:Hide()

    local depAnim = folderBtn:CreateAnimationGroup()
    local scUp = depAnim:CreateAnimation("Scale")
    scUp:SetOrder(1)
    scUp:SetDuration(0.11)
    scUp:SetScaleFrom(1, 1)
    scUp:SetScaleTo(1.28, 1.28)
    scUp:SetOrigin("CENTER", 0, 0)
    scUp:SetSmoothing("OUT")

    local scDn = depAnim:CreateAnimation("Scale")
    scDn:SetOrder(2)
    scDn:SetDuration(0.18)
    scDn:SetScaleFrom(1.28, 1.28)
    scDn:SetScaleTo(1, 1)
    scDn:SetOrigin("CENTER", 0, 0)
    scDn:SetSmoothing("IN_OUT")
    folderBtn.depositAnim = depAnim

    local flashAnim = folderBtn.depositFlash:CreateAnimationGroup()
    local fIn = flashAnim:CreateAnimation("Alpha")
    fIn:SetOrder(1)
    fIn:SetDuration(0.09)
    fIn:SetFromAlpha(0)
    fIn:SetToAlpha(0.85)
    fIn:SetSmoothing("OUT")

    local fOut = flashAnim:CreateAnimation("Alpha")
    fOut:SetOrder(2)
    fOut:SetDuration(0.32)
    fOut:SetFromAlpha(0.85)
    fOut:SetToAlpha(0)
    fOut:SetSmoothing("IN")

    flashAnim:SetScript("OnPlay", function()
        folderBtn.depositFlash:Show()
    end)
    flashAnim:SetScript("OnFinished", function()
        folderBtn.depositFlash:SetAlpha(0)
        folderBtn.depositFlash:Hide()
    end)
    folderBtn.depositFlashAnim = flashAnim

    segLabelFS = UI.MakeText(header, 11, th.text, "LEFT", true)
    segLabelFS:SetPoint("LEFT", folderBtn, "RIGHT", 6, 0)
    segLabelFS:SetPoint("RIGHT", resetBtn, "LEFT", -6, 0)
    segLabelFS:SetText("Current Combat")

    clipFrame = CreateFrame("Frame", nil, win)
    clipFrame:SetClipsChildren(true)
    clipFrame:EnableMouseWheel(true)
    clipFrame:SetScript("OnMouseWheel", function(_, delta)
        TouchActivity()
        SetScrollOffset(scrollY - delta * ROW_STEP * 2)
    end)

    contentFrame = CreateFrame("Frame", nil, clipFrame)
    contentFrame:SetPoint("TOPLEFT", clipFrame, "TOPLEFT", 0, 0)
    contentFrame:SetPoint("TOPRIGHT", clipFrame, "TOPRIGHT", 0, 0)
    contentFrame:SetHeight(120)

    emptyFS = UI.MakeText(clipFrame, 11, th.dim, "CENTER", false)
    emptyFS:SetPoint("CENTER", clipFrame, "CENTER", 0, 2)
    emptyFS:SetText("Waiting for combat...")

    -- Subtle top-edge resize strip so bottom-left anchored meters can grow upward smoothly
    topResizeBar = CreateFrame("Frame", nil, win)
    topResizeBar:SetHeight(5)
    topResizeBar:SetPoint("TOPLEFT", win, "TOPLEFT", 6, 1)
    topResizeBar:SetPoint("TOPRIGHT", win, "TOPRIGHT", -6, 1)
    topResizeBar:SetFrameLevel(win:GetFrameLevel() + 8)
    topResizeBar:EnableMouse(true)
    topResizeBar:SetScript("OnMouseDown", function(_, btn)
        if btn == "LeftButton" then
            CloseSegmentMenu()
            win:StartSizing("TOP")
        end
    end)
    topResizeBar:SetScript("OnMouseUp", function(_, btn)
        if btn ~= "LeftButton" then return end
        win:StopMovingOrSizing()
        SaveWindowPosition()
        RefreshDisplay()
    end)

    -- Bottom-right corner resize grip (for horizontal/diagonal resizing)
    resizeGrip = CreateFrame("Button", nil, win)
    resizeGrip:SetSize(12, 12)
    resizeGrip:SetFrameLevel(win:GetFrameLevel() + 8)
    resizeGrip.tex = resizeGrip:CreateTexture(nil, "OVERLAY")
    resizeGrip.tex:SetAllPoints()
    resizeGrip.tex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    resizeGrip:SetScript("OnEnter", function(self)
        TouchActivity()
        self.tex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    end)
    resizeGrip:SetScript("OnLeave", function(self)
        self.tex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    end)
    resizeGrip:SetScript("OnMouseDown", function(self, btn)
        if btn == "LeftButton" then
            CloseSegmentMenu()
            self.tex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
            win:StartSizing("BOTTOMRIGHT")
        end
    end)
    resizeGrip:SetScript("OnMouseUp", function(self, btn)
        if btn ~= "LeftButton" then return end
        win:StopMovingOrSizing()
        self.tex:SetTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
        SaveWindowPosition()
        RefreshDisplay()
    end)

    DamageMeter:ApplyTheme()
    return win
end

function DamageMeter:ApplyTheme()
    if not win then return end
    local th = ns.GetTheme()
    ns.ApplyChrome(win, "meter")

    local headerH = GetHeaderHeight()
    local edgePad = th.isBlizzard and 5 or 1
    local innerPad = th.isBlizzard and 7 or 5
    local btnSize = th.isBlizzard and 24 or 22
    local btnPad = th.isBlizzard and 5 or 3

    header:SetHeight(headerH)
    header:ClearAllPoints()
    header:SetPoint("TOPLEFT", win, "TOPLEFT", edgePad, -edgePad)
    header:SetPoint("TOPRIGHT", win, "TOPRIGHT", -edgePad, -edgePad)

    minBtn:SetSize(btnSize, btnSize)
    minBtn:ClearAllPoints()
    minBtn:SetPoint("RIGHT", header, "RIGHT", -btnPad, 0)

    resetBtn:SetSize(btnSize, btnSize)
    resetBtn:ClearAllPoints()
    resetBtn:SetPoint("RIGHT", minBtn, "LEFT", -3, 0)
    if resetBtn.icon then
        resetBtn.icon:SetSize(th.isBlizzard and 13 or 14, th.isBlizzard and 13 or 14)
    end

    folderBtn:SetSize(btnSize, btnSize)
    folderBtn:ClearAllPoints()
    folderBtn:SetPoint("LEFT", header, "LEFT", btnPad, 0)
    if folderBtn.icon then
        folderBtn.icon:SetSize(th.isBlizzard and 13 or 14, th.isBlizzard and 13 or 14)
    end

    clipFrame:ClearAllPoints()
    clipFrame:SetPoint("TOPLEFT", win, "TOPLEFT", innerPad, -(headerH + edgePad + 3))
    clipFrame:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -innerPad, innerPad)

    resizeGrip:ClearAllPoints()
    resizeGrip:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -edgePad, edgePad)

    if th.isBlizzard then
        header.bg:SetColorTexture(0.14, 0.11, 0.08, 0.80)
        header.sep:SetColorTexture(th.line[1], th.line[2], th.line[3], 0.82)
        segLabelFS:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
    else
        header.bg:SetColorTexture(th.card[1], th.card[2], th.card[3], 0.95)
        header.sep:SetColorTexture(th.line[1], th.line[2], th.line[3], 0.85)
        segLabelFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
    end
    emptyFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.85)
    folderBtn:Paint()
    resetBtn:Paint()
    minBtn:Paint()
    ApplyMeterOpacity()
    ApplyMinimizedLayout()
    if segMenu then
        ns.ApplyChrome(segMenu, "menu")
        PaintSegMenuRows(th)
    end
    if win:IsShown() then
        RefreshDisplay()
    end
end

--------------------------------------------------------------------------------
-- Show / Hide / Reset / Position / Instance & Combat Lifecycle
--------------------------------------------------------------------------------
local function ShowMeter()
    BuildWindow()
    TouchActivity()
    if not win:IsShown() then
        win:Show()
    else
        UpdateIdleAutoHideTimer()
        RefreshDisplay()
    end
end

function DamageMeter:ApplyVisibility()
    if not ns.db or not ns.IsFeatureActive("damageMeter") then return end
    if ns.db.showDamageMeter then
        ShowMeter()
    else
        idleAutoMinimized = false
        if win then
            ApplyMinimizedLayout()
            win:Hide()
        end
    end
end

function DamageMeter:GetDepositTarget()
    if not ns.IsFeatureActive("damageMeter") then return nil end
    if not win or not win:IsShown() or not folderBtn or not folderBtn:IsShown() then
        return nil
    end
    return folderBtn
end

function DamageMeter:PlayDepositPulse()
    if not folderBtn or not folderBtn:IsShown() then return end
    if folderBtn.depositAnim then
        folderBtn.depositAnim:Stop()
        folderBtn.depositAnim:Play()
    end
    if folderBtn.depositFlashAnim then
        folderBtn.depositFlashAnim:Stop()
        folderBtn.depositFlashAnim:Play()
    end
end

function DamageMeter:OnSettingsChanged(reason)
    if not ns.IsFeatureActive("damageMeter") then return end
    TouchActivity()
    if reason == nil or reason == "opacity" then
        ApplyMeterOpacity()
    end
    if reason == nil or reason == "timelineThreshold" then
        if ns.CombatController and ns.CombatController.RefreshGroupRoster then
            ns.CombatController:RefreshGroupRoster()
        end
    end
    if (reason == nil or reason == "resetRule") and not inInstance and ns.db and viewMode ~= "HISTORY" then
        if ns.db.meterResetEachCombat and viewMode == "OVERALL" and not inCombat then
            viewMode = "CURRENT"
        elseif not ns.db.meterResetEachCombat then
            viewMode = GetPreferredWorldSegment()
        end
    end
    if reason == nil or reason == "autoHide" or reason == "resetRule" then
        if idleAutoMinimized and ((ns.db and ns.db.meterAutoHideSeconds) or 60) >= ns.METER_NO_AUTOHIDE then
            ClearIdleAutoMinimize()
        end
        UpdateIdleAutoHideTimer()
    end
    if win and win:IsShown() then
        RefreshDisplay()
    end
end

function DamageMeter:Toggle()
    if not ns.db or not ns.IsFeatureActive("damageMeter") then return end
    BuildWindow()
    ns.db.showDamageMeter = not win:IsShown()
    if ns.Options and ns.Options.Refresh then
        ns.Options:Refresh()
    end
    self:ApplyVisibility()
end

function DamageMeter:ResetPosition()
    if not ns.db then return end
    ns.db.meterPoint = ns.DEFAULTS.meterPoint
    ns.db.meterRelPoint = ns.DEFAULTS.meterRelPoint
    ns.db.meterX = ns.DEFAULTS.meterX
    ns.db.meterY = ns.DEFAULTS.meterY
    ns.db.meterWidth = ns.DEFAULTS.meterWidth
    ns.db.meterHeight = ns.DEFAULTS.meterHeight
    ns.db.meterMinimized = false
    idleAutoMinimized = false
    if win then
        ApplyMinimizedLayout()
        win:ClearAllPoints()
        win:SetSize(ns.db.meterWidth, ns.db.meterHeight)
        win:SetPoint(ns.db.meterPoint, UIParent, ns.db.meterRelPoint, ns.db.meterX, ns.db.meterY)
        RefreshDisplay()
    end
end

function DamageMeter:ResetAllData(announce)
    if ns.db then
        if type(ns.db.combatHistory) == "table" then
            wipe(ns.db.combatHistory)
        end
        ns.db.overallEpoch = (ns.db.overallEpoch or 1) + 1
    end
    wipe(sessionTimelines)
    reloggedWithSavedEpoch = false
    latestCurrentSegment = nil
    selectedHistoryID = nil
    sawDamageInCurrentCombat = false
    lastSessionUpdateTime = 0
    lastFinalizedSessionID = nil
    if viewMode == "HISTORY" then
        viewMode = inInstance and GetPreferredInstanceSegment() or GetPreferredWorldSegment()
    end

    if C_DamageMeter and C_DamageMeter.ResetAllCombatSessions then
        if inCombat then
            local ok = pcall(C_DamageMeter.ResetAllCombatSessions)
            if not ok then
                pendingNativeReset = true
            end
        else
            pcall(C_DamageMeter.ResetAllCombatSessions)
        end
    end
    if ns.CombatController and ns.CombatController.OnMeterReset then
        ns.CombatController:OnMeterReset()
    end

    if win and win:IsShown() then
        SetScrollOffset(0)
        RefreshDisplay()
    end
    if announce then
        ns.Print("Damage meter & saved combat history cleared.")
    end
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

local function IsSameUnresetInstance(prev, instType, mapID, diffID, instName, lockoutID)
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

    -- Only compare difficulty when BOTH are non-zero (GetInstanceInfo often reports 0 on initial PLAYER_ENTERING_WORLD!)
    local prevDiff = ns.SafeNumber(prev.diffID) or 0
    if prevDiff > 0 and diffID > 0 and prevDiff ~= diffID then
        return false
    end

    -- Saved raid/heroic lockout ID equality is authoritative when both are known
    local prevLockout = ns.SafeNumber(prev.lockoutID)
    if prevLockout and prevLockout > 0 and lockoutID and lockoutID > 0 then
        return prevLockout == lockoutID
    end

    -- For unlocked dungeons: only treat as a different copy if previous run was grouped and player entered with a 100% disjoint party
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

local function EnrichLastInstanceRecord(instType, mapID, diffID, instName, lockoutID)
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

local function CheckZoneAndInstance(event, isInitialLogin, isReloadingUi)
    if not ns.db or not IsInInstance then return end
    if event == "PLAYER_ENTERING_WORLD" and isInitialLogin and not isReloadingUi then
        latestCurrentSegment = nil
        lastFinalizedSessionID = nil
        -- Preserve active epoch if player has an ongoing un-reset instance so relogging mid-run keeps Overall history;
        -- otherwise start a fresh epoch for the new game session!
        if type(ns.db.lastInstance) == "table" then
            reloggedWithSavedEpoch = true
        else
            ns.db.overallEpoch = (ns.db.overallEpoch or 1) + 1
            reloggedWithSavedEpoch = false
        end
    end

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

    local wasInInstanceNow = inInstance
    local prevInstType = lastKnownInstanceType
    local firstSessionCheck = not checkedZoneThisSession
    checkedZoneThisSession = true
    inInstance = nowInInst
    lastKnownInstanceType = nowInInst and instType or "none"
    currentInstanceName = instName

    if nowInInst then
        if not wasInInstanceNow and RequestRaidInfo then
            pcall(RequestRaidInfo)
        end
        local lockoutID = GetActiveSavedLockoutID(instName, diffID)
        local sameUnreset = (not pendingLFGInstanceEntry)
            and IsSameUnresetInstance(ns.db.lastInstance, instType, mapID, diffID, instName, lockoutID)
        pendingLFGInstanceEntry = false

        local isNewInstanceEntry = not sameUnreset
        if isNewInstanceEntry then
            ns.db.lastInstance = nil
        end
        EnrichLastInstanceRecord(instType, mapID, diffID, instName, lockoutID)
        StopIdleTicker()
        local unminimizedOnEntry = ClearIdleAutoMinimize()

        if isNewInstanceEntry then
            viewMode = GetPreferredInstanceSegment()
            selectedHistoryID = nil
            if ns.db.meterResetOnInstance then
                DamageMeter:ResetAllData(false)
                if ns.db.showDamageMeter then
                    ns.Print("Entered " .. ((instName and instName ~= "") and instName or "instance") .. " — damage meter reset.")
                end
            end
            if ns.db.showDamageMeter then
                ShowMeter()
            end
        elseif firstSessionCheck or not wasInInstanceNow then
            -- Re-entering the same un-reset instance (or /reload / relog inside it):
            -- restore preferred instance segment and un-collapse idle-minimized meter without resetting data!
            viewMode = GetPreferredInstanceSegment()
            selectedHistoryID = nil
            if ns.db.showDamageMeter then
                ShowMeter()
            end
        elseif unminimizedOnEntry and win and win:IsShown() then
            RefreshDisplay()
        end
    else
        -- Leaving a BG or Arena always concludes that match; dungeons/raids keep `lastInstance` until actually reset!
        if wasInInstanceNow and (prevInstType == "pvp" or prevInstType == "arena") then
            ns.db.lastInstance = nil
        end
        if firstSessionCheck then
            viewMode = GetPreferredWorldSegment()
            if ns.db.showDamageMeter then
                ShowMeter()
            end
        elseif wasInInstanceNow then
            TouchActivity()
            if viewMode ~= "HISTORY" then
                viewMode = GetPreferredWorldSegment()
            end
        end
        UpdateIdleAutoHideTimer()
        if win and win:IsShown() then
            RefreshDisplay()
        end
    end
end

function DamageMeter:OnCombatStart(now)
    local wasAlreadyInCombat = inCombat and sawDamageInCurrentCombat
    inCombat = true
    combatStartTime = now or GetTime()
    -- Preserve mid-combat /reload state as well as opening-hit pulls where SESSION_UPDATED fired moments before REGEN_DISABLED!
    sawDamageInCurrentCombat = wasAlreadyInCombat or ((combatStartTime - lastSessionUpdateTime) <= 1.0)
    latestCurrentSegment = nil
    TouchActivity()
    StopIdleTicker()
    CloseSegmentMenu()
    ClearIdleAutoMinimize()

    if inInstance then
        if viewMode == "HISTORY" then
            viewMode = GetPreferredInstanceSegment()
            selectedHistoryID = nil
        end
    elseif ns.db and ns.db.meterResetEachCombat then
        viewMode = "CURRENT"
        selectedHistoryID = nil
    elseif viewMode == "HISTORY" then
        viewMode = GetPreferredWorldSegment()
        selectedHistoryID = nil
    end

    if ns.db and ns.db.showDamageMeter then
        ShowMeter()
    end
    if win and win:IsShown() then
        StartLiveTicker()
        RefreshDisplay()
    end
end

-- Resume tracking after mid-encounter personal combat drop (e.g. Feign Death / Vanish while boss/party fight continues)
function DamageMeter:OnCombatResume(now)
    inCombat = true
    if combatStartTime <= 0 then
        combatStartTime = now or GetTime()
    end
    sawDamageInCurrentCombat = true
    TouchActivity()
    StopIdleTicker()
    CloseSegmentMenu()
    ClearIdleAutoMinimize()

    if ns.db and ns.db.showDamageMeter then
        ShowMeter()
    end
    if win and win:IsShown() then
        StartLiveTicker()
        RefreshDisplay()
    end
end

function DamageMeter:OnCombatEnd(endNow)
    inCombat = false
    combatEndTime = endNow or GetTime()
    TouchActivity()
    StopLiveTicker()

    if pendingNativeReset and C_DamageMeter and C_DamageMeter.ResetAllCombatSessions then
        pendingNativeReset = false
        pcall(C_DamageMeter.ResetAllCombatSessions)
        if ns.CombatController and ns.CombatController.OnMeterReset then
            ns.CombatController:OnMeterReset()
        end
    end

    UpdateIdleAutoHideTimer()
    if win and win:IsShown() then
        RefreshDisplay()
    end
end

function DamageMeter:OnMeterSessionUpdated()
    lastSessionUpdateTime = GetTime()
    if inCombat then
        sawDamageInCurrentCombat = true
    end
    if win and win:IsShown() and viewMode ~= "HISTORY" then
        RequestRefreshDisplay()
    end
end

function DamageMeter:OnMeterReset()
    if ns.db then
        ns.db.overallEpoch = (ns.db.overallEpoch or 1) + 1
    end
    reloggedWithSavedEpoch = false
    latestCurrentSegment = nil
    sawDamageInCurrentCombat = false
    lastSessionUpdateTime = 0
    lastFinalizedSessionID = nil
    if win and win:IsShown() and viewMode ~= "HISTORY" then
        RequestRefreshDisplay()
    end
end

local function PackLocalActor(localData, guid, shortName, classFile, specIcon, total, dps, duration, curType, usedSessionID)
    local spells, procs, buffs = {}, {}, {}

    if localData and #(localData.entries or {}) > 0 then
        if ns.db and ns.db.filterPetHits and localData.grandTotal ~= nil then
            total = math.floor(localData.grandTotal + 0.5)
            dps = total / duration
        end
        for _, e in ipairs(localData.entries) do
            local et = math.floor((ns.SafeNumber(e.total) or 0) + 0.5)
            spells[#spells + 1] = {
                name = ns.SafeString(e.name) or "Attack",
                icon = ns.SafeNumber(e.icon) or ns.SafeString(e.icon),
                total = et,
                pct = (total > 0) and ((et / total) * 100) or 0,
                school = ns.SafeNumber(e.school) or 1,
                isPet = ns.SafeBool(e.isPet),
            }
        end
    elseif total > 0 then
        local spellSessionType = (not usedSessionID) and curType or nil
        local rawSpells = ns.GetNativeSourceSpells(spellSessionType, usedSessionID, guid, nil)
        local resolvedSpells, filteredTotal = ns.ResolveNativeCombatSpells(rawSpells, total, true)
        spells = resolvedSpells or {}
        if ns.db and ns.db.filterPetHits and rawSpells and #rawSpells > 0 then
            total = filteredTotal or 0
            dps = total / duration
        end
    end

    for _, p in ipairs((localData and localData.procEntries) or {}) do
        procs[#procs + 1] = {
            name = ns.SafeString(p.name) or "Proc",
            icon = ns.SafeNumber(p.icon) or ns.SafeString(p.icon),
            count = ns.SafeNumber(p.count) or 1,
        }
    end
    for _, b in ipairs((localData and localData.buffEntries) or {}) do
        local bt = math.floor((ns.SafeNumber(b.total) or 0) + 0.5)
        buffs[#buffs + 1] = {
            name = ns.SafeString(b.name) or "Buff",
            icon = ns.SafeNumber(b.icon) or ns.SafeString(b.icon),
            total = bt,
            pct = (total > 0) and ((bt / total) * 100) or 0,
        }
    end

    local liveTL = localData and localData.timeline or nil
    if liveTL then
        liveTL.actorName = shortName
    end

    return {
        guid = guid,
        name = shortName,
        classFile = classFile,
        specIcon = specIcon,
        isLocal = true,
        total = total,
        dps = RoundTenth(dps),
        pct = 0,
        spells = spells,
        procs = procs,
        buffs = buffs,
        timeline = SanitizeTimelineForSave(liveTL),
    }, liveTL
end

function DamageMeter:GetContinuationActor(nativeSessionID, isLocal, guid, shortName)
    if not nativeSessionID or not ns.db or type(ns.db.combatHistory) ~= "table" then
        return nil, nil, nil
    end
    local head = ns.db.combatHistory[1]
    if not head or head.nativeSessionID ~= nativeSessionID or head.epoch ~= GetActiveOverallEpoch() then
        return nil, nil, nil
    end
    local prevActor = FindHistoryActorMatch(head, guid, shortName, isLocal)
    if not prevActor then
        return nil, head, nil
    end
    local memMap = sessionTimelines[head.id]
    local prevTL = (memMap and (memMap[guid or shortName] or memMap[prevActor.name])) or prevActor.timeline
    return prevActor, head, prevTL
end

local function MergeActorProcs(prevProcs, newProcs)
    local acc = {}
    local function addList(list)
        for _, p in ipairs(list or {}) do
            local name = p.name
            local cnt = ns.SafeNumber(p.count) or 0
            if name and cnt > 0 then
                local cur = acc[name]
                if not cur then
                    acc[name] = { name = name, icon = p.icon, count = cnt }
                else
                    cur.count = cur.count + cnt
                    if not cur.icon and p.icon then cur.icon = p.icon end
                end
            end
        end
    end
    addList(prevProcs)
    addList(newProcs)
    local out = {}
    for _, p in pairs(acc) do
        out[#out + 1] = p
    end
    table.sort(out, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return (a.name or "") < (b.name or "")
    end)
    return out
end

local function MergeActorBuffs(prevBuffs, newBuffs, mergedTotal)
    local acc = {}
    local function addList(list)
        for _, b in ipairs(list or {}) do
            local name = b.name
            local tot = ns.SafeNumber(b.total) or 0
            if name and tot > 0 then
                local cur = acc[name]
                if not cur then
                    acc[name] = { name = name, icon = b.icon, total = tot, pct = 0 }
                else
                    cur.total = cur.total + tot
                    if not cur.icon and b.icon then cur.icon = b.icon end
                end
            end
        end
    end
    addList(prevBuffs)
    addList(newBuffs)
    local out = {}
    for _, b in pairs(acc) do
        if mergedTotal > 0 and b.total > mergedTotal then
            b.total = mergedTotal
        end
        b.pct = (mergedTotal > 0) and ((b.total / mergedTotal) * 100) or 0
        out[#out + 1] = b
    end
    table.sort(out, function(a, b)
        if a.total ~= b.total then return a.total > b.total end
        return (a.name or "") < (b.name or "")
    end)
    return out
end

local function MergeActorTimelines(prevTL, phaseTL, actorRec, fullDuration, prevDuration, subDuration)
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

    local hitsBySpell = {}
    local metaBySpell = {}
    local extraSpellOrder = {}
    local function collectHits(tl, shift)
        if not tl then return end
        for _, dt in ipairs(tl.damageTracks or {}) do
            local list = hitsBySpell[dt.name]
            if not list then
                list = {}
                hitsBySpell[dt.name] = list
                metaBySpell[dt.name] = { icon = dt.icon, school = dt.school or 1 }
                extraSpellOrder[#extraSpellOrder + 1] = dt.name
            elseif not metaBySpell[dt.name].icon and dt.icon then
                metaBySpell[dt.name].icon = dt.icon
            end
            for _, h in ipairs(dt.hits or {}) do
                if #list < 600 then
                    list[#list + 1] = {
                        t = shift + (ns.SafeNumber(h.t) or 0),
                        damage = h.damage,
                        rawAmount = h.rawAmount,
                        isCrit = h.isCrit,
                        isMiss = h.isMiss,
                        missType = h.missType,
                        isEstimated = h.isEstimated,
                        targetType = h.targetType,
                    }
                end
            end
        end
    end
    collectHits(prevTL, 0)
    collectHits(phaseTL, offset)

    local damageTracks = {}
    local emittedSpell = {}
    for _, sp in ipairs(actorRec.spells or {}) do
        emittedSpell[sp.name] = true
        damageTracks[#damageTracks + 1] = {
            name = sp.name,
            icon = sp.icon,
            total = sp.total,
            school = sp.school or 1,
            hits = hitsBySpell[sp.name] or {},
        }
    end
    for _, sName in ipairs(extraSpellOrder) do
        if not emittedSpell[sName] and hitsBySpell[sName] and #hitsBySpell[sName] > 0 then
            emittedSpell[sName] = true
            local m = metaBySpell[sName] or {}
            damageTracks[#damageTracks + 1] = {
                name = sName,
                icon = m.icon,
                total = 0,
                school = m.school or 1,
                hits = hitsBySpell[sName],
            }
        end
    end

    local buffIvsByName = {}
    local function collectBuffs(tl, shift)
        if not tl then return end
        for _, bt in ipairs(tl.buffTracks or {}) do
            local entry = buffIvsByName[bt.name]
            if not entry then
                entry = { icon = bt.icon, intervals = {} }
                buffIvsByName[bt.name] = entry
            end
            for _, iv in ipairs(bt.intervals or {}) do
                entry.intervals[#entry.intervals + 1] = {
                    start = shift + (ns.SafeNumber(iv.start) or 0),
                    stop = shift + (ns.SafeNumber(iv.stop) or 0),
                }
            end
        end
    end
    collectBuffs(prevTL, 0)
    collectBuffs(phaseTL, offset)

    local buffTracks = {}
    for _, b in ipairs(actorRec.buffs or {}) do
        local entry = buffIvsByName[b.name]
        if entry and #entry.intervals > 0 then
            buffTracks[#buffTracks + 1] = {
                name = b.name,
                icon = b.icon or entry.icon,
                estTotal = b.total,
                intervals = entry.intervals,
            }
        end
    end

    local procPtsByName = {}
    local function collectProcs(tl, shift)
        if not tl then return end
        for _, pt in ipairs(tl.procTracks or {}) do
            local list = procPtsByName[pt.name]
            if not list then
                list = {}
                procPtsByName[pt.name] = list
            end
            for _, pTime in ipairs(pt.points or {}) do
                local num = ns.SafeNumber(pTime)
                if num then
                    list[#list + 1] = shift + num
                end
            end
        end
    end
    collectProcs(prevTL, 0)
    collectProcs(phaseTL, offset)

    local procTracks = {}
    for _, p in ipairs(actorRec.procs or {}) do
        procTracks[#procTracks + 1] = {
            name = p.name,
            icon = p.icon,
            count = p.count,
            points = procPtsByName[p.name] or {},
        }
    end

    return {
        actorName = actorRec.name,
        limitedHits = (prevTL.limitedHits == true) or (phaseTL and phaseTL.limitedHits == true) or (not actorRec.isLocal),
        untrackedGroup = ((not actorRec.isLocal) and (prevTL.untrackedGroup == true) and (not phaseTL or phaseTL.untrackedGroup == true)) or nil,
        duration = mergedDur,
        grandTotal = actorRec.total,
        damageTracks = damageTracks,
        buffTracks = buffTracks,
        procTracks = procTracks,
    }
end

local function MergeContinuationActor(prevActor, prevTL, actorRec, liveTL, duration, prevDuration, subDur)
    actorRec.procs = MergeActorProcs(prevActor.procs, actorRec.procs)
    actorRec.buffs = MergeActorBuffs(prevActor.buffs, actorRec.buffs, actorRec.total)
    actorRec.untrackedGroup = ((not actorRec.isLocal) and (prevActor.untrackedGroup == true) and (actorRec.untrackedGroup == true)) or nil
    local mergedTL = MergeActorTimelines(prevTL, liveTL, actorRec, duration, prevDuration, subDur)
    actorRec.timeline = actorRec.isLocal and SanitizeTimelineForSave(mergedTL) or mergedTL
    if actorRec.isLocal and mergedTL and ns.BuffImpact and ns.BuffImpact.SetLastTimelineSnapshot then
        ns.BuffImpact:SetLastTimelineSnapshot(mergedTL)
    end
    return mergedTL
end

-- Dispatched by CombatController once post-combat C_DamageMeter values unlock
function DamageMeter:OnCombatFinalized(localData)
    if not ns.db or not localData then return nil end
    if (not localData.hasGroupDamage) and ((localData.grandTotal or 0) <= 0) then
        return nil
    end
    ns.db.combatHistory = ns.db.combatHistory or {}

    local nativeID = localData and localData.nativeSessionID
    local curType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    local session = (localData and localData.resolvedSession) or (curType and select(1, ns.GetNativeDamageSession(curType))) or nil
    local usedSessionID = localData and localData.resolvedSessionID or nil

    local t0 = (combatStartTime > 0) and combatStartTime or (GetTime() - 1.0)
    local t1 = (combatEndTime >= t0) and combatEndTime or GetTime()
    local subDur = math.max(1.0, t1 - t0)
    local durSessionType = (not usedSessionID) and curType or nil
    local duration = GetNativeDuration(session, durSessionType)
        or (localData and localData.timeline and ns.SafeNumber(localData.timeline.duration))
        or subDur
    duration = math.max(1.0, duration)

    local history = ns.db.combatHistory
    local head = history[1]
    local isContinuation = (nativeID ~= nil
        and head ~= nil
        and head.nativeSessionID == nativeID
        and head.epoch == GetActiveOverallEpoch())

    local sources = (session and not ns.IsSecret(session.combatSources) and type(session.combatSources) == "table")
        and session.combatSources or {}

    local actors = {}
    local memTimelineMap = {}
    local groupTotal = 0
    local maxActorTotal = 0
    local sawLocal = false
    local mergedLocalActor = nil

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
            local prevActor, _, prevTL = nil, nil, nil
            if isContinuation then
                prevActor, _, prevTL = self:GetContinuationActor(nativeID, isLocal, guid, shortName)
            end

            local actorRec, liveTL
            if isLocal then
                sawLocal = true
                actorRec, liveTL = PackLocalActor(localData, guid, shortName, classFile, specIcon, total, dps, duration, curType, usedSessionID)
            else
                local spellSessionType = (not usedSessionID) and curType or nil
                local rawSpells = ns.GetNativeSourceSpells(spellSessionType, usedSessionID, guid, creatureID)
                local resolvedSpells, filteredTotal = ns.ResolveNativeCombatSpells(rawSpells, total, false)
                local spells = resolvedSpells or {}
                if ns.db.filterPetHits and rawSpells and #rawSpells > 0 then
                    total = filteredTotal or 0
                    dps = total / duration
                end

                local phaseSpells, phaseTotal = spells, total
                if prevActor and ns.ComputeDeltaSpells then
                    phaseSpells, phaseTotal = ns.ComputeDeltaSpells(spells, prevActor.spells)
                end

                local tlDur = isContinuation and subDur or duration
                local trackedGroupMember, resolvedClass, rawProcs, rawBuffs, groupTL = false, classFile, nil, nil, nil
                if localData.BuildGroupActorBundle then
                    trackedGroupMember, resolvedClass, rawProcs, rawBuffs, groupTL =
                        localData:BuildGroupActorBundle(guid, shortName, classFile, phaseSpells, phaseTotal, tlDur, t0, t1)
                end
                classFile = resolvedClass or classFile

                local procs, buffs = {}, {}
                for _, p in ipairs(rawProcs or {}) do
                    if p.count and p.count > 0 then
                        procs[#procs + 1] = {
                            name  = p.name,
                            icon  = ns.SafeNumber(p.icon) or ns.SafeString(p.icon),
                            count = p.count,
                        }
                    end
                end
                for _, b in ipairs(rawBuffs or {}) do
                    buffs[#buffs + 1] = {
                        name  = b.name,
                        icon  = ns.SafeNumber(b.icon) or ns.SafeString(b.icon),
                        total = b.total,
                        pct   = (total > 0) and ((b.total / total) * 100) or 0,
                    }
                end
                liveTL = groupTL

                actorRec = {
                    guid = guid,
                    name = shortName,
                    classFile = classFile,
                    specIcon = specIcon,
                    isLocal = false,
                    untrackedGroup = (not trackedGroupMember) or nil,
                    total = total,
                    dps = RoundTenth(dps),
                    pct = 0,
                    spells = spells,
                    procs = procs,
                    buffs = buffs,
                    timeline = liveTL,
                }
            end

            if isContinuation and prevActor and actorRec then
                liveTL = MergeContinuationActor(prevActor, prevTL, actorRec, liveTL, duration, head.duration, subDur)
            end

            if actorRec and actorRec.total > 0 then
                if actorRec.isLocal then
                    mergedLocalActor = actorRec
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

    if not sawLocal and localData and (localData.grandTotal or 0) > 0 then
        local myName = ns.ShortPlayerName(ns.SafeUnitName("player")) or "You"
        local myGUID = UnitGUID and ns.SafeString(select(2, pcall(UnitGUID, "player"))) or nil
        local myClass = UnitClass and ns.SafeString(select(3, pcall(UnitClass, "player"))) or nil
        local myTotal = math.floor((localData.grandTotal or 0) + 0.5)
        local actorRec, liveTL = PackLocalActor(localData, myGUID, myName, myClass, nil, myTotal, myTotal / duration, duration, curType, usedSessionID)
        if isContinuation then
            local prevActor, _, prevTL = self:GetContinuationActor(nativeID, true, myGUID, myName)
            if prevActor then
                liveTL = MergeContinuationActor(prevActor, prevTL, actorRec, liveTL, duration, head.duration, subDur)
            end
        end
        if actorRec.total > 0 then
            mergedLocalActor = actorRec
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

    -- Handle ongoing encounter continuation (e.g. Target Dummy or Feign Death sharing nativeSessionID):
    -- update history[1] in-place if damage grew in the active epoch, or reject if unchanged so 0-damage pulls never duplicate!
    local updateInPlace = false
    if isContinuation then
        if groupTotal > (head.totalDamage or 0) then
            updateInPlace = true
        else
            return nil
        end
    elseif nativeID and nativeID == lastFinalizedSessionID then
        return nil
    end
    if nativeID then
        lastFinalizedSessionID = nativeID
    end

    table.sort(actors, function(a, b)
        if a.total ~= b.total then return a.total > b.total end
        return (a.name or "") < (b.name or "")
    end)
    -- Avoid multi-megabyte SavedVariables bloat in 40-man raids: keep all 40 actors' full timelines in RAM (`sessionTimelines`),
    -- while persisting `timeline` to disk only for local player and <=5-player party segments!
    local persistAllActorTimelines = (#actors <= 5)
    for _, a in ipairs(actors) do
        a.pct = (groupTotal > 0) and ((a.total / groupTotal) * 100) or 0
        if not persistAllActorTimelines and not a.isLocal then
            a.timeline = nil
        elseif not a.isLocal and a.timeline then
            a.timeline = SanitizeTimelineForSave(a.timeline)
        end
    end

    local segLabel = ns.SafeString(localData and localData.enemyName)
        or (session and ns.SafeString(session.name))
        or (isContinuation and head and head.label)
        or currentInstanceName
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
        id = segID,
        nativeSessionID = nativeID,
        epoch = GetActiveOverallEpoch(),
        label = segLabel,
        timeStr = (updateInPlace and head and head.timeStr) or (date and date("%H:%M")) or "",
        duration = math.floor(duration * 10 + 0.5) / 10,
        totalDamage = groupTotal,
        maxDamage = math.max(1, maxActorTotal),
        actors = actors,
    }

    latestCurrentSegment = segment
    sessionTimelines[segID] = memTimelineMap
    if updateInPlace then
        history[1] = segment
    else
        table.insert(history, 1, segment)
    end

    while #history > MAX_SAVED_COMBATS do
        local dropped = table.remove(history)
        if dropped and dropped.id then
            sessionTimelines[dropped.id] = nil
        end
    end

    if win and win:IsShown() then
        RefreshDisplay()
    end
    if isContinuation and mergedLocalActor and localData then
        localData.mergedProcEntries = mergedLocalActor.procs
        localData.mergedBuffEntries = mergedLocalActor.buffs
    end
    return isContinuation and mergedLocalActor or nil
end

--------------------------------------------------------------------------------
-- Module Init & Events
--------------------------------------------------------------------------------
local function RegisterMeterEvents()
    if not evFrame then return end
    SafeRegister(evFrame, "PLAYER_ENTERING_WORLD")
    SafeRegister(evFrame, "ZONE_CHANGED_NEW_AREA")
    SafeRegister(evFrame, "GROUP_ROSTER_UPDATE")
    SafeRegister(evFrame, "CHAT_MSG_SYSTEM")
    SafeRegister(evFrame, "LFG_PROPOSAL_SUCCEEDED")
    SafeRegister(evFrame, "UPDATE_INSTANCE_INFO")
end

function DamageMeter:SetFeatureActive(activeFlag)
    if not activeFlag then
        CloseSegmentMenu()
        StopLiveTicker()
        StopRefreshThrottle()
        StopIdleTicker()
        inCombat = false
        pendingNativeReset = false
        sawDamageInCurrentCombat = false
        idleAutoMinimized = false
        pendingLFGInstanceEntry = false
        if evFrame then evFrame:UnregisterAllEvents() end
        if win then win:Hide() end
    else
        inCombat = UnitAffectingCombat and ns.SafeBool(select(2, pcall(UnitAffectingCombat, "player"))) or false
        checkedZoneThisSession = false
        RegisterMeterEvents()
        CheckZoneAndInstance("ZONE_SYNC", false, false)
        if inCombat then
            combatStartTime = GetTime()
            sawDamageInCurrentCombat = true
        end
        if ns.CombatController and ns.CombatController.RefreshGroupRoster then
            ns.CombatController:RefreshGroupRoster()
        end
        self:ApplyVisibility()
    end
end

function DamageMeter:Init()
    if not ns.db then return end
    if type(ns.db.combatHistory) ~= "table" then
        ns.db.combatHistory = {}
    end
    ns.db.overallEpoch = ns.db.overallEpoch or 1

    latestCurrentSegment = ns.db.combatHistory[1] or nil
    inCombat = UnitAffectingCombat and ns.SafeBool(select(2, pcall(UnitAffectingCombat, "player"))) or false
    if inCombat then
        combatStartTime = GetTime()
        sawDamageInCurrentCombat = true
    elseif C_DamageMeter and C_DamageMeter.GetAvailableCombatSessions then
        local okA, avail = pcall(C_DamageMeter.GetAvailableCombatSessions)
        if okA and not ns.IsSecret(avail) and type(avail) == "table" and #avail > 0 then
            local newest = avail[#avail]
            if not ns.IsSecret(newest) and type(newest) == "table" and not ns.IsSecret(newest.sessionID) then
                lastFinalizedSessionID = ns.SafeNumber(newest.sessionID)
            end
        end
    end
    TouchActivity()

    evFrame = CreateFrame("Frame")
    RegisterMeterEvents()

    local resetSuccessPattern = nil
    if type(INSTANCE_RESET_SUCCESS) == "string" and INSTANCE_RESET_SUCCESS ~= "" then
        local tokStart, tokEnd = INSTANCE_RESET_SUCCESS:find("%%%d*%$?s")
        if tokStart and tokEnd then
            local pre = INSTANCE_RESET_SUCCESS:sub(1, tokStart - 1)
            local post = INSTANCE_RESET_SUCCESS:sub(tokEnd + 1)
            local function esc(s)
                return (s:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
            end
            resetSuccessPattern = "^" .. esc(pre) .. "(.+)" .. esc(post) .. "$"
        end
    end

    evFrame:SetScript("OnEvent", function(_, event, a1, a2)
        if event == "PLAYER_ENTERING_WORLD" then
            CheckZoneAndInstance(event, ns.SafeBool(a1), ns.SafeBool(a2))
        elseif event == "ZONE_CHANGED_NEW_AREA" then
            CheckZoneAndInstance(event, false, false)
        elseif event == "GROUP_ROSTER_UPDATE" then
            if inInstance and ns.db and type(ns.db.lastInstance) == "table" then
                EnrichLastInstanceRecord(nil, nil, nil, nil, nil)
            end
        elseif event == "LFG_PROPOSAL_SUCCEEDED" then
            pendingLFGInstanceEntry = true
        elseif event == "UPDATE_INSTANCE_INFO" then
            if inInstance and ns.db and type(ns.db.lastInstance) == "table" then
                local lid = GetActiveSavedLockoutID(currentInstanceName or ns.db.lastInstance.name, ns.db.lastInstance.diffID)
                if lid then
                    ns.db.lastInstance.lockoutID = lid
                end
            end
        elseif event == "CHAT_MSG_SYSTEM" then
            local msg = ns.SafeString(a1)
            if msg and resetSuccessPattern and ns.db and type(ns.db.lastInstance) == "table" then
                local resetName = msg:match(resetSuccessPattern)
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

    BuildWindow()
end

ns.RegisterFeature({
    key = "damageMeter",
    order = 20,
    default = true,
    label = "Live Damage Meter",
    summary = "Party/raid bars, combat history & timelines.",
    description = "Live party/raid damage bars, saved combat history, hover summaries, and per-player timelines.",
    optionTabs = { "METER" },
    modules = { "DamageMeter" },
    services = { "tracker", "buffImpact", "timeline" },
    onInit = function()
        if ns.DamageMeter and ns.DamageMeter.Init then
            ns.DamageMeter:Init()
        end
        if ns.CombatController and ns.DamageMeter then
            ns.CombatController:RegisterModule({
                key = "damageMeter",
                featureKey = "damageMeter",
                order = 10,
                module = ns.DamageMeter,
            })
        end
    end,
    onSetActive = function(activeFlag)
        if ns.DamageMeter and ns.DamageMeter.SetFeatureActive then
            ns.DamageMeter:SetFeatureActive(activeFlag)
        end
    end,
})
