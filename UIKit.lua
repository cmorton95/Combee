local ADDON, ns = ...

--------------------------------------------------------------------------------
-- UIKit — Theme Palettes, Blizzard Chrome Skinning, Primitives & MovableOverlay
--
-- Provides semantic theme descriptors (OCP: zero `if th.isBlizzard` scatter in
-- widgets/views), NineSlice/Atlas skinning, pixel-snapped non-overlapping borders,
-- popup click-outside management, and `MovableOverlay` controllers.
--------------------------------------------------------------------------------

ns.THEMES = {
    DARK = {
        key         = "DARK",
        label       = "Modern Dark",
        isBlizzard  = false,
        bg          = { 0.07, 0.08, 0.10, 0.96 },
        card        = { 0.11, 0.13, 0.16, 1.00 },
        plotBg      = { 0.07, 0.09, 0.12, 1.00 },
        menu        = { 0.09, 0.11, 0.14, 0.98 },
        menuHov     = { 0.18, 0.22, 0.28, 1.00 },
        menuSel     = { 0.15, 0.24, 0.27, 1.00 },
        btn         = { 0.15, 0.18, 0.22, 1.00 },
        btnHov      = { 0.21, 0.25, 0.30, 1.00 },
        ctrlBg      = { 0.15, 0.18, 0.22, 1.00 },
        ctrlHov     = { 0.21, 0.25, 0.30, 1.00 },
        ctrlEdge    = { 0.23, 0.27, 0.33, 1.00 },
        ctrlLabel   = { 0.62, 0.66, 0.72, 1.00 },
        sliderVal   = { 0.92, 0.94, 0.96, 1.00 },
        accent      = { 0.18, 0.84, 0.77, 1.00 },
        accentHex   = "|cff2ed6c5",
        line        = { 0.23, 0.27, 0.33, 1.00 },
        text        = { 0.92, 0.94, 0.96, 1.00 },
        label       = { 0.92, 0.94, 0.96, 1.00 },
        heading     = { 0.18, 0.84, 0.77, 1.00 },
        btnText     = { 0.92, 0.94, 0.96, 1.00 },
        dim         = { 0.62, 0.66, 0.72, 1.00 },
        track       = { 0.18, 0.22, 0.27, 1.00 },
        ruleAlpha   = 0.00,
        plot = {
            grid      = { 0.18, 0.21, 0.27, 0.45 },
            grid5     = { 0.28, 0.33, 0.40, 0.65 },
            track     = { 0.24, 0.28, 0.34, 0.65 },
            trackEven = { 0.24, 0.44, 0.50, 0.72 },
            trackOdd  = { 0.28, 0.32, 0.39, 0.56 },
            hdrLblBg  = { 0.13, 0.16, 0.20, 0.90 },
            hdrPlotBg = { 0.11, 0.14, 0.18, 0.65 },
            rowEven   = { 0.14, 0.18, 0.24, 0.62 },
            rowOdd    = { 0.06, 0.08, 0.11, 0.55 },
            areaAlpha = 0.10,
        },
    },
    BLIZZARD = {
        key         = "BLIZZARD",
        label       = "Blizzard",
        isBlizzard  = true,
        bg          = { 0.10, 0.08, 0.07, 0.88 },
        card        = { 0.08, 0.06, 0.05, 0.54 },
        plotBg      = { 0.06, 0.05, 0.04, 0.82 },
        menu        = { 0.09, 0.07, 0.06, 0.96 },
        menuHov     = { 0.32, 0.24, 0.14, 0.72 },
        menuSel     = { 0.24, 0.18, 0.10, 0.68 },
        btn         = { 0.50, 0.08, 0.08, 1.00 },
        btnHov      = { 0.66, 0.12, 0.12, 1.00 },
        ctrlBg      = { 0.14, 0.12, 0.10, 0.96 },
        ctrlHov     = { 0.22, 0.18, 0.15, 0.98 },
        ctrlEdge    = { 0.48, 0.40, 0.28, 0.92 },
        ctrlLabel   = { 1.00, 0.82, 0.00, 1.00 },
        sliderVal   = { 1.00, 0.82, 0.00, 1.00 },
        accent      = { 1.00, 0.82, 0.00, 1.00 },
        accentHex   = "|cffffd100",
        line        = { 0.44, 0.35, 0.24, 0.88 },
        text        = { 0.95, 0.92, 0.86, 1.00 },
        label       = { 1.00, 0.82, 0.00, 1.00 },
        heading     = { 0.96, 0.94, 0.89, 1.00 },
        btnText     = { 1.00, 0.94, 0.78, 1.00 },
        dim         = { 0.72, 0.66, 0.57, 1.00 },
        track       = { 0.13, 0.11, 0.09, 0.96 },
        ruleAlpha   = 0.58,
        plot = {
            grid      = { 0.32, 0.26, 0.17, 0.42 },
            grid5     = { 0.52, 0.42, 0.22, 0.65 },
            track     = { 0.42, 0.34, 0.20, 0.55 },
            trackEven = { 0.62, 0.48, 0.24, 0.68 },
            trackOdd  = { 0.36, 0.31, 0.26, 0.54 },
            hdrLblBg  = { 0.18, 0.14, 0.09, 0.92 },
            hdrPlotBg = { 0.14, 0.11, 0.08, 0.70 },
            rowEven   = { 0.20, 0.15, 0.11, 0.58 },
            rowOdd    = { 0.07, 0.05, 0.04, 0.55 },
            areaAlpha = 0.13,
        },
    },
}

function ns.GetTheme()
    local key = ns.db and ns.db.uiTheme or "DARK"
    return ns.THEMES[key] or ns.THEMES.DARK
end

--------------------------------------------------------------------------------
-- Shared UI Drawing, Pixel-Snapping, Font & Tooltip Primitives
--------------------------------------------------------------------------------
local SOLID_1PX_BACKDROP = {
    bgFile = "Interface\\Buttons\\WHITE8x8",
    edgeFile = "Interface\\Buttons\\WHITE8x8",
    tile = false,
    edgeSize = 1,
    insets = { left = 1, right = 1, top = 1, bottom = 1 },
}

