local ADDON, ns = ...

-- Named engine constants shared across modules
ns.SPELL_AUTO_ATTACK = 6603
ns.SPELL_AUTO_SHOT   = 75
ns.SUMMARY_NO_TIMEOUT = 61
ns.METER_NO_AUTOHIDE  = 185
ns.BUFF_COLOR         = { 1.00, 0.78, 0.30, 1.00 }

-- Built-in WoW fonts (always available, zero external dependencies)
ns.FONTS = {
    { key = "friz",     label = "Friz Quadrata", path = "Fonts\\FRIZQT__.TTF" },
    { key = "arialn",   label = "Arial Narrow",  path = "Fonts\\ARIALN.TTF" },
    { key = "skurri",   label = "Skurri",        path = "Fonts\\SKURRI.TTF" },
    { key = "morpheus", label = "Morpheus",      path = "Fonts\\MORPHEUS.TTF" },
}

ns.OUTLINES = {
    { key = "NONE",         label = "None",  flag = "" },
    { key = "OUTLINE",      label = "Thin",  flag = "OUTLINE" },
    { key = "THICKOUTLINE", label = "Thick", flag = "THICKOUTLINE" },
}

ns.THEME_OPTIONS = {
    { value = "DARK",     label = "Modern Dark" },
    { value = "BLIZZARD", label = "Blizzard" },
}

ns.TIMELINE_THRESHOLD_OPTIONS = {
    { value = "SELF",         label = "Just me" },
    { value = "5",            label = "<= 5 players" },
    { value = "10",           label = "<= 10 players" },
    { value = "20",           label = "<= 20 players" },
    { value = "40_INSTANCED", label = "<= 40 (Raids, no world)" },
    { value = "ALL",          label = "No threshold" },
}

ns.COOLDOWN_SOURCE_OPTIONS = {
    { value = "AUTO",          label = "Cooldown Mgr (or All)" },
    { value = "CDM_ALL",       label = "Cooldown Mgr: All" },
    { value = "CDM_ESSENTIAL", label = "Cooldown Mgr: Essential" },
    { value = "ALL",           label = "All Cast Abilities" },
}

ns.THEMES = {
    DARK = {
        key        = "DARK",
        label      = "Modern Dark",
        isBlizzard = false,
        bg         = { 0.07, 0.08, 0.10, 0.96 },
        card       = { 0.11, 0.13, 0.16, 1.00 },
        plotBg     = { 0.07, 0.09, 0.12, 1.00 },
        menu       = { 0.09, 0.11, 0.14, 0.98 },
        btn        = { 0.15, 0.18, 0.22, 1.00 },
        btnHov     = { 0.21, 0.25, 0.30, 1.00 },
        accent     = { 0.18, 0.84, 0.77, 1.00 },
        accentHex  = "|cff2ed6c5",
        line       = { 0.23, 0.27, 0.33, 1.00 },
        text       = { 0.92, 0.94, 0.96, 1.00 },
        label      = { 0.92, 0.94, 0.96, 1.00 },
        heading    = { 0.18, 0.84, 0.77, 1.00 },
        btnText    = { 0.92, 0.94, 0.96, 1.00 },
        dim        = { 0.62, 0.66, 0.72, 1.00 },
        track      = { 0.18, 0.22, 0.27, 1.00 },
    },
    BLIZZARD = {
        key        = "BLIZZARD",
        label      = "Blizzard",
        isBlizzard = true,
        bg         = { 0.10, 0.08, 0.07, 0.88 },
        card       = { 0.08, 0.06, 0.05, 0.54 },
        plotBg     = { 0.06, 0.05, 0.04, 0.82 },
        menu       = { 0.09, 0.07, 0.06, 0.96 },
        btn        = { 0.50, 0.08, 0.08, 1.00 },
        btnHov     = { 0.66, 0.12, 0.12, 1.00 },
        accent     = { 1.00, 0.82, 0.00, 1.00 },
        accentHex  = "|cffffd100",
        line       = { 0.44, 0.35, 0.24, 0.88 },
        text       = { 0.95, 0.92, 0.86, 1.00 },
        label      = { 1.00, 0.82, 0.00, 1.00 },
        heading    = { 0.96, 0.94, 0.89, 1.00 },
        btnText    = { 1.00, 0.94, 0.78, 1.00 },
        dim        = { 0.72, 0.66, 0.57, 1.00 },
        track      = { 0.13, 0.11, 0.09, 0.96 },
    },
}

function ns.GetTheme()
    local key = ns.db and ns.db.uiTheme or "DARK"
    return ns.THEMES[key] or ns.THEMES.DARK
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

