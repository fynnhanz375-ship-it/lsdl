--[[
=====================================================================
    EXYR v2.4  (build 6)  -  Roblox executor script
    Tabs: Aimbot | Silent Aim | ESP | Exploits | Misc | Configs
    Menu: RIGHT SHIFT      Themes: Gray / Blue / Red / Green
    Modules: live diagnostics, look-while-firing No Recoil, hardened targeting
=====================================================================
]]

--[[
    EXYR v2.4 - Part 1/5
    Core state, config, 2D drawing layer (native Drawing + GUI fallback),
    targeting, camera aimbot, silent aim / magic bullet / no spread hook,
    no recoil, spinbot, keybinds.
    Concatenated into one chunk together with parts 2..5.
]]

local Players          = game:GetService("Players")
local RunService       = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace        = game:GetService("Workspace")
local TweenService     = game:GetService("TweenService")
local HttpService      = game:GetService("HttpService")
local Lighting         = game:GetService("Lighting")
local Stats            = game:GetService("Stats")

local LocalPlayer = Players.LocalPlayer
local mouse = LocalPlayer:GetMouse()

-- If this executor/script is re-executed without a game restart, tear down
-- the previous EXYR instance first (camera bind, hook, GUI, mouse state).
pcall(function()
    if type(getgenv) ~= "function" then return end
    local old = getgenv().EXYR
    if type(old) == "table" and type(old.unload) == "function" then
        old.unload()
    end
end)

local CC = {}
CC.conns = {}
CC.drawings = {}
CC.drawResetHooks = {}
CC.uiDirty = false
CC.listening = nil   -- "Aim" | "Silent" while waiting for a key press
CC.hookError = nil
CC.splashDone = false
CC.unloaded = false
CC.drawMode = "auto" -- "auto" (native Drawing when available) | "gui" (forced GUI 2D)
CC.stats = { fps = 0, ping = 0 }
-- Live diagnostics (shown in the GUI status readouts / Configs tab).
CC.lastTargetInfo = nil
CC.silentTargetInfo = nil
CC.aimActive = false
CC.silentCalls = 0
CC.silentRewrites = 0
CC.silentAttempts = 0
CC.lastRewrite = nil
CC.camPrio = nil
CC.camBoundVal = false
CC.noRecoilFrames = 0
CC.espDrawn = 0
CC.espError = nil
CC.espPlayers = 0
CC.espBoxes = 0
CC.npcCount = 0
CC.targetInfo = nil
CC.raycastError = nil
CC.lastUIError = nil
CC.lastRewriteError = nil

local Config = {
    Aim = {
        Enabled = false,
        Key = { Type = "None", Name = "" },
        Part = "Head",
        FOV = 140,
        Color = { 255, 255, 255 },
        RotateFOV = false,
        RotateSpeed = 90,
        Smooth = 35,
        MaxDist = 600,
        Visible = true,
        Team = true,
    },
    Silent = {
        Enabled = false,
        Key = { Type = "None", Name = "" },
        Part = "Head",
        FOV = 140,
        Color = { 255, 180, 80 },
        RotateFOV = false,
        RotateSpeed = 90,
        MaxDist = 600,
        Visible = true,
        Team = true,
    },
    ESP = {
        Enabled = true,
        Box = true,
        Skeleton = true,
        Name = true,
        Health = true,
        Distance = true,
        Tracer = false,
        TeamColor = false,
        HeadDot = false,
        MaxDist = 1000,
        Color = { 255, 70, 70 },
    },
    Exploits = {
        NoRecoil = false,
        NoSpread = false,
        Magic = false,
        Spin = false,
        SpinSpeed = 180,
        SpinDir = "Right",
    },
    Misc = {
        FPS = true,
        ShowInfo = true,
        FPSBoost = false,
        Potato = false,
        Fullbright = false,
        Theme = "Green",
        ForceGuiDraw = false,
    },
}
CC.Config = Config

-- Immutable factory defaults (deep copy) used by "RESET DEFAULTS".
local function deepCopy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = deepCopy(v) end
    return out
end
CC.defaults = deepCopy(Config)

local function rndHex(len)
    local hex = "0123456789abcdef"
    local out = {}
    for i = 1, len do
        local idx = math.random(1, 16)
        out[i] = hex:sub(idx, idx)
    end
    return table.concat(out)
end
CC.rndHex = rndHex

