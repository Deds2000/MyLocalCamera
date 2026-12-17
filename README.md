# LocalCamera

O LocalCamera transforma um celular Android em webcam e microfone para Windows 11, conectado por Wi-Fi ou USB.

## Pré-requisitos

- Node.js 22 ou superior (`.nvmrc`; `engines` no `package.json`) e pnpm 12.15.0 (`packageManager`).
- Rust 1.99.1 com `rustfmt` e `clippy` (`rust-toolchain.toml`).
- Para Android: JDK 21 (o app declara Java 17, mas Capacitor/plugin compilam com Java 21); Android SDK com `compileSdk`/`targetSdk` 36 e `minSdk` 24 (`mobile/android/variables.gradle`); Gradle Wrapper 8.14.3 (`mobile/android/gradle/wrapper/gradle-wrapper.properties`).
- Windows 11 para o desktop e WebView2 conforme instalação do Windows/ambiente. O repositório não fixa versão de WebView2.

## Instalação (usuário)

Versão 1.0.0. Validado neste PC (Windows 11 + Samsung SM-G781B); não há teste de instalação em máquina limpa.

### Requisitos

- Windows 11 x64.
- Android 7.0 ou superior (minSdk 24).
- **VB-CABLE (VB-Audio Virtual Cable)** — driver de terceiros, donationware, **não incluído** neste projeto. Baixe o pacote oficial no site vb-audio.com e instale-o como administrador. Sem ele, o vídeo funciona, mas o microfone virtual não aparece.
- Para USB: o `adb` (platform-tools do Android). Ex.: `winget install Google.PlatformTools`.

### Instalar o desktop

1. Execute `LocalCamera_1.0.0_x64-setup.exe` (gerado por `scripts/Build-LcRelease.ps1` em `target/release/bundle/nsis/`).
2. O instalador **não é assinado** (sem certificado de editor). O Windows pode mostrar o SmartScreen: clique em **Mais informações → Executar assim mesmo**.
3. O instalador **pede UAC (administrador)**: ele registra a câmera virtual `LocalCamera` no sistema e cria a regra de firewall `LocalCamera-TCP-48650` (entrada, TCP 48650, rede **Privada**). Sem a aprovação, a instalação não conclui.

### Instalar o aplicativo no celular

- Com depuração USB ativada: `adb install -r LocalCamera_1.0.0.apk`.
- Ou copie `LocalCamera_1.0.0.apk` para o celular e instale pelo gerenciador de arquivos (pode ser preciso permitir a instalação de origem desconhecida).
- O APK é assinado com uma chave local. Guarde a chave de assinatura fora do repositório e faça backup: sem ela, não é possível atualizar o APK com a mesma assinatura.

### Usar

1. Abra o LocalCamera no PC e no celular.
2. **Pareie**: leia o QR code exibido no PC com o celular (ou use o link de pareamento) e aprove o aparelho no PC. Por USB, o app conecta pelo botão **Conectar** na seção _Aparelhos USB_ (ver seção USB e ADB).
3. Em Zoom, Teams, Meet, OBS etc., escolha:
   - **Câmera:** `LocalCamera`.
   - **Microfone:** `CABLE Output (VB-Audio Virtual Cable)`.
4. Vídeo funciona por Wi-Fi (mesma rede, sem isolamento de clientes) ou USB.
5. Controles de câmera: zoom de 0,5× a 3× (acima de 1× é zoom digital; ver desvio D10 em `docs/ui/mobile.md`), exposição de −2 a +2 EV com travamento e foco (toque, travado ou automático). Ficam na tela Transmitindo do celular e na aba Câmera do PC; o foco por toque vale só na lente principal traseira.

### Desinstalar

- **Configurações > Aplicativos > Aplicativos instalados**, procure **LocalCamera** e escolha **Desinstalar** (pede UAC).
- Alternativa: `scripts/install.ps1 -Action Uninstall`, a partir da raiz do repositório.
- A desinstalação remove a câmera virtual, a regra de firewall e os arquivos instalados. Para conferir resíduos, use o verificador de `scripts/install.ps1`.
- O VB-CABLE não é removido por este processo; desinstale-o separadamente, se quiser.

### Solução de problemas

