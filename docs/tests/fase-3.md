# Relatório de testes — Fase 3 (matriz de reconciliação do F3-GATE)

Data: 2026-12-09. Fonte dos IDs: `docs/phases/fase-3-desktop-ui-e-preview.md` §7 e §8. Cada ID tem uma linha.
Cartões em `../tasks/fase-3/<ID>.md`; histórico anterior a 2026-11-13 em `../progress-archive/PROGRESS-2026-11-13.md` (arquivo). Evidências em `evidence/fase-3/`.
Estados: PASS · PASS (desvio aceito) · DESVIO ACEITO · RETIRADO · PENDENTE (Fase 4) · OPCIONAL (não executado) · PENDENTE. Nada foi reclassificado como conformidade sem evidência rastreável.

Decisões formais do usuário (2026-12-09), citadas como "Decisão do usuário 2026-12-09": (1) GPU não validada, decode por software é o caminho aprovado (IT-3.04, PT-3.01); (2) PT-3.02, AT-3.04 no binário atual, PT-3.04 e AT-3.05 são desvios com metas inalteradas; (3) itens RS-S com `vcam-probe` ou Zoom/Meet adiados para o F4-GATE (F4-T12). Decisões anteriores: AT-3.10, LT-3.01 e PT-3.07 retirados em 2026-12-02; LT-3.02/F3-T10 concluído com desvios em 2026-12-01.

## Resumo

| Estado | Linhas |
|---|---:|
| PASS | 59 |
| PASS (desvio aceito) | 1 |
| DESVIO ACEITO | 10 |
| RETIRADO | 3 |
| PENDENTE (Fase 4) | 2 |
| OPCIONAL (não executado) | 1 |
| PENDENTE | 0 |
| **Total** | **76** |

## Matriz

### 7.1 Unitários
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| UT-3.01 | `compose` golden (rotação × espelho × contain/cover × 16:9, 4:3, retrato) | F3-T08 | PROGRESS (F3-T08): `cargo test -p desktop --test compose` 4/4, 48 combinações; [composition.md](../composition.md) | PASS |
| UT-3.02 | `rotationHint` + rotação do usuário módulo 360 | F3-T08 | PROGRESS (F3-T08): 16 somas hint+usuário | PASS |
| UT-3.03 | Espelho após a rotação | F3-T08 | PROGRESS (F3-T08), mesma suíte `compose` | PASS |
| UT-3.04 | Letterbox simétrico sem erro de 1 px | F3-T08 | PROGRESS (F3-T08); [composition.md](../composition.md) (4:3, barras pares) | PASS |
| UT-3.05 | Decoder SW `hd30.h264` | F3-T07-SW | [fase-3-software.md](fase-3-software.md): `--test decode` 11 passam | PASS |
| UT-3.06 | Decoder `no-idr-start.h264` | F3-T07-SW | [fase-3-software.md](fase-3-software.md) | PASS |
| UT-3.07 | Decoder `corrupt.h264` + `REQUEST_KEYFRAME` | F3-T07-SW | [fase-3-software.md](fase-3-software.md) | PASS |
| UT-3.08 | Decoder `sps-change.h264` | F3-T07-SW | [fase-3-software.md](fase-3-software.md) | PASS |
| UT-3.09 | Fila do preview limitada, descarta o mais antigo | F3-T09 | [fase-3-preview.md](fase-3-preview.md); PROGRESS (F3-T09) | PASS |
| UT-3.10 | Agregador de stats a cada 500 ms | F3-T10 | PROGRESS (Cobertura UT-3.10): Vitest 1/1 + Rust `stats_cadence_500ms`; cobre event→slice, não a cadência do backend | PASS |
| UT-3.11 | Seletores estreitos do store | F3-T14a | PROGRESS (F3-T14a): 10 atualizações em 5 s, componente de conexão não re-renderiza | PASS |
| UT-3.12 | Filtro de adaptadores virtuais | F3-T04 | PROGRESS (F3-T04) | PASS |
| UT-3.13 | URI do QR (vetor compartilhado) | F3-T04 | PROGRESS (F3-T04) | PASS |
| UT-3.14 | Posição/tamanho da janela; monitor ausente | F3-T01 | Arquivo: `cargo test -p desktop window` 8/8 (UT-3.14/FT-3.09) | PASS |