-- ============================================================
-- BASE64 (config share codes)
-- ============================================================
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function b64encode(data)
    local out = {}
    for i = 1, #data, 3 do
        local a, b, c = data:byte(i, i + 2)
        local n = (a or 0) * 65536 + (b or 0) * 256 + (c or 0)
        local c1 = math.floor(n / 262144) % 64
        local c2 = math.floor(n / 4096) % 64
        local c3 = math.floor(n / 64) % 64
        local c4 = n % 64
        out[#out + 1] = B64:sub(c1 + 1, c1 + 1) .. B64:sub(c2 + 1, c2 + 1)
            .. (b and B64:sub(c3 + 1, c3 + 1) or "=")
            .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
    end
    return table.concat(out)
end

local function b64decode(data)
    data = tostring(data or ""):gsub("[^%w%+/=]", "")
    local lookup = {}
    for i = 1, 64 do lookup[B64:sub(i, i)] = i - 1 end
    local out = {}
    local buf, bits = 0, 0
    for i = 1, #data do
        local ch = data:sub(i, i)
        if ch == "=" then break end
        local v = lookup[ch]
        if v then
            buf = buf * 64 + v
            bits = bits + 6
            if bits >= 8 then
                bits = bits - 8
                local byte = math.floor(buf / (2 ^ bits)) % 256
                out[#out + 1] = string.char(byte)
                buf = buf % (2 ^ bits)
            end
        end
    end
    return table.concat(out)
end

CC.b64encode = b64encode
CC.b64decode = b64decode

-- ============================================================
-- GUI PARENT RESOLUTION (never let a blocked parent abort the script)
-- ============================================================
local function createScreenGui(displayOrder)
    local parents = {}
    local okH, hui = pcall(function() return gethui() end)
    if okH and hui ~= nil then parents[#parents + 1] = hui end

    local okC, cg = pcall(function() return game:GetService("CoreGui") end)
    if okC and cg ~= nil then parents[#parents + 1] = cg end

    local pg = nil
    pcall(function() pg = LocalPlayer:FindFirstChild("PlayerGui") end)
    if pg == nil then
        local okW, res = pcall(function() return LocalPlayer:WaitForChild("PlayerGui", 2) end)
        if okW and res ~= nil then pg = res end
    end
    if pg ~= nil then parents[#parents + 1] = pg end

    for _, parent in ipairs(parents) do
        local gui = Instance.new("ScreenGui")
        local ok = pcall(function()
            gui.Name = rndHex(10)
            gui.ResetOnSpawn = false
            gui.IgnoreGuiInset = true
            gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
            gui.DisplayOrder = displayOrder or 999
            gui.Enabled = true
            gui.Parent = parent
        end)
        if ok and gui.Parent ~= nil then
            return gui
        end
        pcall(function() gui:Destroy() end)
    end

    -- Absolute last resort: do not crash, keep the script alive unparented.
    local gui = Instance.new("ScreenGui")
    pcall(function()
        gui.Name = rndHex(10)
        gui.ResetOnSpawn = false
        gui.IgnoreGuiInset = true
        gui.DisplayOrder = displayOrder or 999
    end)
    return gui
end
CC.createScreenGui = createScreenGui

-- ============================================================
-- 2D DRAWING LAYER: native executor Drawing + GUI fallback
-- ============================================================
local nativeDrawingOk = false
if Drawing ~= nil then
    local ok, probe = pcall(function() return Drawing.new("Square") end)
    if ok and probe ~= nil then
        -- A usable Drawing object must accept the core properties we render
        -- with; otherwise fall back to the GUI 2D renderer instead of
        -- silently drawing nothing.
        local okVis = pcall(function()
            probe.Visible = false
            return probe.Visible == false
        end)
        local okColor = pcall(function()
            probe.Color = Color3.new(1, 1, 1)
            return probe.Color ~= nil
        end)
        if okVis and okColor then
            nativeDrawingOk = true
        end
        pcall(function() probe:Remove() end)
    end
end
CC.hasNativeDrawing = nativeDrawingOk

local guiDrawSet = setmetatable({}, { __mode = "k" })

local function ensureDrawGui()
    local g = CC.drawGui
    if g ~= nil and g.Parent ~= nil then return g end
    g = createScreenGui(998)
    if g == nil then return nil end
    pcall(function()
        g.Name = rndHex(10)
        g.ResetOnSpawn = false
        g.IgnoreGuiInset = true
        g.DisplayOrder = 998
        g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        g.Enabled = true
    end)
    CC.drawGui = g
    return g
end

local function makeGuiDraw(kind)
    local host = ensureDrawGui()
    if host == nil then return nil end

    local props = {
        Visible = false, Color = Color3.new(1, 1, 1), Transparency = 0, Thickness = 1,
        Position = Vector2.new(0, 0), Size = Vector2.new(0, 0),
        From = Vector2.new(0, 0), To = Vector2.new(0, 0),
        Radius = 0, Text = "", Filled = false, Center = false,
        Outline = false, OutlineColor = Color3.new(0, 0, 0),
    }
    local insts = {}
    local removed = false
    local update

    if kind == "Line" then
        local f = Instance.new("Frame")
        f.AnchorPoint = Vector2.new(0.5, 0.5)
        f.BorderSizePixel = 0
        f.BackgroundColor3 = Color3.new(1, 1, 1)
        f.Visible = false
        f.Active = false
        f.ZIndex = 2
        f.Parent = host
        insts.f = f
    elseif kind == "Square" then
        local f = Instance.new("Frame")
        f.BorderSizePixel = 0
        f.BackgroundColor3 = Color3.new(1, 1, 1)
        f.BackgroundTransparency = 1
        f.Visible = false
        f.Active = false
        f.ZIndex = 2
        f.Parent = host
        local s = Instance.new("UIStroke")
        s.Thickness = 1
        s.Color = Color3.new(1, 1, 1)
        s.Parent = f
        insts.f, insts.s = f, s
    elseif kind == "Circle" then
        local f = Instance.new("Frame")
        f.AnchorPoint = Vector2.new(0.5, 0.5)
        f.BorderSizePixel = 0
        f.BackgroundColor3 = Color3.new(1, 1, 1)
        f.BackgroundTransparency = 1
        f.Visible = false
        f.Active = false
        f.ZIndex = 2
        f.Parent = host
        local c = Instance.new("UICorner")
        c.CornerRadius = UDim.new(1, 0)
        c.Parent = f
        local s = Instance.new("UIStroke")
        s.Thickness = 2
        s.Color = Color3.new(1, 1, 1)
        s.Parent = f
        insts.f, insts.s = f, s
    elseif kind == "Text" then
        local t = Instance.new("TextLabel")
        t.BackgroundTransparency = 1
        t.Font = Enum.Font.GothamBold
        t.TextSize = 14
        t.TextColor3 = Color3.new(1, 1, 1)
        t.TextYAlignment = Enum.TextYAlignment.Top
        t.Visible = false
        t.Active = false
        t.ZIndex = 3
        t.Parent = host
        local s = Instance.new("UIStroke")
        s.Thickness = 1
        s.Color = Color3.new(0, 0, 0)
        s.Parent = t
        insts.f, insts.s = t, s
    else
        return nil
    end

    update = function()
        if removed then return end
        local vis = props.Visible and true or false
        local tr = math.clamp(tonumber(props.Transparency) or 0, 0, 1)
        local col = props.Color or Color3.new(1, 1, 1)
        if kind == "Line" then
            local f = insts.f
            local dx = props.To.X - props.From.X
            local dy = props.To.Y - props.From.Y
            local len = math.sqrt(dx * dx + dy * dy)
            if not (vis and len > 0.01) then f.Visible = false return end
            f.Visible = true
            f.Size = UDim2.fromOffset(len, math.max(tonumber(props.Thickness) or 1, 1))
            f.Position = UDim2.fromOffset((props.From.X + props.To.X) * 0.5, (props.From.Y + props.To.Y) * 0.5)
            f.Rotation = math.deg(math.atan2(dy, dx))
            f.BackgroundColor3 = col
            f.BackgroundTransparency = tr
        elseif kind == "Square" then
            local f, s = insts.f, insts.s
            if not vis then f.Visible = false return end
            f.Visible = true
            f.Position = UDim2.fromOffset(props.Position.X, props.Position.Y)
            f.Size = UDim2.fromOffset(math.max(props.Size.X, 0), math.max(props.Size.Y, 0))
            if props.Filled then
                f.BackgroundTransparency = tr
                f.BackgroundColor3 = col
                s.Enabled = false
            else
                f.BackgroundTransparency = 1
                s.Enabled = true
                s.Thickness = math.max(tonumber(props.Thickness) or 1, 0.5)
                s.Color = col
                s.Transparency = tr
            end
        elseif kind == "Circle" then
            local f, s = insts.f, insts.s
            if not vis then f.Visible = false return end
            local r = math.max(tonumber(props.Radius) or 0, 0)
            f.Visible = true
            f.Position = UDim2.fromOffset(props.Position.X, props.Position.Y)
            f.Size = UDim2.fromOffset(r * 2, r * 2)
            if props.Filled then
                f.BackgroundTransparency = tr
                f.BackgroundColor3 = col
                s.Enabled = false
            else
                f.BackgroundTransparency = 1
                s.Enabled = true
                s.Thickness = math.max(tonumber(props.Thickness) or 2, 0.5)
                s.Color = col
                s.Transparency = tr
            end
        elseif kind == "Text" then
            local t, s = insts.f, insts.s
            if not vis then t.Visible = false return end
            t.Visible = true
            t.Text = tostring(props.Text or "")
            t.TextSize = math.clamp(tonumber(props.Size) or 13, 1, 200)
            t.TextColor3 = col
            t.TextTransparency = tr
            t.AnchorPoint = props.Center and Vector2.new(0.5, 0) or Vector2.new(0, 0)
            t.TextXAlignment = props.Center and Enum.TextXAlignment.Center or Enum.TextXAlignment.Left
            t.Size = UDim2.fromOffset(320, 22)
            t.Position = UDim2.fromOffset(props.Position.X, props.Position.Y)
            s.Enabled = props.Outline and true or false
            s.Color = props.OutlineColor or Color3.new(0, 0, 0)
            s.Thickness = 1
        end
    end

    local obj
    local function remove()
        if removed then return end
        removed = true
        for _, o in pairs(insts) do pcall(function() o:Destroy() end) end
        insts = {}
        guiDrawSet[obj] = nil
    end

    obj = setmetatable({}, {
        __index = function(_, k)
            if k == "Remove" or k == "Destroy" then return remove end
            return props[k]
        end,
        __newindex = function(_, k, v)
            props[k] = v
            if update then update() end
        end,
    })
    guiDrawSet[obj] = true
    return obj
end

local function useNativeDraw()
    return CC.drawMode ~= "gui" and CC.hasNativeDrawing and Drawing ~= nil
end

local function newDraw(kind, props)
    local obj = nil
    if useNativeDraw() then
        local ok, o = pcall(Drawing.new, kind)
        if ok and o ~= nil then
            obj = o
            pcall(function() obj.Visible = false end)
        end
    end
    if obj == nil then
        obj = makeGuiDraw(kind)
    end
    if obj == nil then return nil end
    if props then
        for k, v in pairs(props) do
            pcall(function() obj[k] = v end)
        end
    end
    CC.drawings[#CC.drawings + 1] = obj
    return obj
end
CC.newDrawing = newDraw

local function destroyDrawing(obj)
    if obj == nil then return end
    if guiDrawSet[obj] then
        pcall(obj.Remove, obj)
        return
    end
    pcall(function() obj.Visible = false end)
    local ok = pcall(function() obj:Remove() end)
    if not ok then pcall(function() obj:Destroy() end) end
end
CC.destroyDrawing = destroyDrawing

-- Switch between native Drawing and forced GUI rendering, dropping old objects.
function CC.resetDrawingMode(force)
    CC.drawMode = force and "gui" or "auto"
    for _, fn in ipairs(CC.drawResetHooks) do pcall(fn) end
    for i = #CC.drawings, 1, -1 do
        local d = CC.drawings[i]
        if d ~= nil then
            if guiDrawSet[d] then
                pcall(d.Remove, d)
            else
                pcall(function() d.Visible = false end)
                pcall(function() d:Remove() end)
            end
        end
    end
    table.clear(CC.drawings)
end

-- ============================================================
-- TARGETING HELPERS
-- ============================================================
-- These are the only targeting entry points that later parts use; every
-- other helper stays scoped inside the do-block below to keep the chunk's
-- register count low (Luau allows 200 locals per function/chunk).
local humanoidOf, characterAlive, collectTargets, findBodyPart, findAnyPart, isVisible, getMouseHitPos, getTarget
do
-- Character discovery is deliberately defensive: first use the normal
-- plr.Character, then fall back to searching Workspace (custom FPS
-- frameworks sometimes keep the rig under a folder instead of the Player).
local charCache = {}

local function humanoidOf(char)
    if not char then return nil end
    local ok, hum = pcall(function() return char:FindFirstChildOfClass("Humanoid") end)
    if ok and hum ~= nil then return hum end
    pcall(function() hum = char:FindFirstChildWhichIsA("Humanoid", true) end)
    return hum
end
CC.humanoidOf = humanoidOf

local function charHealthOk(char)
    local hum = humanoidOf(char)
    if hum == nil then return nil end
    local hp = nil
    pcall(function() hp = hum.Health end)
    if type(hp) == "number" and hp <= 0 then return false end
    return true
end

local function findCharacterFallback(plr)
    local cached = charCache[plr]
    if cached ~= nil and cached.Parent ~= nil and cached ~= LocalPlayer.Character then
        return cached
    end
    charCache[plr] = nil
    local ws = Workspace
    if ws == nil then return nil end
    local nm = nil
    pcall(function() nm = plr.Name end)

    local function accept(m)
        if m == nil or m == LocalPlayer.Character then return false end
        if humanoidOf(m) == nil then return false end
        if charHealthOk(m) == false then return false end
        local okOwn, owner = pcall(function() return Players:GetPlayerFromCharacter(m) end)
        if okOwn and owner ~= nil and owner ~= plr then return false end
        if okOwn and owner == plr then return true end
        return type(nm) == "string" and nm ~= "" and m.Name == nm
    end

    local found = nil
    if type(nm) == "string" and nm ~= "" then
        local okD, direct = pcall(function() return ws:FindFirstChild(nm) end)
        if okD and accept(direct) then found = direct end
    end
    if found == nil then
        local okL, list = pcall(function() return ws:GetChildren() end)
        if okL and type(list) == "table" then
            for _, m in ipairs(list) do
                if accept(m) then found = m break end
            end
        end
    end
    if found == nil then
        -- deeply nested character folders / rigs
        local okA, list = pcall(function() return ws:GetDescendants() end)
        if okA and type(list) == "table" then
            for _, m in ipairs(list) do
                if accept(m) then found = m break end
            end
        end
    end
    if found ~= nil then charCache[plr] = found end
    return found
end
CC.findCharacterFallback = findCharacterFallback

local function characterAlive(plr)
    if plr == nil or plr == LocalPlayer then return nil end
    local char = nil
    pcall(function() char = plr.Character end)
    if char == nil or char.Parent == nil then
        char = findCharacterFallback(plr)
    end
    if char == nil or char == LocalPlayer.Character then return nil end
    if charHealthOk(char) == false then return nil end
    return char
end
CC.characterAlive = characterAlive

local function resetCharacterCache()
    table.clear(charCache)
end
CC.resetCharacterCache = resetCharacterCache

-- Enumerate every living player character. Shared by Aimbot, Silent Aim and
-- ESP so all three features agree on who exists.
local function collectTargets()
    local out = {}
    local seenPlr, seenChar = {}, {}
    local okP, players = pcall(function() return Players:GetPlayers() end)
    if okP and type(players) == "table" then
        for _, plr in ipairs(players) do
            if plr ~= LocalPlayer and not seenPlr[plr] then
                local char = characterAlive(plr)
                if char ~= nil and not seenChar[char] then
                    seenPlr[plr] = true
                    seenChar[char] = true
                    out[#out + 1] = { plr = plr, char = char }
                end
            end
        end
    end
    return out
end
CC.collectTargets = collectTargets

local function nameLooksLikeViewmodel(obj)
    if obj == nil then return false end
    local ok, nm = pcall(function() return obj.Name end)
    if not ok or type(nm) ~= "string" then return false end
    local low = nm:lower()
    for _, tok in ipairs({
        "viewmodel", "view model", "view_model", "firstperson", "first_person", "first-person",
        "weapon", "muzzle", "sight", "iron", "gun", "pistol", "rifle", "shotgun", "ammo",
        "hand", "arm", "sleeve", "glove", "mag", "barrel", "trigger", "bolt", "slide", "hammer", "fp_",
    }) do
        if low:find(tok, 1, true) then return true end
    end
    return false
end

-- True when a raycast hit is a first-person viewmodel / weapon prop sitting
-- right in front of the camera instead of a real world blocker. Such hits
-- must never make an enemy look "behind a wall".
local function isViewmodelHit(inst, hitPos, origin, targetChar, cam)
    if inst == nil then return false end
    local lc = LocalPlayer.Character
    if (targetChar ~= nil and inst:IsDescendantOf(targetChar)) or (lc ~= nil and inst:IsDescendantOf(lc)) then
        return false
    end
    if cam ~= nil and (inst == cam or inst:IsDescendantOf(cam)) then return true end
    local dist = 0
    pcall(function() dist = (hitPos - origin).Magnitude end)
    if dist > 14 then return false end -- only props right at the camera

    if nameLooksLikeViewmodel(inst) then return true end
    local p = inst
    for _ = 1, 5 do
        local okP, par = pcall(function() return p.Parent end)
        if not okP or par == nil or par == Workspace then break end
        if cam ~= nil and par == cam then return true end
        if nameLooksLikeViewmodel(par) then return true end
        p = par
    end

    local anchored, collide, trans, massless = nil, nil, nil, nil
    pcall(function()
        anchored = inst.Anchored
        collide = inst.CanCollide
        trans = inst.Transparency
        massless = inst.Massless
    end)
    if trans ~= nil and trans >= 0.5 then return true end
    if collide == false then return true end
    if anchored == false then return true end
    if massless == true then return true end
    local small = false
    pcall(function()
        local sz = inst.Size
        if sz ~= nil then
            local m = math.min(sz.X, sz.Y, sz.Z)
            if m < 0.7 then small = true end
        end
    end)
    if small then return true end
    return false
end
CC.isViewmodelHit = isViewmodelHit

-- Group the whole viewmodel model into the raycast filter so one skip
-- removes every part of the weapon/arms instead of one part per retry.
local function viewmodelRoot(inst, cam, targetChar)
    local lc = LocalPlayer.Character
    local node = inst
    local top = nil
    for _ = 1, 8 do
        local okP, par = pcall(function() return node.Parent end)
        if not okP or par == nil then break end
        if par == Workspace then top = node break end
        local isCam = (cam ~= nil and par == cam)
        if not isCam then pcall(function() isCam = par:IsA("Camera") end) end
        if isCam then top = par break end
        node = par
    end
    if top == nil then return nil end
    if top == inst then return inst end
    if lc ~= nil and top:IsDescendantOf(lc) then return nil end
    if targetChar ~= nil and top:IsDescendantOf(targetChar) then return nil end
    local okM, isModel = pcall(function() return top:IsA("Model") end)
    if okM and isModel then return top end
    return inst
end

local function isVisible(targetPart, targetChar)
    local cam = Workspace.CurrentCamera
    if not cam then return false end
    local origin = cam.CFrame.Position
    local dir = targetPart.Position - origin
    if dir.Magnitude < 0.05 then return true end

    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.IgnoreWater = true
    local filter, seen = {}, {}
    local function addFilter(o)
        if o ~= nil and not seen[o] then
            seen[o] = true
            filter[#filter + 1] = o
        end
    end
    addFilter(LocalPlayer.Character)
    addFilter(targetChar)
    -- First-person games often parent the weapon viewmodel / arms to the
    -- camera; without this filter every visibility ray hits the viewmodel.
    addFilter(cam)

    local MAX_ATTEMPTS = 12
    for attempt = 1, MAX_ATTEMPTS do
        params.FilterDescendantsInstances = filter
        local ok, hit = pcall(function()
            return Workspace:Raycast(origin, dir, params)
        end)
        if not ok then
            -- Raycast unavailable / overridden by the game: fail open so a
            -- broken visibility probe never disables targeting completely.
            CC.raycastError = tostring(hit)
            return true
        end
        if hit == nil then return true end

        local inst, pos = nil, nil
        pcall(function()
            inst = hit.Instance
            pos = hit.Position
        end)
        -- Plain wall marker / malformed hit (also used by offline tests).
        if inst == nil or pos == nil then return false end
        if attempt >= MAX_ATTEMPTS then return false end

        if isViewmodelHit(inst, pos, origin, targetChar, cam) then
            local root = viewmodelRoot(inst, cam, targetChar)
            addFilter(root or inst)
        else
            return false
        end
    end
    return false
end
CC.isVisible = isVisible

local function getMouseHitPos()
    local ok, pos = pcall(function() return mouse.Hit.Position end)
    if ok and typeof(pos) == "Vector3" then return pos end
    local cam = Workspace.CurrentCamera
    return cam and cam.CFrame.Position or Vector3.new(0, 0, 0)
end
CC.getMouseHitPos = getMouseHitPos

local BODY_PART_ALIASES = {
    Head = { "Head", "HeadHitbox", "Hitbox_Head", "head" },
    HumanoidRootPart = { "HumanoidRootPart", "RootPart", "HRP" },
    UpperTorso = { "UpperTorso", "Torso" },
    LowerTorso = { "LowerTorso" },
    Torso = { "Torso", "UpperTorso", "LowerTorso" },
}

-- Find a body part even on custom rigs (direct child first, then nested,
-- then common alias names).
local function findBodyPart(char, name)
    if not char or type(name) ~= "string" or name == "" then return nil end
    local ok, p = pcall(function() return char:FindFirstChild(name) end)
    if ok and p ~= nil and p:IsA("BasePart") then return p end
    local ok2, p2 = pcall(function() return char:FindFirstChild(name, true) end)
    if ok2 and p2 ~= nil and p2:IsA("BasePart") then return p2 end
    local aliases = BODY_PART_ALIASES[name]
    if aliases then
        for _, alt in ipairs(aliases) do
            if alt ~= name then
                local okA, pa = pcall(function() return char:FindFirstChild(alt, true) end)
                if okA and pa ~= nil and pa:IsA("BasePart") then return pa end
            end
        end
    end
    return nil
end
CC.findBodyPart = findBodyPart

-- Last-resort part for custom rigs without any standard body-part names.
local function findAnyPart(char)
    if char == nil then return nil end
    for _, nm in ipairs({ "HumanoidRootPart", "UpperTorso", "LowerTorso", "Torso", "Head" }) do
        local p = findBodyPart(char, nm)
        if p ~= nil then return p end
    end
    local ok, list = pcall(function() return char:GetDescendants() end)
    if not ok or type(list) ~= "table" then return nil end
    local best, bestScore = nil, -1
    for _, d in ipairs(list) do
        local okI, isPart = pcall(function() return d:IsA("BasePart") end)
        if okI and isPart then
            local score = 0
            pcall(function()
                local sz = d.Size
                score = sz.X * sz.Y * sz.Z
                if d.Name == "HumanoidRootPart" then score = score + 1e6 end
            end)
            if score > bestScore then best, bestScore = d, score end
        end
    end
    return best
end
CC.findAnyPart = findAnyPart

local TARGET_FALLBACK_PARTS = { "HumanoidRootPart", "Head", "UpperTorso", "Torso", "LowerTorso" }

-- Nearest valid target to the screen center inside the FOV radius.
-- Uses the configured part when it is on screen / inside the FOV and falls
-- back to the root/torso when that part is off screen or hidden.
local function getTarget(settings)
    local cam = Workspace.CurrentCamera
    local trackInfo = (settings == Config.Aim)
    if not cam then
        if trackInfo then CC.targetInfo = "no camera" end
        return nil
    end
    local vp = cam.ViewportSize
    if vp.X <= 0 or vp.Y <= 0 then
        if trackInfo then CC.targetInfo = "no viewport" end
        return nil
    end
    local center = Vector2.new(vp.X * 0.5, vp.Y * 0.5)
    local camPos = cam.CFrame.Position
    local myTeam = LocalPlayer.Team
    local fov = tonumber(settings.FOV) or 140
    local maxDist = tonumber(settings.MaxDist) or 600
    local targets = collectTargets()

    -- Team check is ignored when every foreign player shares our Roblox
    -- team (a game that puts all players on one placeholder team but
    -- handles teams itself) - otherwise it would hide every possible target.
    local teamActive = settings.Team == true and myTeam ~= nil
    if teamActive then
        local withTeam, onMyTeam = 0, 0
        for _, t in ipairs(targets) do
            local okT, tm = pcall(function() return t.plr.Team end)
            if okT and tm ~= nil then
                withTeam = withTeam + 1
                if tm == myTeam then onMyTeam = onMyTeam + 1 end
            end
        end
        if withTeam >= 2 and onMyTeam == withTeam then teamActive = false end
    end

    local stats = { players = #targets, team = 0, dist = 0, screen = 0, fov = 0, visible = 0, nopart = 0 }
    local bestPart, bestPlr, bestScore = nil, nil, math.huge
    for _, t in ipairs(targets) do
        local plr, char = t.plr, t.char
        local sameTeam = false
        if teamActive then
            local okT, tm = pcall(function() return plr.Team end)
            sameTeam = okT and tm ~= nil and tm == myTeam
        end
        if sameTeam then
            stats.team = stats.team + 1
        else
            local function screenScore(part)
                if part == nil or not part:IsA("BasePart") then return nil end
                local wp = part.Position
                if (wp - camPos).Magnitude > maxDist then stats.dist = stats.dist + 1 return nil end
                local okS, sp, onScreen = pcall(function() return cam:WorldToViewportPoint(wp) end)
                if not okS or sp == nil then return nil end
                if not onScreen or sp.Z <= 0 then stats.screen = stats.screen + 1 return nil end
                local d = (Vector2.new(sp.X, sp.Y) - center).Magnitude
                if d > fov then stats.fov = stats.fov + 1 return nil end
                if settings.Visible and not isVisible(part, char) then stats.visible = stats.visible + 1 return nil end
                return d
            end

            local primary = findBodyPart(char, settings.Part)
            local chosen, chosenD = nil, nil
            if primary ~= nil then
                chosenD = screenScore(primary)
                if chosenD ~= nil then chosen = primary end
            end
            if chosen == nil then
                -- No primary part in range: use the nearest valid fallback
                -- part instead of blindly taking the first.
                for _, fbName in ipairs(TARGET_FALLBACK_PARTS) do
                    local p = findBodyPart(char, fbName)
                    if p ~= nil and p ~= primary then
                        local d = screenScore(p)
                        if d ~= nil and (chosenD == nil or d < chosenD) then
                            chosen, chosenD = p, d
                        end
                    end
                end
            end
            if chosen == nil then
                -- Custom rig without standard names: fall back to its main part.
                local any = findAnyPart(char)
                if any ~= nil and any ~= primary then
                    local d = screenScore(any)
                    if d ~= nil then chosen, chosenD = any, d end
                end
            end
            if chosen == nil then stats.nopart = stats.nopart + 1 end
            if chosen ~= nil and chosenD < bestScore then
                bestPart, bestPlr, bestScore = chosen, plr, chosenD
            end
        end
    end

    if trackInfo then
        if bestPlr ~= nil then
            CC.targetInfo = string.format("locked %s (%s, %d cand.)", tostring(bestPlr.Name), tostring(bestPart.Name), #targets)
            CC.lastTargetInfo = { name = bestPlr.Name, part = bestPart.Name, score = bestScore }
        else
            local reason
            if #targets == 0 then reason = "no living players found"
            elseif stats.visible > 0 then reason = "line of sight blocked"
            elseif stats.fov > 0 then reason = "outside FOV"
            elseif stats.screen > 0 then reason = "off screen"
            elseif stats.dist > 0 then reason = "beyond max distance"
            elseif stats.team > 0 then reason = "teammates only"
            else reason = "no usable body part" end
            CC.targetInfo = string.format("%s [%d players | %d team, %d dist, %d screen, %d fov, %d los, %d part]",
                reason, #targets, stats.team, stats.dist, stats.screen, stats.fov, stats.visible, stats.nopart)
            CC.lastTargetInfo = nil
        end
    end
    return bestPart, bestPlr, bestScore
end
CC.getTarget = getTarget
end
-- Re-export the handful of helpers later parts call directly.
humanoidOf, characterAlive, collectTargets, findBodyPart, findAnyPart, isVisible, getMouseHitPos, getTarget =
    CC.humanoidOf, CC.characterAlive, CC.collectTargets, CC.findBodyPart, CC.findAnyPart,
    CC.isVisible, CC.getMouseHitPos, CC.getTarget

-- ============================================================
-- FOV CIRCLE + ROTATING MARKER
-- ============================================================
local fovState = {
    Aim = { circle = nil, l1 = nil, l2 = nil, angle = 0 },
    Silent = { circle = nil, l1 = nil, l2 = nil, angle = 0 },
}

local function updateFovSet(name, settings, dt, center)
    local st = fovState[name]
    if not st.circle then
        st.circle = newDraw("Circle", { Filled = false, Thickness = 2, NumSides = 64 })
        st.l1 = newDraw("Line", { Thickness = 2, Visible = false })
        st.l2 = newDraw("Line", { Thickness = 2, Visible = false })
    end
    if not st.circle then return end

    st.circle.Visible = settings.Enabled
    if not settings.Enabled then
        if st.l1 then st.l1.Visible = false end
        if st.l2 then st.l2.Visible = false end
        return
    end

    local c = settings.Color
    local col = Color3.fromRGB(c[1], c[2], c[3])
    local radius = settings.FOV
    st.circle.Position = center
    st.circle.Radius = radius
    st.circle.Color = col
    st.circle.Thickness = 2

    local showArrow = settings.RotateFOV
    if st.l1 then st.l1.Visible = showArrow end
    if st.l2 then st.l2.Visible = showArrow end
    if showArrow and st.l1 and st.l2 then
        st.angle = (st.angle + math.rad(settings.RotateSpeed) * dt) % (2 * math.pi)
        local radial = Vector2.new(math.cos(st.angle), math.sin(st.angle))
        local tangent = Vector2.new(-math.sin(st.angle), math.cos(st.angle))
        local tip = center + radial * radius
        local a = tip - radial * 14 - tangent * 7
        local b = tip - radial * 14 + tangent * 7
        st.l1.From = a
        st.l1.To = tip
        st.l1.Color = col
        st.l2.From = tip
        st.l2.To = b
        st.l2.Color = col
    end
end

CC.drawResetHooks[#CC.drawResetHooks + 1] = function()
    for _, st in pairs(fovState) do
        destroyDrawing(st.circle)
        destroyDrawing(st.l1)
        destroyDrawing(st.l2)
        st.circle, st.l1, st.l2, st.angle = nil, nil, nil, 0
    end
end

-- ============================================================
-- MENU MOUSE FREEDOM
-- First-person games lock the cursor (MouseBehavior.LockCenter,
-- icon hidden) every frame; a locked cursor in the screen centre
-- makes the whole injected menu unclickable. While the menu is
-- open we force a normal visible cursor and restore the game's
-- own setting once it is hidden again.
-- ============================================================
local menuMouseActive = false
local savedMouseBehavior, savedMouseIcon = nil, nil

function CC.restoreMenuMouse()
    if not menuMouseActive then return end
    menuMouseActive = false
    if savedMouseBehavior ~= nil then
        pcall(function() UserInputService.MouseBehavior = savedMouseBehavior end)
    end
    if savedMouseIcon ~= nil then
        pcall(function() UserInputService.MouseIconEnabled = savedMouseIcon end)
    end
    savedMouseBehavior, savedMouseIcon = nil, nil
end

local function updateMenuMouse()
    if CC.unloaded then return end
    local open = CC.gui ~= nil and CC.gui.Enabled == true
    if open then
        if not menuMouseActive then
            menuMouseActive = true
            local okB, mb = pcall(function() return UserInputService.MouseBehavior end)
            if okB then savedMouseBehavior = mb end
            local okI, mi = pcall(function() return UserInputService.MouseIconEnabled end)
            if okI then savedMouseIcon = mi end
        end
        pcall(function()
            if UserInputService.MouseBehavior ~= Enum.MouseBehavior.Default then
                UserInputService.MouseBehavior = Enum.MouseBehavior.Default
            end
        end)
        pcall(function()
            if UserInputService.MouseIconEnabled ~= true then
                UserInputService.MouseIconEnabled = true
            end
        end)
    else
        CC.restoreMenuMouse()
    end
end
CC.updateMenuMouse = updateMenuMouse

-- ============================================================
-- CAMERA-BOUND STEP (aimbot + no recoil + spinbot)
-- Bound at the highest render priority (after RenderStepped and after
-- the default/game camera modules) so camera overwrites from the game
-- cannot cancel the aimbot. Every call is pcall-guarded: a bad frame
-- must never break the render step.
-- ============================================================
local firing = false
local lastFireAt = -math.huge
local updateSpin = nil -- forward declaration, defined in the SPINBOT section
local onCameraFrame
local markFire, isFireButtonDown
-- Per-render-frame id (bumped by the RenderStepped loop below) so the mouse
-- delta is only consumed once even when camStep runs twice in one frame.
local camFrameId = 0
do
local cleanCamRot = nil
local cleanYaw, cleanPitch = nil, nil

-- Look-while-firing No Recoil:
-- While the trigger is held the game adds recoil to the camera rotation.
-- Instead of freezing the camera on the last recoil-free rotation (which
-- made mouse look impossible while shooting), the player's own mouse
-- delta is re-applied to the clean rotation every frame and the recoil
-- kick / camera shake is dropped.
-- The mouse-delta -> yaw/pitch gains are calibrated live from non-firing
-- frames, so it adapts to any sensitivity / FOV / inverted axis setting.
local lookGain = { yaw = 0.003, pitch = 0.003, xx = 0, xy = 0, pp = 0, py = 0 }
local prevLook = { yaw = nil, pitch = nil, wrote = false }
local lastDeltaFrame = -1

local function wrapAngle(a)
    return (a + math.pi) % (2 * math.pi) - math.pi
end

local function yawPitchFromRotation(rot)
    local ok, look = pcall(function() return rot.LookVector end)
    if not ok or look == nil then return nil, nil end
    local yaw = math.atan2(-look.X, -look.Z)
    local pitch = math.asin(math.clamp(look.Y, -1, 1))
    return yaw, pitch
end

local function mouseDeltaXY()
    local ok, d = pcall(function() return UserInputService:GetMouseDelta() end)
    if not ok or d == nil then return nil, nil end
    local okX, dx = pcall(function() return tonumber(d.X) end)
    local okY, dy = pcall(function() return tonumber(d.Y) end)
    if okX and okY and dx ~= nil and dy ~= nil then return dx, dy end
    return nil, nil
end
CC.mouseDeltaXY = mouseDeltaXY

markFire = function()
    lastFireAt = os.clock()
end

isFireButtonDown = function()
    local ok, down = pcall(function()
        return UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
    end)
    return ok and down == true
end

onCameraFrame = function(dt)
    updateMenuMouse()
    if CC.unloaded then return end

    local cam = Workspace.CurrentCamera
    if not cam then return end

    local camCF = cam.CFrame
    local menuOpen = CC.gui ~= nil and CC.gui.Enabled == true
    local shooting = (not menuOpen) and (firing or isFireButtonDown())
    local rawYaw, rawPitch = yawPitchFromRotation(camCF.Rotation)
    local dx, dy = nil, nil
    if camFrameId ~= lastDeltaFrame then
        dx, dy = mouseDeltaXY()
        if dx ~= nil then lastDeltaFrame = camFrameId end
    end
    local wroteCam = false

    if rawYaw ~= nil then
        if not shooting then
            -- Clean (non-firing) frame: calibrate mouse sensitivity gains
            -- when our own aimbot write did not touch the previous frame
            -- and the pointer is locked (menu open / unlocked cursor
            -- movement would poison the ratio).
            if Config.Exploits.NoRecoil and not menuOpen and dx ~= nil and prevLook.yaw ~= nil and not prevLook.wrote then
                local dYaw = wrapAngle(rawYaw - prevLook.yaw)
                local dPitch = rawPitch - prevLook.pitch
                -- Ignore single huge jumps (teleport / camera cut).
                if math.abs(dYaw) < 0.6 and math.abs(dPitch) < 0.6 then
                    local s = 0.985
                    local ax, ay = -dx, -dy
                    lookGain.xx = lookGain.xx * s + ax * ax
                    lookGain.xy = lookGain.xy * s + ax * dYaw
                    lookGain.pp = lookGain.pp * s + ay * ay
                    lookGain.py = lookGain.py * s + ay * dPitch
                    if lookGain.xx > 220 then
                        local g = math.clamp(lookGain.xy / lookGain.xx, -0.03, 0.03)
                        if math.abs(g) > 0.00015 then lookGain.yaw = g end
                    end
                    if lookGain.pp > 220 then
                        local g = math.clamp(lookGain.py / lookGain.pp, -0.03, 0.03)
                        if math.abs(g) > 0.00015 then lookGain.pitch = g end
                    end
                end
            end
            cleanYaw, cleanPitch = rawYaw, rawPitch
            cleanCamRot = camCF.Rotation
        elseif Config.Exploits.NoRecoil and dx ~= nil and cleanYaw ~= nil and cleanPitch ~= nil then
            -- Firing: re-apply the player's own mouse look to the clean
            -- rotation and discard the game's recoil kick for this frame.
            -- Without GetMouseDelta we leave the camera untouched instead of
            -- freezing it.
            cleanYaw = wrapAngle(cleanYaw - dx * lookGain.yaw)
            cleanPitch = math.clamp(cleanPitch - dy * lookGain.pitch, -1.52, 1.52)
            local okR, rot = pcall(function()
                return CFrame.Angles(0, cleanYaw, 0) * CFrame.Angles(cleanPitch, 0, 0)
            end)
            if okR and rot ~= nil then
                camCF = CFrame.new(camCF.Position) * rot
                cam.CFrame = camCF
                cleanCamRot = rot
                wroteCam = true
                CC.noRecoilFrames = (CC.noRecoilFrames or 0) + 1
            end
        end
    end

    local aimWrote = false
    local s = Config.Aim
    if s.Enabled then
        local part = getTarget(s)
        if part ~= nil then
            local desired = CFrame.lookAt(camCF.Position, part.Position)
            local smooth = math.clamp(tonumber(s.Smooth) or 0, 0, 100)
            if smooth <= 1 then
                camCF = desired
            else
                local base = 1 - smooth / 100
                if base < 0.02 then base = 0.02 end
                local alpha = 1 - (1 - base) ^ math.clamp(dt * 60, 0, 4)
                camCF = camCF:Lerp(desired, alpha)
            end
            cam.CFrame = camCF
            aimWrote = true
        end
        CC.aimActive = aimWrote
    else
        CC.aimActive = false
    end

    prevLook.yaw, prevLook.pitch = rawYaw, rawPitch
    prevLook.wrote = (wroteCam or aimWrote) and true or false
end
end

local camBindName = "EXYR_CAM_" .. rndHex(8)
local camBound = false
local lastCamWrite = nil
local function camStep(dt)
    local ok, err = pcall(onCameraFrame, dt)
    if not ok then CC.camError = tostring(err) end
    local cam = Workspace.CurrentCamera
    if cam then
        local okR, cf = pcall(function() return cam.CFrame end)
        if okR then lastCamWrite = cf end
    end
end
do
    -- Highest priority first; step down if the executor/engine rejects an
    -- out-of-range priority. RenderStepped fallback still runs if all fail.
    local lastPrio = (Enum.RenderPriority.Last and Enum.RenderPriority.Last.Value) or 2000
    local camPrio = (Enum.RenderPriority.Camera and Enum.RenderPriority.Camera.Value) or 200
    local tries = { lastPrio + 1, lastPrio, camPrio + 10 }
    local seen = {}
    for _, prio in ipairs(tries) do
        if not seen[prio] then
            seen[prio] = true
            local ok = pcall(function()
                RunService:BindToRenderStep(camBindName, prio, camStep)
            end)
            if ok then
                camBound = true
                CC.camPrio = prio
                break
            end
        end
    end
    CC.camBoundVal = camBound
end

function CC.unbindCamera()
    CC.restoreMenuMouse()
    if camBound then
        pcall(function() RunService:UnbindFromRenderStep(camBindName) end)
        camBound = false
    end
end

-- ============================================================
-- SILENT AIM + MAGIC BULLET + NO SPREAD (namecall hook)
-- Rewrites shot positions / directions / CFrames / nested tables inside
-- FireServer & InvokeServer calls, only shortly after a real left click.
-- ============================================================
local MAX_REWRITE_DEPTH = 4

local function magicSettings()
    local s = Config.Silent
    return {
        Part = s.Part,
        FOV = s.FOV,
        MaxDist = s.MaxDist,
        Visible = false,
        Team = s.Team,
    }
end

local function rewriteFireArgs(...)
    local args = table.pack(...)
    local changed = false
    local silent = Config.Silent
    local magic = Config.Exploits.Magic == true
    local noSpread = Config.Exploits.NoSpread == true

    -- No Spread: zero fractional spread-like numbers (0 < n < 4).
    -- Tables are cloned (never mutated in place) so the caller's own data
    -- stays intact even if the remote call is cancelled or retried.
    if noSpread then
        for i = 1, args.n do
            local v = args[i]
            if type(v) == "number" then
                if v > 0 and v < 4 and math.abs(v - math.floor(v)) > 1e-5 then
                    args[i] = 0
                    changed = true
                end
            elseif typeof(v) == "table" then
                local copy = nil
                for k, nv in pairs(v) do
                    if type(nv) == "number" and nv > 0 and nv < 4 and math.abs(nv - math.floor(nv)) > 1e-5 then
                        if copy == nil then copy = table.clone(v) end
                        copy[k] = 0
                    end
                end
                if copy ~= nil then
                    args[i] = copy
                    changed = true
                end
            end
        end
    end

    local cam = Workspace.CurrentCamera
    local camPos = cam and cam.CFrame.Position or nil
    local camLook = cam and cam.CFrame.LookVector or nil

    -- No Spread on its own: snap direction arguments exactly onto the camera
    -- look vector so client-side random spread is removed.
    if noSpread and camLook ~= nil and not (silent.Enabled or magic) then
        local function snapDir(v, depth)
            local tv = typeof(v)
            if tv == "Vector3" then
                local m = v.Magnitude
                if m > 0.5 and m < 1.6 then return camLook * m, true end
                return v, false
            elseif typeof(v) == "table" and depth < MAX_REWRITE_DEPTH then
                local any = false
                local copy = nil
                for k, child in pairs(v) do
                    local ct = typeof(child)
                    if ct == "Vector3" or (typeof(child) == "table" and depth + 1 < MAX_REWRITE_DEPTH) then
                        local nv, ch = snapDir(child, depth + 1)
                        if ch then
                            if copy == nil then copy = table.clone(v) end
                            copy[k] = nv
                            any = true
                        end
                    end
                end
                if any then return copy, true end
            end
            return v, false
        end
        for i = 1, args.n do
            local nv, ch = snapDir(args[i], 1)
            if ch then
                args[i] = nv
                changed = true
            end
        end
        return changed, args
    end

    if not (silent.Enabled or magic) then
        return changed, args
    end

    -- Only rewrite while an actual target is selected; otherwise the shots
    -- stay completely untouched.
    local silentPart, silentPlr = nil, nil
    if silent.Enabled then silentPart, silentPlr = getTarget(silent) end
    local magicPart, magicPlr = nil, nil
    if magic then magicPart, magicPlr = getTarget(magicSettings()) end
    if silentPart == nil and magicPart == nil then return changed, args end

    local useMagic = magicPart ~= nil
    local targetPart = magicPart or silentPart
    local targetPlr = magicPlr or silentPlr
    local tp = targetPart.Position
    local targetChar = nil
    if targetPlr ~= nil then targetChar = characterAlive(targetPlr) end

    local nearTarget = tp
    if camPos ~= nil then
        local away = camPos - tp
        if away.Magnitude > 0.1 then nearTarget = tp + away.Unit * 2.5 end
    end

    local char = LocalPlayer.Character
    local hrpPos = nil
    if char ~= nil then
        local hrp = nil
        pcall(function() hrp = char:FindFirstChild("HumanoidRootPart") end)
        if hrp ~= nil and hrp:IsA("BasePart") then hrpPos = hrp.Position end
    end
    local head = nil
    if char ~= nil then head = findBodyPart(char, "Head") end
    local headPos = (head ~= nil) and head.Position or nil
    local mp = getMouseHitPos()

    local originRefs = { camPos, hrpPos, headPos }
    local function nearAnyOrigin(v, radius)
        for _, o in ipairs(originRefs) do
            if o ~= nil then
                local d = 0
                pcall(function() d = (v - o).Magnitude end)
                if d <= radius then return true end
            end
        end
        return false
    end
    local function nearPoint(a, b, radius)
        if a == nil or b == nil then return false end
        local d = 0
        pcall(function() d = (a - b).Magnitude end)
        return d <= radius
    end
    -- Shot impact / aim point sitting on the crosshair ray even when the
    -- game does not use mouse.Hit (it computes its own ray from the camera).
    local function onAimRay(v)
        if camPos == nil or camLook == nil then return false end
        local along, perp = 0, 0
        local ok = pcall(function()
            local rel = v - camPos
            along = rel:Dot(camLook)
            perp = (rel - camLook * along).Magnitude
        end)
        return ok and along >= 6 and along <= 600 and perp <= 16
    end

    local function rewriteVec(v)
        local m = 0
        pcall(function() m = v.Magnitude end)
        -- Unit-ish vectors are treated as shot direction.
        if m > 0.5 and m < 1.6 then
            local from = camPos or hrpPos or headPos
            if from ~= nil then
                local d = tp - from
                if d.Magnitude > 0.01 then return d.Unit, true end
            end
            return v, false
        end
        -- Magic Bullet: shot origin near the camera / character -> shifted
        -- behind the target so the shot connects through walls.
        if useMagic and nearAnyOrigin(v, 16) then
            return nearTarget, true
        end
        if nearPoint(v, mp, 64) or onAimRay(v) then
            return useMagic and nearTarget or tp, true
        end
        return v, false
    end

    local function rewriteCF(cf)
        local pos = cf.Position
        if nearAnyOrigin(pos, 16) then
            if useMagic then
                return CFrame.lookAt(nearTarget, tp), true
            end
            return CFrame.lookAt(pos, tp), true
        end
        if nearPoint(pos, mp, 64) or onAimRay(pos) then
            if useMagic then
                return CFrame.lookAt(nearTarget, tp), true
            end
            return CFrame.lookAt(pos, tp), true
        end
        return cf, false
    end

    local function ancestorModel(inst)
        local p = inst
        for _ = 1, 8 do
            local okP, par = pcall(function() return p.Parent end)
            if not okP or par == nil or par == Workspace then return nil end
            local isModel = false
            pcall(function() isModel = par:IsA("Model") end)
            if isModel then return par end
            p = par
        end
        return nil
    end

    -- Some games pass the target as a Player / character Model / body part
    -- argument instead of coordinates. Redirect those at the target too.
    local function rewriteInstance(v)
        if v == nil or targetPlr == nil then return v, false end
        local cls = nil
        local okC = pcall(function() cls = v.ClassName end)
        if not okC or type(cls) ~= "string" then return v, false end
        -- Real parts report ClassName "Part"/"MeshPart"/..., never "BasePart".
        local isPart = false
        if cls ~= "Model" and cls ~= "Player" and cls ~= "Humanoid" then
            pcall(function() isPart = v:IsA("BasePart") end)
        end
        if cls == "Player" then
            if v ~= LocalPlayer and v ~= targetPlr then return targetPlr, true end
            return v, false
        end
        if cls == "Model" then
            if v == targetChar or v == LocalPlayer.Character or v == Workspace then return v, false end
            local okOwn, owner = pcall(function() return Players:GetPlayerFromCharacter(v) end)
            local foreign = okOwn and owner ~= nil and owner ~= LocalPlayer and owner ~= targetPlr
            if not foreign and humanoidOf(v) ~= nil then foreign = true end
            if foreign then
                return targetChar or targetPlr, true
            end
            return v, false
        end
        if cls == "Humanoid" or isPart then
            local model = ancestorModel(v)
            if model ~= nil and model ~= targetChar and model ~= LocalPlayer.Character and humanoidOf(model) ~= nil then
                if isPart then return targetPart, true end
                local th = targetChar and humanoidOf(targetChar)
                return th or targetPlr, true
            end
        end
        return v, false
    end

    local function rewriteValue(v, depth)
        local tv = typeof(v)
        if tv == "Vector3" then
            return rewriteVec(v)
        elseif tv == "CFrame" then
            return rewriteCF(v)
        elseif tv == "Instance" or tv == "userdata" then
            return rewriteInstance(v)
        elseif tv == "table" and depth < MAX_REWRITE_DEPTH then
            -- Clone lazily so caller-owned tables are never mutated in place.
            local any = false
            local copy = nil
            for k, child in pairs(v) do
                local ct = typeof(child)
                if ct == "Vector3" or ct == "CFrame" or ct == "Instance" or ct == "userdata"
                    or (ct == "table" and depth + 1 < MAX_REWRITE_DEPTH) then
                    local nv, ch = rewriteValue(child, depth + 1)
                    if ch then
                        if copy == nil then copy = table.clone(v) end
                        copy[k] = nv
                        any = true
                    end
                end
            end
            if any then return copy, true end
            return v, false
        end
        return v, false
    end

    for i = 1, args.n do
        local nv, ch = rewriteValue(args[i], 1)
        if ch then
            args[i] = nv
            changed = true
        end
    end

    return changed, args
end

local function fireWindowOpen()
    if firing then return true end
    if os.clock() - lastFireAt <= 0.4 then return true end
    -- The game's own InputBegan handler may run before ours and fire the
    -- remote before lastFireAt is marked; physical button state is already
    -- down at that point, and it also keeps automatic fire working.
    return isFireButtonDown()
end

local function rewriteWanted()
    return Config.Silent.Enabled == true
        or Config.Exploits.NoSpread == true
        or Config.Exploits.Magic == true
end

local function shouldRewrite(method)
    if method ~= "FireServer" and method ~= "InvokeServer" then return false end
    if not rewriteWanted() then return false end
    -- Never rewrite while the menu is open: clicks on the GUI would look
    -- like trigger presses (MouseBehavior is unlocked while the menu is up).
    if CC.gui ~= nil and CC.gui.Enabled == true then return false end
    return fireWindowOpen()
end

-- ------------------------------------------------------------------
-- LAZY, RESTORABLE NAMECALL HOOK
-- Nothing is hooked at start-up: while Silent Aim, No Spread and Magic
-- Bullet are all off the game's metatable stays completely untouched
-- (game scripts / anti-cheat see a normal client). The hook is installed
-- only while one of those features is enabled and restored to the
-- original function again when they are switched off or on unload.
-- The wrapper is a plain Lua function (no newcclosure) so yielding
-- namecalls like WaitForChild / InvokeServer keep working normally.
-- ------------------------------------------------------------------
local hookState = { installed = false, path = nil, original = nil, mt = nil }

-- Remotes whose name clearly belongs to movement / input / camera are never
-- rewritten even inside the fire window, so walking, looking around and key
-- input keep reaching the server untouched.
local HOOK_SKIP_NAMES = {
    "move", "walk", "camera", "input", "keypress", "crouch", "sprint", "jump", "rotate", "velocity",
    "teleport", "mouse", "movement",
}

local function hookSkipTarget(self)
    local okN, name = pcall(function() return self.Name end)
    if not okN or type(name) ~= "string" then return false end
    local low = name:lower()
    for _, token in ipairs(HOOK_SKIP_NAMES) do
        if low:find(token, 1, true) then return true end
    end
    return false
end

local function hookHandle(original, self, ...)
    if hookSkipTarget(self) then return original(self, ...) end
    local okM, method = pcall(getnamecallmethod)
    if okM and method ~= nil then
        local okW, wanted = pcall(shouldRewrite, method)
        if okW and wanted then
            CC.silentCalls = (CC.silentCalls or 0) + 1
            local ok, changed, args = pcall(rewriteFireArgs, ...)
            if ok and changed and type(args) == "table" and args.n ~= nil then
                CC.silentRewrites = (CC.silentRewrites or 0) + 1
                CC.lastRewrite = method
                return original(self, table.unpack(args, 1, args.n))
            elseif not ok then
                CC.lastRewriteError = tostring(changed)
            end
        end
    end
    return original(self, ...)
end

local function installHook()
    if hookState.installed or CC.unloaded then return hookState.installed end
    local lastErr = nil

    -- Preferred: hookmetamethod (engine keeps the real metatable intact).
    if type(hookmetamethod) == "function" then
        local ok, err = pcall(function()
            local old
            old = hookmetamethod(game, "__namecall", function(self, ...)
                return hookHandle(old, self, ...)
            end)
            if type(old) ~= "function" then error("hookmetamethod returned no original") end
            hookState.original = old
            hookState.path = "hookmetamethod"
            hookState.installed = true
        end)
        if not ok then lastErr = err end
    end

    -- Fallback: raw metatable swap, read-only restored right after.
    if not hookState.installed and type(getrawmetatable) == "function" and type(setreadonly) == "function" then
        local ok, err = pcall(function()
            local mt = getrawmetatable(game)
            if type(mt) ~= "table" then error("getrawmetatable(game) returned no table") end
            local old = rawget(mt, "__namecall")
            if type(old) ~= "function" then old = mt.__namecall end
            if type(old) ~= "function" then error("__namecall is not a function") end
            if not pcall(setreadonly, mt, false) then error("metatable is read-only") end
            mt.__namecall = function(self, ...)
                return hookHandle(old, self, ...)
            end
            pcall(setreadonly, mt, true)
            hookState.mt = mt
            hookState.original = old
            hookState.path = "raw"
            hookState.installed = true
        end)
        if not ok then lastErr = err end
    end

    CC.hookOk = hookState.installed and true or false
    if hookState.installed then
        CC.hookError = nil
        CC.hookPath = hookState.path
    else
        CC.hookError = "namecall hook unavailable (" .. tostring(lastErr or "missing executor functions") .. ")"
    end
    return hookState.installed
end

local function uninstallHook()
    if not hookState.installed then
        CC.hookOk = false
        return
    end
    local path, original, mt = hookState.path, hookState.original, hookState.mt
    CC.hookPath = nil
    hookState.installed = false
    hookState.path, hookState.original, hookState.mt = nil, nil, nil
    if path == "hookmetamethod" and type(hookmetamethod) == "function" then
        pcall(function() hookmetamethod(game, "__namecall", original) end)
    elseif path == "raw" and mt ~= nil then
        pcall(function()
            pcall(setreadonly, mt, false)
            mt.__namecall = original
            pcall(setreadonly, mt, true)
        end)
    end
    CC.hookOk = false
end

function CC.refreshHook()
    if CC.unloaded then return end
    if rewriteWanted() then
        if not hookState.installed then installHook() end
    elseif hookState.installed then
        uninstallHook()
    end
end
CC.installHook = installHook
CC.uninstallHook = uninstallHook
CC.rewriteWanted = rewriteWanted

-- ============================================================
-- SPINBOT
-- ============================================================
local spinAngle = 0

local function updateSpin(dt)
    if not Config.Exploits.Spin then return end
    local char = LocalPlayer.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if hrp and hrp:IsA("BasePart") then
        local hum = char:FindFirstChildOfClass("Humanoid")
        if hum and hum.Health <= 0 then return end
        local speed = math.clamp(tonumber(Config.Exploits.SpinSpeed) or 180, 30, 720)
        local dir = (Config.Exploits.SpinDir == "Left") and -1 or 1
        spinAngle = (spinAngle + math.rad(speed) * dir * dt) % (2 * math.pi)
        hrp.CFrame = CFrame.new(hrp.Position) * CFrame.Angles(0, spinAngle, 0)
    end
end

-- ============================================================
-- KEYBINDS + FIRE TRACKING
-- ============================================================
local function startListen(sectionName)
    CC.listening = sectionName
    CC.uiDirty = true
end
CC.startListen = startListen

local function bindMatches(bind, input)
    if not bind or bind.Type == "None" then return false end
    if bind.Type == "Key" then
        if bind.Name == "RightShift" then return false end
        if input.UserInputType ~= Enum.UserInputType.Keyboard then return false end
        return input.KeyCode == Enum.KeyCode[bind.Name]
    elseif bind.Type == "Mouse" then
        local ut = Enum.UserInputType[bind.Name]
        return ut ~= nil and input.UserInputType == ut
    end
    return false
end
CC.bindMatches = bindMatches

table.insert(CC.conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if CC.unloaded then return end

    -- Fire window for the namecall hook (real left clicks only, menu closed)
    local menuOpen = CC.gui ~= nil and CC.gui.Enabled == true
    if input.UserInputType == Enum.UserInputType.MouseButton1 and not gameProcessed
        and not menuOpen and not CC.listening then
        firing = true
        markFire()
    end

    if CC.listening then
        local section = Config[CC.listening]
        local handled = false
        if input.UserInputType == Enum.UserInputType.Keyboard then
            -- RightShift belongs to the menu toggle: ignore it while capturing.
            if input.KeyCode == Enum.KeyCode.RightShift then return end
            handled = true
            if input.KeyCode == Enum.KeyCode.Escape then
                -- cancel, keep the old binding
            elseif input.KeyCode == Enum.KeyCode.Backspace or input.KeyCode == Enum.KeyCode.Delete then
                section.Key = { Type = "None", Name = "" }
            elseif input.KeyCode ~= nil and input.KeyCode ~= Enum.KeyCode.Unknown then
                section.Key = { Type = "Key", Name = input.KeyCode.Name }
            end
        elseif not gameProcessed and (input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.MouseButton2
            or input.UserInputType == Enum.UserInputType.MouseButton3) then
            handled = true
            section.Key = { Type = "Mouse", Name = input.UserInputType.Name }
        end
        if handled then
            CC.listening = nil
            CC.uiDirty = true
        end
        return
    end

    if gameProcessed then return end
    local focused = nil
    pcall(function() focused = UserInputService:GetFocusedTextBox() end)
    if focused ~= nil then return end

    for _, sectionName in ipairs({ "Aim", "Silent" }) do
        local section = Config[sectionName]
        if bindMatches(section.Key, input) then
            section.Enabled = not section.Enabled
            CC.uiDirty = true
            if CC.refreshHook then pcall(CC.refreshHook) end
        end
    end
end))

table.insert(CC.conns, UserInputService.InputEnded:Connect(function(input, gameProcessed)
    if CC.unloaded then return end
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        local wasFiring = firing
        firing = false
        if wasFiring or not gameProcessed then markFire() end
    end
end))

-- ============================================================
-- PART 1 RENDER LOOP (FOV circle, spinbot; camera work is camera-bound)
-- ============================================================
table.insert(CC.conns, RunService.RenderStepped:Connect(function(dt)
    if CC.unloaded then return end
    camFrameId = camFrameId + 1
    if CC.refreshHook then pcall(CC.refreshHook) end
    pcall(updateSpin, dt)
    local cam = Workspace.CurrentCamera

    -- Camera pass: BindToRenderStep at Last+1 already ran it before
    -- RenderStepped, BUT RenderStepped handlers always execute after all
    -- BindToRenderStep callbacks. If a game camera script (connected before
    -- ours) overwrote the camera in RenderStepped, re-apply it here. When
    -- the camera still holds our value, skip so smoothing is not doubled.
    local needCam = not camBound
    if camBound then
        if cam == nil or lastCamWrite == nil then
            needCam = true
        else
            local okC, cur = pcall(function() return cam.CFrame end)
            needCam = (not okC) or cur ~= lastCamWrite
        end
    end
    if needCam then camStep(dt) end

    cam = Workspace.CurrentCamera
    if cam then
        pcall(function()
            local center = cam.ViewportSize * 0.5
            updateFovSet("Aim", Config.Aim, dt, center)
            updateFovSet("Silent", Config.Silent, dt, center)
        end)
    end
end))

-- The namecall hook is installed lazily by CC.refreshHook() only while
-- Silent Aim / No Spread / Magic Bullet is actually enabled.

--[[
    EXYR v2.4 - Part 2/5
    ESP (box, R6/R15 skeleton, name, health bar, distance, tracer, team color,
    optional head dot), graphics tweaks (FPS boost, potato graphics, fullbright,
    full restore), stats, full unload.
]]

-- ============================================================
-- ESP
-- ============================================================
local BONES_R15 = {
    { "Head", "UpperTorso" }, { "UpperTorso", "LowerTorso" },
    { "UpperTorso", "LeftUpperArm" }, { "LeftUpperArm", "LeftLowerArm" }, { "LeftLowerArm", "LeftHand" },
    { "UpperTorso", "RightUpperArm" }, { "RightUpperArm", "RightLowerArm" }, { "RightLowerArm", "RightHand" },
    { "LowerTorso", "LeftUpperLeg" }, { "LeftUpperLeg", "LeftLowerLeg" }, { "LeftLowerLeg", "LeftFoot" },
    { "LowerTorso", "RightUpperLeg" }, { "RightUpperLeg", "RightLowerLeg" }, { "RightLowerLeg", "RightFoot" },
}

local BONES_R6 = {
    { "Head", "Torso" }, { "Torso", "Left Arm" }, { "Torso", "Right Arm" },
    { "Torso", "Left Leg" }, { "Torso", "Right Leg" },
}

local ESP_DRAW_KEYS = { "box", "name", "dist", "tracer", "hpBg", "hpFill", "headDot" }
local espData = {}

local function hideState(st)
    for _, key in ipairs(ESP_DRAW_KEYS) do
        local obj = st[key]
        if obj then pcall(function() obj.Visible = false end) end
    end
    for _, ln in ipairs(st.lines) do
        pcall(function() ln.Visible = false end)
    end
end

local function clearLines(st)
    for _, ln in ipairs(st.lines) do
        destroyDrawing(ln)
    end
    table.clear(st.lines)
    st.boneMode = nil
end

local function dropEspState(st)
    hideState(st)
    clearLines(st)
    for _, key in ipairs(ESP_DRAW_KEYS) do
        destroyDrawing(st[key])
        st[key] = nil
    end
end

local function ensureLines(st, mode)
    local conns = (mode == "R15") and BONES_R15 or BONES_R6
    if st.boneMode ~= mode or #st.lines ~= #conns then
        clearLines(st)
        for i = 1, #conns do
            local ln = newDraw("Line", { Thickness = 1, Visible = false })
            if ln then st.lines[i] = ln end
        end
        st.boneMode = mode
    end
    return conns
end

local function healthColor(frac)
    frac = math.clamp(frac, 0, 1)
    if frac > 0.5 then
        return Color3.fromRGB(math.floor(255 * (1 - frac) * 2), 255, 60)
    end
    return Color3.fromRGB(255, math.floor(255 * frac * 2), 60)
end

-- Fallback bounding box for rigs where Model:GetBoundingBox() errors or
-- returns nothing (custom character controllers): axis-aligned union of
-- every BasePart inside the character.
local function boundsFromParts(char)
    local list = nil
    local ok = pcall(function() list = char:GetDescendants() end)
    if not ok or type(list) ~= "table" then return nil, nil end
    local minV, maxV = nil, nil
    for _, d in ipairs(list) do
        local okI, isPart = pcall(function() return d:IsA("BasePart") end)
        if okI and isPart then
            local okS, pos, sz = pcall(function() return d.Position, d.Size end)
            if okS and pos ~= nil and sz ~= nil then
                local okN, ax, ay, az = pcall(function()
                    return pos.X, pos.Y, pos.Z
                end)
                local okZ, sx, sy, szz = pcall(function()
                    return math.abs(sz.X) * 0.5, math.abs(sz.Y) * 0.5, math.abs(sz.Z) * 0.5
                end)
                if okN and okZ then
                    local a = Vector3.new(ax - sx, ay - sy, az - szz)
                    local b = Vector3.new(ax + sx, ay + sy, az + szz)
                    if minV == nil then
                        minV, maxV = a, b
                    else
                        minV = Vector3.new(math.min(minV.X, a.X), math.min(minV.Y, a.Y), math.min(minV.Z, a.Z))
                        maxV = Vector3.new(math.max(maxV.X, b.X), math.max(maxV.Y, b.Y), math.max(maxV.Z, b.Z))
                    end
                end
            end
        end
    end
    if minV == nil or maxV == nil then return nil, nil end
    local size = maxV - minV
    if size.X <= 0 or size.Y <= 0 or size.Z <= 0 then return nil, nil end
    local center = Vector3.new((minV.X + maxV.X) * 0.5, (minV.Y + maxV.Y) * 0.5, (minV.Z + maxV.Z) * 0.5)
    return CFrame.new(center), size
end
CC.boundsFromParts = boundsFromParts

-- Guarded viewport projection: a single bad point must not abort the ESP
-- pass for every other player.
local function project(cam, pos)
    local ok, sp = pcall(function() return cam:WorldToViewportPoint(pos) end)
    if not ok or sp == nil then return nil end
    return sp
end

local function updatePlayerESP(t, cam, vp, camPos, defaultColor)
    local plr, char = t.plr, t.char
    local s = Config.ESP
    local st = espData[plr]
    if not st then
        st = { lines = {} }
        espData[plr] = st
    end
    if st.char ~= nil and st.char ~= char then
        -- character respawned: throw away stale skeleton lines
        clearLines(st)
    end
    st.char = char

    local cf, sz = nil, nil
    local ok = pcall(function() cf, sz = char:GetBoundingBox() end)
    if not (ok and cf ~= nil and sz ~= nil) then
        cf, sz = boundsFromParts(char)
    end
    if not (cf ~= nil and sz ~= nil) then hideState(st) return end

    local dist = (cf.Position - camPos).Magnitude
    if dist > s.MaxDist then hideState(st) return end

    local hx, hy, hz = sz.X * 0.5, sz.Y * 0.5, sz.Z * 0.5
    local corners = {
        cf * Vector3.new(-hx, -hy, -hz), cf * Vector3.new(hx, -hy, -hz),
        cf * Vector3.new(-hx, hy, -hz),  cf * Vector3.new(hx, hy, -hz),
        cf * Vector3.new(-hx, -hy, hz),  cf * Vector3.new(hx, -hy, hz),
        cf * Vector3.new(-hx, hy, hz),   cf * Vector3.new(hx, hy, hz),
    }
    local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
    local behind = false
    for i = 1, 8 do
        local sp = project(cam, corners[i])
        if sp == nil or sp.Z <= 0 then behind = true break end
        if sp.X < minX then minX = sp.X end
        if sp.X > maxX then maxX = sp.X end
        if sp.Y < minY then minY = sp.Y end
        if sp.Y > maxY then maxY = sp.Y end
    end
    if behind then hideState(st) return end

    local w, h = maxX - minX, maxY - minY
    if w <= 0 or h <= 0 then hideState(st) return end
    local cx = (minX + maxX) * 0.5

    local col = defaultColor
    if s.TeamColor and plr.Team then
        local cok, c = pcall(function() return plr.TeamColor.Color end)
        if cok and c then col = c end
    end

    -- Box
    if s.Box then
        if not st.box then st.box = newDraw("Square", { Filled = false, Thickness = 1 }) end
        if st.box then
            st.box.Visible = true
            st.box.Position = Vector2.new(minX, minY)
            st.box.Size = Vector2.new(w, h)
            st.box.Color = col
        end
    elseif st.box then
        st.box.Visible = false
    end

    -- Name
    if s.Name then
        if not st.name then
            st.name = newDraw("Text", { Size = 14, Center = true, Outline = true, OutlineColor = Color3.new(0, 0, 0) })
        end
        if st.name then
            st.name.Visible = true
            st.name.Text = plr.Name
            st.name.Position = Vector2.new(cx, minY - 16)
            st.name.Color = col
        end
    elseif st.name then
        st.name.Visible = false
    end

    -- Distance
    if s.Distance then
        if not st.dist then
            st.dist = newDraw("Text", { Size = 13, Center = true, Outline = true, OutlineColor = Color3.new(0, 0, 0) })
        end
        if st.dist then
            st.dist.Visible = true
            st.dist.Text = string.format("%d studs", math.floor(dist + 0.5))
            st.dist.Position = Vector2.new(cx, maxY + 2)
            st.dist.Color = col
        end
    elseif st.dist then
        st.dist.Visible = false
    end

    -- Tracer (from bottom center of screen)
    if s.Tracer then
        if not st.tracer then st.tracer = newDraw("Line", { Thickness = 1 }) end
        if st.tracer then
            st.tracer.Visible = true
            st.tracer.From = Vector2.new(vp.X * 0.5, vp.Y)
            st.tracer.To = Vector2.new(cx, maxY)
            st.tracer.Color = col
        end
    elseif st.tracer then
        st.tracer.Visible = false
    end

    -- Health bar (left of the box)
    local hum = s.Health and humanoidOf(char) or nil
    if s.Health and hum and hum.MaxHealth > 0 then
        if not st.hpBg then st.hpBg = newDraw("Square", { Filled = true, Thickness = 0 }) end
        if not st.hpFill then st.hpFill = newDraw("Square", { Filled = true, Thickness = 0 }) end
        local frac = math.clamp(hum.Health / hum.MaxHealth, 0, 1)
        if st.hpBg then
            st.hpBg.Visible = true
            st.hpBg.Position = Vector2.new(minX - 8, minY)
            st.hpBg.Size = Vector2.new(4, h)
            st.hpBg.Color = Color3.fromRGB(0, 0, 0)
            st.hpBg.Transparency = 0.45
        end
        if st.hpFill then
            st.hpFill.Visible = true
            st.hpFill.Position = Vector2.new(minX - 7, minY + h * (1 - frac))
            st.hpFill.Size = Vector2.new(2, math.max(h * frac, 1))
            st.hpFill.Color = healthColor(frac)
            st.hpFill.Transparency = 0
        end
    else
        if st.hpBg then st.hpBg.Visible = false end
        if st.hpFill then st.hpFill.Visible = false end
    end

    -- Head dot (optional: small filled circle tracking the target's head)
    if s.HeadDot then
        if not st.headDot then st.headDot = newDraw("Circle", { Filled = true, Thickness = 1 }) end
        if st.headDot then
            local headPart = findBodyPart(char, "Head")
            local hp = nil
            if headPart then
                local sp = project(cam, headPart.Position)
                if sp and sp.Z > 0 then hp = Vector2.new(sp.X, sp.Y) end
            end
            if hp == nil then hp = Vector2.new(cx, minY + 2) end
            st.headDot.Visible = true
            st.headDot.Position = hp
            st.headDot.Radius = 3
            st.headDot.Color = col
            st.headDot.Transparency = 0
            st.headDot.Thickness = 1
        end
    elseif st.headDot then
        st.headDot.Visible = false
    end

    -- Skeleton (R15 or R6): use exact rig names for detection so the
    -- UpperTorso/LowerTorso -> Torso alias can never mislabel an R6 rig.
    if s.Skeleton then
        local function exactPart(char2, nm)
            local okE, p = pcall(function() return char2:FindFirstChild(nm) end)
            if okE and p ~= nil and p:IsA("BasePart") then return p end
            local okR, p2 = pcall(function() return char2:FindFirstChild(nm, true) end)
            if okR and p2 ~= nil and p2:IsA("BasePart") then return p2 end
            return nil
        end
        local r15 = exactPart(char, "UpperTorso") ~= nil or exactPart(char, "LowerTorso") ~= nil
        local mode = r15 and "R15" or "R6"
        local conns = ensureLines(st, mode)
        local parts = {}
        for i = 1, #conns do
            local ln = st.lines[i]
            if ln then
                local na, nb = conns[i][1], conns[i][2]
                local a = parts[na]
                if a == nil then a = findBodyPart(char, na) parts[na] = a or false end
                local b = parts[nb]
                if b == nil then b = findBodyPart(char, nb) parts[nb] = b or false end
                if a and b then
                    local pa = project(cam, a.Position)
                    local pb = project(cam, b.Position)
                    if pa and pb and pa.Z > 0 and pb.Z > 0 then
                        ln.Visible = true
                        ln.From = Vector2.new(pa.X, pa.Y)
                        ln.To = Vector2.new(pb.X, pb.Y)
                        ln.Color = col
                    else
                        ln.Visible = false
                    end
                else
                    ln.Visible = false
                end
            end
        end
    elseif st.boneMode then
        clearLines(st)
    end
end

local espAccum = 0
local espActive = false

local function updateESP(dt)
    espAccum = espAccum + dt
    if espAccum < 0.02 then return end
    espAccum = espAccum - 0.02
    if espAccum > 0.04 then espAccum = 0 end

    local s = Config.ESP
    if not s.Enabled then
        if espActive then
            for _, st in pairs(espData) do hideState(st) end
            espActive = false
        end
        CC.espBoxes = 0
        CC.espPlayers = 0
        CC.espDrawn = 0
        return
    end
    espActive = true

    local cam = Workspace.CurrentCamera
    if not cam then return end
    local vp = cam.ViewportSize
    local camPos = cam.CFrame.Position
    local defaultColor = Color3.fromRGB(s.Color[1], s.Color[2], s.Color[3])

    local targets = collectTargets()
    CC.espPlayers = #targets

    -- drop state for players who left
    for plr, st in pairs(espData) do
        if plr.Parent == nil then
            dropEspState(st)
            espData[plr] = nil
        end
    end

    local live = {}
    for _, t in ipairs(targets) do live[t.plr] = t end
    for plr, st in pairs(espData) do
        if not live[plr] then hideState(st) end
    end

    local boxes = 0
    for _, t in ipairs(targets) do
        local ok, err = pcall(updatePlayerESP, t, cam, vp, camPos, defaultColor)
        if not ok then
            CC.espError = tostring(err)
            local st = espData[t.plr]
            if st then hideState(st) end
        else
            local st = espData[t.plr]
            if st and s.Box and st.box and st.box.Visible then boxes = boxes + 1 end
        end
    end
    CC.espBoxes = boxes
    CC.espDrawn = boxes
end
CC.updateESP = updateESP

-- When the drawing backend is switched, rebuild every ESP drawing lazily.
CC.drawResetHooks[#CC.drawResetHooks + 1] = function()
    for plr, st in pairs(espData) do
        dropEspState(st)
        espData[plr] = nil
    end
    espActive = false
    espAccum = 0
end

-- ============================================================
-- GRAPHICS (FPS boost + potato), every write saved for restore
-- ============================================================
local Gfx = { saved = {} }
local gfxToken = 0

local function saveGfx(obj, prop)
    local bucket = Gfx.saved[obj]
    if not bucket then
        bucket = {}
        Gfx.saved[obj] = bucket
    end
    if bucket[prop] == nil then
        local ok, val = pcall(function() return obj[prop] end)
        -- Boxed so nil originals are tracked too (restored by property name).
        if ok then bucket[prop] = { value = val } end
    end
end

local function writeGfx(obj, prop, val)
    saveGfx(obj, prop)
    pcall(function() obj[prop] = val end)
end

local function restoreGfx()
    for obj, bucket in pairs(Gfx.saved) do
        for prop, entry in pairs(bucket) do
            pcall(function() obj[prop] = entry.value end)
        end
    end
    table.clear(Gfx.saved)
end

-- Fullbright: lifts ambient light and fog without touching game scripts or
-- post-processing toggles (those stay owned by FPS Boost).
local function applyFullbright(token)
    if token ~= gfxToken then return end
    writeGfx(Lighting, "Ambient", Color3.fromRGB(200, 200, 200))
    writeGfx(Lighting, "OutdoorAmbient", Color3.fromRGB(200, 200, 200))
    writeGfx(Lighting, "Brightness", 2)
    writeGfx(Lighting, "FogStart", 100000)
    writeGfx(Lighting, "FogEnd", 100000)
    writeGfx(Lighting, "EnvironmentDiffuseScale", 1)
    writeGfx(Lighting, "EnvironmentSpecularScale", 1)
end

local function applyBoost(token)
    if token ~= gfxToken then return end
    writeGfx(Lighting, "GlobalShadows", false)
    local ok, list = pcall(function() return Lighting:GetDescendants() end)
    if not ok or not list then return end
    for _, d in ipairs(list) do
        if token ~= gfxToken then return end
        if d:IsA("PostEffect") then
            writeGfx(d, "Enabled", false)
        end
    end
end

local function applyPotato(token)
    if token ~= gfxToken then return end
    local terrain = Workspace:FindFirstChildOfClass("Terrain")
    if terrain then
        writeGfx(terrain, "WaterWaveSize", 0)
        writeGfx(terrain, "WaterWaveSpeed", 0)
        writeGfx(terrain, "WaterReflectance", 0)
        writeGfx(terrain, "WaterTransparency", 1)
    end

    local ok, list = pcall(function() return Workspace:GetDescendants() end)
    if not ok or not list then return end
    local count = 0
    for _, d in ipairs(list) do
        count = count + 1
        if count % 4000 == 0 then
            task.wait()
            if token ~= gfxToken then return end
        end
        if d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail")
            or d:IsA("Fire") or d:IsA("Smoke") or d:IsA("Sparkles") then
            writeGfx(d, "Enabled", false)
        elseif d:IsA("Light") then
            writeGfx(d, "Enabled", false)
        elseif d:IsA("Atmosphere") or d:IsA("Clouds") then
            writeGfx(d, "Density", 0)
        elseif d:IsA("Decal") or d:IsA("Texture") then
            writeGfx(d, "Transparency", 1)
        end
    end
end

local function refreshGraphics()
    gfxToken = gfxToken + 1
    local token = gfxToken
    restoreGfx()
    if not (Config.Misc.FPSBoost or Config.Misc.Potato or Config.Misc.Fullbright) then return end
    task.spawn(function()
        if Config.Misc.Fullbright then
            applyFullbright(token)
        end
        if token ~= gfxToken then return end
        if Config.Misc.FPSBoost then
            applyBoost(token)
        end
        if token ~= gfxToken then return end
        if Config.Misc.Potato then
            applyPotato(token)
        end
    end)
end
CC.refreshGraphics = refreshGraphics

-- ============================================================
-- STATS (FPS / PING / INFO)
-- ============================================================
local function getInfo()
    local clock = os.time()
    local timeStr = "--:--:--"
    local ok, formatted = pcall(function() return os.date("%H:%M:%S", clock) end)
    if ok and type(formatted) == "string" then timeStr = formatted end
    return {
        fps = CC.stats.fps,
        ping = CC.stats.ping,
        time = timeStr,
        player = LocalPlayer.Name,
        place = tostring(game.PlaceId),
        job = tostring(game.JobId or ""),
    }
end
CC.getInfo = getInfo

-- ============================================================
-- UNLOAD (full teardown, restores graphics, kills GUI + drawings)
-- ============================================================
function CC.unload()
    if CC.unloaded then return end
    CC.unloaded = true
    CC.listening = nil
    Config.Aim.Enabled = false
    Config.Silent.Enabled = false
    Config.ESP.Enabled = false
    Config.Exploits.NoRecoil = false
    Config.Exploits.NoSpread = false
    Config.Exploits.Magic = false
    Config.Exploits.Spin = false
    gfxToken = gfxToken + 1

    if CC.unbindCamera then pcall(CC.unbindCamera) end
    if CC.uninstallHook then pcall(CC.uninstallHook) end
    if CC.onUnload then pcall(CC.onUnload) end
    for _, c in ipairs(CC.conns) do
        pcall(function() c:Disconnect() end)
    end
    table.clear(CC.conns)
    restoreGfx()
    for plr, st in pairs(espData) do
        dropEspState(st)
        espData[plr] = nil
    end
    for i = #CC.drawings, 1, -1 do
        destroyDrawing(CC.drawings[i])
    end
    table.clear(CC.drawings)
    if CC.drawGui then
        pcall(function() CC.drawGui:Destroy() end)
        CC.drawGui = nil
    end
    if CC.gui then
        pcall(function() CC.gui:Destroy() end)
        CC.gui = nil
    end
    -- Allow a fresh re-execution to start clean next time.
    if type(getgenv) == "function" then
        pcall(function()
            local env = getgenv()
            if env.EXYR == CC then env.EXYR = nil end
        end)
    end
end

-- Register this instance so re-executing the script without a game restart
-- tears down the previous GUI / binds / hooks first (see top of part 1).
if type(getgenv) == "function" then
    pcall(function() getgenv().EXYR = CC end)
end

-- ============================================================
-- PART 2 RENDER LOOP (FPS/Ping + ESP 50 Hz)
-- ============================================================
do
    local frames = 0
    local accum = 0
    table.insert(CC.conns, RunService.RenderStepped:Connect(function(dt)
        if CC.unloaded then return end
        frames = frames + 1
        accum = accum + dt
        if accum >= 1 then
            CC.stats.fps = math.floor(frames / accum + 0.5)
            frames = 0
            accum = 0
            pcall(function()
                local item = Stats.Network.ServerStatsItem["Data Ping"]
                if item then
                    CC.stats.ping = math.floor(item:GetValue() + 0.5)
                end
            end)
        end
        pcall(updateESP, dt)
    end))
end

--[[
    EXYR v2.4 - Part 3a/5
    Theme engine (Gray / Blue / Red / Green), window shell, sidebar, titlebar,
    animated snow + ambient glow, refresher system and themed widget kit.
]]

-- ============================================================
-- THEMES
-- ============================================================
local THEMES = {
    Green = {
        bg0 = Color3.fromRGB(5, 11, 9), bg1 = Color3.fromRGB(11, 23, 18),
        panel = Color3.fromRGB(15, 30, 24), panel2 = Color3.fromRGB(21, 41, 33), panel3 = Color3.fromRGB(28, 54, 43),
        line = Color3.fromRGB(44, 84, 67), track = Color3.fromRGB(22, 44, 35), dark = Color3.fromRGB(7, 15, 12),
        leaf = Color3.fromRGB(40, 190, 112), leafHi = Color3.fromRGB(122, 242, 172),
        red = Color3.fromRGB(190, 48, 58), redHi = Color3.fromRGB(255, 100, 108),
        gold = Color3.fromRGB(250, 208, 110), goldLo = Color3.fromRGB(170, 122, 48),
        text = Color3.fromRGB(236, 248, 240), muted = Color3.fromRGB(134, 166, 148),
        glow = Color3.fromRGB(60, 210, 130),
    },
    Gray = {
        bg0 = Color3.fromRGB(8, 9, 11), bg1 = Color3.fromRGB(20, 22, 26),
        panel = Color3.fromRGB(24, 27, 32), panel2 = Color3.fromRGB(33, 37, 44), panel3 = Color3.fromRGB(42, 47, 56),
        line = Color3.fromRGB(58, 66, 78), track = Color3.fromRGB(36, 41, 49), dark = Color3.fromRGB(12, 13, 16),
        leaf = Color3.fromRGB(140, 152, 170), leafHi = Color3.fromRGB(216, 224, 236),
        red = Color3.fromRGB(186, 56, 62), redHi = Color3.fromRGB(255, 108, 112),
        gold = Color3.fromRGB(226, 232, 240), goldLo = Color3.fromRGB(128, 138, 152),
        text = Color3.fromRGB(244, 246, 250), muted = Color3.fromRGB(150, 160, 176),
        glow = Color3.fromRGB(180, 192, 210),
    },
    Blue = {
        bg0 = Color3.fromRGB(5, 10, 22), bg1 = Color3.fromRGB(12, 27, 52),
        panel = Color3.fromRGB(15, 33, 62), panel2 = Color3.fromRGB(21, 44, 80), panel3 = Color3.fromRGB(27, 56, 100),
        line = Color3.fromRGB(38, 74, 130), track = Color3.fromRGB(22, 46, 82), dark = Color3.fromRGB(7, 17, 36),
        leaf = Color3.fromRGB(44, 123, 229), leafHi = Color3.fromRGB(100, 186, 255),
        red = Color3.fromRGB(190, 52, 70), redHi = Color3.fromRGB(255, 110, 122),
        gold = Color3.fromRGB(122, 214, 255), goldLo = Color3.fromRGB(52, 128, 186),
        text = Color3.fromRGB(236, 245, 255), muted = Color3.fromRGB(140, 166, 204),
        glow = Color3.fromRGB(60, 150, 255),
    },
    Red = {
        bg0 = Color3.fromRGB(18, 5, 8), bg1 = Color3.fromRGB(42, 12, 18),
        panel = Color3.fromRGB(44, 16, 22), panel2 = Color3.fromRGB(58, 22, 30), panel3 = Color3.fromRGB(72, 29, 38),
        line = Color3.fromRGB(98, 42, 54), track = Color3.fromRGB(56, 22, 30), dark = Color3.fromRGB(24, 8, 11),
        leaf = Color3.fromRGB(222, 62, 76), leafHi = Color3.fromRGB(255, 126, 136),
        red = Color3.fromRGB(196, 48, 60), redHi = Color3.fromRGB(255, 118, 124),
        gold = Color3.fromRGB(255, 202, 118), goldLo = Color3.fromRGB(176, 112, 56),
        text = Color3.fromRGB(255, 242, 242), muted = Color3.fromRGB(202, 156, 162),
        glow = Color3.fromRGB(255, 84, 98),
    },
}
CC.THEMES = THEMES

local T = {}
local function applyPalette(name)
    local pal = THEMES[name] or THEMES.Green
    for k in pairs(THEMES.Green) do
        T[k] = pal[k] or THEMES.Green[k]
    end
end
applyPalette(Config.Misc.Theme)

-- ============================================================
-- THEMED INSTANCE HELPERS
-- Any color property can take C("role") instead of a fixed Color3.
-- ============================================================
local bindings, grads, strokes = {}, {}, {}
local function C(role) return { __role = role } end

local function inst(class, props, parent)
    local o = Instance.new(class)
    if props then
        for k, v in pairs(props) do
            if type(v) == "table" and v.__role ~= nil then
                o[k] = T[v.__role]
                bindings[#bindings + 1] = { o, k, v.__role }
            else
                o[k] = v
            end
        end
    end
    if parent then o.Parent = parent end
    return o
end

local function corner(parent, r)
    return inst("UICorner", { CornerRadius = UDim.new(0, r or 8) }, parent)
end

local function stroke(parent, role, thickness, transparency)
    local s = Instance.new("UIStroke")
    s.Color = T[role]
    s.Thickness = thickness or 1
    s.Transparency = transparency or 0
    s.Parent = parent
    strokes[#strokes + 1] = { s = s, role = role }
    return s
end

local function grad(parent, roleA, roleB, rotation)
    local g = Instance.new("UIGradient")
    g.Color = ColorSequence.new(T[roleA], T[roleB])
    g.Rotation = rotation or 0
    g.Parent = parent
    grads[#grads + 1] = { g = g, a = roleA, b = roleB }
    return g
end

local function grad3(parent, roleA, roleB, roleC, rotation)
    local g = Instance.new("UIGradient")
    g.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, T[roleA]),
        ColorSequenceKeypoint.new(0.5, T[roleB]),
        ColorSequenceKeypoint.new(1, T[roleC]),
    })
    g.Rotation = rotation or 0
    g.Parent = parent
    grads[#grads + 1] = { g = g, a = roleA, b = roleB, c = roleC }
    return g
end

local function applyThemeVisuals()
    for _, b in ipairs(bindings) do
        b[1][b[2]] = T[b[3]]
    end
    for _, s in ipairs(strokes) do
        s.s.Color = T[s.role]
    end
    for _, e in ipairs(grads) do
        if e.c ~= nil then
            e.g.Color = ColorSequence.new({
                ColorSequenceKeypoint.new(0, T[e.a]),
                ColorSequenceKeypoint.new(0.5, T[e.b]),
                ColorSequenceKeypoint.new(1, T[e.c]),
            })
        else
            e.g.Color = ColorSequence.new(T[e.a], T[e.b])
        end
    end
end

-- ============================================================
-- REFRESHERS (no page rebuilds: every widget re-reads Config)
-- ============================================================
CC.refreshers = {}
local refreshers = CC.refreshers

local function addRefresher(fn)
    refreshers[#refreshers + 1] = fn
    pcall(fn, false)
end

function CC.refreshUI()
    if CC.unloaded then return end
    for _, fn in ipairs(refreshers) do
        local ok, err = pcall(fn, false)
        if not ok then CC.lastUIError = tostring(err) end
    end
end

-- ============================================================
-- WINDOW
-- ============================================================
local W, H = 780, 560

local gui = CC.createScreenGui(999)
CC.gui = gui

local shadow = inst("Frame", {
    Name = rndHex(8), Size = UDim2.new(0, W + 18, 0, H + 18), Position = UDim2.new(0.5, -(W + 18) / 2, 0.5, -(H + 18) / 2),
    BackgroundColor3 = C("bg0"), BackgroundTransparency = 0.3, BorderSizePixel = 0, ZIndex = 1, Active = false,
}, gui)
corner(shadow, 26)

local main = inst("Frame", {
    Name = rndHex(8), Size = UDim2.new(0, W, 0, H), Position = UDim2.new(0.5, -W / 2, 0.5, -H / 2),
    BackgroundColor3 = C("bg1"), BorderSizePixel = 0, Active = true, ClipsDescendants = true, ZIndex = 2,
}, gui)
corner(main, 18)
-- NOTE: this must stay the first UIGradient under main (background gradient),
-- so all decorative gradients are added afterwards.
grad(main, "bg1", "bg0", 120)
local mainStroke = stroke(main, "glow", 1.5, 0.22)

-- Top accent strip: soft gradient highlight along the top edge of the window.
do
    local topBar = inst("Frame", {
        Name = rndHex(6), Size = UDim2.new(1, -40, 0, 3), Position = UDim2.new(0, 20, 0, 0),
        BackgroundColor3 = C("leaf"), BorderSizePixel = 0, ZIndex = 4, Active = false,
    }, main)
    corner(topBar, 2)
    local tg = grad(topBar, "leaf", "gold", 0)
    pcall(function()
        tg.Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.55),
            NumberSequenceKeypoint.new(0.5, 0),
            NumberSequenceKeypoint.new(1, 0.55),
        })
    end)
end

-- Frosted glass sheen: diagonal light wash behind every control (ZIndex 1).
do
    local sheen = inst("Frame", {
        Name = rndHex(6), Size = UDim2.new(1, 0, 0, 250), Position = UDim2.new(0, 0, 0, 0),
        BackgroundColor3 = C("text"), BackgroundTransparency = 0, BorderSizePixel = 0,
        ZIndex = 1, Active = false,
    }, main)
    corner(sheen, 18)
    local sg = grad(sheen, "text", "bg1", 90)
    pcall(function()
        sg.Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.95),
            NumberSequenceKeypoint.new(1, 1),
        })
    end)
end

-- Snow layer sits BEHIND all content (ZIndex 0) so it never covers text or controls.
local snowLayer = inst("Frame", {
    Name = rndHex(6), BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0),
    ZIndex = 0, ClipsDescendants = true, Active = false,
}, main)
local snowParts = {}
for i = 1, 54 do
    local depth = (i % 3) + 1
    local sz = depth
    local baseTr = 0.78 - depth * 0.12 + math.random() * 0.08
    local f = inst("Frame", {
        BackgroundColor3 = Color3.fromRGB(232, 242, 255), BackgroundTransparency = baseTr,
        Size = UDim2.fromOffset(sz, sz), Position = UDim2.fromOffset(math.random(20, W - 20), math.random(0, H)),
        ZIndex = 0, BorderSizePixel = 0, Active = false, Rotation = (depth == 3) and 45 or 0,
    }, snowLayer)
    corner(f, 4)
    snowParts[i] = {
        f = f, x = math.random(20, W - 20), y = math.random(0, H), baseTr = baseTr,
        spd = 10 + depth * 11 + math.random() * 16,
        sway = 3 + depth * 3 + math.random() * 6,
        phase = math.random() * 6.28,
    }
end

-- Soft ambient glow blobs behind the content (ZIndex 1, never intercept input).
do
    local ambient = inst("Frame", {
        Name = rndHex(6), BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0),
        ZIndex = 1, ClipsDescendants = true, Active = false,
    }, main)
    local function blob(pos, size, roleA, roleB, rot, strength)
        local f = inst("Frame", {
            Size = UDim2.fromOffset(size[1], size[2]), Position = UDim2.fromOffset(pos[1], pos[2]),
            BackgroundColor3 = C(roleA), BackgroundTransparency = 0, BorderSizePixel = 0,
            ZIndex = 1, Rotation = rot or 0, Active = false,
        }, ambient)
        corner(f, math.floor(math.min(size[1], size[2]) * 0.5))
        local g = grad(f, roleA, roleB, rot or 0)
        pcall(function()
            g.Transparency = NumberSequence.new({
                NumberSequenceKeypoint.new(0, strength or 0.55),
                NumberSequenceKeypoint.new(0.55, 0.86),
                NumberSequenceKeypoint.new(1, 1),
            })
        end)
    end
    blob({ -90, -80 }, { 420, 300 }, "leaf", "bg1", 35, 0.62)
    blob({ 470, 250 }, { 430, 360 }, "glow", "bg1", -30, 0.7)
    blob({ 60, 350 }, { 360, 260 }, "gold", "bg1", -15, 0.78)
end

-- ============================================================
-- SIDEBAR + TAB PAGES
-- ============================================================
local sidebar = inst("Frame", {
    Size = UDim2.new(0, 160, 0, 488), Position = UDim2.new(0, 14, 0, 58),
    BackgroundColor3 = C("panel"), BackgroundTransparency = 0.25, ZIndex = 6, BorderSizePixel = 0, Active = false,
}, main)
corner(sidebar, 14)
stroke(sidebar, "line", 1, 0.6)
inst("UIListLayout", { Padding = UDim.new(0, 7), SortOrder = Enum.SortOrder.LayoutOrder, HorizontalAlignment = Enum.HorizontalAlignment.Center }, sidebar)
inst("UIPadding", { PaddingTop = UDim.new(0, 10), PaddingBottom = UDim.new(0, 8), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }, sidebar)
inst("TextLabel", {
    Text = "NAVIGATION", Font = Enum.Font.GothamBold, TextSize = 9, TextColor3 = C("muted"),
    BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 14), LayoutOrder = 0, ZIndex = 7,
    TextXAlignment = Enum.TextXAlignment.Left,
}, sidebar)

local pagesHost = inst("Frame", {
    Size = UDim2.new(0, 580, 0, 488), Position = UDim2.new(0, 186, 0, 58),
    BackgroundColor3 = C("panel"), BackgroundTransparency = 0.88, BorderSizePixel = 0, ZIndex = 5, Active = false,
}, main)
corner(pagesHost, 14)
stroke(pagesHost, "line", 1, 0.82)

local TAB_NAMES = { "Aimbot", "Silent Aim", "ESP", "Exploits", "Misc", "Configs" }
local TAB_GLYPHS = { "A", "S", "E", "X", "M", "C" }
local tabButtons, tabPages = {}, {}
local activeTab = nil
local selectTab, applyTabs

for i, nm in ipairs(TAB_NAMES) do
    local btn = inst("TextButton", {
        Text = "", AutoButtonColor = false, BackgroundColor3 = C("panel2"), BackgroundTransparency = 0.45,
        Size = UDim2.new(1, 0, 0, 36), LayoutOrder = i, ZIndex = 7, Active = true,
    }, sidebar)
    corner(btn, 9)
    local btnGrad = grad(btn, "leaf", "leafHi", 20)
    btnGrad.Enabled = false
    local btnStroke = stroke(btn, "line", 1, 0.75)

    local ind = inst("Frame", {
        Size = UDim2.new(0, 3, 0, 16), Position = UDim2.new(0, 2, 0.5, -8),
        BackgroundColor3 = C("bg0"), BorderSizePixel = 0, ZIndex = 10, Visible = false,
    }, btn)
    corner(ind, 2)

    local chip = inst("Frame", {
        Size = UDim2.new(0, 20, 0, 20), Position = UDim2.new(0, 10, 0.5, -10),
        BackgroundColor3 = C("panel3"), BorderSizePixel = 0, ZIndex = 8, Active = false,
    }, btn)
    corner(chip, 6)
    local chipLbl = inst("TextLabel", {
        Text = TAB_GLYPHS[i], Font = Enum.Font.GothamBold, TextSize = 11, TextColor3 = C("muted"),
        BackgroundTransparency = 1, Position = UDim2.new(0, 0, 0, 0), Size = UDim2.new(1, 0, 1, 0), ZIndex = 9,
    }, chip)
    local lbl = inst("TextLabel", {
        Text = nm, Font = Enum.Font.Gotham, TextSize = 13, TextColor3 = C("muted"),
        BackgroundTransparency = 1, Position = UDim2.new(0, 38, 0, 0), Size = UDim2.new(1, -56, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 9,
    }, btn)

    -- Live badge: lights up when this category has an enabled module.
    local liveDot = inst("Frame", {
        Size = UDim2.new(0, 6, 0, 6), Position = UDim2.new(1, -12, 0.5, -3),
        BackgroundColor3 = C("leafHi"), BorderSizePixel = 0, ZIndex = 11,
        Visible = false, Active = false,
    }, btn)
    corner(liveDot, 3)

    btn.Activated:Connect(function() selectTab(i) end)
    btn.MouseEnter:Connect(function()
        if activeTab ~= i then btn.BackgroundTransparency = 0.28 end
    end)
    btn.MouseLeave:Connect(function()
        if activeTab ~= i then btn.BackgroundTransparency = 0.45 end
    end)

    tabButtons[i] = { btn = btn, grad = btnGrad, stroke = btnStroke, chip = chip, chipLbl = chipLbl, lbl = lbl, ind = ind, liveDot = liveDot }

    local pg = inst("ScrollingFrame", {
        Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, BorderSizePixel = 0,
        CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollBarThickness = 4, ScrollBarImageColor3 = C("line"), ScrollBarImageTransparency = 0.25,
        Visible = false, ZIndex = 5, ClipsDescendants = true, Active = false,
    }, pagesHost)
    inst("UIListLayout", { Padding = UDim.new(0, 7), SortOrder = Enum.SortOrder.LayoutOrder }, pg)
    inst("UIPadding", { PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, 16), PaddingLeft = UDim.new(0, 2), PaddingRight = UDim.new(0, 10) }, pg)
    tabPages[i] = pg
end

-- Live session card: active module counter, progress bar + remote-hook state.
local summaryDot, summaryCount, summarySub, summaryFill
do
    local card = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 58), BackgroundColor3 = C("dark"), BackgroundTransparency = 0.15,
        LayoutOrder = 98, ZIndex = 8, BorderSizePixel = 0, Active = false,
    }, sidebar)
    corner(card, 10)
    stroke(card, "line", 1, 0.65)

    summaryDot = inst("Frame", {
        Size = UDim2.new(0, 6, 0, 6), Position = UDim2.new(0, 10, 0, 9),
        BackgroundColor3 = C("leafHi"), BorderSizePixel = 0, ZIndex = 9, Active = false,
    }, card)
    corner(summaryDot, 3)
    inst("TextLabel", {
        Text = "ACTIVE MODULES", Font = Enum.Font.GothamBold, TextSize = 9, TextColor3 = C("muted"),
        BackgroundTransparency = 1, Position = UDim2.new(0, 22, 0, 4), Size = UDim2.new(0.58, 0, 0, 14),
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 9,
    }, card)
    summaryCount = inst("TextLabel", {
        Text = "0/10", Font = Enum.Font.GothamBold, TextSize = 10, TextColor3 = C("leafHi"),
        BackgroundTransparency = 1, Position = UDim2.new(1, -48, 0, 4), Size = UDim2.new(0, 38, 0, 14),
        TextXAlignment = Enum.TextXAlignment.Right, ZIndex = 9,
    }, card)

    local sumTrack = inst("Frame", {
        Size = UDim2.new(1, -20, 0, 4), Position = UDim2.new(0, 10, 0, 22),
        BackgroundColor3 = C("track"), BorderSizePixel = 0, ZIndex = 9, Active = false,
    }, card)
    corner(sumTrack, 2)
    summaryFill = inst("Frame", {
        Size = UDim2.new(0, 0, 1, 0), BackgroundColor3 = C("leafHi"), BorderSizePixel = 0, ZIndex = 10, Active = false,
    }, sumTrack)
    corner(summaryFill, 2)
    grad(summaryFill, "leaf", "gold", 0)

    summarySub = inst("TextLabel", {
        Text = "REMOTE HOOK: OFF", Font = Enum.Font.Gotham, TextSize = 8, TextColor3 = C("muted"),
        BackgroundTransparency = 1, Position = UDim2.new(0, 10, 0, 34), Size = UDim2.new(1, -20, 0, 14),
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 9,
    }, card)
end

-- Small usage hint card at the bottom of the sidebar
do
    local hint = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 86), BackgroundColor3 = C("dark"), BackgroundTransparency = 0.2,
        LayoutOrder = 99, ZIndex = 8, BorderSizePixel = 0, Active = false,
    }, sidebar)
    corner(hint, 10)
    stroke(hint, "line", 1, 0.65)

    local keycap = inst("Frame", {
        Size = UDim2.new(0, 62, 0, 20), Position = UDim2.new(0, 8, 0, 8),
        BackgroundColor3 = C("panel2"), BackgroundTransparency = 0.05, ZIndex = 9, Active = false,
    }, hint)
    corner(keycap, 5)
    stroke(keycap, "line", 1, 0.35)
    inst("TextLabel", {
        Text = "R-SHIFT", Font = Enum.Font.GothamBold, TextSize = 10, TextColor3 = C("gold"),
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0), ZIndex = 10,
    }, keycap)
    inst("TextLabel", {
        Text = "menu", Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = C("muted"),
        BackgroundTransparency = 1, Position = UDim2.new(0, 74, 0, 9), Size = UDim2.new(1, -80, 0, 18),
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 9,
    }, hint)
    inst("TextLabel", {
        Text = "Click, then press a key\nor mouse button.\nESC cancels. Keys work in game.",
        Font = Enum.Font.Gotham, TextSize = 10, TextColor3 = C("muted"), BackgroundTransparency = 1,
        Position = UDim2.new(0, 8, 0, 32), Size = UDim2.new(1, -14, 0, 50),
        TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
        ZIndex = 9,
    }, hint)
