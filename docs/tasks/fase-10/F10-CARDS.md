# F10-CARDS — Fase 10: controles da câmera (zoom com troca de lente, exposição, foco)

**Fase:** 10 · Fonte: decisão do usuário de 2026-12-16 (abaixo) · planejado em 2026-12-16 (v1.0.1 já publicada; esta fase é pós-lançamento, vira `v1.1.0` se o gate passar, **sem tag sem o sim do usuário**).
**Executor:** `agente` em todos os cartões (Sonnet = complexo, Haiku = simples, sugerido em cada um). O agente principal revisa ("revisão do próprio agente"), roda builds, ADB, aparelho e faz os commits.
**Precedente seguido:** Fase 6 (SET/STATE, reconciliação, persistência) e Fase 7 (troca Traseira↔Frontal, preview do celular). Espelho/rotação são aplicados no PC; **zoom/EV/foco são aplicados no celular** (como `camera.active`), então o fluxo é o de `camera.active`/`video.*`: PC manda `SET`, celular valida no reducer, aplica, responde `STATE`.

## Decisões do usuário (2026-12-16)

> Pedido: ajustar foco, exposição e zoom no app. Respostas: **no celular e no PC (Recommended)**; foco = **toque + auto + travar (Recommended)**; exposição = **compensação de brilho (Recommended)**; zoom = **um slider de 0,5 a 3**: em 0,5 troca para a lente de 0,5 do celular, em 1 para a de 1, em 3 para a de 3 (o aparelho tem 3 lentes traseiras).

Consequências / decisões de planejamento (agente, 2026-12-16):

| # | Decisão |
|---|---|
| D1 | **Zoom: um slider 0,5×–3×.** `z < 1` → ultra-wide (zoom CameraX = `z/0,5`, cobre 0,5 até logo abaixo de 1); `1 ≤ z < 3` → câmera principal (zoom = `z`); `z = 3` (topo do slider) → teleobjetiva (zoom = `z/3 = 1`). Dentro de uma lente o zoom é contínuo por `setZoomRatio`. Valor `z` é "zoom equivalente à câmera principal". Passo do slider 0,05. |
| D2 | **Histerese** (evita vaivém perto do limite): sobe para principal em `z ≥ 1,00`, desce para ultra-wide em `z < 0,95`; sobe para tele em `z ≥ 2,98` (na prática, o fim do slider), desce para principal em `z < 2,85`. A troca de lente (rebind, ~1 s) só dispara depois que `z` ficou estável por 150 ms **ou** o usuário soltou o slider; enquanto isso o zoom continua na lente atual, limitado ao seu máximo. Constantes em um só objeto Kotlin (`LensPlanner`), testadas por UT-10.01. |
| D3 | **Câmera frontal:** sem troca de lente; slider vai de 1× ao máximo digital da frontal (anunciado em caps; limite de 3× por simplicidade se o máximo for maior — decidido no T01/T05). O slider do PC e do celular se adapta ao `caps.cameras[ativa].controls.zoom`. |
| D4 | **Exposição:** compensação de brilho −2…+2 EV (índice CameraX `-20…20`, passo 0,1 EV — `aeCompensationRange` do aparelho) sobre a exposição automática + botão "Travar exposição" (`CONTROL_AE_LOCK` por `Camera2Interop`; **verificar a API no T01 antes de usar**). |
| D5 | **Foco:** contínuo automático por padrão (`auto`). Tocar na prévia → foca e mede naquele ponto (`startFocusAndMetering`, `tap`); botão "Travar foco" (`locked`); "Voltar ao automático" (`auto`). Lente sem foco ajustável (ultra-wide de foco fixo, `minFocusDistance 0`) → controles de foco desabilitados com motivo (`unsupported`). Mecanismo exato do `locked` (AF travado por `disableAutoCancel` ou `CONTROL_AF_MODE_OFF` + distância) decidido pelo T01. |
| D6 | **Toque no PC:** o PC envia o ponto **normalizado no quadro codificado** (0..1, origem canto superior esquerdo do quadro como o decodificador o entrega, **antes** de espelho/rotação). O PC desfaz fit (contain/cover), espelho e rotação total (`rotationHint` + rotação do usuário) — função pura TS testada (UT-10.07), ordem das operações conferida em `desktop/src-tauri/src/compose/mod.rs`. No celular a mesma inversão em Kotlin usando `PreviewTransform` (UT-10.03). |
| D7 | **Protocolo 1.2** (minor; compatível com 1.1: tudo opcional). Detalhes abaixo. |
| D8 | **Persistência:** o celular é o dono e persiste `zoom` e `ev` **por câmera** (`back`/`front`) em `stream-prefs.json` (chaves opcionais novas, `schemaVersion` continua 1; chaves desconhecidas já são ignoradas). `aeLock` e foco **não** persistem: toda sessão e toda troca de câmera começam em `aeLock=false`, foco `auto` (trava esquecida é perigosa). O PC não persiste nem restaura controles (diferente de espelho/rotação, que são do PC). |
| D9 | **Teste:** política do usuário (memória): unitário só de lógica pura; **um** teste real ponta a ponta no Samsung (≤ 10 min) com **decodificação por GPU** no PC (`Start-LcInstalledSession -HardwareDecode`; lição de 2026-12-16 em `PROGRESS.md` Observações); regressão do teste de prévia existente. Sem mocks de câmera. |
| D10 | **Fallback se ultra-wide ou tele não forem expostas** a apps de terceiros (decidido pelo T01): o slider encolhe para o que existe (`min`/`max` anunciados), **nunca** simulando 0,5× com recorte. Registrar como **desvio para decisão do usuário** em `PROGRESS.md` (Bloqueios/Observações) e na matriz; não aceitar em nome do usuário. Escada de tentativas no T01: (a) ids físicos visíveis pelo CameraX; (b) lente física pedida na câmera lógica via `Camera2Interop` (verificar API); (c) indisponível → desvio. |