### 7.2 UI
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| UT-3.20 | Seis estados do preview | F3-T11 | [unit-verification.json](evidence/fase-3/F3-T11/unit-verification.json) | PASS |
| UT-3.21 | ApprovalDialog: Esc, fora, Enter, Tab | F3-T05 | PROGRESS (F3-T05): testes direcionados 10/10 | PASS |
| UT-3.22 | Remover confiável com confirmação | F3-T06 | PROGRESS (F3-T06): 9/9 direcionados | PASS |
| UT-3.23 | Regenerar QR (confirma/cancela) | F3-T04 | PROGRESS (F3-T04) | PASS |
| UT-3.24 | Atalhos ignorados em campo de texto | F3-T11 | [unit-verification.json](evidence/fase-3/F3-T11/unit-verification.json) | PASS |
| UT-3.25 | Cobertura i18n + pseudo +40% | F3-T14b, F3-T14c | Arquivo: `desktop-coverage.test.ts` 136 chaves + `pseudo.test.tsx`; parte visual em PROGRESS (F3-T14c) | PASS |
| UT-3.26 | axe sem violações sérias | F3-T14c | PROGRESS (F3-T14c): 3 larguras, Playwright 13 passaram | PASS |
| UT-3.27 | Capturas do catálogo em 960/1100/1280 | F3-T14c | [catalog-960](../ui/screens/desktop/catalog-960.png), [1100](../ui/screens/desktop/catalog-1100.png), [1280](../ui/screens/desktop/catalog-1280.png) | PASS |

### 7.3 Integração
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| IT-3.01 | mock → servidor → decoder → compose → preview, ordem e contador | F3-T09 | [fase-3-preview.md](fase-3-preview.md): 30 PTS consecutivos, zero descartes (fonte a 4 fps, correção, não desempenho) | PASS |
| IT-3.02 | Mock `--rotation-hint 90` e `--size` 4:3 → saída de composition.md | F3-GATE | `desktop/src-tauri/tests/preview/it302.rs`: mock 1440×1080 com hint 90, passando por lc-server, decode software, compose Contain e JPEG; região {555,0,810,1080}, barras pretas e pixels rotacionados conferidos (2026-12-09, 5/5 em 7,5 s) | PASS |
| IT-3.03 | Pareamento: mock → `trust://pending` → aprova → vídeo | F3-T05, F3-T09 | AT-3.02 (F3-T05) + AT-3.04 Release com `ApproveOnce` por UIA ([runtime-approved.json](evidence/fase-3/F3-T09/runtime-approved.json)) | PASS |
| IT-3.04 | Decoder GPU vs software, luma ≤2/255 | F3-T07 | PROGRESS (F3-T07): GPU falha `DXGI_ERROR_DRIVER_INTERNAL_ERROR`, não validada. Decisão do usuário 2026-12-09 | DESVIO ACEITO |
| IT-3.05 | (Opcional) `tauri-driver`: aprovar e regenerar QR | F3-T05 | PROGRESS (F3-T05): "não executado (driver indisponível)" | OPCIONAL (não executado) |

