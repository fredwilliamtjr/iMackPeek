<div align="center">
  <img src="docs/icon.png" width="160" alt="iMackPeek icon">

  <h1>iMackPeek</h1>

  <p><strong>Leve as configurações do Finder entre Macs e sincronize os favoritos dos navegadores neste Mac.</strong></p>
  <p>Ajustou o Finder do jeito que gosta num Mac? Clique em <em>Salvar</em> nele e em <em>Aplicar</em> no outro. Para os favoritos, escolha os navegadores e mantenha a mesma organização entre Safari, Chrome, Chrome Canary e Firefox.</p>
  <p><a href="https://github.com/fredwilliamtjr/iMackPeek/releases/tag/v0.4.4"><strong>Baixar v0.4.4 para macOS</strong></a> · Apple Silicon e Intel</p>

  <p>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+">
    <img src="https://img.shields.io/badge/Swift-5.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.0">
    <img src="https://img.shields.io/badge/Universal-arm64%20%2B%20Intel-555555?style=flat-square" alt="Universal: Apple Silicon + Intel">
    <img src="https://img.shields.io/badge/status-alpha-orange?style=flat-square" alt="alpha">
  </p>
</div>

---

<p align="center">
  <img src="docs/screenshot-v0.3.0.png" width="640" alt="iMackPeek — aba Finder sincronizando via Google Drive">
</p>

---

## 🆕 Novidades da v0.4.4

- **Nova aba Favoritos:** escolha quais navegadores e perfis deste Mac participarão da sincronização.
- **Duas opções para começar:** juntar os favoritos existentes ou escolher um perfil como origem inicial, com prévia antes de aplicar.
- **Raiz com raiz:** mantém a barra, os demais favoritos e as pastas do usuário nas áreas correspondentes de cada navegador, sem criar uma pasta intermediária do iMackPeek.
- **Ao iniciar e a cada 60 minutos:** com a sincronização automática ativada, o app sincroniza ao iniciar e repete em intervalos de uma hora. **Sincronizar agora** antecipa o próximo ciclo quando precisar.
- **Ajuda para liberar o acesso:** aviso com instruções, abertura direta de **Acesso Total ao Disco**, localização do app no Finder e verificação da permissão.
- **Janela ampliada:** Favoritos apresenta os controles sem rolagem; os cartões de salvar e aplicar do Finder aproveitam a altura disponível.
- **Cópias locais antes das alterações:** backups dos favoritos disponíveis pelo botão **Abrir backups**.

## 🧭 O problema

O macOS não sincroniza as preferências do Finder entre Macs. Cada máquina nova (ou formatada) começa com barra de caminho escondida, extensões ocultas, visualização em ícones, avisos ligados… e você refaz tudo à mão. Copiar o `com.apple.finder.plist` inteiro também não serve: ele carrega lixo da máquina de origem (histórico de pastas, caminhos `/Users/<você>/…`, posições de janelas e ícones, IDs de conta) que bagunça a outra máquina.

Além disso, usar navegadores diferentes no mesmo Mac acaba criando coleções de favoritos separadas. A sincronização por conta de cada navegador não mantém, por si só, Safari, Chrome e Firefox com a mesma organização.

## ✨ A solução

iMackPeek é um app de barra de menus que lê **só as chaves portáveis** das preferências do Finder, grava num arquivo dentro da pasta do seu serviço de nuvem e, no outro Mac, aplica essas chaves e faz o Finder relê-las — inclusive as barras da janela aberta, que o macOS não recarrega sozinho.

A aba **Favoritos** sincroniza os perfis escolhidos na própria máquina, preservando pastas e raízes. Você decide como iniciar a coleção comum e pode revisar as alterações antes da primeira aplicação.

## 🎯 Features

- ☁️ **Escolha o serviço de nuvem** — iCloud Drive, Google Drive ou OneDrive. O app detecta quais estão instalados no Mac (e cada conta do Google Drive/OneDrive vira uma opção)
- ⬆️ **Salvar deste Mac** — captura cerca de 50 configurações do Finder e grava em `iMackPeek/finder-settings.plist` no serviço escolhido
- ⬇️ **Aplicar neste Mac** — grava as configurações, reinicia Finder/WindowManager e aciona as barras (caminho, status, lateral, abas) na janela viva
- ℹ️ **"O que é sincronizado?"** — informativo, por grupo, de tudo que viaja entre os Macs (e do que fica de fora de propósito)
- 🗑️ **Excluir sincronização** — apaga o arquivo salvo na nuvem, com confirmação; não mexe nas configurações locais
- 🪶 **Discreto** — vive na barra de menus; o ícone só aparece no Dock enquanto a janela está aberta
- 🚀 **Iniciar com o macOS** — opcional, pelo menu da barra
- 🔖 **Favoritos entre navegadores** — Safari, Chrome, Canary e Firefox, com seleção de perfis, junção ou origem inicial e sincronização automática local

