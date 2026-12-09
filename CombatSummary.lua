local ADDON, ns = ...

local CombatSummary = {}
ns.CombatSummary = CombatSummary

local FormatNumber = ns.FormatNumber
local ApplyShadow = ns.ApplyShadow

local SUMMARY_MAX_ROWS   = 12
local SUMMARY_MAX_PROCS  = 6
local SUMMARY_MAX_BUFFS  = 6
local BUFF_SUMMARY_COLOR = ns.BUFF_COLOR

local sumAnchor
local overlay
local summaryFrame
local summaryBg
local summaryEdges
local summaryHeader
local summaryRows = {}
local summaryProcHeader
local summaryProcRows = {}
local summaryBuffHeader
local summaryBuffRows = {}
local summaryClickBtn
local summaryHintFS
local summaryVisible = false
local summaryUpdating = false
local summaryHoldElapsed = 0
local summaryContentHeight = 0
local lastSummaryArgs = nil
local pendingSummaryPassthrough = false

local function ApplySummaryRightClickPassthrough()
    if not summaryClickBtn or not summaryClickBtn.SetPassThroughButtons then return end
    if InCombatLockdown and InCombatLockdown() then
        pendingSummaryPassthrough = true
        return
    end
    pendingSummaryPassthrough = false
    pcall(summaryClickBtn.SetPassThroughButtons, summaryClickBtn, "RightButton")
end

local function IsTimelineClickable()
    return (ns.db == nil or ns.db.summaryClickTimeline ~= false)
        and ns.IsServiceActive("timeline")
        and not (overlay and overlay:IsUnlocked())
end

local function GetSummaryOpacity()
    return ns.Clamp((ns.db and ns.db.summaryOpacity) or 1.0, 0.15, 1.0)
end

local function CreateSummaryRow(parent)
    local sr = CreateFrame("Frame", nil, parent)
    sr:SetHeight(18)
    sr:EnableMouse(false)
    sr:Hide()

    sr.bar = sr:CreateTexture(nil, "BACKGROUND")
    sr.bar:SetPoint("TOPLEFT", sr, "TOPLEFT", 0, 0)
    sr.bar:SetPoint("BOTTOMLEFT", sr, "BOTTOMLEFT", 0, 0)
    sr.bar:SetWidth(1)

    sr.icon = sr:CreateTexture(nil, "ARTWORK")
    sr.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    sr.icon:SetPoint("LEFT", sr, "LEFT", 2, 0)

    sr.nameFS = sr:CreateFontString(nil, "OVERLAY")
    sr.nameFS:SetFont(ns.GetFontPath(), 12, ns.GetOutlineFlag())
    sr.nameFS:SetJustifyH("LEFT")
    sr.nameFS:SetWordWrap(false)

    sr.valFS = sr:CreateFontString(nil, "OVERLAY")
    sr.valFS:SetFont(ns.GetFontPath(), 12, ns.GetOutlineFlag())
    sr.valFS:SetJustifyH("RIGHT")
    sr.valFS:SetWordWrap(false)
    sr.valFS:SetPoint("RIGHT", sr, "RIGHT", -2, 0)

    sr.nameFS:SetPoint("LEFT", sr.icon, "RIGHT", 5, 0)
    sr.nameFS:SetPoint("RIGHT", sr.valFS, "LEFT", -6, 0)

    return sr
end

local function CreateSummaryHeader(parent, size)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    fs:SetFont(ns.GetFontPath(), size, ns.GetOutlineFlag())
    fs:SetJustifyH("LEFT")
    fs:Hide()
    return fs
end

local function StopSummaryUpdatingIfIdle()
    if summaryUpdating and not summaryVisible and sumAnchor then
        summaryUpdating = false
        sumAnchor:SetScript("OnUpdate", nil)
    end
end

function CombatSummary:Hide()
    summaryVisible = false
    summaryHoldElapsed = 0
    summaryContentHeight = 0
    lastSummaryArgs = nil
    if summaryClickBtn then summaryClickBtn:Hide() end
    if summaryHintFS then summaryHintFS:Hide() end
    if summaryFrame then
        summaryFrame:Hide()
        summaryFrame:SetAlpha(1)
    end
    StopSummaryUpdatingIfIdle()
