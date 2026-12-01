-- ws_turtle.lua - Weather Shifter : turtle magicien ou dropper
-- Usage : ws_turtle magicien   |   ws_turtle dropper
-- La turtle regarde toujours le rituel/hopper. Elle lit le niveau redstone
-- envoye par le master, pose/lache l'item, tourne a gauche pour recharger
-- depuis le coffre, revient, puis envoie SEND_ITEM_DATA au master.

local ws = dofile(fs.combine(fs.getDir(shell.getRunningProgram()), "wslib.lua"))
local cfg = ws.cfg

local role = ...
local SLOTS, HOST, act, INPUT_SIDE, INPUT_SIDE_TURNED
if role == "magicien" then
  SLOTS, HOST = ws.TABLETS, cfg.HOST_MAGE
  act = function() return turtle.place() end   -- clic droit sur le rituel
  INPUT_SIDE, INPUT_SIDE_TURNED = "right", "back" -- master a droite
elseif role == "dropper" then
  SLOTS, HOST = ws.AUGMENTS, cfg.HOST_DROPPER
  act = function() return turtle.drop(1) end   -- lache 1 item dans le hopper
  INPUT_SIDE, INPUT_SIDE_TURNED = "bottom", "bottom" -- master en dessous
else
  print("Usage : ws_turtle magicien|dropper")
  return
end

local pass = ws.loadPass()
if not pass.pass1 then printError("pass1 absent : lance ws_setup") return end

ws.openModem()
rednet.host(ws.PROTO.INT, HOST)

local SLOT_OF = {}
for _, it in ipairs(SLOTS) do SLOT_OF[it.id] = it.slot end

local turned = false -- vrai pendant qu'on regarde le coffre
local jobs = {}
local lastLevel = 0
local masterId

local function log(msg)
  print(os.date("%H:%M:%S") .. " " .. msg)
end

local function readLevel()
  return rs.getAnalogInput(turned and INPUT_SIDE_TURNED or INPUT_SIDE)
end

local function checkEdge()
  local lv = readLevel()
  if lv > 0 and lastLevel == 0 then
    jobs[#jobs + 1] = lv
    os.queueEvent("ws_job")
  end
  lastLevel = lv
end

---------------------------------------------------------------------------
-- RESEAU
---------------------------------------------------------------------------
local function getMaster()
  if not masterId then masterId = rednet.lookup(ws.PROTO.INT, cfg.HOST_MASTER) end
  return masterId
end

local function count(it)
  local d = turtle.getItemDetail(it.slot)
  return (d and d.name == it.id) and d.count or 0
end

local function report()
  local id = getMaster()
  if not id then log("Master introuvable") return end
  for _, it in ipairs(SLOTS) do
    local q = count(it)
    rednet.send(id, {
      type = "SEND_ITEM_DATA", pass = pass.pass1,
      name = it.id, quantity = q, over = q >= cfg.MAX_STACK,
    }, ws.PROTO.INT)
  end
end

---------------------------------------------------------------------------
-- INVENTAIRE
---------------------------------------------------------------------------
-- Range chaque item dans son slot, rend le reste au coffre (on le regarde).
local function sort()
  for s = 1, 16 do
    local d = turtle.getItemDetail(s)
    if d then
      local target = SLOT_OF[d.name]
      if target ~= s then
        turtle.select(s)
        if target then turtle.transferTo(target) end
        if turtle.getItemCount(s) > 0 then turtle.drop() end
      end
    end
  end
  turtle.select(1)
end

local function refill()
  turned = true
  turtle.turnLeft()
  turtle.select(#SLOTS + 1)
  for _ = #SLOTS + 1, 16 do
    if not turtle.suck() then break end
  end
  sort()
  turtle.turnRight()
  turned = false
  checkEdge() -- un signal a pu arriver pendant qu'on etait tourne
end

-- Le coffre a gauche contient-il de quoi completer un slot ?
local function needsRefill()
  local chest = peripheral.wrap("left")
  if chest and chest.list then
    local ok, list = pcall(chest.list)
    if ok and type(list) == "table" then
      for _, st in pairs(list) do
        local slot = SLOT_OF[st.name]
        if slot and count(SLOTS[slot]) < cfg.MAX_STACK then return true end
      end
      return false
    end
  end
  -- pas de peripherique : on recharge seulement si un slot est bas
  for _, it in ipairs(SLOTS) do
    if count(it) <= cfg.MIN_PUBLIC then return true end
  end
  return false
end

---------------------------------------------------------------------------
-- ORIENTATION (securite au redemarrage)
---------------------------------------------------------------------------
-- La turtle ne sait pas ou elle regarde apres un reboot. Le coffre est
-- toujours a sa gauche : on tourne jusqu'a l'avoir devant, puis on tourne
-- a droite -> face au rituel / hopper.
local function isChest(ok, data)
  return ok and type(data) == "table" and type(data.name) == "string"
    and data.name:lower():find("chest", 1, true) ~= nil
end

local function align()
  turned = true
  for _ = 1, 4 do
    if isChest(turtle.inspect()) then
      turtle.turnRight()
      turned = false
      if isChest(turtle.inspect()) then
        error("Orientation : coffre devant ET a gauche ?", 0)
      end
      log("Orientation OK")
      return
    end
    turtle.turnLeft()
  end
  turned = false
  error("Orientation : aucun coffre trouve autour de la turtle", 0)
end

---------------------------------------------------------------------------
-- BOUCLES
---------------------------------------------------------------------------
local function doJob(level)
  local it = SLOTS[level]
  if not it then log("Niveau inconnu: " .. level) return end
  if count(it) > cfg.MIN_ITEMS then
    turtle.select(it.slot)
    local ok, why = act()
    turtle.select(1)
    log((ok and "OK " or "Echec ") .. it.label .. (why and (" (" .. why .. ")") or ""))
  else
    log("Refuse " .. it.label .. " : stock <= " .. cfg.MIN_ITEMS)
  end
  refill()
  report()
end

local function listener()
  lastLevel = readLevel()
  while true do
    os.pullEvent("redstone")
    checkEdge()
  end
end

local function worker()
  align()
  for i = #jobs, 1, -1 do jobs[i] = nil end -- signaux lus pendant l'alignement = faux
  lastLevel = readLevel()
  refill()
  report()
  local nextPeek  = os.clock() + 5
  local nextReport = os.clock() + 60
  while true do
    if #jobs > 0 then
      doJob(table.remove(jobs, 1))
    else
      local tm = os.startTimer(1)
      repeat
        local e, p = os.pullEvent()
      until e == "ws_job" or (e == "timer" and p == tm)
      if #jobs == 0 then
        if os.clock() >= nextPeek then
          nextPeek = os.clock() + (peripheral.wrap("left") and 5 or 60)
          if needsRefill() then refill(); report() end
        end
        if os.clock() >= nextReport then
          nextReport = os.clock() + 60
          report()
        end
      end
    end
  end
end

term.clear()
term.setCursorPos(1, 1)
print("Weather Shifter - " .. role .. " (#" .. os.getComputerID() .. ")")
local ok, err = pcall(parallel.waitForAny, listener, worker)
if not ok then printError(err) end
