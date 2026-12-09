--- aero_tools: monitor/terminal UI widgets and a dynamic coroutine task manager.
-- Part of the aero library (ComputerCraft: Tweaked, Create Aeronautics + Cosmonautics).
-- Does NOT hard-depend on aero_core: the logger is fetched lazily, falling back to print.
-- @module aero_tools

local M = {}
M.VERSION = "1.0.0"

local unpack = table.unpack or unpack

-- ---------------------------------------------------------------------------
-- Small local helpers (tools does not depend on core, see CONVENTIONS.md)
-- ---------------------------------------------------------------------------

local function merge(defaults, opts)
    local r = {}
    for k, v in pairs(defaults) do r[k] = v end
    for k, v in pairs(opts or {}) do r[k] = v end
    return r
end

local function clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi end return v end

local logger -- nil = not looked up yet, false = no core available
local function getLogger()
    if logger == nil then
        local ok, core = pcall(require, "aero_core")
        if ok and type(core) == "table" and type(core.log) == "table" then
            logger = core.log
        else
            logger = false
        end
    end
    return logger
end

local function log(level, fmt, ...)
    local l = getLogger()
    if l and type(l[level]) == "function" then
        local ok = pcall(l[level], "tools", fmt, ...)
        if ok then return end
    end
    local ok, msg = pcall(string.format, fmt, ...)
    print("[tools] " .. level .. ": " .. (ok and msg or tostring(fmt)))
end

-- Packs varargs with their count (Lua 5.2 has table.pack, keep a fallback).
local function pack(...) return { n = select("#", ...), ... } end

-- ---------------------------------------------------------------------------
-- Drawing helpers
-- ---------------------------------------------------------------------------

local function put(t, x, y, s, fg, bg)
    t.setCursorPos(x, y)
    if bg then t.setBackgroundColor(bg) end
    if fg then t.setTextColor(fg) end
    t.write(s)
end

