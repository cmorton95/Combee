local ADDON, ns = ...

--------------------------------------------------------------------------------
-- OptionsWindow — Pure `self`-Method Settings Window & Declarative Tab Host
--
-- Consumes reusable themed widgets from `ns.UIControls` + `ns.ThemeGroup` and
-- delegates minimap button visibility to `ns.MinimapButton`.
--------------------------------------------------------------------------------

local UI         = ns.UI
local MakeText   = UI.MakeText
local UIControls = ns.UIControls

local COMBEE_ICON_128 = "Interface\\AddOns\\" .. ADDON .. "\\Media\\CombeeIcon128"
local CARD_INNER_W    = 230

local UNLOCK_SPECS = {
    all = {
        keys       = nil,
        features   = { "feeds", "combatSummary" },
        warnLabel  = "Combat Feeds / Summary",
        unlockText = "Unlock Overlays",
        lockText   = "Lock Overlays",
    },
    feed = {
        keys       = { "feed" },
        features   = { "feeds" },
        warnLabel  = "Combat Feeds",
        unlockText = "Unlock",
        lockText   = "Lock",
    },
    dot = {
        keys       = { "dot" },
        features   = { "feeds" },
        warnLabel  = "Combat Feeds",
        unlockText = "Unlock DoT",
        lockText   = "Lock DoT",
    },
    summary = {
        keys       = { "summary" },
        features   = { "combatSummary" },
        warnLabel  = "Combat Summary Popup",
        unlockText = "Unlock",
        lockText   = "Lock",
    },
    cooldown = {
        keys       = { "cooldown" },
        features   = { "feeds" },
        warnLabel  = "Combat Feeds",
        unlockText = "Unlock",
        lockText   = "Lock",
    },
}

local TAB_DEFS = {
    { key = "GENERAL",    label = "General",      width = 103 },
    { key = "FEED",       label = "Combat Feeds", width = 103 },
    { key = "SUMMARY",    label = "Summary",      width = 102 },
    { key = "METER",      label = "Damage Meter", width = 102 },
    { key = "APPEARANCE", label = "Appearance",   width = 102 },
}

local OptionsWindow = ns.Class("OptionsWindow")
ns.OptionsWindow = OptionsWindow

function OptionsWindow:Init()
    self.themeGroup = ns.ThemeGroup:New()
    self.ui = {
        win             = nil,
        tabButtons      = {},
        tabPages        = {},
        tabFeatureGates = {},
    }
    self.rt = {
        activeTabKey     = "GENERAL",
        activeFeedSubKey = "DAMAGE",
        registeredCanvas = false,
    }
    self.controls = {
        unlockBtns        = {},
        featureRows       = {},
        lastFeatureRow    = nil,
        reloadFeaturesBtn = nil,
        rulesGroup        = nil,
        cdStatusNote      = nil,
        checks            = {},
        dropdowns         = {},
        sliders           = {},
        swatches          = {},
    }
end

--------------------------------------------------------------------------------
-- Scoped Widget Helpers & Feature Gate Cards
--------------------------------------------------------------------------------
function OptionsWindow:RegisterThemed(fn)
    self.themeGroup:Register(fn)
end

function OptionsWindow:ClosePopups()
    UIControls:CloseDropdown()
end

function OptionsWindow:MakeButton(parent, width, height, label, onClick, blizzKind)
    return UIControls:CreateButton(parent, width, height, label, onClick, blizzKind, self.themeGroup)
end

function OptionsWindow:MakeDropdown(parent, key, totalWidth, label, items, onSelect, labelWidth)
    local dd = UIControls:CreateDropdown(parent, totalWidth, label, items, function(val)
        ns.db[key] = val
        if onSelect then onSelect(val) end
    end, labelWidth, self.themeGroup)
    self.controls.dropdowns[key] = dd
    return dd
end

function OptionsWindow:AddSectionHeading(parent, y, txt)
    return UIControls:CreateSectionHeading(parent, y, txt, self.themeGroup)
end

function OptionsWindow:MakeNote(parent, width, y, txt)
    return UIControls:CreateNote(parent, width, y, txt, self.themeGroup)
end

function OptionsWindow:AddCheckList(parent, startY, stepY, defs)
    local cy = startY
    for _, def in ipairs(defs) do
        local cb = UIControls:CreateCheckbox(parent, CARD_INNER_W, def.label, function(checked)
            ns.db[def.key] = checked
            if def.cb then def.cb(checked) end
        end, self.themeGroup)
        cb:SetPoint("TOPLEFT", 14, cy)
        self.controls.checks[def.key] = cb
        cy = cy - stepY
    end
    return cy
end

function OptionsWindow:AddSliderList(parent, startY, stepY, defs)
    local cy = startY
    for _, s in ipairs(defs) do
        local sl = UIControls:CreateSlider(parent, CARD_INNER_W, s.label, s.min, s.max, s.step, s.fmt, function(val)
            ns.db[s.key] = val
            if s.on then s.on(val) end
        end, self.themeGroup)
        sl:SetPoint("TOPLEFT", 14, cy)
        self.controls.sliders[s.key] = sl
        cy = cy - stepY
    end
    return cy
end

function OptionsWindow:ToggleOverlayUnlock(specKey)
    self:ClosePopups()
    local spec = UNLOCK_SPECS[specKey]
    if not spec then return end

    local anyActive = false
    for i = 1, #spec.features do
        if ns.IsFeatureActive(spec.features[i]) then
            anyActive = true
            break
        end
    end
    if not anyActive then
        ns.WarnFeaturesInactive(spec.features, spec.warnLabel)
        return
    end

    local nextState = not UI.AreOverlaysUnlocked(spec.keys)
    if nextState and (ns.IsInCombatLockdown() or ns.IsCombatActive()) then
        ns.Print("Cannot unlock overlays during combat.")
        return
    end
    UI.SetOverlaysUnlocked(nextState, spec.keys)
    self:Refresh()
end

