# F6-CARDS — Cartões da Fase 6 (controle bidirecional)

**Fase:** 6 · Fonte: `docs/phases/fase-6-controle-bidirecional.md` · gerado e detalhado em 2026-12-11 (inventário do código conferido por grep e leitura direcionada; ver "Estado do código").
**Executor previsto:** Qwen4 local para leitura/edição, conforme `AGENTS.md`; o agente principal roda builds, testes, ADB e commits (ver "Como executar com o Qwen4").

## Como executar com o Qwen4 (ler primeiro)

- Faça **um cartão por vez**, na ordem do DAG. Antes de começar um cartão, leia **só** este índice, o cartão e os arquivos da seção "Leia só isto" do cartão.
- Cada cartão separa **Edição** (pode ser feita pelo Qwen: criar/editar arquivos) e **Verificação** (comandos, builds, testes, ADB e commit). Pela regra vigente do `AGENTS.md`, o Qwen **não** roda comandos, builds, testes, ADB nem commits: entregue o diff e pare; o agente principal verifica. Se o usuário mudar essa regra, siga a nova.
- Não invente API, flag nem versão: confira no código da dependência (`node_modules/<pkg>/*.d.ts`, `%USERPROFILE%\.cargo\registry\src\*\<crate>-*\src`, fontes Android do SDK) ou na doc oficial.
- Arquivo de código novo com no máximo ~300 linhas. `StreamSession.kt` já tem 428: **não** aumente esse arquivo além do mínimo de ligação; ponha lógica nova em arquivos novos.
- Texto de UI só por chave i18n, com paridade `packages/shared/src/i18n/{pt-BR,en}.json`. Rust/Kotlin enviam **códigos**, nunca frases.
- Mudança de protocolo: `docs/protocol.md` + `docs/protocol-vectors.json` + Rust + TS + Kotlin **no mesmo commit** (F6-T01a).
- Sem segredo em log (token/serial no máximo 4 caracteres). Valores de `SET` nunca vão para shell, caminho de arquivo nem comando.

## DAG (máx. 3 dependências diretas)

```
F6-T01a -> F6-T01b -> F6-T02
F6-T01a -> F6-T03 -> F6-T04, F6-T05
F6-T01b, F6-T02 -> F6-T06
F6-T01b -> F6-T07
F6-T01a -> F6-T08
F6-T07, F6-T08 -> F6-T09
F6-T04, F6-T05 -> F6-T10
F6-T01b -> F6-T11            (condicionado à decisão P1)
F6-T06, F6-T09, F6-T10 -> F6-T12 -> F6-GATE
```
Ordem sugerida: T01a, T01b, T03, T02, T04, T05, T06, T08, T07, T09, T10, (T11), T12, GATE.
Trilhas que não dividem arquivos: **celular** (T01b, T02, T06, T07-lado celular) e **PC** (T03, T04, T05, T09, T10). Se uma bloquear, siga pela outra.

## Estado do código no início da fase (conferido em 2026-12-11)