## Protocolo 1.2 (resumo normativo para o T02; `docs/protocol.md` é a fonte da verdade depois do T02)

- **Caps** (`HELLO.caps.cameras[i].controls`, opcional; ausente = celular antigo, o PC esconde os controles):
  `{ zoom:{min,max,step,lenses:[{kind:"ultrawide"|"main"|"tele", from:<z>}]}, ev:{min,max,step}, aeLock:bool, focus:{tap:bool, lock:bool, noFocusLenses:["ultrawide"]} }`.
- **STATE** (opcional `controls`, refere-se à câmera **ativa**): `{ zoom, lens, ev, aeLock, focus:{mode:"auto"|"tap"|"locked", x?, y?} }`. Enviado **só na mudança** (como o resto do STATE); durante arraste o celular agrega e envia no máximo a cada 100 ms, sempre com o valor final. Troca de câmera ativa gera STATE com os controles da nova câmera.
- **SET** (chaves novas): `controls.zoom` (número em `[min,max]` da câmera ativa), `controls.ev` (número em EV, arredondado ao passo), `controls.aeLock` (boolean), `controls.focus.mode` (`"auto"` | `"locked"`), `controls.focus.tap` (string `"x,y"`, normalizado, **ação**: executa sempre, não vira estado; o resultado aparece como `focus.mode="tap"` com `x,y`). Valor igual ao atual = no-op (sem `rev`, sem STATE). Fora da faixa/tipo errado → `out_of_range`; foco em lente sem foco → `unsupported`. Lote atômico como hoje. Valores são `bool|number|string` (já aceitos por `camera_set.rs`).
- Códigos, não frases (`lens`, `mode` são códigos; a UI traduz).

## Fatos do aparelho (Samsung SM-G781B, Android 13/SDK 33, lidos por `dumpsys media.camera` em 2026-12-16)

