# Relatório de testes — Fase 6 (controles de câmera)

| Campo | Valor |
|---|---|
| Data | 2026-12-16 |
| Branch | `fase-4-host`; cada evidência registra o `buildCommit` com que rodou |
| PC | Intel Core i7-10700F · 64 GB RAM · NVIDIA GeForce RTX 3090 · Windows 11 Pro build 26300 |
| Celular | Samsung SM-G781B · Android 13 (SDK 33) · via USB/ADB, Wi-Fi do aparelho desligado durante os testes |
| Responsável | Agente (IA) executa harnesses, ADB e CDP |

Estados: PASS (real) · PASS (unitário) · DESVIO ACEITO (simulação) — simulações P1–P7 aceitas pelo usuário em 2026-12-11 — · DESVIO ACEITO (usuário) · PENDENTE · RETIRADO. Evidências reprovadas de execuções anteriores aos fixes continuam na pasta, sem alteração.

## Resumo

| Estado | Linhas |
|---|---:|
| PASS (real) | 19 |
| PASS (unitário) | 21 |
| DESVIO ACEITO (simulação) | 8 |
| DESVIO ACEITO (usuário) | 2 |
| PENDENTE | 0 |
| RETIRADO | 3 |
| **Total** | **53** |

## Matriz

### Unitários (15)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| UT-6.01 | Reducer: valor válido, inválido e limites por chave | F6-T01b | [StateValidatorTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/state/StateValidatorTest.kt) | PASS (unitário) |
| UT-6.02 | SET repetido é no-op, `rev` não muda | F6-T01b | [StateReducerTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/state/StateReducerTest.kt) | PASS (unitário) |
| UT-6.03 | Lista com um valor inválido não aplica nada | F6-T01b | [StateReducerTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/state/StateReducerTest.kt) | PASS (unitário) |
| UT-6.04 | Corrida: vale o último SET na ordem de chegada | F6-T01b | [StateReducerTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/state/StateReducerTest.kt) | PASS (unitário) |
| UT-6.05 | Propriedade: intercalações convergem | F6-T01b | [ConvergencePropertyTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/state/ConvergencePropertyTest.kt) | PASS (unitário) |
| UT-6.06 | Reconciliação no PC (rev, pending, rejeição) | F6-T03 | [camera-reconcile.test.ts](../../desktop/src/store/camera-reconcile.test.ts) | PASS (unitário) |
| UT-6.07 | Ação mais nova substitui a pendente | F6-T03 | [camera-reconcile.test.ts](../../desktop/src/store/camera-reconcile.test.ts) | PASS (unitário) |
| UT-6.08 | Debounce de 300 ms: uma reconfiguração por rajada | F6-T02 | [CaptureReconfiguratorTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/service/CaptureReconfiguratorTest.kt) | PASS (unitário) |
| UT-6.09 | ABR: queda, recuperação, oscilação | F6-T07 | [AbrControllerTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/net/AbrControllerTest.kt) | PASS (unitário) |
| UT-6.10 | ABR desligado não mexe no bitrate | F6-T07 | [AbrControllerTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/net/AbrControllerTest.kt) | PASS (unitário) |
| UT-6.11 | REQUEST_KEYFRAME ≤ 1/s | F6-T08 | [keyframe_limiter.rs](../../desktop/src-tauri/src/decode/keyframe_limiter.rs) | PASS (unitário) |
| UT-6.12 | Rotação final = hint + usuário (mod 360) | F6-T04 | [mod.rs](../../desktop/src-tauri/src/compose/mod.rs) | PASS (unitário) |
| UT-6.13 | Preferências: `schemaVersion` antigo/futuro | F6-T10 | [StreamPrefsStoreTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/store/StreamPrefsStoreTest.kt) + [device-prefs.test.ts](../../desktop/src/store/device-prefs.test.ts) | PASS (unitário) |
| UT-6.14 | RTL: aba Câmera | F6-T05 | [camera-tab.test.tsx](../../desktop/src/features/camera/camera-tab.test.tsx) | PASS (unitário) |
| UT-6.15 | Vetores do protocolo 1.1 em Rust, TS e Kotlin | F6-T01a | [vectors_json.rs](../../crates/lc-protocol/tests/vectors_json.rs) + [schemas.test.ts](../../packages/shared/src/protocol/schemas.test.ts) | PASS (unitário) |

