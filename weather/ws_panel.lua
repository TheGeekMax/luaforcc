-- ws_panel.lua - Weather Shifter : panel pocket (admin ou user)
-- Mode admin si pass2 est present dans .ws_pass (lance ws_setup),
-- sinon mode user : pas de mot de passe, pas de jauges, pas d'interrupteurs.

local ws = dofile(fs.combine(fs.getDir(shell.getRunningProgram()), "wslib.lua"))
local cfg, ui = ws.cfg, ws.ui

local pass = ws.loadPass()
local admin = pass.pass2 ~= nil

ws.openModem()

local native = term.current()
local W, H = term.getSize()
local win = window.create(native, 1, 1, W, H, false)

local masterId
local data, recvAt
local msg, msgCol, msgAt
local buttons = {}
local dirty = true

local function setMsg(text, col)
  msg, msgCol, msgAt = text, col or colors.lightGray, os.clock()
  dirty = true
end

local function liveState()
  if not data then return nil end
  local st = {}
  for k, v in pairs(data.state or {}) do st[k] = v end
  st.cooldown = math.max(0, (st.cooldown or 0) - (os.clock() - recvAt))
  return st
end

local function send(t, extra)
  local m = extra or {}
  m.type = t
  if admin then m.pass = pass.pass2 end
  if not masterId then setMsg("Master introuvable", colors.red) return end
  rednet.send(masterId, m, ws.PROTO.CMD)
  setMsg("Envoye...", colors.lightGray)
end

