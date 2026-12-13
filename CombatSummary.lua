local ADDON, ns = ...

--------------------------------------------------------------------------------
-- CombatSummary — Post-Combat Breakdown Popup & BeeDeliveryAnimator (OOP)
--
-- • `BeeDeliveryAnimator`: Self-contained 5-phase bezier flight & sparkle-mote
--   animator decoupled from `DamageMeter` via narrow target/impact callbacks.
-- • `CombatSummaryWindow`: True `self`-method OOP popup window rendering
--   declarative sections (`damage`, `procs`, `buffs`) from finalized `report`.
--------------------------------------------------------------------------------

local FormatNumber = ns.FormatNumber
local ApplyShadow  = ns.ApplyShadow

local SUMMARY_MAX_ROWS   = 12
local SUMMARY_MAX_HEALS  = 6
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

local SECTION_SPECS = {
    { key = "damage",  maxRows = SUMMARY_MAX_ROWS,  headerSize = 12 },
    { key = "healing", maxRows = SUMMARY_MAX_HEALS, headerSize = 11 },
    { key = "procs",   maxRows = SUMMARY_MAX_PROCS, headerSize = 11 },
    { key = "buffs",   maxRows = SUMMARY_MAX_BUFFS, headerSize = 11 },
}

local function GetUIScaleRatio(f)
    local fs = (f and ns.SafeNumber(f:GetEffectiveScale())) or 1
    local us = (UIParent and ns.SafeNumber(UIParent:GetEffectiveScale())) or 1
    if us <= 0 then us = 1 end
    if fs <= 0 then fs = us end
    return fs / us
end

local function GetFrameCenterInUISpace(f)
    if not f then return nil, nil end
    local rawX, rawY = f:GetCenter()
    local cx, cy = ns.SafeNumber(rawX), ns.SafeNumber(rawY)
    if not cx or not cy then return nil, nil end
    local r = GetUIScaleRatio(f)
    return cx * r, cy * r
end

local function GetFrameRectInUISpace(f)
    if not f then return nil end
    local l = ns.SafeNumber(f:GetLeft())
    local r = ns.SafeNumber(f:GetRight())
    local t = ns.SafeNumber(f:GetTop())
    local b = ns.SafeNumber(f:GetBottom())
    if not l or not r or not t or not b then return nil end
    local ratio = GetUIScaleRatio(f)
    return l * ratio, r * ratio, t * ratio, b * ratio
end

local SUMMARY_META_COLOR = { 0.56, 0.61, 0.67 }

local function SafeFontStringWidth(fs, fallback)
    if fs and fs.GetStringWidth then
        local ok, w = pcall(fs.GetStringWidth, fs)
        if ok and not ns.IsSecret(w) and type(w) == "number" and w > 0 then
            return w
        end
    end
    return fallback or 0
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

    sr.metaFS = sr:CreateFontString(nil, "OVERLAY")
    sr.metaFS:SetFont(ns.GetFontPath(), 10, ns.GetOutlineFlag())
    sr.metaFS:SetJustifyH("RIGHT")
    sr.metaFS:SetWordWrap(false)
    sr.metaFS:SetPoint("RIGHT", sr, "RIGHT", -2, 0)
    sr.metaFS:Hide()

    sr.valFS = sr:CreateFontString(nil, "OVERLAY")
    sr.valFS:SetFont(ns.GetFontPath(), 12, ns.GetOutlineFlag())
    sr.valFS:SetJustifyH("RIGHT")
    sr.valFS:SetWordWrap(false)
    sr.valFS:SetPoint("RIGHT", sr, "RIGHT", -2, 0)

    sr.nameFS:SetPoint("LEFT", sr.icon, "RIGHT", 5, 0)

    return sr
end

local function CreateSummaryHeader(parent, size)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    fs:SetFont(ns.GetFontPath(), size, ns.GetOutlineFlag())
    fs:SetJustifyH("LEFT")
    fs:SetWordWrap(false)
    fs:Hide()
    return fs
end

--------------------------------------------------------------------------------
-- BeeDeliveryAnimator Class (Appear -> Suck Up Summary -> Fly -> Deposit)
--------------------------------------------------------------------------------
local BeeDeliveryAnimator = ns.Class("BeeDeliveryAnimator")
ns.BeeDeliveryAnimator = BeeDeliveryAnimator

function BeeDeliveryAnimator:Init(callbacks)
    local cb = callbacks or {}
    self.getDepositTarget  = cb.getDepositTarget
    self.onDepositImpact   = cb.onDepositImpact
    self.onBeginSuck       = cb.onBeginSuck
    self.onCaptureFinished = cb.onCaptureFinished
    self.onRestoreSummary  = cb.onRestoreSummary
    self.getSummaryOpacity = cb.getSummaryOpacity

    self.active       = false
    self.phase        = nil
    self.elapsed      = 0
    self.totalElapsed = 0
    self.moteSpawnAcc = 0
    self.frame        = nil
    self.tex          = nil
    self.moteLayer    = nil
    self.motes        = {}
    self.driver       = nil
    self.summaryFrame = nil

    local anim = self
    self.onUpdateFn = function(_, dt)
        anim:OnUpdate(dt)
    end
end

function BeeDeliveryAnimator:IsActive()
    return self.active == true
end

function BeeDeliveryAnimator:GetPhase()
    return self.phase
end

function BeeDeliveryAnimator:ResolveTarget()
    if not ns.db or ns.db.summaryBeeAnim == false then return false, nil end
    local target = self.getDepositTarget and self.getDepositTarget() or nil
    if not target then return false, nil end
    return true, target
end

function BeeDeliveryAnimator:EnsureWidgets()
    if self.frame then return end

    local ml = CreateFrame("Frame", nil, UIParent)
    ml:SetAllPoints(UIParent)
    ml:SetFrameStrata("DIALOG")
    ml:SetFrameLevel(55)
    ml:EnableMouse(false)
    ml:Hide()
    self.moteLayer = ml

    for i = 1, BEE_MOTE_POOL_SIZE do
        local tex = ml:CreateTexture(nil, "OVERLAY")
        tex:SetTexture("Interface\\Buttons\\WHITE8x8")
        tex:SetSize(4, 4)
        tex:Hide()
        self.motes[i] = { tex = tex, active = false }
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
    self.frame = f
    self.tex = t
    self.driver = CreateFrame("Frame")
end

function BeeDeliveryAnimator:ClearMotes()
    for i = 1, #self.motes do
        local m = self.motes[i]
        m.active = false
        if m.tex then m.tex:Hide() end
    end
    if self.moteLayer then self.moteLayer:Hide() end
end

function BeeDeliveryAnimator:SpawnMote(mode, x0, y0, x1, y1, vx, vy, dur, size)
    if not self.moteLayer then return end
    for i = 1, #self.motes do
        local m = self.motes[i]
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
            m.tex:SetPoint("CENTER", self.moteLayer, "BOTTOMLEFT", x0, y0)
            m.tex:SetAlpha(0.95)
            m.tex:Show()
            self.moteLayer:Show()
            return
        end
    end
end