| Câmera | Distância focal | Foco | Observação |
|---|---|---|---|
| Traseira principal | 5,4 mm | `minFocusDistance` 10 dioptrias (AF) | 1× |
| Traseira ultra-wide | 1,74 mm | foco fixo (`minFocusDistance 0`) | 0,5× |
| Traseira tele | 7,12 mm | `minFocusDistance` 2,5 | 3× |
| Frontal | 3,72 mm | — | |

- Existe câmera **lógica multi-câmera** com ids físicos incluindo `"2"`, `"0"`, `"52"`, mas o `CONTROL_ZOOM_RATIO_RANGE` dela é 1,0–8,0 (**sem <1×**); todas as câmeras têm `zoomRatioRange` 1–8; `aeCompensationRange −20…20`, passo 1/10 (−2…+2 EV).
- Ids existentes: 0,1,2,3,4,20,21,23,40,41,52. **Quais o CameraX/`getCameraIdList` expõe a apps de terceiros é DESCONHECIDO** → F10-T01 (spike) resolve antes de qualquer implementação. O plano abaixo assume o melhor caso (3 lentes traseiras acessíveis); o T01 pode estreitar o escopo (D10).

## Resultado do spike (F10-T01, 2026-12-17)

Evidência: `docs/tests/evidence/fase-10/F10-T01/` (`README.md`, `spike.json`).

| Item | Decisão |
|---|---|
| (a) Lentes acessíveis | Traseira principal `id 0` e ultra-wide `id 2` (≈0,52×), ambas pelo CameraX com `addCameraFilter` (id do Camera2). **Tele inacessível** a apps de terceiros (ids 4..60 não respondem; não há câmera lógica com ids físicos). Frontal `id 1`. |
| (b) Faixa do slider | Traseira: `min 0,5`, `max 3,0`, `step 0,05`; lentes `[{ultrawide, from 0,5}, {main, from 1,0}]`. De 1× a 3× = zoom digital da principal (`setZoomRatio`, máximo 8). Frontal: `1,0–3,0` digital (D3, limite 3). Ultra: zoom CameraX `z/0,5` (1–2). |
| (c) `aeLock` | `Camera2CameraControl.addCaptureRequestOptions(CONTROL_AE_LOCK)` em tempo de execução, sem rebind (AE_STATE LOCKED confirmado). EV por `CameraControl.setExposureCompensationIndex` (−20..20, passo 1/10). |
| (d) Foco | Tap = `startFocusAndMetering(FocusMeteringAction...disableAutoCancel())`; o foco fica FOCUSED_LOCKED até o próximo toque → `locked` = após tap sem auto-cancel. Auto = `cancelFocusAndMetering()` (volta ao contínuo). Só a principal tem AF: `noFocusLenses: ["ultrawide"]`, frontal `focus.tap=false`. |
| (e) Desvio D10 | **Tele não exposta:** o topo do slider (3×) é zoom digital da principal, não a lente de 3×. Registrado em `PROGRESS.md` (Observações) para decisão do usuário; a implementação segue com a lista de lentes anunciada em caps, então aceitar/rejeitar não muda a arquitetura. 0,5× é a ultra-wide real (nada de recorte). |

**Constantes do `LensPlanner` (D2) ajustadas:** só existe a transição ultra↔principal (sobe em `z ≥ 1,00`, desce em `z < 0,95`, debounce 150 ms); a transição para a tele fica desligada enquanto a tele não aparecer em caps.

## Cartões

