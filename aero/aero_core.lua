--- aero_core: maths, logging, persistence, telemetry, actuators and flight control
-- for Create Aeronautics / Sable airships flown with a Create Cosmonautics "Sputnik" probe.
-- CC: Tweaked (Cobalt, Lua 5.2). No CC global is touched at load time.
-- @module aero_core

local M = {}
M.VERSION = "1.0.0"

local DEG = 180 / math.pi
local RAD = math.pi / 180
local sqrt, abs, floor = math.sqrt, math.abs, math.floor

-- ===================================================================================
-- util
-- ===================================================================================
local util = {}
M.util = util

--- Clamp a value to [lo, hi].
-- @param v number
-- @param lo lower bound
-- @param hi upper bound
-- @return clamped number
function util.clamp(v, lo, hi)
    if v < lo then return lo elseif v > hi then return hi end
    return v
end

--- Linear interpolation between a and b.
-- @param a start value
-- @param b end value
-- @param t factor (0 gives a, 1 gives b)
-- @return interpolated number
function util.lerp(a, b, t)
    return a + (b - a) * t
end

--- Sign of a number.
-- @param v number
-- @return -1, 0 or 1
function util.sign(v)
    if v > 0 then return 1 elseif v < 0 then return -1 end
    return 0
end

--- Deadband: 0 inside [-d, d], shifted outside so the output stays continuous.
-- @param v number
-- @param d half width of the band (>= 0)
-- @return filtered number
function util.deadband(v, d)
    d = d or 0
    if abs(v) <= d then return 0 end
    return v - util.sign(v) * d
end

--- Wrap an angle in degrees to [-180, 180).
-- @param a angle in degrees
-- @return wrapped angle
function util.wrap180(a)
    return (a + 180) % 360 - 180
end

--- Wrap an angle in degrees to [0, 360).
-- @param a angle in degrees
-- @return wrapped angle
function util.wrap360(a)
    return a % 360
end

--- Heading of a horizontal vector: 0 = north (-Z), 90 = east (+X).
-- @param v vector {x,y,z} (y ignored)
-- @return heading in degrees 0..360 (0 for a zero vector)
function util.headingOf(v)
    if abs(v.x) < 1e-12 and abs(v.z) < 1e-12 then return 0 end
    return util.wrap360(math.atan2(v.x, -v.z) * DEG)
end

--- Round to a number of decimals.
-- @param v number
-- @param decimals number of decimals (default 0)
-- @return rounded number
function util.round(v, decimals)
    local m = 10 ^ (decimals or 0)
    return floor(v * m + 0.5) / m
end

--- Current time in seconds (os.clock).
-- @return seconds
function util.now()
    return os.clock()
end

--- Shallow copy of defaults overlaid with opts.
-- @param defaults table of default values
-- @param opts table of user values (may be nil)
-- @return new table
function util.merge(defaults, opts)
    if opts ~= nil and type(opts) ~= "table" then
        error("aero_core: options must be a table", 3)
    end
    local r = {}
    for k, v in pairs(defaults or {}) do r[k] = v end
    for k, v in pairs(opts or {}) do r[k] = v end
    return r
end

local function deepcopy(t)
    if type(t) ~= "table" then return t end
    local r = {}
    for k, v in pairs(t) do r[k] = deepcopy(v) end
    return r
end

-- ===================================================================================
-- vec
-- ===================================================================================
local vec = {}
M.vec = vec

--- New vector.
-- @param x number (default 0)
-- @param y number (default 0)
-- @param z number (default 0)
-- @return {x,y,z}
function vec.new(x, y, z) return { x = x or 0, y = y or 0, z = z or 0 } end

--- a + b. @param a vector @param b vector @return vector
function vec.add(a, b) return { x = a.x + b.x, y = a.y + b.y, z = a.z + b.z } end

--- a - b. @param a vector @param b vector @return vector
function vec.sub(a, b) return { x = a.x - b.x, y = a.y - b.y, z = a.z - b.z } end

--- a * s. @param a vector @param s number @return vector
function vec.scale(a, s) return { x = a.x * s, y = a.y * s, z = a.z * s } end

--- Dot product. @param a vector @param b vector @return number
function vec.dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end

--- Cross product a x b. @param a vector @param b vector @return vector
function vec.cross(a, b)
    return { x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x }
end

--- Length. @param a vector @return number
function vec.len(a) return sqrt(a.x * a.x + a.y * a.y + a.z * a.z) end

--- Unit vector (zero-safe: returns a zero vector for a zero input).
-- @param a vector
-- @return vector
function vec.norm(a)
    local l = vec.len(a)
    if l < 1e-12 then return { x = 0, y = 0, z = 0 } end
    return { x = a.x / l, y = a.y / l, z = a.z / l }
end

--- Distance between two points. @param a vector @param b vector @return number
function vec.dist(a, b) return vec.len(vec.sub(a, b)) end

--- Horizontal part (y = 0). @param a vector @return vector
function vec.horiz(a) return { x = a.x, y = 0, z = a.z } end

--- Horizontal distance between two points. @param a vector @param b vector @return number
function vec.hdist(a, b)
    local dx, dz = a.x - b.x, a.z - b.z
    return sqrt(dx * dx + dz * dz)
end

--- Interpolate between two vectors. @param a vector @param b vector @param t factor @return vector
function vec.lerp(a, b, t)
    return { x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t, z = a.z + (b.z - a.z) * t }
end

--- Text form "(x, y, z)" with 2 decimals. @param a vector @return string
function vec.tostring(a)
    return string.format("(%.2f, %.2f, %.2f)", a.x, a.y, a.z)
end

-- ===================================================================================
-- quat
-- ===================================================================================
local quat = {}
M.quat = quat

--- New quaternion (default identity).
-- @param w number @param x number @param y number @param z number
-- @return {w,x,y,z}
function quat.new(w, x, y, z) return { w = w or 1, x = x or 0, y = y or 0, z = z or 0 } end

--- Hamilton product a * b (apply b first, then a).
-- @param a quaternion @param b quaternion @return quaternion
function quat.mul(a, b)
    return {
        w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
        x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
    }
end

--- Conjugate (inverse of a unit quaternion). @param q quaternion @return quaternion
function quat.conj(q) return { w = q.w, x = -q.x, y = -q.y, z = -q.z } end

--- Normalise (identity for a zero quaternion). @param q quaternion @return quaternion
function quat.norm(q)
    local l = sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z)
    if l < 1e-12 then return quat.new() end
    return { w = q.w / l, x = q.x / l, y = q.y / l, z = q.z / l }
end

--- Rotate a vector by q (body frame -> world frame).
-- @param q unit quaternion @param v vector @return vector
function quat.rotate(q, v)
    local u = { x = q.x, y = q.y, z = q.z }
    local t = vec.scale(vec.cross(u, v), 2)
    local c = vec.cross(u, t)
    return { x = v.x + q.w * t.x + c.x, y = v.y + q.w * t.y + c.y, z = v.z + q.w * t.z + c.z }