end

-- ============================================================
-- TITLEBAR
-- ============================================================
local dragging = false
local minimized = false

local title = inst("Frame", {
    Name = rndHex(6), Size = UDim2.new(1, 0, 0, 50), BackgroundTransparency = 1, ZIndex = 10, Active = true,
}, main)

local titleGrad
do
    local emblem = inst("Frame", {
        Size = UDim2.new(0, 28, 0, 28), Position = UDim2.new(0, 14, 0, 11),
        BackgroundColor3 = C("panel2"), BorderSizePixel = 0, ZIndex = 11, Active = false,
    }, title)
    corner(emblem, 8)
    grad(emblem, "leaf", "bg0", 35)
    stroke(emblem, "leafHi", 1, 0.55)
    inst("TextLabel", {
        Text = "❄", Font = Enum.Font.GothamBold, TextSize = 17, TextColor3 = C("gold"),
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0), ZIndex = 12,
    }, emblem)
end

local titleText = inst("TextLabel", {
    Text = "EXYR", Font = Enum.Font.GothamBlack, TextSize = 22, TextColor3 = C("text"),
    BackgroundTransparency = 1, TextXAlignment = Enum.TextXAlignment.Left,
    Position = UDim2.new(0, 50, 0, 7), Size = UDim2.new(0, 68, 0, 28), ZIndex = 11,
}, title)
titleGrad = grad(titleText, "gold", "text", 0)
inst("TextLabel", {
    Text = "MODULAR SUITE", Font = Enum.Font.GothamBold, TextSize = 8, TextColor3 = C("muted"),
    BackgroundTransparency = 1, TextXAlignment = Enum.TextXAlignment.Left,
    Position = UDim2.new(0, 51, 0, 31), Size = UDim2.new(0, 110, 0, 12), ZIndex = 11,
}, title)

