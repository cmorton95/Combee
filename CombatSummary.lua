local ADDON, ns = ...

local CombatSummary = {}
ns.CombatSummary = CombatSummary

local FormatNumber = ns.FormatNumber
local ApplyShadow = ns.ApplyShadow

local SUMMARY_MAX_ROWS   = 12
local SUMMARY_MAX_PROCS  = 6
local SUMMARY_MAX_BUFFS  = 6
local BUFF_SUMMARY_COLOR = ns.BUFF_COLOR
local COMBEE_BEE_TEX     = "Interface\\AddOns\\" .. ADDON .. "\\Media\\CombeeBee128"
local BEE_SIZE           = 37
local BEE_MOTE_POOL_SIZE = 12
local BEE_APPEAR_DUR     = 0.24
local BEE_SUCK_DUR       = 0.46
local BEE_DEPOSIT_DUR    = 0.32
local BEE_MOTE_COLORS    = {
    { 1.00, 0.88, 0.30 },
    { 1.00, 0.74, 0.18 },
    { 1.00, 0.96, 0.62 },
}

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
local summaryLiftY = 0
local lastSummaryArgs = nil
local pendingSummaryPassthrough = false

-- Combee delivery animation state & widget pool (single table to stay well under Lua 5.1 upvalue cap)
local bee = {
    active = false,
    phase = nil,
    elapsed = 0,
    totalElapsed = 0,
    moteSpawnAcc = 0,
    frame = nil,
    tex = nil,
    moteLayer = nil,
    motes = {},
    driver = nil,
}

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

--------------------------------------------------------------------------------
-- Combee Delivery Animation (Appear -> Suck Up Summary -> Fly -> Deposit)
--------------------------------------------------------------------------------
local function GetUIScaleRatio(f)
    local fs = (f and f:GetEffectiveScale()) or 1
    local us = (UIParent and UIParent:GetEffectiveScale()) or 1
    if us <= 0 then us = 1 end
    if fs <= 0 then fs = us end
    return fs / us
end

local function GetFrameCenterInUISpace(f)
    if not f then return nil, nil end
    local cx, cy = f:GetCenter()
    if not cx or not cy then return nil, nil end
    local r = GetUIScaleRatio(f)
    return cx * r, cy * r
end

local function GetFrameRectInUISpace(f)
    if not f then return nil end
    local l, r, t, b = f:GetLeft(), f:GetRight(), f:GetTop(), f:GetBottom()
    if not l or not r or not t or not b then return nil end
    local ratio = GetUIScaleRatio(f)
    return l * ratio, r * ratio, t * ratio, b * ratio
end

local function CanPlayBeeDelivery()
    if not ns.db or ns.db.summaryBeeAnim == false then return false, nil end
    if not ns.IsFeatureActive("damageMeter") then return false, nil end
    if not ns.DamageMeter or not ns.DamageMeter.GetDepositTarget then return false, nil end
    local target = ns.DamageMeter:GetDepositTarget()
    if not target then return false, nil end
    return true, target
end

local function RestoreSummaryGeometry()
    if not summaryFrame or not sumAnchor then return end
    summaryFrame:SetScale(1)
    summaryFrame:ClearAllPoints()
    summaryFrame:SetPoint("TOPLEFT", sumAnchor, "TOPLEFT", 0, summaryLiftY or 0)
    summaryFrame:SetPoint("TOPRIGHT", sumAnchor, "TOPRIGHT", 0, summaryLiftY or 0)
    if summaryContentHeight and summaryContentHeight > 0 then
        summaryFrame:SetHeight(summaryContentHeight)
    end
end

local function EnsureBeeWidgets()
    if bee.frame then return end

    local ml = CreateFrame("Frame", nil, UIParent)
    ml:SetAllPoints(UIParent)
    ml:SetFrameStrata("DIALOG")
    ml:SetFrameLevel(55)
    ml:EnableMouse(false)
    ml:Hide()
    bee.moteLayer = ml

    for i = 1, BEE_MOTE_POOL_SIZE do
        local tex = ml:CreateTexture(nil, "OVERLAY")
        tex:SetTexture("Interface\\Buttons\\WHITE8x8")
        tex:SetSize(4, 4)
        tex:Hide()
        bee.motes[i] = { tex = tex, active = false }
    end

    local f = CreateFrame("Frame", nil, UIParent)
    f:SetSize(BEE_SIZE, BEE_SIZE)
    f:SetFrameStrata("DIALOG")
    f:SetFrameLevel(60)
    f:EnableMouse(false)
    f:Hide()

    local t = f:CreateTexture(nil, "ARTWORK")
    t:SetAllPoints()
    t:SetTexture(COMBEE_BEE_TEX)
    bee.frame = f
    bee.tex = t

    local drv = CreateFrame("Frame")
    bee.driver = drv
