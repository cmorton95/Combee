local ADDON, ns = ...

local Timeline = {}
ns.Timeline = Timeline

local UI = ns.UI
local Clamp = ns.Clamp
local FormatNumber = ns.FormatNumber
local HideTooltipIfOwned = UI.HideTooltipIfOwned

local VISIBLE_SECONDS = 10.0
local DEFAULT_GRAPH_SECONDS = 20.0
local LABEL_WIDTH = 196
local PLOT_WIDTH = 500
local GRAPH_AXIS_WIDTH = 56
local GRAPH_PLOT_WIDTH = 640
local PLOT_HEIGHT = 330
local RULER_HEIGHT = 22
local ROW_HEIGHT = 26
local HEADER_HEIGHT = 22
local GRAPH_PAD_BOTTOM = 12
local GRAPH_PAD_TOP = 14

local AUTO_ATTACK_NAMES = {
    ["Melee"]       = true,
    ["Main Hand"]   = true,
    ["Off Hand"]    = true,
    ["Auto Shot"]   = true,
    ["Shoot"]       = true,
    ["Throw"]       = true,
    ["Pet"]         = true,
    ["Pet: Attack"] = true,
}

local BUFF_COLOR     = ns.BUFF_COLOR
local BUFF_END_COLOR = { 1.00, 0.48, 0.22, 1.00 }

local PLOT_PALETTE_DARK = {
    grid      = { 0.18, 0.21, 0.27, 0.45 },
    grid5     = { 0.28, 0.33, 0.40, 0.65 },
    track     = { 0.24, 0.28, 0.34, 0.65 },
    trackEven = { 0.24, 0.44, 0.50, 0.72 },
    trackOdd  = { 0.28, 0.32, 0.39, 0.56 },
    hdrLblBg  = { 0.13, 0.16, 0.20, 0.90 },
    hdrPlotBg = { 0.11, 0.14, 0.18, 0.65 },
    rowEven   = { 0.14, 0.18, 0.24, 0.62 },
    rowOdd    = { 0.06, 0.08, 0.11, 0.55 },
}

local PLOT_PALETTE_BLIZZARD = {
    grid      = { 0.32, 0.26, 0.17, 0.42 },
    grid5     = { 0.52, 0.42, 0.22, 0.65 },
    track     = { 0.42, 0.34, 0.20, 0.55 },
    trackEven = { 0.62, 0.48, 0.24, 0.68 },
    trackOdd  = { 0.36, 0.31, 0.26, 0.54 },
    hdrLblBg  = { 0.18, 0.14, 0.09, 0.92 },
    hdrPlotBg = { 0.14, 0.11, 0.08, 0.70 },
    rowEven   = { 0.20, 0.15, 0.11, 0.58 },
    rowOdd    = { 0.07, 0.05, 0.04, 0.55 },
}

local function GetPlotPalette(th)
    return th.isBlizzard and PLOT_PALETTE_BLIZZARD or PLOT_PALETTE_DARK
end

local function GetCritColor()
    return (ns.db and ns.db.colors and ns.db.colors.crit) or ns.DEFAULTS.colors.crit
end

local function GetProcColor()
    return (ns.db and ns.db.colors and ns.db.colors.proc) or ns.DEFAULTS.colors.proc
end

local function GetMissColor()
    return (ns.db and ns.db.colors and ns.db.colors.miss) or ns.DEFAULTS.colors.miss
end

local ui = {}

local currentData = nil
local currentActorLabel = nil
local viewMode = "TRACKS" -- "TRACKS" or "DPS"
local graphVisibleSec = DEFAULT_GRAPH_SECONDS
local scrollSec = 0
local maxScrollSec = 0
local scrollY = 0
local maxScrollY = 0
local draggingPan = false
local dragStartX = 0
local dragStartSec = 0
local renderedGraphState = nil
local lastGraphHoverKey = nil

-- Active visual elements & pools
local builtTracks = {}
local builtGraph = nil
local pools = {
    gridLines = {},
    rulerLabels = {},
    labelRowFrames = {},
    plotRowFrames = {},
    dotButtons = {},
    buffBarButtons = {},
    yAxisTickLabels = {},
    hGridLines = {},
    graphAreaBars = {},
    graphCurveLines = {},
    graphActionNodes = {},
    dotCount = 0,
    barCount = 0,
    graphNodeCount = 0,
}

local SetHorizontalScroll
local ApplyViewLayout
local RenderViewport
local StopGraphHover
local StartGraphHover

local function GetActiveVisibleSeconds()
    if viewMode == "DPS" then
        local dur = math.max(1.0, (currentData and currentData.duration) or DEFAULT_GRAPH_SECONDS)
        return Clamp(graphVisibleSec, math.min(4.0, dur), dur)
    end
    return VISIBLE_SECONDS
end

local function GetInnerWidths()
    local pad = 1
    local lw = (viewMode == "DPS") and GRAPH_AXIS_WIDTH or LABEL_WIDTH
    local pw = (viewMode == "DPS") and GRAPH_PLOT_WIDTH or PLOT_WIDTH
    return (lw - pad * 2), (pw - pad * 2), pad, lw, pw
end

local function FormatAxisDPS(v)
    if v >= 10000 then
        return string.format("%.1fk", v / 1000.0)
    elseif v >= 1000 then
        local k = v / 1000.0
        if math.abs(k - math.floor(k + 0.5)) < 0.05 then
            return string.format("%dk", math.floor(k + 0.5))
        end
        return string.format("%.1fk", k)
    elseif v > 0 and v < 10 and math.abs(v - math.floor(v + 0.5)) > 0.05 then
        return string.format("%.1f", v)
    end
    return tostring(math.floor(v + 0.5))
end

local function ApproxNormalCDF(z)
    if z <= -8 then return 0 end
    if z >= 8 then return 1 end
    return 1.0 / (1.0 + math.exp(-1.702 * z))
end

local function EvaluateCurveAt(samples, sampleDt, dur, t)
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