---------------------------------------------------------------------------
-- DESSIN
---------------------------------------------------------------------------
local function drawActions(t, st, layout)
  for i, a in ipairs(ws.ACTIONS) do
    local r = layout[i]
    local b = { x = r[1], y = r[2], w = r[3], h = r[4], label = a.label,
                color = a.color, fg = a.fg, kind = "action", action = a }
    local enabled = st ~= nil and (ws.canRun(a, data.items or {}, st, admin))
    ui.button(t, b, enabled)
    buttons[#buttons + 1] = b
  end
end

local function drawAdmin(t, st)
  -- Jauges
  local all = {}
  for _, it in ipairs(ws.TABLETS) do all[#all + 1] = it end
  for _, it in ipairs(ws.AUGMENTS) do all[#all + 1] = it end
  local bw = W - 13
  for i, it in ipairs(all) do
    local y = 2 + i
    local q = (data.items or {})[it.id] or 0
    ui.text(t, 2, y, it.short, colors.lightGray, colors.black)
    ui.gauge(t, 9, y, bw, q, colors.black)
    local qs = tostring(q)
    ui.text(t, W - #qs, y, qs, ui.qtyColor(q), colors.black)
  end

  -- Etat
  local lbl, fg, bg = ui.weatherInfo(st)
  local x = ui.pill(t, 2, 9, lbl, fg, bg) + 1
  lbl, fg, bg = ui.timeInfo(st)
  ui.pill(t, x, 9, lbl, fg, bg)
  ui.text(t, W - 1, 9, "\7", st.admin and colors.lime or colors.red, colors.black)
  if st.busy then
    ui.text(t, 2, 10, "Rituel en cours...", colors.cyan, colors.black)
  elseif st.cooldown > 0 then
    ui.text(t, 2, 10, "Recharge publique " .. ws.fmtTime(st.cooldown), colors.orange, colors.black)
  else
    ui.text(t, 2, 10, "Recharge publique prete", colors.lime, colors.black)
  end

  -- Actions
  local half = math.floor((W - 3) / 2)
  drawActions(t, st, {
    { 2, 12, half, 1 }, { 3 + half, 12, half, 1 },
    { 2, 13, half, 1 }, { 3 + half, 13, half, 1 },
    { 2, 14, 2 * half + 1, 1 },
  })

  -- Interrupteurs
  for i, sw in ipairs(ws.SWITCHES) do
    local y = 15 + i
    local on = st[sw.key] == true
    ui.text(t, 2, y, sw.label, colors.white, colors.black)
    local b = { x = W - 5, y = y, w = 5, h = 1, label = on and "ON" or "OFF",
                color = on and colors.green or colors.red, fg = colors.white,
                kind = "switch", sw = sw, value = on }
    ui.button(t, b, true)
    buttons[#buttons + 1] = b
  end
end

local function drawUser(t, st)
  local lbl, fg, bg = ui.weatherInfo(st)
  ui.text(t, 2, 3, "Meteo", colors.lightGray, colors.black)
  ui.pill(t, 11, 3, lbl, fg, bg)
  lbl, fg, bg = ui.timeInfo(st)
  ui.text(t, 2, 4, "Moment", colors.lightGray, colors.black)
  ui.pill(t, 11, 4, lbl, fg, bg)
  ui.text(t, 2, 5, "Rituel", colors.lightGray, colors.black)
  ui.text(t, 11, 5, st.busy and "en cours..." or "pret",
          st.busy and colors.orange or colors.lime, colors.black)
  ui.text(t, 2, 6, "Recharge", colors.lightGray, colors.black)
  ui.text(t, 11, 6, st.cooldown > 0 and ws.fmtTime(st.cooldown) or "prete",
          st.cooldown > 0 and colors.orange or colors.lime, colors.black)

  local half = math.floor((W - 3) / 2)
  drawActions(t, st, {
    { 2, 8, half, 3 },  { 3 + half, 8, half, 3 },
    { 2, 12, half, 3 }, { 3 + half, 12, half, 3 },
    { 2, 16, 2 * half + 1, 3 },
  })
end

local function draw()
  dirty = false
  buttons = {}
  local t = win
  t.setVisible(false)
  t.setBackgroundColor(colors.black)
  t.clear()

  ui.fill(t, 1, 1, W, 1, colors.gray)
  ui.text(t, 2, 1, "\4 WEATHER", colors.cyan, colors.gray)
  local tag = admin and " ADMIN " or " METEO "
  ui.text(t, W - #tag + 1, 1, tag, colors.black, admin and colors.cyan or colors.lightGray)

  local st = liveState()
  if not st then
    local s = masterId and "Attente des donnees..." or "Recherche du master..."
    ui.text(t, math.max(1, math.floor((W - #s) / 2) + 1), math.floor(H / 2), s, colors.lightGray, colors.black)
  elseif admin then
    drawAdmin(t, st)
  else
    drawUser(t, st)
  end

  if msg then
    ui.text(t, 2, H, msg:sub(1, W - 2), msgCol, colors.black)
  else
    ui.text(t, 2, H, "[1-5] action  [Q] quitter", colors.gray, colors.black)
  end
  t.setVisible(true)
end

---------------------------------------------------------------------------
-- BOUCLES
---------------------------------------------------------------------------
local function netLoop()
  while true do
    if not masterId then
      masterId = rednet.lookup(ws.PROTO.CMD, cfg.HOST_MASTER)
      if masterId then send("ASK_DATAS"); msg = nil end
      dirty = true
    end
    local id, m, proto = rednet.receive(nil, 5)
    if id and type(m) == "table" and id == masterId then
      if proto == ws.PROTO.PUB and m.type == "SEND_ALL_DATA" then
        data, recvAt = m, os.clock()
        dirty = true
      elseif proto == ws.PROTO.CMD and m.type == "ACK" then
        setMsg(tostring(m.msg), m.ok and colors.lime or colors.red)
      end
    end
  end
end

local function onPress(b)
  if b.kind == "action" then
    local ok, why = ws.canRun(b.action, data and data.items or {}, liveState(), admin)
    if ok then send(b.action.cmd) else setMsg(why or "Indisponible", colors.red) end
  elseif b.kind == "switch" then
    send(b.sw.cmd, { auto = not b.value })
  end
end

local function uiLoop()
  local tm = os.startTimer(1)
  while true do
    if dirty then draw() end
    local e, p1, p2, p3 = os.pullEvent()
    if e == "timer" and p1 == tm then
      tm = os.startTimer(1)
      if msg and os.clock() - msgAt > 5 then msg = nil end
      dirty = true
    elseif e == "rednet_message" then
      dirty = true
    elseif e == "char" then
      if p1 == "q" then return end
      for _, a in ipairs(ws.ACTIONS) do
        if a.key == p1 then onPress({ kind = "action", action = a }) end
      end
    elseif e == "mouse_click" then
      local b = ui.hit(buttons, p2, p3)
      if b then onPress(b) end
    end
  end
end

ui.applyPalette(native)
pcall(parallel.waitForAny, netLoop, uiLoop)
ui.resetPalette(native)
native.setBackgroundColor(colors.black)
native.setTextColor(colors.white)
native.clear()
native.setCursorPos(1, 1)