### 7.4 Aceitação
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| AT-3.01 | Estado vazio com QR, IPs; QR muda ao regenerar | F3-T04 | [antes](evidence/fase-3/F3-T04-AT-3.01-before.png), [confirmar](evidence/fase-3/F3-T04-AT-3.01-confirm.png), [depois](evidence/fase-3/F3-T04-AT-3.01-after.png) | PASS |
| AT-3.02 | Celular novo: diálogo e "Permitir sempre" | F3-T05 | [pendente](evidence/fase-3/F3-T05-AT-3.02-pending.png), [aprovado](evidence/fase-3/F3-T05-AT-3.02-approved.png) | PASS |
| AT-3.03 | Revogar → próxima conexão `revoked` | F3-T06 | [AT-3.03.json](evidence/fase-3/F3-T06-AT-3.03.json), [approved](evidence/fase-3/F3-T06-AT-3.03-approved.json), [revoked.png](evidence/fase-3/F3-T06-AT-3.03-revoked.png) | PASS |
| AT-3.04 | 1080p30 do Samsung, ≈30 fps, chips corretos | F3-T17 | [perf](../perf/fase-3.md): binário anterior 29,64 FPS PASS; binário atual 28,66 FPS (mínimo 29,5), [lowlatency](evidence/fase-3/F3-T17/at-3.04-lowlatency.json). Decisão do usuário 2026-12-09 | DESVIO ACEITO |
| AT-3.05 | Latência vidro a vidro ≤250 ms | F3-T17 | [perf](../perf/fase-3.md): sem método automatizado. Decisão do usuário 2026-12-09 | DESVIO ACEITO |
| AT-3.06 | Minimizar 1 min e restaurar | F3-T10 | [evidence.json](evidence/fase-3/F3-T10/463deb076c4643d1944bddd4504ee141/evidence.json): CPU 7,0%→1,89%, retomada 81,6 ms | PASS |
| AT-3.07 | Espelho e rotação 90/180/270 | F3-T11 | [at-3.07.json](evidence/fase-3/F3-T11/at-3.07.json): 9 verificações | PASS |
| AT-3.08 | Profiler: sem render por quadro, stats ≤2 Hz | F3-T10 | [evidence.json](evidence/fase-3/F3-T10/43823df23d0b4c11a175b5b61d96fed1/evidence.json): 10 commits e 10 stats em 5,001 s | PASS |
| AT-3.09 | Trocar idioma em tempo real | F3-T01 | Arquivo: AT-3.09 via UIA lendo a titlebar (F3-T01) | PASS |
| AT-3.10 | 30 min sem crescimento de memória | F3-T17 | Retirado pelo usuário em 2026-12-02 | RETIRADO |
| AT-3.11 | Redimensionar 1280→960: painel 380/340/300 | F3-T14a2 | [at-3.11.json](evidence/fase-3/F3-T14a2/at-3.11.json), [960](evidence/fase-3/F3-T14a2/at-3.11-960.png) | PASS |
| AT-3.12 | Checklist `ui-spec` §8 (teclado, leitor de tela, pt-BR/en) | F3-T14c | Itens do catálogo web PASS (PROGRESS F3-T14c); leitor de tela real e itens que exigem Tauri sem evidência | DESVIO ACEITO (decisão do usuário 2026-12-09) |
| AT-3.13 | Diálogo: Esc, fora, Enter não aprovam | F3-T05 | [Esc](evidence/fase-3/F3-T05-Esc-20261117T011033Z.json), [Enter](evidence/fase-3/F3-T05-Enter-20261117T012931Z.json), [fora](evidence/fase-3/F3-T05-Outside-20261117T013005Z.json) | PASS |
| AT-3.14 | Atalhos só com teclado | F3-T11 | [at-3.14.json](evidence/fase-3/F3-T11/at-3.14.json) | PASS |
| AT-3.15 | DPI 100/150/200% | F3-T09 | [fase-3-preview.md](fase-3-preview.md): 100% nítido; 150/200% não medidos (desvio aceito registrado no cartão) | PASS (desvio aceito) |
| AT-3.16 | Mover a janela entre monitores de DPIs diferentes | F3-T01 | Os dois monitores têm 96 DPI; o caso "DPIs diferentes" não foi exercitado (arquivo, nota F3-T01 f). Desvio aceito pelo usuário em 2026-12-09 | DESVIO ACEITO (decisão do usuário 2026-12-09) |
| AT-3.17 | Janela minimizada + pedido: vem à frente + notificação | F3-T05 | PROGRESS (F3-T05): janela restaurada, toast no event log; UIA não localizou o toast | PASS |

