-- ws_master.lua - Weather Shifter : PC master
-- Seul a piloter la redstone. Recoit les stocks des turtles, surveille
-- meteo / nuit / admin, gere les automatismes et les commandes des panels.

local ws = dofile(fs.combine(fs.getDir(shell.getRunningProgram()), "wslib.lua"))
local cfg, ui = ws.cfg, ws.ui

-- Cotes redstone du master (cf. doc)
local SIDE_MAGE   = "left"  -- -> turtle magicien  (PLACE_TABLET, niveau 1-3)
local SIDE_DROP   = "top"   -- -> turtle dropper   (DROP_AUGMENT, niveau 1-2)
local SIDE_RITUAL = "back"  -- -> impulsion d'activation du rituel

---------------------------------------------------------------------------
-- INIT
---------------------------------------------------------------------------
local pass = ws.loadPass()
if not (pass.pass1 and pass.pass2) then
  printError("Mots de passe absents : lance ws_setup")
  return
end

ws.openModem()
rednet.host(ws.PROTO.INT, cfg.HOST_MASTER)
rednet.host(ws.PROTO.CMD, cfg.HOST_MASTER)

local env  = peripheral.find("environment_detector")
local pdet = peripheral.find("player_detector")

for _, s in ipairs({ SIDE_MAGE, SIDE_DROP, SIDE_RITUAL }) do rs.setAnalogOutput(s, 0) end

-- Etat persistant (relu au demarrage)
local S = ws.loadTable(cfg.STATE_FILE) or {}
S.items        = S.items or {}
S.autoDay      = S.autoDay == true
S.autoStopRain = S.autoStopRain == true
S.adminNeeded  = S.adminNeeded == true
S.lastPublic   = S.lastPublic or 0

-- Etat volatile
local live = { rain = false, thunder = false, night = false, admin = false, busy = false, time = 0 }
local lastAuto = -math.huge
local queue, logs = {}, {}
local dirty, wantBroadcast = true, true

local function save() ws.saveTable(cfg.STATE_FILE, S) end

local function markDirty()
  dirty = true
  os.queueEvent("ws_redraw")
end

local function addLog(msg)
  table.insert(logs, 1, os.date("%H:%M:%S") .. " " .. msg)
  while #logs > 3 do table.remove(logs) end
  markDirty()
end

local function cooldownLeft()
  return math.max(0, math.ceil((S.lastPublic + cfg.COOLDOWN * 1000 - ws.now()) / 1000))
end

local function state()
  return {
    rain = live.rain, thunder = live.thunder, night = live.night, time = live.time,
    admin = live.admin, busy = live.busy, cooldown = cooldownLeft(),
    autoDay = S.autoDay, autoStopRain = S.autoStopRain, adminNeeded = S.adminNeeded,
  }
end

local function snapshot()
  return { type = "SEND_ALL_DATA", items = S.items, state = state() }
end

