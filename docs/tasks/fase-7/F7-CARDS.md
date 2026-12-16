# F7-CARDS — Cartões da Fase 7 (câmera dupla em PiP)

**Fase:** 7 · Fonte: `docs/phases/fase-7-camera-dupla.md`, reduzida pelas decisões do usuário de 2026-12-16 (abaixo) · gerado em 2026-12-16.
**Executor:** agente principal, direto (sem worker Luna); Qwen4 local para leitura/rascunho conforme `AGENTS.md`. Revisão = "revisão do próprio agente".

## Como executar (ler primeiro)

1. Leia `docs/tasks/fase-6/F6-GUIA.md` §4 (fatos do código) e §5 (receitas de teste no Samsung). Valem igual nesta fase; os harnesses novos ficam em `scripts/tests/fase-7/` e fazem dot-source de `scripts/tests/fase-6/LcF6.Common.ps1`.
2. Abra **só o cartão da tarefa ativa**. Ele cita os arquivos a ler; não leia o plano da fase inteiro.
3. Avise o usuário antes de cada execução no Samsung (ele usa o celular em paralelo). Nunca `adb kill-server`. `logcat` só com filtro de tags do app.

## Decisões do usuário (2026-12-16)

| # | Pergunta | Resposta |
|---|---|---|
| Q1 | Câmeras virtuais no dual (o plano pedia "duas webcams" Back/Front **ou** PiP, recriando câmeras pela E1 a cada troca) | **"Eu quero cancelar isso de ter duas webcams funcionando ao mesmo tempo."** O modo "duas webcams" sai do escopo. O dual existe **só como PiP** na câmera única "LocalCamera" (o celular manda as duas câmeras; o PC compõe). |
| Q2 | `mock-sender --dual` e ITs com mock | **Samsung + ganchos.** F7-T14 do plano retirado; os ITs rodam no Samsung real em dual; matar/travar/atrasar um stream é gancho do build de debug → **DESVIO ACEITO (simulação)** quando passar. |
| Q3 | Interrupções e calor no dual | **Erro real + gancho.** Queda para `single` com aviso quando uma câmera der erro/desconectar, provada por gancho (simulação). Térmica **retirada** (F7-T07 do plano, FT-7.04), como o FT-6.05. |
| Q4 | Suspender/retomar o Windows (FT-7.06) | **Retirado.** "A gente sempre vai estar usando o computador quando a gente estiver com o aplicativo aberto ... o computador também não vai suspender." |

Aplicação de decisões anteriores (confirmar no gate, junto com a matriz):
- **Apps consumidores** (decisão de 2026-12-09: Zoom/Teams fora do escopo; "se funcionar nesses dois [OBS e Câmera do Windows], vai funcionar em qualquer outro"): AT-7.03 (PiP em Zoom/Meet) passa a ser Câmera do Windows + `vcam-probe --expect-pip` → DESVIO ACEITO (simulação); AT-7.10 (NVIDIA Broadcast) **RETIRADO**, como o AT-4.01.
- Teto de 10 min por teste (2026-12-02) e testes curtos (preferência registrada): nenhum cenário longo nesta fase.

## Decisões de planejamento (agente, 2026-12-16)

