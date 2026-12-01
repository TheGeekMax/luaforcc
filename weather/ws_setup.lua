-- ws_setup.lua - Weather Shifter : installation d'une machine
-- Ecrit .ws_pass (mots de passe en base64) et, si voulu, startup.lua.

local ws = dofile(fs.combine(fs.getDir(shell.getRunningProgram()), "wslib.lua"))

local ROLES = {
  { name = "master",      run = "ws_master",          p1 = true,  p2 = true  },
  { name = "magicien",    run = "ws_turtle magicien", p1 = true,  p2 = false },
  { name = "dropper",     run = "ws_turtle dropper",  p1 = true,  p2 = false },
  { name = "panel admin", run = "ws_panel",           p1 = false, p2 = true  },
  { name = "panel user",  run = "ws_panel",           p1 = false, p2 = false },
}

local function askPass(label)
  while true do
    write(label .. " : ")
    local a = read("*")
    write("Confirmer : ")
    local b = read("*")
    if a ~= "" and a == b then return a end
    printError("Vide ou different, recommence.")
  end
end

term.clear()
term.setCursorPos(1, 1)
print("=== Weather Shifter : installation ===")
for i, r in ipairs(ROLES) do print(i .. ") " .. r.name) end
local role
repeat
  write("Role : ")
  role = ROLES[tonumber(read())]
until role

local p = {}
if role.p1 then p.pass1 = askPass("pass1 (reseau interne)") end
if role.p2 then p.pass2 = askPass("pass2 (commandes)") end
ws.savePass(p)
print("Mots de passe enregistres dans " .. ws.cfg.PASS_FILE)

-- Si vcsu a deja pose son bloc de demarrage, on n'y touche pas
local managed = false
if fs.exists("/startup.lua") then
  local f = fs.open("/startup.lua", "r")
  managed = (f.readAll() or ""):find(">>> vcsu startup >>>", 1, true) ~= nil
  f.close()
end

if managed then
  print("Demarrage gere par vcsu : redemarre la machine (reboot).")
else
  write("Lancer au demarrage ? (o/n) ")
  if read():lower():sub(1, 1) == "o" then
    local f = fs.open("/startup.lua", "a")
    f.writeLine('shell.run("' .. shell.resolve(role.run:match("^%S+")) .. '"' ..
      (role.run:match("^%S+%s+(.+)$") and (', "' .. role.run:match("^%S+%s+(.+)$") .. '"') or "") .. ')')
    f.close()
    print("Ligne ajoutee a /startup.lua.")
  end
  print("Termine. Lance : " .. role.run)
end