| Peça | Onde está | Situação |
|---|---|---|
| Protocolo | `docs/protocol.md` §8–§11 (SET 0x20, STATE 0x21, STATS 0x32, REQUEST_KEYFRAME 0x40, STREAM_CONFIG 0x12); versão **1.0** em `crates/lc-server/src/version.rs:6` e `mobile/.../service/HelloBuilder.kt:35` | Sem `rejected`, sem chave de bitrate automático |
| Vetores | `docs/protocol-vectors.json` (`state_basic`, `state_missing_rev`, `set_single`, `set_list`, `stream_config_basic`, `stats_basic`); validador `scripts/validate-vectors.mjs`; testes `crates/lc-protocol/tests/vectors_json.rs`, `packages/shared/src/protocol/schemas.test.ts`, `mobile/.../test/.../protocol/ProtocolCodecVectorsTest.kt` | Base para UT-6.15 |
| Tipos | Rust `crates/lc-protocol/src/json.rs` (`SetItem` l.167, `SetPayload` l.175, `State` l.220, `Stats{recv_fps,dropped,queue_ms}` l.234); TS `packages/shared/src/protocol/schemas.ts` (`setItemSchema` l.117, `stateSchema` l.150); Kotlin `mobile/.../protocol/Messages.kt` (`SetValue` l.47, `SetPayload` l.57, `Stats` l.76) | Prontos para estender |
| Reducer do celular | `mobile/.../state/StateReducer.kt` (223 linhas; `applySet` ~l.83, `stateJson` ~l.115, `Outcome` l.153, `videoModeLocked` l.67, `canChangeCamera` l.79); teste `.../test/.../state/StateReducerTest.kt` | **Parcial:** no-op não incrementa `rev` ✔; local e remoto pelo mesmo caminho ✔ (`StreamSession.onSet` l.300, `setLocalCamera` l.317, `toggleLocalPresentation` l.324); **falta** validação por `caps`, atomicidade de lista, `rejected`, troca de resolução/fps (hoje rejeitada por `videoModeLocked`) |
| Captura | `camera/CameraXBackend.kt` (`switchTo` l.131, `openCamera` l.166); `service/StreamSession.kt` (`sendStreamConfig` l.356, `canSwitchTo`/`pickSessionMode` l.383-400) | Troca Traseira/Frontal sem derrubar a conexão ✔; **sem** troca de resolução/fps, debounce, rollback nem keyframe após a troca |
| Encoder | `encoder/VideoEncoder.kt` (`requestKeyframe` l.185 "sync-frame", `setBitrate` l.195 chave "bitrate" l.351); bitrate inicial fixo 8000 (`StreamSession.kt:116`) | `setBitrate` existe; **sem** ABR; **sem** rebuild para nova resolução |
| STATS PC→celular | Celular: `net/SessionPhase.kt:201` ignora STATS; PC: `crates/lc-server/src/stats.rs:97` só calcula stats locais (2 Hz, `stats_cadence_500ms` em `crates/lc-server/tests/keepalive.rs:189`) | **Ninguém envia STATS ao celular** |
| REQUEST_KEYFRAME | PC: `desktop/src-tauri/src/decode/decoder.rs:328` (`request_keyframe_once`, um pendente por vez); celular: `SessionPhase.kt:195` → `StreamSession.kt:278` → `encoder.requestKeyframe()` | Existe; **sem** limite ≤ 1/s por tempo nos dois lados |
| Envio de SET pelo PC | `ServerHandle::send_set` em `crates/lc-server/src/lib.rs:110` → `sessions/commands.rs:33` (fila 16, `try_send`, erros `NoActiveSession`/`QueueFull`/`Closed`) | **Sem comando Tauri** (`desktop/src-tauri/src/lib.rs:40-72` não registra) |
| STATE no PC | `events_pump.rs:223-232` emite `STATE_EVENT` (sessão ativa) → `desktop/src/hooks/useTauriEvents.ts` → `applyCameraState` em `desktop/src/store/camera.ts:11-26` | Só copia o snapshot; **sem** `rev`, `pending`, rejeição |
| Espelho/rotação no PC | `desktop/src/store/ui.ts:9-34` (`ui.mirror`/`ui.rotation` globais, sem persistência); `PreviewArea.tsx:48-71` → `set_preview_presentation` (`desktop/src-tauri/src/preview.rs:332`); `compose/mod.rs` (`Fit` l.7, `total_rotation` l.48, composição l.63-131); `decode/session.rs:80,166-174` já lê `presentation.*.{front,back}` do STATE | Local e global; **não** envia SET; câmera virtual não reinicia (canvas fixo 1080p) |
| Aba Câmera (PC) | `desktop/src/features/camera/CameraTab.tsx` (135 linhas): espelho (l.100) e rotação (l.110) locais; câmera/resolução/fps/bitrate desabilitados `disabledReason=phase6`; dual/PiP `phase7`; teste `camera-tab.test.tsx` (2 casos) | Falta tudo de §2.6.2 exceto layout |
| Indicadores (PC) | `PreviewOverlays.tsx:46-82` (chips ao vivo, resolução, bitrate, latência, descartes); `desktop/src/features/connection/DeviceCard.tsx:35` (RTT); exportar diagnóstico em `SettingsTab.tsx:126` | **Falta** fps recebido |
| Preferências (PC) | `desktop/src/store/settings.ts` (localStorage global, sem `schemaVersion`) | Sem preferência por aparelho |
| Preferências (celular) | Nenhuma para câmera; padrão de gravação atômica em `store/PairingStore.kt:202` | Tudo novo |
| Tela Transmitindo | `mobile/src/screens/StreamingScreen.tsx` (segmentado l.183-189; mic/espelho/girar l.190-217); estado em `mobile/src/state/AppProvider.tsx` (l.129, ação CAMERA l.235, presentation l.242, evento nativo → `PRESENTATION` l.391); plugin `mobile/src/plugins/LocalCamera.ts` + `.../plugin/LocalCameraPlugin.kt`; testes `mobile/src/screens/screens.test.tsx` (UT-2.11 l.317) | Quase pronta; falta spinner na troca, `rejected` e reflexo de resolução |
| mock-sender | `tools/mock-sender/src/cli.rs` (clap; tem `--slow`, `--corrupt`, `--reconnect`...) | **Sem** `--emulate-phone`/`--chaos`; não trata SET |
| i18n já existente | `desktop.camera.*` (source, resolution, fps, bitrateAuto, bitrate, mirror, rotation, fit, fitContain, fitCover, appliedOnPhone, appliedOnPc, lowered), `desktop.toolbar.applying`, `desktop.toast.settingRejected`, `mobile.stream.*` (camera, mirror, rotate, mic, warnSlow, warnHot), `common.camera.{back,front,dual}` | Reusar; criar só o que faltar |
| Harnesses reais | `scripts/tests/fase-5/Test-LcUsbVcam.ps1` (USB + `adb_connect` + `vcam-probe --expect-live`), `LcUsbLifecycle.Common.ps1` (`Start-LcDesktop`, `Stop-LcDesktop`, `Invoke-PageJs`, `Click-Connect`, `Wait-SessionActive`, `Invoke-PhoneAdb`), `Test-LcPhase5Remaining.ps1` | Ponto de partida de todos os testes de aparelho da fase |
| Câmera virtual | Instalada em 2026-12-10 (`dev-setup.ps1`); `target/release/vcam-probe.exe --list` mostra "LocalCamera" | Pronta para IT-6.05/06, AT-6.10/11 |