local function fit(s, w)
    s = tostring(s)
    if #s > w then return s:sub(1, w) end
    return s .. string.rep(" ", w - #s)
end

--- Resolves a widget field that may be a value or a function, without ever raising.
-- On error, logs once per distinct message and returns nil, "ERR".
local function resolve(widget, field)
    local v = widget[field]
    if type(v) ~= "function" then return v end
    local ok, res = pcall(v)
    if ok then
        widget._err = nil
        return res
    end
    if widget._err ~= tostring(res) then
        widget._err = tostring(res)
        log("warn", "widget %s.%s error: %s", widget.kind or "?", field, tostring(res))
    end
    return nil, "ERR"
end

local function formatNumber(v, decimals)
    if type(v) == "number" then
        return string.format("%." .. tostring(decimals) .. "f", v)
    elseif v == nil then
        return "--"
    end
    return tostring(v)
end

-- ---------------------------------------------------------------------------
-- Widgets
-- Each widget is a table with: kind, x, y, draw(self, t, screen), and optionally
-- hit(self, x, y) -> bool, touch(self, screen, x, y), char/key/paste handlers.
-- ---------------------------------------------------------------------------

local Widget = {}
Widget.__index = Widget

function Widget:hit(x, y)
    local w, h = self.w or 1, self.h or 1
    return x >= self.x and x < self.x + w and y >= self.y and y < self.y + h
end

local function newWidget(kind, defaults, opts)
    if opts ~= nil and type(opts) ~= "table" then
        error("aero_tools: " .. kind .. " expects a table", 3)
    end
    local o = merge(defaults, opts)
    o.kind = kind
    return o
end

-- Label ----------------------------------------------------------------------

local Label = setmetatable({}, { __index = Widget })
Label.__index = Label

function Label:draw(t, screen)
    local text, err = resolve(self, "text")
    if err then
        put(t, self.x, self.y, "ERR", colors.red, screen.bg)
    else
        put(t, self.x, self.y, tostring(text == nil and "" or text), self.color or screen.fg, screen.bg)
    end
end

function Label:hit() return false end

--- Creates a read-only text label.
-- @param opts table: x (1), y (1), text (string or function returning a string), color (screen fg)
-- @return widget to pass to Screen:add
function M.Label(opts)
    return setmetatable(newWidget("Label", { x = 1, y = 1, text = "" }, opts), Label)
end

-- Value ----------------------------------------------------------------------

local Value = setmetatable({}, { __index = Widget })
Value.__index = Value

function Value:draw(t, screen)
    local x = self.x
    if self.label and self.label ~= "" then
        local lbl = tostring(self.label) .. ": "
        put(t, x, self.y, lbl, colors.lightGray, screen.bg)
        x = x + #lbl
    end
    local v, err = resolve(self, "get")
    if err then
        put(t, x, self.y, "ERR", colors.red, screen.bg)
        return
    end
    local color = self.color or screen.fg
    if self.warn then
        local ok, bad = pcall(self.warn, v)
        if not ok then
            log("warn", "widget Value.warn error: %s", tostring(bad))
        elseif bad then
            color = colors.red
        end
    end
    local s = formatNumber(v, self.decimals)
    if self.unit and self.unit ~= "" and v ~= nil then s = s .. " " .. tostring(self.unit) end
    put(t, x, self.y, s, color, screen.bg)
end

function Value:hit() return false end

--- Creates a read-only "label: value unit" display.
-- @param opts table: x, y, label (string), get (function returning the value), unit (string),
-- decimals (1), color (screen fg), warn (function(v) -> true to draw the value in red)
-- @return widget
function M.Value(opts)
    return setmetatable(newWidget("Value", { x = 1, y = 1, label = "", decimals = 1, unit = "" }, opts), Value)
end

-- Bar ------------------------------------------------------------------------

local Bar = setmetatable({}, { __index = Widget })
Bar.__index = Bar

function Bar:draw(t, screen)
    local x = self.x
    if self.label and self.label ~= "" then
        local lbl = tostring(self.label) .. " "
        put(t, x, self.y, lbl, colors.lightGray, screen.bg)
        x = x + #lbl
    end
    local v, err = resolve(self, "get")
    if err or type(v) ~= "number" then
        put(t, x, self.y, err and "ERR" or "--", colors.red, screen.bg)
        return
    end
    local span = self.max - self.min
    local frac = 0
    if span ~= 0 then frac = clamp((v - self.min) / span, 0, 1) end
    local filled = math.floor(frac * self.w + 0.5)
    if filled > 0 then put(t, x, self.y, string.rep(" ", filled), screen.fg, self.color or colors.green) end
    if filled < self.w then put(t, x + filled, self.y, string.rep(" ", self.w - filled), screen.fg, colors.gray) end
    t.setBackgroundColor(screen.bg)
end

function Bar:hit() return false end

--- Creates a horizontal gauge bar.
-- @param opts table: x, y, w (bar width in cells, 10), get (function returning a number),
-- min (0), max (1), color (fill colour, green), label (optional text drawn before the bar)
-- @return widget
function M.Bar(opts)
    return setmetatable(newWidget("Bar", { x = 1, y = 1, w = 10, min = 0, max = 1, label = "" }, opts), Bar)
end

-- Button ---------------------------------------------------------------------

local Button = setmetatable({}, { __index = Widget })
Button.__index = Button

function Button:draw(t, screen)
    local text, err = resolve(self, "text")
    text = err and "ERR" or tostring(text or "")
    local pressed = self._pressedUntil and os.clock() < self._pressedUntil
    local bg = pressed and colors.white or (self.bg or colors.blue)
    local fg = pressed and colors.black or (self.color or colors.white)
    local w = self.w or (#text + 2)
    local h = self.h or 1
    local mid = self.y + math.floor((h - 1) / 2)
    for row = self.y, self.y + h - 1 do
        local line = string.rep(" ", w)
        if row == mid then
            local s = text:sub(1, w)
            local pad = math.floor((w - #s) / 2)
            line = string.rep(" ", pad) .. s .. string.rep(" ", w - pad - #s)
        end
        put(t, self.x, row, line, fg, bg)
    end
    t.setBackgroundColor(screen.bg)
end

function Button:hit(x, y)
    local w = self.w
    if not w then
        local text = resolve(self, "text")
        w = #tostring(text or "") + 2
    end
    local h = self.h or 1
    return x >= self.x and x < self.x + w and y >= self.y and y < self.y + h
end

function Button:touch(screen)
    self._pressedUntil = os.clock() + 0.3
    screen._needsRefresh = true
    if self.onClick then
        local ok, err = pcall(self.onClick, self)
        if not ok then log("error", "button '%s' onClick error: %s", tostring(self.text), tostring(err)) end
    end
    return true
end

--- Creates a clickable button (monitor touch or terminal mouse click). Briefly highlights on press.
-- @param opts table: x, y, w (text length + 2), h (1), text (string or function),
-- onClick (function(button)), color (text colour, white), bg (background, blue)
-- @return widget
function M.Button(opts)
    return setmetatable(newWidget("Button", { x = 1, y = 1, text = "OK" }, opts), Button)
end

-- TextInput ------------------------------------------------------------------

local TextInput = setmetatable({}, { __index = Widget })
TextInput.__index = TextInput

function TextInput:fieldX()
    if self.label and self.label ~= "" then return self.x + #tostring(self.label) + 1 end
    return self.x
end

function TextInput:draw(t, screen)
    if self.label and self.label ~= "" then
        put(t, self.x, self.y, tostring(self.label), colors.lightGray, screen.bg)
    end
    local focused = screen.focus == self
    local shown = self.text
    if focused then shown = shown .. "_" end
    if #shown > self.w then shown = shown:sub(#shown - self.w + 1) end -- keep the end visible
    local fg = self._invalid and colors.red or colors.white
    put(t, self:fieldX(), self.y, fit(shown, self.w), fg, focused and colors.gray or colors.black)
    t.setBackgroundColor(screen.bg)
end

function TextInput:hit(x, y)
    return y == self.y and x >= self.x and x < self:fieldX() + self.w
end

function TextInput:touch(screen)
    screen.focus = self
    return true
end

-- Returns true if `c` may be appended to the current text.
function TextInput:accepts(c)
    if not self.numeric then return true end
    if c:match("%d") then return true end
    if c == "-" then return #self.text == 0 end
    if c == "." then return not self.text:find(".", 1, true) end
    return false
end

function TextInput:char(screen, c)
    if self:accepts(c) then
        self.text = self.text .. c
        self._invalid = false
        return true
    end
    return false
end

function TextInput:paste(screen, s)
    local changed = false
    for i = 1, #s do
        if self:char(screen, s:sub(i, i)) then changed = true end
    end
    return changed
end

function TextInput:key(screen, k)
    if k == keys.backspace then
        self.text = self.text:sub(1, -2)
        self._invalid = false
        return true
    elseif k == keys.enter or k == keys.numPadEnter then
        local value = self.text
        if self.numeric then
            value = tonumber(self.text)
            if value == nil then
                self._invalid = true
                return true
            end
        end
        self._invalid = false
        screen.focus = nil
        if self.onSubmit then
            local ok, err = pcall(self.onSubmit, value, self)
            if not ok then log("error", "text input onSubmit error: %s", tostring(err)) end
        end
        return true
    end
    return false
end

--- Creates a one-line text input. Touch/click it to focus, then type on the computer keyboard;
-- Enter submits, Backspace deletes. With numeric = true only a number can be typed and submitted.
-- @param opts table: x, y, w (field width, 10), label (text drawn before the field), value
-- (initial text), numeric (false), onSubmit (function(textOrNumber, input))
-- @return widget (current text in widget.text)
function M.TextInput(opts)
    local o = newWidget("TextInput", { x = 1, y = 1, w = 10, label = "", numeric = false }, opts)
    o.text = o.value ~= nil and tostring(o.value) or ""
    return setmetatable(o, TextInput)
end

-- ---------------------------------------------------------------------------
-- Screen
-- ---------------------------------------------------------------------------

local Screen = {}
Screen.__index = Screen
M.Screen = Screen

--- Creates a screen bound to a monitor or to the terminal.
-- Drawing goes to an invisible window buffer that is shown in one go (no flicker).
-- @param opts table: monitor (peripheral name, wrapped monitor, or nil for the terminal),
-- scale (text scale for monitors, 0.5), bg (colors.black), fg (colors.white), title (optional,
-- drawn centred on line 1)
-- @return Screen
function Screen.new(opts)
    opts = opts or {}
    if type(opts) ~= "table" then error("aero_tools: Screen.new expects a table", 2) end
    local self = setmetatable({}, Screen)
    self.scale = opts.scale or 0.5
    self.bg = opts.bg or colors.black
    self.fg = opts.fg or colors.white
    self.title = opts.title
    self.widgets = {}
    self.focus = nil
    local mon = opts.monitor
    if type(mon) == "string" then
        self.side = mon
        mon = peripheral.wrap(mon)
        if not mon then error("aero_tools: no monitor named '" .. self.side .. "'", 2) end
    elseif type(mon) == "table" then
        if peripheral and peripheral.getName then
            local ok, name = pcall(peripheral.getName, mon)
            if ok then self.side = name end
        end
    elseif mon ~= nil then
        error("aero_tools: monitor must be a name, a peripheral or nil", 2)
    end
    self.isMonitor = mon ~= nil
    self.target = mon or term.current()
    if self.isMonitor and self.target.setTextScale then self.target.setTextScale(self.scale) end
    self:_makeWindow()
    return self
end

function Screen:_makeWindow()
    self.w, self.h = self.target.getSize()
    -- ASSUMPTION: window.create(parent, x, y, w, h, false) + setVisible(true/false) as in CC:T.
    if type(window) == "table" and window.create then
        self.win = window.create(self.target, 1, 1, self.w, self.h, false)
    else
        self.win = nil
    end
end

--- Adds a widget to the screen.
-- @param widget a widget created by tools.Label/Value/Bar/Button/TextInput
-- @return the same widget
function Screen:add(widget)
    if type(widget) ~= "table" or type(widget.draw) ~= "function" then
        error("aero_tools: Screen:add expects a widget", 2)
    end
    self.widgets[#self.widgets + 1] = widget
    return widget
end

--- Removes a widget from the screen (no error if absent).
-- @param widget the widget to remove
function Screen:remove(widget)
    for i = #self.widgets, 1, -1 do
        if self.widgets[i] == widget then table.remove(self.widgets, i) end
    end
    if self.focus == widget then self.focus = nil end
end

--- Redraws the whole screen. A widget that errors shows "ERR" instead of crashing.
function Screen:draw()
    local t = self.win or self.target
    if self.win then self.win.setVisible(false) end
    t.setBackgroundColor(self.bg)
    t.setTextColor(self.fg)
    t.clear()
    if self.title then
        local s = tostring(self.title):sub(1, self.w)
        local pad = math.floor((self.w - #s) / 2)
        put(t, 1, 1, string.rep(" ", pad) .. s .. string.rep(" ", self.w - pad - #s), colors.black, colors.lightGray)
        t.setBackgroundColor(self.bg)
    end
    local now = os.clock()
    local pending = false
    for _, w in ipairs(self.widgets) do
        local ok, err = pcall(w.draw, w, t, self)
        if not ok then
            if w._drawErr ~= tostring(err) then
                w._drawErr = tostring(err)
                log("warn", "widget %s draw error: %s", tostring(w.kind), tostring(err))
            end
            pcall(put, t, w.x or 1, w.y or 1, "ERR", colors.red, self.bg)
        end
        if w._pressedUntil and now < w._pressedUntil then pending = true end
    end
    self._needsRefresh = pending
    if self.win then self.win.setVisible(true) end
end

local function findWidget(self, x, y)
    for i = #self.widgets, 1, -1 do
        local w = self.widgets[i]
        if w.touch then
            local ok, hit = pcall(w.hit, w, x, y)
            if ok and hit then return w end
        end
    end
    return nil
end

local function touchAt(self, x, y)
    local w = findWidget(self, x, y)
    local hadFocus = self.focus
    if w then
        if self.focus and self.focus ~= w then self.focus = nil end
        w:touch(self, x, y)
        return true
    end
    self.focus = nil
    return hadFocus ~= nil
end

--- Handles one event. Returns true if the screen needs a redraw.
-- Understood: monitor_touch (matching side), mouse_click (terminal screens), char/key/paste
-- (sent to the focused TextInput), monitor_resize / term_resize.
-- @param ev event name, followed by the event parameters
-- @return boolean redraw needed
function Screen:handleEvent(ev, ...)
    local a, b, c = ...
    if ev == "monitor_touch" then
        if not self.isMonitor then return false end
        if self.side and a ~= self.side then return false end
        return touchAt(self, b, c)
    elseif ev == "mouse_click" then
        if self.isMonitor then return false end
        return touchAt(self, b, c)
    elseif ev == "char" or ev == "key" or ev == "paste" then
        local f = self.focus
        if f and f[ev] then return f[ev](f, self, a) and true or false end
        return false
    elseif ev == "monitor_resize" then
        if not self.isMonitor or (self.side and a ~= self.side) then return false end
        self:_makeWindow()
        return true
    elseif ev == "term_resize" then
        if self.isMonitor then return false end
        self:_makeWindow()
        return true
    end
    return false
end

--- Runs the screen loop: redraws every `refresh` seconds and handles input events.
-- Uses os.pullEvent, so it can run inside parallel.* or a tools.Tasks task; a terminate
-- event ends it with the usual "Terminated" error. Returns after Screen:stop().
-- @param refresh redraw period in seconds (0.2)
function Screen:run(refresh)
    refresh = refresh or 0.2
    self._running = true
    self:draw()
    local timer = os.startTimer(refresh)
    while self._running do
        local ev = pack(os.pullEvent())
        if ev[1] == "timer" and ev[2] == timer then
            self:draw()
            timer = os.startTimer(refresh)
        elseif self:handleEvent(unpack(ev, 1, ev.n)) then
            self:draw()
        end
    end
end

--- Makes Screen:run return after the current event.
function Screen:stop()
    self._running = false
end

-- ---------------------------------------------------------------------------
-- Tasks: dynamic coroutine scheduler
-- ---------------------------------------------------------------------------

local Tasks = {}
Tasks.__index = Tasks
M.Tasks = Tasks

--- Creates an empty task manager (a dynamic version of the parallel API).
-- @return Tasks
function Tasks.new()
    return setmetatable({ tasks = {}, order = {}, errorHandlers = {}, counter = 0 }, Tasks)
end

--- Registers a handler called when a task raises an error.
-- @param fn function(name, err)
function Tasks:onError(fn)
    if type(fn) ~= "function" then error("aero_tools: onError expects a function", 2) end
    self.errorHandlers[#self.errorHandlers + 1] = fn
end

--- Starts a new task. It begins running at the next scheduler step (or when run() starts).
-- Can be called from inside a running task.
-- @param name unique task name (nil = auto "taskN")
-- @param fn function to run as a coroutine
-- @param ... arguments passed to fn
-- @return the task name
function Tasks:spawn(name, fn, ...)
    if type(fn) ~= "function" then error("aero_tools: spawn expects a function", 2) end
    if name == nil then
        self.counter = self.counter + 1
        name = "task" .. self.counter
    end
    name = tostring(name)
    local old = self.tasks[name]
    if old and (old.status == "running" or old.status == "new") then
        error("aero_tools: task '" .. name .. "' already exists", 2)
    end
    self.tasks[name] = { name = name, co = coroutine.create(fn), args = pack(...), status = "new" }
    self.order[#self.order + 1] = name
    return name
end

--- Starts a task that calls fn() immediately and then again `interval` seconds after each call
-- returns (using os.startTimer). An error in fn ends this task like any other task error.
-- @param name unique task name (nil = auto)
-- @param interval period in seconds (> 0)
-- @param fn function to repeat
-- @return the task name
function Tasks:every(name, interval, fn)
    if type(interval) ~= "number" or interval <= 0 then
        error("aero_tools: every expects a positive interval", 2)
    end
    if type(fn) ~= "function" then error("aero_tools: every expects a function", 2) end
    return self:spawn(name, function()
        while true do
            fn()
            local id = os.startTimer(interval)
            repeat
                local _, tid = os.pullEvent("timer")
            until tid == id
        end
    end)
end

--- Kills a task. A task killing itself stops at its next yield.
-- @param name task name
-- @return true if the task was alive
function Tasks:kill(name)
    local t = self.tasks[name]
    if t and (t.status == "running" or t.status == "new") then
        t.status = "killed"
        return true
    end
    return false
end

--- Lists all known tasks and their status.
-- Status: "new" (not started yet), "running", "done" (returned), "dead" (error),
-- "killed", "terminated" (ended by a terminate event).
-- @return table {name = status}
function Tasks:list()
    local r = {}
    for name, t in pairs(self.tasks) do r[name] = t.status end
    return r
end

--- Makes run() return after the current event (tasks are kept and run() can be called again).
function Tasks:stop()
    self.stopped = true
end

local function isAlive(t) return t.status == "running" or t.status == "new" end

-- Resumes one task and records the result.
function Tasks:_resume(t, ...)
    local prev = self.current
    self.current = t.name
    local res = pack(coroutine.resume(t.co, ...))
    self.current = prev
    if not res[1] then
        local err = res[2]
        if type(err) == "string" and err:match("Terminated$") then
            t.status = "terminated"
        else
            t.status = "dead"
            log("error", "task '%s' died: %s", t.name, tostring(err))
            for _, h in ipairs(self.errorHandlers) do
                local ok, herr = pcall(h, t.name, err)
                if not ok then log("error", "onError handler failed: %s", tostring(herr)) end
            end
        end
    elseif coroutine.status(t.co) == "dead" then
        if t.status ~= "killed" then t.status = "done" end
    else
        t.filter = res[2]
    end
end

-- Starts every task with status "new" (repeats in case they spawn more).
function Tasks:_startNew()
    local again = true
    while again and not self.stopped do
        again = false
        local snapshot = { unpack(self.order) }
        for _, name in ipairs(snapshot) do
            local t = self.tasks[name]
            if t and t.status == "new" then
                t.status = "running"
                again = true
                self:_resume(t, unpack(t.args, 1, t.args.n))
                if self.stopped then break end
            end
        end
    end
end

-- Removes finished tasks from the resume order and returns the number of live ones.
function Tasks:_prune()
    local keep, seen = {}, {}
    for _, name in ipairs(self.order) do
        local t = self.tasks[name]
        if t and isAlive(t) and not seen[name] then
            keep[#keep + 1] = name
            seen[name] = true
        end
    end
    self.order = keep
    return #keep
end

--- Runs all tasks until none is left alive or stop() is called. Events are pulled with
-- os.pullEventRaw and forwarded to each task whose filter matches; "terminate" goes to all
-- tasks (those using os.pullEvent end with status "terminated").
-- @return "empty" (no task left), "stopped" (stop() called) or "terminated" (a terminate
-- event ended the last tasks), so the caller can still cut engines afterwards.
function Tasks:run()
    if self.running then error("aero_tools: Tasks:run is already running", 2) end
    self.running = true
    self.stopped = false
    local reason
    local ok, err = pcall(function()
        while true do
            self:_startNew()
            if self.stopped then reason = "stopped" return end
            if self:_prune() == 0 then reason = reason or "empty" return end
            reason = nil
            local ev = pack(os.pullEventRaw())
            local snapshot = { unpack(self.order) }
            for _, name in ipairs(snapshot) do
                local t = self.tasks[name]
                if t and t.status == "running"
                    and (t.filter == nil or t.filter == ev[1] or ev[1] == "terminate") then
                    self:_resume(t, unpack(ev, 1, ev.n))
                end
                if self.stopped then break end
            end
            if ev[1] == "terminate" then reason = "terminated" end
        end
    end)
    self.running = false
    if not ok then error(err, 0) end
    return reason
end

return M
