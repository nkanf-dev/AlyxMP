-- Alyx MP: the in-game half of the multiplayer mod.
--
-- Loaded on every map by cfg/skill_manifest.cfg ("script_reload_code alyxmp/main") and re-run by the
-- launcher when it attaches. The launcher reads our "[AMP]..." print() lines over VConsole and talks
-- back through the amp_* console commands registered below.
--
-- Remote players are drawn as Alyx bone-merged onto an invisible animated "rig": our own model
-- (models/alyxmp/avatar.vmdl), built with the Workshop Tools from Half-Life: Alyx's own animations - the
-- female citizen's idle and walk, the metrocop's run and crouch walk, with the SMG out the combine soldier's
-- whole set, and our own animations of her arms with a pistol or the shotgun (tools/anim) - and driven by its
-- animation graph (see the remote players section). The guns: see WEAPONS.
-- HL:Alyx doesn't render point_worldtext: name tags are world panels in VR and the debug overlay on a
-- screen, and the chat feed,
-- loading-zone banner and interact hint use game_text (the game's own HUD message font).

AMP = AMP or {}
local A = AMP
A.VERSION = "1.11.0"
A.PROTO = 6

local MODEL_ALYX = "models/characters/alyx/alyx.vmdl"
local RIG_MODEL = "models/alyxmp/avatar.vmdl"
-- VR hand/headset sync and rendering helpers live in one table to stay under Lua's 200-local limit.
local VR = {
    GLOVE_L = "models/hands/alyx_glove_left.vmdl",
    GLOVE_R = "models/hands/alyx_glove_right.vmdl",
    HEADSET = "models/props/choreo_office/headset_prop.vmdl",
    HAND_INTERVAL = 0.05,       -- 20 Hz VR hand updates
    HAND_HEARTBEAT = 0.5,       -- resend VR hands at least this often while still
    HAND_TIMEOUT = 5.0,         -- fall back to full avatar if hand packets stop arriving
    ZERO_VEC = Vector(0, 0, 0),
    ZERO_ANG = { x = 0, y = 0, z = 0 },
    UPGRADES = {
        [1] = {
            { bit = 1, models = { "models/weapons/vr_alyxgun/vr_alyxgun_attach_base.vmdl" } },
            { bit = 2, models = { "models/weapons/vr_alyxgun/vr_alyxgun_hopper_addon.vmdl" } },
            { bit = 4, models = { "models/weapons/vr_alyxgun/vr_alyxgun_attach_shroud.vmdl" } },
            { bit = 8, models = { "models/weapons/vr_alyxgun/vr_alyxgun_upgrade_decor.vmdl" } },
        },
        [2] = {
            { bit = 16, models = { "models/weapons/vr_shotgun/shotgun_hopper.vmdl" } },
            { bit = 32, models = { "models/weapons/vr_shotgun/shotgun_grenade_attach_upgrade.vmdl" } },
            { bit = 64, models = { "models/weapons/vr_shotgun/shotgun_laser_upgrade.vmdl" } },
        },
        [3] = {
            { bit = 128, models = { "models/weapons/vr_ipistol/ipistol_rail.vmdl", "models/weapons/vr_ipistol/ipistol_holosight.vmdl" } },
            { bit = 256, models = { "models/weapons/vr_ipistol/ipistol_laser_sight.vmdl" } },
            { bit = 512, models = { "models/weapons/vr_ipistol/vr_ipistol_mag_casing.vmdl" } },
        },
    },
    ggLocked = { [0] = false, [1] = false },
    pinPrevX = false,
    nextPinAt = 0,
    PIN_TTL = 10.0,
    PIN_COOLDOWN = 0.8,
    PIN_RANGE = 3000,
    PIN_BEAM_H = 44,
    PIN_ANCHOR_H = 52,
    PIN_COLORS = { "80 220 255", "255 190 60", "120 255 140", "255 110 180" },
    PIN_LABELS = {
        enemy = "[!] ENEMY",
        resin = "[+] RESIN",
        ammo = "[+] AMMO",
        health = "[+] HEALTH",
        weapon = "[+] WEAPON",
        door = "[*] OBJ",
        help = "[!] HELP",
        item = "[+] ITEM",
        pin = "[PIN]",
    },
}

-- weapon/item codes on the wire: 0 none, 1 pistol, 2 shotgun, 3 smg, 4 multitool,
-- 5 frag grenade, 6 xen grenade, 7 health pen, 8 flashlight.
-- The pistol and the shotgun are NoVR's own models in her right hand (the rig's gun_H attachment: the grip where
-- the combine soldier's hand holds his gun, measured in the game), held in one hand with our own animations of her
-- arms (tools/anim): drawn from her right hip, raised when she shoots, reloaded with a magazine from her left hip,
-- put back. The SMG uses the Combine SMG's world model on the weapon bone (gun_W) for NoVR and vr_ipistol on VR hands.
-- Every gun/item is a prop_dynamic_override (as a plain prop the game removes it).
local WEAPONS = {
    [1] = { model = "models/weapons/vr_alyxgun/vr_alyxgun.vmdl", att = "gun_H", onehand = true,
            fx = "particles/weapon_fx/muzzleflash_pistol.vpcf", snd = "AlyxPistol.Fire" },
    [2] = { model = "models/weapons/vr_shotgun/vr_flip_shotgun_body.vmdl", att = "gun_H", onehand = true,
            -- (the shotgun is three models in one space: the body, its magazine tube and its slide)
            parts = { "models/weapons/vr_shotgun/vr_flip_shotgun_magazine_tube.vmdl",
                      "models/weapons/vr_shotgun/vr_flip_shotgun_slider.vmdl" },
            -- (its own "muzzle" sits on a bone the body alone doesn't pose: the end of its barrel, in its frame)
            muzzle = Vector(8.6, 0, -0.3),
            fx = "particles/weapon_fx/muzzleflash_heavy_shotgun.vpcf", snd = "CombineShotgun.Fire" },
    [3] = { model = "models/weapons/w_ipistol/ipistol_wm.vmdl", vrModel = "models/weapons/vr_ipistol/vr_ipistol.vmdl", att = "gun_W",
            fx = "particles/weapon_fx/muzzleflash_player_rapidfire.vpcf", snd = "CombineSMG.Fire" },
    [4] = { model = "models/weapons/vr_alyxtool/alyx_tool.vmdl", att = "gun_H", onehand = true },
    [5] = { model = "models/weapons/vr_grenade/grenade_unarmed.vmdl", att = "gun_H", onehand = true },
    [6] = { model = "models/weapons/vr_xen_grenade/vr_xen_grenade.vmdl", att = "gun_H", onehand = true },
    [7] = { model = "models/weapons/vr_alyxhealth/vr_health_pen.vmdl", att = "gun_H", onehand = true },
    [8] = { model = "models/weapons/vr_flashlight/vr_flashlight.vmdl", att = "gun_H", onehand = true },
}
-- what her arm does with a one-handed gun (the graph's p_gun), and how long each of those clips takes
local G = { OFF = 0, DRAW = 1, LOW = 2, RAISE = 3, AIM = 4, LOWER = 5, RELOAD = 6, HOLSTER = 7,
    GRAB = 0.22,            -- into a draw: her hand closes on the gun at her hip
    STOW = 0.535,           -- into putting it away: the gun is back at her hip
    BLEND = 0.12,           -- the gun arm takes over from her own arm (and gives it back) this fast
}
G.LEN = { [G.DRAW] = 0.70, [G.RAISE] = 0.20, [G.LOWER] = 0.36, [G.RELOAD] = 1.50, [G.HOLSTER] = 0.78 }

local INTERP_MIN = 0.1      -- remote players are rendered this far behind their newest snapshot,
local INTERP_MAX = 0.35     -- more when their packets arrive unevenly
local EXTRAP = 0.25         -- how long we keep moving a player whose packets are late
local SMOOTH_POS = 0.045    -- time constants of the final position/yaw smoothing (s)
local SMOOTH_YAW = 0.06
local TELEPORT_DIST = 260   -- bigger jumps than this between snapshots aren't interpolated
local SEND_INTERVAL = 0.05  -- 20 Hz state updates
local HEARTBEAT = 0.5       -- resend state at least this often while standing still
local AIM_HOLD = 1.2        -- keep the gun raised this long after a shot
local ARM_TIME = 0.35       -- taking the SMG out / putting it away
local RELOAD_TIME = 2.4
-- The ground velocity (forward, left; units/s) of each gait's clips, going round from forward. The graph
-- (tools/avatar/avatar_graph.py) blends each gait's directions at these speeds; playback is then scaled to
-- the real speed.
local WALK_CLIPS = { { 48.1, 0 }, { 50, -50 }, { 0, -53 }, { -38.7, -38.7 }, { -65.6, 0 }, { -38.7, 38.7 }, { 0, 53 }, { 50, 50 } }
-- (the forward run is listed at 175 rather than its real 220, so a 140 u/s sprint plays it at 0.8: quicker steps)
local RUN_CLIPS = { { 175, 0 }, { 151.5, -151.5 }, { 0, -153.1 }, { -108.2, -108.3 }, { -173.5, 0 }, { -108.2, 108.2 },
    { 0, 153.1 }, { 151.5, 151.5 } }
local ARMED_CLIPS = { { 166.4, 0 }, { 104.2, -104.2 }, { 0, -154 }, { -89.4, -89.4 }, { -117.5, 0 }, { -87.8, 87.8 },
    { 0, 135.4 }, { 84.1, 84.1 } }
local CROUCH_CLIPS = { { 92.6, 0 }, { 83.5, -59.4 }, { -0.4, -71.8 }, { -58.7, -46 }, { -74.7, 0 }, { -39.8, 51.4 },
    { 0.9, 87 }, { 57.5, 51.6 } }
local RUN_FROM, WALK_FROM = 120, 110   -- sprinting (NoVR: 140 u/s, walking 92) - with some hysteresis
local ZONE_PAD = 12         -- leeway around changelevel trigger volumes
local ZONE_ARM = 64         -- a zone counts once you've been this far from it since the map loaded
local ZONE_SHOW = 90         -- a zone's outline and label fade in from about 2 m away...
local ZONE_FULL = 30         -- ...and are fully there this close
local MASK_PLAYERSOLID = 33636363
local ATTACH_FOLLOW = PATTACH_POINT_FOLLOW or 5

local IS_VR = not GlobalSys:CommandLineCheck("-novr")
local PROP_NAME = "amp_pp"  -- every prop the mod spawns; saves restore them, so they get cleaned up on load
local HUD_NAME = "amp_hud"
local TARGET_NAME = "amp_target"  -- + "_<player id>": the invisible npc_bullseye each avatar carries, so enemies go after it
local USE_RANGE = 75        -- NoVR's E reaches about this far (it caps player_use_radius at 60)
local PULL_RANGE = 650      -- gravity-glove pulls

---------------------------------------------------------------------------------------------------
-- helpers

local atan2 = math.atan2 or math.atan

local function fmt(n) return string.format("%.1f", n) end

function A.Emit(...)
    local parts = { ... }
    for i = 1, #parts do parts[i] = tostring(parts[i]) end
    print("[AMP]" .. table.concat(parts, " "))
end

local function displayName(s) return (string.gsub(s or "?", "_", " ")) end

local function angleDiff(a, b)
    local d = (a - b) % 360
    if d > 180 then d = d - 360 end
    return d
end

local function lerpAngle(a, b, f) return a + angleDiff(b, a) * f end

local function bit(flags, n) return math.floor(flags / n) % 2 == 1 end

local function killEnt(e)
    if not (e and IsValidEntity(e)) then return end
    if e.GetMoveParent and e:GetMoveParent() ~= nil and e.SetParent then
        pcall(e.SetParent, e, nil, "")
    end
    pcall(e.Kill, e)
end

local function vecStr(v) return fmt(v.x) .. " " .. fmt(v.y) .. " " .. fmt(v.z) end

function A.SafeKill(e) killEnt(e) end
function A.VecStr(v) return vecStr(v) end
function A.EscHtml(s)
    return (tostring(s or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end
function A.SenderName(from)
    local pp = A.puppets and A.puppets[from]
    if pp and pp.name and pp.name ~= "" then return displayName(pp.name) end
    return "Player " .. tostring(from or "?")
end

local function weaponFromName(s)
    s = string.lower(s or "")
    if s:find("xen_grenade") or s:find("grenade_xen") or (s:find("xen") and s:find("grenade")) then return 6 end
    if s:find("shotgun") then return 2 end
    if s:find("rapidfire") or s:find("ipistol") or s:find("smg") then return 3 end
    if s:find("energygun") or s:find("pistol") or s:find("alyxgun") then return 1 end
    if s:find("multitool") or s:find("alyxtool") or s:find("alyx_tool") then return 4 end
    if s:find("grenade") and not s:find("xen") then return 5 end
    if s:find("health_pen") or s:find("healthvial") then return 7 end
    if s:find("flashlight") then return 8 end
    return 0
end

local VR_FLASHLIGHT_MAPS = {
    a2_headcrabs_tunnel = true, a2_drainage = true,
    a3_hotel_interior_rooftop = true, a3_distillery = true,
    a4_c17_tanker_yard = true, a4_c17_zoo = true,
}

local function entOwnedByHmd(e, p, hmd)
    local cur = e
    for _ = 1, 4 do
        cur = cur and cur.GetMoveParent and cur:GetMoveParent() or nil
        if not (cur and IsValidEntity(cur)) then return false end
        if cur == p or (hmd and cur == hmd) then return true end
    end
    return false
end

-- NoVR keeps its flashlight in flashlight_ent; in VR check local player ownership + dark-zone activation
local function localFlashlightOn(p)
    if not IS_VR then
        local e = rawget(_G, "flashlight_ent")
        return e ~= nil and IsValidEntity(e)
    end
    local hmd = p and p.GetHMDAvatar and p:GetHMDAvatar() or nil
    if not (hmd and IsValidEntity(hmd)) then return false end
    if A.vrFlashlight or VR_FLASHLIGHT_MAPS[A.map] then
        local f = Entities:FindByClassname(nil, "hlvr_flashlight_attachment")
        while f and IsValidEntity(f) do
            if entOwnedByHmd(f, p, hmd) and (A.map ~= "a2_headcrabs_tunnel" or A.vrFlashlight) then return true end
            f = Entities:FindByClassname(f, "hlvr_flashlight_attachment")
        end
    end
    local f2 = Entities:FindByClassname(nil, "item_hlvr_prop_flashlight")
    while f2 and IsValidEntity(f2) do
        if entOwnedByHmd(f2, p, hmd) then return true end
        f2 = Entities:FindByClassname(f2, "item_hlvr_prop_flashlight")
    end
    return false
end

local function localFeetAndView(p)
    local feet = p:GetOrigin()
    if IS_VR then
        local hmd = p:GetHMDAvatar()
        if hmd and IsValidEntity(hmd) then
            local h = hmd:GetOrigin()
            local ang = hmd:GetAngles()
            return Vector(h.x, h.y, feet.z), ang.y, ang.x, h.z - feet.z, ang.z
        end
    end
    local eye = p:EyePosition()
    local ang = p:EyeAngles()
    return feet, ang.y, ang.x, eye.z - feet.z, ang.z
end

-- Locate a VR player's rendered glove entity (hlvr_prop_renderable_glove), falling back to the
-- CPropVRHand entity itself. Accepts (hmd, handId), (player, handId), or (handId).
function VR.getGloveEnt(hmd, handId)
    if type(hmd) == "number" and handId == nil then
        handId = hmd
        local p = Entities:GetLocalPlayer()
        hmd = p and p.GetHMDAvatar and p:GetHMDAvatar() or nil
    elseif hmd and IsValidEntity(hmd) and not hmd.GetVRHand and hmd.GetHMDAvatar then
        hmd = hmd:GetHMDAvatar()
    end
    if not (hmd and IsValidEntity(hmd) and hmd.GetVRHand) then return nil end
    local hand = hmd:GetVRHand(handId)
    if not (hand and IsValidEntity(hand)) then return nil end
    local children = hand.GetChildren and hand:GetChildren()
    if children then
        for _, child in ipairs(children) do
            if child and IsValidEntity(child) and child:GetClassname() == "hlvr_prop_renderable_glove" then
                return child, hand
            end
        end
    end
    return hand, hand
end
A.GetVRHandEnt = VR.getGloveEnt

function VR.angMoved(a, b, tol)
    return math.abs(angleDiff(a.x, b.x)) > tol
        or math.abs(angleDiff(a.y, b.y)) > tol
        or math.abs(angleDiff(a.z, b.z)) > tol
end

function VR.clearOffEnt(pp)
    if not pp then return end
    killEnt(pp.offEnt)
    pp.offEnt, pp.offCode, pp.offParent = nil, nil, nil
end

function VR.clearBeam(pp, key)
    local b = pp and pp[key]
    if not b then return end
    if b.beam and IsValidEntity(b.beam) then
        DoEntFireByInstanceHandle(b.beam, "TurnOff", "", 0, nil, nil)
        killEnt(b.beam)
    end
    killEnt(b.a)
    killEnt(b.b)
    pp[key] = nil
end

function VR.setBeam(pp, key, on, p0, p1, tex, color, width, noise)
    if not on or not p0 or not p1 then
        VR.clearBeam(pp, key)
        return nil
    end
    local b = pp[key]
    if not (b and IsValidEntity(b.beam) and IsValidEntity(b.a) and IsValidEntity(b.b)
        and b.tex == tex and b.color == color) then
        VR.clearBeam(pp, key)
        local tagId = tostring(pp.id or pp.from or 0) .. "_" .. tostring(key)
        local aName = PROP_NAME .. "_b0_" .. tagId
        local bName = PROP_NAME .. "_b1_" .. tagId
        local a = SpawnEntityFromTableSynchronous("info_target", {
            targetname = aName, origin = vecStr(p0),
        })
        local bEnd = SpawnEntityFromTableSynchronous("info_target", {
            targetname = bName, origin = vecStr(p1),
        })
        local beam = SpawnEntityFromTableSynchronous("env_beam", {
            targetname = PROP_NAME,
            origin = vecStr(p0),
            LightningStart = aName,
            LightningEnd = bName,
            texture = tex,
            rendercolor = color,
            renderamt = "255",
            BoltWidth = tostring(width),
            NoiseAmplitude = tostring(noise),
            life = "0",
            spawnflags = "1",
        })
        if not (a and bEnd and beam) then
            killEnt(beam)
            killEnt(a)
            killEnt(bEnd)
            return nil
        end
        a:SetAbsOrigin(p0)
        bEnd:SetAbsOrigin(p1)
        b = { a = a, b = bEnd, beam = beam, tex = tex, color = color }
        pp[key] = b
    else
        b.a:SetAbsOrigin(p0)
        b.b:SetAbsOrigin(p1)
        b.beam:SetAbsOrigin(p0)
    end
    return b
end

function VR.destroyPin(pin)
    if not pin then return end
    killEnt(pin.panel)
    killEnt(pin.anchor)
    VR.clearBeam(pin, "beam")
end

function VR.clearPins()
    if A.pins then
        for k, pin in pairs(A.pins) do
            VR.destroyPin(pin)
            A.pins[k] = nil
        end
    end
    A.pins = {}
    VR.pinPrevX = false
end

function VR.setGGLock(info, locked)
    local primary = A.vrLeftPrimary and 0 or 1
    local hp = info and info.hand_is_primary
    local handId = (hp == false or hp == 0 or hp == "0") and (1 - primary) or primary
    VR.ggLocked[handId] = locked
end

function VR.addUpgradeBit(mask)
    if not mask or mask <= 0 then return end
    local cur = A.vrUpgrades or 0
    local m = 1
    while m <= 2048 do
        if bit(mask, m) and not bit(cur, m) then cur = cur + m end
        m = m * 2
    end
    A.vrUpgrades = cur
end

function VR.matchUpgradeStr(s, wCode)
    s = string.lower(s or "")
    if s == "" then return 0 end
    local m = 0
    local w = wCode or 0
    if w == 0 then w = weaponFromName(s) end
    if s:find("vr_alyxgun_attach_base") or (w == 1 and s:find("laser")) then m = m + 1 end
    if s:find("vr_alyxgun_hopper") or (s:find("hlvr_upgrade_hopper") and w ~= 2) or (w == 1 and s:find("hopper")) then m = m + 2 end
    if s:find("hlvr_weapon_upgrade_burst_fire") or s:find("vr_alyxgun_attach_shroud") or s:find("burstfire") or s:find("burst_fire") or (w == 1 and (s:find("burst") or s:find("shroud"))) then m = m + 4 end
    if s:find("vr_alyxgun_upgrade_decor") or (w == 1 and (s:find("reflex") or s:find("holo"))) or (w ~= 3 and s:find("reflex_sights")) then m = m + 8 end
    if s:find("shotgun_autoloader") or s:find("shotgun_hopper") or (w == 2 and (s:find("autoloader") or s:find("hopper"))) then m = m + 16 end
    if s:find("shotgun_grenade_attach_upgrade") or (s:find("shotgun") and s:find("grenade")) or (w == 2 and s:find("grenade")) then m = m + 32 end
    if s:find("shotgun_lasersight") or s:find("shotgun_laser") or (w == 2 and s:find("laser")) then m = m + 64 end
    if s:find("ipistol_holosight") or s:find("ipistol_rail") or (w == 3 and (s:find("reflex") or s:find("holo"))) then m = m + 128 end
    if s:find("rapidfire_laser") or s:find("ipistol_laser") or (w == 3 and s:find("laser")) then m = m + 256 end
    if s:find("rapidfire_extended_mag") or s:find("ipistol_powerpack") or s:find("vr_ipistol_mag_casing") or (w == 3 and (s:find("extended") or s:find("powerpack") or s:find("mag_casing"))) then m = m + 512 end
    return m
end

function VR.scanUpgrades(p)
    local prev = A.vrUpgrades or 0
    if not (p and IsValidEntity(p) and p.GetHMDAvatar) then return prev end
    local hmd = p:GetHMDAvatar()
    if not (hmd and IsValidEntity(hmd) and hmd.GetVRHand) then return prev end
    local primId = A.vrLeftPrimary and 0 or 1
    local hand = hmd:GetVRHand(primId)
    local att = hand and IsValidEntity(hand) and hand.GetHandAttachment and hand:GetHandAttachment() or nil
    if not (att and IsValidEntity(att)) then return prev end
    local attCls = att.GetClassname and att:GetClassname() or ""
    local attMdl = att.GetModelName and att:GetModelName() or ""
    local wCode = weaponFromName(attCls)
    if wCode == 0 then wCode = weaponFromName(attMdl) end
    if wCode == 0 then wCode = A.vrWeapon or 0 end
    if wCode < 1 or wCode > 3 then return prev end
    local function inspectEnt(e, depth)
        if not (e and IsValidEntity(e)) then return end
        local cls = e.GetClassname and e:GetClassname() or ""
        local mdl = e.GetModelName and e:GetModelName() or ""
        local m1 = VR.matchUpgradeStr(cls, wCode)
        if m1 > 0 then VR.addUpgradeBit(m1) end
        local m2 = VR.matchUpgradeStr(mdl, wCode)
        if m2 > 0 then VR.addUpgradeBit(m2) end
        if depth < 2 and e.GetChildren then
            for _, ch in ipairs(e:GetChildren() or {}) do
                inspectEnt(ch, depth + 1)
            end
        end
    end
    inspectEnt(att, 0)
    local cur = A.vrUpgrades or 0
    if not bit(prev, 1) and bit(cur, 1) and not A.vrLaserOff then
        A.vrLaser = true
    end
    return cur
end

function VR.handItemCode(p, handId)
    if not (p and IsValidEntity(p)) then return 0 end
    local hmd = p.GetHMDAvatar and p:GetHMDAvatar()
    local glove, hand
    if hmd and IsValidEntity(hmd) then
        glove, hand = VR.getGloveEnt(hmd, handId)
    end
    if hand and IsValidEntity(hand) and hand.GetHandAttachment then
        local att = hand:GetHandAttachment()
        if att and IsValidEntity(att) then
            local code = weaponFromName(att.GetClassname and att:GetClassname() or "")
            if code == 0 and att.GetModelName then code = weaponFromName(att:GetModelName()) end
            if code ~= 0 then return code end
        end
    end
    if A.World and A.World.GetVRHandItemClass then
        local cls = A.World.GetVRHandItemClass(handId)
        if cls then
            local code = weaponFromName(cls)
            if code ~= 0 then return code end
        end
    end
    if hand and IsValidEntity(hand) then
        local f = Entities:FindByClassname(nil, "item_hlvr_prop_flashlight")
        while f and IsValidEntity(f) do
            local par = f:GetMoveParent()
            if par and IsValidEntity(par) then
                if par == hand or par == glove or (par.GetMoveParent and par:GetMoveParent() == hand) then
                    return 8
                end
            end
            f = Entities:FindByClassname(f, "item_hlvr_prop_flashlight")
        end
    end
    return 0
end

function VR.readOffItem(p)
    local offId = 1 - (A.vrLeftPrimary and 0 or 1)
    return VR.handItemCode(p, offId)
end

function VR.readHands(p)
    local hmd = p and p.GetHMDAvatar and p:GetHMDAvatar()
    if not (hmd and IsValidEntity(hmd)) then return nil end
    local lEnt = VR.getGloveEnt(hmd, 0)
    local rEnt = VR.getGloveEnt(hmd, 1)
    if not lEnt and not rEnt then return nil end
    local lPos, lAng, rPos, rAng = VR.ZERO_VEC, VR.ZERO_ANG, VR.ZERO_VEC, VR.ZERO_ANG
    local hflags = 0
    if lEnt then
        lPos, lAng = lEnt:GetAbsOrigin(), lEnt:GetAngles()
        hflags = hflags + 1
    end
    if rEnt then
        rPos, rAng = rEnt:GetAbsOrigin(), rEnt:GetAngles()
        hflags = hflags + 2
    end
    if A.vrLeftPrimary then hflags = hflags + 4 end
    local upFlags = VR.scanUpgrades(p)
    local offItem = VR.readOffItem(p)
    local w = A.vrWeapon or 0
    if w == 0 then w = VR.handItemCode(p, A.vrLeftPrimary and 0 or 1) end
    local laserOn = (w == 1 and A.vrLaser)
        or (w == 2 and bit(upFlags, 64))
        or (w == 3 and bit(upFlags, 256))
    if laserOn then hflags = hflags + 8 end
    return lPos, lAng, rPos, rAng, hflags, offItem, upFlags
end

-- In VR your head is as high as it really is. Everyone else sees VR players at NoVR's standing eye height
-- instead, with their own crouches and jumps on top, so all players look the same height. A VR player's
-- standing height is learnt from how high they hold their head: the lowest point of the last moment (so
-- a jump doesn't count), and of those the top few, which leaves out the time spent crouching. Holding the
-- head higher than that corrects it at once; it only comes down after minutes lower (sat down for good).
local STAND_EYE = 64        -- NoVR's standing eye height
local STAND_HOLD = 0.7      -- a head height counts once it's been held this long (s): longer than a jump
local STAND_MEMORY = 60     -- half-life of what's been seen (s)
local STAND_SHARE = 0.1     -- the standing height: the top this share of the held heights

local function vrEyeHeight(h, now)
    local c = A.stand
    if not c or now < c.last then
        -- (a level load restarts the clock; what we know about the player stays)
        c = { samples = {}, bins = c and c.bins or {}, total = c and c.total or 0, height = c and c.height, last = now }
        A.stand = c
    end
    local s = c.samples
    if #s == 0 or now - s[#s].t >= 0.05 then s[#s + 1] = { t = now, h = h } end
    while #s > 1 and s[1].t < now - STAND_HOLD do table.remove(s, 1) end
    if now - c.last >= 0.2 and now - s[1].t >= STAND_HOLD - 0.1 then
        local held = h
        for i = 1, #s do held = math.min(held, s[i].h) end
        local bin = math.max(0, math.min(120, math.floor(held + 0.5)))
        if c.height and bin > c.height + 2 then
            -- held higher than we thought they stand: they do stand that high
            c.total = 0
            for k, w in pairs(c.bins) do
                if k < bin then c.bins[k] = nil else c.total = c.total + w end
            end
        end
        local keep = 0.5 ^ ((now - c.last) / STAND_MEMORY)
        for k, w in pairs(c.bins) do c.bins[k] = w * keep end
        c.bins[bin] = (c.bins[bin] or 0) + 1
        c.total = c.total * keep + 1
        local need, sum = c.total * STAND_SHARE, 0
        for k = 120, 0, -1 do
            sum = sum + (c.bins[k] or 0)
            if sum >= need then
                c.height = k
                break
            end
        end
        c.last = now
    end
    if not c.height then return STAND_EYE end  -- (until there's a first height: take them for standing)
    return math.min(math.max(STAND_EYE + h - c.height, 0), STAND_EYE + 36)
end

---------------------------------------------------------------------------------------------------
-- (re)initialisation: this file runs again on every map load and every launcher attach

local function destroyPuppetEnts(pp)
    killEnt(pp.light)
    pp.light, pp.lightOn = nil, nil
    killEnt(pp.tag)
    killEnt(pp.tagAnchor)
    pp.tag, pp.tagAnchor, pp.tagMsg, pp.tagScale, pp.tagHidden, pp.tagCheck = nil, nil, nil, nil, nil, nil
    killEnt(pp.target)
    pp.target = nil
    for _, part in ipairs(pp.weaponParts or {}) do killEnt(part) end
    killEnt(pp.weaponEnt)
    pp.weaponParts, pp.weaponParent, pp.weaponUpFlags, pp.weaponVrModel = nil, nil, nil, nil
    VR.clearOffEnt(pp)
    VR.clearBeam(pp, "laserBeam")
    VR.clearBeam(pp, "tetherBeam0")
    VR.clearBeam(pp, "tetherBeam1")
    pp.tethers = nil
    killEnt(pp.lhand)
    killEnt(pp.rhand)
    killEnt(pp.head)
    pp.lhand, pp.rhand, pp.head = nil, nil, nil
    pp.lRenderPos, pp.lRenderAng, pp.rRenderPos, pp.rRenderAng = nil, nil, nil, nil
    pp.alyxAlpha, pp.hflags, pp.vrLaser, pp.offItem, pp.upFlags, pp.lhandAlpha, pp.rhandAlpha = nil, nil, nil, nil, nil, nil, nil
    killEnt(pp.alyx)
    if type(pp.rig) == "table" then killEnt(pp.rig) end
    if pp.rigs then for _, r in pairs(pp.rigs) do killEnt(r) end end  -- from older versions of this file
    pp.weaponEnt, pp.alyx, pp.rigs, pp.rig, pp.seq = nil, nil, nil, nil, nil
    pp.weaponCode, pp.placed, pp.phase, pp.gp, pp.heldCode = nil, nil, nil, nil, nil
end

if A.puppets then
    for _, pp in pairs(A.puppets) do destroyPuppetEnts(pp) end
end
VR.clearPins()
if A.VRPanel and A.VRPanel.Destroy then pcall(A.VRPanel.Destroy) end
if A.Stations and A.Stations.Reset then pcall(A.Stations.Reset) end
if A.Assist and A.Assist.Reset then pcall(A.Assist.Reset) end
if A.Coop and A.Coop.Reset then pcall(A.Coop.Reset) end
for _, id in ipairs(A.listeners or {}) do StopListeningToGameEvent(id) end

A.puppets = {}
A.listeners = {}
A.dimmed = nil
A.cfg = A.cfg or {}
A.zones = {}
A.zoneArmed = {}
-- level-change triggers the map has switched on since it loaded (zones.lua "after"), by zone key
if not (A.zoneOn and A.zoneOn.map == GetMapName()) then A.zoneOn = { map = GetMapName() } end
A.zoneHooked = {}
A.zoneStatus = nil
A.myZone = nil
A.feed = {}
A.feedDirty = true
A.hint = nil
A.nextHint = 0
A.nextHintRefresh = 0
A.ready = false
A.transitioning = false
A.levelChangeStarted = false
A.handlers = {}
A.lastSend = -100
A.lastSent = nil
A.lastHandSend = -100
A.lastHandSent = nil
A.lastShotEmit = -100
A.vrWeapon = A.vrWeapon or 0
A.vrFlashlight = A.vrFlashlight or false
A.vrLeftPrimary = A.vrLeftPrimary or false
A.vrLaser = A.vrLaser or false
A.vrLaserOff = A.vrLaserOff or false
A.vrUpgrades = A.vrUpgrades or 0
A.vrReloadUntil = 0
A.vrTeleporting = false
A.vm = nil
A.vmSeq, A.vmCycle = nil, nil
A.nextVmScan = 0
A.nextZoneCheck = 0
A.nextZoneScan = 0
A.nextGate = 0
A.nextHud = 0
A.map = GetMapName()

local function mpActive() return A.cfg.mp == "1" end
-- the launcher's settings menu switches these (amp_cfg <key> 0/1); all on unless switched off
local function shown(key) return A.cfg[key] ~= "0" end

-- stop drawing (and clear what's on screen) before a save or level loads; r_showdebugoverlays is a
-- different thing (the render system's debug views) and stays off
function A.HideOverlays()
    A.unloading = true
    if A.VRPanel and A.VRPanel.Close then pcall(A.VRPanel.Close, true) end
    if A.Stations and A.Stations.Reset then pcall(A.Stations.Reset) end
    if A.Assist and A.Assist.Reset then pcall(A.Assist.Reset) end
    if A.Coop and A.Coop.Reset then pcall(A.Coop.Reset) end
    for _, pp in pairs(A.puppets or {}) do
        VR.clearBeam(pp, "laserBeam")
        VR.clearBeam(pp, "tetherBeam0")
        VR.clearBeam(pp, "tetherBeam1")
        pp.tethers = nil
    end
    VR.clearPins()
    VR.nextPinAt = 0
    SendToConsole("ent_clear_debug_overlays")
    SendToConsole("cl_ent_clear_debug_overlays")
end
A.isVR = IS_VR

DoIncludeScript("alyxmp/world.lua", nil)
DoIncludeScript("alyxmp/zones.lua", nil)
DoIncludeScript("alyxmp/vrpanel.lua", nil)
DoIncludeScript("alyxmp/stations.lua", nil)
DoIncludeScript("alyxmp/assist.lua", nil)
DoIncludeScript("alyxmp/coop.lua", nil)

---------------------------------------------------------------------------------------------------
-- HUD: the engine's screen-text overlay, set in Half-Life: Alyx's own UI typeface (Raju, from its
-- Panorama fonts) and kept as quiet as the game's own menus: white type, small caps labels, no boxes

local HUD = {
    FEED_LINES  = 6,
    FEED_TIME   = 12,
    FONT        = "Raju",
    CHAR_W      = 0.37,           -- Raju's average advance, in font sizes (for centring); bold runs wider
    CHAR_W_BOLD = 0.39,
    WHITE       = { 255, 255, 255 },
    DIM         = { 200, 204, 208 },
    ACCENT      = { 255, 199, 92 },
}

-- the launcher tells us the game window's size (amp_cfg sw / sh); the overlay works in pixels
local function screenSize()
    return tonumber(A.cfg.sw or "") or 1920, tonumber(A.cfg.sh or "") or 1080
end

-- font sizes are given for 1080p and scale with the window height
local function px(n)
    local _, h = screenSize()
    return math.floor(n * h / 1080 + 0.5)
end

local function screenText(x, y, text, size, bold, c, alpha, dur)
    DebugScreenTextPretty(math.floor(x + 0.5), math.floor(y + 0.5), 0, text, c[1], c[2], c[3], alpha or 255, dur,
        A.cfg.font or HUD.FONT, size, bold)
end

local function textWidth(text, size, bold)
    return #text * size * (tonumber(A.cfg.charw or "") or (bold and HUD.CHAR_W_BOLD or HUD.CHAR_W))
end

local function centerText(y, text, size, bold, c, alpha, dur)
    local w = screenSize()
    screenText(w / 2 - textWidth(text, size, bold) / 2, y, text, size, bold, c, alpha, dur)
end

-- where a point in the world lands on the NoVR player's screen (nil when behind them)
local function viewBasis(ang)
    local pr, yr = math.rad(ang.x), math.rad(ang.y)
    local cp, sp, cy, sy = math.cos(pr), math.sin(pr), math.cos(yr), math.sin(yr)
    return Vector(cp * cy, cp * sy, -sp), Vector(sy, -cy, 0), Vector(sp * cy, sp * sy, cp)
end

local function toScreen(eye, fwd, right, up, world)
    local d = world - eye
    local z = d:Dot(fwd)
    if z < 4 then return nil end
    local w, h = screenSize()
    -- like Source's fov_desired: the horizontal field of view of a 4:3 picture, wider screens see more
    local tanV = math.tan(math.rad(Convars:GetFloat("fov_desired") or 90) / 2) * 0.75
    local tanH = tanV * w / h
    return w / 2 + d:Dot(right) / z / tanH * (w / 2), h / 2 - d:Dot(up) / z / tanV * (h / 2), z
end

--- A line in the chat feed on the left of the screen.
function A.Feed(text, note)
    table.insert(A.feed, { text = text, t = Time(), note = note })
    while #A.feed > HUD.FEED_LINES do table.remove(A.feed, 1) end
end

function A.Note(text) A.Feed(text, true) end

local function drawFeed(now, dur)
    local keep = {}
    for _, f in ipairs(A.feed) do if now - f.t < HUD.FEED_TIME then table.insert(keep, f) end end
    A.feed = keep
    if not shown("feed") then return end
    local _, h = screenSize()
    local size, step = px(22), px(28)
    local y = h * 0.74 - #keep * step
    for _, f in ipairs(keep) do
        -- fade out over the last two seconds
        local alpha = math.floor(255 * math.min(1, (HUD.FEED_TIME - (now - f.t)) / 2))
        screenText(px(32), y, f.text, size, false, f.note and HUD.ACCENT or HUD.WHITE, alpha, dur)
        y = y + step
    end
end

local function drawRoster(p, dur)
    local x, y = px(32), px(30)
    local count = 1
    for _ in pairs(A.puppets) do count = count + 1 end
    screenText(x, y, "PLAYERS  " .. count, px(15), true, HUD.DIM, 210, dur)
    -- (alone there's no chat; IS_VR has neither)
    local keys = mpActive() and "Y  CHAT      ESC  SETTINGS      /HELP" or "ESC  SETTINGS"
    if not IS_VR then screenText(x + px(110), y, keys, px(15), false, HUD.DIM, 150, dur) end
    y = y + px(26)
    -- you, then the others
    if A.cfg.me then
        screenText(x, y, displayName(A.cfg.me), px(21), false, HUD.ACCENT, 235, dur)
        y = y + px(27)
    end
    for _, pp in pairs(A.puppets) do
        screenText(x, y, displayName(pp.name), px(21), false, HUD.WHITE, 235, dur)
        local info
        if pp.map and pp.map ~= A.map then
            info = pp.map
        elseif pp.renderPos and p then
            info = string.format("%d m", math.floor((pp.renderPos - p:GetOrigin()):Length() / 39.37 + 0.5))
        end
        if info then screenText(x + px(200), y + px(3), info, px(17), false, HUD.DIM, 190, dur) end
        y = y + px(27)
    end
end

local function drawHud(now, p)
    local dur = 0.3
    if shown("list") then drawRoster(p, dur) end
    drawFeed(now, dur)

    if A.myZone and mpActive() then
        local st = A.zoneStatus
        local title, sub = "LOADING ZONE", "Waiting for the other players"
        if A.transitioning then
            title, sub = "LOADING", "Everyone is here"
        elseif st and st.id == A.myZone then
            sub = string.format("%d of %d ready", st.ready, st.total)
            if st.waiting ~= "" then sub = sub .. "   \194\183   waiting for " .. displayName(st.waiting) end
        end
        local _, h = screenSize()
        centerText(h * 0.15, title, px(30), true, HUD.WHITE, 245, dur)
        centerText(h * 0.15 + px(40), sub, px(21), false, HUD.DIM, 220, dur)
    end
end

---------------------------------------------------------------------------------------------------
-- crosshair hint: what NoVR's E key would do with the thing you're looking at

local USE_CLASSES = {
    func_button = true, func_physical_button = true, func_rot_button = true, prop_animinteractable = true,
    prop_door_rotating = true, prop_door_rotating_physics = true, prop_hlvr_crafting_station_console = true,
    item_health_station_charger = true, item_combine_tank_locker = true, info_hlvr_holo_hacking_plug = true,
    hlvr_piano = true, prop_reviver_heart = true,
}
local PICKUP_CLASSES = { prop_physics = true, prop_physics_override = true, prop_physics_multiplayer = true, prop_physics_interactive = true }
local USE_WORDS = { "button", "switch", "lever", "door", "crank", "wheel", "drawer", "lid", "hatch", "handle", "plug", "socket", "ladder", "console", "panel", "valve", "lock", "window" }

local function eyeForward(ang)
    local p, y = math.rad(ang.x), math.rad(ang.y)
    return Vector(math.cos(p) * math.cos(y), math.cos(p) * math.sin(y), -math.sin(p))
end

local function massOf(e)
    local ok, mass = pcall(function() return e:GetMass() end)
    return ok and mass or 0
end

local function aimTrace(p, eye, dir, size)
    local tr = { startpos = eye, endpos = eye + dir * PULL_RANGE, ignore = p, mask = 33636363 }
    if size then
        tr.min = Vector(-size, -size, -size)
        tr.max = Vector(size, size, size)
        TraceHull(tr)
    else
        TraceLine(tr)
    end
    local e = tr.enthit
    if not tr.hit or not e or not IsValidEntity(e) then return nil end
    local class = e:GetClassname()
    if class == "worldent" or class == "player" then return nil end
    return e, class, tr.pos
end

local function interactLabel(p)
    if p:GetHealth() <= 0 then return nil end
    local eye = p:EyePosition()
    local dir = eyeForward(p:EyeAngles())
    -- small things (ammo clips, resin) are easy to miss with a ray, so also try a thin box
    local e, class, hitPos = aimTrace(p, eye, dir, 4)
    if not e then e, class, hitPos = aimTrace(p, eye, dir, nil) end
    if not e then return nil end
    local name = string.lower(e:GetName() or "")
    if name == PROP_NAME then return nil end
    local dist = (hitPos - eye):Length()
    local item = class:sub(1, 5) == "item_"
    local physics = PICKUP_CLASSES[class]
    if dist <= USE_RANGE then
        if item then return "[E]  PICK UP" end
        if physics then return massOf(e) <= 35 and "[E]  PICK UP" or nil end
        if USE_CLASSES[class] or class:find("door", 1, true) then return "[E]  USE" end
        if class == "prop_dynamic" then
            for _, w in ipairs(USE_WORDS) do if name:find(w, 1, true) then return "[E]  USE" end end
        end
        return nil
    end
    -- further away the gravity gloves can pull light things
    if (item or physics) and p:Attribute_GetIntValue("gravity_gloves", 0) == 1 and massOf(e) <= 15 then
        return "[E]  PULL"
    end
    return nil
end

local function updateHint(now, p)
    if IS_VR or now < A.nextHint or not shown("dot") then return end
    A.nextHint = now + 0.1
    A.hint = interactLabel(p)
    if A.hint then
        -- a dot in the middle of NoVR's crosshair, in the crosshair's colour; the glyph's centre sits
        -- about a quarter of its size right of where it's drawn
        local w, h = screenSize()
        local size = px(14)
        DebugScreenTextPretty(math.floor(w / 2 - size * 0.24 + 0.5), math.floor(h / 2 + 0.5), 0, "\226\151\143",
            254, 207, 64, 255, 0.12, "", size, false)
    end
end

---------------------------------------------------------------------------------------------------
-- remote players

local function spawnProp(model, pos, seq)
    return SpawnEntityFromTableSynchronous("prop_dynamic", {
        targetname = PROP_NAME,
        model = model,
        origin = vecStr(pos),
        DefaultAnim = seq,
        solid = 0,
    })
end

-- The rig is a generic_actor (an NPC without AI, which Valve made for custom characters): props run
-- their animation graphs on the client only, where Lua can't set the graph's parameters.
local function buildPuppet(pp, pos)
    pp.rig = SpawnEntityFromTableSynchronous("generic_actor", {
        targetname = PROP_NAME, model = RIG_MODEL, origin = vecStr(pos), DisableCollisions = "1",
    })
    pp.rig:SetRenderAlpha(0)
    pp.alyx = spawnProp(MODEL_ALYX, pos, nil)
    pp.alyx:FollowEntity(pp.rig, true)
    pp.gp, pp.heldCode, pp.armed, pp.aim, pp.crouchW, pp.reloadW, pp.gait, pp.dir = {}, 0, 0, 0, 0, 0, 0, { 1, 0 }
    pp.gst, pp.gt0, pp.oneCode, pp.gunSent = G.OFF, Time(), 0, nil
    pp.alyxAlpha, pp.weaponParent = 255, nil
end

local function puppetValid(pp)
    return type(pp.rig) == "table" and IsValidEntity(pp.rig) and pp.alyx ~= nil and IsValidEntity(pp.alyx)
end

local function getPuppet(id)
    local pp = A.puppets[id]
    if not pp then
        pp = { id = id, name = "Player" .. id, snaps = {}, handSnaps = {}, vel = Vector(0, 0, 0), speed = 0, weapon = 0, lastShot = -100 }
        A.puppets[id] = pp
    end
    return pp
end

local function removePuppet(id)
    if A.pins and A.pins[id] then
        VR.destroyPin(A.pins[id])
        A.pins[id] = nil
    end
    if A.Assist and A.Assist.RemovePeer then pcall(A.Assist.RemovePeer, id) end
    if A.Coop and A.Coop.RemovePeer then pcall(A.Coop.RemovePeer, id) end
    local pp = A.puppets[id]
    if not pp then return end
    destroyPuppetEnts(pp)
    A.puppets[id] = nil
end

local function hidePuppet(pp)
    destroyPuppetEnts(pp)
    pp.snaps = {}
    pp.off = nil
    pp.handSnaps = {}
    pp.handOff, pp.handMap, pp.handJitter, pp.handInterp, pp.handRecvAt = nil, nil, nil, nil, nil
    pp.renderPos, pp.renderYaw = nil, nil
end

-- a graph parameter, sent only when it changed
local function setParam(pp, name, v)
    local last = pp.gp[name]
    if last and math.abs(last - v) < 0.005 then return end
    pp.gp[name] = v
    pp.rig:SetGraphParameterFloat(name, v)
end

local function trigger(pp, name)
    pp.rig:SetGraphParameterBool(name, true)
end

local function approach(v, target, step)
    if v < target then return math.min(v + step, target) end
    return math.max(v - step, target)
end

local GUNS = {}

function GUNS.smooth(u)
    u = math.min(math.max(u, 0), 1)
    return u * u * (3 - 2 * u)
end

function GUNS.attach(pp, ent, code, vrHand)
    local w = WEAPONS[code]
    if not (ent and IsValidEntity(ent) and w) then return end
    local parent = (vrHand and IsValidEntity(vrHand)) and vrHand or pp.rig
    local att = (parent == vrHand) and "" or w.att
    if pp.weaponParent == parent then return end
    ent:SetParent(parent, att)
    ent:SetLocalOrigin(VR.ZERO_VEC)
    ent:SetLocalAngles(0, 0, 0)
    pp.weaponParent = parent
end

function GUNS.spawn(pp, code, vrHand, upFlags, useVrModel)
    local w = WEAPONS[code]
    local parent = (vrHand and IsValidEntity(vrHand)) and vrHand or pp.rig
    local origin = vecStr(parent:GetAbsOrigin())
    local model = (useVrModel and w.vrModel) or w.model
    local e = SpawnEntityFromTableSynchronous("prop_dynamic_override", {
        targetname = PROP_NAME, model = model, origin = origin, solid = 0,
    })
    if e then
        pp.weaponParent = nil
        GUNS.attach(pp, e, code, vrHand)
        pp.weaponParts = {}
        for _, m in ipairs(w.parts or {}) do
            local part = SpawnEntityFromTableSynchronous("prop_dynamic_override", {
                targetname = PROP_NAME, model = m, origin = origin, solid = 0,
            })
            if part then
                part:SetParent(e, "")
                part:SetLocalOrigin(VR.ZERO_VEC)
                part:SetLocalAngles(0, 0, 0)
                table.insert(pp.weaponParts, part)
            end
        end
        local upgrades = upFlags and upFlags > 0 and VR.UPGRADES[code] or nil
        if upgrades then
            for _, u in ipairs(upgrades) do
                if bit(upFlags, u.bit) then
                    for _, m in ipairs(u.models) do
                        local part = SpawnEntityFromTableSynchronous("prop_dynamic_override", {
                            targetname = PROP_NAME, model = m, origin = origin, solid = 0,
                        })
                        if part then
                            local ok = pcall(part.SetParent, part, e, "!bonemerge")
                            if not ok or (part.GetMoveParent and part:GetMoveParent() ~= e) then
                                part:SetParent(e, "")
                            end
                            part:SetLocalOrigin(VR.ZERO_VEC)
                            part:SetLocalAngles(0, 0, 0)
                            table.insert(pp.weaponParts, part)
                        end
                    end
                end
            end
        end
    end
    return e
end

-- the gun/item in her hand: `code`, or none (0); when `vrHand` is active, parents directly to the VR glove
function GUNS.hold(pp, code, vrHand, upFlags)
    upFlags = upFlags or 0
    local w = WEAPONS[code]
    local useVrModel = (vrHand and IsValidEntity(vrHand) and w and w.vrModel ~= nil) and true or false
    local ent = pp.weaponEnt
    if ent and (not IsValidEntity(ent) or pp.weaponCode ~= code
        or (pp.weaponUpFlags or 0) ~= upFlags or (pp.weaponVrModel == true) ~= useVrModel) then
        for _, part in ipairs(pp.weaponParts or {}) do killEnt(part) end
        killEnt(ent)
        pp.weaponEnt, pp.weaponCode, pp.weaponParts, pp.weaponParent = nil, nil, nil, nil
        pp.weaponUpFlags, pp.weaponVrModel = nil, nil
    end
    if code ~= 0 and w then
        if not pp.weaponEnt then
            pp.weaponEnt, pp.weaponCode = GUNS.spawn(pp, code, vrHand, upFlags, useVrModel), code
            pp.weaponUpFlags, pp.weaponVrModel = upFlags, useVrModel
        else
            GUNS.attach(pp, pp.weaponEnt, code, vrHand)
        end
    end
end

function GUNS.set(pp, st, now)
    pp.gst, pp.gt0 = st, now
    if pp.gunSent ~= st then
        pp.gunSent = st
        pp.rig:SetGraphParameterInt("p_gun", st)
    end
end

-- A one-handed gun (pistol, shotgun): her own body, with our clips of her gun arm on top, one after the other
-- (each starts where the one before ends). Returns the gun in her hand.
function GUNS.oneHand(pp, now, want, reloading)
    local st, el = pp.gst, now - pp.gt0
    local one = WEAPONS[want] and WEAPONS[want].onehand
    local keep = one and want == pp.oneCode
    local aimed = now - pp.lastShot < AIM_HOLD
    if reloading and not pp.reloadPrev then pp.reloadPending = true end
    if st == G.OFF then
        pp.reloadPending = false
        if one and pp.armed == 0 then
            pp.oneCode = want
            GUNS.set(pp, G.DRAW, now)
        end
    elseif st == G.DRAW then
        if el >= G.LEN[G.DRAW] then GUNS.set(pp, G.LOW, now) end
    elseif st == G.LOW then
        if not keep then GUNS.set(pp, G.HOLSTER, now)
        elseif pp.reloadPending then
            pp.reloadPending = false
            GUNS.set(pp, G.RELOAD, now)
        elseif aimed then GUNS.set(pp, G.RAISE, now) end
    elseif st == G.RAISE then
        if el >= G.LEN[G.RAISE] then GUNS.set(pp, G.AIM, now) end
    elseif st == G.AIM then
        if not keep or pp.reloadPending or not aimed then GUNS.set(pp, G.LOWER, now) end
    elseif st == G.LOWER or st == G.RELOAD then
        if el >= G.LEN[st] then GUNS.set(pp, G.LOW, now) end
    elseif st == G.HOLSTER then
        if el >= G.LEN[G.HOLSTER] then
            GUNS.set(pp, G.OFF, now)
            pp.oneCode = 0
        end
    end
    st, el = pp.gst, now - pp.gt0
    -- her gun arm over her own: in as a draw starts, out as putting it away ends; her left arm around a reload
    local w = 0
    if st == G.DRAW then w = GUNS.smooth(el / G.BLEND)
    elseif st == G.HOLSTER then w = GUNS.smooth((G.LEN[G.HOLSTER] - el) / G.BLEND)
    elseif st ~= G.OFF then w = 1 end
    setParam(pp, "p_onehand", w)
    setParam(pp, "p_reload_l", st == G.RELOAD and GUNS.smooth(math.min(el, G.LEN[G.RELOAD] - el) / G.BLEND) or 0)
    local inHand = (st == G.DRAW and el >= G.GRAB) or (st == G.HOLSTER and el < G.STOW)
        or (st ~= G.OFF and st ~= G.DRAW and st ~= G.HOLSTER)
    return inHand and pp.oneCode or 0
end

-- The SMG: the graph goes over to the combine soldier's animations (both hands on the gun); the gun shows
-- once that's all the way in (her own animations leave the weapon bone well away from her hand).
-- Returns the gun in her hand.
function GUNS.twoHand(pp, now, dt, want, reloading)
    local smg = WEAPONS[want] and not WEAPONS[want].onehand and pp.gst == G.OFF
    if smg then pp.heldCode = want end
    pp.armed = approach(pp.armed, smg and 1 or 0, dt / ARM_TIME)
    setParam(pp, "p_armed", pp.armed)
    if pp.armed == 0 then pp.heldCode = 0 end
    local show = pp.armed >= 0.97 and pp.heldCode ~= 0
    -- raised for a while after each shot, otherwise held low
    local aimed = show and now - pp.lastShot < AIM_HOLD
    pp.aim = approach(pp.aim, aimed and 1 or 0, dt / (aimed and 0.15 or 0.4))
    setParam(pp, "p_aim", pp.aim)
    -- reloading: the soldier's reload on her upper body
    if reloading and not pp.reloadPrev and show then
        trigger(pp, "p_reload")
        pp.reloadAt = now
    end
    local r = now - (pp.reloadAt or -100)
    local on = show and r < RELOAD_TIME
    pp.reloadW = approach(pp.reloadW, on and 1 or 0, dt / (on and 0.15 or 0.3))
    setParam(pp, "p_reload_w", pp.reloadW)
    return show and pp.heldCode or 0
end

-- Switching guns puts the one in her hand away first (the SMG and the others never overlap).
local function updateWeapon(pp, now, dt, want, reloading, vrHand, upFlags)
    if not WEAPONS[want] then want = 0 end
    if reloading and not pp.reloadPrev and want >= 1 and want <= 3 then
        local rsnd = (want == 1 and "Pistol.ClipInsert") or (want == 2 and "Shotgun.LoadShell") or "RapidFire.ClipAttached"
        local org = (pp.weaponEnt and IsValidEntity(pp.weaponEnt) and pp.weaponEnt:GetAbsOrigin())
            or (pp.rig and IsValidEntity(pp.rig) and pp.rig:GetAbsOrigin())
        if org then pcall(StartSoundEventFromPosition, rsnd, org) end
    end
    local two = GUNS.twoHand(pp, now, dt, want, reloading)
    local one = GUNS.oneHand(pp, now, want, reloading)
    pp.reloadPrev = reloading
    local code = (vrHand and IsValidEntity(vrHand)) and want or (one ~= 0 and one or two)
    GUNS.hold(pp, code, vrHand, upFlags)
end

-- Re-setting a bone-merge parent's transform every tick, even to the same values, stops the game
-- from drawing the merged Alyx model, so only touch it when it really moved. SetAbsOrigin, not
-- SetOrigin: SetOrigin counts as a teleport, which throws away the rig's animation smoothing, so while
-- it moved every tick its animation only showed the server's 10 Hz steps.
local function placeRig(pp, pos, yaw)
    local last = pp.placed
    if last and (last.pos - pos):Length() < 0.05 and math.abs(angleDiff(last.yaw, yaw)) < 0.05 then return end
    pp.rig:SetAbsOrigin(pos)
    pp.rig:SetAngles(0, yaw, 0)
    pp.placed = { pos = pos, yaw = yaw }
end

-- Where the direction (dx, dy) meets the outline through a gait's clip velocities: the graph plays that
-- point at the clips' own speed, which is its length.
local function onOutline(clips, dx, dy)
    local n = #clips
    for i = 1, n do
        local a, b = clips[i], clips[i % n + 1]
        local ex, ey = b[1] - a[1], b[2] - a[2]
        local den = ex * dy - ey * dx
        if math.abs(den) > 1e-6 then
            local t = -(a[1] * dy - a[2] * dx) / den
            if t >= -1e-4 and t <= 1 + 1e-4 then
                local x, y = a[1] + ex * t, a[2] + ey * t
                local s = x * dx + y * dy
                if s > 0 then return x, y, s end
            end
        end
    end
    return clips[1][1], clips[1][2], clips[1][1]
end

local function setGait(pp, clips, px, py, prate, dx, dy, speed)
    local x, y, s = onOutline(clips, dx, dy)
    setParam(pp, px, x)
    setParam(pp, py, y)
    setParam(pp, prate, math.min(speed / s, 3))
end

-- How far down she is goes by the player's eye height (VR players' is matched to NoVR's, see vrEyeHeight):
-- a VR player's half crouch is half of hers. A VR player's head over standing height (a real jump) lifts her.
local TAG_CFG = {
    CROUCH_FROM    = 60,     -- she starts to crouch below this eye height...
    CROUCH_FULL    = 44,     -- ...and is all the way down at this one (NoVR's crouch goes lower still)
    JUMP_FROM      = 66,     -- the eye height above which she leaves the ground
    JUMP_MAX       = 30,
    TARGET_CLEAR   = 64,     -- closer than this (sideways) and the target gets out of the way...
    TARGET_BACK    = 88,     -- ...and it comes back down once we're this far again
    TARGET_LIFT    = 150,    -- above the avatar's feet: over any standing (or jumping) player's head
    TAG_LAYOUT     = "file://{resources}/layout/alyxmp_nametag.xml",
    TAG_NEAR       = 100,    -- at this distance the tag has its own size; it scales with distance to keep its
    TAG_MIN        = 0.55,   -- apparent size (down to this much, for someone right next to you)
    TAG_LIFT       = 3,      -- the tag's middle this far over the head (at its own size)
    TAG_WALL_CHECK = 0.2,    -- how often we look for a wall between us and the tag
}

-- Movement: every gait plays in the direction she moves (relative to where she faces), as fast as she moves.
local function updateMovement(pp, dt, yaw, crouch)
    local y = math.rad(yaw)
    local cy, sy = math.cos(y), math.sin(y)
    local fwd = pp.vel.x * cy + pp.vel.y * sy
    local left = pp.vel.y * cy - pp.vel.x * sy
    local speed = math.sqrt(fwd * fwd + left * left)
    -- the direction is kept while stopping, so the legs don't turn on the spot as she slows down
    if speed > 8 then pp.dir = { fwd / speed, left / speed } end
    local dx, dy = pp.dir[1], pp.dir[2]
    setGait(pp, WALK_CLIPS, "p_wx", "p_wy", "p_wrate", dx, dy, speed)
    setGait(pp, RUN_CLIPS, "p_rx", "p_ry", "p_rrate", dx, dy, speed)
    setGait(pp, ARMED_CLIPS, "p_ax", "p_ay", "p_arate", dx, dy, speed)
    setGait(pp, CROUCH_CLIPS, "p_cx", "p_cy", "p_crate", dx, dy, speed)
    local sprinting = speed > (pp.gait > 0.5 and WALK_FROM or RUN_FROM)
    pp.gait = approach(pp.gait, sprinting and 1 or 0, dt / 0.25)
    setParam(pp, "p_gait", pp.gait)
    local moving = math.min(speed / 40, 1)
    setParam(pp, "p_move", moving)
    setParam(pp, "p_cmove", moving)
    pp.crouchW = approach(pp.crouchW, crouch, dt / 0.25)
    setParam(pp, "p_crouch", pp.crouchW)
end

local function fireEffects(pp, code)
    local w = WEAPONS[code]
    if not w or not w.fx or not w.snd or not puppetValid(pp) then return end
    local ent = pp.weaponEnt
    if not ent or not IsValidEntity(ent) then
        StartSoundEvent(w.snd, pp.rig)
        return
    end
    local fx
    if w.muzzle then
        local f, r, u = ent:GetForwardVector(), ent:GetRightVector(), ent:GetUpVector()
        fx = ParticleManager:CreateParticle(w.fx, PATTACH_CUSTOMORIGIN, ent)
        ParticleManager:SetParticleControl(fx, 0, ent:GetAbsOrigin() + f * w.muzzle.x - r * w.muzzle.y + u * w.muzzle.z)
        ParticleManager:SetParticleControlForward(fx, 0, f)
    else
        fx = ParticleManager:CreateParticle(w.fx, PATTACH_POINT_FOLLOW, ent)
        ParticleManager:SetParticleControlEnt(fx, 0, ent, PATTACH_POINT_FOLLOW, "muzzle", Vector(0, 0, 0), true)
    end
    ParticleManager:ReleaseParticleIndex(fx)
    StartSoundEvent(w.snd, ent)
end

-- NoVR's own flashlight (flashlight.lua) is a light_spot; remote players get an identical one
local FLASHLIGHT_KV = {
    enabled = "0", color = "255 255 255 255", brightness = "1", range = "700", castshadows = "1",
    shadowtexturewidth = "1024", shadowtextureheight = "1024", style = "0", fademindist = "0", fademaxdist = "6000",
    bouncescale = "1.0", renderdiffuse = "1", renderspecular = "1", directlight = "2", indirectlight = "0",
    attenuation1 = "0.0", attenuation2 = "1.0", innerconeangle = "10", outerconeangle = "32", lightcookie = "flashlight",
}

-- an invisible target at the avatar's chest: enemies in this game go after the other players too
-- Players never collide with each other. The bullseye's "not solid" flag doesn't keep it out of
-- player-sized traces, though, and NoVR's unstuck check would take a player standing against the avatar
-- for stuck and teleport them away (often through a wall). So while we're close to the avatar, its target
-- floats well above our heads; enemies near both of us go for us anyway.
local function updateTarget(pp, pos, eyeh, p)
    if p then
        local d = p:GetOrigin() - pos
        local side = math.sqrt(d.x * d.x + d.y * d.y)
        pp.targetLifted = math.abs(d.z) < 120 and side < (pp.targetLifted and TAG_CFG.TARGET_BACK or TAG_CFG.TARGET_CLEAR)
    end
    local at = pos + Vector(0, 0, pp.targetLifted and TAG_CFG.TARGET_LIFT or math.max(eyeh, 30) * 0.7)
    if not (pp.target and IsValidEntity(pp.target)) then
        -- it has to be damageable, or no enemy counts it as one (so it gets a lot of health instead)
        pp.target = SpawnEntityFromTableSynchronous("npc_bullseye", {
            targetname = TARGET_NAME .. "_" .. pp.id, origin = vecStr(at), health = 999999, minangle = "360",
            spawnflags = "65536",
        })
        -- the host learns who each enemy is after from what it hits (world.lua)
        if pp.target then pp.target:RedirectOutput("OnDamaged", "AMP_AvatarHit", pp.target) end
        return
    end
    pp.target:SetAbsOrigin(at)
end

-- In VR the name is a panel in the world (screen text never reaches the headset): our own Panorama layout
-- (panorama/layout/alyxmp_nametag, built by tools/nametag/build.py). It turns to face you, grows with
-- distance so it stays readable, and draws through walls - dimmer while one is in the way.
-- A world panel doesn't follow being moved itself, only its parent: it hangs off an anchor we move, turn
-- (around the vertical, the panel is stood up at spawn) and scale.
local function tagText(pp, dist)
    local label = A.EscHtml(displayName(pp.name))
    local st, hp, bleedLeft = nil, 100, 0
    if A.Coop and A.Coop.GetRemoteStatus then st, hp, bleedLeft = A.Coop.GetRemoteStatus(pp.id) end
    local prefix = ""
    if st == "down" or pp.coopState == "down" then
        prefix = bleedLeft > 0
            and string.format("<font color='#ff5544'>[DOWN %ds]</font> ", bleedLeft)
            or "<font color='#ff5544'>[DOWN]</font> "
    elseif st == "dead" then
        prefix = "<font color='#ff5544'>[DEAD]</font> "
    elseif pp.talking and (not pp.talkUntil or Time() <= pp.talkUntil) then
        prefix = "<font color='#6ee79c'>[MIC]</font> "
    elseif hp and hp < 75 then
        prefix = string.format("<font color='#ffaa33'>[%d%%]</font> ", math.floor(hp + 0.5))
    end
    if dist <= 15 then return prefix .. label end
    return string.format("%s%s<br><span class='Dist'>%d m</span>", prefix, label, math.floor(dist + 0.5))
end

local function worldTag(pp, head, dist, p)
    local eye = p:EyePosition()
    local msg = tagText(pp, dist)
    if not (pp.tag and IsValidEntity(pp.tag) and pp.tagAnchor and IsValidEntity(pp.tagAnchor)) then
        killEnt(pp.tag)
        killEnt(pp.tagAnchor)
        local d = head - eye
        pp.tagYaw = math.deg(atan2(d.y, d.x))
        pp.tagAnchor = SpawnEntityFromTableSynchronous("info_target", { targetname = PROP_NAME, origin = vecStr(head) })
        -- (world panels lie flat; the roll stands it up, facing us)
        pp.tag = SpawnEntityFromTableSynchronous("point_clientui_world_text_panel", {
            targetname = PROP_NAME, message = msg, dialog_layout_name = TAG_CFG.TAG_LAYOUT, width = "40", height = "12",
            panel_dpi = "32", horizontal_align = "1", vertical_align = "1", ignore_depth = "1", lit = "0",
            ignore_input = "1", exclude_from_save_games = "1", origin = vecStr(head),
            angles = string.format("0 %.1f 90", pp.tagYaw - 90),
        })
        if not (pp.tag and pp.tagAnchor) then return end
        pp.tag:SetParent(pp.tagAnchor, "")
        pp.tagMsg, pp.tagScale, pp.tagHidden = msg, 1, false
    elseif msg ~= pp.tagMsg then
        pp.tagMsg = msg
        DoEntFireByInstanceHandle(pp.tag, "SetMessage", msg, 0, nil, nil)
    end
    local scale = math.max(TAG_CFG.TAG_MIN, (head - eye):Length() / TAG_CFG.TAG_NEAR)
    if math.abs(scale - pp.tagScale) > 0.02 * scale then
        pp.tagScale = scale
        pp.tagAnchor:SetAbsScale(scale)
    end
    local at = head + Vector(0, 0, TAG_CFG.TAG_LIFT * pp.tagScale)
    local d = at - eye
    pp.tagAnchor:SetAbsOrigin(at)
    pp.tagAnchor:SetAngles(0, math.deg(atan2(d.y, d.x)) - pp.tagYaw, 0)
    local now = Time()
    if now >= (pp.tagCheck or 0) then
        pp.tagCheck = now + TAG_CFG.TAG_WALL_CHECK
        local tr = { startpos = eye, endpos = at, ignore = p }
        TraceLine(tr)
        local hidden = tr.hit == true and tr.fraction < 0.98
        if hidden ~= pp.tagHidden then
            pp.tagHidden = hidden
            DoEntFireByInstanceHandle(pp.tag, hidden and "AddCSSClass" or "RemoveCSSClass", "Occluded", 0, nil, nil)
        end
    end
end

-- the player's name over their head: on the NoVR screen in the HUD's type, in VR in the world
local function drawTag(pp, pos, eyeh, p)
    if not shown("tags") or not p then
        if pp.tag or pp.tagAnchor then
            killEnt(pp.tag)
            killEnt(pp.tagAnchor)
            pp.tag, pp.tagAnchor = nil, nil
        end
        return
    end
    local label = displayName(pp.name)
    local st, hp, bleedLeft = nil, 100, 0
    if A.Coop and A.Coop.GetRemoteStatus then st, hp, bleedLeft = A.Coop.GetRemoteStatus(pp.id) end
    if st == "down" then
        label = (bleedLeft > 0 and string.format("[DOWN %ds] ", bleedLeft) or "[DOWN] ") .. label
    elseif st == "dead" then
        label = "[DEAD] " .. label
    elseif pp.talking and (not pp.talkUntil or Time() <= pp.talkUntil) then
        label = "[MIC] " .. label
    elseif hp and hp < 75 then
        label = string.format("[%d%%] %s", math.floor(hp + 0.5), label)
    end
    local head = pos + Vector(0, 0, math.max(eyeh, 30) + 14)
    local dist = (pos - p:GetOrigin()):Length() / 39.37
    if IS_VR or A.cfg.worldtags == "1" then
        worldTag(pp, head, dist, p)
        return
    end
    local eye = p:EyePosition()
    local fwd, right, up = viewBasis(p:EyeAngles())
    local x, y = toScreen(eye, fwd, right, up, head)
    if not x then return end
    local size = px(20)
    local alpha = dist > 25 and 170 or 235
    screenText(x - textWidth(label, size) / 2, y - size, label, size, false, HUD.WHITE, alpha, 0)
    if dist > 15 then
        local d = string.format("%d m", math.floor(dist + 0.5))
        screenText(x - textWidth(d, px(16)) / 2, y + px(4), d, px(16), false, HUD.DIM, alpha - 30, 0)
    end
end

---------------------------------------------------------------------------------------------------
-- world-space co-op pins (visible to all players in VR and NoVR)

function VR.pinSender(from)
    if from == 0 then
        local me = A.cfg and A.cfg.me
        return displayName((me and me ~= "") and me or "You")
    end
    local pp = A.puppets and A.puppets[from]
    if pp and pp.name then return displayName(pp.name) end
    return "Player " .. tostring(from)
end

function VR.pinText(tag, sender, dist)
    local prefix = VR.PIN_LABELS[tag] or VR.PIN_LABELS.pin
    local clean = A.EscHtml(sender or "?")
    return string.format("%s %s<br><span class='Dist'>%d m</span>", prefix, clean, math.floor((dist or 0) + 0.5))
end

function VR.classifyPinHit(ent)
    if A.Assist and A.Assist.ClassifyPin then return A.Assist.ClassifyPin(ent) end
    return "pin"
end

function A.ShowPin(from, pos, tag)
    if A.unloading or not pos then return end
    from = tonumber(from) or 0
    tag = VR.PIN_LABELS[tag] and tag or "pin"
    A.pins = A.pins or {}
    if A.pins[from] then
        VR.destroyPin(A.pins[from])
        A.pins[from] = nil
    end
    local p = Entities:GetLocalPlayer()
    local anchorPos = Vector(pos.x, pos.y, pos.z + VR.PIN_ANCHOR_H)
    local eye = (p and IsValidEntity(p)) and p:EyePosition() or (anchorPos + Vector(0, -100, 12))
    local dist = (p and IsValidEntity(p)) and ((pos - p:GetOrigin()):Length() / 39.37) or 0
    local msg = VR.pinText(tag, VR.pinSender(from), dist)
    local d = anchorPos - eye
    local yaw = math.deg(atan2(d.y, d.x))
    local anchor = SpawnEntityFromTableSynchronous("info_target", {
        targetname = PROP_NAME, origin = vecStr(anchorPos),
    })
    local panel = SpawnEntityFromTableSynchronous("point_clientui_world_text_panel", {
        targetname = PROP_NAME, message = msg, dialog_layout_name = TAG_CFG.TAG_LAYOUT, width = "52", height = "12",
        panel_dpi = "32", horizontal_align = "1", vertical_align = "1", ignore_depth = "1", lit = "0",
        ignore_input = "1", exclude_from_save_games = "1", origin = vecStr(anchorPos),
        angles = string.format("0 %.1f 90", yaw - 90),
    })
    if not (anchor and panel) then
        killEnt(panel)
        killEnt(anchor)
        return
    end
    panel:SetParent(anchor, "")
    local scale = math.max(TAG_CFG.TAG_MIN, (anchorPos - eye):Length() / TAG_CFG.TAG_NEAR)
    anchor:SetAbsScale(scale)
    local color = VR.PIN_COLORS[(math.abs(math.floor(from)) % #VR.PIN_COLORS) + 1]
    local now = Time()
    local pin = {
        from = from,
        pos = Vector(pos.x, pos.y, pos.z),
        anchorPos = anchorPos,
        tag = tag,
        anchor = anchor,
        panel = panel,
        yaw = yaw,
        msg = msg,
        scale = scale,
        hidden = false,
        wallCheck = 0,
        expiresAt = now + VR.PIN_TTL,
    }
    VR.setBeam(pin, "beam", true, pin.pos, pin.pos + Vector(0, 0, VR.PIN_BEAM_H),
        "materials/sprites/laserbeam.vmat", color, "1.2", "0")
    A.pins[from] = pin
    pcall(StartSoundEventFromPosition, "PanoUI.SelectPositive", pin.pos)
end

function VR.updatePins(now, p)
    if not A.pins then return end
    local eye = (p and IsValidEntity(p)) and p:EyePosition() or nil
    local pOrg = (p and IsValidEntity(p)) and p:GetOrigin() or nil
    for from, pin in pairs(A.pins) do
        if now >= pin.expiresAt
            or not (pin.panel and IsValidEntity(pin.panel) and pin.anchor and IsValidEntity(pin.anchor)) then
            VR.destroyPin(pin)
            A.pins[from] = nil
        elseif eye and pOrg then
            local dist = (pin.pos - pOrg):Length() / 39.37
            local msg = VR.pinText(pin.tag, VR.pinSender(from), dist)
            if msg ~= pin.msg then
                pin.msg = msg
                DoEntFireByInstanceHandle(pin.panel, "SetMessage", msg, 0, nil, nil)
            end
            local head = pin.anchorPos
            local scale = math.max(TAG_CFG.TAG_MIN, (head - eye):Length() / TAG_CFG.TAG_NEAR)
            if math.abs(scale - pin.scale) > 0.02 * scale then
                pin.scale = scale
                pin.anchor:SetAbsScale(scale)
            end
            local d = head - eye
            pin.anchor:SetAbsOrigin(head)
            pin.anchor:SetAngles(0, math.deg(atan2(d.y, d.x)) - pin.yaw, 0)
            if now >= (pin.wallCheck or 0) then
                pin.wallCheck = now + TAG_CFG.TAG_WALL_CHECK
                local tr = { startpos = eye, endpos = head, ignore = p }
                TraceLine(tr)
                local hidden = tr.hit == true and tr.fraction < 0.98
                if hidden ~= pin.hidden then
                    pin.hidden = hidden
                    DoEntFireByInstanceHandle(pin.panel, hidden and "AddCSSClass" or "RemoveCSSClass", "Occluded", 0, nil, nil)
                end
            end
        end
    end
end

function VR.equipItem(what)
    what = string.lower(tostring(what or ""))
    local kv
    if what == "multitool" then kv = { multitool = "1" }
    elseif what == "flashlight" then kv = { flashlight = "1", flashlight_enabled = "1" }
    elseif what == "pistol" then kv = { energygun = "1" }
    elseif what == "shotgun" then kv = { shotgun = "1" }
    elseif what == "smg" then kv = { rapidfire = "1" }
    else return false end
    local eq = SpawnEntityFromTableSynchronous("info_hlvr_equip_player", kv)
    if eq then
        DoEntFireByInstanceHandle(eq, "EquipNow", "", 0, nil, nil)
        DoEntFireByInstanceHandle(eq, "Kill", "", 0.2, nil, nil)
        return true
    end
    return false
end

function VR.placePin(origin, dir, ignoreEnt, now)
    now = now or Time()
    if not origin or not dir then return false end
    if VR.nextPinAt and now < VR.nextPinAt and (VR.nextPinAt - now) < 5 then return false end
    VR.nextPinAt = now + VR.PIN_COOLDOWN
    local tr = {
        startpos = origin,
        endpos = origin + dir * VR.PIN_RANGE,
        ignore = ignoreEnt or Entities:GetLocalPlayer(),
        mask = MASK_PLAYERSOLID,
    }
    TraceLine(tr)
    local pos = tr.hit and tr.pos or tr.endpos
    local tag = tr.hit and VR.classifyPinHit(tr.enthit) or "pin"
    A.ShowPin(0, pos, tag)
    if A.World and A.World.SendPin and mpActive() then A.World.SendPin(pos, tag) end
    return true
end

function VR.checkPin(now, p)
    if not IS_VR or not mpActive() or A.unloading or A.transitioning
        or not (p and IsValidEntity(p)) or p:GetHealth() <= 0
        or (A.VRPanel and A.VRPanel.IsOpen and A.VRPanel.IsOpen()) then
        VR.pinPrevX = false
        return
    end
    local offId = A.vrLeftPrimary and 1 or 0
    local hmd = p.GetHMDAvatar and p:GetHMDAvatar()
    local offHand = hmd and IsValidEntity(hmd) and hmd.GetVRHand and hmd:GetVRHand(offId)
    if not (offHand and IsValidEntity(offHand) and p.IsDigitalActionOnForHand) then
        VR.pinPrevX = false
        return
    end
    local lit = (offHand.GetLiteralHandType and offHand:GetLiteralHandType()) or (1 - offId)
    local xVal = p:IsDigitalActionOnForHand(lit, 15)
    local xDown = xVal == true or xVal == 1
    local uVal = p:IsDigitalActionOnForHand(lit, 3)
    local gVal = p:IsDigitalActionOnForHand(lit, 4)
    local gripOrTrig = (uVal == true or uVal == 1) or (gVal == true or gVal == 1)
    local empty = VR.readOffItem(p) == 0
        and not (offHand.GetHandAttachment and IsValidEntity(offHand:GetHandAttachment()))
        and not (A.World and A.World.IsHandHolding and A.World.IsHandHolding(offId))
        and not (VR.ggLocked and VR.ggLocked[offId])
    if xDown and not VR.pinPrevX and gripOrTrig and empty then
        local glove = VR.getGloveEnt(hmd, offId) or offHand
        if VR.placePin(glove:GetAbsOrigin(), glove:GetForwardVector(), glove, now)
            and offHand.FireHapticPulse then
            pcall(offHand.FireHapticPulse, offHand, 1)
        end
    end
    VR.pinPrevX = xDown
end

local function updateFlashlight(pp, pos, yaw, pitch, eyeh, on)
    if on and not (pp.light and IsValidEntity(pp.light)) then
        local kv = {}
        for k, v in pairs(FLASHLIGHT_KV) do kv[k] = v end
        kv.targetname = PROP_NAME
        kv.origin = vecStr(pos + Vector(0, 0, eyeh))
        pp.light = SpawnEntityFromTableSynchronous("light_spot", kv)
        pp.lightOn = false
    end
    if not pp.light or not IsValidEntity(pp.light) then return end
    if on ~= pp.lightOn then
        pp.lightOn = on
        DoEntFireByInstanceHandle(pp.light, on and "TurnOn" or "TurnOff", "", 0, nil, nil)
        StartSoundEventFromPosition(on and "HL2Player.FlashLightOn" or "HL2Player.FlashLightOff", pos + Vector(0, 0, eyeh))
    end
    if on then
        local offHand = pp.hflags and (bit(pp.hflags, 4) and pp.rhand or pp.lhand) or nil
        if offHand and IsValidEntity(offHand) then
            local oAng = offHand:GetAngles()
            pp.light:SetAbsOrigin(offHand:GetOrigin() + offHand:GetForwardVector() * 2)
            pp.light:SetAngles(oAng.x, oAng.y, oAng.z)
        else
            -- where NoVR puts it: a little right of and below the eyes, along the view
            local y = math.rad(yaw)
            local fwd, right = Vector(math.cos(y), math.sin(y), 0), Vector(math.sin(y), -math.cos(y), 0)
            pp.light:SetAbsOrigin(pos + Vector(0, 0, eyeh - 1) + fwd * 1 + right * 3.5)
            pp.light:SetAngles(pitch or 0, yaw, 0)
        end
    end
end

-- Cubic Hermite between two snapshots using their velocities, so paths curve smoothly through
-- corners instead of zig-zagging between 20 Hz samples.
function VR.hermite(p0, v0, p1, v1, dt, f)
    local f2, f3 = f * f, f * f * f
    local h00 = 2 * f3 - 3 * f2 + 1
    local h10 = f3 - 2 * f2 + f
    local h01 = -2 * f3 + 3 * f2
    local h11 = f3 - f2
    return p0 * h00 + v0 * (h10 * dt) + p1 * h01 + v1 * (h11 * dt)
end

local function hermite(a, b, f)
    return VR.hermite(a.pos, a.vel, b.pos, b.vel, b.st - a.st, f)
end

function VR.lerpAngles(a, b, f)
    return { x = lerpAngle(a.x, b.x, f), y = lerpAngle(a.y, b.y, f), z = lerpAngle(a.z, b.z, f) }
end

function VR.sampleHands(pp, rt)
    local snaps = pp.handSnaps
    local n = #snaps
    if rt <= snaps[1].st then
        local s = snaps[1]
        return s.lPos, s.lAng, s.rPos, s.rAng, s.hflags, false, false, s.offItem or 0, s.upFlags or 0
    end
    if rt >= snaps[n].st then
        local s = snaps[n]
        local ex = math.min(rt - s.st, EXTRAP)
        return s.lPos + s.lVel * ex, s.lAng, s.rPos + s.rVel * ex, s.rAng, s.hflags, false, false, s.offItem or 0, s.upFlags or 0
    end
    for i = n - 1, 1, -1 do
        local a, b = snaps[i], snaps[i + 1]
        if a.st <= rt then
            local dt = math.max(b.st - a.st, 0.001)
            local f = (rt - a.st) / dt
            local lPos, lAng, lJump
            if b.lTeleport then
                lPos, lAng, lJump = b.lPos, b.lAng, true
            else
                lPos = VR.hermite(a.lPos, a.lVel, b.lPos, b.lVel, dt, f)
                lAng = VR.lerpAngles(a.lAng, b.lAng, f)
                lJump = false
            end
            local rPos, rAng, rJump
            if b.rTeleport then
                rPos, rAng, rJump = b.rPos, b.rAng, true
            else
                rPos = VR.hermite(a.rPos, a.rVel, b.rPos, b.rVel, dt, f)
                rAng = VR.lerpAngles(a.rAng, b.rAng, f)
                rJump = false
            end
            return lPos, lAng, rPos, rAng, b.hflags, lJump, rJump, b.offItem or 0, b.upFlags or 0
        end
    end
    local s = snaps[n]
    return s.lPos, s.lAng, s.rPos, s.rAng, s.hflags, false, false, s.offItem or 0, s.upFlags or 0
end

function VR.setAlyxAlpha(pp, alpha)
    if pp.alyxAlpha == alpha then return end
    if pp.alyx and IsValidEntity(pp.alyx) then
        pp.alyx:SetRenderAlpha(alpha)
        pp.alyxAlpha = alpha
    end
end

function VR.clearHandEnt(pp, field, posField, angField)
    local ent = pp[field]
    if ent then
        if pp.weaponParent == ent and pp.weaponEnt and IsValidEntity(pp.weaponEnt) then
            pp.weaponEnt:SetParent(nil, "")
            pp.weaponParent = nil
        end
        if pp.offParent == ent and pp.offEnt and IsValidEntity(pp.offEnt) then
            pp.offEnt:SetParent(nil, "")
            pp.offParent = nil
        end
        killEnt(ent)
        pp[field] = nil
        pp[field .. "Alpha"] = nil
    end
    pp[posField], pp[angField] = nil, nil
end

function VR.clearVisuals(pp)
    VR.clearHandEnt(pp, "lhand", "lRenderPos", "lRenderAng")
    VR.clearHandEnt(pp, "rhand", "rRenderPos", "rRenderAng")
    VR.clearOffEnt(pp)
    VR.clearBeam(pp, "laserBeam")
    killEnt(pp.head)
    pp.head = nil
    pp.hflags, pp.vrLaser, pp.offItem, pp.upFlags, pp.lhandAlpha, pp.rhandAlpha = nil, nil, nil, nil, nil, nil
    if pp.rig and IsValidEntity(pp.rig) then
        setParam(pp, "w_ik_l", 0.0)
        setParam(pp, "w_ik_r", 0.0)
    end
    VR.setAlyxAlpha(pp, 255)
end

function VR.holdOffItem(pp, code, offHandEnt)
    local w = code and code ~= 0 and WEAPONS[code] or nil
    if not (w and offHandEnt and IsValidEntity(offHandEnt)) then
        VR.clearOffEnt(pp)
        return
    end
    local model = w.vrModel or w.model
    local ent = pp.offEnt
    if ent and (not IsValidEntity(ent) or pp.offCode ~= code) then
        VR.clearOffEnt(pp)
        ent = nil
    end
    if not ent then
        ent = SpawnEntityFromTableSynchronous("prop_dynamic_override", {
            targetname = PROP_NAME,
            model = model,
            origin = vecStr(offHandEnt:GetAbsOrigin()),
            solid = 0,
        })
        pp.offEnt, pp.offCode, pp.offParent = ent, code, nil
    end
    if ent and IsValidEntity(ent) and pp.offParent ~= offHandEnt then
        ent:SetParent(offHandEnt, "")
        ent:SetLocalOrigin(VR.ZERO_VEC)
        ent:SetLocalAngles(0, 0, 0)
        pp.offParent = offHandEnt
    end
end

function VR.moveHand(pp, field, posField, angField, model, pos, ang, jumped, dt)
    local rPos, rAng = pp[posField], pp[angField]
    if not rPos or not rAng or jumped or (pos - rPos):Length() > TELEPORT_DIST then
        rPos, rAng = pos, ang
    else
        local kp = 1 - math.exp(-dt / SMOOTH_POS)
        local ka = 1 - math.exp(-dt / SMOOTH_YAW)
        rPos = rPos + (pos - rPos) * kp
        rAng = VR.lerpAngles(rAng, ang, ka)
    end
    pp[posField], pp[angField] = rPos, rAng
    local ent = pp[field]
    if not (ent and IsValidEntity(ent)) then
        ent = spawnProp(model, rPos, nil)
        pp[field] = ent
    end
    if ent and IsValidEntity(ent) then
        -- Hide redundant floating glove mesh when solid IK VR body arms are visible; keep prop as 6DoF weapon mount
        local gAlpha = (pp.alyxAlpha and pp.alyxAlpha >= 200) and 0 or 255
        if pp[field .. "Alpha"] ~= gAlpha and ent.SetRenderAlpha then
            ent:SetRenderAlpha(gAlpha)
            pp[field .. "Alpha"] = gAlpha
        end
        ent:SetAbsOrigin(rPos)
        ent:SetAngles(rAng.x, rAng.y, rAng.z)
        return ent
    end
    return nil
end

function VR.updateHands(pp, now, dt, pos, yaw, pitch, eyeh, isVR)
    local hsnaps = pp.handSnaps
    local vrActive = isVR and hsnaps and #hsnaps > 0 and pp.handOff ~= nil
        and pp.handMap == A.map and (now - (pp.handRecvAt or -100)) < VR.HAND_TIMEOUT
    if not vrActive then
        VR.clearVisuals(pp)
        return nil, 0, 0
    end

    local hrt = now - pp.handOff - (pp.handInterp or INTERP_MIN)
    local lPos, lAng, rPos, rAng, hflags, lJump, rJump, offItem, upFlags = VR.sampleHands(pp, hrt)
    while #hsnaps > 3 and hsnaps[2].st < hrt - 0.5 do table.remove(hsnaps, 1) end
    pp.hflags = hflags
    pp.vrLaser = bit(hflags, 8)
    pp.offItem = offItem or 0
    pp.upFlags = upFlags or 0

    if shown("vrbody") then
        local alpha = math.floor(math.max(0, math.min(255, tonumber(A.cfg.vralpha) or 255)))
        VR.setAlyxAlpha(pp, alpha)
        if pp.head then
            killEnt(pp.head)
            pp.head = nil
        end
    else
        VR.setAlyxAlpha(pp, 0)
        local headPos = pos + Vector(0, 0, eyeh)
        if not (pp.head and IsValidEntity(pp.head)) then
            pp.head = spawnProp(VR.HEADSET, headPos, nil)
        end
        if pp.head and IsValidEntity(pp.head) then
            pp.head:SetAbsOrigin(headPos)
            pp.head:SetAngles(pitch or 0, yaw, 0)
        end
    end

    local lEnt, rEnt
    if bit(hflags, 1) then
        lEnt = VR.moveHand(pp, "lhand", "lRenderPos", "lRenderAng", VR.GLOVE_L, lPos, lAng, lJump, dt)
    else
        VR.clearHandEnt(pp, "lhand", "lRenderPos", "lRenderAng")
    end
    if bit(hflags, 2) then
        rEnt = VR.moveHand(pp, "rhand", "rRenderPos", "rRenderAng", VR.GLOVE_R, rPos, rAng, rJump, dt)
    else
        VR.clearHandEnt(pp, "rhand", "rRenderPos", "rRenderAng")
    end

    if pp.rig and IsValidEntity(pp.rig) and pp.rig.SetGraphParameterVector and pp.alyxAlpha ~= 0 then
        if bit(hflags, 1) and pp.lRenderPos then
            pp.rig:SetGraphParameterVector("v_ik_l", pp.lRenderPos)
            setParam(pp, "w_ik_l", 1.0)
        else
            setParam(pp, "w_ik_l", 0.0)
        end
        if bit(hflags, 2) and pp.rRenderPos then
            pp.rig:SetGraphParameterVector("v_ik_r", pp.rRenderPos)
            setParam(pp, "w_ik_r", 1.0)
        else
            setParam(pp, "w_ik_r", 0.0)
        end
    elseif pp.rig and IsValidEntity(pp.rig) then
        setParam(pp, "w_ik_l", 0.0)
        setParam(pp, "w_ik_r", 0.0)
    end

    local primEnt = bit(hflags, 4) and lEnt or rEnt
    local offHandEnt = bit(hflags, 4) and rEnt or lEnt
    VR.holdOffItem(pp, offItem or 0, offHandEnt)
    return primEnt, hflags, upFlags or 0
end

function VR.drawLaser(pp, hflags, dt)
    local code = pp.weaponCode
    local validWeapon = code == 1 or code == 2 or code == 3
    if not (bit(hflags or 0, 8) and validWeapon and pp.weaponEnt and IsValidEntity(pp.weaponEnt)) then
        VR.setBeam(pp, "laserBeam", false)
        return
    end
    local ent = pp.weaponEnt
    local w = WEAPONS[code]
    local att = ent.ScriptLookupAttachment and ent:ScriptLookupAttachment("muzzle")
    local start
    if w and w.muzzle then
        local f, r, u = ent:GetForwardVector(), ent:GetRightVector(), ent:GetUpVector()
        start = ent:GetAbsOrigin() + f * w.muzzle.x - r * w.muzzle.y + u * w.muzzle.z
    elseif att and att > 0 then
        start = ent:GetAttachmentOrigin(att)
    else
        start = ent:GetAbsOrigin()
    end
    local fwd
    if not (w and w.muzzle) and att and att > 0 and ent.GetAttachmentForward then
        fwd = ent:GetAttachmentForward(att)
    elseif not (w and w.muzzle) and att and att > 0 and ent.GetAttachmentAngles then
        fwd = eyeForward(ent:GetAttachmentAngles(att))
    else
        fwd = ent:GetForwardVector()
    end
    local tr = { startpos = start, endpos = start + fwd * 1500, ignore = ent, mask = MASK_PLAYERSOLID }
    TraceLine(tr)
    local hitPos = tr.hit and tr.pos or tr.endpos
    VR.setBeam(pp, "laserBeam", true, start, hitPos, "materials/sprites/laserbeam.vmat", "255 30 30", "0.35", "0")
end

function A.SetPuppetTether(from, handId, refOrNil)
    local id = tonumber(from)
    local pp = id and A.puppets and A.puppets[id] or nil
    if not pp then return end
    local h = tonumber(handId)
    if h ~= 0 and h ~= 1 then return end
    local key = h == 0 and "tetherBeam0" or "tetherBeam1"
    if not refOrNil or refOrNil == "" or refOrNil == "-" then
        if pp.tethers then pp.tethers[h] = nil end
        VR.setBeam(pp, key, false)
        return
    end
    pp.tethers = pp.tethers or {}
    pp.tethers[h] = { ref = tostring(refOrNil), until_t = Time() + 1.5 }
end

function VR.updateTethers(pp, now)
    local tethers = pp.tethers
    for h = 0, 1 do
        local key = h == 0 and "tetherBeam0" or "tetherBeam1"
        local t = tethers and tethers[h]
        if not t or now >= (t.until_t or 0) then
            if tethers then tethers[h] = nil end
            VR.setBeam(pp, key, false)
        else
            local srcEnt = (h == 0) and pp.lhand or pp.rhand
            if not (srcEnt and IsValidEntity(srcEnt)) then srcEnt = pp.alyx end
            local dstEnt = A.World and A.World.Resolve and A.World.Resolve(t.ref) or nil
            if srcEnt and IsValidEntity(srcEnt) and dstEnt and IsValidEntity(dstEnt) then
                local p0 = (srcEnt == pp.alyx and srcEnt.GetCenter) and srcEnt:GetCenter() or srcEnt:GetAbsOrigin()
                local p1 = dstEnt.GetCenter and dstEnt:GetCenter() or dstEnt:GetAbsOrigin()
                VR.setBeam(pp, key, true, p0, p1, "materials/sprites/bluelaser1.vmat", "90 200 255", "1.2", "2.0")
            else
                VR.setBeam(pp, key, false)
            end
        end
    end
end

-- Where the remote player is on their own clock, a little in the past so there's always a snapshot
-- on either side; the delay grows when their packets arrive unevenly.
local function samplePuppet(pp, rt)
    local snaps = pp.snaps
    local n = #snaps
    if rt <= snaps[1].st then
        local s = snaps[1]
        return s.pos, s.yaw, s.eyeh, s.flags, s.weapon, false, s.pitch
    end
    if rt >= snaps[n].st then
        local s = snaps[n]
        local ex = math.min(rt - s.st, EXTRAP)
        return s.pos + s.vel * ex, s.yaw, s.eyeh, s.flags, s.weapon, false, s.pitch
    end
    for i = n - 1, 1, -1 do
        local a, b = snaps[i], snaps[i + 1]
        if a.st <= rt then
            local f = (rt - a.st) / math.max(b.st - a.st, 0.001)
            if b.teleport then
                return b.pos, b.yaw, b.eyeh, b.flags, b.weapon, true, b.pitch
            end
            return hermite(a, b, f), lerpAngle(a.yaw, b.yaw, f), a.eyeh + (b.eyeh - a.eyeh) * f, b.flags, b.weapon, false,
                (a.pitch or 0) + ((b.pitch or 0) - (a.pitch or 0)) * f
        end
    end
    local s = snaps[n]
    return s.pos, s.yaw, s.eyeh, s.flags, s.weapon, false, s.pitch
end

local function updatePuppet(pp, now, dt)
    local snaps = pp.snaps
    if #snaps == 0 or not pp.off then return end
    if pp.map and pp.map ~= A.map then
        if pp.alyx or pp.lhand or pp.rhand or pp.head or pp.offEnt or pp.laserBeam or pp.tetherBeam0 or pp.tetherBeam1 then hidePuppet(pp) end
        return
    end

    dt = math.max(dt or 0, 0)
    local rt = now - pp.off - (pp.interp or INTERP_MIN)
    local pos, yaw, eyeh, flags, weapon, jumped, pitch = samplePuppet(pp, rt)
    pp.flags = flags
    eyeh = math.min(math.max(eyeh or STAND_EYE, 0), STAND_EYE + 36)
    while #snaps > 3 and snaps[2].st < rt - 0.5 do table.remove(snaps, 1) end

    if bit(flags, 4) then  -- dead: they're about to reload, don't leave a statue behind
        if pp.alyx or pp.lhand or pp.rhand or pp.head or pp.offEnt or pp.laserBeam or pp.tetherBeam0 or pp.tetherBeam1 then hidePuppet(pp) end
        return
    end

    if not puppetValid(pp) then
        if not A.ready or not A.core then return end
        destroyPuppetEnts(pp)
        buildPuppet(pp, pos)
        pp.renderPos, pp.renderYaw = nil, nil
    end

    -- last smoothing pass over the interpolated path: removes the small steps left by late packets
    if not pp.renderPos or jumped or (pos - pp.renderPos):Length() > TELEPORT_DIST then
        pp.renderPos, pp.renderYaw = pos, yaw
        pp.vel = Vector(0, 0, 0)
    else
        local kp = 1 - math.exp(-dt / SMOOTH_POS)
        local ky = 1 - math.exp(-dt / SMOOTH_YAW)
        local prev = pp.renderPos
        pp.renderPos = prev + (pos - prev) * kp
        pp.renderYaw = pp.renderYaw + angleDiff(yaw, pp.renderYaw) * ky
        if dt > 0 then
            local v = (pp.renderPos - prev) * (1 / dt)
            v.z = 0
            pp.vel = pp.vel + (v - pp.vel) * math.min(dt * 8, 1)
        end
    end
    pos, yaw = pp.renderPos, pp.renderYaw
    pp.speed = pp.vel:Length()

    local lift = math.min(math.max(eyeh - TAG_CFG.JUMP_FROM, 0), TAG_CFG.JUMP_MAX)
    placeRig(pp, lift > 0 and pos + Vector(0, 0, lift) or pos, yaw)
    updateMovement(pp, dt, yaw, math.min(math.max((TAG_CFG.CROUCH_FROM - eyeh) / (TAG_CFG.CROUCH_FROM - TAG_CFG.CROUCH_FULL), 0), 1))
    local vrHand, hflags, upFlags = VR.updateHands(pp, now, dt, pos, yaw, pitch, eyeh, bit(flags, 1))
    updateWeapon(pp, now, dt, weapon or 0, bit(flags, 16), vrHand, upFlags)
    if pp.alyxAlpha ~= 0 and pp.rig.SetGraphParameterVector then
        local vLook = eyeForward({ x = pitch or 0, y = 0, z = 0 }) * 100
        pp.rig:SetGraphParameterVector("v_look", vLook)
        setParam(pp, "w_look", 1.0)
    else
        setParam(pp, "w_look", 0.0)
    end
    VR.drawLaser(pp, hflags, dt)
    VR.updateTethers(pp, now)
    updateFlashlight(pp, pos, yaw, pitch, eyeh, bit(flags, 8))
    updateTarget(pp, pos, eyeh, Entities:GetLocalPlayer())
    drawTag(pp, pos, eyeh, Entities:GetLocalPlayer())
end

local function addSnapshot(id, map, st, pos, yaw, pitch, eyeh, flags, weapon)
    local pp = getPuppet(id)
    local now = Time()
    if map ~= pp.map then
        pp.map = map
        pp.snaps = {}
        pp.off = nil
        if pp.handMap ~= map then
            pp.handSnaps = {}
            pp.handOff = nil
            pp.handRecvAt = nil
        end
    end
    local snaps = pp.snaps
    local last = snaps[#snaps]
    -- the sender's clock restarts on map load; also drop anything out of order
    if last and (st < last.st - 1) then
        snaps = {}
        pp.snaps = snaps
        pp.off = nil
        last = nil
    end
    if last and st <= last.st then return end

    -- clock offset: snap down to the fastest delivery seen, drift up slowly when the route gets slower
    local off = now - st
    if not pp.off or math.abs(off - pp.off) > 1.0 then
        pp.off = off
        pp.jitter = 0.01
    elseif off < pp.off then
        pp.off = off
    else
        pp.off = pp.off + (off - pp.off) * 0.02
    end
    -- jitter = how much later than the fastest packet things typically arrive
    pp.jitter = (pp.jitter or 0.01) * 0.95 + math.max(0, off - pp.off) * 0.05
    pp.interp = math.max(INTERP_MIN, math.min(INTERP_MAX, 0.06 + pp.jitter * 3))

    local s = { st = st, pos = pos, yaw = yaw, pitch = pitch, eyeh = eyeh, flags = flags, weapon = weapon, vel = Vector(0, 0, 0) }
    if last then
        local dts = math.max(st - last.st, 0.001)
        if (pos - last.pos):Length() > TELEPORT_DIST then
            s.teleport = true
        else
            s.vel = (pos - last.pos) * (1 / dts)
            -- central difference for the previous sample now that both neighbours are known
            local before = snaps[#snaps - 1]
            if before and not last.teleport then
                last.vel = (pos - before.pos) * (1 / math.max(st - before.st, 0.001))
            end
        end
    end
    pp.weapon = weapon
    pp.flags = flags
    table.insert(snaps, s)
    if #snaps > 40 then table.remove(snaps, 1) end
end

function VR.addHandSnap(id, map, st, lPos, lAng, rPos, rAng, hflags, offItem, upFlags)
    local pp = getPuppet(id)
    local now = Time()
    if map ~= pp.handMap then
        pp.handMap = map
        pp.handSnaps = {}
        pp.handOff = nil
        pp.handJitter = nil
        pp.handInterp = nil
        pp.lRenderPos, pp.lRenderAng, pp.rRenderPos, pp.rRenderAng = nil, nil, nil, nil
    end
    local snaps = pp.handSnaps
    if not snaps then
        snaps = {}
        pp.handSnaps = snaps
    end
    local last = snaps[#snaps]
    if last and (st < last.st - 1) then
        snaps = {}
        pp.handSnaps = snaps
        pp.handOff = nil
        last = nil
    end
    if last and st <= last.st then return end

    local off = now - st
    if not pp.handOff or math.abs(off - pp.handOff) > 1.0 then
        pp.handOff = off
        pp.handJitter = 0.01
    elseif off < pp.handOff then
        pp.handOff = off
    else
        pp.handOff = pp.handOff + (off - pp.handOff) * 0.02
    end
    pp.handJitter = (pp.handJitter or 0.01) * 0.95 + math.max(0, off - pp.handOff) * 0.05
    pp.handInterp = math.max(INTERP_MIN, math.min(INTERP_MAX, 0.06 + pp.handJitter * 3))
    pp.handRecvAt = now

    local s = {
        st = st,
        lPos = lPos, lAng = lAng, lVel = VR.ZERO_VEC,
        rPos = rPos, rAng = rAng, rVel = VR.ZERO_VEC,
        hflags = hflags,
        offItem = offItem or 0,
        upFlags = upFlags or 0,
    }
    pp.offItem = s.offItem
    pp.upFlags = s.upFlags
    if last then
        local dts = math.max(st - last.st, 0.001)
        local lValid = bit(hflags, 1) and bit(last.hflags, 1)
        local rValid = bit(hflags, 2) and bit(last.hflags, 2)
        if not lValid or (lPos - last.lPos):Length() > TELEPORT_DIST then
            s.lTeleport = true
        else
            s.lVel = (lPos - last.lPos) * (1 / dts)
            local before = snaps[#snaps - 1]
            if before and not last.lTeleport and bit(before.hflags, 1) then
                last.lVel = (lPos - before.lPos) * (1 / math.max(st - before.st, 0.001))
            end
        end
        if not rValid or (rPos - last.rPos):Length() > TELEPORT_DIST then
            s.rTeleport = true
        else
            s.rVel = (rPos - last.rPos) * (1 / dts)
            local before = snaps[#snaps - 1]
            if before and not last.rTeleport and bit(before.hflags, 2) then
                last.rVel = (rPos - before.rPos) * (1 / math.max(st - before.st, 0.001))
            end
        end
    end
    table.insert(snaps, s)
    if #snaps > 40 then table.remove(snaps, 1) end
end

---------------------------------------------------------------------------------------------------
-- loading zones (trigger_changelevel)

local function zoneId(center)
    local function r(v) return math.floor(v / 8 + 0.5) * 8 end
    return string.format("%d_%d_%d", r(center.x), r(center.y), r(center.z))
end

-- Half-Life: Alyx keeps more level-change triggers in its maps than you can use: the way back (and some
-- maps' link to themselves) is switched off, and a few are fired by the map's own logic. Scripts can't
-- tell which, so zones.lua lists the ones you can walk into, read from the maps (tools/zones/extract.py).
-- Switching one of the others on and firing it loads a map the game never meant to, and crashed it.
-- (Maps it doesn't list, like addon maps, keep every trigger.)
local function knownZone(list, o)
    for i, e in ipairs(list) do
        if math.abs(o.x - e[1]) < 4 and math.abs(o.y - e[2]) < 4 and math.abs(o.z - e[3]) < 4 then return e, i end
    end
end

-- a trigger the map only switches on later: hook the output that does it
local function hookZoneSwitch(e, key)
    if A.zoneHooked[key] then return end
    A.zoneHooked[key] = true
    local src = Entities:FindByName(nil, e.after[1])
    if not src then return end
    A.zoneSwitches = A.zoneSwitches or {}
    A.zoneSwitches[e.after[1]] = { key = key, delay = e.after[3] }
    src:RedirectOutput(e.after[2], "AMP_ZoneSwitchedOn", src)
end

-- (global: RedirectOutput takes a function name) the map is switching the trigger on: it counts once it is,
-- and in a session it's held shut again right away like the others
function AMP_ZoneSwitchedOn(self)
    local s = AMP and AMP.zoneSwitches and self and IsValidEntity(self) and AMP.zoneSwitches[self:GetName()]
    if not s then return end
    AMP.zoneOn[s.key] = Time() + s.delay
    if AMP.core then AMP.core:SetThink(function()
        AMP.nextZoneScan, AMP.nextGate = 0, 0
        return nil
    end, "amp_zone_on", s.delay + 0.05) end
end

local function scanZones()
    local zones = {}
    local known = A.ZONES and A.ZONES[A.map]
    for _, t in ipairs(Entities:FindAllByClassname("trigger_changelevel")) do
        local o = t:GetOrigin()
        local usable = not known
        if known then
            local e, i = knownZone(known, o)
            local key = i and (A.map .. "#" .. i)
            if e and e.after then hookZoneSwitch(e, key) end
            usable = e ~= nil and (not e.after or (A.zoneOn[key] ~= nil and Time() >= A.zoneOn[key]))
        end
        if usable then
            local mins, maxs = o + t:GetBoundingMins(), o + t:GetBoundingMaxs()
            local c = t:GetCenter()
            -- the floor under it (the volume often reaches below the ground)
            local down = { startpos = c, endpos = Vector(c.x, c.y, mins.z - 64), mask = MASK_PLAYERSOLID }
            TraceLine(down)
            local floor = down.hit and math.max(down.pos.z, mins.z) or mins.z
            table.insert(zones, { ent = t, id = zoneId(c), mins = mins, maxs = maxs, center = c, floor = floor })
        end
    end
    A.zones = zones
end

local function drawFloorOutline(z, mn, mx, r, g, b, dur)
    z = z + 2
    local c = { Vector(mn.x, mn.y, z), Vector(mx.x, mn.y, z), Vector(mx.x, mx.y, z), Vector(mn.x, mx.y, z) }
    for i = 1, 4 do DebugDrawLine(c[i], c[i % 4 + 1], r, g, b, true, dur) end   -- hidden behind walls and floors
end

-- is the spot in plain view (not behind a wall or under the floor)?
local function canSee(p, eye, at)
    local tr = { startpos = eye, endpos = at, ignore = p, mask = MASK_PLAYERSOLID }
    TraceLine(tr)
    return not tr.hit or tr.fraction > 0.97
end

-- how far a point is from a zone's volume (0 inside it)
local function zoneDistance(z, pt)
    local c = Vector(math.max(z.mins.x, math.min(z.maxs.x, pt.x)), math.max(z.mins.y, math.min(z.maxs.y, pt.y)),
        math.max(z.mins.z, math.min(z.maxs.z, pt.z)))
    return (c - pt):Length()
end

local function insideZone(z, pt)
    return pt.x >= z.mins.x - ZONE_PAD and pt.x <= z.maxs.x + ZONE_PAD
        and pt.y >= z.mins.y - ZONE_PAD and pt.y <= z.maxs.y + ZONE_PAD
        and pt.z >= z.mins.z - ZONE_PAD - 40 and pt.z <= z.maxs.z + ZONE_PAD
end

local function findZone(id)
    for _, z in ipairs(A.zones) do if z.id == id then return z end end
    -- ids are rounded positions; tolerate small differences between clients
    local px, py, pz = string.match(id, "(-?%d+)_(-?%d+)_(-?%d+)")
    if not px then return nil end
    local want = Vector(tonumber(px), tonumber(py), tonumber(pz))
    local best, bestD = nil, 64
    for _, z in ipairs(A.zones) do
        local d = (z.center - want):Length()
        if d < bestD then best, bestD = z, d end
    end
    return best
end

local function updateZones(now, p)
    if now >= A.nextZoneScan then
        scanZones()
        A.nextZoneScan = now + 3
    end
    if #A.zones == 0 then
        if A.myZone then A.myZone = nil A.Emit("z", "-") end
        return
    end

    -- while a session is running, walking into a changelevel trigger must not load the next map
    -- on its own: everyone has to be inside first (the host then sends amp_go)
    if mpActive() and not A.transitioning and now >= A.nextGate then
        for _, z in ipairs(A.zones) do
            if IsValidEntity(z.ent) then DoEntFireByInstanceHandle(z.ent, "Disable", "", 0, nil, nil) end
        end
        A.nextGate = now + 1
    end

    if now < A.nextZoneCheck then return end
    A.nextZoneCheck = now + 0.1

    -- after a level change you arrive in (or right next to) the trigger that leads back; like the game
    -- itself, a zone only counts once you've walked away from it
    local feet = p:GetOrigin()
    local mine = nil
    for _, z in ipairs(A.zones) do
        if insideZone(z, feet) then
            if A.zoneArmed[z.id] and not mine then mine = z.id end
        elseif zoneDistance(z, feet) > ZONE_ARM then
            A.zoneArmed[z.id] = true
        end
    end
    if mine ~= A.myZone then
        A.myZone = mine
        A.Emit("z", mine or "-")
    end

    if not mpActive() or not shown("zones") then return end
    local eye, fwd, right, up
    if not IS_VR then
        eye = p:EyePosition()
        fwd, right, up = viewBasis(p:EyeAngles())
    end
    for _, z in ipairs(A.zones) do
        local inside = z.id == A.myZone
        -- only once you're close (or in it): nobody needs to see an exit from across the level
        local d = inside and 0 or zoneDistance(z, feet)
        if A.zoneArmed[z.id] and d < ZONE_SHOW then
            local f = math.max(0, math.min(1, (ZONE_SHOW - d) / (ZONE_SHOW - ZONE_FULL)))
            -- the zone's footprint on the floor, white; green once you're standing in it (lines have no
            -- alpha, so fading in means brightening)
            local r, g, b = 235, 235, 235
            if inside then r, g, b = 110, 235, 150 end
            drawFloorOutline(z.floor, z.mins, z.maxs, math.floor(r * f), math.floor(g * f), math.floor(b * f), 0.15)
            local st = A.zoneStatus
            local label = "LOADING ZONE"
            if st and st.id == z.id then label = string.format("LOADING ZONE   %d/%d", st.ready, st.total) end
            local at = Vector(z.center.x, z.center.y, z.floor + 64)
            if IS_VR then
                if f > 0.5 then DebugDrawText(at, label, true, 0.12) end
            elseif not inside and canSee(p, eye, at) then
                local x, y = toScreen(eye, fwd, right, up, at)
                if x then
                    screenText(x - textWidth(label, px(18), true) / 2, y, label, px(18), true, HUD.WHITE, math.floor(220 * f), 0.12)
                end
            end
        end
    end
end

local function goZone(id)
    local z = findZone(id) or (A.myZone and findZone(A.myZone))
    if not z or not IsValidEntity(z.ent) then
        A.Emit("err", "zone_not_found", id)
        return
    end
    A.transitioning = true
    A.Emit("going", z.id)
    -- the other players' avatars mustn't be carried into the next map with you (they're built again there)
    for _, pp in pairs(A.puppets) do hidePuppet(pp) end
    -- the transition places you in the next map relative to its landmark using the activator, so the
    -- player has to be passed along (with no activator the level change silently stalls)
    local player = Entities:GetLocalPlayer()
    DoEntFireByInstanceHandle(z.ent, "Enable", "", 0, player, player)
    DoEntFireByInstanceHandle(z.ent, "ChangeLevel", "", 0.05, player, player)
    -- if nothing happened (input ignored), fall back to gating after a few seconds
    if A.core then A.core:SetThink(function()
        if A.levelChangeStarted then return nil end
        A.transitioning = false
        A.Emit("err", "changelevel_timeout", z.id)
        return nil
    end, "amp_go_timeout", 10) end
end

---------------------------------------------------------------------------------------------------
-- local player: weapon + shots

local function findViewModel(now)
    if now >= A.nextVmScan or (A.vm and not IsValidEntity(A.vm)) then
        A.vm = Entities:FindByClassname(nil, "viewmodel")
        A.nextVmScan = now + 1
    end
    return A.vm
end

local function currentWeapon(now)
    if IS_VR then
        if A.vrWeapon ~= 0 then return A.vrWeapon end
        local p = Entities:GetLocalPlayer()
        return VR.handItemCode(p, A.vrLeftPrimary and 0 or 1)
    end
    -- NoVR shows Half-Life 2 style viewmodels (v_pistol, v_shotgun, v_smg1...)
    if Convars:GetInt("r_drawviewmodel") == 0 then return 0 end
    local vm = findViewModel(now)
    if not vm then return 0 end
    return weaponFromName(vm:GetModelName())
end

function VR.shotRay(p)
    local hmd = p.GetHMDAvatar and p:GetHMDAvatar()
    if hmd and IsValidEntity(hmd) then
        local handId = A.vrLeftPrimary and 0 or 1
        local glove, hand = VR.getGloveEnt(hmd, handId)
        local attEnt = hand and IsValidEntity(hand) and hand.GetHandAttachment and hand:GetHandAttachment() or nil
        local attCode = (attEnt and IsValidEntity(attEnt)) and weaponFromName(attEnt:GetClassname()) or 0
        if attCode == 0 and attEnt and IsValidEntity(attEnt) and attEnt.GetModelName then
            attCode = weaponFromName(attEnt:GetModelName())
        end
        if attCode < 1 or attCode > 3 then
            local otherId = 1 - handId
            local otherGlove, otherHand = VR.getGloveEnt(hmd, otherId)
            local otherAtt = otherHand and IsValidEntity(otherHand) and otherHand.GetHandAttachment and otherHand:GetHandAttachment() or nil
            local otherCode = (otherAtt and IsValidEntity(otherAtt)) and weaponFromName(otherAtt:GetClassname()) or 0
            if otherCode == 0 and otherAtt and IsValidEntity(otherAtt) and otherAtt.GetModelName then
                otherCode = weaponFromName(otherAtt:GetModelName())
            end
            if otherCode >= 1 and otherCode <= 3 then
                A.vrLeftPrimary = (otherId == 0)
                glove, hand, attEnt = otherGlove, otherHand, otherAtt
            end
        end
        if attEnt and IsValidEntity(attEnt) then
            local idx = attEnt.ScriptLookupAttachment and attEnt:ScriptLookupAttachment("muzzle")
            if idx and idx > 0 then
                local pos = attEnt:GetAttachmentOrigin(idx)
                local dir
                if attEnt.GetAttachmentForward then
                    dir = attEnt:GetAttachmentForward(idx)
                elseif attEnt.GetAttachmentAngles then
                    dir = eyeForward(attEnt:GetAttachmentAngles(idx))
                else
                    dir = attEnt:GetForwardVector()
                end
                return pos, dir, attEnt
            end
            return attEnt:GetAbsOrigin(), attEnt:GetForwardVector(), attEnt
        end
        if glove and IsValidEntity(glove) then
            return glove:GetAbsOrigin(), glove:GetForwardVector(), nil
        end
        return hmd:GetOrigin(), hmd:GetForwardVector(), nil
    end
    return p:EyePosition(), eyeForward(p:EyeAngles()), nil
end

local function localShot()
    local now = Time()
    if now - A.lastShotEmit < 0.04 then return end
    A.lastShotEmit = now
    A.hudFullMag = false
    if not mpActive() then return end
    local p = Entities:GetLocalPlayer()
    local w = currentWeapon(now)
    if w == 0 or w > 3 then w = A.vrWeapon end
    local origin, dir, attEnt
    if p and IS_VR then
        origin, dir, attEnt = VR.shotRay(p)
        if (w == 0 or w > 3) and attEnt and IsValidEntity(attEnt) then
            local aw = weaponFromName(attEnt:GetClassname())
            if aw == 0 and attEnt.GetModelName then aw = weaponFromName(attEnt:GetModelName()) end
            if aw >= 1 and aw <= 3 then
                w = aw
                A.vrWeapon = aw
            end
        end
    end
    if w > 3 then return end
    if w == 0 then w = 1 end
    A.Emit("f", w)
    -- where the bullet went, so the others can draw the tracer and the impact
    if p and A.World then
        if not IS_VR then
            origin = p:EyePosition()
            dir = eyeForward(p:EyeAngles())
        end
        if origin and dir then
            local tr = { startpos = origin, endpos = origin + dir * 4000, ignore = p, mask = MASK_PLAYERSOLID }
            TraceLine(tr)
            A.World.LocalShot(w, tr.hit and tr.pos or tr.endpos, tr.hit, tr.normal or (dir * -1))
        end
    end
end

-- NoVR's Half-Life 2 style guns fire natively without any game event, so chain a command onto the
-- console alias its fire button runs. NoVR resets the alias on every level load; keep re-applying it.
local NOVR_FIRE_ALIAS = "+iv_attack;usemultitool"

local function hookNoVRFire(now, p)
    if IS_VR or not Viewmodels_UpgradeModel or now < (A.nextFireHook or 0) or (A.menu and A.menu.open) then return end
    A.nextFireHook = now + 3
    SendToConsole("alias +customattack \"" .. NOVR_FIRE_ALIAS .. ";amp_trigger\"")
    -- the right mouse button also turns what you're carrying (see below); NoVR rebinds its keys on every
    -- level load and binds them to "load autosave" when you die, so leave it alone while dead
    if p:GetHealth() > 0 then
        SendToConsole("bind " .. (rawget(_G, "SECONDARY_ATTACK") or "MOUSE2") .. " +amp_turn")
        SendToConsole("bind MOUSE3 amp_pin")
    end
end

---------------------------------------------------------------------------------------------------
-- turning what you carry (NoVR), like in Garry's Mod: hold the right mouse button and move the mouse.
-- The game's carry can't turn things, and it lines them up straight with your view whenever it picks
-- them up, so once you turn something we carry it ourselves: it's pushed (with physics, so it still
-- bumps into things) to the same spot in front of you, at the angle you gave it, until you press E.
-- While the button is down mouse look is slowed to a thousandth: its tiny movements turn the object,
-- and the camera is put back each time it drifts a hundredth of a degree, so it stays put.

local CARRY_CFG = {
    TURN_SENS_DIV   = 1000,      -- mouse look slowed down this much while turning...
    TURN_GAIN       = 1.0,       -- ...and an object degree per degree the view would have turned
    TURN_RECENTER   = 0.01,      -- the camera is put back once it drifted this far (degrees)
    TURN_TAG        = 0.01,      -- roll that marks each putting back (see updateTurning)
    TAU             = 0.05,      -- seconds to close the gap to where it should be
    MAX_SPEED       = 1500,
    LOSE            = 60,        -- this far off (stuck behind something) for LOSE_TIME: let go
    LOSE_TIME       = 0.5,
    CLASSES         = { prop_physics = true, prop_physics_override = true, prop_physics_multiplayer = true,
        prop_physics_interactive = true },
}

local function axes(a)          -- forward, right, up of an angle (Source's conventions)
    local sp, cp = math.sin(math.rad(a.x)), math.cos(math.rad(a.x))
    local sy, cy = math.sin(math.rad(a.y)), math.cos(math.rad(a.y))
    local sr, cr = math.sin(math.rad(a.z)), math.cos(math.rad(a.z))
    return Vector(cp * cy, cp * sy, -sp),
        Vector(-sr * sp * cy + cr * sy, -sr * sp * sy - cr * cy, -sr * cp),
        Vector(cr * sp * cy + sr * sy, cr * sp * sy - sr * cy, cr * cp)
end

local function anglesOf(f, u)
    local pitch = math.deg(math.asin(math.max(-1, math.min(1, -f.z))))
    local yaw = math.deg(atan2(f.y, f.x))
    local sp, cp = math.sin(math.rad(pitch)), math.cos(math.rad(pitch))
    local sy, cy = math.sin(math.rad(yaw)), math.cos(math.rad(yaw))
    local roll = math.deg(atan2(u:Dot(Vector(sy, -cy, 0)), u:Dot(Vector(sp * cy, sp * sy, cp))))
    return pitch, yaw, roll
end

local function rotate(v, k, deg)    -- v turned around the unit axis k (Rodrigues)
    local t = math.rad(deg)
    local c, s = math.cos(t), math.sin(t)
    return v * c + k:Cross(v) * s + k * (k:Dot(v) * (1 - c))
end

local function toBasis(v, f, r, u) return Vector(v:Dot(f), v:Dot(r), v:Dot(u)) end
local function fromBasis(v, f, r, u) return f * v.x + r * v.y + u * v.z end
local function interactKey() return rawget(_G, "INTERACT") or "E" end

-- what the game itself carries for you
local function gameCarried(p)
    for _, e in ipairs(Entities:FindAllInSphere(p:GetOrigin(), 200)) do
        if e:Attribute_GetIntValue("picked_up", 0) == 1 and CARRY_CFG.CLASSES[e:GetClassname()] then return e end
    end
    return nil
end

local function stopTurning()
    local c = A.carry
    if not c or not c.turning then return end
    c.turning = false
    SendToConsole("mouse_pitchyaw_sensitivity " .. c.sens)
    SendToConsole(string.format("setang_exact %.6f %.6f 0", c.view.x, c.view.y))
end

local function dropCarry(alive)
    local c = A.carry
    if not c then return end
    stopTurning()
    A.carry = nil
    -- (NoVR rebinds every key itself when you die)
    if alive then SendToConsole("bind " .. interactKey() .. " +useextra") end
    if IsValidEntity(c.ent) then c.ent:Attribute_SetIntValue("picked_up", 0) end
    -- the gun comes back, as when the game drops something
    local hh = Convars:GetInt("hidehud")
    if hh ~= 96 and hh ~= 1 and hh ~= 67 then SendToConsole("r_drawviewmodel 1") end
end

local function takeCarry(p, e)
    local eye, view = p:EyePosition(), p:EyeAngles()
    local vf, vr, vu = axes(view)
    local yf, yr, yu = axes(QAngle(0, view.y, 0))
    local of, _, ou = axes(e:GetAngles())
    A.carry = {
        ent = e,
        -- where it is in front of you, and its angle relative to the way you face (it turns with you,
        -- but not when you look up or down, like with the game's carry)
        off = toBasis(e:GetCenter() - eye, vf, vr, vu),
        f = toBasis(of, yf, yr, yu), u = toBasis(ou, yf, yr, yu),
    }
    DoEntFireByInstanceHandle(p, "ForceDropPhysObjects", "", 0, nil, nil)
    -- E lets go of it (the game's E would grab it again, straightened)
    SendToConsole("bind " .. interactKey() .. " amp_carry_drop")
end

local function startTurning(p)
    local c = A.carry
    if c.turning then return end
    -- (Convars can't read this one; NoVR keeps the value it sets in MOUSE_SENSITIVITY)
    local sens = Convars:GetFloat("mouse_pitchyaw_sensitivity") or rawget(_G, "MOUSE_SENSITIVITY") or 50
    local view = p:EyeAngles()
    c.turning, c.sens, c.view, c.last, c.tag, c.pending = true, sens, QAngle(view.x, view.y, 0), view, view.z, nil
    SendToConsole("mouse_pitchyaw_sensitivity " .. sens / CARRY_CFG.TURN_SENS_DIV)
end

-- How far the mouse turned the camera since last tick, in degrees (yaw, pitch); the camera is put back
-- meanwhile. Putting it back (setang_exact) lands a tick or two later, so each one also sets a different
-- hint of roll, too little to see: the mouse never rolls the camera, so seeing that roll tells it has
-- landed, and from then on the camera moved from where it was put back to.
local function updateTurning(c, view, now)
    local from = c.last
    if c.pending and math.abs(angleDiff(view.z, c.pending)) < CARRY_CFG.TURN_TAG / 4 then
        from = c.view
        c.tag, c.pending = c.pending, nil
    end
    c.last = view
    local dyaw, dpitch = angleDiff(view.y, from.y), view.x - from.x
    if math.max(math.abs(angleDiff(view.y, c.view.y)), math.abs(view.x - c.view.x)) > CARRY_CFG.TURN_RECENTER
        and (not c.pending or now - c.pendingAt > 0.5) then
        if not c.pending then c.pending = math.abs(angleDiff(c.tag, CARRY_CFG.TURN_TAG)) < CARRY_CFG.TURN_TAG / 4 and 2 * CARRY_CFG.TURN_TAG or CARRY_CFG.TURN_TAG end
        c.pendingAt = now
        SendToConsole(string.format("setang_exact %.6f %.6f %.4f", c.view.x, c.view.y, c.pending))
    end
    return dyaw, dpitch
end

local function updateCarry(p, now)
    local c = A.carry
    if not c then return end
    local e = c.ent
    if not IsValidEntity(e) or p:GetHealth() <= 0 then
        dropCarry(p:GetHealth() > 0)
        return
    end
    local view = p:EyeAngles()
    local yf, yr, yu = axes(QAngle(0, view.y, 0))
    if c.turning then
        local dyaw, dpitch = updateTurning(c, view, now)
        dyaw, dpitch = dyaw * CARRY_CFG.TURN_SENS_DIV * CARRY_CFG.TURN_GAIN, dpitch * CARRY_CFG.TURN_SENS_DIV * CARRY_CFG.TURN_GAIN
        if dyaw ~= 0 or dpitch ~= 0 then
            -- left/right turns it around your view's up axis, up/down tips it toward or away from you
            local _, right, up = axes(c.view)
            local f, u = fromBasis(c.f, yf, yr, yu), fromBasis(c.u, yf, yr, yu)
            f, u = rotate(f, up, dyaw), rotate(u, up, dyaw)
            f, u = rotate(f, right, -dpitch), rotate(u, right, -dpitch)
            c.f, c.u = toBasis(f, yf, yr, yu), toBasis(u, yf, yr, yu)
        end
    end
    local vf, vr, vu = axes(view)
    local center = e:GetCenter()
    local gap = p:EyePosition() + fromBasis(c.off, vf, vr, vu) - center
    if gap:Length() > CARRY_CFG.LOSE then
        c.lostAt = c.lostAt or now
        if now - c.lostAt > CARRY_CFG.LOSE_TIME then
            dropCarry(true)
            return
        end
    else
        c.lostAt = nil
    end
    -- its angle is set outright (around its middle); where it is, it's pushed to
    local pitch, yaw, roll = anglesOf(fromBasis(c.f, yf, yr, yu), fromBasis(c.u, yf, yr, yu))
    e:SetAngles(pitch, yaw, roll)
    local shift = e:GetCenter() - center
    if shift:Length() > 0.01 then e:SetAbsOrigin(e:GetOrigin() - shift) end
    SetPhysAngularVelocity(e, Vector(0, 0, 0))
    local v = gap * (1 / CARRY_CFG.TAU)
    local speed = v:Length()
    if speed > CARRY_CFG.MAX_SPEED then v = v * (CARRY_CFG.MAX_SPEED / speed) end
    v = v + p:GetVelocity() + Vector(0, 0, (Convars:GetFloat("sv_gravity") or 500) * FrameTime())
    e:ApplyAbsVelocityImpulse(v - GetPhysVelocity(e))
    -- NoVR still counts it as carried (no aiming down sights meanwhile), and the hands stay empty
    if e:Attribute_GetIntValue("picked_up", 0) ~= 1 then e:Attribute_SetIntValue("picked_up", 1) end
    if Convars:GetInt("r_drawviewmodel") ~= 0 then SendToConsole("r_drawviewmodel 0") end
end

local function watchViewModelShots(now)
    if IS_VR then return end
    local vm = findViewModel(now)
    if not vm then return end
    local seq = vm:GetSequence() or ""
    local cyc = vm:GetCycle() or 0
    local firing = seq:find("fire") or seq:find("shoot") or seq:find("attack")
    if firing and (seq ~= A.vmSeq or cyc + 0.05 < (A.vmCycle or 0)) then localShot() end
    -- auto reload (settings menu): when the gun reloads by itself, come out of aim-down-sights the way
    -- NoVR's reload key does
    if A.cfg.autoreload == "1" and seq ~= A.vmSeq and seq:find("reload") then SendToConsole("novr_resetads") end
    -- a finished reload: the magazine is full (the HUD's glow goes by this, see updateGlowHud)
    if (A.vmSeq or ""):find("reload") and not seq:find("reload") then A.hudFullMag = true end
    A.vmSeq, A.vmCycle = seq, cyc
end

---------------------------------------------------------------------------------------------------
-- local player state -> launcher

local function sendLocalState(now, p)
    local feet, yaw, pitch, eyeh = localFeetAndView(p)
    if IS_VR then eyeh = vrEyeHeight(eyeh, now) end  -- (every frame: it learns the player's height)
    -- (alone nobody needs it; the launcher only keeps track of the level, once a second is plenty)
    if now - A.lastSend < (mpActive() and SEND_INTERVAL or 1) then return end
    local flags = 0
    if IS_VR then flags = flags + 1 end
    if eyeh < 48 then flags = flags + 2 end
    if p:GetHealth() <= 0 then flags = flags + 4 end
    if localFlashlightOn(p) then flags = flags + 8 end
    local reloading = (not IS_VR and (A.vmSeq or ""):find("reload") ~= nil)
        or (IS_VR and now < (A.vrReloadUntil or 0))
    if reloading then flags = flags + 16 end
    local weapon = currentWeapon(now)

    local last = A.lastSent
    local changed = not last
        or (feet - last.pos):Length() > 0.5
        or math.abs(angleDiff(yaw, last.yaw)) > 1
        or math.abs(eyeh - last.eyeh) > 2
        or math.abs(pitch - last.pitch) > 2
        or flags ~= last.flags
        or weapon ~= last.weapon
    if not changed and now - A.lastSend < (mpActive() and HEARTBEAT or 1) then return end

    A.lastSend = now
    A.lastSent = { pos = feet, yaw = yaw, pitch = pitch, eyeh = eyeh, flags = flags, weapon = weapon }
    A.Emit("s", A.map, string.format("%.3f", now), fmt(feet.x), fmt(feet.y), fmt(feet.z),
        fmt(yaw), fmt(pitch), fmt(eyeh), flags, weapon)
end

function VR.sendHands(now, p)
    if not IS_VR or not mpActive() or p:GetHealth() <= 0 then return end
    if now - A.lastHandSend < VR.HAND_INTERVAL then return end
    local lPos, lAng, rPos, rAng, hflags, offItem, upFlags = VR.readHands(p)
    if not lPos then return end
    local last = A.lastHandSent
    local changed = not last
        or last.map ~= A.map
        or last.hflags ~= hflags
        or last.offItem ~= offItem
        or last.upFlags ~= upFlags
        or (lPos - last.lPos):Length() > 0.4
        or (rPos - last.rPos):Length() > 0.4
        or VR.angMoved(lAng, last.lAng, 1.5)
        or VR.angMoved(rAng, last.rAng, 1.5)
    if not changed and now - A.lastHandSend < VR.HAND_HEARTBEAT then return end
    A.lastHandSend = now
    A.lastHandSent = {
        lPos = lPos, lAng = lAng, rPos = rPos, rAng = rAng,
        hflags = hflags, offItem = offItem, upFlags = upFlags, map = A.map,
    }
    A.Emit("h", A.map, string.format("%.3f", now),
        fmt(lPos.x), fmt(lPos.y), fmt(lPos.z), fmt(lAng.x), fmt(lAng.y), fmt(lAng.z),
        fmt(rPos.x), fmt(rPos.y), fmt(rPos.z), fmt(rAng.x), fmt(rAng.y), fmt(rAng.z),
        hflags, offItem, upFlags)
end

---------------------------------------------------------------------------------------------------
-- teleport next to a teammate (after joining / respawning from their save)

function A.TeleportNear(x, y, z, yaw)
    local p = Entities:GetLocalPlayer()
    if not p then return end
    local target = Vector(x, y, z)
    local offsets = {
        Vector(56, 0, 0), Vector(-56, 0, 0), Vector(0, 56, 0), Vector(0, -56, 0),
        Vector(40, 40, 0), Vector(-40, 40, 0), Vector(40, -40, 0), Vector(-40, -40, 0),
        Vector(96, 0, 0), Vector(-96, 0, 0), Vector(0, 96, 0), Vector(0, -96, 0),
    }
    local dest = nil
    for _, off in ipairs(offsets) do
        local pos = target + off
        local tr = {
            startpos = pos + Vector(0, 0, 18), endpos = pos + Vector(0, 0, 18.5),
            min = Vector(-16, -16, 0), max = Vector(16, 16, 54), ignore = p, mask = MASK_PLAYERSOLID,
        }
        TraceHull(tr)
        local clear = { startpos = target + Vector(0, 0, 36), endpos = pos + Vector(0, 0, 36), ignore = p, mask = MASK_PLAYERSOLID }
        TraceLine(clear)
        if not tr.hit and not tr.startsolid and not clear.hit then
            local down = { startpos = pos + Vector(0, 0, 18), endpos = pos + Vector(0, 0, -64), ignore = p, mask = MASK_PLAYERSOLID }
            TraceLine(down)
            if down.hit then
                dest = down.pos
                break
            end
        end
    end
    dest = dest or target
    local delta = dest - p:GetOrigin()
    local anchor = p:GetHMDAnchor()
    if anchor and IS_VR then anchor:SetOrigin(anchor:GetOrigin() + delta) end
    p:SetOrigin(dest)
    if yaw and not IS_VR then p:SetAngles(0, yaw, 0) end
    A.Emit("tp", fmt(dest.x), fmt(dest.y), fmt(dest.z))
end

---------------------------------------------------------------------------------------------------
-- console commands from the launcher

local function reg(name, fn)
    A.handlers[name] = fn
    pcall(function()
        Convars:RegisterCommand(name, function(_, ...)
            local h = A.handlers[name]
            if not h then return end
            local ok, err = pcall(h, ...)
            if not ok then A.Emit("err", name, tostring(err)) end
        end, "Alyx MP (internal)", 0)
    end)
end

reg("amp_cfg", function(key, value)
    A.cfg[key] = value
    if A.VRPanel and A.VRPanel.OnConfigChanged then A.VRPanel.OnConfigChanged(key, value) end
    if key == "mp" and value == "1" and A.World and A.World.SyncResin then A.World.SyncResin() end
    if key == "mp" and value ~= "1" then
        for id in pairs(A.puppets) do removePuppet(id) end
        VR.clearPins()
        A.zoneStatus = nil
        if A.Stations and A.Stations.Reset then A.Stations.Reset() end
        if A.Assist and A.Assist.Reset then A.Assist.Reset() end
        if A.Coop and A.Coop.Reset then A.Coop.Reset() end
    end
end)

reg("amp_p", function(id, name)
    getPuppet(tonumber(id)).name = name or ("Player" .. id)
end)

reg("amp_rm", function(id)
    removePuppet(tonumber(id))
end)

reg("amp_clear", function()
    for id in pairs(A.puppets) do removePuppet(id) end
    VR.clearPins()
    if A.VRPanel and A.VRPanel.Close then A.VRPanel.Close(true) end
    if A.Stations and A.Stations.Reset then A.Stations.Reset() end
    if A.Assist and A.Assist.Reset then A.Assist.Reset() end
    if A.Coop and A.Coop.Reset then A.Coop.Reset() end
end)

reg("amp_s", function(id, map, st, x, y, z, yaw, pitch, eyeh, flags, weapon)
    addSnapshot(tonumber(id), map, tonumber(st), Vector(tonumber(x), tonumber(y), tonumber(z)),
        tonumber(yaw), tonumber(pitch), tonumber(eyeh), tonumber(flags), tonumber(weapon) or 0)
end)

reg("amp_h", function(...)
    local args = { ... }
    local i = 1
    while i <= #args do
        if args[i] == "~" then
            local j = i + 1
            while j <= #args and args[j] ~= "~" do j = j + 1 end
            if j - i >= 19 then
                local id = tonumber(args[i + 1])
                local map = args[i + 2]
                local st = tonumber(args[i + 3])
                local lx, ly, lz = tonumber(args[i + 4]), tonumber(args[i + 5]), tonumber(args[i + 6])
                local lp, lyaw, lr = tonumber(args[i + 7]), tonumber(args[i + 8]), tonumber(args[i + 9])
                local rx, ry, rz = tonumber(args[i + 10]), tonumber(args[i + 11]), tonumber(args[i + 12])
                local rp, ryaw, rr = tonumber(args[i + 13]), tonumber(args[i + 14]), tonumber(args[i + 15])
                local hflags = tonumber(args[i + 16])
                local offItem = tonumber(args[i + 17])
                local upFlags = tonumber(args[i + 18])
                if id and map and st and lx and ly and lz and lp and lyaw and lr
                    and rx and ry and rz and rp and ryaw and rr and hflags and offItem and upFlags then
                    VR.addHandSnap(id, map, st,
                        Vector(lx, ly, lz), { x = lp, y = lyaw, z = lr },
                        Vector(rx, ry, rz), { x = rp, y = ryaw, z = rr },
                        hflags, offItem, upFlags)
                end
            end
            i = j
        else
            i = i + 1
        end
    end
end)

reg("amp_f", function(id, weapon)
    local pp = A.puppets[tonumber(id)]
    if not pp then return end
    pp.lastShot = Time()
    fireEffects(pp, tonumber(weapon) or pp.weapon or 1)
end)

reg("amp_trigger", function()
    local now = Time()
    local w = currentWeapon(now)
    if w == 0 or w > 3 then return end
    localShot()
    if w == 3 and A.core then  -- the SMG keeps firing while held; show a short burst
        A.core:SetThink(function() A.lastShotEmit = -100 localShot() return nil end, "amp_burst1", 0.1)
        A.core:SetThink(function() A.lastShotEmit = -100 localShot() return nil end, "amp_burst2", 0.2)
    end
end)

reg("amp_pin", function()
    if not mpActive() or A.unloading or A.transitioning or (A.menu and A.menu.open) then return end
    if A.VRPanel and A.VRPanel.IsOpen and A.VRPanel.IsOpen() then return end
    local p = Entities:GetLocalPlayer()
    if p and IsValidEntity(p) and p:GetHealth() > 0 then
        VR.placePin(p:EyePosition(), eyeForward(p:EyeAngles()), p, Time())
    end
end)

reg("amp_unstuck", function()
    if A.Assist and A.Assist.Unstuck then
        A.Assist.Unstuck(Entities:GetLocalPlayer())
    end
end)

reg("amp_toss", function(kind)
    if A.Coop and A.Coop.TossItem then
        A.Coop.TossItem(kind)
    end
end)

reg("amp_rally", function()
    if A.Coop and A.Coop.PlaceRally then
        A.Coop.PlaceRally()
    end
end)

reg("amp_talk", function(id, on)
    local pp = A.puppets[tonumber(id)]
    if pp then
        pp.talking = (on == "1")
        pp.talkUntil = pp.talking and (Time() + 6.0) or nil
    end
end)

reg("amp_w", function(...)
    if not A.World then return end
    local args = { ... }
    local i = 1
    while i <= #args do
        if args[i] == "~" then
            local from, kind = tonumber(args[i + 1]), args[i + 2]
            local rest = {}
            local j = i + 3
            while j <= #args and args[j] ~= "~" do
                table.insert(rest, args[j])
                j = j + 1
            end
            if from and kind then
                local ok, err = pcall(A.World.Receive, from, kind, rest)
                if not ok then A.Emit("err", "world", tostring(err)) end
            end
            i = j
        else
            i = i + 1
        end
    end
end)

reg("amp_zs", function(id, ready, total, waiting)
    if id == "-" then A.zoneStatus = nil return end
    A.zoneStatus = { id = id, ready = tonumber(ready) or 0, total = tonumber(total) or 0, waiting = waiting or "" }
end)

reg("amp_go", function(id) goZone(id) end)

reg("amp_msg", function(secs, ...)
    A.Note(displayName(table.concat({ ... }, " ")))
end)

reg("amp_give", function(what)
    VR.equipItem(what)
end)

reg("amp_chat", function(name, ...)
    local txt = table.concat({ ... }, " ")
    A.Feed(displayName(name) .. ": " .. txt)
end)

-- dim the world the way the game does when it pauses (a screen fade that stays until faded back)
local function dimWorld(on)
    local p = Entities:GetLocalPlayer()
    if IS_VR or not p or on == A.dimmed then return end
    A.dimmed = on
    local f = SpawnEntityFromTableSynchronous("env_fade", {
        targetname = HUD_NAME, duration = on and "0" or "0.35", holdtime = "0",
        rendercolor = "0 0 0 150",            -- the fade's alpha goes in the colour
        spawnflags = on and "8" or "1",       -- stay faded out / fade back in from it
    })
    DoEntFireByInstanceHandle(f, "Fade", "", 0, p, p)
    DoEntFireByInstanceHandle(f, "Kill", "", 1, nil, nil)
end

-- after a level change the launcher freezes whoever finished loading first until everyone is in. The
-- card is drawn before the freeze and stays up while the game stands still (the launcher redraws it
-- every few seconds and when the list of who we're waiting for changes)
reg("amp_hold", function(on, ...)
    A.hold = on == "1"
    dimWorld(A.hold)
    if not A.hold then return end
    local _, h = screenSize()
    local y = h * 0.4
    centerText(y, "P A U S E D", px(42), true, HUD.WHITE, 250, 0.6)
    local who = table.concat({ ... }, " ")
    local sub = who ~= "" and ("Waiting for " .. displayName(who) .. " to finish loading") or "Waiting for everyone to finish loading"
    centerText(y + px(58), sub, px(22), false, HUD.DIM, 230, 0.6)
end)

-- the right mouse button (NoVR, see hookNoVRFire): turns what you carry (unless that's switched off in
-- the settings menu); otherwise it does what it always did (aim down sights...)
reg("+amp_turn", function()
    if A.menu and A.menu.open then return end      -- (the menu is mouse-only; right-click does nothing there)
    local p = Entities:GetLocalPlayer()
    if not IS_VR and p and p:GetHealth() > 0 and shown("turn") then
        if not A.carry then
            local e = gameCarried(p)
            if e then takeCarry(p, e) end
        end
        if A.carry then
            startTurning(p)
            return
        end
    end
    A.m2Passed = true
    SendToConsole("+customattack2")
end)
reg("-amp_turn", function()
    if A.m2Passed then
        A.m2Passed = nil
        SendToConsole("-customattack2")
    end
    stopTurning()
end)
reg("amp_carry_drop", function()
    local p = Entities:GetLocalPlayer()
    dropCarry(p ~= nil and p:GetHealth() > 0)
end)

-- the launcher is about to load a save or a level
reg("amp_unload", function()
    local p = Entities:GetLocalPlayer()
    dropCarry(p ~= nil and p:GetHealth() > 0)
    A.HideOverlays()
end)

reg("amp_near", function(x, y, z, yaw)
    A.TeleportNear(tonumber(x), tonumber(y), tonumber(z), tonumber(yaw))
end)

reg("amp_hello", function()
    A.Emit("hello", A.PROTO, A.VERSION, A.map, IS_VR and 1 or 0, A.ready and 1 or 0)
end)

---------------------------------------------------------------------------------------------------
-- game events

local function listen(event, fn)
    table.insert(A.listeners, ListenToGameEvent(event, fn, nil))
end

listen("entity_killed", function(info)
    local idx = info.entindex_killed
    if not mpActive() then return end
    if A.World then A.World.OnKilled(idx) end
end)

listen("player_hurt", function(info)
    local p = Entities:GetLocalPlayer()
    local hp = info and info.health
    local coopHandles = mpActive() and shown("cooprevive") and A.Coop and A.Coop.OnPlayerHurt ~= nil
    if A.Coop and A.Coop.OnPlayerHurt then A.Coop.OnPlayerHurt(p, hp) end
    if A.Assist and A.Assist.OnPlayerHealth then A.Assist.OnPlayerHealth(p, hp) end
    if hp and hp <= 0 and not coopHandles then
        A.HideOverlays()  -- a save gets loaded next
        A.Emit("died")
    end
end)

listen("change_level_activated", function()
    A.HideOverlays()
    for _, pp in pairs(A.puppets) do hidePuppet(pp) end
    A.transitioning = true
    A.levelChangeStarted = true
    A.Emit("chl")
end)

listen("weapon_switch", function(info)
    A.vrWeapon = weaponFromName(info.item)
end)

listen("primary_hand_changed", function(info)
    A.vrLeftPrimary = info.is_primary_left == 1 or info.is_primary_left == true
end)

listen("player_pistol_toggle_lasersight", function()
    A.vrLaser = not A.vrLaser
    A.vrLaserOff = not A.vrLaser
end)
listen("player_pistol_bought_lasersight", function()
    A.vrLaser = true
    A.vrLaserOff = false
    VR.addUpgradeBit(1)
end)
listen("player_pistol_bought_burstfire", function() VR.addUpgradeBit(4) end)
listen("player_shotgun_upgrade_grenade_launcher_state", function() VR.addUpgradeBit(32) end)
listen("player_shotgun_autoloader_state", function() VR.addUpgradeBit(16) end)
listen("player_rapidfire_upgrade_selector_used", function(info)
    VR.addUpgradeBit(512)
    if info then
        local m = VR.matchUpgradeStr(tostring(info.upgrade or info.name or ""), 3)
        if m > 0 then VR.addUpgradeBit(m) end
    end
end)
listen("player_upgraded_weapon", function(info)
    if info then
        local wCode = tonumber(info.weapon) or weaponFromName(tostring(info.weapon or info.item or ""))
        if wCode == 0 then wCode = A.vrWeapon or 0 end
        local upStr = tostring(info.upgrade or info.upgrade_name or info.name or "")
        local m = VR.matchUpgradeStr(upStr, wCode)
        if m > 0 then
            VR.addUpgradeBit(m)
            if bit(m, 1) then
                A.vrLaser = true
                A.vrLaserOff = false
            end
        end
    end
    local p = Entities:GetLocalPlayer()
    if p then VR.scanUpgrades(p) end
    if A.core then
        A.core:SetThink(function()
            local pl = Entities:GetLocalPlayer()
            if pl then VR.scanUpgrades(pl) end
            return nil
        end, "amp_upscan", 0.2)
    end
end)

function VR.markReload() A.vrReloadUntil = Time() + 1.5 end
for _, ev in ipairs({
    "player_eject_clip", "player_pistol_chambered_round",
    "player_shotgun_open",
    "player_rapidfire_opened_casing", "player_rapidfire_closed_casing",
}) do
    listen(ev, VR.markReload)
end
for _, ev in ipairs({
    "player_pistol_clip_inserted", "player_shotgun_shell_loaded",
}) do
    listen(ev, function()
        VR.markReload()
        if A.Coop and A.Coop.OnItemConsumed and mpActive() then A.Coop.OnItemConsumed() end
    end)
end

listen("item_pickup", function(info)
    if A.World and A.World.OnVRPickup and mpActive() then A.World.OnVRPickup(info) end
    if A.Coop and A.Coop.OnItemPickup and mpActive() then A.Coop.OnItemPickup(info) end
end)
listen("item_released", function(info)
    if A.Coop and A.Coop.OnItemReleased and mpActive() then A.Coop.OnItemReleased(info) end
    if A.World and A.World.OnVRRelease and mpActive() then A.World.OnVRRelease(info) end
end)
listen("player_grabbed_by_barnacle", function() if A.Coop and A.Coop.OnBarnacleGrab and mpActive() then A.Coop.OnBarnacleGrab(true) end end)
listen("player_released_by_barnacle", function() if A.Coop and A.Coop.OnBarnacleGrab and mpActive() then A.Coop.OnBarnacleGrab(false) end end)
listen("player_retrieved_backpack_clip", function() if A.Coop and A.Coop.OnBackpackClip and mpActive() then A.Coop.OnBackpackClip() end end)
listen("player_removed_item_from_itemholder", function(info) if A.Coop and A.Coop.OnWristItemRemoved and mpActive() then A.Coop.OnWristItemRemoved(info) end end)
listen("player_armed_grenade", function() if A.Coop and A.Coop.OnGrenadeArmed and mpActive() then A.Coop.OnGrenadeArmed() end end)
listen("player_health_pen_used", function() if A.Coop and A.Coop.OnHealthPenUsed and mpActive() then A.Coop.OnHealthPenUsed() end end)
listen("player_attached_flashlight", function() A.vrFlashlight = true end)
listen("player_picked_up_flashlight", function() A.vrFlashlight = true end)
for _, cev in ipairs({
    "player_rapidfire_inserted_capsule_in_chamber", "player_rapidfire_inserted_capsule_in_magazine",
    "player_drop_ammo_in_backpack", "player_health_pen_used", "player_stored_item_in_itemholder",
}) do
    listen(cev, function() if A.Coop and A.Coop.OnItemConsumed and mpActive() then A.Coop.OnItemConsumed() end end)
end
listen("grabbity_glove_pull", function(info) if A.World and A.World.OnVRPull and mpActive() then A.World.OnVRPull(info) end end)
listen("grabbity_glove_catch", function(info) if A.World and A.World.OnVRPull and mpActive() then A.World.OnVRPull(info, true) end end)
listen("grabbity_glove_locked_on_start", function(info) VR.setGGLock(info, true) end)
listen("grabbity_glove_locked_on_stop", function(info) VR.setGGLock(info, false) end)
listen("player_drop_resin_in_backpack", function(info) if A.World and A.World.OnVRResin and mpActive() then A.World.OnVRResin(info) end end)
listen("player_covered_mouth", function() if A.World and A.World.OnMouthCover and mpActive() then A.World.OnMouthCover() end end)
listen("npc_ragdoll_created", function(info) if A.World and A.World.OnRagdollCreated and mpActive() then A.World.OnRagdollCreated(info) end end)

listen("player_teleport_start", function() A.vrTeleporting = true end)
listen("player_teleport_finish", function()
    A.vrTeleporting = false
    A.lastSend = -100
    A.lastHandSend = -100
end)

listen("player_shoot_weapon", function() localShot() end)
listen("break_prop", function(info) if A.World and info.entindex then A.World.OnBreak(info.entindex) end end)
listen("break_breakable", function(info) if A.World and info.entindex then A.World.OnBreak(info.entindex) end end)
listen("physgun_pickup", function(info) if A.World and info.entindex and mpActive() then A.World.OnPickup(info.entindex) end end)
listen("player_shoot", function() localShot() end)

---------------------------------------------------------------------------------------------------
-- Glow HUD (NoVR). The game draws the numbers, the dots and the icons itself. What it
-- can't draw (the glow and the dim placeholder zeros) are labels that wait off the
-- screen until an event in the HUD's hudanimations.txt moves them in:
--   AmpHealth1 / 2 / 3   the health has that many digits (this also right-aligns it), AmpHealthOff
--   AmpAmmoOn1 / 2       a gun is out, its magazine count has that many digits, AmpAmmoOff
-- We run the ones that fit what the game is showing, and again every two seconds because a new
-- level or a reloaded HUD starts with everything hidden. Without that HUD the events don't exist
-- and nothing happens.

local function updateGlowHud(now, p)
    if IS_VR then return end
    local health, ammo = "Off", "Off"
    local hp = p:GetHealth()
    local hide = Convars:GetInt("hidehud") or 0
    local gun = currentWeapon(now)
    if gun ~= A.hudGun then A.hudGun, A.hudFullMag = gun, false end
    -- hidehud 4: everything, 8: health and ammo, 32: "needs the suit" (NoVR's menu and cutscenes)
    if hp > 0 and not (bit(hide, 4) or bit(hide, 8) or bit(hide, 32)) and Convars:GetInt("r_drawvgui") ~= 0 then
        health = hp >= 100 and "3" or hp >= 10 and "2" or "1"
        -- the ammo count shows for the guns; hidehud 1 hides it along with the weapon selection
        if gun >= 1 and gun <= 3 and not bit(hide, 1) then
            -- Lua can't read the count, so go by the magazines: the SMG's 30 rounds are mostly two
            -- digits, the shotgun's 6 always one, the pistol's 10 only from a reload to the next shot
            ammo = (gun == 3 or (gun == 1 and A.hudFullMag)) and "On2" or "On1"
        end
    end
    local state = health .. ammo
    if state == A.glowHud and now < (A.nextGlowHud or 0) then return end
    A.glowHud = state
    A.nextGlowHud = now + 2
    SendToConsole("testhudanim AmpHealth" .. health)
    SendToConsole("testhudanim AmpAmmo" .. ammo)
end

---------------------------------------------------------------------------------------------------
-- The settings menu (NoVR): ESC over the game. The game keeps ESC to itself (binds never see it), so
-- the launcher passes it on as amp_menu. The menu is drawn by the glow HUD - its AmpMenu* labels, moved
-- and faded by its events (tools/menu_hud/make_menu.py writes both, and the layout numbers below come
-- from there). It's used with the mouse alone: the mouse moves a cursor (mouse look is slowed a thousand
-- times and the view put back, as when turning what you carry), pointing at a row lights up its name, a
-- click switches it; ESC closes it. While it's open the launcher keeps the keyboard from the game, and the
-- fire button clicks in the menu instead. Switches apply at once and go to the launcher, which keeps them
-- and sends them back (amp_cfg) every time.
-- Never let go of the game's trigger (-iv_attack) when it isn't held: that leaves it stuck down, and the
-- gun fires by itself until the next real click (NoVR's multitool code steers round the same thing).

local MENU = { "autoreload", "tags", "dot", "turn", "list", "feed", "zones" }   -- the switches, top down
-- the actions under them, per role: s = playing alone, h = hosting, c = joined (make_menu.py ACTIONS). Alone,
-- saving is the game's own; the rest go to the launcher (amp "act")
local ACTIONS = {
    { s = "save", h = "save", c = "save" },
    { h = "syncall", c = "resync" },
    { h = "stophost", c = "leave" },
}
local MENU_CFG = {
    L = -166, R = 166, ROW0 = 118, ROW_H = 27,                         -- HUD units (640x480, x from the centre)
    ACT0 = 325,                                                        -- the first action row's top
    TOP = 70,                                                          -- the menu's area (leaving it unlights the row)
    BOTTOM = { s = 377, h = 431, c = 431 },
    CURSOR_SPEED = 15,         -- cursor pixels per thousandth of a degree the view would have turned...
    CURSOR_SENS = 50,          -- ...at this mouse sensitivity (so it moves alike for everyone)
    CURSOR_PITCH = 0.65,       -- the view turns about half as fast again up/down; even it out
    CURSOR_DOT = "k",          -- the cursor in AlyxMPMenuFx
    -- NoVR's fire button (novr.lua sets it on every level load, hookNoVRFire adds to it); the menu borrows it while open
    NOVR_ALIASES = { { "+customattack", NOVR_FIRE_ALIAS .. ";amp_trigger" }, { "-customattack", "-iv_attack" } },
    MENU_ALIASES = { { "+customattack", "amp_menu_click" }, { "-customattack", "amp_menu_unclick" } },
}

local function hudAnim(name) SendToConsole("testhudanim " .. name) end

local function setAliases(list)
    for _, a in ipairs(list) do SendToConsole("alias " .. a[1] .. " \"" .. a[2] .. "\"") end
end

-- the game's own menu sounds (Half-Life: Alyx's main menu uses them), right at the player's ears
local function menuSound(name)
    local p = Entities:GetLocalPlayer()
    if p then StartSoundEventFromPosition(name, p:EyePosition()) end
end

local function menuOn(i) return A.cfg[MENU[i]] ~= "0" end

-- HUD units -> screen pixels (the HUD scales with the window's height, x measured from the centre)
local function hudScale()
    local w, h = screenSize()
    return h / 480, w / 2
end

-- alone, hosting or joined
local function menuRole()
    if A.cfg.mp == "1" then return A.cfg.role == "host" and "h" or "c" end
    return "s"
end

-- the row under screen point (x, y): a switch (1, 2, ...), an action (-1, -2, ...) or nil
local function rowAt(x, y)
    local s, cx = hudScale()
    local u, v = (x - cx) / s, y / s
    if u < MENU_CFG.L or u > MENU_CFG.R then return nil end
    local i = math.floor((v - MENU_CFG.ROW0) / MENU_CFG.ROW_H) + 1
    if v >= MENU_CFG.ROW0 and i >= 1 and i <= #MENU then return i end
    local j = math.floor((v - MENU_CFG.ACT0) / MENU_CFG.ROW_H) + 1
    if v >= MENU_CFG.ACT0 and j >= 1 and j <= #ACTIONS and ACTIONS[j][A.menu.role or "s"] then return -j end
    return nil
end

local function insideMenu(x, y)
    local s, cx = hudScale()
    local u, v = (x - cx) / s, y / s
    return u >= MENU_CFG.L - 20 and u <= MENU_CFG.R + 20 and v >= MENU_CFG.TOP and v <= MENU_CFG.BOTTOM[A.menu.role or "s"]
end

local function menuHover(i, sound)
    local m = A.menu
    if i == m.hover then return end
    m.hover = i
    if not i then
        hudAnim("AmpMenuHoverNone")
    elseif i > 0 then
        hudAnim("AmpMenuHover" .. i)
    else
        hudAnim("AmpMenuAHover" .. -i .. m.role)
    end
    if i and sound then menuSound("PanoUI.Rollover") end
end

function A.MenuOpen()
    local m = A.menu
    local p = Entities:GetLocalPlayer()
    if IS_VR or m.open or not p or p:GetHealth() <= 0 then return end
    if A.carry then dropCarry(true) end     -- (E switches things in the menu)
    m.open, m.hover, m.pressed = true, nil, false
    setAliases(MENU_CFG.MENU_ALIASES)
    -- the mouse drives the cursor; the view stays where it is
    local sens = Convars:GetFloat("mouse_pitchyaw_sensitivity") or rawget(_G, "MOUSE_SENSITIVITY") or 50
    local view = p:EyeAngles()
    m.cap = { sens = sens, view = QAngle(view.x, view.y, 0), last = view, tag = view.z }
    SendToConsole("mouse_pitchyaw_sensitivity " .. sens / CARRY_CFG.TURN_SENS_DIV)
    local w, h = screenSize()
    m.cx, m.cy = w / 2, h / 2
    -- the game's reticle (the brackets round the middle of the screen) would sit in the menu
    m.reticle = Convars:GetInt("hud_draw_fixed_reticle")
    if m.reticle and m.reticle ~= 0 then SendToConsole("hud_draw_fixed_reticle 0") end
    m.role = menuRole()
    hudAnim("AmpMenuOpen")
    hudAnim("AmpMenuRole" .. m.role)
    m.showAt = Time() + 0.1     -- the switches come in as the rows do
    menuSound("PanoUI.Appear")
    A.Emit("menu", 1)           -- (the launcher keeps the keyboard from the game meanwhile)
end

function A.MenuClose(quiet)
    local m = A.menu
    if not m.open then return end
    m.open, m.showAt, m.hover = false, nil, nil
    hudAnim("AmpMenuClose")
    setAliases(MENU_CFG.NOVR_ALIASES)
    -- the mouse button is still down from a click in the menu: its release mustn't let go of the trigger
    if m.pressed then SendToConsole("alias -customattack \"alias -customattack -iv_attack\"") end
    m.pressed = false
    local c = m.cap
    m.cap = nil
    if c then
        SendToConsole("mouse_pitchyaw_sensitivity " .. c.sens)
        SendToConsole(string.format("setang_exact %.6f %.6f 0", c.view.x, c.view.y))
    end
    if m.reticle and m.reticle ~= 0 then SendToConsole("hud_draw_fixed_reticle " .. m.reticle) end
    if not quiet then menuSound("PanoUI.Disappear") end
    A.Emit("menu", 0)
end

local function menuSwitch(i)
    local m = A.menu
    if not m.open or m.showAt or not i then return end
    local key = MENU[i]
    local on = not menuOn(i)
    A.cfg[key] = on and "1" or "0"
    hudAnim((on and "AmpMenuOn" or "AmpMenuOff") .. i)
    menuSound("PanoUI.ToggleOption")
    A.Emit("cfg", key, A.cfg[key])
end

-- an action button: the menu closes and it happens (saving alone is the game's own; the rest is the launcher's)
local function menuAction(j)
    local m = A.menu
    if not m.open or m.showAt then return end
    local act = ACTIONS[j] and ACTIONS[j][m.role]
    if not act then return end
    hudAnim("AmpMenuAPress" .. j .. m.role)
    menuSound("PanoUI.ToggleOption")
    local role = m.role
    A.MenuClose(true)
    if act == "save" and role == "s" then
        SendToConsole("save_manual")        -- (NoVR's: saves and shows "game saved")
    else
        A.Emit("act", act)
    end
end

local function menuClick()
    local m = A.menu
    if not m.open then return end
    local i = rowAt(m.cx, m.cy)
    if not i then return end
    menuHover(i, false)
    if i > 0 then menuSwitch(i) else menuAction(-i) end
end

local function updateMenu(now, p)
    local m = A.menu
    if not m.open then return end
    if p:GetHealth() <= 0 then
        A.MenuClose(true)
        return
    end
    if m.showAt and now >= m.showAt then
        m.showAt = nil
        for i = 1, #MENU do hudAnim((menuOn(i) and "AmpMenuShowOn" or "AmpMenuShowOff") .. i) end
        menuHover(rowAt(m.cx, m.cy), false)     -- the row under the cursor from the start
    end
    -- the cursor
    local c = m.cap
    if c then
        local dyaw, dpitch = updateTurning(c, p:EyeAngles(), now)
        local k = CARRY_CFG.TURN_SENS_DIV * MENU_CFG.CURSOR_SPEED * MENU_CFG.CURSOR_SENS / math.max(c.sens, 1)
        local w, h = screenSize()
        local x = math.max(0, math.min(w - 1, m.cx - dyaw * k))
        local y = math.max(0, math.min(h - 1, m.cy + dpitch * k * MENU_CFG.CURSOR_PITCH))
        if x ~= m.cx or y ~= m.cy then
            m.cx, m.cy = x, y
            local i = rowAt(x, y)
            if i then menuHover(i, true) elseif m.hover and not insideMenu(x, y) then menuHover(nil) end
        end
        local size = px(34)
        local tx, ty = math.floor(m.cx - size / 2 + 0.5), math.floor(m.cy - size / 2 + 0.5)
        DebugScreenTextPretty(tx, ty, 0, MENU_CFG.CURSOR_DOT, 255, 236, 170, 255, 0, "AlyxMPMenuFx", size, false)
    end
end

reg("amp_menu", function() if A.menu.open then A.MenuClose() else A.MenuOpen() end end)
reg("amp_menu_click", function()
    A.menu.pressed = true
    menuClick()
end)
-- the fire button let go while the menu is open: after a click in the menu, nothing; otherwise it was
-- already down (firing) when the menu opened, and the trigger is let go of here (unless NoVR's multitool
-- already did)
reg("amp_menu_unclick", function()
    local m = A.menu
    if m.pressed then
        m.pressed = false
        return
    end
    local vm = Entities:FindByClassname(nil, "viewmodel")
    if vm and (vm:GetModelName() or ""):find("v_multitool") then return end
    SendToConsole("-iv_attack")
end)

-- this file is run again on every level (and when the launcher attaches): a menu that was open is gone
-- with the old level, and the mouse is given back
A.menu = A.menu or {}
if A.menu.open then A.MenuClose(true) end

---------------------------------------------------------------------------------------------------
-- main loop

local lastTick = Time()
local function tick()
    local now = Time()
    local dt = now - lastTick
    lastTick = now
    local p = Entities:GetLocalPlayer()
    if p then
        updateGlowHud(now, p)
        updateMenu(now, p)
        hookNoVRFire(now, p)
        updateCarry(p, now)
        watchViewModelShots(now)
        updateHint(now, p)
        if A.World then
            -- a world-sync error must never stop the avatars, HUD and zones from updating
            local ok, err = pcall(A.World.Tick, now, p)
            if not ok and now >= (A.nextWorldErr or 0) then
                A.nextWorldErr = now + 5
                A.Emit("err", "world", tostring(err))
            end
        end
        if A.VRPanel and A.VRPanel.Tick then pcall(A.VRPanel.Tick, now, p, IS_VR) end
        if A.Stations and A.Stations.Tick then pcall(A.Stations.Tick, now, p) end
        if A.Assist and A.Assist.Tick then pcall(A.Assist.Tick, now, p) end
        if A.Coop and A.Coop.Tick then pcall(A.Coop.Tick, now, p) end
        sendLocalState(now, p)
        VR.sendHands(now, p)
        if IS_VR and mpActive() then VR.checkPin(now, p) end
        updateZones(now, p)
    end
    if A.unloading then return 0 end
    if not A.transitioning then
        for _, pp in pairs(A.puppets) do updatePuppet(pp, now, dt) end
        VR.updatePins(now, p)
    end
    if now >= A.nextHud then
        drawHud(now, p)
        A.nextHud = now + 0.25
    end
    return 0
end

-- an error in a think function stops it for good; keep the mod running and report the error instead
local function safeTick()
    local ok, r = pcall(tick)
    if ok then return r end
    local now = Time()
    if now >= (A.nextTickErr or 0) then
        A.nextTickErr = now + 5
        A.Emit("err", "tick", tostring(r))
    end
    return 0
end

-- Spawning entities while the map is still loading crashes the game (an asynchronous spawn gets queued
-- against the loading spawn group, which is gone by the time it runs), so everything that creates
-- entities waits until the map is live.
local function startNow()
    VR.clearPins()
    VR.ggLocked[0], VR.ggLocked[1] = false, false
    VR.pinPrevX = false
    VR.nextPinAt = 0
    -- puppets that were in a save are just frozen props now; right after a restore their handles can't
    -- be called into yet, so remove them through the input queue
    for _, name in ipairs({ PROP_NAME, HUD_NAME }) do
        for _, e in ipairs(Entities:FindAllByName(name)) do
            DoEntFireByInstanceHandle(e, "Kill", "", 0, nil, nil)
        end
    end
    for _, e in ipairs(Entities:FindAllByClassname("npc_bullseye")) do
        if (e:GetName() or ""):sub(1, #TARGET_NAME) == TARGET_NAME then DoEntFireByInstanceHandle(e, "Kill", "", 0, nil, nil) end
    end
    for _, e in ipairs(Entities:FindAllByClassname("info_target")) do
        if (e:GetName() or ""):sub(1, #PROP_NAME + 1) == PROP_NAME .. "_" then DoEntFireByInstanceHandle(e, "Kill", "", 0, nil, nil) end
    end
    local core = Entities:FindByName(nil, "alyxmp_core")
    if not core then core = SpawnEntityFromTableSynchronous("info_target", { targetname = "alyxmp_core" }) end
    A.core = core
    lastTick = Time()
    core:SetThink(safeTick, "amp_tick", 0)
    if A.World then A.World.Start() end
    if A.VRPanel and A.VRPanel.Init then A.VRPanel.Init(A) end
    if A.Stations and A.Stations.Init then A.Stations.Init(A, A.World); A.Stations.HookMap() end
    if A.Assist and A.Assist.Init then A.Assist.Init(A, A.World) end
    if A.Coop and A.Coop.Init then A.Coop.Init(A, A.World) end
    SpawnEntityFromTableAsynchronous("logic_script", { targetname = "alyxmp_precache", vscripts = "alyxmp/precache.lua" }, function()
        A.ready = true
        A.unloading = false
        A.Emit("ready", A.map)
    end, nil)
end

local function start()
    if A.started then return end
    local ok, err = pcall(startNow)
    if ok then
        A.started = true
    else
        A.Emit("err", "start", tostring(err))
    end
end

A.Emit("hello", A.PROTO, A.VERSION, A.map, IS_VR and 1 or 0, 0, _VERSION)

A.started = false
if A.map == "startup" then
    -- main menu: nothing to draw, just let the launcher know the mod is here
    A.Emit("ready", A.map)
    -- NoVR's menu start waits for the startup map's relay to say "go to the menu". With -novid (the
    -- launcher skips the intro) that relay can fire before NoVR listens for it, which leaves the player
    -- frozen in the debris field facing a blank texture. If NoVR hasn't gone to the menu a moment after
    -- the player appears, do it for NoVR.
    if not IS_VR and GlobalSys:CommandLineCheck("-novid") then
        listen("player_activate", function()
            local p = Entities:GetLocalPlayer()
            if not p then return end
            p:SetThink(function()
                local goToMenu = rawget(_G, "GoToMainMenu")
                if Convars:GetBool("vr_enable_fake_vr") and type(goToMenu) == "function" then
                    A.Emit("err", "startup", "NoVR missed the menu start; going to the menu")
                    goToMenu()
                end
                return nil
            end, "amp_menu_start", 2.5)
        end)
    end
else
    local function startSoon(delay)
        local p = Entities:GetLocalPlayer()
        if p then p:SetThink(function() start() return nil end, "amp_start", delay) end
    end
    -- new map or loaded save: the player entity we see now may be replaced while the save restores,
    -- so the dependable signal is player_activate (NoVR initialises the same way)
    listen("player_activate", function() startSoon(0.1) end)
    -- reloaded by the launcher mid-game: no player_activate will come
    startSoon(0.5)
end
