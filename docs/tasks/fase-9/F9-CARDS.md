# F9-CARDS — Fase 9: instalação e entrega da v1.0.0 (marco M5)

**Fase:** 9 · Fonte: `docs/phases/fase-9-polimento-e-instalacao.md` (plano original, **superado onde este arquivo disser**) · replanejado em 2026-12-16 após as decisões abaixo.
**Executor:** cada cartão traz o sugerido (Sonnet = complexo, Haiku = simples). O agente principal (Opus) revisa ("revisão do próprio agente"), roda builds, ADB, passos elevados/aparelho e faz os commits.

## Decisões do usuário (2026-12-16)

> 1. Escopo = só o grupo **"Instalação (Recommended)"**. **Não** escolhidos: "Segundo plano", "Polimento essencial", "Polimento completo". Logo **F9-T01..T12a do plano original estão RETIRADOS** (decisão do usuário: uso pessoal), salvo o que a instalação exigir (ícone: usar o que já existe em `desktop/src-tauri/icons/`; não criar marca).
> 2. Testes = **"Mínimos (Recommended)"**: unitário só de lógica pura + **um** teste real por entregável (Samsung/PC). Instalação limpa em VM (F9-T16) e regressão RS-F completa (F9-T17) **RETIRADAS** (sem VM); mantém-se um **teste de fumaça curto do app instalado** no fim.
> 3. Instalador = **"Instalar aqui com seu UAC (Recommended)"**: o agente gera o instalador e o executa; o **usuário clica "Sim" no UAC** (como na instalação do VB-CABLE); depois o agente testa o app instalado e a desinstalação.

Consequências:
- O instalador **não é assinado** (sem certificado de código): o Windows pode mostrar SmartScreen/"editor desconhecido". Documentar no README; não é bloqueio.
- A IA **nunca aprova UAC** nem reinicia/faz logoff. Etapas elevadas só ocorrem dentro do instalador/desinstalador aprovado pelo usuário. Travas de câmera virtual do `AGENTS.md` valem: linha de base (enumeração de câmeras + `FrameServer`) **antes**, prova de retorno exato **depois da desinstalação**, verificação de resíduos (CLSID/COM, arquivos, regras de firewall, câmera órfã).
- **VB-CABLE é pré-requisito de terceiros** (já instalado neste PC; não incluído nem redistribuído). O app já mostra como instalar (F8); o README repete.
- Sem driver nosso, sem testsigning/bcdedit, sem tarefa E1 no produto (E1 é só de desenvolvimento).

## Estado do código (conferido por busca em 2026-12-16)

