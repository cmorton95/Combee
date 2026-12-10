local ADDON, ns = ...

--------------------------------------------------------------------------------
-- CooldownTracker — Headless Secret-Safe Cooldown & Usability Domain Engine
--
-- Responsibilities:
--   • Cooldown Manager (`C_CooldownViewer`) + spellbook cooldown discovery
--   • Coalesced catalog rescans across login/spec/talent bursts
--   • Pooled C++ `CooldownFrameTemplate` watchers for Forever 16001 secret timers
--   • Shared-cooldown group arbitration (Traps, Aimed Shot / Strider Kick, etc.)
--   • Conditional / proc-gated spell usability (`IsSpellUsable`, e.g. Mongoose Bite)
--   • Zero-allocation sorted upcoming-cooldown slice generation
--
-- Player casts, combat state transitions, talent changes, and usability flips
-- are routed directly from `CombatController` (zero duplicate global cast/regen
-- listeners). Only cooldown/spellbook/CDM/shapeshift events live on `self.evFrame`.
--------------------------------------------------------------------------------

local Clamp        = ns.Clamp
local SafeRegister = ns.SafeRegister

local READY_DEBOUNCE_SEC   = 1.0
local MIN_ARM_AGE_FOR_DONE = 0.75
local WATCHER_POLL_STEP    = 0.05
local WATCHER_FALLBACK_PAD = 0.35

local CooldownTrackerClass = ns.Class("CooldownTracker")
ns.CooldownTrackerClass = CooldownTrackerClass

function CooldownTrackerClass:Init()
    -- Cooldown Manager & spellbook catalog state
    self.cdmSpells         = {} -- [spellID] = { cat = 0|1, cdID = number }
    self.cdmAliasToPrimary = {} -- [overrideOrLinkedSpellID] = primarySpellID
    self.cdmNameToPrimary  = {} -- [spellName] = primarySpellID
    self.cdmOverrideID     = {} -- [primarySpellID] = overrideSpellID
    self.cdmCount          = 0
    self.cdmEssentialCount = 0
    self.cdmUtilityCount   = 0
    self.knownCooldownSpells = {} -- [spellID] = true
    self.baseCooldownSec     = {} -- [spellID] = seconds (including 0 for 0-CD spells!)
    self.observedCooldownSec = {} -- [spellID] = refined combat duration from OnCooldownDone
    self.usingFallback       = false

    -- Active cooldowns, pooled C++ watchers & debounce clocks
    self.armed              = {} -- [spellID] = { armedAt, readyAt, startTime, duration, castAt, isSecret, hasWatcher, name, icon }
    self.activeWatchers     = {} -- [spellID] = Cooldown widget
    self.watcherPool        = {} -- pooled idle Cooldown widgets
    self.watcherHost        = nil
    self.evFrame            = nil
    self.eventsRegistered   = false
    self.isPolling          = false
    self.pollAcc            = 0
    self.rescanPending      = false

    self.lastAnnouncedAt    = {} -- [spellID] = GetTime()
    self.recentCastAt       = {} -- [spellID] = GetTime()
    self.recentCastByName   = {} -- [spellName] = GetTime()
    self.usableState        = {} -- [spellID] = bool
    self.isConditionalSpell = {} -- [spellID] = true
    self.usableSuppressUntil = 0
    self.wasBlockedControl  = false
    self.lastCastSpellID    = nil
    self.lastCastName       = nil
    self.lastCastAt         = 0

    -- Preview & zero-allocation upcoming-queue buffers
    self.testUpcoming      = {}
    self.upcomingScratch   = {}
    self.upcomingEntryPool = {}
    self.readyScratch      = {}
    self.scanChecked       = {}
    self.usableChecked     = {}
    self.activatedScratch  = {}

    -- Narrow view callbacks (`DIP`)
    self.onReadyCallback    = nil
    self.onUpcomingCallback = nil

    local selfRef = self
    self._onPollUpdateFn = function(_, dt)
        selfRef:OnPollUpdate(dt)
    end
    self._onRescanTimerFn = function()
        selfRef.rescanPending = false
        if selfRef:IsActive() then
            selfRef:PerformCatalogRescan()
        end
    end
end

function CooldownTrackerClass:SetCallbacks(onReadyFn, onUpcomingFn)
    self.onReadyCallback    = onReadyFn
    self.onUpcomingCallback = onUpcomingFn
end

function CooldownTrackerClass:IsActive()
    return ns.IsFeatureActive("feeds") and (ns.db == nil or ns.db.showCooldownFeed ~= false)
end

function CooldownTrackerClass:GetMinCooldownSec()
    return Clamp((ns.db and ns.db.cdMinDuration) or 3, 2, 30)
end

function CooldownTrackerClass:GetSourceMode()
    return (ns.db and ns.db.cdFeedSource) or "AUTO"
end

function CooldownTrackerClass:NotifyReady(spellName, spellIcon)
    if self.onReadyCallback then
        self.onReadyCallback(spellName, spellIcon)
    end
end

function CooldownTrackerClass:NotifyUpcomingChanged(now)
    if self.onUpcomingCallback then
        self.onUpcomingCallback(now or GetTime())
    end
end

--------------------------------------------------------------------------------
-- Secret-Safe Spell Cooldown, Charge & Known-Spell Queries
--------------------------------------------------------------------------------
function CooldownTrackerClass:QueryBaseCooldownSec(spellID)
    if not spellID then return nil end
    local ms = nil
    if C_Spell and C_Spell.GetSpellBaseCooldown then
        local ok, v = pcall(C_Spell.GetSpellBaseCooldown, spellID)
        if ok then ms = ns.SafeNumber(v) end
    elseif GetSpellBaseCooldown then
        local ok, v = pcall(GetSpellBaseCooldown, spellID)
        if ok then ms = ns.SafeNumber(v) end
    end
    -- Cache 0ms base cooldowns explicitly so 0-CD CDM spells never trigger false GCD "ready!" alerts
    if ms ~= nil and ms >= 0 then
        local sec = ms / 1000.0
        self.baseCooldownSec[spellID] = sec
        return sec
    end
    return self.baseCooldownSec[spellID]
end

