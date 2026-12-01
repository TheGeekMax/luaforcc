-- wslib.lua - Weather Shifter : configuration + outils communs
-- A copier sur TOUTES les machines (master, turtles, pockets).

local M = {}

---------------------------------------------------------------------------
-- CONFIG
---------------------------------------------------------------------------
M.cfg = {
  ADMIN_NAME   = "WikiMax", -- joueur admin (Player Detector)
  PULSE        = 0.14,      -- duree d'un signal redstone + pause entre etapes (s)
  AUGMENT_WAIT = 2,         -- attente apres DROP_AUGMENT avant activation (temps de chute dans hopper/chute) (s)
  TICK         = 0.2,       -- boucle de surveillance du master (s)
  BROADCAST    = 30,        -- SEND_ALL_DATA periodique (s)
  COOLDOWN     = 600,       -- cooldown global sans mot de passe (s)
  MIN_ITEMS    = 2,         -- action refusee si stock <= MIN_ITEMS
  MIN_PUBLIC   = 10,        -- sans mot de passe : refusee si stock <= MIN_PUBLIC
  AUTO_GUARD   = 30,        -- delai mini entre 2 declenchements auto (s)
  MAX_STACK    = 64,
  PASS_FILE    = ".ws_pass",
  STATE_FILE   = ".ws_master.dat",
  HOST_MASTER  = "ws_master",
  HOST_DROPPER = "ws_dropper",
  HOST_MAGE    = "ws_magicien",
}

-- Protocoles rednet
M.PROTO = {
  INT = "ws_int", -- turtles -> master (SEND_ITEM_DATA, pass1)
  PUB = "ws_pub", -- master -> panels (SEND_ALL_DATA, sans mot de passe)
  CMD = "ws_cmd", -- panels -> master (ASK_DATAS, SWITCH_*, SET_*)
}

-- Slots des turtles (index = niveau redstone)
M.TABLETS = {
  { slot = 1, id = "ars_nouveau:ritual_cloudshaping", label = "Cloudshaping", short = "Nuage"  },
  { slot = 2, id = "ars_nouveau:ritual_moonfall",     label = "Moonfall",     short = "Lune"   },
  { slot = 3, id = "ars_nouveau:ritual_sunrise",      label = "Sunrise",      short = "Soleil" },
}
M.AUGMENTS = {
  { slot = 1, id = "minecraft:gunpowder",   label = "Poudre (pluie)", short = "Poudre" },
  { slot = 2, id = "minecraft:lapis_block", label = "Lapis (orage)",  short = "Lapis"  },
}

-- Actions : tablet = niveau PLACE_TABLET, augment = niveau DROP_AUGMENT
M.ACTIONS = {
  { cmd = "SET_DAY",    label = "JOUR",  key = "1", tablet = 3,              color = colors.orange,    fg = colors.black },
  { cmd = "SET_NIGHT",  label = "NUIT",  key = "2", tablet = 2,              color = colors.brown,     fg = colors.white },
  { cmd = "SET_CLEAR",  label = "CLAIR", key = "3", tablet = 1,              color = colors.yellow,    fg = colors.black },
  { cmd = "SET_RAINY",  label = "PLUIE", key = "4", tablet = 1, augment = 1, color = colors.lightBlue, fg = colors.black },
  { cmd = "SET_STORMY", label = "ORAGE", key = "5", tablet = 1, augment = 2, color = colors.purple,    fg = colors.white },
}
M.ACTION_BY_CMD = {}
for _, a in ipairs(M.ACTIONS) do M.ACTION_BY_CMD[a.cmd] = a end

M.SWITCHES = {
  { cmd = "SWITCH_AUTO_DAY",       key = "autoDay",      label = "Auto jour"    },
  { cmd = "SWITCH_AUTO_STOP_RAIN", key = "autoStopRain", label = "Auto clair"   },
  { cmd = "SWITCH_ADMIN_NEEDED",   key = "adminNeeded",  label = "Admin requis" },
}

---------------------------------------------------------------------------
-- LOGIQUE PARTAGEE
---------------------------------------------------------------------------
function M.now() return os.epoch("utc") end