function OptionsWindow:MakeUnlockButton(parent, width, height, specKey)
    local spec = UNLOCK_SPECS[specKey]
    local selfWin = self
    local btn = self:MakeButton(parent, width, height, spec.unlockText, function()
        selfWin:ToggleOverlayUnlock(specKey)
    end)
    self.controls.unlockBtns[#self.controls.unlockBtns + 1] = { btn = btn, spec = spec }
    return btn
end

function OptionsWindow:AddOverlayActionBar(parent, specKey, testLabel, onTest, resetLabel, onReset)
    local selfWin = self
    if onTest then
        local unlockBtn = self:MakeUnlockButton(parent, 82, 26, specKey)
        unlockBtn:SetPoint("BOTTOMLEFT", 14, 14)

        local testBtn = self:MakeButton(parent, 66, 26, testLabel or "Test", function()
            selfWin:ClosePopups()
            onTest()
        end)
        testBtn:SetPoint("LEFT", unlockBtn, "RIGHT", 6, 0)

        local resetBtn = self:MakeButton(parent, 70, 26, resetLabel or "Reset Pos", function()
            selfWin:ClosePopups()
            onReset()
        end)
        resetBtn:SetPoint("LEFT", testBtn, "RIGHT", 6, 0)
    else
        local unlockBtn = self:MakeUnlockButton(parent, 111, 26, specKey)
        unlockBtn:SetPoint("BOTTOMLEFT", 14, 14)

        local resetBtn = self:MakeButton(parent, 111, 26, resetLabel or "Reset Pos", function()
            selfWin:ClosePopups()
            onReset()
        end)
        resetBtn:SetPoint("LEFT", unlockBtn, "RIGHT", 8, 0)
    end
end

function OptionsWindow:CreateFeatureToggleRow(parent, width, spec)
    local cur     = ns.GetTheme()
    local selfWin = self
    local holder  = CreateFrame("Button", nil, parent)
    holder:SetSize(width, 38)

    local box = UIControls:CreateCheckIndicator(holder, "TOPLEFT", 0, -2)

    local statusFS = MakeText(holder, 10, cur.dim, "RIGHT", true)
    statusFS:SetPoint("TOPRIGHT", holder, "TOPRIGHT", 0, -3)

    local titleFS = MakeText(holder, 11, cur.label or cur.text, "LEFT", true)
    titleFS:SetPoint("LEFT", box, "RIGHT", 8, 0)
    titleFS:SetPoint("RIGHT", statusFS, "LEFT", -6, 0)
    titleFS:SetText(spec.label or spec.key)

    local descFS = MakeText(holder, 9, cur.dim, "LEFT", true)
    descFS:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 23, -2)
    descFS:SetPoint("RIGHT", holder, "RIGHT", 0, 0)
    descFS:SetText(spec.summary or spec.description or "")

    holder.checked = true
    function holder:Paint(hovered)
        local th = ns.GetTheme()
        local state, enabled = ns.GetFeatureState(spec.key)
        self.checked = enabled

        local titleCol = th.label or th.text
        titleFS:SetTextColor(titleCol[1], titleCol[2], titleCol[3], 1)
        descFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.88)
        box:Paint(th, enabled, hovered == true)

        if state == "LOADED" then
            statusFS:SetText("|cff48d888Loaded|r")
        elseif state == "PENDING_LOAD" or state == "PAUSED" then
            statusFS:SetText("|cfff0b840Reload UI|r")
        else
            statusFS:SetText("|cff88929eUnloaded|r")
        end
    end

    holder:SetScript("OnEnter", function(r) r:Paint(true) end)
    holder:SetScript("OnLeave", function(r) r:Paint(false) end)
    holder:SetScript("OnClick", function()
        selfWin:ClosePopups()
        ns.SetFeatureEnabled(spec.key, not ns.IsFeatureEnabled(spec.key))
    end)

    self:RegisterThemed(function() holder:Paint(false) end)
    return holder
end

function OptionsWindow:AttachFeatureGate(page, tabKey, leftCard, rightCard, activeRoot)
    local feat = tabKey and ns.GetFeatureForTab and ns.GetFeatureForTab(tabKey) or nil
    if not feat then return end

    local gateCard = CreateFrame("Frame", nil, page, "BackdropTemplate")
    gateCard:SetAllPoints(page)
    gateCard:Hide()
    self:RegisterThemed(function() ns.ApplyChrome(gateCard, "card") end)

    local gTitle = MakeText(gateCard, 14, ns.GetTheme().accent, "CENTER", true)
    gTitle:SetPoint("TOP", gateCard, "TOP", 0, -108)
    gTitle:SetText(feat.label or feat.key)
    self:RegisterThemed(function(th) gTitle:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1) end)

    local gDesc = MakeText(gateCard, 11, ns.GetTheme().dim, "CENTER", false)
    gDesc:SetWidth(380)
    gDesc:SetPoint("TOP", gTitle, "BOTTOM", 0, -10)
    if gDesc.SetSpacing then gDesc:SetSpacing(3) end
    self:RegisterThemed(function(th) gDesc:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.95) end)

    local gActionBtn = self:MakeButton(gateCard, 230, 28, "Enable Feature", nil)
    gActionBtn:SetPoint("TOP", gDesc, "BOTTOM", 0, -22)
    gActionBtn:SetSelected(true)

    local gate = {
        spec       = feat,
        activeRoot = activeRoot,
        leftCard   = leftCard,
        rightCard  = rightCard,
        gateCard   = gateCard,
        descFS     = gDesc,
        actionBtn  = gActionBtn,
        state      = "LOADED",
    }
    gActionBtn:SetScript("OnClick", function()
        if gate.state == "PENDING_LOAD" then
            if ReloadUI then ReloadUI() end
        elseif gate.state == "PAUSED" then
            ns.SetFeatureEnabled(feat.key, true)
        elseif gate.state == "UNLOADED" then
            ns.SetFeatureEnabled(feat.key, true)
            if ReloadUI then ReloadUI() end
        end
    end)
    self.ui.tabFeatureGates[tabKey] = gate
end

function OptionsWindow:MakeTabCards(page, tabKey)
    local leftCard, rightCard = UIControls:CreateCardPair(page, 424, self.themeGroup)
    self:AttachFeatureGate(page, tabKey, leftCard, rightCard, nil)
    return leftCard, rightCard
end

function OptionsWindow:SelectTab(tabKey)
    if not tabKey or not self.ui.tabPages[tabKey] then return end
    self:ClosePopups()
    self.rt.activeTabKey = tabKey
    for k, page in pairs(self.ui.tabPages) do
        page:SetShown(k == tabKey)
    end
    for k, btn in pairs(self.ui.tabButtons) do
        btn.active = (k == tabKey)
        btn:Paint()
    end
end

