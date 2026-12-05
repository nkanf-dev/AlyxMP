-- Minimal Source 2 / Half-Life: Alyx VScript mock for offline verification.
unpack = unpack or table.unpack

local VectorMeta = {}
VectorMeta.__index = VectorMeta

function Vector(x, y, z)
    return setmetatable({ x = tonumber(x) or 0, y = tonumber(y) or 0, z = tonumber(z) or 0 }, VectorMeta)
end

function VectorMeta.__add(a, b)
    return Vector(a.x + b.x, a.y + b.y, a.z + b.z)
end

function VectorMeta.__sub(a, b)
    return Vector(a.x - b.x, a.y - b.y, a.z - b.z)
end

function VectorMeta.__unm(a)
    return Vector(-a.x, -a.y, -a.z)
end

function VectorMeta.__mul(a, b)
    if type(a) == "number" then return Vector(a * b.x, a * b.y, a * b.z) end
    if type(b) == "number" then return Vector(a.x * b, a.y * b, a.z * b) end
    return Vector(a.x * b.x, a.y * b.y, a.z * b.z)
end

function VectorMeta.__div(a, b)
    return Vector(a.x / b, a.y / b, a.z / b)
end

function VectorMeta.__eq(a, b)
    return type(a) == "table" and type(b) == "table" and a.x == b.x and a.y == b.y and a.z == b.z
end

function VectorMeta.__tostring(a)
    return string.format("Vector(%.3f, %.3f, %.3f)", a.x, a.y, a.z)
end

function VectorMeta:Length()
    return math.sqrt(self.x * self.x + self.y * self.y + self.z * self.z)
end

function VectorMeta:Length2D()
    return math.sqrt(self.x * self.x + self.y * self.y)
end

function VectorMeta:Normalized()
    local len = self:Length()
    if len < 1e-9 then return Vector(0, 0, 0) end
    return Vector(self.x / len, self.y / len, self.z / len)
end

function VectorMeta:Dot(b)
    return self.x * b.x + self.y * b.y + self.z * b.z
end

function VectorMeta:Cross(b)
    return Vector(
        self.y * b.z - self.z * b.y,
        self.z * b.x - self.x * b.z,
        self.x * b.y - self.y * b.x
    )
end

local atan2 = math.atan2 or math.atan

local function angleAxes(a)
    local sp, cp = math.sin(math.rad(a.x)), math.cos(math.rad(a.x))
    local sy, cy = math.sin(math.rad(a.y)), math.cos(math.rad(a.y))
    local sr, cr = math.sin(math.rad(a.z)), math.cos(math.rad(a.z))
    local fwd = Vector(cp * cy, cp * sy, -sp)
    local right = Vector(-sr * sp * cy + cr * sy, -sr * sp * sy - cr * cy, -sr * cp)
    local up = Vector(cr * sp * cy + sr * sy, cr * sp * sy - sr * cy, cr * cp)
    return fwd, right, up
end

local function axesToAngle(fwd, right, up)
    local pitch = math.deg(math.asin(math.max(-1, math.min(1, -fwd.z))))
    local cp = math.cos(math.rad(pitch))
    if math.abs(cp) > 1e-4 then
        return QAngle(pitch, math.deg(atan2(fwd.y, fwd.x)), math.deg(atan2(-right.z, up.z)))
    elseif fwd.z < 0 then
        return QAngle(pitch, math.deg(atan2(up.y, up.x)), 0)
    else
        return QAngle(pitch, math.deg(atan2(-up.y, -up.x)), 0)
    end
end

local function rotateLocal(parentAng, v)
    if not v or (v.x == 0 and v.y == 0 and v.z == 0) then return Vector(0, 0, 0) end
    local f, r, u = angleAxes(parentAng)
    return f * v.x + (-r) * v.y + u * v.z
end

local function worldToLocal(parentAng, delta)
    local f, r, u = angleAxes(parentAng)
    return Vector(delta:Dot(f), delta:Dot(-r), delta:Dot(u))
end

local function composeAngles(parentAng, localAng)
    if not localAng or (localAng.x == 0 and localAng.y == 0 and localAng.z == 0) then
        return QAngle(parentAng.x, parentAng.y, parentAng.z)
    end
    local pf, pr, pu = angleAxes(parentAng)
    local lf, lr, lu = angleAxes(localAng)
    local pl = -pr
    local function mul(v) return pf * v.x + pl * v.y + pu * v.z end
    return axesToAngle(mul(lf), mul(lr), mul(lu))
end

local function relativeAngles(parentAng, worldAng)
    local pf, pr, pu = angleAxes(parentAng)
    local wf, wr, wu = angleAxes(worldAng)
    local pl = -pr
    local function inv(v) return Vector(v:Dot(pf), v:Dot(pl), v:Dot(pu)) end
    return axesToAngle(inv(wf), inv(wr), inv(wu))
end

local QAngleMeta = {}
QAngleMeta.__index = QAngleMeta

function QAngle(x, y, z)
    return setmetatable({ x = tonumber(x) or 0, y = tonumber(y) or 0, z = tonumber(z) or 0 }, QAngleMeta)
end

function QAngleMeta:Forward()
    local f = angleAxes(self)
    return f
end

function QAngleMeta:Left()
    local _, r = angleAxes(self)
    return -r
end

function QAngleMeta:Up()
    local _, _, u = angleAxes(self)
    return u
end

function QAngleMeta.__tostring(a)
    return string.format("QAngle(%.3f, %.3f, %.3f)", a.x, a.y, a.z)
end

PATTACH_ABSORIGIN = 0
PATTACH_ABSORIGIN_FOLLOW = 1
PATTACH_CUSTOMORIGIN = 2
PATTACH_POINT = 4
PATTACH_POINT_FOLLOW = 5
PATTACH_WORLDORIGIN = 6