### 7.5 Falha e caos
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| FT-3.01 | `--corrupt 5` por 2 min; toast "Imagem retomada" sem spam | F3-GATE | [ft-3.01.json](evidence/fase-3/F3-GATE/ft-3.01.json): app Release com `--corrupt 5` por 120 s; 181 eventos de recuperação, 1 toast "Imagem retomada" (máximo 1 simultâneo), 285 quadros nos últimos 10 s, app vivo, cleanup confirmado (2026-12-09) | PASS |
| FT-3.02 | `--loss 10`, keyframes pedidos | F3-T07 | PROGRESS (F3-T07); [fase-3-software.md](fase-3-software.md) | PASS |
| FT-3.03 | 720p→1080p sem piscar para preto | F3-T09 | [fase-3-preview.md](fase-3-preview.md) (stub de transporte mantém o último JPEG) + UT-3.08 | PASS |
| FT-3.04 | Celular some: Reconectando, depois erro | F3-T11 | [ft-3.04.json](evidence/fase-3/F3-T11/ft-3.04.json) | PASS |
| FT-3.05 | Sem GPU: fallback software, aviso, fps aceitável | F3-T07 | PROGRESS (F3-T07): software forçado, ≥25 fps e evento de fallback | PASS |
| FT-3.06 | Consumidor lento: descarta, UI responsiva | F3-T09 | [fase-3-preview.md](fase-3-preview.md): 500 entradas, fila 4, 496 descartes | PASS |
| FT-3.07 | Dois pedidos simultâneos: `busy` | F3-T05 | PROGRESS (F3-T05) | PASS |
| FT-3.08 | Porta ocupada: aviso e QR com a porta efetiva | F3-T12 | PROGRESS (F3-T12): `commands::tests` 7/7 | PASS |
| FT-3.09 | `window.json` corrompido | F3-T01 | Arquivo: `cargo test -p desktop window` 8/8 | PASS |
| FT-3.10 | Fechar durante a aprovação: `not_approved` | F3-T05 | PROGRESS (F3-T05): `WELCOME{accepted:false}`, mock exit 2 | PASS |

### 7.6 Desempenho
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| PT-3.01 | CPU ≤15% com decode GPU | F3-T17 | [perf](../perf/fase-3.md): sem medição GPU. Decisão do usuário 2026-12-09 | DESVIO ACEITO |
| PT-3.02 | Recepção → composto p95 ≤15 ms | F3-T17 | [lowlatency](evidence/fase-3/F3-T17/at-3.04-lowlatency.json): p95 50,919 ms (p50 15,650). Decisão do usuário 2026-12-09 | DESVIO ACEITO |
| PT-3.03 | Recepção → canvas p95 ≤50 ms | F3-T17 | [lowlatency](evidence/fase-3/F3-T17/at-3.04-lowlatency.json): p95 41,085 ms (SW) | PASS |
| PT-3.04 | Vidro a vidro ≤250 ms | F3-T17 | [perf](../perf/fase-3.md): sem método automatizado. Decisão do usuário 2026-12-09 | DESVIO ACEITO |
| PT-3.05 | Renders React ≤4/s | F3-T10 | [evidence.json](evidence/fase-3/F3-T10/43823df23d0b4c11a175b5b61d96fed1/evidence.json): 2/s | PASS |
| PT-3.06 | GPU sem picos de 100% | F3-T17 | [pt-3.06-samsung.json](evidence/fase-3/F3-T17/pt-3.06-samsung.json): pico 5,09%, decode SW | PASS |
| PT-3.07 | Memória após 10 min | F3-T17 | Retirado pelo usuário em 2026-12-02 | RETIRADO |
| PT-3.08 | Partida a frio ≤2 s | F3-T01 | [perf](../perf/fase-3.md): janela 0,70–0,81 s, conteúdo 1,27–1,46 s (exe debug) | PASS |