| # | Área | Fato | Onde |
|---|---|---|---|
| 1 | Bundle | `bundle.active=true`, `targets:"all"`, ícones já existem (32/128/@2x/icns/ico); **sem** bloco `windows.nsis`, sem `resources`, sem hooks | `desktop/src-tauri/tauri.conf.json:27-37` |
| 2 | Versão | `productName LocalCamera`, `identifier com.localcamera.desktop`, `version 0.1.0` (3 lugares) | `tauri.conf.json:4-5`, `desktop/package.json:4`, `desktop/src-tauri/Cargo.toml:3`; raiz/`mobile`/`shared` em `0.0.0` (privados, não mudam) |
| 3 | Android | `versionCode 1`, `versionName "1.0"`; **sem `signingConfigs`**; `release` com `minifyEnabled false`; `allowBackup="false"`; só `MainActivity` exportada | `mobile/android/app/build.gradle:11-12,20-24`, `AndroidManifest.xml:29,43,62,73` |
| 4 | Assinatura | `.gitignore` não cobre `*.jks`/`keystore.properties`; `keytool` (JDK 17/21) e `apksigner.bat` (build-tools 34–36) presentes | `.gitignore`, `Android/Sdk/build-tools/36.0.0` |
| 5 | DLL da câmera | `LocalCameraMediaSource.dll` (CMake) em `build/virtualcam-vs2022/Release/`; o app **não a carrega**: o Frame Server a carrega depois do registro (CLSID `{B9F21301-DF91-4F89-AA49-94484F37218E}`, pipe com o desktop) | `scripts/elevated/LcElevated.Common.ps1:25-28` |
| 6 | Registro hoje | `scripts/dev-setup.ps1` (elevado, 158 linhas, `-Uninstall`): `install-files` → `register-clsid` (+`AllowedUserSid`) → `create-camera` → `firewall-add`; desinstala `remove-camera`, `firewall-remove`, `unregister-clsid`, `remove-files`. Exige pasta com ACL confiável e **Windows PowerShell 5.1** | `scripts/dev-setup.ps1:14,118-145` |
| 7 | Caminhos fixos | `$LcRepoRoot = 'D:\Repositorios\MyLocalCamera'`; origem da DLL `…\build\…\Release\…dll`; exe da regra de firewall `…\target\release\desktop.exe`; destino `C:\Program Files\LocalCamera\LocalCameraMediaSource.dll`; regra `LocalCamera-DevE1-TCP-48650` (entrada, TCP 48650, Privado) | `LcElevated.Common.ps1:4,25-33`, `LcElevated.Actions.ps1:173-179` |
| 8 | Botão "Corrigir" | Em build de release, o app procura `<pasta do exe>\resources\dev-setup.ps1` e o lança com `ShellExecute` (UAC); em dev procura na raiz do repositório | `desktop/src-tauri/src/commands/vcam_fix.rs:12,76-95` |
| 9 | Harness e base | `scripts/tests/fase-4/Get-LcHostBaseline.ps1` (somente leitura; `-Compare`); `Request-LcElevated.ps1 -Action status`; harnesses do Samsung aceitam `DesktopExe` | `scripts/tests/fase-6/LcF6.Common.ps1:83`, `scripts/tests/fase-8/Test-LcAudioE2E.ps1` |
| 10 | NSIS | Tauri 2 oferece `bundle.windows.nsis.installMode` (`perMachine`) e `installerHooks` (`NSIS_HOOK_POSTINSTALL`, `NSIS_HOOK_PREUNINSTALL`); **NSIS não está instalado nem em cache** (`makensis`/`%LOCALAPPDATA%\tauri` ausentes): o 1º `tauri build` baixa a ferramenta | `tauri-utils-2.10.2/src/config.rs:878,917-942`; ver Pergunta 1 |
| 11 | Docs | `README.md` só tem dev; `docs/devices.md` existe; modelo de ameaça em `docs/security/threat-model-lan.md` (não existe `docs/security.md`); sem `CHANGELOG.md` | raiz, `docs/` |
| 12 | Ferramentas de auditoria | `cargo-audit` e `cargo-deny` instalados; `pnpm audit` disponível | `~/.cargo/bin` |
| 13 | Conflito de estado | Os caminhos de instalação do produto = os do `dev-setup` (mesma DLL, CLSID, câmera). Se este PC ainda tiver o registro de desenvolvimento, a base do teste não é "limpa" | `LcElevated.Common.ps1:27-28`; checar com `Request-LcElevated.ps1 -Action status` |

## Decisões de planejamento (agente, 2026-12-16)