local function parseVec(val, fallback)
    if type(val) == "table" and val.x ~= nil then return Vector(val.x, val.y, val.z) end
    if type(val) == "string" then
        local x, y, z = val:match("^%s*([%-%d%.eE%+]+)%s+([%-%d%.eE%+]+)%s+([%-%d%.eE%+]+)")
        if x then return Vector(tonumber(x), tonumber(y), tonumber(z)) end
    end
    return fallback or Vector(0, 0, 0)
end

local function parseAng(val, fallback)
    if type(val) == "table" and val.x ~= nil then return QAngle(val.x, val.y, val.z) end
    if type(val) == "string" then
        local x, y, z = val:match("^%s*([%-%d%.eE%+]+)%s+([%-%d%.eE%+]+)%s+([%-%d%.eE%+]+)")
        if x then return QAngle(tonumber(x), tonumber(y), tonumber(z)) end
    end
    return fallback or QAngle(0, 0, 0)
end

_MOCK = _MOCK or {}
_MOCK.rawPrint = _MOCK.rawPrint or print
_MOCK.scriptRoot = _MOCK.scriptRoot or _MOCK_SCRIPT_ROOT or ""

CBaseEntity = {}
CBaseEntity.__index = CBaseEntity

CPropHMDAvatar = setmetatable({}, { __index = CBaseEntity })
CPropHMDAvatar.__index = CPropHMDAvatar

CPropVRHand = setmetatable({}, { __index = CBaseEntity })
CPropVRHand.__index = CPropVRHand

CBasePlayer = setmetatable({}, { __index = CBaseEntity })
CBasePlayer.__index = CBasePlayer

CHLVR_Player = setmetatable({}, { __index = CBasePlayer })
CHLVR_Player.__index = CHLVR_Player

local function detachParent(e)
    local p = e._parent
    if p and p._children then
        for i = #p._children, 1, -1 do
            if p._children[i] == e then table.remove(p._children, i) end
        end
    end
    e._parent = nil
    e._parentAttachment = nil
end

function CBaseEntity:GetEntityIndex() return self._id end
function CBaseEntity:GetClassname() return self._class end
function CBaseEntity:GetName() return self._name or "" end
function CBaseEntity:SetEntityName(name) self._name = tostring(name or "") end
function CBaseEntity:GetModelName() return self._model or "" end
function CBaseEntity:SetModel(m) self._model = tostring(m or "") end

function CBaseEntity:GetAbsOrigin()
    local p = self._parent
    if p and IsValidEntity(p) then
        local base = p:GetAbsOrigin()
        local lo = self._localOrigin
        if lo and (lo.x ~= 0 or lo.y ~= 0 or lo.z ~= 0) then
            return base + rotateLocal(p:GetAngles(), lo)
        end
        return base
    end
    return Vector(self._origin.x, self._origin.y, self._origin.z)
end
function CBaseEntity:GetOrigin() return self:GetAbsOrigin() end
function CBaseEntity:GetLocalOrigin()
    local lo = self._localOrigin
    return lo and Vector(lo.x, lo.y, lo.z) or Vector(self._origin.x, self._origin.y, self._origin.z)
end
function CBaseEntity:SetOrigin(v)
    if not v then return end
    self._origin = Vector(v.x, v.y, v.z)
    local p = self._parent
    if p and IsValidEntity(p) then
        self._localOrigin = worldToLocal(p:GetAngles(), self._origin - p:GetAbsOrigin())
    end
end
function CBaseEntity:SetAbsOrigin(v) self:SetOrigin(v) end
function CBaseEntity:SetLocalOrigin(v)
    if not v then return end
    self._localOrigin = Vector(v.x, v.y, v.z)
end

function CBaseEntity:GetAngles()
    local p = self._parent
    if p and IsValidEntity(p) then
        return composeAngles(p:GetAngles(), self._localAngles)
    end
    return QAngle(self._angles.x, self._angles.y, self._angles.z)
end
function CBaseEntity:GetLocalAngles()
    local la = self._localAngles
    return la and QAngle(la.x, la.y, la.z) or QAngle(self._angles.x, self._angles.y, self._angles.z)
end
function CBaseEntity:SetAngles(p, y, r)
    local ang = type(p) == "table" and QAngle(p.x, p.y, p.z) or QAngle(p or 0, y or 0, r or 0)
    self._angles = ang
    local par = self._parent
    if par and IsValidEntity(par) then
        self._localAngles = relativeAngles(par:GetAngles(), ang)
    end
end
function CBaseEntity:SetLocalAngles(p, y, r)
    if type(p) == "table" then
        self._localAngles = QAngle(p.x, p.y, p.z)
    else
        self._localAngles = QAngle(p or 0, y or 0, r or 0)
    end
end

function CBaseEntity:GetCenter() return self._center and Vector(self._center.x, self._center.y, self._center.z) or self:GetOrigin() end
function CBaseEntity:GetForwardVector() local f = angleAxes(self:GetAngles()) return f end
function CBaseEntity:GetRightVector() local _, r = angleAxes(self:GetAngles()) return r end
function CBaseEntity:GetUpVector() local _, _, u = angleAxes(self:GetAngles()) return u end
function CBaseEntity:GetBoundingMins() return self._mins or Vector(-16, -16, 0) end
function CBaseEntity:GetBoundingMaxs() return self._maxs or Vector(16, 16, 72) end
function CBaseEntity:SetAbsScale(s) self._absScale = tonumber(s) or 1 end
function CBaseEntity:GetAbsScale() return self._absScale or 1 end
function CBaseEntity:SetRenderAlpha(a) self._alpha = tonumber(a) or 255 end
function CBaseEntity:GetRenderAlpha() return self._alpha or 255 end
function CBaseEntity:IsNull() return not self._valid end
function CBaseEntity:SetRenderColor(r, g, b, a)
    self._renderColor = { r, g, b }
    if a ~= nil then self._alpha = tonumber(a) or 255 end
end

function VectorDistance(a, b) return (a - b):Length() end
function VectorDistanceSq(a, b) local d = a - b return d:Dot(d) end
function Lerp(t, a, b) return a + (b - a) * t end
function Clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
function RemapVal(v, a, b, c, d) if b == a then return c end return c + (d - c) * ((v - a) / (b - a)) end
function RemapValClamped(v, a, b, c, d)
    local t = b == a and 0 or Clamp((v - a) / (b - a), 0, 1)
    return c + (d - c) * t