| Cartão | Título | Depende de | Sugerido |
|---|---|---|---|
| [F10-T01](F10-T01.md) | Spike no aparelho: câmeras visíveis ao CameraX, lentes, APIs de AE lock/foco | F9-GATE | Sonnet |
| [F10-T02](F10-T02.md) | Protocolo 1.2: especificação, vetores, Rust e TypeScript | T01 | Sonnet |
| [F10-T03](F10-T03.md) | Celular: codec Kotlin, validador, reducer e persistência dos controles | T02 | Sonnet |
| [F10-T04](F10-T04.md) | Celular: lógica pura (LensPlanner, EV, mapeamento de ponto) | T01 | Sonnet |
| [F10-T05](F10-T05.md) | Celular: capacidades por câmera (`caps.controls`) | T03, T04 | Sonnet |
| [F10-T06](F10-T06.md) | Celular: zoom, EV e trava de exposição dentro da lente | T05 | Sonnet |
| [F10-T07](F10-T07.md) | Celular: troca de lente pelo zoom (0,5 / 1 / 3) | T06 | Sonnet |
| [F10-T08](F10-T08.md) | Celular: foco (toque, travar, automático) | T06 | Sonnet |
| [F10-T09](F10-T09.md) | Celular: UI na tela Transmitindo | T07, T08 | Sonnet |
| [F10-T10](F10-T10.md) | PC: estado, reconciliação e mapeamento de toque | T02 | Sonnet |
| [F10-T11](F10-T11.md) | PC: controles na aba Câmera e toque na prévia | T10 | Sonnet |
| [F10-T12](F10-T12.md) | Documentação de UI, textos e README | T09, T11 | Haiku |
| [F10-T13](F10-T13.md) | Teste real ponta a ponta + regressão da prévia | T07, T08, T09, T11 | Sonnet |
| [F10-GATE](F10-GATE.md) | Fechar a Fase 10 | T12, T13 | agente principal |

Ordem de execução sugerida: T01 → T02 → T04 → T03 → T05 → T06 → T07 → T08 → T10 → T09 → T11 → T12 → T13 → GATE (T04 e T10 podem ser feitos assim que suas dependências estiverem `[x]`; o resto é serial por recurso: build Gradle, aparelho).

## Riscos abertos

1. **Lentes ultra-wide/tele podem não ser expostas** (T01). Mitigação: D10; o plano continua válido só com zoom da principal.
2. **Troca de lente ~1 s** (Fase 7: p95 1013 ms): congelamento curto aceito; o encoder não reinicia (mesmo mecanismo do `switchTo`). Risco de keyframe/STREAM_CONFIG: medir no T13.
3. **Câmera lógica 1–8× vs física**: pedir a lente física pode mudar o campo de visão ou desligar recursos; validar enquadramento no T01 (tamanho do objeto em 0,5/1/3).
4. **Foco travado** depende de API/estado da HAL Samsung (T01 define o mecanismo); pior caso `locked` = `tap` retido com `disableAutoCancel`.
5. **Mapeamento de toque** (espelho + rotação + fit + `rotationHint`): erro aqui foca no lugar errado sem aviso — coberto por UT-10.03/10.07 e conferido visualmente no T13 por leitura de STATE (`x,y`).
6. **Medição de brilho no PC** (IT-10.01): precisa ler pixels da prévia decodificada; T13 reutiliza o método do `Test-LcPresentation`/prévia.
7. **Limite de 300 linhas por arquivo** e `CameraXBackend.kt` já tem 379: controles vão em arquivos novos (`CameraControls.kt`, `LensPlanner.kt`...).

## Política de testes (resumo)

- Unitários só de lógica pura (UT-10.01–08) — JVM/Vitest/cargo, curtos.
- **Um** teste real: `scripts/tests/fase-10/Test-LcCameraControls.ps1` (T13), ≤ 10 min, watchdog real, decodificação por GPU, tudo operado pela IA (CDP no PC + ADB no celular), avisando o usuário antes de usar o Samsung (memória: `logcat` filtrado, nunca `adb kill-server`).
- Regressão: `scripts/tests/fase-7/Test-LcPhonePreview.ps1` e `pnpm run ci` no gate. Evidência sanitizada em `docs/tests/evidence/fase-10/<cartão>/`.
- Convenções gerais iguais às da Fase 6 (`docs/tasks/fase-6/F6-GUIA.md` §4–§5) e `AGENTS.md`.