-- Vertical edges are inset by 1px at top and bottom so translucent borders
-- (`alpha < 1`) never double-blend at the four corners.
local BORDER_EDGES = {
    { "TOPLEFT",    0,  0, "TOPRIGHT",    0,  0, 0, 1 },
    { "BOTTOMLEFT", 0,  0, "BOTTOMRIGHT", 0,  0, 0, 1 },
    { "TOPLEFT",    0, -1, "BOTTOMLEFT",  0,  1, 1, 0 },
    { "TOPRIGHT",   0, -1, "BOTTOMRIGHT", 0,  1, 1, 0 },
}

ns.UI = {}

function ns.UI.SnapToPixelGrid(tex)
    if not tex then return tex end
    if tex.SetSnapToPixelGrid then
        pcall(tex.SetSnapToPixelGrid, tex, true)
    end
    if tex.SetTexelSnappingBias then
        pcall(tex.SetTexelSnappingBias, tex, 0)
    end
    return tex
end

function ns.UI.SnapPx(frame, val)
    local effScale = (frame and frame.GetEffectiveScale and ns.SafeNumber(frame:GetEffectiveScale())) or 1
    if not effScale or effScale <= 0 then effScale = 1 end
    local px = 1 / effScale
    return math.floor((val / px) + 0.5) * px, px
end

function ns.UI.IsMouseOverSafe(frame)
    if not frame or not frame.IsMouseOver then return false end
    local ok, over = pcall(frame.IsMouseOver, frame)
    return ok and ns.SafeBool(over) or false
end

function ns.ApplyShadow(fs, enabled)
    if enabled then
        fs:SetShadowColor(0, 0, 0, 0.90)
        fs:SetShadowOffset(1, -1)
    else
        fs:SetShadowColor(0, 0, 0, 0)
        fs:SetShadowOffset(0, 0)
    end
end

function ns.UI.Fill(frame, color, alpha)
    local t = frame:CreateTexture(nil, "BACKGROUND")
    t:SetAllPoints()
    t:SetColorTexture(color[1], color[2], color[3], alpha or color[4] or 1)
    return ns.UI.SnapToPixelGrid(t)
end