function BeeDeliveryAnimator:UpdateMotes(dt)
    local anyAlive = false
    for i = 1, #self.motes do
        local m = self.motes[i]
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
                m.tex:SetPoint("CENTER", self.moteLayer, "BOTTOMLEFT", px, py)
                m.tex:SetAlpha(ns.Clamp(a, 0, 1))
            end
        end
    end
    if not anyAlive and self.moteLayer then
        self.moteLayer:Hide()
    end
    return anyAlive
end

function BeeDeliveryAnimator:SetTransform(x, y, scale, alpha, rotRad, facingRight)
    if not self.frame or not self.tex then return end
    local s = ns.Clamp(scale or 1, 0.08, 2.0)
    local sz = BEE_SIZE * s
    self.frame:SetSize(sz, sz)
    self.frame:ClearAllPoints()
    self.frame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x, y)
    self.frame:SetAlpha(ns.Clamp(alpha or 1, 0, 1))
    if facingRight then
        self.tex:SetTexCoord(1, 0, 0, 1)
    else
        self.tex:SetTexCoord(0, 1, 0, 1)
    end
    if self.tex.SetRotation then
        self.tex:SetRotation(rotRad or 0)
    end
end

function BeeDeliveryAnimator:Stop(restoreSummaryVisible)
    if not self.active then return end
    self.active = false
    self.phase = nil
    self.elapsed = 0
    self.totalElapsed = 0
    self.moteSpawnAcc = 0
    self.summaryFrame = nil
    if self.driver then
        self.driver:SetScript("OnUpdate", nil)
    end
    if self.frame then
        self.frame:Hide()
        self.frame:SetAlpha(1)
        if self.tex and self.tex.SetRotation then
            self.tex:SetRotation(0)
        end
    end
    self:ClearMotes()
    if self.onRestoreSummary then
        self.onRestoreSummary(restoreSummaryVisible == true)
    end
end

function BeeDeliveryAnimator:Start(summaryFrame, contentHeight)
    if self.active then return true end
    local ok, targetBtn = self:ResolveTarget()
    if not ok or not targetBtn or not summaryFrame or not summaryFrame:IsShown() then
        return false
    end

    local sL, sR, sT, sB = GetFrameRectInUISpace(summaryFrame)
    local tX, tY = GetFrameCenterInUISpace(targetBtn)
    if not sL or not tX or not tY then
        return false
    end

    self:EnsureWidgets()
    self:ClearMotes()

    self.active = true
    self.phase = "APPEAR"
    self.elapsed = 0
    self.totalElapsed = 0
    self.moteSpawnAcc = 0
    self.summaryFrame = summaryFrame
    self.sumLeft, self.sumRight, self.sumTop, self.sumBottom = sL, sR, sT, sB
    self.sumW = math.max(120, summaryFrame:GetWidth() or (ns.db and ns.db.summaryWidth) or 228)
    self.sumH = math.max(44, contentHeight or summaryFrame:GetHeight() or 120)
    self.anchorX = sR
    self.anchorY = sB
    self.spawnX = sR + 6
    self.spawnY = sB + 6
    self.curX = self.spawnX
    self.curY = self.spawnY
    self.endX = tX
    self.endY = tY
    self.facingRight = false

    self:SetTransform(self.spawnX, self.spawnY - 10, 0.20, 0, 0.08, false)
    self.frame:Show()
    self.driver:SetScript("OnUpdate", self.onUpdateFn)
    return true
end