end

--- Rotate a vector by the inverse of q (world frame -> body frame).
-- @param q unit quaternion @param v vector @return vector
function quat.inverseRotate(q, v)
    return quat.rotate(quat.conj(q), v)
end

--- Quaternion from an axis and an angle.
-- @param axis vector (normalised internally)
-- @param deg angle in degrees
-- @return quaternion
function quat.fromAxisAngle(axis, deg)
    local n = vec.norm(axis)
    local h = deg * RAD / 2
    local s = math.sin(h)
    return { w = math.cos(h), x = n.x * s, y = n.y * s, z = n.z * s }
end

--- Quaternion from euler angles in the probe convention (JOML YXZ: q = Ry(yaw) * Rx(pitch) * Rz(roll)).
-- @param pitch degrees about X @param yaw degrees about Y @param roll degrees about Z
-- @return quaternion
function quat.fromEuler(pitch, yaw, roll)
    local qy = quat.fromAxisAngle({ x = 0, y = 1, z = 0 }, yaw)
    local qx = quat.fromAxisAngle({ x = 1, y = 0, z = 0 }, pitch)
    local qz = quat.fromAxisAngle({ x = 0, y = 0, z = 1 }, roll)
    return quat.mul(quat.mul(qy, qx), qz)
end

--- Euler angles of q, same YXZ convention as the probe (JOML Quaternionf.getEulerAnglesYXZ):
-- pitch = rotation about X, yaw about Y, roll about Z.
-- @param q unit quaternion
-- @return pitch, yaw, roll in degrees
function quat.toEuler(q)
    local w, x, y, z = q.w, q.x, q.y, q.z
    local sp = util.clamp(-2 * (y * z - w * x), -1, 1)
    local pitch = math.asin(sp)
    local yaw = math.atan2(x * z + y * w, 0.5 - y * y - x * x)
    local roll = math.atan2(y * x + w * z, 0.5 - x * x - z * z)
    return pitch * DEG, yaw * DEG, roll * DEG
end

--- Body-frame angular velocity between two orientations.
-- @param qPrev previous orientation (body -> world)
-- @param qNow current orientation
-- @param dt elapsed seconds
-- @return {x,y,z} in deg/s about the body axes (zero vector if dt <= 0)
function quat.angularVelocity(qPrev, qNow, dt)
    if not dt or dt <= 0 then return { x = 0, y = 0, z = 0 } end
    local d = quat.mul(quat.conj(qPrev), qNow) -- qNow = qPrev * d, d expressed in body frame
    if d.w < 0 then d = { w = -d.w, x = -d.x, y = -d.y, z = -d.z } end
    local s = sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
    if s < 1e-12 then return { x = 0, y = 0, z = 0 } end
    local angle = 2 * math.atan2(s, d.w) * DEG
    local k = angle / (s * dt)
    return { x = d.x * k, y = d.y * k, z = d.z * k }
end

-- Quaternion from a rotation matrix given by its 3 columns (images of X, Y, Z).
local function quatFromColumns(c0, c1, c2)
    local m00, m01, m02 = c0.x, c1.x, c2.x
    local m10, m11, m12 = c0.y, c1.y, c2.y
    local m20, m21, m22 = c0.z, c1.z, c2.z
    local tr = m00 + m11 + m22
    local q
    if tr > 0 then
        local s = sqrt(tr + 1) * 2
        q = { w = s / 4, x = (m21 - m12) / s, y = (m02 - m20) / s, z = (m10 - m01) / s }
    elseif m00 > m11 and m00 > m22 then
        local s = sqrt(1 + m00 - m11 - m22) * 2
        q = { w = (m21 - m12) / s, x = s / 4, y = (m01 + m10) / s, z = (m02 + m20) / s }
    elseif m11 > m22 then
        local s = sqrt(1 + m11 - m00 - m22) * 2
        q = { w = (m02 - m20) / s, x = (m01 + m10) / s, y = s / 4, z = (m12 + m21) / s }
    else
        local s = sqrt(1 + m22 - m00 - m11) * 2
        q = { w = (m10 - m01) / s, x = (m02 + m20) / s, y = (m12 + m21) / s, z = s / 4 }
    end
    return quat.norm(q)
end

-- ===================================================================================
-- log
-- ===================================================================================
local log = {}
M.log = log

local LEVELS = { debug = 1, info = 2, warn = 3, error = 4 }
local logCfg = {
    level = 2, file = "/aero/logs/aero.log", echo = true, maxSize = 64 * 1024,
    ring = {}, ringSize = 200, subs = {}, dirMade = false,
}

local function logToFile(line)
    local path = logCfg.file
    if not path or type(fs) ~= "table" then return end
    pcall(function()
        if not logCfg.dirMade then
            local dir = fs.getDir(path)
            if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
            logCfg.dirMade = true
        end
        if fs.exists(path) and fs.getSize(path) > logCfg.maxSize then
            local old = path .. ".old"
            if fs.exists(old) then fs.delete(old) end
            fs.move(path, old)
        end
        local h = fs.open(path, fs.exists(path) and "a" or "w")
        if h then
            h.writeLine(line)
            h.close()
        end
    end)
end

