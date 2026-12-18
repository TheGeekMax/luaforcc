-- install.lua : verifie le materiel, enregistre le reseau et le mot de passe
-- A lancer une fois apres "vcsu get requester_master" (PC)
-- ou "vcsu get requester_tablette" (tablette)
local name = pocket and "tablette" or "master"
local prog = "/" .. fs.combine(shell.dir(), name .. ".lua")
local ok, f = true, nil

local function check(label, good)
  term.setTextColor(good and colors.lime or colors.red)
  print((good and "[OK] " or "[!!] ") .. label)
  term.setTextColor(colors.white)
  ok = ok and good
end

local function has(side, method)
  local p = peripheral.wrap(side)
  return p ~= nil and p[method] ~= nil
end

print("Installation : " .. name)
check(name .. ".lua", fs.exists(prog))
check("modem sans fil", peripheral.find("modem", function(_, m) return m.isWireless() end) ~= nil)

if not pocket then
  for side, role in pairs({ left = "receiver", right = "sender" }) do
    local found = has(side, "importItem")
    check(side .. " : inventory manager (" .. role .. ")", found)
    if found then
      check(side .. " : memory card", peripheral.call(side, "getOwner") ~= nil)
    end
  end
  check("back : stock ticker", has("back", "requestFiltered"))
end

if not ok then
  print("Corrige les lignes rouges et relance.")
  return
end

-- Un nom par joueur : protocole rednet et adresse des colis.
-- Sur le PC, on propose le proprietaire de la Memory Card.
local default
if not pocket then
  local okOwner, owner = pcall(peripheral.call, "left", "getOwner")
  if okOwner and type(owner) == "string" and not owner:find("%-") then default = owner end
end
local net
repeat
  write("Nom du reseau" .. (default and " [" .. default .. "]" or "") .. " : ")
  net = read():gsub("%s", "")
  if net == "" then net = default or "" end
until net ~= ""
f = fs.open("reseau.txt", "w")
f.write(net)
f.close()
print("Adresse des colis : " .. net)

write("Mot de passe : ")
local pass = read("*")
f = fs.open("pass.txt", "w")
f.write(pass)
f.close()

print("Pret !")
shell.run(prog)
