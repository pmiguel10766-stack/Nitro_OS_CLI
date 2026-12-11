-- Nitro OS - /nitro/boot.lua (versao CLI, so texto)
-- Sem janelas, sem mouse e sem desenho grafico: tudo acontece em linhas de texto.
-- Primeiro boot: nome de usuario e senha opcional. Depois: login e terminal de comandos.
-- Se o sistema falhar 3 vezes seguidas no boot, init.lua marca NITRO_RECOVERY = true
-- e so os comandos de reparo ficam disponiveis.

local cl, cp = component, computer
local VERSION = "2.0"
local CONFIG = "/nitro/config.lua"
local FAILS = "/nitro/falhas.txt"
local ALIASES = "/nitro/aliases.txt"
local BACKUP_DIR = "/backup"
local UPDATE_BASE = "https://raw.githubusercontent.com/pmiguel10766-stack/Atualizar_Nitro_OS/main/"
local UPDATE_MANIFEST = "NitroOS_atualizar.lua"
local APPS_DIRS = { "/apps", "/nitro/apps" }
local MAX_COPY = 300
local MAX_CAT = 400
local RECOVERY = (NITRO_RECOVERY == true)

local ulen = (unicode and unicode.len) or string.len
local usub = (unicode and unicode.sub) or string.sub
local uchar = (unicode and unicode.char) or string.char

local gpuAddr = cl.list("gpu")()
local gpu = gpuAddr and cl.proxy(gpuAddr) or nil
local scrAddr = cl.list("screen")()
if gpu and scrAddr and not gpu.getScreen() then gpu.bind(scrAddr) end
local W, H = 80, 25
if gpu then W, H = gpu.getResolution() end

local fs = cl.proxy(cp.getBootAddress())

local COLOR = {
  bg = 0x000000, text = 0xFFFFFF, dim = 0xA0A0A0, accent = 0xFF2D2D,
  ok = 0x3DDC84, warn = 0xFFB300, err = 0xFF8A8A,
}

---------------------------------------------------------------- tela de texto
local cy = 1 -- proxima linha livre

local function clearScreen()
  if not gpu then return end
  gpu.setBackground(COLOR.bg)
  gpu.setForeground(COLOR.text)
  gpu.fill(1, 1, W, H, " ")
  cy = 1
end

-- rola a tela uma linha para cima quando chega ao fim
local function scrollIfNeeded()
  if cy > H then
    gpu.copy(1, 2, W, H - 1, 0, -1)
    gpu.setBackground(COLOR.bg)
    gpu.fill(1, H, W, 1, " ")
    cy = H
  end
end

-- escreve uma ou mais linhas (quebra linhas longas e aceita \n)
local function println(s, color)
  if not gpu then return end
  s = tostring(s or ""):gsub("\t", "    ")
  gpu.setBackground(COLOR.bg)
  gpu.setForeground(color or COLOR.text)
  for line in (s .. "\n"):gmatch("([^\n]*)\n") do
    local pos, n = 1, ulen(line)
    repeat
      scrollIfNeeded()
      gpu.fill(1, cy, W, 1, " ")
      gpu.set(1, cy, usub(line, pos, pos + W - 1))
      cy = cy + 1
      pos = pos + W
    until pos > n
  end
end

-- le uma linha do teclado. Enter confirma; Esc devolve nil (cancelar).
-- masked = true mostra asteriscos (senhas).
local function readLine(prompt, masked, maxLen)
  if not gpu then
    cp.pullSignal(1)
    return nil
  end
  maxLen = maxLen or 60
  scrollIfNeeded()
  local y = cy
  cy = cy + 1
  local text = ""
  local function draw()
    local shown = masked and string.rep("*", ulen(text)) or text
    local s = prompt .. shown .. "_"
    local n = ulen(s)
    if n > W then s = usub(s, n - W + 1) end
    gpu.setBackground(COLOR.bg)
    gpu.setForeground(COLOR.text)
    gpu.fill(1, y, W, 1, " ")
    gpu.set(1, y, s)
  end
  draw()
  while true do
    local ev, _, char, code = cp.pullSignal()
    if ev == "key_down" then
      if code == 28 or code == 156 then
        return text
      elseif code == 1 then
        return nil
      elseif code == 14 then
        if ulen(text) > 0 then text = usub(text, 1, ulen(text) - 1) end
        draw()
      elseif char and char >= 32 and char ~= 127 and ulen(text) < maxLen then
        text = text .. uchar(char)
        draw()
      end
    end
  end
end

---------------------------------------------------------------- arquivos do disco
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

-- grava sem checar protecao (uso do sistema: configuracao, atualizador)
local function writeText(path, text)
  local dir = path:match("^(.*)/[^/]+$")
  if dir and dir ~= "" then fs.makeDirectory(dir) end
  local hnd = fs.open(path, "w")
  if not hnd then return false, "nao foi possivel abrir " .. path end
  fs.write(hnd, text)
  fs.close(hnd)
  return true
end

---------------------------------------------------------------- senha e configuracao
-- hash simples, so para nao guardar a senha em texto puro (nao e seguranca real)
local function hash(s)
  s = "nitro:" .. s
  local x = 5381
  for i = 1, #s do x = (x * 33 + s:byte(i)) % 4294967296 end
  return string.format("%08x", x)
end

local configBad = false

local function loadConfig()
  if not fs.exists(CONFIG) then return nil end
  local data = readFile(CONFIG)
  local f = data and load(data, "=config", "t", {})
  if f then
    local ok, cfg = pcall(f)
    if ok and type(cfg) == "table" and cfg.user then return cfg end
  end
  configBad = true
  return nil
end

local function saveConfig(cfg)
  local hashText = cfg.hash and string.format("%q", cfg.hash) or "nil"
  writeText(CONFIG, string.format("return {user=%q,lang=1,hash=%s}", cfg.user, hashText))
end

local PASS = { fails = 0, untilT = 0, penalty = 5 }

local function passLockLeft()
  return math.max(0, math.floor(PASS.untilT - cp.uptime()))
end

local function passWrong()
  PASS.fails = PASS.fails + 1
  if PASS.fails % 3 == 0 then
    PASS.untilT = cp.uptime() + PASS.penalty * 60
    PASS.penalty = math.min(30, PASS.penalty * 2)
  end
end

-- primeiro boot: nome de usuario e senha opcional
local function setup()
  clearScreen()
  println("NITRO OS " .. VERSION .. " - configuracao inicial", COLOR.accent)
  println("")
  local user
  while not user or user == "" do
    user = readLine("Nome de usuario: ")
    if user then
      user = (user:gsub("^%s+", ""):gsub("%s+$", ""))
      if user == "" then println("Digite um nome.", COLOR.err) end
    end
  end
  local h = nil
  println("Senha (opcional; Enter pula):", COLOR.dim)
  while true do
    local p1 = readLine("Senha: ", true)
    if not p1 or p1 == "" then break end
    local p2 = readLine("Repita a senha: ", true)
    if p1 == p2 then
      h = hash(p1)
      break
    end
    println("As senhas nao conferem. Tente de novo.", COLOR.err)
  end
  return { user = user, lang = 1, hash = h }
end

local function login(cfg)
  local wrong = false
  while true do
    println("")
    println("Digite a senha de " .. cfg.user .. ".", COLOR.text)
    local lk = passLockLeft()
    if lk > 0 then
      println(string.format("Bloqueado por %d min depois de 3 senhas erradas.", math.ceil(lk / 60)), COLOR.err)
      while passLockLeft() > 0 do cp.pullSignal(1) end
      wrong = false
    else
      if wrong then
        println(string.format("Senha incorreta. Restam %d tentativa(s).", 3 - (PASS.fails % 3)), COLOR.err)
      end
      local pass = readLine("Senha: ", true)
      if pass and hash(pass) == cfg.hash then
        PASS.fails = 0
        return
      end
      if pass then
        wrong = true
        passWrong()
      end
    end
  end
end

---------------------------------------------------------------- rede (HTTP do GitHub)
local function httpGet(url, timeout)
  local addr = cl.list("internet")()
  if not addr then return nil, "sem Internet Card" end
  local net = cl.proxy(addr)
  local req, err = net.request(url)
  if not req then return nil, tostring(err) end
  local limit = cp.uptime() + (timeout or 20)
  local data = ""
  local ok, e = pcall(function()
    while not req.finishConnect() do
      if cp.uptime() > limit then error("tempo esgotado", 0) end
      cp.pullSignal(0.05)
    end
    local code = req.response()
    if code and code >= 400 then error("HTTP " .. code, 0) end
    while true do
      local chunk = req.read(math.huge)
      if not chunk then break end
      data = data .. chunk
    end
  end)
  pcall(req.close)
  if not ok then return nil, tostring(e) end
  return data
end

