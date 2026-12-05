-- Alyx MP v1.1.0: Smart Co-op Assist, Context Pins, Anti-Softlock Unstuck & Downed Beacons.
--
-- Wire payloads (via A.Emit("w", ...)):
--   hl <state> <x> <y> <z>   state in: low, down, ok, unstuck
--
-- Pin tags returned by M.ClassifyPin(hitEnt) (all match PinTagRx ^[a-z0-9_]{1,16}$):
--   "enemy", "resin", "ammo", "health", "weapon", "door", "pin"

AMP = AMP or {}

local M = {}

local CFG = {
    PROP_NAME = "amp_pp",
    TAG_LAYOUT = "file://{resources}/layout/alyxmp_nametag.xml",
    MASK_PLAYERSOLID = 33636363,
    HP_LOW = 25,
    HP_OK = 35,
    HP_COOLDOWN = 4.0,
    HP_POLL_INTERVAL = 0.3,
    UNSTUCK_COOLDOWN = 1.5,
    SAFE_RECORD_INTERVAL = 1.0,
    SAFE_HISTORY_MAX = 8,
    SAFE_MIN_STEP = 36,
    SAFE_MAX_DIST = 650,
    BEACON_DOWN_TTL = 45.0,
    BEACON_LOW_TTL = 20.0,
    BEACON_BEAM_H = 56,
    BEACON_ANCHOR_H = 66,
    BEACON_NEAR = 100,
    BEACON_MIN_SCALE = 0.55,
    DEATH_FAST_SEC = 8.0,
    DEATH_SAFE_RESET = 20.0,
    DEATH_HINT_STREAK = 2,
    HL_STATES = { low = true, down = true, ok = true, unstuck = true },
    SKIP_NPCS = {
        npc_bullseye = true,
        npc_enemyfinder = true,
        npc_furniture = true,
        npc_maker = true,
        npc_template_maker = true,
    },
    AMMO_CLASSES = {
        item_hlvr_prop_ammobag = true,
        item_item_crate = true,
        hlvr_weapon_rapidfire_ammo_capsule = true,
    },
    HEALTH_CLASSES = {
        item_healthvial = true,
        item_healthkit = true,
        item_healthcharger = true,
        item_health_station_charger = true,
        item_healthcharger_reservoir = true,
        item_healthcharger_internals = true,
        item_hlvr_health_station_vial = true,
        prop_item_healthvial_capsule = true,
    },
    WEAPON_CLASSES = {
        item_hlvr_multitool = true,
        item_hlvr_prop_flashlight = true,
    },
    DOOR_CLASSES = {
        func_physical_button = true,
        func_rot_button = true,
        info_hlvr_holo_hacking_plug = true,
        item_combine_console = true,
        item_hlvr_combine_console_rack = true,
        item_combine_tank_locker = true,
        info_hlvr_toner_junction = true,
        info_hlvr_toner_port = true,
        prop_animinteractable = true,
    },
}

local atan2 = math.atan2 or math.atan

local S = {
    A = nil,
    W = nil,
    hpState = "ok",
    lastHpEmit = -100,
    lastUnstuck = -100,
    nextHpPoll = 0,
    nextSafeRecord = 0,
    aliveSince = nil,
    wasDead = false,
    sessionTag = 0,
    safeHistory = {},
    beacons = {},
    alertCooldown = {},
}

---------------------------------------------------------------------------------------------------
-- helpers

local function active()
    return S.A ~= nil and S.A.cfg ~= nil and S.A.cfg.mp == "1"
end

local function isVR()
    return S.A ~= nil and S.A.isVR == true
end

local function myId()
    return tonumber(S.A and S.A.cfg and S.A.cfg.id or "0") or 0
end

local function f1(n)
    return string.format("%.1f", n)
end

local function vecStr(v)
    if S.A and S.A.VecStr then return S.A.VecStr(v) end
    return string.format("%.1f %.1f %.1f", v.x, v.y, v.z)
end

local function bitSet(flags, mask)
    return flags ~= nil and math.floor(flags / mask) % 2 == 1
end

local function killEnt(e)
    if S.A and S.A.SafeKill then S.A.SafeKill(e); return end
    if not (e and IsValidEntity(e)) then return end
    if e.GetMoveParent and e:GetMoveParent() ~= nil and e.SetParent then
        pcall(e.SetParent, e, nil, "")
    end
    pcall(e.Kill, e)