- **A câmera `LocalCamera` não aparece nos apps:** no app, use o botão **Corrigir** (pede UAC). Depois, reabra o aplicativo que usa a câmera.
- **O microfone `CABLE Output` não aparece:** instale o VB-CABLE (ver Requisitos) e reinicie o aplicativo de vídeo.
- **Celular não encontra o PC pela rede:** a rede precisa estar como **Privada** no Windows e o roteador não pode isolar clientes. Em redes públicas ou com isolamento, use USB.
- **Porta 48650 ocupada:** outro programa está usando a porta TCP 48650. Feche-o e reinicie o LocalCamera.
- **`adb` ausente (USB):** instale o platform-tools e, se o `adb` não estiver no `PATH`, indique o executável em **Ajustes → Caminho do ADB**. Sem ele, o Wi-Fi continua funcionando.
- **Versão incompatível:** atualize o desktop e o APK para a mesma versão 1.0.0.

## Desenvolvimento

Na raiz do repositório:

```powershell
pnpm install
pnpm run lint
pnpm run typecheck
pnpm run test
pnpm run ci
pnpm e2e
pnpm --filter desktop tauri dev
cargo test --workspace
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
Push-Location mobile/android
.\gradlew.bat testDebugUnitTest lintDebug
Pop-Location
```

Os scripts pnpm estão definidos no `package.json`; `pnpm run ci` executa `scripts/ci.ps1`. Os comandos Rust requerem o toolchain declarado em `rust-toolchain.toml`; os testes Android usam o Gradle Wrapper em `mobile/android`.

### E2E (Playwright)

O Playwright inicia servidores Vite próprios com `--strictPort` e não reutiliza servidores existentes. Os padrões são `1421` (desktop) e `5199` (mobile); configure portas TCP livres se esses padrões estiverem ocupados:

```powershell
$env:LC_E2E_DESKTOP_PORT = "1421"
$env:LC_E2E_MOBILE_PORT = "5199"
pnpm e2e
Remove-Item Env:LC_E2E_DESKTOP_PORT, Env:LC_E2E_MOBILE_PORT
```

## Câmera virtual (Fase 4)

O Windows enxerga o celular como uma webcam `LocalCamera` (1920×1080 NV12, 30 fps) por Media Foundation (`MFCreateVirtualCamera`, ADR 0002; sem DirectShow e sem `regsvr32` para a LocalCamera). Sem celular conectado a câmera entrega um placeholder; um único consumidor por vez (um segundo é recusado — IT-4.05).