--------------------------------------------------------------------------------
-- Per-Tab Declarative Builders
--------------------------------------------------------------------------------
function OptionsWindow:BuildGeneralTab(page)
    local selfWin = self
    local genLeft, genRight = self:MakeTabCards(page, "GENERAL")

    local ly = self:AddSectionHeading(genLeft, -14, "Global Features")
    local lastFeatureRow = nil
    for _, feat in ipairs(ns.GetFeatures()) do
        local fRow = self:CreateFeatureToggleRow(genLeft, CARD_INNER_W, feat)
        fRow:SetPoint("TOPLEFT", 14, ly)
        self.controls.featureRows[feat.key] = fRow
        lastFeatureRow = fRow
        ly = ly - 37
    end
    self.controls.lastFeatureRow = lastFeatureRow

    local reloadBtn = self:MakeButton(genLeft, CARD_INNER_W, 24, "Reload UI (/reload) to Apply", function()
        selfWin:ClosePopups()
        if ReloadUI then ReloadUI() end
    end)
    if lastFeatureRow then
        reloadBtn:SetPoint("TOPLEFT", lastFeatureRow, "BOTTOMLEFT", 0, -2)
    else
        reloadBtn:SetPoint("TOPLEFT", 14, ly - 2)
    end
    reloadBtn:SetSelected(true)
    reloadBtn:Hide()
    self.controls.reloadFeaturesBtn = reloadBtn

    local rulesGroup = CreateFrame("Frame", nil, genLeft)
    rulesGroup:SetSize(258, 150)
    if lastFeatureRow then
        rulesGroup:SetPoint("TOPLEFT", lastFeatureRow, "BOTTOMLEFT", -14, -6)
    else
        rulesGroup:SetPoint("TOPLEFT", genLeft, "TOPLEFT", 0, ly - 4)
    end
    self.controls.rulesGroup = rulesGroup

    local rgy = self:AddSectionHeading(rulesGroup, 0, "Shared Rules")
    self:AddCheckList(rulesGroup, rgy, 22, {
        { key = "hideBlizzardDamage", label = "Hide Blizzard floating damage",        cb = function() ns.ApplyBlizzardFCTSetting() end },
        { key = "filterPetHits",      label = "Filter out pet hits",                  cb = function() ns.NotifySettingsChanged("petFilter") end },
        { key = "showBuffImpact",     label = "Show buff contribution (est.)",        cb = function() ns.NotifySettingsChanged("buffImpact") end },
        { key = "showMinimapButton",  label = "Show minimap button",                  cb = function() selfWin:UpdateMinimapButton() end },
        { key = "debug",              label = "Debug events in chat (/combee debug)", cb = function(checked)
            if (not checked) and ns.db then
                ns.db.lastDebugLog = nil
            end
        end },
    })

    local ry = self:AddSectionHeading(genRight, -14, "Quick Actions")

    local genUnlockBtn = self:MakeUnlockButton(genRight, 111, 26, "all")
    genUnlockBtn:SetPoint("TOPLEFT", 14, ry)

    local genTestBtn = self:MakeButton(genRight, 111, 26, "Test Preview", function()
        selfWin:ClosePopups()
        ns.RunTestPreview()
    end)
    genTestBtn:SetPoint("LEFT", genUnlockBtn, "RIGHT", 8, 0)
    ry = ry - 34

    local genMeterBtn = self:MakeButton(genRight, 111, 26, "Toggle Meter", function()
        selfWin:ClosePopups()
        if not ns.IsFeatureActive("damageMeter") then
            ns.WarnFeaturesInactive("damageMeter", "Live Damage Meter")
            return
        end
        if ns.DamageMeter then ns.DamageMeter:Toggle() end
    end)
    genMeterBtn:SetPoint("TOPLEFT", 14, ry)

    local genTimelineBtn = self:MakeButton(genRight, 111, 26, "Last Timeline", function()
        selfWin:ClosePopups()
        if not ns.IsServiceActive("timeline") or not ns.Timeline then
            ns.WarnFeaturesInactive({ "feeds", "combatSummary", "damageMeter" }, "Combat Timeline")
            return
        end
        ns.Timeline:Open()
    end)
    genTimelineBtn:SetPoint("LEFT", genMeterBtn, "RIGHT", 8, 0)
    ry = ry - 34

    local genLogBtn = self:MakeButton(genRight, CARD_INNER_W, 26, "Print Last Debug Log", function()
        selfWin:ClosePopups()
        if ns.PrintLastDebugLog then ns.PrintLastDebugLog() end
    end)
    genLogBtn:SetPoint("TOPLEFT", 14, ry)
    ry = ry - 40

    ry = self:AddSectionHeading(genRight, ry, "Slash Commands")
    self:MakeNote(genRight, CARD_INNER_W, ry - 2,
        "/combee  •  Open settings (or /cb)\n" ..
        "/combee meter / clear  •  Damage meter controls\n" ..
        "/combee summary / cd  •  Preview summary / cooldowns\n" ..
        "/combee timeline  •  Open last combat timeline\n" ..
        "/combee unlock / lock / reset  •  Move overlays\n" ..
        "/combee test  •  Run sample combat preview\n" ..
        "/combee debug / log  •  Combat event diagnostics\n\n" ..
        "Disabled features are completely skipped at login (zero frames, hooks, or CVar changes) for maximum addon compatibility.")
end