local function emit(level, tag, fmt, ...)
    if LEVELS[level] < logCfg.level then return end
    local msg
    if type(fmt) == "string" and select("#", ...) > 0 then
        local ok, s = pcall(string.format, fmt, ...)
        msg = ok and s or (fmt .. " [format error]")
    else
        msg = tostring(fmt)
    end
    local ok, t = pcall(util.now)
    local line = string.format("%8.2f %-5s [%s] %s", ok and t or 0, level:upper(), tostring(tag), msg)
    local ring = logCfg.ring
    ring[#ring + 1] = line
    if #ring > logCfg.ringSize then table.remove(ring, 1) end
    if logCfg.echo then print(line) end
    logToFile(line)
    for _, fn in ipairs(logCfg.subs) do pcall(fn, line, level) end
end

--- Log a debug message. @param tag short source name @param fmt string.format pattern @param ... values
function log.debug(tag, fmt, ...) emit("debug", tag, fmt, ...) end
--- Log an info message. @param tag short source name @param fmt string.format pattern @param ... values
function log.info(tag, fmt, ...) emit("info", tag, fmt, ...) end
--- Log a warning. @param tag short source name @param fmt string.format pattern @param ... values
function log.warn(tag, fmt, ...) emit("warn", tag, fmt, ...) end
--- Log an error. @param tag short source name @param fmt string.format pattern @param ... values
function log.error(tag, fmt, ...) emit("error", tag, fmt, ...) end

--- Set the minimum level kept ("debug", "info", "warn", "error").
-- @param level level name
function log.setLevel(level)
    if not LEVELS[level] then error("aero_core: unknown log level " .. tostring(level), 2) end
    logCfg.level = LEVELS[level]
end

--- Set the log file (nil disables file output). Rotated to path..".old" above 64 KB.
-- @param path file path or nil
function log.setFile(path)
    logCfg.file = path
    logCfg.dirMade = false
end

--- Enable or disable printing log lines on the terminal.
-- @param on boolean
function log.setEcho(on) logCfg.echo = on and true or false end

--- Last n log lines (oldest first), from a ring buffer of 200.
-- @param n number of lines (default all)
-- @return array of strings
function log.history(n)
    local ring = logCfg.ring
    n = n or #ring
    local r = {}
    for i = math.max(1, #ring - n + 1), #ring do r[#r + 1] = ring[i] end
    return r
end

--- Subscribe to new log lines.
-- @param fn function(line, level)
-- @return function that unsubscribes
function log.onLine(fn)
    table.insert(logCfg.subs, fn)
    return function()
        for i, f in ipairs(logCfg.subs) do
            if f == fn then table.remove(logCfg.subs, i) return end
        end
    end
end

-- ===================================================================================
-- store
-- ===================================================================================
local store = {}
M.store = store
store.ROOT = "/aero/"

local function makeParent(path)
    local dir = fs.getDir(path)
    if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
end

local function fillDefaults(t, defaults)
    for k, v in pairs(defaults) do
        if t[k] == nil then t[k] = deepcopy(v) end
    end
    return t
end

--- Load a serialized table; missing keys are filled from defaults.
-- Returns a copy of defaults if the file is missing or corrupt (corruption is logged).
-- @param path file path
-- @param defaults table of defaults (may be nil)
-- @return table
function store.load(path, defaults)
    defaults = defaults or {}
    if not fs.exists(path) then return deepcopy(defaults) end
    local h = fs.open(path, "r")
    if not h then
        log.warn("store", "cannot open %s", path)
        return deepcopy(defaults)
    end
    local data = h.readAll()
    h.close()
    local t = data and textutils.unserialize(data)
    if type(t) ~= "table" then
        log.warn("store", "corrupt file %s, using defaults", path)
        return deepcopy(defaults)
    end
    return fillDefaults(t, defaults)
end

--- Save a table atomically (write path..".tmp" then move). Creates parent dirs.
-- @param path file path
-- @param tbl table to serialize (no functions)
-- @return true on success, false otherwise
function store.save(path, tbl)
    local ok, err = pcall(function()
        makeParent(path)
        local data = textutils.serialize(tbl)
        local tmp = path .. ".tmp"
        local h = fs.open(tmp, "w")
        if not h then error("cannot open " .. tmp) end
        h.write(data)
        h.close()
        if fs.exists(path) then fs.delete(path) end
        fs.move(tmp, path)
    end)
    if not ok then
        log.warn("store", "save %s failed: %s", path, tostring(err))
        return false
    end
    return true
end

--- List files of a directory, sorted. With ext, only files ending with it, and the
-- extension is removed from the returned names.
-- @param dir directory path
-- @param ext extension, with or without the dot (optional)
-- @return array of names (empty if the dir does not exist)
function store.list(dir, ext)
    local ok, names = pcall(fs.list, dir)
    local r = {}
    if not ok or type(names) ~= "table" then return r end
    local suffix = ext and ((ext:sub(1, 1) == "." and ext) or ("." .. ext))
    for _, n in ipairs(names) do
        if suffix then
            if #n > #suffix and n:sub(-#suffix) == suffix then
                r[#r + 1] = n:sub(1, #n - #suffix)
            end
        elseif n:sub(-4) ~= ".tmp" then
            r[#r + 1] = n
        end
    end
    table.sort(r)
    return r
end

--- Delete a file (no error if missing).
-- @param path file path
-- @return true if something was deleted
function store.delete(path)
    if fs.exists(path) then
        fs.delete(path)
        return true
    end
    return false
end

-- ===================================================================================
-- Telemetry
-- ===================================================================================
local Telemetry = {}
Telemetry.__index = Telemetry
M.Telemetry = Telemetry

local function resolvePeripheral(p, ptype)
    if type(p) == "table" then return p end
    if type(peripheral) ~= "table" then return nil end
    local w = peripheral.wrap(p)
    if not w and ptype and p == ptype then w = peripheral.find(ptype) end
    return w
end

local function emptyState()
    return {
        t = 0, dt = 0, ok = false,
        pos = vec.new(), alt = 0, vel = vec.new(), speed = 0, hspeed = 0, vspeed = 0,
        pitch = 0, yaw = 0, roll = 0, heading = 0, q = quat.new(),
        angvel = { pitch = 0, yaw = 0, roll = 0 },
        forward = { x = 0, y = 0, z = -1 }, up = { x = 0, y = 1, z = 0 }, right = { x = 1, y = 0, z = 0 },
        mass = 0, gravity = vec.new(), space = nil,
    }
end

--- Create a telemetry reader.
-- @param opts table: probe ("sputnik" default, peripheral name or wrapped table), position (fallback
-- fn() -> {x,y,z}|nil), signs ({pitch,yaw,roll}, default 1), axes ({forward,up,right} body vectors,
-- default forward {0,0,-1}, up {0,1,0}, right {1,0,0}), angvelFilter (0..1 weight of a new sample,
-- default 0.5).
-- @return Telemetry
function Telemetry.new(opts)
    local o = util.merge({ probe = "sputnik", position = nil, angvelFilter = 0.5 }, opts)
    local self = setmetatable({}, Telemetry)
    self.probeSpec = o.probe
    self.position = o.position
    self.filter = o.angvelFilter
    self.signs = util.merge({ pitch = 1, yaw = 1, roll = 1 }, o.signs)
    local ax = util.merge({ forward = { x = 0, y = 0, z = -1 }, up = { x = 0, y = 1, z = 0 },
        right = { x = 1, y = 0, z = 0 } }, o.axes)
    self.axes = { forward = vec.norm(ax.forward), up = vec.norm(ax.up), right = vec.norm(ax.right) }
    -- ASSUMPTION: the probe quaternion maps ship body -> world (like Sable/JOML poses); pitch/roll/yaw
    -- are the JOML YXZ angles of the configured ship frame (identical to physics.euler with default axes).
    -- Their in-game signs are unverified, hence the `signs` knobs.
    -- rotation mapping the canonical ship frame (right=X, up=Y, forward=-Z) to the body axes
    self.qAxes = quatFromColumns(self.axes.right, self.axes.up, vec.scale(self.axes.forward, -1))
    self.state = emptyState()
    self.lastT = nil
    self.lastQs = nil
    self.lastPos = nil
    self.probe = resolvePeripheral(o.probe, "sputnik")
    return self
end

local function callProbe(probe, method)
    if type(probe[method]) ~= "function" then return nil end
    local ok, r = pcall(probe[method])
    if ok and type(r) == "table" then return r end
    return nil
end

--- Read the probe once (one getGlobalPos + one getPhysics) and build a new state snapshot.
-- state.ok is false when the probe is missing or not on a ship; other fields then keep
-- their last known values.
-- @return state table (also stored in t.state)
function Telemetry:update()
    local now = util.now()
    local prev = self.state
    local s = {}
    for k, v in pairs(prev) do s[k] = v end
    s.t = now
    s.dt = self.lastT and (now - self.lastT) or 0
    self.lastT = now
    s.ok = false

    if not self.probe then self.probe = resolvePeripheral(self.probeSpec, "sputnik") end
    local gp, ph
    if self.probe then
        gp = callProbe(self.probe, "getGlobalPos")
        ph = callProbe(self.probe, "getPhysics")
        if not gp and not ph then self.probe = nil end -- detached: re-resolve next time
    end
    if (not gp or type(gp.x) ~= "number") and self.position then
        local ok, p = pcall(self.position)
        gp = ok and type(p) == "table" and p or nil
    end
    local havePos = gp and type(gp.x) == "number"
    if havePos then
        s.pos = { x = gp.x, y = gp.y, z = gp.z }
        s.alt = gp.y
    end
    if ph then s.space = ph.space end

    local q = ph and ph.quaternion
    if havePos and type(q) == "table" and type(q.w) == "number" then
        s.ok = true
        q = quat.norm({ w = q.w, x = q.x, y = q.y, z = q.z })
        s.q = q
        -- velocity
        local v = ph.velocity
        if type(v) == "table" and type(v.x) == "number" then
            s.vel = { x = v.x, y = v.y, z = v.z }
        elseif self.lastPos and s.dt > 0 then
            -- ASSUMPTION: fallback only; the contract says velocity is present on a ship.
            s.vel = vec.scale(vec.sub(s.pos, self.lastPos), 1 / s.dt)
        end
        s.speed = vec.len(s.vel)
        s.hspeed = sqrt(s.vel.x * s.vel.x + s.vel.z * s.vel.z)
        s.vspeed = s.vel.y
        -- attitude in the configured ship frame
        local qs = quat.mul(q, self.qAxes)
        local p, y, r = quat.toEuler(qs)
        s.pitch, s.yaw, s.roll = p * self.signs.pitch, y * self.signs.yaw, r * self.signs.roll
        s.forward = quat.rotate(q, self.axes.forward)
        s.up = quat.rotate(q, self.axes.up)
        s.right = quat.rotate(q, self.axes.right)
        if s.forward.x * s.forward.x + s.forward.z * s.forward.z > 1e-6 then
            s.heading = util.headingOf(s.forward)
        end
        -- angular velocity from quaternion deltas (body frame), low-pass filtered
        if self.lastQs and s.dt > 0 then
            local w = quat.angularVelocity(self.lastQs, qs, s.dt)
            local a = self.filter
            local av = prev.angvel
            s.angvel = {
                pitch = av.pitch + a * (w.x * self.signs.pitch - av.pitch),
                yaw = av.yaw + a * (w.y * self.signs.yaw - av.yaw),
                roll = av.roll + a * (w.z * self.signs.roll - av.roll),
            }
        end
        if s.dt > 0 or not self.lastQs then self.lastQs = qs end
        s.mass = ph.mass or 0
        s.gravity = { x = ph.gravityX or 0, y = ph.gravityY or 0, z = ph.gravityZ or 0 }
    else
        self.lastQs = nil
    end
    if havePos then self.lastPos = s.pos end
    self.state = s
    return s
end

--- Last state without reading the probe.
-- @return state table
function Telemetry:get()
    return self.state
end

-- ===================================================================================
-- Actuator
-- ===================================================================================
local Actuator = {}
Actuator.__index = Actuator
M.Actuator = Actuator

local KIND_DEFAULTS = {
    thruster = { min = 0, max = 1000 },
    redstone = { min = 0, max = 15 },
    balloon = { min = 0, max = 15 }, -- hot air burner / steam vent: analog redstone, output scales with strength
    rsc = { min = 0, max = 256 }, -- ASSUMPTION: Create RSC accepts -256..256 rpm
    custom = { min = 0, max = 1 },
}

--- Create an actuator.
-- @param opts table: kind ("thruster" | "redstone" | "balloon" | "rsc" | "custom"), name (peripheral name,
-- wrapped table, or redstone side; `side` is accepted as an alias), relay (redstone/balloon only: a
-- redstone relay peripheral whose setAnalogOutput(side, v) is used instead of the computer's own sides), min/max (device range: thruster N default 0..1000, redstone
-- 0..15, rsc max rpm 256, custom 0..1 scale), invert (default false), fn (custom: function(value)),
-- step (thruster: rounding step in N, default 50 = the mod's resolution).
-- @return Actuator
function Actuator.new(opts)
    local o = util.merge({ kind = "thruster", invert = false }, opts)
    local d = KIND_DEFAULTS[o.kind]
    if not d then error("aero_core: unknown actuator kind " .. tostring(o.kind), 2) end
    if o.kind == "custom" and type(o.fn) ~= "function" then
        error("aero_core: custom actuator needs fn", 2)
    end
    if o.kind ~= "custom" and o.name == nil and o.side == nil then
        error("aero_core: actuator needs a name", 2)
    end
    local self = setmetatable({}, Actuator)
    self.kind = o.kind
    self.name = o.name or o.side
    self.relay = o.relay -- redstone relay / integrator peripheral (name or table) for redstone/balloon
    self.min = o.min or d.min
    self.max = o.max or d.max
    self.invert = o.invert
    self.fn = o.fn
    self.step = o.step or (o.kind == "thruster" and 50 or nil)
    self.last = nil     -- last device value written
    self.u = 0          -- last normalised command
    if self.kind == "thruster" or self.kind == "rsc" then
        self.dev = resolvePeripheral(self.name)
        if not self.dev then log.warn("act", "peripheral %s not found (will retry)", tostring(self.name)) end
    end
    return self
end

--- Range of the normalised command for this actuator.
-- @return lo, hi (0,1 for thruster/redstone, -1,1 for rsc/custom)
function Actuator:range()
    if self.kind == "rsc" or self.kind == "custom" then return -1, 1 end
    return 0, 1
end

-- Device value for a normalised command.
function Actuator:_map(u)
    local lo, hi = self:range()
    u = util.clamp(u, lo, hi)
    if self.invert then
        if lo == 0 then u = 1 - u else u = -u end
    end
    if self.kind == "thruster" then
        if u <= 0 then return 0 end
        -- Cosmonautics stores thrust as N/50 (integer), so round to `step` N to skip writes that change nothing.
        local st = self.step or 1
        return floor((self.min + u * (self.max - self.min)) / st + 0.5) * st
    elseif self.kind == "redstone" or self.kind == "balloon" then
        return floor(self.min + u * (self.max - self.min) + 0.5)
    elseif self.kind == "rsc" then
        return floor(u * self.max + 0.5)
    end
    return u * self.max
end

--- True if set(u) would write to the device (value changed).
-- @param u normalised command
-- @return boolean
function Actuator:wouldChange(u)
    return self:_map(u) ~= self.last
end

--- Set a normalised command (0..1 thruster/redstone, -1..1 rsc/custom); skips unchanged writes.
-- @param u normalised command
-- @return true if a write happened
function Actuator:set(u)
    self.u = u
    local v = self:_map(u)
    if v == self.last then return false end
    local kind = self.kind
    if kind == "custom" then
        pcall(self.fn, v)
    elseif kind == "redstone" or kind == "balloon" then
        if self.relay ~= nil then
            -- CC:T redstone relay (or any peripheral with setAnalogOutput(side, value)), e.g. on a ship far from the burner
            local dev = resolvePeripheral(self.relay)
            if not dev then return false end
            pcall(dev.setAnalogOutput, self.name, v)
        else
            pcall(redstone.setAnalogOutput, self.name, v)
        end
    else
        if not self.dev then self.dev = resolvePeripheral(self.name) end
        local dev = self.dev
        if not dev then return false end
        if kind == "rsc" then
            pcall(dev.setTargetSpeed, v)
        else
            -- ASSUMPTION: an inactive thruster keeps its stored thrust; reactivation re-sends it only if changed.
            if v == 0 then
                pcall(dev.setActive, false)
                self.active = false
            else
                if self.thrust ~= v then pcall(dev.setThrust, v); self.thrust = v end
                if not self.active then pcall(dev.setActive, true); self.active = true end
            end
        end
    end
    self.last = v
    return true
end

--- Turn the actuator off (command 0).
function Actuator:off()
    self:set(0)
end

-- ===================================================================================
-- Mixer
-- ===================================================================================
local Mixer = {}
Mixer.__index = Mixer
M.Mixer = Mixer

local AXES = { "lift", "buoy", "pitch", "roll", "yaw", "forward", "strafe" }
-- lift = fast vertical thrust (thrusters), buoy = slow buoyancy (hot air burners / steam vents), both 0..1

--- Create a mixer.
-- @param opts table: actuators = { {act=Actuator (or Actuator opts), lift=, buoy=, pitch=, roll=, yaw=,
-- forward=, strafe=}, ... } (missing factors = 0). buoy = balloon burner channel.
-- @return Mixer
function Mixer.new(opts)
    local o = util.merge({ actuators = {} }, opts)
    local self = setmetatable({ entries = {} }, Mixer)
    for i, e in ipairs(o.actuators) do
        local act = e.act
        if type(act) ~= "table" then error("aero_core: mixer entry " .. i .. " has no act", 2) end
        if getmetatable(act) ~= Actuator then act = Actuator.new(act) end
        local entry = { act = act }
        for _, k in ipairs(AXES) do entry[k] = e[k] or 0 end
        self.entries[#self.entries + 1] = entry
    end
    self.outputs = {}
    return self
end

local function writeAll(fns)
    if #fns == 1 then fns[1]()
    elseif #fns > 1 then parallel.waitForAll(table.unpack(fns)) end
end

--- Mix a command and write all changed outputs in parallel.
-- @param cmd {lift=0..1, buoy=0..1, pitch, roll, yaw, forward, strafe = -1..1} (missing = 0)
-- @return array of normalised outputs, one per actuator
function Mixer:apply(cmd)
    local fns = {}
    for i, e in ipairs(self.entries) do
        local u = 0
        for _, k in ipairs(AXES) do u = u + e[k] * (cmd[k] or 0) end
        local lo, hi = e.act:range()
        u = util.clamp(u, lo, hi)
        self.outputs[i] = u
        if e.act:wouldChange(u) then
            local act = e.act
            fns[#fns + 1] = function() act:set(u) end
        else
            e.act.u = u
        end
    end
    writeAll(fns)
    return self.outputs
end

--- Turn every actuator off (in parallel).
function Mixer:allOff()
    local fns = {}
    for i, e in ipairs(self.entries) do
        self.outputs[i] = 0
        local act = e.act
        if act.last == nil or act:wouldChange(0) then fns[#fns + 1] = function() act:off() end end
    end
    writeAll(fns)
end

-- ===================================================================================
-- PID
-- ===================================================================================
local PID = {}
PID.__index = PID
M.PID = PID

--- Create a PID controller.
-- @param opts table: kp (1), ki (0), kd (0), min (-1), max (1), iLimit (max(|min|,|max|)),
-- deadband (0), dFilter (0.5, 0 = no filtering), dOnMeasurement (true), angular (false: wrap the
-- error with util.wrap180, for headings).
-- @return PID
function PID.new(opts)
    local o = util.merge({ kp = 1, ki = 0, kd = 0, min = -1, max = 1, deadband = 0, dFilter = 0.5,
        dOnMeasurement = true, angular = false }, opts)
    local self = setmetatable({}, PID)
    for k, v in pairs(o) do self[k] = v end
    self.iLimit = o.iLimit or math.max(abs(o.min), abs(o.max))
    self:reset()
    return self
end

--- Reset integral, derivative memory and output.
function PID:reset()
    self.integral = 0
    self.d = 0
    self.lastMeas = nil
    self.lastErr = nil
    self.out = 0
end

--- One PID step.
-- @param setpoint target value
-- @param measured measured value
-- @param dt seconds since last update (<= 0 returns the previous output)
-- @param measuredRate optional derivative of the measurement (used as D input when given)
-- @return output clamped to [min, max]
function PID:update(setpoint, measured, dt, measuredRate)
    if not dt or dt <= 0 then return self.out end
    local e = setpoint - measured
    if self.angular then e = util.wrap180(e) end
    e = util.deadband(e, self.deadband)
    local p = self.kp * e

    local dterm = 0
    if measuredRate ~= nil then
        self.d = -measuredRate
    else
        local raw
        if self.dOnMeasurement then
            if self.lastMeas ~= nil then
                local dm = measured - self.lastMeas
                if self.angular then dm = util.wrap180(dm) end
                raw = -dm / dt
            end
        elseif self.lastErr ~= nil then
            raw = (e - self.lastErr) / dt
        end
        if raw then self.d = self.dFilter * self.d + (1 - self.dFilter) * raw end
    end
    dterm = self.kd * self.d
    self.lastMeas, self.lastErr = measured, e

    -- conditional integration (anti-windup)
    if self.ki ~= 0 then
        local newI = util.clamp(self.integral + self.ki * e * dt, -self.iLimit, self.iLimit)
        local candidate = p + newI + dterm
        if (candidate <= self.max and candidate >= self.min)
            or (candidate > self.max and e < 0) or (candidate < self.min and e > 0) then
            self.integral = newI
        end
    end
    self.integral = util.clamp(self.integral, -self.iLimit, self.iLimit)
    self.out = util.clamp(p + self.integral + dterm, self.min, self.max)
    return self.out
end

-- ===================================================================================
-- AltitudeHold
-- ===================================================================================
local AltitudeHold = {}
AltitudeHold.__index = AltitudeHold
M.AltitudeHold = AltitudeHold

--- Create an altitude hold (cascade: altitude error -> target vspeed -> lift around a learned hover throttle).
-- @param opts table: pid (vspeed PID opts, default kp 0.1 ki 0.05 kd 0), altKp (0.5, vspeed per block of
-- error), vspeedMax (3 blocks/s), hoverGuess (0.5), learn (true), learnRate (0.2 /s).
-- @return AltitudeHold
function AltitudeHold.new(opts)
    local o = util.merge({ altKp = 0.5, vspeedMax = 3, hoverGuess = 0.5, learn = true, learnRate = 0.2 }, opts)
    local self = setmetatable({}, AltitudeHold)
    self.pid = PID.new(util.merge({ kp = 0.1, ki = 0.05, kd = 0, iLimit = 1 }, o.pid))
    self.altKp, self.vspeedMax = o.altKp, o.vspeedMax
    self.hover = o.hoverGuess
    self.learn, self.learnRate = o.learn, o.learnRate
    self.target = nil
    self.vsCmd = nil
    self.vsTarget = 0
    self.lift = 0
    return self
end

--- Set the target altitude (world Y). Leaves vertical-speed mode.
-- @param alt altitude or nil (nil = capture the current altitude at next update)
function AltitudeHold:setTarget(alt)
    self.target = alt
    self.vsCmd = nil
end

--- Hold a vertical speed instead of an altitude (nil or 0 returns to altitude hold at the current altitude).
-- @param vs blocks/s (positive = up) or nil
function AltitudeHold:setVSpeed(vs)
    if vs == 0 then vs = nil end
    self.vsCmd = vs
end

--- Compute the lift command.
-- @param state telemetry state
-- @param dt seconds
-- @return lift 0..1
function AltitudeHold:update(state, dt)
    if self.target == nil or self.vsCmd then self.target = state.alt end
    local vmax = self.vspeedMax
    local vsT
    if self.vsCmd then
        vsT = util.clamp(self.vsCmd, -vmax, vmax)
    else
        vsT = util.clamp(self.altKp * (self.target - state.alt), -vmax, vmax)
    end
    self.vsTarget = vsT
    self.pid.min, self.pid.max = -self.hover, 1 - self.hover
    local out = self.pid:update(vsT, state.vspeed, dt)
    local lift = util.clamp(self.hover + out, 0, 1)
    -- slowly move the integral into the hover estimate when stable
    if self.learn and not self.vsCmd and dt and dt > 0 and abs(state.vspeed) < 0.3
        and abs(self.target - state.alt) < 1 and lift > 0 and lift < 1 then
        local d = self.pid.integral * util.clamp(self.learnRate * dt, 0, 1)
        self.hover = util.clamp(self.hover + d, 0.02, 0.98)
        self.pid.integral = self.pid.integral - d
    end
    self.lift = lift
    return lift
end

-- ===================================================================================
-- HeadingHold
-- ===================================================================================
local HeadingHold = {}
HeadingHold.__index = HeadingHold
M.HeadingHold = HeadingHold

--- Create a heading hold. Output > 0 means "turn towards increasing heading" (clockwise seen from above).
-- @param opts table: pid (PID opts, default kp 0.02 ki 0.002 kd 0.01, angular forced true)
-- @return HeadingHold
function HeadingHold.new(opts)
    local o = util.merge({}, opts)
    local self = setmetatable({}, HeadingHold)
    local p = util.merge({ kp = 0.02, ki = 0.002, kd = 0.01, iLimit = 0.3 }, o.pid)
    p.angular = true
    self.pid = PID.new(p)
    self.target = nil
    return self
end

--- Set the target heading.
-- @param heading degrees 0..360, or nil to capture the current heading at next update
function HeadingHold:setTarget(heading)
    self.target = heading and util.wrap360(heading) or nil
end

--- Compute the yaw command.
-- @param state telemetry state
-- @param dt seconds
-- @return yaw command -1..1
function HeadingHold:update(state, dt)
    if self.target == nil then self.target = state.heading end
    return self.pid:update(self.target, state.heading, dt)
end

-- ===================================================================================
-- AttitudeHold
-- ===================================================================================
local AttitudeHold = {}
AttitudeHold.__index = AttitudeHold
M.AttitudeHold = AttitudeHold

--- Create a pitch/roll hold. D term uses state.angvel.
-- @param opts table: pitch = {PID opts}, roll = {PID opts} (default kp 0.03 ki 0.005 kd 0.01),
-- maxAngle (30 degrees, limits targets).
-- @return AttitudeHold
function AttitudeHold.new(opts)
    local o = util.merge({ maxAngle = 30 }, opts)
    local self = setmetatable({}, AttitudeHold)
    local def = { kp = 0.03, ki = 0.005, kd = 0.01, iLimit = 0.3 }
    self.pitchPid = PID.new(util.merge(def, o.pitch))
    self.rollPid = PID.new(util.merge(def, o.roll))
    self.maxAngle = o.maxAngle
    self.pitch, self.roll = 0, 0
    return self
end

--- Set target pitch and roll (degrees, clamped to +-maxAngle). nil keeps the current target.
-- @param pitch degrees @param roll degrees
function AttitudeHold:setTarget(pitch, roll)
    local m = self.maxAngle
    if pitch then self.pitch = util.clamp(pitch, -m, m) end
    if roll then self.roll = util.clamp(roll, -m, m) end
end

--- Reset both PIDs.
function AttitudeHold:reset()
    self.pitchPid:reset()
    self.rollPid:reset()
end

--- Compute pitch and roll commands.
-- @param state telemetry state
-- @param dt seconds
-- @return pitchCmd, rollCmd (-1..1)
function AttitudeHold:update(state, dt)
    local av = state.angvel or {}
    local pc = self.pitchPid:update(self.pitch, state.pitch, dt, av.pitch)
    local rc = self.rollPid:update(self.roll, state.roll, dt, av.roll)
    return pc, rc
end

-- ===================================================================================
-- Autopilot
-- ===================================================================================
local Autopilot = {}
Autopilot.__index = Autopilot
M.Autopilot = Autopilot

local MODES = { off = true, manual = true, stabilize = true, althold = true, hover = true, land = true }

local function zeroCmd() return { lift = 0, buoy = 0, pitch = 0, roll = 0, yaw = 0, forward = 0, strafe = 0 } end

--- Create an autopilot.
-- @param opts table: telemetry (Telemetry), mixer (Mixer), altitude/heading/attitude (opts of the holds),
-- drift (hover drift PID opts, default kp 0.3 ki 0.05 min -0.5 max 0.5), land ({speed=2, slow=0.5,
-- slowHeight=6, touchdownTime=1, ground=nil}), liftSource ("thrust" default | "balloon" | "both"),
-- balloon (balloon loop opts: altKp 0.15, vspeedMax 1.5, hoverGuess 0.5, learnRate 0.03, pid {kp 0.25,
-- ki 0.02}, trimRate 0.15 and thrustShare 0.1 for "both", start = initial burner level), signs ({pitch,roll,yaw,forward,strafe} = 1, applied
-- to the command before the mixer), manualDeadband (0.05), rate (20 Hz).
-- @return Autopilot
function Autopilot.new(opts)
    local o = util.merge({ rate = 20, manualDeadband = 0.05 }, opts)
    if type(o.telemetry) ~= "table" or type(o.mixer) ~= "table" then
        error("aero_core: Autopilot needs telemetry and mixer", 2)
    end
    local self = setmetatable({}, Autopilot)
    self.telemetry, self.mixer = o.telemetry, o.mixer
    self.rate = o.rate
    self.manualDeadband = o.manualDeadband
    self.alt = AltitudeHold.new(o.altitude)
    -- lift source: "thrust" (thrusters on the lift axis), "balloon" (burners on the buoy axis only),
    -- "both" (thrusters regulate, balloon slowly carries the average load)
    self.liftSource = o.liftSource or "thrust"
    if self.liftSource ~= "thrust" and self.liftSource ~= "balloon" and self.liftSource ~= "both" then
        error("aero_core: liftSource must be thrust, balloon or both", 2)
    end
    -- ASSUMPTION: hot air takes seconds to fill/empty the envelope, so the balloon loop is slow
    -- and gentle by default; tune in game.
    self.balloon = util.merge({ altKp = 0.15, vspeedMax = 1.5, hoverGuess = 0.5, learnRate = 0.03,
        trimRate = 0.15, thrustShare = 0.1, pid = { kp = 0.25, ki = 0.02, kd = 0, iLimit = 0.5 } }, o.balloon)
    self.balt = AltitudeHold.new(self.balloon)
    self.buoyLevel = self.balloon.start or 0
    self.hdg = HeadingHold.new(o.heading)
    self.att = AttitudeHold.new(o.attitude)
    local dr = util.merge({ kp = 0.3, ki = 0.05, kd = 0, min = -0.5, max = 0.5 }, o.drift)
    self.fwdPid, self.strafePid = PID.new(dr), PID.new(dr)
    self.land = util.merge({ speed = 2, slow = 0.5, slowHeight = 6, touchdownTime = 1, ground = nil }, o.land)
    self.signs = util.merge({ pitch = 1, roll = 1, yaw = 1, forward = 1, strafe = 1 }, o.signs)
    self.mode = "off"
    self.killed = false
    self.manual = zeroCmd()
    self.target = { vspeed = 0, forward = 0, strafe = 0 }
    self.override = {}
    self.hooks = {}
    self.cmd = zeroCmd()
    self.running = false
    return self
end

local function resetLand(self)
    self._landT, self._landSeen, self._tdT = 0, false, 0
end

--- Change the flight mode ("off", "manual", "stabilize", "althold", "hover", "land").
-- Refused (returns false) while killed, except "off".
-- @param mode mode name
-- @return true if the mode was set
function Autopilot:setMode(mode)
    if not MODES[mode] then error("aero_core: unknown mode " .. tostring(mode), 2) end
    if self.killed and mode ~= "off" then
        log.warn("ap", "killed, refusing mode %s (rearm first)", mode)
        return false
    end
    if mode == self.mode then return true end
    self.alt.pid:reset()
    self.balt.pid:reset()
    self.hdg.pid:reset()
    self.att:reset()
    self.fwdPid:reset()
    self.strafePid:reset()
    self.override = {}
    resetLand(self)
    if mode == "off" or mode == "manual" then
        self.alt:setTarget(nil)
        self.balt:setTarget(nil)
        self.hdg:setTarget(nil)
    end
    log.info("ap", "mode %s -> %s", self.mode, mode)
    self.mode = mode
    return true
end

--- Current mode name.
-- @return string
function Autopilot:getMode() return self.mode end

--- Change targets; only given fields change.
-- @param t {alt=, heading=, vspeed=, forward=, strafe=, pitch=, roll=, ground=}. vspeed ~= 0 climbs/descends
-- at that rate in althold/hover (0 holds the altitude reached). ground = ground altitude used by land
-- mode to slow down (false clears it).
function Autopilot:setTarget(t)
    if type(t) ~= "table" then error("aero_core: setTarget expects a table", 2) end
    if t.alt ~= nil then self.alt:setTarget(t.alt); self.balt:setTarget(t.alt) end
    if t.heading ~= nil then self.hdg:setTarget(t.heading) end
    if t.pitch ~= nil or t.roll ~= nil then self.att:setTarget(t.pitch, t.roll) end
    if t.vspeed ~= nil then self.target.vspeed = t.vspeed or 0 end
    if t.forward ~= nil then self.target.forward = t.forward end
    if t.strafe ~= nil then self.target.strafe = t.strafe end
    if t.ground ~= nil then self.land.ground = t.ground or nil end
end

--- Current targets (copy).
-- @return {alt, heading, vspeed, forward, strafe, pitch, roll, ground}
function Autopilot:getTarget()
    return { alt = self.alt.target, heading = self.hdg.target, vspeed = self.target.vspeed,
        forward = self.target.forward, strafe = self.target.strafe, pitch = self.att.pitch,
        roll = self.att.roll, ground = self.land.ground }
end

--- Set pilot inputs; only given axes change. In "manual" they pass through; in other modes an axis
-- pushed beyond manualDeadband overrides its hold, which takes over again on release.
-- @param cmd {lift=0..1, buoy=0..1, pitch, roll, yaw, forward, strafe = -1..1}
function Autopilot:setManual(cmd)
    for _, k in ipairs(AXES) do
        if cmd[k] ~= nil then self.manual[k] = cmd[k] end
    end
end

--- Cut all thrust, switch to "off" and latch until rearm().
-- @param reason text for the log
function Autopilot:kill(reason)
    self.mixer:allOff()
    self._offApplied = true
    if self.mode ~= "off" then self:setMode("off") end
    if not self.killed then log.warn("ap", "KILL: %s", tostring(reason or "?")) end
    self.killed = true
end

--- Release the kill latch (mode stays "off").
function Autopilot:rearm()
    if self.killed then log.info("ap", "rearmed") end
    self.killed = false
end

--- True while the kill latch is set. @return boolean
function Autopilot:isKilled() return self.killed end

--- Last telemetry state. @return state
function Autopilot:getState() return self.telemetry:get() end

--- Register a hook called after each step (several allowed).
-- @param fn function(state, cmd)
-- @return fn (for reference)
function Autopilot:onStep(fn)
    self.hooks[#self.hooks + 1] = fn
    return fn
end

-- manual override bookkeeping: returns true while the pilot pushes axis k
function Autopilot:_pushed(k)
    return abs(self.manual[k] or 0) > self.manualDeadband
end

function Autopilot:_auto(st, dt, cmd)
    local mode = self.mode
    local ov = self.override

    -- attitude (pitch / roll)
    local pc, rc = self.att:update(st, dt)
    if self:_pushed("pitch") then pc = self.manual.pitch; self.att.pitchPid:reset() end
    if self:_pushed("roll") then rc = self.manual.roll; self.att.rollPid:reset() end
    cmd.pitch, cmd.roll = pc, rc

    -- heading
    if self:_pushed("yaw") then
        cmd.yaw = self.manual.yaw
        self.hdg.pid:reset()
        ov.yaw = true
    else
        if ov.yaw then self.hdg:setTarget(st.heading); ov.yaw = false end
        cmd.yaw = self.hdg:update(st, dt)
    end

    -- vertical: `hold` is the thruster altitude loop, or the slow balloon loop when liftSource = "balloon"
    local src = self.liftSource
    local hold = (src == "balloon") and self.balt or self.alt
    if mode == "stabilize" then
        cmd.lift = self.manual.lift or 0
    elseif mode == "land" then
        local L = self.land
        -- ASSUMPTION: no ground sensor in V1; without `ground` the descent stays at land.speed and
        -- touchdown is detected only by the vertical speed stalling near 0.
        local vs = L.speed
        if L.ground then
            local h = st.alt - L.ground
            vs = L.slow + (L.speed - L.slow) * util.clamp(h / L.slowHeight, 0, 1)
        end
        hold:setVSpeed(-vs)
        cmd.lift = hold:update(st, dt)
        self._landT = self._landT + dt
        if st.vspeed < -0.25 then self._landSeen = true end
        if (self._landSeen or self._landT > 5) and abs(st.vspeed) < 0.2 then
            self._tdT = self._tdT + dt
        else
            self._tdT = 0
        end
        if self._tdT >= L.touchdownTime then
            log.info("ap", "touchdown at y=%.1f, thrust cut", st.alt)
            self.mixer:allOff()
            self._offApplied = true
            self:setMode("off")
            return
        end
    else -- althold / hover
        if self:_pushed("lift") then
            cmd.lift = self.manual.lift
            hold.pid:reset()
            ov.lift = true
        else
            if ov.lift then hold:setTarget(st.alt); ov.lift = false end
            local vs = self.target.vspeed or 0
            if vs ~= 0 then
                hold:setVSpeed(vs)
            elseif hold.vsCmd then
                hold:setTarget(st.alt)
            end
            cmd.lift = hold:update(st, dt)
        end
    end

    if src == "balloon" then
        -- the whole vertical demand goes to the burners
        cmd.buoy, cmd.lift = cmd.lift, 0
        if self:_pushed("buoy") then cmd.buoy = self.manual.buoy end
    elseif src == "both" then
        -- thrusters regulate fast; the balloon slowly takes over the average load so that the
        -- thrusters settle around `thrustShare` (they keep a margin to correct both ways)
        local B = self.balloon
        if self:_pushed("buoy") then
            self.buoyLevel = util.clamp(self.manual.buoy, 0, 1)
        elseif mode ~= "stabilize" then
            self.buoyLevel = util.clamp(self.buoyLevel + B.trimRate * (cmd.lift - B.thrustShare) * dt, 0, 1)
        end
        cmd.buoy = self.buoyLevel
    end

    -- horizontal
    local fwdT, strT = self.target.forward or 0, self.target.strafe or 0
    local useDrift = mode == "hover"
    if self:_pushed("forward") then cmd.forward = self.manual.forward; self.fwdPid:reset()
    elseif fwdT ~= 0 or not useDrift then cmd.forward = fwdT; self.fwdPid:reset()
    else
        local f = vec.norm(vec.horiz(st.forward))
        cmd.forward = self.fwdPid:update(0, vec.dot(st.vel, f), dt)
    end
    if self:_pushed("strafe") then cmd.strafe = self.manual.strafe; self.strafePid:reset()
    elseif strT ~= 0 or not useDrift then cmd.strafe = strT; self.strafePid:reset()
    else
        local r = vec.norm(vec.horiz(st.right))
        cmd.strafe = self.strafePid:update(0, vec.dot(st.vel, r), dt)
    end
end

--- One control tick: telemetry update, holds, mixer, hooks.
-- @return state, cmd (cmd before axis signs; cmd.out holds what was sent to the mixer)
function Autopilot:step()
    local st = self.telemetry:update()
    local dt = st.dt
    if not dt or dt <= 0 then dt = 1 / self.rate end
    if dt > 0.5 then dt = 0.5 end
    local cmd = zeroCmd()

    if not self.killed and self.mode ~= "off" then
        if self.mode == "manual" then
            for _, k in ipairs(AXES) do cmd[k] = self.manual[k] or 0 end
        elseif not st.ok then
            if self.liftSource == "balloon" then cmd.buoy = self.balt.hover
            else
                cmd.lift = self.alt.hover
                if self.liftSource == "both" then cmd.buoy = self.buoyLevel end
            end
            if not self._lostWarned then log.warn("ap", "telemetry lost, holding hover throttle") end
            self._lostWarned = true
        else
            self._lostWarned = false
            self:_auto(st, dt, cmd)
        end
    end

    if self.killed or self.mode == "off" then
        cmd = zeroCmd()
        if not self._offApplied then self.mixer:allOff(); self._offApplied = true end
        cmd.out = zeroCmd()
    else
        self._offApplied = false
        local out = { lift = util.clamp(cmd.lift, 0, 1), buoy = util.clamp(cmd.buoy or 0, 0, 1) }
        for _, k in ipairs(AXES) do
            if k ~= "lift" and k ~= "buoy" then out[k] = util.clamp(cmd[k] * self.signs[k], -1, 1) end
        end
        self.mixer:apply(out)
        cmd.out = out
    end
    self.cmd = cmd
    for _, fn in ipairs(self.hooks) do
        local ok, err = pcall(fn, st, cmd)
        if not ok then log.error("ap", "onStep hook: %s", tostring(err)) end
    end
    return st, cmd
end

--- Loop forever: step() then sleep(1/rate). Cooperates with parallel / coroutines. Ends after stop().
function Autopilot:run()
    self.running = true
    while self.running do
        local ok, err = pcall(self.step, self)
        if not ok then log.error("ap", "step failed: %s", tostring(err)) end
        sleep(1 / self.rate)
    end
end

--- Make run() return after the current step.
function Autopilot:stop()
    self.running = false
end

return M
