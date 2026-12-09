# LocalCamera

O LocalCamera transforma um celular Android em webcam e microfone para Windows 11, conectado por Wi-Fi ou USB.

## Pré-requisitos

- Node.js 22 ou superior (`.nvmrc`; `engines` no `package.json`) e pnpm 12.15.0 (`packageManager`).
- Rust 1.99.1 com `rustfmt` e `clippy` (`rust-toolchain.toml`).
- Para Android: JDK 21 (o app declara Java 17, mas Capacitor/plugin compilam com Java 21); Android SDK com `compileSdk`/`targetSdk` 36 e `minSdk` 24 (`mobile/android/variables.gradle`); Gradle Wrapper 8.14.3 (`mobile/android/gradle/wrapper/gradle-wrapper.properties`).
- Windows 11 para o desktop e WebView2 conforme instalação do Windows/ambiente. O repositório não fixa versão de WebView2.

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
