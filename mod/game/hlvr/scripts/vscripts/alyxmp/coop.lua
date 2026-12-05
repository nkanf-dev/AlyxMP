-- Alyx MP v1.1.0: L4D2-style Co-op Downed/Revive, Barnacle Alert, Touch-Heal, Wipe & Item Sharing.
-- Wire ("w"): cp hp|down|dead|rev|heal|barn|wipe, sp <seq> <class> <x y z ax ay az vx vy vz>
AMP = AMP or {}
local M, atan2 = {}, math.atan2 or math.atan
local CFG = {
    PROP = "amp_pp", FILTER = "amp_down_nodmg", SPEEDMOD = "amp_down_speed", LAYOUT = "file://{resources}/layout/alyxmp_nametag.xml",
    BLEED = 30.0, PULSE = 2.0, WIPE = 2.0, REV_D = 96.0, HAND_D = 56.0, REV_T = 2.5, VIAL_T = 1.8,
    HEAL_D = 44.0, HEAL_CD = 4.0, HEAL_AMT = 30, TOSS_CD = 1.0, PULL_WIN = 2.0, BARN_TTL = 20.0,
    ITEMS = {
        item_hlvr_clip_energygun = "Pistol Clip", item_hlvr_clip_energygun_multiple = "Pistol Clips",
        item_hlvr_clip_shotgun_single = "Shotgun Shell",
        item_hlvr_clip_shotgun_multiple = "Shotgun Shells", item_hlvr_clip_rapidfire = "SMG Power Cell",
        item_healthvial = "Health Pen", item_hlvr_grenade_frag = "Frag Grenade", item_hlvr_grenade_xen = "Xen Grenade",
    },
    TOSS = {
        pistol = "item_hlvr_clip_energygun", shotgun = "item_hlvr_clip_shotgun_single",
        smg = "item_hlvr_clip_rapidfire", health = "item_healthvial",
        grenade = "item_hlvr_grenade_frag", xen = "item_hlvr_grenade_xen",
    },
}
local S = {
    A = nil, W = nil, downed = false, dead = false, downUntil = 0, nextPulse = 0, filter = nil, speedMod = nil,
    lastHpT = -100, lastHp = nil, revId = nil, revT0 = nil, revMsgT = 0, revStep = 0, revPanel = nil, revAnchor = nil, respawnAt = nil, nextDeadMsg = 0,
    healCd = {}, remote = {}, barns = {}, rally = nil, lastRallyAt = -100, wipeT0 = nil, wipeSent = false, wipeAck = false,
    pullUntil = -1, lastPick = nil, shareEnts = {}, seenSp = {}, vials = {}, lastToss = -100, spSeq = 0, lastConsumedAt = -100,
    armedUntil = -1, armedEnts = {},
}
local function cfgOn(k) return S.A == nil or S.A.cfg == nil or S.A.cfg[k] ~= "0" end
local function active() return S.A ~= nil and S.A.cfg ~= nil and S.A.cfg.mp == "1" end
local function myId() return tonumber(S.A and S.A.cfg and S.A.cfg.id or "0") or 0 end
local function f1(n) return string.format("%.1f", n) end
local function vstr(v)
    if S.A and S.A.VecStr then return S.A.VecStr(v) end
    return string.format("%.1f %.1f %.1f", v.x, v.y, v.z)
end
local function safeKill(e)
    if S.A and S.A.SafeKill then S.A.SafeKill(e); return end
    if not (e and IsValidEntity(e)) then return end
    if e.GetMoveParent and e:GetMoveParent() ~= nil and e.SetParent then pcall(e.SetParent, e, nil, "") end
    pcall(e.Kill, e)