end
function AngleDiff(a, b)
    local d = (a - b) % 360
    if d > 180 then d = d - 360 end
    return d
end
function Msg(s) end
function Warning(s) end
local function hasBit(mask, bitVal)
    if bitVal <= 0 then return false end
    return math.floor((mask or 0) / bitVal) % 2 == 1
end
local function bitOr(a, b)
    a, b = math.floor(a or 0), math.floor(b or 0)
    local res, p = 0, 1
    while a > 0 or b > 0 do
        local ra, rb = a % 2, b % 2
        if ra == 1 or rb == 1 then res = res + p end
        a, b, p = (a - ra) / 2, (b - rb) / 2, p * 2
    end
    return res
end
local function bitClear(a, b)
    a, b = math.floor(a or 0), math.floor(b or 0)
    local res, p = 0, 1
    while a > 0 do
        local ra, rb = a % 2, b % 2
        if ra == 1 and rb == 0 then res = res + p end
        a, b, p = (a - ra) / 2, (b - rb) / 2, p * 2
    end
    return res
end

function CBaseEntity:SetEffects(eff) self._effects = tonumber(eff) or 0 end
function CBaseEntity:GetEffects() return self._effects or 0 end
function CBaseEntity:AddEffects(eff) self._effects = bitOr(self._effects or 0, tonumber(eff) or 0) end
function CBaseEntity:RemoveEffects(eff) self._effects = bitClear(self._effects or 0, tonumber(eff) or 0) end
function CBaseEntity:IsEffectActive(eff) return hasBit(self._effects or 0, tonumber(eff) or 0) end

function CBaseEntity:SetParent(parent, attachment)
    if parent ~= nil then
        if not IsValidEntity(parent) then return end
        local cur = parent
        while cur do
            if cur == self then return end
            cur = cur._parent
        end
    end
    local worldPos = self:GetAbsOrigin()
    local worldAng = self:GetAngles()
    detachParent(self)
    if parent ~= nil then
        self._parent = parent
        self._parentAttachment = attachment or ""
        parent._children = parent._children or {}
        table.insert(parent._children, self)
        if self._parentAttachment ~= "" then
            local off = parent._attachmentOffsets and parent._attachmentOffsets[self._parentAttachment]
            self._localOrigin = off and Vector(off.x, off.y, off.z) or Vector(0, 0, 0)
            self._localAngles = QAngle(0, 0, 0)
        else
            local pAng = parent:GetAngles()
            self._localOrigin = worldToLocal(pAng, worldPos - parent:GetAbsOrigin())
            if math.abs(AngleDiff(worldAng.x, pAng.x)) < 1e-4 and math.abs(AngleDiff(worldAng.y, pAng.y)) < 1e-4 and math.abs(AngleDiff(worldAng.z, pAng.z)) < 1e-4 then
                self._localAngles = QAngle(0, 0, 0)
            else
                self._localAngles = relativeAngles(pAng, worldAng)
            end
        end
    else
        self._origin = worldPos
        self._angles = worldAng
        self._localOrigin = nil
        self._localAngles = nil
    end
end

function CBaseEntity:FollowEntity(target, boneMerge)
    self._followTarget = target
    self._boneMerge = boneMerge and true or false
    self:SetParent(target, "")
end

function CBaseEntity:GetMoveParent() return (self._parent and IsValidEntity(self._parent)) and self._parent or nil end
function CBaseEntity:GetParentAttachment() return self._parentAttachment or "" end
function CBaseEntity:GetOwner() return self._owner end
function CBaseEntity:SetOwner(o) self._owner = o end
function CBaseEntity:FirstMoveChild()
    if not self._children then return nil end
    for _, c in ipairs(self._children) do
        if IsValidEntity(c) then return c end
    end
    return nil
end
function CBaseEntity:GetChildren()
    local out = {}
    if self._children then
        for _, c in ipairs(self._children) do
            if IsValidEntity(c) then table.insert(out, c) end
        end
    end
    return out
end
function CBaseEntity:NextMovePeer()
    local p = self._parent
    if not p or not p._children then return nil end
    local found = false
    for _, c in ipairs(p._children) do
        if found and IsValidEntity(c) then return c end
        if c == self then found = true end
    end
    return nil
end

function CBaseEntity:Attribute_GetIntValue(k, def)
    local v = self._attrs[k]
    if v == nil then return def end
    return math.floor(v)
end

function CBaseEntity:Attribute_SetIntValue(k, v)
    self._attrs[k] = math.floor(tonumber(v) or 0)
end

function CBaseEntity:Attribute_GetFloatValue(k, def)
    local v = self._attrs[k]
    if v == nil then return def end
    return v
end

function CBaseEntity:Attribute_SetFloatValue(k, v)
    self._attrs[k] = tonumber(v) or 0
end

function CBaseEntity:GetHealth() return self._health or 100 end
function CBaseEntity:SetHealth(h)
    self._health = tonumber(h) or 0
    if self._health <= 0 then self._alive = false end
end
function CBaseEntity:IsAlive() return self._alive ~= false and (self._health or 100) > 0 end
function CBaseEntity:IsNPC() return self._isNpc == true or (self._class ~= nil and self._class:sub(1, 4) == "npc_") end
function CBaseEntity:GetMass() return self._mass or 5.0 end
function CBaseEntity:GetVelocity()
    local v = self._vel
    return v and Vector(v.x, v.y, v.z) or Vector(0, 0, 0)
end
function CBaseEntity:SetVelocity(v)
    if not v then return end
    self._vel = Vector(v.x, v.y, v.z)
    self._physVel = Vector(v.x, v.y, v.z)
end
function CBaseEntity:GetAbsVelocity()
    local v = self._vel or self._physVel
    return v and Vector(v.x, v.y, v.z) or Vector(0, 0, 0)