## Decisões de planejamento (manager, 2026-12-11)

Tomadas a partir do plano da fase e do protocolo; valem para todos os cartões. Se o usuário discordar no gate, o cartão afetado é reaberto.

| # | Decisão |
|---|---|
| D1 | **Protocolo 1.1** (minor, compatível): `STATE.rejected?: [{ key, reason }]` com `reason ∈ unsupported \| out_of_range \| busy \| failed`, **e** a chave nova `video.bitrateAuto` (boolean, padrão `true`) para ligar/desligar o ABR, que roda no celular. Os dois entram no mesmo commit (F6-T01a). `HELLO`/`WELCOME` passam a anunciar `minor: 1`. |
| D2 | **Rejeição e `rev`:** rejeição pura não muda o estado, logo **não** incrementa `rev`. O celular envia um `STATE` com o mesmo `rev` e `rejected` preenchido. O PC **aceita** um `STATE` com `rev == último` **somente** se `rejected` não for vazio; `rev < último` é sempre ignorado. `rejected` vale só para aquele `STATE` (o próximo não o repete). |
| D3 | **`rejected` lista só as chaves culpadas.** Num `SET` em lista com uma chave inválida, nada é aplicado (atômico) e só a chave inválida aparece em `rejected`; as outras chaves do lote voltam ao valor do celular no PC pelo timeout de 2 s do `pending`. |
| D4 | **Validação:** `camera.active` ∈ facings anunciados em `caps.cameras`; `video.width/height/fps` precisam formar um modo de `caps.cameras[ativa].modes` (par w×h existente e fps na lista) — mudança de uma só chave é validada com as outras atuais; `video.bitrateKbps` ∈ [2000, 20000]; `video.bitrateAuto` boolean; `presentation.rotation.*` ∈ {0,90,180,270}; `presentation.mirror.*` boolean. Tipo errado → `out_of_range`. `camera.mode = dual` → `unsupported` (Fase 7). `audio.*` → `unsupported` (Fase 8). Chave desconhecida → ignorada sem `rejected` e sem derrubar a conexão (FT-6.04). |
| D5 | **Aplicação no celular:** a mudança aceita entra no estado **na hora** (`rev`+1, `STATE`); a reconfiguração de captura (câmera, resolução, fps) roda depois, com debounce de 300 ms colapsando para o último pedido. Se a reconfiguração falhar: volta à configuração anterior, novo `STATE` (`rev`+1) com o valor antigo e `rejected: [{key, failed}]`. `video.bitrateKbps` aplica direto via `setBitrate`, sem reconfigurar. |
| D6 | **PC reinicia `lastRev`** a cada `SessionStarted`: o primeiro `STATE` da sessão é a nova base (armadilha da fase). |
| D7 | **Espelho/rotação:** a fonte da verdade é o `STATE.presentation.*` do celular. O PC envia `SET presentation.<mirror\|rotation>.<câmera ativa>`, aplica de forma otimista e o preview/compose usam o valor efetivo (snapshot + pendente) da câmera ativa. `ui.mirror`/`ui.rotation` globais deixam de ser fonte de estado. A câmera virtual **não** reinicia (canvas fixo 1920×1080). |
| D8 | **Ajuste da saída (Conter/Preencher)** é só do PC: não trafega, vai para `compose`, persiste por aparelho. |
| D9 | **Cada lado persiste o que aplica.** PC: `localStorage` `lc.devicePrefs` = `{ schemaVersion: 1, devices: { [deviceId]: { mirror:{back,front}, rotation:{back,front}, fit } } }`; depois do primeiro `STATE` da sessão, se diferir, envia um `SET` em lista para restaurar espelho/rotação. Celular: `filesDir/stream-prefs.json` (gravação atômica como `PairingStore`) = `{ schemaVersion: 1, cameraActive, width, height, fps, bitrateKbps, bitrateAuto }`, validado contra `caps` na inicialização (inválido → padrão). |
| D10 | **ABR não entra no `STATE`** (evita `rev` mudando a cada poucos segundos). `video.bitrateKbps` no `STATE` é o **alvo** do usuário. O PC mostra o bitrate **medido** (chip existente); o celular mostra o bitrate atual do encoder no StatTile. |
| D11 | **STATS PC→celular a 1 Hz** com `{ recvFps, dropped, queueMs }` (campos já existentes). `dropped` = quadros perdidos na última janela de 1 s; `queueMs` = 0 enquanto o PC não tiver medida própria de fila (o sinal principal de congestionamento é a fila de envio do próprio celular, `SendQueue`). |
| D12 | **REQUEST_KEYFRAME ≤ 1/s nos dois lados:** o PC não envia outro antes de 1000 ms (além da regra atual de um pendente); o celular ignora pedido recebido menos de 1000 ms depois do último keyframe forçado e também limita os keyframes que ele mesmo força após descartes. |
| D13 | **Celular:** a tela Transmitindo continua sem seletores de resolução/fps/bitrate (`ui/mobile.md` §3.8 não os tem). "Dupla" fica desabilitada com motivo (Fase 7). O microfone segue só local (Fase 8). |
| D14 | **Testes de convergência:** UT-6.05 em Kotlin com o reducer real e um modelo simples do PC (regras de `rev`/`pending`), 10 000 casos com `kotlin.random.Random(seed)` fixo — **sem dependência nova**. A slice real do PC é coberta por UT-6.06/07 (vitest). |