local function BuildGraphData(data)
    if not data then return nil end
    local dur = math.max(1.0, data.duration or 1.0)
    local grandTotal = data.grandTotal or 0
    local avgDPS = grandTotal / dur

    local impulses = {}
    local rawEvents = {}
    local procTimesByName = {}

    for _, dt in ipairs(data.damageTracks or {}) do
        local name = dt.name or "Attack"
        local meta = ns.GetSpellTimelineMeta and ns.GetSpellTimelineMeta(name) or nil
        local isAuto = AUTO_ATTACK_NAMES[name] == true
        local isPassiveOrPureDot = (meta and (meta.isPassive or (meta.isDot and not meta.hasDirectHit))) == true

        for _, hit in ipairs(dt.hits or {}) do
            local t = Clamp(ns.SafeNumber(hit.t) or 0, 0, dur)
            local dmg = ns.SafeNumber(hit.damage) or 0
            local isMiss = (hit.isMiss == true)
            local isCrit = (not isMiss) and (hit.isCrit == true)
            local isEst = (hit.isEstimated == true)

            if not isMiss and dmg > 0 then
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
                t = t,
                kind = isMiss and "miss" or "damage",
                name = name,
                icon = dt.icon,
                school = dt.school or 1,
                damage = dmg,
                rawAmount = hit.rawAmount,
                isCrit = isCrit,
                isMiss = isMiss,
                missType = hit.missType,
                isEstimated = isEst,
                isRoutine = isRoutine,
                targetType = hit.targetType,
                priority = prio,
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
                t = t,
                kind = "proc",
                name = pName,
                icon = pt.icon,
                count = pt.count or 1,
                damage = 0,
                isRoutine = false,
                priority = 4.7,
            }
        end
    end

    for _, bt in ipairs(data.buffTracks or {}) do
        local bName = bt.name or "Buff"
        local pList = procTimesByName[bName]
        for _, iv in ipairs(bt.intervals or {}) do
            local s = ns.SafeNumber(iv.start) or 0
            local e = ns.SafeNumber(iv.stop) or dur
            -- Plot mid-fight cooldown/buff activations (skip standing pre-combat buffs at t <= 0.08s)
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
                    rawEvents[#rawEvents + 1] = {
                        t = Clamp(s, 0, dur),
                        kind = "buff",
                        name = bName,
                        icon = bt.icon,
                        buffDur = math.max(0, e - s),
                        estTotal = bt.estTotal,
                        damage = 0,
                        isRoutine = false,
                        priority = 4.5,
                    }
                end
            end
        end
    end

    table.sort(impulses, function(a, b) return a.t < b.t end)

    -- Sample continuous smoothed rolling DPS curve across [0, dur]
    local targetStep = Clamp(dur / 220.0, 0.10, 0.50)
    local nSteps = math.max(12, math.ceil(dur / targetStep))
    local sampleDt = dur / nSteps
    local samples = {}

    if data.untrackedGroup or #impulses == 0 then
        local flat = (grandTotal > 0) and avgDPS or 0
        for k = 0, nSteps do
            samples[k + 1] = { t = k * sampleDt, dps = flat, cumDPS = flat }
        end
    else
        local sigma = Clamp(dur * 0.08, 0.75, 1.35)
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
                t = tk,
                dps = sumK / math.max(0.50, mass),
                cumDPS = (tk > 0.05 or cumDmg > 0) and (cumDmg / denomT) or 0,
            }
        end

        -- Normalize integral so curve area matches exact total fight damage
        local area = 0
        for k = 1, nSteps do
            area = area + 0.5 * (samples[k].dps + samples[k + 1].dps) * sampleDt
        end
        local refTotal = (grandTotal > 0) and grandTotal or cumDmg
        if area > 0.01 and refTotal > 0 then
            local scale = refTotal / area
            for k = 1, #samples do
                samples[k].dps = samples[k].dps * scale
            end
        end
    end

    -- Micro-cluster exact-same-instant events (<= 0.05s) so AoE multi-hits & same-frame procs don't stack un-hoverably
    table.sort(rawEvents, function(a, b)
        if math.abs(a.t - b.t) > 0.0005 then
            return a.t < b.t
        end
        return (a.priority or 0) > (b.priority or 0)
    end)

    local actions = {}
    local cur = nil
    for i = 1, #rawEvents do
        local ev = rawEvents[i]
        if not cur or (ev.t - cur.anchorT) > 0.05 then
            cur = {
                anchorT = ev.t,
                t = ev.t,
                kind = ev.kind,
                name = ev.name,
                icon = ev.icon,
                school = ev.school or 1,
                damage = ev.damage or 0,
                rawAmount = ev.rawAmount,
                hitCount = 1,
                isCrit = ev.isCrit == true,
                isMiss = ev.isMiss == true,
                missType = ev.missType,
                isEstimated = ev.isEstimated == true,
                isRoutine = ev.isRoutine == true,
                targetType = ev.targetType,
                count = ev.count,
                buffDur = ev.buffDur,
                estTotal = ev.estTotal,
                priority = ev.priority or 1,
                extras = nil,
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
            else
                if (ev.priority or 0) > cur.priority then
                    local demoted = {
                        kind = cur.kind,
                        name = cur.name,
                        icon = cur.icon,
                        damage = cur.damage,
                        hitCount = cur.hitCount,
                        isCrit = cur.isCrit,
                        isMiss = cur.isMiss,
                        missType = cur.missType,
                    }
                    cur.extras = cur.extras or {}
                    cur.extras[#cur.extras + 1] = demoted

                    cur.t = ev.t
                    cur.kind = ev.kind
                    cur.name = ev.name
                    cur.icon = ev.icon
                    cur.school = ev.school or 1
                    cur.damage = ev.damage or 0
                    cur.rawAmount = ev.rawAmount
                    cur.hitCount = 1
                    cur.isCrit = ev.isCrit == true
                    cur.isMiss = ev.isMiss == true
                    cur.missType = ev.missType
                    cur.isEstimated = ev.isEstimated == true
                    cur.isRoutine = ev.isRoutine == true
                    cur.targetType = ev.targetType
                    cur.count = ev.count
                    cur.buffDur = ev.buffDur
                    cur.estTotal = ev.estTotal
                    cur.priority = ev.priority or 1
                else
                    cur.extras = cur.extras or {}
                    cur.extras[#cur.extras + 1] = {
                        kind = ev.kind,
                        name = ev.name,
                        icon = ev.icon,
                        damage = ev.damage,
                        hitCount = 1,
                        isCrit = ev.isCrit,
                        isMiss = ev.isMiss,
                        missType = ev.missType,
                    }
                end
            end
        end
    end

    for i = 1, #actions do
        local act = actions[i]
        act.dps, act.cumDPS = EvaluateCurveAt(samples, sampleDt, dur, act.t)
    end

    -- Compute nice rounded Y-axis scale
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
        duration = dur,
        avgDPS = avgDPS,
        peakDPS = peakDPS,
        yMax = yMax,
        yTicks = yTicks,
        samples = samples,
        sampleDt = sampleDt,
        actions = actions,
    }
end

local function OnPanUpdate()
    if not draggingPan then
        if ui.plotClip then ui.plotClip:SetScript("OnUpdate", nil) end
        return
    end
    if not IsMouseButtonDown or not IsMouseButtonDown("LeftButton") then
        draggingPan = false
        if ui.plotClip then ui.plotClip:SetScript("OnUpdate", nil) end
        return
    end
    local scale = ui.plotClip:GetEffectiveScale() or 1
    local cx = GetCursorPosition()
    local dx = (cx / scale) - dragStartX
    local _, innerPlotW = GetInnerWidths()
    local pxPerSec = innerPlotW / GetActiveVisibleSeconds()
    SetHorizontalScroll(dragStartSec - (dx / pxPerSec))
end

local function StartPanDrag()
    if maxScrollSec <= 0 or not ui.plotClip then return end
    draggingPan = true
    local scale = ui.plotClip:GetEffectiveScale() or 1
    local cx = GetCursorPosition()
    dragStartX = cx / scale
    dragStartSec = scrollSec
    ui.plotClip:SetScript("OnUpdate", OnPanUpdate)
end

local function StopPanDrag()
    draggingPan = false
    if ui.plotClip then
        ui.plotClip:SetScript("OnUpdate", nil)
    end
end

local function WirePlotMousePan(f)
    f:EnableMouse(true)
    f:SetScript("OnMouseDown", function(_, mouseBtn)
        if mouseBtn == "LeftButton" then StartPanDrag() end
    end)
    f:SetScript("OnMouseUp", StopPanDrag)
end

local function AcquireDot()
    pools.dotCount = pools.dotCount + 1
    local b = pools.dotButtons[pools.dotCount]
    if not b then
        b = CreateFrame("Frame", nil, ui.plotContent)
        b:SetFrameLevel(ui.plotContent:GetFrameLevel() + 5)
        WirePlotMousePan(b)

        b.halo = b:CreateTexture(nil, "BACKGROUND")
        b.halo:SetPoint("CENTER")
        if b.halo.SetSnapToPixelGrid then b.halo:SetSnapToPixelGrid(true) end
        if b.halo.SetTexelSnappingBias then b.halo:SetTexelSnappingBias(0) end

        b.dot = b:CreateTexture(nil, "ARTWORK")
        b.dot:SetPoint("CENTER")
        if b.dot.SetSnapToPixelGrid then b.dot:SetSnapToPixelGrid(true) end
        if b.dot.SetTexelSnappingBias then b.dot:SetTexelSnappingBias(0) end

        b:SetScript("OnEnter", function(self)
            if not GameTooltip or not self.tipTitle then return end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:ClearLines()
            GameTooltip:AddLine(self.tipTitle, 1, 1, 1)
            if self.tipLine1 then GameTooltip:AddLine(self.tipLine1, 0.85, 0.90, 0.95) end
            if ns.IsSecret(self.rawAmount) or self.rawAmount ~= nil then
                local ok = pcall(GameTooltip.AddDoubleLine, GameTooltip, "Hit Damage:", self.rawAmount, 0.85, 0.90, 0.95, 1, 0.96, 0.85)
                if not ok and self.tipFallbackDmg then
                    GameTooltip:AddLine(self.tipFallbackDmg, 0.85, 0.90, 0.95)
                end
            elseif self.tipFallbackDmg then
                GameTooltip:AddLine(self.tipFallbackDmg, 0.85, 0.90, 0.95)
            end
            if self.tipLine2 then GameTooltip:AddLine(self.tipLine2, 0.72, 0.78, 0.84) end
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function(self)
            HideTooltipIfOwned(self)
        end)

        pools.dotButtons[pools.dotCount] = b
    end
    return b
end

local function AcquireBuffBar()
    pools.barCount = pools.barCount + 1
    local b = pools.buffBarButtons[pools.barCount]
    if not b then
        b = CreateFrame("Frame", nil, ui.plotContent)
        b:SetFrameLevel(ui.plotContent:GetFrameLevel() + 3)
        WirePlotMousePan(b)

        b.fill = b:CreateTexture(nil, "BACKGROUND")
        b.fill:SetAllPoints()

        b.midLine = b:CreateTexture(nil, "ARTWORK")
        b.midLine:SetHeight(2)
        b.midLine:SetPoint("LEFT", b, "LEFT", 0, 0)
        b.midLine:SetPoint("RIGHT", b, "RIGHT", 0, 0)

        b.startCap = b:CreateTexture(nil, "OVERLAY")
        b.startCap:SetSize(2, 12)
        b.startCap:SetPoint("LEFT", b, "LEFT", 0, 0)

        b.endTick = b:CreateTexture(nil, "OVERLAY")
        b.endTick:SetSize(3, 14)
        b.endTick:SetPoint("RIGHT", b, "RIGHT", 1, 0)

        b.endNode = b:CreateTexture(nil, "OVERLAY")
        b.endNode:SetSize(7, 7)
        b.endNode:SetPoint("CENTER", b.endTick, "CENTER", 0, 0)

        b:SetScript("OnEnter", function(self)
            if not GameTooltip or not self.tipTitle then return end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:ClearLines()
            GameTooltip:AddLine(self.tipTitle, 1, 0.85, 0.40)
            if self.tipLine1 then GameTooltip:AddLine(self.tipLine1, 0.88, 0.92, 0.96) end
            if self.tipLine2 then GameTooltip:AddLine(self.tipLine2, 0.75, 0.80, 0.86) end
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function(self)
            HideTooltipIfOwned(self)
        end)

        pools.buffBarButtons[pools.barCount] = b
    end
    return b
end

local function AcquireGraphNode()
    pools.graphNodeCount = pools.graphNodeCount + 1
    local n = pools.graphActionNodes[pools.graphNodeCount]
    if not n then
        n = CreateFrame("Frame", nil, ui.graphCanvas)
        n:EnableMouse(false)

        n.halo = n:CreateTexture(nil, "BACKGROUND")
        n.halo:SetPoint("CENTER")

        n.border = n:CreateTexture(nil, "BORDER")
        n.border:SetPoint("CENTER")

        n.inner = n:CreateTexture(nil, "ARTWORK")
        n.inner:SetPoint("CENTER")

        n.icon = n:CreateTexture(nil, "OVERLAY")
        n.icon:SetPoint("CENTER")
        n.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

        pools.graphActionNodes[pools.graphNodeCount] = n
    end
    return n
end

local function PopulateActionTooltip(node)
    if not GameTooltip or not node or not node.tipTitle then return end
    GameTooltip:ClearLines()
    GameTooltip:AddLine(node.tipTitle, 1, 1, 1)
    if node.tipTimeLine then
        GameTooltip:AddLine(node.tipTimeLine, 0.85, 0.90, 0.95)
    end
    if node.tipDpsLine then
        GameTooltip:AddLine(node.tipDpsLine, 0.55, 0.92, 0.86)
    end
    if ns.IsSecret(node.rawAmount) or node.rawAmount ~= nil then
        local ok = pcall(GameTooltip.AddDoubleLine, GameTooltip, "Hit Damage:", node.rawAmount, 0.85, 0.90, 0.95, 1, 0.96, 0.85)
        if not ok and node.tipDetailLine then
            GameTooltip:AddLine(node.tipDetailLine, 0.85, 0.90, 0.95)
        end
    elseif node.tipDetailLine then
        GameTooltip:AddLine(node.tipDetailLine, 0.85, 0.90, 0.95)
    end
    if node.tipExtras then
        for i = 1, #node.tipExtras do
            GameTooltip:AddLine(node.tipExtras[i], 0.74, 0.80, 0.86)
        end
    end
    if node.tipTargetLine then
        GameTooltip:AddLine(node.tipTargetLine, 0.68, 0.74, 0.80)
    end
    GameTooltip:Show()
end

StopGraphHover = function()
    lastGraphHoverKey = nil
    if ui.graphHoverDriver then
        ui.graphHoverDriver:SetScript("OnUpdate", nil)
    end
    if ui.hoverVLine then
        ui.hoverVLine:Hide()
    end
    if ui.hoverAnchor then
        HideTooltipIfOwned(ui.hoverAnchor)
        ui.hoverAnchor:Hide()
    end
end

local function UpdateGraphHover(forceRefresh)
    if viewMode ~= "DPS" or not currentData or not builtGraph or not renderedGraphState or not ui.win or not ui.win:IsShown() or not ui.plotInnerClip then
        StopGraphHover()
        return
    end

    if draggingPan then
        lastGraphHoverKey = nil
        if ui.hoverVLine then ui.hoverVLine:Hide() end
        if ui.hoverAnchor then
            HideTooltipIfOwned(ui.hoverAnchor)
            ui.hoverAnchor:Hide()
        end
        return
    end

    local scale = ui.plotInnerClip:GetEffectiveScale() or 1
    local rawX, rawY = GetCursorPosition()
    local cx = (ns.SafeNumber(rawX) or 0) / scale
    local cy = (ns.SafeNumber(rawY) or 0) / scale
    local left = ns.SafeNumber(ui.plotInnerClip:GetLeft())
    local bottom = ns.SafeNumber(ui.plotInnerClip:GetBottom())
    local width = ns.SafeNumber(ui.plotInnerClip:GetWidth())
    local height = ns.SafeNumber(ui.plotInnerClip:GetHeight())

    if not left or not bottom or not width or not height or width <= 0 or height <= 0 then
        StopGraphHover()
        return
    end
    if cx < left or cx > (left + width) or cy < bottom or cy > (bottom + height) then
        StopGraphHover()
        return
    end

    local localX = Clamp(cx - left, 0, width)
    local st = renderedGraphState
    local gd = builtGraph
    local th = ns.GetTheme()

    -- Snap horizontally to nearest visible action node within 11px regardless of cursor vertical position
    local bestIdx, bestDist = nil, 11.5
    local visActions = st.visActions
    for i = 1, #visActions do
        local d = math.abs(localX - visActions[i].x)
        if d <= bestDist then
            bestDist = d
            bestIdx = i
        end
    end

    if bestIdx then
        local v = visActions[bestIdx]
        local key = "A:" .. tostring(bestIdx)
        ui.hoverVLine:ClearAllPoints()
        ui.hoverVLine:SetPoint("TOPLEFT", ui.graphCanvas, "TOPLEFT", v.x, 0)
        ui.hoverVLine:SetPoint("BOTTOMLEFT", ui.graphCanvas, "BOTTOMLEFT", v.x, 0)
        ui.hoverVLine:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.36)
        ui.hoverVLine:Show()

        local ringSz = (v.boxSize or 10) + 6
        ui.hoverAnchor:ClearAllPoints()
        ui.hoverAnchor:SetPoint("CENTER", ui.graphCanvas, "BOTTOMLEFT", v.x, v.y)
        ui.hoverAnchor:SetSize(ringSz, ringSz)
        ui.hoverAnchor.outer:SetSize(ringSz, ringSz)
        ui.hoverAnchor.outer:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.52)
        ui.hoverAnchor.inner:Hide()
        ui.hoverAnchor:Show()

        if forceRefresh or lastGraphHoverKey ~= key then
            lastGraphHoverKey = key
            if GameTooltip then
                GameTooltip:SetOwner(ui.hoverAnchor, "ANCHOR_TOP", 0, 6)
                PopulateActionTooltip(v.node)
            end
        end
        return
    end

    -- Open stretch of the DPS curve: scrub exact curve value at cursor X
    local hoverT = Clamp(st.viewStart + (localX / st.pxPerSec), 0, st.dur)
    local curveX = Clamp((hoverT - st.viewStart) * st.pxPerSec, 0, st.innerPlotW)
    local dps, cumDPS = EvaluateCurveAt(gd.samples, gd.sampleDt, st.dur, hoverT)
    local curveY = GRAPH_PAD_BOTTOM + Clamp(dps / st.yMax, 0, 1) * st.usableH

    ui.hoverVLine:ClearAllPoints()
    ui.hoverVLine:SetPoint("TOPLEFT", ui.graphCanvas, "TOPLEFT", curveX, 0)
    ui.hoverVLine:SetPoint("BOTTOMLEFT", ui.graphCanvas, "BOTTOMLEFT", curveX, 0)
    ui.hoverVLine:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.28)
    ui.hoverVLine:Show()

    ui.hoverAnchor:ClearAllPoints()
    ui.hoverAnchor:SetPoint("CENTER", ui.graphCanvas, "BOTTOMLEFT", curveX, curveY)
    ui.hoverAnchor:SetSize(12, 12)
    ui.hoverAnchor.outer:SetSize(9, 9)
    ui.hoverAnchor.outer:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.95)
    ui.hoverAnchor.inner:SetSize(3, 3)
    ui.hoverAnchor.inner:SetColorTexture(1, 1, 1, 1)
    ui.hoverAnchor.inner:Show()
    ui.hoverAnchor:Show()

    local bucket = math.floor(hoverT * 20 + 0.5)
    local key = "T:" .. tostring(bucket)
    if forceRefresh or lastGraphHoverKey ~= key then
        lastGraphHoverKey = key
        if GameTooltip then
            GameTooltip:SetOwner(ui.hoverAnchor, "ANCHOR_TOP", 0, 6)
            GameTooltip:ClearLines()
            local title = (currentActorLabel and currentActorLabel ~= "") and (currentActorLabel .. " — DPS") or "DPS Curve"
            GameTooltip:AddLine(title, 1, 1, 1)
            GameTooltip:AddLine(string.format("Time: %.2fs", hoverT), 0.85, 0.90, 0.95)
            GameTooltip:AddLine(string.format("DPS: %.1f   (Running Avg: %.1f)",
                ns.RoundTenth(dps), ns.RoundTenth(cumDPS)), 0.55, 0.92, 0.86)
            if gd.avgDPS and gd.avgDPS > 0 then
                GameTooltip:AddLine(string.format("Fight Average: %.1f DPS", ns.RoundTenth(gd.avgDPS)), 0.72, 0.78, 0.84)
            end
            GameTooltip:Show()
        end
    end