do
    local chip = inst("Frame", {
        Size = UDim2.new(0, 42, 0, 18), Position = UDim2.new(0, 120, 0, 16),
        BackgroundColor3 = C("panel2"), BackgroundTransparency = 0.2, ZIndex = 12, Active = false,
    }, title)
    corner(chip, 5)
    stroke(chip, "line", 1, 0.5)
    inst("TextLabel", {
        Text = "v2.4", Font = Enum.Font.GothamBold, TextSize = 10, TextColor3 = C("leafHi"),
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0), ZIndex = 13,
    }, chip)
end

-- Live telemetry strip in the titlebar (hook state, FPS, ping, clock).
local titleInfo = inst("TextLabel", {
    Text = "", Font = Enum.Font.GothamBold, TextSize = 9, TextColor3 = C("muted"),
    BackgroundTransparency = 1, TextXAlignment = Enum.TextXAlignment.Left,
    Position = UDim2.new(0, 176, 0, 18), Size = UDim2.new(0, 404, 0, 16), ZIndex = 11,
}, title)

-- Live status pill: STEALTH when every exploit module is off, ACTIVE otherwise.
do
    local pill = inst("Frame", {
        Size = UDim2.new(0, 94, 0, 20), Position = UDim2.new(1, -178, 0, 15),
        BackgroundColor3 = C("dark"), BackgroundTransparency = 0.12, ZIndex = 12, Active = false,
    }, title)
    corner(pill, 10)
    stroke(pill, "line", 1, 0.45)
    local dot = inst("Frame", {
        Size = UDim2.new(0, 6, 0, 6), Position = UDim2.new(0, 9, 0.5, -3),
        BackgroundColor3 = C("leafHi"), BorderSizePixel = 0, ZIndex = 13, Active = false,
    }, pill)
    corner(dot, 3)
    local lbl = inst("TextLabel", {
        Text = "STEALTH", Font = Enum.Font.GothamBold, TextSize = 9, TextColor3 = C("leafHi"),
        BackgroundTransparency = 1, Position = UDim2.new(0, 21, 0, 0), Size = UDim2.new(1, -25, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 13,
    }, pill)
    addRefresher(function()
        local active = Config.Aim.Enabled or Config.Silent.Enabled
            or Config.Exploits.NoRecoil or Config.Exploits.NoSpread
            or Config.Exploits.Magic or Config.Exploits.Spin
        lbl.Text = active and "ACTIVE" or "STEALTH"
        local col = active and T.gold or T.leafHi
        lbl.TextColor3 = col
        dot.BackgroundColor3 = col
    end)
end

local titleSep = inst("Frame", {
    Size = UDim2.new(1, -28, 0, 1), Position = UDim2.new(0, 14, 0, 49),
    BackgroundColor3 = C("line"), BackgroundTransparency = 0.55, BorderSizePixel = 0, ZIndex = 10, Active = false,
}, title)
do
    local g = grad(titleSep, "leaf", "line", 0)
    pcall(function()
        g.Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.25),
            NumberSequenceKeypoint.new(0.5, 0.75),
            NumberSequenceKeypoint.new(1, 0.25),
        })
    end)