---------------------------------------------------------------- textos (portugues)
local langs = {
  { name = "Português", t = {
    steps = { "Idioma", "Usuário", "Senha" },
    userTitle = "Criar usuário",
    userAsk = "Nome de usuário:",
    userEmpty = "Digite um nome",
    prepHello = "Olá, %s",
    prepPreparing = "Estamos preparando tudo para você",
    prepMinutes = "Isso pode levar alguns minutos.",
    prepWarn = "Aviso: Não desligue o computador",
    passTitle = "Senha (opcional)",
    passAsk = "Senha (Enter para pular):",
    passConfirm = "Repita a senha:",
    passMismatch = "As senhas não são iguais",
    keysInput = "Enter OK    Esc Voltar",
    loginTitle = "Entrar",
    loginHello = "Olá, %s",
    loginAsk = "Senha:",
    loginWrong = "Senha incorreta",
    loginKeys = "Enter Entrar",
    welcome = "Bem-vindo, %s!",
    ready = "O Nitro OS está pronto.",
    cont = " Enter  Continuar ",
    empty = "Nenhum app instalado ainda",
    hint = "Clique em ◆ Nitro para abrir o Menu",
    soon = "Em breve",
    mFiles = "Arquivos",
    mEditor = "Editor de Texto",
    mCalc = "Calculadora",
    mMonitor = "Monitor do Sistema",
    mNotes = "Notas",
    mPrinter = "Impressora 3D",
    mRestart = "Reiniciar",
    mShutdown = "Desligar",
    ram = "RAM",
    energy = "Energia",
    uptime = "Tempo ligado",
    bUp = "↑ Subir",
    bOpen = "Abrir",
    bRename = "Renomear",
    bDelete = "Excluir",
    bBack = "Voltar",
    bYes = "Sim",
    bNo = "Não",
    bOk = "OK",
    bCancel = "Cancelar",
    emptyDir = "(pasta vazia)",
    confirmDel = "Excluir %s?  [S/N]",
    sysWarn = "SISTEMA: %s - excluir mesmo assim?  [S/N]",
    sysLocked = "Arquivo do sistema: não pode renomear",
    renamePrompt = "Novo nome:",
    deleted = "Excluído",
    renamed = "Renomeado",
    nameExists = "Esse nome já existe",
    nameBad = "Nome inválido",
    binaryFile = "Arquivo binário, não dá para mostrar",
    errPrefix = "Erro: ",
    truncated = "(arquivo cortado)",
    calcErr = "Erro",
    loadSys = "Carregando sistema...",
    loadRead = "Lendo configuração...",
    loadApply = "Aplicando tema e idioma...",
    loadCheck = "Verificando",
    loadWall = "Verificando papéis de parede...",
    loadMissing = "Arquivos ausentes no sistema: %d",
    loadUser = "Carregando usuário...",
    loadDesk = "Preparando a área de trabalho...",
    loadDone = "Pronto!",
    loaded = "Carregado",
    errTitle = "ERRO FATAL DO SISTEMA",
    errTitleApp = "ERRO NO SISTEMA",
    errContinue = "Enter Continuar",
    errRestart = "Enter Reiniciar",
    e203 = "Sistema corrompido",
    e204 = "Sistema sem RAM",
    e205 = "Falha ao atualizar",
    e206 = "Problema no boot do sistema",
    e207 = "Problema em app ou usuário",
    e208 = "Erro desconhecido",
    e209 = "Falha na interface (GUI)",
    e210 = "Falha no kernel",
    e211 = "Possivel virus no sistema",
    wifi = "Rede",
    wifiType = "Tipo",
    wifiStatus = "Status",
    wifiOk = "Conectado",
    wifiWarn = "Placa sem HTTP",
    wifiNone = "Sem placa de rede",
    wifiWireless = "Sem fio ativo, sem Internet Card",
    wifiWired = "Rede local, sem internet",
    wifiTest = "Testar conexão",
    wifiTesting = "Testando...",
    wifiTestOk = "Conexão OK (%s)",
    wifiTestFail = "Falhou: %s",
    wifiRange = "Alcance do sinal",
    wifiNoCard = "Sem Internet Card",
    mSettings = "Configurações",
    xNew = "Novo",
    xNewNote = "Nova",
    xSave = "Salvar",
    xNoName = "(sem nome)",
    xPathAsk = "Abrir arquivo:",
    xSaveAsk = "Salvar como:",
    xUnsaved = "Alterações não salvas! Feche de novo",
    xDiscard = "Descartar alterações? [S/N]",
    xTooBig = "Arquivo grande demais (máx. 16 KB)",
    xNotFound = "Arquivo não encontrado",
    xIsDir = "Isso é uma pasta",
    xPos = "Ln %d, Col %d   (%d linhas)",
    xSaved = "Salvo!",
    xNoteAsk = "Nome da nota:",
    xNoNotes = "(nenhuma nota ainda)",
    xNoteDel = "Excluir a nota %s? [S/N]",
    pNone = "Impressora 3D não encontrada",
    pHint = "Conecte uma impressora 3D ao computador",
    pState = "Estado",
    pIdle = "Ociosa",
    pBusy = "Imprimindo",
    pModel = "Modelo",
    pTex = "Textura",
    pQty = "Qtd",
    pPrint = "Imprimir",
    pStarted = "Impressão iniciada!",
    pFail = "Falhou: %s",
    pCube = "Cubo",
    pPillar = "Pilar",
    pSlab = "Placa",
    pStairs = "Escada",
    pStone = "Pedra",
    pCobble = "Pedreg.",
    pWood = "Madeira",
    pIron = "Ferro",
    sLang = "Idioma",
    sTheme = "Tema",
    sUser = "Usuário",
    sPass = "Senha",
    sStatus = "Estado do Sistema",
    sAbout = "Sobre",
    sThemeRed = "Vermelho Nitro",
    sThemeBlue = "Azul",
    sThemePurple = "Roxo",
    sThemeHalloween = "Halloween",
    sThemeNatal = "Natal",
    sNewUser = "Novo nome de usuário:",
    sCurPass = "Senha atual:",
    sNewPass = "Nova senha (vazio = sem senha):",
    sRepeat = "Repita a nova senha:",
    sWrongPass = "Senha atual incorreta",
    sPassSet = "Senha alterada",
    sPassOff = "Senha removida",
    sUserSet = "Usuário alterado",
    sPassOn = "(com senha)",
    sPassNone = "(sem senha)",
    sFree = "RAM livre",
    sNet = "Internet",
    sTestNet = "Testar internet",
    sTesting = "Testando...",
    sTitle = "CONFIGURAÇÕES",
    sVersion = "Versão %s",
    sFor = "Para OpenComputers",
    sEdition = "Edição",
    sUpdate = "Atualizar Nitro OS",
    sWallpaper = "Trocar fundo",
    uTitle = "Atualizar Nitro OS",
    uInstalled = "Versão instalada",
    uOnline = "Versão no GitHub",
    uCheck = "Verificar atualização",
    uNow = "Atualizar agora",
    uRestart = "Reiniciar",
    uChecking = "Verificando...",
    uUpToDate = "Seu Nitro OS está atualizado",
    uAvailable = "Atualização disponível!",
    uDownloading = "Baixando %d/%d: %s",
    uApplying = "Aplicando a atualização...",
    uDone = "Atualizado! Reinicie o computador",
    uFail = "Falhou: %s",
    uBadManifest = "NitroOS_atualizar.lua inválido",
    uLowRam = "Pouca RAM livre para atualizar",
    wTitle = "Trocar fundo",
    wDefault = "Padrão (logo Nitro)",
    wNone = "Preto (sem imagem)",
    wImage = "Imagem",
    wVideo = "Vídeo (quadros)",
    wApplied = "Fundo aplicado",
    wHint = "Clique ou Enter para aplicar",
    mGitDown = "GitDown",
    gUrl = "Link do GitHub (cole com o botão do meio):",
    gDownload = "Baixar",
    gOpenFolder = "Pasta",
    gRun = "Executar",
    gRunSafe = "Restrito",
    gBadUrl = "Link inválido (use um link do GitHub)",
    gDownloading = "Baixando... %d KB",
    gSaved = "Salvo em %s",
    gEmpty = "(pasta /Download vazia)",
    gNeedLua = "Só arquivos .lua podem ser executados",
    gWarn1 = "ATENÇÃO: este modo tem acesso TOTAL ao computador.",
    gWarn2 = "Só execute arquivos em que você confia.",
    gRunAnyway = "Executar mesmo assim",
    gOutput = "Resultado de %s",
    gDelAsk = "Excluir %s? Não dá para desfazer [S/N]",
    gFail = "Falhou: %s",
    gTooBig = "Arquivo grande demais (máx. 128 KB)",
    gNoOutput = "(terminou sem mostrar nada)",
    gRunErr = "Erro: %s",
    gSafeNote = "Restrito: sem acesso ao computador",
    gBack = "Voltar",
    mAntivirus = "Antivírus",
    mStore = "AppStore",
    stTitle = "NITRO APPSTORE",
    stLoading = "Carregando lista de apps...",
    stEmpty = "Nenhum app na lista",
    stInstall = "Instalar",
    stInstalling = "Baixando %s...",
    stScan = "Analisando %s...",
    stSaved = "Instalado em /apps/%s",
    stDanger = "BLOQUEADO: análise perigosa (%d/100)",
    stWarn = "Análise suspeita (%d/100). Instalar mesmo assim?",
    stYes = "Instalar",
    mMyApps = "Meus Apps",
    maTitle = "Apps instalados (/apps)",
    maEmpty = "(nenhum app instalado)",
    maHint = "Instale pela AppStore ou copie para /apps",
    maBlocked = "BLOQUEADO pelo Antivírus (%d/100)",
    maRunErr = "Erro: %s",
    maOutput = "Saída de %s",
    maDelAsk = "Excluir o app %s? [S/N]",
    fxHome = "Este Computador",
    fxFolders = "Pastas",
    fxDrives = "Unidades",
    fxDl = "Downloads",
    fxNotes = "Notas",
    fxApps = "Apps",
    fxWalls = "Fundos",
    fxRoot = "Raiz do disco",
    fxBoot = "(sistema)",
    fxRO = "(somente leitura)",
    fxROMsg = "Disco somente leitura",
    fxItems = "%d itens",
    fxSel = "%d selecionado",
    fxMove = "Mover",
    fxPaste = "Colar aqui",
    fxMoving = "Mover '%s': abra a pasta de destino e clique em Colar aqui",
    fxMoved = "Movido!",
    fxCopying = "Copiando %s...",
    fxExists = "Já existe no destino",
    fxSame = "Já está nesta pasta",
    fxIntoSelf = "Uma pasta não pode ir para dentro dela mesma",
    fxFree = "%s livres de %s",
    fxOpenFirst = "Abra uma pasta primeiro",
    fxCreate = "+ Criar",
    fxCreatePrompt = "Nome do novo arquivo:",
    fxCreated = "Criado",
    xLib = "Biblioteca",
    xInsert = "Inserir",
    xLibEmpty = "Biblioteca vazia (pasta /nitro/biblioteca)",
    xInserted = "Trecho inserido",
    svTitle = "Segurança do Nitro OS",
    svVirusT = "Vírus e ameaças",
    svAccT = "Conta",
    svNetT = "Rede e firewall",
    svAppsT = "Controle de apps",
    svIntT = "Integridade",
    svPerfT = "Desempenho",
    svNoAction = "Nenhuma ação necessária",
    svNoScan = "Nenhum scan ainda",
    svThreat = "%d perigoso(s)",
    svSusp = "%d suspeito(s)",
    svScanned = "%d arquivo(s)",
    svPassOn = "Senha ativa",
    svPassOff = "Sem senha",
    svNetOk = "Internet pronta",
    svNetWarn = "Sem HTTP ativo",
    svNetNone = "Sem placa de rede",
    svTestNet = "Clique para testar",
    svAppsCount = "%d app(s)",
    svAppsBad = "%d com alerta",
    svIntOk = "Arquivos do sistema OK",
    svIntNone = "Clique para verificar",
    svIntBad = "%d com problema",
    svRam = "RAM livre: %d KB",
    svBtnFolders = "Pastas",
    svBtnApps = "Apps",
    svBtnCheck = "Sistema",
    svBtnHist = "Histórico",
    svDone = "Análise concluída",
    svNoLog = "Histórico vazio",
    svNote = "Análise sob demanda, não proteção contínua. Indício, não prova.",
    mRedeLocal = "Rede Local",
    rlSearch = "Procurar",
    rlSearching = "Procurando computadores...",
    rlNoCard = "Sem Wireless Network Card",
    rlMsg = "Mensagem",
    rlFile = "Arquivo",
    rlNoPeers = "Nenhum computador por perto (clique em Procurar)",
    rlFrom = "%s: %s",
    rlNewMsg = "Nova mensagem recebida",
    rlAsk = "%s quer enviar %s (%s)",
    rlAccept = "Aceitar",
    rlReject = "Recusar",
    rlSending = "Enviando %d/%d...",
    rlSent = "Enviado",
    rlTooBig = "Arquivo grande demais (máx. 128 KB)",
    rlPickFile = "Escolha um arquivo de /Download",
    rlNoDownloads = "(pasta /Download vazia)",
    rlNeedPeer = "Escolha um computador da lista",
    rlInput = "Mensagem:",
    rlRecv = "Recebido: %s",
    rlBlocked = "Bloqueado pelo antivírus: %s",
    rlIncomplete = "Arquivo incompleto: %s",
    rlStrength = "Alcance: %d",
    rlSend = "Enviar",
    edCopied = "Copiado",
    mEditorLua = "Editor Lua",
    sSaverT = "Protetor de tela",
    sSaverOff = "Desligado",
    sSaverRain = "Chuva de caracteres",
    sSaverBlack = "Tela preta",
    ramLow = "RAM baixa: feche apps para evitar travamento",
    ramOpenFail = "RAM insuficiente para abrir o app",
    uBackup = "Criando backup do sistema...",
    uBackupFail = "Backup nao criado",
    cNetApps = "Apps com acesso à rede",
    cNetCount = "%d app(s) permitido(s)",
    netRevoked = "Permissoes de rede removidas",
    permTitle = "Permissao de rede",
    permAsk = "O app \"%s\" (%s) quer usar a rede sem fio (porta 4343).",
    permKeys = "[S] Permitir sempre  [U] Uma vez  [N] Bloquear  [Esc] Recusar",
    permAskNet = "O app \"%s\" (%s) quer usar a rede sem fio (porta 4343).",
    permAskFiles = "O app \"%s\" (%s) quer criar arquivos novos em /.",
    permAskDoor = "O app \"%s\" (%s) quer usar a porta %s da rede sem fio.",
    permAskWired = "O app \"%s\" (%s) quer usar a porta %s da rede com fio.",
    bSave = "Salvar",
    mLock = "Bloquear",
    lkPress = "Pressione uma tecla ou clique para entrar",
    lkEnter = "Digite a senha",
    lkWrong = "Senha incorreta",
    lkAuto = "Bloquear após",
    lkNever = "Nunca",
    lkMin = "%d min",
    lkEsc = "Esc voltar",
    loginLeft = "Senha incorreta. Restam %d tentativas antes do bloqueio",
    loginLocked = "Bloqueado por muitas tentativas: aguarde %d min",
    rlAll = "Todos na rede",
    rlYou = "Você",
    rlEmptyChat = "Nenhuma mensagem ainda",
    rlComputers = "Computadores",
    rlPlaceholder = "Digite uma mensagem...",
    asTabHome = "Início",
    asTabApps = "Apps",
    asTabUpdate = "Atualizar",
    asTabRemove = "Remover",
    asCatAll = "Tudo",
    asCatGames = "Jogos",
    asCatTools = "Ferramentas",
    asCatSystem = "Sistema",
    asCatEdu = "Educação",
    asSearch = "Pesquisar...",
    asInstall = "Instalar",
    asInstalled = "Instalado",
    asUpdateBtn = "Atualizar",
    asRemoveBtn = "Remover",
    asPrev = "< Ant",
    asNext = "Prox >",
    asPage = "Página %d de %d",
    asNone = "Nenhum app aqui",
    asReload = "Recarregar",
    asRemoved = "Removido: %s",
    edPasted = "Colado",
    cSys = "Sistema",
    cNet = "Rede",
    cLook = "Personalização",
    cApps = "Aplicativos",
    cAcc = "Contas",
    cTime = "Hora e idioma",
    cPriv = "Privacidade",
    cUpd = "Atualização",
    cLocal = "Rede Local",
    cLocalHint = "Procurar e enviar",
    cClock = "Data e hora",
    cHidden = "Ícones ocultos",
    cHiddenStatus = "%d oculto(s)",
    cSecLog = "Histórico de segurança",
    cShownOk = "Ícones mostrados",
    ctxOpen = "Abrir",
    ctxHide = "Ocultar (remove o ícone só da tela, não apaga nada)",
    ctxShortcut = "Criar atalho",
    ctxWhere = "Abrir local do arquivo",
    ctxShowHidden = "Mostrar ícones ocultos",
    mTerm = "Terminal",
    tmHelp = "Comandos: help ls cd pwd cat tail mkdir touch echo rm cp mv date net ping apps history install mem uptime ver clear exit",
    tmVer = "Nitro OS %s - Terminal seguro",
    tmNoCmd = "Comando desconhecido: %s  (digite help)",
    tmNoFile = "Não encontrado: %s",
    tmIsDir = "É uma pasta: %s",
    tmNoDir = "Pasta não encontrada: %s",
    tmUsage = "Uso: %s <nome>",
    tmBadName = "Nome inválido",
    tmCatBig = "(mostrando só os primeiros 2 KB)",
    tmBin = "(arquivo binário)",
    tmDone = "Feito.",
    tmProt = "Protegido: %s",
    tmCopied = "Copiado",
    tmMoved = "Movido",
    tmWritten = "Gravado",
    tmNoApp = "App não encontrado: %s",
    tmInstalling = "Instalando %s...",
    tmInstalled = "Instalado: %s",
    tmBlocked = "Bloqueado pelo antivírus (%d/100)",
    tmSuspect = "Suspeito (%d/100). Instale pela AppStore para confirmar.",
    tmNetState = "Internet: %s",
    tmPingOk = "Resposta em %s",
    tmHistEmpty = "(sem histórico)",
    stNo = "Não",
    stRefresh = "Atualizar",
    stRefreshing = "Atualizando a lista...",
    stRefreshed = "Lista atualizada (%d)",
    stBad = "Lista inválida (app/apps.lua)",
    stSyntax = "Código Lua inválido",
    stFail = "Falhou: %s",
    stRepo = "github.com/pmiguel10766-stack/nitro-appstore",
    avPath = "Arquivo para analisar:",
    avScan = "Analisar",
    avFiles = "Arquivos em /Download",
    avSafe = "SEGURO",
    avWarn = "SUSPEITO",
    avDanger = "PERIGOSO",
    avVerdict = "Veredito: %s (%d/100)",
    avWarnLine = "Análise: %s (%d/100)",
    avNone = "Nenhum indício encontrado",
    avNote = "Só lê o texto do código, não executa nada. Não é garantia.",
    avNoFile = "Arquivo não encontrado",
    avBig = "Arquivo grande demais para analisar",
    avScanned = "Análise de %s",
    avLineWord = "linha",
    avCatWipe = "APAGAR",
    avCatCrash = "TRAVAR",
    avCatSpy = "ESPIONAR",
    avCatWorm = "ESPALHAR",
    avCatHide = "ESCONDER",
    avRRemove = "apaga arquivos do sistema",
    avREeprom = "mexe na EEPROM",
    avRWipeLoop = "lista a raiz e apaga",
    avRInit = "reescreve o init.lua",
    avRLoop = "laço sem pausa",
    avRRep = "texto gigante (string.rep)",
    avRSpy = "lê dados e usa internet",
    avRHost = "fala com site fora do GitHub",
    avRNet = "usa internet",
    avRWorm = "envia por rede e se instala",
    avRLoad = "executa texto como código",
    avRObf = "texto muito codificado",
    avRLong = "linha muito longa",
    avRB64 = "texto parece codificado",
  } },
  { name = "English", t = {
    steps = { "Language", "User", "Password" },
    userTitle = "Create user",
    userAsk = "Username:",
    userEmpty = "Type a name",
    prepHello = "Hello, %s",
    prepPreparing = "We are getting everything ready for you",
    prepMinutes = "This may take a few minutes.",
    prepWarn = "Warning: Do not turn off the computer",
    passTitle = "Password (optional)",
    passAsk = "Password (Enter to skip):",
    passConfirm = "Repeat the password:",
    passMismatch = "Passwords do not match",
    keysInput = "Enter OK    Esc Back",
    loginTitle = "Sign in",
    loginHello = "Hello, %s",
    loginAsk = "Password:",
    loginWrong = "Wrong password",
    loginKeys = "Enter Sign in",
    welcome = "Welcome, %s!",
    ready = "Nitro OS is ready.",
    cont = " Enter  Continue ",
    empty = "No apps installed yet",
    hint = "Click ◆ Nitro to open the Menu",
    soon = "Coming soon",
    mFiles = "Files",
    mEditor = "Text Editor",
    mCalc = "Calculator",
    mMonitor = "System Monitor",
    mNotes = "Notes",
    mPrinter = "3D Printer",
    mRestart = "Restart",
    mShutdown = "Shut down",
    ram = "RAM",
    energy = "Energy",
    uptime = "Uptime",
    bUp = "↑ Up",
    bOpen = "Open",
    bRename = "Rename",
    bDelete = "Delete",
    bBack = "Back",
    bYes = "Yes",
    bNo = "No",
    bOk = "OK",
    bCancel = "Cancel",
    emptyDir = "(empty folder)",
    confirmDel = "Delete %s?  [Y/N]",
    sysWarn = "SYSTEM: %s - delete anyway?  [Y/N]",
    sysLocked = "System file: cannot be renamed",
    renamePrompt = "New name:",
    deleted = "Deleted",
    renamed = "Renamed",
    nameExists = "That name already exists",
    nameBad = "Invalid name",
    binaryFile = "Binary file, cannot display",
    errPrefix = "Error: ",
    truncated = "(file truncated)",
    calcErr = "Error",
    loadSys = "Loading system...",
    loadRead = "Reading settings...",
    loadApply = "Applying theme and language...",
    loadCheck = "Checking",
    loadWall = "Checking wallpapers...",
    loadMissing = "Missing system files: %d",
    loadUser = "Loading user...",
    loadDesk = "Preparing the desktop...",
    loadDone = "Done!",
    loaded = "Loaded",
    errTitle = "FATAL SYSTEM ERROR",
    errTitleApp = "SYSTEM ERROR",
    errContinue = "Enter Continue",
    errRestart = "Enter Restart",
    e203 = "System corrupted",
    e204 = "System out of RAM",
    e205 = "Update failed",
    e206 = "System boot problem",
    e207 = "App or user problem",
    e208 = "Unknown error",
    e209 = "Interface (GUI) failure",
    e210 = "Kernel failure",
    e211 = "Possible virus in the system",
    wifi = "Network",
    wifiType = "Type",
    wifiStatus = "Status",
    wifiOk = "Connected",
    wifiWarn = "Card without HTTP",
    wifiNone = "No network card",
    wifiWireless = "Wireless on, no Internet Card",
    wifiWired = "Local network, no internet",
    wifiTest = "Test connection",
    wifiTesting = "Testing...",
    wifiTestOk = "Connection OK (%s)",
    wifiTestFail = "Failed: %s",
    wifiRange = "Signal range",
    wifiNoCard = "No Internet Card",
    mSettings = "Settings",
    xNew = "New",
    xNewNote = "New",
    xSave = "Save",
    xNoName = "(no name)",
    xPathAsk = "Open file:",
    xSaveAsk = "Save as:",
    xUnsaved = "Unsaved changes! Close again",
    xDiscard = "Discard changes? [Y/N]",
    xTooBig = "File too large (max. 16 KB)",
    xNotFound = "File not found",
    xIsDir = "That is a folder",
    xPos = "Ln %d, Col %d   (%d lines)",
    xSaved = "Saved!",
    xNoteAsk = "Note name:",
    xNoNotes = "(no notes yet)",
    xNoteDel = "Delete note %s? [Y/N]",
    pNone = "3D printer not found",
    pHint = "Connect a 3D printer to the computer",
    pState = "Status",
    pIdle = "Idle",
    pBusy = "Printing",
    pModel = "Model",
    pTex = "Texture",
    pQty = "Qty",
    pPrint = "Print",
    pStarted = "Printing started!",
    pFail = "Failed: %s",
    pCube = "Cube",
    pPillar = "Pillar",
    pSlab = "Slab",
    pStairs = "Stairs",
    pStone = "Stone",
    pCobble = "Cobble",
    pWood = "Wood",
    pIron = "Iron",
    sLang = "Language",
    sTheme = "Theme",
    sUser = "User",
    sPass = "Password",
    sStatus = "System Status",
    sAbout = "About",
    sThemeRed = "Nitro Red",
    sThemeBlue = "Blue",
    sThemePurple = "Purple",
    sThemeHalloween = "Halloween",
    sThemeNatal = "Christmas",
    sNewUser = "New username:",
    sCurPass = "Current password:",
    sNewPass = "New password (empty = none):",
    sRepeat = "Repeat the new password:",
    sWrongPass = "Wrong current password",
    sPassSet = "Password changed",
    sPassOff = "Password removed",
    sUserSet = "Username changed",
    sPassOn = "(set)",
    sPassNone = "(none)",
    sFree = "Free RAM",
    sNet = "Internet",
    sTestNet = "Test internet",
    sTesting = "Testing...",
    sTitle = "SETTINGS",
    sVersion = "Version %s",
    sFor = "For OpenComputers",
    sEdition = "Edition",
    sUpdate = "Update Nitro OS",
    sWallpaper = "Change wallpaper",
    uTitle = "Update Nitro OS",
    uInstalled = "Installed version",
    uOnline = "Version on GitHub",
    uCheck = "Check for updates",
    uNow = "Update now",
    uRestart = "Restart",
    uChecking = "Checking...",
    uUpToDate = "Your Nitro OS is up to date",
    uAvailable = "Update available!",
    uDownloading = "Downloading %d/%d: %s",
    uApplying = "Applying the update...",
    uDone = "Updated! Restart the computer",
    uFail = "Failed: %s",
    uBadManifest = "NitroOS_atualizar.lua is invalid",
    uLowRam = "Not enough free RAM to update",
    wTitle = "Change wallpaper",
    wDefault = "Default (Nitro logo)",
    wNone = "Black (no image)",
    wImage = "Image",
    wVideo = "Video (frames)",
    wApplied = "Wallpaper applied",
    wHint = "Click or Enter to apply",
    mGitDown = "GitDown",
    gUrl = "GitHub link (paste with middle click):",
    gDownload = "Download",
    gOpenFolder = "Folder",
    gRun = "Run",
    gRunSafe = "Restricted",
    gBadUrl = "Invalid link (use a GitHub link)",
    gDownloading = "Downloading... %d KB",
    gSaved = "Saved to %s",
    gEmpty = "(/Download folder is empty)",
    gNeedLua = "Only .lua files can be run",
    gWarn1 = "WARNING: this mode has FULL access to the computer.",
    gWarn2 = "Only run files you trust.",
    gRunAnyway = "Run anyway",
    gOutput = "Result of %s",
    gDelAsk = "Delete %s? This cannot be undone [Y/N]",
    gFail = "Failed: %s",
    gTooBig = "File too large (max. 128 KB)",
    gNoOutput = "(finished without output)",
    gRunErr = "Error: %s",
    gSafeNote = "Restricted: no access to the computer",
    gBack = "Back",
    mAntivirus = "Antivirus",
    mStore = "AppStore",
    stTitle = "NITRO APPSTORE",
    stLoading = "Loading app list...",
    stEmpty = "No apps in the list",
    stInstall = "Install",
    stInstalling = "Downloading %s...",
    stScan = "Scanning %s...",
    stSaved = "Installed to /apps/%s",
    stDanger = "BLOCKED: dangerous analysis (%d/100)",
    stWarn = "Suspicious analysis (%d/100). Install anyway?",
    stYes = "Install",
    mMyApps = "My Apps",
    maTitle = "Installed apps (/apps)",
    maEmpty = "(no apps installed)",
    maHint = "Install from the AppStore or copy to /apps",
    maBlocked = "BLOCKED by the Antivirus (%d/100)",
    maRunErr = "Error: %s",
    maOutput = "Output of %s",
    maDelAsk = "Delete the app %s? [Y/N]",
    fxHome = "This Computer",
    fxFolders = "Folders",
    fxDrives = "Drives",
    fxDl = "Downloads",
    fxNotes = "Notes",
    fxApps = "Apps",
    fxWalls = "Wallpapers",
    fxRoot = "Disk root",
    fxBoot = "(system)",
    fxRO = "(read-only)",
    fxROMsg = "Read-only disk",
    fxItems = "%d items",
    fxSel = "%d selected",
    fxMove = "Move",
    fxPaste = "Paste here",
    fxMoving = "Move '%s': open the destination folder and click Paste here",
    fxMoved = "Moved!",
    fxCopying = "Copying %s...",
    fxExists = "Already exists in the destination",
    fxSame = "Already in this folder",
    fxIntoSelf = "A folder cannot go inside itself",
    fxFree = "%s free of %s",
    fxOpenFirst = "Open a folder first",
    fxCreate = "+ New",
    fxCreatePrompt = "New file name:",
    fxCreated = "Created",
    xLib = "Library",
    xInsert = "Insert",
    xLibEmpty = "Library is empty (folder /nitro/biblioteca)",
    xInserted = "Snippet inserted",
    svTitle = "Nitro OS Security",
    svVirusT = "Virus & threats",
    svAccT = "Account",
    svNetT = "Network",
    svAppsT = "App control",
    svIntT = "Integrity",
    svPerfT = "Performance",
    svNoAction = "No action needed",
    svNoScan = "No scan yet",
    svThreat = "%d dangerous",
    svSusp = "%d suspicious",
    svScanned = "%d file(s)",
    svPassOn = "Password on",
    svPassOff = "No password",
    svNetOk = "Internet ready",
    svNetWarn = "HTTP not enabled",
    svNetNone = "No network card",
    svTestNet = "Click to test",
    svAppsCount = "%d app(s)",
    svAppsBad = "%d flagged",
    svIntOk = "System files OK",
    svIntNone = "Click to check",
    svIntBad = "%d with issues",
    svRam = "Free RAM: %d KB",
    svBtnFolders = "Folders",
    svBtnApps = "Apps",
    svBtnCheck = "System",
    svBtnHist = "History",
    svDone = "Scan finished",
    svNoLog = "History is empty",
    svNote = "On-demand scan, not continuous protection. Indication, not proof.",
    mRedeLocal = "Local Network",
    rlSearch = "Search",
    rlSearching = "Searching for computers...",
    rlNoCard = "No Wireless Network Card",
    rlMsg = "Message",
    rlFile = "File",
    rlNoPeers = "No computers nearby (click Search)",
    rlFrom = "%s: %s",
    rlNewMsg = "New message received",
    rlAsk = "%s wants to send %s (%s)",
    rlAccept = "Accept",
    rlReject = "Reject",
    rlSending = "Sending %d/%d...",
    rlSent = "Sent",
    rlTooBig = "File too large (max. 128 KB)",
    rlPickFile = "Pick a file from /Download",
    rlNoDownloads = "(/Download is empty)",
    rlNeedPeer = "Pick a computer from the list",
    rlInput = "Message:",
    rlRecv = "Received: %s",
    rlBlocked = "Blocked by antivirus: %s",
    rlIncomplete = "Incomplete file: %s",
    rlStrength = "Range: %d",
    rlSend = "Send",
    edCopied = "Copied",
    mEditorLua = "Lua Editor",
    sSaverT = "Screensaver",
    sSaverOff = "Off",
    sSaverRain = "Character rain",
    sSaverBlack = "Black screen",
    ramLow = "Low RAM: close apps to avoid freezing",
    ramOpenFail = "Not enough RAM to open the app",
    uBackup = "Creating system backup...",
    uBackupFail = "Backup not created",
    cNetApps = "Apps with network access",
    cNetCount = "%d app(s) allowed",
    netRevoked = "Network permissions removed",
    permTitle = "Network permission",
    permAsk = "App \"%s\" (%s) wants to use the wireless network (port 4343).",
    permKeys = "[S] Always  [U] Once  [N] Block  [Esc] Refuse",
    permAskNet = "App \"%s\" (%s) wants to use the wireless network (port 4343).",
    permAskFiles = "App \"%s\" (%s) wants to create new files in /.",
    permAskDoor = "App \"%s\" (%s) wants to use network port %s.",
    permAskWired = "App \"%s\" (%s) wants to use wired network port %s.",
    bSave = "Save",
    mLock = "Lock",
    lkPress = "Press a key or click to sign in",
    lkEnter = "Enter password",
    lkWrong = "Wrong password",
    lkAuto = "Lock after",
    lkNever = "Never",
    lkMin = "%d min",
    lkEsc = "Esc back",
    loginLeft = "Wrong password. %d attempts left before lock",
    loginLocked = "Locked after too many attempts: wait %d min",
    rlAll = "All in network",
    rlYou = "You",
    rlEmptyChat = "No messages yet",
    rlComputers = "Computers",
    rlPlaceholder = "Type a message...",
    asTabHome = "Home",
    asTabApps = "Apps",
    asTabUpdate = "Update",
    asTabRemove = "Remove",
    asCatAll = "All",
    asCatGames = "Games",
    asCatTools = "Tools",
    asCatSystem = "System",
    asCatEdu = "Education",
    asSearch = "Search...",
    asInstall = "Install",
    asInstalled = "Installed",
    asUpdateBtn = "Update",
    asRemoveBtn = "Remove",
    asPrev = "< Prev",
    asNext = "Next >",
    asPage = "Page %d of %d",
    asNone = "No apps here",
    asReload = "Reload",
    asRemoved = "Removed: %s",
    edPasted = "Pasted",
    cSys = "System",
    cNet = "Network",
    cLook = "Personalization",
    cApps = "Apps",
    cAcc = "Accounts",
    cTime = "Time & language",
    cPriv = "Privacy",
    cUpd = "Update",
    cLocal = "Local network",
    cLocalHint = "Search and send",
    cClock = "Date & time",
    cHidden = "Hidden icons",
    cHiddenStatus = "%d hidden",
    cSecLog = "Security history",
    cShownOk = "Icons shown",
    ctxOpen = "Open",
    ctxHide = "Hide (removes the icon from the screen only, deletes nothing)",
    ctxShortcut = "Create shortcut",
    ctxWhere = "Open file location",
    ctxShowHidden = "Show hidden icons",
    mTerm = "Terminal",
    tmHelp = "Commands: help ls cd pwd cat tail mkdir touch echo rm cp mv date net ping apps history install mem uptime ver clear exit",
    tmVer = "Nitro OS %s - Safe Terminal",
    tmNoCmd = "Unknown command: %s  (type help)",
    tmNoFile = "Not found: %s",
    tmIsDir = "It is a folder: %s",
    tmNoDir = "Folder not found: %s",
    tmUsage = "Usage: %s <name>",
    tmBadName = "Invalid name",
    tmCatBig = "(showing only the first 2 KB)",
    tmBin = "(binary file)",
    tmDone = "Done.",
    tmProt = "Protected: %s",
    tmCopied = "Copied",
    tmMoved = "Moved",
    tmWritten = "Written",
    tmNoApp = "App not found: %s",
    tmInstalling = "Installing %s...",
    tmInstalled = "Installed: %s",
    tmBlocked = "Blocked by antivirus (%d/100)",
    tmSuspect = "Suspicious (%d/100). Install from the AppStore to confirm.",
    tmNetState = "Internet: %s",
    tmPingOk = "Reply in %s",
    tmHistEmpty = "(no history)",
    stNo = "No",
    stRefresh = "Refresh",
    stRefreshing = "Refreshing the list...",
    stRefreshed = "List refreshed (%d)",
    stBad = "Invalid list (app/apps.lua)",
    stSyntax = "Invalid Lua code",
    stFail = "Failed: %s",
    stRepo = "github.com/pmiguel10766-stack/nitro-appstore",
    avPath = "File to analyze:",
    avScan = "Analyze",
    avFiles = "Files in /Download",
    avSafe = "SAFE",
    avWarn = "SUSPICIOUS",
    avDanger = "DANGEROUS",
    avVerdict = "Verdict: %s (%d/100)",
    avWarnLine = "Analysis: %s (%d/100)",
    avNone = "No signs found",
    avNote = "Only reads the code text, runs nothing. Not a guarantee.",
    avNoFile = "File not found",
    avBig = "File too large to analyze",
    avScanned = "Analysis of %s",
    avLineWord = "line",
    avCatWipe = "WIPE",
    avCatCrash = "CRASH",
    avCatSpy = "SPY",
    avCatWorm = "SPREAD",
    avCatHide = "HIDE",
    avRRemove = "deletes system files",
    avREeprom = "touches the EEPROM",
    avRWipeLoop = "lists the root and deletes",
    avRInit = "rewrites init.lua",
    avRLoop = "loop without pause",
    avRRep = "huge text (string.rep)",
    avRSpy = "reads data and uses internet",
    avRHost = "talks to a non-GitHub site",
    avRNet = "uses internet",
    avRWorm = "sends over network and installs itself",
    avRLoad = "runs text as code",
    avRObf = "heavily encoded text",
    avRLong = "very long line",
    avRB64 = "text looks encoded",
  } },
}