function ns.UI.Border(frame, color, alpha)
    local r, g, b = color[1], color[2], color[3]
    local a = alpha or color[4] or 1
    local edges = {}
    for i = 1, #BORDER_EDGES do
        local pts = BORDER_EDGES[i]
        local t = frame:CreateTexture(nil, "BORDER")
        t:SetColorTexture(r, g, b, a)
        t:SetPoint(pts[1], frame, pts[1], pts[2], pts[3])
        t:SetPoint(pts[4], frame, pts[4], pts[5], pts[6])
        if pts[7] > 0 then t:SetWidth(pts[7]) end
        if pts[8] > 0 then t:SetHeight(pts[8]) end
        ns.UI.SnapToPixelGrid(t)
        edges[#edges + 1] = t
    end
    return edges
end

function ns.UI.SetEdgesColor(edges, col, alpha)
    if not edges then return end
    local a = alpha or col[4] or 1
    for i = 1, #edges do
        edges[i]:SetColorTexture(col[1], col[2], col[3], a)
    end
end

function ns.UI.MakeText(parent, size, color, justify, noWrap)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    local fontPath = (GameFontNormal and GameFontNormal:GetFont()) or "Fonts\\FRIZQT__.TTF"
    fs:SetFont(fontPath, size or 11, "")
    fs:SetTextColor(color[1], color[2], color[3], color[4] or 1)
    fs:SetJustifyH(justify or "LEFT")
    if noWrap then
        fs:SetWordWrap(false)
    end
    return fs
end

function ns.UI.ApplyFontCached(fs, cacheKey, owner, fontPath, size, outlineFlag, shadow)
    local sig = fontPath .. ":" .. size .. ":" .. outlineFlag
    if owner[cacheKey] ~= sig then
        fs:SetFont(fontPath, size, outlineFlag)
        owner[cacheKey] = sig
    end
    if owner[cacheKey .. "Shad"] ~= shadow then
        ns.ApplyShadow(fs, shadow)
        owner[cacheKey .. "Shad"] = shadow
    end
end

function ns.UI.IsTooltipOwnedBy(owner)
    if not owner or not GameTooltip or not GameTooltip.IsOwned then return false end
    local ok, owned = pcall(GameTooltip.IsOwned, GameTooltip, owner)
    return ok and ns.SafeBool(owned) == true
end

function ns.UI.HideTooltipIfOwned(owner)
    if ns.UI.IsTooltipOwnedBy(owner) then
        GameTooltip:Hide()
    end
end

function ns.UI.HideTooltipIfDescendant(ancestor)
    if not ancestor or not GameTooltip or not GameTooltip.GetOwner then return end
    local okS, shown = pcall(GameTooltip.IsShown, GameTooltip)
    if not okS or not ns.SafeBool(shown) then return end
    local okO, cur = pcall(GameTooltip.GetOwner, GameTooltip)
    if not okO or ns.IsSecret(cur) then return end
    local depth = 0
    while cur and depth < 12 do
        if cur == ancestor then
            GameTooltip:Hide()
            return
        end
        if cur.IsForbidden then
            local okF, forbidden = pcall(cur.IsForbidden, cur)
            if okF and ns.SafeBool(forbidden) then return end
        end
        local okP, parent = pcall(function() return cur.GetParent and cur:GetParent() or nil end)
        if not okP or ns.IsSecret(parent) then return end
        cur = parent
        depth = depth + 1
    end
end

-- Secret-safe helper for appending a right-aligned value that may be a Forever 16001 secret
function ns.UI.AddSecretSafeDoubleLine(tooltip, leftLabel, rawVal, fallbackText, lR, lG, lB, rR, rG, rB)
    if not tooltip or not tooltip.AddDoubleLine then return end
    if ns.IsSecret(rawVal) or rawVal ~= nil then
        local ok = pcall(tooltip.AddDoubleLine, tooltip, leftLabel, rawVal, lR, lG, lB, rR, rG, rB)
        if ok then return end
    end
    if fallbackText then
        tooltip:AddDoubleLine(leftLabel, fallbackText, lR, lG, lB, rR, rG, rB)
    end
end

--------------------------------------------------------------------------------
-- Native Blizzard (Dragonflight / Forever 16001) Atlas & NineSlice Skinning
--------------------------------------------------------------------------------
local atlasProbeCache = {}

function ns.HasAtlas(name)
    if type(name) ~= "string" or name == "" then return false end
    local cached = atlasProbeCache[name]
    if cached ~= nil then return cached end
    local ok = false
    if C_Texture and C_Texture.GetAtlasInfo then
        local callOk, info = pcall(C_Texture.GetAtlasInfo, name)
        ok = callOk and info ~= nil
    end
    atlasProbeCache[name] = ok
    return ok
end

function ns.TrySetAtlas(tex, candidates, useAtlasSize)
    if not tex or not tex.SetAtlas then return false, nil end
    if type(candidates) == "string" then
        if ns.HasAtlas(candidates) then
            local ok = pcall(tex.SetAtlas, tex, candidates, useAtlasSize == true)
            if ok then return true, candidates end
        end
        return false, nil
    end
    for i = 1, #(candidates or {}) do
        local name = candidates[i]
        if ns.HasAtlas(name) then
            local ok = pcall(tex.SetAtlas, tex, name, useAtlasSize == true)
            if ok then return true, name end
        end
    end
    return false, nil
end

local function GetPositiveDimension(rawDim, fallback)
    if type(rawDim) == "number" and rawDim > 0 then
        return rawDim
    end
    return fallback
end

local function ApplySliceMargins(tex, l, t, r, b)
    if not tex or not tex.SetTextureSliceMargins then return end
    pcall(tex.SetTextureSliceMargins, tex, l, t, r, b)
    if tex.SetTextureSliceMode and Enum and Enum.UITextureSliceMode and Enum.UITextureSliceMode.Stretched then
        pcall(tex.SetTextureSliceMode, tex, Enum.UITextureSliceMode.Stretched)
    end
end

local function ApplyButtonSliceMarginsForSize(btn, tex)
    local bw = GetPositiveDimension(btn:GetWidth(), 24)
    local bh = GetPositiveDimension(btn:GetHeight(), 24)
    local ml = math.max(4, math.min(12, math.floor(bw * 0.34)))
    local mt = math.max(4, math.min(8, math.floor(bh * 0.34)))
    ApplySliceMargins(tex, ml, mt, ml, mt)
end

local function ApplyVerticalGrad(tex, r1, g1, b1, a1, r2, g2, b2, a2)
    tex:SetColorTexture(1, 1, 1, 1)
    if tex.SetGradient and CreateColor then
        pcall(tex.SetGradient, tex, "VERTICAL", CreateColor(r2, g2, b2, a2), CreateColor(r1, g1, b1, a1))
    else
        tex:SetColorTexture((r1 + r2) * 0.5, (g1 + g2) * 0.5, (b1 + b2) * 0.5, (a1 + a2) * 0.5)
    end
end

local function UpdateNineSliceShortEdges(nsFrame)
    if not nsFrame then return end
    local h = nsFrame:GetHeight() or 0
    local hideVertEdges = (h > 0 and h < 42)
    if nsFrame.LeftEdge then nsFrame.LeftEdge:SetShown(not hideVertEdges) end
    if nsFrame.RightEdge then nsFrame.RightEdge:SetShown(not hideVertEdges) end
end

local function TryApplyNineSlice(frame, layouts)
    if not NineSliceUtil or not NineSliceUtil.ApplyLayoutByName or not NineSliceLayouts then
        return false
    end
    if not frame._blizzNS then
        local nsFrame = CreateFrame("Frame", nil, frame)
        nsFrame:SetAllPoints(frame)
        nsFrame:EnableMouse(false)
        nsFrame:SetFrameLevel(frame:GetFrameLevel())
        nsFrame:SetScript("OnSizeChanged", UpdateNineSliceShortEdges)
        frame._blizzNS = nsFrame
    end
    local nsFrame = frame._blizzNS
    nsFrame:SetFrameLevel(frame:GetFrameLevel())
    for i = 1, #layouts do
        local layoutName = layouts[i]
        if NineSliceLayouts[layoutName] then
            if frame._blizzNSLayout ~= layoutName then
                local ok = pcall(NineSliceUtil.ApplyLayoutByName, nsFrame, layoutName)
                if ok then
                    frame._blizzNSLayout = layoutName
                end
            end
            if frame._blizzNSLayout == layoutName then
                nsFrame:Show()
                UpdateNineSliceShortEdges(nsFrame)
                return true
            end
        end
    end
    nsFrame:Hide()
    return false
end

local function EnsureBlizzBackdropLayer(frame, kind)
    if not frame._blizzBg then
        local bg = frame:CreateTexture(nil, "BACKGROUND", nil, -6)
        frame._blizzBg = bg
    end
    if kind == "window" and not frame._blizzHeaderGrad then
        local hg = frame:CreateTexture(nil, "BACKGROUND", nil, -5)
        hg:SetPoint("TOPLEFT", frame, "TOPLEFT", 4, -4)
        hg:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -4)
        hg:SetHeight(48)
        frame._blizzHeaderGrad = hg
    end
    if (kind == "card" or kind == "plot") and not frame._blizzInnerShine then
        local sh = frame:CreateTexture(nil, "BORDER", nil, 1)
        sh:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
        sh:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -1)
        sh:SetHeight(1)
        frame._blizzInnerShine = sh
    end
end

