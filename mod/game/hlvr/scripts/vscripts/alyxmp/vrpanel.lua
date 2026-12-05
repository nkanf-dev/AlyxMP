-- Alyx MP: In-VR World-Space Control Panel (v1.1.0)
--
-- Renders a crisp, HL:A-native floating Panorama card (panorama/layout/alyxmp_panel.vxml_c)
-- using point_clientui_world_text_panel parented to an info_target anchor so it can be placed,
-- rotated, and scaled cleanly in VR without taking off the headset.
--
-- Ergonomic VR open/close triggers (combat-safe, debounced):
--   1. Game Menu button (`player_opened_game_menu`)
--   2. Left-wrist glance (`player_looking_at_wristhud`):
--        - Brief glance shows a compact wrist status strip (never blocks combat)
--        - Press Trigger/Use/A while glancing, OR double-look within 1.8s, OR hold steady
--          wrist gaze for 1.35s (when not firing) to open the full control panel
--   3. Console command `amp_vrpanel [open|close|toggle|front|wrist|up|down|click|page|actions|settings]`
--
-- Navigation & activation:
--   - VR hand pointer raycast (with thin amber env_beam laser) + Trigger / Menu Interact / A-X
--   - Eye / HMD gaze ray-plane intersection + Trigger / Interact OR smooth gaze dwell
--   - Optional thumbstick up/down step + Menu Dismiss to close
--
-- Lua 5.1 / LuaJIT compatible (Source 2 VScript).

local M = {}

local atan2 = math.atan2 or math.atan
local floor = math.floor
local abs = math.abs
local max = math.max
local min = math.min
local sin = math.sin
local cos = math.cos
local rad = math.rad
local deg = math.deg
local exp = math.exp
local sqrt = math.sqrt
local fmt = string.format

M.LAYOUT = "file://{resources}/layout/alyxmp_panel.xml"

-- Calibrated to alyxmp_panel.vcss_c (width=24, height=26, dpi=40 => 960x1040 px, 12 lines/page)
local CFG = {
    PROP_NAME         = "amp_pp",
    BEAM_TEX          = "materials/sprites/laserbeam.vmat",
    BEAM_COLOR        = "240 164 58",
    BEAM_COLOR_HOVER  = "255 210 110",
    BEAM_WIDTH        = "0.35",

    PANEL_W           = 24.0,     -- world inches at scale 1.0 (~61 cm)
    PANEL_H           = 26.0,     -- world inches at scale 1.0 (~66 cm)
    PANEL_DPI         = 40,       -- 960 x 1040 px
    FRONT_DIST        = 44.0,     -- ~1.12 m ahead of eyes (comfortable VR focal plane)
    FRONT_MIN_DIST    = 20.0,     -- wall-avoidance clamp
    FRONT_DROP        = 2.0,      -- slight downward comfort angle (~2.6 deg)
    FRONT_AUTO_CLOSE  = 130.0,    -- auto-close if player walks/teleports >3.3 m away

    WRIST_PANEL_SCALE = 0.62,     -- ~14.9 x 16.1 in when docked beside off-hand wrist
    WRIST_SMOOTH      = 0.06,     -- exponential smoothing time constant (s) for wrist dock

    STRIP_W           = 9.5,      -- compact wrist status strip (~24 cm)
    STRIP_H           = 2.9,      -- (~7.4 cm)
    STRIP_DPI         = 64,
    STRIP_TTL         = 1.65,     -- seconds strip remains after glancing away

    -- Pixel layout calibrated to live Source 2 Panorama rendered Raju 36px metrics (~81.4px actual pitch)
    CANVAS_H          = 1040.0,
    LINE_TOP_PX       = 39.0,
    LINE_H_PX         = 81.4,

    -- Ergonomics / debounce timings (seconds)
    TOGGLE_COOLDOWN   = 0.55,
    DOUBLE_LOOK_MIN   = 0.18,
    DOUBLE_LOOK_MAX   = 1.80,
    WRIST_GAZE_HOLD   = 1.35,
    WRIST_GAZE_DOT    = 0.84,
    WRIST_GAZE_DIST   = 28.0,
    COMBAT_QUIET_S    = 1.50,
    POST_CLICK_DWELL  = 0.85,
    FLASH_DUR         = 0.14,
    STICK_DEADZONE    = 0.68,
    STICK_REPEAT      = 0.22,
    STATUS_TTL        = 2.60,
    RAY_MIN_T         = 2.0,
    RAY_MAX_T         = 160.0,
}

-- Digital action IDs (HL:A CBasePlayer:IsDigitalActionOnForHand)
local ACT = {
    MENU_TOGGLE  = 0,
    MENU_SELECT  = 1,
    MENU_DISMISS = 2,
    USE          = 3,
    GRIP         = 4,
    FACE_AX      = 15,
}

-- Analog action IDs (HL:A CBasePlayer:GetAnalogActionPositionForHand)
local ANALOG = {
    TRIGGER  = 1,
    TP_TURN  = 3,
    CON_TURN = 4,
}

-- Interactive rows (indices 1..14 kept backward-compatible for direct M.Click(idx) callers)
M.ROWS = {
    -- Actions (1..5)
    { id = "resync",     kind = "act",    label = "Resync World",       act = "resync",     close = true,  dwell = 1.80 },
    { id = "save",       kind = "act",    label = "Save Co-op",         act = "save",       close = true,  dwell = 1.25 },
    { id = "unstuck",    kind = "act",    label = "Unstuck",            act = "unstuck",    close = true,  dwell = 1.25 },
    { id = "tphost",     kind = "act",    label = "TP to Host",         act = "tphost",     close = true,  dwell = 1.80 },
    { id = "leave",      kind = "act",    label = "Leave Session",      act = "leave",      close = true,  dwell = 2.00, danger = true },
    -- Toggles (6..12: cfg <key> 0/1)
    { id = "tags",       kind = "toggle", label = "Name Tags",          key = "tags",       defaultOn = true,  dwell = 1.15 },
    { id = "list",       kind = "toggle", label = "Player List",        key = "list",       defaultOn = true,  dwell = 1.15 },
    { id = "feed",       kind = "toggle", label = "Chat Feed",          key = "feed",       defaultOn = true,  dwell = 1.15 },
    { id = "zones",      kind = "toggle", label = "Zone Outlines",      key = "zones",      defaultOn = true,  dwell = 1.15 },
    { id = "vrbody",     kind = "toggle", label = "VR Body",            key = "vrbody",     defaultOn = true,  dwell = 1.15 },
    { id = "vrresin",    kind = "toggle", label = "Shared Resin",       key = "vrresin",    defaultOn = true,  dwell = 1.15 },
    { id = "vrmute",     kind = "toggle", label = "Voice Mute",         key = "vrmute",     defaultOn = false, dwell = 1.15, warnOn = true },
    -- Panel controls (13..14)
    { id = "anchor",     kind = "panel",  label = "Anchor",                                                    dwell = 1.15 },
    { id = "close",      kind = "panel",  label = "Close",                                                     dwell = 1.15 },
    -- Co-op toggles & page switches (15..27)
    { id = "cooprevive", kind = "toggle", label = "Co-op Revive",       key = "cooprevive", defaultOn = true,  dwell = 1.15 },
    { id = "shareammo",  kind = "toggle", label = "Ammo Toss",          key = "shareammo",  defaultOn = true,  dwell = 1.15 },
    { id = "settings",   kind = "page",   label = "Settings >>",        page = 2,                              dwell = 1.00 },
    { id = "back",       kind = "page",   label = "<< Back to Actions", page = 1,                              dwell = 1.00 },
    { id = "coop",       kind = "page",   label = "Co-op & Toss >>",    page = 3,                              dwell = 1.00 },
    { id = "rally",      kind = "act",    label = "Rally Flare",        act = "rally",      close = true,  dwell = 1.15 },
    { id = "gather",     kind = "act",    label = "Gather All",         act = "gather",     close = true,  dwell = 1.60 },
    { id = "tpistol",    kind = "act",    label = "Toss Pistol Clip",   act = "toss_pistol", close = false, dwell = 1.15 },
    { id = "tshotgun",   kind = "act",    label = "Toss Shotgun",       act = "toss_shotgun", close = false, dwell = 1.15 },
    { id = "tsmg",       kind = "act",    label = "Toss SMG Cell",      act = "toss_smg",   close = false, dwell = 1.15 },
    { id = "thealth",    kind = "act",    label = "Toss Health Pen",    act = "toss_health", close = false, dwell = 1.15 },
    { id = "tgrenade",   kind = "act",    label = "Toss Grenade",       act = "toss_grenade", close = false, dwell = 1.15 },
    { id = "back_coop",  kind = "page",   label = "<< Actions",         page = 1,                              dwell = 1.00 },
}