- **Instalação de desenvolvimento (elevada):** tarefa agendada E1 (`scripts/elevated/README.md`) + `scripts/dev-setup.ps1`, que copia a DLL para `C:\Program Files\LocalCamera\`, registra o CLSID, cria a câmera e a regra de firewall TCP 48650 (Privado). A DLL é a saída Release `build\virtualcam-vs2022\Release\LocalCameraMediaSource.dll`.
- **Remoção:** `scripts/dev-setup.ps1 -Uninstall` (remove DLL, chaves de registro, firewall e câmera; verificada em ST-4.06) e a desinstalação da tarefa E1 no fim da fase.
- **Requisitos:** Windows 11 x64 (testado no build 26300), desktop Tauri em execução e celular pareado (QR → aprovação) para vídeo vivo.
- **Limitações atuais:** caminho de desenvolvimento (E1, removida no F4-GATE); decode por software (desvio de GPU aceito na F3); PT-4.03 (latência recepção→câmera) com desvio aceito.
- **Apps testados:** Câmera do Windows 2026.2610.4.0 e OBS Studio 33.0.3 (lista, placeholder e vídeo vivo do celular; 1080p30 no OBS). NVIDIA Broadcast, Google Meet e Discord **não foram testados** (pulados por decisão do usuário); Zoom e Teams fora do escopo. A latência vidro a vidro (PT-4.04) não foi medida.
- **Status e matriz de compatibilidade:** [docs/tests/fase-4.md](docs/tests/fase-4.md) (evidências em `docs/tests/evidence/fase-4/`). Harnesses: `scripts/tests/fase-4*`.

## USB e ADB

- **Conectar por USB:** ligue o celular ao PC com cabo de dados e, no celular, toque em **"Permitir"** na caixa de diálogo de depuração USB. Enquanto a depuração não estiver autorizada, a UI do app mostra **"Autorize no celular"** — toque em "Permitir" no celular e a linha fica "Pronto". Depois, **Conectar** na seção _Aparelhos USB_ abre o app no celular sozinho e inicia a transmissão (janela USB de 15 s, uso único, só loopback).
- **Driver USB do fabricante:** o Windows precisa enxergar a interface ADB do aparelho (no Samsung testado, a interface já veio com o driver padrão). Se o celular não aparecer na lista USB do app, instale o driver do fabricante (ex.: Samsung USB Driver) — o app **não** instala driver nenhum.
- **ADB por conta própria:** o app **não baixa** o ADB (decisão do usuário 2026-12-09). Instale o platform-tools do Android (ex.: `winget install Google.PlatformTools`) e, se o `adb` não estiver no `PATH`, indique o executável em **Ajustes → Caminho do ADB**. Com o ADB ausente o app mostra a mensagem explicativa e o resto (Wi-Fi/QR) continua funcionando; após indicar o caminho, a lista USB aparece (AT-5.09).
- **Conectar automaticamente ao plugar (opcional):** interruptor na seção _Aparelhos USB_, **padrão desligado** (F5-T11). Ligado, quando um aparelho já conectado com sucesso é plugado de novo, a conexão começa sozinha (uma tentativa por aparecimento; sem sessão ativa).

## Rede e descoberta

O celular encontra o desktop por **USB** (conexão direta, sem depender de rede) ou pela **rede** (descoberta mDNS + conexão por IP). Esta seção cobre a parte de rede.

- **Como a descoberta funciona:** o desktop anuncia o serviço `_localcamera._tcp.local.` via mDNS (crate `mdns-sd`, hostname `<pcId>.local.`); o app Android resolve via `NsdManager`. O QR/link de pareamento usa sempre a **porta efetiva** do servidor, não uma constante fixa.
- **mDNS não atravessa sub-redes:** multicast é link-local. Desktop e celular precisam estar na **mesma /24** (mesmo domínio de transmissão). Em sub-redes/VLANs diferentes a descoberta não funciona — use USB.
- **Isolamento de clientes (AP isolation):** roteadores com essa opção ativada bloqueiam a descoberta por multicast mDNS **e** a conexão direta por IP. Nesse caso **use USB** (único caminho que não depende da rede local).
- **VPN e adaptadores virtuais:** adaptadores como WSL, Hyper-V, VMware, VirtualBox, VPN/tunnel, Tailscale, WireGuard, ZeroTier e Docker são **filtrados** da lista de interfaces por padrão. O seletor do cartão de pareamento mostra só as interfaces físicas (uma virtual aparece apenas quando escolhida explicitamente). Se o desktop estiver numa VPN ou tiver várias interfaces, escolha a interface física correta no seletor.
- **Firewall UDP 5353 (mDNS):** neste host **nenhuma regra nova é necessária** — as regras embutidas do Windows "mDNS (UDP-Entrada)" já permitem UDP 5353 de entrada nos perfis Private/Domain/Public. O diagnóstico `F5-T07` (read-only, sem elevação) registrou 5/5 resoluções pelo Samsung com o desktop anunciando, pior caso 96 ms ≤ 3 s (`docs/tests/evidence/fase-5/F5-T07/`). Uma regra dedicada (`LocalCamera-mDNS-dev`, UDP 5353 de entrada, só para o executável do desktop) só seria criada se o firewall do host bloqueasse o mDNS — e exigiria elevação (tarefa E1), portanto não faz parte do fluxo padrão.

## Estrutura

- `crates/` — crates Rust do protocolo e servidor.
- `desktop/` — aplicativo desktop Tauri.
- `mobile/` — aplicativo Android.
- `packages/` — pacotes compartilhados.
- `tools/` — ferramentas auxiliares.
- `e2e/` — testes ponta a ponta.
- `scripts/` — automação e validações.
- `fixtures/` — dados sintéticos de teste.
- `spikes/` — experimentos técnicos.
- `docs/` — documentação, planos e evidências.

## Documentação

- [Resumo técnico](docs/CHEATSHEET.md)
- [Estratégia de testes](docs/testing.md)
- [Tarefas](docs/tasks/README.md)
- [Progresso](PROGRESS.md)
