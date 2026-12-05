-- Alyx MP v1.1.0: Health Station & Crafting Station co-op sync.
--
-- Keeps wall health stations (item_healthcharger + runtime latch/reservoir + grub vials) and
-- Combine crafting stations (prop_hlvr_crafting_station + console) coordinated across players
-- without blocking teammates from healing or interfering with independent weapon upgrades.
--
-- Wire payloads (via A.Emit("w", ...)):
--   hc <ref> <state>   state in: open, close, heal_start, heal_stop, vial
--   cs <ref> <state>   state in: open, close, busy, idle

AMP = AMP or {}

local M = {}

local CFG = {
    PROP_NAME = "amp_pp",
    TAG_LAYOUT = "file://{resources}/layout/alyxmp_nametag.xml",
    ECHO_WINDOW = 2.5,
    DUPLICATE_WINDOW = 3.0,
    LOCAL_RANGE = 260,
    REMOTE_RANGE = 450,
    LABEL_RANGE = 420,
    SCAN_INTERVAL = 2.0,
    POLL_INTERVAL = 0.25,
    VIAL_SEARCH_RANGE = 900,
    HC_BUSY_TTL = 20.0,
    CS_BUSY_TTL = 30.0,
    READY_TTL = 4.5,
    HC_STATES = { open = true, close = true, heal_start = true, heal_stop = true, vial = true },
    CS_STATES = { open = true, close = true, busy = true, idle = true },
    DEPLOYED_SEQS = { idle_deployed = true, prepare_inject = true, hand_pin = true, inject = true, inject_loop = true },
}

local atan2 = math.atan2 or math.atan