function M.fmtTime(s)
  s = math.max(0, math.ceil(s))
  return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

function M.itemsFor(action)
  local t = { M.TABLETS[action.tablet].id }
  if action.augment then t[2] = M.AUGMENTS[action.augment].id end
  return t
end

-- st = { busy, cooldown }. privileged = pass2 valide (ou auto).
function M.canRun(action, items, st, privileged)
  if st and st.busy then return false, "Rituel en cours" end
  for _, id in ipairs(M.itemsFor(action)) do
    local q = items[id] or 0
    if q <= M.cfg.MIN_ITEMS then return false, "Stock trop bas" end
    if not privileged and q <= M.cfg.MIN_PUBLIC then return false, "Stock reserve" end
  end
  if not privileged and st and (st.cooldown or 0) > 0 then
    return false, "Recharge " .. M.fmtTime(st.cooldown)
  end
  return true
end

---------------------------------------------------------------------------
-- BASE64 + MOTS DE PASSE
---------------------------------------------------------------------------
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function M.b64enc(s)
  local out = {}
  for i = 1, #s, 3 do
    local a, b, c = s:byte(i, i + 2)
    local n = a * 65536 + (b or 0) * 256 + (c or 0)
    local c1 = math.floor(n / 262144) % 64
    local c2 = math.floor(n / 4096) % 64
    local c3 = math.floor(n / 64) % 64
    local c4 = n % 64
    out[#out + 1] = B64:sub(c1 + 1, c1 + 1) .. B64:sub(c2 + 1, c2 + 1)
      .. (b and B64:sub(c3 + 1, c3 + 1) or "=")
      .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
  end
  return table.concat(out)
end

function M.b64dec(s)
  s = s:gsub("[^%w%+/=]", "")
  local out = {}
  for i = 1, #s, 4 do
    local n, pad = 0, 0
    for j = 0, 3 do
      local ch = s:sub(i + j, i + j)
      local v = 0
      if ch == "=" or ch == "" then pad = pad + 1
      else v = (B64:find(ch, 1, true) or 1) - 1 end
      n = n * 64 + v
    end
    local bytes = string.char(math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256)
    out[#out + 1] = bytes:sub(1, 3 - pad)
  end
  return table.concat(out)
end

-- Fichier .ws_pass : lignes "pass1=<base64>" / "pass2=<base64>"
function M.loadPass()
  local p = {}
  if fs.exists(M.cfg.PASS_FILE) then
    local f = fs.open(M.cfg.PASS_FILE, "r")
    while true do
      local line = f.readLine()
      if not line then break end
      local k, v = line:match("^(%w+)=(.*)$")
      if k and v ~= "" then p[k] = M.b64dec(v) end
    end
    f.close()
  end
  return p
end

function M.savePass(p)
  local f = fs.open(M.cfg.PASS_FILE, "w")
  for _, k in ipairs({ "pass1", "pass2" }) do
    if p[k] and p[k] ~= "" then f.writeLine(k .. "=" .. M.b64enc(p[k])) end
  end
  f.close()
end

---------------------------------------------------------------------------
-- FICHIERS + RESEAU
---------------------------------------------------------------------------
function M.saveTable(path, t)
  local tmp = path .. ".tmp"
  local f = fs.open(tmp, "w")
  f.write(textutils.serialize(t))
  f.close()
  if fs.exists(path) then fs.delete(path) end
  fs.move(tmp, path)
end

function M.loadTable(path)
  if not fs.exists(path) then return nil end
  local f = fs.open(path, "r")
  local s = f.readAll()
  f.close()
  return textutils.unserialize(s)
end

function M.openModem()
  local found = false
  for _, side in ipairs(peripheral.getNames()) do
    local isModem
    if peripheral.hasType then isModem = peripheral.hasType(side, "modem")
    else isModem = peripheral.getType(side) == "modem" end
    if isModem then
      if not rednet.isOpen(side) then rednet.open(side) end
      found = true
    end
  end
  if not found then error("Aucun modem trouve", 0) end
end

---------------------------------------------------------------------------
-- UI (leger : tout est dessine dans une window invisible puis affiche)
---------------------------------------------------------------------------
local ui = {}
M.ui = ui

ui.PALETTE = {
  [colors.black]     = 0x111318, -- fond
  [colors.gray]      = 0x2a2e38, -- barres / panneaux
  [colors.lightGray] = 0x8b93a3, -- texte secondaire
  [colors.white]     = 0xe8ecf2,
  [colors.cyan]      = 0x4cc9d6, -- accent
  [colors.blue]      = 0x3b6fd8, -- pluie
  [colors.lightBlue] = 0x56ccf2,
  [colors.purple]    = 0x9b5de5, -- orage
  [colors.yellow]    = 0xf2c94c, -- clair
  [colors.orange]    = 0xf2994a, -- jour
  [colors.brown]     = 0x2c3a78, -- nuit (bleu nuit)
  [colors.red]       = 0xeb5757,
  [colors.lime]      = 0x8bd450,
  [colors.green]     = 0x27ae60,
}

function ui.applyPalette(t)
  if not t.setPaletteColour then return end
  for c, hex in pairs(ui.PALETTE) do pcall(t.setPaletteColour, c, hex) end
end

function ui.resetPalette(t)
  if not t.setPaletteColour or not term.nativePaletteColour then return end
  for c in pairs(ui.PALETTE) do pcall(t.setPaletteColour, c, term.nativePaletteColour(c)) end
end

function ui.fill(t, x, y, w, h, bg)
  t.setBackgroundColor(bg)
  local s = string.rep(" ", w)
  for i = 0, h - 1 do t.setCursorPos(x, y + i); t.write(s) end
end

function ui.text(t, x, y, s, fg, bg)
  t.setCursorPos(x, y)
  if fg then t.setTextColor(fg) end
  if bg then t.setBackgroundColor(bg) end
  t.write(s)
end

function ui.pill(t, x, y, s, fg, bg)
  ui.text(t, x, y, " " .. s .. " ", fg, bg)
  return x + #s + 2
end

function ui.qtyColor(q)
  if q <= M.cfg.MIN_ITEMS then return colors.red
  elseif q <= M.cfg.MIN_PUBLIC then return colors.orange
  elseif q <= 24 then return colors.yellow
  elseif q <= 48 then return colors.lime
  else return colors.green end
end

-- Barre : partie pleine coloree + piste fine "\140" sur le fond
function ui.gauge(t, x, y, w, q, bg)
  local max = M.cfg.MAX_STACK
  local fill = math.floor(math.min(q, max) / max * w + 0.5)
  if q > 0 and fill == 0 then fill = 1 end
  t.setCursorPos(x, y)
  t.setBackgroundColor(ui.qtyColor(q))
  t.write(string.rep(" ", fill))
  t.setBackgroundColor(bg or colors.black)
  t.setTextColor(colors.gray)
  t.write(string.rep("\140", w - fill))
end

function ui.button(t, b, enabled)
  local bg = enabled and b.color or colors.gray
  local fg = enabled and (b.fg or colors.black) or colors.lightGray
  ui.fill(t, b.x, b.y, b.w, b.h, bg)
  local lbl = b.label
  if #lbl > b.w then lbl = lbl:sub(1, b.w) end
  ui.text(t, b.x + math.floor((b.w - #lbl) / 2), b.y + math.floor((b.h - 1) / 2), lbl, fg, bg)
end

function ui.hit(list, x, y)
  for _, b in ipairs(list) do
    if x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h then return b end
  end
end

function ui.weatherInfo(st)
  if st.thunder then return "ORAGE", colors.white, colors.purple
  elseif st.rain then return "PLUIE", colors.white, colors.blue
  else return "CLAIR", colors.black, colors.yellow end
end

function ui.timeInfo(st)
  local hm = textutils.formatTime(st.time or 0, true)
  if #hm < 5 then hm = "0" .. hm end
  if st.night then return "NUIT " .. hm, colors.white, colors.brown end
  return "JOUR " .. hm, colors.black, colors.orange
end

return M