## Decisões do usuário (2026-12-11)

**Respondidas em 2026-12-11:** o usuário aceitou todas as recomendações ★ ("Accept the ★ answers"). P10 não tinha recomendação: fica a regra vigente do `AGENTS.md` (Qwen edita; agente principal roda comandos, testes, ADB e commits). Simulações aceitas viram **DESVIO ACEITO (simulação)** na matriz quando passarem; nunca PASS puro.

| # | Resposta |
|---|---|
| P1 | (a) F6-T11 sem mock: caos real com semente; IT-6.03 = simulação aceita |
| P2 | (a) gancho SLOW_LINK (AT-6.06, PT-6.04, FT-6.06 = simulação aceita) |
| P3 | (a) gancho de descarte de quadro (AT-6.07 = simulação aceita) |
| P4 | (b) gancho CAMERA_BUSY_ONCE (FT-6.01 = simulação aceita) |
| P5 | (a) **FT-6.05 RETIRADO** (superaquecimento) |
| P6 | (a) gancho FAIL_NEXT_RECONFIG (FT-6.02 = simulação aceita) |
| P7 | (a) Câmera do Windows/`vcam-probe` no lugar de Meet/Zoom (AT-6.11 = simulação aceita) |
| P8 | (a) 20 trocas cobrem PT-6.01 e FT-6.08 (FT-6.08 = DESVIO ACEITO (usuário)) |
| P9 | (a) mover a tag local `v0.2.0` para o commit do F6-GATE, sem push |
| P10 | (a) manter: Qwen só edita |
| P11 | (a) implementar troca de resolução/fps (F6-T02 Bloco B liberado) |

Tabela original das perguntas (histórico):