| # | Decisão |
|---|---|
| D1 | **Saída única.** Sem segunda classe COM, sem segundo pipe, sem mudança em `virtualcam/`, no registro ou na tarefa E1. **Nenhuma ação elevada nesta fase.** O canvas 1920×1080 da "LocalCamera" recebe o quadro composto (PiP em dual; câmera ativa em single). |
| D2 | **Celular:** `single` continua CameraX; `dual` usa **Camera2 concorrente** (veredito do S3: `createCaptureSession` em duas `CameraDevice` do mesmo grupo de `getConcurrentCameraIds()`). Troca single↔dual reinicia a captura (novos `STREAM_CONFIG` + keyframe) **sem** derrubar a conexão. |
| D3 | **Modo do dual:** padrão **720p30 por stream, ~4 Mbps cada** (`protocol.md` §10). Em dual, `video.width/height/fps` valem **para os dois streams** (mesmo modo) e são validados contra `caps.concurrentModes`. Samsung: até 1080p30 cada (S3). |
| D4 | **Mapa de streams:** single → ativa = 1; dual → traseira = 1, frontal = 2 (`protocol.md` §9). Em dual, `camera.active` é mantido no estado mas não muda a captura. |
| D5 | **`caps.concurrent` = verdadeiro** só se existe um grupo de `getConcurrentCameraIds()` com uma traseira e uma frontal **e** `isConcurrentSessionConfigurationSupported` aceita 720p nas duas. `caps.concurrentModes` lista os modos 16:9 ≤ 1080p aceitos pela mesma consulta. Erro na consulta → `false` (falha fechada). |
| D6 | **Protocolo 1.2** (minor): `camera.mode = dual` passa a ser aceito quando `caps.concurrent`; caso contrário `unsupported`. Celular e PC anunciam `minor: 2`; o PC só habilita "Dupla" com par `minor ≥ 2` **e** `caps.concurrent`. Formato de fio inalterado (o campo `stream` já existe). |
| D7 | **Rejeição/queda:** dual pedido sem suporte → `rejected [{camera.mode, unsupported}]`, sem mudar `rev`. Dual aceito mas segunda câmera/encoder falha após tentar o modo menor → volta a `single` (`rev`+1) com `rejected [{camera.mode, failed}]`. Câmera perdida durante o dual → `single` com a câmera que sobrou (`rev`+1) e `rejected [{camera.mode, busy}]`; conexão mantida. |
| D8 | **PiP é só do PC** (como o Ajuste da saída, F6 D8): principal (`back`/`front`, padrão `back`), canto (4, padrão inferior-direito), tamanho 15–35 % (padrão 25 %). Não trafega; persiste por aparelho em `lc.devicePrefs` **`schemaVersion: 2`** (migração da v1 sem perder espelho/rotação/fit). Trocar principal/miniatura não reinicia nada. |
| D9 | **Espelho/rotação por câmera** já existem no `STATE` (`presentation.*.{back,front}`); no PiP cada região usa os da sua câmera + o `rotationHint` do seu stream. |
| D10 | **Regras de "sem quadros"** (relógio monotônico do PC): miniatura sem quadros > 1 s → oculta (volta ao receber); principal sem quadros → último quadro por até 1 s, depois placeholder. |
| D11 | **Ganchos de debug** no padrão da F6: celular em `mobile/android/app/src/debug/.../debug/` (receiver `exported` protegido por `android.permission.DUMP`, chamado com `am broadcast -n`); PC atrás de `cfg(debug_assertions)` **e** `LOCALCAMERA_TEST_*`. O build release não contém nenhum (o F7-T13 confere). Ganchos novos: `STOP_STREAM` (stream n), `CAMERA_LOST` (stream n), `FAIL_SECOND_ENCODER`, `LIMIT_CONCURRENT_720P`, `FORCE_NO_CONCURRENT`, `SLOW_STREAM` (stream n). |
| D12 | **`SendQueue`**: uma faixa de vídeo **por stream**, com descarte de quadros velhos, keyframe forçado e ABR **independentes**; entre os streams, revezamento justo; `CTRL` continua na frente de tudo. |

## Cartões

| Cartão | Trilha | Título | Depende de |
|---|---|---|---|
| [F7-T01](F7-T01.md) | ambos | Caps reais de dual e protocolo 1.2 | — |
| [F7-T02](F7-T02.md) | celular | Reducer dual e escolha do modo simultâneo | T01 |
| [F7-T03](F7-T03.md) | celular | Captura simultânea (Camera2 concorrente) | T02 |
| [F7-T04](F7-T04.md) | celular | Dois encoders, `STREAM_CONFIG` por stream e rebaixamento | T03 |
| [F7-T05](F7-T05.md) | celular | `SendQueue` por stream | T04 |
| [F7-T06](F7-T06.md) | celular | Interrupções: dual → single sem derrubar a conexão | T05 |
| [F7-T07](F7-T07.md) | PC | Decodificação paralela e estado "sem quadros" | T01 |
| [F7-T08](F7-T08.md) | PC | Compositor PiP | T07 |
| [F7-T09](F7-T09.md) | PC | PiP na câmera virtual, preferências e `vcam-probe --expect-pip` | T08, T04 |
| [F7-T10](F7-T10.md) | PC | UI do PC: Dupla, PiP e preview | T09 |
| [F7-T11](F7-T11.md) | celular | UI do celular: Dupla, resoluções reais e avisos | T04, T10 |
| [F7-T12](F7-T12.md) | doc | `docs/devices.md`: matriz de aparelhos | T11 |
| [F7-T13](F7-T13.md) | ambos | Desempenho, regressão e relatório | T06, T10, T12 |
| [F7-GATE](F7-GATE.md) | — | Portão da Fase 7 (M3, `v0.3.0`) | T13 |

## DAG

```
F7-T01 -> F7-T02 -> F7-T03 -> F7-T04 -> F7-T05 -> F7-T06
F7-T01 -> F7-T07 -> F7-T08 -> F7-T09 -> F7-T10
F7-T04 -> F7-T09
F7-T04, F7-T10 -> F7-T11 -> F7-T12
F7-T06, F7-T10, F7-T12 -> F7-T13 -> F7-GATE
```
Ordem sugerida: T01, T02, T07, T08 (lógica pura dos dois lados primeiro), T03, T04, T09, T10, T05, T06, T11, T12, T13, GATE. Trilhas **celular** (T02–T06) e **PC** (T07–T10) não dividem arquivos: se uma bloquear, siga pela outra.

## Plano da fase → cartões