### 7.7 Segurança
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| ST-3.01 | Nenhuma requisição externa do WebView; CSP | F3-T13 | PROGRESS (F3-T13): `desktop.exe` sem conexões externas; as externas vistas eram do runtime WebView2 | PASS |
| ST-3.02 | Capacidades mínimas do Tauri | F3-T13 | PROGRESS (F3-T13): `capabilities/default.json` conferido | PASS |
| ST-3.03 | Entradas inválidas rejeitadas sem panic | F3-T13 | PROGRESS (F3-T13) | PASS |
| ST-3.04 | Token/chave ausentes de logs, DevTools e títulos | F3-T13 | PROGRESS (F3-T13): título `LocalCamera`, logs sem token | PASS |
| ST-3.05 | DevTools desativadas em release | F3-T13 | PROGRESS (F3-T13): feature `devtools` ausente no release | PASS |
| ST-3.06 | Aprovar via IPC sem pedido pendente é recusado | F3-T13 | PROGRESS (F3-T13), F3-T05 | PASS |

### 7.8 Retirados e histórico
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| LT-3.01 | Soak de 60 min | F3-T17 | Retirado pelo usuário em 2026-12-02 | RETIRADO |
| LT-3.02 | Ciclos minimizar/restaurar | F3-T10 | [d8da1051…/evidence.json](evidence/fase-3/F3-T10/d8da1051c4c74365b05266297cc83313/evidence.json): 10/10 ciclos, retomada ≤407 ms, zero E/F; memória 62,879 MiB/h (limite 20) e FPS 28,169 (mínimo 29,5). Desvios aceitos em 2026-12-01 | DESVIO ACEITO |

### 7.9 Regressão
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| AT-1.xx | Smoke da Fase 1 (AT-1.01 a AT-1.15) | F3-GATE | [fase-1.md](fase-1.md): 15 OK; `cargo test -p lc-server` 107 passam (R-05) | PASS |
| AT-2.xx | Smoke da Fase 2 | F3-GATE | [fase-2-gate-r.md](fase-2-gate-r.md): 41 OK, 7 parciais e 9 pendentes aceitos como desvios em 2026-11-16 | DESVIO ACEITO |
| RS-S.a | `pnpm ci` / CI hospedado | R-03 | GitHub Actions run 48236472455, verde em todas as etapas (lint, typecheck, testes JS, vetores, rustfmt, clippy, testes Rust e E2E) sobre a main `d8c1727` mais o workflow, no PR Deds2000/MyLocalCamera#2 (2026-12-09) | PASS |
| RS-S.b | Celular real → desktop → `vcam-probe` (1 min) | F4-T12 | Adiado e obrigatório no F4-GATE. Decisão do usuário 2026-12-09 | PENDENTE (Fase 4) |
| RS-S.c | Fluxo real: QR → aprovação → vídeo | F3-T17 | [at-3.04-samsung-state.json](evidence/fase-3/F3-T17/at-3.04-samsung-state.json): Samsung, pareamento único, mídia validada; AT-3.01/3.02 | PASS |
| RS-S.d | Zoom/Meet vendo a câmera | F4-T12 | Adiado e obrigatório no F4-GATE. Decisão do usuário 2026-12-09 | PENDENTE (Fase 4) |

USB em RS-S só vale a partir da Fase 5 e não tem linha.

## Checklist §8