local S = {
    A = nil,
    W = nil,
    hooked = setmetatable({}, { __mode = "k" }),
    chargers = {},
    crafts = {},
    vials = setmetatable({}, { __mode = "k" }),
    quiet = {},
    seen = {},
    nextPoll = 0,
    nextScan = 0,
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

local function killEnt(e)
    if S.A and S.A.SafeKill then S.A.SafeKill(e); return end
    if not (e and IsValidEntity(e)) then return end
    if e.GetMoveParent and e:GetMoveParent() ~= nil and e.SetParent then
        pcall(e.SetParent, e, nil, "")
    end
    pcall(e.Kill, e)
end

local function vecStr(v)
    if S.A and S.A.VecStr then return S.A.VecStr(v) end
    return string.format("%.1f %.1f %.1f", v.x, v.y, v.z)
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

local function senderNearStation(from, ent, isReplay)
    if isReplay then return true end
    local pp = S.A and S.A.puppets and S.A.puppets[from]
    if not pp then return true end
    local curMap = (S.A and S.A.map) or GetMapName()
    if pp.map and pp.map ~= curMap then return false end
    local pos = pp.renderPos or (pp.snaps and pp.snaps[#pp.snaps] and pp.snaps[#pp.snaps].pos)
    if not pos then return true end
    return (pos - ent:GetCenter()):Length() <= CFG.REMOTE_RANGE
end

local function refOf(e)
    if S.W and S.W.RefOf then return S.W.RefOf(e) end
    return nil
end

local function resolveEnt(ref, resolveFn)
    if not ref then return nil end
    if resolveFn then
        local e = resolveFn(ref)
        if e and IsValidEntity(e) then return e end
    end
    if S.W and S.W.Resolve then
        local e = S.W.Resolve(ref)
        if e and IsValidEntity(e) then return e end
    end
    return nil
end

local function isHeld(e)
    if not (e and IsValidEntity(e)) then return false end
    if S.W and S.W.IsHeld and S.W.IsHeld(e) then return true end
    return e:Attribute_GetIntValue("picked_up", 0) == 1
end

local function parseArgs(rest)
    if type(rest) == "table" then
        return rest[1], rest[2]
    elseif type(rest) == "string" then
        return rest:match("^(%S+)%s+(%S+)")
    end
    return nil, nil
end

local function isPlayerAct(act, p)
    if not act or not p then return false end
    if act == p then return true end
    if not IsValidEntity(act) then return false end
    local hmd = p.GetHMDAvatar and p:GetHMDAvatar()
    if not (hmd and IsValidEntity(hmd)) then return false end
    if act == hmd or act:GetOwner() == hmd or act:GetOwner() == p or act:GetMoveParent() == hmd then
        return true
    end
    for i = 0, 1 do
        local ok, hand = pcall(function() return hmd:GetVRHand(i) end)
        if ok and hand == act then return true end
    end
    return false
end

local function localCause(e, args, p)
    if not (e and IsValidEntity(e) and p and IsValidEntity(p)) then return false end
    local act = args and args.activator
    local dist = (e:GetCenter() - p:EyePosition()):Length()
    if isPlayerAct(act, p) then return dist <= CFG.LOCAL_RANGE + 120 end
    if act == nil or act == e then return dist <= CFG.LOCAL_RANGE end
    return dist <= CFG.LOCAL_RANGE
end

local function keyOf(ref, state)
    return ref .. " " .. state
end

local function setQuiet(ref, state, dur, now)
    S.quiet[keyOf(ref, state)] = (now or Time()) + (dur or CFG.ECHO_WINDOW)
end

local function isQuiet(ref, state, now)
    return (now or Time()) < (S.quiet[keyOf(ref, state)] or 0)
end

local function emitStation(kind, ref, state)
    if not active() or not S.A or not S.A.Emit or not ref then return end
    S.A.Emit("w", kind, ref, state)
end

local function safeGraphBool(e, param)
    if not (e and IsValidEntity(e) and e.GetGraphParameter) then return false end
    local ok, val = pcall(function() return e:GetGraphParameter(param) end)
    return ok and (val == true or val == 1)
end

---------------------------------------------------------------------------------------------------
-- floating world labels (crisp in VR and NoVR, cleaned up automatically on expiry or unload)

local function destroyLabel(rec)
    if not rec then return end
    killEnt(rec.labelPanel)
    killEnt(rec.labelAnchor)
    rec.labelPanel, rec.labelAnchor, rec.labelMsg, rec.labelScale = nil, nil, nil, nil
end

local function setStatus(rec, text, sub, ttl, now)
    rec.statusText = text
    rec.statusSub = sub
    rec.statusUntil = text and ((now or Time()) + (ttl or CFG.READY_TTL)) or nil
end

local function updateLabel(rec, ent, now, p, zLift)
    if not rec.statusText or not rec.statusUntil or now >= rec.statusUntil
        or (S.A and (S.A.unloading or S.A.transitioning))
        or not (ent and IsValidEntity(ent) and p and IsValidEntity(p)) then
        rec.statusText, rec.statusSub, rec.statusUntil = nil, nil, nil
        destroyLabel(rec)
        return
    end
    local base = ent:GetCenter()
    local head = Vector(base.x, base.y, base.z + zLift)
    local eye = p:EyePosition()
    local dist = (head - eye):Length()
    if dist > CFG.LABEL_RANGE then
        destroyLabel(rec)
        return
    end
    local msg = escHtml(rec.statusText)
    if rec.statusSub and rec.statusSub ~= "" then
        msg = msg .. "<br><span class='Dist'>" .. escHtml(rec.statusSub) .. "</span>"
    end
    if not (rec.labelPanel and IsValidEntity(rec.labelPanel) and rec.labelAnchor and IsValidEntity(rec.labelAnchor)) then
        destroyLabel(rec)
        local d = head - eye
        local yaw = math.deg(atan2(d.y, d.x))
        local anchor = SpawnEntityFromTableSynchronous("info_target", {
            targetname = CFG.PROP_NAME,
            origin = vecStr(head),
        })
        local panel = SpawnEntityFromTableSynchronous("point_clientui_world_text_panel", {
            targetname = CFG.PROP_NAME,
            message = msg,
            dialog_layout_name = CFG.TAG_LAYOUT,
            width = "48",
            height = "12",
            panel_dpi = "32",
            horizontal_align = "1",
            vertical_align = "1",
            ignore_depth = "0",
            lit = "0",
            ignore_input = "1",
            exclude_from_save_games = "1",
            origin = vecStr(head),
            angles = string.format("0 %.1f 90", yaw - 90),
        })
        if not (anchor and panel) then
            killEnt(panel)
            killEnt(anchor)
            if DebugDrawText then pcall(DebugDrawText, head, rec.statusText, false, 0.3) end
            return
        end
        panel:SetParent(anchor, "")
        rec.labelAnchor = anchor
        rec.labelPanel = panel
        rec.labelYaw = yaw
        rec.labelMsg = msg
        rec.labelScale = 1
    elseif msg ~= rec.labelMsg then
        rec.labelMsg = msg
        DoEntFireByInstanceHandle(rec.labelPanel, "SetMessage", msg, 0, nil, nil)
    end
    local scale = math.max(0.32, math.min(0.85, dist / 145))
    if math.abs(scale - (rec.labelScale or 1)) > 0.03 * scale then
        rec.labelScale = scale
        rec.labelAnchor:SetAbsScale(scale)
    end
    local d = head - eye
    rec.labelAnchor:SetAbsOrigin(head)
    rec.labelAnchor:SetAngles(0, math.deg(atan2(d.y, d.x)) - (rec.labelYaw or 0), 0)
end

---------------------------------------------------------------------------------------------------
-- health stations (item_healthcharger + item_health_station_charger + item_hlvr_health_station_vial)

local function chargerRec(e)
    local rec = S.chargers[e]
    if not rec then
        rec = {
            ent = e,
            ref = refOf(e),
            open = false,
            hasVial = false,
            vialSynced = false,
            localHealing = false,
        }
        S.chargers[e] = rec
    elseif not rec.ref then
        rec.ref = refOf(e)
    end
    return rec
end

local function findParentCharger(e)
    if not (e and IsValidEntity(e)) then return nil end
    if e:GetClassname() == "item_healthcharger" then return e end
    local par = e:GetMoveParent()
    while par and IsValidEntity(par) do
        if par:GetClassname() == "item_healthcharger" then return par end
        par = par:GetMoveParent()
    end
    return Entities:FindByClassnameNearest("item_healthcharger", e:GetOrigin(), 44)
end

local function findByClassWithin(cls, pos, radius)
    if Entities.FindAllByClassnameWithin then
        return Entities:FindAllByClassnameWithin(cls, pos, radius) or {}
    end
    local out = {}
    for _, e in ipairs(Entities:FindAllInSphere(pos, radius) or {}) do
        if IsValidEntity(e) and e:GetClassname() == cls then
            table.insert(out, e)
        end
    end
    return out
end

local function isMountedOnStation(v)
    if not (v and IsValidEntity(v)) then return false end
    local par = v:GetMoveParent()
    return par ~= nil and IsValidEntity(par) and (par:GetClassname() or ""):sub(1, 11) == "item_health"
end

local function stationHasMountedVial(charger)
    if not (charger and IsValidEntity(charger)) then return false end
    local org = charger:GetOrigin()
    local internals = Entities:FindByClassnameNearest("item_healthcharger_internals", org, 36)
    if internals and IsValidEntity(internals) and internals.GetSequence then
        local ok, seq = pcall(function() return internals:GetSequence() end)
        if ok and seq and CFG.DEPLOYED_SEQS[seq] then return true end
    end
    for _, v in ipairs(findByClassWithin("item_hlvr_health_station_vial", org, 36)) do
        if isMountedOnStation(v) then return true end
    end
    return false
end

local function findReservoirPos(charger)
    local org = charger:GetOrigin()
    local res = Entities:FindByClassnameNearest("item_healthcharger_reservoir", org, 36)
    if res and IsValidEntity(res) then
        return res:GetCenter()
    end
    if charger.ScriptLookupAttachment and charger.GetAttachmentOrigin then
        local ok, att = pcall(function() return charger:ScriptLookupAttachment("health_vial_attach") end)
        if ok and att and att > 0 then
            local ok2, pos = pcall(function() return charger:GetAttachmentOrigin(att) end)
            if ok2 and pos then return pos end
        end
    end
    return charger:GetCenter() + charger:GetForwardVector() * 8
end

local function openHealthCharger(charger, p, enablePower)
    if not (charger and IsValidEntity(charger)) then return end
    local rec = chargerRec(charger)
    if enablePower then
        DoEntFireByInstanceHandle(charger, "EnableCharger", "", 0, p, p)
    end
    local latch = Entities:FindByClassnameNearest("item_health_station_charger", charger:GetOrigin(), 44)
    if latch and IsValidEntity(latch) then
        local ok, cyc = pcall(function() return latch:GetCycle() end)
        if not ok or (cyc or 0) < 0.95 then
            DoEntFireByInstanceHandle(latch, "SetCompletionValue", "1", 0, p, p)
        end
        if not isVR() then
            latch:Attribute_SetIntValue("used", 1)
        end
    end
    if not rec.open then
        DoEntFireByInstanceHandle(charger, "LatchExtended", "", 0.05, p, p)
        rec.open = true
    end
end

local function deliverRemoteVial(charger, rec, now)
    if rec.vialSynced or stationHasMountedVial(charger) then
        rec.hasVial = true
        rec.vialSynced = true
        return
    end
    rec.vialSynced = true
    rec.hasVial = true
    local ref = rec.ref or refOf(charger)
    if ref then
        setQuiet(ref, "vial", 4.0, now)
        setQuiet(ref, "open", 4.0, now)
    end
    local dropPos = findReservoirPos(charger)
    -- Prefer repositioning a nearby loose, unparented, unheld vial so HL:A's native
    -- trigger_lerp_object pulls it into health_vial_attach and crushes it cleanly.
    local best, bestD = nil, CFG.VIAL_SEARCH_RANGE
    for _, v in ipairs(findByClassWithin("item_hlvr_health_station_vial", dropPos, CFG.VIAL_SEARCH_RANGE)) do
        if IsValidEntity(v) and v:GetMoveParent() == nil and not isHeld(v) then
            local d = (v:GetOrigin() - dropPos):Length()
            if d < bestD then best, bestD = v, d end
        end
    end
    if best then
        S.vials[best] = { mounted = true }
        best:SetAbsOrigin(dropPos)
        if best.SetVelocity then pcall(best.SetVelocity, best, Vector(0, 0, 0)) end
        return
    end
    -- No loose vial available (e.g. player pocketed or carried it elsewhere): spawn one fresh vial
    -- right at the reservoir so the teammate is never softlocked out of healing.
    local spawned = SpawnEntityFromTableSynchronous("item_hlvr_health_station_vial", {
        origin = vecStr(dropPos),
        vial_level = "1",
    })
    if spawned and IsValidEntity(spawned) then
        S.vials[spawned] = { mounted = true }
    end
end

local function onHealthOutput(output, self, args)
    if not active() or not (self and IsValidEntity(self)) then return end
    local p = Entities:GetLocalPlayer()
    if not (p and IsValidEntity(p)) then return end
    local charger = findParentCharger(self)
    if not (charger and IsValidEntity(charger)) then return end
    local ref = refOf(charger)
    if not ref then return end
    local rec = chargerRec(charger)
    local now = Time()

    local state
    if output == "OnStationOpenReady" then
        state = "open"
        rec.open = true
        rec.hasVial = true
    elseif output == "OnStationOpenNotReady" then
        state = "open"
        rec.open = true
    elseif output == "OnHealingPlayerStart" then
        state = "heal_start"
        rec.localHealing = true
        rec.open = true
        rec.hasVial = true
    elseif output == "OnHealingPlayerStop" then
        state = "heal_stop"
        rec.localHealing = false
    elseif output == "OnCompletionA_Forward" then
        state = "open"
        rec.open = true
    elseif output == "OnCompletionB" then
        state = "close"
        rec.open = false
    else
        return
    end

    local id = keyOf(ref, state)
    S.seen[id] = now
    if isQuiet(ref, state, now) then return end
    if not localCause(charger, args, p) then return end
    setQuiet(ref, state, state == "open" and 1.0 or 0.4, now)
    emitStation("hc", ref, state)
end

-- Global output callbacks (defined up front so restored saves resolve them reliably)
function AMP_ST_HC_OpenReady(self, args)
    if AMP and AMP.Stations then onHealthOutput("OnStationOpenReady", self, args) end
end
function AMP_ST_HC_OpenNotReady(self, args)
    if AMP and AMP.Stations then onHealthOutput("OnStationOpenNotReady", self, args) end
end
function AMP_ST_HC_HealStart(self, args)
    if AMP and AMP.Stations then onHealthOutput("OnHealingPlayerStart", self, args) end
end
function AMP_ST_HC_HealStop(self, args)
    if AMP and AMP.Stations then onHealthOutput("OnHealingPlayerStop", self, args) end
end
function AMP_ST_HC_LatchOpen(self, args)
    if AMP and AMP.Stations then onHealthOutput("OnCompletionA_Forward", self, args) end
end
function AMP_ST_HC_LatchClose(self, args)
    if AMP and AMP.Stations then onHealthOutput("OnCompletionB", self, args) end
end

local function hookCharger(e)
    if not (e and IsValidEntity(e)) then return end
    local rec = chargerRec(e)
    if not rec.hasVial and stationHasMountedVial(e) then
        rec.hasVial = true
    end
    if S.hooked[e] then return end
    S.hooked[e] = true
    if e:Attribute_GetIntValue("amp_st_hc", 0) == 0 then
        e:Attribute_SetIntValue("amp_st_hc", 1)
        e:RedirectOutput("OnStationOpenReady", "AMP_ST_HC_OpenReady", e)
        e:RedirectOutput("OnStationOpenNotReady", "AMP_ST_HC_OpenNotReady", e)
        e:RedirectOutput("OnHealingPlayerStart", "AMP_ST_HC_HealStart", e)
        e:RedirectOutput("OnHealingPlayerStop", "AMP_ST_HC_HealStop", e)
    end
end

local function hookChargerLatch(e)
    if not (e and IsValidEntity(e)) or S.hooked[e] then return end
    S.hooked[e] = true
    if e:Attribute_GetIntValue("amp_st_hcl", 0) == 0 then
        e:Attribute_SetIntValue("amp_st_hcl", 1)
        e:RedirectOutput("OnCompletionA_Forward", "AMP_ST_HC_LatchOpen", e)
        e:RedirectOutput("OnCompletionB", "AMP_ST_HC_LatchClose", e)
    end
end

local function trackVial(e)
    if not (e and IsValidEntity(e)) or S.vials[e] then return end
    S.vials[e] = { mounted = isMountedOnStation(e) }
end

---------------------------------------------------------------------------------------------------
-- crafting stations (prop_hlvr_crafting_station + prop_hlvr_crafting_station_console)

local function findParentCraft(e)
    if not (e and IsValidEntity(e)) then return nil end
    if e:GetClassname() == "prop_hlvr_crafting_station" then return e end
    local par = e:GetMoveParent()
    while par and IsValidEntity(par) do
        if par:GetClassname() == "prop_hlvr_crafting_station" then return par end
        par = par:GetMoveParent()
    end
    return Entities:FindByClassnameNearest("prop_hlvr_crafting_station", e:GetOrigin(), 96)
end

local function findCraftConsole(station)
    if not (station and IsValidEntity(station)) then return nil end
    if station:GetClassname() == "prop_hlvr_crafting_station_console" then return station end
    return Entities:FindByClassnameNearest("prop_hlvr_crafting_station_console", station:GetOrigin(), 96)
end

local function craftRec(station)
    local rec = S.crafts[station]
    if not rec then
        local console = findCraftConsole(station)
        local booted = console ~= nil and safeGraphBool(console, "bBootup")
        local busy = console ~= nil and (safeGraphBool(console, "bCrafting") or safeGraphBool(console, "bCollectingResin"))
        rec = {
            ent = station,
            ref = refOf(station),
            console = console,
            booted = booted,
            localBusy = busy,
        }
        S.crafts[station] = rec
    elseif not rec.ref then
        rec.ref = refOf(station)
    end
    return rec
end

local function hookCraftStation(e)
    if not (e and IsValidEntity(e)) then return end
    local station = findParentCraft(e) or e
    local rec = craftRec(station)
    if e:GetClassname() == "prop_hlvr_crafting_station_console" then
        rec.console = e
    end
end

local function openCraftStation(station, rec, p, now)
    if not (station and IsValidEntity(station)) then return end
    local console = (rec.console and IsValidEntity(rec.console)) and rec.console or findCraftConsole(station)
    rec.console = console
    if console and safeGraphBool(console, "bBootup") then
        rec.booted = true
        return
    end
    local ref = rec.ref or refOf(station)
    if ref then setQuiet(ref, "open", 4.0, now) end
    if station:GetClassname() == "prop_hlvr_crafting_station" then
        DoEntFireByInstanceHandle(station, "Enable", "", 0, p, p)
        DoEntFireByInstanceHandle(station, "HackingPlugSuccess", "", 0.05, p, p)
        DoEntFireByInstanceHandle(station, "OpenStation", "", 0.15, p, p)
    end
    local plug = Entities:FindByClassnameNearest("info_hlvr_holo_hacking_plug", station:GetOrigin(), 96)
    if plug and IsValidEntity(plug) then
        DoEntFireByInstanceHandle(plug, "Disable", "", 0.05, p, p)
    end
    if not isVR() and console and IsValidEntity(console) then
        console:Attribute_SetIntValue("crafting_station_ready", 1)
    end
    rec.booted = true
end

---------------------------------------------------------------------------------------------------
-- public API

function M.Init(A, W)
    S.A = A or AMP
    S.W = W or (S.A and S.A.World)
    if S.A then S.A.Stations = M end
    M.Reset()
end

function M.Reset()
    for _, rec in pairs(S.chargers) do destroyLabel(rec) end
    for _, rec in pairs(S.crafts) do destroyLabel(rec) end
    S.hooked = setmetatable({}, { __mode = "k" })
    S.chargers = {}
    S.crafts = {}
    S.vials = setmetatable({}, { __mode = "k" })
    S.quiet = {}
    S.seen = {}
    S.nextPoll = 0
    S.nextScan = 0
end

function M.HookMap()
    for _, e in ipairs(Entities:FindAllByClassname("item_healthcharger") or {}) do hookCharger(e) end
    for _, e in ipairs(Entities:FindAllByClassname("item_health_station_charger") or {}) do hookChargerLatch(e) end
    for _, e in ipairs(Entities:FindAllByClassname("item_hlvr_health_station_vial") or {}) do trackVial(e) end
    for _, e in ipairs(Entities:FindAllByClassname("prop_hlvr_crafting_station") or {}) do hookCraftStation(e) end
    for _, e in ipairs(Entities:FindAllByClassname("prop_hlvr_crafting_station_console") or {}) do hookCraftStation(e) end
end

function M.Receive(from, kind, rest, resolveFn, isReplay)
    if kind ~= "hc" and kind ~= "cs" then return false end
    if from == myId() then return true end
    local ref, state = parseArgs(rest)
    if not ref or not state then return true end
    local now = Time()
    local p = Entities:GetLocalPlayer()

    if kind == "hc" then
        if not CFG.HC_STATES[state] then return true end
        local e = resolveEnt(ref, resolveFn)
        if not (e and IsValidEntity(e)) then return true end
        local charger = findParentCharger(e)
        if not (charger and IsValidEntity(charger)) then return true end
        if not senderNearStation(from, charger, isReplay) then return true end
        local rec = chargerRec(charger)
        rec.ref = rec.ref or ref
        local name = senderName(from)

        if state == "open" then
            setQuiet(ref, "open", CFG.ECHO_WINDOW, now)
            openHealthCharger(charger, p, false)
            if not rec.remoteUser then
                setStatus(rec, rec.hasVial and "[Ready]" or "[Open]", nil, CFG.READY_TTL, now)
            end
        elseif state == "vial" then
            setQuiet(ref, "vial", 4.0, now)
            setQuiet(ref, "open", 4.0, now)
            openHealthCharger(charger, p, not rec.hasVial)
            deliverRemoteVial(charger, rec, now)
            if not rec.remoteUser then
                setStatus(rec, "[Ready]", "Vial loaded", CFG.READY_TTL, now)
            end
        elseif state == "heal_start" then
            setQuiet(ref, "heal_start", CFG.ECHO_WINDOW, now)
            if isReplay then return true end
            rec.remoteUser = from
            rec.remoteBusyUntil = now + CFG.HC_BUSY_TTL
            setStatus(rec, "[In use by " .. name .. "]", "Healing", CFG.HC_BUSY_TTL, now)
            local id = keyOf(ref, "heal_start")
            if now - (S.seen[id] or -100) >= CFG.DUPLICATE_WINDOW then
                S.seen[id] = now
                charger:FireOutput("OnHealingPlayerStart", p, charger, nil, 0)
            end
        elseif state == "heal_stop" then
            setQuiet(ref, "heal_stop", CFG.ECHO_WINDOW, now)
            if isReplay then return true end
            if rec.remoteUser == from or not rec.remoteUser then
                rec.remoteUser = nil
                rec.remoteBusyUntil = nil
                setStatus(rec, "[Ready]", nil, CFG.READY_TTL, now)
            end
            local id = keyOf(ref, "heal_stop")
            if now - (S.seen[id] or -100) >= CFG.DUPLICATE_WINDOW then
                S.seen[id] = now
                charger:FireOutput("OnHealingPlayerStop", p, charger, nil, 0)
            end
        elseif state == "close" then
            setQuiet(ref, "close", CFG.ECHO_WINDOW, now)
            if rec.remoteUser == from then
                rec.remoteUser = nil
                rec.remoteBusyUntil = nil
                setStatus(rec, nil, nil, 0, now)
            end
        end
        return true
    end

    if kind == "cs" then
        if not CFG.CS_STATES[state] then return true end
        local e = resolveEnt(ref, resolveFn)
        if not (e and IsValidEntity(e)) then return true end
        local station = findParentCraft(e) or e
        if not senderNearStation(from, station, isReplay) then return true end
        local rec = craftRec(station)
        rec.ref = rec.ref or ref
        local name = senderName(from)

        if state == "open" then
            openCraftStation(station, rec, p, now)
            if not rec.remoteUser then
                setStatus(rec, "[Ready]", "Fabricator open", CFG.READY_TTL, now)
            end
        elseif state == "busy" then
            if not rec.booted then openCraftStation(station, rec, p, now) end
            if isReplay then return true end
            rec.remoteUser = from
            rec.remoteBusyUntil = now + CFG.CS_BUSY_TTL
            setStatus(rec, "[" .. name .. " crafting]", nil, CFG.CS_BUSY_TTL, now)
        elseif state == "idle" then
            if isReplay then return true end
            if rec.remoteUser == from or not rec.remoteUser then
                rec.remoteUser = nil
                rec.remoteBusyUntil = nil
                setStatus(rec, "[Ready]", nil, 3.5, now)
            end
        elseif state == "close" then
            if rec.remoteUser == from then
                rec.remoteUser = nil
                rec.remoteBusyUntil = nil
                setStatus(rec, nil, nil, 0, now)
            end
        end
        return true
    end

    return false
end

local function pollVialsAndStations(now, p)
    local pEye = p:EyePosition()

    -- Watch loose grub vials becoming mounted in a health station
    for _, v in ipairs(Entities:FindAllByClassname("item_hlvr_health_station_vial") or {}) do
        if IsValidEntity(v) then
            local vr = S.vials[v]
            if not vr then
                vr = { mounted = isMountedOnStation(v) }
                S.vials[v] = vr
            elseif not vr.mounted and isMountedOnStation(v) then
                local par = v:GetMoveParent()
                do
                    vr.mounted = true
                    local charger = findParentCharger(par)
                    if charger and IsValidEntity(charger) then
                        local rec = chargerRec(charger)
                        local ref = rec.ref or refOf(charger)
                        rec.hasVial = true
                        rec.open = true
                        if active() and ref and not isQuiet(ref, "vial", now)
                            and (charger:GetCenter() - pEye):Length() <= CFG.LOCAL_RANGE then
                            setQuiet(ref, "vial", 3.0, now)
                            emitStation("hc", ref, "vial")
                        end
                    end
                end
            end
        end
    end

    -- Backup vial-ready detection for stations that opened without a vial, plus busy-timeout cleanup
    for e, rec in pairs(S.chargers) do
        if not IsValidEntity(e) then
            destroyLabel(rec)
            S.chargers[e] = nil
        else
            if rec.remoteUser and rec.remoteBusyUntil and now >= rec.remoteBusyUntil then
                rec.remoteUser = nil
                rec.remoteBusyUntil = nil
            end
            if rec.open and not rec.hasVial and stationHasMountedVial(e) then
                rec.hasVial = true
                local ref = rec.ref or refOf(e)
                if active() and ref and not isQuiet(ref, "vial", now)
                    and (e:GetCenter() - pEye):Length() <= CFG.LOCAL_RANGE then
                    setQuiet(ref, "vial", 3.0, now)
                    emitStation("hc", ref, "vial")
                end
            end
        end
    end

    -- Poll crafting station console animgraph states (bBootup, bCrafting, bCollectingResin)
    for e, rec in pairs(S.crafts) do
        if not IsValidEntity(e) then
            destroyLabel(rec)
            S.crafts[e] = nil
        else
            if rec.remoteUser and rec.remoteBusyUntil and now >= rec.remoteBusyUntil then
                rec.remoteUser = nil
                rec.remoteBusyUntil = nil
            end
            if not (rec.console and IsValidEntity(rec.console)) then
                rec.console = findCraftConsole(e)
            end
            local console = rec.console
            if console and IsValidEntity(console) then
                local ref = rec.ref or refOf(e)
                local near = (e:GetCenter() - pEye):Length() <= CFG.LOCAL_RANGE
                local booted = safeGraphBool(console, "bBootup")
                local busy = safeGraphBool(console, "bCrafting") or safeGraphBool(console, "bCollectingResin")
                if booted and not rec.booted then
                    rec.booted = true
                    if active() and near and ref and not isQuiet(ref, "open", now) then
                        setQuiet(ref, "open", CFG.ECHO_WINDOW, now)
                        emitStation("cs", ref, "open")
                    end
                end
                if busy ~= rec.localBusy then
                    rec.localBusy = busy
                    local stName = busy and "busy" or "idle"
                    if active() and near and ref and not isQuiet(ref, stName, now) then
                        setQuiet(ref, stName, 1.0, now)
                        emitStation("cs", ref, stName)
                    end
                end
            end
        end
    end
end

function M.Tick(now, p)
    if not (p and IsValidEntity(p)) then return end
    if now >= S.nextScan then
        S.nextScan = now + CFG.SCAN_INTERVAL
        M.HookMap()
    end
    if now >= S.nextPoll then
        S.nextPoll = now + CFG.POLL_INTERVAL
        pollVialsAndStations(now, p)
    end
    for e, rec in pairs(S.chargers) do
        if IsValidEntity(e) then
            updateLabel(rec, e, now, p, 30)
        else
            destroyLabel(rec)
            S.chargers[e] = nil
        end
    end
    for e, rec in pairs(S.crafts) do
        if IsValidEntity(e) then
            updateLabel(rec, e, now, p, 48)
        else
            destroyLabel(rec)
            S.crafts[e] = nil
        end
    end
end

AMP.Stations = M
return M