end

StartGraphHover = function(forceRefresh)
    if viewMode ~= "DPS" or not ui.graphHoverDriver or not ui.win or not ui.win:IsShown() then
        return
    end
    ui.graphHoverDriver:SetScript("OnUpdate", function()
        UpdateGraphHover(false)
    end)
    UpdateGraphHover(forceRefresh == true)
end

local function FormatExtraActionLine(ex, critHex, missHex, procHex)
    local iconTag = ""
    if not ns.IsSecret(ex.icon) and ex.icon ~= nil then
        local clean = ns.SafeNumber(ex.icon) or ns.SafeString(ex.icon)
        if clean and clean ~= "" then
            iconTag = string.format("|T%s:12:12:0:0:64:64:5:59:5:59|t ", tostring(clean))
        end
    end
    if ex.kind == "miss" then
        return string.format("Also: %s%s %s(%s)|r", iconTag, ex.name or "Attack", missHex, ex.missType or "Miss")
    elseif ex.kind == "proc" then
        return string.format("Also: %s%s %s(Proc)|r", iconTag, ex.name or "Proc", procHex)
    elseif ex.kind == "buff" then
        return string.format("Also: %s%s |cffffc74d(Buff)|r", iconTag, ex.name or "Buff")
    end
    local critTag = ex.isCrit and (" " .. critHex .. "(Crit)|r") or ""
    local cntTag = (ex.hitCount and ex.hitCount > 1) and string.format(" x%d", ex.hitCount) or ""
    local dmgTag = ((ex.damage or 0) > 0) and (" (~" .. (FormatNumber(ex.damage) or "0") .. ")") or ""
    return string.format("Also: %s%s%s%s%s", iconTag, ex.name or "Attack", cntTag, critTag, dmgTag)
end

local function UpdateViewToggleVisuals()
    if not ui.viewSwitch then return end
    local th = ns.GetTheme()
    local isGraph = (viewMode == "DPS")

    if th.isBlizzard then
        ns.PaintBlizzButtonSkin(ui.viewSwitch, "normal", false)
        ui.viewSwitch.bg:SetAlpha(0)
        UI.SetEdgesColor(ui.viewSwitch.edges, th.line, 0)
    else
        ns.PaintBlizzButtonSkin(ui.viewSwitch, "normal", false)
        ui.viewSwitch.bg:SetAlpha(1)
        ui.viewSwitch.bg:SetColorTexture(th.btn[1], th.btn[2], th.btn[3], 1)
        UI.SetEdgesColor(ui.viewSwitch.edges, isGraph and th.accent or th.line, isGraph and 0.85 or 1)
    end

    if isGraph then
        ui.switchTracksFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.90)
        ui.switchGraphFS:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
        ui.switchTrack.bg:SetColorTexture(th.accent[1] * 0.28, th.accent[2] * 0.28, th.accent[3] * 0.28, 0.95)
        UI.SetEdgesColor(ui.switchTrack.edges, th.accent, 0.75)
        ui.switchThumb:ClearAllPoints()
        ui.switchThumb:SetPoint("RIGHT", ui.switchTrack, "RIGHT", -2, 0)
        ui.switchThumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 1)
    else
        ui.switchTracksFS:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 1)
        ui.switchGraphFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.90)
        ui.switchTrack.bg:SetColorTexture(th.track[1], th.track[2], th.track[3], 1)
        UI.SetEdgesColor(ui.switchTrack.edges, th.line, 0.90)
        ui.switchThumb:ClearAllPoints()
        ui.switchThumb:SetPoint("LEFT", ui.switchTrack, "LEFT", 2, 0)
        ui.switchThumb:SetColorTexture(th.text[1], th.text[2], th.text[3], 0.92)
    end

    if ui.zoomFitBtn then
        if th.isBlizzard then
            ns.PaintBlizzButtonSkin(ui.zoomFitBtn, "normal", false)
            ui.zoomFitBtn.bg:SetAlpha(0)
            UI.SetEdgesColor(ui.zoomFitBtn.edges, th.line, 0)
        else
            ns.PaintBlizzButtonSkin(ui.zoomFitBtn, "normal", false)
            ui.zoomFitBtn.bg:SetAlpha(1)
            ui.zoomFitBtn.bg:SetColorTexture(th.btn[1], th.btn[2], th.btn[3], 1)
            UI.SetEdgesColor(ui.zoomFitBtn.edges, th.line, 1)
        end
        ui.zoomFitLbl:SetTextColor(th.btnText[1], th.btnText[2], th.btnText[3], 1)
    end
end

local function UpdateZoomFitButton()
    if not ui.zoomFitBtn then return end
    local dur = math.max(1.0, (currentData and currentData.duration) or 1.0)
    if viewMode == "DPS" and dur > 10.5 then
        local isFull = (GetActiveVisibleSeconds() >= (dur - 0.1))
        ui.zoomFitLbl:SetText(isFull and (dur > 20.5 and "20s" or "10s") or "Full")
        ui.zoomFitBtn:Show()
    else
        ui.zoomFitBtn:Hide()
    end
end

local function UpdateLegendText()
    if not ui.legendFS then return end
    if viewMode == "DPS" then
        if currentData and currentData.untrackedGroup then
            ui.legendFS:SetText("DPS Graph: fight average DPS line shown (per-hit group events skipped above threshold)")
            return
        end
        local th = ns.GetTheme()
        local critHex = ns.ColorToHex(GetCritColor())
        local missHex = ns.ColorToHex(GetMissColor())
        local procHex = ns.ColorToHex(GetProcColor())
        ui.legendFS:SetText(string.format(
            "%s━|r DPS   |cff9aa4b2─|r Avg   |cffffffff■|r Action   %s■|r Crit   %s□|r Miss   %s■|r Proc   •   Scroll: zoom • Drag / Shift+Scroll: pan",
            th.accentHex, critHex, missHex, procHex
        ))
        return
    end
    if currentData and currentData.untrackedGroup then
        ui.legendFS:SetText("Summary view: ability damage totals recorded by C_DamageMeter (per-hit group events skipped above threshold)")
        return
    end
    local procHex = ns.ColorToHex(GetProcColor())
    if currentData and currentData.limitedHits then
        ui.legendFS:SetText(string.format(
            "|cffffffff■|r Cast / Hit   |cff9aa4b2■|r ~Cadence   |cffffc74d▬|r Buff Duration |cffff7a38▮|r End   %s■|r Proc   •   Scroll: rows • Drag / Shift+Scroll: pan",
            procHex
        ))
        return
    end
    local critHex = ns.ColorToHex(GetCritColor())
    local missHex = ns.ColorToHex(GetMissColor())
    ui.legendFS:SetText(string.format(
        "|cffffffff■|r Hit   %s■|r Crit   %s□|r Miss   |cffffc74d▬|r Buff Duration |cffff7a38▮|r End   %s■|r Proc   •   Scroll: rows • Drag / Shift+Scroll: pan",
        critHex, missHex, procHex
    ))
end

local function ChooseTimeGridSteps(visSec)
    if visSec <= 16 then return 1, 5 end
    if visSec <= 35 then return 2, 10 end
    if visSec <= 75 then return 5, 15 end
    if visSec <= 160 then return 10, 30 end
    if visSec <= 320 then return 15, 60 end
    return 30, 60
end

local function RenderTimeGridAndRuler(viewStart, viewEnd, pxPerSec, innerPlotW, activePlotW, pad, th, pp)
    local tickStep, majorStep = ChooseTimeGridSteps(viewEnd - viewStart)
    local firstSec = math.floor(viewStart / tickStep) * tickStep
    local lastSec = math.ceil(viewEnd / tickStep) * tickStep
    local gIdx = 0

    for sec = firstSec, lastSec, tickStep do
        if sec >= 0 then
            local x = (sec - viewStart) * pxPerSec
            if x >= -2 and x <= innerPlotW + 2 then
                gIdx = gIdx + 1

                local gl = pools.gridLines[gIdx]
                if not gl then
                    gl = ui.plotInnerClip:CreateTexture(nil, "BACKGROUND")
                    gl:SetWidth(1)
                    pools.gridLines[gIdx] = gl
                end
                gl:ClearAllPoints()
                gl:SetPoint("TOPLEFT", ui.plotInnerClip, "TOPLEFT", x, 0)
                gl:SetPoint("BOTTOMLEFT", ui.plotInnerClip, "BOTTOMLEFT", x, 0)
                local isMajor = (sec % majorStep == 0)
                local gc = isMajor and pp.grid5 or pp.grid
                gl:SetColorTexture(gc[1], gc[2], gc[3], gc[4])
                gl:Show()

                local rl = pools.rulerLabels[gIdx]
                if not rl then
                    rl = UI.MakeText(ui.rulerClip, 10, th.dim, "CENTER", true)
                    pools.rulerLabels[gIdx] = rl
                end
                local rx = pad + x
                rl:ClearAllPoints()
                if rx < 16 then
                    rl:SetJustifyH("LEFT")
                    rl:SetPoint("BOTTOMLEFT", ui.rulerClip, "BOTTOMLEFT", math.max(3, rx), 4)
                elseif rx > (activePlotW - 16) then
                    rl:SetJustifyH("RIGHT")
                    rl:SetPoint("BOTTOMRIGHT", ui.rulerClip, "BOTTOMLEFT", math.min(activePlotW - 3, rx), 4)
                else
                    rl:SetJustifyH("CENTER")
                    rl:SetPoint("BOTTOM", ui.rulerClip, "BOTTOMLEFT", rx, 4)
                end
                rl:SetText(sec .. "s")
                local tc = isMajor and th.text or th.dim
                rl:SetTextColor(tc[1], tc[2], tc[3], 1)
                rl:Show()
            end
        end
    end

    for i = gIdx + 1, #pools.gridLines do
        pools.gridLines[i]:Hide()
    end
    for i = gIdx + 1, #pools.rulerLabels do
        pools.rulerLabels[i]:Hide()
    end
end