### Integração (6)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| IT-6.01 | PC altera cada controle e o STATE volta | F6-T05 | [quality-after-fix.json](evidence/fase-6/F6-T05/quality-after-fix.json) | PASS (real) |
| IT-6.02 | Rajada de 100 SETs em 1 s | F6-T05 | [quality-after-fix.json](evidence/fase-6/F6-T05/quality-after-fix.json) | PASS (real) |
| IT-6.03 | Caos com semente 42 por 5 min, sem quedas (P1) | F6-T11 | [chaos-seed42.json](evidence/fase-6/F6-T11/chaos-seed42.json): 261 ações, 9/9 checagens; [chaos-seed42-60s.json](evidence/fase-6/F6-T11/chaos-seed42-60s.json): mesma sequência | DESVIO ACEITO (simulação) |
| IT-6.04 | SET durante reconexão | F6-T03 | [set-reconcile.json](evidence/fase-6/F6-T03/set-reconcile.json) | PASS (real) |
| IT-6.05 | `vcam-probe` aberto durante trocas | F6-T05 | [quality-after-fix.json](evidence/fase-6/F6-T05/quality-after-fix.json) | PASS (real) |
| IT-6.06 | Troca de resolução com câmera virtual | F6-T02 | [reconfig-bf.json](evidence/fase-6/F6-T02/reconfig-bf.json), caso F | PASS (real) |

### Aceitação (13)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| AT-6.01 | Trocar câmera pelo PC em < 1,5 s | F6-T05 | [switch-after-fix.json](evidence/fase-6/F6-T05/switch-after-fix.json): p95 1028 ms | PASS (real) |
| AT-6.02 | Trocar câmera pelo celular, PC reflete | F6-T06 | [phone-controls.json](evidence/fase-6/F6-T06/phone-controls.json): 123 ms | PASS (real) |
| AT-6.03 | Mesma opção nos dois lados quase ao mesmo tempo | F6-T03 | [set-reconcile.json](evidence/fase-6/F6-T03/set-reconcile.json): 5/5 | PASS (real) |
| AT-6.04 | Espelhar e girar no PC, celular mostra o mesmo | F6-T04 | [presentation.json](evidence/fase-6/F6-T04/presentation.json) | PASS (real) |
| AT-6.05 | Modo inexistente: rejeitado e estado corrigido | F6-T02 | [reconfig.json](evidence/fase-6/F6-T02/reconfig.json), caso E | PASS (real) |
| AT-6.06 | Rede lenta: bitrate cai e volta (P2) | F6-T07 | [abr-after-fix.json](evidence/fase-6/F6-T12/abr-after-fix.json): redução em 0,49 s; refeito após o fix do encoder | DESVIO ACEITO (simulação) |
| AT-6.07 | Quadro perdido: PC pede keyframe (P3) | F6-T08 | [keyframe-after-fix.json](evidence/fase-6/F6-T12/keyframe-after-fix.json): refeito após o fix do encoder | DESVIO ACEITO (simulação) |
| AT-6.08 | Reconectar após queda restaura estado e preferências | F6-T10 | [prefs-restore.json](evidence/fase-6/F6-T10/prefs-restore.json) | PASS (real) |
| AT-6.09 | Slider de bitrate rápido, sem reinícios em cascata | F6-T05 | [quality-after-fix.json](evidence/fase-6/F6-T05/quality-after-fix.json) | PASS (real) |
| AT-6.10 | Câmera virtual aberta durante trocas | F6-T05 | [quality-after-fix.json](evidence/fase-6/F6-T05/quality-after-fix.json) | PASS (real) |
| AT-6.11 | Espelho/rotação com consumidor da câmera aberto (P7) | F6-T04 | [presentation.json](evidence/fase-6/F6-T04/presentation.json): `vcam-probe` no lugar do Meet/Zoom | DESVIO ACEITO (simulação) |
| AT-6.12 | 5 min controlando só pelo celular | F6-T06 | [phone-controls.json](evidence/fase-6/F6-T06/phone-controls.json): 14 toques | PASS (real) |
| AT-6.13 | Bitrate manual respeitado | F6-T05 | [quality-after-fix.json](evidence/fase-6/F6-T05/quality-after-fix.json): 4,1 Mbps com alvo 4 | PASS (real) |