end
function CBaseEntity:SetAbsVelocity(v) self:SetVelocity(v) end
function CBaseEntity:ApplyAbsVelocityImpulse(v)
    if not v then return end
    local cur = self._physVel or self._vel or Vector(0, 0, 0)
    local nxt = cur + v
    self._physVel = Vector(nxt.x, nxt.y, nxt.z)
    self._vel = Vector(nxt.x, nxt.y, nxt.z)
end
function CBaseEntity:DisableMotion() self._motionEnabled = false end
function CBaseEntity:EnableMotion() self._motionEnabled = true end

function CBaseEntity:Kill()
    if not self._valid then return end
    self._valid = false
    self._alive = false
    detachParent(self)
    _MOCK.entitiesById[self._id] = nil
    for i = #_MOCK.entities, 1, -1 do
        if _MOCK.entities[i] == self then table.remove(_MOCK.entities, i) break end
    end
    if self._children and #self._children > 0 then
        local kids = {}
        for _, c in ipairs(self._children) do table.insert(kids, c) end
        self._children = {}
        for _, c in ipairs(kids) do
            if c and c._valid then c:Kill() end
        end
    end
end

function CBaseEntity:GetSequence() return self._seq or "" end
function CBaseEntity:GetCycle() return self._cycle or 0 end
function CBaseEntity:SetGraphParameterFloat(k, v) self._graphParams[k] = v end
function CBaseEntity:SetGraphParameterInt(k, v) self._graphParams[k] = v end
function CBaseEntity:SetGraphParameterBool(k, v) self._graphParams[k] = v end
function CBaseEntity:SetGraphParameterVector(k, v) self._graphParams[k] = v end
function CBaseEntity:GetGraphParameter(k) return self._graphParams[k] end
function CBaseEntity:ScriptLookupAttachment(name) return (self._attachments and self._attachments[name]) or 1 end
function CBaseEntity:GetAttachmentOrigin(att)
    local off = self._attachmentOffsets and self._attachmentOffsets[att]
    if off then return self:GetAbsOrigin() + rotateLocal(self:GetAngles(), off) end
    return self:GetAbsOrigin()
end
function CBaseEntity:GetAttachmentAngles(att) return self:GetAngles() end
function CBaseEntity:GetAttachmentForward(att) return self:GetForwardVector() end

function CBaseEntity:RedirectOutput(output, fname, ctx)
    self._outputs[output] = { fname = fname, ctx = ctx }
end

function CBaseEntity:FireOutput(output, activator, caller, value, delay)
    table.insert(_MOCK.entOutputs, { ent = self, output = output, activator = activator, caller = caller })
    local r = self._outputs[output]
    if r and type(_G[r.fname]) == "function" then
        _G[r.fname](r.ctx or self, { activator = activator, caller = caller })
    end
end

function CBaseEntity:SetThink(fn, name, delay)
    for i = #_MOCK.thinks, 1, -1 do
        local t = _MOCK.thinks[i]
        if t.ent == self and t.name == name then table.remove(_MOCK.thinks, i) end
    end
    if fn == nil then return end
    table.insert(_MOCK.thinks, {
        ent = self,
        name = name or "",
        fn = fn,
        nextTime = _MOCK.time + (delay or 0),
    })
end

function CBaseEntity:EyePosition()
    if self._eyePos then return Vector(self._eyePos.x, self._eyePos.y, self._eyePos.z) end
    return self:GetOrigin() + Vector(0, 0, self._eyeHeight or 64)
end

function CBaseEntity:EyeAngles()
    return self._eyeAngles and QAngle(self._eyeAngles.x, self._eyeAngles.y, self._eyeAngles.z) or self:GetAngles()
end

function CBaseEntity:TakeDamage(info)
    local dmg = (info and info.dmg) or 0
    self._health = (self._health or 100) - dmg
    if self._health <= 0 then self._alive = false end
end

function CBaseEntity:NpcForceGoPosition(pos, run, dist)
    self._steerTo = Vector(pos.x, pos.y, pos.z)
end

function CBaseEntity:GatherCriteria(tbl)
    if type(tbl) ~= "table" then return end
    if self._resin ~= nil then tbl.current_crafting_currency = self._resin end
    if self._health ~= nil then tbl.player_health = self._health end
    if self._criteria then
        for k, v in pairs(self._criteria) do tbl[k] = v end
    end
end

function CPropHMDAvatar:GetVRHand(idx)
    if _MOCK.hands then return _MOCK.hands[idx] end
    return nil
end

function CPropVRHand:GetHandID() return self._handId or 0 end
function CPropVRHand:GetLiteralHandType()
    if self._literalHandType ~= nil then return self._literalHandType end
    return 1 - (self._handId or 0)
end
function CPropVRHand:GetHandAttachment()
    if self._handAttachment and IsValidEntity(self._handAttachment) then return self._handAttachment end
    return nil
end
function CPropVRHand:SetHandAttachment(ent) self._handAttachment = ent end
function CPropVRHand:GetPalmPosition() return self:GetOrigin() end
function CPropVRHand:GetGrabbityGlove() return self._grabbityGlove end
function CPropVRHand:FireHapticPulse(strength)
    local s = tonumber(strength) or 0
    self._hapticPulseCount = (self._hapticPulseCount or 0) + 1
    self._lastHapticStrength = s
    _MOCK.hapticPulseCount = (_MOCK.hapticPulseCount or 0) + 1
    table.insert(_MOCK.hapticPulses, {
        hand = self,
        handId = self._handId or 0,
        literalHandType = self:GetLiteralHandType(),
        strength = s,
        time = _MOCK.time,
    })
end

function CBasePlayer:IsDigitalActionOnForHand(lit, action)
    local l = tonumber(lit)
    local a = tonumber(action)
    if l == nil or a == nil then return false end
    if self._digitalActions and self._digitalActions[l] and self._digitalActions[l][a] ~= nil then
        return self._digitalActions[l][a] == true
    end
    local d = _MOCK.digitalActions and _MOCK.digitalActions[l]
    return d ~= nil and d[a] == true