end

local function titleBtn(txt, xoff, colorRole, cb)
    local b = inst("TextButton", {
        Text = txt, Font = Enum.Font.GothamBold, TextSize = 16, TextColor3 = C(colorRole),
        BackgroundColor3 = C("panel2"), BackgroundTransparency = 0.3, AutoButtonColor = false,
        Size = UDim2.new(0, 28, 0, 28), Position = UDim2.new(1, xoff, 0, 11), ZIndex = 12,
    }, title)
    corner(b, 8)
    stroke(b, "line", 1, 0.55)
    b.Activated:Connect(cb)
    b.MouseEnter:Connect(function()
        pcall(function()
            TweenService:Create(b, TweenInfo.new(0.12), { BackgroundColor3 = T.panel3, BackgroundTransparency = 0.05 }):Play()
        end)
    end)
    b.MouseLeave:Connect(function()
        pcall(function()
            TweenService:Create(b, TweenInfo.new(0.12), { BackgroundColor3 = T.panel2, BackgroundTransparency = 0.3 }):Play()
        end)
    end)
    return b
end

-- ============================================================
-- DROPDOWN POPUP STATE
-- ============================================================
local popup = nil
local popupOwner = nil
local function closePopup()
    popupOwner = nil
    if popup then
        local p = popup
        popup = nil
        pcall(function() p:Destroy() end)
    end
end

local function toggleMinimize()
    minimized = not minimized
    local targetH = minimized and 50 or H
    TweenService:Create(main, TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
        Size = UDim2.new(0, W, 0, targetH),
    }):Play()
    TweenService:Create(shadow, TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
        Size = UDim2.new(0, W + 18, 0, targetH + 18),
    }):Play()
    sidebar.Visible = not minimized
    pagesHost.Visible = not minimized
    if minimized then
        closePopup()
    end
end

titleBtn("—", -76, "gold", toggleMinimize)
titleBtn("×", -40, "redHi", function() closePopup(); gui.Enabled = false end)

-- ============================================================
-- WINDOW DRAG
-- ============================================================
local dragFn = nil

local function moveWindow(pos)
    main.Position = pos
    shadow.Position = pos + UDim2.fromOffset(-9, -9)
end

local lastTitleClick = -10
title.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        local now = os.clock()
        if input.UserInputType == Enum.UserInputType.MouseButton1 and now - lastTitleClick <= 0.32 then
            -- Double-click the titlebar to minimize / restore.
            lastTitleClick = -10
            dragging = false
            pcall(toggleMinimize)
            return
        end
        lastTitleClick = now
        dragging = true
    end
end)

table.insert(CC.conns, UserInputService.InputChanged:Connect(function(input)
    if CC.unloaded then return end
    if input.UserInputType == Enum.UserInputType.MouseMovement then
        if dragging then
            moveWindow(main.Position + UDim2.fromOffset(input.Delta.X, input.Delta.Y))
        end
        if dragFn then dragFn(input.Position.X) end
    elseif input.UserInputType == Enum.UserInputType.Touch then
        if dragFn then dragFn(input.Position.X) end
    end
end))

table.insert(CC.conns, UserInputService.InputEnded:Connect(function(input)
    if CC.unloaded then return end
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        dragFn = nil
    end
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        dragging = false
    end
end))

-- ============================================================
-- THEME SWITCH
-- ============================================================
function CC.applyTheme(name)
    if THEMES[name] == nil then name = "Green" end
    Config.Misc.Theme = name
    applyPalette(name)
    applyThemeVisuals()
    closePopup()
    CC.refreshUI()
end

-- ============================================================
-- WIDGET KIT
-- ============================================================
local rowIndex = 0

local function addRow(parent, h)
    rowIndex = rowIndex + 1
    local f = inst("Frame", {
        Size = UDim2.new(1, 0, 0, h), BackgroundColor3 = C("panel"), BackgroundTransparency = 0.08,
        LayoutOrder = rowIndex, BorderSizePixel = 0, ZIndex = 2, Active = false,
    }, parent)
    corner(f, 10)
    local rowStroke = stroke(f, "line", 1, 0.72)
    f.MouseEnter:Connect(function()
        pcall(function()
            TweenService:Create(rowStroke, TweenInfo.new(0.12), { Color = T.gold, Transparency = 0.25 }):Play()
        end)
    end)
    f.MouseLeave:Connect(function()
        pcall(function()
            TweenService:Create(rowStroke, TweenInfo.new(0.18), { Color = T.line, Transparency = 0.72 }):Play()
        end)
    end)
    return f
