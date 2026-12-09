--- aero_nav: waypoints, routes stored in files, navigator, return home, docking,
-- GPS position source and emergency cut-off for Create Aeronautics airships.
-- Depends on aero_core (vector maths, utils, persistence, logging, PID, autopilot).
-- @module aero_nav
local core = require("aero_core")

local vec, util, store, log = core.vec, core.util, core.store, core.log

local M = {}
M.VERSION = "1.0.0"

--- Directory where routes are stored (one file per route).
M.ROUTE_DIR = "/aero/routes/"
--- Extension of route files.
M.ROUTE_EXT = ".route"
--- File holding the home waypoint.
M.HOME_FILE = "/aero/home.dat"
--- File holding the emergency latch.
M.EMERGENCY_FILE = "/aero/emergency.dat"

local TAG = "nav"

local function isNum(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- ---------------------------------------------------------------------------
-- Waypoint
-- ---------------------------------------------------------------------------

local Waypoint = {}
Waypoint.__index = Waypoint
M.Waypoint = Waypoint

--- Check that a plain table describes a valid waypoint.
-- @param t table with name, x, y, z and optional radius, speed, heading, dock
-- @return true, or false and an error message
function Waypoint.validate(t)
    if type(t) ~= "table" then return false, "waypoint is not a table" end
    if not (isNum(t.x) and isNum(t.y) and isNum(t.z)) then
        return false, "waypoint '" .. tostring(t.name) .. "' needs numeric x, y, z"
    end
    if t.name ~= nil and type(t.name) ~= "string" then return false, "waypoint name must be a string" end
    if t.radius ~= nil and not (isNum(t.radius) and t.radius > 0) then return false, "radius must be > 0" end
    if t.speed ~= nil and not (isNum(t.speed) and t.speed > 0) then return false, "speed must be > 0" end
    if t.heading ~= nil and not isNum(t.heading) then return false, "heading must be a number" end
    if t.dock ~= nil and type(t.dock) ~= "boolean" then return false, "dock must be true or false" end
    return true
end

--- Create a waypoint.
-- @param opts {name="wp", x, y, z, radius=3, speed=nil (blocks/s, nil = cruise speed),
--   heading=nil (degrees, final orientation), dock=false (land at this point)}
-- @return Waypoint
function Waypoint.new(opts)
    opts = opts or {}
    local ok, err = Waypoint.validate(opts)
    if not ok then error("aero_nav: " .. err, 2) end
    local self = setmetatable({}, Waypoint)
    self.name = opts.name or "wp"
    self.x, self.y, self.z = opts.x, opts.y, opts.z
    self.radius = opts.radius or 3
    self.speed = opts.speed
    self.heading = opts.heading and util.wrap360(opts.heading) or nil
    self.dock = opts.dock == true
    return self
end

--- Create a waypoint at the ship's current position and heading.
-- @param state telemetry snapshot (needs state.pos, uses state.heading if present)
-- @param name optional waypoint name (default "here")
-- @param opts optional extra fields (radius, speed, dock, ...)
-- @return Waypoint
function Waypoint.here(state, name, opts)
    if type(state) ~= "table" or type(state.pos) ~= "table" then
        error("aero_nav: Waypoint.here needs a telemetry state with pos", 2)
    end
    local o = util.merge(opts or {}, {
        name = name or "here",
        x = util.round(state.pos.x, 1), y = util.round(state.pos.y, 1), z = util.round(state.pos.z, 1),
    })
    if o.heading == nil and isNum(state.heading) then o.heading = util.round(state.heading, 1) end
    return Waypoint.new(o)
end

--- Position of the waypoint as a vector.
-- @return {x,y,z}
function Waypoint:pos()
    return vec.new(self.x, self.y, self.z)
end

--- Plain table copy (what is written to disk).
-- @return table
function Waypoint:toTable()
    return { name = self.name, x = self.x, y = self.y, z = self.z, radius = self.radius,
             speed = self.speed, heading = self.heading, dock = self.dock }
end

local function toWaypoint(wp)
    if getmetatable(wp) == Waypoint then return wp end
    return Waypoint.new(wp)
end

-- ---------------------------------------------------------------------------
-- Route
-- ---------------------------------------------------------------------------

local Route = {}
Route.__index = Route
M.Route = Route

local function checkName(name, level)
    if type(name) ~= "string" or name == "" or not name:match("^[%w_%-]+$") then
        error("aero_nav: invalid route name '" .. tostring(name) .. "' (use letters, digits, _ and -)", level + 1)
    end
end

local function routePath(name)
    return M.ROUTE_DIR .. name .. M.ROUTE_EXT
end

--- Create a route (ordered list of waypoints).
-- @param opts {name="route", waypoints={Waypoint or plain tables}, loop=false}
-- @return Route
function Route.new(opts)
    opts = opts or {}
    local self = setmetatable({}, Route)
    self.name = opts.name or "route"
    checkName(self.name, 2)
    self.loop = opts.loop == true
    self.waypoints = {}
    for i, wp in ipairs(opts.waypoints or {}) do
        local ok, err = Waypoint.validate(wp)
        if not ok then error("aero_nav: waypoint #" .. i .. ": " .. err, 2) end
        self.waypoints[i] = toWaypoint(wp)
    end
    return self
end

--- Append a waypoint at the end of the route.
-- @param wp Waypoint or plain table
-- @return the route (chainable)
function Route:add(wp)
    self.waypoints[#self.waypoints + 1] = toWaypoint(wp)
    return self
end

--- Insert a waypoint at a position (1..count+1).
-- @param index position
-- @param wp Waypoint or plain table
-- @return the route
function Route:insert(index, wp)
    if not isNum(index) or index < 1 or index > #self.waypoints + 1 then
        error("aero_nav: insert index out of range", 2)
    end
    table.insert(self.waypoints, index, toWaypoint(wp))
    return self
end

--- Remove the waypoint at a position.
-- @param index position
-- @return the removed Waypoint or nil
function Route:remove(index)
    if not isNum(index) or index < 1 or index > #self.waypoints then return nil end
    return table.remove(self.waypoints, index)
end

--- Get the waypoint at a position.
-- @param index position
-- @return Waypoint or nil
function Route:get(index)
    return self.waypoints[index]
end

--- Number of waypoints.
-- @return integer
function Route:count()
    return #self.waypoints
end

--- Plain table copy (what is written to disk).
-- @return table
function Route:toTable()
    local t = { version = 1, name = self.name, loop = self.loop, waypoints = {} }
    for i, wp in ipairs(self.waypoints) do t.waypoints[i] = wp:toTable() end
    return t
end

--- Save the route to /aero/routes/<name>.route (human-readable, editable with `edit`).
-- @return true on success, false otherwise
function Route:save()
    checkName(self.name, 2)
    local ok = store.save(routePath(self.name), self:toTable())
    if ok then
        log.info(TAG, "route '%s' saved (%d waypoints)", self.name, #self.waypoints)
    else
        log.error(TAG, "could not save route '%s'", self.name)
    end
    return ok
end

--- Build a route from a plain table, validating every field.
-- @param t table as produced by Route:toTable()
-- @param name fallback name
-- @return Route, or nil and an error message
function Route.fromTable(t, name)
    if type(t) ~= "table" then return nil, "not a table" end
    if type(t.waypoints) ~= "table" then return nil, "missing waypoints list" end
    if t.loop ~= nil and type(t.loop) ~= "boolean" then return nil, "loop must be true or false" end
    for i, wp in ipairs(t.waypoints) do
        local ok, err = Waypoint.validate(wp)
        if not ok then return nil, "waypoint #" .. i .. ": " .. err end
    end
    local okNew, route = pcall(Route.new, { name = name or t.name, loop = t.loop, waypoints = t.waypoints })
    if not okNew then return nil, tostring(route) end
    return route
end

--- Load and validate a route from /aero/routes/<name>.route.
-- @param name route name
-- @return Route, or nil and an error message (also logged as a warning)
function Route.load(name)
    checkName(name, 2)
    local t = store.load(routePath(name), {})
    if t == nil or t.waypoints == nil then
        log.warn(TAG, "route '%s' not found", name)
        return nil, "route not found: " .. name
    end
    local route, err = Route.fromTable(t, name)
    if not route then
        log.warn(TAG, "route '%s' invalid: %s", name, err)
        return nil, "invalid route " .. name .. ": " .. err
    end
    return route
end

--- List saved route names (sorted).
-- @return array of names
function Route.list()
    local names = store.list(M.ROUTE_DIR, M.ROUTE_EXT) or {}
    local out = {}
    for _, n in ipairs(names) do
        -- ASSUMPTION: core.store.list may return names with or without the extension.
        local base = n:gsub("%" .. M.ROUTE_EXT .. "$", "")
        out[#out + 1] = base
    end
    table.sort(out)
    return out
end

--- Delete a saved route.
-- @param name route name
-- @return true
function Route.delete(name)
    checkName(name, 2)
    store.delete(routePath(name))
    log.info(TAG, "route '%s' deleted", name)
    return true
end

-- ---------------------------------------------------------------------------
-- Home
-- ---------------------------------------------------------------------------

--- Set (and persist) the home waypoint. Pass nil to clear it.
-- @param wp Waypoint, plain table or nil
-- @return true on success
function M.setHome(wp)
    if wp == nil then
        store.delete(M.HOME_FILE)
        return true
    end
    local w = toWaypoint(wp)
    if w.name == "wp" then w.name = "home" end
    return store.save(M.HOME_FILE, w:toTable())
end

--- Get the persisted home waypoint.
-- @return Waypoint or nil if none is set (or the file is invalid)
function M.getHome()
    local t = store.load(M.HOME_FILE, {})
    if t == nil or t.x == nil then return nil end
    local ok, err = Waypoint.validate(t)
    if not ok then
        log.warn(TAG, "home file invalid: %s", err)
        return nil
    end
    return Waypoint.new(t)
end

-- ---------------------------------------------------------------------------
-- GPS source
-- ---------------------------------------------------------------------------

--- Build a position source based on the CC `gps` API, for core.Telemetry's `position` option.
-- @param opts {timeout=0.5}
-- @return function() -> {x,y,z} or nil
function M.gpsSource(opts)
    opts = util.merge({ timeout = 0.5 }, opts or {})
    return function()
        if type(gps) ~= "table" or type(gps.locate) ~= "function" then return nil end
        local x, y, z = gps.locate(opts.timeout)
        if x == nil then return nil end
        return vec.new(x, y, z)
    end
end

-- ---------------------------------------------------------------------------
-- Navigator
-- ---------------------------------------------------------------------------

local Navigator = {}
Navigator.__index = Navigator
M.Navigator = Navigator

local NAV_DEFAULTS = {
    autopilot = nil,
    cruiseAlt = nil,        -- nil = fly at waypoint altitude
    cruiseSpeed = 8,        -- blocks/s
    minSpeed = 1,           -- floor of the slowdown ramp, blocks/s
    slowDist = 25,          -- start slowing down at this horizontal distance
    approachDist = 30,      -- descend from cruise altitude to waypoint altitude inside this distance
    climbTol = 8,           -- do not move forward while more than this below the target altitude
    altTol = 4,             -- vertical tolerance for arrival
    turnLimit = 60,         -- no forward command while heading error is larger (degrees)
    dockDist = 20,          -- final docking approach distance
    dockSpeed = 1.5,        -- blocks/s during docking approach
    alignTol = 8,           -- heading tolerance before landing on a dock (degrees)
    cruiseMode = "althold", -- autopilot mode while travelling
    speedPid = nil,         -- options for core.PID (forward command from hspeed error)
    obstacle = nil,         -- fn(state) -> true to hold position
}

--- Create a navigator driving a core.Autopilot.
-- @param opts {autopilot (required), cruiseAlt=nil, cruiseSpeed=8, minSpeed=1, slowDist=25,
--   approachDist=30, climbTol=8, altTol=4, turnLimit=60, dockDist=20, dockSpeed=1.5, alignTol=8,
--   cruiseMode="althold", speedPid={kp,ki,kd,...}, obstacle=fn(state)->bool}
-- @return Navigator
function Navigator.new(opts)
    local o = util.merge(NAV_DEFAULTS, opts or {})
    if o.autopilot == nil then error("aero_nav: Navigator needs an autopilot", 2) end
    local self = setmetatable({}, Navigator)
    self.opts = o
    self.ap = o.autopilot
    self.pid = core.PID.new(util.merge({ kp = 0.15, ki = 0.05, kd = 0.02, min = -1, max = 1 }, o.speedPid or {}))
    self.route = nil
    self.index = 0
    self.active = false
    self.phase = "idle"
    self.distance = nil
    self.eta = nil
    self._mode = nil
    self._lastT = nil
    return self
end

function Navigator:_setMode(mode)
    if self._mode ~= mode then
        self._mode = mode
        self.ap:setMode(mode)
    end
end

function Navigator:_start(route, startIndex)
    if route:count() == 0 then
        log.warn(TAG, "route '%s' is empty", route.name)
        return false
    end
    self.route = route
    self.index = util.clamp(startIndex or 1, 1, route:count())
    self.active = true
    self.phase = "start"
    self._mode = nil
    self.pid:reset()
    self:_setMode(self.opts.cruiseMode)
    local wp = route:get(self.index)
    log.info(TAG, "heading to '%s' (%d/%d)", wp.name, self.index, route:count())
    return true
end

--- Fly to a single waypoint.
-- @param wp Waypoint or plain table
-- @return true if started
function Navigator:goTo(wp)
    local w = toWaypoint(wp)
    return self:_start(Route.new({ name = "goto", waypoints = { w } }), 1)
end

--- Follow a route.
-- @param route Route (or route name to load from disk)
-- @param startIndex optional first waypoint index (default 1)
-- @return true if started
function Navigator:follow(route, startIndex)
    if type(route) == "string" then
        local r, err = Route.load(route)
        if not r then
            log.error(TAG, "cannot follow: %s", err)
            return false
        end
        route = r
    end
    return self:_start(route, startIndex)
end

--- Fly to the persisted home waypoint (docks there if home.dock is true).
-- @return true if started, false if no home is set
function Navigator:returnHome()
    local home = M.getHome()
    if not home then
        log.warn(TAG, "no home set")
        return false
    end
    return self:goTo(home)
end

--- Stop navigating and hover where the ship is.
function Navigator:stop()
    if self.active then log.info(TAG, "navigation stopped") end
    self.active = false
    self.phase = "idle"
    self.ap:setTarget({ forward = 0 })
    self:_setMode("hover")
end

function Navigator:_finish(wp)
    self.active = false
    self.phase = "done"
    local t = { forward = 0, alt = wp.y }
    if wp.heading then t.heading = wp.heading end
    self.ap:setTarget(t)
    self:_setMode("hover")
    log.info(TAG, "route '%s' finished at '%s'", self.route.name, wp.name)
end

function Navigator:_advance(state)
    local wp = self.route:get(self.index)
    log.info(TAG, "reached '%s'", wp.name)
    if self.index < self.route:count() then
        self.index = self.index + 1
    elseif self.route.loop then
        self.index = 1
    else
        self:_finish(wp)
        return
    end
    self.pid:reset()
    local nxt = self.route:get(self.index)
    log.info(TAG, "heading to '%s' (%d/%d)", nxt.name, self.index, self.route:count())
end

--- One navigation step: computes heading, altitude and forward targets for the autopilot.
-- Usually called automatically after attach().
-- @param state telemetry snapshot (default ap:getState())
-- @return status table (see status())
function Navigator:update(state)
    state = state or self.ap:getState()
    if not self.active then return self:status() end
    if self.ap:isKilled() then
        self.phase = "killed"
        return self:status()
    end
    if type(state) ~= "table" or not state.ok or type(state.pos) ~= "table" then
        self.phase = "no_telemetry"
        return self:status()
    end
    local o = self.opts
    local now = state.t or util.now()
    local dt = state.dt
    if not isNum(dt) or dt <= 0 then
        dt = self._lastT and (now - self._lastT) or 0.05
        if dt <= 0 then dt = 0.05 end
    end
    self._lastT = now

    -- Obstacle hook. No obstacle sensor is assumed in V1: the user supplies opts.obstacle.
    if o.obstacle and o.obstacle(state) then
        if self.phase ~= "obstacle" then
            log.warn(TAG, "obstacle detected, holding position")
        end
        self.phase = "obstacle"
        self.ap:setTarget({ forward = 0 })
        self:_setMode("hover")
        return self:status()
    elseif self.phase == "obstacle" then
        log.info(TAG, "obstacle cleared, resuming")
        self.pid:reset()
    end

    local wp = self.route:get(self.index)
    local target = wp:pos()
    local dist = vec.hdist(state.pos, target)
    local hspeed = state.hspeed or 0
    self.distance = dist
    self.eta = (hspeed > 0.2) and dist / hspeed or nil

    -- Docking: final alignment then landing.
    if wp.dock and dist <= wp.radius then
        self.ap:setTarget({ forward = 0, alt = wp.y, heading = wp.heading })
        self:_setMode("hover")
        local aligned = wp.heading == nil or not isNum(state.heading)
            or math.abs(util.wrap180(state.heading - wp.heading)) <= o.alignTol
        if aligned then
            self.phase = "landing"
            self.active = false
            self._mode = "land"
            self.ap:setMode("land")
            log.info(TAG, "docking at '%s': landing", wp.name)
        else
            self.phase = "dock_align"
        end
        return self:status()
    end

    -- Arrival on a normal waypoint.
    local alt = state.alt or state.pos.y
    if not wp.dock and dist <= wp.radius and math.abs(alt - wp.y) <= math.max(o.altTol, wp.radius) then
        self:_advance(state)
        return self:status()
    end

    -- Altitude: cruise at max(cruiseAlt, wp.y), descend to wp.y inside approachDist.
    local cruise = o.cruiseAlt and math.max(o.cruiseAlt, wp.y) or wp.y
    local targetAlt = (dist > o.approachDist) and cruise or wp.y

    -- Heading: horizontal bearing to the target.
    local bearing = util.headingOf(vec.horiz(vec.sub(target, state.pos)))
    self.bearing = bearing

    -- Speed: slow down near target, slower still on a docking approach.
    local vmax = wp.speed or o.cruiseSpeed
    local desired = util.clamp(dist / o.slowDist, 0, 1) * vmax
    desired = math.max(desired, math.min(o.minSpeed, vmax))
    local phase = "cruise"
    if wp.dock and dist <= o.dockDist then
        desired = math.min(desired, o.dockSpeed)
        phase = "dock_approach"
    elseif dist <= o.approachDist then
        phase = "approach"
    end

    local forward
    local headErr = isNum(state.heading) and math.abs(util.wrap180(bearing - state.heading)) or 0
    if alt < targetAlt - o.climbTol then
        phase = "climb"
        forward = 0
    elseif headErr > o.turnLimit then
        phase = "turn"
        forward = 0
    else
        forward = self.pid:update(desired, hspeed, dt)
        -- Reduce forward command while still turning.
        forward = forward * math.cos(math.rad(headErr))
    end

    self.phase = phase
    self.ap:setTarget({ heading = bearing, alt = targetAlt, forward = forward })
    self:_setMode(o.cruiseMode)
    return self:status()
end

--- Register update() on the autopilot step hook (ap:onStep).
-- @return the navigator
function Navigator:attach()
    self.ap:onStep(function(state) self:update(state) end)
    return self
end

--- Current navigation status.
-- @return {active, target (name), index, count, distance, eta (s or nil), phase}
function Navigator:status()
    local wp = self.route and self.route:get(self.index)
    return {
        active = self.active,
        target = wp and wp.name or nil,
        index = self.index,
        count = self.route and self.route:count() or 0,
        distance = self.distance,
        eta = self.eta,
        phase = self.phase,
    }
end

-- ---------------------------------------------------------------------------
-- Emergency cut-off
-- ---------------------------------------------------------------------------

local Emergency = {}
Emergency.__index = Emergency
M.Emergency = Emergency

local EM_DEFAULTS = {
    autopilot = nil,
    redstone = nil,     -- side to watch for a rising redstone signal
    key = nil,          -- key code (e.g. keys.delete; avoid backspace, used by tools.TextInput) handled by handleEvent/run
    maxTilt = 45,       -- degrees (max of |pitch|, |roll|), nil = disabled
    minAlt = nil,       -- trips when alt drops below while flying, nil = disabled
    maxSpeed = nil,     -- blocks/s, nil = disabled
    lostTimeout = 3,    -- seconds of telemetry not ok, nil = disabled
    file = nil,         -- latch file (default nav.EMERGENCY_FILE)
}

--- Create the emergency cut-off. If a latch is stored on disk, the autopilot is killed at once.
-- @param opts {autopilot (required), redstone=side|nil, key=keycode|nil, maxTilt=45, minAlt=nil,
--   maxSpeed=nil, lostTimeout=3, file="/aero/emergency.dat"}
-- @return Emergency
function Emergency.new(opts)
    local o = util.merge(EM_DEFAULTS, opts or {})
    if o.autopilot == nil then error("aero_nav: Emergency needs an autopilot", 2) end
    local self = setmetatable({}, Emergency)
    self.opts = o
    self.ap = o.autopilot
    self.file = o.file or M.EMERGENCY_FILE
    self._rsPrev = nil
    self._lostSince = nil
    self._flying = false
    local latch = store.load(self.file, { tripped = false })
    self.tripped = latch and latch.tripped == true
    self.reason = latch and latch.reason or nil
    if self.tripped then
        log.error(TAG, "emergency latch active (%s): autopilot stays cut until reset()", tostring(self.reason))
        self.ap:kill("emergency latch: " .. tostring(self.reason))
    end
    return self
end

--- Trip the cut-off: kills the autopilot, logs an error and persists the latch.
-- @param reason text
-- @return true
function Emergency:trigger(reason)
    reason = tostring(reason or "manual")
    if not self.tripped then
        self.tripped = true
        self.reason = reason
        store.save(self.file, { tripped = true, reason = reason, time = util.now() })
        log.error(TAG, "EMERGENCY CUT-OFF: %s", reason)
    end
    self.ap:kill(reason)
    return true
end

--- Clear the latch (file included) and re-arm the autopilot.
function Emergency:reset()
    self.tripped = false
    self.reason = nil
    self._lostSince = nil
    self._flying = false
    store.delete(self.file)
    self.ap:rearm()
    log.info(TAG, "emergency reset, autopilot re-armed")
end

--- Is the cut-off tripped?
-- @return boolean, reason
function Emergency:isTripped()
    return self.tripped, self.reason
end

function Emergency:_pollRedstone()
    local side = self.opts.redstone
    if not side or type(redstone) ~= "table" then return false end
    local on = redstone.getInput(side) == true
    local rising = on and self._rsPrev == false
    self._rsPrev = on
    if rising then
        self:trigger("redstone signal on " .. side)
        return true
    end
    return false
end

--- Check a telemetry state against every trigger (tilt, altitude, speed, lost telemetry,
-- redstone). Usually called automatically after attach().
-- @param state telemetry snapshot (default ap:getState())
-- @return true if tripped
function Emergency:check(state)
    if self.tripped then
        if not self.ap:isKilled() then self.ap:kill("emergency latch: " .. tostring(self.reason)) end
        return true
    end
    if self:_pollRedstone() then return true end
    local o = self.opts
    state = state or self.ap:getState()
    local now = (type(state) == "table" and state.t) or util.now()

    if type(state) ~= "table" or not state.ok then
        if o.lostTimeout then
            self._lostSince = self._lostSince or now
            if now - self._lostSince > o.lostTimeout then
                return self:trigger(string.format("telemetry lost for %.1f s", now - self._lostSince))
            end
        end
        return false
    end
    self._lostSince = nil

    if o.maxTilt then
        local tilt = math.max(math.abs(state.pitch or 0), math.abs(state.roll or 0))
        if tilt > o.maxTilt then
            return self:trigger(string.format("tilt %.1f > %.1f deg", tilt, o.maxTilt))
        end
    end
    if o.maxSpeed and isNum(state.speed) and state.speed > o.maxSpeed then
        return self:trigger(string.format("speed %.1f > %.1f", state.speed, o.maxSpeed))
    end
    if o.minAlt then
        local alt = state.alt or (state.pos and state.pos.y)
        if isNum(alt) then
            -- "Flying" = the ship has been above minAlt since the last arm/reset.
            if alt >= o.minAlt then
                self._flying = true
            elseif self._flying then
                return self:trigger(string.format("altitude %.1f < %.1f", alt, o.minAlt))
            end
        end
    end
    return false
end

--- Handle a CC event (key press or redstone change).
-- @param ev event name, followed by the event parameters
-- @return true if tripped by this event
function Emergency:handleEvent(ev, p1)
    if self.tripped then return false end
    if ev == "key" and self.opts.key ~= nil and p1 == self.opts.key then
        self:trigger("emergency key")
        return true
    elseif ev == "redstone" then
        return self:_pollRedstone()
    end
    return false
end

--- Register check() on the autopilot step hook (ap:onStep).
-- @return the emergency object
function Emergency:attach()
    self.ap:onStep(function(state) self:check(state) end)
    return self
end

--- Event loop watching redstone and the emergency key. Never returns; run it in
-- parallel.waitForAny / tools.Tasks next to the autopilot loop.
function Emergency:run()
    if self.opts.redstone and type(redstone) == "table" then
        self._rsPrev = redstone.getInput(self.opts.redstone) == true
    end
    while true do
        local ev, p1 = os.pullEvent()
        self:handleEvent(ev, p1)
    end
end

return M