end

local function IsCursorHoveringSummary()
    if not summaryVisible or not summaryFrame or not summaryFrame:IsShown() then return false end
    if overlay and overlay:IsUnlocked() then return false end
    if IsMouselooking and IsMouselooking() then return false end

    local left = summaryFrame:GetLeft()
    local right = summaryFrame:GetRight()
    local top = summaryFrame:GetTop()
    local bottom = summaryFrame:GetBottom()
    if not left or not right or not top or not bottom then return false end

    local h = math.max(summaryContentHeight or 40, 40)
    if h > (top - bottom) then
        bottom = top - h
    end

    local scale = summaryFrame:GetEffectiveScale()
    if not scale or scale <= 0 then scale = 1 end
    local cx, cy = GetCursorPosition()
    cx = cx / scale
    cy = cy / scale

    return cx >= left and cx <= right and cy >= bottom and cy <= top
end

local function OnSummaryUpdate(_, dt)
    if not summaryVisible or not summaryFrame or not summaryFrame:IsShown() then
        StopSummaryUpdatingIfIdle()
        return
    end

    local db = ns.db
    local rawHold = (db and db.summaryHoldTime) or 8.0
    local noTimeout = (rawHold <= 0) or (rawHold >= ns.SUMMARY_NO_TIMEOUT)
    local hold = math.max(2.0, rawHold)
    local fade = 0.80
    local baseAlpha = GetSummaryOpacity()
    local canClickTL = IsTimelineClickable()
    local hovering = IsCursorHoveringSummary()

    if hovering then
        if not noTimeout and summaryHoldElapsed > math.max(0.15, hold - 1.5) then
            summaryHoldElapsed = math.max(0.15, hold - 1.5)
        end
        summaryFrame:SetAlpha(baseAlpha)
        if summaryHintFS then summaryHintFS:SetShown(canClickTL) end
    else
        if summaryHintFS then summaryHintFS:Hide() end
        summaryHoldElapsed = summaryHoldElapsed + dt
        if summaryHoldElapsed < 0.15 then
            summaryFrame:SetAlpha((summaryHoldElapsed / 0.15) * baseAlpha)
        elseif noTimeout then
            summaryFrame:SetAlpha(baseAlpha)
        elseif summaryHoldElapsed > (hold + fade) then
            CombatSummary:Hide()
        elseif summaryHoldElapsed > hold then
            summaryFrame:SetAlpha(math.max(0, 1 - ((summaryHoldElapsed - hold) / fade)) * baseAlpha)
        else
            summaryFrame:SetAlpha(baseAlpha)
        end
    end
end

local function EnsureSummaryUpdating()
    if not summaryUpdating and sumAnchor and summaryVisible then
        summaryUpdating = true
        sumAnchor:SetScript("OnUpdate", OnSummaryUpdate)
    end
end