end

local function rowLabel(row, text, pos, size, align, colorRole, bold)
    return inst("TextLabel", {
        Text = text, Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham, TextSize = 13,
        TextColor3 = C(colorRole or "text"), BackgroundTransparency = 1, Position = pos, Size = size,
        TextXAlignment = align or Enum.TextXAlignment.Left, ZIndex = 3,
    }, row)
end

local function addSection(parent, text)
    rowIndex = rowIndex + 1
    local row = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 26), BackgroundTransparency = 1, LayoutOrder = rowIndex, ZIndex = 2, Active = false,
    }, parent)
    local badge = inst("Frame", {
        Size = UDim2.new(0, 18, 0, 18), Position = UDim2.new(0, 3, 0.5, -9),
        BackgroundColor3 = C("panel2"), BorderSizePixel = 0, ZIndex = 3, Active = false,
    }, row)
    corner(badge, 5)
    stroke(badge, "gold", 1, 0.5)
    local bar = inst("Frame", {
        Size = UDim2.new(0, 3, 0, 9), Position = UDim2.new(0.5, -1.5, 0.5, -4.5),
        BackgroundColor3 = C("gold"), BorderSizePixel = 0, ZIndex = 4, Active = false,
    }, badge)
    corner(bar, 2)
    grad(bar, "gold", "leafHi", 90)
    inst("TextLabel", {
        Text = text, Font = Enum.Font.GothamBold, TextSize = 11, TextColor3 = C("gold"),
        BackgroundTransparency = 1, Position = UDim2.new(0, 28, 0, 0), Size = UDim2.new(0.55, 0, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 3,
    }, row)
    local sep = inst("Frame", {
        Size = UDim2.new(0.45, -12, 0, 1), Position = UDim2.new(0.55, 4, 0.5, 0),
        BackgroundColor3 = C("line"), BackgroundTransparency = 0.35, BorderSizePixel = 0, ZIndex = 3, Active = false,
    }, row)
    local sg = grad(sep, "line", "bg1", 0)
    pcall(function()
        sg.Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.25),
            NumberSequenceKeypoint.new(1, 1),
        })
    end)
    return row
end

local PAGE_GLYPHS = { AIMBOT = "A", ["SILENT AIM"] = "S", ESP = "E", EXPLOITS = "X", MISC = "M", CONFIGS = "C" }

local function addPageHeader(parent, titleText, subtitleText)
    rowIndex = rowIndex + 1
    local row = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 54), BackgroundTransparency = 1, LayoutOrder = rowIndex, ZIndex = 2, Active = false,
    }, parent)
    local badge = inst("Frame", {
        Size = UDim2.new(0, 38, 0, 38), Position = UDim2.new(0, 4, 0, 6),
        BackgroundColor3 = C("panel2"), BorderSizePixel = 0, ZIndex = 3, Active = false,
    }, row)
    corner(badge, 11)
    local bg = grad(badge, "leaf", "bg1", 40)
    local bs = stroke(badge, "leafHi", 1, 0.45)
    inst("TextLabel", {
        Text = PAGE_GLYPHS[titleText] or titleText:sub(1, 1), Font = Enum.Font.GothamBlack, TextSize = 18,
        TextColor3 = C("gold"), BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0), ZIndex = 4,
    }, badge)

    inst("TextLabel", {
        Text = titleText, Font = Enum.Font.GothamBlack, TextSize = 20, TextColor3 = C("text"),
        BackgroundTransparency = 1, Position = UDim2.new(0, 52, 0, 2), Size = UDim2.new(1, -56, 0, 24),
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 3,
    }, row)
    inst("TextLabel", {
        Text = subtitleText, Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = C("muted"),
        BackgroundTransparency = 1, Position = UDim2.new(0, 52, 0, 27), Size = UDim2.new(1, -56, 0, 15),
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 3,
    }, row)
    local accent = inst("Frame", {
        Size = UDim2.new(1, -56, 0, 2), Position = UDim2.new(0, 52, 0, 47),
        BackgroundColor3 = C("gold"), BorderSizePixel = 0, ZIndex = 3, Active = false,
    }, row)
    corner(accent, 1)
    local ag = grad(accent, "gold", "leafHi", 0)
    pcall(function()
        ag.Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.05),
            NumberSequenceKeypoint.new(0.5, 0.5),
            NumberSequenceKeypoint.new(1, 1),
        })
    end)
    return row
end

local function addToggle(parent, label, target, key, onChange)
    local row = addRow(parent, 40)
    rowLabel(row, label, UDim2.new(0, 14, 0, 0), UDim2.new(1, -132, 1, 0))

    local stateLbl = inst("TextLabel", {
        Text = "OFF", Font = Enum.Font.GothamBold, TextSize = 10, TextColor3 = C("muted"),
        BackgroundTransparency = 1, Position = UDim2.new(1, -112, 0, 0), Size = UDim2.new(0, 46, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Right, ZIndex = 3,
    }, row)

    local rail = inst("TextButton", {
        Text = "", AutoButtonColor = false, Size = UDim2.new(0, 44, 0, 22),
        Position = UDim2.new(1, -58, 0.5, -11), BackgroundColor3 = C("track"), ZIndex = 4,
    }, row)
    corner(rail, 11)
    local railStroke = stroke(rail, "line", 1, 0.35)
    local knob = inst("Frame", {
        Size = UDim2.new(0, 16, 0, 16), Position = UDim2.new(0, 3, 0, 3),
        BackgroundColor3 = C("muted"), BorderSizePixel = 0, ZIndex = 5, Active = false,
    }, rail)
    corner(knob, 8)
    local knobStroke = stroke(knob, "leafHi", 1, 0.2)

    local function apply(animate)
        local on = target[key] and true or false
        local railCol = on and T.leaf or T.track
        local knobCol = on and T.text or T.muted
        local kpos = on and UDim2.new(0, 25, 0, 3) or UDim2.new(0, 3, 0, 3)
        stateLbl.Text = on and "ON" or "OFF"
        stateLbl.TextColor3 = on and T.leafHi or T.muted
        railStroke.Color = on and T.leafHi or T.line
        railStroke.Transparency = on and 0.15 or 0.45
        knobStroke.Color = on and T.gold or T.leafHi
        knobStroke.Transparency = on and 0.1 or 0.5
        if animate then
            TweenService:Create(rail, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { BackgroundColor3 = railCol }):Play()
            TweenService:Create(knob, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Position = kpos, BackgroundColor3 = knobCol }):Play()
        else
            rail.BackgroundColor3 = railCol
            knob.Position = kpos
            knob.BackgroundColor3 = knobCol
        end
    end

    rail.Activated:Connect(function()
        target[key] = not target[key] and true or false
        apply(true)
        CC.uiDirty = true
        if CC.refreshHook then pcall(CC.refreshHook) end
        if onChange then onChange(target[key]) end
    end)
    rail.MouseEnter:Connect(function()
        TweenService:Create(rail, TweenInfo.new(0.12), { BackgroundTransparency = 0 }):Play()
    end)
    rail.MouseLeave:Connect(function()
        TweenService:Create(rail, TweenInfo.new(0.12), { BackgroundTransparency = 0 }):Play()
    end)
    addRefresher(apply)
    return row
end

local function addSlider(parent, label, target, key, minV, maxV, step, suffix, onChange)
    local row = addRow(parent, 58)
    rowLabel(row, label, UDim2.new(0, 14, 0, 6), UDim2.new(0.6, -14, 0, 18))

    local chip = inst("Frame", {
        Size = UDim2.new(0, 92, 0, 20), Position = UDim2.new(1, -104, 0, 5),
        BackgroundColor3 = C("dark"), BackgroundTransparency = 0.1, ZIndex = 4, BorderSizePixel = 0, Active = false,
    }, row)
    corner(chip, 6)
    stroke(chip, "line", 1, 0.5)
    inst("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 8) }, chip)
    local valLabel = inst("TextLabel", {
        Text = "", Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = C("gold"),
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Right, ZIndex = 5,
    }, chip)

    local track = inst("Frame", {
        Size = UDim2.new(1, -28, 0, 6), Position = UDim2.new(0, 14, 0, 38),
        BackgroundColor3 = C("track"), BorderSizePixel = 0, ZIndex = 3, Active = false,
    }, row)
    corner(track, 3)
    local fill = inst("Frame", {
        Size = UDim2.new(0, 0, 1, 0), BackgroundColor3 = C("leaf"), BorderSizePixel = 0, ZIndex = 4, Active = false,
    }, track)
    corner(fill, 3)
    grad(fill, "leaf", "goldLo", 0)

    -- Tick marks (container is 4px high so it never collides with the track).
    local ticks = inst("Frame", {
        Size = UDim2.new(1, -28, 0, 4), Position = UDim2.new(0, 14, 0, 46),
        BackgroundTransparency = 1, ZIndex = 3, Active = false,
    }, row)
    for t = 0, 4 do
        local tick = inst("Frame", {
            Size = UDim2.new(0, 2, 0, 4), Position = UDim2.new(t * 0.25, -1, 0, 0),
            BackgroundColor3 = C("line"), BackgroundTransparency = (t == 0 or t == 4) and 0.15 or 0.45,
            BorderSizePixel = 0, ZIndex = 3, Active = false,
        }, ticks)
        corner(tick, 1)
    end

    local knob = inst("Frame", {
        Size = UDim2.new(0, 14, 0, 14), Position = UDim2.new(0, 14, 0, 41),
        BackgroundColor3 = C("text"), BorderSizePixel = 0, ZIndex = 6,
        AnchorPoint = Vector2.new(0.5, 0.5), Active = false,
    }, row)
    corner(knob, 7)
    stroke(knob, "leaf", 2, 0)

    local hit = inst("TextButton", {
        Text = "", AutoButtonColor = false, BackgroundTransparency = 1,
        Size = UDim2.new(1, -8, 0, 44), Position = UDim2.new(0, 4, 0, 8), ZIndex = 8,
    }, row)

    local dec = (step >= 1) and 0 or ((step >= 0.1) and 1 or 2)

    local function show()
        local v = tonumber(target[key]) or minV
        local frac = 0
        if maxV > minV then frac = math.clamp((v - minV) / (maxV - minV), 0, 1) end
        fill.Size = UDim2.new(frac, 0, 1, 0)
        knob.Position = UDim2.new(frac, 14 - 28 * frac, 0, 41)
        valLabel.Text = string.format("%." .. dec .. "f", v) .. (suffix or "")
    end

    local function setFromX(x)
        local ax = track.AbsolutePosition.X
        local aw = math.max(track.AbsoluteSize.X, 1)
        local frac = math.clamp((x - ax) / aw, 0, 1)
        local raw = minV + (maxV - minV) * frac
        local v = minV + math.floor((raw - minV) / step + 0.5) * step
        v = math.clamp(v, minV, maxV)
        if step >= 1 then v = math.floor(v + 0.5) else v = math.floor(v * 1000 + 0.5) / 1000 end
        target[key] = v
        show()
        if onChange then onChange(v) end
    end

    hit.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragFn = setFromX
            setFromX(input.Position.X)
            pcall(function()
                TweenService:Create(knob, TweenInfo.new(0.1), { Size = UDim2.new(0, 18, 0, 18) }):Play()
            end)
        end
    end)
    hit.MouseEnter:Connect(function()
        pcall(function()
            TweenService:Create(knob, TweenInfo.new(0.1), { Size = UDim2.new(0, 16, 0, 16) }):Play()
        end)
    end)
    hit.MouseLeave:Connect(function()
        pcall(function()
            TweenService:Create(knob, TweenInfo.new(0.1), { Size = UDim2.new(0, 14, 0, 14) }):Play()
        end)
    end)
    addRefresher(show)
    return row
end

local function addColorPreview(parent, colorTable)
    local row = addRow(parent, 36)
    rowLabel(row, "Preview", UDim2.new(0, 14, 0, 0), UDim2.new(0.4, 0, 1, 0), nil, "muted")
    local sw = inst("Frame", {
        Size = UDim2.new(0, 180, 0, 16), Position = UDim2.new(1, -194, 0.5, -8),
        BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ZIndex = 4, Active = false,
    }, row)
    corner(sw, 8)
    stroke(sw, "line", 1, 0.2)
    addRefresher(function()
        local r = math.clamp(tonumber(colorTable[1]) or 255, 0, 255)
        local g = math.clamp(tonumber(colorTable[2]) or 255, 0, 255)
        local b = math.clamp(tonumber(colorTable[3]) or 255, 0, 255)
        sw.BackgroundColor3 = Color3.fromRGB(r, g, b)
    end)
    return row
end