end

function CHLVR_Player:GetHMDAvatar() return _MOCK.isVR and _MOCK.hmd or nil end
function CHLVR_Player:GetHMDAnchor() return _MOCK.isVR and _MOCK.hmdAnchor or nil end

local function createEntity(classname, kv, meta)
    kv = kv or {}
    local id = _MOCK.nextEntityId
    _MOCK.nextEntityId = id + 1
    local spawnflags = tonumber(kv.spawnflags) or 0
    local ent = setmetatable({
        _id = id,
        _valid = true,
        _class = classname,
        _name = kv.targetname or "",
        _model = kv.model or "",
        _origin = parseVec(kv.origin, Vector(0, 0, 0)),
        _angles = parseAng(kv.angles, QAngle(0, 0, 0)),
        _absScale = 1.0,
        _alpha = tonumber(kv.renderamt) or 255,
        _effects = tonumber(kv.effects) or 0,
        _attrs = {},
        _health = tonumber(kv.health) or 100,
        _alive = true,
        _isNpc = (classname:sub(1, 4) == "npc_"),
        _mass = tonumber(kv.mass) or 5.0,
        _vel = Vector(0, 0, 0),
        _physVel = Vector(0, 0, 0),
        _motionEnabled = true,
        _graphParams = {},
        _outputs = {},
        _children = {},
        _message = kv.message,
        _kv = kv,
    }, meta or CBaseEntity)
    if classname == "env_beam" then
        ent._active = hasBit(spawnflags, 1)
        ent._disabled = not ent._active
        ent._lightningStart = kv.LightningStart or ""
        ent._lightningEnd = kv.LightningEnd or ""
        ent._texture = kv.texture or ""
        ent._width = tonumber(kv.BoltWidth) or 1
        ent._noise = tonumber(kv.NoiseAmplitude) or 0
    end
    table.insert(_MOCK.entities, ent)
    _MOCK.entitiesById[id] = ent
    return ent
end

function IsValidEntity(e)
    return type(e) == "table" and e._valid == true
end

function EntIndexToHScript(idx)
    if not idx then return nil end
    local e = _MOCK.entitiesById[tonumber(idx)]
    if e and e._valid then return e end
    return nil
end

function Time() return _MOCK.time end
function FrameTime() return _MOCK.frameTime end
function GetMapName() return _MOCK.mapName end
function RandomFloat(a, b) return a + math.random() * (b - a) end
function GetPhysVelocity(e)
    if not e then return Vector(0, 0, 0) end
    local v = e._physVel or e._vel
    return v and Vector(v.x, v.y, v.z) or Vector(0, 0, 0)
end
function SetPhysAngularVelocity(e, v) if e then e._angVel = Vector(v.x, v.y, v.z) end end
function GetPhysAngularVelocity(e)
    local v = e and e._angVel
    return v and Vector(v.x, v.y, v.z) or Vector(0, 0, 0)
end
function CreateDamageInfo(attacker, inflictor, force, pos, dmg, dtype)
    return { attacker = attacker, inflictor = inflictor, force = force, pos = pos, dmg = dmg, type = dtype }
end
function DestroyDamageInfo(info) end
function UniqueString(prefix)
    _MOCK.uniqueSeq = (_MOCK.uniqueSeq or 0) + 1
    return (prefix or "u") .. "_" .. _MOCK.uniqueSeq
end

function SpawnEntityFromTableSynchronous(classname, kv)
    local meta = CBaseEntity
    if classname == "prop_hmd_avatar" then meta = CPropHMDAvatar
    elseif classname == "prop_vr_hand" then meta = CPropVRHand
    elseif classname == "player" then meta = CHLVR_Player end
    local e = createEntity(classname, kv, meta)
    table.insert(_MOCK.spawned, e)
    return e
end

function SpawnEntityFromTableAsynchronous(classname, kv, callback, context)
    local e = SpawnEntityFromTableSynchronous(classname, kv)
    if kv and kv.vscripts then
        local env = setmetatable({}, { __index = _G })
        local path = _MOCK.scriptRoot .. "/" .. kv.vscripts
        if not path:match("%.lua$") then path = path .. ".lua" end
        local chunk, err = loadfile(path, "t", env)
        if not chunk then error("SpawnEntityFromTableAsynchronous vscript load failed: " .. tostring(err)) end
        chunk()
        if type(env.Precache) == "function" then env.Precache({}) end
    end
    if type(callback) == "function" then
        table.insert(_MOCK.asyncQueue, { due = _MOCK.time + 0.01, fn = callback, ent = e, ctx = context })
    end
    return e
end

local function handleConsoleCmd(cmd)
    table.insert(_MOCK.consoleCmds, cmd)
    local n = cmd:match("^hlvr_addresources%s+%d+%s+%d+%s+%d+%s+(%d+)")
    if n and _MOCK.player then
        _MOCK.player._resin = (_MOCK.player._resin or 0) + tonumber(n)
    end
end

function SendToConsole(cmd)
    handleConsoleCmd(tostring(cmd))
end

function SendToServerConsole(cmd)
    local s = tostring(cmd)
    table.insert(_MOCK.serverConsoleCmds, s)
    handleConsoleCmd(s)
end

