-- master.lua : PC fixe

-- Reseau et mot de passe : ecrits par install
local function readFile(file)
  if not fs.exists(file) then error("Lance d'abord : install", 0) end
  local f = fs.open(file, "r")
  local text = f.readAll()
  f.close()
  return text
end
local NET   = readFile("reseau.txt")
local PASS  = readFile("pass.txt")
local PROTO = "requester_" .. NET
local ADDRESS = NET -- adresse des colis = nom du reseau

local receiver = peripheral.wrap("left")   -- coffre -> joueur
local sender   = peripheral.wrap("right")  -- joueur -> coffre
local ticker   = peripheral.wrap("back")   -- Stock Ticker

peripheral.find("modem", rednet.open)
rednet.host(PROTO, "master")

local left = {}   -- nom -> quantite encore attendue
local queue = {}  -- messages recus
local tablet      -- derniere tablette avec le bon mot de passe

local function send(msg) rednet.send(tablet, msg, PROTO) end

local function freeSlots()
  local n, inv = 0, sender.list()
  for slot = 1, 36 do
    if not inv[slot] then n = n + 1 end
  end
  return n
end

local actions = {}

function actions.GET_STOCK()
  local items = {}
  for _, it in pairs(ticker.stock(true)) do
    items[#items + 1] = { name = it.name, nbt = it.nbt, count = it.count,
      label = it.displayName or it.name, max = it.maxCount or 64 }
  end
  send({ type = "STOCK_DATA", items = items, free = freeSlots() })
end

-- Regroupe par nom, sans la tablette. Avec first/last : seulement ces slots.
local function group(inv, first, last)
  local items, byName = {}, {}
  for slot, it in pairs(inv) do
    if (not first or slot >= first and slot <= last)
       and not it.name:find("pocket_computer") then
      local g = byName[it.name] -- un seul total par item
      if g then
        g.count = g.count + it.count
      else
        g = { name = it.name, count = it.count, label = it.displayName or it.name }
        byName[it.name] = g
        items[#items + 1] = g
      end
    end
  end
  return items
end

-- Slots 10 a 36 : ni la hotbar, ni l'armure
function actions.GET_INVENTORY()
  send({ type = "INVENTORY_DATA", items = group(sender.list(), 10, 36) })
end

-- Sac a dos : uniquement celui du slot Curios "back"
local function bag()
  local ok, b = pcall(sender.wrapCuriosStorageItem, "back", 1)
  if ok and type(b) == "table" and b.isValid() and b.isItemStorage() then return b end
end

function actions.GET_BAG()
  local b = bag()
  send({ type = "BAG_DATA", missing = not b, items = b and group(b.list()) or {} })
end

function actions.SEND_BAG(msg)
  local b, n = bag(), 0
  while b and n < msg.count do -- plusieurs passes si plus d'un stack
    local moved = b.exportItem("@back", { name = msg.name, count = msg.count - n }) or 0
    if moved <= 0 then break end
    n = n + moved
  end
  print("Sac -> stock : " .. n .. "x " .. msg.name)
  send({ type = "SEND_BACK_RESULT", label = msg.label, moved = n,
    reason = not b and "Pas de sac (slot Curios)" or nil })
  actions.GET_BAG()
end

function actions.REQUEST_ITEM(msg)
  local n = ticker.requestFiltered(ADDRESS,
    { name = msg.name, nbt = msg.nbt, _requestCount = msg.count })
  if n > 0 then left[msg.name] = (left[msg.name] or 0) + n end
  print("Commande : " .. n .. "x " .. msg.name)
  send({ type = "REQUEST_STATUS", label = msg.label, left = n, failed = n == 0 })
end

function actions.SEND_BACK(msg)
  local n, inv = 0, sender.list()
  for slot = 10, 36 do -- vide les slots un par un, jamais la hotbar
    local it = inv[slot]
    if n >= msg.count then break end
    if it and it.name == msg.name then
      n = n + (sender.exportItem("@back", { name = msg.name, fromSlot = slot,
        count = math.min(it.count, msg.count - n) }) or 0)
    end
  end
  print("Range : " .. n .. "x " .. msg.name)
  send({ type = "SEND_BACK_RESULT", label = msg.label, moved = n })
  actions.GET_INVENTORY()
end

-- Donne au joueur ce qui est arrive dans le coffre
local function deliver()
  for name, n in pairs(left) do
    local moved = receiver.importItem("@back", { name = name, count = n }) or 0
    if moved > 0 then
      left[name] = n > moved and n - moved or nil
      send({ type = "REQUEST_STATUS", label = name, left = left[name] or 0 })
    end
  end
end

local function step()
  local msg = table.remove(queue, 1)
  if msg and actions[msg.type] then actions[msg.type](msg) end
  deliver()
end

local function work()
  while true do
    local ok, err = pcall(step)
    if not ok then print("Erreur : " .. tostring(err)) end
    sleep(ok and 0.2 or 2)
  end
end

local function listen()
  while true do
    local id, msg = rednet.receive(PROTO)
    if type(msg) == "table" and msg.pass == PASS then
      tablet = id
      queue[#queue + 1] = msg
    else
      print("Mauvais mot de passe : #" .. id)
      rednet.send(id, { type = "DENIED" }, PROTO)
    end
  end
end

print("Master pret")
parallel.waitForAny(listen, work)