### O que é sincronizado

| Grupo | Exemplos |
|---|---|
| Barras e visualização | estilo de visualização padrão; barras de caminho, status, lateral e abas; botões da barra de ferramentas |
| Mesa | discos internos/externos, mídia removível e servidores na Mesa; ocultar ícones da Mesa; pastas no topo |
| Janelas e navegação | pasta de nova janela, abrir em abas, pastas com mola e atraso |
| Avançado | arquivos ocultos, todas as extensões, avisos (extensão, iCloud, lixo), lixo após 30 dias, escopo da busca |
| Opções de visualização | tamanho de ícone, grade, colunas, agrupamento (Mesa, janelas, Lixo, Rede, iCloud, pacotes) |
| Barra lateral e etiquetas | largura, seções abertas/fechadas, etiquetas favoritas e recentes |
| Rede | servidores salvos e recentes em "Conectar ao servidor" |

**Não viaja (de propósito):** histórico de pastas, posições de ícones e janelas, IDs de conta iCloud e flags de migração.

### Aba Favoritos (v0.4.4)

Selecione pelo menos dois perfis. Na primeira sincronização, escolha **Juntar
favoritos** ou **Escolher uma origem**, revise a prévia e aplique. A partir daí,
o app sincroniza inclusões, edições, movimentos, ordem e exclusões ao iniciar
e a cada **60 minutos**, enquanto permanece aberto na barra de menus e a
sincronização automática está ativada. **Sincronizar agora** antecipa uma
sincronização sem esperar o intervalo. **Pausar** e **Reconfigurar** também
ficam disponíveis na própria aba.

**Raiz com raiz:** a barra do Chrome/Canary, os Preferidos do Safari e a barra
do Firefox correspondem diretamente. Os demais favoritos ficam nas raízes
regulares dos navegadores. Pastas criadas pelo usuário são preservadas; não
é criada uma pasta intermediária do iMackPeek. A junção inicial combina links
iguais na mesma pasta; escolher origem preserva inclusive duplicatas existentes.

- **Safari:** pode permanecer aberto. É necessário conceder **Acesso Total ao
  Disco ao iMackPeek** para acessar os favoritos. A integração usa o formato
  interno do Safari, não uma API pública estável.
  Quando o acesso estiver bloqueado, a aba apresenta **Autorizar acesso…**,
  com instruções e **Abrir Ajustes** diretamente em Acesso Total ao Disco.
  Ao voltar, o app verifica novamente os perfis; **Verificar acesso** também
  permite conferir a liberação sem iniciar uma sincronização.
- **Chrome e Canary:** para receber alterações, use **Conectar Chrome/Canary**
  na aba Favoritos e carregue a extensão local incluída no app. Ela usa a API
  de favoritos do navegador, preservando o funcionamento do Google Sync.
  Em perfis com raízes locais e da conta, as alterações são organizadas na
  raiz sincronizada da conta, quando disponível. A extensão não lê páginas,
  senhas ou histórico e se comunica apenas com o app local.
- **Firefox:** recebe alterações quando estiver completamente fechado. O app
  mantém o envio pendente até conseguir bloquear o perfil com segurança. A
  escrita aceita somente a versão Places 88 validada; outras versões são
  recusadas sem alterar o banco.

Os favoritos têm estado e backups **locais**, independentes do serviço de
nuvem escolhido na aba Finder. A sincronização própria dos navegadores, se
estiver ativa, pode levar as alterações para seus outros dispositivos. **Abrir
backups** mostra as cópias feitas antes das gravações. Falhas de um perfil não
apagam os resultados dos demais, e conflitos interrompem a sincronização
automática para revisão.

## 📦 Instalação

