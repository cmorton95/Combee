local ADDON, ns = ...

--------------------------------------------------------------------------------
-- NativeMeterBridge — Forever (16001) C_DamageMeter Gateway & Session Resolver
--
-- Centralizes all C_DamageMeter interactions in one secret-safe OOP service:
--   • Session, source-spell & native spell-table resolution (`ns.IsSecret` safe)
--   • Live in-combat spell delta matching (with AoE residual expiry & school check)
--   • Post-combat secret-unlock polling, session ID selection, and deduplication
--   • Same-`nativeSessionID` continuation delta math & phase watermarks
--------------------------------------------------------------------------------

local CleanSpellName = ns.CleanSpellName
local SpellCatalog   = ns.SpellCatalog

local NativeMeterBridgeClass = ns.Class("NativeMeterBridge")
ns.NativeMeterBridgeClass = NativeMeterBridgeClass

--------------------------------------------------------------------------------
-- Construction & Lifecycle State
--------------------------------------------------------------------------------
function NativeMeterBridgeClass:Init()
    self.dmTotals                 = {} -- [spellKey] = last non-secret totalAmount
    self.dmPartialAt              = {} -- [spellKey] = timestamp of partial AoE/multi-hit consume
    self.dmLockedInCombat         = false
    self.sawSessionUpdateInCombat = false
    self.lastSessionUpdateTime    = 0

    self.lastFinalizedNativeID    = nil
    self.lastFinalizedGroupTotal  = 0
    self.lastFinalizedPlayerPhase = nil -- { id = nativeSessionID, entries, procs, buffs }
    self.lastSummarySignature     = nil

    self.pendingPostFinalize      = false
    self.postFinalizeTicker       = nil
    self.postFinalizeAttempts     = 0
end

function NativeMeterBridgeClass:ResetAll()
    self:StopUnlockWatcher()
    self.pendingPostFinalize      = false
    wipe(self.dmTotals)
    wipe(self.dmPartialAt)
    self.dmLockedInCombat         = false
    self.lastSessionUpdateTime    = 0
    self.sawSessionUpdateInCombat = false
    self.lastFinalizedNativeID    = nil
    self.lastFinalizedGroupTotal  = 0
    self.lastFinalizedPlayerPhase = nil
    self.lastSummarySignature     = nil
end

function NativeMeterBridgeClass:ClearLiveState()
    self:StopUnlockWatcher()
    self.pendingPostFinalize      = false
    self.dmLockedInCombat         = false
    self.sawSessionUpdateInCombat = false
    wipe(self.dmTotals)
    wipe(self.dmPartialAt)
end

--------------------------------------------------------------------------------
-- Secret-Safe C_DamageMeter Query & Spell Resolution Primitives
--------------------------------------------------------------------------------
function NativeMeterBridgeClass:IsDamageDoneSessionUpdate(dmTypeArg, dmSidArg)
    if not ns.IsSecret(dmTypeArg) and dmTypeArg ~= nil then
        local dmType = ns.SafeNumber(dmTypeArg)
        if Enum and Enum.DamageMeterType and Enum.DamageMeterType.DamageDone ~= nil then
            if dmType ~= Enum.DamageMeterType.DamageDone then
                return false
            end
        end
    end
    if not ns.IsSecret(dmSidArg) and dmSidArg ~= nil then
        if ns.SafeNumber(dmSidArg) == 0 then
            return false
        end
    end
    return true
end