local function GetCooldownInfoSafe(spellID)
    if not spellID then return nil end
    if C_Spell and C_Spell.GetSpellCooldown then
        local ok, info = pcall(C_Spell.GetSpellCooldown, spellID)
        if ok and (ns.IsSecret(info) or info ~= nil) then
            return info
        end
    elseif GetSpellCooldown then
        local ok, startTime, duration, enabled, modRate = pcall(GetSpellCooldown, spellID)
        if ok then
            local isEn = (not ns.IsSecret(enabled)) and (enabled == 1 or enabled == true or enabled == nil)
            return {
                startTime = startTime,
                duration  = duration,
                isEnabled = isEn,
                modRate   = modRate,
                isOnGCD   = false,
            }
        end
    end
    return nil
end

local function GetChargeInfoSafe(spellID)
    if not spellID then return nil end
    if C_Spell and C_Spell.GetSpellCharges then
        local ok, info = pcall(C_Spell.GetSpellCharges, spellID)
        if ok and (not ns.IsSecret(info)) and type(info) == "table" then
            return info
        end
    end
    return nil
end

local function IsSpellIDKnown(id)
    if not id or id <= 0 then return false end
    local checkedAny = false
    if C_SpellBook and C_SpellBook.IsSpellKnown then
        checkedAny = true
        local bank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
        local ok, k = pcall(C_SpellBook.IsSpellKnown, id, bank)
        if ok and ns.SafeBool(k) then return true end
        local ok2, k2 = pcall(C_SpellBook.IsSpellKnown, id)
        if ok2 and ns.SafeBool(k2) then return true end
    end
    if IsPlayerSpell then
        checkedAny = true
        local ok, k = pcall(IsPlayerSpell, id)
        if ok and ns.SafeBool(k) then return true end
    end
    if IsSpellKnown then
        checkedAny = true
        local ok, k = pcall(IsSpellKnown, id)
        if ok and ns.SafeBool(k) then return true end
    end
    return not checkedAny
end

function CooldownTrackerClass:IsPlayerKnownSpell(spellID, info)
    if not spellID or spellID <= 0 then return false end
    if (not ns.IsSecret(info)) and type(info) == "table" then
        if (not ns.IsSecret(info.isKnown)) and info.isKnown == false then
            return false
        end
        local ov = ns.SafeNumber(info.overrideSpellID)
        if ov and ov > 0 and IsSpellIDKnown(ov) then
            return true
        end
        if (not ns.IsSecret(info.linkedSpellIDs)) and type(info.linkedSpellIDs) == "table" then
            for i = 1, #info.linkedSpellIDs do
                local lid = ns.SafeNumber(info.linkedSpellIDs[i])
                if lid and lid > 0 and IsSpellIDKnown(lid) then
                    return true
                end
            end
        end
    end
    local ovCached = self.cdmOverrideID[spellID]
    if ovCached and IsSpellIDKnown(ovCached) then
        return true
    end
    if IsSpellIDKnown(spellID) then
        return true
    end
    local sName = ns.GetSpellInfoSafe(spellID)
    if sName then
        local _, _, learnedID = ns.GetSpellInfoSafe(sName)
        if learnedID and learnedID ~= spellID and IsSpellIDKnown(learnedID) then
            return true
        end
    end
    return false
end

--------------------------------------------------------------------------------
-- Cooldown Manager & Spellbook Catalog Discovery
--------------------------------------------------------------------------------
function CooldownTrackerClass:RegisterCDMSpell(primaryID, catVal, cdID, info)
    if not primaryID or primaryID <= 0 then return end
    if not self:IsPlayerKnownSpell(primaryID, info) then return end
    if not self.cdmSpells[primaryID] then
        self.cdmCount = self.cdmCount + 1
        if catVal == 0 then
            self.cdmEssentialCount = self.cdmEssentialCount + 1
        else
            self.cdmUtilityCount = self.cdmUtilityCount + 1
        end
    end
    self.cdmSpells[primaryID] = { cat = catVal, cdID = cdID }
    self.cdmAliasToPrimary[primaryID] = primaryID
    local primaryName = ns.GetSpellInfoSafe(primaryID)
    if primaryName then
        self.cdmNameToPrimary[primaryName] = primaryID
    end
    self:QueryBaseCooldownSec(primaryID)

    if (not ns.IsSecret(info)) and type(info) == "table" then
        local ov = ns.SafeNumber(info.overrideSpellID)
        if ov and ov > 0 then
            self.cdmAliasToPrimary[ov] = primaryID
            self.cdmOverrideID[primaryID] = ov
            self:QueryBaseCooldownSec(ov)
        end
        if (not ns.IsSecret(info.linkedSpellIDs)) and type(info.linkedSpellIDs) == "table" then
            for i = 1, #info.linkedSpellIDs do
                local lid = ns.SafeNumber(info.linkedSpellIDs[i])
                if lid and lid > 0 then
                    self.cdmAliasToPrimary[lid] = primaryID
                end
            end
        end
    end
end

function CooldownTrackerClass:ScanCooldownManager()
    wipe(self.cdmSpells)
    wipe(self.cdmAliasToPrimary)
    wipe(self.cdmNameToPrimary)
    wipe(self.cdmOverrideID)
    self.cdmCount          = 0
    self.cdmEssentialCount = 0
    self.cdmUtilityCount   = 0

    local mode = self:GetSourceMode()
    if mode == "ALL" then
        self.usingFallback = false
        return
    end

    if C_CooldownViewer and C_CooldownViewer.GetCooldownViewerCategorySet then
        local catEnum = Enum and Enum.CooldownViewerCategory
        local essentialCat = (catEnum and catEnum.Essential ~= nil) and catEnum.Essential or 0
        local utilityCat   = (catEnum and catEnum.Utility ~= nil) and catEnum.Utility or 1

        local maxCatIdx = (mode == "CDM_ESSENTIAL") and 1 or 2
        for cIdx = 1, maxCatIdx do
            local catVal = (cIdx == 1) and essentialCat or utilityCat
            local okSet, cdIDs = pcall(C_CooldownViewer.GetCooldownViewerCategorySet, catVal, false)
            if not okSet or ns.IsSecret(cdIDs) or type(cdIDs) ~= "table" then
                okSet, cdIDs = pcall(C_CooldownViewer.GetCooldownViewerCategorySet, catVal)
            end
            if okSet and (not ns.IsSecret(cdIDs)) and type(cdIDs) == "table" then
                for i = 1, #cdIDs do
                    local cdID = ns.SafeNumber(cdIDs[i])
                    if cdID and cdID > 0 then
                        local info = nil
                        if C_CooldownViewer.GetCooldownViewerCooldownInfo then
                            local okInfo, rawInfo = pcall(C_CooldownViewer.GetCooldownViewerCooldownInfo, cdID)
                            if okInfo and (not ns.IsSecret(rawInfo)) and type(rawInfo) == "table" then
                                info = rawInfo
                            end
                        end
                        local spellID = info and (ns.SafeNumber(info.overrideSpellID) or ns.SafeNumber(info.spellID)) or nil
                        local baseSpellID = (info and ns.SafeNumber(info.spellID)) or spellID
                        if baseSpellID and baseSpellID > 0 then
                            self:RegisterCDMSpell(baseSpellID, catVal, cdID, info)
                        end
                    end
                end
            end
        end
    end

    self.usingFallback = (mode == "AUTO" and self.cdmCount == 0)