| # | Pergunta | Opções | Recomendação |
|---|---|---|---|
| P1 | `mock-sender --emulate-phone` e `--chaos` (F6-T11)? Contraria a decisão de 2026-12-09 (testes no Samsung real, sem mock). | (a) retirar F6-T11; IT-6.01–06 rodam no Samsung real; IT-6.03 vira "caos real" de 5 min com semente (SETs do PC via CDP + toques no celular via ADB, **sem** quedas — o `adb reconnect` não recupera o transporte neste setup) como simulação; (b) implementar a ferramenta | ★ (a) |
| P2 | AT-6.06, PT-6.04, FT-6.06 pedem limitar a banda; a conexão é por USB e não há como limitar com segurança. | (a) gancho só do build de debug no celular que soma atraso artificial à fila de envio (simulação S); (b) retirar | ★ (a) |
| P3 | AT-6.07 pede corromper um quadro (no mock). | (a) variável de ambiente só de teste no desktop que descarta 1 quadro não-chave (S); (b) retirar | ★ (a) |
| P4 | FT-6.01 (câmera em uso por outro app): abrir outro app de câmera tira o LocalCamera do primeiro plano e encerra a sessão. | (a) retirar (uso pessoal); (b) gancho de debug que faz `canChangeCamera` responder `busy` (S) | ★ (b), barato e prova o caminho `busy` |
| P5 | FT-6.05 (superaquecimento): não há código térmico. | (a) retirar; (b) implementar `PowerManager.OnThermalStatusChangedListener` → reduzir para 720p | ★ (a) |
| P6 | FT-6.02 (encoder falha ao reconfigurar). | (a) gancho de debug que força falha na próxima reconfiguração (S); (b) retirar | ★ (a) |
| P7 | AT-6.11 (Meet/Zoom): Meet não é testado por decisão de 2026-12-09. | (a) Câmera do Windows + `vcam-probe` com a câmera aberta durante espelho/rotação (desvio como na Fase 4); (b) retirar | ★ (a) |
| P8 | FT-6.08 pede 50 trocas de câmera; PT-6.01 pede 20. | (a) 20 trocas cobrem os dois (PT-6.01 p95 + ausência de vazamento/crash); (b) 50 | ★ (a) (preferência por testes curtos) |
| P9 | Tag `v0.2.0` foi criada no F5-GATE, mas o plano liga `v0.2.0` ao fim de **Fase 5 + Fase 6** (M2). | (a) mover a tag local para o commit do F6-GATE (`git tag -f`, sem push); (b) usar `v0.2.1` | ★ (a) |
| P11 | Trocar **resolução/fps** durante a transmissão (F6-T02 Bloco B). Em 2026-11-03 (F2-T14) o usuário escolheu não reconfigurar a quente; a Fase 6 pede a troca. | (a) implementar como no plano da fase (PT-6.02, IT-6.06 e parte de IT-6.01/IT-6.05/AT-6.05/AT-6.10 dependem disso); (b) manter o modo fixo escolhido no início da sessão (troca de câmera continua) e retirar PT-6.02/IT-6.06, reduzindo os outros à troca de câmera | ★ (a), por ser o objetivo da fase; (b) é a opção mais barata para uso pessoal |
| P10 | O Qwen4 deve poder rodar comandos (build/teste/ADB)? Hoje o `AGENTS.md` proíbe. | (a) manter: Qwen edita, agente principal verifica; (b) mudar o `AGENTS.md` | decisão do usuário |

Ganchos de debug (P2, P3, P4, P6) só existem em build de debug/teste. **Celular:** source set novo `mobile/android/app/src/debug/` (o Gradle o inclui só no `assembleDebug`/`installDebug`; hoje só existem `main`, `test`, `androidTest`), com `src/debug/AndroidManifest.xml` declarando um `BroadcastReceiver` `android:exported="true"` **protegido por `android:permission="android.permission.DUMP"`** (só o `adb shell` tem essa permissão; confirmar antes com `adb shell dumpsys package com.android.shell` filtrando `DUMP`) e package `com.localcamera.app.debug`. Não use o padrão `androidTest` + `am instrument` da F5-T09 aqui: `am instrument` reinicia o processo do app e derruba a sessão. Os harnesses usam o APK de debug (`installDebug`). **PC:** Rust atrás de `cfg(debug_assertions)` **e** variável de ambiente `LOCALCAMERA_TEST_*`. Nunca no release (o F6-T12 confere).

## Cobertura dos 53 IDs (50 ativos + 3 retirados)

Classes: **U** = unitário (lógica isolada, relógio virtual; nunca aprova critério de aparelho) · **R** = Samsung real via ADB + desktop real via CDP · **S** = simulação (vale só com aceite do usuário, vira DESVIO ACEITO) · **P** = pendente físico.