function ns.ApplyChrome(frame, kind)
    if not frame or not frame.SetBackdrop then return end
    local th = ns.GetTheme()
    if th.isBlizzard then
        EnsureBlizzBackdropLayer(frame, kind)
        if kind == "window" or kind == "meter" then
            if frame._blizzInnerShine then frame._blizzInnerShine:Hide() end
            local layouts = { "Dialog", "SimplePanelTemplate" }
            local hasNS = TryApplyNineSlice(frame, layouts)
            local bgCol = th.bg
            local inset = hasNS and 4 or 1
            frame._blizzBg:ClearAllPoints()
            frame._blizzBg:SetPoint("TOPLEFT", frame, "TOPLEFT", inset, -inset)
            frame._blizzBg:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -inset, inset)
            ApplyVerticalGrad(
                frame._blizzBg,
                bgCol[1] + 0.03, bgCol[2] + 0.025, bgCol[3] + 0.02, bgCol[4],
                math.max(0, bgCol[1] - 0.03), math.max(0, bgCol[2] - 0.025), math.max(0, bgCol[3] - 0.02), bgCol[4]
            )
            frame._blizzBg:Show()
            if frame._blizzHeaderGrad then
                if kind == "window" then
                    ApplyVerticalGrad(frame._blizzHeaderGrad, 0.24, 0.19, 0.13, 0.34, 0.08, 0.06, 0.05, 0.0)
                    frame._blizzHeaderGrad:Show()
                else
                    frame._blizzHeaderGrad:Hide()
                end
            end
            if hasNS then
                frame:SetBackdrop(nil)
            else
                frame:SetBackdrop(SOLID_1PX_BACKDROP)
                frame:SetBackdropColor(bgCol[1], bgCol[2], bgCol[3], bgCol[4])
                frame:SetBackdropBorderColor(th.line[1], th.line[2], th.line[3], 0.95)
            end
        elseif kind == "menu" then
            if frame._blizzNS then frame._blizzNS:Hide() end
            if frame._blizzHeaderGrad then frame._blizzHeaderGrad:Hide() end
            if frame._blizzInnerShine then frame._blizzInnerShine:Hide() end
            local bgCol = th.menu
            frame._blizzBg:ClearAllPoints()
            frame._blizzBg:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
            frame._blizzBg:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -1, 1)
            ApplyVerticalGrad(
                frame._blizzBg,
                bgCol[1] + 0.03, bgCol[2] + 0.025, bgCol[3] + 0.02, bgCol[4],
                math.max(0, bgCol[1] - 0.02), math.max(0, bgCol[2] - 0.02), math.max(0, bgCol[3] - 0.015), bgCol[4]
            )
            frame._blizzBg:Show()
            frame:SetBackdrop(SOLID_1PX_BACKDROP)
            frame:SetBackdropColor(0, 0, 0, 0)
            frame:SetBackdropBorderColor(0.58, 0.46, 0.30, 0.96)
        else
            if frame._blizzNS then frame._blizzNS:Hide() end
            if frame._blizzBg then frame._blizzBg:Hide() end
            if frame._blizzHeaderGrad then frame._blizzHeaderGrad:Hide() end
            local bg = (kind == "plot") and th.plotBg or th.card
            frame:SetBackdrop(SOLID_1PX_BACKDROP)
            frame:SetBackdropColor(bg[1], bg[2], bg[3], bg[4])
            frame:SetBackdropBorderColor(th.line[1], th.line[2], th.line[3], 0.72)
            if frame._blizzInnerShine then
                frame._blizzInnerShine:SetColorTexture(0.64, 0.52, 0.34, 0.18)
                frame._blizzInnerShine:Show()
            end
        end
    else
        if frame._blizzNS then frame._blizzNS:Hide() end
        if frame._blizzBg then frame._blizzBg:Hide() end
        if frame._blizzHeaderGrad then frame._blizzHeaderGrad:Hide() end
        if frame._blizzInnerShine then frame._blizzInnerShine:Hide() end
        frame:SetBackdrop(SOLID_1PX_BACKDROP)
        local bg = (kind == "window" or kind == "meter") and th.bg
            or (kind == "menu") and th.menu
            or (kind == "plot") and th.plotBg
            or th.card
        local edge = (kind == "menu") and th.accent or th.line
        frame:SetBackdropColor(bg[1], bg[2], bg[3], bg[4])
        frame:SetBackdropBorderColor(edge[1], edge[2], edge[3], edge[4])
    end
end

local function ResolveBlizzButtonAtlases(skin, kind)
    skin.kind = kind or "red"
    skin.upAtlas = nil
    skin.hovAtlas = nil
    skin.pressAtlas = nil
    skin.customTex = nil

    if skin.kind == "red" then
        skin.upAtlas = ns.HasAtlas("128-RedButton-Up") and "128-RedButton-Up"
            or (ns.HasAtlas("128-RedButton") and "128-RedButton" or nil)
        skin.hovAtlas = ns.HasAtlas("128-RedButton-Highlight") and "128-RedButton-Highlight" or nil
        skin.pressAtlas = ns.HasAtlas("128-RedButton-Pressed") and "128-RedButton-Pressed" or nil
    elseif skin.kind == "redSquare" then
        skin.upAtlas = ns.HasAtlas("RedButton-Empty") and "RedButton-Empty"
            or (ns.HasAtlas("128-RedButton-Empty") and "128-RedButton-Empty")
            or (ns.HasAtlas("RedButton-Blank") and "RedButton-Blank")
            or (ns.HasAtlas("128-RedButton-Blank") and "128-RedButton-Blank")
            or (ns.HasAtlas("128-RedButton-Up") and "128-RedButton-Up")
            or (ns.HasAtlas("128-RedButton") and "128-RedButton" or nil)
        skin.hovAtlas = ns.HasAtlas("RedButton-Empty-Highlight") and "RedButton-Empty-Highlight"
            or (ns.HasAtlas("128-RedButton-Empty-Highlight") and "128-RedButton-Empty-Highlight")
            or (ns.HasAtlas("128-RedButton-Highlight") and "128-RedButton-Highlight" or nil)
        skin.pressAtlas = ns.HasAtlas("RedButton-Empty-Pressed") and "RedButton-Empty-Pressed"
            or (ns.HasAtlas("128-RedButton-Empty-Pressed") and "128-RedButton-Empty-Pressed")
            or (ns.HasAtlas("128-RedButton-Pressed") and "128-RedButton-Pressed" or nil)
    elseif skin.kind == "folder" then
        local downCandidates = {
            "128-RedButton-DownArrow",
            "RedButton-DownArrow",
            "128-RedButton-ArrowDown",
            "RedButton-ArrowDown",
            "128-RedButton-Dropdown",
            "RedButton-Dropdown",
            "128-RedButton-Menu",
            "RedButton-Menu",
            "128-RedButton-MiniCondense",
            "RedButton-MiniCondense",
        }
        for i = 1, #downCandidates do
            local name = downCandidates[i]
            if ns.HasAtlas(name) then
                skin.upAtlas = name
                skin.hovAtlas = ns.HasAtlas(name .. "-Highlight") and (name .. "-Highlight") or nil
                skin.pressAtlas = ns.HasAtlas(name .. "-Pressed") and (name .. "-Pressed") or nil
                break
            end
        end
        if not skin.upAtlas then
            skin.customTex = "Interface\\AddOns\\" .. ADDON .. "\\Media\\CombeeFolderBtn"
            skin.hovAtlas = ns.HasAtlas("128-RedButton-Condense-Highlight") and "128-RedButton-Condense-Highlight"
                or (ns.HasAtlas("RedButton-Condense-Highlight") and "RedButton-Condense-Highlight" or nil)
        end
    elseif skin.kind == "refresh" then
        skin.upAtlas = ns.HasAtlas("128-RedButton-Refresh") and "128-RedButton-Refresh"
            or (ns.HasAtlas("RedButton-Refresh") and "RedButton-Refresh" or nil)
        skin.hovAtlas = ns.HasAtlas("128-RedButton-Refresh-Highlight") and "128-RedButton-Refresh-Highlight"
            or (ns.HasAtlas("RedButton-Refresh-Highlight") and "RedButton-Refresh-Highlight" or nil)
        skin.pressAtlas = ns.HasAtlas("128-RedButton-Refresh-Pressed") and "128-RedButton-Refresh-Pressed"
            or (ns.HasAtlas("RedButton-Refresh-Pressed") and "RedButton-Refresh-Pressed" or nil)
        if not skin.upAtlas then
            ResolveBlizzButtonAtlases(skin, "redSquare")
            return
        end
    elseif skin.kind == "close" then
        skin.upAtlas = ns.HasAtlas("128-RedButton-Exit") and "128-RedButton-Exit"
            or (ns.HasAtlas("RedButton-Exit") and "RedButton-Exit" or nil)
        skin.hovAtlas = ns.HasAtlas("128-RedButton-Exit-Highlight") and "128-RedButton-Exit-Highlight"
            or (ns.HasAtlas("RedButton-Exit-Highlight") and "RedButton-Exit-Highlight" or nil)
        skin.pressAtlas = ns.HasAtlas("128-RedButton-Exit-Pressed") and "128-RedButton-Exit-Pressed"
            or (ns.HasAtlas("RedButton-Exit-Pressed") and "RedButton-Exit-Pressed" or nil)
    elseif skin.kind == "condense" then
        skin.upAtlas = ns.HasAtlas("128-RedButton-Condense") and "128-RedButton-Condense"
            or (ns.HasAtlas("RedButton-Condense") and "RedButton-Condense" or nil)
        skin.hovAtlas = ns.HasAtlas("128-RedButton-Condense-Highlight") and "128-RedButton-Condense-Highlight"
            or (ns.HasAtlas("RedButton-Condense-Highlight") and "RedButton-Condense-Highlight" or nil)
        skin.pressAtlas = ns.HasAtlas("128-RedButton-Condense-Pressed") and "128-RedButton-Condense-Pressed"
            or (ns.HasAtlas("RedButton-Condense-Pressed") and "RedButton-Condense-Pressed" or nil)
    elseif skin.kind == "expand" then
        skin.upAtlas = ns.HasAtlas("128-RedButton-Expand") and "128-RedButton-Expand"
            or (ns.HasAtlas("RedButton-Expand") and "RedButton-Expand" or nil)
        skin.hovAtlas = ns.HasAtlas("128-RedButton-Expand-Highlight") and "128-RedButton-Expand-Highlight"
            or (ns.HasAtlas("RedButton-Expand-Highlight") and "RedButton-Expand-Highlight" or nil)
        skin.pressAtlas = ns.HasAtlas("128-RedButton-Expand-Pressed") and "128-RedButton-Expand-Pressed"
            or (ns.HasAtlas("RedButton-Expand-Pressed") and "RedButton-Expand-Pressed" or nil)
    end

    if skin.hl then
        if skin.hovAtlas then
            ns.TrySetAtlas(skin.hl, skin.hovAtlas, false)
        else
            skin.hl:Hide()
        end
    end
