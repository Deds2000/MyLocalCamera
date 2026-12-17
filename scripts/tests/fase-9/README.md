# F9-T07 - instalacao real, fumaca do app instalado, desinstalacao

Executar da raiz do repositorio, **um comando por vez** (mesmo PC, mesmo Samsung). Etapas elevadas (2, 5, 7): a IA avisa o que o
instalador fara e **o usuario clica Sim no UAC**. Sem clique no prazo: `UAC_DECLINED`, parar. Nunca reiniciar, nunca `adb kill-server`.
Evidencia (so numeros/estados): `docs/tests/evidence/fase-9/F9-T07/*.json`. A base com nomes de cameras fica em `%TEMP%\LocalCamera-F9T07\`.

| # | Comando | Timeout da ferramenta | Esperado |
|---|---|---|---|
| 0 | Pre: `pwsh -NoProfile -File scripts/install.ps1 -Action Status` e Samsung `SM_G781B` unico (Moto G5 nao e alvo) | 90000 | residuo `clean=true` |
| 1 | `pwsh -NoProfile -File scripts/tests/fase-9/Test-LcInstalled.ps1 -Stage Baseline` | 150000 | `baseline.json` PASS (base salva, sem LocalCamera) |
| 2 | **UAC do usuario:** `pwsh -NoProfile -File scripts/install.ps1 -Action Install -Setup target/release/bundle/nsis/LocalCamera_1.0.0_x64-setup.exe` | 330000 (prazo interno 300 s) | exit 0 |
| 3 | `pwsh -NoProfile -File scripts/tests/fase-9/Test-LcInstalled.ps1 -Stage PostInstall` | 200000 | `postinstall.json` PASS: CLSID, pasta, regra de firewall, entrada de desinstalacao; camera "LocalCamera" enumerada (+1); Frame Server sem degradar |
| 4 | Avisar o usuario (usa o Samsung, **toca um bipe**), depois `pwsh -NoProfile -File scripts/tests/fase-9/Test-LcInstalled.ps1 -Stage Smoke` | 600000 (watchdog interno 540 s) | `smoke.json` PASS |
| 5 | **UAC do usuario:** `pwsh -NoProfile -File scripts/install.ps1 -Action Uninstall` | 330000 | exit 0 |
| 6 | `pwsh -NoProfile -File scripts/tests/fase-9/Test-LcInstalled.ps1 -Stage Compare` | 250000 | `compare.json` PASS: `clean=true` e base `equal=true`. Se nao voltar: **parar**, registrar (fallback do F9-T02 uma vez) |
| 7 | **UAC do usuario** (decisao: manter instalado): `install.ps1 -Action Install -Setup ...` como no passo 2; depois `install.ps1 -Action Status` | 330000 / 90000 | instalado, residuo = itens do produto |

Codigos do condutor: 0 verde, 1 vermelho/incompleto, 5 watchdog (a limpeza propria `-CleanupOnly` roda sozinha e vai em `smoke-run.json`).

## Fumaca (passo 4): como o app instalado e lancado e observado
- `Test-LcInstalledSmoke.ps1` lanca `%ProgramFiles%\LocalCamera\desktop.exe` **diretamente** (nao `tauri dev`), sem elevacao, dentro de um
  Job kill-on-close. CDP (porta 9239, 127.0.0.1) e perfil do WebView2 isolado so no **ambiente do processo filho** (`WEBVIEW2_*`).
  A pagina do release e `tauri.localhost`; o filtro de pagina foi trocado em `LcInstalled.Common.ps1`.
- USB: Samsung por modelo via `Get-Lt302AndroidDevice -AdbTransport Usb`; `adb_connect` pelo desktop + `adb reverse`; Wi-Fi do celular
  desligado durante o teste e restaurado (igual Fase 6). Serial so em memoria (4 caracteres).
- Checagens: preview do PC sobe >= 30 quadros; `vcam-probe --name LocalCamera --frames 90 --expect-live` (>= 90 quadros, >= 28 fps);
  bipe real (AudioBeepHook do APK debug, 10 bipes) capturado em "CABLE Output" por `cable-probe` com os limites do F8-T08; app fecha
  por `CloseMainWindow` em <= 15 s.
- **Dados do app:** o exe instalado nao aceita `appDirectoriesOverride` (e config de build), entao usa `%APPDATA%\com.localcamera.desktop`
  (e `%LOCALAPPDATA%\...`). O teste copia essas pastas antes (teto 20 MB; `INST_APPDATA_TOO_BIG` se maior) e as **espelha de volta** depois
  (robocopy /MIR; conteudo de pasta que nao existia e removido). **`trust.json` (e `trust.json.tmp`) fica fora da copia, da comparacao e do espelhamento:** a loja de pareamento nunca volta atras, senao o PC recusaria o celular, que guarda as credenciais emitidas/rotacionadas durante o teste (como `revoked`). A evidencia traz so contagens de arquivos novos/alterados.
- Interrompido? `pwsh -NoProfile -File scripts/tests/fase-9/Test-LcInstalledSmoke.ps1 -CleanupOnly` (timeout 90000; idempotente).
  Um backup de dados orfao bloqueia nova execucao (`INST_STALE_APPDATA_BACKUP`) ate esse comando rodar.
- Pre-requisitos: `cargo build -p vcam-probe -p cable-probe --release`; APK debug no celular, desbloqueado, volume de midia audivel; VB-CABLE.