local function ApplySliceMargins(tex, l, t, r, b)
    if not tex or not tex.SetTextureSliceMargins then return end
    pcall(tex.SetTextureSliceMargins, tex, l, t, r, b)
    if tex.SetTextureSliceMode and Enum and Enum.UITextureSliceMode and Enum.UITextureSliceMode.Stretched then
        pcall(tex.SetTextureSliceMode, tex, Enum.UITextureSliceMode.Stretched)
    end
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
    -- Prevent Dialog NineSlice LeftEdge/RightEdge from inverting & poking past corners on very short frames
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
                ApplyVerticalGrad(frame._blizzHeaderGrad, 0.24, 0.19, 0.13, 0.34, 0.08, 0.06, 0.05, 0.0)
                frame._blizzHeaderGrad:Show()
            end
            if hasNS then
                frame:SetBackdrop(nil)
            else
                frame:SetBackdrop({
                    bgFile = "Interface\\Buttons\\WHITE8x8",
                    edgeFile = "Interface\\Buttons\\WHITE8x8",
                    tile = false, edgeSize = 1,
                    insets = { left = 1, right = 1, top = 1, bottom = 1 },
                })
                frame:SetBackdropColor(bgCol[1], bgCol[2], bgCol[3], bgCol[4])
                frame:SetBackdropBorderColor(th.line[1], th.line[2], th.line[3], 0.95)
            end
        elseif kind == "menu" then
            if frame._blizzNS then frame._blizzNS:Hide() end
            if frame._blizzHeaderGrad then frame._blizzHeaderGrad:Hide() end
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
            frame:SetBackdrop({
                bgFile = "Interface\\Buttons\\WHITE8x8",
                edgeFile = "Interface\\Buttons\\WHITE8x8",
                tile = false, edgeSize = 1,
                insets = { left = 1, right = 1, top = 1, bottom = 1 },
            })
            frame:SetBackdropColor(0, 0, 0, 0)
            frame:SetBackdropBorderColor(0.58, 0.46, 0.30, 0.96)
        else -- "card" / "plot": sleek recessed Options-style translucent panel with thin antique bronze hairline
            if frame._blizzNS then frame._blizzNS:Hide() end
            if frame._blizzBg then frame._blizzBg:Hide() end
            if frame._blizzHeaderGrad then frame._blizzHeaderGrad:Hide() end
            local bg = (kind == "plot") and th.plotBg or th.card
            frame:SetBackdrop({
                bgFile = "Interface\\Buttons\\WHITE8x8",
                edgeFile = "Interface\\Buttons\\WHITE8x8",
                tile = false, edgeSize = 1,
                insets = { left = 1, right = 1, top = 1, bottom = 1 },
            })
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
        frame:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8x8",
            edgeFile = "Interface\\Buttons\\WHITE8x8",
            tile = false, edgeSize = 1,
            insets = { left = 1, right = 1, top = 1, bottom = 1 },
        })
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
        skin.customTex = nil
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
        skin.customTex = nil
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
        skin.customTex = nil
        skin.upAtlas = ns.HasAtlas("128-RedButton-Exit") and "128-RedButton-Exit"
            or (ns.HasAtlas("RedButton-Exit") and "RedButton-Exit" or nil)
        skin.hovAtlas = ns.HasAtlas("128-RedButton-Exit-Highlight") and "128-RedButton-Exit-Highlight"
            or (ns.HasAtlas("RedButton-Exit-Highlight") and "RedButton-Exit-Highlight" or nil)
        skin.pressAtlas = ns.HasAtlas("128-RedButton-Exit-Pressed") and "128-RedButton-Exit-Pressed"
            or (ns.HasAtlas("RedButton-Exit-Pressed") and "RedButton-Exit-Pressed" or nil)
    elseif skin.kind == "condense" then
        skin.customTex = nil
        skin.upAtlas = ns.HasAtlas("128-RedButton-Condense") and "128-RedButton-Condense"
            or (ns.HasAtlas("RedButton-Condense") and "RedButton-Condense" or nil)
        skin.hovAtlas = ns.HasAtlas("128-RedButton-Condense-Highlight") and "128-RedButton-Condense-Highlight"
            or (ns.HasAtlas("RedButton-Condense-Highlight") and "RedButton-Condense-Highlight" or nil)
        skin.pressAtlas = ns.HasAtlas("128-RedButton-Condense-Pressed") and "128-RedButton-Condense-Pressed"
            or (ns.HasAtlas("RedButton-Condense-Pressed") and "RedButton-Condense-Pressed" or nil)
    elseif skin.kind == "expand" then
        skin.customTex = nil
        skin.upAtlas = ns.HasAtlas("128-RedButton-Expand") and "128-RedButton-Expand"
            or (ns.HasAtlas("RedButton-Expand") and "RedButton-Expand" or nil)
        skin.hovAtlas = ns.HasAtlas("128-RedButton-Expand-Highlight") and "128-RedButton-Expand-Highlight"
            or (ns.HasAtlas("RedButton-Expand-Highlight") and "RedButton-Expand-Highlight" or nil)
        skin.pressAtlas = ns.HasAtlas("128-RedButton-Expand-Pressed") and "128-RedButton-Expand-Pressed"
            or (ns.HasAtlas("RedButton-Expand-Pressed") and "RedButton-Expand-Pressed" or nil)
    elseif skin.kind == "control" then
        -- Use clean custom metallic bevel (avoid common-dropdown-b-button's baked-in sideways arrow)
        skin.upAtlas = nil
        skin.hovAtlas = nil
    end

    if skin.hl then
        if skin.hovAtlas then
            ns.TrySetAtlas(skin.hl, skin.hovAtlas, false)
        else
            skin.hl:Hide()
        end
    end
end

-- Native-look Blizzard beveled red button / close / condense / expand / metallic control skins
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

    local innerRim = ns.UI.Border(btn, { 0.74, 0.62, 0.42 }, 0)
    skin.innerRim = innerRim

    ResolveBlizzButtonAtlases(skin, kind or "red")

    if skin.hovAtlas and (skin.kind == "red" or skin.kind == "redSquare" or skin.kind == "folder" or skin.kind == "refresh" or skin.kind == "close" or skin.kind == "condense" or skin.kind == "expand") then
        local hl = btn:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints(btn)
        if skin.kind == "red" or (skin.kind == "redSquare" and skin.upAtlas and skin.upAtlas:find("128-RedButton", 1, true)) then
            local bw = btn:GetWidth() or 24
            local bh = btn:GetHeight() or 24
            local ml = math.max(4, math.min(12, math.floor(bw * 0.34)))
            local mt = math.max(4, math.min(8, math.floor(bh * 0.34)))
            ApplySliceMargins(hl, ml, mt, ml, mt)
        end
        ns.TrySetAtlas(hl, skin.hovAtlas, false)
        hl:SetBlendMode("ADD")
        hl:SetAlpha(0.55)
        hl:Hide()
        skin.hl = hl
    end

    btn._blizzSkin = skin
    return skin
end

function ns.PaintBlizzButtonSkin(btn, state, isSelected)
    local skin = btn and btn._blizzSkin
    if not skin then return false end
    local th = ns.GetTheme()
    if not th.isBlizzard then
        skin.tex:Hide()
        skin.shine:Hide()
        ns.UI.SetEdgesColor(skin.innerRim, th.line, 0)
        if skin.hl then skin.hl:Hide() end
        return false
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
        if pressed then
            skin.tex:SetVertexColor(0.82, 0.80, 0.78, 1)
        elseif hovered then
            skin.tex:SetVertexColor(1.18, 1.15, 1.10, 1)
        else
            skin.tex:SetVertexColor(1, 1, 1, 1)
        end
        skin.tex:Show()
        skin.shine:Hide()
        ns.UI.SetEdgesColor(skin.innerRim, th.line, 0)
        if skin.hl then skin.hl:SetShown(skin.hovAtlas ~= nil) end
        return true, true
    elseif isGlyphRed and skin.upAtlas then
        local atlas = (pressed and skin.pressAtlas) or skin.upAtlas
        skin.tex:ClearAllPoints()
        -- RedButton-Refresh has ~1px extra outer atlas padding compared to RedButton-Condense/Expand
        if skin.upAtlas == "RedButton-Refresh" then
            skin.tex:SetPoint("TOPLEFT", btn, "TOPLEFT", -1, 1)
            skin.tex:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 1, -1)
        else
            skin.tex:SetAllPoints(btn)
        end
        ns.TrySetAtlas(skin.tex, atlas, false)
        skin.tex:SetVertexColor(hovered and 1.15 or 1, hovered and 1.15 or 1, hovered and 1.15 or 1, 1)
        skin.tex:Show()
        skin.shine:Hide()
        ns.UI.SetEdgesColor(skin.innerRim, th.line, 0)
        if skin.hl then skin.hl:SetShown(skin.hovAtlas ~= nil) end
        return true, true -- baked glyph present: caller can hide fallback label/icon
    elseif (kind == "red" or kind == "redSquare") and skin.upAtlas then
        local atlas = ((pressed or isSelected) and skin.pressAtlas) or skin.upAtlas
        ns.TrySetAtlas(skin.tex, atlas, false)
        if kind == "red" or (atlas and atlas:find("128-RedButton", 1, true)) then
            local bw = btn:GetWidth() or 24
            local bh = btn:GetHeight() or 24
            local ml = math.max(4, math.min(12, math.floor(bw * 0.34)))
            local mt = math.max(4, math.min(8, math.floor(bh * 0.34)))
            ApplySliceMargins(skin.tex, ml, mt, ml, mt)
            if skin.hl then ApplySliceMargins(skin.hl, ml, mt, ml, mt) end
        end
        if isSelected then
            skin.tex:SetVertexColor(1.22, 1.06, 0.96, 1)
        elseif hovered then
            skin.tex:SetVertexColor(1.16, 1.10, 1.05, 1)
        else
            skin.tex:SetVertexColor(1, 1, 1, 1)
        end
        skin.tex:Show()
        skin.shine:Hide()
        ns.UI.SetEdgesColor(skin.innerRim, isSelected and th.accent or th.line, isSelected and 0.90 or 0)
        if skin.hl then skin.hl:SetShown(skin.hovAtlas ~= nil) end
        return true, false
    elseif kind == "control" and skin.upAtlas then
        ns.TrySetAtlas(skin.tex, (hovered and skin.hovAtlas) or skin.upAtlas, false)
        ApplySliceMargins(skin.tex, 10, 6, 10, 6)
        skin.tex:SetVertexColor(hovered and 1.15 or 1, hovered and 1.12 or 1, hovered and 1.08 or 1, 1)
        skin.tex:Show()
        skin.shine:Hide()
        ns.UI.SetEdgesColor(skin.innerRim, th.line, 0)
        return true
    end

    -- Crisp multi-layer Dragonflight metallic bevel fallback (if atlas absent)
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
        return (not isGlyphRed), false -- keep fallback text/glyph visible if no Exit/Condense/Expand/Refresh atlas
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
        return true
    end
    return false
end

function ns.ApplyThemeAll()
    if ns.Options and ns.Options.ApplyTheme then ns.Options:ApplyTheme() end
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

-- Damage school colors & labels (WoW standard masks)
ns.SCHOOL_COLORS = {
    [1]  = { 1.00, 1.00, 1.00 }, -- Physical
    [2]  = { 1.00, 0.90, 0.50 }, -- Holy
    [4]  = { 1.00, 0.45, 0.15 }, -- Fire
    [8]  = { 0.35, 0.95, 0.35 }, -- Nature
    [16] = { 0.40, 0.82, 1.00 }, -- Frost
    [32] = { 0.68, 0.45, 1.00 }, -- Shadow
    [64] = { 1.00, 0.55, 0.95 }, -- Arcane
}

ns.SCHOOL_NAMES = {
    [1]  = "Physical",
    [2]  = "Holy",
    [4]  = "Fire",
    [8]  = "Nature",
    [16] = "Frost",
    [32] = "Shadow",
    [64] = "Arcane",
}

local MULTI_SCHOOL_PRIORITY = { 4, 16, 8, 32, 64, 2 }