local T = langs[1].t

---------------------------------------------------------------- antivirus (analise estatica, sem executar)
local AV_MAX = 131072
local AV_RULES = {
  remove_root = { cat = "avCatWipe", pts = 40, label = "avRRemove" },
  eeprom = { cat = "avCatWipe", pts = 40, label = "avREeprom" },
  wipeloop = { cat = "avCatWipe", pts = 40, label = "avRWipeLoop" },
  initw = { cat = "avCatWipe", pts = 35, label = "avRInit" },
  loop = { cat = "avCatCrash", pts = 30, label = "avRLoop" },
  rep = { cat = "avCatCrash", pts = 25, label = "avRRep" },
  spyfile = { cat = "avCatSpy", pts = 45, label = "avRSpy" },
  host = { cat = "avCatSpy", pts = 25, label = "avRHost" },
  net = { cat = "avCatSpy", pts = 5, label = "avRNet" },
  worm = { cat = "avCatWorm", pts = 45, label = "avRWorm" },
  load = { cat = "avCatHide", pts = 10, label = "avRLoad" },
  obf = { cat = "avCatHide", pts = 25, label = "avRObf" },
  long = { cat = "avCatHide", pts = 10, label = "avRLong" },
  b64 = { cat = "avCatHide", pts = 15, label = "avRB64" },
}