- ✔/desvio: "Testes obrigatórios aprovados; metas de PT registradas (ou desvio por ADR)". Os PT estão registrados em [perf/fase-3.md](../perf/fase-3.md). Os desvios (PT-3.01, 3.02, 3.04) foram aceitos por decisão do usuário e não por ADR. Não há pendências bloqueantes.
- ✔: "`docs/composition.md` completo; capturas do catálogo atualizadas" ([composition.md](../composition.md); [capturas](../ui/screens/desktop/)).
- ✔/desvio: "`docs/perf/fase-3.md` com latência, CPU/GPU e decisão final do preview". O relatório registra os desvios aceitos em 2026-12-09 (PT-3.01, PT-3.02, PT-3.04, AT-3.04, AT-3.05) e reconfirma a estratégia B do preview.
- ✔: "`docs/tests/fase-3.md` preenchido" (este arquivo).

## Desvios aceitos

- IT-3.04 e PT-3.01 (Decisão do usuário 2026-12-09): GPU não validada (falha `DXGI_ERROR_DRIVER_INTERNAL_ERROR` 0x887A0020). O decode por software é o caminho aprovado. A medição de software não prova o CPU com GPU.
- PT-3.02 (Decisão do usuário 2026-12-09): p95 50,919 ms contra meta de 15 ms (p50 15,650 ms; 544 quadros, SW forçado). Meta inalterada.
- AT-3.04 no binário atual (Decisão do usuário 2026-12-09): 28,66 FPS contra o mínimo de 29,5 (430 desenhos em 15,006 s; câmera voltada para baixo, no escuro; causa não determinada). O binário anterior mediu 29,64 FPS, PASS. Meta inalterada.
- PT-3.04 e AT-3.05 (Decisão do usuário 2026-12-09): sem método automatizado de vidro a vidro. Meta de 250 ms inalterada. PT-3.03 mede até o canvas (p95 41,085 ms).
- LT-3.02 / F3-T10 (2026-12-01): working set 62,879 MiB/h (limite 20) e FPS médio 28,169 (mínimo 29,5). Evidência bruta continua `INCOMPLETE` pelos limites originais.
- AT-3.15: 150% e 200% de DPI não medidos (registrado no cartão F3-T09).
- AT-2.xx (Fase 2, 2026-11-16): 7 parciais, 9 pendentes e RS-S incompleta aceitos como desvios.
- Retirados (2026-12-02), sem aprovação implícita: AT-3.10, LT-3.01, PT-3.07.
- Adiado para o F4-GATE (Decisão do usuário 2026-12-09): RS-S.b (`vcam-probe`) e RS-S.d (Zoom/Meet), entregáveis de F4-T12.

## Pendências

Nenhuma pendência bloqueante. IT-3.05 é opcional (§7.3) e não foi executado. Ressalva informativa sobre o ST-3.01: a evidência é por processo, e as conexões externas observadas pertencem ao runtime WebView2.

## Resultado do gate (2026-12-09)

**Fase 3: APROVADA COM DESVIOS.** Todos os IDs obrigatórios têm evidência aplicável ou desvio aceito formalmente pelo usuário (decisões de 2026-12-01, 2026-12-02 e 2026-12-09). Nenhuma aprovação de GPU foi inferida do caminho software. O CI hospedado está verde na árvore final. O `vcam-probe` e o fluxo real em Zoom/Meet (RS-S.b/RS-S.d) passaram a ser obrigatórios no F4-GATE.

Limitações explícitas:

- O decode por GPU não está validado. O caminho aprovado é o software.
- PT-3.02 tem p95 de 50,9 ms contra a meta de 15 ms.
- O AT-3.04 deu 28,66 FPS no binário atual.
- Não houve medição de vidro a vidro.
- Os itens que dependem de leitor de tela real e de monitores com DPIs diferentes não foram testados.
- AT-3.15: só 100% de DPI foi medido; 150% e 200% ficaram fora (desvio registrado no cartão F3-T09).
- LT-3.02/F3-T10: memória de 62,879 MiB/h e FPS 28,169 fora dos limites originais (desvio aceito em 2026-12-01).
- RS-S.b/RS-S.d (`vcam-probe`, Zoom/Meet): adiados e obrigatórios no F4-GATE.