function DoEntFireByInstanceHandle(ent, input, value, delay, activator, caller)
    table.insert(_MOCK.entFires, {
        ent = ent, input = input, value = value, delay = delay or 0, activator = activator, caller = caller
    })
    if not IsValidEntity(ent) then return end
    if input == "Kill" then
        if (delay or 0) <= 0 then
            ent:Kill()
        else
            ent:SetThink(function() ent:Kill() return nil end, "_mock_kill", delay)
        end
    elseif input == "SetHealth" then
        ent:SetHealth(tonumber(value) or 0)
    elseif input == "SetDamageFilter" then
        ent._damageFilter = tostring(value or "")
    elseif input == "SetMaxSpeed" then
        ent._maxSpeed = tonumber(value) or 320
    elseif input == "ModifySpeed" then
        if _MOCK.player then _MOCK.player._speedMod = tonumber(value) or 1.0 end
    elseif input == "EquipNow" then
        if ent._kv and ent._kv.set_resin ~= nil and _MOCK.player then
            _MOCK.player._resin = tonumber(ent._kv.set_resin) or _MOCK.player._resin
        end
    elseif input == "SetCompletionValue" then
        ent._cycle = tonumber(value) or 0
    elseif input == "Disable" then
        ent._disabled = true
    elseif input == "Enable" then
        ent._disabled = false
    elseif input == "TurnOn" then
        ent._active = true
        ent._disabled = false
    elseif input == "TurnOff" then
        ent._active = false
        ent._disabled = true
    elseif input == "Toggle" then
        ent._active = not ent._active
        ent._disabled = not ent._active
    elseif input == "Alpha" then
        ent._alpha = tonumber(value) or ent._alpha
    elseif input == "Width" then
        ent._width = tonumber(value) or ent._width
    elseif input == "Noise" then
        ent._noise = tonumber(value) or ent._noise
    elseif input == "Color" then
        if ent._kv then ent._kv.rendercolor = value end
    elseif input == "SetStartEntity" then
        ent._lightningStart = tostring(value or "")
    elseif input == "SetEndEntity" then
        ent._lightningEnd = tostring(value or "")
    elseif input == "SetMessage" then
        ent._message = value
    elseif input == "Break" then
        ent._broken = true
    end
end

function DebugScreenTextPretty(...) end
function DebugDrawLine(...) end
function DebugDrawText(...) end
function StartSoundEvent(snd, ent) table.insert(_MOCK.sounds, { snd = snd, ent = ent, time = _MOCK.time }) end
function StartSoundEventFromPosition(snd, pos)
    table.insert(_MOCK.sounds, { snd = snd, pos = pos and Vector(pos.x, pos.y, pos.z) or nil, time = _MOCK.time })
end
function StopSoundEvent(snd, ent) end
function PrecacheModel(m, ctx) table.insert(_MOCK.precached, { kind = "model", path = m }) end
function PrecacheResource(kind, p, ctx) table.insert(_MOCK.precached, { kind = kind, path = p }) end
function PrecacheEntityFromTable(cls, kv, ctx) table.insert(_MOCK.precached, { kind = "entity", path = cls, texture = kv and kv.texture or "" }) end

ParticleManager = {}
function ParticleManager:CreateParticle(name, attach, ent)
    local id = _MOCK.nextParticleId
    _MOCK.nextParticleId = id + 1
    table.insert(_MOCK.particles, { id = id, name = name, attach = attach, ent = ent })
    return id
end
function ParticleManager:SetParticleControl(id, cp, vec) end
function ParticleManager:SetParticleControlEnt(id, cp, ent, attach, attName, vec, b) end
function ParticleManager:SetParticleControlForward(id, cp, vec) end
function ParticleManager:ReleaseParticleIndex(id) end

local function doTrace(tr)
    _MOCK.traceCount = _MOCK.traceCount + 1
    table.insert(_MOCK.traces, tr)
    if _MOCK.traceHandler then
        _MOCK.traceHandler(tr)
        return
    end
    if tr.endpos and tr.startpos and tr.endpos.z < tr.startpos.z - 10 then
        tr.hit = true
        tr.pos = Vector(tr.startpos.x, tr.startpos.y, 0)
        tr.fraction = 0.5
        tr.normal = Vector(0, 0, 1)
    else
        tr.hit = false
        tr.pos = tr.endpos or Vector(0, 0, 0)
        tr.fraction = 1.0
        tr.normal = Vector(0, 0, 1)
    end
end

function TraceLine(tr) doTrace(tr) end
function TraceHull(tr) doTrace(tr) end

GlobalSys = {}
function GlobalSys:CommandLineCheck(flag)
    return _MOCK.cmdLine[flag] == true
end

Convars = {}
function Convars:GetInt(name)
    local v = _MOCK.convars[name]
    if v == nil then return 0 end
    return math.floor(tonumber(v) or 0)
end
function Convars:GetFloat(name)
    local v = _MOCK.convars[name]
    if v == nil then return nil end
    return tonumber(v)
end
function Convars:GetBool(name)
    local v = _MOCK.convars[name]
    return v == true or v == 1 or v == "1"
end
function Convars:GetStr(name)
    local v = _MOCK.convars[name]
    return v ~= nil and tostring(v) or ""
end
function Convars:SetInt(name, val) _MOCK.convars[name] = math.floor(tonumber(val) or 0) end
function Convars:SetFloat(name, val) _MOCK.convars[name] = tonumber(val) or 0 end
function Convars:SetBool(name, val) _MOCK.convars[name] = (val and true or false) end
function Convars:SetStr(name, val) _MOCK.convars[name] = tostring(val) end
function Convars:GetCommandClient() return _MOCK.player end
function Convars:RegisterCommand(name, fn, help, flags)
    _MOCK.commands[name] = fn
end

Entities = {}
function Entities:GetLocalPlayer() return _MOCK.player end
function Entities:First() return _MOCK.entities[1] end
function Entities:Next(e)
    for i = 1, #_MOCK.entities do
        if _MOCK.entities[i] == e then return _MOCK.entities[i + 1] end
    end
    return nil
end
function Entities:FindByClassname(prev, class)
    local start = 1
    if prev then
        for i = 1, #_MOCK.entities do
            if _MOCK.entities[i] == prev then start = i + 1 break end
        end
    end
    for i = start, #_MOCK.entities do
        local e = _MOCK.entities[i]
        if e._valid and e._class == class then return e end
    end
    return nil
end
function Entities:FindAllByClassname(class)
    local out = {}
    for _, e in ipairs(_MOCK.entities) do
        if e._valid and e._class == class then table.insert(out, e) end
    end
    return out