---------------------------------------------------------------------------
-- ACTIONS
---------------------------------------------------------------------------
local function request(action, privileged, who)
  local ok, why = ws.canRun(action, S.items, state(), privileged)
  if not ok then return false, why end
  if not privileged then S.lastPublic = ws.now() end -- le pass ne reset rien
  for _, id in ipairs(ws.itemsFor(action)) do
    S.items[id] = math.max(0, (S.items[id] or 0) - 1) -- estimation, la turtle corrigera
  end
  save()
  live.busy = true
  queue[#queue + 1] = { action = action, who = who }
  os.queueEvent("ws_job")
  wantBroadcast = true
  markDirty()
  return true
end

local function pulse(side, level)
  rs.setAnalogOutput(side, level)
  sleep(cfg.PULSE)
  rs.setAnalogOutput(side, 0)
  sleep(cfg.PULSE)
end

local function runAction(a)
  pulse(SIDE_MAGE, a.tablet)                      -- PLACE_TABLET
  if a.augment then
    pulse(SIDE_DROP, a.augment)                   -- DROP_AUGMENT
    sleep(cfg.AUGMENT_WAIT)                       -- laisse l'item arriver dans le rituel
  end
  rs.setOutput(SIDE_RITUAL, true)                 -- activation
  sleep(cfg.PULSE)
  rs.setOutput(SIDE_RITUAL, false)
end

local function worker()
  while true do
    while #queue == 0 do os.pullEvent("ws_job") end
    local job = table.remove(queue, 1)
    local ok, err = pcall(runAction, job.action)
    for _, s in ipairs({ SIDE_MAGE, SIDE_DROP, SIDE_RITUAL }) do rs.setAnalogOutput(s, 0) end
    live.busy = false
    wantBroadcast = true
    addLog(ok and (job.action.label .. " (" .. job.who .. ")") or ("Erreur: " .. tostring(err)))
  end
end

---------------------------------------------------------------------------
-- SURVEILLANCE + AUTOMATISMES
---------------------------------------------------------------------------
local function sense()
  local r, th, n, a = live.rain, live.thunder, live.night, live.admin
  if env then
    local ok, v = pcall(env.isRaining); if ok then live.rain = v == true end
    ok, v = pcall(env.isThunder);       if ok then live.thunder = v == true end
  end
  live.time = os.time()
  live.night = live.time >= 19 or live.time < 5 -- 13000 -> 23000 ticks
  if pdet then
    local ok, list = pcall(pdet.getOnlinePlayers)
    if ok and type(list) == "table" then
      local found = false
      for _, p in ipairs(list) do if p == cfg.ADMIN_NAME then found = true break end end
      live.admin = found
    end
  end
  return r ~= live.rain or th ~= live.thunder or n ~= live.night or a ~= live.admin
end

local function autoCheck()
  if live.busy then return end
  if S.adminNeeded and not live.admin then return end
  if os.clock() - lastAuto < cfg.AUTO_GUARD then return end
  local a
  if S.autoStopRain and (live.rain or live.thunder) then a = ws.ACTION_BY_CMD.SET_CLEAR
  elseif S.autoDay and live.night then a = ws.ACTION_BY_CMD.SET_DAY end
  if a and request(a, true, "auto") then lastAuto = os.clock() end
end

local function tickLoop()
  local lastB = -math.huge
  while true do
    if sense() then wantBroadcast = true; markDirty() end
    autoCheck()
    if wantBroadcast or os.clock() - lastB >= cfg.BROADCAST then
      rednet.broadcast(snapshot(), ws.PROTO.PUB)
      lastB, wantBroadcast = os.clock(), false
    end
    sleep(cfg.TICK)
  end
end

---------------------------------------------------------------------------
-- RESEAU
---------------------------------------------------------------------------
local SWITCH_KEY = {}
for _, s in ipairs(ws.SWITCHES) do SWITCH_KEY[s.cmd] = s end

local function reply(id, ok, msg)
  rednet.send(id, { type = "ACK", ok = ok, msg = msg }, ws.PROTO.CMD)
end

local function handleCmd(id, m)
  local isAdmin = m.pass ~= nil and m.pass == pass.pass2

  if m.type == "ASK_DATAS" then
    -- donnees publiques (deja broadcast toutes les 30s)
    rednet.send(id, snapshot(), ws.PROTO.PUB)
    return
  end

  local sw = SWITCH_KEY[m.type]
  if sw then
    if not isAdmin then return reply(id, false, "Mot de passe refuse") end
    S[sw.key] = m.auto == true
    save()
    addLog(sw.label .. (S[sw.key] and " ON" or " OFF"))
    wantBroadcast = true
    return reply(id, true, sw.label .. (S[sw.key] and " ON" or " OFF"))
  end

  local a = ws.ACTION_BY_CMD[m.type]
  if a then
    if m.pass ~= nil and not isAdmin then return reply(id, false, "Mot de passe refuse") end
    local ok, why = request(a, isAdmin, (isAdmin and "admin #" or "#") .. id)
    reply(id, ok, ok and (a.label .. " lance") or why)
  end
end

local function netLoop()
  while true do
    local id, m, proto = rednet.receive()
    if type(m) == "table" then
      if proto == ws.PROTO.INT and m.type == "SEND_ITEM_DATA" then
        if m.pass == pass.pass1 and type(m.name) == "string" then
          S.items[m.name] = math.max(0, math.min(cfg.MAX_STACK, tonumber(m.quantity) or 0))
          save()
          wantBroadcast = true
          markDirty()
        end
      elseif proto == ws.PROTO.CMD then
        handleCmd(id, m)
      end
    end
  end
end

---------------------------------------------------------------------------
-- UI TERMINAL
---------------------------------------------------------------------------
local W, H = term.getSize()
local native = term.current()
local win = window.create(native, 1, 1, W, H, false)
local buttons = {}

local function gaugeBlock(t, x, y, w, label, q)
  ui.text(t, x, y, label, colors.lightGray, colors.black)
  local qs = tostring(q)
  ui.text(t, x + w - #qs, y, qs, ui.qtyColor(q), colors.black)
  ui.gauge(t, x, y + 1, w, q, colors.black)
end

local function onOff(t, x, y, label, v)
  ui.text(t, x, y, label .. " ", colors.lightGray, colors.black)
  x = x + #label + 1
  ui.text(t, x, y, v and "ON " or "OFF", v and colors.lime or colors.red, colors.black)
  return x + 4
end

local function draw()
  dirty = false
  local t = win
  local st = state()
  t.setVisible(false)
  t.setBackgroundColor(colors.black)
  t.clear()

  -- Titre
  ui.fill(t, 1, 1, W, 1, colors.gray)
  ui.text(t, 2, 1, "\4 WEATHER SHIFTER", colors.cyan, colors.gray)
  ui.text(t, W - 7, 1, " MASTER ", colors.black, colors.cyan)

  -- Jauges : ligne 1 tablettes, ligne 2 augments
  local gw = math.floor((W - 6) / 3)
  for i, it in ipairs(ws.TABLETS) do
    gaugeBlock(t, 2 + (i - 1) * (gw + 2), 3, gw, it.label, S.items[it.id] or 0)
  end
  local gw2 = math.floor((W - 4) / 2)
  for i, it in ipairs(ws.AUGMENTS) do
    gaugeBlock(t, 2 + (i - 1) * (gw2 + 2), 6, gw2, it.label, S.items[it.id] or 0)
  end

  -- Etat
  local x = 2
  local lbl, fg, bg = ui.weatherInfo(st)
  x = ui.pill(t, x, 9, lbl, fg, bg) + 1
  lbl, fg, bg = ui.timeInfo(st)
  ui.pill(t, x, 9, lbl, fg, bg)
  local cd = st.cooldown > 0 and ("Recharge " .. ws.fmtTime(st.cooldown)) or "Recharge prete"
  ui.text(t, W - #cd, 9, cd, st.cooldown > 0 and colors.orange or colors.lime, colors.black)

  x = onOff(t, 2, 10, "Auto jour", S.autoDay)
  x = onOff(t, x, 10, "clair", S.autoStopRain)
  onOff(t, x, 10, "admin req", S.adminNeeded)
  local adm = "\7 " .. cfg.ADMIN_NAME
  ui.text(t, W - #adm, 10, adm, live.admin and colors.lime or colors.red, colors.black)

  -- Boutons (regles publiques en local)
  buttons = {}
  local n = #ws.ACTIONS
  local bw = math.floor((W - 2 - (n - 1)) / n)
  for i, a in ipairs(ws.ACTIONS) do
    local b = { x = 2 + (i - 1) * (bw + 1), y = 12, w = bw, h = 3,
                label = a.key .. " " .. a.label, color = a.color, fg = a.fg, action = a }
    ui.button(t, b, (ws.canRun(a, S.items, st, false)))
    buttons[#buttons + 1] = b
  end

  -- Aide + journal
  if live.busy then ui.text(t, 2, 16, "Rituel en cours...", colors.cyan, colors.black)
  else ui.text(t, 2, 16, "[1-5] lancer (regles publiques)  [Q] quitter", colors.gray, colors.black) end
  for i, l in ipairs(logs) do
    ui.text(t, 2, 16 + i, l:sub(1, W - 2), i == 1 and colors.white or colors.lightGray, colors.black)
  end

  t.setVisible(true)
end

local function localAction(a)
  local ok, why = request(a, false, "master")
  if not ok then addLog("Refuse " .. a.label .. ": " .. why) end
end

local function uiLoop()
  local tm = os.startTimer(1)
  while true do
    if dirty then draw() end
    local e, p1, p2, p3 = os.pullEvent()
    if e == "timer" and p1 == tm then
      tm = os.startTimer(1)
      dirty = true -- horloge + cooldown
    elseif e == "char" then
      if p1 == "q" then return end
      for _, a in ipairs(ws.ACTIONS) do if a.key == p1 then localAction(a) end end
    elseif e == "mouse_click" then
      local b = ui.hit(buttons, p2, p3)
      if b then localAction(b.action) end
    elseif e == "term_resize" then
      W, H = term.getSize()
      win.reposition(1, 1, W, H)
      dirty = true
    end
  end
end

---------------------------------------------------------------------------
-- MAIN
---------------------------------------------------------------------------
ui.applyPalette(native)
if not env then addLog("Environment Detector introuvable") end
if not pdet then addLog("Player Detector introuvable") end
addLog("Master demarre")

local ok, err = pcall(parallel.waitForAny, netLoop, tickLoop, worker, uiLoop)

for _, s in ipairs({ SIDE_MAGE, SIDE_DROP, SIDE_RITUAL }) do rs.setAnalogOutput(s, 0) end
ui.resetPalette(native)
native.setBackgroundColor(colors.black)
native.setTextColor(colors.white)
native.clear()
native.setCursorPos(1, 1)
if not ok then printError(err) end