### Funcionais (9)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| FT-6.01 | Câmera ocupada: `rejected: busy` + aviso (P4) | F6-T06 | [phone-controls.json](evidence/fase-6/F6-T06/phone-controls.json) | DESVIO ACEITO (simulação) |
| FT-6.02 | Encoder falha: rollback com `rejected: failed` (P6) | F6-T02 | [reconfig.json](evidence/fase-6/F6-T02/reconfig.json), caso C | DESVIO ACEITO (simulação) |
| FT-6.03 | STATE fora de ordem/duplicado | F6-T03 | [camera-reconcile.test.ts](../../desktop/src/store/camera-reconcile.test.ts) | PASS (unitário) |
| FT-6.04 | SET com chave desconhecida | F6-T01a | [StateReducerTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/state/StateReducerTest.kt) | PASS (unitário) |
| FT-6.05 | Superaquecimento reduz a qualidade | — | Decisão do usuário (P5, 2026-12-11): retirado | RETIRADO |
| FT-6.06 | Troca de câmera com rede lenta (P2) | F6-T12 | [slow-switch.json](evidence/fase-6/F6-T12/slow-switch.json): trocou, mesmo PID | DESVIO ACEITO (simulação) |
| FT-6.07 | Queda no meio de uma reconfiguração | F6-T02 | [reconfig.json](evidence/fase-6/F6-T02/reconfig.json), caso D | PASS (real) |
| FT-6.08 | Trocas de câmera seguidas sem vazamento | F6-T05 | [switch-after-fix.json](evidence/fase-6/F6-T05/switch-after-fix.json): decisão do usuário aceita 20 trocas em vez de 50 (P8) | DESVIO ACEITO (usuário) |
| FT-6.09 | STATS ausentes por 10 s | F6-T07 | [AbrControllerTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/net/AbrControllerTest.kt) | PASS (unitário) |

### Desempenho (5)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| PT-6.01 | Troca de câmera ≤ 1,5 s (p95 de 20) | F6-T05 | [switch-after-fix.json](evidence/fase-6/F6-T05/switch-after-fix.json): p95 1028 ms | PASS (real) |
| PT-6.02 | Mudança de resolução/fps ≤ 2 s (p95) | F6-T02 | [reconfig-b-after-fix.json](evidence/fase-6/F6-T02/reconfig-b-after-fix.json): p95 703 ms | PASS (real) |
| PT-6.03 | Espelho: clique → prévia ≤ 50 ms | F6-T04 / F6-T12 | Decisão do usuário (2026-12-16): aceito. [mirror-latency-idle.json](evidence/fase-6/F6-T12/mirror-latency-idle.json): mediana 60,6 ms, p95 69,2 ms com o PC livre (CPU ~20%); com a CPU em 100%: 214,6 ms ([mirror-latency.json](evidence/fase-6/F6-T12/mirror-latency.json)) | DESVIO ACEITO (usuário) |
| PT-6.04 | Recuperação do ABR após rede lenta (P2) | F6-T07 | [abr-after-fix.json](evidence/fase-6/F6-T12/abr-after-fix.json): volta a subir 9,5 s após o fim do atraso (limite do cartão: 40 s) | DESVIO ACEITO (simulação) |
| PT-6.05 | STATS/STATE < 1% da banda | F6-T07 | [abr-after-fix.json](evidence/fase-6/F6-T12/abr-after-fix.json): 0,02% | PASS (real) |