ns.DEFAULTS = {
    -- Global per-feature load toggles (seeded dynamically via ns.RegisterFeature)
    features = {},

    -- Behavior
    hideBlizzardDamage = true,
    savedBlizzardFCTCVars = {},
    showMisses = true,
    showProcIcons = true,
    damageSourceStyle = "ICON", -- "OFF", "ICON", or "TEXT"
    showDamageFeed = true,
    showDotFeed = true,
    showCooldownFeed = true,
    dotHoldTime = 6.5,          -- seconds after last tick before fading out
    showBuffImpact = true,      -- estimate buff damage contributions in summaries & timelines
    showMinimapButton = true,
    minimapAngle = 235,
    uiTheme = "DARK",           -- "DARK" (Modern Dark) or "BLIZZARD"
    filterPetHits = false,      -- hide detected pet hits instead of showing pet icon as source
    trackOffHand = true,        -- estimate Main Hand vs Off Hand via swing timer when dual-wielding
    colorBySchool = true,
    playProcSound = false,
    debug = false,

    -- Live Damage Meter & Saved Combat History
    showDamageMeter = true,
    meterMinimized = false,
    meterOpacity = 1.0,
    meterResetOnInstance = true,
    meterResetEachCombat = true,
    meterInstanceSegment = "OVERALL",        -- remembered dropdown choice ("OVERALL" or "CURRENT") inside instances
    meterWorldSegment = "OVERALL",           -- remembered dropdown choice when meterResetEachCombat is disabled
    meterTimelineThreshold = "40_INSTANCED", -- "SELF", "5", "10", "20", "40_INSTANCED", or "ALL"
    meterAutoHideSeconds = 60,               -- seconds out of combat in open world before auto-minimizing (185 = Never)
    meterPoint = "BOTTOMLEFT",
    meterRelPoint = "BOTTOMLEFT",
    meterX = 14,
    meterY = 14,
    meterWidth = 256,
    meterHeight = 182,

    -- Damage Feed Position & Layout (borderless container)
    point = "CENTER",
    relativePoint = "CENTER",
    x = 220,
    y = 40,
    width = 220,
    height = 220,
    bgAlpha = 0, -- 0 = completely transparent & borderless

    -- Independent DoT Feed Position & Layout
    dotPoint = "CENTER",
    dotRelPoint = "CENTER",
    dotX = 405,
    dotY = 70,
    dotWidth = 176,
    dotHeight = 180,
    dotBgAlpha = 0,
    dotDirection = "UP",   -- "UP" or "DOWN"
    dotAlign = "LEFT",     -- "LEFT", "CENTER", "RIGHT"

    -- Independent Combat Summary Popup Position & Layout
    summaryPoint = "CENTER",
    summaryRelPoint = "CENTER",
    summaryX = 405,
    summaryY = -55,
    summaryWidth = 228,
    summaryFontSize = 13,
    summaryOpacity = 1.0,
    summaryBgAlpha = 0.72,
    summaryHoldTime = 8.0,      -- seconds to display post-combat popup (61 = No timeout)
    summaryMaxAbilities = 8,
    summaryShowProcs = true,
    summaryShowBuffs = true,
    summaryClickTimeline = true,
    summaryBeeAnim = true,
    timelineViewMode = "TRACKS", -- "TRACKS" (ability rows) or "DPS" (DPS line graph)

    -- Independent Cooldown Ready Feed Position & Behavior
    cdFeedSource = "AUTO",   -- "AUTO", "CDM_ALL", "CDM_ESSENTIAL", or "ALL"
    cdMinDuration = 3,       -- minimum ability cooldown (seconds) to announce
    cdShowUpcoming = true,   -- pre-show abilities about to come off cooldown below the feed
    cdUpcomingLeadTime = 5,  -- seconds before ready to enter the upcoming queue
    cdCombatOnly = false,
    cdShowIcons = true,
    cdPlaySound = false,
    cdPoint = "CENTER",
    cdRelPoint = "CENTER",
    cdX = 0,
    cdY = 145,
    cdWidth = 260,
    cdHeight = 150,
    cdFontSize = 16,
    cdDirection = "UP",      -- "UP" or "DOWN"
    cdAlign = "CENTER",      -- "LEFT", "CENTER", "RIGHT"
    cdScrollSpeed = 44,      -- pixels per second
    cdFadeTime = 0.60,       -- fade-out seconds near end of travel
    cdBgAlpha = 0,

    -- Scroll Motion
    direction = "UP",      -- "UP" or "DOWN"
    align = "LEFT",        -- "LEFT", "CENTER", "RIGHT"
    scrollSpeed = 48,      -- pixels per second
    fadeTime = 0.55,       -- fade-out seconds near end of travel
    lineSpacing = 4,       -- minimum pixel gap between entries
    maxEntries = 18,

    -- Typography
    font = "friz",
    fontSize = 18,
    critScale = 1.25,
    procScale = 1.15,
    outline = "OUTLINE",
    shadow = true,

    -- Colors { r, g, b }
    colors = {
        damage   = { 1.00, 0.96, 0.85 },
        crit     = { 1.00, 0.72, 0.18 },
        proc     = { 0.25, 0.92, 0.85 },
        dot      = { 0.72, 0.95, 0.45 },
        miss     = { 0.65, 0.68, 0.72 },
        cooldown = { 0.45, 0.85, 1.00 },
    },
}

--------------------------------------------------------------------------------
-- Secret-value & Forever (16001) safety helpers
-- Always check `issecretvalue` BEFORE any `== nil` or boolean test in Lua!
--------------------------------------------------------------------------------
local issecret = (type(issecretvalue) == "function") and issecretvalue or nil
local issecrettbl = (type(issecrettable) == "function") and issecrettable or nil

function ns.IsSecret(value)
    if issecret then
        local ok, res = pcall(issecret, value)
        if ok and res == true then return true end
    end
    if issecrettbl and type(value) == "table" then
        local ok, res = pcall(issecrettbl, value)
        if ok and res == true then return true end
    end
    return false
end

function ns.SafeString(value)
    if ns.IsSecret(value) or value == nil then return nil end
    if type(value) == "string" then return value end
    return tostring(value)
end

function ns.SafeNumber(value)
    if ns.IsSecret(value) or value == nil then return nil end
    if type(value) == "number" then return value end
    return tonumber(value)
end

function ns.SafeBool(value)
    if ns.IsSecret(value) or value == nil then return false end
    return value == true
end

--------------------------------------------------------------------------------
-- Lightweight Lua 5.1 OOP Class & Single-Inheritance Metatable Builder
--------------------------------------------------------------------------------
function ns.Class(className, baseClass)
    local cls = {}
    cls.__index = cls
    cls.__name = className
    cls.super = baseClass
    if baseClass then
        setmetatable(cls, { __index = baseClass })
    end

    function cls:New(...)
        local obj = setmetatable({}, self)
        if obj.Init then
            obj:Init(...)
        end
        return obj
    end

    function cls:Subclass(subName)
        return ns.Class(subName, self)
    end

    function cls:IsA(target)
        if target == nil then return false end
        if type(target) == "string" then
            if self.kind == target then return true end
            local cur = getmetatable(self)
            while cur do
                if cur.__name == target or rawget(cur, "kind") == target then
                    return true
                end
                cur = cur.super
            end
            return false
        end
        local cur = getmetatable(self)
        while cur do
            if cur == target then return true end
            cur = cur.super
        end
        return false
    end

    return cls
end

--------------------------------------------------------------------------------
-- Shared math, formatting, spell-alias & unit helpers
--------------------------------------------------------------------------------
function ns.Clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

function ns.RoundTenth(n)
    local num = ns.SafeNumber(n)
    if not num or num <= 0 then return 0 end
    return math.floor(num * 10 + 0.5) / 10
end

function ns.FormatNumber(n)
    local num = ns.SafeNumber(n)
    if not num then return nil end
    local rounded = math.floor(num + 0.5)
    if rounded >= 1000 then
        local s = tostring(rounded)
        return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
    end
    return tostring(rounded)
end

function ns.ColorToHex(col)
    if type(col) ~= "table" then return "|cffffffff" end
    local r = ns.Clamp(math.floor((col[1] or 1) * 255 + 0.5), 0, 255)
    local g = ns.Clamp(math.floor((col[2] or 1) * 255 + 0.5), 0, 255)
    local b = ns.Clamp(math.floor((col[3] or 1) * 255 + 0.5), 0, 255)
    return string.format("|cff%02x%02x%02x", r, g, b)
end

function ns.FormatDuration(seconds)
    local s = math.max(0, math.floor((ns.SafeNumber(seconds) or 0) + 0.5))
    return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

local FALLBACK_CLASS_COLOR = { 0.52, 0.58, 0.66 }

function ns.GetClassColor(classFile)
    local cf = ns.SafeString(classFile)
    if cf then
        if C_ClassColor and C_ClassColor.GetClassColor then
            local ok, c = pcall(C_ClassColor.GetClassColor, cf)
            if ok and not ns.IsSecret(c) and c then
                local r, g, b = ns.SafeNumber(c.r), ns.SafeNumber(c.g), ns.SafeNumber(c.b)
                if r and g and b then return r, g, b end
            end
        end
        if RAID_CLASS_COLORS and RAID_CLASS_COLORS[cf] then
            local c = RAID_CLASS_COLORS[cf]
            return c.r or 0.52, c.g or 0.58, c.b or 0.66
        end
    end
    return FALLBACK_CLASS_COLOR[1], FALLBACK_CLASS_COLOR[2], FALLBACK_CLASS_COLOR[3]
end

function ns.ShortPlayerName(name)
    local s = ns.SafeString(name)
    if not s or s == "" then return nil end
    if Ambiguate then
        local ok, amb = pcall(Ambiguate, s, "short")
        local clean = ok and ns.SafeString(amb) or nil
        if clean and clean ~= "" then return clean end
    end
    return (s:match("^([^%-]+)")) or s
end

local SPELL_DISPLAY_ALIASES = {
    ["Flametongue Attack"]   = "Flametongue Weapon",
    ["Frostbrand Attack"]    = "Frostbrand Weapon",
    ["Windfury Attack"]      = "Windfury Weapon",
    ["Stormstrike Off-Hand"] = "Stormstrike",
    ["Searing Bolt"]         = "Searing Totem",
}

function ns.CleanSpellName(name)
    local s = ns.SafeString(name)
    if not s then return nil end
    s = s:gsub("%s+Effect$", "")
    return SPELL_DISPLAY_ALIASES[s] or s
end

-- Canonical name used to match live combat events against C_DamageMeter totals
function ns.CanonicalSpellName(name)
    local s = ns.CleanSpellName(name)
    if not s then return "Melee" end
    if s == "Main Hand" or s == "Off Hand" then
        return "Melee"
    end
    if s:find("^Judgement of ") then
        return "Judgement"
    end
    return s
end

function ns.SafeUnitName(unit)
    if not unit or not UnitName then return nil end
    local ok, name = pcall(UnitName, unit)
    if not ok then return nil end
    return ns.SafeString(name)
end

function ns.IsUnitHostile(unit)
    if not unit or not UnitExists then return false end
    local okE, exists = pcall(UnitExists, unit)
    if not okE or not ns.SafeBool(exists) then return false end
    if UnitCanAttack then
        local okA, canAttack = pcall(UnitCanAttack, "player", unit)
        if okA and not ns.IsSecret(canAttack) then
            return canAttack == true
        end
    end
    return true
end

function ns.IsUnitLiveHostile(unit)
    if not ns.IsUnitHostile(unit) then return false end
    if UnitIsDeadOrGhost then
        local okD, dead = pcall(UnitIsDeadOrGhost, unit)
        if okD and ns.SafeBool(dead) then return false end
    end
    return true
end