function OptionsWindow:BuildFeedsTab(feedPage)
    local selfWin  = self
    local feedRoot = CreateFrame("Frame", nil, feedPage)
    feedRoot:SetAllPoints(feedPage)
    self:AttachFeatureGate(feedPage, "FEED", nil, nil, feedRoot)

    local subDefs = {
        { key = "DAMAGE",   label = "Damage Feed" },
        { key = "DOT",      label = "DoT Feed" },
        { key = "COOLDOWN", label = "Cooldown Feed" },
    }
    local subBtns  = {}
    local subPages = {}

    local function selectFeedSub(subKey)
        selfWin:ClosePopups()
        selfWin.rt.activeFeedSubKey = subKey
        for k, sp in pairs(subPages) do
            sp:SetShown(k == subKey)
        end
        for k, sb in pairs(subBtns) do
            sb:SetSelected(k == subKey)
        end
    end

    local prevSubBtn = nil
    for _, sd in ipairs(subDefs) do
        local sb = self:MakeButton(feedRoot, 172, 24, sd.label, function()
            selectFeedSub(sd.key)
        end)
        if not prevSubBtn then
            sb:SetPoint("TOPLEFT", feedRoot, "TOPLEFT", 0, 0)
        else
            sb:SetPoint("LEFT", prevSubBtn, "RIGHT", 6, 0)
        end
        subBtns[sd.key] = sb
        prevSubBtn      = sb

        local sp = CreateFrame("Frame", nil, feedRoot)
        sp:SetPoint("TOPLEFT", feedRoot, "TOPLEFT", 0, -32)
        sp:SetSize(528, 392)
        sp:Hide()
        subPages[sd.key] = sp
    end

    local dirItems = {
        { value = "UP",   label = "Up" },
        { value = "DOWN", label = "Down" },
    }
    local alignItems = {
        { value = "LEFT",   label = "Left" },
        { value = "CENTER", label = "Center" },
        { value = "RIGHT",  label = "Right" },
    }
    local pctFmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end
    local function onBackdropStyleChanged(alphaKey, applyFn)
        if ns.db and (ns.db[alphaKey] or 0) <= 0.005 then
            ns.db[alphaKey] = 0.45
            selfWin:Refresh()
        end
        if applyFn then applyFn() end
    end

    -- 2A: Damage Feed
    do
        local dmgLeft, dmgRight = UIControls:CreateCardPair(subPages["DAMAGE"], 392, self.themeGroup)

        local ly = self:AddSectionHeading(dmgLeft, -14, "Damage Feed")
        ly = self:AddCheckList(dmgLeft, ly, 22, {
            { key = "showDamageFeed",   label = "Show live damage feed",         cb = function() if ns.Feed then ns.Feed:ApplyLayout() end end },
            { key = "showHealing",      label = "Show healing",                  cb = function() if ns.CombatController then ns.CombatController:SyncPartyHealRegistration() end end },
            { key = "showMisses",       label = "Show misses / dodges / parries" },
            { key = "feedShowManaCost", label = "Show mana cost on casts",       cb = function() if ns.Feed then ns.Feed:ReflowActive() end end },
            { key = "showProcIcons",    label = "Show proc alert icons",         cb = function() if ns.Feed then ns.Feed:ReflowActive() end end },
            { key = "playProcSound",    label = "Play subtle sound on proc" },
        })

        ly = ly - 4
        local srcDD = self:MakeDropdown(dmgLeft, "damageSourceStyle", CARD_INNER_W, "Source Tag", {
            { value = "OFF",  label = "Off" },
            { value = "ICON", label = "Icon" },
            { value = "TEXT", label = "Text" },
        }, function()
            if ns.Feed then ns.Feed:ReflowActive() end
            if ns.DotFeed then ns.DotFeed:ApplyLayout() end
        end, 82)
        srcDD:SetPoint("TOPLEFT", 14, ly)
        ly = ly - 32

        self:MakeNote(dmgLeft, CARD_INNER_W, ly,
            "Scrolls direct hits, heals, crits, misses, and procs independently from the DoT and Cooldown feeds.")

        self:AddOverlayActionBar(
            dmgLeft,
            "feed",
            "Test",
            function() if ns.Feed then ns.Feed:RunTestBurst() end end,
            "Reset Pos",
            function() if ns.Feed then ns.Feed:ResetPosition() end end
        )

        local ry = self:AddSectionHeading(dmgRight, -14, "Layout & Motion")
        local dirDD = self:MakeDropdown(dmgRight, "direction", CARD_INNER_W, "Direction", dirItems, function()
            if ns.Feed then ns.Feed:ReflowActive() end
        end, 82)
        dirDD:SetPoint("TOPLEFT", 14, ry)
        ry = ry - 28

        local alignDD = self:MakeDropdown(dmgRight, "align", CARD_INNER_W, "Alignment", alignItems, function()
            if ns.Feed then ns.Feed:ReflowActive() end
        end, 82)
        alignDD:SetPoint("TOPLEFT", 14, ry)
        ry = ry - 28

        local bgStyleDD = self:MakeDropdown(dmgRight, "bgStyle", CARD_INNER_W, "Backdrop", ns.FEED_BG_STYLE_OPTIONS, function()
            onBackdropStyleChanged("bgAlpha", function()
                if ns.Feed then ns.Feed:ApplyLayout() end
            end)
        end, 82)
        bgStyleDD:SetPoint("TOPLEFT", 14, ry)
        ry = ry - 32

        self:AddSliderList(dmgRight, ry, 42, {
            { key = "scrollSpeed", label = "Scroll Speed",       min = 20,   max = 120,  step = 4,    fmt = function(v) return v .. " px/s" end },
            { key = "fadeTime",    label = "Fade Out Time",      min = 0.20, max = 1.50, step = 0.05, fmt = function(v) return string.format("%.2fs", v) end },
            { key = "bgAlpha",     label = "Background Opacity", min = 0,    max = 0.8,  step = 0.05, fmt = pctFmt, on = function() if ns.Feed then ns.Feed:ApplyLayout() end end },
        })
    end

    -- 2B: DoT Feed
    do
        local dotLeft, dotRight = UIControls:CreateCardPair(subPages["DOT"], 392, self.themeGroup)

        local ly = self:AddSectionHeading(dotLeft, -14, "DoT Feed")
        ly = self:AddCheckList(dotLeft, ly, 24, {
            { key = "showDotFeed",     label = "Show live DoT feed",    cb = function() if ns.DotFeed then ns.DotFeed:ApplyLayout() end end },
            { key = "dotShowManaCost", label = "Show mana cost on DoTs", cb = function() if ns.DotFeed then ns.DotFeed:ApplyLayout() end end },
        })

        ly = ly - 8
        ly = self:AddSliderList(dotLeft, ly, 38, {
            { key = "dotHoldTime", label = "Active Hold Time", min = 2.0, max = 12.0, step = 0.5, fmt = function(v) return string.format("%.1fs", v) end },
        })

        self:MakeNote(dotLeft, CARD_INNER_W, ly - 4,
            "Accumulates active damage-over-time and trap ticks in real time. Unlock to drag it independently from the Damage and Cooldown feeds, then right-click its guide box to lock.")

        self:AddOverlayActionBar(
            dotLeft,
            "dot",
            nil,
            nil,
            "Reset DoT Pos",
            function() if ns.DotFeed then ns.DotFeed:ResetPosition() end end
        )

        local ry = self:AddSectionHeading(dotRight, -14, "Layout & Styling")
        local dotDirDD = self:MakeDropdown(dotRight, "dotDirection", CARD_INNER_W, "Direction", dirItems, function()
            if ns.DotFeed then ns.DotFeed:ApplyLayout() end
        end, 82)
        dotDirDD:SetPoint("TOPLEFT", 14, ry)
        ry = ry - 28

        local dotAlignDD = self:MakeDropdown(dotRight, "dotAlign", CARD_INNER_W, "Alignment", alignItems, function()
            if ns.DotFeed then ns.DotFeed:ApplyLayout() end
        end, 82)
        dotAlignDD:SetPoint("TOPLEFT", 14, ry)
        ry = ry - 28

        local dotBgStyleDD = self:MakeDropdown(dotRight, "dotBgStyle", CARD_INNER_W, "Backdrop", ns.FEED_BG_STYLE_OPTIONS, function()
            onBackdropStyleChanged("dotBgAlpha", function()
                if ns.DotFeed then ns.DotFeed:ApplyLayout() end
            end)
        end, 82)
        dotBgStyleDD:SetPoint("TOPLEFT", 14, ry)
        ry = ry - 32

        self:AddSliderList(dotRight, ry, 42, {
            { key = "dotBgAlpha", label = "Background Opacity", min = 0, max = 0.8, step = 0.05, fmt = pctFmt, on = function() if ns.DotFeed then ns.DotFeed:ApplyLayout() end end },
        })
    end

    -- 2C: Cooldown Feed
    do
        local cdLeft, cdRight = UIControls:CreateCardPair(subPages["COOLDOWN"], 392, self.themeGroup)

        local ly = self:AddSectionHeading(cdLeft, -14, "Cooldown Feed")
        ly = self:AddCheckList(cdLeft, ly, 21, {
            { key = "showCooldownFeed", label = "Show live cooldown feed",      cb = function() if ns.CooldownFeed then ns.CooldownFeed:ApplyLayout() end end },
            { key = "cdShowUpcoming",   label = "Pre-show upcoming cooldowns",  cb = function() if ns.CooldownFeed then ns.CooldownFeed:RefreshUpcoming() end end },
            { key = "cdShowIcons",      label = "Show ability icons",           cb = function() if ns.CooldownFeed then ns.CooldownFeed:ReflowActive() end end },
            { key = "cdCombatOnly",     label = "Only announce during combat",  cb = function() if ns.CooldownFeed then ns.CooldownFeed:RefreshUpcoming() end end },
            { key = "cdPlaySound",      label = "Play subtle chime when ready" },
        })

        ly = ly - 4
        local cdSrcDD = self:MakeDropdown(cdLeft, "cdFeedSource", CARD_INNER_W, "Source", ns.COOLDOWN_SOURCE_OPTIONS, function()
            if ns.CooldownFeed then ns.CooldownFeed:OnSourceChanged() end
            selfWin:Refresh()
        end, 56)
        cdSrcDD:SetPoint("TOPLEFT", 14, ly)
        ly = ly - 28

        ly = self:AddSliderList(cdLeft, ly, 36, {
            {
                key   = "cdMinDuration",
                label = "Minimum Cooldown",
                min   = 2, max = 30, step = 1,
                fmt   = function(v) return v .. "s" end,
                on    = function()
                    if ns.CooldownFeed then ns.CooldownFeed:OnSourceChanged() end
                    selfWin:Refresh()
                end,
            },
            { key = "cdScrollSpeed", label = "Scroll Speed", min = 20, max = 100, step = 4, fmt = function(v) return v .. " px/s" end },
        })

        self.controls.cdStatusNote = self:MakeNote(cdLeft, CARD_INNER_W, ly - 2,
            "Hooks Blizzard's Cooldown Manager (Essential & Utility) and automatically falls back to all cast abilities if none are configured.")

        self:AddOverlayActionBar(
            cdLeft,
            "cooldown",
            "Test",
            function() if ns.CooldownFeed then ns.CooldownFeed:RunTestBurst() end end,
            "Reset Pos",
            function() if ns.CooldownFeed then ns.CooldownFeed:ResetPosition() end end
        )

        local ry = self:AddSectionHeading(cdRight, -14, "Layout & Styling")
        local cdDirDD = self:MakeDropdown(cdRight, "cdDirection", CARD_INNER_W, "Direction", dirItems, function()
            if ns.CooldownFeed then ns.CooldownFeed:ReflowActive() end
        end, 82)
        cdDirDD:SetPoint("TOPLEFT", 14, ry)
        ry = ry - 28

        local cdAlignDD = self:MakeDropdown(cdRight, "cdAlign", CARD_INNER_W, "Alignment", alignItems, function()
            if ns.CooldownFeed then ns.CooldownFeed:ReflowActive() end
        end, 82)
        cdAlignDD:SetPoint("TOPLEFT", 14, ry)
        ry = ry - 28

        local cdBgStyleDD = self:MakeDropdown(cdRight, "cdBgStyle", CARD_INNER_W, "Backdrop", ns.FEED_BG_STYLE_OPTIONS, function()
            onBackdropStyleChanged("cdBgAlpha", function()
                if ns.CooldownFeed then ns.CooldownFeed:ApplyLayout() end
            end)
        end, 82)
        cdBgStyleDD:SetPoint("TOPLEFT", 14, ry)
        ry = ry - 30

        ry = self:AddSliderList(cdRight, ry, 38, {
            { key = "cdUpcomingLeadTime", label = "Upcoming Lead Time", min = 2,    max = 15,   step = 1,    fmt = function(v) return v .. "s" end, on = function() if ns.CooldownFeed then ns.CooldownFeed:RefreshUpcoming() end end },
            { key = "cdFontSize",         label = "Font Size",          min = 12,   max = 26,   step = 1,    fmt = function(v) return v .. " pt" end, on = function() if ns.CooldownFeed then ns.CooldownFeed:ReflowActive() end end },
            { key = "cdFadeTime",         label = "Fade Out Time",      min = 0.25, max = 1.50, step = 0.05, fmt = function(v) return string.format("%.2fs", v) end },
            { key = "cdBgAlpha",          label = "Background Opacity", min = 0,    max = 0.80, step = 0.05, fmt = pctFmt, on = function() if ns.CooldownFeed then ns.CooldownFeed:ApplyLayout() end end },
        })

        self:MakeNote(cdRight, CARD_INNER_W, ry - 4,
            "Customize alert color under Appearance -> Colors (Cooldown Ready).")
    end

    selectFeedSub(self.rt.activeFeedSubKey)