end

function CooldownTrackerClass:ScanSpellbookCooldowns()
    wipe(self.knownCooldownSpells)
    if not C_SpellBook or not C_SpellBook.GetNumSpellBookSkillLines or not C_SpellBook.GetSpellBookSkillLineInfo then
        return
    end
    local bank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
    local futureType = Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.FutureSpell or nil
    local okN, numLines = pcall(C_SpellBook.GetNumSpellBookSkillLines)
    local nLines = okN and (ns.SafeNumber(numLines) or 0) or 0
    for lineIdx = 1, nLines do
        local okL, lineInfo = pcall(C_SpellBook.GetSpellBookSkillLineInfo, lineIdx)
        if okL and (not ns.IsSecret(lineInfo)) and type(lineInfo) == "table" then
            local offset = ns.SafeNumber(lineInfo.itemIndexOffset) or 0
            local count = ns.SafeNumber(lineInfo.numSpellBookItems) or 0
            for slot = offset + 1, offset + count do
                local okI, itemInfo = pcall(C_SpellBook.GetSpellBookItemInfo, slot, bank)
                if okI and (not ns.IsSecret(itemInfo)) and type(itemInfo) == "table" then
                    local sid = ns.SafeNumber(itemInfo.actionID) or ns.SafeNumber(itemInfo.spellID)
                    local isPassive = ns.SafeBool(itemInfo.isPassive)
                    local isOffSpec = ns.SafeBool(itemInfo.isOffSpec)
                    local isFuture = (futureType ~= nil and (not ns.IsSecret(itemInfo.itemType)) and itemInfo.itemType == futureType)
                    if sid and sid > 0 and (not isPassive) and (not isOffSpec) and (not isFuture) and IsSpellIDKnown(sid) then
                        local bcd = self:QueryBaseCooldownSec(sid)
                        if bcd and bcd >= 2.0 then
                            self.knownCooldownSpells[sid] = true
                        end
                    end
                end
            end
        end
    end
end

function CooldownTrackerClass:PerformCatalogRescan()
    self:ScanCooldownManager()
    if self:GetSourceMode() == "ALL" or self.usingFallback then
        self:ScanSpellbookCooldowns()
    end
    self:CheckTrackedUsability(true)
    if ns.Options and ns.Options.Refresh then
        ns.Options:Refresh()
    end
end

function CooldownTrackerClass:RequestCatalogRescan(suppressSec)
    local untilAt = GetTime() + (suppressSec or 0.80)
    if untilAt > self.usableSuppressUntil then
        self.usableSuppressUntil = untilAt
    end
    if self.rescanPending then return end
    if C_Timer and C_Timer.After then
        self.rescanPending = true
        C_Timer.After(0.05, self._onRescanTimerFn)
    else
        self:PerformCatalogRescan()
    end
end

function CooldownTrackerClass:ResolveTrackedSpellID(rawSpellID)
    if not rawSpellID or rawSpellID <= 0 then return nil end
    local mode = self:GetSourceMode()
    if mode == "CDM_ALL" or mode == "CDM_ESSENTIAL" or (mode == "AUTO" and self.cdmCount > 0) then
        local mapped = self.cdmAliasToPrimary[rawSpellID]
        if mapped then return mapped end
        local sName = ns.GetSpellInfoSafe(rawSpellID)
        return sName and self.cdmNameToPrimary[sName] or nil
    end
    return rawSpellID
end

function CooldownTrackerClass:GetSourceSummary()
    local mode = self:GetSourceMode()
    local minCD = self:GetMinCooldownSec()
    if mode == "ALL" then
        return string.format("Tracking all cast abilities (>= %ds cooldown).", minCD)
    elseif self.cdmCount > 0 then
        if mode == "CDM_ESSENTIAL" then
            return string.format("Hooked into Cooldown Manager: %d Essential spells.", self.cdmEssentialCount)
        end
        return string.format("Hooked into Cooldown Manager: %d spells (%d Essential, %d Utility).",
            self.cdmCount, self.cdmEssentialCount, self.cdmUtilityCount)
    elseif mode == "AUTO" then
        return string.format("Cooldown Manager has no spells configured — auto-tracking all cast abilities (>= %ds).", minCD)
    end
    return "Cooldown Manager has no spells configured for this spec."
end