function ns.GetActiveEnemyUnit()
    if ns.IsUnitLiveHostile("target") then return "target" end
    if ns.IsUnitLiveHostile("softenemy") then return "softenemy" end
    if ns.IsUnitHostile("target") then return "target" end
    if ns.IsUnitHostile("softenemy") then return "softenemy" end
    return nil
end

--------------------------------------------------------------------------------
-- Shared UI & Event primitives (used across Feed, DotFeed, Timeline, DamageMeter, Tracker, Options)
--------------------------------------------------------------------------------
function ns.SafeRegister(f, event)
    if f then pcall(f.RegisterEvent, f, event) end
end

function ns.SafeRegisterUnit(f, event, unit)
    if not f then return end
    local ok = pcall(f.RegisterUnitEvent, f, event, unit)
    if not ok then
        pcall(f.RegisterEvent, f, event)
    end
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

local BORDER_EDGES = {
    { "TOPLEFT",    "TOPRIGHT",    0, 1 },
    { "BOTTOMLEFT", "BOTTOMRIGHT", 0, 1 },
    { "TOPLEFT",    "BOTTOMLEFT",  1, 0 },
    { "TOPRIGHT",   "BOTTOMRIGHT", 1, 0 },
}

ns.UI = {}

function ns.UI.Fill(frame, color, alpha)
    local t = frame:CreateTexture(nil, "BACKGROUND")
    t:SetAllPoints()
    t:SetColorTexture(color[1], color[2], color[3], alpha or color[4] or 1)
    return t
end