local AV_OK_HOSTS = {
  ["github.com"] = true, ["www.github.com"] = true,
  ["raw.githubusercontent.com"] = true, ["api.github.com"] = true,
}

local function countMatches(l, pattern)
  local _, n = l:gsub(pattern, "")
  return n
end

local function trimText(s)
  return (s:match("^%s*(.-)%s*$"))
end

-- o "while true" tem alguma pausa (pullSignal, sleep, yield...) dentro do proprio bloco?
local function avBlockHasPause(clean, start)
  local depth = 0
  local last = math.min(#clean, start + 300)
  for j = start, last do
    local l = clean[j]:lower()
    if l:find("pullsignal", 1, true) or l:find("sleep", 1, true) or l:find("yield", 1, true)
        or l:find("event.pull", 1, true) then
      return true
    end
    depth = depth + countMatches(l, "%f[%w_]function%f[^%w_]") + countMatches(l, "%f[%w_]if%f[^%w_]")
      + countMatches(l, "%f[%w_]do%f[^%w_]") + countMatches(l, "%f[%w_]repeat%f[^%w_]")
      - countMatches(l, "%f[%w_]end%f[^%w_]") - countMatches(l, "%f[%w_]until%f[^%w_]")
    if j > start and depth <= 0 then return false end
  end
  return false
end

local function avScan(text)
  local raw, clean = {}, {}
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    raw[#raw + 1] = line
    clean[#clean + 1] = (line:gsub("%-%-.*$", ""))
  end

  local found, order = {}, {}
  local function hit(rule, ln, snippet)
    local f = found[rule]
    if not f then
      f = { items = {} }
      found[rule] = f
      order[#order + 1] = rule
    end
    if #f.items < 3 then f.items[#f.items + 1] = { line = ln, text = snippet } end
  end

  local lowerAll = table.concat(clean, "\n"):lower()
  local usesNet = lowerAll:find("internet", 1, true) ~= nil
  local usesModem = (lowerAll:find("modem", 1, true) or lowerAll:find("tunnel", 1, true)) ~= nil
  local readsFiles = (lowerAll:find("fs.open", 1, true) or lowerAll:find("io.open", 1, true)
    or lowerAll:find("readfile", 1, true) or lowerAll:find(".read", 1, true)) ~= nil
  local escapes = countMatches(lowerAll, "\\%d%d%d")
  local firstSecret, firstNet, firstListRoot, firstSend

  for i, line in ipairs(clean) do
    local l = line:lower()
    if l ~= "" then
      local r = trimText(raw[i])
      if l:find("remove", 1, true) and (l:find("[\"']/[\"']") or l:find("/init.lua", 1, true)
          or l:find("/nitro", 1, true) or l:find("/boot", 1, true)) then
        hit("remove_root", i, r)
      end
      if l:find("eeprom", 1, true) and (l:find("%.set%s*%(") or l:find("makereadonly", 1, true)) then
        hit("eeprom", i, r)
      end
      if l:find("/init.lua", 1, true) and (l:find("open%s*%(") or l:find("rename%s*%("))
          and (l:find("[\"']w[\"']") or l:find("[\"']wb[\"']") or l:find("rename", 1, true)) then
        hit("initw", i, r)
      end
      if (l:find("string.rep", 1, true) or l:find(":rep", 1, true))
          and (l:find("%d%d%d%d%d%d%d") or l:find("math.huge", 1, true) or l:find("1e[6-9]")) then
        hit("rep", i, r)
      end
      for host in l:gmatch("https?://([%w%.%-]+)") do
        if not AV_OK_HOSTS[host] then hit("host", i, host) end
      end
      if l:find("%f[%w_]load%s*%(") or l:find("loadstring", 1, true) or l:find("dofile", 1, true) then
        hit("load", i, r)
      end
      if #raw[i] > 500 then hit("long", i, usub(r, 1, 50) .. "...") end
      for s in line:gmatch("[\"']([A-Za-z0-9+/=]+)[\"']") do
        if #s >= 80 then hit("b64", i, usub(s, 1, 30) .. "...") end
      end
      if not firstSecret and (l:find("senha", 1, true) or l:find("password", 1, true)
          or l:find("token", 1, true) or l:find("config.lua", 1, true) or l:find("api_key", 1, true)) then
        firstSecret = i
      end
      if not firstNet and l:find("internet", 1, true) then firstNet = i end
      if not firstListRoot and l:find("list%s*%(%s*[\"']/[\"']%s*%)") then firstListRoot = i end
      if not firstSend and (l:find("broadcast", 1, true) or l:find(".send", 1, true)) then
        firstSend = i
      end
      if l:find("while%s+true%s+do") and not avBlockHasPause(clean, i) then
        hit("loop", i, r)
      end
    end
  end

  if firstSecret and usesNet and readsFiles then
    hit("spyfile", firstSecret, trimText(raw[firstSecret]))
  end
  if usesNet and not found.spyfile and not found.host then
    hit("net", firstNet or 1, trimText(raw[firstNet or 1] or ""))
  end
  if firstListRoot and lowerAll:find("remove", 1, true) then
    hit("wipeloop", firstListRoot, trimText(raw[firstListRoot]))
  end
  if usesModem and firstSend
      and (lowerAll:find("autorun", 1, true) or lowerAll:find("init.lua", 1, true)) then
    hit("worm", firstSend, trimText(raw[firstSend]))
  end
  if found.load and (lowerAll:find("string.char", 1, true) or escapes >= 20) then
    hit("obf", found.load.items[1].line, "string.char / \\ddd")
  end

  table.sort(order, function(a, b) return AV_RULES[a].pts > AV_RULES[b].pts end)
  local score, entries = 0, {}
  for _, rule in ipairs(order) do
    local def = AV_RULES[rule]
    score = score + def.pts
    for _, it in ipairs(found[rule].items) do
      entries[#entries + 1] = {
        cat = def.cat, label = def.label, line = it.line, text = it.text, pts = def.pts,
      }
    end
  end
  if score > 100 then score = 100 end
  local verdict = "safe"
  if score >= 50 then
    verdict = "danger"
  elseif score >= 20 then
    verdict = "warn"
  end
  return { score = score, verdict = verdict, entries = entries }
end

---------------------------------------------------------------- caminhos
local cwd = "/"
local hist = {}
local ALIAS = {}
local CFG = nil
local NEEDS_RESTART = false

local function trim(s)
  local t = tostring(s or "")
  t = t:gsub("^%s+", "")
  t = t:gsub("%s+$", "")
  return t
end

-- resolve "..", "." e barras duplas
local function normalize(path)
  local parts = {}
  for seg in path:gmatch("[^/]+") do
    if seg == ".." then
      if #parts > 0 then table.remove(parts) end
    elseif seg ~= "." then
      parts[#parts + 1] = seg
    end
  end
  return "/" .. table.concat(parts, "/")
end

local function resolve(arg)
  arg = arg or ""
  if arg == "" then return cwd end
  if arg:sub(1, 1) == "/" then return normalize(arg) end
  return normalize(cwd .. "/" .. arg)
end

local function child(dir, name)
  return normalize(dir .. "/" .. name)
end

-- partes do sistema que nao podem ser alteradas pelos comandos
local function isProt(path)
  return path == "/nitro" or path:sub(1, 7) == "/nitro/" or path == "/init.lua"
end

local function fmtSize(n)
  n = n or 0
  if n < 1024 then return n .. " B" end
  if n < 1048576 then return string.format("%.1f KB", n / 1024) end
  return string.format("%.1f MB", n / 1048576)
end

local function splitLines(data)
  if data:sub(-1) == "\n" then data = data:sub(1, -2) end
  if data == "" then return {} end
  local t = {}
  for line in (data .. "\n"):gmatch("(.-)\r?\n") do t[#t + 1] = line end
  return t
end

-- grava arquivo do usuario (bloqueia pastas protegidas)
local function writeFile(path, content)
  if isProt(path) then return false, "arquivo protegido do sistema" end
  if fs.isDirectory(path) then return false, "e uma pasta" end
  return writeText(path, content)
end

-- copia arquivo ou pasta inteira (limite de itens para nao travar)
local function copyTree(src, dst, counter)
  counter.n = counter.n + 1
  if counter.n > MAX_COPY then return false, "muitos arquivos (limite " .. MAX_COPY .. ")" end
  if fs.isDirectory(src) then
    fs.makeDirectory(dst)
    for _, n in ipairs(fs.list(src) or {}) do
      local ok, e = copyTree(child(src, n), child(dst, n), counter)
      if not ok then return false, e end
    end
    return true
  end
  local data = readFile(src)
  if not data then return false, "nao foi possivel ler " .. src end
  return writeText(dst, data)
end

local function removeTree(path)
  if fs.isDirectory(path) then
    for _, n in ipairs(fs.list(path) or {}) do
      removeTree(child(path, n))
    end
  end
  fs.remove(path)
end

local function err(msg)
  println(msg, COLOR.err)
end

---------------------------------------------------------------- apelidos
local function loadAliases()
  ALIAS = {}
  local data = readFile(ALIASES)
  if not data then return end
  for line in data:gmatch("[^\n]+") do
    local n, c = line:match("^(%S+)%s+(.+)$")
    if n then ALIAS[n] = c end
  end
end

local function saveAliases()
  local lines = {}
  for n, c in pairs(ALIAS) do lines[#lines + 1] = n .. " " .. c end
  table.sort(lines)
  writeText(ALIASES, table.concat(lines, "\n") .. (#lines > 0 and "\n" or ""))
end

---------------------------------------------------------------- atualizacao
local function parseManifest(data)
  local f = load(data, "=update", "t", {})
  if not f then return nil end
  local ok, m = pcall(f)
  if not ok or type(m) ~= "table" then return nil end
  if type(m.version) ~= "string" or type(m.files) ~= "table" then return nil end
  if #m.files == 0 or #m.files > 120 then return nil end
  for _, path in ipairs(m.files) do
    if type(path) ~= "string" or path:find("..", 1, true) or path:sub(1, 1) == "/"
        or not path:match("^[%w_%-%./]+$") then
      return nil
    end
  end
  return m
end

local function checkFile(path, data)
  if #data == 0 or data:sub(1, 3) == "404" then return "vazio/404" end
  if path:sub(-4) == ".lua" and not load(data, "=" .. path) then return "codigo invalido" end
  return nil
end

local function removeNew(files)
  for _, path in ipairs(files) do pcall(fs.remove, "/" .. path .. ".new") end
end

local function rollback(swapped)
  for _, path in ipairs(swapped) do
    local t = "/" .. path
    local d = readFile(BACKUP_DIR .. "/" .. path)
    if d then writeText(t, d) end
    pcall(fs.remove, t .. ".bak")
  end
end

-- baixa e confere tudo antes; depois faz backup em /backup e troca os arquivos
local function applyUpdate(m)
  if cp.freeMemory() < 40000 then return false, "RAM insuficiente" end
  local files = m.files
  println("Baixando " .. #files .. " arquivos...", COLOR.dim)
  for i, path in ipairs(files) do
    println(string.format("[%d/%d] %s", i, #files, path), COLOR.dim)
    local data, e = httpGet(UPDATE_BASE .. path, 25)
    local bad = (not data and ("falha: " .. tostring(e))) or checkFile(path, data)
    if bad then
      removeNew(files)
      return false, path .. ": " .. bad
    end
    if not writeText("/" .. path .. ".new", data) then
      removeNew(files)
      return false, "gravar " .. path
    end
  end

  local need = 0
  for _, path in ipairs(files) do
    local t = "/" .. path
    if fs.exists(t) then need = need + (fs.size(t) or 0) end
  end
  local free = (fs.spaceTotal() or 0) - (fs.spaceUsed() or 0)
  if free < need * 2 + 20000 then
    removeNew(files)
    return false, "pouco espaco livre"
  end
  fs.makeDirectory(BACKUP_DIR)
  for _, path in ipairs(files) do
    local t = "/" .. path
    if fs.exists(t) then
      local d = readFile(t)
      if not d or not writeText(BACKUP_DIR .. "/" .. path, d) then
        removeNew(files)
        return false, "backup de " .. path
      end
    end
  end

  local swapped = {}
  for _, path in ipairs(files) do
    local t = "/" .. path
    if fs.exists(t) then
      pcall(fs.remove, t .. ".bak")
      pcall(fs.rename, t, t .. ".bak")
    end
    pcall(fs.rename, t .. ".new", t)
    if not fs.exists(t) then
      if fs.exists(t .. ".bak") then pcall(fs.rename, t .. ".bak", t) end
      rollback(swapped)
      removeNew(files)
      return false, path .. ": trocar"
    end
    swapped[#swapped + 1] = path
  end
  for _, path in ipairs(files) do pcall(fs.remove, "/" .. path .. ".bak") end
  return true
end

local function checkUpdate()
  local data, e = httpGet(UPDATE_BASE .. UPDATE_MANIFEST, 15)
  if not data then return nil, "sem conexao (" .. tostring(e) .. ")" end
  local m = parseManifest(data)
  if not m then return nil, "manifesto invalido" end
  return m
end

---------------------------------------------------------------- apps instalados
local function listApps(dir)
  local out = {}
  if not fs.isDirectory(dir) then return out end
  for _, n in ipairs(fs.list(dir) or {}) do
    if n:sub(-1) == "/" then
      local app = dir .. "/" .. n:sub(1, -2) .. "/app.lua"
      if fs.exists(app) then out[#out + 1] = app end
    elseif n:sub(-4) == ".lua" then
      out[#out + 1] = dir .. "/" .. n
    end
  end
  return out
end

local function appInfo(path)
  local data = readFile(path) or ""
  local name = data:match("%-%- name:%s*([^\n]+)")
    or path:match("([^/]+)/app%.lua$") or path:match("([^/]+)%.lua$")
  local desc = data:match("%-%- desc:%s*([^\n]+)") or ""
  return trim(name), trim(desc)
end

---------------------------------------------------------------- comandos
local cmds = {}

local HELP = {
  { "ajuda", "mostra esta lista" },
  { "ls [pasta]", "lista arquivos e pastas" },
  { "cd <pasta>", "entra em uma pasta (cd .. volta)" },
  { "pwd", "mostra a pasta atual" },
  { "cat <arquivo>", "mostra o conteudo de um arquivo" },
  { "tail <arquivo> [n]", "mostra as ultimas n linhas (padrao 10)" },
  { "editar <arquivo>", "editor: :w salva, :q sai, :l lista, :d N apaga" },
  { "echo <texto> [> ou >> arq]", "mostra texto ou grava em arquivo" },
  { "touch <arquivo>", "cria arquivo vazio" },
  { "mkdir <pasta>", "cria pasta" },
  { "cp <origem> <destino>", "copia arquivo ou pasta" },
  { "mv <origem> <destino>", "move ou renomeia" },
  { "rm <caminho>", "apaga arquivo ou pasta (pede confirmacao)" },
  { "sistema", "versao, memoria, energia e tempo ligado" },
  { "net", "mostra as placas de rede" },
  { "ping", "testa a conexao com o GitHub" },
  { "apps", "lista os apps instalados em /apps" },
  { "antivirus <arquivo>", "analisa um .lua sem executar" },
  { "atualizar [verificar]", "verifica e instala a versao nova" },
  { "senha", "troca a senha" },
  { "alias [nome comando]", "cria ou lista atalhos (unalias apaga)" },
  { "history", "mostra os comandos digitados" },
  { "limpar", "limpa a tela" },
  { "reiniciar / desligar", "reinicia ou desliga o computador" },
}

cmds.ajuda = function()
  println("Comandos do Nitro OS (modo texto):", COLOR.accent)
  for _, h in ipairs(HELP) do
    println(string.format("  %-24s %s", h[1], h[2]))
  end
end

cmds.sistema = function()
  println("Nitro OS " .. VERSION .. " (modo texto)", COLOR.accent)
  println("Usuario: " .. (CFG and CFG.user or "-"))
  println(string.format("RAM livre: %s de %s", fmtSize(cp.freeMemory()), fmtSize(cp.totalMemory())))
  println(string.format("Energia: %d / %d", math.floor(cp.energy()), math.floor(cp.maxEnergy())))
  println(string.format("Disco livre: %s", fmtSize((fs.spaceTotal() or 0) - (fs.spaceUsed() or 0))))
  println(string.format("Tempo ligado: %d s", math.floor(cp.uptime())))
end

cmds.limpar = function()
  clearScreen()
end

cmds.pwd = function()
  println(cwd)
end

cmds.ls = function(arg, rest)
  local path = resolve(rest)
  if not fs.exists(path) then return err("Nao existe: " .. path) end
  if not fs.isDirectory(path) then
    return println(path .. "  (" .. fmtSize(fs.size(path)) .. ")")
  end
  local names = fs.list(path) or {}
  table.sort(names)
  if #names == 0 then return println("(pasta vazia)", COLOR.dim) end
  for _, n in ipairs(names) do
    if n:sub(-1) == "/" then
      println(n, COLOR.accent)
    else
      println(string.format("%-28s %10s", n, fmtSize(fs.size(child(path, n)))))
    end
  end
end

cmds.cd = function(arg, rest)
  local target = (rest == "") and "/" or resolve(rest)
  if not fs.exists(target) or not fs.isDirectory(target) then
    return err("Pasta nao encontrada: " .. target)
  end
  cwd = target
end

cmds.cat = function(arg, rest)
  if rest == "" then return err("Uso: cat <arquivo>") end
  local path = resolve(rest)
  if not fs.exists(path) or fs.isDirectory(path) then return err("Arquivo nao encontrado: " .. path) end
  local lines = splitLines(readFile(path) or "")
  for i = 1, math.min(#lines, MAX_CAT) do println(lines[i]) end
  if #lines > MAX_CAT then println("... (" .. (#lines - MAX_CAT) .. " linhas nao mostradas)", COLOR.dim) end
end

cmds.tail = function(arg, rest)
  if rest == "" then return err("Uso: tail <arquivo> [linhas]") end
  local f, num = rest:match("^(.-)%s+(%d+)$")
  local path = resolve(f or rest)
  if not fs.exists(path) or fs.isDirectory(path) then return err("Arquivo nao encontrado: " .. path) end
  local lines = splitLines(readFile(path) or "")
  local k = tonumber(num) or 10
  for i = math.max(1, #lines - k + 1), #lines do println(lines[i]) end
end

cmds.echo = function(arg, rest)
  local text, mode, target = rest, nil, nil
  local a, b = rest:match("^(.-)%s*>>%s*(%S+)$")
  if a then
    text, mode, target = a, "a", b
  else
    a, b = rest:match("^(.-)%s*>%s*(%S+)$")
    if a then text, mode, target = a, "w", b end
  end
  if not mode then return println(text) end
  local path = resolve(target)
  local old = ""
  if mode == "a" and fs.exists(path) and not fs.isDirectory(path) then old = readFile(path) or "" end
  local ok, e = writeFile(path, old .. text .. "\n")
  if not ok then err("Nao gravou: " .. tostring(e)) end
end

cmds.touch = function(arg, rest)
  if rest == "" then return err("Uso: touch <arquivo>") end
  local path = resolve(rest)
  if fs.exists(path) then return end
  local ok, e = writeFile(path, "")
  if not ok then err("Nao criou: " .. tostring(e)) end
end

cmds.mkdir = function(arg, rest)
  if rest == "" then return err("Uso: mkdir <pasta>") end
  local path = resolve(rest)
  if isProt(path) then return err("Pasta protegida do sistema.") end
  if fs.exists(path) then return err("Ja existe: " .. path) end
  fs.makeDirectory(path)
end

cmds.cp = function(arg, rest)
  local a, b = rest:match("^(%S+)%s+(%S+)$")
  if not a then return err("Uso: cp <origem> <destino>") end
  local src, dst = resolve(a), resolve(b)
  if not fs.exists(src) then return err("Nao existe: " .. src) end
  if fs.isDirectory(dst) then dst = child(dst, src:match("([^/]+)$")) end
  if isProt(dst) then return err("Destino protegido do sistema.") end
  if fs.exists(dst) then return err("Ja existe: " .. dst) end
  local ok, e = copyTree(src, dst, { n = 0 })
  if not ok then return err("Falha ao copiar: " .. tostring(e)) end
  println("Copiado para " .. dst, COLOR.ok)
end

cmds.mv = function(arg, rest)
  local a, b = rest:match("^(%S+)%s+(%S+)$")
  if not a then return err("Uso: mv <origem> <destino>") end
  local src, dst = resolve(a), resolve(b)
  if isProt(src) or isProt(dst) then return err("Arquivo protegido do sistema.") end
  if not fs.exists(src) then return err("Nao existe: " .. src) end
  if fs.isDirectory(dst) then dst = child(dst, src:match("([^/]+)$")) end
  if fs.exists(dst) then return err("Ja existe: " .. dst) end
  pcall(fs.rename, src, dst)
  if not fs.exists(dst) then
    local ok, e = copyTree(src, dst, { n = 0 })
    if not ok then return err("Falha ao mover: " .. tostring(e)) end
    removeTree(src)
  end
  println("Movido para " .. dst, COLOR.ok)
end

cmds.rm = function(arg, rest)
  if rest == "" then return err("Uso: rm <caminho>") end
  local path = resolve(rest)
  if path == "/" then return err("Nao e possivel apagar a raiz.") end
  if isProt(path) then return err("Arquivo protegido do sistema.") end
  if not fs.exists(path) then return err("Nao existe: " .. path) end
  if fs.isDirectory(path) then
    local r = readLine("Apagar a pasta " .. path .. " e tudo dentro? (s/N): ")
    if not r or r:lower() ~= "s" then return println("Cancelado.", COLOR.dim) end
  end
  local ok, e = pcall(removeTree, path)
  if not ok then return err("Falha ao apagar: " .. tostring(e)) end
  println("Apagado: " .. path, COLOR.ok)
end

cmds.editar = function(arg, rest)
  if rest == "" then return err("Uso: editar <arquivo>") end
  local path = resolve(rest)
  if isProt(path) then return err("Arquivo protegido do sistema.") end
  if fs.isDirectory(path) then return err("E uma pasta.") end
  local lines = {}
  if fs.exists(path) then lines = splitLines(readFile(path) or "") end
  println("Editando " .. path .. " (" .. #lines .. " linhas)", COLOR.accent)
  println(":w salva   :q sai sem salvar   :l lista   :d N apaga a linha N   Esc cancela", COLOR.dim)
  while true do
    local line = readLine("  ", false, 200)
    if line == nil then return println("Saiu sem salvar.", COLOR.dim) end
    if line:sub(1, 1) == ":" then
      local c, n = line:match("^:(%a)%s*(%d*)$")
      if c == "w" then
        local ok, e = writeFile(path, table.concat(lines, "\n") .. (#lines > 0 and "\n" or ""))
        if ok then return println("Salvo: " .. path, COLOR.ok) end
        return err("Nao salvou: " .. tostring(e))
      elseif c == "q" then
        return println("Saiu sem salvar.", COLOR.dim)
      elseif c == "l" then
        for i, l in ipairs(lines) do println(string.format("%4d| %s", i, l)) end
      elseif c == "d" then
        local k = tonumber(n)
        if k and lines[k] then
          table.remove(lines, k)
          println("Linha " .. k .. " apagada.", COLOR.dim)
        else
          err("Uso: :d N")
        end
      else
        err("Comando desconhecido. Use :w, :q, :l ou :d N.")
      end
    else
      lines[#lines + 1] = line
    end
  end
end

cmds.antivirus = function(arg, rest)
  if rest == "" then return err("Uso: antivirus <arquivo.lua>") end
  local path = resolve(rest)
  if not fs.exists(path) or fs.isDirectory(path) then return err(T.avNoFile .. " (" .. path .. ")") end
  if fs.size(path) > AV_MAX then return err(T.avBig) end
  local data = readFile(path) or ""
  if data:find("\0", 1, true) then return err(T.binaryFile) end
  local rep = avScan(data)
  local names = { safe = T.avSafe, warn = T.avWarn, danger = T.avDanger }
  local colors = { safe = COLOR.ok, warn = COLOR.warn, danger = COLOR.err }
  println(string.format(T.avVerdict, names[rep.verdict], rep.score), colors[rep.verdict])
  local isSystem = path == "/init.lua" or path:sub(1, 7) == "/nitro/" or path == "/nitro"
  if rep.verdict == "danger" and isSystem then
    println("MX-211  " .. T.e211 .. " (" .. path .. ")", COLOR.err)
  end
  if #rep.entries == 0 then println(T.avNone, COLOR.dim) end
  for _, e in ipairs(rep.entries) do
    local snippet = e.text
    if ulen(snippet) > 60 then snippet = usub(snippet, 1, 60) .. "..." end
    local col = (e.pts >= 30) and COLOR.err or ((e.pts >= 10) and COLOR.warn or COLOR.dim)
    println(string.format("[%s] %s (%s %d): %s", T[e.cat], T[e.label], T.avLineWord, e.line, snippet), col)
  end
  println(T.avNote, COLOR.dim)
end

cmds.apps = function()
  local found = 0
  for _, dir in ipairs(APPS_DIRS) do
    for _, path in ipairs(listApps(dir)) do
      local name, desc = appInfo(path)
      found = found + 1
      println(string.format("%-18s %s", name, desc), COLOR.text)
      println("  " .. path, COLOR.dim)
    end
  end
  if found == 0 then println("Nenhum app instalado.", COLOR.dim) end
  println("Obs.: apps graficos nao rodam no modo texto.", COLOR.dim)
end

cmds.net = function()
  local inet = cl.list("internet")()
  println("Internet Card: " .. (inet and "instalada" or "nao encontrada"), inet and COLOR.ok or COLOR.err)
  local any = false
  for addr in cl.list("modem") do
    any = true
    local p = cl.proxy(addr)
    local wireless = p.isWireless and p.isWireless()
    println(string.format("Modem %s  %s", addr:sub(1, 8), wireless and "sem fio" or "com fio"))
  end
  if not any then println("Nenhum modem (placa de rede) encontrado.", COLOR.dim) end
end

cmds.ping = function()
  println("Testando conexao com o GitHub...", COLOR.dim)
  local data, e = httpGet(UPDATE_BASE .. UPDATE_MANIFEST, 10)
  if data then
    println("Conectado (" .. #data .. " bytes recebidos).", COLOR.ok)
  else
    err("Sem conexao: " .. tostring(e))
  end
end

cmds.atualizar = function(arg)
  println("Verificando atualizacao...", COLOR.dim)
  local m, e = checkUpdate()
  if not m then return err("Erro: " .. e) end
  println("Versao instalada: " .. VERSION .. "    Versao no GitHub: " .. m.version)
  if m.version == VERSION then return println("Ja esta atualizado.", COLOR.ok) end
  if arg == "verificar" then return println("Digite 'atualizar' para instalar.", COLOR.warn) end
  local r = readLine("Instalar agora? (s/N): ")
  if not r or r:lower() ~= "s" then return println("Cancelado.", COLOR.dim) end
  local ok, why = applyUpdate(m)
  if not ok then return err("Falha ao atualizar (MX-205): " .. tostring(why)) end
  NEEDS_RESTART = true
  println("Atualizado para " .. m.version .. ". Digite 'reiniciar' para usar a versao nova.", COLOR.ok)
end

cmds.senha = function()
  if CFG.hash then
    local cur = readLine("Senha atual: ", true)
    if not cur then return end
    if hash(cur) ~= CFG.hash then return err("Senha incorreta.") end
  end
  local p1 = readLine("Nova senha (Enter remove a senha): ", true)
  if p1 == nil then return end
  if p1 == "" then
    CFG.hash = nil
    saveConfig(CFG)
    return println("Senha removida.", COLOR.ok)
  end
  local p2 = readLine("Repita a nova senha: ", true)
  if p1 ~= p2 then return err("As senhas nao conferem.") end
  CFG.hash = hash(p1)
  saveConfig(CFG)
  println("Senha alterada.", COLOR.ok)
end

cmds.alias = function(arg, rest)
  if rest == "" then
    local any = false
    for n, c in pairs(ALIAS) do
      println(n .. " = " .. c)
      any = true
    end
    if not any then println("Nenhum apelido.", COLOR.dim) end
    return
  end
  local n, c = rest:match("^(%S+)%s+(.+)$")
  if not n then return err("Uso: alias <nome> <comando>") end
  n = n:lower()
  if cmds[n] then return err("Esse nome ja e um comando do sistema.") end
  ALIAS[n] = c
  saveAliases()
end

cmds.unalias = function(arg, rest)
  local n = rest:lower()
  if ALIAS[n] then
    ALIAS[n] = nil
    saveAliases()
    println("Apelido removido.", COLOR.ok)
  else
    err("Apelido nao existe.")
  end
end

cmds.history = function()
  for i, l in ipairs(hist) do println(string.format("%4d  %s", i, l)) end
end

cmds.reiniciar = function()
  println("Reiniciando...", COLOR.dim)
  cp.shutdown(true)
end

cmds.desligar = function()
  println("Desligando...", COLOR.dim)
  cp.shutdown(false)
end

-- comandos liberados no modo de recuperacao (3 falhas seguidas no boot)
local RECOVERY_CMDS = {
  ajuda = true, sistema = true, limpar = true, pwd = true, ls = true, cd = true,
  cat = true, tail = true, net = true, ping = true, atualizar = true,
  antivirus = true, history = true, reiniciar = true, desligar = true,
}

local function prompt()
  return (NEEDS_RESTART and "[!] " or "") .. cwd .. "> "
end

local function runLine(line)
  hist[#hist + 1] = line
  local name, rest = line:match("^%s*(%S+)%s*(.-)%s*$")
  if not name then return end
  name = name:lower()
  if ALIAS[name] then
    line = ALIAS[name] .. ((rest and rest ~= "") and (" " .. rest) or "")
    name, rest = line:match("^%s*(%S+)%s*(.-)%s*$")
    name = (name or ""):lower()
  end
  if not name or name == "" then return end
  rest = rest or ""
  local arg = rest:match("^(%S+)") or ""
  if RECOVERY and not RECOVERY_CMDS[name] then
    return err("Indisponivel no modo de recuperacao. Use 'ajuda'.")
  end
  local fn = cmds[name]
  if not fn then return err("Comando nao encontrado: " .. name .. " (digite 'ajuda')") end
  local ok, e = pcall(fn, arg, rest)
  if not ok then err("Erro: " .. tostring(e)) end
end

local function shell()
  while true do
    local line = readLine(prompt(), false, 200)
    if line and trim(line) ~= "" then runLine(line) end
  end
end

-- erro grave: mostra o codigo MX e espera Enter para reiniciar
local function fatal(e)
  local msg = tostring(e)
  local code = 208
  if msg:find("not enough memory", 1, true) or msg:find("out of memory", 1, true) then code = 204 end
  println("")
  println("ERRO FATAL  MX-" .. code, COLOR.err)
  println(msg, COLOR.dim)
  println("Pressione Enter para reiniciar.", COLOR.text)
  while true do
    local ev, _, _, c = cp.pullSignal()
    if ev == "key_down" and c == 28 then cp.shutdown(true) end
  end
end

local function main()
  clearScreen()
  println("NITRO OS " .. VERSION .. " - modo texto (CLI)", COLOR.accent)
  if RECOVERY then
    println("MODO DE RECUPERACAO: o sistema falhou 3 vezes seguidas no boot.", COLOR.warn)
    println("Apenas comandos de reparo estao disponiveis.", COLOR.warn)
  end
  println("")
  CFG = loadConfig()
  if not CFG then
    if configBad then println("Configuracao danificada. Vamos criar outra.", COLOR.warn) end
    CFG = setup()
    saveConfig(CFG)
  end
  if CFG.hash then login(CFG) end
  -- boot deu certo: zera o contador de falhas
  writeText(FAILS, "0")
  loadAliases()
  println("")
  println("Bem-vindo, " .. CFG.user .. ". Digite 'ajuda' para ver os comandos.", COLOR.ok)
  shell()
end

local ok, e = pcall(main)
if not ok then fatal(e) end