end

local function escHtml(s)
    if S.A and S.A.EscHtml then return S.A.EscHtml(s or "?") end
    return (tostring(s or "?"):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local function senderName(from)
    if S.A and S.A.SenderName then return S.A.SenderName(from) end
    local pp = S.A and S.A.puppets and S.A.puppets[from]
    if pp and pp.name and pp.name ~= "" then
        return (string.gsub(pp.name, "_", " "))
    end
    return "Player " .. tostring(from or "?")
end

local function note(msg)
    if S.A and S.A.Note then
        S.A.Note(msg)
    elseif S.A and S.A.Feed then
        S.A.Feed(msg, true)
    end
end

local function emitHl(state, pos)
    if not active() or not S.A or not S.A.Emit or not pos then return end
    S.A.Emit("w", "hl", state, f1(pos.x), f1(pos.y), f1(pos.z))
end

local function parseHlArgs(rest)
    if type(rest) == "table" then
        return rest[1], tonumber(rest[2]), tonumber(rest[3]), tonumber(rest[4])
    elseif type(rest) == "string" then
        local st, xs, ys, zs = rest:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
        return st, tonumber(xs), tonumber(ys), tonumber(zs)
    end
    return nil, nil, nil, nil
end

local function isOurs(e)
    if not (e and IsValidEntity(e)) then return false end
    local name = e:GetName() or ""
    if name == CFG.PROP_NAME or name == "amp_hud" or name == "alyxmp_core" or name == "alyxmp_precache" then
        return true
    end
    if name:sub(1, 10) == "amp_target" or name:sub(1, #CFG.PROP_NAME + 1) == CFG.PROP_NAME .. "_" then
        return true
    end
    return false
end

local function clearStuckCarry(p)
    if p and IsValidEntity(p) then
        DoEntFireByInstanceHandle(p, "ForceDropPhysObjects", "", 0, nil, nil)
    end
    if S.A and S.A.carry then
        local ent = S.A.carry.ent
        if ent and IsValidEntity(ent) then
            pcall(function() ent:Attribute_SetIntValue("picked_up", 0) end)
        end
        S.A.carry = nil
    end
    if S.W and S.W.vrHands then
        S.W.vrHands[0] = nil
        S.W.vrHands[1] = nil
    end
end

---------------------------------------------------------------------------------------------------
-- 1. smart context pin classification

local function classifyOne(ent)
    if not (ent and IsValidEntity(ent)) then return nil end
    if isOurs(ent) then return "pin" end
    local cls = ent.GetClassname and ent:GetClassname() or ""
    if cls == "" or cls == "worldent" or cls == "player" or cls == "generic_actor" then return nil end

    -- Enemies (exclude non-combat helper NPCs)
    if CFG.SKIP_NPCS[cls] then return nil end
    if cls:sub(1, 4) == "npc_" or (ent.IsNPC and ent:IsNPC()) then
        return "enemy"
    end

    -- Resin
    if cls:sub(1, 27) == "item_hlvr_crafting_currency" then
        return "resin"
    end

    -- Ammo
    if cls:sub(1, 15) == "item_hlvr_clip_" or CFG.AMMO_CLASSES[cls] then
        return "ammo"
    end

    -- Health (pens, chargers, grub vials, health station sub-parts)
    if CFG.HEALTH_CLASSES[cls] then
        return "health"
    end

    -- Weapons & tactical items
    if cls:sub(1, 12) == "hlvr_weapon_"
        or cls:sub(1, 17) == "item_hlvr_weapon_"
        or cls:sub(1, 17) == "item_hlvr_grenade"
        or cls:sub(1, 7) == "weapon_"
        or CFG.WEAPON_CLASSES[cls] then
        return "weapon"
    end

    -- Doors, buttons, puzzles, hacking plugs & crafting stations
    if cls:sub(1, 11) == "func_button"
        or cls:sub(1, 9) == "prop_door"
        or cls:sub(1, 9) == "func_door"
        or cls:sub(1, 23) == "prop_hlvr_holo_hacking_"
        or cls:sub(1, 26) == "prop_hlvr_crafting_station"
        or CFG.DOOR_CLASSES[cls] then
        return "door"
    end

    -- Model fallback for health station pads or loose health props
    local mdl = string.lower(ent.GetModelName and ent:GetModelName() or "")
    if mdl ~= "" then
        if mdl:find("combine_health_charger", 1, true)
            or mdl:find("health_vial", 1, true)
            or mdl:find("health_pen", 1, true) then
            return "health"
        end
        if mdl:find("combine_crafting_station", 1, true) then
            return "door"
        end
    end

    return nil
end

function M.ClassifyPin(hitEnt)
    if not (hitEnt and IsValidEntity(hitEnt)) then return "pin" end
    local tag = classifyOne(hitEnt)
    if tag then return tag end
    if hitEnt.GetMoveParent then
        local par = hitEnt:GetMoveParent()
        if par and IsValidEntity(par) then
            local ptag = classifyOne(par)
            if ptag then return ptag end
        end
    end
    return "pin"
end

---------------------------------------------------------------------------------------------------
-- 2. safe anti-softlock unstuck

local function hullClear(p, pos, height)
    local tr = {
        startpos = pos + Vector(0, 0, 2),
        endpos = pos + Vector(0, 0, 4),
        min = Vector(-16, -16, 0),
        max = Vector(16, 16, height or 68),
        ignore = p,
        mask = CFG.MASK_PLAYERSOLID,
    }
    TraceHull(tr)
    return not tr.hit and not tr.startsolid
end

local function probeSafeSpot(p, pos, fromPos, requireLOS)
    local down = {
        startpos = pos + Vector(0, 0, 28),
        endpos = pos + Vector(0, 0, -96),
        min = Vector(-12, -12, 0),
        max = Vector(12, 12, 4),
        ignore = p,
        mask = CFG.MASK_PLAYERSOLID,
    }
    TraceHull(down)
    if not down.hit or down.startsolid then return nil end
    if down.normal and down.normal.z < 0.65 then return nil end
    local ground = Vector(down.pos.x, down.pos.y, down.pos.z + 2)
    if not (hullClear(p, ground, 68) or hullClear(p, ground, 54)) then return nil end
    if requireLOS and fromPos then
        local los = {
            startpos = fromPos + Vector(0, 0, 36),
            endpos = ground + Vector(0, 0, 36),
            ignore = p,
            mask = CFG.MASK_PLAYERSOLID,
        }
        TraceLine(los)
        if los.hit then return nil end
    end
    return ground
end

local function recordSafeSpot(now, p)
    if now < S.nextSafeRecord then return end
    S.nextSafeRecord = now + CFG.SAFE_RECORD_INTERVAL
    if p:GetHealth() <= 0 then return end
    local org = p:GetOrigin()
    -- Only record positions where the player has clear standing hull and solid floor beneath feet
    if not hullClear(p, org, 64) then return end
    local down = {
        startpos = org + Vector(0, 0, 12),
        endpos = org + Vector(0, 0, -24),
        min = Vector(-12, -12, 0),
        max = Vector(12, 12, 4),
        ignore = p,
        mask = CFG.MASK_PLAYERSOLID,
    }
    TraceHull(down)
    if not down.hit or down.startsolid or (down.normal and down.normal.z < 0.7) then return end
    local last = S.safeHistory[#S.safeHistory]
    if last and (last - org):Length() < CFG.SAFE_MIN_STEP then return end
    table.insert(S.safeHistory, Vector(org.x, org.y, org.z))
    while #S.safeHistory > CFG.SAFE_HISTORY_MAX do
        table.remove(S.safeHistory, 1)
    end
end

local UNSTUCK_DIRS = {
    { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 },
    { 0.707, 0.707 }, { -0.707, 0.707 }, { 0.707, -0.707 }, { -0.707, -0.707 },
}
local UNSTUCK_RADII = { 28, 52, 84, 120 }
local UNSTUCK_Z = { 0, 20, 40 }

local function findLocalEscape(p, org, requireLOS)
    for _, r in ipairs(UNSTUCK_RADII) do
        for _, dz in ipairs(UNSTUCK_Z) do
            for _, d in ipairs(UNSTUCK_DIRS) do
                local cand = Vector(org.x + d[1] * r, org.y + d[2] * r, org.z + dz)
                local safe = probeSafeSpot(p, cand, org, requireLOS)
                if safe then return safe end
            end
        end
    end
    return nil
end

local function findTeammateEscape(p, org)
    local curMap = (S.A and S.A.map) or GetMapName()
    local mates = {}
    for _, pp in pairs((S.A and S.A.puppets) or {}) do
        if pp and pp.renderPos and (not pp.map or pp.map == curMap) and not bitSet(pp.flags or 0, 4) then
            table.insert(mates, { pp = pp, dist = (pp.renderPos - org):Length() })
        end
    end
    table.sort(mates, function(a, b) return a.dist < b.dist end)
    for _, entry in ipairs(mates) do
        local base = entry.pp.renderPos
        for _, r in ipairs({ 52, 84 }) do
            for _, d in ipairs(UNSTUCK_DIRS) do
                local cand = Vector(base.x + d[1] * r, base.y + d[2] * r, base.z + 8)
                local safe = probeSafeSpot(p, cand, base, true)
                if safe then return safe, entry.pp.name end
            end
        end
        local direct = probeSafeSpot(p, base, nil, false)
        if direct then return direct, entry.pp.name end
    end
    return nil, nil
end

local function movePlayerSafe(p, dest)
    local delta = dest - p:GetOrigin()
    if isVR() and p.GetHMDAnchor then
        local ok, anchor = pcall(function() return p:GetHMDAnchor() end)
        if ok and anchor and IsValidEntity(anchor) then
            anchor:SetOrigin(anchor:GetOrigin() + delta)
        end
    end
    p:SetOrigin(dest)
    if p.SetVelocity then pcall(p.SetVelocity, p, Vector(0, 0, 0)) end
end

function M.Unstuck(p)
    p = p or Entities:GetLocalPlayer()
    if not (p and IsValidEntity(p)) then return false, "no_player" end
    if p:GetHealth() <= 0 then
        note("Unstuck unavailable while downed")
        return false, "dead"
    end
    local now = Time()
    if now - S.lastUnstuck < CFG.UNSTUCK_COOLDOWN then
        return false, "cooldown"
    end
    S.lastUnstuck = now
    clearStuckCarry(p)

    local org = p:GetOrigin()
    -- Priority A: nearby clear floor with line-of-sight, then without LOS (if wedged inside geometry)
    local dest = findLocalEscape(p, org, true)
    local via = ""
    if not dest then
        dest = findLocalEscape(p, org, false)
    end

    -- Priority B: recent recorded safe breadcrumb on solid floor
    if not dest then
        for i = #S.safeHistory, 1, -1 do
            local hist = S.safeHistory[i]
            if (hist - org):Length() <= CFG.SAFE_MAX_DIST then
                local safe = probeSafeSpot(p, hist, nil, false)
                if safe then
                    dest = safe
                    via = " (last safe spot)"
                    break
                end
            end
        end
    end

    -- Priority C: nearest living teammate
    if not dest then
        local mateDest, mateName = findTeammateEscape(p, org)
        if mateDest then
            dest = mateDest
            via = mateName and (" (near " .. string.gsub(mateName, "_", " ") .. ")") or " (near teammate)"
        end
    end

    if not dest then
        note("Unstuck: no clear floor found - try /checkpoint or /tp")
        return false, "no_spot"
    end

    movePlayerSafe(p, dest)
    note("Unstuck: moved to safe spot" .. via)
    emitHl("unstuck", dest)
    return true, dest
end

---------------------------------------------------------------------------------------------------
-- 3. death-loop guard & local health telemetry

local function ensureDeathGuard()
    if not S.A then return nil end
    local curMap = GetMapName()
    local dg = S.A.deathGuard
    if not dg or dg.map ~= curMap then
        dg = { map = curMap, count = 0, notifiedTag = -1 }
        S.A.deathGuard = dg
    end
    return dg
end

local function handleLocalDeath(p, now)
    clearStuckCarry(p)
    local dg = ensureDeathGuard()
    if not dg then return end
    local survival = S.aliveSince and (now - S.aliveSince) or 0
    if survival < CFG.DEATH_FAST_SEC then
        dg.count = (dg.count or 0) + 1
    else
        dg.count = 0
    end
    if dg.count >= CFG.DEATH_HINT_STREAK then
        note("Death loop detected (" .. dg.count .. "x <8s) - use /stuck or /checkpoint")
    end
end

function M.OnPlayerHealth(p, hp)
    p = p or Entities:GetLocalPlayer()
    if not (p and IsValidEntity(p)) then return end
    hp = tonumber(hp)
    if hp == nil then hp = p:GetHealth() end
    local now = Time()

    local coopDown = S.A and S.A.Coop and S.A.Coop.IsDowned and S.A.Coop.IsDowned()
    if hp <= 0 or coopDown then
        if hp <= 0 and not S.wasDead then
            S.wasDead = true
            handleLocalDeath(p, now)
        end
        if S.hpState ~= "down" then
            S.hpState = "down"
            S.lastHpEmit = now
            emitHl("down", p:GetOrigin())
        end
        return
    end

    S.wasDead = false
    if not S.aliveSince then S.aliveSince = now end

    local nextState = S.hpState
    if hp <= CFG.HP_LOW then
        nextState = "low"
    elseif hp > CFG.HP_OK then
        nextState = "ok"
    elseif S.hpState == "down" and hp > 15 then
        nextState = "ok"
    end

    if nextState ~= S.hpState then
        if now - S.lastHpEmit >= CFG.HP_COOLDOWN or S.hpState == "down" then
            S.hpState = nextState
            S.lastHpEmit = now
            emitHl(nextState, p:GetOrigin())
        end
    end
end

---------------------------------------------------------------------------------------------------
-- 4. remote teammate low-hp / downed alerts & world beacons

local function destroyBeacon(b)
    if not b then return end
    killEnt(b.panel)
    killEnt(b.anchor)
    if b.beam and IsValidEntity(b.beam) then
        DoEntFireByInstanceHandle(b.beam, "TurnOff", "", 0, nil, nil)
        killEnt(b.beam)
    end
    killEnt(b.b0)
    killEnt(b.b1)
    b.panel, b.anchor, b.beam, b.b0, b.b1 = nil, nil, nil, nil, nil
end

local function beaconText(b, distM)
    local clean = escHtml(b.name)
    local prefix = b.state == "down"
        and "<font color='#ff5544'>[!] DOWN</font> "
        or "<font color='#ffaa33'>[!] LOW HP</font> "
    return string.format("%s%s<br><span class='Dist'>%d m</span>", prefix, clean, math.floor((distM or 0) + 0.5))
end

local function updateBeaconVisual(from, b, now, p)
    if (S.A and (S.A.unloading or S.A.transitioning)) or not (p and IsValidEntity(p)) then
        destroyBeacon(b)
        return
    end

    -- Follow live puppet pose for low-HP teammates (keep downed beacon at downed spot if puppet vanished)
    local pp = S.A and S.A.puppets and S.A.puppets[from]
    if pp and pp.renderPos and (not pp.map or pp.map == ((S.A and S.A.map) or GetMapName())) then
        if b.state == "low" then
            b.pos = Vector(pp.renderPos.x, pp.renderPos.y, pp.renderPos.z)
        end
    end

    local base = b.pos
    local anchorPos = Vector(base.x, base.y, base.z + CFG.BEACON_ANCHOR_H)
    local eye = p:EyePosition()
    local distM = (base - p:GetOrigin()):Length() / 39.37
    local msg = beaconText(b, distM)

    if not (b.panel and IsValidEntity(b.panel) and b.anchor and IsValidEntity(b.anchor)) then
        destroyBeacon(b)
        local d = anchorPos - eye
        local yaw = math.deg(atan2(d.y, d.x))
        local anchor = SpawnEntityFromTableSynchronous("info_target", {
            targetname = CFG.PROP_NAME,
            origin = vecStr(anchorPos),
        })
        local panel = SpawnEntityFromTableSynchronous("point_clientui_world_text_panel", {
            targetname = CFG.PROP_NAME,
            message = msg,
            dialog_layout_name = CFG.TAG_LAYOUT,
            width = "56",
            height = "12",
            panel_dpi = "32",
            horizontal_align = "1",
            vertical_align = "1",
            ignore_depth = "1",
            lit = "0",
            ignore_input = "1",
            exclude_from_save_games = "1",
            origin = vecStr(anchorPos),
            angles = string.format("0 %.1f 90", yaw - 90),
        })
        if anchor and panel then
            panel:SetParent(anchor, "")
            b.anchor, b.panel, b.yaw, b.msg, b.scale = anchor, panel, yaw, msg, 1
        else
            killEnt(panel)
            killEnt(anchor)
            if DebugDrawText then
                local plain = (b.state == "down" and "[!] DOWN " or "[!] LOW HP ") .. b.name
                pcall(DebugDrawText, anchorPos, plain, false, 0.25)
            end
        end
    elseif msg ~= b.msg then
        b.msg = msg
        DoEntFireByInstanceHandle(b.panel, "SetMessage", msg, 0, nil, nil)
    end

    if b.anchor and IsValidEntity(b.anchor) then
        local scale = math.max(CFG.BEACON_MIN_SCALE, (anchorPos - eye):Length() / CFG.BEACON_NEAR)
        if math.abs(scale - (b.scale or 1)) > 0.02 * scale then
            b.scale = scale
            b.anchor:SetAbsScale(scale)
        end
        local d = anchorPos - eye
        b.anchor:SetAbsOrigin(anchorPos)
        b.anchor:SetAngles(0, math.deg(atan2(d.y, d.x)) - (b.yaw or 0), 0)
    end

    -- Vertical laser beacon for instant spatial readability in VR and NoVR
    local beamTop = Vector(base.x, base.y, base.z + CFG.BEACON_BEAM_H)
    local color = b.state == "down" and "255 60 60" or "255 180 50"
    if not (b.beam and IsValidEntity(b.beam) and b.b0 and IsValidEntity(b.b0) and b.b1 and IsValidEntity(b.b1) and b.color == color) then
        if b.beam and IsValidEntity(b.beam) then
            DoEntFireByInstanceHandle(b.beam, "TurnOff", "", 0, nil, nil)
            killEnt(b.beam)
        end
        killEnt(b.b0)
        killEnt(b.b1)
        local n0 = CFG.PROP_NAME .. "_hl0_" .. tostring(from)
        local n1 = CFG.PROP_NAME .. "_hl1_" .. tostring(from)
        local b0 = SpawnEntityFromTableSynchronous("info_target", { targetname = n0, origin = vecStr(base) })
        local b1 = SpawnEntityFromTableSynchronous("info_target", { targetname = n1, origin = vecStr(beamTop) })
        local beam = SpawnEntityFromTableSynchronous("env_beam", {
            targetname = CFG.PROP_NAME,
            origin = vecStr(base),
            LightningStart = n0,
            LightningEnd = n1,
            texture = "materials/sprites/laserbeam.vmat",
            rendercolor = color,
            renderamt = "255",
            BoltWidth = b.state == "down" and "2.0" or "1.4",
            NoiseAmplitude = "0",
            life = "0",
            spawnflags = "1",
        })
        if b0 and b1 and beam then
            b.b0, b.b1, b.beam, b.color = b0, b1, beam, color
        else
            killEnt(beam)
            killEnt(b0)
            killEnt(b1)
            b.b0, b.b1, b.beam, b.color = nil, nil, nil, nil
        end
    else
        b.b0:SetAbsOrigin(base)
        b.b1:SetAbsOrigin(beamTop)
        b.beam:SetAbsOrigin(base)
    end
end

function M.Receive(from, kind, rest)
    if kind ~= "hl" then return false end
    if from == myId() then return true end
    local state, x, y, z = parseHlArgs(rest)
    if not state or not CFG.HL_STATES[state] or not (x and y and z) then return true end
    local now = Time()
    local name = senderName(from)
    local pos = Vector(x, y, z)

    if state == "down" then
        local existing = S.beacons[from]
        if existing and existing.state ~= "down" then destroyBeacon(existing) end
        S.beacons[from] = {
            state = "down",
            name = name,
            pos = pos,
            createdAt = now,
            expiresAt = now + CFG.BEACON_DOWN_TTL,
            panel = existing and existing.state == "down" and existing.panel or nil,
            anchor = existing and existing.state == "down" and existing.anchor or nil,
            beam = existing and existing.state == "down" and existing.beam or nil,
            b0 = existing and existing.state == "down" and existing.b0 or nil,
            b1 = existing and existing.state == "down" and existing.b1 or nil,
            yaw = existing and existing.state == "down" and existing.yaw or nil,
            msg = existing and existing.state == "down" and existing.msg or nil,
            scale = existing and existing.state == "down" and existing.scale or nil,
            color = existing and existing.state == "down" and existing.color or nil,
        }
        local ck = tostring(from) .. "_down"
        if now >= (S.alertCooldown[ck] or 0) then
            S.alertCooldown[ck] = now + 5.0
            if S.A and S.A.cfg and S.A.cfg.cooprevive == "0" then
                note("[!] " .. name .. " is DOWN!")
            end
            pcall(StartSoundEventFromPosition, "PanoUI.SelectPositive", pos)
        end
    elseif state == "low" then
        local existing = S.beacons[from]
        if existing and existing.state ~= "low" then destroyBeacon(existing) end
        S.beacons[from] = {
            state = "low",
            name = name,
            pos = pos,
            createdAt = now,
            expiresAt = now + CFG.BEACON_LOW_TTL,
            panel = existing and existing.state == "low" and existing.panel or nil,
            anchor = existing and existing.state == "low" and existing.anchor or nil,
            beam = existing and existing.state == "low" and existing.beam or nil,
            b0 = existing and existing.state == "low" and existing.b0 or nil,
            b1 = existing and existing.state == "low" and existing.b1 or nil,
            yaw = existing and existing.state == "low" and existing.yaw or nil,
            msg = existing and existing.state == "low" and existing.msg or nil,
            scale = existing and existing.state == "low" and existing.scale or nil,
            color = existing and existing.state == "low" and existing.color or nil,
        }
        local ck = tostring(from) .. "_low"
        if now >= (S.alertCooldown[ck] or 0) then
            S.alertCooldown[ck] = now + 8.0
            note("[!] " .. name .. " has LOW HP!")
        end
    elseif state == "ok" then
        local existing = S.beacons[from]
        if existing then
            local wasDown = existing.state == "down"
            destroyBeacon(existing)
            S.beacons[from] = nil
            if wasDown then
                note(name .. " recovered")
            end
        end
    elseif state == "unstuck" then
        local ck = tostring(from) .. "_unstuck"
        if now >= (S.alertCooldown[ck] or 0) then
            S.alertCooldown[ck] = now + 4.0
            note(name .. " used /unstuck")
        end
    end
    return true
end

---------------------------------------------------------------------------------------------------
-- lifecycle & tick

function M.Init(A, W)
    S.A = A or AMP
    S.W = W or (S.A and S.A.World)
    if S.A then S.A.Assist = M end
    ensureDeathGuard()
    M.Reset()
end

function M.RemovePeer(id)
    id = tonumber(id)
    if not id then return end
    if S.beacons[id] then
        destroyBeacon(S.beacons[id])
        S.beacons[id] = nil
    end
end

function M.Reset()
    for id, b in pairs(S.beacons) do
        destroyBeacon(b)
        S.beacons[id] = nil
    end
    S.beacons = {}
    S.alertCooldown = {}
    S.safeHistory = {}
    S.hpState = "ok"
    S.lastHpEmit = -100
    S.lastUnstuck = -100
    S.nextHpPoll = 0
    S.nextSafeRecord = 0
    S.aliveSince = nil
    S.wasDead = false
    S.sessionTag = (S.sessionTag or 0) + 1
end

function M.Tick(now, p)
    if not (p and IsValidEntity(p)) then return end
    local hp = p:GetHealth()

    -- Track local survival & death-loop guard notification after reload
    if hp > 0 then
        if not S.aliveSince then S.aliveSince = now end
        local dg = ensureDeathGuard()
        if dg then
            local aliveFor = now - S.aliveSince
            if dg.count >= CFG.DEATH_HINT_STREAK and aliveFor >= 1.5 and dg.notifiedTag ~= S.sessionTag then
                dg.notifiedTag = S.sessionTag
                note("Rapid deaths detected (" .. dg.count .. "x <8s) - try /stuck or /checkpoint")
            elseif aliveFor >= CFG.DEATH_SAFE_RESET and dg.count > 0 then
                dg.count = 0
            end
        end
        recordSafeSpot(now, p)
    end

    -- Periodic health poll catches healing recovery (health pen / health station don't fire player_hurt)
    if now >= S.nextHpPoll then
        S.nextHpPoll = now + CFG.HP_POLL_INTERVAL
        M.OnPlayerHealth(p, hp)
    end

    -- Update active teammate world beacons
    local curMap = (S.A and S.A.map) or GetMapName()
    for from, b in pairs(S.beacons) do
        local pp = S.A and S.A.puppets and S.A.puppets[from]
        local coopDown = S.A and S.A.Coop and S.A.Coop.IsRemoteDown and S.A.Coop.IsRemoteDown(from)
        local expired = now >= b.expiresAt
            or (pp and pp.map and pp.map ~= curMap)
            or (b.state == "down" and not coopDown and pp and not bitSet(pp.flags or 0, 4) and (now - b.createdAt) > 4.0)
        if expired then
            destroyBeacon(b)
            S.beacons[from] = nil
        else
            updateBeaconVisual(from, b, now, p)
        end
    end
end

AMP.Assist = M
return M