| Item do plano | Destino |
|---|---|
| T01 captura | F7-T03 |
| T02 encoders | F7-T04 |
| T03 rebaixamento | F7-T02 (lógica) + F7-T04 (aparelho) |
| T04 `caps.concurrent` | F7-T01 (sonda) + F7-T10/T11 (UI) |
| T05 `SendQueue` | F7-T05 |
| T06 interrupções | F7-T06 |
| T07 térmica | **RETIRADO** (Q3) |
| T08 decodificadores | F7-T07 |
| T09 compositor | F7-T08 |
| T10 "Saída no modo dual" | **RETIRADO** (Q1); sobra a configuração do PiP → F7-T09/T10 |
| T11 duas classes COM | **RETIRADO** (Q1) |
| T12 preview | F7-T10 (só PiP; sem molduras lado a lado) |
| T13 rodapé por câmera | **RETIRADO** (Q1) |
| T14 `mock-sender --dual` | **RETIRADO** (Q2) → ganchos D11 |
| T15 `vcam-probe` | F7-T09 (só `--expect-pip`; `--name` não é mais necessário) |
| T16 `devices.md` | F7-T12 |
| T17 testes e relatório | F7-T13 |

## Cobertura dos 49 IDs (30 ativos + 19 retirados)

Classes: **U** unitário (nunca aprova critério de aparelho) · **R** Samsung real via ADB + desktop real via CDP · **S** simulação por gancho (vira DESVIO ACEITO quando passar).

| Cartão | IDs (classe) |
|---|---|
| F7-T02 | UT-7.04, UT-7.05, UT-7.06 (U) |
| F7-T04 | IT-7.05 (R); FT-7.02 (S, `FAIL_SECOND_ENCODER`); AT-7.07 (S, `LIMIT_CONCURRENT_720P`) |
| F7-T05 | UT-7.07 (U); FT-7.08 (S, `SLOW_STREAM`) |
| F7-T06 | AT-7.08, FT-7.03 (S, `CAMERA_LOST`) |
| F7-T07 | ST-7.02 (U) |
| F7-T08 | UT-7.01, UT-7.02, UT-7.03, UT-7.09 (U) |
| F7-T09 | IT-7.01 (R); PT-7.02 (R); PT-7.03 (R); IT-7.04 e FT-7.01 (S, `STOP_STREAM`); AT-7.03 (S, Câmera do Windows + `vcam-probe`) |
| F7-T10 | UT-7.10, UT-7.11 (U); AT-7.04 (R); AT-7.11 (R, só PiP) |
| F7-T11 | AT-7.01 (R); AT-7.02 e IT-7.06 (S, `FORCE_NO_CONCURRENT`) |
| F7-T13 | PT-7.01 (R, só PiP); PT-7.04 (R); regressão RS-S + smoke AT-4 (PiP) + AT-6 (controles) + RS-F |

Contagem ativa: UT 10, IT 4, AT 7, FT 4, PT 4, ST 1 = **30**.

**Retirados (19, não são PASS):**
- Usuário 2026-12-02 (teto de 10 min), já no plano: AT-7.09, PT-7.05, LT-7.01, LT-7.03.
- Q1 (sem "duas webcams"): UT-7.08, IT-7.02, IT-7.03, AT-7.05, AT-7.06, AT-7.12, AT-7.13, FT-7.05, FT-7.07, PT-7.06, LT-7.02, ST-7.01 (o pipe único não muda e já foi coberto pelo ST da Fase 4).
- Q3 (térmica): FT-7.04. Q4 (suspensão): FT-7.06. Decisão de 2026-12-09 (apps): AT-7.10.

## Convenções da fase

- Evidência em `docs/tests/evidence/fase-7/<cartão>/`: JSON sanitizado (sem serial, IP, token), início/fim, build (`git rev-parse --short HEAD`), passos, resultado, código de saída e cleanup.
- Harness: ≤ 300 linhas, watchdog com prazo absoluto, teto de 10 min por teste, cleanup confirmado (desktop encerrado, `am force-stop com.localcamera.app`, `adb reverse --list` vazio). Câmera virtual: base de enumeração antes e retorno exato depois (trava do `AGENTS.md`).
- O usuário compila shaders em paralelo às vezes: medição de desempenho/latência feita com CPU saturada não aprova nem reprova; registre a carga e repita só com o PC livre.
- Verificação (timeout 600000 ms cada): `cargo test -p lc-protocol`, `cargo test -p desktop --lib <filtro>`, `cargo clippy -p desktop --all-targets -- -D warnings`, `pnpm --filter desktop test -- <filtro>`, `pnpm --filter desktop typecheck`, `pnpm --filter desktop lint`, `pnpm --filter @localcamera/shared test`, `pnpm vectors:check`, `cd mobile/android; .\gradlew.bat :app:testDebugUnitTest --tests "*<Filtro>*"`, `pnpm --filter mobile test`.