| # | Decisão |
|---|---|
| D1 | **Versão 1.0.0** no desktop (3 arquivos) e `versionName "1.0.0"`/`versionCode 10000` no Android. Protocolo continua 1.1. |
| D2 | **Instalador NSIS por máquina** (`installMode: perMachine`), pasta `C:\Program Files\LocalCamera`. O instalador já roda elevado (UAC do usuário), então o **hook pós-instalação** chama `resources\dev-setup.ps1` (registro da câmera + regra de firewall do exe instalado) **sem segundo UAC**; o hook pré-desinstalação chama `-Uninstall`. Reaproveita o código E1 já revisado (F4); **não** instala a tarefa E1. |
| D3 | `dev-setup.ps1` detecta o **layout instalado** (`$PSScriptRoot` = `…\resources` e `..\desktop.exe` existe) e usa `resources\LocalCameraMediaSource.dll`, `desktop.exe` instalado e regra `LocalCamera-TCP-48650`; sem argumento novo, para o botão "Corrigir" continuar funcionando. Modo de desenvolvimento intacto. |
| D4 | **Assinatura do APK:** keystore local **fora do repo** (`%USERPROFILE%\.localcamera-signing\`), propriedades por variável de ambiente `LC_KEYSTORE_PROPS`; sem a variável, `assembleRelease` sai não assinado. Senhas nunca em repo, log, chat ou evidência. |
| D5 | **Evidência:** `docs/tests/evidence/fase-9/<cartão>/*.json`, só números/estados sanitizados (sem serial, IP, SID completo, caminho de usuário). Relatório: `docs/tests/fase-9.md`. |
| D6 | Smoke do app instalado no Samsung usa o **APK debug já pareado** (o gancho `AudioBeepHook` só existe no debug); o APK de release é instalado **por último** (Pergunta 2). |

## Cartões

| Cartão | Título | Executor sug. | Depende de |
|---|---|---|---|
| [F9-T01](F9-T01.md) | Versão 1.0.0 e endurecimento do desktop de release | Haiku | F8-GATE |
| [F9-T02](F9-T02.md) | `dev-setup.ps1` em layout instalado | Sonnet | F9-T01 |
| [F9-T03](F9-T03.md) | Instalador NSIS (`tauri build`, hooks, recursos) | Sonnet | F9-T01, F9-T02 |
| [F9-T04](F9-T04.md) | `scripts/install.ps1` e verificador de resíduos (+ UT-9.07) | Sonnet | F9-T02 |
| [F9-T05](F9-T05.md) | APK de release assinado com chave local | Sonnet (Opus gera a chave) | F9-T01 |
| [F9-T06](F9-T06.md) | README, `docs/security.md`, CHANGELOG, auditorias | Haiku | F9-T03, F9-T04, F9-T05 |
| [F9-T07](F9-T07.md) | Teste real: instalar (UAC do usuário), fumaça, desinstalar | Sonnet (harness) + Opus (roda) | F9-T03, F9-T04, F9-T06 |
| [F9-GATE](F9-GATE.md) | Fechar a Fase 9 e decidir a tag `v1.0.0` | Opus | F9-T07 |

```
F9-T01 -> F9-T02, F9-T05
F9-T01, F9-T02 -> F9-T03
F9-T02 -> F9-T04
F9-T03, F9-T04, F9-T05 -> F9-T06 -> F9-T07 -> F9-GATE
```
Trilhas sem arquivos em comum: **PC** (T02, T03, T04) e **Android** (T05).

## Mapeamento do plano original

| Item original | Destino |
|---|---|
| F9-T01..T05 (segundo plano), T06..T12a (polimento) | **RETIRADOS** (decisão 1: só "Instalação"; uso pessoal) |
| F9-T13 (`tauri build` + `install.ps1 -Uninstall`) | F9-T03 (instalador) + F9-T04 (`install.ps1`, resíduos); driver de áudio de teste: **não existe** (VB-CABLE é de terceiros e não é tocado) |
| F9-T14 (APK assinado) | F9-T05 |
| F9-T15 (README, `devices.md`, `security.md`, changelog) | F9-T06 (`devices.md` só conferido) |
| F9-T16 (instalação limpa em VM) | **RETIRADO** (sem VM); substituído por F9-T07 (instalação neste PC) |
| F9-T17 (RS-F completa) | **RETIRADO**; no gate só `pnpm run ci` e o smoke de F9-T07 |

## Cobertura dos 39 IDs do §5 (conferida por busca: 39 distintos)

Classes: **U** unitário de lógica pura · **R** real (PC/Samsung/artefato) · **RETIRADO** com o motivo.

| IDs | Classe | Cartão / motivo |
|---|---|---|
| UT-9.07 (adaptado: lógica pura do verificador de resíduos e idempotência de `install.ps1` em diretório temporário) | U (1) | F9-T04 |
| IT-9.01 (adaptado: instalar **neste PC** com o UAC do usuário e desinstalar; nada sobra) | R (1) | F9-T07 |
| AT-9.08 (adaptado: fumaça do app instalado: vídeo na câmera virtual + áudio em "CABLE Output") | R (1) | F9-T07 |
| AT-9.09 (desinstalar: câmera virtual e regra de firewall removidas; base restaurada) | R (1) | F9-T07 |
| ST-9.01 (`pnpm audit`, `cargo audit`/`deny`: sem crítica/alta em produção) | R (1) | F9-T06 |
| ST-9.02 (manifesto do APK de release) | R (1) | F9-T05 |
| ST-9.03 (desktop de release: CSP, sem DevTools, sem URL externa) | R (1) | F9-T01 |
| ST-9.04 (`docs/security.md` honesto sobre "sem criptografia") | R (1) | F9-T06 |
| ST-9.05 (APK assinado: `apksigner verify`) | R (1) | F9-T05 |
| PT-9.04 (tamanho do instalador e do APK, registrar) | R (1) | F9-T03 + F9-T05; registrado no gate |
| UT-9.01, 9.02, 9.03, 9.04, 9.05, 9.06 | RETIRADO (6) | decisão 1: i18n/pseudo-localização, diagnóstico, versões, segundo plano, migração são "Polimento"/"Segundo plano" |
| IT-9.02, IT-9.03 | RETIRADO (2) | decisão 2 (mínimos): atualização/downgrade; uso pessoal, um só PC |
| AT-9.01, 9.02, 9.03 | RETIRADO (3) | decisão 1: segundo plano e revogação de permissão |
| AT-9.04, 9.05, 9.06, 9.07 | RETIRADO (4) | decisão 1: idioma, versão incompatível, teclado, diagnóstico (Polimento) |
| AT-9.10, 9.11, 9.12 | RETIRADO (3) | decisão 2: regressão RS-F completa, matriz de apps, revisão de UI |
| FT-9.01, 9.02, 9.03, 9.04, 9.05 | RETIRADO (5) | decisão 2: falhas/caos da instalação e do segundo plano |
| PT-9.01, PT-9.02 | RETIRADO (2) | decisão 2: partida a frio e CPU ocioso (Polimento) |
| PT-9.03, LT-9.01, LT-9.02, LT-9.03 | RETIRADO (4) | já retirados em 2026-12-02 (§5.7) |

**Totais (39):** ativos **10** (U 1 + R 9) · RETIRADO **29** (6 + 2 + 3 + 4 + 3 + 5 + 2 + 4). Conferência: 1 + 9 + 29 = 39. Nenhum RETIRADO é PASS.

## Perguntas ao usuário (respondidas em 2026-12-16)

1. **NSIS:** "Autorizar download" — o `tauri build` pode baixar o NSIS dos releases oficiais do Tauri para o cache dele (sem instalar no sistema, sem administrador).
2. (a) **Chave de assinatura do APK:** "Criar a chave" — chave e senha fora do repositório, em `%USERPROFILE%\.localcamera-signing\`; avisar o usuário para guardar backup.
   (b) **Trocar o APK no Samsung:** "Manter o de depuração" — o APK de release é gerado e verificado (assinatura, versão, manifest sem ganchos), mas **não** é instalado no Samsung; o passo 7 do F9-T07 fica fora.

## Convenções

Como nas Fases 6–8: avisar o usuário **antes** de usar o Samsung e **antes** de sair som; **antes** do UAC, dizer exatamente o que o instalador fará; nunca `adb kill-server`; `logcat` filtrado; watchdog real e teto de 10 min por teste; Samsung por modelo `SM_G781B`; sem áudio/imagem salvos no repositório. Textos de UI só por chave i18n (pt-BR e en). Arquivo novo ≤ ~300 linhas. Nenhum cartão toca `PROGRESS.md` (só o agente principal).