local function RenderSummarySection(headerFS, rowPool, maxPool, maxShown, items, y, padX, opts)
    if not items or #items == 0 or maxShown <= 0 then
        headerFS:Hide()
        for i = 1, maxPool do
            rowPool[i]:Hide()
        end
        return y
    end

    headerFS:ClearAllPoints()
    headerFS:SetPoint("TOPLEFT", summaryFrame, "TOPLEFT", padX, y)
    headerFS:SetPoint("TOPRIGHT", summaryFrame, "TOPRIGHT", -padX, y)
    headerFS:SetFont(opts.fontPath, opts.headerSize, opts.outlineFlag)
    ApplyShadow(headerFS, opts.shadow)
    headerFS:SetTextColor(opts.headerColor[1], opts.headerColor[2], opts.headerColor[3], 0.95)
    headerFS:SetText(opts.headerText)
    headerFS:Show()

    y = y - (opts.headerSize + 7)
    local count = math.min(#items, math.min(maxPool, maxShown))

    for i = 1, maxPool do
        local sr = rowPool[i]
        if i <= count then
            local entry = items[i]
            local col, valStr, frac = opts.describeEntry(entry)

            sr:ClearAllPoints()
            sr:SetPoint("TOPLEFT", summaryFrame, "TOPLEFT", padX, y)
            sr:SetPoint("TOPRIGHT", summaryFrame, "TOPRIGHT", -padX, y)
            sr:SetHeight(opts.rowH)

            sr.bar:SetWidth(math.max(2, math.floor(opts.totalW * frac + 0.5)))
            sr.bar:SetColorTexture(col[1], col[2], col[3], opts.barAlpha or 0.16)

            sr.icon:SetSize(opts.iconSize, opts.iconSize)
            if not ns.IsSecret(entry.icon) and entry.icon ~= nil then
                sr.icon:SetTexture(entry.icon)
                sr.icon:Show()
                sr.nameFS:ClearAllPoints()
                sr.nameFS:SetPoint("LEFT", sr.icon, "RIGHT", 5, 0)
                sr.nameFS:SetPoint("RIGHT", sr.valFS, "LEFT", -6, 0)
            else
                sr.icon:Hide()
                sr.nameFS:ClearAllPoints()
                sr.nameFS:SetPoint("LEFT", sr, "LEFT", 2, 0)
                sr.nameFS:SetPoint("RIGHT", sr.valFS, "LEFT", -6, 0)
            end

            sr.nameFS:SetFont(opts.fontPath, opts.rowFontSize, opts.outlineFlag)
            sr.valFS:SetFont(opts.fontPath, opts.rowFontSize, opts.outlineFlag)
            ApplyShadow(sr.nameFS, opts.shadow)
            ApplyShadow(sr.valFS, opts.shadow)

            sr.nameFS:SetTextColor(0.92, 0.94, 0.96, 0.95)
            sr.nameFS:SetText(entry.name or opts.defaultName)

            sr.valFS:SetTextColor(col[1], col[2], col[3], 1)
            sr.valFS:SetText(valStr)

            sr:Show()
            y = y - (opts.rowH + 2)
        else
            sr:Hide()
        end
    end

    return y
end

local function PaintSummaryBackdrop()
    if not summaryFrame or not summaryBg or not summaryEdges or not ns.db then return end
    local th = ns.GetTheme()
    local bgAlpha = ns.Clamp(ns.db.summaryBgAlpha or 0, 0, 0.96)
    summaryBg:SetColorTexture(th.bg[1], th.bg[2], th.bg[3], bgAlpha)
    ns.UI.SetEdgesColor(summaryEdges, th.line, bgAlpha > 0.05 and math.min(0.95, bgAlpha + 0.15) or 0)
end

local function RenderSummaryContents(entries, grandTotal, procEntries, buffEntries)
    local db = ns.db
    local th = ns.GetTheme()
    local fontPath = ns.GetFontPath()
    local outlineFlag = ns.GetOutlineFlag()
    local rowFontSize = ns.Clamp(db.summaryFontSize or 13, 10, 18)
    local headerSize = math.max(11, rowFontSize)
    local rowH = rowFontSize + 6
    local iconSize = math.max(12, rowFontSize + 1)
    local hasCardBg = (db.summaryBgAlpha or 0) > 0.05
    local padX = hasCardBg and 8 or 0
    local padTop = hasCardBg and -8 or 0
    local outerW = math.max(160, sumAnchor:GetWidth())
    local innerW = math.max(120, outerW - padX * 2)
    local maxAbilities = ns.Clamp(db.summaryMaxAbilities or 8, 3, SUMMARY_MAX_ROWS)

    local hasDmg = type(entries) == "table" and #entries > 0 and grandTotal and grandTotal > 0
    local hasProcs = (db.summaryShowProcs ~= false) and type(procEntries) == "table" and #procEntries > 0
    local hasBuffs = db.showBuffImpact and (db.summaryShowBuffs ~= false) and type(buffEntries) == "table" and #buffEntries > 0

    PaintSummaryBackdrop()

    local y = padTop
    local sharedOpts = {
        fontPath = fontPath,
        outlineFlag = outlineFlag,
        shadow = db.shadow,
        rowFontSize = rowFontSize,
        headerSize = headerSize,
        rowH = rowH,
        iconSize = iconSize,
        totalW = innerW,
    }

    if hasDmg then
        local topVal = math.max(1, entries[1].total or grandTotal)
        sharedOpts.headerColor = th.accent
        sharedOpts.headerText = "Combat  |cffffffff" .. FormatNumber(grandTotal) .. "|r"
        sharedOpts.defaultName = "Attack"
        sharedOpts.barAlpha = 0.17
        sharedOpts.describeEntry = function(e)
            local pct = math.floor((e.total / grandTotal) * 100 + 0.5)
            local frac = ns.Clamp(e.total / topVal, 0.04, 1)
            local col = (db.colorBySchool and e.school and e.school > 1) and ns.GetSchoolColor(e.school) or db.colors.damage
            return col, string.format("%s |cff9aa3ad%d%%|r", FormatNumber(e.total), pct), frac
        end
        y = RenderSummarySection(summaryHeader, summaryRows, SUMMARY_MAX_ROWS, maxAbilities, entries, y, padX, sharedOpts)
    else
        RenderSummarySection(summaryHeader, summaryRows, SUMMARY_MAX_ROWS, 0, nil, y, padX, sharedOpts)
    end

    if hasProcs then
        if hasDmg then y = y - 7 end
        local procCol = (db.colors and db.colors.proc) or ns.DEFAULTS.colors.proc
        local totalProcs = 0
        for _, pe in ipairs(procEntries) do
            totalProcs = totalProcs + (pe.count or 0)
        end
        local topCount = math.max(1, procEntries[1].count or 1)
        sharedOpts.headerColor = procCol
        sharedOpts.headerText = "Procs  |cffffffff" .. tostring(totalProcs) .. "|r"
        sharedOpts.defaultName = "Proc"
        sharedOpts.barAlpha = 0.16
        sharedOpts.describeEntry = function(pe)
            local c = pe.count or 1
            return procCol, "x" .. tostring(c), ns.Clamp(c / topCount, 0.08, 1)
        end
        y = RenderSummarySection(summaryProcHeader, summaryProcRows, SUMMARY_MAX_PROCS, SUMMARY_MAX_PROCS, procEntries, y, padX, sharedOpts)
    else
        RenderSummarySection(summaryProcHeader, summaryProcRows, SUMMARY_MAX_PROCS, 0, nil, y, padX, sharedOpts)
    end

    if hasBuffs then
        if hasDmg or hasProcs then y = y - 7 end
        local totalBuffDmg = 0
        for _, be in ipairs(buffEntries) do
            totalBuffDmg = totalBuffDmg + (be.total or 0)
        end
        local topBuff = math.max(1, buffEntries[1].total or 1)
        sharedOpts.headerColor = BUFF_SUMMARY_COLOR
        if grandTotal and grandTotal > 0 then
            local totalBuffPct = math.floor((totalBuffDmg / grandTotal) * 100 + 0.5)
            sharedOpts.headerText = string.format("Buffs (est.)  |cffffffff~%s|r |cff9aa3ad%d%%|r", FormatNumber(totalBuffDmg), totalBuffPct)
        else
            sharedOpts.headerText = "Buffs (est.)  |cffffffff~" .. FormatNumber(totalBuffDmg) .. "|r"
        end
        sharedOpts.defaultName = "Buff"
        sharedOpts.barAlpha = 0.15
        sharedOpts.describeEntry = function(be)
            local bt = be.total or 0
            local frac = ns.Clamp(math.max(1, bt) / topBuff, 0.08, 1)
            if grandTotal and grandTotal > 0 then
                local bPct = math.floor((bt / grandTotal) * 100 + 0.5)
                return BUFF_SUMMARY_COLOR, string.format("~%s |cff9aa3ad%d%%|r", FormatNumber(bt), bPct), frac
            end
            return BUFF_SUMMARY_COLOR, "~" .. FormatNumber(bt), frac
        end
        y = RenderSummarySection(summaryBuffHeader, summaryBuffRows, SUMMARY_MAX_BUFFS, SUMMARY_MAX_BUFFS, buffEntries, y, padX, sharedOpts)
    else
        RenderSummarySection(summaryBuffHeader, summaryBuffRows, SUMMARY_MAX_BUFFS, 0, nil, y, padX, sharedOpts)
    end

    if summaryHintFS then
        summaryHintFS:ClearAllPoints()
        summaryHintFS:SetPoint("TOPLEFT", summaryFrame, "TOPLEFT", padX + 2, y - 3)
        summaryHintFS:SetFont(fontPath, math.max(9, rowFontSize - 2), outlineFlag)
        summaryHintFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.90)
        ApplyShadow(summaryHintFS, db.shadow)
    end

    local padBottom = hasCardBg and 22 or 18
    summaryContentHeight = math.max(44, -y + padBottom)

    local cTop = sumAnchor and sumAnchor:GetTop()
    local liftY = 0
    if cTop and (cTop - summaryContentHeight) < 14 then
        liftY = math.min(360, 14 - (cTop - summaryContentHeight))
    end
    summaryFrame:ClearAllPoints()
    summaryFrame:SetPoint("TOPLEFT", sumAnchor, "TOPLEFT", 0, liftY)
    summaryFrame:SetPoint("TOPRIGHT", sumAnchor, "TOPRIGHT", 0, liftY)
    summaryFrame:SetHeight(summaryContentHeight)

    if summaryClickBtn then
        summaryClickBtn:SetHeight(summaryContentHeight)
        summaryClickBtn:SetShown(summaryVisible and IsTimelineClickable())
    end