### Segurança (3)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| ST-6.01 | SET com valores extremos | F6-T01b | [StateReducerTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/state/StateReducerTest.kt) | PASS (unitário) |
| ST-6.02 | SET antes do WELCOME ou no socket de áudio | F6-T01a | [handshake.rs](../../crates/lc-server/tests/handshake.rs) + [PrimaryConnectionTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/net/PrimaryConnectionTest.kt) | PASS (unitário) |
| ST-6.03 | Valor de SET nunca vai a shell/arquivo | F6-T01b | [StateReducerTest.kt](../../mobile/android/app/src/test/java/com/localcamera/app/state/StateReducerTest.kt) | PASS (unitário) |

### Longo prazo (2)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| LT-6.01 | Soak longo | — | Decisão do usuário (2026-12-02, teto de 10 min por teste): retirado | RETIRADO |
| LT-6.02 | Soak longo | — | Decisão do usuário (2026-12-02, teto de 10 min por teste): retirado | RETIRADO |

## Pendentes e limitações exatas

Nenhum pendente.

| ID | Limitação que permanece | Situação |
|---|---|---|
| PT-6.03 | Espelho chega à prévia em 60,6 ms (p95 69,2), ~11 ms acima da meta de 50 ms. Reteste: `pwsh -NoProfile -File scripts/tests/fase-6/Test-LcMirrorLatency.ps1` (~3 min) | DESVIO ACEITO (usuário, 2026-12-16) |
| FT-6.08 | 20 trocas de câmera em vez de 50 | DESVIO ACEITO (usuário, P8, 2026-12-11) |

## Regressão

| O que | Resultado |
|---|---|
| USB até a câmera virtual | PASS — [regressao-usb-vcam.json](evidence/fase-6/F6-T12/regressao-usb-vcam.json): 60 quadros vivos 1920x1080 a 29,98 fps |
| Reconectar após queda | Coberto por [prefs-restore.json](evidence/fase-6/F6-T10/prefs-restore.json) (app morto e reconectado, vídeo de volta). O harness `-OnlyReplug` da Fase 5 **não foi rodado**: ele reinicia o servidor `adb` da máquina |
| CI local (`pnpm run ci`) | OK em 382 s: lint, typecheck, testes JS, fmt, clippy, testes Rust, testes e lint Android |

## Defeitos encontrados e corrigidos no fechamento

| Descrição | Correção |
|---|---|
| Troca de câmera/resolução levava ~2 s: o laço da sessão no celular dormia até o próximo PING sem observar o socket | `5443acc`, com teste de regressão `SessionPhaseTest` |
| Trocar o bitrate e pedir keyframe não tinham efeito: `MediaCodec.setParameters` recebia chaves que não existem (`bitrate`, `sync-frame`) | `d6767cd`; ABR e keyframe foram retestados depois do fix |

## Revisão do próprio agente

- [x] `send_camera_set` valida antes de enviar: 1–16 itens, chave ASCII de letras e ponto até 64 bytes, valores escalares — `desktop/src-tauri/src/commands/camera_set.rs`
- [x] Nenhum valor de `SET` chega a shell, caminho ou comando; o arquivo de preferências tem caminho fixo — `StreamSession.kt`, `StreamPrefsStore.kt`
- [x] Os três receivers de gancho estão só em `mobile/android/app/src/debug/`, todos com `android.permission.DUMP` — `src/debug/AndroidManifest.xml`
- [x] `CameraBusyHook`, `AbrDebugHook` e `CaptureReconfigurator.failNextApply` existem em `main` e nada em `main` os arma — busca em `src/main/java`
- [x] O gancho Rust está atrás de `#[cfg(feature = "test-hooks")]` e a feature não é default — `desktop/src-tauri/Cargo.toml`, `decode/session.rs`
- [x] O diagnóstico exportado só tem números e códigos; texto livre vira `invalid` — `perf_report/camera.rs`
- [x] Nenhum IP privado, token ou serial completo em `docs/tests/evidence/fase-6/` — busca por padrão e pelos seriais conectados

## Veredito

**Resultado:** **APROVADA COM DESVIOS** (F6-GATE, 2026-12-16). Desvios: as oito simulações aceitas em 2026-12-11, FT-6.08 (P8) e PT-6.03, aceito pelo usuário em 2026-12-16 após ver a medição ("Aceito, fecha a fase"). `fase-6-gate.ps1` exit 0 (53 IDs, 0 PENDENTE).