-- Three compact pages so m_messageText stays strictly <= 420 UTF-8 bytes (well under Source 2's 511-byte char[512] cap).
-- Each page has exactly 12 lines: Line 1 Header, Line 2 Section, Lines 3..11 Interactive rows (9), Line 12 Footer.
M.PAGES = {
    [1] = { title = "ACTIONS 1/3",  rows = { 1, 2, 3, 19, 12, 5, 17, 13, 14 } },
    [2] = { title = "SETTINGS 2/3", rows = { 18, 6, 7, 8, 9, 10, 11, 15, 16 } },
    [3] = { title = "CO-OP 3/3",    rows = { 27, 20, 4, 21, 22, 23, 24, 25, 26 } },
}

-- Runtime state kept in a single table (well under Lua 5.1's 200-local limit)
local S = {
    A                 = nil,
    open              = false,
    page              = 1,
    anchorMode        = "front",  -- "front" | "wrist"
    anchor            = nil,
    panel             = nil,
    lastMsg           = nil,
    lastScale         = 1.0,
    center            = nil,
    normal            = nil,
    right             = nil,
    down              = nil,
    pitch             = 0,
    yaw               = 0,
    hover             = nil,
    pointerMode       = "gaze",   -- "hand" | "gaze" | "stick"
    pointerHandId     = nil,
    dwellRow          = nil,
    dwellStart        = 0,
    dwellBlockedUntil = 0,
    flashUntil        = 0,
    flashOn           = false,
    occluded          = false,
    lastWallCheck     = 0,
    lastRender        = 0,
    lastTick          = 0,
    lastToggleAt      = -100,
    repositionPending = false,
    statusText        = nil,
    statusUntil       = 0,

    -- Pointer laser beam
    beam              = nil,

    -- Compact wrist status strip (when panel is closed)
    stripAnchor       = nil,
    stripPanel        = nil,
    stripMsg          = nil,
    stripUntil        = 0,

    -- Wrist look gesture tracking
    wristSeenAt       = -100,
    wristGazeStart    = nil,
    wristLooking      = false,
    wristLookAwayAt   = -100,
    wristArmDouble    = false,

    -- Input edge states per hand (0=left, 1=right)
    prevBtn           = { [0] = {}, [1] = {} },
    nextStickAt       = 0,
    stickEyeFwd       = nil,

    -- Owned game event listener IDs
    listeners         = {},
    eventsBound       = false,
}

---------------------------------------------------------------------------------------------------
-- math & entity utilities

local function nowTime()
    return (Time and Time()) or 0
end

local function validEnt(e)
    return e ~= nil and IsValidEntity ~= nil and IsValidEntity(e)
end

-- Never kill a parented entity directly; detach first.
local function safeKill(e)
    if S.A and S.A.SafeKill then S.A.SafeKill(e); return end
    if not validEnt(e) then return end
    if e.GetMoveParent and e:GetMoveParent() ~= nil and e.SetParent then
        pcall(e.SetParent, e, nil, "")
    end
    pcall(e.Kill, e)
end

local function vecStr(v)
    if S.A and S.A.VecStr then return S.A.VecStr(v) end
    return fmt("%.1f %.1f %.1f", v.x, v.y, v.z)
end

local function dot(a, b)
    return a.x * b.x + a.y * b.y + a.z * b.z
end

local function normalize(v)
    local len = sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
    if len < 1e-6 then return Vector(1, 0, 0) end
    return Vector(v.x / len, v.y / len, v.z / len)
end

-- Exact Source 2 AngleVectors for (pitch, yaw, roll=0)
local function basisFromPY(pitchDeg, yawDeg)
    local p, y = rad(pitchDeg), rad(yawDeg)
    local sp, cp = sin(p), cos(p)
    local sy, cy = sin(y), cos(y)
    local fwd   = Vector(cp * cy, cp * sy, -sp)
    local right = Vector(sy, -cy, 0)
    local up    = Vector(sp * cy, sp * sy, cp)
    return fwd, right, up
end

local function forwardFromAngles(ang)
    if not ang then return Vector(1, 0, 0) end
    local fwd = basisFromPY(ang.x or 0, ang.y or 0)
    return fwd
end

local function pitchYawFromDir(dir)
    local d = normalize(dir)
    local horiz = sqrt(d.x * d.x + d.y * d.y)
    local yaw = deg(atan2(d.y, d.x))
    local pitch = deg(atan2(-d.z, horiz))
    return pitch, yaw
end

local function escapeHtml(s)
    if S.A and S.A.EscHtml then return S.A.EscHtml(s) end
    s = tostring(s or "")
    s = s:gsub("&", "&amp;")
    s = s:gsub("<", "&lt;")
    s = s:gsub(">", "&gt;")
    return s
end

local function clamp(x, lo, hi)
    if x < lo then return lo end
    if x > hi then return hi end
    return x
end

local function playSound(snd, pos)
    if not snd then return end
    if pos and StartSoundEventFromPosition then
        pcall(StartSoundEventFromPosition, snd, pos)
        return
    end
    local p = Entities and Entities:GetLocalPlayer()
    if validEnt(p) then
        if StartSoundEventFromPosition and p.EyePosition then
            pcall(StartSoundEventFromPosition, snd, p:EyePosition())
        elseif EmitSoundOn then
            pcall(EmitSoundOn, snd, p)
        end
    end
end

local function haptic(hand, strength)
    if validEnt(hand) and hand.FireHapticPulse then
        pcall(hand.FireHapticPulse, hand, strength or 0)
    end
end

local function isVRMode(isVRArg)
    if isVRArg ~= nil then return isVRArg == true end
    if S.A and S.A.isVR ~= nil then return S.A.isVR == true end
    if GlobalSys and GlobalSys.CommandLineCheck then
        return not GlobalSys:CommandLineCheck("-novr")
    end
    return true
end

local function getEyePose(p, isVR)
    if isVR and validEnt(p) and p.GetHMDAvatar then
        local hmd = p:GetHMDAvatar()
        if validEnt(hmd) then
            local pos = hmd:GetOrigin()
            local ang = hmd.GetAngles and hmd:GetAngles() or nil
            local fwd = hmd.GetForwardVector and hmd:GetForwardVector() or forwardFromAngles(ang)
            return pos, normalize(fwd), ang, hmd
        end
    end
    if validEnt(p) then
        local pos = p.EyePosition and p:EyePosition() or p:GetOrigin()
        local ang = p.EyeAngles and p:EyeAngles() or (p.GetAngles and p:GetAngles())
        local fwd = forwardFromAngles(ang)
        return pos, normalize(fwd), ang, nil
    end
    return Vector(0, 0, 64), Vector(1, 0, 0), nil, nil
end

local function getVRHand(p, hmd, handId)
    if S.A and S.A.GetVRHandEnt then
        local glove, hand = S.A.GetVRHandEnt(hmd or p, handId)
        if validEnt(hand) or validEnt(glove) then
            return validEnt(glove) and glove or hand, validEnt(hand) and hand or glove
        end
    end
    if not validEnt(hmd) and validEnt(p) and p.GetHMDAvatar then
        hmd = p:GetHMDAvatar()
    end
    if not (validEnt(hmd) and hmd.GetVRHand) then return nil, nil end
    local hand = hmd:GetVRHand(handId)
    if not validEnt(hand) then return nil, nil end
    if hand.GetChildren then
        local kids = hand:GetChildren()
        if kids then
            for i = 1, #kids do
                local c = kids[i]
                if validEnt(c) and c.GetClassname and c:GetClassname() == "hlvr_prop_renderable_glove" then
                    return c, hand
                end
            end
        end
    end
    return hand, hand
end

local function literalHand(hand, handId)
    if validEnt(hand) and hand.GetLiteralHandType then
        local lit = hand:GetLiteralHandType()
        if lit ~= nil then return lit end
    end
    return 1 - handId
end

local function isActionDown(p, hand, handId, actionId)
    if not (validEnt(p) and p.IsDigitalActionOnForHand) then return false end
    local v = p:IsDigitalActionOnForHand(literalHand(hand, handId), actionId)
    return v == true or v == 1
end

local function readEdge(handId, key, down)
    local prev = S.prevBtn[handId]
    local was = prev[key] == true
    prev[key] = down == true
    return down == true and not was
end

local function resetInputEdges()
    S.prevBtn[0] = {}
    S.prevBtn[1] = {}
end

local function handHasAttachment(hand)
    if not (validEnt(hand) and hand.GetHandAttachment) then return false end
    return validEnt(hand:GetHandAttachment())
end

---------------------------------------------------------------------------------------------------
-- pointer beam management

local function clearBeam()
    local b = S.beam
    if not b then return end
    if validEnt(b.beam) and DoEntFireByInstanceHandle then
        pcall(DoEntFireByInstanceHandle, b.beam, "TurnOff", "", 0, nil, nil)
    end
    safeKill(b.beam)
    safeKill(b.a)
    safeKill(b.b)
    S.beam = nil
end

local function updateBeam(on, p0, p1, highlighted)
    if not on or not p0 or not p1 then
        clearBeam()
        return
    end
    local color = highlighted and CFG.BEAM_COLOR_HOVER or CFG.BEAM_COLOR
    local b = S.beam
    if not (b and validEnt(b.beam) and validEnt(b.a) and validEnt(b.b)) then
        clearBeam()
        if not SpawnEntityFromTableSynchronous then return end
        local aName = CFG.PROP_NAME .. "_vrp0"
        local bName = CFG.PROP_NAME .. "_vrp1"
        local a = SpawnEntityFromTableSynchronous("info_target", {
            targetname = aName, origin = vecStr(p0),
        })
        local bEnd = SpawnEntityFromTableSynchronous("info_target", {
            targetname = bName, origin = vecStr(p1),
        })
        local beam = SpawnEntityFromTableSynchronous("env_beam", {
            targetname = CFG.PROP_NAME,
            origin = vecStr(p0),
            LightningStart = aName,
            LightningEnd = bName,
            texture = CFG.BEAM_TEX,
            rendercolor = color,
            renderamt = "235",
            BoltWidth = CFG.BEAM_WIDTH,
            NoiseAmplitude = "0",
            life = "0",
            spawnflags = "1",
        })
        if not (validEnt(a) and validEnt(bEnd) and validEnt(beam)) then
            safeKill(beam)
            safeKill(a)
            safeKill(bEnd)
            return
        end
        a:SetAbsOrigin(p0)
        bEnd:SetAbsOrigin(p1)
        S.beam = { a = a, b = bEnd, beam = beam, color = color }
    else
        b.a:SetAbsOrigin(p0)
        b.b:SetAbsOrigin(p1)
        b.beam:SetAbsOrigin(p0)
        if b.color ~= color then
            b.color = color
            if DoEntFireByInstanceHandle then
                pcall(DoEntFireByInstanceHandle, b.beam, "Color", color, 0, nil, nil)
            end
        end
    end
end

---------------------------------------------------------------------------------------------------
-- panel entity spawn / placement / cleanup

local function destroyMainPanel()
    clearBeam()
    safeKill(S.panel)
    safeKill(S.anchor)
    S.panel = nil
    S.anchor = nil
    S.lastMsg = nil
    S.lastScale = 1.0
    S.flashOn = false
    S.occluded = false
end

local function destroyWristStrip()
    safeKill(S.stripPanel)
    safeKill(S.stripAnchor)
    S.stripPanel = nil
    S.stripAnchor = nil
    S.stripMsg = nil
    S.stripUntil = 0
end

local function applyPanelTransform(center, pitchDeg, yawDeg, scale)
    scale = scale or 1.0
    S.center = Vector(center.x, center.y, center.z)
    S.pitch = pitchDeg
    S.yaw = yawDeg
    -- Child panel local orientation is (0, -90, 90) under anchor(0, 0, 0):
    --   anchor forward = direction from viewer to panel => front normal = -fwd
    --   anchor right   = panel left-to-right (+u)
    --   -anchor up     = panel top-to-bottom (+v)
    local fwd, right, up = basisFromPY(pitchDeg, yawDeg)
    S.normal = Vector(-fwd.x, -fwd.y, -fwd.z)
    S.right  = right
    S.down   = Vector(-up.x, -up.y, -up.z)
    if validEnt(S.anchor) then
        S.anchor:SetAbsOrigin(S.center)
        S.anchor:SetAngles(pitchDeg, yawDeg, 0)
        if abs(scale - S.lastScale) > 0.005 then
            S.lastScale = scale
            if S.anchor.SetAbsScale then S.anchor:SetAbsScale(scale) end
        end
    end
end

local function computeFrontPose(p, isVR)
    local eye, fwd = getEyePose(p, isVR)
    -- Flatten pitch slightly so panel always sits comfortably in front, never in ceiling/floor
    local pitch, yaw = pitchYawFromDir(fwd)
    local clampedPitch = clamp(pitch, -18, 16)
    local dir = basisFromPY(clampedPitch, yaw)
    local dist = CFG.FRONT_DIST
    if TraceLine then
        local tr = {
            startpos = eye,
            endpos = eye + dir * (CFG.FRONT_DIST + 4),
            ignore = p,
        }
        TraceLine(tr)
        if tr.hit == true and tr.fraction and tr.fraction < 1.0 then
            dist = clamp(tr.fraction * (CFG.FRONT_DIST + 4) - 4.0, CFG.FRONT_MIN_DIST, CFG.FRONT_DIST)
        end
    end
    local pos = eye + dir * dist - Vector(0, 0, CFG.FRONT_DROP)
    -- Orient panel directly back toward the viewer's eyes
    local toPanel = pos - eye
    local pAng, yAng = pitchYawFromDir(toPanel)
    return pos, clamp(pAng, -28, 28), yAng, 1.0
end

local function computeWristPose(p, hmd, isVR, forStrip)
    local eye, eyeFwd = getEyePose(p, isVR)
    local offId = (S.A and S.A.vrLeftPrimary) and 1 or 0
    local glove, hand = getVRHand(p, hmd, offId)
    local ref = validEnt(glove) and glove or hand
    if not validEnt(ref) then
        return computeFrontPose(p, isVR)
    end
    local wPos = ref:GetAbsOrigin()
    local toEye = normalize(eye - wPos)
    local sideSign = (offId == 0) and 1 or -1
    local hx, hy = toEye.y, -toEye.x
    if (hx * hx + hy * hy) < 0.0025 then
        hx, hy = -eyeFwd.y, eyeFwd.x
    end
    local sideRight = normalize(Vector(hx, hy, 0))
    local pos
    if forStrip then
        -- Hover unobtrusively above the wrist HUD without covering HP/ammo/resin
        pos = wPos + Vector(0, 0, 4.8) + sideRight * (2.6 * sideSign) + toEye * 1.2
    else
        -- Full panel docked cleanly beside the off-hand wrist at comfortable arm's length
        pos = wPos + Vector(0, 0, 7.5) + sideRight * (6.5 * sideSign) + toEye * 2.5
    end
    local pAng, yAng = pitchYawFromDir(pos - eye)
    return pos, clamp(pAng, -42, 42), yAng, forStrip and 1.0 or CFG.WRIST_PANEL_SCALE
end

local function spawnPanelPair(width, height, dpi, msg, pos, pitchDeg, yawDeg, scale, cssClass)
    if not SpawnEntityFromTableSynchronous then return nil, nil end
    local anchor = SpawnEntityFromTableSynchronous("info_target", {
        targetname = CFG.PROP_NAME,
        origin = vecStr(pos),
        angles = "0 0 0",
    })
    local panel = SpawnEntityFromTableSynchronous("point_clientui_world_text_panel", {
        targetname = CFG.PROP_NAME,
        message = msg,
        dialog_layout_name = M.LAYOUT,
        width = fmt("%.1f", width),
        height = fmt("%.1f", height),
        panel_dpi = tostring(dpi),
        horizontal_align = "1",
        vertical_align = "1",
        ignore_depth = "1",
        lit = "0",
        ignore_input = "1",
        exclude_from_save_games = "1",
        origin = vecStr(pos),
        angles = "0 -90 90",
    })
    if not (validEnt(anchor) and validEnt(panel)) then
        safeKill(panel)
        safeKill(anchor)
        return nil, nil
    end
    panel:SetParent(anchor, "")
    anchor:SetAbsOrigin(pos)
    anchor:SetAngles(pitchDeg, yawDeg, 0)
    if scale and scale ~= 1.0 and anchor.SetAbsScale then
        anchor:SetAbsScale(scale)
    end
    if cssClass and DoEntFireByInstanceHandle then
        pcall(DoEntFireByInstanceHandle, panel, "AddCSSClass", cssClass, 0, nil, nil)
    end
    return anchor, panel
end

---------------------------------------------------------------------------------------------------
-- row state, formatting, & ray-plane intersection

local function isToggleOn(row)
    local cfg = S.A and S.A.cfg
    local v = cfg and cfg[row.key]
    if v == nil then return row.defaultOn == true end
    return v == "1"
end

local function playerCount()
    local n = 1
    if S.A and S.A.puppets then
        for _ in pairs(S.A.puppets) do n = n + 1 end
    end
    return n
end

local function roleTag()
    local cfg = S.A and S.A.cfg
    if cfg and cfg.mp == "1" then
        return cfg.role == "host" and "HOST" or "CO-OP"
    end
    return "SOLO"
end

local function shortMapName()
    local m = tostring((S.A and S.A.map) or (GetMapName and GetMapName()) or "")
    m = m:gsub("[&<>'\"]", "")
    if #m > 14 then m = m:sub(1, 13) .. "." end
    return m
end

local function dwellBar(frac)
    local filled = clamp(floor(frac * 5 + 0.5), 0, 5)
    return "[" .. string.rep("=", filled) .. string.rep(".", 5 - filled) .. "]"
end

local function buildPanelHtml(now)
    now = now or nowTime()
    local page = M.PAGES[S.page] or M.PAGES[1]
    local lines = {}
    -- Line 1: Header
    local mapStr = shortMapName()
    local meta = roleTag() .. " " .. tostring(playerCount()) .. "P"
    if mapStr ~= "" then meta = meta .. " " .. mapStr end
    lines[#lines + 1] = "<span class='h'>ALYX MP</span> <span class='m'>" .. meta .. "</span>"

    -- Compute dwell fraction if gaze-dwelling on current row
    local dwellFrac = 0
    if S.pointerMode == "gaze" and S.hover and S.dwellRow == S.hover and S.dwellStart > 0 and now >= S.dwellBlockedUntil then
        local r = M.ROWS[S.hover]
        if r and r.dwell and r.dwell > 0 then
            dwellFrac = clamp((now - S.dwellStart) / r.dwell, 0, 1)
        end
    end
    local dwelling = dwellFrac > 0.08
    local dbar = dwelling and dwellBar(dwellFrac) or nil

    local function formatRow(idx)
        local r = M.ROWS[idx]
        local sel = (S.hover == idx)
        local elabel = escapeHtml(r.label)
        if sel and r.kind == "page" and dwelling then
            return "<span class='rs'>&gt; " .. elabel .. " " .. dbar .. "</span>"
        end
        local out = sel and ("<span class='rs'>&gt; " .. elabel .. "</span>") or elabel
        if r.kind == "toggle" then
            local on = isToggleOn(r)
            local tag = on and "[ON]" or "[OFF]"
            if sel then
                local cls = on and (r.warnOn and "w" or "g") or "o"
                out = out .. " <span class='" .. cls .. "'>" .. (dwelling and dbar or tag) .. "</span>"
            elseif r.warnOn and on then
                out = out .. " <span class='w'>[ON]</span>"
            else
                out = out .. " " .. tag
            end
        elseif r.kind == "act" then
            if sel then
                local cls = r.danger and "w" or "a"
                local val = dwelling and dbar or (r.danger and "[LEAVE]" or "[RUN]")
                out = out .. " <span class='" .. cls .. "'>" .. val .. "</span>"
            end
        elseif r.id == "anchor" then
            local modeTag = S.anchorMode == "wrist" and "[WRIST]" or "[FRONT]"
            if sel then
                out = out .. " <span class='a'>" .. (dwelling and dbar or modeTag) .. "</span>"
            else
                out = out .. " " .. modeTag
            end
        elseif r.id == "close" then
            if sel then
                out = out .. " <span class='w'>" .. (dwelling and dbar or "[X]") .. "</span>"
            end
        end
        return out
    end

    -- Line 2: Active page section header
    lines[#lines + 1] = "<span class='s'>" .. page.title .. "</span>"

    -- Lines 3..11: 9 interactive rows for active page
    for i = 1, #page.rows do
        lines[#lines + 1] = formatRow(page.rows[i])
    end

    -- Line 12: Footer (recent feedback or active control hint)
    if S.statusText and now < S.statusUntil then
        local st = tostring(S.statusText):gsub("[&<>'\"]", "")
        if #st > 24 then st = st:sub(1, 24) end
        lines[#lines + 1] = "<span class='g'>" .. st .. "</span>"
    elseif S.pointerMode == "hand" then
        lines[#lines + 1] = "<span class='f'>Trigger: Select | B: Close</span>"
    else
        lines[#lines + 1] = "<span class='f'>Gaze/Hand: Hold / Trigger</span>"
    end

    return table.concat(lines, "<br>")
end

M.BuildHtml = buildPanelHtml

local function buildWristStripHtml()
    local muteOn = isToggleOn(M.ROWS[12])
    local anyDown = false
    if S.A and S.A.Coop and S.A.Coop.IsRemoteDown and S.A.puppets then
        for id in pairs(S.A.puppets) do
            if S.A.Coop.IsRemoteDown(id) then anyDown = true break end
        end
    end
    local tag = anyDown and "<span class='w'>[DOWN!]</span>" or (muteOn and "<span class='w'>[MUTED]</span>" or "<span class='g'>[MIC]</span>")
    local top = "<span class='h'>ALYX MP</span> <span class='m'>" .. roleTag() .. " " .. tostring(playerCount()) .. "P</span> " .. tag
    local hint = "<span class='f'>Trigger or Look Again: Open</span>"
    return top .. "<br>" .. hint
end

local function pushMainMessage(now, force)
    if not validEnt(S.panel) then return end
    local msg = buildPanelHtml(now)
    if force or msg ~= S.lastMsg then
        S.lastMsg = msg
        S.lastRender = now
        if DoEntFireByInstanceHandle then
            pcall(DoEntFireByInstanceHandle, S.panel, "SetMessage", msg, 0, nil, nil)
        end
    end
end

local function rowFromV(v)
    if v < 0 or v > 1 then return nil end
    local py = v * CFG.CANVAS_H
    local line = floor((py - CFG.LINE_TOP_PX) / CFG.LINE_H_PX) + 1
    local slot = line - 2
    local page = M.PAGES[S.page] or M.PAGES[1]
    if slot >= 1 and slot <= #page.rows then
        return page.rows[slot]
    end
    return nil
end

-- Pure ray-plane intersection against the currently open world panel.
-- Returns: rowIdx (or nil if header/divider), u [0..1], v [0..1], hitPos, t  (or nil on miss)
function M.RayIntersect(rayOrigin, rayDir)
    if not (S.open and S.center and S.normal and S.right and S.down) then return nil end
    if not (rayOrigin and rayDir) then return nil end
    local d = normalize(rayDir)
    local denom = dot(d, S.normal)
    -- Must strike the front face of the panel (normal points toward viewer)
    if denom >= -0.05 then return nil end
    local diff = Vector(S.center.x - rayOrigin.x, S.center.y - rayOrigin.y, S.center.z - rayOrigin.z)
    local t = dot(diff, S.normal) / denom
    if t < CFG.RAY_MIN_T or t > CFG.RAY_MAX_T then return nil end
    local hitPos = Vector(rayOrigin.x + d.x * t, rayOrigin.y + d.y * t, rayOrigin.z + d.z * t)
    local rel = Vector(hitPos.x - S.center.x, hitPos.y - S.center.y, hitPos.z - S.center.z)
    local scale = S.lastScale or 1.0
    local w = CFG.PANEL_W * scale
    local h = CFG.PANEL_H * scale
    local u = dot(rel, S.right) / w + 0.5
    local v = dot(rel, S.down) / h + 0.5
    if u < 0.0 or u > 1.0 or v < 0.0 or v > 1.0 then return nil end
    return rowFromV(v), u, v, hitPos, t
end

---------------------------------------------------------------------------------------------------
-- public controls: enable, open, close, toggle, anchor, click

function M.IsEnabled()
    return not (S.A and S.A.cfg and S.A.cfg.vrpanel == "0")
end

function M.IsOpen()
    return S.open == true
end

function M.GetHoverIndex()
    return S.hover
end

function M.GetAnchorMode()
    return S.anchorMode
end

function M.GetPage()
    return S.page
end

function M.SetPage(pageNum)
    local n = tonumber(pageNum) or 1
    local p = (n >= 1 and n <= #M.PAGES) and math.floor(n) or 1
    S.page = p
    local now = nowTime()
    local page = M.PAGES[p]
    S.hover = page.rows[1]
    S.dwellRow = nil
    S.dwellStart = 0
    S.dwellBlockedUntil = now + CFG.POST_CLICK_DWELL
    if S.open then
        playSound("PanoUI.ToggleOption", S.center)
        pushMainMessage(now, true)
    end
    return S.page
end

function M.GetStatus()
    return {
        open = S.open,
        page = S.page,
        anchorMode = S.anchorMode,
        hover = S.hover,
        pointerMode = S.pointerMode,
        wristStrip = validEnt(S.stripPanel),
        center = S.center,
        lastMsg = S.lastMsg,
    }
end

function M.SetAnchorMode(mode)
    if mode ~= "front" and mode ~= "wrist" then
        mode = (S.anchorMode == "front") and "wrist" or "front"
    end
    S.anchorMode = mode
    if S.open then
        local p = Entities and Entities:GetLocalPlayer()
        if validEnt(p) then
            local vr = isVRMode()
            local _, _, _, hmd = getEyePose(p, vr)
            local pos, pAng, yAng, scale
            if mode == "wrist" then
                pos, pAng, yAng, scale = computeWristPose(p, hmd, vr, false)
            else
                pos, pAng, yAng, scale = computeFrontPose(p, vr)
            end
            applyPanelTransform(pos, pAng, yAng, scale)
        end
        S.statusText = "Anchored: " .. (mode == "wrist" and "Left Wrist" or "World Front")
        S.statusUntil = nowTime() + CFG.STATUS_TTL
        pushMainMessage(nowTime(), true)
    end
    return S.anchorMode
end

function M.Open(opts)
    opts = opts or {}
    if S.A and (S.A.unloading or S.A.transitioning) then return false end
    if not opts.force and not M.IsEnabled() then return false end
    local p = Entities and Entities:GetLocalPlayer()
    if not validEnt(p) or (p.GetHealth and p:GetHealth() <= 0) then return false end

    local now = nowTime()
    if S.open and validEnt(S.panel) and validEnt(S.anchor) then
        if opts.page and M.PAGES[opts.page] then M.SetPage(opts.page) end
        return true
    end

    destroyWristStrip()
    destroyMainPanel()

    local vr = isVRMode(opts.isVR)
    if opts.anchorMode == "front" or opts.anchorMode == "wrist" then
        S.anchorMode = opts.anchorMode
    end

    local _, _, _, hmd = getEyePose(p, vr)
    local pos, pAng, yAng, scale
    if S.anchorMode == "wrist" and vr then
        pos, pAng, yAng, scale = computeWristPose(p, hmd, vr, false)
    else
        pos, pAng, yAng, scale = computeFrontPose(p, vr)
    end

    S.open = true
    local reqP = tonumber(opts.page) or 1
    S.page = M.PAGES[reqP] and reqP or 1
    S.hover = (M.PAGES[S.page] or M.PAGES[1]).rows[1]
    S.pointerMode = "gaze"
    S.pointerHandId = nil
    S.dwellRow = nil
    S.dwellStart = 0
    S.dwellBlockedUntil = now + CFG.POST_CLICK_DWELL
    S.lastToggleAt = now
    S.lastWallCheck = 0
    S.repositionPending = opts.fromGameMenu == true
    S.statusText = nil
    S.statusUntil = 0
    resetInputEdges()

    local msg = buildPanelHtml(now)
    local anchor, panel = spawnPanelPair(CFG.PANEL_W, CFG.PANEL_H, CFG.PANEL_DPI, msg, pos, pAng, yAng, scale, nil)
    if not (anchor and panel) then
        S.open = false
        return false
    end
    S.anchor = anchor
    S.panel = panel
    S.lastMsg = msg
    S.lastScale = scale or 1.0
    applyPanelTransform(pos, pAng, yAng, scale)

    playSound("PanoUI.Appear", S.center)
    if vr then
        local offId = (S.A and S.A.vrLeftPrimary) and 1 or 0
        local _, offHand = getVRHand(p, hmd, offId)
        haptic(offHand, 1)
    end
    return true
end

function M.Close(quiet)
    local wasOpen = S.open
    local soundPos = S.center
    S.open = false
    S.hover = nil
    S.pointerHandId = nil
    S.dwellRow = nil
    S.dwellStart = 0
    S.repositionPending = false
    S.lastToggleAt = nowTime()
    destroyMainPanel()
    resetInputEdges()
    if wasOpen and not quiet then
        playSound("PanoUI.Disappear", soundPos)
    end
    return wasOpen
end

function M.Toggle(opts)
    if S.open then
        M.Close(opts and opts.quiet)
        return false
    end
    return M.Open(opts)
end

function M.SelectRow(idx)
    if not S.open then return nil end
    if idx == nil then
        S.hover = nil
        S.dwellRow = nil
        S.dwellStart = 0
        return nil
    end
    idx = clamp(floor(idx), 1, #M.ROWS)
    if idx ~= S.hover then
        S.hover = idx
        S.dwellRow = nil
        S.dwellStart = 0
        playSound("PanoUI.Rollover", S.center)
        pushMainMessage(nowTime(), true)
    end
    return S.hover
end

function M.StepSelection(delta)
    if not S.open then return nil end
    delta = tonumber(delta) or 1
    local page = M.PAGES[S.page] or M.PAGES[1]
    local rows = page.rows
    local curSlot = nil
    for i = 1, #rows do
        if rows[i] == S.hover then curSlot = i; break end
    end
    local base = curSlot or (delta > 0 and 0 or 1)
    local nextSlot = ((base - 1 + delta) % #rows) + 1
    S.pointerMode = "stick"
    local p = Entities and Entities:GetLocalPlayer()
    if validEnt(p) then
        local _, ef = getEyePose(p, isVRMode())
        S.stickEyeFwd = ef
    end
    return M.SelectRow(rows[nextSlot])
end

function M.Click(idx, hand)
    if not S.open then return false end
    idx = idx or S.hover
    local row = idx and M.ROWS[idx]
    if not row then return false end

    local now = nowTime()
    S.dwellRow = nil
    S.dwellStart = 0
    S.dwellBlockedUntil = now + CFG.POST_CLICK_DWELL
    haptic(hand, 1)

    if validEnt(S.panel) and DoEntFireByInstanceHandle then
        pcall(DoEntFireByInstanceHandle, S.panel, "AddCSSClass", "ClickFlash", 0, nil, nil)
        S.flashOn = true
        S.flashUntil = now + CFG.FLASH_DUR
    end

    if row.kind == "page" then
        M.SetPage(row.page)
        return true

    elseif row.kind == "toggle" then
        local A = S.A
        if A then
            A.cfg = A.cfg or {}
            local newOn = not isToggleOn(row)
            A.cfg[row.key] = newOn and "1" or "0"
            if A.Emit then A.Emit("cfg", row.key, A.cfg[row.key]) end
            S.statusText = row.label .. ": " .. (newOn and "ON" or "OFF")
            S.statusUntil = now + CFG.STATUS_TTL
        end
        playSound("PanoUI.ToggleOption", S.center)
        pushMainMessage(now, true)
        return true

    elseif row.kind == "act" then
        local A = S.A
        playSound("PanoUI.SelectPositive", S.center)
        if A and A.Emit then A.Emit("act", row.act) end
        if A and A.Note then A.Note("VR Panel: " .. row.label) end
        if row.close then
            M.Close(true)
        else
            S.statusText = "Sent: " .. row.label
            S.statusUntil = now + CFG.STATUS_TTL
            pushMainMessage(now, true)
        end
        return true

    elseif row.id == "anchor" then
        playSound("PanoUI.ToggleOption", S.center)
        M.SetAnchorMode(S.anchorMode == "front" and "wrist" or "front")
        return true

    elseif row.id == "close" then
        M.Close(false)
        return true
    end
    return false
end

---------------------------------------------------------------------------------------------------
-- VR gesture & event handlers

function M.OnGameMenuOpened()
    if not M.IsEnabled() then return end
    local now = nowTime()
    if now - S.lastToggleAt < CFG.TOGGLE_COOLDOWN then return end
    if S.open then
        M.Close(false)
    else
        M.Open({ fromGameMenu = true })
    end
end

function M.OnGameMenuClosed()
    -- Keep our panel open when the user dismisses Valve's pause menu; mark for re-centering if needed
    if S.open then
        S.repositionPending = true
    end
end

function M.OnWristLook()
    if not M.IsEnabled() then return end
    if S.A and (S.A.unloading or S.A.transitioning) then return end
    local now = nowTime()
    S.wristSeenAt = now

    -- Double-look gesture: glance at wrist -> look away >= 0.18s -> glance again within 1.8s
    if S.wristArmDouble and (now - S.wristLookAwayAt) >= CFG.DOUBLE_LOOK_MIN
        and (now - S.wristLookAwayAt) <= CFG.DOUBLE_LOOK_MAX
        and (now - S.lastToggleAt) >= CFG.TOGGLE_COOLDOWN then
        S.wristArmDouble = false
        S.wristGazeStart = nil
        M.Toggle()
        return
    end

    if not S.open then
        S.stripUntil = now + CFG.STRIP_TTL
        if not S.wristGazeStart then S.wristGazeStart = now end
    end
end

function M.OnConfigChanged(key, value)
    if key == "vrpanel" and value == "0" then
        if S.open then M.Close(true) end
        if validEnt(S.stripPanel) then destroyWristStrip() end
        return
    end
    if S.open then
        pushMainMessage(nowTime(), true)
    end
end

---------------------------------------------------------------------------------------------------
-- tick: wrist strip + open panel interaction loop

local function updateWristGesture(now, p, hmd, isVR)
    if not isVR or not M.IsEnabled() then
        if validEnt(S.stripPanel) then destroyWristStrip() end
        return
    end
    local eye, eyeFwd = getEyePose(p, true)
    local offId = (S.A and S.A.vrLeftPrimary) and 1 or 0
    local domId = 1 - offId
    local offGlove, offHand = getVRHand(p, hmd, offId)
    local _, domHand = getVRHand(p, hmd, domId)

    local lookingNow = false
    local ref = validEnt(offGlove) and offGlove or offHand
    if validEnt(ref) then
        local wPos = ref:GetAbsOrigin()
        local delta = Vector(wPos.x - eye.x, wPos.y - eye.y, wPos.z - eye.z)
        local dist = sqrt(delta.x * delta.x + delta.y * delta.y + delta.z * delta.z)
        if dist > 4.0 and dist < CFG.WRIST_GAZE_DIST then
            local align = dot(eyeFwd, Vector(delta.x / dist, delta.y / dist, delta.z / dist))
            if align >= CFG.WRIST_GAZE_DOT then
                lookingNow = true
            end
        end
    end

    local recentEvent = (now - S.wristSeenAt) <= CFG.STRIP_TTL
    local stripActive = lookingNow or recentEvent or (now < S.stripUntil)

    if lookingNow then
        if not S.wristLooking then
            -- Transitioned to looking at wrist
            if S.wristArmDouble and (now - S.wristLookAwayAt) >= CFG.DOUBLE_LOOK_MIN
                and (now - S.wristLookAwayAt) <= CFG.DOUBLE_LOOK_MAX
                and (now - S.lastToggleAt) >= CFG.TOGGLE_COOLDOWN then
                S.wristLooking = true
                S.wristArmDouble = false
                S.wristGazeStart = nil
                M.Open()
                return
            end
            S.wristGazeStart = now
        end
        S.wristLooking = true
        S.stripUntil = max(S.stripUntil, now + 0.55)
    else
        if S.wristLooking then
            S.wristLooking = false
            S.wristLookAwayAt = now
            -- Arm double-look only after a purposeful glance (event or >=0.12s look)
            if S.wristGazeStart and (now - S.wristGazeStart) >= 0.12 then
                S.wristArmDouble = true
            end
            S.wristGazeStart = nil
        elseif S.wristArmDouble and (now - S.wristLookAwayAt) > CFG.DOUBLE_LOOK_MAX then
            S.wristArmDouble = false
        end
    end

    if not stripActive then
        if validEnt(S.stripPanel) then destroyWristStrip() end
        return
    end

    -- Quick open while looking at wrist strip: press Use/Interact/A-X on free/dominant hand
    if (lookingNow or recentEvent) and (now - S.lastToggleAt) >= CFG.TOGGLE_COOLDOWN then
        local trigDom = validEnt(domHand) and (
            isActionDown(p, domHand, domId, ACT.MENU_SELECT)
            or isActionDown(p, domHand, domId, ACT.FACE_AX)
            or (not handHasAttachment(domHand) and isActionDown(p, domHand, domId, ACT.USE))
        )
        if readEdge(domId, "wristOpen", trigDom) then
            S.wristGazeStart = nil
            S.wristArmDouble = false
            M.Open()
            return
        end

        -- Sustained hands-free wrist gaze open (combat-safe: disabled right after firing)
        local lastShot = (S.A and S.A.lastShotEmit) or -100
        if lookingNow and S.wristGazeStart and (now - S.wristGazeStart) >= CFG.WRIST_GAZE_HOLD
            and (now - lastShot) >= CFG.COMBAT_QUIET_S then
            S.wristGazeStart = nil
            S.wristArmDouble = false
            M.Open()
            return
        end
    end

    -- Render/update the compact wrist status strip
    if validEnt(ref) then
        local pos, pAng, yAng = computeWristPose(p, hmd, true, true)
        local msg = buildWristStripHtml()
        if not (validEnt(S.stripPanel) and validEnt(S.stripAnchor)) then
            destroyWristStrip()
            local a, pn = spawnPanelPair(CFG.STRIP_W, CFG.STRIP_H, CFG.STRIP_DPI, msg, pos, pAng, yAng, 1.0, "WristMode")
            S.stripAnchor = a
            S.stripPanel = pn
            S.stripMsg = msg
        else
            S.stripAnchor:SetAbsOrigin(pos)
            S.stripAnchor:SetAngles(pAng, yAng, 0)
            if msg ~= S.stripMsg then
                S.stripMsg = msg
                if DoEntFireByInstanceHandle then
                    pcall(DoEntFireByInstanceHandle, S.stripPanel, "SetMessage", msg, 0, nil, nil)
                end
            end
        end
    end
end

local function updateOpenPanel(now, dt, p, hmd, isVR)
    if not (validEnt(S.panel) and validEnt(S.anchor)) then
        M.Close(true)
        return
    end

    local eye, eyeFwd = getEyePose(p, isVR)

    -- If opened via game menu and player rotated while paused, snap back in front on resume
    if S.repositionPending then
        S.repositionPending = false
        if S.anchorMode == "front" and S.center then
            local toP = normalize(Vector(S.center.x - eye.x, S.center.y - eye.y, S.center.z - eye.z))
            if dot(eyeFwd, toP) < 0.35 then
                local pos, pAng, yAng, scale = computeFrontPose(p, isVR)
                applyPanelTransform(pos, pAng, yAng, scale)
            end
        end
    end

    -- Auto-close if player walks/teleports far away from a world-anchored panel
    if S.anchorMode == "front" and S.center then
        local dx = eye.x - S.center.x
        local dy = eye.y - S.center.y
        local dz = eye.z - S.center.z
        if sqrt(dx * dx + dy * dy + dz * dz) > CFG.FRONT_AUTO_CLOSE then
            M.Close(false)
            return
        end
    elseif S.anchorMode == "wrist" and isVR then
        local tPos, tPitch, tYaw, tScale = computeWristPose(p, hmd, true, false)
        if S.center and dt > 0 and dt < 0.5 then
            local f = 1.0 - exp(-dt / CFG.WRIST_SMOOTH)
            local pos = Vector(
                S.center.x + (tPos.x - S.center.x) * f,
                S.center.y + (tPos.y - S.center.y) * f,
                S.center.z + (tPos.z - S.center.z) * f
            )
            local dYaw = (tYaw - S.yaw) % 360
            if dYaw > 180 then dYaw = dYaw - 360 end
            local dPitch = tPitch - S.pitch
            applyPanelTransform(pos, S.pitch + dPitch * f, S.yaw + dYaw * f, tScale)
        else
            applyPanelTransform(tPos, tPitch, tYaw, tScale)
        end
    end

    -- Clear brief click flash
    if S.flashOn and now >= S.flashUntil then
        S.flashOn = false
        if DoEntFireByInstanceHandle then
            pcall(DoEntFireByInstanceHandle, S.panel, "RemoveCSSClass", "ClickFlash", 0, nil, nil)
        end
    end

    -- Periodic occlusion dimming check (5 Hz)
    if TraceLine and S.center and now >= S.lastWallCheck then
        S.lastWallCheck = now + 0.2
        local tr = { startpos = eye, endpos = S.center, ignore = p }
        TraceLine(tr)
        local occ = tr.hit == true and tr.fraction ~= nil and tr.fraction < 0.94
        if occ ~= S.occluded then
            S.occluded = occ
            if DoEntFireByInstanceHandle then
                pcall(DoEntFireByInstanceHandle, S.panel, occ and "AddCSSClass" or "RemoveCSSClass", "Occluded", 0, nil, nil)
            end
        end
    end

    -- Pointer raycast: prefer free VR hand ray, fall back to second hand, then eye gaze
    local offId = (S.A and S.A.vrLeftPrimary) and 1 or 0
    local domId = 1 - offId
    local activeHand, activeHandId, handHitPos, newHover
    local usedHandRay = false

    if isVR then
        local order
        if S.anchorMode == "wrist" then
            -- Never point at the wrist-docked panel with the wrist holding it
            order = { domId }
        else
            local _, domH = getVRHand(p, hmd, domId)
            if handHasAttachment(domH) then
                order = { offId, domId }
            else
                order = { domId, offId }
            end
        end

        for i = 1, #order do
            local hid = order[i]
            local glove, hand = getVRHand(p, hmd, hid)
            local src = validEnt(glove) and glove or hand
            if validEnt(src) and src.GetAbsOrigin and src.GetForwardVector then
                local hOrig = src:GetAbsOrigin()
                local hDir = src:GetForwardVector()
                local rowIdx, u, _, hitPos = M.RayIntersect(hOrig, hDir)
                if u ~= nil then
                    usedHandRay = true
                    activeHand = hand
                    activeHandId = hid
                    handHitPos = hitPos
                    newHover = rowIdx
                    updateBeam(true, hOrig, hitPos, rowIdx ~= nil)
                    break
                end
            end
        end
    end

    if not usedHandRay then
        clearBeam()
        local stickLocked = (S.pointerMode == "stick" and S.stickEyeFwd ~= nil and dot(eyeFwd, S.stickEyeFwd) >= 0.996)
        if stickLocked then
            newHover = S.hover
        else
            local gRow, gu = M.RayIntersect(eye, eyeFwd)
            if gu ~= nil then
                newHover = gRow
                S.pointerMode = "gaze"
                S.pointerHandId = nil
                S.stickEyeFwd = nil
            elseif S.pointerMode ~= "stick" then
                newHover = nil
                S.pointerMode = "gaze"
                S.pointerHandId = nil
            else
                newHover = S.hover
            end
        end
    else
        S.pointerMode = "hand"
        S.pointerHandId = activeHandId
        S.stickEyeFwd = nil
    end

    -- Optional thumbstick navigation when not hand-raying
    if isVR and not usedHandRay and p.GetAnalogActionPositionForHand and now >= S.nextStickAt then
        for hid = 0, 1 do
            local _, hand = getVRHand(p, hmd, hid)
            if validEnt(hand) then
                local lit = literalHand(hand, hid)
                local stick = p:GetAnalogActionPositionForHand(lit, ANALOG.TP_TURN)
                if not stick or abs(stick.y or 0) < CFG.STICK_DEADZONE then
                    stick = p:GetAnalogActionPositionForHand(lit, ANALOG.CON_TURN)
                end
                if stick and abs(stick.y or 0) >= CFG.STICK_DEADZONE then
                    S.nextStickAt = now + CFG.STICK_REPEAT
                    S.pointerMode = "stick"
                    M.StepSelection(stick.y > 0 and -1 or 1)
                    newHover = S.hover
                    break
                end
            end
        end
    end

    -- Hover change -> audio rollover + light haptic tap
    if newHover ~= S.hover then
        S.hover = newHover
        S.dwellRow = nil
        S.dwellStart = 0
        if newHover ~= nil then
            playSound("PanoUI.Rollover", S.center)
            if validEnt(activeHand) then haptic(activeHand, 0) end
        end
        pushMainMessage(now, true)
    end

    -- Digital button activation & dismiss (always sample both hands to keep edges clean)
    if isVR then
        local closeReq = false
        local clickHand = nil
        for hid = 0, 1 do
            local _, hand = getVRHand(p, hmd, hid)
            if validEnt(hand) then
                local dismissEdge = readEdge(hid, "dismiss", isActionDown(p, hand, hid, ACT.MENU_DISMISS))
                local clickDown = isActionDown(p, hand, hid, ACT.MENU_SELECT)
                    or isActionDown(p, hand, hid, ACT.USE)
                    or isActionDown(p, hand, hid, ACT.FACE_AX)
                local clickEdge = readEdge(hid, "click", clickDown)
                local canAct = (not usedHandRay) or (hid == activeHandId)
                if canAct and dismissEdge then
                    closeReq = true
                elseif canAct and clickEdge and not clickHand then
                    clickHand = hand
                end
            else
                S.prevBtn[hid].dismiss = false
                S.prevBtn[hid].click = false
            end
        end
        if closeReq then
            M.Close(false)
            return
        end
        if clickHand and S.hover ~= nil then
            M.Click(S.hover, clickHand)
            return
        end
    end

    -- Smooth gaze-dwell activation (only in gaze mode, never fights hand laser)
    if S.pointerMode == "gaze" and S.hover ~= nil and now >= S.dwellBlockedUntil then
        if S.dwellRow ~= S.hover then
            S.dwellRow = S.hover
            S.dwellStart = now
        else
            local row = M.ROWS[S.hover]
            if row and row.dwell and (now - S.dwellStart) >= row.dwell then
                M.Click(S.hover, nil)
                return
            end
        end
    else
        S.dwellRow = nil
        S.dwellStart = 0
    end

    -- Periodic redraw (10 Hz while dwell bar animates, 2 Hz otherwise)
    local refreshStep = (S.dwellRow ~= nil and S.dwellStart > 0) and 0.10 or 0.50
    if now - S.lastRender >= refreshStep then
        pushMainMessage(now, false)
    end
end

function M.Tick(now, p, isVR)
    now = now or nowTime()
    local dt = now - (S.lastTick or now)
    if dt < 0 or dt > 1.0 then dt = 0 end
    S.lastTick = now

    -- Auto-close cleanly on unload, map transition, or player death
    if (S.A and (S.A.unloading or S.A.transitioning))
        or not validEnt(p)
        or (p.GetHealth and p:GetHealth() <= 0) then
        if S.open then M.Close(true) end
        if validEnt(S.stripPanel) then destroyWristStrip() end
        return
    end

    local vr = isVRMode(isVR)
    local _, _, _, hmd = getEyePose(p, vr)

    if S.open then
        updateOpenPanel(now, dt, p, hmd, vr)
    else
        updateWristGesture(now, p, hmd, vr)
    end
end

---------------------------------------------------------------------------------------------------
-- lifecycle: Init / Destroy

local function handleConsoleCmd(arg1, arg2)
    local cmd = string.lower(tostring(arg1 or "toggle"))
    if cmd == "" or cmd == "toggle" then
        M.Toggle({ force = true })
    elseif cmd == "open" then
        M.Open({ force = true, anchorMode = (arg2 == "wrist" or arg2 == "front") and arg2 or nil })
    elseif cmd == "close" then
        M.Close(false)
    elseif cmd == "wrist" then
        if S.open then M.SetAnchorMode("wrist") else M.Open({ force = true, anchorMode = "wrist" }) end
    elseif cmd == "front" or cmd == "world" then
        if S.open then M.SetAnchorMode("front") else M.Open({ force = true, anchorMode = "front" }) end
    elseif cmd == "up" then
        M.StepSelection(-1)
    elseif cmd == "down" then
        M.StepSelection(1)
    elseif cmd == "click" or cmd == "select" then
        M.Click()
    elseif cmd == "page" then
        if not S.open then M.Open({ force = true, page = tonumber(arg2) }) else M.SetPage(tonumber(arg2)) end
    elseif cmd == "settings" then
        if not S.open then M.Open({ force = true, page = 2 }) else M.SetPage(2) end
    elseif cmd == "coop" then
        if not S.open then M.Open({ force = true, page = 3 }) else M.SetPage(3) end
    elseif cmd == "actions" then
        if not S.open then M.Open({ force = true, page = 1 }) else M.SetPage(1) end
    else
        M.Toggle({ force = true })
    end
end

function M.Destroy()
    if S.listeners and StopListeningToGameEvent then
        for i = 1, #S.listeners do
            pcall(StopListeningToGameEvent, S.listeners[i])
        end
    end
    S.listeners = {}
    S.eventsBound = false
    S.open = false
    S.hover = nil
    S.pointerHandId = nil
    S.dwellRow = nil
    S.dwellStart = 0
    S.repositionPending = false
    S.wristLooking = false
    S.wristGazeStart = nil
    S.wristArmDouble = false
    destroyMainPanel()
    destroyWristStrip()
    resetInputEdges()
end

function M.Init(A, opts)
    M.Destroy()
    opts = opts or {}
    S.A = A or rawget(_G, "AMP") or {}
    S.A.cfg = S.A.cfg or {}
    S.A.handlers = S.A.handlers or {}
    S.A.VRPanel = M
    S.lastTick = nowTime()
    S.lastToggleAt = -100
    S.wristSeenAt = -100
    S.wristLookAwayAt = -100

    -- Register console command through A.handlers (reload-safe, matches main.lua reg())
    S.A.handlers["amp_vrpanel"] = handleConsoleCmd
    if Convars and Convars.RegisterCommand then
        pcall(function()
            Convars:RegisterCommand("amp_vrpanel", function(_, ...)
                local h = S.A and S.A.handlers and S.A.handlers["amp_vrpanel"]
                if not h then return end
                local ok, err = pcall(h, ...)
                if not ok and S.A and S.A.Emit then
                    S.A.Emit("err", "amp_vrpanel", tostring(err))
                end
            end, "Alyx MP in-VR world-space panel", 0)
        end)
    end

    -- Bind VR game events unless caller opts to route them manually
    if not opts.noEvents and ListenToGameEvent then
        local function bind(ev, fn)
            local ok, id = pcall(ListenToGameEvent, ev, fn, nil)
            if ok and id ~= nil then
                S.listeners[#S.listeners + 1] = id
            end
        end
        bind("player_opened_game_menu", M.OnGameMenuOpened)
        bind("player_closed_game_menu", M.OnGameMenuClosed)
        bind("player_looking_at_wristhud", M.OnWristLook)
        S.eventsBound = true
    end

    return M
end

if type(rawget(_G, "AMP")) == "table" then
    AMP.VRPanel = M
end

return M
