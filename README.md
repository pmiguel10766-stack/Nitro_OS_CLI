<p align="center">
  <img src="Imagem.jpg" alt="Banner do Nitro OS" width="100%" />
</p>

# Nitro OS (versão CLI)

Sistema operacional em Lua para o mod **OpenComputers** no Minecraft 1.7.10.
Versão atual: **2.0**. Esta versão **não tem interface gráfica**: tudo funciona em modo texto (CLI), digitando comandos no terminal.

---

## Visão geral

O Nitro OS roda em modo texto, com um terminal de comandos para arquivos, rede, atualização e antivírus. Não há janelas, menus, mouse nem área de trabalho.

A versão gráfica anterior (1.53) foi preservada na pasta `legacy_gui/`, sem alterações, para referência.

---

## Como funciona o boot

1. **`init.lua`** (inicializador): se `/nitro/boot.lua` existe, inicia o sistema. Se não existe, baixa o `boot.lua` deste repositório do GitHub e grava no disco. Funciona com a BIOS padrão do OpenComputers.
2. **`nitro/boot.lua`** (sistema):
   - no **primeiro boot**, pede um nome de usuário e uma senha opcional;
   - se houver senha, pede o login (depois de 3 erros, bloqueia por 5 minutos, dobrando a cada novo ciclo até 30 minutos);
   - mostra o prompt `caminho> ` e aguarda comandos.
3. **Recuperação:** se o sistema falhar 3 vezes seguidas no boot, abre em **modo de recuperação**, com só os comandos de reparo (`ajuda`, `ls`, `cat`, `atualizar`, `antivirus`, `reiniciar` e poucos outros).

---

## Comandos

| Comando | O que faz |
| :--- | :--- |
| `ajuda` | lista os comandos |
| `ls [pasta]` | lista arquivos e pastas (pastas terminam com `/`) |
| `cd <pasta>`, `pwd` | muda e mostra a pasta atual (`cd ..` volta) |
| `cat <arquivo>`, `tail <arquivo> [n]` | mostra o arquivo inteiro ou as últimas linhas |
| `editar <arquivo>` | editor de linhas: digite o texto; `:w` salva, `:q` sai sem salvar, `:l` lista, `:d N` apaga a linha N, Esc cancela |
| `echo <texto> [> ou >> arquivo]` | mostra texto ou grava (`>` substitui, `>>` acrescenta) |
| `touch`, `mkdir`, `cp`, `mv`, `rm` | cria, copia, move e apaga (pastas pedem confirmação) |
| `sistema` | versão, usuário, memória livre, energia e tempo ligado |
| `net`, `ping` | mostra as placas de rede; testa a conexão com o GitHub |
| `apps` | lista os apps instalados em `/apps` e `/nitro/apps` |
| `antivirus <arquivo.lua>` | analisa o código em busca de padrões perigosos, **sem executar** |
| `atualizar [verificar]` | verifica a versão no GitHub e instala, se confirmado |
| `senha` | troca a senha (Enter em branco remove a senha) |
| `alias <nome> <comando>`, `unalias <nome>`, `alias` | cria, apaga e lista atalhos (salvos em `/nitro/aliases.txt`) |
| `history`, `limpar` | mostra os comandos digitados; limpa a tela |
| `reiniciar`, `desligar` | reinicia ou desliga o computador |

Teclado: **Enter** confirma, **Esc** cancela uma pergunta, **Backspace** apaga. No prompt, a linha `[!]` indica que há uma atualização instalada esperando reinício.

---

## Instalação

**Opção 1: pelo OpenOS**

```bash
rm /init.lua
wget -f https://raw.githubusercontent.com/pmiguel10766-stack/Atualizar_Nitro_OS/main/init.lua /init.lua
reboot
```

No reinício, o `init.lua` baixa o `nitro/boot.lua` e faz o primeiro boot (usuário e senha).

**Opção 2: sistema já instalado:** digite `atualizar`, confirme com `s` e depois `reiniciar`.

---

## Atualização e segurança

- Antes de trocar qualquer arquivo, o `atualizar` baixa e confere **todos** os arquivos novos (vazios, 404 e código Lua inválido são recusados).
- Depois, faz uma **cópia completa em `/backup`** e troca os arquivos. Se algo falhar no meio, restaura a versão anterior.
- Arquivos do sistema (`/init.lua` e `/nitro`) não podem ser apagados, movidos ou editados pelos comandos de arquivo.
- O comando `antivirus` lê o texto do código e dá um veredito; não é garantia de segurança.

---

## Estrutura

```
init.lua                   inicializador (modo texto)
nitro/boot.lua             sistema em modo texto (boot, login e comandos)
NitroOS_atualizar.lua      manifesto da atualização (versão e lista de arquivos)
files.txt                  lista dos arquivos do sistema
legacy_gui/                versão gráfica 1.53 (arquivada, não é usada)
```

---

## O que saiu em relação à versão gráfica

Não estão nesta versão, porque dependiam de janelas e do mouse: área de trabalho, menu, temas e papéis de parede, protetor de tela, tela de bloqueio (Ctrl+L), modo seguro (Shift), Nitro SOS, Editor de Texto e Editor Lua com cores, Notas, Calculadora, Monitor gráfico, Explorador de Arquivos gráfico, Rede Local, Impressora 3D, Configurações gráficas, AppStore, GitDown, Trocar Fundo e a tela de recuperação da BIOS (F9/F10).

Os apps instalados em `/apps` que são gráficos **não rodam** no modo texto (o comando `apps` apenas os lista). A **instalação de apps** pela AppStore e pelo GitDown também não está nesta versão.

---

## Histórico recente

- **2.0:** versão em modo texto (CLI). Interface gráfica removida do sistema e arquivada em `legacy_gui/`. Novos comandos de arquivo, editor de linhas, login e recuperação em texto.
- **1.53:** última versão gráfica (arquivada em `legacy_gui/`).

---

## Licença

Veja o arquivo [LICENSE](LICENSE).