local function RenderGraphViewport(dur, innerLabelW, innerPlotW, pad, viewStart, viewEnd, pxPerSec, th, pp)
    if not builtGraph then
        builtGraph = BuildGraphData(currentData)
    end
    local gd = builtGraph
    if not gd then return end

    local innerPlotH = PLOT_HEIGHT - pad * 2
    local usableH = math.max(20, innerPlotH - GRAPH_PAD_BOTTOM - GRAPH_PAD_TOP)
    local yMax = math.max(1, gd.yMax or 100)

    local function DpsToY(dpsVal)
        return GRAPH_PAD_BOTTOM + Clamp((dpsVal or 0) / yMax, 0, 1) * usableH
    end

    -- 1. Left DPS Y-Axis labels & horizontal gridlines
    ui.yAxisHeaderFS:SetTextColor(th.accent[1], th.accent[2], th.accent[3], 0.95)
    local yTicks = gd.yTicks or { 0, yMax }
    local hUsed = 0
    for i = 1, #yTicks do
        local val = yTicks[i]
        local y = DpsToY(val)
        local hideTopLabel = (y > (innerPlotH - 18))
        hUsed = hUsed + 1

        local hg = pools.hGridLines[hUsed]
        if not hg then
            hg = ui.graphCanvas:CreateTexture(nil, "BACKGROUND", nil, 1)
            hg:SetHeight(1)
            pools.hGridLines[hUsed] = hg
        end
        hg:ClearAllPoints()
        hg:SetPoint("BOTTOMLEFT", ui.graphCanvas, "BOTTOMLEFT", 0, y)
        hg:SetPoint("BOTTOMRIGHT", ui.graphCanvas, "BOTTOMRIGHT", 0, y)
        local isZero = (val == 0)
        local gc = isZero and pp.grid5 or pp.grid
        hg:SetColorTexture(gc[1], gc[2], gc[3], gc[4])
        hg:Show()

        local yl = pools.yAxisTickLabels[hUsed]
        if not yl then
            yl = UI.MakeText(ui.yAxisFrame, 10, th.dim, "RIGHT", true)
            pools.yAxisTickLabels[hUsed] = yl
        end
        if hideTopLabel then
            yl:Hide()
        else
            yl:ClearAllPoints()
            yl:SetPoint("RIGHT", ui.yAxisFrame, "BOTTOMRIGHT", -5, y)
            yl:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.95)
            yl:SetText(FormatAxisDPS(val))
            yl:Show()
        end
    end
    for i = hUsed + 1, #pools.hGridLines do
        pools.hGridLines[i]:Hide()
    end
    for i = hUsed + 1, #pools.yAxisTickLabels do
        pools.yAxisTickLabels[i]:Hide()
    end

    -- 2. Fight Average DPS reference line
    if gd.avgDPS and gd.avgDPS > 0 then
        local avgY = DpsToY(gd.avgDPS)
        ui.avgDpsLine:ClearAllPoints()
        ui.avgDpsLine:SetPoint("BOTTOMLEFT", ui.graphCanvas, "BOTTOMLEFT", 0, avgY)
        ui.avgDpsLine:SetPoint("BOTTOMRIGHT", ui.graphCanvas, "BOTTOMRIGHT", 0, avgY)
        ui.avgDpsLine:SetColorTexture(th.dim[1], th.dim[2], th.dim[3], 0.42)
        ui.avgDpsLine:Show()

        ui.avgDpsLabelFS:ClearAllPoints()
        ui.avgDpsLabelFS:SetPoint("BOTTOMRIGHT", ui.avgDpsLine, "TOPRIGHT", -4, 2)
        ui.avgDpsLabelFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.85)
        ui.avgDpsLabelFS:SetText(string.format("Avg %.1f", ns.RoundTenth(gd.avgDPS)))
        ui.avgDpsLabelFS:Show()
    else
        ui.avgDpsLine:Hide()
        ui.avgDpsLabelFS:Hide()
    end

    -- 3. Soft translucent area fill under the visible DPS curve (chained edge-to-edge with zero overlap seams)
    local visSpan = math.max(0.1, viewEnd - viewStart)
    local maxPlotT = math.min(dur, viewEnd)
    local areaUsed = 0
    if maxPlotT > viewStart then
        local effScale = ui.graphCanvas:GetEffectiveScale() or 1
        local onePx = 1.0 / effScale
        local maxPlotX = Clamp(((maxPlotT - viewStart) / visSpan) * innerPlotW, 0, innerPlotW)
        local totalPhysPx = math.floor((maxPlotX / onePx) + 0.5)
        if totalPhysPx >= 1 then
            local nCols = Clamp(math.floor(totalPhysPx / 4), 1, 128)
            local prevBar = nil
            local prevPx = 0
            local fillAlpha = th.isBlizzard and 0.13 or 0.10

            for c = 1, nCols do
                local curPx = math.floor(((c * totalPhysPx) / nCols) + 0.5)
                if curPx > prevPx then
                    local xR = math.min(innerPlotW, curPx * onePx)
                    local xMid = ((prevPx + curPx) * 0.5) * onePx
                    local midT = Clamp(viewStart + (xMid / math.max(1, innerPlotW)) * visSpan, 0, dur)
                    local cDps = EvaluateCurveAt(gd.samples, gd.sampleDt, dur, midT)
                    local topY = math.max(GRAPH_PAD_BOTTOM + onePx, DpsToY(cDps))

                    areaUsed = areaUsed + 1
                    local bar = pools.graphAreaBars[areaUsed]
                    if not bar then
                        bar = ui.graphCanvas:CreateTexture(nil, "BACKGROUND", nil, 3)
                        if bar.SetTexelSnappingBias then
                            bar:SetTexelSnappingBias(0)
                        end
                        pools.graphAreaBars[areaUsed] = bar
                    end
                    bar:ClearAllPoints()
                    if prevBar then
                        bar:SetPoint("BOTTOMLEFT", prevBar, "BOTTOMRIGHT", 0, 0)
                    else
                        bar:SetPoint("BOTTOMLEFT", ui.graphCanvas, "BOTTOMLEFT", 0, GRAPH_PAD_BOTTOM)
                    end
                    bar:SetPoint("TOPRIGHT", ui.graphCanvas, "BOTTOMLEFT", xR, topY)
                    bar:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], fillAlpha)
                    bar:Show()

                    prevBar = bar
                    prevPx = curPx
                end
            end
        end
    end
    for i = areaUsed + 1, #pools.graphAreaBars do
        pools.graphAreaBars[i]:Hide()
    end

    -- 4. Continuous DPS curve line segments
    local lineUsed = 0
    if ui.graphCanvas.CreateLine and maxPlotT > viewStart and #gd.samples >= 2 then
        local samples = gd.samples
        local nS = #samples
        local sDt = gd.sampleDt
        local startIdx = (sDt > 0) and Clamp(math.floor(viewStart / sDt) + 1, 1, nS - 1) or 1
        local endIdx = (sDt > 0) and Clamp(math.ceil(maxPlotT / sDt) + 1, startIdx + 1, nS) or nS

        for idx = startIdx, endIdx - 1 do
            local p1 = samples[idx]
            local p2 = samples[idx + 1]
            if p2.t >= viewStart and p1.t <= viewEnd then
                local tA, dpsA = p1.t, p1.dps
                local tB, dpsB = p2.t, p2.dps
                local span = tB - tA
                if span > 0.0001 then
                    if tA < viewStart then
                        local f = (viewStart - tA) / span
                        dpsA = dpsA + (dpsB - dpsA) * f
                        tA = viewStart
                    end
                    if tB > maxPlotT then
                        local f = (maxPlotT - p1.t) / span
                        dpsB = p1.dps + (p2.dps - p1.dps) * f
                        tB = maxPlotT
                    end
                end
                if tB >= tA then
                    local x1 = Clamp((tA - viewStart) * pxPerSec, 0, innerPlotW)
                    local y1 = DpsToY(dpsA)
                    local x2 = Clamp((tB - viewStart) * pxPerSec, 0, innerPlotW)
                    local y2 = DpsToY(dpsB)

                    lineUsed = lineUsed + 1
                    local ln = pools.graphCurveLines[lineUsed]
                    if not ln then
                        ln = ui.graphCanvas:CreateLine(nil, "ARTWORK", nil, 2)
                        ln:SetThickness(2.4)
                        pools.graphCurveLines[lineUsed] = ln
                    end
                    ln:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.96)
                    ln:SetStartPoint("BOTTOMLEFT", ui.graphCanvas, x1, y1)
                    ln:SetEndPoint("BOTTOMLEFT", ui.graphCanvas, x2, y2)
                    ln:Show()
                end
            end
        end
    end
    for i = lineUsed + 1, #pools.graphCurveLines do
        pools.graphCurveLines[i]:Hide()
    end

    -- 5. Linear action markers plotted directly along the DPS line at (t, DPS(t))
    pools.graphNodeCount = 0
    local critCol = GetCritColor()
    local procCol = GetProcColor()
    local missCol = GetMissColor()
    local critHex = ns.ColorToHex(critCol)
    local procHex = ns.ColorToHex(procCol)
    local missHex = ns.ColorToHex(missCol)
    local defaultDmgCol = (ns.db and ns.db.colors and ns.db.colors.damage) or ns.DEFAULTS.colors.damage
    local isGroupLimited = (currentData.limitedHits == true)
    local showBuffEst = ns.db and ns.db.showBuffImpact == true
    local baseLevel = ui.graphCanvas:GetFrameLevel() + 5

    local visActions = {}
    for _, act in ipairs(gd.actions or {}) do
        if act.t >= (viewStart - 0.15) and act.t <= (viewEnd + 0.15) then
            visActions[#visActions + 1] = {
                act = act,
                x = (act.t - viewStart) * pxPerSec,
                y = DpsToY(act.dps),
            }
        end
    end

    -- Measure spacing to neighboring primary actions so icon badges compact cleanly when zoomed out
    local prevKeyX = -999
    for i = 1, #visActions do
        local v = visActions[i]
        local prevX = (i > 1) and visActions[i - 1].x or -999
        local nextX = (i < #visActions) and visActions[i + 1].x or (innerPlotW + 999)
        v.minGap = math.min(v.x - prevX, nextX - v.x)
        if not v.act.isRoutine then
            local nextKeyX = innerPlotW + 999
            for j = i + 1, #visActions do
                if not visActions[j].act.isRoutine then
                    nextKeyX = visActions[j].x
                    break
                end
            end
            v.keyGap = math.min(v.x - prevKeyX, nextKeyX - v.x)
            prevKeyX = v.x
        else
            v.keyGap = v.minGap
        end
    end

    for i = 1, #visActions do
        local v = visActions[i]
        local act = v.act
        local n = AcquireGraphNode()
        n:ClearAllPoints()
        n:SetPoint("CENTER", ui.graphCanvas, "BOTTOMLEFT", v.x, v.y)

        local borderCol = defaultDmgCol
        local levelBoost = 1
        if act.kind == "miss" then
            borderCol = missCol
            levelBoost = 4
        elseif act.kind == "proc" then
            borderCol = procCol
            levelBoost = 4
        elseif act.kind == "buff" then
            borderCol = BUFF_COLOR
            levelBoost = 3
        else
            borderCol = (ns.db and ns.db.colorBySchool and act.school and act.school > 1)
                and ns.GetSchoolColor(act.school) or defaultDmgCol
            if act.isCrit then
                borderCol = critCol
                levelBoost = 5
            elseif not act.isRoutine then
                levelBoost = 3
            end
        end
        n:SetFrameLevel(baseLevel + levelBoost)

        local hasIcon = (not ns.IsSecret(act.icon)) and (act.icon ~= nil)
        local showBadge
        if act.isRoutine then
            showBadge = hasIcon and (v.minGap >= 22)
        else
            showBadge = hasIcon and ((v.keyGap or v.minGap) >= 9 or act.isCrit)
        end

        if showBadge then
            local boxSize = act.isCrit and 18 or (act.isRoutine and 13 or 15)
            local iconSize = boxSize - 4
            v.boxSize = boxSize
            n:SetSize(boxSize + 6, boxSize + 6)

            if act.isCrit then
                n.halo:SetSize(boxSize + 5, boxSize + 5)
                n.halo:SetColorTexture(critCol[1], critCol[2], critCol[3], 0.34)
                n.halo:Show()
            elseif act.kind == "proc" then
                n.halo:SetSize(boxSize + 4, boxSize + 4)
                n.halo:SetColorTexture(procCol[1], procCol[2], procCol[3], 0.26)
                n.halo:Show()
            else
                n.halo:Hide()
            end

            n.border:SetSize(boxSize, boxSize)
            n.border:SetColorTexture(borderCol[1], borderCol[2], borderCol[3], act.isEstimated and 0.75 or 0.98)
            n.border:Show()

            n.inner:SetSize(boxSize - 2, boxSize - 2)
            n.inner:SetColorTexture(th.plotBg[1], th.plotBg[2], th.plotBg[3], 1)
            n.inner:Show()

            n.icon:SetSize(iconSize, iconSize)
            n.icon:SetTexture(act.icon)
            if n.icon.SetDesaturated then
                n.icon:SetDesaturated(act.kind == "miss")
            end
            if act.kind == "miss" then
                n.icon:SetVertexColor(0.76, 0.79, 0.84, 0.85)
            elseif act.isEstimated then
                n.icon:SetVertexColor(1, 1, 1, 0.78)
            else
                n.icon:SetVertexColor(1, 1, 1, 1)
            end
            n.icon:Show()
        else
            n.icon:Hide()
            if act.kind == "miss" then
                local sz = 8
                v.boxSize = sz + 2
                n:SetSize(14, 14)
                n.halo:Hide()
                n.border:SetSize(sz, sz)
                n.border:SetColorTexture(missCol[1], missCol[2], missCol[3], 0.95)
                n.border:Show()
                n.inner:SetSize(sz - 4, sz - 4)
                n.inner:SetColorTexture(th.plotBg[1], th.plotBg[2], th.plotBg[3], 1)
                n.inner:Show()
            else
                local sz = act.isCrit and 9 or (act.isRoutine and 6 or 8)
                v.boxSize = sz + 2
                n:SetSize(sz + 6, sz + 6)
                if act.isCrit or act.kind == "proc" then
                    n.halo:SetSize(sz + 4, sz + 4)
                    n.halo:SetColorTexture(borderCol[1], borderCol[2], borderCol[3], 0.32)
                    n.halo:Show()
                else
                    n.halo:Hide()
                end
                n.border:SetSize(sz, sz)
                n.border:SetColorTexture(borderCol[1], borderCol[2], borderCol[3], act.isEstimated and 0.65 or 0.98)
                n.border:Show()
                n.inner:Hide()
            end
        end

        local cntSuffix = (act.hitCount and act.hitCount > 1) and string.format(" x%d", act.hitCount) or ""
        n.rawAmount = nil
        n.tipDetailLine = nil
        n.tipTargetLine = act.targetType and ("Target Type: " .. act.targetType) or nil

        if act.kind == "miss" then
            local mLabel = act.missType or "Miss"
            n.tipTitle = act.name .. cntSuffix .. " " .. missHex .. "(" .. mLabel .. ")|r"
            n.tipTimeLine = string.format("Time: %.2fs", act.t)
            n.tipDetailLine = "Outcome: " .. mLabel .. " (0 damage)"
        elseif act.kind == "proc" then
            n.tipTitle = act.name .. " " .. procHex .. "(Proc)|r"
            n.tipTimeLine = string.format("Triggered at %.2fs", act.t)
            n.tipDetailLine = "Total in fight: x" .. tostring(act.count or 1)
        elseif act.kind == "buff" then
            n.tipTitle = act.name .. " |cffffc74d(Buff Activated)|r"
            n.tipTimeLine = string.format("Activated at %.2fs (%.1fs duration)", act.t, act.buffDur or 0)
            if showBuffEst and act.estTotal and act.estTotal > 0 then
                n.tipDetailLine = "Est. Fight Contribution: ~" .. (FormatNumber(act.estTotal) or "0")
            end
        else
            n.tipTitle = act.name .. cntSuffix .. (act.isCrit and (" " .. critHex .. "(Crit)|r") or "")
            if act.isEstimated then
                n.tipTimeLine = string.format("Time: ~%.1fs (est. cadence)", act.t)
                n.tipDetailLine = "Avg. Hit / Tick: ~" .. (FormatNumber(act.damage or 0) or "0")
            elseif isGroupLimited then
                n.tipTimeLine = string.format("Time: %.2fs (observed cast)", act.t)
                n.tipDetailLine = "Avg. Cast / Tick: ~" .. (FormatNumber(act.damage or 0) or "0")
            else
                n.tipTimeLine = string.format("Time: %.2fs", act.t)
                n.rawAmount = act.rawAmount
                local labelPrefix = (act.hitCount and act.hitCount > 1) and "Combined Damage: ~" or "Est. Hit: ~"
                n.tipDetailLine = labelPrefix .. (FormatNumber(act.damage or 0) or "0")
            end
        end

        n.tipDpsLine = string.format("DPS: %.1f   (Running Avg: %.1f)",
            ns.RoundTenth(act.dps or 0), ns.RoundTenth(act.cumDPS or 0))

        if act.extras and #act.extras > 0 then
            local lines = {}
            local cap = math.min(5, #act.extras)
            for k = 1, cap do
                lines[k] = FormatExtraActionLine(act.extras[k], critHex, missHex, procHex)
            end
            if #act.extras > cap then
                lines[#lines + 1] = string.format("... +%d more at %.2fs", #act.extras - cap, act.t)
            end
            n.tipExtras = lines
        else
            n.tipExtras = nil
        end

        v.node = n
        n:Show()
    end

    for i = pools.graphNodeCount + 1, #pools.graphActionNodes do
        pools.graphActionNodes[i]:Hide()
    end

    renderedGraphState = {
        visActions = visActions,
        viewStart = viewStart,
        pxPerSec = pxPerSec,
        innerPlotW = innerPlotW,
        innerPlotH = innerPlotH,
        usableH = usableH,
        yMax = yMax,
        dur = dur,
    }

    local isOver = ui.plotClip and ui.plotClip.IsMouseOver and ns.SafeBool(select(2, pcall(ui.plotClip.IsMouseOver, ui.plotClip)))
    if isOver then
        StartGraphHover(true)
    end
end

RenderViewport = function()
    if not currentData or not ui.win or not ui.win:IsShown() then return end

    local dur = math.max(1.0, currentData.duration or 1.0)
    local innerLabelW, innerPlotW, pad, _, activePlotW = GetInnerWidths()
    local visSec = GetActiveVisibleSeconds()
    local pxPerSec = innerPlotW / visSec
    local viewStart = scrollSec
    local viewEnd = scrollSec + visSec

    ui.rangeFS:SetText(string.format("%.1fs - %.1fs  /  %.1fs", viewStart, math.min(dur, viewEnd), dur))

    local th = ns.GetTheme()
    local pp = GetPlotPalette(th)

    RenderTimeGridAndRuler(viewStart, viewEnd, pxPerSec, innerPlotW, activePlotW, pad, th, pp)

    if viewMode == "DPS" then
        RenderGraphViewport(dur, innerLabelW, innerPlotW, pad, viewStart, viewEnd, pxPerSec, th, pp)
        return
    end

    ui.labelContent:ClearAllPoints()
    ui.labelContent:SetPoint("TOPLEFT", ui.labelInnerClip, "TOPLEFT", 0, scrollY)
    ui.plotContent:ClearAllPoints()
    ui.plotContent:SetPoint("TOPLEFT", ui.plotInnerClip, "TOPLEFT", 0, scrollY)

    local critCol = GetCritColor()
    local procCol = GetProcColor()
    local missCol = GetMissColor()
    local critHex = ns.ColorToHex(critCol)
    local procHex = ns.ColorToHex(procCol)
    local missHex = ns.ColorToHex(missCol)
    local isGroupLimited = (currentData.limitedHits == true)

    if ui.plotContent then
        UI.HideTooltipIfDescendant(ui.plotContent)
    end
    pools.dotCount = 0
    pools.barCount = 0
    local showBuffEst = ns.db and ns.db.showBuffImpact == true
    local defaultDmgCol = (ns.db and ns.db.colors and ns.db.colors.damage) or ns.DEFAULTS.colors.damage

    local effScale = (ui.plotContent and ui.plotContent:GetEffectiveScale()) or 1
    if effScale <= 0 then effScale = 1 end
    local px = 1 / effScale
    local function SnapPx(v)
        return math.floor((v / px) + 0.5) * px
    end
    local function LayoutSymmetricDot(b, dotSize, haloPad)
        local dSz = math.max(px * 2, SnapPx(dotSize))
        b.dot:ClearAllPoints()
        b.dot:SetPoint("CENTER", b, "CENTER", 0, 0)
        b.dot:SetSize(dSz, dSz)
        if haloPad and haloPad > 0 then
            local padPx = math.max(px, SnapPx(haloPad))
            b.halo:ClearAllPoints()
            b.halo:SetPoint("TOPLEFT", b.dot, "TOPLEFT", -padPx, padPx)
            b.halo:SetPoint("BOTTOMRIGHT", b.dot, "BOTTOMRIGHT", padPx, -padPx)
            b.halo:Show()
        else
            b.halo:Hide()
        end
    end

    for _, track in ipairs(builtTracks) do
        local centerY = SnapPx(track.y - (ROW_HEIGHT * 0.5))

        if track.kind == "damage" then
            local td = track.data
            local col = (ns.db and ns.db.colorBySchool and td.school and td.school > 1)
                and ns.GetSchoolColor(td.school) or defaultDmgCol

            for _, hit in ipairs(td.hits or {}) do
                if hit.t >= (viewStart - 0.15) and hit.t <= (viewEnd + 0.15) then
                    local x = SnapPx((hit.t - viewStart) * pxPerSec)
                    local b = AcquireDot()
                    b:ClearAllPoints()
                    b:SetPoint("CENTER", ui.plotContent, "TOPLEFT", x, centerY)

                    if hit.isMiss == true then
                        local hitSize = 8
                        b:SetSize(hitSize + 6, hitSize + 6)
                        local outerSz = math.max(px * 4, SnapPx(hitSize))
                        local borderPx = math.max(px, SnapPx(2))
                        b.halo:ClearAllPoints()
                        b.halo:SetPoint("CENTER", b, "CENTER", 0, 0)
                        b.halo:SetSize(outerSz, outerSz)
                        b.halo:SetColorTexture(missCol[1], missCol[2], missCol[3], 0.95)
                        b.halo:Show()
                        b.dot:ClearAllPoints()
                        b.dot:SetPoint("TOPLEFT", b.halo, "TOPLEFT", borderPx, -borderPx)
                        b.dot:SetPoint("BOTTOMRIGHT", b.halo, "BOTTOMRIGHT", -borderPx, borderPx)
                        b.dot:SetColorTexture(th.plotBg[1], th.plotBg[2], th.plotBg[3], 1)

                        local mLabel = hit.missType or "Miss"
                        b.tipTitle = td.name .. " " .. missHex .. "(" .. mLabel .. ")|r"
                        b.tipLine1 = string.format("Time: %.2fs", hit.t)
                        b.rawAmount = nil
                        b.tipFallbackDmg = "Outcome: " .. mLabel .. " (0 damage)"
                        b.tipLine2 = hit.targetType and ("Target Type: " .. hit.targetType) or nil
                    elseif hit.isEstimated == true then
                        local hitSize = 6
                        b:SetSize(hitSize + 6, hitSize + 6)
                        LayoutSymmetricDot(b, hitSize, 0)
                        b.dot:SetColorTexture(col[1], col[2], col[3], 0.62)

                        b.tipTitle = td.name
                        b.tipLine1 = string.format("Time: ~%.1fs (est. cadence)", hit.t)
                        b.rawAmount = nil
                        b.tipFallbackDmg = "Avg. Hit / Tick: ~" .. (FormatNumber(hit.damage or 0) or "0")
                        b.tipLine2 = "Estimated from swing/tick cadence (per-hit logs restricted for other players)"
                    else
                        local isCrit = hit.isCrit == true
                        local hitSize = isCrit and 10 or 7
                        b:SetSize(hitSize + 6, hitSize + 6)
                        if isCrit then
                            LayoutSymmetricDot(b, hitSize, 2)
                            b.halo:SetColorTexture(critCol[1], critCol[2], critCol[3], 0.35)
                            b.dot:SetColorTexture(critCol[1], critCol[2], critCol[3], 1)
                        else
                            LayoutSymmetricDot(b, hitSize, 0)
                            b.dot:SetColorTexture(col[1], col[2], col[3], 1)
                        end

                        b.tipTitle = td.name .. (isCrit and (" " .. critHex .. "(Crit)|r") or "")
                        b.rawAmount = hit.rawAmount
                        if isGroupLimited then
                            b.tipLine1 = string.format("Time: %.2fs (observed cast)", hit.t)
                            b.tipFallbackDmg = "Avg. Cast / Tick: ~" .. (FormatNumber(hit.damage or 0) or "0")
                        else
                            b.tipLine1 = string.format("Time: %.2fs", hit.t)
                            b.tipFallbackDmg = "Est. Hit: ~" .. (FormatNumber(hit.damage or 0) or "0")
                        end
                        b.tipLine2 = hit.targetType and ("Target Type: " .. hit.targetType) or nil
                    end
                    b:Show()
                end
            end

        elseif track.kind == "buff" then
            local bd = track.data
            for _, iv in ipairs(bd.intervals or {}) do
                local s = iv.start or 0
                local e = iv.stop or s
                if e >= viewStart and s <= viewEnd then
                    local clippedStart = math.max(s, viewStart)
                    local clippedEnd = math.min(e, viewEnd)
                    local x1 = (clippedStart - viewStart) * pxPerSec
                    local x2 = (clippedEnd - viewStart) * pxPerSec
                    local barW = math.max(4, x2 - x1)

                    local b = AcquireBuffBar()
                    b:SetSize(barW, 12)
                    b:ClearAllPoints()
                    b:SetPoint("LEFT", ui.plotContent, "TOPLEFT", x1, centerY)

                    b.fill:SetColorTexture(BUFF_COLOR[1], BUFF_COLOR[2], BUFF_COLOR[3], 0.24)
                    b.midLine:SetColorTexture(BUFF_COLOR[1], BUFF_COLOR[2], BUFF_COLOR[3], 0.85)

                    if s >= viewStart - 0.05 then
                        b.startCap:SetColorTexture(BUFF_COLOR[1], BUFF_COLOR[2], BUFF_COLOR[3], 0.95)
                        b.startCap:Show()
                    else
                        b.startCap:Hide()
                    end

                    if e <= viewEnd + 0.05 then
                        b.endTick:SetColorTexture(BUFF_END_COLOR[1], BUFF_END_COLOR[2], BUFF_END_COLOR[3], 1)
                        b.endNode:SetColorTexture(BUFF_END_COLOR[1], BUFF_END_COLOR[2], BUFF_END_COLOR[3], 1)
                        b.endTick:Show()
                        b.endNode:Show()
                    else
                        b.endTick:Hide()
                        b.endNode:Hide()
                    end

                    b.tipTitle = bd.name
                    b.tipLine1 = string.format("Active: %.2fs -> %.2fs (%.1fs)", s, e, math.max(0, e - s))
                    b.tipLine2 = (showBuffEst and bd.estTotal and bd.estTotal > 0)
                        and ("Est. Contribution: ~" .. (FormatNumber(bd.estTotal) or "0")) or nil
                    b:Show()
                end
            end

        elseif track.kind == "proc" then
            local pd = track.data
            for _, pt in ipairs(pd.points or {}) do
                if pt >= (viewStart - 0.15) and pt <= (viewEnd + 0.15) then
                    local x = SnapPx((pt - viewStart) * pxPerSec)
                    local b = AcquireDot()
                    b:SetSize(14, 14)
                    b:ClearAllPoints()
                    b:SetPoint("CENTER", ui.plotContent, "TOPLEFT", x, centerY)

                    LayoutSymmetricDot(b, 8, 2)
                    b.halo:SetColorTexture(procCol[1], procCol[2], procCol[3], 0.32)
                    b.dot:SetColorTexture(procCol[1], procCol[2], procCol[3], 1)

                    b.tipTitle = pd.name .. " " .. procHex .. "(Proc)|r"
                    b.tipLine1 = string.format("Triggered at %.2fs", pt)
                    b.rawAmount = nil
                    b.tipFallbackDmg = nil
                    b.tipLine2 = "Total in fight: x" .. tostring(pd.count or 1)
                    b:Show()
                end
            end
        end
    end

    for i = pools.dotCount + 1, #pools.dotButtons do
        HideTooltipIfOwned(pools.dotButtons[i])
        pools.dotButtons[i]:Hide()
    end
    for i = pools.barCount + 1, #pools.buffBarButtons do
        HideTooltipIfOwned(pools.buffBarButtons[i])
        pools.buffBarButtons[i]:Hide()
    end
end

SetHorizontalScroll = function(sec)
    local nextSec = Clamp(sec, 0, maxScrollSec)
    if math.abs(nextSec - scrollSec) < 0.0005 then return end
    scrollSec = nextSec
    if ui.hSlider then
        ui.hSlider.silent = true
        ui.hSlider:SetValue(scrollSec)
        ui.hSlider.silent = false
    end
    RenderViewport()
end

local function SetVerticalScroll(y)
    local nextY = Clamp(y, 0, maxScrollY)
    if math.abs(nextY - scrollY) < 0.005 then return end
    scrollY = nextY
    if ui.vSlider then
        ui.vSlider.silent = true
        ui.vSlider:SetValue(scrollY)
        ui.vSlider.silent = false
    end
    RenderViewport()
end

local function RebuildRows()
    wipe(builtTracks)
    if not currentData then return end

    local th = ns.GetTheme()
    local pp = GetPlotPalette(th)
    local procCol = GetProcColor()
    local y = 0

    local function PushSection(title, accentCol)
        builtTracks[#builtTracks + 1] = {
            kind = "header",
            y = y,
            title = title,
            color = accentCol,
        }
        y = y - HEADER_HEIGHT
    end

    if #(currentData.damageTracks or {}) > 0 then
        PushSection("Damage", th.accent)
        for _, dt in ipairs(currentData.damageTracks) do
            builtTracks[#builtTracks + 1] = { kind = "damage", y = y, data = dt }
            y = y - ROW_HEIGHT
        end
    end

    if #(currentData.buffTracks or {}) > 0 then
        PushSection("Buffs", BUFF_COLOR)
        for _, bt in ipairs(currentData.buffTracks) do
            builtTracks[#builtTracks + 1] = { kind = "buff", y = y, data = bt }
            y = y - ROW_HEIGHT
        end
    end

    if #(currentData.procTracks or {}) > 0 then
        PushSection("Procs", procCol)
        for _, pt in ipairs(currentData.procTracks) do
            builtTracks[#builtTracks + 1] = { kind = "proc", y = y, data = pt }
            y = y - ROW_HEIGHT
        end
    end

    local pad = 1
    local innerLabelW = LABEL_WIDTH - pad * 2
    local innerPlotW = PLOT_WIDTH - pad * 2
    local innerPlotH = PLOT_HEIGHT - pad * 2
    local totalH = math.max(innerPlotH, -y + 8)
    ui.labelContent:SetSize(innerLabelW, totalH)
    ui.plotContent:SetSize(innerPlotW, totalH)

    maxScrollY = math.max(0, totalH - innerPlotH)
    scrollY = Clamp(scrollY, 0, maxScrollY)
    ui.vSlider.silent = true
    if maxScrollY > 0 then
        ui.vSlider:SetMinMaxValues(0, maxScrollY)
        ui.vSlider:SetValue(scrollY)
        if viewMode == "TRACKS" then ui.vSlider:Show() else ui.vSlider:Hide() end
    else
        ui.vSlider:SetMinMaxValues(0, 1)
        ui.vSlider:SetValue(0)
        ui.vSlider:Hide()
    end
    ui.vSlider.silent = false

    local sectionRowIdx = 0
    for i, tr in ipairs(builtTracks) do
        local lr = pools.labelRowFrames[i]
        if not lr then
            lr = CreateFrame("Frame", nil, ui.labelContent)
            lr.bg = UI.Fill(lr, th.card, 0)
            lr.icon = lr:CreateTexture(nil, "ARTWORK")
            lr.icon:SetSize(16, 16)
            lr.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            lr.icon:SetPoint("LEFT", 6, 0)
            lr.nameFS = UI.MakeText(lr, 11, th.text, "LEFT", true)
            lr.valFS = UI.MakeText(lr, 11, th.dim, "RIGHT", true)
            lr.valFS:SetPoint("RIGHT", -6, 0)
            pools.labelRowFrames[i] = lr
        end

        local pr = pools.plotRowFrames[i]
        if not pr then
            pr = CreateFrame("Frame", nil, ui.plotContent)
            pr.bg = UI.Fill(pr, th.plotBg, 0)
            pr.baseLine = pr:CreateTexture(nil, "BORDER")
            pr.baseLine:SetHeight(1)
            pr.baseLine:SetPoint("LEFT", 0, 0)
            pr.baseLine:SetPoint("RIGHT", 0, 0)
            pools.plotRowFrames[i] = pr
        end

        lr:ClearAllPoints()
        pr:ClearAllPoints()

        if tr.kind == "header" then
            sectionRowIdx = 0
            lr:SetSize(innerLabelW, HEADER_HEIGHT)
            lr:SetPoint("TOPLEFT", ui.labelContent, "TOPLEFT", 0, tr.y)
            lr.bg:SetColorTexture(pp.hdrLblBg[1], pp.hdrLblBg[2], pp.hdrLblBg[3], pp.hdrLblBg[4])
            lr.icon:Hide()
            lr.valFS:SetText("")
            lr.nameFS:ClearAllPoints()
            lr.nameFS:SetPoint("LEFT", 8, 0)
            lr.nameFS:SetPoint("RIGHT", -6, 0)
            lr.nameFS:SetTextColor(tr.color[1], tr.color[2], tr.color[3], 1)
            lr.nameFS:SetText(tr.title)

            pr:SetSize(innerPlotW, HEADER_HEIGHT)
            pr:SetPoint("TOPLEFT", ui.plotContent, "TOPLEFT", 0, tr.y)
            pr.bg:SetColorTexture(pp.hdrPlotBg[1], pp.hdrPlotBg[2], pp.hdrPlotBg[3], pp.hdrPlotBg[4])
            pr.baseLine:Hide()
        else
            sectionRowIdx = sectionRowIdx + 1
            local isEvenRow = (sectionRowIdx % 2 == 0)
            local rowCol = isEvenRow and pp.rowEven or pp.rowOdd
            local lineCol = isEvenRow and pp.trackEven or pp.trackOdd

            lr:SetSize(innerLabelW, ROW_HEIGHT)
            lr:SetPoint("TOPLEFT", ui.labelContent, "TOPLEFT", 0, tr.y)
            lr.bg:SetColorTexture(rowCol[1], rowCol[2], rowCol[3], rowCol[4])

            local d = tr.data
            if not ns.IsSecret(d.icon) and d.icon ~= nil then
                lr.icon:SetTexture(d.icon)
                lr.icon:Show()
                lr.nameFS:ClearAllPoints()
                lr.nameFS:SetPoint("LEFT", lr.icon, "RIGHT", 6, 0)
                lr.nameFS:SetPoint("RIGHT", lr.valFS, "LEFT", -6, 0)
            else
                lr.icon:Hide()
                lr.nameFS:ClearAllPoints()
                lr.nameFS:SetPoint("LEFT", 8, 0)
                lr.nameFS:SetPoint("RIGHT", lr.valFS, "LEFT", -6, 0)
            end

            lr.nameFS:SetTextColor(th.text[1], th.text[2], th.text[3], 0.95)
            lr.nameFS:SetText(d.name or "")

            if tr.kind == "damage" then
                if (d.total or 0) <= 0 and d.hits and #d.hits > 0 then
                    local missCol = GetMissColor()
                    lr.valFS:SetTextColor(missCol[1], missCol[2], missCol[3], 0.95)
                    lr.valFS:SetText(string.format("0 (%d miss)", #d.hits))
                else
                    local col = (ns.db and ns.db.colorBySchool and d.school and d.school > 1)
                        and ns.GetSchoolColor(d.school) or th.text
                    lr.valFS:SetTextColor(col[1], col[2], col[3], 1)
                    lr.valFS:SetText(FormatNumber(d.total or 0) or "0")
                end
            elseif tr.kind == "buff" then
                lr.valFS:SetTextColor(BUFF_COLOR[1], BUFF_COLOR[2], BUFF_COLOR[3], 1)
                local showEst = ns.db and ns.db.showBuffImpact and d.estTotal and d.estTotal > 0
                lr.valFS:SetText(showEst and ("~" .. (FormatNumber(d.estTotal) or "0")) or "")
            else
                lr.valFS:SetTextColor(procCol[1], procCol[2], procCol[3], 1)
                lr.valFS:SetText("x" .. tostring(d.count or 1))
            end

            pr:SetSize(innerPlotW, ROW_HEIGHT)
            pr:SetPoint("TOPLEFT", ui.plotContent, "TOPLEFT", 0, tr.y)
            pr.bg:SetColorTexture(rowCol[1], rowCol[2], rowCol[3], rowCol[4])
            pr.baseLine:SetColorTexture(lineCol[1], lineCol[2], lineCol[3], lineCol[4])
            pr.baseLine:Show()
        end

        lr:Show()
        pr:Show()
    end

    for i = #builtTracks + 1, #pools.labelRowFrames do
        pools.labelRowFrames[i]:Hide()
        if pools.plotRowFrames[i] then pools.plotRowFrames[i]:Hide() end
    end
end

local function SyncHorizontalSlider()
    local dur = math.max(1.0, (currentData and currentData.duration) or 1.0)
    maxScrollSec = math.max(0, dur - GetActiveVisibleSeconds())
    scrollSec = Clamp(scrollSec, 0, maxScrollSec)
    if ui.hSlider then
        ui.hSlider.silent = true
        if maxScrollSec > 0.01 then
            ui.hSlider:SetMinMaxValues(0, maxScrollSec)
            ui.hSlider:SetValue(scrollSec)
            ui.hSlider:Show()
        else
            ui.hSlider:SetMinMaxValues(0, 1)
            ui.hSlider:SetValue(0)
            ui.hSlider:Hide()
        end
        ui.hSlider.silent = false
    end
    UpdateZoomFitButton()
end

local function GetCursorPlotFraction()
    if not ui.plotInnerClip then return 0.5 end
    local scale = ui.plotInnerClip:GetEffectiveScale() or 1
    local rawX = GetCursorPosition()
    local cx = (ns.SafeNumber(rawX) or 0) / scale
    local left = ns.SafeNumber(ui.plotInnerClip:GetLeft())
    local width = ns.SafeNumber(ui.plotInnerClip:GetWidth())
    if left and width and width > 0 and cx >= left and cx <= (left + width) then
        return Clamp((cx - left) / width, 0, 1)
    end
    return 0.5
end

local function SetGraphVisibleWindow(nextVisSec, anchorFrac)
    local dur = math.max(1.0, (currentData and currentData.duration) or DEFAULT_GRAPH_SECONDS)
    local frac = (anchorFrac ~= nil) and Clamp(anchorFrac, 0, 1) or 0.5
    local oldVis = GetActiveVisibleSeconds()
    local anchorT = scrollSec + (oldVis * frac)
    graphVisibleSec = Clamp(nextVisSec, math.min(4.0, dur), dur)
    local newVis = GetActiveVisibleSeconds()
    maxScrollSec = math.max(0, dur - newVis)
    scrollSec = Clamp(anchorT - (newVis * frac), 0, maxScrollSec)
    SyncHorizontalSlider()
    RenderViewport()
end

local function HandleTimelineMouseWheel(delta)
    if viewMode == "DPS" then
        if IsShiftKeyDown and IsShiftKeyDown() then
            local step = math.max(1.0, GetActiveVisibleSeconds() * 0.12)
            SetHorizontalScroll(scrollSec - delta * step)
        else
            local factor = (delta > 0) and 0.80 or 1.25
            SetGraphVisibleWindow(GetActiveVisibleSeconds() * factor, GetCursorPlotFraction())
        end
    else
        if IsShiftKeyDown and IsShiftKeyDown() then
            SetHorizontalScroll(scrollSec - delta * 1.5)
        else
            SetVerticalScroll(scrollY - delta * ROW_HEIGHT * 2)
        end
    end
end

ApplyViewLayout = function()
    if not ui.win then return end
    StopPanDrag()
    if viewMode ~= "DPS" then
        StopGraphHover()
    end

    if viewMode == "DPS" then
        if ui.plotContent then UI.HideTooltipIfDescendant(ui.plotContent) end
        ui.labelContent:Hide()
        ui.plotContent:Hide()
        ui.vSlider:Hide()

        ui.labelClip:ClearAllPoints()
        ui.labelClip:SetSize(GRAPH_AXIS_WIDTH, PLOT_HEIGHT)
        ui.labelClip:SetPoint("TOPLEFT", ui.win, "TOPLEFT", 20, -72)

        ui.plotClip:ClearAllPoints()
        ui.plotClip:SetSize(GRAPH_PLOT_WIDTH, PLOT_HEIGHT)
        ui.plotClip:SetPoint("LEFT", ui.labelClip, "RIGHT", 2, 0)

        ui.corner:ClearAllPoints()
        ui.corner:SetSize(GRAPH_AXIS_WIDTH, RULER_HEIGHT)
        ui.corner:SetPoint("TOPLEFT", ui.labelClip, "BOTTOMLEFT", 0, -2)
        ui.cornerLbl:ClearAllPoints()
        ui.cornerLbl:SetJustifyH("RIGHT")
        ui.cornerLbl:SetPoint("RIGHT", -6, 0)
        ui.cornerLbl:SetText("Time")

        ui.rulerClip:ClearAllPoints()
        ui.rulerClip:SetSize(GRAPH_PLOT_WIDTH, RULER_HEIGHT)
        ui.rulerClip:SetPoint("LEFT", ui.corner, "RIGHT", 2, 0)

        ui.yAxisFrame:Show()
        ui.graphCanvas:Show()
    else
        if ui.graphCanvas then UI.HideTooltipIfDescendant(ui.graphCanvas) end
        ui.yAxisFrame:Hide()
        ui.graphCanvas:Hide()

        ui.corner:ClearAllPoints()
        ui.corner:SetSize(LABEL_WIDTH, RULER_HEIGHT)
        ui.corner:SetPoint("TOPLEFT", ui.win, "TOPLEFT", 20, -72)
        ui.cornerLbl:ClearAllPoints()
        ui.cornerLbl:SetJustifyH("LEFT")
        ui.cornerLbl:SetPoint("LEFT", 8, 0)
        ui.cornerLbl:SetText("Ability / Buff / Proc")

        ui.rulerClip:ClearAllPoints()
        ui.rulerClip:SetSize(PLOT_WIDTH, RULER_HEIGHT)
        ui.rulerClip:SetPoint("LEFT", ui.corner, "RIGHT", 2, 0)

        ui.labelClip:ClearAllPoints()
        ui.labelClip:SetSize(LABEL_WIDTH, PLOT_HEIGHT)
        ui.labelClip:SetPoint("TOPLEFT", ui.corner, "BOTTOMLEFT", 0, -2)

        ui.plotClip:ClearAllPoints()
        ui.plotClip:SetSize(PLOT_WIDTH, PLOT_HEIGHT)
        ui.plotClip:SetPoint("LEFT", ui.labelClip, "RIGHT", 2, 0)

        ui.labelContent:Show()
        ui.plotContent:Show()
        if maxScrollY > 0 then
            ui.vSlider:Show()
        else
            ui.vSlider:Hide()
        end
    end

    UpdateViewToggleVisuals()
    UpdateLegendText()
    SyncHorizontalSlider()
end

local function SetViewMode(nextMode)
    local mode = (nextMode == "DPS") and "DPS" or "TRACKS"
    if mode == viewMode then return end

    local oldVis = GetActiveVisibleSeconds()
    local centerT = scrollSec + (oldVis * 0.5)
    viewMode = mode
    if ns.db then
        ns.db.timelineViewMode = viewMode
    end

    if viewMode == "DPS" and currentData then
        local dur = math.max(1.0, currentData.duration or 1.0)
        graphVisibleSec = Clamp(graphVisibleSec, math.min(4.0, dur), dur)
    end

    local newVis = GetActiveVisibleSeconds()
    local dur = math.max(1.0, (currentData and currentData.duration) or 1.0)
    scrollSec = Clamp(centerT - (newVis * 0.5), 0, math.max(0, dur - newVis))

    ApplyViewLayout()
    if currentData and ui.win and ui.win:IsShown() then
        if viewMode == "TRACKS" then
            RebuildRows()
        end
        RenderViewport()
    end
end

local function ApplyWindowChrome()
    if not ui.win then return end
    local th = ns.GetTheme()

    ns.ApplyChrome(ui.win, "window")
    ns.ApplyChrome(ui.corner, "card")
    ns.ApplyChrome(ui.rulerClip, "card")
    ns.ApplyChrome(ui.labelClip, "card")
    ns.ApplyChrome(ui.plotClip, "plot")

    local pad = 1
    if ui.labelInnerClip then
        ui.labelInnerClip:ClearAllPoints()
        ui.labelInnerClip:SetPoint("TOPLEFT", ui.labelClip, "TOPLEFT", pad, -pad)
        ui.labelInnerClip:SetPoint("BOTTOMRIGHT", ui.labelClip, "BOTTOMRIGHT", -pad, pad)
    end
    if ui.plotInnerClip then
        ui.plotInnerClip:ClearAllPoints()
        ui.plotInnerClip:SetPoint("TOPLEFT", ui.plotClip, "TOPLEFT", pad, -pad)
        ui.plotInnerClip:SetPoint("BOTTOMRIGHT", ui.plotClip, "BOTTOMRIGHT", -pad, pad)
    end

    ui.titleFS:SetTextColor(th.text[1], th.text[2], th.text[3], 1)
    local dimHex = ns.ColorToHex(th.dim)
    local suffix = (currentActorLabel and currentActorLabel ~= "") and ("  " .. dimHex .. "— " .. currentActorLabel .. "|r") or ""
    ui.titleFS:SetText("Combat " .. th.accentHex .. "Timeline|r" .. suffix)
    ui.statsFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    ui.legendFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    UpdateLegendText()
    ui.cornerLbl:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)
    ui.rangeFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 1)

    if th.isBlizzard then
        local handled = ns.PaintBlizzButtonSkin(ui.closeBtn, "normal", false)
        ui.closeBtn.bg:SetAlpha(0)
        UI.SetEdgesColor(ui.closeBtn.edges, th.line, 0)
        ui.closeLbl:SetShown(not handled)
        ui.closeLbl:SetTextColor(th.btnText[1], th.btnText[2], th.btnText[3], 1)
    else
        ns.PaintBlizzButtonSkin(ui.closeBtn, "normal", false)
        ui.closeBtn.bg:SetAlpha(1)
        ui.closeBtn.bg:SetColorTexture(th.btn[1], th.btn[2], th.btn[3], 1)
        UI.SetEdgesColor(ui.closeBtn.edges, th.line, 1)
        ui.closeLbl:Show()
        ui.closeLbl:SetTextColor(th.btnText[1], th.btnText[2], th.btnText[3], 1)
    end

    UpdateViewToggleVisuals()

    ui.vBg:SetColorTexture(th.card[1], th.card[2], th.card[3], th.card[4] or 1)
    ui.vThumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.85)
    ui.hTrack:SetColorTexture(th.track[1], th.track[2], th.track[3], 1)
    ui.hThumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.90)
end

local function BuildWindow()
    if ui.win then return ui.win end

    local th = ns.GetTheme()

    local win = CreateFrame("Frame", "CombeeTimeline", UIParent, "BackdropTemplate")
    ui.win = win
    win:SetSize(756, 476)
    win:SetPoint("CENTER")
    win:SetFrameStrata("DIALOG")
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    win:SetScript("OnDragStop", win.StopMovingOrSizing)
    win:SetScript("OnHide", function(self)
        StopPanDrag()
        StopGraphHover()
        UI.HideTooltipIfDescendant(self)
    end)
    win:SetClampedToScreen(true)
    win:Hide()

    if UISpecialFrames then
        table.insert(UISpecialFrames, "CombeeTimeline")
    end

    ui.titleFS = UI.MakeText(win, 15, th.text, "LEFT", true)
    ui.titleFS:SetPoint("TOPLEFT", 20, -14)

    local closeBtn = CreateFrame("Button", nil, win)
    ui.closeBtn = closeBtn
    closeBtn:SetSize(22, 22)
    closeBtn:SetPoint("TOPRIGHT", -16, -13)
    closeBtn.bg = UI.Fill(closeBtn, th.btn)
    closeBtn.edges = UI.Border(closeBtn, th.line)
    ui.closeLbl = UI.MakeText(closeBtn, 11, th.btnText, "CENTER", true)
    ui.closeLbl:SetPoint("CENTER")
    ui.closeLbl:SetText("X")
    ns.EnsureBlizzButtonSkin(closeBtn, "close")
    closeBtn:SetScript("OnEnter", function(self)
        local cur = ns.GetTheme()
        if cur.isBlizzard then
            ns.PaintBlizzButtonSkin(self, "hover", false)
        else
            self.bg:SetColorTexture(cur.btnHov[1], cur.btnHov[2], cur.btnHov[3], 1)
        end
    end)
    closeBtn:SetScript("OnLeave", function(self)
        local cur = ns.GetTheme()
        if cur.isBlizzard then
            ns.PaintBlizzButtonSkin(self, "normal", false)
        else
            self.bg:SetColorTexture(cur.btn[1], cur.btn[2], cur.btn[3], 1)
            UI.SetEdgesColor(self.edges, cur.line, 1)
        end
    end)
    closeBtn:SetScript("OnClick", function() win:Hide() end)

    -- View Toggle Switch: Tracks [●━] DPS Graph
    local viewSwitch = CreateFrame("Button", nil, win)
    ui.viewSwitch = viewSwitch
    viewSwitch:SetSize(148, 22)
    viewSwitch:SetPoint("RIGHT", closeBtn, "LEFT", -8, 0)
    viewSwitch.bg = UI.Fill(viewSwitch, th.btn)
    viewSwitch.edges = UI.Border(viewSwitch, th.line)
    ns.EnsureBlizzButtonSkin(viewSwitch, "control")

    ui.switchTracksFS = UI.MakeText(viewSwitch, 10, th.text, "LEFT", true)
    ui.switchTracksFS:SetPoint("LEFT", 8, 0)
    ui.switchTracksFS:SetText("Tracks")

    local switchTrack = CreateFrame("Frame", nil, viewSwitch)
    ui.switchTrack = switchTrack
    switchTrack:SetSize(28, 14)
    switchTrack:SetPoint("CENTER", viewSwitch, "CENTER", -10, 0)
    switchTrack.bg = UI.Fill(switchTrack, th.track)
    switchTrack.edges = UI.Border(switchTrack, th.line)

    ui.switchThumb = switchTrack:CreateTexture(nil, "OVERLAY")
    ui.switchThumb:SetSize(11, 10)
    ui.switchThumb:SetPoint("LEFT", switchTrack, "LEFT", 2, 0)

    ui.switchGraphFS = UI.MakeText(viewSwitch, 10, th.dim, "RIGHT", true)
    ui.switchGraphFS:SetPoint("RIGHT", -8, 0)
    ui.switchGraphFS:SetText("DPS Graph")

    viewSwitch:SetScript("OnEnter", function(self)
        local cur = ns.GetTheme()
        if cur.isBlizzard then
            ns.PaintBlizzButtonSkin(self, "hover", false)
        else
            self.bg:SetColorTexture(cur.btnHov[1], cur.btnHov[2], cur.btnHov[3], 1)
            UI.SetEdgesColor(self.edges, cur.accent, 0.95)
        end
        if GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:ClearLines()
            GameTooltip:AddLine("Switch Timeline View", 1, 1, 1)
            GameTooltip:AddLine("Toggle between Ability Rows and the DPS Line Graph.", 0.80, 0.85, 0.90, true)
            GameTooltip:Show()
        end
    end)
    viewSwitch:SetScript("OnLeave", function(self)
        HideTooltipIfOwned(self)
        UpdateViewToggleVisuals()
    end)
    viewSwitch:SetScript("OnClick", function()
        SetViewMode(viewMode == "DPS" and "TRACKS" or "DPS")
    end)

    ui.titleFS:SetPoint("RIGHT", viewSwitch, "LEFT", -10, 0)

    ui.statsFS = UI.MakeText(win, 11, th.dim, "LEFT", true)
    ui.statsFS:SetPoint("TOPLEFT", 20, -35)
    ui.statsFS:SetPoint("RIGHT", win, "RIGHT", -20, 0)

    ui.legendFS = UI.MakeText(win, 10, th.dim, "LEFT", true)
    ui.legendFS:SetPoint("TOPLEFT", 20, -52)

    local corner = CreateFrame("Frame", nil, win, "BackdropTemplate")
    ui.corner = corner
    corner:SetSize(LABEL_WIDTH, RULER_HEIGHT)
    corner:SetPoint("TOPLEFT", 20, -72)
    ui.cornerLbl = UI.MakeText(corner, 10, th.dim, "LEFT", true)
    ui.cornerLbl:SetPoint("LEFT", 8, 0)
    ui.cornerLbl:SetText("Ability / Buff / Proc")

    local rulerClip = CreateFrame("Frame", nil, win, "BackdropTemplate")
    ui.rulerClip = rulerClip
    rulerClip:SetSize(PLOT_WIDTH, RULER_HEIGHT)
    rulerClip:SetPoint("LEFT", corner, "RIGHT", 2, 0)
    rulerClip:SetClipsChildren(true)
    rulerClip:EnableMouseWheel(true)
    rulerClip:SetScript("OnMouseWheel", function(_, delta)
        if viewMode == "DPS" then
            HandleTimelineMouseWheel(delta)
        else
            SetHorizontalScroll(scrollSec - delta * 1.5)
        end
    end)

    local labelClip = CreateFrame("Frame", nil, win, "BackdropTemplate")
    ui.labelClip = labelClip
    labelClip:SetSize(LABEL_WIDTH, PLOT_HEIGHT)
    labelClip:SetPoint("TOPLEFT", corner, "BOTTOMLEFT", 0, -2)
    labelClip:EnableMouseWheel(true)

    local labelInnerClip = CreateFrame("Frame", nil, labelClip)
    ui.labelInnerClip = labelInnerClip
    labelInnerClip:SetPoint("TOPLEFT", 1, -1)
    labelInnerClip:SetPoint("BOTTOMRIGHT", -1, 1)
    labelInnerClip:SetClipsChildren(true)

    ui.labelContent = CreateFrame("Frame", nil, labelInnerClip)
    ui.labelContent:SetSize(LABEL_WIDTH, PLOT_HEIGHT)
    ui.labelContent:SetPoint("TOPLEFT", labelInnerClip, "TOPLEFT", 0, 0)

    local yAxisFrame = CreateFrame("Frame", nil, labelInnerClip)
    ui.yAxisFrame = yAxisFrame
    yAxisFrame:SetAllPoints()
    yAxisFrame:Hide()

    ui.yAxisHeaderFS = UI.MakeText(yAxisFrame, 10, th.accent, "RIGHT", true)
    ui.yAxisHeaderFS:SetPoint("TOPRIGHT", -5, -4)
    ui.yAxisHeaderFS:SetText("DPS")

    labelClip:SetScript("OnMouseWheel", function(_, delta)
        HandleTimelineMouseWheel(delta)
    end)

    local plotClip = CreateFrame("Frame", nil, win, "BackdropTemplate")
    ui.plotClip = plotClip
    plotClip:SetSize(PLOT_WIDTH, PLOT_HEIGHT)
    plotClip:SetPoint("LEFT", labelClip, "RIGHT", 2, 0)
    plotClip:EnableMouse(true)
    plotClip:EnableMouseWheel(true)

    local plotInnerClip = CreateFrame("Frame", nil, plotClip)
    ui.plotInnerClip = plotInnerClip
    plotInnerClip:SetPoint("TOPLEFT", 1, -1)
    plotInnerClip:SetPoint("BOTTOMRIGHT", -1, 1)
    plotInnerClip:SetClipsChildren(true)

    ui.plotContent = CreateFrame("Frame", nil, plotInnerClip)
    ui.plotContent:SetSize(PLOT_WIDTH, PLOT_HEIGHT)
    ui.plotContent:SetPoint("TOPLEFT", plotInnerClip, "TOPLEFT", 0, 0)

    local graphCanvas = CreateFrame("Frame", nil, plotInnerClip)
    ui.graphCanvas = graphCanvas
    graphCanvas:SetAllPoints()
    graphCanvas:Hide()

    ui.graphHoverDriver = CreateFrame("Frame", nil, graphCanvas)

    ui.hoverVLine = graphCanvas:CreateTexture(nil, "OVERLAY", nil, 1)
    ui.hoverVLine:SetWidth(1)
    ui.hoverVLine:Hide()

    local hoverAnchor = CreateFrame("Frame", nil, graphCanvas)
    ui.hoverAnchor = hoverAnchor
    hoverAnchor:SetSize(12, 12)
    hoverAnchor:SetFrameLevel(graphCanvas:GetFrameLevel() + 4)
    hoverAnchor:EnableMouse(false)
    hoverAnchor.outer = hoverAnchor:CreateTexture(nil, "OVERLAY", nil, 2)
    hoverAnchor.outer:SetPoint("CENTER")
    hoverAnchor.inner = hoverAnchor:CreateTexture(nil, "OVERLAY", nil, 3)
    hoverAnchor.inner:SetPoint("CENTER")
    hoverAnchor:Hide()

    ui.avgDpsLine = graphCanvas:CreateTexture(nil, "BORDER", nil, 1)
    ui.avgDpsLine:SetHeight(1)
    ui.avgDpsLine:Hide()

    ui.avgDpsLabelFS = UI.MakeText(graphCanvas, 9, th.dim, "RIGHT", true)
    ui.avgDpsLabelFS:Hide()

    plotClip:SetScript("OnEnter", function()
        if viewMode == "DPS" then
            StartGraphHover(true)
        end
    end)
    plotClip:SetScript("OnLeave", function()
        StopGraphHover()
    end)
    plotClip:SetScript("OnMouseWheel", function(_, delta)
        HandleTimelineMouseWheel(delta)
    end)

    plotClip:SetScript("OnMouseDown", function(_, btn)
        if btn == "LeftButton" then
            StartPanDrag()
        end
    end)
    plotClip:SetScript("OnMouseUp", StopPanDrag)

    local vSlider = CreateFrame("Slider", nil, win)
    ui.vSlider = vSlider
    vSlider:SetOrientation("VERTICAL")
    vSlider:SetSize(12, PLOT_HEIGHT)
    vSlider:SetPoint("LEFT", plotClip, "RIGHT", 6, 0)
    vSlider:SetMinMaxValues(0, 1)
    vSlider:SetValueStep(1)
    ui.vBg = UI.Fill(vSlider, th.card)
    ui.vThumb = vSlider:CreateTexture(nil, "OVERLAY")
    ui.vThumb:SetSize(10, 36)
    ui.vThumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.85)
    vSlider:SetThumbTexture(ui.vThumb)
    vSlider:SetScript("OnValueChanged", function(self, v)
        if not self.silent then
            SetVerticalScroll(v)
        end
    end)
    vSlider:Hide()

    ui.rangeFS = UI.MakeText(win, 11, th.dim, "LEFT", true)
    ui.rangeFS:SetPoint("TOPLEFT", win, "TOPLEFT", 24, -438)

    local zoomFitBtn = CreateFrame("Button", nil, win)
    ui.zoomFitBtn = zoomFitBtn
    zoomFitBtn:SetSize(44, 16)
    zoomFitBtn:SetPoint("TOPLEFT", win, "TOPLEFT", 164, -436)
    zoomFitBtn.bg = UI.Fill(zoomFitBtn, th.btn)
    zoomFitBtn.edges = UI.Border(zoomFitBtn, th.line)
    ui.zoomFitLbl = UI.MakeText(zoomFitBtn, 10, th.btnText, "CENTER", true)
    ui.zoomFitLbl:SetPoint("CENTER")
    ui.zoomFitLbl:SetText("Full")
    ns.EnsureBlizzButtonSkin(zoomFitBtn, "red")
    zoomFitBtn:SetScript("OnEnter", function(self)
        local cur = ns.GetTheme()
        if cur.isBlizzard then
            ns.PaintBlizzButtonSkin(self, "hover", false)
        else
            self.bg:SetColorTexture(cur.btnHov[1], cur.btnHov[2], cur.btnHov[3], 1)
        end
    end)
    zoomFitBtn:SetScript("OnLeave", function(self)
        local cur = ns.GetTheme()
        if cur.isBlizzard then
            ns.PaintBlizzButtonSkin(self, "normal", false)
        else
            self.bg:SetColorTexture(cur.btn[1], cur.btn[2], cur.btn[3], 1)
            UI.SetEdgesColor(self.edges, cur.line, 1)
        end
    end)
    zoomFitBtn:SetScript("OnClick", function()
        local dur = math.max(1.0, (currentData and currentData.duration) or DEFAULT_GRAPH_SECONDS)
        if GetActiveVisibleSeconds() >= (dur - 0.1) then
            SetGraphVisibleWindow(math.min(dur, dur > 20.5 and DEFAULT_GRAPH_SECONDS or VISIBLE_SECONDS))
        else
            SetGraphVisibleWindow(dur)
        end
    end)
    zoomFitBtn:Hide()

    local hSlider = CreateFrame("Slider", nil, win)
    ui.hSlider = hSlider
    hSlider:SetOrientation("HORIZONTAL")
    hSlider:SetSize(PLOT_WIDTH, 14)
    hSlider:SetPoint("TOPLEFT", win, "TOPLEFT", 218, -436)
    hSlider:SetMinMaxValues(0, 1)
    hSlider:SetValueStep(0.1)
    ui.hTrack = hSlider:CreateTexture(nil, "BACKGROUND")
    ui.hTrack:SetHeight(6)
    ui.hTrack:SetPoint("LEFT", 0, 0)
    ui.hTrack:SetPoint("RIGHT", 0, 0)
    ui.hTrack:SetColorTexture(th.track[1], th.track[2], th.track[3], 1)
    ui.hThumb = hSlider:CreateTexture(nil, "OVERLAY")
    ui.hThumb:SetSize(48, 12)
    ui.hThumb:SetColorTexture(th.accent[1], th.accent[2], th.accent[3], 0.90)
    hSlider:SetThumbTexture(ui.hThumb)
    hSlider:SetScript("OnValueChanged", function(self, v)
        if not self.silent then
            SetHorizontalScroll(v)
        end
    end)

    ApplyWindowChrome()
    return win
end

function Timeline:ApplyTheme()
    if not ui.win then return end
    ApplyWindowChrome()
    ApplyViewLayout()
    if currentData then
        RebuildRows()
        if ui.win:IsShown() then
            RenderViewport()
        end
    end
end

function Timeline:RefreshColors()
    if not ui.win then return end
    builtGraph = nil
    UpdateLegendText()
    if currentData and ui.win:IsShown() then
        RebuildRows()
        RenderViewport()
    end
end

function Timeline:Open(snapshot, actorLabel)
    local data = snapshot or (ns.BuffImpact and ns.BuffImpact:GetLastTimelineSnapshot())
    if not data then
        local hex = ns.GetTheme().accentHex
        ns.Print("No combat timeline recorded yet—finish a fight or run " .. hex .. "/combee test|r first.")
        return
    end

    viewMode = (ns.db and ns.db.timelineViewMode == "DPS") and "DPS" or "TRACKS"
    currentActorLabel = ns.SafeString(actorLabel) or ns.SafeString(data.actorName)
    currentData = data
    builtGraph = nil
    renderedGraphState = nil
    lastGraphHoverKey = nil

    local dur = math.max(1.0, data.duration or 1.0)
    graphVisibleSec = Clamp(dur, math.min(4.0, dur), DEFAULT_GRAPH_SECONDS)

    BuildWindow()
    ApplyWindowChrome()

    local total = data.grandTotal or 0
    local dps = ns.RoundTenth(total / dur)
    local dimHex = ns.ColorToHex(ns.GetTheme().dim)
    local note = ""
    if data.untrackedGroup then
        note = "   •   " .. dimHex .. "(ability totals only — group size above timeline threshold)|r"
    elseif data.limitedHits then
        note = "   •   " .. dimHex .. "(observed casts & ~cadence — per-hit logs restricted for other players)|r"
    end
    ui.statsFS:SetText(string.format("Duration: %.1fs   •   Total Damage: %s   •   %.1f DPS%s",
        dur, FormatNumber(total) or "0", dps, note))

    scrollSec = 0
    scrollY = 0

    RebuildRows()
    ApplyViewLayout()
    ui.win:Show()
    RenderViewport()
end

function Timeline:Toggle()
    if ui.win and ui.win:IsShown() then
        ui.win:Hide()
    else
        self:Open()
    end
end

ns.RegisterService({
    key = "timeline",
    order = 20,
    exports = { "Timeline" },
    onSetActive = function(activeFlag)
        if not activeFlag and ui.win and ui.win:IsShown() then
            ui.win:Hide()
        end
    end,
})