end
function Entities:FindByName(prev, name)
    local start = 1
    if prev then
        for i = 1, #_MOCK.entities do
            if _MOCK.entities[i] == prev then start = i + 1 break end
        end
    end
    for i = start, #_MOCK.entities do
        local e = _MOCK.entities[i]
        if e._valid and e._name == name then return e end
    end
    return nil
end
function Entities:FindAllByName(name)
    local out = {}
    for _, e in ipairs(_MOCK.entities) do
        if e._valid and e._name == name then table.insert(out, e) end
    end
    return out
end
function Entities:FindAllInSphere(center, radius)
    local out = {}
    local r2 = radius * radius
    for _, e in ipairs(_MOCK.entities) do
        if e._valid then
            local d = e:GetAbsOrigin() - center
            if d:Dot(d) <= r2 then table.insert(out, e) end
        end
    end
    return out
end
function Entities:FindAllByClassnameWithin(class, center, radius)
    local out = {}
    local r2 = radius * radius
    for _, e in ipairs(_MOCK.entities) do
        if e._valid and e._class == class then
            local d = e:GetAbsOrigin() - center
            if d:Dot(d) <= r2 then table.insert(out, e) end
        end
    end
    return out
end
function Entities:FindByClassnameNearest(class, center, radius)
    local best, bestD2 = nil, radius * radius
    for _, e in ipairs(_MOCK.entities) do
        if e._valid and e._class == class then
            local d = e:GetAbsOrigin() - center
            local d2 = d:Dot(d)
            if d2 <= bestD2 then best, bestD2 = e, d2 end
        end
    end
    return best
end
function Entities:FindAllByNameWithin(name, center, radius)
    local out = {}
    local r2 = radius * radius
    for _, e in ipairs(_MOCK.entities) do
        if e._valid and e._name == name then
            local d = e:GetAbsOrigin() - center
            if d:Dot(d) <= r2 then table.insert(out, e) end
        end
    end
    return out
end

function ListenToGameEvent(event, fn, ctx)
    local id = _MOCK.nextListenerId
    _MOCK.nextListenerId = id + 1
    _MOCK.listeners[id] = { id = id, event = event, fn = fn, ctx = ctx }
    return id
end

function StopListeningToGameEvent(id)
    _MOCK.listeners[id] = nil
end

_MOCK._chunkCache = _MOCK._chunkCache or {}

function DoIncludeScript(path, scope)
    local full = _MOCK.scriptRoot .. "/" .. path
    if not full:match("%.lua$") then full = full .. ".lua" end
    local target = scope or _G
    if target == _G then
        local cached = _MOCK._chunkCache[full]
        if not cached then
            local err
            cached, err = loadfile(full, "t", _G)
            if not cached then error("DoIncludeScript failed (" .. full .. "): " .. tostring(err)) end
            _MOCK._chunkCache[full] = cached
        end
        cached()
        return true
    end
    local chunk, err = loadfile(full, "t", target)
    if not chunk then error("DoIncludeScript failed (" .. full .. "): " .. tostring(err)) end
    chunk()
    return true
end