function BeeDeliveryAnimator:OnUpdate(dt)
    if not self.active then
        if self.driver then self.driver:SetScript("OnUpdate", nil) end
        return
    end
    if dt > 0.08 then dt = 0.08 end
    self.elapsed = self.elapsed + dt
    self.totalElapsed = self.totalElapsed + dt
    local motesAlive = self:UpdateMotes(dt)
    local sumFrame = self.summaryFrame

    if self.phase == "APPEAR" then
        if not sumFrame or not sumFrame:IsShown() then
            self:Stop(false)
            return
        end
        local u = ns.Clamp(self.elapsed / BEE_APPEAR_DUR, 0, 1)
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
        self.curX = self.spawnX
        self.curY = self.spawnY + riseY
        self:SetTransform(self.curX, self.curY, scale, alpha, 0.08 * (1 - u), false)

        if self.elapsed >= BEE_APPEAR_DUR then
            self.phase = "SUCK"
            self.elapsed = 0
            if self.onBeginSuck then self.onBeginSuck() end
            sumFrame:SetWidth(self.sumW)
            sumFrame:SetHeight(self.sumH)

            local w = math.max(20, self.sumRight - self.sumLeft)
            local h = math.max(20, self.sumTop - self.sumBottom)
            local mxDest = self.spawnX - 6
            local myDest = self.spawnY + 2
            for i = 1, 8 do
                local fx = ((i - 0.5) / 8)
                local fy = (((i * 3) % 7) + 0.5) / 7
                local sx = self.sumLeft + w * (0.08 + 0.80 * fx)
                local sy = self.sumBottom + h * (0.12 + 0.80 * fy)
                self:SpawnMote("SUCK", sx, sy, mxDest, myDest, 0, 0, 0.28 + (i % 3) * 0.06, (i % 2 == 0) and 5 or 4)
            end
        end

    elseif self.phase == "SUCK" then
        local u = ns.Clamp(self.elapsed / BEE_SUCK_DUR, 0, 1)
        local e = u * u * (2.2 - 1.2 * u)
        local sScale = ns.Clamp(1.0 - e * 0.94, 0.06, 1.0)
        local baseAlpha = self.getSummaryOpacity and self.getSummaryOpacity() or 1.0

        if sumFrame and sumFrame:IsShown() then
            sumFrame:SetScale(sScale)
            sumFrame:ClearAllPoints()
            sumFrame:SetPoint("BOTTOMRIGHT", UIParent, "BOTTOMLEFT", self.anchorX / sScale, self.anchorY / sScale)
            if u > 0.70 then
                sumFrame:SetAlpha(baseAlpha * ns.Clamp(1 - (u - 0.70) / 0.30, 0, 1))
            else
                sumFrame:SetAlpha(baseAlpha)
            end
        end

        local pulse = 1.0 + math.sin(u * math.pi) * 0.16
        local leanRot = -0.15 * math.sin(u * math.pi)
        local jitX = math.sin(self.elapsed * 54) * 1.2
        local jitY = math.cos(self.elapsed * 48) * 1.2
        self.curX = self.spawnX + jitX
        self.curY = self.spawnY + jitY
        self:SetTransform(self.curX, self.curY, pulse, 1, leanRot, false)

        if self.elapsed >= BEE_SUCK_DUR then
            if self.onCaptureFinished then self.onCaptureFinished() end
            local ok, targetBtn = self:ResolveTarget()
            local tx, ty
            if ok and targetBtn then
                tx, ty = GetFrameCenterInUISpace(targetBtn)
            end
            if ok and tx and ty then
                self.startX = self.spawnX
                self.startY = self.spawnY
                self.endX = tx
                self.endY = ty
                local dx = tx - self.startX
                local dy = ty - self.startY
                local dist = math.sqrt(dx * dx + dy * dy)
                self.flightDur = ns.Clamp(0.46 + (dist / 1450), 0.50, 0.90)
                self.facingRight = (dx > 10)
                self.moteSpawnAcc = 0
                self.phase = "FLY"
                self.elapsed = 0
            else
                self.endX = self.spawnX
                self.endY = self.spawnY
                self.facingRight = false
                self.phase = "DEPOSIT"
                self.elapsed = 0
            end
        end

    elseif self.phase == "FLY" then
        local ok, targetBtn = self:ResolveTarget()
        if ok and targetBtn then
            local tx, ty = GetFrameCenterInUISpace(targetBtn)
            if tx and ty then
                self.endX = tx
                self.endY = ty
            end
        end

        local u = ns.Clamp(self.elapsed / self.flightDur, 0, 1)
        local t = u * u * (3 - 2 * u)
        local inv = 1 - t

        local dx = self.endX - self.startX
        local dy = self.endY - self.startY
        local dist = math.sqrt(dx * dx + dy * dy)
        local arcDip = ns.Clamp(dist * 0.25, 36, 125)
        local ctrlX = (self.startX + self.endX) * 0.5
        local ctrlY = math.max(26, math.min(self.startY, self.endY) - arcDip)

        local bx = inv * inv * self.startX + 2 * inv * t * ctrlX + t * t * self.endX
        local by = inv * inv * self.startY + 2 * inv * t * ctrlY + t * t * self.endY
        local bob = math.sin(self.totalElapsed * 26) * 3.5 * math.sin(t * math.pi)
        by = by + bob

        local tanX = 2 * inv * (ctrlX - self.startX) + 2 * t * (self.endX - ctrlX)
        local tanY = 2 * inv * (ctrlY - self.startY) + 2 * t * (self.endY - ctrlY)
        local rot
        if self.facingRight then
            rot = ns.Clamp(math.atan(tanY / math.max(24, tanX)) * 0.45, -0.36, 0.36)
        else
            rot = ns.Clamp(-math.atan(tanY / math.max(24, -tanX)) * 0.45, -0.36, 0.36)
        end

        self.curX = bx
        self.curY = by
        self:SetTransform(bx, by, 1.0, 1.0, rot, self.facingRight)

        self.moteSpawnAcc = self.moteSpawnAcc + dt
        if self.moteSpawnAcc >= 0.042 then
            self.moteSpawnAcc = self.moteSpawnAcc - 0.042
            local trailDir = self.facingRight and -1 or 1
            local ox = bx + trailDir * 11 + (math.random() - 0.5) * 5
            local oy = by - 2 + (math.random() - 0.5) * 6
            self:SpawnMote("TRAIL", ox, oy, ox, oy, trailDir * (14 + math.random() * 14), (math.random() - 0.5) * 14, 0.34, (math.random() < 0.45) and 5 or 4)
        end

        if self.elapsed >= self.flightDur then
            if ok and self.onDepositImpact then
                self.onDepositImpact()
            end
            for i = 1, 5 do
                local ang = ((i - 1) / 5) * (math.pi * 2) + 0.35
                local spd = 24 + (i % 2) * 12
                self:SpawnMote("TRAIL", self.endX, self.endY, self.endX, self.endY, math.cos(ang) * spd, math.sin(ang) * spd + 10, 0.34, 4)
            end
            self.phase = "DEPOSIT"
            self.elapsed = 0
        end

    elseif self.phase == "DEPOSIT" then
        local u = ns.Clamp(self.elapsed / BEE_DEPOSIT_DUR, 0, 1)
        local e = u * u
        local scale = 1.0 - e * 0.78
        local alpha = 1.0 - e
        local diveRot = (self.facingRight and -0.45 or 0.45) * e
        self:SetTransform(self.endX, self.endY - e * 6, scale, alpha, diveRot, self.facingRight)

        if self.elapsed >= BEE_DEPOSIT_DUR then
            self.frame:Hide()
            self.phase = "TRAIL_ONLY"
            self.elapsed = 0
        end

    elseif self.phase == "TRAIL_ONLY" then
        if not motesAlive then
            self:Stop(false)
        end
    end
end

--------------------------------------------------------------------------------
-- CombatSummaryWindow Class (Zero File-Level Singleton Aliases)
--------------------------------------------------------------------------------
local CombatSummaryWindow = ns.Class("CombatSummaryWindow")
ns.CombatSummaryWindow = CombatSummaryWindow

function CombatSummaryWindow:Init()
    self.ui = {
        sumAnchor       = nil,
        overlay         = nil,
        summaryFrame    = nil,
        summaryBg       = nil,
        summaryEdges    = nil,
        sections        = {}, -- [sectionKey] = { header = FontString, rows = {} }
        summaryClickBtn = nil,
        summaryHintFS   = nil,
    }
    self.rt = {
        summaryVisible            = false,
        summaryUpdating           = false,
        summaryHoldElapsed        = 0,
        summaryContentHeight      = 0,
        summaryLiftY              = 0,
        lastSummaryArgs           = nil,
        lastHintText              = nil,
        pendingSummaryPassthrough = false,
    }

    local win = self
    self.onUpdateFn = function(_, dt)
        win:OnSummaryUpdate(dt)
    end
    self.beeAnimator = BeeDeliveryAnimator:New({
        getDepositTarget = function()
            if ns.IsFeatureActive("damageMeter") and ns.DamageMeter and ns.DamageMeter.GetDepositTarget then
                return ns.DamageMeter:GetDepositTarget()
            end
            return nil
        end,
        onDepositImpact = function()
            if ns.IsFeatureActive("damageMeter") and ns.DamageMeter and ns.DamageMeter.PlayDepositPulse then
                ns.DamageMeter:PlayDepositPulse()
            end
        end,
        onBeginSuck = function()
            if win.ui.summaryClickBtn then win.ui.summaryClickBtn:Hide() end
            win:SetFooterHint(nil)
        end,
        onCaptureFinished = function()
            win:FinishSummaryCapture()
        end,
        onRestoreSummary = function(restoreVisible)
            win:RestoreSummaryGeometry()
            if restoreVisible and win.rt.summaryVisible and win.ui.summaryFrame then
                win.ui.summaryFrame:SetAlpha(win:GetSummaryOpacity())
                win.ui.summaryFrame:Show()
                if win.ui.summaryClickBtn then
                    win.ui.summaryClickBtn:SetShown(win:IsTimelineClickable())
                end
            end
        end,
        getSummaryOpacity = function()
            return win:GetSummaryOpacity()
        end,
    })
end

function CombatSummaryWindow:ApplyRightClickPassthrough()
    local btn = self.ui.summaryClickBtn
    if not btn or not btn.SetPassThroughButtons then return end
    if ns.IsInCombatLockdown() then
        self.rt.pendingSummaryPassthrough = true
        return
    end
    self.rt.pendingSummaryPassthrough = false
    pcall(btn.SetPassThroughButtons, btn, "RightButton")
end