1. Baixe o `.dmg` da página de [Releases](https://github.com/fredwilliamtjr/iMackPeek/releases)
2. Monte o DMG e arraste o `iMackPeek.app` pra pasta **Applications**
3. Primeira abertura: clique com **botão direito → Abrir** (o Gatekeeper reclama porque o app não é assinado com Developer ID)
4. Se o macOS insistir que "o app está danificado":
   ```bash
   xattr -dr com.apple.quarantine /Applications/iMackPeek.app
   ```

> **Permissões:** para o *Aplicar*, conceda ao iMackPeek **Acessibilidade** (acionar as barras de caminho, lateral e abas pelo menu do Finder) e **Acesso Total ao Disco**, em **Ajustes do Sistema → Privacidade e Segurança**. Ao usar Google Drive ou OneDrive pela primeira vez, o macOS pode pedir permissão para o app acessar a pasta do serviço.

## ⚙️ Como usar

### Finder: entre Macs

1. Clique no ícone da barra de menus → **Abrir iMackPeek**
2. Em **Sincronizar via**, escolha o serviço de nuvem — **o mesmo nos dois Macs**
3. No Mac de origem, clique em **Salvar deste Mac**
4. No Mac de destino, espere o serviço de nuvem baixar o arquivo e clique em **Aplicar neste Mac**

> A escolha do serviço é guardada em cada Mac. Se o serviço escolhido for desinstalado, o app **não troca sozinho** de serviço: avisa e grava só localmente até você escolher outro.

### Favoritos: entre navegadores deste Mac

1. Abra a aba **Favoritos** e marque pelo menos dois perfis.
2. Libere **Acesso Total ao Disco** se o app mostrar o aviso. Para Chrome/Canary receberem alterações, siga **Conectar Chrome/Canary…**.
3. Escolha **Juntar favoritos** ou **Escolher uma origem**. Na segunda opção, selecione o perfil que contém a coleção inicial desejada.
4. Clique em **Visualizar primeira sincronização**, confira a prévia e aplique.
5. A sincronização automática passa a funcionar ao iniciar o app e a cada **60 minutos**. Use **Sincronizar agora** para antecipar ou **Pausar** para suspender os ciclos automáticos.

O Safari pode permanecer aberto; Chrome e Canary usam a conexão local do app para receber alterações abertos. O Firefox precisa estar completamente fechado para receber alterações. Os favoritos não usam o serviço de nuvem escolhido na aba Finder.

### Onde o arquivo do Finder fica

| Serviço | Pasta |
|---|---|
| iCloud Drive | `~/Library/Mobile Documents/com~apple~CloudDocs/iMackPeek/` |
| Google Drive | `~/Library/CloudStorage/GoogleDrive-<conta>/Meu Drive/iMackPeek/` |
| OneDrive | `~/Library/CloudStorage/OneDrive-<conta>/iMackPeek/` (ou `~/OneDrive/iMackPeek/` no cliente antigo) |
| Nenhum disponível | `~/Library/Application Support/iMackPeek/` (local — não sincroniza) |

## 🧱 Arquitetura

```
iMackPeek/
├── App/                  # @main (MenuBarExtra), AppDelegate, AppModel, WindowManager, Info.plist
├── Core/                 # Finder, nuvem, Dock, login e motor/adaptadores de favoritos
├── UI/                   # Janela principal, abas Finder/Favoritos e componentes
├── Extensions/Chromium/   # Conexão de favoritos para Chrome e Canary
├── BridgeHelper/         # Host Native Messaging da conexão local
├── Utilities/            # Shell (Process), logger
└── Resources/            # Assets (ícone)
```

| Componente | Responsabilidade |
|---|---|
| `CloudStorage` | Detecta iCloud Drive / Google Drive / OneDrive, guarda a escolha do Mac e resolve a pasta de armazenamento |
| `SystemPrefsCatalog` | Receita com as chaves portáveis do Finder (e o texto do informativo) |
| `SystemPrefsSync` | Captura e aplica as chaves via `CFPreferences`; lê/grava/exclui o `finder-settings.plist` |
| `FinderUIApplier` | AppleScript que aciona as barras na janela viva do Finder (System Events para caminho/lateral/abas) |
| `FinderSyncViewModel` | Orquestra salvar, aplicar (incl. `killall` de `cfprefsd`, Finder e WindowManager) e excluir |
| `WindowManager` / `DockPresence` | Janela criada sob demanda (início silencioso) e ícone no Dock só com a janela aberta |
| `LaunchAtLogin` | Toggle de início automático via `SMAppService.mainApp` |

O app é organizado em **abas de sincronização** (`AppMode`). Finder usa
`SystemPrefsCatalog`; Favoritos usa o motor e os adaptadores em `Core/Bookmarks`,
com uma conexão Native Messaging separada para Chrome/Canary.

## 🔨 Build a partir do código

Requisitos:
- macOS 13.0+
- Xcode 15+
- Swift 5.0
- [`xcodegen`](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

```bash
git clone https://github.com/fredwilliamtjr/iMackPeek.git
cd iMackPeek
xcodegen generate          # o .xcodeproj não é versionado — é gerado do project.yml
open iMackPeek.xcodeproj
```

Ou via linha de comando:

```bash
xcodebuild -project iMackPeek.xcodeproj -scheme iMackPeek -configuration Release \
    -destination 'platform=macOS' build
```

### Gerar um DMG distribuível

```bash
./scripts/build_release.sh   # compila Release universal e copia pra dist/iMackPeek.app
./scripts/create_dmg.sh      # monta dist/iMackPeek.dmg com layout "arraste pra Applications"
```

### Verificações de favoritos

```bash
swift test
node --test Extensions/Chromium/tests/*.test.js
```

Os testes usam árvores e perfis descartáveis. Não alteram os favoritos reais.

### Regerar o ícone do app

```bash
swift scripts/generate_icon.swift Resources/Assets.xcassets/AppIcon.appiconset/ azul
```

## 🔒 Segurança / sandboxing

- **App Sandbox**: desligado. Necessário para aplicar preferências de outros domínios, rodar `killall`/`osascript` via `Process` e acionar o Finder por System Events.
- **Sem servidor próprio**: o arquivo vai só para a pasta local do serviço de nuvem que você escolheu; quem sincroniza é o cliente do próprio serviço.
- **Configurações locais protegidas**: *Excluir sincronização* remove só o arquivo salvo na nuvem.
- **Assinatura**: ad-hoc por padrão. Pra distribuição sem fricção de Gatekeeper, precisaria de Developer ID + notarização da Apple. Uma atualização pode exigir liberar novamente o **Acesso Total ao Disco**; o app orienta esse processo.

## 🚫 Limitações conhecidas

- **Favoritos da barra lateral do Finder** ainda não são sincronizados (o macOS recente mudou onde guarda isso).
- **Barras via menu do Finder:** o acionamento das barras de caminho, lateral e abas procura o menu **Visualizar** — pensado para o macOS em português.
- **OneDrive** foi implementado pelos caminhos padrão do cliente, mas ainda não foi testado numa máquina real.
- **Arquivo só na nuvem:** se o Google Drive/OneDrive estiver em modo *streaming* e o arquivo ainda não tiver sido baixado, o *Aplicar* pode demorar enquanto o cliente o baixa.

## 🗺️ Roadmap

- [x] Aba Finder: salvar/aplicar todas as configurações portáveis
- [x] Barras aplicadas ao vivo (caminho, status, lateral, abas)
- [x] Informativo "O que é sincronizado?" e excluir sincronização
- [x] Escolha do serviço de nuvem (iCloud Drive, Google Drive, OneDrive)
- [x] Aba Favoritos: perfis, junção/origem, raízes diretas e sincronização local
- [ ] Favoritos da barra lateral do Finder
- [ ] Novas abas de sincronização (Dock, teclado, trackpad…)
- [ ] Developer ID + notarização (distribuir sem aviso do Gatekeeper)
- [ ] Localização em inglês

> **Histórico:** até a v0.1.1 o iMackPeek era uma interface visual para o [Mackup](https://github.com/lra/mackup). A partir da v0.2.0 virou uma ferramenta própria, sem dependência do Mackup.

## 👨‍👩‍👧 Família Peek

iMackPeek faz parte da família **Peek** — utilitários de barra de menu que "espiam" partes do macOS que o sistema esconde:

- [**iCloudPeek**](https://github.com/fredwilliamtjr/iCloudPeek) — o que o iCloud Drive está subindo/baixando em tempo real
- [**iNetPeek**](https://github.com/fredwilliamtjr/iNetPeek) — failover automático entre Ethernet e Wi-Fi
- **iMackPeek** — leva configurações do Finder entre Macs e sincroniza favoritos dos navegadores

## 📄 Licença

TBD

---

<div align="center">
  <sub>Feito com ☕ por <a href="https://github.com/fredwilliamtjr">@fredwilliamtjr</a></sub>
</div>