function NativeMeterBridgeClass:ResolveNativeCombatSpells(combatSpells, actorTotal, isLocalPlayer)
    if not combatSpells then
        return {}, 0, 0, false
    end
    local filterPets = ns.db and ns.db.filterPetHits == true
    local byName = {}
    local filteredSum = 0
    local rawAllSum = 0

    for i = 1, #combatSpells do
        local sp = combatSpells[i]
        if ns.IsSecret(sp) then
            return nil, 0, 0, true
        end
        if type(sp) == "table" then
            if ns.IsSecret(sp.spellID) or ns.IsSecret(sp.totalAmount) then
                return nil, 0, 0, true
            end
            local sid = ns.SafeNumber(sp.spellID)
            local total = ns.SafeNumber(sp.totalAmount)
            if sid and total and total > 0 then
                rawAllSum = rawAllSum + total
                local rawName, icon
                if sid == ns.SPELL_AUTO_ATTACK then
                    rawName = "Melee"
                    icon = isLocalPlayer and ns.GetMainHandIcon() or 135274
                elseif sid == ns.SPELL_AUTO_SHOT then
                    rawName = "Auto Shot"
                    icon = isLocalPlayer and ns.GetRangedIcon() or 135498
                else
                    rawName, icon = ns.GetSpellInfoSafe(sid)
                end

                if rawName then
                    local isPet = SpellCatalog:IsPetDamageSpell(sp, rawName)
                    if not (isPet and filterPets) then
                        local isDot, dotSchool, cleanName, school
                        if isPet then
                            isDot = false
                            local basePetName = CleanSpellName(rawName) or rawName
                            cleanName = (sid == ns.SPELL_AUTO_ATTACK or basePetName == "Melee") and "Pet" or ("Pet: " .. basePetName)
                            icon = isLocalPlayer and ns.GetPetIconSafe() or (icon or 132161)
                            school = SpellCatalog:GetKnownSchool(basePetName) or 1
                        else
                            isDot, dotSchool = SpellCatalog:ClassifyDot(rawName, sid)
                            cleanName = CleanSpellName(rawName) or rawName
                            school = dotSchool or SpellCatalog:GetKnownSchool(cleanName) or 1
                        end

                        filteredSum = filteredSum + total
                        local cleanIcon = ns.SafeNumber(icon) or ns.SafeString(icon)
                        local bucket = byName[cleanName]
                        if not bucket then
                            byName[cleanName] = {
                                name   = cleanName,
                                icon   = cleanIcon,
                                total  = total,
                                school = school,
                                isDot  = isDot and true or false,
                                isPet  = isPet and true or false,
                            }
                        else
                            bucket.total = bucket.total + total
                            if not bucket.icon and cleanIcon then bucket.icon = cleanIcon end
                            if isDot then bucket.isDot = true end
                        end
                    end
                end
            end
        end
    end

    local roundedFiltered = math.floor(filteredSum + 0.5)
    local denom = ((not filterPets) and actorTotal and actorTotal > 0) and actorTotal or roundedFiltered
    local entries = {}
    for _, entry in pairs(byName) do
        entry.total = math.floor(entry.total + 0.5)
        entry.pct = (denom > 0) and ((entry.total / denom) * 100) or 0
        entries[#entries + 1] = entry
    end
    table.sort(entries, ns.SortByTotalDesc)

    return entries, roundedFiltered, math.floor(rawAllSum + 0.5), false
end

function NativeMeterBridgeClass:ComputeDeltaSpells(cumSpells, prevSpells)
    local prevByName = {}
    for i = 1, #(prevSpells or {}) do
        local sp = prevSpells[i]
        if sp.name then
            prevByName[sp.name] = (prevByName[sp.name] or 0) + (ns.SafeNumber(sp.total) or 0)
        end
    end
    local deltaList = {}
    local deltaSum = 0
    for i = 1, #(cumSpells or {}) do
        local sp = cumSpells[i]
        local curTot = ns.SafeNumber(sp.total) or 0
        local prevTot = prevByName[sp.name] or 0
        local d = math.max(0, curTot - prevTot)
        if d > 0 then
            deltaSum = deltaSum + d
            deltaList[#deltaList + 1] = {
                name   = sp.name,
                icon   = sp.icon,
                total  = d,
                pct    = 0,
                school = sp.school or 1,
                isDot  = sp.isDot,
                isPet  = sp.isPet,
            }
        end
    end
    table.sort(deltaList, ns.SortByTotalDesc)
    for i = 1, #deltaList do
        local sp = deltaList[i]
        sp.pct = (deltaSum > 0) and ((sp.total / deltaSum) * 100) or 0
    end
    return deltaList, deltaSum
end

function NativeMeterBridgeClass:GetSession(sessionType)
    if not sessionType or not C_DamageMeter or not Enum or not Enum.DamageMeterType then
        return nil, false
    end
    local ok, session = pcall(C_DamageMeter.GetCombatSessionFromType, sessionType, Enum.DamageMeterType.DamageDone)
    if not ok then return nil, false end
    if ns.IsSecret(session) then return nil, true end
    if type(session) ~= "table" then return nil, false end
    return session, false
end

function NativeMeterBridgeClass:GetSessionByID(sessionID)
    if not sessionID or not C_DamageMeter or not C_DamageMeter.GetCombatSessionFromID or not Enum or not Enum.DamageMeterType then
        return nil, false
    end
    local ok, session = pcall(C_DamageMeter.GetCombatSessionFromID, sessionID, Enum.DamageMeterType.DamageDone)
    if not ok then return nil, false end
    if ns.IsSecret(session) then return nil, true end
    if type(session) ~= "table" then return nil, false end
    return session, false
end

function NativeMeterBridgeClass:GetSourceSpells(sessionType, sessionID, sourceGUID, sourceCreatureID, meterType)
    if not C_DamageMeter or not Enum or not Enum.DamageMeterType then
        return nil, false
    end
    if ns.IsSecret(sourceGUID) or ns.IsSecret(sourceCreatureID) then
        return nil, true
    end
    local guid = ns.SafeString(sourceGUID)
    local creatureID = ns.SafeNumber(sourceCreatureID)
    if not guid and not creatureID then
        return nil, false
    end
    local mType = meterType or Enum.DamageMeterType.DamageDone

    local ok, container
    if sessionID and C_DamageMeter.GetCombatSessionSourceFromID then
        ok, container = pcall(C_DamageMeter.GetCombatSessionSourceFromID, sessionID, mType, guid, creatureID)
    elseif sessionType and C_DamageMeter.GetCombatSessionSourceFromType then
        ok, container = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, mType, guid, creatureID)
    end
    if not ok then return nil, false end
    if ns.IsSecret(container) then return nil, true end
    if type(container) ~= "table" then return nil, false end

    local spells = container.combatSpells
    if ns.IsSecret(spells) then return nil, true end
    if type(spells) ~= "table" then return nil, false end
    return spells, false