end

function CombatSummary:Init()
    overlay = ns.UI.CreateMovableOverlay({
        key = "summary",
        featureKey = "combatSummary",
        frameName = "CombeeSummaryFrame",
        hasBg = false,
        guideLevelOffset = 10,
        guideText = "Combat Summary Popup\n|cffffd27aDrag to move  •  Right-click to lock|r",
        fillColor = { 0.46, 0.34, 0.10 },
        fillAlpha = 0.25,
        borderColor = { 1.00, 0.78, 0.30 },
        borderAlpha = 0.85,
        textColor = { 1.00, 0.93, 0.75, 0.96 },
        lockMsg = "Combat Summary popup locked.",
        dbKeys = { point = "summaryPoint", relPoint = "summaryRelPoint", x = "summaryX", y = "summaryY" },
        onUnlockChanged = function(unlocked)
            if unlocked then
                self:Hide()
            end
            self:ApplyLayout()
        end,
        onResetPosition = function() self:ApplyLayout() end,
    })
    sumAnchor = overlay.frame

    summaryFrame = CreateFrame("Frame", nil, sumAnchor)
    summaryFrame:SetPoint("TOPLEFT", sumAnchor, "TOPLEFT", 0, 0)
    summaryFrame:SetPoint("TOPRIGHT", sumAnchor, "TOPRIGHT", 0, 0)
    summaryFrame:SetHeight(160)
    summaryFrame:EnableMouse(false)
    summaryFrame:Hide()

    summaryBg = summaryFrame:CreateTexture(nil, "BACKGROUND", nil, -2)
    summaryBg:SetAllPoints()
    summaryEdges = ns.UI.Border(summaryFrame, ns.GetTheme().line, 0)

    summaryHeader = CreateSummaryHeader(summaryFrame, 12)
    for i = 1, SUMMARY_MAX_ROWS do
        summaryRows[i] = CreateSummaryRow(summaryFrame)
    end

    summaryProcHeader = CreateSummaryHeader(summaryFrame, 11)
    for i = 1, SUMMARY_MAX_PROCS do
        summaryProcRows[i] = CreateSummaryRow(summaryFrame)
    end

    summaryBuffHeader = CreateSummaryHeader(summaryFrame, 11)
    for i = 1, SUMMARY_MAX_BUFFS do
        summaryBuffRows[i] = CreateSummaryRow(summaryFrame)
    end

    summaryHintFS = summaryFrame:CreateFontString(nil, "OVERLAY")
    summaryHintFS:SetFont(ns.GetFontPath(), 10, ns.GetOutlineFlag())
    summaryHintFS:SetJustifyH("LEFT")
    summaryHintFS:SetText("Click for timeline")
    summaryHintFS:Hide()

    summaryClickBtn = CreateFrame("Button", nil, summaryFrame)
    summaryClickBtn:SetPoint("TOPLEFT", summaryFrame, "TOPLEFT", 0, 0)
    summaryClickBtn:SetPoint("TOPRIGHT", summaryFrame, "TOPRIGHT", 0, 0)
    summaryClickBtn:SetHeight(100)
    summaryClickBtn:RegisterForClicks("LeftButtonUp")
    ApplySummaryRightClickPassthrough()
    summaryClickBtn:SetScript("OnClick", function()
        if not IsTimelineClickable() then return end
        if ns.Timeline and ns.Timeline.Open then
            ns.Timeline:Open()
        end
    end)
    summaryClickBtn:Hide()

    self:ApplyLayout()