function CombatSummaryWindow:IsTimelineClickable()
    return (ns.db == nil or ns.db.summaryClickTimeline ~= false)
        and ns.IsServiceActive("timeline")
        and not (self.ui.overlay and self.ui.overlay:IsUnlocked())
end

function CombatSummaryWindow:GetSummaryOpacity()
    return ns.Clamp((ns.db and ns.db.summaryOpacity) or 1.0, 0.15, 1.0)
end

function CombatSummaryWindow:StopUpdatingIfIdle()
    if self.rt.summaryUpdating and not self.rt.summaryVisible and self.ui.sumAnchor then
        self.rt.summaryUpdating = false
        self.ui.sumAnchor:SetScript("OnUpdate", nil)
    end
end

function CombatSummaryWindow:EnsureUpdating()
    if not self.rt.summaryUpdating and self.ui.sumAnchor and self.rt.summaryVisible then
        self.rt.summaryUpdating = true
        self.ui.sumAnchor:SetScript("OnUpdate", self.onUpdateFn)
    end
end

function CombatSummaryWindow:RestoreSummaryGeometry()
    local frame, anchor = self.ui.summaryFrame, self.ui.sumAnchor
    if not frame or not anchor then return end
    local liftY = self.rt.summaryLiftY or 0
    frame:SetScale(1)
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", anchor, "TOPLEFT", 0, liftY)
    frame:SetPoint("TOPRIGHT", anchor, "TOPRIGHT", 0, liftY)
    if self.rt.summaryContentHeight and self.rt.summaryContentHeight > 0 then
        frame:SetHeight(self.rt.summaryContentHeight)
    end
end

function CombatSummaryWindow:FinishSummaryCapture()
    self.rt.summaryVisible = false
    self.rt.summaryHoldElapsed = 0
    self.rt.lastSummaryArgs = nil
    if self.ui.summaryClickBtn then self.ui.summaryClickBtn:Hide() end
    self:SetFooterHint(nil)
    self:RestoreSummaryGeometry()
    if self.ui.summaryFrame then
        self.ui.summaryFrame:Hide()
        self.ui.summaryFrame:SetAlpha(1)
    end
    self:StopUpdatingIfIdle()
end

function CombatSummaryWindow:Hide()
    self.beeAnimator:Stop(false)
    self.rt.summaryVisible = false
    self.rt.summaryHoldElapsed = 0
    self.rt.summaryContentHeight = 0
    self.rt.lastSummaryArgs = nil
    if self.ui.summaryClickBtn then self.ui.summaryClickBtn:Hide() end
    self:SetFooterHint(nil)
    if self.ui.summaryFrame then
        self.ui.summaryFrame:Hide()
        self.ui.summaryFrame:SetAlpha(1)
    end
    self:StopUpdatingIfIdle()
end

function CombatSummaryWindow:IsCursorHovering()
    local frame = self.ui.summaryFrame
    if not self.rt.summaryVisible or not frame or not frame:IsShown() then return false end
    if self.ui.overlay and self.ui.overlay:IsUnlocked() then return false end
    if IsMouselooking then
        local okM, looking = pcall(IsMouselooking)
        if okM and ns.SafeBool(looking) then return false end
    end

    local left   = ns.SafeNumber(frame:GetLeft())
    local right  = ns.SafeNumber(frame:GetRight())
    local top    = ns.SafeNumber(frame:GetTop())
    local bottom = ns.SafeNumber(frame:GetBottom())
    if not left or not right or not top or not bottom then return false end

    local h = math.max(self.rt.summaryContentHeight or 40, 40)
    if h > (top - bottom) then
        bottom = top - h
    end

    local scale = ns.SafeNumber(frame:GetEffectiveScale())
    if not scale or scale <= 0 then scale = 1 end
    local rawX, rawY = GetCursorPosition()
    local cx = ns.SafeNumber(rawX)
    local cy = ns.SafeNumber(rawY)
    if not cx or not cy then return false end
    cx = cx / scale
    cy = cy / scale

    return cx >= left and cx <= right and cy >= bottom and cy <= top
end

function CombatSummaryWindow:SetFooterHint(text)
    local fs = self.ui.summaryHintFS
    if not fs then return end
    if not text or text == "" then
        if self.rt.lastHintText ~= nil then
            self.rt.lastHintText = nil
            fs:SetText("")
        end
        fs:Hide()
        return
    end
    if self.rt.lastHintText ~= text then
        self.rt.lastHintText = text
        fs:SetText(text)
    end
    fs:Show()
end

function CombatSummaryWindow:SyncFooterHint(isHovered)
    local rawHold = (ns.db and ns.db.summaryHoldTime) or 8.0
    local noTimeout = (rawHold <= 0) or (rawHold >= ns.SUMMARY_NO_TIMEOUT)
    if isHovered then
        self:SetFooterHint(self:IsTimelineClickable() and "Click for timeline" or nil)
    else
        self:SetFooterHint((not noTimeout) and "Hover to pause" or nil)
    end
end

function CombatSummaryWindow:OnSummaryUpdate(dt)
    local frame = self.ui.summaryFrame
    if not self.rt.summaryVisible or not frame or not frame:IsShown() then
        self:StopUpdatingIfIdle()
        return
    end

    local db = ns.db
    local rawHold = (db and db.summaryHoldTime) or 8.0
    local noTimeout = (rawHold <= 0) or (rawHold >= ns.SUMMARY_NO_TIMEOUT)
    local hold = math.max(2.0, rawHold)
    local fade = 0.80
    local baseAlpha = self:GetSummaryOpacity()

    if self.beeAnimator:IsActive() then
        if self.beeAnimator:GetPhase() == "APPEAR" and self:IsCursorHovering() then
            self.beeAnimator:Stop(true)
            if not noTimeout and self.rt.summaryHoldElapsed > math.max(0.15, hold - 1.5) then
                self.rt.summaryHoldElapsed = math.max(0.15, hold - 1.5)
            end
            frame:SetAlpha(baseAlpha)
            self:SyncFooterHint(true)
        end
        return
    end

    if self:IsCursorHovering() then
        if not noTimeout and self.rt.summaryHoldElapsed > math.max(0.15, hold - 1.5) then
            self.rt.summaryHoldElapsed = math.max(0.15, hold - 1.5)
        end
        frame:SetAlpha(baseAlpha)
        self:SyncFooterHint(true)
    else
        self:SyncFooterHint(false)
        self.rt.summaryHoldElapsed = self.rt.summaryHoldElapsed + dt
        if self.rt.summaryHoldElapsed < 0.15 then
            frame:SetAlpha((self.rt.summaryHoldElapsed / 0.15) * baseAlpha)
        elseif noTimeout then
            frame:SetAlpha(baseAlpha)
        elseif self.rt.summaryHoldElapsed > hold then
            if self.beeAnimator:Start(frame, self.rt.summaryContentHeight) then
                return
            end
            if self.rt.summaryHoldElapsed > (hold + fade) then
                self:Hide()
            else
                frame:SetAlpha(math.max(0, 1 - ((self.rt.summaryHoldElapsed - hold) / fade)) * baseAlpha)
            end
        else
            frame:SetAlpha(baseAlpha)
        end
    end
end