end

function ns.EnsureBlizzButtonSkin(btn, kind)
    if not btn then return nil end
    if btn._blizzSkin then
        if kind and btn._blizzSkin.kind ~= kind then
            ResolveBlizzButtonAtlases(btn._blizzSkin, kind)
        end
        return btn._blizzSkin
    end
    local skin = { kind = kind or "red" }

    local tex = btn:CreateTexture(nil, "BACKGROUND", nil, 1)
    tex:SetAllPoints(btn)
    tex:Hide()
    skin.tex = tex

    local shine = btn:CreateTexture(nil, "BORDER", nil, 1)
    shine:SetPoint("TOPLEFT", btn, "TOPLEFT", 1, -1)
    shine:SetPoint("TOPRIGHT", btn, "TOPRIGHT", -1, -1)
    shine:SetHeight(1)
    shine:Hide()
    skin.shine = shine

    local hoverGlow = btn:CreateTexture(nil, "ARTWORK", nil, 2)
    hoverGlow:SetPoint("TOPLEFT", btn, "TOPLEFT", 1, -1)
    hoverGlow:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -1, 1)
    hoverGlow:SetColorTexture(1.00, 0.90, 0.72, 0.14)
    hoverGlow:SetBlendMode("ADD")
    hoverGlow:Hide()
    skin.hoverGlow = hoverGlow

    local innerRim = ns.UI.Border(btn, { 0.74, 0.62, 0.42 }, 0)
    skin.innerRim = innerRim

    ResolveBlizzButtonAtlases(skin, kind or "red")

    local hl = btn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(btn)
    hl:SetBlendMode("ADD")
    hl:SetAlpha(0.55)
    if skin.hovAtlas then
        if skin.kind == "red" or (skin.kind == "redSquare" and skin.upAtlas and skin.upAtlas:find("128-RedButton", 1, true)) then
            ApplyButtonSliceMarginsForSize(btn, hl)
        end
        ns.TrySetAtlas(hl, skin.hovAtlas, false)
    end
    hl:Hide()
    skin.hl = hl

    btn._blizzSkin = skin
    return skin
end