end

function CombatSummary:ApplyLayout()
    if not overlay or not ns.db then return end
    local db = ns.db

    overlay:ApplyPosition(db.summaryWidth or 228, 190)

    if ns.IsFeatureActive("combatSummary") then
        sumAnchor:Show()
    else
        sumAnchor:Hide()
    end

    PaintSummaryBackdrop()

    if summaryVisible and lastSummaryArgs then
        RenderSummaryContents(lastSummaryArgs[1], lastSummaryArgs[2], lastSummaryArgs[3], lastSummaryArgs[4])
        if summaryFrame and summaryHoldElapsed >= 0.15 then
            summaryFrame:SetAlpha(GetSummaryOpacity())
        end
    end
end

function CombatSummary:ResetPosition()
    if overlay then overlay:ResetPosition() end
end

function CombatSummary:SetUnlocked(unlocked)
    if overlay then overlay:SetUnlocked(unlocked) end
end

function CombatSummary:OnCombatStart()
    self:Hide()
end

function CombatSummary:OnCombatEnd()
    if pendingSummaryPassthrough then
        ApplySummaryRightClickPassthrough()
    end
end

function CombatSummary:Show(entries, grandTotal, procEntries, buffEntries)
    if ns.IsCombatActive() then return end
    if not sumAnchor or not summaryFrame or not ns.db or not ns.IsFeatureActive("combatSummary") then return end
    if overlay and overlay:IsUnlocked() then
        overlay:SetUnlocked(false)
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
    end

    local hasDmg = type(entries) == "table" and #entries > 0 and grandTotal and grandTotal > 0
    local hasProcs = (ns.db.summaryShowProcs ~= false) and type(procEntries) == "table" and #procEntries > 0
    local hasBuffs = ns.db.showBuffImpact and (ns.db.summaryShowBuffs ~= false) and type(buffEntries) == "table" and #buffEntries > 0
    if not hasDmg and not hasProcs and not hasBuffs then
        self:Hide()
        return
    end

    lastSummaryArgs = { entries, grandTotal, procEntries, buffEntries }
    summaryVisible = true
    summaryHoldElapsed = 0
    RenderSummaryContents(entries, grandTotal, procEntries, buffEntries)

    if summaryHintFS then summaryHintFS:Hide() end
    if summaryClickBtn then summaryClickBtn:SetShown(IsTimelineClickable()) end
    summaryFrame:SetAlpha(0.05 * GetSummaryOpacity())
    summaryFrame:Show()
    EnsureSummaryUpdating()
