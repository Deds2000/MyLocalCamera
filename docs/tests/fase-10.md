# Fase 10 — matriz de testes (controles da câmera)

Plano vigente: `docs/tasks/fase-10/F10-CARDS.md` (decisões do usuário de 2026-12-16). Política: unitários só de lógica pura; **um** teste real no Samsung (≤ 10 min, decodificação por GPU); regressão da prévia. Sem mocks de câmera.

| ID | Classe | Descrição | Cartão | Evidência / motivo | Resultado |
|---|---|---|---|---|---|
| IT-10.00 | R | Spike: câmeras visíveis ao CameraX, lentes, APIs de AE lock/foco | F10-T01 | `evidence/fase-10/F10-T01/` (2026-12-17: ultra id 2 ok a 1080p30; tele inacessível → D10) | PASS |
| UT-10.01 | U | LensPlanner: limiares, histerese, debounce, lente ausente, frontal | F10-T04/T05 | `LensPlannerTest`, `ControlsCapsMapperTest` | PASS |
| UT-10.02 | U | EV ↔ índice e clamp | F10-T04 | `EvConverterTest` | PASS |
| UT-10.03 | U | Mapeamento toque → quadro (Kotlin): giros, espelho, contain/cover | F10-T04 | `PointMapperTest` | PASS |
| UT-10.04 | U | Vetores do protocolo 1.2 (Rust, TS, Kotlin) | F10-T02/T05 | `vectors_json.rs`, `schemas.test.ts`, `ProtocolCodecVectorsTest` | PASS |
| UT-10.05 | U | Reducer: faixa, no-op, lote atômico, foco sem suporte, troca de câmera, persistência, throttle | F10-T03 | `ControlsReducerTest` e outros (Android 262/262) | PASS |
| UT-10.06 | U | Reconciliação do PC para `controls.*` e STATE 1.1 | F10-T10 | `camera-reconcile.test.ts` | PASS |
| UT-10.07 | U | Mapeamento display → quadro (TS), mesma tabela dourada | F10-T10 | `controls-map.test.ts` | PASS |
| UT-10.08 | U | UI (celular e PC) por caps, foco por lente, paridade i18n | F10-T09/T11 | `controls-section.test.tsx`, `tap-focus.test.tsx`, `CameraControls.test.tsx` | PASS |
| IT-10.01 | R | E2E no Samsung: zoom 0,5→1→3→1 com trocas (fps recupera, sem congelar, p95 de troca), EV −2/0/+2 muda o brilho, tap/lock/auto aceitos, mapeamento com rotação+espelho | F10-T13 | `evidence/fase-10/F10-T13/` (2026-12-17, 3ª execução, cena iluminada): zoom PASS (trocas 309–391 ms no celular, p95 353 ms, fps ≥ 26, maior lacuna 653 ms); EV PASS (luma 17 → 30,4 → 52,4); foco PASS (tap central, locked, auto, `unsupported` na ultra, rotação+espelho = dourado); aeLock opcional intermitente (PASS na 2ª, FAIL na 3ª) | PASS |
| RG-10.01 | R | Regressão da prévia (`Test-LcPhonePreview.ps1`) | F10-T13 | `evidence/fase-10/RG-10.01/` (2026-12-17, `-EvidencePath` próprio, F7 intacta): PV1, PV3, PV4, PV5, PV6 PASS; **PV2 FAIL por ambiente**: fps no PC mediana 20 (mín 11,5) contra 29,8 na F7, com a CPU do PC a 100% por um `ffmpeg` do usuário (codificação AV1) e este harness decodifica por software. O T13 com GPU, sob a mesma carga, manteve 26–29 fps. 1ª tentativa INCOMPLETA (`RS_CDP_TIMEOUT`: recompilação do `tauri dev --release` após a troca de versão; pré-compilado e repetido) | PARCIAL |
| CI-10.01 | U | `pnpm run ci`, clippy, testes Gradle | F10-GATE | 2026-12-17: `pnpm run ci` (lint, typecheck, testes JS, fmt, clippy, cargo test, Android unit+lint) OK em 725 s | PASS |

**F10-GATE (2026-12-17): APROVADA COM DESVIOS.** D10 aceito pelo usuário (1–3× digital). RG-10.01/PV2 não remedido (usuário encerrou os testes).