-- Uniform contract: always returns `(skinApplied, hasBakedGlyph)` -> `(boolean, boolean)`
function ns.PaintBlizzButtonSkin(btn, state, isSelected)
    local skin = btn and btn._blizzSkin
    if not skin then return false, false end
    local th = ns.GetTheme()
    if not th.isBlizzard then
        skin.tex:Hide()
        skin.shine:Hide()
        skin.hoverGlow:Hide()
        ns.UI.SetEdgesColor(skin.innerRim, th.line, 0)
        if skin.hl then skin.hl:Hide() end
        return false, false
    end

    local kind = skin.kind
    local hovered = (state == "hover")
    local pressed = (state == "pressed")
    local isGlyphRed = (kind == "close" or kind == "condense" or kind == "expand" or kind == "refresh" or kind == "folder")

    if kind == "folder" and skin.customTex and not skin.upAtlas then
        skin.tex:ClearAllPoints()
        local pad = pressed and 1 or 0
        skin.tex:SetPoint("TOPLEFT", btn, "TOPLEFT", pad, -pad)
        skin.tex:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -pad, pad)
        skin.tex:SetTexture(skin.customTex)
        skin.tex:SetTexCoord(0, 1, 0, 1)
        skin.tex:SetVertexColor(pressed and 0.82 or 1, pressed and 0.80 or 1, pressed and 0.78 or 1, 1)
        skin.tex:Show()
        skin.shine:Hide()
        skin.hoverGlow:SetShown(hovered and skin.hovAtlas == nil)
        ns.UI.SetEdgesColor(skin.innerRim, th.line, 0)
        if skin.hl then skin.hl:SetShown(skin.hovAtlas ~= nil) end
        return true, true
    elseif isGlyphRed and skin.upAtlas then
        local atlas = (pressed and skin.pressAtlas) or skin.upAtlas
        skin.tex:ClearAllPoints()
        if skin.upAtlas == "RedButton-Refresh" then
            skin.tex:SetPoint("TOPLEFT", btn, "TOPLEFT", -1, 1)
            skin.tex:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 1, -1)
        else
            skin.tex:SetAllPoints(btn)
        end
        ns.TrySetAtlas(skin.tex, atlas, false)
        skin.tex:SetVertexColor(1, 1, 1, 1)
        skin.tex:Show()
        skin.shine:Hide()
        skin.hoverGlow:SetShown(hovered and skin.hovAtlas == nil)
        ns.UI.SetEdgesColor(skin.innerRim, th.line, 0)
        if skin.hl then skin.hl:SetShown(skin.hovAtlas ~= nil) end
        return true, true
    elseif (kind == "red" or kind == "redSquare") and skin.upAtlas then
        local atlas = ((pressed or isSelected) and skin.pressAtlas) or skin.upAtlas
        ns.TrySetAtlas(skin.tex, atlas, false)
        if kind == "red" or (atlas and atlas:find("128-RedButton", 1, true)) then
            ApplyButtonSliceMarginsForSize(btn, skin.tex)
            if skin.hl and skin.hovAtlas then ApplyButtonSliceMarginsForSize(btn, skin.hl) end
        end
        skin.tex:SetVertexColor(1, 1, 1, 1)
        skin.tex:Show()
        skin.shine:Hide()
        skin.hoverGlow:SetShown((hovered or isSelected) and skin.hovAtlas == nil)
        ns.UI.SetEdgesColor(skin.innerRim, isSelected and th.accent or th.line, isSelected and 0.90 or 0)
        if skin.hl then skin.hl:SetShown(skin.hovAtlas ~= nil) end
        return true, false
    elseif kind == "control" and skin.upAtlas then
        ns.TrySetAtlas(skin.tex, (hovered and skin.hovAtlas) or skin.upAtlas, false)
        ApplySliceMargins(skin.tex, 10, 6, 10, 6)
        skin.tex:SetVertexColor(1, 1, 1, 1)
        skin.tex:Show()
        skin.shine:Hide()
        skin.hoverGlow:SetShown(hovered and skin.hovAtlas == nil)
        ns.UI.SetEdgesColor(skin.innerRim, th.line, 0)
        if skin.hl then skin.hl:Hide() end
        return true, false
    end

    skin.hoverGlow:Hide()
    if skin.hl then skin.hl:Hide() end
    if kind == "red" or kind == "redSquare" or isGlyphRed then
        if pressed then
            ApplyVerticalGrad(skin.tex, 0.34, 0.05, 0.05, 1, 0.52, 0.09, 0.08, 1)
        elseif isSelected then
            ApplyVerticalGrad(skin.tex, 0.72, 0.16, 0.12, 1, 0.44, 0.06, 0.05, 1)
        elseif hovered then
            ApplyVerticalGrad(skin.tex, 0.68, 0.14, 0.12, 1, 0.42, 0.06, 0.05, 1)
        else
            ApplyVerticalGrad(skin.tex, 0.56, 0.10, 0.09, 1, 0.34, 0.04, 0.04, 1)
        end
        skin.tex:Show()
        skin.shine:SetColorTexture(1.00, 0.62, 0.48, hovered and 0.38 or 0.24)
        skin.shine:Show()
        local rimCol = (hovered or isSelected) and { 0.92, 0.76, 0.32 } or { 0.60, 0.49, 0.33 }
        ns.UI.SetEdgesColor(skin.innerRim, rimCol, 0.96)
        return true, false
    elseif kind == "control" then
        if hovered then
            ApplyVerticalGrad(skin.tex, 0.24, 0.21, 0.18, 0.98, 0.15, 0.13, 0.11, 0.98)
        else
            ApplyVerticalGrad(skin.tex, 0.18, 0.16, 0.14, 0.96, 0.11, 0.10, 0.09, 0.96)
        end
        skin.tex:Show()
        skin.shine:SetColorTexture(0.75, 0.68, 0.56, hovered and 0.28 or 0.16)
        skin.shine:Show()
        local rimCol = hovered and { 0.84, 0.70, 0.34 } or { 0.48, 0.42, 0.34 }
        ns.UI.SetEdgesColor(skin.innerRim, rimCol, 0.92)
        return true, false
    end
    return false, false
end

function ns.ApplyThemeAll()
    if ns.Options and ns.Options.ApplyTheme then ns.Options:ApplyTheme() end
    if ns.MinimapButton and ns.MinimapButton.ApplyTheme then ns.MinimapButton:ApplyTheme() end
    if ns.IsServiceActive and ns.IsServiceActive("timeline") and ns.Timeline and ns.Timeline.ApplyTheme then
        ns.Timeline:ApplyTheme()
    end
    if ns.IsFeatureActive and ns.IsFeatureActive("damageMeter") and ns.DamageMeter and ns.DamageMeter.ApplyTheme then
        ns.DamageMeter:ApplyTheme()
    end
    if ns.IsFeatureActive and ns.IsFeatureActive("combatSummary") and ns.CombatSummary and ns.CombatSummary.ApplyLayout then
        ns.CombatSummary:ApplyLayout()
    end
end

--------------------------------------------------------------------------------
-- Outside-Click Popup Menu Closer & Registry
--------------------------------------------------------------------------------
local registeredPopups = {} -- array of { frame = <Frame>, close = <fn> }