function print(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
    local line = table.concat(parts, "\t")
    table.insert(_MOCK.prints, line)
    if line:sub(1, 5) == "[AMP]" then
        table.insert(_MOCK.ampLines, line)
    end
end

function _MOCK.Reset(opts)
    opts = opts or {}
    if _MOCK._baseGlobals then
        for k in pairs(_G) do
            if not _MOCK._baseGlobals[k] then _G[k] = nil end
        end
    end
    AMP = nil
    _MOCK.time = opts.time or 10.0
    _MOCK.frameTime = opts.frameTime or 0.016
    _MOCK.tickInterval = opts.tickInterval or 0.05
    _MOCK.mapName = opts.map or "a2_pistol"
    _MOCK.isVR = opts.isVR ~= false
    _MOCK.cmdLine = {}
    if not _MOCK.isVR then _MOCK.cmdLine["-novr"] = true end
    if opts.novid then _MOCK.cmdLine["-novid"] = true end
    _MOCK.convars = {
        r_drawviewmodel = _MOCK.isVR and 0 or 1,
        hidehud = 0,
        r_drawvgui = 1,
        hud_draw_fixed_reticle = 1,
        sv_gravity = 500,
        fov_desired = 90,
        mouse_pitchyaw_sensitivity = 50,
        vr_enable_fake_vr = _MOCK.isVR and 0 or 1,
    }
    _MOCK.entities = {}
    _MOCK.entitiesById = {}
    _MOCK.nextEntityId = 1
    _MOCK.commands = {}
    _MOCK.listeners = {}
    _MOCK.nextListenerId = 1
    _MOCK.thinks = {}
    _MOCK.asyncQueue = {}
    _MOCK.ampLines = {}
    _MOCK.prints = {}
    _MOCK.consoleCmds = {}
    _MOCK.serverConsoleCmds = {}
    _MOCK.entFires = {}
    _MOCK.entOutputs = {}
    _MOCK.particles = {}
    _MOCK.nextParticleId = 1
    _MOCK.traces = {}
    _MOCK.traceCount = 0
    _MOCK.traceHandler = nil
    _MOCK.sounds = {}
    _MOCK.precached = {}
    _MOCK.spawned = {}
    _MOCK.digitalActions = {}
    _MOCK.hapticPulses = {}
    _MOCK.hapticPulseCount = 0

    local p = createEntity("player", { targetname = "!player", origin = "0 0 0", health = "100" }, CHLVR_Player)
    p._resin = opts.resin or 0
    p._attrs.gravity_gloves = 1
    _MOCK.player = p

    if _MOCK.isVR then
        _MOCK.hmdAnchor = createEntity("info_target", { targetname = "vr_hmd_anchor", origin = "0 0 0" })
        _MOCK.hmd = createEntity("prop_hmd_avatar", { targetname = "vr_hmd", origin = "0 0 64" }, CPropHMDAvatar)
        local lh = createEntity("prop_vr_hand", { targetname = "vr_hand_left", origin = "12 10 46" }, CPropVRHand)
        lh._handId = 0
        lh:SetParent(_MOCK.hmd, "")
        local rh = createEntity("prop_vr_hand", { targetname = "vr_hand_right", origin = "12 -10 46" }, CPropVRHand)
        rh._handId = 1
        rh:SetParent(_MOCK.hmd, "")
        _MOCK.hands = { [0] = lh, [1] = rh }
        local lg = createEntity("hlvr_prop_renderable_glove", { targetname = "vr_glove_left", model = "models/hands/alyx_glove_left.vmdl", origin = "12 10 46" })
        lg:SetParent(lh, "")
        local rg = createEntity("hlvr_prop_renderable_glove", { targetname = "vr_glove_right", model = "models/hands/alyx_glove_right.vmdl", origin = "12 -10 46" })
        rg:SetParent(rh, "")
        _MOCK.localGloves = { [0] = lg, [1] = rg }
    else
        _MOCK.hmdAnchor = nil
        _MOCK.hmd = nil
        _MOCK.hands = nil
        _MOCK.localGloves = nil
    end
end

function _MOCK.StepTime(dt)
    local target = _MOCK.time + (dt or 0.05)
    local step = _MOCK.tickInterval or 0.05
    while _MOCK.time < target - 1e-9 do
        _MOCK.time = math.min(target, _MOCK.time + step)
        local now = _MOCK.time
        -- async spawn callbacks
        local i = 1
        while i <= #_MOCK.asyncQueue do
            local item = _MOCK.asyncQueue[i]
            if item.due <= now then
                table.remove(_MOCK.asyncQueue, i)
                item.fn(item.ent, item.ctx)
            else
                i = i + 1
            end
        end
        -- scheduled thinks
        local due = {}
        for _, t in ipairs(_MOCK.thinks) do
            if t.nextTime <= now and IsValidEntity(t.ent) then
                table.insert(due, t)
            end
        end
        for _, t in ipairs(due) do
            -- skip if killed/removed during this tick
            local active = false
            for _, cur in ipairs(_MOCK.thinks) do if cur == t then active = true break end end
            if active and IsValidEntity(t.ent) then
                local nextDelay = t.fn(t.ent)
                if nextDelay == nil then
                    for j = #_MOCK.thinks, 1, -1 do
                        if _MOCK.thinks[j] == t then table.remove(_MOCK.thinks, j) break end
                    end
                else
                    t.nextTime = now + (nextDelay <= 0 and step or nextDelay)
                end
            end
        end
    end
end

local function splitCommandLine(line)
    local tokens = {}
    local i, len = 1, #line
    while i <= len do
        while i <= len and line:sub(i, i):match("%s") do i = i + 1 end
        if i > len then break end
        if line:sub(i, i) == '"' then
            local j = line:find('"', i + 1, true)
            if j then
                table.insert(tokens, line:sub(i + 1, j - 1))
                i = j + 1
            else
                table.insert(tokens, line:sub(i + 1))
                break
            end
        else
            local j = line:find("%s", i)
            if j then
                table.insert(tokens, line:sub(i, j - 1))
                i = j
            else
                table.insert(tokens, line:sub(i))
                break
            end
        end
    end
    return tokens
end

function _MOCK.RunCommand(line)
    local parts = splitCommandLine(line)
    if #parts == 0 then return true end
    local name = table.remove(parts, 1)
    local fn = _MOCK.commands[name]
    if not fn then error("Unknown mock command: " .. tostring(name)) end
    fn(name, unpack(parts))
    return true
end

function _MOCK.FireGameEvent(name, info)
    local snapshot = {}
    for _, l in pairs(_MOCK.listeners) do
        if l.event == name then table.insert(snapshot, l) end
    end
    for _, l in ipairs(snapshot) do
        if l.ctx ~= nil then l.fn(l.ctx, info or {}) else l.fn(info or {}) end
    end
end

function _MOCK.SpawnEntity(classname, kv)
    return SpawnEntityFromTableSynchronous(classname, kv)
end

function _MOCK.LoadMain()
    DoIncludeScript("alyxmp/main.lua", nil)
    -- also load and verify precache.lua parses and executes Precache() cleanly
    if not _MOCK._precacheFn then
        local env = setmetatable({}, { __index = _G })
        local ppath = _MOCK.scriptRoot .. "/alyxmp/precache.lua"
        local chunk, err = loadfile(ppath, "t", env)
        if not chunk then error("precache.lua failed: " .. tostring(err)) end
        chunk()
        if type(env.Precache) ~= "function" then error("precache.lua did not define Precache(context)") end
        _MOCK._precacheFn = env.Precache
    end
    _MOCK._precacheFn({})
end

function _MOCK.FindAmp(prefix)
    local out = {}
    local full = "[AMP]" .. prefix
    for _, line in ipairs(_MOCK.ampLines) do
        if line:sub(1, #full) == full then table.insert(out, line) end
    end
    return out
end

function _MOCK.EntitiesByClass(cls)
    local out = {}
    for _, e in ipairs(_MOCK.entities) do
        if e._alive and e:GetClassname() == cls then table.insert(out, e) end
    end
    return out
end

function _MOCK.SetDigitalAction(lit, action, on)
    local l = tonumber(lit)
    local a = tonumber(action)
    if l == nil or a == nil then return end
    _MOCK.digitalActions[l] = _MOCK.digitalActions[l] or {}
    _MOCK.digitalActions[l][a] = on and true or false
end

function _MOCK.ClearLogs()
    _MOCK.ampLines = {}
    _MOCK.prints = {}
    _MOCK.consoleCmds = {}
    _MOCK.serverConsoleCmds = {}
    _MOCK.entFires = {}
    _MOCK.entOutputs = {}
    _MOCK.particles = {}
    _MOCK.traces = {}
    _MOCK.traceCount = 0
    _MOCK.sounds = {}
    _MOCK.hapticPulses = {}
    _MOCK.hapticPulseCount = 0
end

_MOCK._baseGlobals = {}
for k in pairs(_G) do _MOCK._baseGlobals[k] = true end
_MOCK._baseGlobals["_MOCK"] = true
