-- tablette.lua : pocket + ender modem
local REFRESH = 10 -- secondes entre deux lectures du stock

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

peripheral.find("modem", rednet.open)
print("Recherche du master...")
local master
repeat master = rednet.lookup(PROTO, "master") until master

local W, H = term.getSize()
local ROWS = H - 8 -- lignes de la liste (a partir de y = 3)

-- Onglets : nom, position, couleur, messages
local TABS = {
  STOCK  = { x = 1,  color = colors.orange,    ask = "GET_STOCK",     data = "STOCK_DATA",     act = "REQUEST_ITEM" },
  RANGER = { x = 10, color = colors.lightBlue, ask = "GET_INVENTORY", data = "INVENTORY_DATA", act = "SEND_BACK" },
  SAC    = { x = 20, color = colors.lime,      ask = "GET_BAG",       data = "BAG_DATA",       act = "SEND_BAG" },
}
local tab = "STOCK"
local items, view = {}, {}
local search, scroll, qty, free = "", 0, 1, 0
local sel -- item choisi
local info = "Connexion..."
local buttons = {}
local shift, ctrl = false, false -- touches maintenues

local function send(msg)
  msg.pass = PASS
  rednet.send(master, msg, PROTO)
end

local function ask()
  send({ type = TABS[tab].ask })
end

-- Recherche facon JEI : mots separes par des espaces,
-- @mod = filtre par mod, -mot = exclut
local function match(it, word)
  if word:sub(1, 1) == "@" then
    return it.name:match("^[^:]*"):lower():find(word:sub(2), 1, true) ~= nil
  end
  return (it.label .. " " .. it.name):lower():find(word, 1, true) ~= nil
end