function ns.UI.AttachOutsideClickCloser(menuFrame, onClose, isTriggerHoveredFn)
    if not menuFrame or menuFrame._hasOutsideCloser then return end
    menuFrame._hasOutsideCloser = true
    menuFrame:HookScript("OnShow", function(self)
        pcall(self.RegisterEvent, self, "GLOBAL_MOUSE_DOWN")
    end)
    menuFrame:HookScript("OnHide", function(self)
        pcall(self.UnregisterEvent, self, "GLOBAL_MOUSE_DOWN")
    end)
    menuFrame:SetScript("OnEvent", function(self, event)
        if event == "GLOBAL_MOUSE_DOWN" and self:IsShown() then
            if ns.UI.IsMouseOverSafe(self) then return end
            if isTriggerHoveredFn and isTriggerHoveredFn() then return end
            if onClose then onClose() else self:Hide() end
        end
    end)
end

function ns.UI.RegisterPopupMenu(menuFrame, closeFn)
    if not menuFrame then return end
    for i = 1, #registeredPopups do
        if registeredPopups[i].frame == menuFrame then return end
    end
    registeredPopups[#registeredPopups + 1] = { frame = menuFrame, close = closeFn }
end

function ns.UI.CloseAllPopupMenus(exceptFrame)
    for i = 1, #registeredPopups do
        local entry = registeredPopups[i]
        if entry.frame ~= exceptFrame and entry.frame and entry.frame:IsShown() then
            if entry.close then entry.close() else entry.frame:Hide() end
        end
    end
end

--------------------------------------------------------------------------------
-- MovableOverlay Class & Registry
--------------------------------------------------------------------------------
local overlayRegistry = {} -- [key] = MovableOverlay
local overlayOrder = {}    -- ordered array of MovableOverlay instances

local MovableOverlay = ns.Class("MovableOverlay")
ns.MovableOverlay = MovableOverlay

local FEED_VIGNETTE_TEXTURE = "Interface\\AddOns\\" .. ADDON .. "\\Media\\FeedVignette64"
ns.UI.FEED_VIGNETTE_TEXTURE = FEED_VIGNETTE_TEXTURE

function ns.UI.ApplyRowVignette(row, align, contentW, rowH, style, bgAlpha)
    if not row then return end
    local alpha = Clamp(ns.SafeNumber(bgAlpha) or 0, 0, 0.95)
    if style ~= "ROW_GRADIENT" or alpha <= 0.005 then
        if row.bgTex then
            row.bgTex:Hide()
        end
        return
    end

    local tex = row.bgTex
    if not tex then
        tex = row:CreateTexture(nil, "BACKGROUND")
        tex:SetTexture(FEED_VIGNETTE_TEXTURE)
        row.bgTex = tex
    end

    local padX = 22
    local padY = 8
    local pillW = math.max(48, (ns.SafeNumber(contentW) or 80) + padX * 2)
    local pillH = math.max(24, (ns.SafeNumber(rowH) or 20) + padY * 2)
    local peakAlpha = math.min(0.95, alpha * 1.25)

    tex:ClearAllPoints()
    if align == "RIGHT" then
        tex:SetPoint("RIGHT", row, "RIGHT", padX, 0)
    elseif align == "CENTER" then
        tex:SetPoint("CENTER", row, "CENTER", 0, 0)
    else
        tex:SetPoint("LEFT", row, "LEFT", -padX, 0)
    end
    tex:SetSize(pillW, pillH)
    tex:SetVertexColor(0.03, 0.04, 0.06, peakAlpha)
    tex:Show()
end

function MovableOverlay:Init(spec)
    local container = CreateFrame("Frame", spec.frameName, UIParent)
    container:SetClampedToScreen(true)
    container:SetFrameStrata(spec.strata or "MEDIUM")
    container:SetMovable(true)
    container:EnableMouse(false)
    container:EnableMouseWheel(false)

    local bgTex = nil
    if spec.hasBg ~= false then
        bgTex = container:CreateTexture(nil, "BACKGROUND")
        bgTex:SetAllPoints()
        bgTex:SetColorTexture(0.04, 0.05, 0.07, 0)
    end

    local guide = CreateFrame("Frame", nil, container)
    guide:SetAllPoints()
    guide:SetFrameLevel(container:GetFrameLevel() + (spec.guideLevelOffset or 8))
    guide:EnableMouse(true)
    guide:RegisterForDrag("LeftButton")
    guide:Hide()

    ns.UI.Fill(guide, spec.fillColor or { 0.10, 0.45, 0.42 }, spec.fillAlpha or 0.24)
    ns.UI.Border(guide, spec.borderColor or { 0.25, 0.92, 0.85 }, spec.borderAlpha or 0.80)

    local guideLabel = guide:CreateFontString(nil, "OVERLAY")
    guideLabel:SetFont("Fonts\\FRIZQT__.TTF", 11, "OUTLINE")
    guideLabel:SetPoint("CENTER")
    local tc = spec.textColor or { 0.88, 0.98, 0.96, 0.95 }
    guideLabel:SetTextColor(tc[1], tc[2], tc[3], tc[4] or 0.95)
    guideLabel:SetText(spec.guideText or (spec.title or "Overlay"))

    self.key             = spec.key
    self.featureKey      = spec.featureKey
    self.frame           = container
    self.bgTex           = bgTex
    self.guide           = guide
    self.unlocked        = false
    self.dbKeys          = spec.dbKeys
    self.lockMsg         = spec.lockMsg
    self.onUnlockChanged = spec.onUnlockChanged
    self.onResetPosition = spec.onResetPosition

    local ctrl = self
    guide:SetScript("OnDragStart", function()
        if ctrl.unlocked then
            container:StartMoving()
        end
    end)

    guide:SetScript("OnDragStop", function()
        container:StopMovingOrSizing()
        local point, _, relPoint, x, y = container:GetPoint()
        if ns.db then
            local kPoint, kRel, kX, kY = ctrl.dbKeys.point, ctrl.dbKeys.relPoint, ctrl.dbKeys.x, ctrl.dbKeys.y
            ns.db[kPoint] = ns.SafeString(point) or ns.DEFAULTS[kPoint] or "CENTER"
            ns.db[kRel]   = ns.SafeString(relPoint) or ns.DEFAULTS[kRel] or "CENTER"
            ns.db[kX]     = math.floor((ns.SafeNumber(x) or 0) + 0.5)
            ns.db[kY]     = math.floor((ns.SafeNumber(y) or 0) + 0.5)
        end
    end)

    guide:SetScript("OnMouseUp", function(_, button)
        if ctrl.unlocked and button == "RightButton" then
            ctrl:SetUnlocked(false)
            if ctrl.lockMsg then
                ns.Print(ctrl.lockMsg)
            end
            if ns.Options and ns.Options.Refresh then
                ns.Options:Refresh()
            end
        end
    end)
end

function MovableOverlay:IsUnlocked()
    return self.unlocked
end

function MovableOverlay:ApplyBackdrop(bgAlpha, bgStyle, extraBottomPx)
    if not self.bgTex then return end
    local alpha = Clamp(ns.SafeNumber(bgAlpha) or 0, 0, 0.95)
    local style = bgStyle or "SOLID"
    local extraBot = math.max(0, ns.SafeNumber(extraBottomPx) or 0)

    if style == "ROW_GRADIENT" or alpha <= 0.005 then
        self.bgTex:Hide()
        return
    end

    self.bgTex:ClearAllPoints()
    if style == "GRADIENT" then
        self.bgTex:SetPoint("TOPLEFT", self.frame, "TOPLEFT", -24, 18)
        self.bgTex:SetPoint("BOTTOMRIGHT", self.frame, "BOTTOMRIGHT", 24, -18 - extraBot)
        self.bgTex:SetTexture(FEED_VIGNETTE_TEXTURE)
        self.bgTex:SetVertexColor(0.03, 0.04, 0.06, alpha)
    else
        self.bgTex:SetPoint("TOPLEFT", self.frame, "TOPLEFT", 0, 0)
        self.bgTex:SetPoint("BOTTOMRIGHT", self.frame, "BOTTOMRIGHT", 0, -extraBot)
        self.bgTex:SetVertexColor(1, 1, 1, 1)
        self.bgTex:SetColorTexture(0.04, 0.05, 0.07, alpha)
    end
    self.bgTex:Show()
end

function MovableOverlay:ApplyPosition(w, h, bgAlpha, bgStyle, extraBottomPx)
    if not ns.db then return end
    local db = ns.db
    local kPoint, kRel, kX, kY = self.dbKeys.point, self.dbKeys.relPoint, self.dbKeys.x, self.dbKeys.y
    self.frame:ClearAllPoints()
    self.frame:SetSize(w, h)
    self.frame:SetPoint(
        db[kPoint] or ns.DEFAULTS[kPoint] or "CENTER",
        UIParent,
        db[kRel] or ns.DEFAULTS[kRel] or "CENTER",
        db[kX] or ns.DEFAULTS[kX] or 0,
        db[kY] or ns.DEFAULTS[kY] or 0
    )
    if self.bgTex and bgAlpha ~= nil then
        self:ApplyBackdrop(bgAlpha, bgStyle, extraBottomPx)
    end
    self.guide:SetShown(self.unlocked)
end

function MovableOverlay:SetUnlocked(flag)
    local nextVal = flag and true or false
    local changed = (self.unlocked ~= nextVal)
    self.unlocked = nextVal
    self.guide:SetShown(self.unlocked)
    if changed and self.onUnlockChanged then
        self.onUnlockChanged(self.unlocked)
    end
end

function MovableOverlay:ResetPosition()
    if not ns.db then return end
    local kPoint, kRel, kX, kY = self.dbKeys.point, self.dbKeys.relPoint, self.dbKeys.x, self.dbKeys.y
    ns.db[kPoint] = ns.DEFAULTS[kPoint]
    ns.db[kRel]   = ns.DEFAULTS[kRel]
    ns.db[kX]     = ns.DEFAULTS[kX]
    ns.db[kY]     = ns.DEFAULTS[kY]
    if self.onResetPosition then
        self.onResetPosition()
    end
end

function ns.UI.CreateMovableOverlay(spec)
    local ctrl = MovableOverlay:New(spec)
    if spec.key then
        if not overlayRegistry[spec.key] then
            overlayOrder[#overlayOrder + 1] = ctrl
        else
            for i = 1, #overlayOrder do
                if overlayOrder[i].key == spec.key then
                    overlayOrder[i] = ctrl
                    break
                end
            end
        end
        overlayRegistry[spec.key] = ctrl
    end
    return ctrl
end

local function KeyInFilter(key, filterKeys)
    if not filterKeys then return true end
    for i = 1, #filterKeys do
        if filterKeys[i] == key then return true end
    end
    return false
end

local function MatchesOverlayKeys(ctrl, filterKeys)
    return ns.IsFeatureActive(ctrl.featureKey) and KeyInFilter(ctrl.key, filterKeys)
end

function ns.UI.AreOverlaysUnlocked(filterKeys)
    for i = 1, #overlayOrder do
        local ctrl = overlayOrder[i]
        if MatchesOverlayKeys(ctrl, filterKeys) and ctrl:IsUnlocked() then
            return true
        end
    end
    return false
end

function ns.UI.SetOverlaysUnlocked(flag, filterKeys)
    local nextUnlocked = flag and true or false
    if nextUnlocked and (ns.IsInCombatLockdown() or ns.IsCombatActive()) then
        return false
    end
    local changed = false
    for i = 1, #overlayOrder do
        local ctrl = overlayOrder[i]
        if KeyInFilter(ctrl.key, filterKeys) and ((not nextUnlocked and ctrl:IsUnlocked()) or ns.IsFeatureActive(ctrl.featureKey)) then
            if ctrl:IsUnlocked() ~= nextUnlocked then
                ctrl:SetUnlocked(nextUnlocked)
                changed = true
            end
        end
    end
    return changed
end

function ns.UI.ResetOverlayPositions(filterKeys)
    local resetAny = false
    for i = 1, #overlayOrder do
        local ctrl = overlayOrder[i]
        if MatchesOverlayKeys(ctrl, filterKeys) then
            ctrl:ResetPosition()
            resetAny = true
        end
    end
    return resetAny
end

-- Automatically lock movable overlays and close transient popups on combat entry
-- so domain controllers never reach into UI modules directly.
local uiCombatGuard = CreateFrame("Frame")
ns.SafeRegister(uiCombatGuard, "PLAYER_REGEN_DISABLED")
uiCombatGuard:SetScript("OnEvent", function()
    if ns.UI.SetOverlaysUnlocked(false) and ns.Options and ns.Options.Refresh then
        ns.Options:Refresh()
    end
    ns.UI.CloseAllPopupMenus()
end)