end

function CombatSummary:RunTestPreview()
    if not ns.IsFeatureActive("combatSummary") then return end
    if ns.IsCombatActive() then
        ns.Print("Summary preview disabled while in active combat.")
        return
    end

    local sample = ns.BuildSampleCombatPreview(true)
    self:Show(sample.summaryEntries, sample.previewTotal, sample.procEntries, sample.buffEntries)
end

function CombatSummary:SetFeatureActive(activeFlag)
    if not activeFlag then
        self:Hide()
        self:SetUnlocked(false)
    else
        self:ApplyLayout()
    end
end

ns.RegisterFeature({
    key = "combatSummary",
    order = 15,
    default = true,
    label = "Combat Summary Popup",
    summary = "Movable post-combat breakdown popup.",
    description = "Independently movable post-combat popup showing top abilities, procs, and estimated buff contributions.",
    optionTabs = { "SUMMARY" },
    modules = { "CombatSummary" },
    services = { "tracker", "buffImpact", "timeline" },
    onInit = function()
        if ns.CombatSummary and ns.CombatSummary.Init then
            ns.CombatSummary:Init()
        end
    end,
    onSetActive = function(activeFlag)
        if ns.CombatSummary and ns.CombatSummary.SetFeatureActive then
            ns.CombatSummary:SetFeatureActive(activeFlag)
        end
    end,
})