local function filter()
  view = {}
  for _, it in ipairs(items) do
    local ok = true
    for word in search:lower():gmatch("%S+") do
      if word:sub(1, 1) == "-" and #word > 1 then
        ok = not match(it, word:sub(2))
      else
        ok = match(it, word)
      end
      if not ok then break end
    end
    if ok then view[#view + 1] = it end
  end
  table.sort(view, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.label < b.label
  end)
  scroll = math.max(0, math.min(scroll, #view - ROWS))
end

local function setItems(list)
  items = list
  local old = sel
  sel = nil
  for _, it in ipairs(items) do -- garde la selection
    if old and it.name == old.name and it.nbt == old.nbt and it.slot == old.slot then sel = it end
  end
  filter()
end

local function setQty(n)
  if sel then qty = math.max(1, math.min(n, sel.count)) end
end

-- +10 / +64 : depuis 1 on saute a 10 / 64, avec Shift on retire
local function step(n)
  if shift then setQty(qty - n)
  elseif qty == 1 then setQty(n)
  else setQty(qty + n) end
end

local function switch(name)
  tab, items, sel, search, scroll = name, {}, nil, "", 0
  filter()
  ask()
end

local function confirm()
  if not sel then return end
  send({ type = TABS[tab].act,
    name = sel.name, nbt = sel.nbt, slot = sel.slot, label = sel.label, count = qty })
  info = "Envoye..."
end

---------------------------------------------------------------- affichage
local function put(x, y, text, fg, bg, action)
  term.setCursorPos(x, y)
  term.setTextColor(fg)
  term.setBackgroundColor(bg)
  term.write(text)
  if action then buttons[#buttons + 1] = { x = x, y = y, w = #text, run = action } end
end

local function line(y, text, fg, bg, action)
  text = " " .. text
  put(1, y, text:sub(1, W) .. (" "):rep(W - #text), fg, bg, action)
end

local function short(n)
  if n >= 1e6 then return ("%.1fM"):format(n / 1e6) end
  if n >= 1e4 then return ("%.1fk"):format(n / 1e3) end
  return tostring(n)
end

local function draw()
  local main = TABS[tab].color
  buttons = {}

  line(1, "", colors.white, colors.gray)
  for _, name in ipairs({ "STOCK", "RANGER", "SAC" }) do
    local on = tab == name
    put(TABS[name].x, 1, "  " .. name .. "  ", on and colors.black or colors.white,
      on and TABS[name].color or colors.gray, function() switch(name) end)
  end
  line(2, "> " .. search .. "_", main, colors.black)

  for i = 1, ROWS do
    local it = view[scroll + i]
    if it then
      local on = it == sel
      local count = short(it.count)
      local bg = on and main or colors.black
      line(i + 2, it.label:sub(1, W - #count - 3), on and colors.black or colors.white, bg,
        function()
          sel = it
          qty = tab == "STOCK" and 1 or it.count
        end)
      put(W - #count, i + 2, count, on and colors.black or main, bg)
    else
      line(i + 2, "", colors.white, colors.black)
    end
  end

  line(H - 5, sel and sel.label or "Choisis un item", colors.white, colors.gray)
  line(H - 4, "", colors.white, colors.gray)
  if sel then
    local max = tab == "STOCK" and free * sel.max or sel.count
    local sign, col = shift and "-" or "+", shift and colors.red or colors.blue
    put(2, H - 4, " - ", colors.white, colors.red, function() setQty(qty - 1) end)
    put(5, H - 4, ("%5d "):format(qty), colors.white, colors.black)
    put(11, H - 4, " + ", colors.white, colors.green, function() setQty(qty + 1) end)
    put(15, H - 4, sign .. "10", colors.white, col, function() step(10) end)
    put(19, H - 4, sign .. "64", colors.white, col, function() step(64) end)
    put(23, H - 4, "MAX", colors.black, colors.yellow, function() setQty(max) end)
  end
  local bg = sel and main or colors.lightGray
  line(H - 3, "", colors.black, bg, confirm)
  line(H - 2, (" "):rep(7) .. (tab == "STOCK" and "COMMANDER" or " RANGER"), colors.black, bg, confirm)
  line(H - 1, "", colors.black, bg, confirm)
  line(H, info, colors.yellow, colors.black)
end

---------------------------------------------------------------- boucle
local function onMessage(msg)
  if msg.type == "STOCK_DATA" or msg.type == "INVENTORY_DATA" or msg.type == "BAG_DATA" then
    if info == "Connexion..." or info == "Pas de sac (slot Curios)" then info = "" end
    free = msg.free or free
    if msg.type == TABS[tab].data then
      setItems(msg.items)
      if msg.missing then info = "Pas de sac (slot Curios)" end
    end
  elseif msg.type == "REQUEST_STATUS" then
    info = msg.failed and "Rien de disponible"
      or msg.left == 0 and "Livre !" or "En livraison : reste " .. msg.left
  elseif msg.type == "SEND_BACK_RESULT" then
    info = msg.moved > 0 and "Range : " .. msg.moved or msg.reason or "Rien range, coffre plein ?"
  end
end

ask()
local timer = os.startTimer(REFRESH)
while true do
  draw()
  local e, a, b, c = os.pullEvent()
  if e == "rednet_message" and a == master and c == PROTO then
    if b.type == "DENIED" then
      fs.delete("pass.txt")
      term.setBackgroundColor(colors.black)
      term.clear()
      term.setCursorPos(1, 1)
      error("Mauvais mot de passe, relance le programme", 0)
    end
    onMessage(b)
  elseif e == "timer" and a == timer then
    ask()
    timer = os.startTimer(REFRESH)
  elseif e == "char" then
    search, scroll = search .. a, 0
    filter()
  elseif e == "key" and (a == keys.leftShift or a == keys.rightShift) then
    shift = true
  elseif e == "key" and (a == keys.leftCtrl or a == keys.rightCtrl) then
    ctrl = true
  elseif e == "key_up" and (a == keys.leftShift or a == keys.rightShift) then
    shift = false
  elseif e == "key_up" and (a == keys.leftCtrl or a == keys.rightCtrl) then
    ctrl = false
  elseif e == "key" and a == keys.backspace then
    -- Ctrl+Backspace efface le dernier mot
    search = ctrl and search:gsub("%s*%S*%s*$", "") or search:sub(1, -2)
    filter()
  elseif e == "key" and a == keys.enter then
    confirm()
  elseif e == "mouse_scroll" then
    scroll = math.max(0, math.min(scroll + a * 3, #view - ROWS))
  elseif e == "mouse_click" then
    for _, btn in ipairs(buttons) do
      if c == btn.y and b >= btn.x and b < btn.x + btn.w then btn.run() break end
    end
  end
end