local function addDropdown(parent, label, target, key, options, onChange)
    local row = addRow(parent, 40)
    rowLabel(row, label, UDim2.new(0, 14, 0, 0), UDim2.new(1, -200, 1, 0))

    local btn = inst("TextButton", {
        Text = "", AutoButtonColor = false, BackgroundColor3 = C("panel2"), BackgroundTransparency = 0.1,
        Size = UDim2.new(0, 168, 0, 28), Position = UDim2.new(1, -180, 0.5, -14), ZIndex = 4,
    }, row)
    corner(btn, 8)
    local btnStroke = stroke(btn, "line", 1, 0.35)
    local text = inst("TextLabel", {
        Text = "", Font = Enum.Font.Gotham, TextSize = 13, TextColor3 = C("text"), BackgroundTransparency = 1,
        Position = UDim2.new(0, 10, 0, 0), Size = UDim2.new(1, -34, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 5,
    }, btn)
    -- chevron drawn from two small bars (no font glyph needed, always renders)
    local chL = inst("Frame", {
        Size = UDim2.new(0, 7, 0, 2), Position = UDim2.new(1, -22, 0.5, -2), AnchorPoint = Vector2.new(0.5, 0.5),
        BackgroundColor3 = C("gold"), BorderSizePixel = 0, Rotation = 45, ZIndex = 5, Active = false,
    }, btn)
    corner(chL, 1)
    local chR = inst("Frame", {
        Size = UDim2.new(0, 7, 0, 2), Position = UDim2.new(1, -16, 0.5, -2), AnchorPoint = Vector2.new(0.5, 0.5),
        BackgroundColor3 = C("gold"), BorderSizePixel = 0, Rotation = -45, ZIndex = 5, Active = false,
    }, btn)
    corner(chR, 1)

    local function show()
        local v = target[key]
        text.Text = (v ~= nil) and tostring(v) or "-"
    end

    btn.Activated:Connect(function()
        -- Instance values are not allowed in Roblox attributes, so track the
        -- owning button in a local instead of SetAttribute("owner", btn).
        local wasOpen = popup ~= nil and popupOwner == btn
        closePopup()
        if wasOpen then return end

        local ph = #options * 27 + 12
        local pw = 168
        local rel = btn.AbsolutePosition - main.AbsolutePosition
        local px = math.clamp(rel.X, 8, math.max(8, W - pw - 8))
        local py = math.clamp(rel.Y + btn.AbsoluteSize.Y + 4, 8, math.max(8, H - ph - 8))
        local p = inst("Frame", {
            Size = UDim2.fromOffset(pw, ph), Position = UDim2.fromOffset(px, py),
            BackgroundColor3 = C("panel2"), BorderSizePixel = 0, ZIndex = 92, Active = false,
        }, main)
        popup = p
        popupOwner = btn
        corner(p, 10)
        stroke(p, "gold", 1, 0.3)
        inst("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, p)
        inst("UIPadding", { PaddingTop = UDim.new(0, 5), PaddingBottom = UDim.new(0, 5), PaddingLeft = UDim.new(0, 5), PaddingRight = UDim.new(0, 5) }, p)

        for oi, opt in ipairs(options) do
            local selected = (opt == target[key])
            local ob = inst("TextButton", {
                Text = opt, AutoButtonColor = false, Font = selected and Enum.Font.GothamBold or Enum.Font.Gotham,
                TextSize = 13, TextColor3 = C(selected and "gold" or "text"),
                BackgroundColor3 = C(selected and "panel3" or "panel"), BackgroundTransparency = selected and 0 or 0.3,
                Size = UDim2.new(1, 0, 0, 25), LayoutOrder = oi, ZIndex = 93,
                TextXAlignment = Enum.TextXAlignment.Left,
            }, p)
            corner(ob, 6)
            inst("UIPadding", { PaddingLeft = UDim.new(0, 12) }, ob)
            local mark = inst("Frame", {
                Size = UDim2.new(0, 5, 0, 5), Position = UDim2.new(1, -14, 0.5, -2.5),
                BackgroundColor3 = C("gold"), BorderSizePixel = 0, ZIndex = 94,
                Visible = selected, Active = false, Rotation = 45,
            }, ob)
            corner(mark, 1)
            ob.MouseEnter:Connect(function()
                if not selected then ob.BackgroundColor3 = T.panel3; ob.BackgroundTransparency = 0.1 end
            end)
            ob.MouseLeave:Connect(function()
                if not selected then ob.BackgroundColor3 = T.panel; ob.BackgroundTransparency = 0.3 end
            end)
            ob.Activated:Connect(function()
                target[key] = opt
                closePopup()
                show()
                CC.uiDirty = true
                if onChange then onChange(opt) end
            end)
        end
    end)

    btn.MouseEnter:Connect(function()
        btn.BackgroundColor3 = T.panel3
        btnStroke.Color = T.gold
        btnStroke.Transparency = 0.15
    end)
    btn.MouseLeave:Connect(function()
        btn.BackgroundColor3 = T.panel2
        btnStroke.Color = T.line
        btnStroke.Transparency = 0.35
    end)
    addRefresher(show)
    return row
end

local function addKeybind(parent, label, sectionName)
    local row = addRow(parent, 40)
    rowLabel(row, label, UDim2.new(0, 14, 0, 0), UDim2.new(1, -200, 1, 0))

    local btn = inst("TextButton", {
        Text = "", AutoButtonColor = false, BackgroundColor3 = C("panel2"), BackgroundTransparency = 0.1,
        Size = UDim2.new(0, 168, 0, 28), Position = UDim2.new(1, -180, 0.5, -14), ZIndex = 4,
    }, row)
    corner(btn, 8)
    local btnStroke = stroke(btn, "line", 1, 0.35)
    local lbl = inst("TextLabel", {
        Text = "", Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = C("gold"),
        BackgroundTransparency = 1, Position = UDim2.new(0, 8, 0, 0), Size = UDim2.new(1, -16, 1, 0), ZIndex = 5,
    }, btn)

    local function show()
        local k = Config[sectionName].Key
        if CC.listening == sectionName then
            lbl.Text = "Press a key..."
            lbl.TextColor3 = T.redHi
            btnStroke.Color = T.redHi
            btnStroke.Transparency = 0.1
        elseif k == nil or k.Type == "None" then
            lbl.Text = "None (click to bind)"
            lbl.TextColor3 = T.muted
            btnStroke.Color = T.line
            btnStroke.Transparency = 0.35
        else
            lbl.Text = (k.Type == "Key" and "Key: " or "Mouse: ") .. tostring(k.Name)
            lbl.TextColor3 = T.gold
            btnStroke.Color = T.gold
            btnStroke.Transparency = 0.35
        end
    end

    btn.Activated:Connect(function()
        if CC.listening == sectionName then
            CC.listening = nil
        else
            CC.listening = sectionName
        end
        CC.refreshUI()
    end)
    btn.MouseEnter:Connect(function() btn.BackgroundColor3 = T.panel3 end)
    btn.MouseLeave:Connect(function() btn.BackgroundColor3 = T.panel2 end)
    addRefresher(show)
    return row
end

local function buttonTextRole(role)
    if role == "gold" or role == "leaf" or role == "leafHi" or role == "red" or role == "redHi" then return "bg0" end
    return "text"
end

local function addButton(parent, label, role, cb, height)
    local row = addRow(parent, height or 46)
    local btn = inst("TextButton", {
        Text = label, AutoButtonColor = false, Font = Enum.Font.GothamBold, TextSize = 13,
        TextColor3 = C(buttonTextRole(role)), BackgroundColor3 = C(role), BackgroundTransparency = 0,
        Size = UDim2.new(1, -24, 0, 30), Position = UDim2.new(0, 12, 0.5, -15), ZIndex = 4,
    }, row)
    corner(btn, 9)
    local btnStroke = stroke(btn, "line", 1, 0.45)
    btn.Activated:Connect(function() cb(btn) end)
    btn.MouseEnter:Connect(function()
        if role == "panel2" then
            btn.BackgroundColor3 = T.panel3
            btnStroke.Color = T.gold
        else
            btn.BackgroundColor3 = T[role]
            btnStroke.Color = T.text
        end
        btn.BackgroundTransparency = 0.1
        btnStroke.Transparency = 0.1
    end)
    btn.MouseLeave:Connect(function()
        btn.BackgroundColor3 = T[role]
        btnStroke.Color = T.line
        btn.BackgroundTransparency = 0
        btnStroke.Transparency = 0.45
    end)
    return btn, row
end

local function addInputRow(parent, placeholder, btnLabel, role, cb)
    local row = addRow(parent, 48)
    local box = inst("TextBox", {
        Text = "", PlaceholderText = placeholder, PlaceholderColor3 = C("muted"),
        Font = Enum.Font.Gotham, TextSize = 13, TextColor3 = C("text"),
        BackgroundColor3 = C("dark"), ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left,
        Size = UDim2.new(1, -132, 0, 30), Position = UDim2.new(0, 12, 0.5, -15), ZIndex = 4,
    }, row)
    corner(box, 8)
    local boxStroke = stroke(box, "line", 1, 0.4)
    inst("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }, box)
    pcall(function()
        box.Focused:Connect(function() boxStroke.Color = T.gold; boxStroke.Transparency = 0.05 end)
        box.FocusLost:Connect(function() boxStroke.Color = T.line; boxStroke.Transparency = 0.4 end)
    end)

    local btn = inst("TextButton", {
        Text = btnLabel, AutoButtonColor = false, Font = Enum.Font.GothamBold, TextSize = 12,
        TextColor3 = C(buttonTextRole(role)), BackgroundColor3 = C(role),
        Size = UDim2.new(0, 100, 0, 30), Position = UDim2.new(1, -112, 0.5, -15), ZIndex = 4,
    }, row)
    corner(btn, 8)
    local btnStroke = stroke(btn, "line", 1, 0.45)
    btn.MouseEnter:Connect(function()
        if role == "panel2" then
            btn.BackgroundColor3 = T.panel3
        else
            btn.BackgroundColor3 = T[role]
            btn.BackgroundTransparency = 0.12
        end
        btnStroke.Color = T.gold
    end)
    btn.MouseLeave:Connect(function()
        btn.BackgroundColor3 = T[role]
        btn.BackgroundTransparency = 0
        btnStroke.Color = T.line
    end)
    btn.Activated:Connect(function() cb(box, btn) end)
    return box, btn
end

-- ============================================================
-- TAB VISUAL STATE
-- ============================================================
applyTabs = function()
    -- Category activity for the live sidebar badges.
    local ex = Config.Exploits
    local activeCat = {
        Config.Aim.Enabled == true,
        Config.Silent.Enabled == true,
        Config.ESP.Enabled == true,
        ex.NoRecoil == true or ex.NoSpread == true or ex.Magic == true or ex.Spin == true,
        Config.Misc.FPSBoost == true or Config.Misc.Potato == true or Config.Misc.Fullbright == true,
        false,
    }
    local activeTotal = 0
    if Config.Aim.Enabled then activeTotal = activeTotal + 1 end
    if Config.Silent.Enabled then activeTotal = activeTotal + 1 end
    if Config.ESP.Enabled then activeTotal = activeTotal + 1 end
    if ex.NoRecoil then activeTotal = activeTotal + 1 end
    if ex.NoSpread then activeTotal = activeTotal + 1 end
    if ex.Magic then activeTotal = activeTotal + 1 end
    if ex.Spin then activeTotal = activeTotal + 1 end
    if Config.Misc.FPSBoost then activeTotal = activeTotal + 1 end
    if Config.Misc.Potato then activeTotal = activeTotal + 1 end
    if Config.Misc.Fullbright then activeTotal = activeTotal + 1 end

    for i, tb in ipairs(tabButtons) do
        local on = (activeTab == i)
        tb.btn.BackgroundColor3 = T.panel2
        tb.btn.BackgroundTransparency = on and 0 or 0.45
        tb.grad.Enabled = on
        tb.stroke.Color = on and T.gold or T.line
        tb.stroke.Transparency = on and 0.05 or 0.75
        tb.lbl.Font = on and Enum.Font.GothamBold or Enum.Font.Gotham
        tb.lbl.TextColor3 = on and T.bg0 or T.muted
        tb.chip.BackgroundColor3 = on and T.bg0 or T.panel3
        tb.chipLbl.TextColor3 = on and T.gold or T.muted
        tb.ind.Visible = on
        tb.ind.BackgroundColor3 = T.bg0
        if tb.liveDot then
            tb.liveDot.Visible = activeCat[i] == true
            tb.liveDot.BackgroundColor3 = on and T.bg0 or T.leafHi
        end
    end

    if summaryDot and summaryCount and summarySub then
        summaryCount.Text = tostring(activeTotal) .. "/10"
        local countCol = activeTotal > 0 and T.gold or T.leafHi
        summaryCount.TextColor3 = countCol
        summaryDot.BackgroundColor3 = countCol
        if summaryFill then
            summaryFill.Size = UDim2.new(math.clamp(activeTotal / 10, 0, 1), 0, 1, 0)
            summaryFill.Visible = activeTotal > 0
        end
        local hookArmed = false
        if type(CC.rewriteWanted) == "function" then
            local okW, res = pcall(CC.rewriteWanted)
            hookArmed = okW and res == true
        end
        summarySub.Text = hookArmed and "REMOTE HOOK: ARMED" or "REMOTE HOOK: OFF"
        summarySub.TextColor3 = hookArmed and T.gold or T.muted
    end
end

selectTab = function(idx)
    if activeTab == idx then return end
    activeTab = idx
    for i, p in ipairs(tabPages) do p.Visible = (i == idx) end
    applyTabs()
    closePopup()
    local pg = tabPages[idx]
    if pg then pcall(function() pg.CanvasPosition = Vector2.new(0, 0) end) end
end

addRefresher(applyTabs)
CC.selectTab = selectTab

--[[
    EXYR v2.4 - Part 3b/5
    Tab contents (Aimbot, Silent Aim, ESP, Exploits, Misc + theme picker),
    config backend (EXYR/configs, share codes), UI render loop.
]]

local PARTS = { "Head", "HumanoidRootPart", "UpperTorso", "LowerTorso", "Torso" }

-- ============================================================
-- AIMBOT TAB
-- ============================================================
do
    local p = tabPages[1]
    addPageHeader(p, "AIMBOT", "Camera-only aim assist - never touches remotes or movement.")
    addSection(p, "AIMBOT")
    addToggle(p, "Enable Aimbot", Config.Aim, "Enabled")
    addKeybind(p, "Toggle Keybind", "Aim")
    addDropdown(p, "Target Part", Config.Aim, "Part", PARTS)
    addSlider(p, "FOV Radius", Config.Aim, "FOV", 20, 600, 1, " px")
    addToggle(p, "Rotate FOV", Config.Aim, "RotateFOV")
    addSlider(p, "FOV Rotation Speed", Config.Aim, "RotateSpeed", 10, 360, 1, " deg/s")
    addSection(p, "FOV COLOR")
    addSlider(p, "Red", Config.Aim.Color, 1, 0, 255, 1)
    addSlider(p, "Green", Config.Aim.Color, 2, 0, 255, 1)
    addSlider(p, "Blue", Config.Aim.Color, 3, 0, 255, 1)
    addColorPreview(p, Config.Aim.Color)
    addSection(p, "TARGETING")
    addSlider(p, "Smoothness", Config.Aim, "Smooth", 0, 100, 1, " %")
    addSlider(p, "Max Distance", Config.Aim, "MaxDist", 50, 2000, 10, " studs")
    addToggle(p, "Visible Check", Config.Aim, "Visible")
    addToggle(p, "Team Check", Config.Aim, "Team")
end

-- ============================================================
-- SILENT AIM TAB
-- ============================================================
do
    local p = tabPages[2]
    addPageHeader(p, "SILENT AIM", "Redirects shots on the server while the real trigger is held.")
    addSection(p, "SILENT AIM")
    addToggle(p, "Enable Silent Aim", Config.Silent, "Enabled")
    addKeybind(p, "Toggle Keybind", "Silent")
    addDropdown(p, "Target Part", Config.Silent, "Part", PARTS)
    addSlider(p, "FOV Radius", Config.Silent, "FOV", 20, 600, 1, " px")
    addToggle(p, "Rotate FOV", Config.Silent, "RotateFOV")
    addSlider(p, "FOV Rotation Speed", Config.Silent, "RotateSpeed", 10, 360, 1, " deg/s")
    addSection(p, "FOV COLOR")
    addSlider(p, "Red", Config.Silent.Color, 1, 0, 255, 1)
    addSlider(p, "Green", Config.Silent.Color, 2, 0, 255, 1)
    addSlider(p, "Blue", Config.Silent.Color, 3, 0, 255, 1)
    addColorPreview(p, Config.Silent.Color)
    addSection(p, "TARGETING")
    addSlider(p, "Max Distance", Config.Silent, "MaxDist", 50, 2000, 10, " studs")
    addToggle(p, "Visible Check", Config.Silent, "Visible")
    addToggle(p, "Team Check", Config.Silent, "Team")
end

-- ============================================================
-- ESP TAB
-- ============================================================
do
    local p = tabPages[3]
    addPageHeader(p, "ESP", "Clean player overlays rendered on your screen only.")
    addSection(p, "ESP")
    addToggle(p, "Enable ESP", Config.ESP, "Enabled")
    addToggle(p, "Box", Config.ESP, "Box")
    addToggle(p, "Skeleton (R6 / R15)", Config.ESP, "Skeleton")
    addToggle(p, "Name", Config.ESP, "Name")
    addToggle(p, "Health Bar", Config.ESP, "Health")
    addToggle(p, "Distance", Config.ESP, "Distance")
    addToggle(p, "Tracer", Config.ESP, "Tracer")
    addToggle(p, "Team Color", Config.ESP, "TeamColor")
    addToggle(p, "Head Dot", Config.ESP, "HeadDot")
    addSlider(p, "Max Distance", Config.ESP, "MaxDist", 50, 3000, 25, " studs")
    addSection(p, "ESP COLOR")
    addSlider(p, "Red", Config.ESP.Color, 1, 0, 255, 1)
    addSlider(p, "Green", Config.ESP.Color, 2, 0, 255, 1)
    addSlider(p, "Blue", Config.ESP.Color, 3, 0, 255, 1)
    addColorPreview(p, Config.ESP.Color)
end

-- ============================================================
-- EXPLOITS TAB
-- ============================================================
do
    local p = tabPages[4]
    addPageHeader(p, "EXPLOITS", "Recoil, spread, magic bullet and spinbot - hook stays lazy.")
    addSection(p, "EXPLOITS")
    addToggle(p, "No Recoil", Config.Exploits, "NoRecoil")
    addToggle(p, "No Spread", Config.Exploits, "NoSpread")
    addToggle(p, "Magic Bullet (through walls)", Config.Exploits, "Magic")
    addSection(p, "SPINBOT")
    addToggle(p, "Enable Spinbot", Config.Exploits, "Spin")
    addSlider(p, "Spin Speed", Config.Exploits, "SpinSpeed", 30, 720, 10, " deg/s")
    addDropdown(p, "Spin Direction", Config.Exploits, "SpinDir", { "Right", "Left" })
end

-- ============================================================
-- MISC TAB
-- ============================================================
local miscLabels = {}
local diagLabels = {}
do
    local p = tabPages[5]
    addPageHeader(p, "MISC", "Performance, lighting, info readouts and the theme picker.")
    addSection(p, "MISC")
    local function gfxOnChange()
        if CC.refreshGraphics then CC.refreshGraphics() end
    end
    addToggle(p, "FPS Counter", Config.Misc, "FPS")
    addToggle(p, "Info Panel", Config.Misc, "ShowInfo")
    addToggle(p, "FPS Boost", Config.Misc, "FPSBoost", gfxOnChange)
    addToggle(p, "Potato Graphics", Config.Misc, "Potato", gfxOnChange)
    addToggle(p, "Fullbright", Config.Misc, "Fullbright", gfxOnChange)

    addSection(p, "INFO")
    local infoRows = {}
    local keys = {
        { "fps", "FPS" }, { "ping", "Ping" }, { "time", "Time" },
        { "player", "Player" }, { "place", "Place ID" }, { "job", "Job ID" },
    }
    for _, kv in ipairs(keys) do
        local row = addRow(p, 30)
        rowLabel(row, kv[2], UDim2.new(0, 12, 0, 0), UDim2.new(0.4, 0, 1, 0))
        miscLabels[kv[1]] = inst("TextLabel", {
            Text = "-", Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = C("gold"),
            BackgroundTransparency = 1, TextXAlignment = Enum.TextXAlignment.Right,
            Position = UDim2.new(0.4, 12, 0, 0), Size = UDim2.new(0.6, -24, 1, 0), ZIndex = 3,
        }, row)
        infoRows[kv[1]] = row
    end
    addRefresher(function()
        infoRows.fps.Visible = Config.Misc.FPS and true or false
        for _, k in ipairs({ "ping", "time", "player", "place", "job" }) do
            infoRows[k].Visible = Config.Misc.ShowInfo and true or false
        end
    end)

    -- Live diagnostics: live state of the camera aimbot, ESP renderer, remote
    -- hook and rewrite counters. Makes failures visible without an executor
    -- console ("why is ESP/aim not showing anything?").
    addSection(p, "LIVE DIAGNOSTICS")
    local diagKeys = {
        { "backend", "Render Backend" },
        { "hook", "Remote Hook" },
        { "aim", "Aimbot Status" },
        { "esp", "ESP Targets" },
        { "boxes", "ESP Boxes" },
        { "rewrites", "Shot Rewrites" },
        { "camera", "Camera Binding" },
    }
    for _, kv in ipairs(diagKeys) do
        local row = addRow(p, 28)
        rowLabel(row, kv[2], UDim2.new(0, 12, 0, 0), UDim2.new(0.4, 0, 1, 0), nil, "muted")
        diagLabels[kv[1]] = inst("TextLabel", {
            Text = "-", Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = C("gold"),
            BackgroundTransparency = 1, TextXAlignment = Enum.TextXAlignment.Right,
            Position = UDim2.new(0.4, 12, 0, 0), Size = UDim2.new(0.6, -24, 1, 0), ZIndex = 3,
        }, row)
    end

    addSection(p, "THEME")
    do
        rowIndex = rowIndex + 1
        local row = inst("Frame", {
            Size = UDim2.new(1, 0, 0, 46), BackgroundColor3 = C("panel"), BackgroundTransparency = 0.1,
            LayoutOrder = rowIndex, BorderSizePixel = 0, ZIndex = 2, Active = false,
        }, p)
        corner(row, 10)
        stroke(row, "line", 1, 0.72)

        local order = { "Gray", "Blue", "Red", "Green" }
        local themeButtons = {}
        for i, name in ipairs(order) do
            local sw = THEMES[name]
            local b = inst("TextButton", {
                Text = "", AutoButtonColor = false, BackgroundColor3 = C("panel2"), BackgroundTransparency = 0.05,
                Size = UDim2.new(0.25, -9, 0, 30), Position = UDim2.new((i - 1) * 0.25, 6, 0.5, -15), ZIndex = 4,
            }, row)
            corner(b, 8)
            local st = stroke(b, "line", 1, 0.4)
            local dot = inst("Frame", {
                Size = UDim2.new(0, 12, 0, 12), Position = UDim2.new(0, 9, 0.5, -6),
                BackgroundColor3 = sw.leaf, BorderSizePixel = 0, ZIndex = 5,
            }, b)
            corner(dot, 6)
            local lbl = inst("TextLabel", {
                Text = name, Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = C("text"),
                BackgroundTransparency = 1, Position = UDim2.new(0, 27, 0, 0), Size = UDim2.new(1, -31, 1, 0),
                TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 5,
            }, b)
            b.Activated:Connect(function()
                CC.applyTheme(name)
            end)
            themeButtons[i] = { btn = b, st = st, lbl = lbl, name = name }
        end

        addRefresher(function()
            for _, tb in ipairs(themeButtons) do
                local on = (Config.Misc.Theme == tb.name)
                tb.btn.BackgroundColor3 = on and T.panel3 or T.panel2
                tb.btn.BackgroundTransparency = on and 0 or 0.05
                tb.st.Color = on and T.gold or T.line
                tb.st.Transparency = on and 0 or 0.4
                tb.lbl.TextColor3 = on and T.gold or T.text
            end
        end)
    end

    addToggle(p, "Force GUI 2D Rendering", Config.Misc, "ForceGuiDraw", function(on)
        CC.resetDrawingMode(on == true)
    end)

    addSection(p, "DANGER ZONE")
    addButton(p, "HIDE UI  (RIGHT SHIFT reopens)", "panel2", function()
        closePopup()
        gui.Enabled = false
    end)
    addButton(p, "UNLOAD SCRIPT", "red", function()
        CC.unload()
    end)
end

-- ============================================================
-- CONFIG BACKEND (EXYR/configs)
-- ============================================================
local fs = {}
pcall(function() fs.write = writefile end)
pcall(function() fs.read = readfile end)
pcall(function() fs.list = listfiles end)
pcall(function() fs.del = delfile end)
pcall(function() fs.folder = makefolder end)

local CFG_DIR = "EXYR/configs"
if fs.folder then
    pcall(fs.folder, "EXYR")
    pcall(fs.folder, CFG_DIR)
end
local memStore = {}

local function sanitizeName(raw)
    local name = tostring(raw or "")
    name = name:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[^%w_%- ]", "")
    return name:sub(1, 24)
end

local function cfgPath(name)
    return CFG_DIR .. "/" .. name .. ".json"
end

local function saveConfig(rawName)
    local name = sanitizeName(rawName)
    if name == "" then return false end
    local okEnc, json = pcall(function() return HttpService:JSONEncode(Config) end)
    if not okEnc or type(json) ~= "string" then return false end
    memStore[name] = json
    if fs.write then
        pcall(fs.write, cfgPath(name), json)
    end
    return true
end

local function readConfig(name)
    name = sanitizeName(name)
    if name == "" then return nil end
    if fs.read then
        local ok, data = pcall(fs.read, cfgPath(name))
        if ok and type(data) == "string" and #data > 0 then return data end
    end
    return memStore[name]
end

local function deleteConfig(name)
    name = sanitizeName(name)
    if name == "" then return end
    if fs.del then pcall(fs.del, cfgPath(name)) end
    memStore[name] = nil
end

local function listConfigs()
    local names, seen = {}, {}
    if fs.list then
        local ok, files = pcall(fs.list, CFG_DIR)
        if ok and type(files) == "table" then
            for _, path in ipairs(files) do
                local base = tostring(path):match("([^/\\]+)%.json$")
                if base and not seen[base] then
                    seen[base] = true
                    names[#names + 1] = base
                end
            end
        end
    end
    for name in pairs(memStore) do
        if not seen[name] then
            seen[name] = true
            names[#names + 1] = name
        end
    end
    table.sort(names)
    return names
end

-- ============================================================
-- CONFIG VALIDATION / LOAD
-- ============================================================
local VALID_PARTS = { Head = true, HumanoidRootPart = true, UpperTorso = true, LowerTorso = true, Torso = true }
local VALID_THEMES = { Gray = true, Blue = true, Red = true, Green = true }
local VALID_SPIN_DIR = { Right = true, Left = true }
local VALID_MOUSE = { MouseButton1 = true, MouseButton2 = true, MouseButton3 = true }

local function isFinite(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function copyBool(dst, src, key)
    if type(src[key]) == "boolean" then dst[key] = src[key] end
end

local function copyNum(dst, src, key, lo, hi)
    local v = src[key]
    if isFinite(v) then
        dst[key] = math.clamp(v, lo, hi)
    end
end

local function copyEnum(dst, src, key, allowed)
    local v = src[key]
    if type(v) == "string" and allowed[v] then dst[key] = v end
end

local function copyColor(dst, src, key)
    local v = src[key]
    if type(v) ~= "table" then return end
    for i = 1, 3 do
        if isFinite(v[i]) then
            dst[key][i] = math.clamp(math.floor(v[i] + 0.5), 0, 255)
        end
    end
end

local function copyKey(dst, src)
    local k = src.Key
    if type(k) ~= "table" then return end
    local t, nm = k.Type, k.Name
    if t == "None" then
        dst.Key.Type, dst.Key.Name = "None", ""
    elseif t == "Key" and type(nm) == "string" and nm ~= "Unknown" and nm ~= "RightShift" and Enum.KeyCode[nm] ~= nil then
        dst.Key.Type, dst.Key.Name = "Key", nm
    elseif t == "Mouse" and type(nm) == "string" and VALID_MOUSE[nm] then
        dst.Key.Type, dst.Key.Name = "Mouse", nm
    end
end

local function applyLoaded(data)
    if type(data) ~= "table" then return false end
    local touched = false

    local a = data.Aim
    if type(a) == "table" then
        local s = Config.Aim
        copyBool(s, a, "Enabled"); copyBool(s, a, "RotateFOV"); copyBool(s, a, "Visible"); copyBool(s, a, "Team")
        copyNum(s, a, "FOV", 20, 600); copyNum(s, a, "RotateSpeed", 10, 360)
        copyNum(s, a, "Smooth", 0, 100); copyNum(s, a, "MaxDist", 50, 2000)
        copyEnum(s, a, "Part", VALID_PARTS); copyColor(s, a, "Color"); copyKey(s, a)
        touched = true
    end

    local si = data.Silent
    if type(si) == "table" then
        local s = Config.Silent
        copyBool(s, si, "Enabled"); copyBool(s, si, "RotateFOV"); copyBool(s, si, "Visible"); copyBool(s, si, "Team")
        copyNum(s, si, "FOV", 20, 600); copyNum(s, si, "RotateSpeed", 10, 360); copyNum(s, si, "MaxDist", 50, 2000)
        copyEnum(s, si, "Part", VALID_PARTS); copyColor(s, si, "Color"); copyKey(s, si)
        touched = true
    end

    local e = data.ESP
    if type(e) == "table" then
        local s = Config.ESP
        for _, k in ipairs({ "Enabled", "Box", "Skeleton", "Name", "Health", "Distance", "Tracer", "TeamColor", "HeadDot" }) do
            copyBool(s, e, k)
        end
        copyNum(s, e, "MaxDist", 50, 3000); copyColor(s, e, "Color")
        touched = true
    end

    local x = data.Exploits
    if type(x) == "table" then
        local s = Config.Exploits
        for _, k in ipairs({ "NoRecoil", "NoSpread", "Magic", "Spin" }) do
            copyBool(s, x, k)
        end
        copyNum(s, x, "SpinSpeed", 30, 720); copyEnum(s, x, "SpinDir", VALID_SPIN_DIR)
        touched = true
    end

    local m = data.Misc
    if type(m) == "table" then
        local s = Config.Misc
        for _, k in ipairs({ "FPS", "ShowInfo", "FPSBoost", "Potato", "Fullbright", "ForceGuiDraw" }) do
            copyBool(s, m, k)
        end
        copyEnum(s, m, "Theme", VALID_THEMES)
        touched = true
    end

    if not touched then return false end

    CC.listening = nil
    if CC.refreshHook then pcall(CC.refreshHook) end
    if CC.applyTheme then CC.applyTheme(Config.Misc.Theme) end
    if CC.resetDrawingMode then CC.resetDrawingMode(Config.Misc.ForceGuiDraw == true) end
    if CC.refreshGraphics then CC.refreshGraphics() end
    CC.refreshUI()
    return true
end
CC.applyLoaded = applyLoaded

-- ============================================================
-- CONFIGS TAB
-- ============================================================
do
    local p = tabPages[6]
    addPageHeader(p, "CONFIGS", "Save, load, share and restore your full setup.")
    local statusLabel = nil
    local statusRole = "muted"
    local function setStatus(msg, role)
        statusRole = role or "muted"
        if statusLabel then
            statusLabel.Text = msg
            statusLabel.TextColor3 = T[statusRole]
        end
    end
    addRefresher(function()
        if statusLabel then statusLabel.TextColor3 = T[statusRole] end
    end)

    addSection(p, "SAVE CURRENT CONFIG")
    addInputRow(p, "config name", "Save", "leaf", function(box)
        local name = sanitizeName(box.Text)
        if name == "" then
            setStatus("Enter a config name first.", "redHi")
            return
        end
        if saveConfig(name) then
            setStatus("Saved '" .. name .. "'.", "leafHi")
            if CC._refreshCfgList then CC._refreshCfgList() end
        else
            setStatus("Could not save config.", "redHi")
        end
    end)

    addSection(p, "SAVED CONFIGS")
    rowIndex = rowIndex + 1
    local cfgList = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 30), BackgroundTransparency = 1, LayoutOrder = rowIndex, ZIndex = 2, Active = false,
    }, p)
    inst("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, cfgList)

    local builtTheme = nil
    local refreshCfgList
    refreshCfgList = function()
        builtTheme = Config.Misc.Theme
        for _, c in ipairs(cfgList:GetChildren()) do
            if c:IsA("GuiObject") then c:Destroy() end
        end
        local names = listConfigs()
        local n = #names
        local height = 30
        if n > 0 then height = n * 34 + (n - 1) * 4 end
        cfgList.Size = UDim2.new(1, 0, 0, height)

        if n == 0 then
            local row = inst("Frame", {
                Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = T.panel, BackgroundTransparency = 0.35,
                BorderSizePixel = 0, LayoutOrder = 1, ZIndex = 3,
            }, cfgList)
            corner(row, 8)
            inst("TextLabel", {
                Text = "No configs saved yet", Font = Enum.Font.Gotham, TextSize = 12,
                TextColor3 = T.muted, BackgroundTransparency = 1,
                Position = UDim2.new(0, 10, 0, 0), Size = UDim2.new(1, -16, 1, 0),
                TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 4,
            }, row)
            return
        end

        for i, name in ipairs(names) do
            local row = inst("Frame", {
                Size = UDim2.new(1, 0, 0, 34), BackgroundColor3 = T.panel, BackgroundTransparency = 0.2,
                BorderSizePixel = 0, LayoutOrder = i, ZIndex = 3,
            }, cfgList)
            corner(row, 8)
            inst("TextLabel", {
                Text = name, Font = Enum.Font.Gotham, TextSize = 13, TextColor3 = T.text,
                BackgroundTransparency = 1, TextXAlignment = Enum.TextXAlignment.Left,
                Position = UDim2.new(0, 12, 0, 0), Size = UDim2.new(1, -150, 1, 0), ZIndex = 4,
            }, row)
            local loadBtn = inst("TextButton", {
                Text = "Load", AutoButtonColor = false, Font = Enum.Font.GothamBold, TextSize = 12,
                TextColor3 = T.bg0, BackgroundColor3 = T.leaf,
                Size = UDim2.new(0, 66, 0, 24), Position = UDim2.new(1, -138, 0.5, -12), ZIndex = 4,
            }, row)
            corner(loadBtn, 6)
            loadBtn.Activated:Connect(function()
                local raw = readConfig(name)
                if not raw then
                    setStatus("Could not read '" .. name .. "'.", "redHi")
                    return
                end
                local ok, decoded = pcall(function() return HttpService:JSONDecode(raw) end)
                if ok and applyLoaded(decoded) then
                    setStatus("Loaded '" .. name .. "'.", "leafHi")
                    refreshCfgList()
                else
                    setStatus("Config '" .. name .. "' is invalid.", "redHi")
                end
            end)
            local delBtn = inst("TextButton", {
                Text = "Del", AutoButtonColor = false, Font = Enum.Font.GothamBold, TextSize = 12,
                TextColor3 = T.text, BackgroundColor3 = T.red,
                Size = UDim2.new(0, 54, 0, 24), Position = UDim2.new(1, -66, 0.5, -12), ZIndex = 4,
            }, row)
            corner(delBtn, 6)
            delBtn.Activated:Connect(function()
                deleteConfig(name)
                setStatus("Deleted '" .. name .. "'.", "gold")
                refreshCfgList()
            end)
        end
    end
    CC._refreshCfgList = refreshCfgList
    refreshCfgList()
    addRefresher(function()
        if builtTheme ~= Config.Misc.Theme then refreshCfgList() end
    end)

    addSection(p, "SHARE / EXPORT")
    local shareBox = addInputRow(p, "share code appears here", "Generate", "leaf", function(box)
        local ok, json = pcall(function() return HttpService:JSONEncode(Config) end)
        if ok and type(json) == "string" and #json > 0 then
            box.Text = "EXYR-" .. CC.b64encode(json)
            setStatus("Share code generated.", "leafHi")
        else
            setStatus("Could not generate code.", "redHi")
        end
    end)
    pcall(function() shareBox.TextEditable = false end)
    addButton(p, "COPY SHARE CODE", "panel2", function()
        if shareBox.Text == "" then
            local ok, json = pcall(function() return HttpService:JSONEncode(Config) end)
            if ok and type(json) == "string" then shareBox.Text = "EXYR-" .. CC.b64encode(json) end
        end
        local copied = false
        if shareBox.Text ~= "" then
            copied = pcall(function() setclipboard(shareBox.Text) end)
        end
        if copied then
            setStatus("Share code copied to clipboard.", "leafHi")
        else
            setStatus("Nothing to copy - press Generate first.", "redHi")
        end
    end)

    addSection(p, "IMPORT CODE")
    addInputRow(p, "paste EXYR-... code", "Import", "redHi", function(box)
        local code = tostring(box.Text or ""):gsub("%s+", "")
        local prefix = code:sub(1, 5)
        if prefix == "EXYR-" or prefix == "XMAS-" then
            code = code:sub(6)
        end
        if #code == 0 then
            setStatus("Paste a share code first.", "redHi")
            return
        end
        local okDec, json = pcall(CC.b64decode, code)
        if okDec and type(json) == "string" and #json > 0 then
            local ok, data = pcall(function() return HttpService:JSONDecode(json) end)
            if ok and applyLoaded(data) then
                setStatus("Config imported.", "leafHi")
                return
            end
        end
        setStatus("Invalid code.", "redHi")
    end)

    addSection(p, "RESET")
    addButton(p, "RESET DEFAULTS", "panel2", function()
        closePopup()
        if CC.defaults and applyLoaded(CC.defaults) then
            setStatus("Settings reset to defaults.", "gold")
        else
            setStatus("Reset failed.", "redHi")
        end
    end)

    local srow = addRow(p, 30)
    statusLabel = inst("TextLabel", {
        Text = "Ready.", Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = T.muted,
        BackgroundTransparency = 1, Position = UDim2.new(0, 12, 0, 0), Size = UDim2.new(1, -24, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 3,
    }, srow)
end

-- ============================================================
-- UI RENDER LOOP (menu key, snow, stats labels)
-- ============================================================
selectTab(1)

do
    local snowT, statT = 0, 0

    table.insert(CC.conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
        if CC.unloaded or CC.listening or not CC.splashDone then return end
        if gameProcessed then return end
        if input.KeyCode ~= Enum.KeyCode.RightShift then return end
        local focused = nil
        pcall(function() focused = UserInputService:GetFocusedTextBox() end)
        if focused ~= nil then return end
        if gui.Enabled then closePopup() end
        gui.Enabled = not gui.Enabled
    end))

    table.insert(CC.conns, RunService.RenderStepped:Connect(function(dt)
        if CC.unloaded then return end
        -- Runs after the game's own RenderStepped handlers so the cursor
        -- stays free while the menu is open even if the game re-locks it.
        if CC.updateMenuMouse then pcall(CC.updateMenuMouse) end
        if not gui.Enabled then return end
        if CC.uiDirty then
            CC.uiDirty = false
            CC.refreshUI()
        end

        if not minimized then
            snowT = snowT + dt
            for _, s in ipairs(snowParts) do
                s.y = s.y + s.spd * dt
                if s.y > H + 6 then
                    s.y = -6
                    s.x = math.random(0, W)
                end
                local x = s.x + math.sin(snowT * 1.3 + s.phase) * s.sway
                s.f.Position = UDim2.fromOffset(math.floor(x), math.floor(s.y))
                s.f.BackgroundTransparency = s.baseTr + 0.07 * math.sin(snowT * 2.4 + s.phase)
            end
            if titleGrad then
                titleGrad.Offset = Vector2.new(math.sin(snowT * 0.9) * 0.25, 0)
            end
            if mainStroke then
                mainStroke.Transparency = 0.15 + 0.08 * math.sin(snowT * 2)
            end
        end

        statT = statT + dt
        if statT >= 0.25 then
            statT = 0
            local ok, info = pcall(CC.getInfo)
            if ok and type(info) == "table" then
                if miscLabels.fps then miscLabels.fps.Text = tostring(info.fps or 0) end
                if miscLabels.ping then miscLabels.ping.Text = tostring(info.ping or 0) .. " ms" end
                if miscLabels.time then miscLabels.time.Text = tostring(info.time or "-") end
                if miscLabels.player then miscLabels.player.Text = tostring(info.player or "-") end
                if miscLabels.place then miscLabels.place.Text = tostring(info.place or "-") end
                if miscLabels.job then
                    local job = tostring(info.job or "")
                    miscLabels.job.Text = (#job > 0) and job:sub(1, 8) or "-"
                end
                if titleInfo then
                    local hookOn = CC.hookOk == true
                    titleInfo.Text = string.format("HOOK %s   ·   %d FPS   ·   %d MS   ·   %s",
                        hookOn and "ARMED" or "OFF", tonumber(info.fps) or 0, tonumber(info.ping) or 0,
                        tostring(info.time or "--:--:--"))
                    titleInfo.TextColor3 = hookOn and T.gold or T.muted
                end
                pcall(function()
                    if diagLabels.backend then
                        local native = CC.drawMode ~= "gui" and CC.hasNativeDrawing == true
                        diagLabels.backend.Text = native and "NATIVE DRAWING" or "GUI 2D FALLBACK"
                        diagLabels.backend.TextColor3 = native and T.leafHi or T.gold
                    end
                    if diagLabels.hook then
                        local on = CC.hookOk == true
                        local want = false
                        if type(CC.rewriteWanted) == "function" then
                            local okW, res = pcall(CC.rewriteWanted)
                            want = okW and res == true
                        end
                        if on then
                            diagLabels.hook.Text = "ARMED · " .. tostring(CC.hookPath or "hook")
                            diagLabels.hook.TextColor3 = T.leafHi
                        elseif want then
                            diagLabels.hook.Text = "FAILED"
                            diagLabels.hook.TextColor3 = T.redHi
                        else
                            diagLabels.hook.Text = "OFF (lazy)"
                            diagLabels.hook.TextColor3 = T.muted
                        end
                    end
                    if diagLabels.aim then
                        if Config.Aim.Enabled then
                            if CC.aimActive then
                                local lt = CC.lastTargetInfo
                                local part = (lt ~= nil and lt.part ~= nil) and (" · " .. tostring(lt.part)) or ""
                                diagLabels.aim.Text = "LOCKED" .. part
                                diagLabels.aim.TextColor3 = T.leafHi
                            else
                                diagLabels.aim.Text = "NO TARGET"
                                diagLabels.aim.TextColor3 = T.gold
                            end
                        else
                            diagLabels.aim.Text = "OFF"
                            diagLabels.aim.TextColor3 = T.muted
                        end
                    end
                    if diagLabels.esp then
                        local n = tonumber(CC.espPlayers) or 0
                        diagLabels.esp.Text = tostring(n) .. (n == 1 and " player" or " players")
                        diagLabels.esp.TextColor3 = CC.espError and T.redHi or (n > 0 and T.text or T.muted)
                    end
                    if diagLabels.boxes then
                        local b = tonumber(CC.espBoxes) or 0
                        diagLabels.boxes.Text = tostring(b) .. (Config.ESP.Enabled and "" or " (ESP off)")
                        diagLabels.boxes.TextColor3 = b > 0 and T.leafHi or T.muted
                    end
                    if diagLabels.rewrites then
                        diagLabels.rewrites.Text = tostring(CC.silentRewrites or 0) .. " / "
                            .. tostring(CC.silentCalls or 0) .. " calls"
                        diagLabels.rewrites.TextColor3 = (CC.silentRewrites or 0) > 0 and T.leafHi or T.muted
                    end
                    if diagLabels.camera then
                        local bound = CC.camBoundVal == true
                        local txt = bound and ("BOUND · " .. tostring(CC.camPrio or "-")) or "RENDERSTEPPED"
                        if Config.Exploits.NoRecoil then
                            txt = txt .. " · NR " .. tostring(CC.noRecoilFrames or 0)
                        end
                        diagLabels.camera.Text = txt
                        diagLabels.camera.TextColor3 = bound and T.text or T.gold
                    end
                end)
            end
        end
    end))
end

--[[
    EXYR v2.4 - Part 5/5
    Boot splash + guaranteed menu reveal.
    Every splash step is pcall-guarded: if anything fails (CanvasGroup,
    tweens, ...) the splash is removed and the menu is revealed anyway.
    Menu toggle is RIGHT SHIFT (handled in part3b, gated by CC.splashDone).
]]

CC.splashDone = false

do
    local mainScale = nil
    pcall(function()
        mainScale = inst("UIScale", { Scale = 0.9 }, main)
    end)

    local revealed = false
    local function reveal()
        if revealed then return end
        revealed = true
        if CC.unloaded then return end
        pcall(function() main.Visible = true end)
        pcall(function()
            if mainScale ~= nil then
                local t = TweenService:Create(mainScale, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 })
                if t then t:Play() end
            end
        end)
        CC.splashDone = true
    end

    local splash = nil
    local ok, err = pcall(function()
        local sp = inst("CanvasGroup", {
            Name = rndHex(8), Size = UDim2.new(1, 0, 1, 0), Position = UDim2.new(0, 0, 0, 0),
            BackgroundColor3 = C("bg0"), BackgroundTransparency = 0, GroupTransparency = 0,
            BorderSizePixel = 0, ZIndex = 3000, Active = true,
        }, gui)
        splash = sp
        grad(sp, "bg1", "bg0", 90)

        -- Corner aura blobs (soft light behind the emblem).
        local function aura(x, y, w, h, roleA, roleB, rot, strength)
            local f = inst("Frame", {
                Size = UDim2.fromOffset(w, h), Position = UDim2.new(0.5, x - w / 2, 0.5, y - h / 2),
                BackgroundColor3 = C(roleA), BackgroundTransparency = 0, BorderSizePixel = 0,
                ZIndex = 3001, Rotation = rot or 0, Active = false,
            }, sp)
            corner(f, math.floor(math.min(w, h) * 0.5))
            local g = grad(f, roleA, roleB, rot or 0)
            pcall(function()
                g.Transparency = NumberSequence.new({
                    NumberSequenceKeypoint.new(0, strength or 0.8),
                    NumberSequenceKeypoint.new(0.55, 0.92),
                    NumberSequenceKeypoint.new(1, 1),
                })
            end)
        end
        aura(-230, -190, 460, 340, "leaf", "bg1", 30, 0.8)
        aura(250, 170, 480, 380, "glow", "bg1", -25, 0.86)
        aura(-60, 150, 360, 260, "gold", "bg1", -10, 0.9)

        -- Thin top / bottom accent lines.
        local line = inst("Frame", {
            Size = UDim2.new(0, 420, 0, 2), Position = UDim2.new(0.5, -210, 0.5, 142),
            BackgroundColor3 = C("gold"), BackgroundTransparency = 0.8, BorderSizePixel = 0, ZIndex = 3001,
        }, sp)
        grad3(line, "red", "gold", "leafHi", 0)
        local topLine = inst("Frame", {
            Size = UDim2.new(0, 340, 0, 1), Position = UDim2.new(0.5, -170, 0, 0),
            BackgroundColor3 = C("leafHi"), BackgroundTransparency = 0.45, BorderSizePixel = 0, ZIndex = 3001,
        }, sp)
        local tlg = grad(topLine, "bg0", "leafHi", 0)
        pcall(function()
            tlg.Transparency = NumberSequence.new({
                NumberSequenceKeypoint.new(0, 1),
                NumberSequenceKeypoint.new(0.5, 0.1),
                NumberSequenceKeypoint.new(1, 1),
            })
        end)

        local tag = inst("TextLabel", {
            Text = "M O D U L A R   S U I T E", Font = Enum.Font.GothamBold, TextSize = 10, TextColor3 = C("muted"),
            BackgroundTransparency = 1, Position = UDim2.new(0.5, -180, 0.5, -214),
            Size = UDim2.new(0, 360, 0, 16), TextTransparency = 1, ZIndex = 3002,
        }, sp)
        pcall(function()
            TweenService:Create(tag, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, 0, false, 0.25), {
                TextTransparency = 0.15,
            }):Play()
        end)

        -- Central emblem with an orbiting light ring + static outer halo ring.
        do
            local haloRing = inst("Frame", {
                Size = UDim2.new(0, 112, 0, 112), Position = UDim2.new(0.5, 0, 0.5, -150),
                AnchorPoint = Vector2.new(0.5, 0.5), BackgroundTransparency = 1, ZIndex = 3001, Active = false,
            }, sp)
            local hrs = inst("UIStroke", { Color = C("line"), Thickness = 1, Transparency = 0.7 }, haloRing)
            strokes[#strokes + 1] = { s = hrs, role = "line" }

            local orbit = inst("Frame", {
                Size = UDim2.new(0, 100, 0, 100), Position = UDim2.new(0.5, 0, 0.5, -150),
                AnchorPoint = Vector2.new(0.5, 0.5), BackgroundTransparency = 1, ZIndex = 3003, Active = false,
            }, sp)
            local orbitStroke = inst("UIStroke", { Color = C("leafHi"), Thickness = 1.5, Transparency = 0.45 }, orbit)
            strokes[#strokes + 1] = { s = orbitStroke, role = "leafHi" }
            local oDot = inst("Frame", {
                Size = UDim2.new(0, 7, 0, 7), Position = UDim2.new(0.5, -3.5, 0, -3.5),
                BackgroundColor3 = C("gold"), BorderSizePixel = 0, ZIndex = 3004, Active = false, Rotation = 45,
            }, orbit)
            corner(oDot, 2)
            local oDot2 = inst("Frame", {
                Size = UDim2.new(0, 4, 0, 4), Position = UDim2.new(0.5, -2, 1, -4),
                BackgroundColor3 = C("leafHi"), BorderSizePixel = 0, ZIndex = 3004, Active = false,
            }, orbit)
            corner(oDot2, 2)
            pcall(function()
                TweenService:Create(orbit, TweenInfo.new(2.4, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut, -1), {
                    Rotation = 360,
                }):Play()
            end)

            local emblem = inst("Frame", {
                Size = UDim2.new(0, 64, 0, 64), Position = UDim2.new(0.5, 0, 0.5, -150),
                AnchorPoint = Vector2.new(0.5, 0.5), BackgroundColor3 = C("panel"), BorderSizePixel = 0,
                ZIndex = 3002, Active = false,
            }, sp)
            corner(emblem, 20)
            grad(emblem, "panel3", "dark", 45)
            local es = inst("UIStroke", { Color = C("gold"), Thickness = 1.5, Transparency = 0.35 }, emblem)
            strokes[#strokes + 1] = { s = es, role = "gold" }
            inst("TextLabel", {
                Text = "❄", Font = Enum.Font.GothamBold, TextSize = 34, TextColor3 = C("gold"),
                BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0), ZIndex = 3003,
            }, emblem)
            pcall(function()
                TweenService:Create(emblem, TweenInfo.new(0.6, Enum.EasingStyle.Back, Enum.EasingDirection.Out, 0, false, 0.15), {
                    Size = UDim2.new(0, 78, 0, 78),
                }):Play()
            end)
        end

        local word = inst("Frame", {
            Size = UDim2.new(0, 460, 0, 110), Position = UDim2.new(0.5, -230, 0.5, -96),
            BackgroundTransparency = 1, ZIndex = 3001,
        }, sp)

        local wordText = "EXYR"
        local colW = 104
        local startX = (460 - (#wordText * colW)) / 2
        for i = 1, #wordText do
            local ch = wordText:sub(i, i)
            local lbl = inst("TextLabel", {
                Text = ch, Font = Enum.Font.GothamBlack, TextSize = 92, TextColor3 = C("text"),
                BackgroundTransparency = 1, Size = UDim2.new(0, colW, 0, 110),
                Position = UDim2.new(0, startX + (i - 1) * colW, 0, 46),
                ZIndex = 3002, TextTransparency = 1, Rotation = (i % 2 == 0) and 8 or -8,
            }, word)
            grad(lbl, "gold", "redHi", 0)
            stroke(lbl, "gold", 1.5, 0.55)
            pcall(function()
                TweenService:Create(lbl, TweenInfo.new(0.55, Enum.EasingStyle.Back, Enum.EasingDirection.Out, 0, false, 0.10 * (i - 1)), {
                    Position = UDim2.new(0, startX + (i - 1) * colW, 0, 0),
                    Rotation = 0,
                    TextTransparency = 0,
                }):Play()
            end)
        end

        local sub = inst("TextLabel", {
            Text = "L O A D I N G   ·   v 2 . 4", Font = Enum.Font.GothamBold, TextSize = 13, TextColor3 = C("muted"),
            BackgroundTransparency = 1, Position = UDim2.new(0.5, -180, 0.5, 34),
            Size = UDim2.new(0, 360, 0, 20), TextTransparency = 1, ZIndex = 3001,
        }, sp)
        pcall(function()
            TweenService:Create(sub, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, 0, false, 0.45), {
                TextTransparency = 0,
            }):Play()
        end)

        local barTrack = inst("Frame", {
            Size = UDim2.new(0, 320, 0, 4), Position = UDim2.new(0.5, -160, 0.5, 66),
            BackgroundColor3 = C("track"), BorderSizePixel = 0, ZIndex = 3001,
        }, sp)
        corner(barTrack, 2)
        local barFill = inst("Frame", {
            Size = UDim2.new(0, 0, 1, 0), BackgroundColor3 = C("gold"), BorderSizePixel = 0, ZIndex = 3002,
        }, barTrack)
        corner(barFill, 2)
        grad3(barFill, "red", "gold", "leafHi", 0)
        pcall(function()
            TweenService:Create(barFill, TweenInfo.new(1.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, 0, false, 0.15), {
                Size = UDim2.new(1, 0, 1, 0),
            }):Play()
        end)
        -- Leading spark riding on the progress bar.
        local spark = inst("Frame", {
            Size = UDim2.new(0, 8, 0, 8), Position = UDim2.new(0, -4, 0.5, -4), AnchorPoint = Vector2.new(0.5, 0.5),
            BackgroundColor3 = C("text"), BorderSizePixel = 0, ZIndex = 3003, Active = false, Rotation = 45,
        }, barFill)
        corner(spark, 2)

        -- Feature pills under the progress bar.
        do
            local pills = { "A U T O", "H O O K   L A Z Y", "G L A S S   U I" }
            local pw, gap = 100, 8
            local total = #pills * pw + (#pills - 1) * gap
            for i, txt in ipairs(pills) do
                local pill = inst("Frame", {
                    Size = UDim2.new(0, pw, 0, 20),
                    Position = UDim2.new(0.5, -total / 2 + (i - 1) * (pw + gap), 0.5, 82),
                    BackgroundColor3 = C("panel2"), BackgroundTransparency = 0.25, BorderSizePixel = 0,
                    ZIndex = 3001, Active = false,
                }, sp)
                corner(pill, 10)
                local ps = inst("UIStroke", { Color = C("line"), Thickness = 1, Transparency = 0.4 }, pill)
                strokes[#strokes + 1] = { s = ps, role = "line" }
                inst("TextLabel", {
                    Text = txt, Font = Enum.Font.GothamBold, TextSize = 8, TextColor3 = C("leafHi"),
                    BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0), ZIndex = 3002,
                }, pill)
            end
        end

        local hint = inst("TextLabel", {
            Text = "R I G H T   S H I F T   ·   T O G G L E   M E N U", Font = Enum.Font.GothamBold, TextSize = 9,
            TextColor3 = C("muted"), BackgroundTransparency = 1,
            Position = UDim2.new(0.5, -180, 0.5, 118), Size = UDim2.new(0, 360, 0, 16),
            TextTransparency = 1, ZIndex = 3001,
        }, sp)
        pcall(function()
            TweenService:Create(hint, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, 0, false, 0.85), {
                TextTransparency = 0.2,
            }):Play()
        end)

        pcall(function()
            TweenService:Create(sp, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.In, 0, false, 2.05), {
                GroupTransparency = 1,
            }):Play()
        end)
    end)

    if not ok then
        CC.splashError = tostring(err)
        if splash ~= nil then
            pcall(function() splash.Visible = false end)
            pcall(function() splash:Destroy() end)
            splash = nil
        end
    end

    if splash ~= nil then
        task.delay(2.0, reveal)
        task.delay(2.55, function()
            pcall(function() splash:Destroy() end)
        end)
    else
        -- Splash could not be built: never leave the user on a blank screen.
        task.delay(0.2, reveal)
    end
end