end
local function escHtml(s)
    if S.A and S.A.EscHtml then return S.A.EscHtml(s or "?") end
    return (tostring(s or "?"):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end
local function emitW(...) if active() and S.A and S.A.Emit then S.A.Emit("w", ...) end end
local function note(msg) if S.A and S.A.Note then S.A.Note(msg) elseif S.A and S.A.Feed then S.A.Feed(msg, true) end end
local function who(id)
    if S.A and S.A.SenderName then return S.A.SenderName(id) end
    local pp = S.A and S.A.puppets and S.A.puppets[id]
    return (pp and pp.name and pp.name ~= "") and (string.gsub(pp.name, "_", " ")) or ("Player " .. tostring(id or "?"))
end

local function stampExternal(ent, ref)
    if not (ent and IsValidEntity(ent) and S.W) then return end
    if S.W.StampExternal then pcall(S.W.StampExternal, ent, ref)
    elseif S.W.info then
        local i = { h = 0, n = 0, pos = ent:GetOrigin(), ref = ref }
        S.W.info[ent] = i
        if S.W.infoIdx then S.W.infoIdx[ent:GetEntityIndex()] = i end
    end
end
local function pulseFade(p)
    if not (p and IsValidEntity(p)) then return end
    local f = SpawnEntityFromTableSynchronous("env_fade", {
        targetname = CFG.PROP, duration = "0.5", holdtime = "0.4", rendercolor = "180 15 15 95", spawnflags = "1",
    })
    if f then DoEntFireByInstanceHandle(f, "Fade", "", 0, p, p); DoEntFireByInstanceHandle(f, "Kill", "", 1.1, nil, nil) end
end
local function exitDowned(p)
    local hadState = S.downed or S.dead or (S.filter ~= nil) or (S.speedMod ~= nil) or (S.respawnAt ~= nil)
    S.downed, S.downUntil, S.respawnAt = false, 0, nil
    if not hadState then return end
    if p and IsValidEntity(p) then
        DoEntFireByInstanceHandle(p, "SetDamageFilter", "", 0, nil, nil)
        if S.speedMod and IsValidEntity(S.speedMod) then
            DoEntFireByInstanceHandle(S.speedMod, "ModifySpeed", "1.0", 0, p, p)
        end
    end
    if S.filter and IsValidEntity(S.filter) then safeKill(S.filter) end
    S.filter = nil
end
local function enterDead(p)
    exitDowned(p); if S.dead then return end; S.dead = true
    local o = p:GetOrigin(); emitW("cp", "dead", f1(o.x), f1(o.y), f1(o.z))
    if S.A and S.A.Emit then S.A.Emit("coop_dead") end
end
local function emitHp(hp, now)
    if not active() then return end
    local h = math.floor(math.max(0, math.min(100, hp)) + 0.5)
    if h ~= S.lastHp and (now - S.lastHpT >= 0.5) and (S.lastHp == nil or h < 75 or math.abs(h - S.lastHp) >= 10) then
        S.lastHpT, S.lastHp = now, h
        emitW("cp", "hp", h)
    end
end
local function evalHealth(p, hp, now)
    emitHp(hp, now)
    if type(S.wipeAck) == "number" and now - S.wipeAck > 12.0 then S.wipeAck = false end
    if type(S.wipeSent) == "number" and now - S.wipeSent > 12.0 then S.wipeSent = false end
    if not active() or not cfgOn("cooprevive") or S.wipeAck or S.wipeSent then
        if S.downed or S.dead then S.dead = false; exitDowned(p) end
        return
    end
    if hp <= 0 then enterDead(p); return end
    if S.dead then return end
    local buddha = Convars and Convars.GetBool and Convars:GetBool("buddha")
    if not S.downed and ((hp > 0 and hp <= 15) or (buddha and hp == 1)) then
        S.downed, S.downUntil, S.nextPulse = true, now + CFG.BLEED, now + CFG.PULSE
        if not (S.filter and IsValidEntity(S.filter)) then
            S.filter = Entities:FindByName(nil, CFG.FILTER) or SpawnEntityFromTableSynchronous(
                "filter_damage_type", { targetname = CFG.FILTER, Negated = "1", damagetype = "-1" })
        end
        DoEntFireByInstanceHandle(p, "SetDamageFilter", CFG.FILTER, 0, nil, nil)
        if not (S.speedMod and IsValidEntity(S.speedMod)) then
            S.speedMod = Entities:FindByName(nil, CFG.SPEEDMOD) or SpawnEntityFromTableSynchronous(
                "player_speedmod", { targetname = CFG.SPEEDMOD })
        end
        if S.speedMod and IsValidEntity(S.speedMod) then
            DoEntFireByInstanceHandle(S.speedMod, "ModifySpeed", "0.35", 0, p, p)
        end
        pulseFade(p)
        local o = p:GetOrigin()
        emitW("cp", "down", f1(o.x), f1(o.y), f1(o.z))
        note("DOWNED! Bleedout in 30s - wait for revive")
    elseif S.downed and hp > 15 then exitDowned(p) end
end
local function handId(info)
    local pri = (S.A and S.A.vrLeftPrimary) and 0 or 1
    return (info and tonumber(info.vr_tip_attachment) == 2) and (1 - pri) or pri
end
local function resolveEnt(info, ent)
    if ent and IsValidEntity(ent) then return ent end
    if not info then return nil end
    local idx = tonumber(info.entindex)
    if idx then local e = EntIndexToHScript(idx); if e and IsValidEntity(e) then return e end end
    if S.W and S.W.vrHands then local h = S.W.vrHands[handId(info)]; if h and IsValidEntity(h) then return h end end
    if info.item_name and info.item_name ~= "" then local e = Entities:FindByName(nil, info.item_name); if e and IsValidEntity(e) then return e end end
    if info.item and S.lastPick and IsValidEntity(S.lastPick.ent) and S.lastPick.ent:GetClassname() == info.item then return S.lastPick.ent end
    return nil
end
local function emitShare(ent, cls, wasArmed)
    S.spSeq = (S.spSeq or 0) + 1
    local seq, pos, ang = S.spSeq, ent:GetAbsOrigin(), ent:GetAngles()
    local vel = (GetPhysVelocity and GetPhysVelocity(ent)) or Vector(0, 0, 0)
    local sx, sy, sz = f1(pos.x), f1(pos.y), f1(pos.z)
    local rx, ry, rz = math.floor(tonumber(sx) + 0.5), math.floor(tonumber(sy) + 0.5), math.floor(tonumber(sz) + 0.5)
    local ref = string.format("=amp_sp_%d_%d@%d,%d,%d", myId(), seq, rx, ry, rz)
    stampExternal(ent, ref)
    emitW("sp", seq, cls, sx, sy, sz, f1(ang.x), f1(ang.y), f1(ang.z), f1(vel.x), f1(vel.y), f1(vel.z))
    if wasArmed then emitW("cp", "garm", ref) end
    note("Shared " .. CFG.ITEMS[cls])
end
local function vrHand(p, id)
    if S.A and S.A.GetVRHandEnt then local g, h = S.A.GetVRHandEnt(p, id); return h or g end
    local hmd = p.GetHMDAvatar and p:GetHMDAvatar()
    return (hmd and IsValidEntity(hmd) and hmd.GetVRHand) and hmd:GetVRHand(id) or nil
end
local function handPressing(p, h)
    if not (h and IsValidEntity(h) and p.IsDigitalActionOnForHand) then return false end
    local lit = (h.GetLiteralHandType and h:GetLiteralHandType()) or (1 - (h.GetHandID and h:GetHandID() or 0))
    for _, act in ipairs({ 3, 4, 15 }) do local v = p:IsDigitalActionOnForHand(lit, act); if v == true or v == 1 then return true end end
    return false
end
local function heldVial(p)
    for hid = 0, 1 do
        local cls = S.W and S.W.GetVRHandItemClass and S.W.GetVRHandItemClass(hid)
        local hv = S.vials[hid]
        if cls == "item_healthvial" or (hv and IsValidEntity(hv) and hv:GetClassname() == "item_healthvial") then
            local h = vrHand(p, hid)
            return true, (h and IsValidEntity(h) and h:GetOrigin()) or (hv and IsValidEntity(hv) and hv:GetOrigin()) or p:GetOrigin()
        end
    end
    if S.A and S.A.lastSent and S.A.lastSent.weapon == 7 then return true, p:GetOrigin() + Vector(0, 0, 36) end
    return false, nil
end
local function destroyBeacon(b)
    if b then
        safeKill(b.panel)
        safeKill(b.anchor)
        b.panel, b.anchor = nil, nil
    end
end
local function updateBeacon(b, p)
    if (S.A and (S.A.unloading or S.A.transitioning)) or not (p and IsValidEntity(p)) then destroyBeacon(b); return end
    local ap, eye = b.pos + Vector(0, 0, 86), p:EyePosition()
    if not (b.panel and IsValidEntity(b.panel) and b.anchor and IsValidEntity(b.anchor)) then
        destroyBeacon(b)
        local d = ap - eye
        local yaw = math.deg(atan2(d.y, d.x))
        local anchor = SpawnEntityFromTableSynchronous("info_target", { targetname = CFG.PROP, origin = vstr(ap) })
        local txt = b.msgPrefix or "<font color='#ff4444'>[BARNACLE! SHOOT IT!]</font> "
        local panel = SpawnEntityFromTableSynchronous("point_clientui_world_text_panel", {
            targetname = CFG.PROP, message = txt .. escHtml(b.name),
            dialog_layout_name = CFG.LAYOUT, width = "64", height = "12", panel_dpi = "32",
            horizontal_align = "1", vertical_align = "1", ignore_depth = "1", lit = "0", ignore_input = "1",
            exclude_from_save_games = "1", origin = vstr(ap), angles = string.format("0 %.1f 90", yaw - 90),
        })
        if anchor and panel then panel:SetParent(anchor, ""); b.anchor, b.panel, b.yaw = anchor, panel, yaw
        else
            safeKill(panel)
            safeKill(anchor)
            if DebugDrawText then pcall(DebugDrawText, ap, "[BARNACLE! SHOOT IT!] " .. b.name, false, 0.2) end
        end
    end
    if b.anchor and IsValidEntity(b.anchor) then
        local d = ap - eye
        b.anchor:SetAbsScale(math.max(0.55, d:Length() / 100)); b.anchor:SetAbsOrigin(ap)
        b.anchor:SetAngles(0, math.deg(atan2(d.y, d.x)) - (b.yaw or 0), 0)
    end
end
local function tickAssist(now, p, m)
    local hasVial, vialPos = heldVial(p)
    local a = p:EyeAngles()
    local cp = math.cos(math.rad(a.x))
    local eye, fwd, pOrg = p:EyePosition(), Vector(cp * math.cos(math.rad(a.y)), cp * math.sin(math.rad(a.y)), -math.sin(math.rad(a.x))), p:GetOrigin()
    local h0, h1 = vrHand(p, 0), vrHand(p, 1)
    local bestId, bestD = nil, CFG.REV_D
    for id, st in pairs(S.remote) do
        local pp = S.A and S.A.puppets and S.A.puppets[id]
        local tpos = (pp and pp.renderPos) or st.pos
        if (not pp or not pp.map or pp.map == m) and tpos then
            if st.state == "down" and (not st.downAt or now - st.downAt <= CFG.BLEED + 5.0) then
                local d = (pOrg - tpos):Length()
                if h0 and IsValidEntity(h0) then d = math.min(d, (h0:GetOrigin() - tpos):Length()) end
                if h1 and IsValidEntity(h1) then d = math.min(d, (h1:GetOrigin() - tpos):Length()) end
                if d <= bestD then bestD, bestId = d, id end
            elseif hasVial and vialPos and st.state == "ok" and (st.hp or 100) < 75 and now >= (S.healCd[id] or 0) then
                if math.min((vialPos - tpos):Length(), (vialPos - (tpos + Vector(0, 0, 36))):Length()) <= CFG.HEAL_D then
                    S.healCd[id] = now + CFG.HEAL_CD; emitW("cp", "heal", id, CFG.HEAL_AMT)
                    st.hp = math.min(75, (st.hp or 50) + CFG.HEAL_AMT)
                    pcall(StartSoundEventFromPosition, "HealthPen.Success01", tpos)
                    note("Healed " .. who(id) .. " (+" .. CFG.HEAL_AMT .. " HP)"); break
                end
            end
        end
    end
    if bestId then
        local pp = S.A and S.A.puppets and S.A.puppets[bestId]
        local tpos = (pp and pp.renderPos) or S.remote[bestId].pos
        local center = tpos + Vector(0, 0, 32)
        local nearH = (h0 and IsValidEntity(h0) and ((h0:GetOrigin() - center):Length() <= CFG.HAND_D or handPressing(p, h0)))
            or (h1 and IsValidEntity(h1) and ((h1:GetOrigin() - center):Length() <= CFG.HAND_D or handPressing(p, h1)))
        if fwd:Dot((center - eye):Normalized()) >= 0.78 or nearH then
            if S.revId ~= bestId then S.revId, S.revT0, S.revMsgT, S.revStep = bestId, now, 0, 0 end
            local req, el = hasVial and CFG.VIAL_T or CFG.REV_T, now - S.revT0
            local pct = math.min(100, math.floor(el / req * 100))
            local step = math.floor(pct / 25)
            if step > (S.revStep or 0) and step < 4 then
                S.revStep = step
                pcall(StartSoundEventFromPosition, "PanoUI.Rollover", tpos)
            end
            local bars = math.floor(pct / 20)
            local rmsg = string.format("<font color='#6ee79c'>REVIVING %s</font><br>[%s%s] %d%%",
                escHtml(who(bestId)), string.rep("=", bars), string.rep(".", 5 - bars), pct)
            local rpos = tpos + Vector(0, 0, 58)
            if not (S.revPanel and IsValidEntity(S.revPanel) and S.revAnchor and IsValidEntity(S.revAnchor)) then
                safeKill(S.revPanel); safeKill(S.revAnchor)
                local d = rpos - eye; local yaw = math.deg(atan2(d.y, d.x))
                S.revAnchor = SpawnEntityFromTableSynchronous("info_target", { targetname = CFG.PROP, origin = vstr(rpos) })
                S.revPanel = SpawnEntityFromTableSynchronous("point_clientui_world_text_panel", {
                    targetname = CFG.PROP, message = rmsg, dialog_layout_name = CFG.LAYOUT,
                    width = "56", height = "12", panel_dpi = "32", horizontal_align = "1", vertical_align = "1",
                    ignore_depth = "1", lit = "0", ignore_input = "1", exclude_from_save_games = "1",
                    origin = vstr(rpos), angles = string.format("0 %.1f 90", yaw - 90),
                })
                if S.revAnchor and S.revPanel then S.revPanel:SetParent(S.revAnchor, ""); S.revYaw = yaw
                else safeKill(S.revPanel); safeKill(S.revAnchor); S.revPanel, S.revAnchor = nil, nil end
            else
                local d = rpos - eye
                S.revAnchor:SetAbsOrigin(rpos)
                S.revAnchor:SetAngles(0, math.deg(atan2(d.y, d.x)) - (S.revYaw or 0), 0)
                if S.revLastMsg ~= rmsg then S.revLastMsg = rmsg; DoEntFireByInstanceHandle(S.revPanel, "SetMessage", rmsg, 0, nil, nil) end
            end
            if (S.revMsgT or 0) == 0 then
                S.revMsgT = now
                note("Reviving " .. who(bestId) .. "...")
            end
            if el >= req then
                local hp = hasVial and 50 or 30
                emitW("cp", "rev", bestId, hp); S.remote[bestId].state, S.remote[bestId].hp = "ok", hp
                pcall(StartSoundEventFromPosition, "HealthPen.Success01", tpos); note("Revived " .. who(bestId))
                safeKill(S.revPanel); safeKill(S.revAnchor); S.revPanel, S.revAnchor, S.revLastMsg = nil, nil, nil
                S.revId, S.revT0, S.revStep = nil, nil, 0
            end
            return
        end
    end
    safeKill(S.revPanel); safeKill(S.revAnchor); S.revPanel, S.revAnchor, S.revLastMsg = nil, nil, nil
    S.revId, S.revT0, S.revStep = nil, nil, 0
end
local function checkWipe(now, m)
    if not (S.A and S.A.cfg and S.A.cfg.role == "host") then return end
    if S.wipeSent then
        if type(S.wipeSent) == "number" and now - S.wipeSent > 12.0 then S.wipeSent = false; S.wipeAck = false else return end
    end
    local peerCount, allPeersDown = 0, true
    for id, pp in pairs(S.A.puppets or {}) do
        if not pp.map or pp.map == m then
            peerCount = peerCount + 1
            local st = S.remote[id] and S.remote[id].state
            if st ~= "down" and st ~= "dead" and not (pp.flags and math.floor(pp.flags / 4) % 2 == 1) then
                allPeersDown = false
            end
        end
    end
    local allDown = (peerCount > 0) and ((S.downed or S.dead) and allPeersDown) or (S.dead == true)
    if allDown then
        S.wipeT0 = S.wipeT0 or now
        if now - S.wipeT0 >= CFG.WIPE then
            S.wipeSent = now; emitW("cp", "wipe", 1)
            if S.A and S.A.Emit then S.A.Emit("coop_wipe") end
            note("TEAM WIPE! Reloading checkpoint...")
        end
    else S.wipeT0 = nil end
end
function M.Init(A, W)
    S.A, S.W = A or AMP, W or ((A or AMP) and (A or AMP).World)
    if S.A then S.A.Coop = M end
    M.Reset()
end
function M.RemovePeer(id)
    id = tonumber(id)
    if not id then return end
    if S.barns[id] then destroyBeacon(S.barns[id]); S.barns[id] = nil end
    S.remote[id] = nil
    S.healCd[id] = nil
    if S.revId == id then
        safeKill(S.revPanel); safeKill(S.revAnchor); S.revPanel, S.revAnchor, S.revLastMsg = nil, nil, nil
        S.revId, S.revT0, S.revStep = nil, nil, 0
    end
end
function M.Reset()
    local p = Entities and Entities:GetLocalPlayer()
    for id, b in pairs(S.barns) do destroyBeacon(b); S.barns[id] = nil end
    if S.rally then destroyBeacon(S.rally); S.rally = nil end
    safeKill(S.revPanel); safeKill(S.revAnchor); S.revPanel, S.revAnchor = nil, nil
    exitDowned(p)
    if S.filter and IsValidEntity(S.filter) then safeKill(S.filter) end
    if S.speedMod and IsValidEntity(S.speedMod) then
        if p and IsValidEntity(p) then DoEntFireByInstanceHandle(S.speedMod, "ModifySpeed", "1.0", 0, p, p) end
        DoEntFireByInstanceHandle(S.speedMod, "Kill", "", 0.05, nil, nil)
    end
    S.dead, S.respawnAt, S.nextDeadMsg, S.filter, S.speedMod, S.lastHpT, S.lastHp, S.revId, S.revT0, S.revMsgT, S.revStep = false, nil, 0, nil, nil, -100, nil, nil, nil, 0, 0
    S.healCd, S.remote, S.barns, S.wipeT0, S.wipeSent, S.wipeAck = {}, {}, {}, nil, false, false
    S.pullUntil, S.lastPick, S.shareEnts, S.seenSp, S.vials, S.armedUntil, S.armedEnts = -1, nil, {}, {}, {}, -1, {}
end
function M.IsDowned() return S.downed == true end
function M.IsDead() return S.dead == true end
function M.IsRemoteDown(id) return S.remote[id] ~= nil and S.remote[id].state == "down" end
function M.GetRemoteStatus(id)
    local st = S.remote[id]
    if not st then return nil, 100, 0 end
    local left = (st.state == "down" and st.downAt) and math.max(0, math.ceil(CFG.BLEED - (Time() - st.downAt))) or 0
    return st.state, st.hp or 100, left
end
function M.OnPlayerHurt(p, hp)
    if type(p) == "number" and hp == nil then hp = p; p = nil end
    p = p or (Entities and Entities:GetLocalPlayer())
    if p and IsValidEntity(p) then evalHealth(p, hp ~= nil and hp or p:GetHealth(), Time()) end
end
function M.OnHealthPenUsed()
    local wasDownOrHold = (S.downed == true) or (S.dead == true)
    local function chk()
        local p = Entities and Entities:GetLocalPlayer()
        if not (p and IsValidEntity(p)) then return nil end
        local hp = p:GetHealth()
        if wasDownOrHold and hp > 15 then
            S.dead = false
            exitDowned(p)
            evalHealth(p, hp, Time())
            note("Self-revived with Health Pen!")
            pcall(StartSoundEvent, "HealthPen.Success01", p)
            return nil
        end
        evalHealth(p, hp, Time())
        return nil
    end
    if S.A and S.A.core and S.A.core.SetThink then S.A.core:SetThink(chk, "amp_selfrev", 0.1) else chk() end
end
function M.OnBarnacleGrab(grabbed)
    local p = Entities and Entities:GetLocalPlayer()
    if not (p and IsValidEntity(p)) or not active() then return end
    local on, o = (grabbed == true or grabbed == 1 or grabbed == "1") and 1 or 0, p:GetOrigin()
    emitW("cp", "barn", on, f1(o.x), f1(o.y), f1(o.z))
    if on == 1 then note("[!] Grabbed by Barnacle!") end
end
local function armPull(ent)
    local now = Time(); S.pullUntil = now + CFG.PULL_WIN
    if ent and CFG.ITEMS[ent:GetClassname()] then S.shareEnts[ent] = true end
    if S.lastPick and now - S.lastPick.t <= 0.6 and IsValidEntity(S.lastPick.ent) and CFG.ITEMS[S.lastPick.ent:GetClassname()] then S.shareEnts[S.lastPick.ent] = true end
end
function M.OnBackpackClip() armPull(nil) end
function M.OnWristItemRemoved(info) armPull(resolveEnt(info, nil)) end
function M.OnItemPickup(info, ent)
    ent = resolveEnt(info, ent); if not (ent and IsValidEntity(ent)) then return end
    local cls = ent:GetClassname()
    if cls == "item_healthvial" then S.vials[handId(info)] = ent end
    if CFG.ITEMS[cls] then
        local now = Time(); S.lastPick = { ent = ent, t = now }
        if now <= S.pullUntil then S.shareEnts[ent] = true; S.pullUntil = -1 end
    end
end
function M.OnGrenadeArmed()
    local now = Time()
    S.armedUntil = now + 6.0
    if S.W and S.W.vrHands then
        for hid = 0, 1 do
            local h = S.W.vrHands[hid]
            if h and IsValidEntity(h) and h:GetClassname():sub(1, 17) == "item_hlvr_grenade" then
                S.armedEnts[h] = now + 6.0
            end
        end
    end
end
function M.OnItemConsumed()
    S.lastConsumedAt = Time()
    S.pullUntil = -1
end
function M.OnItemReleased(info, ent)
    local hid = handId(info)
    if not ent and S.vials[hid] and IsValidEntity(S.vials[hid]) then ent = S.vials[hid] end
    ent = resolveEnt(info, ent); S.vials[hid] = nil
    if not (active() and cfgOn("shareammo")) or not (ent and IsValidEntity(ent)) or ent:GetMoveParent() ~= nil then return end
    if Time() - (S.lastConsumedAt or -100) < 0.25 then S.shareEnts[ent] = nil; return end
    local cls = ent:GetClassname()
    if not CFG.ITEMS[cls] then return end
    local now = Time()
    local isGren = cls:sub(1, 17) == "item_hlvr_grenade"
    local isArmed = isGren and ((S.armedEnts[ent] and now <= S.armedEnts[ent]) or now <= (S.armedUntil or -1))
    S.armedEnts[ent] = nil
    if isArmed then S.armedUntil = -1 end
    local isShare = S.shareEnts[ent] == true or now <= S.pullUntil; S.shareEnts[ent] = nil
    if isShare then
        S.pullUntil = -1
        if S.A and S.A.core and S.A.core.SetThink then
            S.A.core:SetThink(function()
                if IsValidEntity(ent) and ent:GetMoveParent() == nil and (Time() - (S.lastConsumedAt or -100)) > 0.25 then
                    emitShare(ent, cls, isArmed)
                end
                return nil
            end, "amp_sp_" .. tostring(ent:GetEntityIndex()), 0.06)
        else
            emitShare(ent, cls, isArmed)
        end
    elseif isArmed and S.W and S.W.RefOf then
        local ref = S.W.RefOf(ent)
        if ref then emitW("cp", "garm", ref) end
    end
end
function M.TossItem(kind)
    local cls = CFG.TOSS[string.lower(tostring(kind or ""))]
    if not cls or not active() or not cfgOn("shareammo") then return false end
    local p = Entities and Entities:GetLocalPlayer()
    if not (p and IsValidEntity(p)) or S.downed or S.dead or p:GetHealth() <= 0 then return false end
    local now = Time(); if now - S.lastToss < CFG.TOSS_CD then return false end; S.lastToss = now
    local a = p:EyeAngles(); local cp = math.cos(math.rad(a.x))
    local fwd = Vector(cp * math.cos(math.rad(a.y)), cp * math.sin(math.rad(a.y)), -math.sin(math.rad(a.x)))
    local ent = SpawnEntityFromTableSynchronous(cls, { origin = vstr(p:EyePosition() + fwd * 28 + Vector(0, 0, -6)), angles = string.format("0 %.1f 0", a.y) })
    if not (ent and IsValidEntity(ent)) then return false end
    if ent.ApplyAbsVelocityImpulse then ent:ApplyAbsVelocityImpulse(fwd * 240 + Vector(0, 0, 80) - ((GetPhysVelocity and GetPhysVelocity(ent)) or Vector(0, 0, 0))) end
    emitShare(ent, cls); return true
end
function M.Tick(now, p)
    if not (p and IsValidEntity(p)) then return end
    evalHealth(p, p:GetHealth(), now)
    local curMap = (S.A and S.A.map) or GetMapName()
    local liveMate = nil
    for id, pp in pairs((S.A and S.A.puppets) or {}) do
        local st = S.remote[id] and S.remote[id].state
        local pos = pp.renderPos or (S.remote[id] and S.remote[id].pos)
        if (not pp.map or pp.map == curMap) and pos and st ~= "down" and st ~= "dead"
            and not (pp.flags and math.floor(pp.flags / 4) % 2 == 1) then
            liveMate = { id = id, pos = pos, yaw = pp.renderYaw or 0, name = who(id) }
            break
        end
    end
    if S.downed then
        if now >= S.downUntil then
            if liveMate then
                -- Teammate is alive: enter L4D2 spectator/bleedout hold (no autosave reload hitch) and respawn near them after 20s unless team wipes!
                S.downed, S.downUntil, S.dead, S.respawnAt, S.nextDeadMsg = false, 0, true, now + 20.0, now + 2.0
                if S.speedMod and IsValidEntity(S.speedMod) then
                    DoEntFireByInstanceHandle(S.speedMod, "ModifySpeed", "0.0", 0, p, p)
                end
                local o = p:GetOrigin(); emitW("cp", "dead", f1(o.x), f1(o.y), f1(o.z))
                pulseFade(p)
                note("Bled out! Respawning near teammate in 20s...")
            else
                exitDowned(p)
                enterDead(p)
                if CreateDamageInfo and p.TakeDamage then
                    local di = CreateDamageInfo(p, p, Vector(0, 0, 0), p:GetOrigin(), 9999, 0)
                    if di then
                        pcall(p.TakeDamage, p, di)
                        if DestroyDamageInfo then pcall(DestroyDamageInfo, di) end
                    end
                end
                if p:GetHealth() > 0 then
                    if p.SetHealth then p:SetHealth(0) end
                    DoEntFireByInstanceHandle(p, "SetHealth", "0", 0, nil, nil)
                end
                note("Bled out!")
            end
        elseif now >= S.nextPulse then S.nextPulse = now + CFG.PULSE; pulseFade(p) end
    elseif S.dead then
        if liveMate and S.respawnAt and now >= S.respawnAt then
            S.dead, S.respawnAt = false, nil
            if S.filter and IsValidEntity(S.filter) then
                DoEntFireByInstanceHandle(p, "SetDamageFilter", "", 0, nil, nil)
                safeKill(S.filter); S.filter = nil
            end
            if S.speedMod and IsValidEntity(S.speedMod) then
                DoEntFireByInstanceHandle(S.speedMod, "ModifySpeed", "1.0", 0, p, p)
            end
            if p.SetHealth then p:SetHealth(35) end
            DoEntFireByInstanceHandle(p, "SetHealth", "35", 0, nil, nil)
            if S.A and S.A.TeleportNear then S.A.TeleportNear(liveMate.pos.x, liveMate.pos.y, liveMate.pos.z, liveMate.yaw) end
            emitHp(35, now)
            pcall(StartSoundEvent, "HealthPen.Success01", p)
            note("Respawned near " .. liveMate.name .. "!")
        elseif liveMate and S.respawnAt and now >= (S.nextDeadMsg or 0) then
            S.nextDeadMsg = now + 5.0
            pulseFade(p)
            note(string.format("Respawning near %s in %ds...", liveMate.name, math.max(1, math.ceil(S.respawnAt - now))))
        elseif not liveMate and not (S.A and S.A.cfg and S.A.cfg.role == "host") then
            -- Last surviving teammate left or changed map: cleanly exit frozen hold instead of softlocking
            exitDowned(p)
            S.dead = false
            enterDead(p)
        end
    elseif active() and cfgOn("cooprevive") and not S.dead and p:GetHealth() > 0 then tickAssist(now, p, ((S.A and S.A.map) or GetMapName())) end
    for id, b in pairs(S.barns) do
        local pp = S.A and S.A.puppets and S.A.puppets[id]
        if now >= b.expiresAt or (pp and pp.map and pp.map ~= ((S.A and S.A.map) or GetMapName())) then destroyBeacon(b); S.barns[id] = nil else updateBeacon(b, p) end
    end
    if S.rally then
        if now >= S.rally.expiresAt then destroyBeacon(S.rally); S.rally = nil else updateBeacon(S.rally, p) end
    end
    if active() and cfgOn("cooprevive") then checkWipe(now, ((S.A and S.A.map) or GetMapName())) end
end
function M.Receive(from, kind, rest)
    local args = type(rest) == "table" and rest or {}
    if type(rest) == "string" then for w in rest:gmatch("%S+") do table.insert(args, w) end end
    if kind == "sp" then
        if from == myId() or not cfgOn("shareammo") then return true end
        local seq, cls, x, y, z = tonumber(args[1]), args[2], tonumber(args[3]), tonumber(args[4]), tonumber(args[5])
        if not (seq and cls and CFG.ITEMS[cls] and x and y and z) then return true end
        local key = tostring(from) .. "_" .. tostring(seq); if S.seenSp[key] then return true end; S.seenSp[key] = true
        local ent = SpawnEntityFromTableSynchronous(cls, {
            origin = string.format("%.1f %.1f %.1f", x, y, z),
            angles = string.format("%.1f %.1f %.1f", tonumber(args[6]) or 0, tonumber(args[7]) or 0, tonumber(args[8]) or 0),
        })
        if ent and IsValidEntity(ent) then
            local rx, ry, rz = math.floor(x + 0.5), math.floor(y + 0.5), math.floor(z + 0.5)
            stampExternal(ent, string.format("=amp_sp_%s@%d,%d,%d", key, rx, ry, rz))
            local vel = Vector(tonumber(args[9]) or 0, tonumber(args[10]) or 0, tonumber(args[11]) or 0)
            if ent.ApplyAbsVelocityImpulse then ent:ApplyAbsVelocityImpulse(vel - ((GetPhysVelocity and GetPhysVelocity(ent)) or Vector(0, 0, 0))) end
            note(who(from) .. " shared " .. CFG.ITEMS[cls])
        end
        return true
    elseif kind == "cp" then
        if from == myId() then return true end
        local sub, p = args[1], Entities and Entities:GetLocalPlayer()
        local st = S.remote[from] or { state = "ok", hp = 100 }; S.remote[from] = st
        if sub == "hp" then st.hp = tonumber(args[2]) or st.hp; if st.hp > 15 then st.state = "ok" end
        elseif sub == "down" then
            st.state, st.hp, st.downAt = "down", math.min(st.hp or 15, 15), Time()
            st.pos = Vector(tonumber(args[2]) or 0, tonumber(args[3]) or 0, tonumber(args[4]) or 0)
            note("[!] " .. who(from) .. " is DOWN! Approach within 96u to revive")
        elseif sub == "dead" then
            st.state, st.hp, st.pos = "dead", 0, Vector(tonumber(args[2]) or 0, tonumber(args[3]) or 0, tonumber(args[4]) or 0)
            note("[X] " .. who(from) .. " died")
        elseif sub == "rev" or sub == "heal" then
            local tid, val = tonumber(args[2]), tonumber(args[3]) or CFG.HEAL_AMT
            if tid == myId() and p and IsValidEntity(p) and (sub == "rev" or (not S.dead and p:GetHealth() > 0)) then
                local cur = p:GetHealth(); local newHp = sub == "rev" and math.max(16, math.min(100, val)) or math.min(100, cur + val)
                if p.SetHealth then p:SetHealth(newHp) end; DoEntFireByInstanceHandle(p, "SetHealth", tostring(newHp), 0, nil, nil)
                if sub == "rev" then S.dead = false; exitDowned(p) end
                pcall(StartSoundEvent, "HealthPen.Success01", p)
                note(sub == "rev" and ("Revived by " .. who(from) .. " (" .. newHp .. " HP)") or (who(from) .. " healed you (+" .. math.max(0, newHp - cur) .. " HP)"))
                emitHp(newHp, Time())
            elseif sub == "rev" and tid then S.remote[tid] = S.remote[tid] or {}; S.remote[tid].state, S.remote[tid].hp = "ok", val end
        elseif sub == "barn" then
            if tonumber(args[2]) == 1 then
                local pos = Vector(tonumber(args[3]) or 0, tonumber(args[4]) or 0, tonumber(args[5]) or 0)
                destroyBeacon(S.barns[from])
                S.barns[from] = { pos = pos, name = who(from), expiresAt = Time() + CFG.BARN_TTL }
                note("[BARNACLE! SHOOT IT!] " .. who(from)); pcall(StartSoundEventFromPosition, "PanoUI.SelectPositive", pos)
            else destroyBeacon(S.barns[from]); S.barns[from] = nil end
        elseif sub == "garm" then
            local ref = args[2]
            if ref and S.W and S.W.Resolve then
                local ge = S.W.Resolve(ref)
                if ge and IsValidEntity(ge) and ge:GetClassname():sub(1, 17) == "item_hlvr_grenade" then
                    DoEntFireByInstanceHandle(ge, "ArmGrenade", "", 0, nil, nil)
                end
            end
        elseif sub == "rally" then
            local pos = Vector(tonumber(args[2]) or 0, tonumber(args[3]) or 0, tonumber(args[4]) or 0)
            destroyBeacon(S.rally)
            S.rally = { pos = pos, name = who(from), msgPrefix = "<font color='#6ee79c'>[RALLY HERE]</font> ", expiresAt = Time() + 18.0 }
            note(who(from) .. " placed a Squad Rally beacon!")
            pcall(StartSoundEventFromPosition, "PanoUI.SelectPositive", pos)
        elseif sub == "wipe" and not S.wipeAck then
            S.wipeAck = Time()
            S.dead = false
            exitDowned(p)
            note("TEAM WIPE! Reloading checkpoint...")
        end
        return true
    end
    return false
end
function M.PlaceRally()
    local p = Entities and Entities:GetLocalPlayer()
    if not (p and IsValidEntity(p)) or not active() then return false end
    local now = Time(); if now - (S.lastRallyAt or -100) < 2.0 then return false end; S.lastRallyAt = now
    local org = p:GetOrigin()
    destroyBeacon(S.rally)
    S.rally = { pos = Vector(org.x, org.y, org.z), name = "You", msgPrefix = "<font color='#6ee79c'>[RALLY HERE]</font> ", expiresAt = now + 18.0 }
    emitW("cp", "rally", f1(org.x), f1(org.y), f1(org.z))
    note("Placed Squad Rally beacon")
    pcall(StartSoundEventFromPosition, "PanoUI.SelectPositive", org)
    return true
end
AMP.Coop = M
return M
