-- Nitro OS - /init.lua (inicializador, versao CLI / modo texto)
-- Se /nitro/boot.lua existe, inicia o sistema em modo texto.
-- Se nao existe, baixa o boot.lua deste repositorio do GitHub e grava no disco.
-- Funciona com a BIOS padrao do OpenComputers (nao precisa de EEPROM propria).
-- Erros aparecem em texto vermelho com codigo MX-xxx. Enter reinicia.
local BASE = "https://raw.githubusercontent.com/pmiguel10766-stack/Atualizar_Nitro_OS/main/"
local BOOT_URL = BASE .. "nitro/boot.lua"
local BOOT = "/nitro/boot.lua"
local FAILS = "/nitro/falhas.txt"

local cl, cp = component, computer
local function first(t) return cl.list(t)() end

local gpu = first("gpu")
local scr = first("screen")
if gpu and scr then
  gpu = cl.proxy(gpu)
  gpu.bind(scr)
else
  gpu = nil
end

local usub = (unicode and unicode.sub) or string.sub

-- tela de texto simples: uma linha por vez, com rolagem
local W, H, cy = 80, 25, 1
if gpu then
  W, H = gpu.getResolution()
  gpu.setBackground(0x000000)
  gpu.fill(1, 1, W, H, " ")
end

-- escreve uma linha (quebra o texto se for maior que a tela)
local function say(s, color)
  if not gpu then return end
  gpu.setBackground(0x000000)
  gpu.setForeground(color or 0xFFFFFF)
  local text = tostring(s or "")
  local pos, n = 1, (unicode and unicode.len or string.len)(text)
  repeat
    if cy > H then
      gpu.copy(1, 2, W, H - 1, 0, -1)
      gpu.fill(1, H, W, 1, " ")
      cy = H
    end
    gpu.fill(1, cy, W, 1, " ")
    gpu.set(1, cy, usub(text, pos, pos + W - 1))
    cy = cy + 1
    pos = pos + W
  until pos > n
end

-- codigos de erro
local MXMSG = {
  [203] = "Sistema corrompido",
  [204] = "Sistema sem RAM",
  [205] = "Falha ao atualizar",
  [206] = "Problema no boot do sistema",
  [207] = "Problema em app ou usuario",
  [208] = "Erro desconhecido",
}

local function classify(err, default)
  local s = tostring(err):lower()
  if s:find("not enough memory", 1, true) or s:find("out of memory", 1, true) then
    return 204
  end
  return default
end

-- mostra o erro e espera Enter para reiniciar
local function errorScreen(code, detail)
  say("")
  say("ERRO FATAL  MX-" .. code .. "  " .. (MXMSG[code] or MXMSG[208]), 0xFF2D2D)
  say(tostring(detail or ""), 0xA0A0A0)
  say("Pressione Enter para reiniciar.", 0xFFFFFF)
  while true do
    local ev, _, _, c = cp.pullSignal()
    if ev == "key_down" and c == 28 then cp.shutdown(true) end
  end
end

local bootAddr = cp.getBootAddress()
local fs = bootAddr and cl.proxy(bootAddr) or nil

local function readFile(path)
  local hnd = fs.open(path)
  if not hnd then return nil end
  local data = ""
  repeat
    local c = fs.read(hnd, math.huge)
    data = data .. (c or "")
  until not c
  fs.close(hnd)
  return data
end

local function writeText(p, t)
  if not fs then return false end
  fs.makeDirectory(p:match("^(.*)/[^/]+$") or "/")
  local hnd = fs.open(p, "w")
  if not hnd then return false end
  fs.write(hnd, t)
  fs.close(hnd)
  return true
end

local function readNum(p)
  local d = fs and fs.exists(p) and readFile(p)
  return tonumber(d and d:match("%d+") or "") or 0
end

-- roda um codigo Lua; se der erro, mostra a tela de erro
local function run(code, name, runCode)
  local fn, err = load(code, "=" .. name)
  if not fn then errorScreen(203, err) end
  local ok, e = pcall(fn)
  if not ok then errorScreen(classify(e, runCode), e) end
end

local function downloadOnce(url, timeout)
  local net = first("internet")
  if not net then return nil, "Sem Internet Card" end
  net = cl.proxy(net)
  local req, err = net.request(url)
  if not req then return nil, tostring(err) end
  local limit = cp.uptime() + timeout
  local parts = {}
  local ok, e = pcall(function()
    while not req.finishConnect() do
      if cp.uptime() > limit then error("Tempo esgotado", 0) end
      cp.pullSignal(0.05)
    end
    local code = req.response()
    if code and code >= 400 then error("HTTP " .. code, 0) end
    while true do
      local c = req.read(math.huge)
      if not c then break end
      parts[#parts + 1] = c
    end
  end)
  pcall(req.close)
  if not ok then return nil, tostring(e) end
  return table.concat(parts)
end

local function download(url)
  local data, err
  for attempt = 1, 2 do
    data, err = downloadOnce(url, 30)
    if data then return data end
    if tostring(err):find("HTTP 4", 1, true) then break end
  end
  return nil, tostring(err) .. " (" .. url .. ")"
end

say("NITRO OS - inicializando (modo texto)...", 0xA0A0A0)

if fs and fs.exists(BOOT) then
  -- 3 falhas seguidas: o sistema abre em modo de recuperacao (so comandos de reparo)
  local n = readNum(FAILS)
  if n >= 3 then NITRO_RECOVERY = true end
  writeText(FAILS, tostring(n + 1))
  local data = readFile(BOOT)
  if not data then errorScreen(206, BOOT) end
  run(data, "nitro", 206)
  errorScreen(206, "O sistema foi encerrado")
end

if cp.freeMemory() < 20000 then
  errorScreen(204, string.format("RAM livre: %d KB", math.floor(cp.freeMemory() / 1024)))
end

-- nao ha sistema instalado: baixa o boot.lua deste repositorio e grava no disco
say("Baixando o Nitro OS (boot.lua)...", 0xA0A0A0)
local code, err = download(BOOT_URL)
if not code or #code == 0 then
  errorScreen(205, err or BOOT_URL)
end
if fs then
  if not writeText(BOOT, code) then errorScreen(205, "gravar " .. BOOT) end
end
run(code, "nitro", 208)
errorScreen(208, "Sistema encerrado")