end

function OptionsWindow:BuildSummaryTab(page)
    local sumLeft, sumRight = self:MakeTabCards(page, "SUMMARY")
    local pctFmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end

    local ly = self:AddSectionHeading(sumLeft, -14, "Content & Behavior")
    ly = self:AddCheckList(sumLeft, ly, 22, {
        { key = "summaryShowHealing",   label = "Show healing done section",       cb = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
        { key = "summaryShowProcs",     label = "Show proc counts section",        cb = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
        { key = "summaryShowBuffs",     label = "Show buff contributions section", cb = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
        { key = "summaryClickTimeline", label = "Click popup to open Timeline",    cb = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
        { key = "summaryBeeAnim",       label = "Combee delivery animation" },
    })

    local beeNote = MakeText(sumLeft, 10, ns.GetTheme().dim, "LEFT", false)
    beeNote:SetPoint("TOPLEFT", 14 + 23, ly + 2)
    beeNote:SetWidth(CARD_INNER_W - 23)
    beeNote:SetJustifyV("TOP")
    if beeNote.SetSpacing then beeNote:SetSpacing(2) end
    beeNote:SetText("Scoops the summary into the Damage Meter's folder on dismiss (falls back to fade if hidden).")
    self:RegisterThemed(function(th)
        beeNote:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.90)
    end)

    ly = ly - 38
    ly = self:AddSliderList(sumLeft, ly, 36, {
        { key = "summaryHoldTime",     label = "Popup Timeout",       min = 2, max = ns.SUMMARY_NO_TIMEOUT, step = 1, fmt = function(v) return (v >= ns.SUMMARY_NO_TIMEOUT) and "No timeout" or (v .. "s") end },
        { key = "summaryMaxAbilities", label = "Max Abilities Shown", min = 3, max = 12, step = 1, fmt = function(v) return tostring(v) end, on = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
    })

    self:MakeNote(sumLeft, CARD_INNER_W, ly - 4,
        "Hovering the popup pauses dismissal. Right-clicking passes straight through so camera turning is never interrupted.")

    self:AddOverlayActionBar(
        sumLeft,
        "summary",
        "Preview",
        function() if ns.CombatSummary then ns.CombatSummary:RunTestPreview() end end,
        "Reset Pos",
        function() if ns.CombatSummary then ns.CombatSummary:ResetPosition() end end
    )

    local ry = self:AddSectionHeading(sumRight, -14, "Mana Efficiency")
    ry = self:AddCheckList(sumRight, ry, 24, {
        { key = "showManaEfficiency", label = "Show mana efficiency & overheal", cb = function() ns.NotifySettingsChanged("manaEfficiency") end },
    })

    local effModeDD = self:MakeDropdown(sumRight, "manaEfficiencyMode", CARD_INNER_W, "Mode", ns.MANA_EFFICIENCY_MODE_OPTIONS, function()
        ns.NotifySettingsChanged("manaEfficiency")
    end, 52)
    effModeDD:SetPoint("TOPLEFT", 14, ry - 2)
    ry = ry - 34

    ry = self:AddSectionHeading(sumRight, ry - 4, "Layout & Styling")
    ry = self:AddSliderList(sumRight, ry, 38, {
        { key = "summaryWidth",    label = "Popup Width",      min = 160,  max = 360,  step = 8,    fmt = function(v) return v .. " px" end, on = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
        { key = "summaryFontSize", label = "Row Font Size",    min = 10,   max = 18,   step = 1,    fmt = function(v) return v .. " pt" end, on = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
        { key = "summaryOpacity",  label = "Popup Opacity",    min = 0.15, max = 1.00, step = 0.05, fmt = pctFmt, on = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
        { key = "summaryBgAlpha",  label = "Backdrop Opacity", min = 0,    max = 0.95, step = 0.05, fmt = pctFmt, on = function() if ns.CombatSummary then ns.CombatSummary:ApplyLayout() end end },
    })

    self:MakeNote(sumRight, CARD_INNER_W, ry - 4,
        "Mana efficiency & overheal metrics appear in both the Combat Summary popup and the Combat Timeline.")
end

function OptionsWindow:BuildMeterTab(page)
    local selfWin = self
    local meterLeft, meterRight = self:MakeTabCards(page, "METER")

    local ly = self:AddSectionHeading(meterLeft, -14, "Display & Reset Rules")
    ly = self:AddCheckList(meterLeft, ly, 25, {
        { key = "showDamageMeter",      label = "Show damage meter window",          cb = function() if ns.DamageMeter then ns.DamageMeter:ApplyVisibility() end end },
        { key = "meterResetOnInstance", label = "Reset all data on instance entry" },
        { key = "meterResetEachCombat", label = "Reset display each combat (world)", cb = function() if ns.DamageMeter then ns.DamageMeter:OnSettingsChanged("resetRule") end end },
    })

    ly = ly - 8
    ly = self:AddSliderList(meterLeft, ly, 40, {
        {
            key   = "meterOpacity",
            label = "Meter Opacity",
            min   = 0.15, max = 1.00, step = 0.05,
            fmt   = function(v) return math.floor(v * 100 + 0.5) .. "%" end,
            on    = function() if ns.DamageMeter then ns.DamageMeter:OnSettingsChanged("opacity") end end,
        },
        {
            key   = "meterAutoHideSeconds",
            label = "World Idle Auto-Minimize",
            min   = 10, max = ns.METER_NO_AUTOHIDE, step = 5,
            fmt   = function(v) return (v >= ns.METER_NO_AUTOHIDE) and "Never" or (v .. "s") end,
            on    = function() if ns.DamageMeter then ns.DamageMeter:OnSettingsChanged("autoHide") end end,
        },
    })

    self:MakeNote(meterLeft, CARD_INNER_W, ly - 4,
        "Instances default to Overall Data and remember if you pick Current Combat from the meter folder menu.\n\nUse [-] on the meter header (or the idle timer outside instances) to collapse bars to a compact titlebar.")

    local resetMeterPosBtn = self:MakeButton(meterLeft, 111, 26, "Reset Meter Pos", function()
        selfWin:ClosePopups()
        if ns.DamageMeter then ns.DamageMeter:ResetPosition() end
    end)
    resetMeterPosBtn:SetPoint("BOTTOMLEFT", 14, 14)

    local clearMeterBtn = self:MakeButton(meterLeft, 111, 26, "Clear Meter Data", function()
        selfWin:ClosePopups()
        if ns.DamageMeter then ns.DamageMeter:ResetAllData(true) end
    end)
    clearMeterBtn:SetPoint("LEFT", resetMeterPosBtn, "RIGHT", 8, 0)

    local ry = self:AddSectionHeading(meterRight, -14, "Timelines & Performance")
    local tlThreshDD = self:MakeDropdown(meterRight, "meterTimelineThreshold", CARD_INNER_W, "Timelines", ns.TIMELINE_THRESHOLD_OPTIONS, function()
        if ns.DamageMeter then ns.DamageMeter:OnSettingsChanged("timelineThreshold") end
    end, 68)
    tlThreshDD:SetPoint("TOPLEFT", 14, ry)
    ry = ry - 34

    self:MakeNote(meterRight, CARD_INNER_W, ry,
        "Sets the maximum group size for recording party/raid cast, proc & buff intervals on click-to-open Combat Timelines.\n\n" ..
        "• Live bars & hover ability breakdowns always work for all 40 players via C_DamageMeter.\n" ..
        "• Groups above your threshold skip group aura listeners for zero raid/world-boss overhead.\n" ..
        "• Up to 25 past combats are saved in the dropdown.")

    local openLastTLBtn = self:MakeButton(meterRight, CARD_INNER_W, 26, "Open Last Combat Timeline", function()
        selfWin:ClosePopups()
        if ns.IsServiceActive("timeline") and ns.Timeline then
            ns.Timeline:Open()
        end
    end)
    openLastTLBtn:SetPoint("BOTTOMLEFT", 14, 14)
end

function OptionsWindow:BuildAppearanceTab(page)
    local appLeft, appRight = self:MakeTabCards(page, "APPEARANCE")

    local ly = self:AddSectionHeading(appLeft, -14, "Theme")
    local themeDD = self:MakeDropdown(appLeft, "uiTheme", CARD_INNER_W, "UI Theme", ns.THEME_OPTIONS, function()
        ns.ApplyThemeAll()
    end, 74)
    themeDD:SetPoint("TOPLEFT", 14, ly)
    ly = ly - 38

    ly = self:AddSectionHeading(appLeft, ly, "Typography")

    local fontItems = {}
    for _, f in ipairs(ns.FONTS) do
        fontItems[#fontItems + 1] = { value = f.key, label = f.label }
    end
    local fontDD = self:MakeDropdown(appLeft, "font", CARD_INNER_W, "Font", fontItems, function()
        ns.NotifySettingsChanged("typography")
    end, 74)
    fontDD:SetPoint("TOPLEFT", 14, ly)
    ly = ly - 30

    local outlineItems = {}
    for _, o in ipairs(ns.OUTLINES) do
        outlineItems[#outlineItems + 1] = { value = o.key, label = o.label }
    end
    local outlineDD = self:MakeDropdown(appLeft, "outline", CARD_INNER_W, "Outline", outlineItems, function()
        ns.NotifySettingsChanged("typography")
    end, 74)
    outlineDD:SetPoint("TOPLEFT", 14, ly)
    ly = ly - 32

    ly = self:AddCheckList(appLeft, ly, 28, {
        { key = "shadow", label = "Drop shadow behind text", cb = function()
            ns.NotifySettingsChanged("typography")
        end },
    })

    local pctFmt = function(v) return math.floor(v * 100 + 0.5) .. "%" end
    local onTypo = function() ns.NotifySettingsChanged("typography") end
    self:AddSliderList(appLeft, ly - 4, 40, {
        { key = "fontSize",    label = "Base Font Size", min = 11,  max = 32,   step = 1,    fmt = function(v) return v .. " pt" end, on = onTypo },
        { key = "critScale",   label = "Crit Size",      min = 1.0, max = 1.75, step = 0.05, fmt = pctFmt, on = onTypo },
        { key = "procScale",   label = "Proc Size",      min = 1.0, max = 1.60, step = 0.05, fmt = pctFmt, on = onTypo },
        { key = "lineSpacing", label = "Line Spacing",   min = 0,   max = 16,   step = 1,    fmt = function(v) return v .. " px" end, on = onTypo },
    })

    local ry = self:AddSectionHeading(appRight, -14, "Colors")
    ry = self:AddCheckList(appRight, ry, 28, {
        { key = "colorBySchool", label = "Color damage by spell school", cb = function() ns.NotifySettingsChanged("colors") end },
    })

    ry = ry - 4
    local colorDefs = {
        { key = "damage",   label = "Physical / Default Damage" },
        { key = "crit",     label = "Critical Hit" },
        { key = "proc",     label = "Proc / Effect" },
        { key = "dot",      label = "DoT Default" },
        { key = "heal",     label = "Healing" },
        { key = "miss",     label = "Miss / Dodge / Parry" },
        { key = "cooldown", label = "Cooldown Ready" },
    }
    for i, cd in ipairs(colorDefs) do
        local colorKey = cd.key
        local sw = UIControls:CreateColorSwatch(
            appRight,
            CARD_INNER_W,
            cd.label,
            function()
                return ns.db and ns.db.colors and ns.db.colors[colorKey]
            end,
            function()
                ns.NotifySettingsChanged("colors")
            end,
            self.themeGroup
        )
        sw:SetPoint("TOPLEFT", 14, ry - (i - 1) * 29)
        self.controls.swatches[colorKey] = sw
    end

    self:MakeNote(appRight, CARD_INNER_W, ry - (#colorDefs * 29) - 8,
        "When spell-school coloring is enabled, magical hits use their school color while physical hits use Physical / Default Damage.")
end

--------------------------------------------------------------------------------
-- Window Construction, Refresh, Theme Application & Bootstrap
--------------------------------------------------------------------------------
function OptionsWindow:BuildWindow()
    if self.ui.win then return self.ui.win end
    local cur     = ns.GetTheme()
    local selfWin = self

    -- Note: "CombeeOptions" is pre-registered in `UISpecialFrames` safely out of combat in `Core.lua`
    local win = CreateFrame("Frame", "CombeeOptions", UIParent, "BackdropTemplate")
    self.ui.win = win
    win:SetSize(568, 534)
    win:SetPoint("CENTER")
    win:SetFrameStrata("DIALOG")
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", function(f)
        selfWin:ClosePopups()
        f:StartMoving()
    end)
    win:SetScript("OnDragStop", win.StopMovingOrSizing)
    win:SetScript("OnHide", function()
        selfWin:ClosePopups()
        if UIControls:RollbackActiveColorPicker() then
            selfWin:Refresh()
            ns.NotifySettingsChanged("colors")
        end
    end)
    win:SetClampedToScreen(true)
    win:Hide()

    self:RegisterThemed(function() ns.ApplyChrome(win, "window") end)

    local titleIcon = win:CreateTexture(nil, "ARTWORK")
    titleIcon:SetTexture(COMBEE_ICON_128)
    titleIcon:SetSize(34, 34)
    titleIcon:SetPoint("TOPLEFT", 18, -12)

    local title = MakeText(win, 15, cur.text, "LEFT", true)
    title:SetPoint("TOPLEFT", titleIcon, "TOPRIGHT", 8, -2)
    self:RegisterThemed(function(th)
        title:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
        title:SetText(th.accentHex .. "Combee|r")
    end)

    local sub = MakeText(win, 11, cur.dim, "LEFT", true)
    sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -2)
    sub:SetText("Scrolling combat feed, live damage meter & timeline  •  /combee")
    self:RegisterThemed(function(th)
        sub:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    end)

    local closeBtn = self:MakeButton(win, 24, 24, "X", function() win:Hide() end, "close")
    closeBtn:SetPoint("TOPRIGHT", -16, -15)

    local tabRule = UI.SnapToPixelGrid(win:CreateTexture(nil, "BORDER"))
    tabRule:SetHeight(1)
    tabRule:SetPoint("TOPLEFT", win, "TOPLEFT", 14, -82)
    tabRule:SetPoint("TOPRIGHT", win, "TOPRIGHT", -14, -82)
    tabRule:Hide()
    self:RegisterThemed(function(th)
        if (th.ruleAlpha or 0) > 0 then
            tabRule:SetColorTexture(th.line[1], th.line[2], th.line[3], 0.72)
            tabRule:Show()
        else
            tabRule:Hide()
        end
    end)

    local prevTabBtn = nil
    for _, td in ipairs(TAB_DEFS) do
        local tabKey = td.key
        local tb = UIControls:CreateTabButton(win, td.width, 28, td.label, function()
            selfWin:SelectTab(tabKey)
        end, self.themeGroup)
        if not prevTabBtn then
            tb:SetPoint("TOPLEFT", win, "TOPLEFT", 20, -54)
        else
            tb:SetPoint("LEFT", prevTabBtn, "RIGHT", 4, 0)
        end
        self.ui.tabButtons[tabKey] = tb
        prevTabBtn = tb

        local page = CreateFrame("Frame", nil, win)
        page:SetPoint("TOPLEFT", win, "TOPLEFT", 20, -92)
        page:SetSize(528, 424)
        page:Hide()
        self.ui.tabPages[tabKey] = page
    end

    self:BuildGeneralTab(self.ui.tabPages["GENERAL"])
    self:BuildFeedsTab(self.ui.tabPages["FEED"])
    self:BuildSummaryTab(self.ui.tabPages["SUMMARY"])
    self:BuildMeterTab(self.ui.tabPages["METER"])
    self:BuildAppearanceTab(self.ui.tabPages["APPEARANCE"])

    self:SelectTab(self.rt.activeTabKey)
    return win
end

function OptionsWindow:ApplyTheme()
    local th = ns.GetTheme()
    self.themeGroup:ApplyAll(th)
    UIControls:ApplyMenuTheme(th)
end

function OptionsWindow:Refresh()
    if not self.ui.win or not ns.db then return end
    local db       = ns.db
    local controls = self.controls

    for _, fRow in pairs(controls.featureRows) do
        fRow:Paint(UI.IsMouseOverSafe(fRow))
    end

    local needsReload = (ns.NeedsFeatureReload and ns.NeedsFeatureReload()) or false
    if controls.reloadFeaturesBtn then
        controls.reloadFeaturesBtn:SetShown(needsReload)
    end
    if controls.rulesGroup and controls.lastFeatureRow then
        controls.rulesGroup:ClearAllPoints()
        if needsReload and controls.reloadFeaturesBtn then
            controls.rulesGroup:SetPoint("TOPLEFT", controls.reloadFeaturesBtn, "BOTTOMLEFT", -14, -8)
        else
            controls.rulesGroup:SetPoint("TOPLEFT", controls.lastFeatureRow, "BOTTOMLEFT", -14, -8)
        end
    end

    for _, gate in pairs(self.ui.tabFeatureGates) do
        local fKey   = gate.spec.key
        local fLabel = gate.spec.label or fKey
        local state, _, _, active = ns.GetFeatureState(fKey)
        gate.state = state

        if gate.activeRoot then
            gate.activeRoot:SetShown(active)
        else
            if gate.leftCard then gate.leftCard:SetShown(active) end
            if gate.rightCard then gate.rightCard:SetShown(active) end
        end
        gate.gateCard:SetShown(not active)

        if not active then
            if state == "PENDING_LOAD" then
                gate.descFS:SetText((gate.spec.description or "") ..
                    "\n\n" .. fLabel .. " is enabled and ready to load — reload your UI to initialize it.")
                gate.actionBtn:SetText("Reload UI (/reload)")
            elseif state == "PAUSED" then
                gate.descFS:SetText((gate.spec.description or "") ..
                    "\n\n" .. fLabel .. " is paused for this session. Reload your UI to completely unload it, or click below to resume.")
                gate.actionBtn:SetText("Resume " .. fLabel)
            else
                gate.descFS:SetText((gate.spec.description or "") ..
                    "\n\nThis feature is globally disabled and completely unloaded in memory to maximize compatibility.")
                gate.actionBtn:SetText("Enable " .. fLabel .. " & Reload UI")
            end
        end
    end

    for _, entry in ipairs(controls.unlockBtns) do
        local unlocked = UI.AreOverlaysUnlocked(entry.spec.keys)
        entry.btn:SetText(unlocked and entry.spec.lockText or entry.spec.unlockText)
        entry.btn:SetSelected(unlocked)
    end

    for k, cb in pairs(controls.checks) do
        cb:SetChecked(db[k])
    end

    if controls.checks.summaryBeeAnim then
        local meterEnabled = ns.IsFeatureEnabled("damageMeter")
        local meterActive  = ns.IsFeatureActive("damageMeter")
        if not meterEnabled then
            controls.checks.summaryBeeAnim:SetDisabled(true, "Enable Live Damage Meter under General -> Global Features to use this animation.")
        elseif not meterActive then
            controls.checks.summaryBeeAnim:SetDisabled(true, "Reload UI (/reload) to finish enabling Live Damage Meter.")
        else
            controls.checks.summaryBeeAnim:SetDisabled(false, nil)
        end
    end

    for k, dd in pairs(controls.dropdowns) do
        dd:SetValue(db[k])
    end

    for k, sl in pairs(controls.sliders) do
        if db[k] ~= nil then
            sl:SetValueSilent(db[k])
        end
    end

    for _, sw in pairs(controls.swatches) do
        sw:RefreshColor()
    end

    if controls.cdStatusNote and ns.CooldownFeed and ns.CooldownFeed.GetSourceSummary then
        controls.cdStatusNote:SetText(ns.CooldownFeed:GetSourceSummary())
    end
end

function OptionsWindow:Toggle()
    UI.CloseAllPopupMenus()
    local f = self:BuildWindow()
    if f:IsShown() then
        f:Hide()
    else
        self:ApplyTheme()
        self:Refresh()
        f:Show()
    end
end

function OptionsWindow:UpdateMinimapButton()
    if ns.MinimapButton then
        ns.MinimapButton:UpdateVisibility()
    end
end

function OptionsWindow:Bootstrap()
    if self.rt.registeredCanvas then return end
    self.rt.registeredCanvas = true

    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local selfWin = self
        local panel   = CreateFrame("Frame")
        local th      = ns.GetTheme()

        local panelIcon = panel:CreateTexture(nil, "ARTWORK")
        panelIcon:SetTexture(COMBEE_ICON_128)
        panelIcon:SetSize(28, 28)
        panelIcon:SetPoint("TOPLEFT", 16, -12)

        local header = MakeText(panel, 16, th.text, "LEFT", true)
        header:SetPoint("LEFT", panelIcon, "RIGHT", 8, 0)

        local desc = MakeText(panel, 12, th.dim, "LEFT", false)
        desc:SetPoint("TOPLEFT", panelIcon, "BOTTOMLEFT", 0, -8)
        desc:SetText("Scrolling combat numbers, proc alerts, live damage meter, post-combat summaries & timeline viewer.")

        self:RegisterThemed(function(cur)
            header:SetTextColor(cur.text[1], cur.text[2], cur.text[3], 1)
            header:SetText(cur.accentHex .. "Combee|r")
            desc:SetTextColor(cur.dim[1], cur.dim[2], cur.dim[3], 1)
        end)

        local openBtn = self:MakeButton(panel, 180, 28, "Open Options (/combee)", function()
            selfWin:Toggle()
        end)
        openBtn:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -16)

        local ok, category = pcall(Settings.RegisterCanvasLayoutCategory, panel, "Combee")
        if ok and category then
            pcall(Settings.RegisterAddOnCategory, category)
        end
    end
end

OptionsWindow.OnLogin = OptionsWindow.Bootstrap

local Options = OptionsWindow:New()
ns.Options = Options