| Cartão | IDs (classe) |
|---|---|
| F6-T01a | UT-6.15 (U); FT-6.04 (U); ST-6.02 (U) |
| F6-T01b | UT-6.01, UT-6.02, UT-6.03, UT-6.04, UT-6.05 (U); ST-6.01 (U); ST-6.03 (U + revisão) |
| F6-T02 | UT-6.08 (U); FT-6.02 (S, P6); AT-6.05 (R); PT-6.02 (R); IT-6.06 (R); FT-6.07 (R) |
| F6-T03 | UT-6.06, UT-6.07 (U); FT-6.03 (U); AT-6.03 (R); IT-6.04 (R) |
| F6-T04 | UT-6.12 (U); AT-6.04 (R); PT-6.03 (R); AT-6.11 (S, P7) |
| F6-T05 | UT-6.14 (U); AT-6.01 (R); IT-6.01 (R, era mock); IT-6.02 (R, era mock); AT-6.09 (R); AT-6.13 (R); PT-6.01 (R); IT-6.05 e AT-6.10 (R, `vcam-probe`); FT-6.08 (R, P8) |
| F6-T06 | AT-6.02 (R); AT-6.12 (R, 5 min); FT-6.01 (S, P4) |
| F6-T07 | UT-6.09, UT-6.10 (U); FT-6.09 (U); AT-6.06 e PT-6.04 (S, P2); PT-6.05 (R) |
| F6-T08 | UT-6.11 (U); AT-6.07 (S, P3) |
| F6-T09 | (apoio de AT-6.13 e PT-6.05: fps recebido nos indicadores; diagnóstico exportado) |
| F6-T10 | UT-6.13 (U); AT-6.08 (R) |
| F6-T11 | IT-6.03 (P1: S real ou mock) |
| F6-T12 | FT-6.06 (S, P2); consolidação de todos os IDs; regressão RS-S + RS-F + smoke AT-3/4/5 |
| retirados | LT-6.01, LT-6.02 (decisão do usuário 2026-12-02); FT-6.05 (P5, decisão do usuário 2026-12-11) |

Contagem: UT 15, IT 6, AT 13, FT 8, PT 5, ST 3 ativos = 50; LT-6.01, LT-6.02 e FT-6.05 retirados.

## Convenções da fase

- Evidência em `docs/tests/evidence/fase-6/<cartão>/`: JSON sanitizado (sem serial, IP, token completo), com início/fim, build (`git rev-parse --short HEAD`), passos, resultado, código de saída e cleanup.
- Harnesses novos em `scripts/tests/fase-6/` (≤ 300 linhas cada), com dot-source de `scripts/tests/fase-5/LcUsbLifecycle.Common.ps1` e o padrão de `Test-LcUsbVcam.ps1` (desktop isolado + CDP 9241 + `adb_connect` por USB). Watchdog com prazo absoluto, teto de 10 min por teste, cleanup confirmado (desktop encerrado, `am force-stop com.localcamera.app`, `adb reverse --list` vazio).
- **Avise o usuário antes de qualquer teste no Samsung** (ele pode estar usando o celular: se um outro app vier para a frente, a sessão cai com `peer_closed`). Nunca rode `adb kill-server`. `logcat` só com filtro de tags do app (`-s StreamingService:V StreamSession:V StateReducer:V PrimaryConn:V LocalCameraPlugin:V VideoEncoder:V CameraXBackend:V`).
- Comando de SET para os testes: `window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [{ key, value }] })` (criado em F6-T03), executado via `Invoke-PageJs`.
- Comandos de verificação usados na fase:
  - Rust: `cargo test -p lc-protocol`, `cargo test -p lc-server --test <nome>`, `cargo test -p desktop --lib <filtro>`, `cargo clippy -p desktop --all-targets -- -D warnings` (timeout 600000 ms cada).
  - TS: `pnpm --filter desktop test -- <filtro>`, `pnpm --filter desktop typecheck`, `pnpm --filter desktop lint`, `pnpm --filter @localcamera/shared test` (conferir o nome do pacote em `packages/shared/package.json`), `pnpm vectors:check`.
  - Kotlin: `cd mobile/android; .\gradlew.bat :app:testDebugUnitTest --tests "*<Filtro>*"` (timeout 600000 ms); mobile RN: `pnpm --filter mobile test`, `pnpm --filter mobile typecheck`, `pnpm --filter mobile lint`.