function CooldownTrackerClass:CollectSampleAbilities(maxCount)
    local cap = maxCount or 3
    local picks = {}
    for sid in pairs(self.cdmSpells) do
        local name, icon = ns.GetSpellInfoSafe(sid)
        if name then
            picks[#picks + 1] = { name = name, icon = icon }
            if #picks >= cap then return picks end
        end
    end
    for sid in pairs(self.knownCooldownSpells) do
        local name, icon = ns.GetSpellInfoSafe(sid)
        if name then
            local dup = false
            for i = 1, #picks do
                if picks[i].name == name then dup = true; break end
            end
            if not dup then
                picks[#picks + 1] = { name = name, icon = icon }
                if #picks >= cap then return picks end
            end
        end
    end
    local fallbacks = {
        { name = "Rapid Fire",    icon = 132208 },
        { name = "Feign Death",   icon = 132293 },
        { name = "Bestial Wrath", icon = 132127 },
    }
    for i = 1, cap do
        if not picks[i] then
            picks[i] = fallbacks[i] or fallbacks[1]
        end
    end
    return picks
end

--------------------------------------------------------------------------------
-- Activatable / Proc-Gated Usability Checks
--------------------------------------------------------------------------------
function CooldownTrackerClass:IsPlayerInBlockedControlState(now)
    if now < (self.usableSuppressUntil or 0) then return true end
    if UnitIsDeadOrGhost then
        local ok, dead = pcall(UnitIsDeadOrGhost, "player")
        if ok and ns.SafeBool(dead) then return true end
    end
    if IsMounted then
        local ok, mounted = pcall(IsMounted)
        if ok and ns.SafeBool(mounted) then return true end
    end
    if UnitOnTaxi then
        local ok, taxi = pcall(UnitOnTaxi, "player")
        if ok and ns.SafeBool(taxi) then return true end
    end
    if HasFullControl then
        local ok, ctrl = pcall(HasFullControl)
        if ok and (not ns.IsSecret(ctrl)) and ctrl == false then return true end
    end
    return false
end

local function IsSpellOverlayedSafe(spellID)
    if not spellID or not C_SpellActivationOverlay or not C_SpellActivationOverlay.IsSpellOverlayed then
        return false
    end
    local ok, glow = pcall(C_SpellActivationOverlay.IsSpellOverlayed, spellID)
    return (ok and ns.SafeBool(glow)) or false
end

local function QuerySpellUsableSafe(query)
    if not query then return false, true end
    local ok, usable, noMana
    if C_Spell and C_Spell.IsSpellUsable then
        ok, usable, noMana = pcall(C_Spell.IsSpellUsable, query)
    elseif IsUsableSpell then
        ok, usable, noMana = pcall(IsUsableSpell, query)
    else
        return false, true
    end
    if (not ok) or ns.IsSecret(usable) then
        return false, true
    end
    if usable == true then
        return true, true
    end
    if (not ns.IsSecret(noMana)) and noMana == true then
        return true, true
    end
    return true, false
end

function CooldownTrackerClass:IsSpellActivatable(spellID, spellName)
    if not spellID then return true end
    local checkID = self.cdmOverrideID[spellID] or spellID
    local _, act = QuerySpellUsableSafe(checkID)
    if act then return true end

    local sName = spellName or ns.GetSpellInfoSafe(spellID)
    if sName then
        local _, _, learnedID = ns.GetSpellInfoSafe(sName)
        if learnedID and learnedID ~= checkID then
            local _, act2 = QuerySpellUsableSafe(learnedID)
            if act2 then return true end
        end
        local _, act3 = QuerySpellUsableSafe(sName)
        if act3 then return true end
    end
    return false
end

--------------------------------------------------------------------------------
-- Pooled Secret-Safe `CooldownFrameTemplate` Watchers & Polling Loop
--------------------------------------------------------------------------------
function CooldownTrackerClass:StopPollingIfIdle()
    if self.isPolling and next(self.armed) == nil and #self.testUpcoming == 0 and self.evFrame then
        self.isPolling = false
        self.pollAcc = 0
        self.evFrame:SetScript("OnUpdate", nil)
        self:NotifyUpcomingChanged(GetTime())
    end
end

function CooldownTrackerClass:EnsurePolling()
    if (not self.isPolling) and self.evFrame and (next(self.armed) ~= nil or #self.testUpcoming > 0) then
        self.isPolling = true
        self.pollAcc = 0
        self.evFrame:SetScript("OnUpdate", self._onPollUpdateFn)
    end
end

function CooldownTrackerClass:ReleaseWatcher(spellID)
    local w = self.activeWatchers[spellID]
    if not w then return end
    self.activeWatchers[spellID] = nil
    w.armedForReady = false
    w.spellID = nil
    if w.Clear then
        pcall(w.Clear, w)
    else
        pcall(w.SetCooldown, w, 0, 0)
    end
    self.watcherPool[#self.watcherPool + 1] = w
    if self.watcherHost and next(self.activeWatchers) == nil then
        self.watcherHost:Hide()
    end
end

function CooldownTrackerClass:AcquireWatcher(spellID)
    local existing = self.activeWatchers[spellID]
    if existing then
        if self.watcherHost then self.watcherHost:Show() end
        return existing
    end

    if not self.watcherHost then
        local host = CreateFrame("Frame", nil, UIParent)
        host:SetSize(1, 1)
        host:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", 0, 0)
        host:SetAlpha(0)
        host:EnableMouse(false)
        self.watcherHost = host
    end
    self.watcherHost:Show()

    local w = table.remove(self.watcherPool)
    if not w then
        w = CreateFrame("Cooldown", nil, self.watcherHost, "CooldownFrameTemplate")
        w:SetAllPoints(self.watcherHost)
        w:EnableMouse(false)
        if w.SetDrawSwipe then w:SetDrawSwipe(false) end
        if w.SetDrawEdge then w:SetDrawEdge(false) end
        if w.SetDrawBling then w:SetDrawBling(false) end
        if w.SetHideCountdownNumbers then w:SetHideCountdownNumbers(true) end
        local tracker = self
        w:SetScript("OnCooldownDone", function(cdWidget)
            tracker:HandleWatcherCooldownDone(cdWidget)
        end)
    end

    w.spellID = spellID
    w.armedForReady = false
    self.activeWatchers[spellID] = w
    return w
end

function CooldownTrackerClass:HandleWatcherCooldownDone(cdWidget)
    if not cdWidget.armedForReady then return end
    local sid = cdWidget.spellID
    local entry = sid and self.armed[sid]
    if not entry then
        cdWidget.armedForReady = false
        return
    end
    local now = GetTime()
    if (now - (entry.armedAt or 0)) < MIN_ARM_AGE_FOR_DONE then
        return
    end

    if entry.isSecret and entry.startTime and entry.startTime > 0 then
        local actualDur = now - entry.startTime
        local minCD = self:GetMinCooldownSec()
        if entry.duration == nil and actualDur < minCD then
            -- Secret-only CDM ability turned out to be a sub-minCD / GCD spell: cache and disarm silently!
            self.observedCooldownSec[sid] = actualDur
            self.armed[sid] = nil
            self:ReleaseWatcher(sid)
            self:NotifyUpcomingChanged(now)
            self:StopPollingIfIdle()
            return
        end
        local baseCD = self.baseCooldownSec[sid]
        if actualDur >= minCD and (not baseCD or baseCD <= 0 or (actualDur >= baseCD * 0.55 and actualDur <= baseCD * 1.15)) then
            self.observedCooldownSec[sid] = actualDur
        end
    end

    self:AnnounceReady(sid, "OnCooldownDone")
end

function CooldownTrackerClass:FeedSecretCooldownToWatcher(spellID, info)
    local w = self:AcquireWatcher(spellID)
    w.armedForReady = false
    local fed = false
    if C_Spell and C_Spell.GetSpellCooldownDuration and w.SetCooldownFromDurationObject then
        local okD, durObj = pcall(C_Spell.GetSpellCooldownDuration, spellID)
        if okD and (ns.IsSecret(durObj) or durObj ~= nil) then
            fed = pcall(w.SetCooldownFromDurationObject, w, durObj)
        end
    end
    if (not fed) and (not ns.IsSecret(info)) and type(info) == "table"
        and (ns.IsSecret(info.startTime) or info.startTime ~= nil)
        and (ns.IsSecret(info.duration) or info.duration ~= nil) then
        fed = pcall(w.SetCooldown, w, info.startTime, info.duration)
    end
    if fed then
        w.armedForReady = true
    else
        self:ReleaseWatcher(spellID)
    end
    return fed
end

function CooldownTrackerClass:AnnounceReady(spellID, sourceTag)
    local entry = self.armed[spellID]
    if not entry then return end
    self.armed[spellID] = nil
    self:ReleaseWatcher(spellID)

    local now = GetTime()
    if (not self:IsPlayerInBlockedControlState(now)) and (not self:IsSpellActivatable(spellID, entry.name)) then
        self.usableState[spellID] = false
        self.isConditionalSpell[spellID] = true
        self:NotifyUpcomingChanged(now)
        self:StopPollingIfIdle()
        ns.Debug("CooldownTracker: suppressed %s ready (not activatable)", tostring(entry.name or spellID))
        return
    end

    self:NotifyUpcomingChanged(now)
    self:StopPollingIfIdle()

    if self.lastAnnouncedAt[spellID] and (now - self.lastAnnouncedAt[spellID]) < READY_DEBOUNCE_SEC then
        return
    end
    self.lastAnnouncedAt[spellID] = now

    if ns.db and ns.db.cdCombatOnly and (not ns.IsPlayerAffectingCombat()) then
        return
    end

    local name, icon = ns.GetSpellInfoSafe(spellID)
    name = name or entry.name or "Ability"
    icon = icon or entry.icon
    ns.Debug("CooldownTracker: %s ready! (via %s)", tostring(name), tostring(sourceTag or "cd"))
    self:NotifyReady(name, icon)
end

function CooldownTrackerClass:OnPollUpdate(dt)
    self.pollAcc = self.pollAcc + dt
    if self.pollAcc < WATCHER_POLL_STEP then return end
    self.pollAcc = 0

    if next(self.armed) == nil and #self.testUpcoming == 0 then
        self:StopPollingIfIdle()
        return
    end

    local now = GetTime()
    local readyList = self.readyScratch
    wipe(readyList)

    for spellID, entry in pairs(self.armed) do
        if entry.readyAt then
            local threshold = entry.hasWatcher and (entry.readyAt + WATCHER_FALLBACK_PAD) or entry.readyAt
            if now >= threshold then
                readyList[#readyList + 1] = spellID
            end
        end
    end
    for i = 1, #readyList do
        self:AnnounceReady(readyList[i], "timer")
    end

    if #self.testUpcoming > 0 then
        local ti = 1
        while ti <= #self.testUpcoming do
            local item = self.testUpcoming[ti]
            if now >= item.readyAt then
                table.remove(self.testUpcoming, ti)
                self:NotifyReady(item.name, item.icon)
            else
                ti = ti + 1
            end
        end
    end

    self:NotifyUpcomingChanged(now)
    self:StopPollingIfIdle()
end

--------------------------------------------------------------------------------
-- Cast Recording, Shared-Cooldown Arbitration & Cooldown Inspection
--------------------------------------------------------------------------------
function CooldownTrackerClass:RecordPlayerCast(rawSpellID, castNow)
    if not rawSpellID or rawSpellID <= 0 then return end
    local now = castNow or GetTime()
    local resolved = self:ResolveTrackedSpellID(rawSpellID)
    self.recentCastAt[rawSpellID] = now
    if resolved then
        self.recentCastAt[resolved] = now
    end
    local sName = ns.GetSpellInfoSafe(resolved or rawSpellID) or ns.GetSpellInfoSafe(rawSpellID)
    if sName then
        self.recentCastByName[sName] = now
    end
    self.lastCastSpellID = resolved or rawSpellID
    self.lastCastName    = sName
    self.lastCastAt      = now
end

function CooldownTrackerClass:GetRecentCastTime(spellID, spellName)
    local t1 = (spellID and self.recentCastAt[spellID]) or 0
    local t2 = (spellName and self.recentCastByName[spellName]) or 0
    return (t1 > t2) and t1 or t2
end

function CooldownTrackerClass:WasRecentlyCast(spellID, spellName, now, windowSec)
    local ct = self:GetRecentCastTime(spellID, spellName)
    return ct > 0 and (now - ct) <= (windowSec or 0.75)
end

function CooldownTrackerClass:ReconcileSharedCooldownGroup(spellID, spellName, startTime, duration, now, fromCast)
    local myCastAt = self:GetRecentCastTime(spellID, spellName)
    local isMyCast = (fromCast == true) or (myCastAt > 0 and (now - myCastAt) <= 0.75)

    if (not isMyCast) and self.lastCastAt > 0 and (now - self.lastCastAt) <= 0.75 then
        local sameAsLast = (self.lastCastSpellID == spellID)
            or (spellName and self.lastCastName and spellName == self.lastCastName)
        if not sameAsLast then
            if (not startTime) or math.abs(startTime - self.lastCastAt) <= 0.75 then
                return false
            end
        end
    end

    if startTime and duration and startTime > 0 and duration > 0 then
        local toDisarm = nil
        for otherID, other in pairs(self.armed) do
            if otherID ~= spellID and other.startTime and other.duration then
                if math.abs(other.startTime - startTime) <= 0.20 and math.abs(other.duration - duration) <= 0.20 then
                    local otherCastAt = other.castAt or self:GetRecentCastTime(otherID, other.name)
                    if myCastAt > otherCastAt + 0.01 then
                        toDisarm = toDisarm or {}
                        toDisarm[#toDisarm + 1] = otherID
                    else
                        return false
                    end
                end
            end
        end
        if toDisarm then
            for i = 1, #toDisarm do
                local oldID = toDisarm[i]
                self.armed[oldID] = nil
                self:ReleaseWatcher(oldID)
            end
        end
    end

    return true
end

function CooldownTrackerClass:InspectSpellCooldown(rawSpellID, fromCast)
    local spellID = self:ResolveTrackedSpellID(rawSpellID)
    if not spellID then return end

    local minCD = self:GetMinCooldownSec()
    local now = GetTime()
    local info = GetCooldownInfoSafe(spellID)
    local infoSecret = ns.IsSecret(info)
    if (not infoSecret) and type(info) ~= "table" then return end

    local isGCD = (not infoSecret) and (not ns.IsSecret(info.isOnGCD)) and (info.isOnGCD == true)
    local spellName, spellIcon = ns.GetSpellInfoSafe(spellID)

    local chargeInfo = GetChargeInfoSafe(spellID)
    if chargeInfo and (not ns.IsSecret(chargeInfo.maxCharges)) and (not ns.IsSecret(chargeInfo.currentCharges)) then
        local maxCh = ns.SafeNumber(chargeInfo.maxCharges) or 0
        local curCh = ns.SafeNumber(chargeInfo.currentCharges) or 0
        if maxCh > 1 then
            if curCh > 0 then
                if self.armed[spellID] and (now - (self.armed[spellID].armedAt or 0)) >= MIN_ARM_AGE_FOR_DONE then
                    self:AnnounceReady(spellID, "charge")
                end
                return
            elseif (not ns.IsSecret(chargeInfo.cooldownStartTime)) and (not ns.IsSecret(chargeInfo.cooldownDuration)) then
                local cStart = ns.SafeNumber(chargeInfo.cooldownStartTime) or 0
                local cDur   = ns.SafeNumber(chargeInfo.cooldownDuration) or 0
                if cStart > 0 and cDur >= minCD then
                    if not self:ReconcileSharedCooldownGroup(spellID, spellName, cStart, cDur, now, fromCast) then
                        return
                    end
                    self.baseCooldownSec[spellID] = cDur
                    local existing = self.armed[spellID]
                    self.armed[spellID] = {
                        armedAt    = (existing and existing.armedAt) or now,
                        readyAt    = cStart + cDur,
                        startTime  = cStart,
                        duration   = cDur,
                        castAt     = self:GetRecentCastTime(spellID, spellName),
                        isSecret   = false,
                        hasWatcher = false,
                        name       = spellName or (existing and existing.name),
                        icon       = spellIcon or (existing and existing.icon),
                    }
                    self:ReleaseWatcher(spellID)
                    self:EnsurePolling()
                    self:NotifyUpcomingChanged(now)
                end
                return
            end
        end
    end

    local isSecretTimer = infoSecret or ns.IsSecret(info.startTime) or ns.IsSecret(info.duration)

    if not isSecretTimer then
        local startTime = ns.SafeNumber(info.startTime) or 0
        local duration  = ns.SafeNumber(info.duration) or 0
        local enabled   = (not ns.IsSecret(info.isEnabled))
            and ((info.isEnabled == nil) or (info.isEnabled == true) or (info.isEnabled == 1))

        if enabled and (not isGCD) and startTime > 0 and duration >= minCD then
            if not self:ReconcileSharedCooldownGroup(spellID, spellName, startTime, duration, now, fromCast) then
                return
            end
            self.baseCooldownSec[spellID]     = duration
            self.observedCooldownSec[spellID] = duration
            self.knownCooldownSpells[spellID] = true
            local existing = self.armed[spellID]
            self.armed[spellID] = {
                armedAt    = (existing and existing.armedAt) or now,
                readyAt    = startTime + duration,
                startTime  = startTime,
                duration   = duration,
                castAt     = self:GetRecentCastTime(spellID, spellName),
                isSecret   = false,
                hasWatcher = false,
                name       = spellName or (existing and existing.name),
                icon       = spellIcon or (existing and existing.icon),
            }
            self:ReleaseWatcher(spellID)
            self:EnsurePolling()
            self:NotifyUpcomingChanged(now)
        elseif self.armed[spellID] and (startTime == 0 or duration == 0 or isGCD) then
            local entry = self.armed[spellID]
            if (now - (entry.armedAt or 0)) >= MIN_ARM_AGE_FOR_DONE then
                self:AnnounceReady(spellID, "reset")
            end
        end
    else
        if isGCD then return end
        local isMyCast = (fromCast == true) or self:WasRecentlyCast(spellID, spellName, now, 0.85)
        if not isMyCast then return end

        local cachedCD = self:QueryBaseCooldownSec(spellID)
        local effCD = self.observedCooldownSec[spellID]
        if effCD == nil then
            effCD = cachedCD
        end
        local eligible = (self.cdmSpells[spellID] ~= nil and (effCD == nil or effCD >= minCD))
            or (effCD ~= nil and effCD >= minCD)
        if not eligible then return end

        local existing = self.armed[spellID]
        if (not existing) or fromCast then
            local recentCast = self:GetRecentCastTime(spellID, spellName)
            local castStart = (recentCast > 0 and (now - recentCast) <= 0.35) and recentCast or now
            local readyAt = (effCD and effCD >= minCD) and (castStart + effCD) or nil
            local fed = self:FeedSecretCooldownToWatcher(spellID, info)

            -- Never store an armed entry that has neither a numeric timer nor an active C++ watcher
            if (not readyAt) and (not fed) then
                return
            end

            self.armed[spellID] = {
                armedAt    = (existing and (not fromCast) and existing.armedAt) or now,
                readyAt    = readyAt,
                startTime  = castStart,
                duration   = (effCD and effCD >= minCD) and effCD or nil,
                castAt     = recentCast,
                isSecret   = true,
                hasWatcher = fed,
                name       = spellName or (existing and existing.name),
                icon       = spellIcon or (existing and existing.icon),
            }
            if readyAt then
                self:EnsurePolling()
                self:NotifyUpcomingChanged(now)
            end
        end
    end
end

function CooldownTrackerClass:ScanAllActiveCooldowns()
    local checked = self.scanChecked
    wipe(checked)
    for sid in pairs(self.cdmSpells) do
        checked[sid] = true
        self:InspectSpellCooldown(sid, false)
    end
    for sid in pairs(self.armed) do
        if not checked[sid] then
            checked[sid] = true
            self:InspectSpellCooldown(sid, false)
        end
    end
    local mode = self:GetSourceMode()
    if mode == "ALL" or self.usingFallback then
        for sid in pairs(self.knownCooldownSpells) do
            if not checked[sid] then
                checked[sid] = true
                self:InspectSpellCooldown(sid, false)
            end
        end
    end
end

function CooldownTrackerClass:IsSpellOnRealCooldown(spellID, now)
    if self.armed[spellID] then
        return true
    end
    local info = GetCooldownInfoSafe(spellID)
    if ns.IsSecret(info) or type(info) ~= "table" then return false end
    if ns.IsSecret(info.startTime) or ns.IsSecret(info.duration) then return false end
    local isGCD = (not ns.IsSecret(info.isOnGCD)) and (info.isOnGCD == true)
    if isGCD then return false end
    local st  = ns.SafeNumber(info.startTime) or 0
    local dur = ns.SafeNumber(info.duration) or 0
    if st > 0 and dur >= self:GetMinCooldownSec() and (st + dur) > (now + 0.10) then
        self:InspectSpellCooldown(spellID, false)
        return true
    end
    return false
end

function CooldownTrackerClass:CheckOneSpellUsability(sid, seedOnly, checked, activated)
    if checked[sid] then return false end
    checked[sid] = true
    if not self:IsPlayerKnownSpell(sid) then
        self.usableState[sid] = nil
        return false
    end
    local nowAct = self:IsSpellActivatable(sid)
    local prevAct = self.usableState[sid]
    self.usableState[sid] = nowAct
    if not nowAct then
        self.isConditionalSpell[sid] = true
    end
    if prevAct ~= nil and prevAct ~= nowAct then
        if (not seedOnly) and prevAct == false and nowAct == true then
            activated[#activated + 1] = sid
        end
        return true
    end
    return false
end

function CooldownTrackerClass:CheckTrackedUsability(seedOnly)
    local now = GetTime()
    if self:IsPlayerInBlockedControlState(now) then
        self.wasBlockedControl = true
        return
    end
    if self.wasBlockedControl then
        self.wasBlockedControl = false
        seedOnly = true
    end

    local checked = self.usableChecked
    local activated = self.activatedScratch
    wipe(checked)
    wipe(activated)
    local anyChanged = false

    for sid in pairs(self.cdmSpells) do
        if self:CheckOneSpellUsability(sid, seedOnly, checked, activated) then anyChanged = true end
    end
    for sid in pairs(self.armed) do
        if self:CheckOneSpellUsability(sid, seedOnly, checked, activated) then anyChanged = true end
    end
    local mode = self:GetSourceMode()
    if mode == "ALL" or self.usingFallback then
        for sid in pairs(self.knownCooldownSpells) do
            if self:CheckOneSpellUsability(sid, seedOnly, checked, activated) then anyChanged = true end
        end
    end

    local nActivated = #activated
    if nActivated > 0 and nActivated <= 2 then
        local inCombat = ns.IsPlayerAffectingCombat()
        for i = 1, nActivated do
            local sid = activated[i]
            if not self:IsSpellOnRealCooldown(sid, now) then
                if inCombat or IsSpellOverlayedSafe(sid) then
                    if not (self.lastAnnouncedAt[sid] and (now - self.lastAnnouncedAt[sid]) < READY_DEBOUNCE_SEC) then
                        self.lastAnnouncedAt[sid] = now
                        local name, icon = ns.GetSpellInfoSafe(sid)
                        ns.Debug("CooldownTracker: %s ready! (via usable)", tostring(name or sid))
                        self:NotifyReady(name or "Ability", icon)
                    end
                end
            end
        end
    end

    if anyChanged or nActivated > 0 then
        self:NotifyUpcomingChanged(now)
    end
end

--------------------------------------------------------------------------------
-- Zero-Allocation Upcoming Queue Slice Builder & Preview Support
--------------------------------------------------------------------------------
local function CompareUpcoming(a, b)
    if a.rem ~= b.rem then
        return a.rem < b.rem
    end
    return (a.name or "") < (b.name or "")
end

function CooldownTrackerClass:AcquireScratchEntry(slotIdx, name, icon, rem)
    local slot = self.upcomingEntryPool[slotIdx]
    if not slot then
        slot = {}
        self.upcomingEntryPool[slotIdx] = slot
    end
    slot.name = name
    slot.icon = icon
    slot.rem  = rem
    return slot
end

function CooldownTrackerClass:CollectUpcomingEntries(now, maxRows)
    local db = ns.db
    local list = self.upcomingScratch
    wipe(list)

    if not db or not self:IsActive() or not db.cdShowUpcoming then
        return list, 0
    end

    local hasTest = (#self.testUpcoming > 0)
    if db.cdCombatOnly and (not hasTest) and (not ns.IsPlayerAffectingCombat()) then
        return list, 0
    end

    local leadSec = Clamp(db.cdUpcomingLeadTime or 5, 2, 15)
    local blocked = self:IsPlayerInBlockedControlState(now)
    local count = 0

    for spellID, entry in pairs(self.armed) do
        if entry.readyAt then
            local canShow = blocked or self:IsSpellActivatable(spellID, entry.name)
            if canShow then
                local rem = entry.readyAt - now
                local effLead = self.isConditionalSpell[spellID] and math.max(leadSec, 8) or leadSec
                if rem <= effLead and rem > -WATCHER_FALLBACK_PAD then
                    local sName, sIcon = entry.name, entry.icon
                    if not sName then
                        sName, sIcon = ns.GetSpellInfoSafe(spellID)
                    end
                    count = count + 1
                    list[count] = self:AcquireScratchEntry(count, sName or "Ability", sIcon, (rem > 0) and rem or 0)
                end
            else
                self.isConditionalSpell[spellID] = true
            end
        end
    end

    for i = 1, #self.testUpcoming do
        local item = self.testUpcoming[i]
        local rem = item.readyAt - now
        if rem <= leadSec and rem > 0 then
            count = count + 1
            list[count] = self:AcquireScratchEntry(count, item.name, item.icon, rem)
        end
    end

    if count > 1 then
        table.sort(list, CompareUpcoming)
    end
    if maxRows and count > maxRows then
        count = maxRows
    end
    return list, count
end

function CooldownTrackerClass:StartTestUpcoming(picks, leadSec)
    local now = GetTime()
    local lead = Clamp(leadSec or 5, 2, 15)
    local testDelays = {
        math.min(1.4, lead * 0.45),
        math.min(2.8, lead * 0.72),
        math.min(4.2, lead * 0.95),
    }
    wipe(self.testUpcoming)
    for i = 1, math.min(3, #picks) do
        self.testUpcoming[#self.testUpcoming + 1] = {
            name    = picks[i].name,
            icon    = picks[i].icon,
            readyAt = now + testDelays[i],
        }
    end
    self:EnsurePolling()
    self:NotifyUpcomingChanged(now)
end

function CooldownTrackerClass:ClearTestUpcoming()
    if #self.testUpcoming == 0 then
        return false
    end
    wipe(self.testUpcoming)
    self:NotifyUpcomingChanged(GetTime())
    self:StopPollingIfIdle()
    return true
end

function CooldownTrackerClass:ClearAllArmed()
    for sid in pairs(self.armed) do
        self:ReleaseWatcher(sid)
    end
    wipe(self.armed)
    self:NotifyUpcomingChanged(GetTime())
    self:StopPollingIfIdle()
end

--------------------------------------------------------------------------------
-- Controller Hooks & Dedicated Cooldown/Spellbook Event Frame
--------------------------------------------------------------------------------
function CooldownTrackerClass:OnPlayerSpellSucceeded(sid, now)
    if (not self:IsActive()) or (not sid) or sid <= 0 then return end
    self:RecordPlayerCast(sid, now)
    if C_Timer and C_Timer.After then
        local tracker = self
        C_Timer.After(0.05, function()
            if tracker:IsActive() then
                tracker:InspectSpellCooldown(sid, true)
            end
        end)
    else
        self:InspectSpellCooldown(sid, true)
    end
end

function CooldownTrackerClass:OnSpellUsableChanged()
    if not self:IsActive() then return end
    self:CheckTrackedUsability(false)
end

function CooldownTrackerClass:OnSpellGlowShow(_)
    if not self:IsActive() then return end
    self:CheckTrackedUsability(false)
end

function CooldownTrackerClass:OnPlayerTalentsChanged()
    if not self:IsActive() then return end
    self:RequestCatalogRescan(0.80)
end

function CooldownTrackerClass:OnCombatStart()
    self:ClearTestUpcoming()
    self:NotifyUpcomingChanged(GetTime())
end

function CooldownTrackerClass:OnCombatResume()
    self:NotifyUpcomingChanged(GetTime())
end

function CooldownTrackerClass:OnCombatEnd()
    if not self:IsActive() then return end
    self:ScanAllActiveCooldowns()
    self:NotifyUpcomingChanged(GetTime())
end

function CooldownTrackerClass:OnSourceChanged()
    self:ClearAllArmed()
    wipe(self.usableState)
    self:ScanCooldownManager()
    if self:GetSourceMode() == "ALL" or self.usingFallback then
        self:ScanSpellbookCooldowns()
    end
    self:ScanAllActiveCooldowns()
    self:CheckTrackedUsability(true)
end

function CooldownTrackerClass:RegisterEvents()
    if self.eventsRegistered or not self.evFrame then return end
    self.eventsRegistered = true
    SafeRegister(self.evFrame, "SPELLS_CHANGED")
    SafeRegister(self.evFrame, "PLAYER_SPECIALIZATION_CHANGED")
    SafeRegister(self.evFrame, "TRAIT_CONFIG_UPDATED")
    SafeRegister(self.evFrame, "UPDATE_SHAPESHIFT_FORM")
    SafeRegister(self.evFrame, "COOLDOWN_VIEWER_DATA_LOADED")
    SafeRegister(self.evFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    SafeRegister(self.evFrame, "SPELL_UPDATE_COOLDOWN")
    SafeRegister(self.evFrame, "SPELL_UPDATE_CHARGES")
end

function CooldownTrackerClass:UnregisterEvents()
    if not self.eventsRegistered or not self.evFrame then return end
    self.eventsRegistered = false
    self.evFrame:UnregisterAllEvents()
end

function CooldownTrackerClass:SyncActiveState()
    if self:IsActive() then
        local wasOff = not self.eventsRegistered
        self:RegisterEvents()
        if wasOff then
            self:PerformCatalogRescan()
            self:ScanAllActiveCooldowns()
        end
    else
        self:ClearTestUpcoming()
        self:ClearAllArmed()
        self:UnregisterEvents()
    end
end

function CooldownTrackerClass:Bootstrap()
    if self.evFrame then return end
    local tracker = self
    self.evFrame = CreateFrame("Frame")
    self.evFrame:SetScript("OnEvent", function(_, event, a1)
        if not tracker:IsActive() then return end
        if event == "SPELL_UPDATE_COOLDOWN" or event == "SPELL_UPDATE_CHARGES" then
            local sid = ns.SafeNumber(a1)
            if sid and sid > 0 then
                tracker:InspectSpellCooldown(sid, false)
            else
                tracker:ScanAllActiveCooldowns()
            end
            tracker:NotifyUpcomingChanged(GetTime())
        elseif event == "UPDATE_SHAPESHIFT_FORM" then
            tracker.usableSuppressUntil = GetTime() + 0.35
            tracker:CheckTrackedUsability(true)
        else
            tracker:RequestCatalogRescan(0.80)
        end
    end)

    if self:IsActive() then
        self:RegisterEvents()
        self:PerformCatalogRescan()
    end
end

local CooldownTracker = CooldownTrackerClass:New()
ns.CooldownTracker = CooldownTracker