end

local function ClearBeeMotes()
    for i = 1, #bee.motes do
        local m = bee.motes[i]
        m.active = false
        if m.tex then m.tex:Hide() end
    end
    if bee.moteLayer then bee.moteLayer:Hide() end
end

local function SpawnBeeMote(mode, x0, y0, x1, y1, vx, vy, dur, size)
    if not bee.moteLayer then return end
    for i = 1, #bee.motes do
        local m = bee.motes[i]
        if not m.active then
            local col = BEE_MOTE_COLORS[((i - 1) % #BEE_MOTE_COLORS) + 1]
            m.active = true
            m.mode = mode
            m.age = 0
            m.dur = dur or 0.36
            m.x0, m.y0 = x0, y0
            m.x1, m.y1 = x1 or x0, y1 or y0
            m.vx, m.vy = vx or 0, vy or 0
            m.baseSize = size or 4
            m.tex:SetColorTexture(col[1], col[2], col[3], 1)
            m.tex:SetSize(m.baseSize, m.baseSize)
            m.tex:ClearAllPoints()
            m.tex:SetPoint("CENTER", bee.moteLayer, "BOTTOMLEFT", x0, y0)
            m.tex:SetAlpha(0.95)
            m.tex:Show()
            bee.moteLayer:Show()
            return
        end
    end
end

local function UpdateBeeMotes(dt)
    local anyAlive = false
    for i = 1, #bee.motes do
        local m = bee.motes[i]
        if m.active then
            m.age = m.age + dt
            if m.age >= m.dur then
                m.active = false
                m.tex:Hide()
            else
                anyAlive = true
                local u = m.age / m.dur
                local px, py, a, sz
                if m.mode == "SUCK" then
                    local e = u * u
                    local swirl = math.sin(u * math.pi) * 14
                    px = m.x0 + (m.x1 - m.x0) * e + swirl * 0.45
                    py = m.y0 + (m.y1 - m.y0) * e - swirl * 0.35
                    a = (u < 0.15) and (u / 0.15) or (1 - (u - 0.15) / 0.85)
                    sz = math.max(2, m.baseSize * (1 - 0.45 * u))
                else
                    px = m.x0 + m.vx * m.age
                    py = m.y0 + m.vy * m.age - 14 * m.age * m.age
                    a = (1 - u) * (1 - u)
                    sz = math.max(2, m.baseSize * (1 - 0.35 * u))
                end
                m.tex:SetSize(sz, sz)
                m.tex:ClearAllPoints()
                m.tex:SetPoint("CENTER", bee.moteLayer, "BOTTOMLEFT", px, py)
                m.tex:SetAlpha(ns.Clamp(a, 0, 1))
            end
        end
    end
    if not anyAlive and bee.moteLayer then
        bee.moteLayer:Hide()
    end
    return anyAlive
end

local function SetBeeTransform(x, y, scale, alpha, rotRad, facingRight)
    if not bee.frame or not bee.tex then return end
    local s = ns.Clamp(scale or 1, 0.08, 2.0)
    local sz = BEE_SIZE * s
    bee.frame:SetSize(sz, sz)
    bee.frame:ClearAllPoints()
    bee.frame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x, y)
    bee.frame:SetAlpha(ns.Clamp(alpha or 1, 0, 1))
    if facingRight then
        bee.tex:SetTexCoord(1, 0, 0, 1)
    else
        bee.tex:SetTexCoord(0, 1, 0, 1)
    end
    if bee.tex.SetRotation then
        bee.tex:SetRotation(rotRad or 0)
    end
end

local function StopBeeAnimation(restoreSummaryVisible)
    if not bee.active then return end
    bee.active = false
    bee.phase = nil
    bee.elapsed = 0
    bee.totalElapsed = 0
    bee.moteSpawnAcc = 0
    if bee.driver then
        bee.driver:SetScript("OnUpdate", nil)
    end
    if bee.frame then
        bee.frame:Hide()
        bee.frame:SetAlpha(1)
        if bee.tex and bee.tex.SetRotation then
            bee.tex:SetRotation(0)
        end
    end
    ClearBeeMotes()
    RestoreSummaryGeometry()
    if restoreSummaryVisible and summaryVisible and summaryFrame then
        summaryFrame:SetAlpha(GetSummaryOpacity())
        summaryFrame:Show()
        if summaryClickBtn then summaryClickBtn:SetShown(IsTimelineClickable()) end
    end
end

local function FinishSummaryCapture()
    summaryVisible = false
    summaryHoldElapsed = 0
    lastSummaryArgs = nil
    if summaryClickBtn then summaryClickBtn:Hide() end
    if summaryHintFS then summaryHintFS:Hide() end
    RestoreSummaryGeometry()
    if summaryFrame then
        summaryFrame:Hide()
        summaryFrame:SetAlpha(1)
    end
    StopSummaryUpdatingIfIdle()
end

local function OnBeeUpdate(_, dt)
    if not bee.active then
        if bee.driver then bee.driver:SetScript("OnUpdate", nil) end
        return
    end
    if dt > 0.08 then dt = 0.08 end
    bee.elapsed = bee.elapsed + dt
    bee.totalElapsed = bee.totalElapsed + dt
    local motesAlive = UpdateBeeMotes(dt)

    if bee.phase == "APPEAR" then
        if not summaryVisible or not summaryFrame or not summaryFrame:IsShown() then
            StopBeeAnimation(false)
            return
        end
        local u = ns.Clamp(bee.elapsed / BEE_APPEAR_DUR, 0, 1)
        local scale
        if u < 0.70 then
            local k = u / 0.70
            scale = 0.20 + (1.12 - 0.20) * (1 - (1 - k) * (1 - k))
        else
            local k = (u - 0.70) / 0.30
            scale = 1.12 - 0.12 * (k * k * (3 - 2 * k))
        end
        local alpha = ns.Clamp(u / 0.45, 0, 1)
        local riseY = (1 - u) * -10
        bee.curX = bee.spawnX
        bee.curY = bee.spawnY + riseY
        SetBeeTransform(bee.curX, bee.curY, scale, alpha, 0.08 * (1 - u), false)

        if bee.elapsed >= BEE_APPEAR_DUR then
            bee.phase = "SUCK"
            bee.elapsed = 0
            if summaryClickBtn then summaryClickBtn:Hide() end
            if summaryHintFS then summaryHintFS:Hide() end
            summaryFrame:SetWidth(bee.sumW)
            summaryFrame:SetHeight(bee.sumH)

            -- Spawn 8 golden pixel motes across the summary card pulled into the bee
            local w = math.max(20, bee.sumRight - bee.sumLeft)
            local h = math.max(20, bee.sumTop - bee.sumBottom)
            local mxDest = bee.spawnX - 6
            local myDest = bee.spawnY + 2
            for i = 1, 8 do
                local fx = ((i - 0.5) / 8)
                local fy = (((i * 3) % 7) + 0.5) / 7
                local sx = bee.sumLeft + w * (0.08 + 0.80 * fx)
                local sy = bee.sumBottom + h * (0.12 + 0.80 * fy)
                SpawnBeeMote("SUCK", sx, sy, mxDest, myDest, 0, 0, 0.28 + (i % 3) * 0.06, (i % 2 == 0) and 5 or 4)
            end
        end

    elseif bee.phase == "SUCK" then
        local u = ns.Clamp(bee.elapsed / BEE_SUCK_DUR, 0, 1)
        local e = u * u * (2.2 - 1.2 * u)
        local sScale = ns.Clamp(1.0 - e * 0.94, 0.06, 1.0)
        local baseAlpha = GetSummaryOpacity()

        if summaryFrame and summaryFrame:IsShown() then
            summaryFrame:SetScale(sScale)
            summaryFrame:ClearAllPoints()
            summaryFrame:SetPoint("BOTTOMRIGHT", UIParent, "BOTTOMLEFT", bee.anchorX / sScale, bee.anchorY / sScale)
            if u > 0.70 then
                summaryFrame:SetAlpha(baseAlpha * ns.Clamp(1 - (u - 0.70) / 0.30, 0, 1))
            else
                summaryFrame:SetAlpha(baseAlpha)
            end
        end

        local pulse = 1.0 + math.sin(u * math.pi) * 0.16
        local leanRot = -0.15 * math.sin(u * math.pi)
        local jitX = math.sin(bee.elapsed * 54) * 1.2
        local jitY = math.cos(bee.elapsed * 48) * 1.2
        bee.curX = bee.spawnX + jitX
        bee.curY = bee.spawnY + jitY
        SetBeeTransform(bee.curX, bee.curY, pulse, 1, leanRot, false)

        if bee.elapsed >= BEE_SUCK_DUR then
            FinishSummaryCapture()
            local ok, targetBtn = CanPlayBeeDelivery()
            local tx, ty
            if ok and targetBtn then
                tx, ty = GetFrameCenterInUISpace(targetBtn)
            end
            if ok and tx and ty then
                bee.startX = bee.spawnX
                bee.startY = bee.spawnY
                bee.endX = tx
                bee.endY = ty
                local dx = tx - bee.startX
                local dy = ty - bee.startY
                local dist = math.sqrt(dx * dx + dy * dy)
                bee.flightDur = ns.Clamp(0.46 + (dist / 1450), 0.50, 0.90)
                bee.facingRight = (dx > 10)
                bee.moteSpawnAcc = 0
                bee.phase = "FLY"
                bee.elapsed = 0
            else
                -- Meter hidden right as slurp finished: poof gently in place
                bee.endX = bee.spawnX
                bee.endY = bee.spawnY
                bee.facingRight = false
                bee.phase = "DEPOSIT"
                bee.elapsed = 0
            end
        end

    elseif bee.phase == "FLY" then
        -- Track target live in case the player drags the Damage Meter mid-flight
        local ok, targetBtn = CanPlayBeeDelivery()
        if ok and targetBtn then
            local tx, ty = GetFrameCenterInUISpace(targetBtn)
            if tx and ty then
                bee.endX = tx
                bee.endY = ty
            end
        end

        local u = ns.Clamp(bee.elapsed / bee.flightDur, 0, 1)
        local t = u * u * (3 - 2 * u)
        local inv = 1 - t

        local dx = bee.endX - bee.startX
        local dy = bee.endY - bee.startY
        local dist = math.sqrt(dx * dx + dy * dy)
        local arcDip = ns.Clamp(dist * 0.25, 36, 125)
        local ctrlX = (bee.startX + bee.endX) * 0.5
        local ctrlY = math.max(26, math.min(bee.startY, bee.endY) - arcDip)

        local bx = inv * inv * bee.startX + 2 * inv * t * ctrlX + t * t * bee.endX
        local by = inv * inv * bee.startY + 2 * inv * t * ctrlY + t * t * bee.endY
        local bob = math.sin(bee.totalElapsed * 26) * 3.5 * math.sin(t * math.pi)
        by = by + bob

        -- Subtle pitch along flight tangent
        local tanX = 2 * inv * (ctrlX - bee.startX) + 2 * t * (bee.endX - ctrlX)
        local tanY = 2 * inv * (ctrlY - bee.startY) + 2 * t * (bee.endY - ctrlY)
        local rot
        if bee.facingRight then
            rot = ns.Clamp(math.atan(tanY / math.max(24, tanX)) * 0.45, -0.36, 0.36)
        else
            rot = ns.Clamp(-math.atan(tanY / math.max(24, -tanX)) * 0.45, -0.36, 0.36)
        end

        bee.curX = bx
        bee.curY = by
        SetBeeTransform(bx, by, 1.0, 1.0, rot, bee.facingRight)

        -- Pixel-y golden sparkle trail behind the bee
        bee.moteSpawnAcc = bee.moteSpawnAcc + dt
        if bee.moteSpawnAcc >= 0.042 then
            bee.moteSpawnAcc = bee.moteSpawnAcc - 0.042
            local trailDir = bee.facingRight and -1 or 1
            local ox = bx + trailDir * 11 + (math.random() - 0.5) * 5
            local oy = by - 2 + (math.random() - 0.5) * 6
            SpawnBeeMote("TRAIL", ox, oy, ox, oy, trailDir * (14 + math.random() * 14), (math.random() - 0.5) * 14, 0.34, (math.random() < 0.45) and 5 or 4)
        end

        if bee.elapsed >= bee.flightDur then
            if ok and ns.DamageMeter and ns.DamageMeter.PlayDepositPulse then
                ns.DamageMeter:PlayDepositPulse()
            end
            for i = 1, 5 do
                local ang = ((i - 1) / 5) * (math.pi * 2) + 0.35
                local spd = 24 + (i % 2) * 12
                SpawnBeeMote("TRAIL", bee.endX, bee.endY, bee.endX, bee.endY, math.cos(ang) * spd, math.sin(ang) * spd + 10, 0.34, 4)
            end
            bee.phase = "DEPOSIT"
            bee.elapsed = 0
        end

    elseif bee.phase == "DEPOSIT" then
        local u = ns.Clamp(bee.elapsed / BEE_DEPOSIT_DUR, 0, 1)
        local e = u * u
        local scale = 1.0 - e * 0.78
        local alpha = 1.0 - e
        local diveRot = (bee.facingRight and -0.45 or 0.45) * e
        SetBeeTransform(bee.endX, bee.endY - e * 6, scale, alpha, diveRot, bee.facingRight)

        if bee.elapsed >= BEE_DEPOSIT_DUR then
            bee.frame:Hide()
            bee.phase = "TRAIL_ONLY"
            bee.elapsed = 0
        end

    elseif bee.phase == "TRAIL_ONLY" then
        if not motesAlive then
            StopBeeAnimation(false)
        end
    end
end

local function StartBeeDelivery()
    if bee.active then return true end
    local ok, targetBtn = CanPlayBeeDelivery()
    if not ok or not targetBtn or not summaryFrame or not summaryFrame:IsShown() then
        return false
    end

    local sL, sR, sT, sB = GetFrameRectInUISpace(summaryFrame)
    local tX, tY = GetFrameCenterInUISpace(targetBtn)
    if not sL or not tX or not tY then
        return false
    end

    EnsureBeeWidgets()
    ClearBeeMotes()

    bee.active = true
    bee.phase = "APPEAR"
    bee.elapsed = 0
    bee.totalElapsed = 0
    bee.moteSpawnAcc = 0
    bee.sumLeft, bee.sumRight, bee.sumTop, bee.sumBottom = sL, sR, sT, sB
    bee.sumW = math.max(120, summaryFrame:GetWidth() or (ns.db and ns.db.summaryWidth) or 228)
    bee.sumH = math.max(44, summaryContentHeight or summaryFrame:GetHeight() or 120)
    bee.anchorX = sR
    bee.anchorY = sB
    bee.spawnX = sR + 6
    bee.spawnY = sB + 6
    bee.curX = bee.spawnX
    bee.curY = bee.spawnY
    bee.endX = tX
    bee.endY = tY
    bee.facingRight = false

    SetBeeTransform(bee.spawnX, bee.spawnY - 10, 0.20, 0, 0.08, false)
    bee.frame:Show()
    bee.driver:SetScript("OnUpdate", OnBeeUpdate)
    return true
end

function CombatSummary:Hide()
    StopBeeAnimation(false)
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
    if bee.active then
        if bee.phase == "APPEAR" and IsCursorHoveringSummary() then
            StopBeeAnimation(true)
            if not noTimeout and summaryHoldElapsed > math.max(0.15, hold - 1.5) then
                summaryHoldElapsed = math.max(0.15, hold - 1.5)
            end
            summaryFrame:SetAlpha(baseAlpha)
            if summaryHintFS then summaryHintFS:SetShown(canClickTL) end
        end
        return
    end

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
        elseif summaryHoldElapsed > hold then
            if StartBeeDelivery() then
                return
            end
            if summaryHoldElapsed > (hold + fade) then
                CombatSummary:Hide()
            else
                summaryFrame:SetAlpha(math.max(0, 1 - ((summaryHoldElapsed - hold) / fade)) * baseAlpha)
            end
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
    summaryLiftY = liftY
    summaryFrame:SetScale(1)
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

    if summaryVisible and lastSummaryArgs and not (bee.active and bee.phase == "SUCK") then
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

function CombatSummary:OnCombatFinalized(report)
    if not report or not report.hasLocalActivity or not ns.db then return end
    local rawProcs = report.mergedProcEntries or report.procEntries or {}
    local rawBuffs = report.mergedBuffEntries or report.buffEntries or {}
    local shownProcs = (ns.db.summaryShowProcs ~= false) and rawProcs or {}
    local shownBuffs = (ns.db.showBuffImpact and ns.db.summaryShowBuffs ~= false) and rawBuffs or {}
    self:Show(report.entries, report.grandTotal, shownProcs, shownBuffs)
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

    StopBeeAnimation(false)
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
        if ns.CombatController and ns.CombatSummary then
            ns.CombatController:RegisterModule({
                key = "combatSummary",
                featureKey = "combatSummary",
                order = 30,
                module = ns.CombatSummary,
            })
        end
    end,
    onSetActive = function(activeFlag)
        if ns.CombatSummary and ns.CombatSummary.SetFeatureActive then
            ns.CombatSummary:SetFeatureActive(activeFlag)
        end
    end,
})