function CombatSummaryWindow:RenderSection(sectionKey, maxShown, items, y, padX, opts)
    local sec = self.ui.sections[sectionKey]
    if not sec then return y end
    local headerFS, headerMetaFS, rowPool = sec.header, sec.headerMeta, sec.rows
    local maxPool = #rowPool

    if not items or #items == 0 or maxShown <= 0 then
        headerFS:Hide()
        if headerMetaFS then headerMetaFS:Hide() end
        for i = 1, maxPool do
            rowPool[i]:Hide()
        end
        return y
    end

    local metaFontSize = opts.metaFontSize or math.max(9, (opts.rowFontSize or 13) - 3)

    headerFS:ClearAllPoints()
    headerFS:SetPoint("TOPLEFT", self.ui.summaryFrame, "TOPLEFT", padX, y)
    headerFS:SetFont(opts.fontPath, opts.headerSize, opts.outlineFlag)
    ApplyShadow(headerFS, opts.shadow)
    headerFS:SetTextColor(opts.headerColor[1], opts.headerColor[2], opts.headerColor[3], 0.95)
    headerFS:SetText(opts.headerText)
    headerFS:Show()

    local headerMetaText = opts.headerMetaText
    if headerMetaFS and headerMetaText and headerMetaText ~= "" then
        headerMetaFS:ClearAllPoints()
        headerMetaFS:SetWidth(0)
        headerMetaFS:SetFont(opts.fontPath, metaFontSize, opts.outlineFlag)
        ApplyShadow(headerMetaFS, opts.shadow)
        headerMetaFS:SetTextColor(SUMMARY_META_COLOR[1], SUMMARY_META_COLOR[2], SUMMARY_META_COLOR[3], 0.92)
        headerMetaFS:SetText(headerMetaText)

        local hdrW = SafeFontStringWidth(headerFS, opts.headerSize * 6)
        local metaW = SafeFontStringWidth(headerMetaFS, metaFontSize * 7)
        if (hdrW + metaW + 8) <= opts.totalW then
            headerMetaFS:SetJustifyH("RIGHT")
            headerMetaFS:SetPoint("TOPRIGHT", self.ui.summaryFrame, "TOPRIGHT", -padX, y - math.max(0, opts.headerSize - metaFontSize - 1))
            headerMetaFS:Show()
            y = y - (opts.headerSize + 7)
        else
            headerMetaFS:SetJustifyH("LEFT")
            headerMetaFS:SetPoint("TOPLEFT", self.ui.summaryFrame, "TOPLEFT", padX + 1, y - (opts.headerSize + 2))
            headerMetaFS:SetWidth(opts.totalW - 2)
            headerMetaFS:Show()
            y = y - (opts.headerSize + metaFontSize + 9)
        end
    else
        if headerMetaFS then
            headerMetaFS:SetText("")
            headerMetaFS:Hide()
        end
        y = y - (opts.headerSize + 7)
    end

    local count = math.min(#items, math.min(maxPool, maxShown))

    for i = 1, maxPool do
        local sr = rowPool[i]
        if i <= count then
            local entry = items[i]
            local col, valStr, frac, metaStr = opts.describeEntry(entry)

            sr:ClearAllPoints()
            sr:SetPoint("TOPLEFT", self.ui.summaryFrame, "TOPLEFT", padX, y)
            sr:SetPoint("TOPRIGHT", self.ui.summaryFrame, "TOPRIGHT", -padX, y)
            sr:SetHeight(opts.rowH)

            sr.bar:SetWidth(math.max(2, math.floor(opts.totalW * frac + 0.5)))
            sr.bar:SetColorTexture(col[1], col[2], col[3], opts.barAlpha or 0.16)

            sr.nameFS:SetFont(opts.fontPath, opts.rowFontSize, opts.outlineFlag)
            sr.valFS:SetFont(opts.fontPath, opts.rowFontSize, opts.outlineFlag)
            sr.metaFS:SetFont(opts.fontPath, metaFontSize, opts.outlineFlag)
            ApplyShadow(sr.nameFS, opts.shadow)
            ApplyShadow(sr.valFS, opts.shadow)
            ApplyShadow(sr.metaFS, opts.shadow)

            sr.valFS:SetTextColor(col[1], col[2], col[3], 1)
            sr.valFS:SetText(valStr)

            local hasMeta = (metaStr ~= nil and metaStr ~= "")
            sr.valFS:ClearAllPoints()
            if hasMeta then
                sr.metaFS:SetTextColor(SUMMARY_META_COLOR[1], SUMMARY_META_COLOR[2], SUMMARY_META_COLOR[3], 0.92)
                sr.metaFS:SetText(metaStr)
                sr.metaFS:ClearAllPoints()
                sr.metaFS:SetPoint("RIGHT", sr, "RIGHT", -2, 0)
                sr.metaFS:Show()
                sr.valFS:SetPoint("RIGHT", sr.metaFS, "LEFT", -4, 0)
            else
                sr.metaFS:SetText("")
                sr.metaFS:Hide()
                sr.valFS:SetPoint("RIGHT", sr, "RIGHT", -2, 0)
            end

            local hasIcon = (not ns.IsSecret(entry.icon)) and (entry.icon ~= nil)
            sr.icon:SetSize(opts.iconSize, opts.iconSize)
            sr.nameFS:ClearAllPoints()
            local leftUsed
            if hasIcon then
                sr.icon:SetTexture(entry.icon)
                sr.icon:Show()
                sr.nameFS:SetPoint("LEFT", sr.icon, "RIGHT", 5, 0)
                leftUsed = 2 + opts.iconSize + 5
            else
                sr.icon:Hide()
                sr.nameFS:SetPoint("LEFT", sr, "LEFT", 2, 0)
                leftUsed = 2
            end

            local valW = SafeFontStringWidth(sr.valFS, opts.rowFontSize * 3.5)
            local metaW = hasMeta and (SafeFontStringWidth(sr.metaFS, metaFontSize * 5.0) + 4) or 0
            local availNameW = math.max(18, opts.totalW - leftUsed - (2 + metaW + valW + 5))
            sr.nameFS:SetWidth(availNameW)

            sr.nameFS:SetTextColor(0.92, 0.94, 0.96, 0.95)
            sr.nameFS:SetText(entry.name or opts.defaultName)

            sr:Show()
            y = y - (opts.rowH + 2)
        else
            sr:Hide()
        end
    end

    return y
end

function CombatSummaryWindow:PaintBackdrop()
    local ui = self.ui
    if not ui.summaryFrame or not ui.summaryBg or not ui.summaryEdges or not ns.db then return end
    local th = ns.GetTheme()
    local bgAlpha = ns.Clamp(ns.db.summaryBgAlpha or 0, 0, 0.96)
    ui.summaryBg:SetColorTexture(th.bg[1], th.bg[2], th.bg[3], bgAlpha)
    ns.UI.SetEdgesColor(ui.summaryEdges, th.line, bgAlpha > 0.05 and math.min(0.95, bgAlpha + 0.15) or 0)
end

function CombatSummaryWindow:RenderContents(entries, grandTotal, procEntries, buffEntries, healEntries, healTotal, manaStats)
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
    local outerW = math.max(160, self.ui.sumAnchor:GetWidth())
    local innerW = math.max(120, outerW - padX * 2)
    local maxAbilities = ns.Clamp(db.summaryMaxAbilities or 8, 3, SUMMARY_MAX_ROWS)

    local hasDmg = type(entries) == "table" and #entries > 0 and grandTotal and grandTotal > 0
    local hasHeals = (db.summaryShowHealing ~= false) and type(healEntries) == "table" and #healEntries > 0 and healTotal and healTotal > 0
    local hasProcs = (db.summaryShowProcs ~= false) and type(procEntries) == "table" and #procEntries > 0
    local hasBuffs = db.showBuffImpact and (db.summaryShowBuffs ~= false) and type(buffEntries) == "table" and #buffEntries > 0
    local showEff = (db.showManaEfficiency ~= false)

    local dmgManaTot = manaStats and ns.SafeNumber(manaStats.dmgManaTotal) or nil
    if not dmgManaTot and hasDmg then
        dmgManaTot = 0
        for i = 1, #entries do
            dmgManaTot = dmgManaTot + (ns.SafeNumber(entries[i].manaSpent) or 0)
        end
    end
    local healManaTot = manaStats and ns.SafeNumber(manaStats.healManaTotal) or nil
    local overhealTot = manaStats and ns.SafeNumber(manaStats.overhealTotal) or nil
    local wastedManaTot = manaStats and ns.SafeNumber(manaStats.wastedManaTotal) or nil
    if hasHeals and (not healManaTot or not overhealTot or not wastedManaTot) then
        healManaTot = 0
        overhealTot = 0
        wastedManaTot = 0
        for i = 1, #healEntries do
            local he = healEntries[i]
            healManaTot = healManaTot + (ns.SafeNumber(he.manaSpent) or 0)
            overhealTot = overhealTot + (ns.SafeNumber(he.overheal) or 0)
            wastedManaTot = wastedManaTot + (ns.SafeNumber(he.wastedMana) or 0)
        end
    end

    self:PaintBackdrop()

    local y = padTop
    local metaFontSize = math.max(9, rowFontSize - 3)
    local sharedOpts = {
        fontPath     = fontPath,
        outlineFlag  = outlineFlag,
        shadow       = db.shadow,
        rowFontSize  = rowFontSize,
        metaFontSize = metaFontSize,
        headerSize   = headerSize,
        rowH         = rowH,
        iconSize     = iconSize,
        totalW       = innerW,
    }

    if hasDmg then
        local topVal = math.max(1, entries[1].total or grandTotal)
        local dmgHeader = "Combat  |cffffffff" .. (FormatNumber(grandTotal) or "0") .. "|r"
        local dmgHeaderMeta = nil
        if showEff and dmgManaTot and dmgManaTot > 0 then
            local effStr = ns.FormatManaEfficiency(grandTotal, dmgManaTot, false, false)
            if effStr then
                dmgHeaderMeta = "(" .. effStr .. ")"
            end
        end
        sharedOpts.headerColor = th.accent
        sharedOpts.headerText = dmgHeader
        sharedOpts.headerMetaText = dmgHeaderMeta
        sharedOpts.defaultName = "Attack"
        sharedOpts.barAlpha = 0.17
        sharedOpts.describeEntry = function(e)
            local pct = math.floor((e.total / grandTotal) * 100 + 0.5)
            local frac = ns.Clamp(e.total / topVal, 0.04, 1)
            local col = ns.ResolveSchoolColor(e.school, db.colors.damage)
            local valTxt = string.format("%s |cff9aa3ad%d%%|r", FormatNumber(e.total) or "0", pct)
            local metaTxt = nil
            if showEff and (e.manaSpent or 0) > 0 then
                local rowEff = ns.FormatManaEfficiency(e.total, e.manaSpent, false, true)
                if rowEff then
                    metaTxt = "(" .. rowEff .. ")"
                end
            end
            return col, valTxt, frac, metaTxt
        end
        y = self:RenderSection("damage", maxAbilities, entries, y, padX, sharedOpts)
    else
        self:RenderSection("damage", 0, nil, y, padX, sharedOpts)
    end

    if hasHeals then
        if hasDmg then y = y - 7 end
        local healCol = (db.colors and db.colors.heal) or ns.DEFAULTS.colors.heal
        local topHeal = math.max(1, healEntries[1].total or healTotal)
        local healHeader = "Healing  |cffffffff" .. (FormatNumber(healTotal) or "0") .. "|r"
        local healHeaderMeta = nil
        if showEff then
            local rawHealTot = healTotal + (overhealTot or 0)
            local ohPct = (rawHealTot > 0 and (overhealTot or 0) > 0) and math.floor(((overhealTot / rawHealTot) * 100) + 0.5) or 0
            local hEffStr = (healManaTot and healManaTot > 0) and ns.FormatManaEfficiency(healTotal, healManaTot, true, true) or nil
            local parts = {}
            if hEffStr then
                parts[#parts + 1] = hEffStr
            end
            if ohPct > 0 then
                local wastePart = ((wastedManaTot or 0) > 0) and (", -" .. (FormatNumber(wastedManaTot) or "0") .. " MP") or ""
                parts[#parts + 1] = string.format("%d%% OH%s", ohPct, wastePart)
            end
            if #parts > 0 then
                healHeaderMeta = "(" .. table.concat(parts, " • ") .. ")"
            end
        end
        sharedOpts.headerColor = healCol
        sharedOpts.headerText = healHeader
        sharedOpts.headerMetaText = healHeaderMeta
        sharedOpts.defaultName = "Heal"
        sharedOpts.barAlpha = 0.16
        sharedOpts.describeEntry = function(he)
            local ht = he.total or 0
            local hPct = math.floor((ht / healTotal) * 100 + 0.5)
            local frac = ns.Clamp(ht / topHeal, 0.06, 1)
            local valTxt = string.format("%s |cff9aa3ad%d%%|r", FormatNumber(ht) or "0", hPct)
            local metaTxt = nil
            if showEff then
                local rowParts = {}
                if (he.manaSpent or 0) > 0 then
                    local rowEff = ns.FormatManaEfficiency(ht, he.manaSpent, true, true)
                    if rowEff then
                        rowParts[#rowParts + 1] = rowEff
                    end
                end
                local oh = ns.SafeNumber(he.overheal) or 0
                local ohP = (ht + oh > 0 and oh > 0) and math.floor((oh / (ht + oh)) * 100 + 0.5) or 0
                if ohP > 0 then
                    rowParts[#rowParts + 1] = string.format("%d%% OH", ohP)
                end
                if #rowParts > 0 then
                    metaTxt = "(" .. table.concat(rowParts, ", ") .. ")"
                end
            end
            return healCol, valTxt, frac, metaTxt
        end
        y = self:RenderSection("healing", SUMMARY_MAX_HEALS, healEntries, y, padX, sharedOpts)
    else
        self:RenderSection("healing", 0, nil, y, padX, sharedOpts)
    end

    if hasProcs then
        if hasDmg or hasHeals then y = y - 7 end
        local procCol = (db.colors and db.colors.proc) or ns.DEFAULTS.colors.proc
        local totalProcs = 0
        for i = 1, #procEntries do
            totalProcs = totalProcs + (procEntries[i].count or 0)
        end
        local topCount = math.max(1, procEntries[1].count or 1)
        sharedOpts.headerColor = procCol
        sharedOpts.headerText = "Procs  |cffffffff" .. tostring(totalProcs) .. "|r"
        sharedOpts.headerMetaText = nil
        sharedOpts.defaultName = "Proc"
        sharedOpts.barAlpha = 0.16
        sharedOpts.describeEntry = function(pe)
            local c = pe.count or 1
            return procCol, "x" .. tostring(c), ns.Clamp(c / topCount, 0.08, 1), nil
        end
        y = self:RenderSection("procs", SUMMARY_MAX_PROCS, procEntries, y, padX, sharedOpts)
    else
        self:RenderSection("procs", 0, nil, y, padX, sharedOpts)
    end

    if hasBuffs then
        if hasDmg or hasHeals or hasProcs then y = y - 7 end
        local totalBuffDmg = 0
        for i = 1, #buffEntries do
            totalBuffDmg = totalBuffDmg + (buffEntries[i].total or 0)
        end
        local topBuff = math.max(1, buffEntries[1].total or 1)
        sharedOpts.headerColor = BUFF_SUMMARY_COLOR
        if grandTotal and grandTotal > 0 then
            local totalBuffPct = math.floor((totalBuffDmg / grandTotal) * 100 + 0.5)
            sharedOpts.headerText = string.format("Buffs (est.)  |cffffffff~%s|r |cff9aa3ad%d%%|r", FormatNumber(totalBuffDmg) or "0", totalBuffPct)
        else
            sharedOpts.headerText = "Buffs (est.)  |cffffffff~" .. (FormatNumber(totalBuffDmg) or "0") .. "|r"
        end
        sharedOpts.headerMetaText = nil
        sharedOpts.defaultName = "Buff"
        sharedOpts.barAlpha = 0.15
        sharedOpts.describeEntry = function(be)
            local bt = be.total or 0
            local frac = ns.Clamp(math.max(1, bt) / topBuff, 0.08, 1)
            if grandTotal and grandTotal > 0 then
                local bPct = math.floor((bt / grandTotal) * 100 + 0.5)
                return BUFF_SUMMARY_COLOR, string.format("~%s |cff9aa3ad%d%%|r", FormatNumber(bt) or "0", bPct), frac
            end
            return BUFF_SUMMARY_COLOR, "~" .. (FormatNumber(bt) or "0"), frac
        end
        y = self:RenderSection("buffs", SUMMARY_MAX_BUFFS, buffEntries, y, padX, sharedOpts)
    else
        self:RenderSection("buffs", 0, nil, y, padX, sharedOpts)
    end

    if self.ui.summaryHintFS then
        self.ui.summaryHintFS:ClearAllPoints()
        self.ui.summaryHintFS:SetPoint("TOPLEFT", self.ui.summaryFrame, "TOPLEFT", padX + 2, y - 3)
        self.ui.summaryHintFS:SetFont(fontPath, math.max(9, rowFontSize - 2), outlineFlag)
        self.ui.summaryHintFS:SetTextColor(th.dim[1], th.dim[2], th.dim[3], 0.90)
        ApplyShadow(self.ui.summaryHintFS, db.shadow)
    end

    local padBottom = hasCardBg and 22 or 18
    self.rt.summaryContentHeight = math.max(44, -y + padBottom)

    local cTop = self.ui.sumAnchor and ns.SafeNumber(self.ui.sumAnchor:GetTop()) or nil
    local liftY = 0
    if cTop and (cTop - self.rt.summaryContentHeight) < 14 then
        liftY = math.min(360, 14 - (cTop - self.rt.summaryContentHeight))
    end
    self.rt.summaryLiftY = liftY
    self:RestoreSummaryGeometry()

    if self.ui.summaryClickBtn then
        self.ui.summaryClickBtn:SetHeight(self.rt.summaryContentHeight)
        self.ui.summaryClickBtn:SetShown(self.rt.summaryVisible and self:IsTimelineClickable())
    end
end

function CombatSummaryWindow:Bootstrap()
    local win = self
    local ui = self.ui

    ui.overlay = ns.UI.CreateMovableOverlay({
        key              = "summary",
        featureKey       = "combatSummary",
        frameName        = "CombeeSummaryFrame",
        hasBg            = false,
        guideLevelOffset = 10,
        guideText        = "Combat Summary Popup\n|cffffd27aDrag to move  •  Right-click to lock|r",
        fillColor        = { 0.46, 0.34, 0.10 },
        fillAlpha        = 0.25,
        borderColor      = { 1.00, 0.78, 0.30 },
        borderAlpha      = 0.85,
        textColor        = { 1.00, 0.93, 0.75, 0.96 },
        lockMsg          = "Combat Summary popup locked.",
        dbKeys           = { point = "summaryPoint", relPoint = "summaryRelPoint", x = "summaryX", y = "summaryY" },
        onUnlockChanged  = function(unlocked)
            if unlocked then
                win:Hide()
            end
            win:ApplyLayout()
        end,
        onResetPosition  = function() win:ApplyLayout() end,
    })
    ui.sumAnchor = ui.overlay.frame

    ui.summaryFrame = CreateFrame("Frame", nil, ui.sumAnchor)
    ui.summaryFrame:SetPoint("TOPLEFT", ui.sumAnchor, "TOPLEFT", 0, 0)
    ui.summaryFrame:SetPoint("TOPRIGHT", ui.sumAnchor, "TOPRIGHT", 0, 0)
    ui.summaryFrame:SetHeight(160)
    ui.summaryFrame:EnableMouse(false)
    ui.summaryFrame:Hide()

    ui.summaryBg = ui.summaryFrame:CreateTexture(nil, "BACKGROUND", nil, -2)
    ui.summaryBg:SetAllPoints()
    ui.summaryEdges = ns.UI.Border(ui.summaryFrame, ns.GetTheme().line, 0)

    for s = 1, #SECTION_SPECS do
        local spec = SECTION_SPECS[s]
        local rows = {}
        local header = CreateSummaryHeader(ui.summaryFrame, spec.headerSize)
        local headerMeta = CreateSummaryHeader(ui.summaryFrame, math.max(9, spec.headerSize - 3))
        for i = 1, spec.maxRows do
            rows[i] = CreateSummaryRow(ui.summaryFrame)
        end
        ui.sections[spec.key] = { header = header, headerMeta = headerMeta, rows = rows }
    end

    ui.summaryHintFS = ui.summaryFrame:CreateFontString(nil, "OVERLAY")
    ui.summaryHintFS:SetFont(ns.GetFontPath(), 10, ns.GetOutlineFlag())
    ui.summaryHintFS:SetJustifyH("LEFT")
    ui.summaryHintFS:SetText("Click for timeline")
    ui.summaryHintFS:Hide()

    ui.summaryClickBtn = CreateFrame("Button", nil, ui.summaryFrame)
    ui.summaryClickBtn:SetPoint("TOPLEFT", ui.summaryFrame, "TOPLEFT", 0, 0)
    ui.summaryClickBtn:SetPoint("TOPRIGHT", ui.summaryFrame, "TOPRIGHT", 0, 0)
    ui.summaryClickBtn:SetHeight(100)
    ui.summaryClickBtn:RegisterForClicks("LeftButtonUp")
    self:ApplyRightClickPassthrough()
    ui.summaryClickBtn:SetScript("OnClick", function()
        if not win:IsTimelineClickable() then return end
        if ns.Timeline and ns.Timeline.Open then
            ns.Timeline:Open()
        end
    end)
    ui.summaryClickBtn:Hide()

    self:ApplyLayout()
end

function CombatSummaryWindow:ApplyLayout()
    local ui = self.ui
    if not ui.overlay or not ns.db then return end
    local db = ns.db

    ui.overlay:ApplyPosition(db.summaryWidth or 228, 190)

    if ns.IsFeatureActive("combatSummary") then
        ui.sumAnchor:Show()
    else
        ui.sumAnchor:Hide()
    end

    self:PaintBackdrop()

    if self.rt.summaryVisible and self.rt.lastSummaryArgs
        and not (self.beeAnimator:IsActive() and self.beeAnimator:GetPhase() == "SUCK") then
        local args = self.rt.lastSummaryArgs
        self:RenderContents(args[1], args[2], args[3], args[4], args[5], args[6], args[7])
        self:SyncFooterHint(self:IsCursorHovering())
        if ui.summaryFrame and self.rt.summaryHoldElapsed >= 0.15 then
            ui.summaryFrame:SetAlpha(self:GetSummaryOpacity())
        end
    end
end

function CombatSummaryWindow:ResetPosition()
    if self.ui.overlay then self.ui.overlay:ResetPosition() end
end

function CombatSummaryWindow:SetUnlocked(unlocked)
    if self.ui.overlay then self.ui.overlay:SetUnlocked(unlocked) end
end

function CombatSummaryWindow:OnCombatStart()
    self:Hide()
end

function CombatSummaryWindow:OnCombatEnd()
    if self.rt.pendingSummaryPassthrough then
        self:ApplyRightClickPassthrough()
    end
end

function CombatSummaryWindow:OnCombatFinalized(report)
    if not report or not report.hasLocalActivity or not ns.db then return end
    local rawProcs = report.mergedProcEntries or report.procEntries or {}
    local rawBuffs = report.mergedBuffEntries or report.buffEntries or {}
    local shownProcs = (ns.db.summaryShowProcs ~= false) and rawProcs or {}
    local shownBuffs = (ns.db.showBuffImpact and ns.db.summaryShowBuffs ~= false) and rawBuffs or {}
    local shownHeals = (ns.db.summaryShowHealing ~= false) and (report.healEntries or {}) or {}
    self:Show(report.entries, report.grandTotal, shownProcs, shownBuffs, shownHeals, report.healTotal or 0, report.manaStats)
end

function CombatSummaryWindow:Show(entries, grandTotal, procEntries, buffEntries, healEntries, healTotal, manaStats)
    if ns.IsCombatActive() then return end
    local ui = self.ui
    if not ui.sumAnchor or not ui.summaryFrame or not ns.db or not ns.IsFeatureActive("combatSummary") then return end
    if ui.overlay and ui.overlay:IsUnlocked() then
        ui.overlay:SetUnlocked(false)
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
    end

    local hasDmg = type(entries) == "table" and #entries > 0 and grandTotal and grandTotal > 0
    local hasHeals = (ns.db.summaryShowHealing ~= false) and type(healEntries) == "table" and #healEntries > 0 and healTotal and healTotal > 0
    local hasProcs = (ns.db.summaryShowProcs ~= false) and type(procEntries) == "table" and #procEntries > 0
    local hasBuffs = ns.db.showBuffImpact and (ns.db.summaryShowBuffs ~= false) and type(buffEntries) == "table" and #buffEntries > 0
    if not hasDmg and not hasHeals and not hasProcs and not hasBuffs then
        self:Hide()
        return
    end

    self.beeAnimator:Stop(false)
    self.rt.lastSummaryArgs = { entries, grandTotal, procEntries, buffEntries, healEntries, healTotal, manaStats }
    self.rt.summaryVisible = true
    self.rt.summaryHoldElapsed = 0
    self:RenderContents(entries, grandTotal, procEntries, buffEntries, healEntries, healTotal, manaStats)

    self.rt.lastHintText = nil
    if ui.summaryClickBtn then ui.summaryClickBtn:SetShown(self:IsTimelineClickable()) end
    ui.summaryFrame:SetAlpha(0.05 * self:GetSummaryOpacity())
    ui.summaryFrame:Show()
    self:SyncFooterHint(self:IsCursorHovering())
    self:EnsureUpdating()
end

function CombatSummaryWindow:RunTestPreview()
    if not ns.IsFeatureActive("combatSummary") then return end
    if ns.IsCombatActive() then
        ns.Print("Summary preview disabled while in active combat.")
        return
    end

    local sample = ns.BuildSampleCombatPreview(true)
    self:Show(sample.summaryEntries, sample.previewTotal, sample.procEntries, sample.buffEntries, sample.healEntries, sample.healTotal, sample.manaStats)
end

function CombatSummaryWindow:SetFeatureActive(activeFlag)
    if not activeFlag then
        self:Hide()
        self:SetUnlocked(false)
        if self.ui.sumAnchor then
            self.ui.sumAnchor:Hide()
        end
    else
        self:ApplyLayout()
    end
end

ns.CombatSummary = CombatSummaryWindow:New()

ns.RegisterFeature({
    key = "combatSummary",
    order = 15,
    default = true,
    label = "Combat Summary Popup",
    summary = "Movable post-combat breakdown popup.",
    description = "Independently movable post-combat popup showing top abilities, procs, and estimated buff contributions.",
    optionTabs = { "SUMMARY" },
    modules = {
        "BeeDeliveryAnimator",
        "CombatSummaryWindow",
        "CombatSummary",
    },
    services = { "tracker", "buffImpact", "timeline" },
    onInit = function()
        if ns.CombatSummary and ns.CombatSummary.Bootstrap then
            ns.CombatSummary:Bootstrap()
        end
        if ns.CombatController and ns.CombatSummary then
            ns.CombatController:RegisterModule({
                key        = "combatSummary",
                featureKey = "combatSummary",
                order      = 30,
                module     = ns.CombatSummary,
            })
        end
    end,
    onSetActive = function(activeFlag)
        if ns.CombatSummary and ns.CombatSummary.SetFeatureActive then
            ns.CombatSummary:SetFeatureActive(activeFlag)
        end
    end,
    onSettingsChanged = function(kind)
        if (kind == "colors" or kind == "typography" or kind == "buffImpact" or kind == "manaEfficiency")
            and ns.CombatSummary and ns.CombatSummary.ApplyLayout then
            ns.CombatSummary:ApplyLayout()
        end
    end,
})
