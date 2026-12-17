-- install.lua : verifie le materiel et enregistre le mot de passe
-- A lancer une fois apres "vcsu get requester_master" (PC)
-- ou "vcsu get requester_tablette" (tablette)
local name = pocket and "tablette" or "master"
local prog = "/" .. fs.combine(shell.dir(), name .. ".lua")
local ok = true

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

write("Mot de passe : ")
local pass = read("*")
local f = fs.open("pass.txt", "w")
f.write(pass)
f.close()

print("Pret !")
shell.run(prog)