end

function NativeMeterBridgeClass:ResolveNativeHealSpells(combatSpells)
    if not combatSpells then
        return {}, 0, false
    end
    local byName = {}
    local totalSum = 0
    for i = 1, #combatSpells do
        local sp = combatSpells[i]
        if ns.IsSecret(sp) then
            return nil, 0, true
        end
        if type(sp) == "table" then
            if ns.IsSecret(sp.spellID) or ns.IsSecret(sp.totalAmount) then
                return nil, 0, true
            end
            local sid = ns.SafeNumber(sp.spellID)
            local total = ns.SafeNumber(sp.totalAmount)
            if sid and total and total > 0 then
                local rawOverheal = ns.SafeNumber(sp.overkillAmount)
                    or ns.SafeNumber(sp.overhealAmount)
                    or ns.SafeNumber(sp.overhealing)
                    or 0
                local rawName, icon = ns.GetSpellInfoSafe(sid)
                if rawName then
                    local cleanName = CleanSpellName(rawName) or rawName
                    totalSum = totalSum + total
                    local cleanIcon = ns.SafeNumber(icon) or ns.SafeString(icon)
                    local bucket = byName[cleanName]
                    if not bucket then
                        byName[cleanName] = {
                            name     = cleanName,
                            spellID  = sid,
                            icon     = cleanIcon,
                            total    = total,
                            overheal = math.max(0, rawOverheal),
                        }
                    else
                        bucket.total = bucket.total + total
                        bucket.overheal = (bucket.overheal or 0) + math.max(0, rawOverheal)
                        if not bucket.icon and cleanIcon then bucket.icon = cleanIcon end
                        if not bucket.spellID then bucket.spellID = sid end
                    end
                end
            end
        end
    end
    local roundedTotal = math.floor(totalSum + 0.5)
    local entries = {}
    for _, entry in pairs(byName) do
        entry.total = math.floor(entry.total + 0.5)
        entry.pct = (roundedTotal > 0) and ((entry.total / roundedTotal) * 100) or 0
        entries[#entries + 1] = entry
    end
    table.sort(entries, ns.SortByTotalDesc)
    return entries, roundedTotal, false
end

function NativeMeterBridgeClass:GetPlayerHealSpells(sessionIDOverride)
    if not C_DamageMeter or not Enum or not Enum.DamageMeterType or Enum.DamageMeterType.HealingDone == nil then
        return nil, false
    end
    local curType = Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    local playerGUID = UnitGUID and ns.SafeString(select(2, pcall(UnitGUID, "player"))) or nil
    if not playerGUID then
        return nil, false
    end
    local queryType = (not sessionIDOverride) and curType or nil
    return self:GetSourceSpells(queryType, sessionIDOverride, playerGUID, nil, Enum.DamageMeterType.HealingDone)
end

function NativeMeterBridgeClass:GetLatestSessionID()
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

function NativeMeterBridgeClass:GetPlayerSpells(sessionOverride, sessionIDOverride)
    if not Enum or not Enum.DamageMeterSessionType then
        return nil, false
    end
    local curType = Enum.DamageMeterSessionType.Current
    local session, isSecret = sessionOverride, false
    if not session then
        session, isSecret = self:GetSession(curType)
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
        if type(s) == "table" then
            if ns.IsSecret(s.isLocalPlayer) then
                return nil, true
            end
            if ns.SafeBool(s.isLocalPlayer) then
                if ns.IsSecret(s.sourceGUID) or ns.IsSecret(s.sourceCreatureID) then
                    return nil, true
                end
                playerGUID = ns.SafeString(s.sourceGUID)
                playerCreatureID = ns.SafeNumber(s.sourceCreatureID)
                break
            end
        end
    end
    if not playerGUID and not playerCreatureID then
        return nil, false
    end

    local queryType = nil
    if not sessionIDOverride then
        queryType = curType
    end
    return self:GetSourceSpells(queryType, sessionIDOverride, playerGUID, playerCreatureID)
end

function NativeMeterBridgeClass:SumSessionSourcesTotal(sources)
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

--------------------------------------------------------------------------------
-- Live Combat Delta Tracking & Combat Session Lifecycle Hooks
--------------------------------------------------------------------------------
function NativeMeterBridgeClass:PrimePreCombatWatermark()
    self.lastFinalizedNativeID = select(1, self:GetLatestSessionID())
    local curType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    local preSess = curType and select(1, self:GetSession(curType)) or nil
    if preSess then
        local preSum, preSecret = self:SumSessionSourcesTotal(preSess.combatSources)
        if not preSecret then
            self.lastFinalizedGroupTotal = preSum
        end
    end
end

function NativeMeterBridgeClass:OnCombatStart(now, continuingEncounter)
    self.dmLockedInCombat = false
    if continuingEncounter then
        self.sawSessionUpdateInCombat = true
    else
        self.sawSessionUpdateInCombat = ((now - self.lastSessionUpdateTime) <= 1.0)
        wipe(self.dmTotals)
        wipe(self.dmPartialAt)
        self.lastSummarySignature = nil
    end
end

function NativeMeterBridgeClass:OnCombatEnd()
    self.dmLockedInCombat = false
    self.pendingPostFinalize = true
end

function NativeMeterBridgeClass:OnSessionUpdated(inCombat)
    self.lastSessionUpdateTime = GetTime()
    if inCombat then
        self.sawSessionUpdateInCombat = true
    end
end

function NativeMeterBridgeClass:IsLiveLocked(inCombat)
    return (inCombat == true) and (self.dmLockedInCombat == true)
end

local function IsSchoolCompatibleWithCandidate(signalSchool, sid, spName)
    if not signalSchool or signalSchool <= 0 then
        return true
    end
    if sid == ns.SPELL_AUTO_ATTACK or sid == ns.SPELL_AUTO_SHOT then
        return signalSchool == 1
    end
    if not spName then
        return true
    end
    local knownSchool = SpellCatalog:GetKnownSchool(spName)
    if not knownSchool then
        return true
    end
    if knownSchool == signalSchool then
        return true
    end
    if bit and bit.band and bit.band(knownSchool, signalSchool) ~= 0 then
        return true
    end
    return false
end

-- Returns: dmName, dmIcon, dmIsDot, dmFilteredPet, dmIsPet, dmSpellID, dmHasDirectHit
function NativeMeterBridgeClass:ResolveLivePlayerDelta(amount, inCombat, schoolMask, now, expectedSpellID)
    if inCombat and self.dmLockedInCombat then
        return nil, nil, false, false
    end
    local combatSpells, spellsSecret = self:GetPlayerSpells()
    if spellsSecret then
        if inCombat then self.dmLockedInCombat = true end
        return nil, nil, false, false
    end
    if not combatSpells then
        return nil, nil, false, false
    end

    local t = now or GetTime()
    local filterPets = ns.db and ns.db.filterPetHits == true
    local targetAmt = ns.SafeNumber(amount)
    local bestExactID, bestExactPet, bestExactKey, bestExactDelta, bestExactTotal = nil, false, nil, 0, 0
    local bestDeltaID, bestDeltaPet, bestDeltaKey, bestDeltaTotal = nil, false, nil, 0
    local bestDelta = 0

    for i = 1, #combatSpells do
        local sp = combatSpells[i]
        if ns.IsSecret(sp) then
            if inCombat then self.dmLockedInCombat = true end
            return nil, nil, false, false
        end
        if type(sp) == "table" then
            if ns.IsSecret(sp.spellID) or ns.IsSecret(sp.totalAmount) then
                if inCombat then self.dmLockedInCombat = true end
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
                    self.dmPartialAt[key] = nil
                elseif self.dmPartialAt[key] and (t - self.dmPartialAt[key]) > 0.10 then
                    -- Expire stale off-target AoE residuals (`Multi-Shot`, `Whirlwind`, `Cleave`)
                    -- while keeping <= 0.10s same-batch multi-hits (`Mutilate`, `Windfury`, `Stormstrike`).
                    prev = total
                    self.dmTotals[key] = total
                    self.dmPartialAt[key] = nil
                end

                local delta = total - prev
                if expectedSpellID ~= nil then
                    if (not isPet) and sid == expectedSpellID and delta > 0 then
                        if targetAmt and targetAmt > 0 and delta > (targetAmt + 1) then
                            self.dmTotals[key] = prev + targetAmt
                            self.dmPartialAt[key] = t
                        else
                            self.dmTotals[key] = total
                            self.dmPartialAt[key] = nil
                        end
                    end
                elseif delta > 0 and IsSchoolCompatibleWithCandidate(schoolMask, sid, spName) then
                    if targetAmt and targetAmt > 0 and math.abs(delta - targetAmt) < 1 then
                        bestExactID = sid
                        bestExactPet = isPet
                        bestExactKey = key
                        bestExactDelta = delta
                        bestExactTotal = total
                    end
                    local amtPlausible = (not targetAmt) or (targetAmt <= 0) or ((delta + 1) >= targetAmt)
                    if amtPlausible and delta > bestDelta then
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

    if expectedSpellID ~= nil then
        return nil, nil, false, false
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
            self.dmPartialAt[chosenKey] = t
        else
            self.dmTotals[chosenKey] = chosenTotal
            self.dmPartialAt[chosenKey] = nil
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

--------------------------------------------------------------------------------
-- Post-Combat Secret-Unlock Watcher & Final Session Resolution
--------------------------------------------------------------------------------
function NativeMeterBridgeClass:StopUnlockWatcher()
    if self.postFinalizeTicker then
        self.postFinalizeTicker:Cancel()
        self.postFinalizeTicker = nil
    end
    self.postFinalizeAttempts = 0
end

function NativeMeterBridgeClass:StartUnlockWatcher(shouldAbortFn, tryFinalizeFn, onCompleteFn)
    self:StopUnlockWatcher()
    if not C_Timer or not C_Timer.NewTicker then return end
    self.postFinalizeAttempts = 0
    self.postFinalizeTicker = C_Timer.NewTicker(0.25, function()
        if (shouldAbortFn and shouldAbortFn()) or not self.pendingPostFinalize then
            self:StopUnlockWatcher()
            return
        end
        self.postFinalizeAttempts = self.postFinalizeAttempts + 1
        local _, blockedBySecrets = tryFinalizeFn()
        if (not blockedBySecrets) or self.postFinalizeAttempts >= 200 then
            self.pendingPostFinalize = false
            self:StopUnlockWatcher()
            if onCompleteFn then onCompleteFn() end
        end
    end)
end

-- Resolves and validates non-secret session & player entries for finalization.
-- Returns: resolvedDataTable | nil, blockedBySecrets (bool)
function NativeMeterBridgeClass:ResolveFinalSession(isRapidRecombatFlush)
    local latestAvailID, availSecret = self:GetLatestSessionID()
    if availSecret then
        return nil, true
    end

    local curType = Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    local session, usedSessionID = nil, nil
    local isSameAlreadyFinalizedID = (latestAvailID ~= nil and latestAvailID == self.lastFinalizedNativeID)
    local candidateNewSession = (not isSameAlreadyFinalizedID) and (
        self.sawSessionUpdateInCombat or (latestAvailID ~= nil and latestAvailID ~= self.lastFinalizedNativeID)
    )

    if curType then
        local curSession, curSecret = self:GetSession(curType)
        if curSecret then return nil, true end
        local curSources = curSession and curSession.combatSources
        if ns.IsSecret(curSources) then return nil, true end
        if curSession and ns.IsSecret(curSession.maxAmount) then return nil, true end
        local curGroupSum, curSumSecret = self:SumSessionSourcesTotal(curSources)
        if curSumSecret then return nil, true end

        local grewOnSameSession = (isSameAlreadyFinalizedID and curGroupSum > (self.lastFinalizedGroupTotal + 0.5))

        if (candidateNewSession or grewOnSameSession) and curSession and type(curSources) == "table" and #curSources > 0 and not isRapidRecombatFlush then
            session = curSession
        elseif (candidateNewSession or isRapidRecombatFlush) and C_DamageMeter and C_DamageMeter.GetAvailableCombatSessions then
            local okA, avail = pcall(C_DamageMeter.GetAvailableCombatSessions)
            if okA then
                if ns.IsSecret(avail) then return nil, true end
                if type(avail) == "table" and #avail > 0 then
                    local minIdx = isRapidRecombatFlush and math.max(1, #avail - 1) or #avail
                    for idx = #avail, minIdx, -1 do
                        local item = avail[idx]
                        if ns.IsSecret(item) then return nil, true end
                        local sid = (type(item) == "table" and not ns.IsSecret(item.sessionID)) and ns.SafeNumber(item.sessionID) or nil
                        if sid and sid ~= self.lastFinalizedNativeID then
                            local byID, idSecret = self:GetSessionByID(sid)
                            if idSecret then return nil, true end
                            local idSources = byID and byID.combatSources
                            if ns.IsSecret(idSources) then return nil, true end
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
            return nil, true
        end
        local sources = session.combatSources
        if ns.IsSecret(sources) then return nil, true end
        if type(sources) == "table" then
            for i = 1, #sources do
                local s = sources[i]
                if ns.IsSecret(s) then return nil, true end
                if type(s) == "table" then
                    if ns.IsSecret(s.totalAmount) or ns.IsSecret(s.amountPerSecond)
                        or ns.IsSecret(s.sourceGUID) or ns.IsSecret(s.name)
                        or ns.IsSecret(s.classFilename) or ns.IsSecret(s.isLocalPlayer) then
                        return nil, true
                    end
                    groupTotalAmount = groupTotalAmount + (ns.SafeNumber(s.totalAmount) or 0)
                end
            end
            groupSourceCount = #sources
        end
    end

    local entries, grandTotal = {}, 0
    local healEntries, healTotal = {}, 0
    if session then
        local combatSpells, spellsSecret = self:GetPlayerSpells(session, usedSessionID)
        if spellsSecret then return nil, true end
        local resolvedEntries, filteredTotal, _, resolveSecret = self:ResolveNativeCombatSpells(combatSpells, nil, true)
        if resolveSecret then return nil, true end
        entries = resolvedEntries or {}
        grandTotal = filteredTotal or 0

        local rawHealSpells, healSecret = self:GetPlayerHealSpells(usedSessionID)
        if healSecret then return nil, true end
        if rawHealSpells then
            local rHeals, rHealTotal, rHealSecret = self:ResolveNativeHealSpells(rawHealSpells)
            if rHealSecret then return nil, true end
            healEntries = rHeals or {}
            healTotal = rHealTotal or 0
        end
    end

    return {
        session          = session,
        usedSessionID    = usedSessionID,
        resolvedID       = usedSessionID or latestAvailID,
        groupSourceCount = groupSourceCount,
        groupTotalAmount = groupTotalAmount,
        entries          = entries,
        grandTotal       = grandTotal,
        healEntries      = healEntries,
        healTotal        = healTotal,
    }, false
end

function NativeMeterBridgeClass:CheckAndRecordSummarySignature(resolved, totalProcs, missCount, hasGroupDamage)
    local sigSessionKey = resolved.session and tostring(resolved.resolvedID or "cur") or "nodmg"
    local sig = string.format(
        "%s:%d:%d:%s:%d:%d:%d:%d:%d",
        sigSessionKey,
        math.floor(resolved.grandTotal + 0.5),
        #resolved.entries,
        resolved.entries[1] and resolved.entries[1].name or "",
        totalProcs,
        missCount,
        resolved.groupSourceCount,
        math.floor(resolved.groupTotalAmount + 0.5),
        math.floor((resolved.healTotal or 0) + 0.5)
    )
    if sig == self.lastSummarySignature then
        self.pendingPostFinalize = false
        self:StopUnlockWatcher()
        return false
    end
    self.lastSummarySignature = sig
    if hasGroupDamage then
        if resolved.resolvedID then
            self.lastFinalizedNativeID = resolved.resolvedID
        end
        self.lastFinalizedGroupTotal = resolved.groupTotalAmount
    end
    self.pendingPostFinalize = false
    self:StopUnlockWatcher()
    wipe(self.dmTotals)
    wipe(self.dmPartialAt)
    return true
end

function NativeMeterBridgeClass:GetPreviousPlayerPhase(resolvedID)
    if resolvedID and self.lastFinalizedPlayerPhase and self.lastFinalizedPlayerPhase.id == resolvedID then
        return self.lastFinalizedPlayerPhase
    end
    return nil
end

function NativeMeterBridgeClass:BuildContinuationFallbackMerges(prevPhase, procEntries, buffEntries, grandTotal)
    if not prevPhase then return nil, nil end
    local mergedProcs = ns.MergeProcEntries(prevPhase.procs, procEntries)
    local mergedBuffs = ns.MergeBuffEntries(grandTotal, prevPhase.buffs, buffEntries)
    return mergedProcs, mergedBuffs
end

function NativeMeterBridgeClass:CommitPlayerPhaseWatermark(resolvedID, hasGroupDamage, entries, shownProcs, shownBuffs)
    if resolvedID and hasGroupDamage then
        self.lastFinalizedPlayerPhase = {
            id      = resolvedID,
            entries = entries,
            procs   = shownProcs,
            buffs   = shownBuffs,
        }
    end
end

ns.NativeMeterBridge = NativeMeterBridgeClass:New()