function ns.UI.Border(frame, color, alpha)
    local r, g, b = color[1], color[2], color[3]
    local a = alpha or color[4] or 1
    local edges = {}
    for _, pts in ipairs(BORDER_EDGES) do
        local t = frame:CreateTexture(nil, "BORDER")
        t:SetColorTexture(r, g, b, a)
        t:SetPoint(pts[1])
        t:SetPoint(pts[2])
        if pts[3] > 0 then t:SetWidth(pts[3]) end
        if pts[4] > 0 then t:SetHeight(pts[4]) end
        edges[#edges + 1] = t
    end
    return edges
end

function ns.UI.SetEdgesColor(edges, col, alpha)
    if not edges then return end
    local a = alpha or col[4] or 1
    for _, e in ipairs(edges) do
        e:SetColorTexture(col[1], col[2], col[3], a)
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

function ns.UI.HideTooltipIfOwned(owner)
    if not owner or not GameTooltip or not GameTooltip.IsOwned then return end
    local ok, owned = pcall(GameTooltip.IsOwned, GameTooltip, owner)
    if ok and ns.SafeBool(owned) then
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

-- Dismiss popup menu on any outside mouse press without a full-screen frame eating right-click camera turns
function ns.UI.AttachOutsideClickCloser(menuFrame, onClose, isTriggerHoveredFn)
    if not menuFrame then return end
    menuFrame:HookScript("OnShow", function(self)
        pcall(self.RegisterEvent, self, "GLOBAL_MOUSE_DOWN")
    end)
    menuFrame:HookScript("OnHide", function(self)
        pcall(self.UnregisterEvent, self, "GLOBAL_MOUSE_DOWN")
    end)
    menuFrame:SetScript("OnEvent", function(self, event)
        if event == "GLOBAL_MOUSE_DOWN" and self:IsShown() then
            if self:IsMouseOver() then return end
            if isTriggerHoveredFn and isTriggerHoveredFn() then return end
            if onClose then onClose() else self:Hide() end
        end
    end)
end

-- Shared popup-menu registry so opening any menu (or entering combat) closes all other addon popups automatically
local registeredPopups = {} -- array of { frame = <Frame>, close = <fn> }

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

-- Shared movable overlay controller & registry (eliminates duplicated drag/unlock/reset code across Feed, DotFeed, CombatSummary)
local overlayRegistry = {} -- [key] = controller
local overlayOrder = {}    -- ordered array of controllers

function ns.UI.CreateMovableOverlay(spec)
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

    local kPoint = spec.dbKeys.point
    local kRel   = spec.dbKeys.relPoint
    local kX     = spec.dbKeys.x
    local kY     = spec.dbKeys.y

    local ctrl = {
        key = spec.key,
        featureKey = spec.featureKey,
        frame = container,
        bgTex = bgTex,
        guide = guide,
        unlocked = false,
    }

    guide:SetScript("OnDragStart", function()
        if ctrl.unlocked then
            container:StartMoving()
        end
    end)

    guide:SetScript("OnDragStop", function()
        container:StopMovingOrSizing()
        local point, _, relPoint, x, y = container:GetPoint()
        if ns.db then
            ns.db[kPoint] = ns.SafeString(point) or ns.DEFAULTS[kPoint] or "CENTER"
            ns.db[kRel]   = ns.SafeString(relPoint) or ns.DEFAULTS[kRel] or "CENTER"
            ns.db[kX]     = math.floor((ns.SafeNumber(x) or 0) + 0.5)
            ns.db[kY]     = math.floor((ns.SafeNumber(y) or 0) + 0.5)
        end
    end)

    guide:SetScript("OnMouseUp", function(_, button)
        if ctrl.unlocked and button == "RightButton" then
            ctrl:SetUnlocked(false)
            if spec.lockMsg then
                ns.Print(spec.lockMsg)
            end
            if ns.Options and ns.Options.Refresh then
                ns.Options:Refresh()
            end
        end
    end)

    function ctrl:IsUnlocked()
        return self.unlocked
    end

    function ctrl:ApplyPosition(w, h, bgAlpha)
        if not ns.db then return end
        local db = ns.db
        container:ClearAllPoints()
        container:SetSize(w, h)
        container:SetPoint(
            db[kPoint] or ns.DEFAULTS[kPoint] or "CENTER",
            UIParent,
            db[kRel] or ns.DEFAULTS[kRel] or "CENTER",
            db[kX] or ns.DEFAULTS[kX] or 0,
            db[kY] or ns.DEFAULTS[kY] or 0
        )
        if bgTex and bgAlpha ~= nil then
            bgTex:SetColorTexture(0.04, 0.05, 0.07, bgAlpha)
        end
        guide:SetShown(self.unlocked)
    end

    function ctrl:SetUnlocked(flag)
        self.unlocked = flag and true or false
        guide:SetShown(self.unlocked)
        if spec.onUnlockChanged then
            spec.onUnlockChanged(self.unlocked)
        end
    end

    function ctrl:ResetPosition()
        if not ns.db then return end
        ns.db[kPoint] = ns.DEFAULTS[kPoint]
        ns.db[kRel]   = ns.DEFAULTS[kRel]
        ns.db[kX]     = ns.DEFAULTS[kX]
        ns.db[kY]     = ns.DEFAULTS[kY]
        if spec.onResetPosition then
            spec.onResetPosition()
        end
    end

    if spec.key then
        if not overlayRegistry[spec.key] then
            overlayOrder[#overlayOrder + 1] = ctrl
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

--------------------------------------------------------------------------------
-- Shared C_DamageMeter safe query helpers (Forever 16001)
--------------------------------------------------------------------------------
function ns.IsDamageDoneSessionUpdate(dmTypeArg, dmSidArg)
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

-- Compute positive per-ability damage deltas between cumulative C_DamageMeter spells and a prior phase's spells
function ns.ComputeDeltaSpells(cumSpells, prevSpells)
    local prevByName = {}
    for _, sp in ipairs(prevSpells or {}) do
        if sp.name then
            prevByName[sp.name] = (prevByName[sp.name] or 0) + (ns.SafeNumber(sp.total) or 0)
        end
    end
    local deltaList = {}
    local deltaSum = 0
    for _, sp in ipairs(cumSpells or {}) do
        local curTot = ns.SafeNumber(sp.total) or 0
        local prevTot = prevByName[sp.name] or 0
        local d = math.max(0, curTot - prevTot)
        if d > 0 then
            deltaSum = deltaSum + d
            deltaList[#deltaList + 1] = {
                name = sp.name,
                icon = sp.icon,
                total = d,
                pct = 0,
                school = sp.school or 1,
                isDot = sp.isDot,
                isPet = sp.isPet,
            }
        end
    end
    table.sort(deltaList, function(a, b)
        if a.total ~= b.total then return a.total > b.total end
        return (a.name or "") < (b.name or "")
    end)
    for _, sp in ipairs(deltaList) do
        sp.pct = (deltaSum > 0) and ((sp.total / deltaSum) * 100) or 0
    end
    return deltaList, deltaSum
end

function ns.GetNativeDamageSession(sessionType)
    if not sessionType or not C_DamageMeter or not Enum or not Enum.DamageMeterType then
        return nil, false
    end
    local ok, session = pcall(C_DamageMeter.GetCombatSessionFromType, sessionType, Enum.DamageMeterType.DamageDone)
    if not ok then return nil, false end
    if ns.IsSecret(session) then return nil, true end
    if type(session) ~= "table" then return nil, false end
    return session, false
end

function ns.GetNativeDamageSessionByID(sessionID)
    if not sessionID or not C_DamageMeter or not C_DamageMeter.GetCombatSessionFromID or not Enum or not Enum.DamageMeterType then
        return nil, false
    end
    local ok, session = pcall(C_DamageMeter.GetCombatSessionFromID, sessionID, Enum.DamageMeterType.DamageDone)
    if not ok then return nil, false end
    if ns.IsSecret(session) then return nil, true end
    if type(session) ~= "table" then return nil, false end
    return session, false
end

function ns.GetNativeSourceSpells(sessionType, sessionID, sourceGUID, sourceCreatureID)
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

    local ok, container
    if sessionID and C_DamageMeter.GetCombatSessionSourceFromID then
        ok, container = pcall(C_DamageMeter.GetCombatSessionSourceFromID, sessionID, Enum.DamageMeterType.DamageDone, guid, creatureID)
    elseif sessionType and C_DamageMeter.GetCombatSessionSourceFromType then
        ok, container = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, Enum.DamageMeterType.DamageDone, guid, creatureID)
    end
    if not ok then return nil, false end
    if ns.IsSecret(container) then return nil, true end
    if type(container) ~= "table" then return nil, false end

    local spells = container.combatSpells
    if ns.IsSecret(spells) then return nil, true end
    if type(spells) ~= "table" then return nil, false end
    return spells, false
end

--------------------------------------------------------------------------------
-- Equipment, Spell & CVar safe lookups
--------------------------------------------------------------------------------
local function GetSafeInventoryTexture(slot, fallback)
    if GetInventoryItemTexture then
        local ok, tex = pcall(GetInventoryItemTexture, "player", slot)
        if ok and not ns.IsSecret(tex) and tex ~= nil then
            return tex
        end
    end
    return fallback
end

function ns.GetMainHandIcon()
    return GetSafeInventoryTexture(16, 135274) -- classic sword fallback
end

function ns.GetOffHandIcon()
    return GetSafeInventoryTexture(17, 135328) -- classic offhand dagger fallback
end

function ns.GetRangedIcon()
    return GetSafeInventoryTexture(18, 135498) -- classic bow fallback
end

function ns.GetEquippedItemName(slot)
    if GetInventoryItemLink then
        local ok, link = pcall(GetInventoryItemLink, "player", slot)
        local s = ok and ns.SafeString(link) or nil
        if s then
            local name = s:match("%[(.-)%]")
            if name then return name end
        end
    end
    return nil
end

function ns.GetPetIconSafe()
    if GetPetIcon then
        local ok, tex = pcall(GetPetIcon)
        if ok and not ns.IsSecret(tex) and tex ~= nil then
            return tex
        end
    end
    return 132161 -- classic beast paw fallback
end

function ns.IsHarmfulSpellSafe(spellID, spellName)
    local query = ns.SafeNumber(spellID) or ns.SafeString(spellName)
    if not query then return nil end
    if C_Spell and C_Spell.IsSpellHarmful then
        local ok, res = pcall(C_Spell.IsSpellHarmful, query)
        if ok and not ns.IsSecret(res) and res ~= nil then
            return res == true
        end
    end
    return nil
end

local spellInfoCache = {}     -- [numericSpellID] = { name, icon, spellID, castTime }
local spellNameInfoCache = {} -- [spellName]      = { name, icon, spellID, castTime }

function ns.GetSpellInfoSafe(spellIdentifier)
    if ns.IsSecret(spellIdentifier) or spellIdentifier == nil then
        return nil, nil, nil, nil
    end
    local idType = type(spellIdentifier)
    if idType == "number" then
        local cached = spellInfoCache[spellIdentifier]
        if cached then
            return cached[1], cached[2], cached[3], cached[4]
        end
    elseif idType == "string" then
        local cached = spellNameInfoCache[spellIdentifier]
        if cached then
            return cached[1], cached[2], cached[3], cached[4]
        end
    end

    local name, icon, spellID, castTime
    if C_Spell and C_Spell.GetSpellInfo then
        local ok, info = pcall(C_Spell.GetSpellInfo, spellIdentifier)
        if ok and not ns.IsSecret(info) and type(info) == "table" then
            name = ns.SafeString(info.name)
            icon = ns.SafeNumber(info.iconID)
            spellID = ns.SafeNumber(info.spellID)
            castTime = ns.SafeNumber(info.castTime)
        end
    elseif GetSpellInfo then
        local ok, n, _, ic, ct, _, _, sid = pcall(GetSpellInfo, spellIdentifier)
        if ok then
            name = ns.SafeString(n)
            icon = ns.SafeNumber(ic)
            spellID = ns.SafeNumber(sid)
            castTime = ns.SafeNumber(ct)
        end
    end

    if name and spellID then
        local entry = { name, icon, spellID, castTime }
        spellInfoCache[spellID] = entry
        if idType == "string" then
            spellNameInfoCache[spellIdentifier] = entry
        end
        spellNameInfoCache[name] = entry
    end
    return name, icon, spellID, castTime
end

function ns.GetCVarSafe(name)
    if C_CVar and C_CVar.GetCVar then
        local ok, val = pcall(C_CVar.GetCVar, name)
        if ok and not ns.IsSecret(val) then return val end
    elseif GetCVar then
        local ok, val = pcall(GetCVar, name)
        if ok and not ns.IsSecret(val) then return val end
    end
    return nil
end

function ns.SetCVarSafe(name, value)
    local valStr = tostring(value)
    if C_CVar and C_CVar.SetCVar then
        pcall(C_CVar.SetCVar, name, valStr)
    elseif SetCVar then
        pcall(SetCVar, name, valStr)
    end
end

function ns.GetFontPath()
    local key = ns.db and ns.db.font or "friz"
    for _, f in ipairs(ns.FONTS) do
        if f.key == key then
            return f.path
        end
    end
    return "Fonts\\FRIZQT__.TTF"
end

function ns.GetOutlineFlag()
    local key = ns.db and ns.db.outline or "OUTLINE"
    for _, o in ipairs(ns.OUTLINES) do
        if o.key == key then
            return o.flag
        end
    end
    return "OUTLINE"
end

function ns.GetSchoolColor(schoolMask)
    local defaultDmg = (ns.db and ns.db.colors and ns.db.colors.damage) or ns.DEFAULTS.colors.damage
    local mask = ns.SafeNumber(schoolMask)
    if not mask or mask <= 1 then
        return defaultDmg
    end
    if ns.SCHOOL_COLORS[mask] then
        return ns.SCHOOL_COLORS[mask]
    end
    if bit and bit.band then
        for _, flag in ipairs(MULTI_SCHOOL_PRIORITY) do
            if bit.band(mask, flag) ~= 0 then
                return ns.SCHOOL_COLORS[flag]
            end
        end
    end
    return defaultDmg
end

--------------------------------------------------------------------------------
-- SavedVariables deep-merge
--------------------------------------------------------------------------------
local function CopyDefaults(dst, src)
    if type(dst) ~= "table" then dst = {} end
    for k, v in pairs(src) do
        if type(v) == "table" then
            dst[k] = CopyDefaults(dst[k], v)
        elseif dst[k] == nil or type(dst[k]) ~= type(v) then
            dst[k] = v
        end
    end
    return dst
end

--------------------------------------------------------------------------------
-- Extensible Feature Registry & Zero-Footprint Module Loader
-- Future features should call `ns.RegisterFeature({ key = ..., label = ..., ... })`
-- so toggling a feature off skips its initialization and unmounts its tables.
--------------------------------------------------------------------------------
local featureRegistry = {} -- [key] = spec
local featureOrder = {}    -- sorted array of specs
local serviceRegistry = {} -- [serviceKey] = { key, order, exports, onInit, onSetActive }
local serviceOrder = {}    -- sorted array of service specs
local loadedFeatures = {}  -- [key] = true if initialized in current session
local loadedServices = {}  -- [serviceKey] = true if initialized in current session

function ns.RegisterService(spec)
    if type(spec) ~= "table" or type(spec.key) ~= "string" or spec.key == "" then
        return
    end
    if not serviceRegistry[spec.key] then
        serviceOrder[#serviceOrder + 1] = spec
    else
        for i = 1, #serviceOrder do
            if serviceOrder[i].key == spec.key then
                serviceOrder[i] = spec
                break
            end
        end
    end
    serviceRegistry[spec.key] = spec
    table.sort(serviceOrder, function(a, b)
        local oa, ob = a.order or 100, b.order or 100
        if oa ~= ob then return oa < ob end
        return (a.key or "") < (b.key or "")
    end)
end

function ns.RegisterFeature(spec)
    if type(spec) ~= "table" or type(spec.key) ~= "string" or spec.key == "" then
        return
    end
    local defaultEnabled = (spec.default ~= false)
    ns.DEFAULTS.features[spec.key] = defaultEnabled

    if not featureRegistry[spec.key] then
        featureOrder[#featureOrder + 1] = spec
    else
        for i = 1, #featureOrder do
            if featureOrder[i].key == spec.key then
                featureOrder[i] = spec
                break
            end
        end
    end
    featureRegistry[spec.key] = spec
    table.sort(featureOrder, function(a, b)
        local oa, ob = a.order or 100, b.order or 100
        if oa ~= ob then return oa < ob end
        return (a.key or "") < (b.key or "")
    end)
end

function ns.GetFeatures()
    return featureOrder
end

function ns.GetFeatureForTab(tabKey)
    if not tabKey then return nil end
    for i = 1, #featureOrder do
        local spec = featureOrder[i]
        for _, tk in ipairs(spec.optionTabs or {}) do
            if tk == tabKey then
                return spec
            end
        end
    end
    return nil
end

function ns.IsFeatureEnabled(key)
    local spec = key and featureRegistry[key]
    local def = (not spec) or (spec.default ~= false)
    if not ns.db or type(ns.db.features) ~= "table" then
        return def
    end
    local val = ns.db.features[key]
    if val == nil then return def end
    return val == true
end

function ns.IsFeatureLoaded(key)
    return loadedFeatures[key] == true
end

function ns.IsFeatureActive(key)
    return loadedFeatures[key] == true and ns.IsFeatureEnabled(key)
end

-- Returns stateKey ("LOADED" | "PENDING_LOAD" | "PAUSED" | "UNLOADED"), enabled, loaded, active
function ns.GetFeatureState(key)
    local enabled = ns.IsFeatureEnabled(key)
    local loaded = ns.IsFeatureLoaded(key)
    if enabled and loaded then
        return "LOADED", true, true, true
    elseif enabled and not loaded then
        return "PENDING_LOAD", true, false, false
    elseif not enabled and loaded then
        return "PAUSED", false, true, false
    end
    return "UNLOADED", false, false, false
end

function ns.IsServiceActive(serviceKey)
    if not loadedServices[serviceKey] then return false end
    for i = 1, #featureOrder do
        local spec = featureOrder[i]
        if ns.IsFeatureActive(spec.key) then
            for _, svc in ipairs(spec.services or {}) do
                if svc == serviceKey then
                    return true
                end
            end
        end
    end
    return false
end

function ns.NeedsFeatureReload()
    for i = 1, #featureOrder do
        local k = featureOrder[i].key
        if ns.IsFeatureEnabled(k) ~= ns.IsFeatureLoaded(k) then
            return true
        end
    end
    return false
end

function ns.SetFeatureEnabled(key, enabled)
    if not ns.db or not featureRegistry[key] then return end
    ns.db.features = ns.db.features or {}
    local nextVal = enabled and true or false
    ns.db.features[key] = nextVal

    local spec = featureRegistry[key]
    if loadedFeatures[key] and spec.onSetActive then
        spec.onSetActive(nextVal)
    end
    for i = 1, #serviceOrder do
        local svc = serviceOrder[i]
        if loadedServices[svc.key] and svc.onSetActive then
            svc.onSetActive(ns.IsServiceActive(svc.key))
        end
    end
    if ns.Options and ns.Options.Refresh then
        ns.Options:Refresh()
    end
end

function ns.IsCombatActive()
    if ns.CombatController and ns.CombatController.IsInCombat then
        return ns.CombatController:IsInCombat()
    end
    if ns.Tracker and ns.Tracker.IsInCombat then
        return ns.Tracker:IsInCombat()
    end
    if UnitAffectingCombat then
        local ok, fighting = pcall(UnitAffectingCombat, "player")
        return ok and ns.SafeBool(fighting) or false
    end
    return false
end

function ns.NotifySettingsChanged(kind)
    if kind == "colors" then
        if ns.IsFeatureActive("feeds") then
            if ns.Feed and ns.Feed.ReflowActive then ns.Feed:ReflowActive() end
            if ns.DotFeed and ns.DotFeed.ApplyLayout then ns.DotFeed:ApplyLayout() end
            if ns.CooldownFeed and ns.CooldownFeed.ReflowActive then ns.CooldownFeed:ReflowActive() end
        end
        if ns.IsFeatureActive("combatSummary") and ns.CombatSummary and ns.CombatSummary.ApplyLayout then
            ns.CombatSummary:ApplyLayout()
        end
        if ns.IsServiceActive("timeline") and ns.Timeline and ns.Timeline.RefreshColors then
            ns.Timeline:RefreshColors()
        end
        if ns.IsFeatureActive("damageMeter") and ns.DamageMeter and ns.DamageMeter.OnSettingsChanged then
            ns.DamageMeter:OnSettingsChanged("colors")
        end
    elseif kind == "typography" then
        if ns.IsFeatureActive("feeds") then
            if ns.Feed and ns.Feed.ReflowActive then ns.Feed:ReflowActive() end
            if ns.DotFeed and ns.DotFeed.ApplyLayout then ns.DotFeed:ApplyLayout() end
            if ns.CooldownFeed and ns.CooldownFeed.ReflowActive then ns.CooldownFeed:ReflowActive() end
        end
        if ns.IsFeatureActive("combatSummary") and ns.CombatSummary and ns.CombatSummary.ApplyLayout then
            ns.CombatSummary:ApplyLayout()
        end
    elseif kind == "buffImpact" then
        if ns.IsFeatureActive("combatSummary") and ns.CombatSummary and ns.CombatSummary.ApplyLayout then
            ns.CombatSummary:ApplyLayout()
        end
        if ns.IsServiceActive("timeline") and ns.Timeline and ns.Timeline.RefreshColors then
            ns.Timeline:RefreshColors()
        end
        if ns.IsFeatureActive("damageMeter") and ns.DamageMeter and ns.DamageMeter.OnSettingsChanged then
            ns.DamageMeter:OnSettingsChanged("buffImpact")
        end
    elseif kind == "petFilter" then
        if ns.IsFeatureActive("damageMeter") and ns.DamageMeter and ns.DamageMeter.OnSettingsChanged then
            ns.DamageMeter:OnSettingsChanged("petFilter")
        end
    end
end

-- Single shared sample combat dataset consumed by Feed:RunTestBurst() and CombatSummary:RunTestPreview()
function ns.BuildSampleCombatPreview(seedTimelineIfEmpty)
    local function iconOr(name, fallback)
        local _, ic = ns.GetSpellInfoSafe(name)
        return ic or fallback
    end

    local icons = {
        mongoose = iconOr("Mongoose Bite", 132212),
        raptor   = iconOr("Raptor Strike", 132223),
        fiery    = iconOr("Fiery Weapon", 135818),
        crusader = iconOr("Holy Strength", 135940),
        serpent  = iconOr("Serpent Sting", 132204),
        immo     = iconOr("Immolation Trap", 135813),
        rapid    = iconOr("Rapid Fire", 132208),
        might    = iconOr("Blessing of Might", 135906),
        motw     = iconOr("Mark of the Wild", 136078),
        qs       = iconOr("Quick Strikes", 132111),
        melee    = ns.GetMainHandIcon(),
        offhand  = ns.GetOffHandIcon(),
        pet      = ns.GetPetIconSafe(),
        thrash   = 135328,
    }

    local showPets = not (ns.db and ns.db.filterPetHits)
    local previewTotal = showPets and 1440 or 1354

    local summaryEntries = {
        { name = "Serpent Sting",   icon = icons.serpent,  total = 393, school = 8 },
        { name = "Mongoose Bite",   icon = icons.mongoose, total = 312, school = 1 },
        { name = "Melee",           icon = icons.melee,    total = 252, school = 1 },
        { name = "Raptor Strike",   icon = icons.raptor,   total = 247, school = 1 },
        { name = "Immolation Trap", icon = icons.immo,     total = 108, school = 4 },
    }
    if showPets then
        summaryEntries[#summaryEntries + 1] = { name = "Pet: Claw", icon = icons.pet, total = 86, school = 1 }
    end
    summaryEntries[#summaryEntries + 1] = { name = "Fiery Weapon", icon = icons.fiery, total = 42, school = 4 }

    local procEntries = {
        { name = "Thrash",        icon = icons.thrash,   count = 2 },
        { name = "Quick Strikes", icon = icons.qs,       count = 2 },
        { name = "Mongoose Bite", icon = icons.mongoose, count = 1 },
        { name = "Holy Strength", icon = icons.crusader, count = 1 },
    }
    local buffEntries = {
        { name = "Rapid Fire",        icon = icons.rapid, total = 218 },
        { name = "Blessing of Might", icon = icons.might, total = 142 },
        { name = "Quick Strikes",     icon = icons.qs,    total = 95  },
        { name = "Mark of the Wild",  icon = icons.motw,  total = 64  },
    }

    if seedTimelineIfEmpty and ns.BuffImpact and ns.BuffImpact.GetLastTimelineSnapshot and not ns.BuffImpact:GetLastTimelineSnapshot() then
        local dmgTracks = {
            {
                name = "Serpent Sting", icon = icons.serpent, total = 393, school = 8,
                hits = {
                    { t = 3.0, damage = 131, isCrit = false, targetType = "Beast" },
                    { t = 6.0, damage = 131, isCrit = false, targetType = "Beast" },
                    { t = 9.0, damage = 131, isCrit = false, targetType = "Beast" },
                },
            },
            {
                name = "Mongoose Bite", icon = icons.mongoose, total = 312, school = 1,
                hits = {
                    { t = 5.4, damage = 104, isCrit = false, targetType = "Beast" },
                    { t = 12.1, damage = 208, isCrit = true, targetType = "Beast" },
                },
            },
            {
                name = "Melee", icon = icons.melee, total = 252, school = 1,
                hits = {
                    { t = 0.8,  damage = 36, isCrit = false, targetType = "Beast" },
                    { t = 3.2,  damage = 36, isCrit = false, targetType = "Beast" },
                    { t = 5.0,  damage = 72, isCrit = true,  targetType = "Beast" },
                    { t = 7.1,  damage = 36, isCrit = false, targetType = "Beast" },
                    { t = 11.4, damage = 36, isCrit = false, targetType = "Beast" },
                    { t = 13.6, damage = 0,  isCrit = false, isMiss = true, missType = "Dodge", targetType = "Beast" },
                    { t = 15.8, damage = 36, isCrit = false, targetType = "Beast" },
                },
            },
            {
                name = "Raptor Strike", icon = icons.raptor, total = 247, school = 1,
                hits = {
                    { t = 2.1, damage = 112, isCrit = false, targetType = "Beast" },
                    { t = 9.4, damage = 135, isCrit = true,  targetType = "Beast" },
                },
            },
            {
                name = "Immolation Trap", icon = icons.immo, total = 108, school = 4,
                hits = {
                    { t = 4.5, damage = 54, isCrit = false, targetType = "Beast" },
                    { t = 7.5, damage = 54, isCrit = false, targetType = "Beast" },
                },
            },
        }
        if showPets then
            dmgTracks[#dmgTracks + 1] = {
                name = "Pet: Claw", icon = icons.pet, total = 86, school = 1,
                hits = { { t = 3.8, damage = 86, isCrit = false, targetType = "Beast" } },
            }
        end
        dmgTracks[#dmgTracks + 1] = {
            name = "Fiery Weapon", icon = icons.fiery, total = 42, school = 4,
            hits = { { t = 5.0, damage = 42, isCrit = false, targetType = "Beast" } },
        }
        ns.BuffImpact:SetLastTimelineSnapshot({
            duration = 18.0,
            grandTotal = previewTotal,
            damageTracks = dmgTracks,
            buffTracks = {
                { name = "Rapid Fire",        icon = icons.rapid, estTotal = 218, intervals = { { start = 0.5, stop = 15.5 } } },
                { name = "Blessing of Might", icon = icons.might, estTotal = 142, intervals = { { start = 0.0, stop = 18.0 } } },
                { name = "Quick Strikes",     icon = icons.qs,    estTotal = 95,  intervals = { { start = 3.3, stop = 15.3 } } },
                { name = "Mark of the Wild",  icon = icons.motw,  estTotal = 64,  intervals = { { start = 0.0, stop = 18.0 } } },
            },
            procTracks = {
                { name = "Thrash",        icon = icons.thrash,   count = 2, points = { 5.0, 11.4 } },
                { name = "Quick Strikes", icon = icons.qs,       count = 2, points = { 3.2, 8.9 } },
                { name = "Mongoose Bite", icon = icons.mongoose, count = 1, points = { 5.2 } },
                { name = "Holy Strength", icon = icons.crusader, count = 1, points = { 11.8 } },
            },
        })
    end

    return {
        icons = icons,
        showPets = showPets,
        previewTotal = previewTotal,
        summaryEntries = summaryEntries,
        procEntries = procEntries,
        buffEntries = buffEntries,
    }
end

local BLIZZARD_DAMAGE_FCT_CVARS = {
    "floatingCombatTextCombatDamage_v2",
    "floatingCombatTextCombatLogPeriodicSpells_v2",
    "floatingCombatTextPetMeleeDamage_v2",
    "floatingCombatTextPetSpellDamage_v2",
    "floatingCombatTextPetSpellDamage",
    "floatingCombatTextCombatDamage",
    "floatingCombatTextCombatLogPeriodicSpells",
    "floatingCombatTextPetMeleeDamage",
}

-- Restores Blizzard FCT CVars ONLY if Combee previously modified & saved them (maximizes compatibility with other FCT addons!)
function ns.RestoreBlizzardFCTIfSaved()
    local db = ns.db
    if not db or type(db.savedBlizzardFCTCVars) ~= "table" or next(db.savedBlizzardFCTCVars) == nil then
        return
    end
    for _, cvar in ipairs(BLIZZARD_DAMAGE_FCT_CVARS) do
        local saved = db.savedBlizzardFCTCVars[cvar]
        if saved ~= nil and ns.GetCVarSafe(cvar) ~= nil then
            local restore = (saved == "0") and "1" or saved
            ns.SetCVarSafe(cvar, restore)
        end
    end
    wipe(db.savedBlizzardFCTCVars)
end

function ns.ApplyBlizzardFCTSetting()
    local db = ns.db
    if not db then return end
    if type(db.savedBlizzardFCTCVars) ~= "table" then
        db.savedBlizzardFCTCVars = {}
    end

    -- Never hide or overwrite Blizzard FCT CVars when the Combat Feeds feature is disabled!
    if not ns.IsFeatureActive("feeds") then
        ns.RestoreBlizzardFCTIfSaved()
        return
    end

    if db.hideBlizzardDamage then
        for _, cvar in ipairs(BLIZZARD_DAMAGE_FCT_CVARS) do
            local cur = ns.GetCVarSafe(cvar)
            if cur ~= nil then
                if db.savedBlizzardFCTCVars[cvar] == nil then
                    db.savedBlizzardFCTCVars[cvar] = cur
                end
                ns.SetCVarSafe(cvar, "0")
            end
        end
    else
        ns.RestoreBlizzardFCTIfSaved()
    end
end

function ns.Print(msg)
    if DEFAULT_CHAT_FRAME then
        local hex = ns.GetTheme().accentHex
        DEFAULT_CHAT_FRAME:AddMessage(hex .. "[Combee]|r " .. tostring(msg))
    end
end

--------------------------------------------------------------------------------
-- End-of-combat buffered debug logger (zero hot-path overhead when disabled)
--------------------------------------------------------------------------------
local debugInCombat = false
local debugCombatStart = 0
local debugBuffer = {}
local debugPrePull = {}
local lastDebugLogLines = {}

function ns.IsDebug()
    return ns.db ~= nil and ns.db.debug == true
end

function ns.FlushCombatDebugLog()
    debugInCombat = false
    if not ns.IsDebug() then
        wipe(debugBuffer)
        return
    end
    if #debugBuffer == 0 then return end

    wipe(lastDebugLogLines)
    local t0 = debugCombatStart
    if t0 <= 0 then t0 = debugBuffer[1].t end
    local hex = ns.GetTheme().accentHex

    ns.Print(string.format("%s=== Combat Debug Log (%d events) ===|r", hex, #debugBuffer))
    for _, item in ipairs(debugBuffer) do
        local line = string.format("[%+.2fs] %s", item.t - t0, item.msg)
        lastDebugLogLines[#lastDebugLogLines + 1] = line
        ns.Print("|cff99aabb" .. line .. "|r")
    end
    ns.Print(hex .. "=== End Combat Debug Log ===|r")

    if ns.db then
        ns.db.lastDebugLog = table.concat(lastDebugLogLines, "\n")
    end
    wipe(debugBuffer)
end

function ns.StartCombatDebugLog(now)
    -- If rapid re-combat occurred within 0.20s before the post-combat timer flushed, flush first!
    if #debugBuffer > 0 and ns.IsDebug() then
        ns.FlushCombatDebugLog()
    end
    debugInCombat = true
    debugCombatStart = now or GetTime()
    wipe(debugBuffer)
    for _, item in ipairs(debugPrePull) do
        if (debugCombatStart - item.t) <= 2.0 then
            debugBuffer[#debugBuffer + 1] = item
        end
    end
    wipe(debugPrePull)
end

function ns.PrintLastDebugLog()
    if #lastDebugLogLines == 0 and ns.db and type(ns.db.lastDebugLog) == "string" and ns.db.lastDebugLog ~= "" then
        for line in ns.db.lastDebugLog:gmatch("[^\r\n]+") do
            lastDebugLogLines[#lastDebugLogLines + 1] = line
        end
    end
    local hex = ns.GetTheme().accentHex
    if #lastDebugLogLines == 0 then
        ns.Print("No combat debug log recorded yet (enable " .. hex .. "/combee debug|r and finish a fight).")
        return
    end
    ns.Print(string.format("%s=== Last Combat Debug Log (%d events) ===|r", hex, #lastDebugLogLines))
    for _, line in ipairs(lastDebugLogLines) do
        ns.Print("|cff99aabb" .. line .. "|r")
    end
    ns.Print(hex .. "=== End Combat Debug Log ===|r")
end

function ns.Debug(fmt, ...)
    if not ns.IsDebug() then return end
    local now = GetTime()
    local text
    if select("#", ...) > 0 then
        text = string.format(tostring(fmt), ...)
    else
        text = tostring(fmt)
    end
    if debugInCombat then
        if #debugBuffer < 400 then
            debugBuffer[#debugBuffer + 1] = { t = now, msg = text }
        end
    else
        debugPrePull[#debugPrePull + 1] = { t = now, msg = text }
        while #debugPrePull > 25 or (#debugPrePull > 0 and (now - debugPrePull[1].t) > 2.5) do
            table.remove(debugPrePull, 1)
        end
    end
end

--------------------------------------------------------------------------------
-- Bootstrap & Slash Commands
--------------------------------------------------------------------------------
local boot = CreateFrame("Frame")
boot:RegisterEvent("ADDON_LOADED")
boot:RegisterEvent("PLAYER_LOGIN")

local function MigrateLegacySavedState(rawDB)
    if type(rawDB) ~= "table" then return end
    -- Migrate legacy showCombatSummary checkbox into the new `combatSummary` global feature toggle
    if rawDB.showCombatSummary == false then
        rawDB.features = (type(rawDB.features) == "table") and rawDB.features or {}
        if rawDB.features.combatSummary == nil then
            rawDB.features.combatSummary = false
        end
    end
    -- Migrate prior docked DoT / Summary position relative to a customized main feed position
    if rawDB.x ~= nil and rawDB.dotX == nil then
        local basePt = (type(rawDB.point) == "string" and rawDB.point) or "CENTER"
        local baseRel = (type(rawDB.relativePoint) == "string" and rawDB.relativePoint) or basePt
        local baseX = (type(rawDB.x) == "number" and rawDB.x) or 220
        local baseY = (type(rawDB.y) == "number" and rawDB.y) or 40
        local baseW = (type(rawDB.width) == "number" and rawDB.width) or 220
        local wasLeft = (rawDB.dotFeedSide == "LEFT")
        local offsetX = wasLeft and -(math.floor(baseW * 0.5) + 102) or (math.floor(baseW * 0.5) + 102)

        rawDB.dotPoint = basePt
        rawDB.dotRelPoint = baseRel
        rawDB.dotX = baseX + offsetX
        rawDB.dotY = baseY + 30
        rawDB.dotAlign = wasLeft and "RIGHT" or "LEFT"

        if rawDB.summaryX == nil then
            rawDB.summaryPoint = basePt
            rawDB.summaryRelPoint = baseRel
            rawDB.summaryX = baseX + offsetX
            rawDB.summaryY = baseY - 75
        end
    end
    -- Migrate legacy string `lastInstanceKey` to structured `lastInstance` table
    if rawDB.lastInstance == nil and type(rawDB.lastInstanceKey) == "string" then
        local mStr, dStr, rest = rawDB.lastInstanceKey:match("^(%d+):(%d+):(.+)$")
        if mStr then
            local mNum = tonumber(mStr) or 0
            local dNum = tonumber(dStr) or 0
            local isKnownType = (rest == "party" or rest == "raid" or rest == "scenario" or rest == "pvp" or rest == "arena")
            rawDB.lastInstance = {
                mapID = mNum,
                diffID = dNum,
                instType = isKnownType and rest or "party",
                name = (not isKnownType and rest ~= "none") and rest or nil,
            }
        end
    end
end

local function CleanLegacySavedKeys(db)
    if type(db) ~= "table" then return end
    db.savedBlizzardDamageCVar = nil
    db.includePet = nil
    db.iconSize = nil
    db.showSpellNamesOnProcs = nil
    db.showCombatSummary = nil
    db.dotFeedSide = nil
    db.lastInstanceKey = nil
    db.lastInstanceExitTime = nil
    if type(db.colors) == "table" then
        db.colors.pet = nil
    end
    if not db.debug then
        db.lastDebugLog = nil
    end
end

local function EnsureDBInitialized()
    if ns.db then return end
    MigrateLegacySavedState(CombeeDB)
    CombeeDB = CopyDefaults(CombeeDB, ns.DEFAULTS)
    CleanLegacySavedKeys(CombeeDB)
    ns.db = CombeeDB
end

local function BootstrapFeatures()
    local neededServices = {}
    local unmountedAny = false

    for i = 1, #featureOrder do
        local spec = featureOrder[i]
        if ns.IsFeatureEnabled(spec.key) then
            loadedFeatures[spec.key] = true
            for _, svc in ipairs(spec.services or {}) do
                neededServices[svc] = true
            end
        else
            loadedFeatures[spec.key] = false
            if spec.onSkipped then
                spec.onSkipped()
            end
            for _, modName in ipairs(spec.modules or {}) do
                ns[modName] = nil
                unmountedAny = true
            end
        end
    end

    for i = 1, #serviceOrder do
        local svc = serviceOrder[i]
        if neededServices[svc.key] then
            loadedServices[svc.key] = true
        else
            loadedServices[svc.key] = false
            for _, expName in ipairs(svc.exports or {}) do
                ns[expName] = nil
                unmountedAny = true
            end
        end
    end

    for i = 1, #featureOrder do
        local spec = featureOrder[i]
        if loadedFeatures[spec.key] and spec.onInit then
            spec.onInit()
        end
    end

    for i = 1, #serviceOrder do
        local svc = serviceOrder[i]
        if loadedServices[svc.key] and svc.onInit then
            svc.onInit()
        end
    end

    if unmountedAny and collectgarbage then
        collectgarbage("collect")
    end
end

boot:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        EnsureDBInitialized()
    elseif event == "PLAYER_LOGIN" then
        EnsureDBInitialized()
        BootstrapFeatures()
        if ns.Options and ns.Options.OnLogin then ns.Options:OnLogin() end
    end
end)

function ns.WarnFeaturesInactive(featureKeys, label)
    local hex = ns.GetTheme().accentHex
    local keys = (type(featureKeys) == "table") and featureKeys or { featureKeys }
    for i = 1, #keys do
        if ns.GetFeatureState(keys[i]) == "PENDING_LOAD" then
            ns.Print(label .. " is enabled pending reload — click " .. hex .. "Reload UI|r (" .. hex .. "/reload|r) to load it.")
            return
        end
    end
    ns.Print(label .. " is disabled — enable it in " .. hex .. "/combee|r (General -> Global Features).")
end

function ns.RunTestPreview()
    local feedsOn = ns.IsFeatureActive("feeds")
    local sumOn = ns.IsFeatureActive("combatSummary")
    if not feedsOn and not sumOn then
        ns.WarnFeaturesInactive({ "feeds", "combatSummary" }, "Combat Feeds / Summary")
        return false
    end
    if feedsOn and ns.Feed then
        ns.Feed:RunTestBurst()
    elseif sumOn and ns.CombatSummary then
        ns.CombatSummary:RunTestPreview()
    end
    if feedsOn and ns.db and ns.db.showCooldownFeed ~= false and ns.CooldownFeed then
        ns.CooldownFeed:RunTestBurst()
    end
    return true
end

SLASH_COMBEE1 = "/combee"
SLASH_COMBEE2 = "/cb"
SlashCmdList["COMBEE"] = function(raw)
    local cmd = (raw or ""):match("^%s*(%S*)") or ""
    cmd = cmd:lower()
    local hex = ns.GetTheme().accentHex

    if cmd == "" or cmd == "options" or cmd == "config" then
        if ns.Options then ns.Options:Toggle() end
    elseif cmd == "unlock" or cmd == "move" then
        if not ns.IsFeatureActive("feeds") and not ns.IsFeatureActive("combatSummary") then
            ns.WarnFeaturesInactive({ "feeds", "combatSummary" }, "Combat Feeds / Summary")
            return
        end
        ns.UI.SetOverlaysUnlocked(true)
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
        ns.Print("Overlays unlocked. Drag each frame independently, then right-click or type " .. hex .. "/combee lock|r.")
    elseif cmd == "lock" then
        ns.UI.SetOverlaysUnlocked(false)
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
        ns.Print("Overlays locked.")
    elseif cmd == "test" then
        ns.RunTestPreview()
    elseif cmd == "cd" or cmd == "cooldown" or cmd == "cooldowns" then
        if not ns.IsFeatureActive("feeds") then
            ns.WarnFeaturesInactive("feeds", "Combat Feeds")
            return
        end
        if ns.db and ns.db.showCooldownFeed == false then
            ns.Print("Cooldown Feed is toggled off — enable 'Show live cooldown feed' in " .. hex .. "/combee|r (Combat Feeds -> Cooldown Feed).")
            return
        end
        if ns.CooldownFeed then ns.CooldownFeed:RunTestBurst() end
    elseif cmd == "summary" then
        if not ns.IsFeatureActive("combatSummary") then
            ns.WarnFeaturesInactive("combatSummary", "Combat Summary Popup")
            return
        end
        if ns.CombatSummary then ns.CombatSummary:RunTestPreview() end
    elseif cmd == "timeline" or cmd == "tl" then
        if not ns.IsServiceActive("timeline") or not ns.Timeline then
            ns.WarnFeaturesInactive({ "feeds", "combatSummary", "damageMeter" }, "Combat Timeline")
            return
        end
        ns.Timeline:Toggle()
    elseif cmd == "meter" or cmd == "dm" then
        if not ns.IsFeatureActive("damageMeter") then
            ns.WarnFeaturesInactive("damageMeter", "Live Damage Meter")
            return
        end
        if ns.DamageMeter then ns.DamageMeter:Toggle() end
    elseif cmd == "clear" then
        if not ns.IsFeatureActive("damageMeter") then
            ns.WarnFeaturesInactive("damageMeter", "Live Damage Meter")
            return
        end
        if ns.DamageMeter then ns.DamageMeter:ResetAllData(true) end
    elseif cmd == "reset" then
        if not ns.UI.ResetOverlayPositions() then
            ns.WarnFeaturesInactive({ "feeds", "combatSummary" }, "Combat Feeds / Summary")
            return
        end
        ns.Print("Overlay positions reset.")
    elseif cmd == "debug" then
        ns.db.debug = not ns.db.debug
        if not ns.db.debug then
            ns.db.lastDebugLog = nil
            wipe(lastDebugLogLines)
        end
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
        ns.Print("Debug logging " .. (ns.db.debug and "|cff44ee88ON|r (dumps full event log when combat ends)" or "|cffee6655OFF|r") .. ".")
    elseif cmd == "log" then
        ns.PrintLastDebugLog()
    elseif cmd == "blizz" then
        if not ns.IsFeatureActive("feeds") then
            ns.WarnFeaturesInactive("feeds", "Combat Feeds")
            return
        end
        ns.db.hideBlizzardDamage = not ns.db.hideBlizzardDamage
        ns.ApplyBlizzardFCTSetting()
        if ns.Options and ns.Options.Refresh then ns.Options:Refresh() end
        ns.Print("Blizzard floating damage numbers: " .. (ns.db.hideBlizzardDamage and "|cffee6655Hidden|r" or "|cff44ee88Shown|r"))
    else
        ns.Print(string.format(
            "Commands: %s/combee|r (options), %s/combee meter|r, %s/combee clear|r, %s/combee summary|r, %s/combee cd|r, %s/combee timeline|r, %s/combee unlock|r, %s/combee lock|r, %s/combee test|r, %s/combee reset|r, %s/combee blizz|r, %s/combee debug|r, %s/combee log|r",
            hex, hex, hex, hex, hex, hex, hex, hex, hex, hex, hex, hex, hex
        ))
    end
end
