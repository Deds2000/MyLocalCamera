# Relatório de testes — Fase 7 (remoção da câmera dupla)

Decisão do usuário (2026-12-16): a câmera dupla foi cancelada; basta escolher Traseira ou Frontal e trocar durante a transmissão (entregue na Fase 6). A fase passou a ser a remoção da opção "Dupla". Plano: `docs/tasks/fase-7/F7-CARDS.md`.

## Critérios da fase

| ID | Critério | Evidência | Resultado |
|---|---|---|---|
| CL-7.01 | Nenhuma UI mostra Dupla, PiP, "Saída no modo dual" ou "Disponível na fase 7" | RTL (`camera-tab.test.tsx`, `toolbar.test.tsx`, `screens.test.tsx`) + varredura do `mobile/dist` sem ocorrências ([README](evidence/fase-7/F7-T01/README.md)) | PASS |
| CL-7.02 | Paridade pt-BR/en sem chaves órfãs do dual | 17 chaves removidas (16 + `desktop.camera.swap`); `@localcamera/shared` 37/37 | PASS |
| CL-7.03 | Troca Traseira↔Frontal durante a transmissão, pelo PC e pelo celular | [switch-pc.json](evidence/fase-7/F7-T01/switch-pc.json) 20/20; [switch-phone-clean.json](evidence/fase-7/F7-T01/switch-phone-clean.json) 14/14 (duas rodadas anteriores com o celular em uso registradas no README) | PASS |
| CL-7.04 | `SET camera.mode=dual` continua recusado sem derrubar a sessão | `:app:testDebugUnitTest --tests "*StateReducer*"` verde (Kotlin sem mudança) | PASS |
| PV-1 | Preview do celular mostra vídeo ao vivo | [preview.json](evidence/fase-7/F7-T03/preview.json) | PASS |
| PV-2 | Transmissão ao PC sem perda com o preview ligado (fps ≥ 28, mesmo modo) | idem: mediana 29,8 fps, 1920×1080@30 | PASS |
| PV-3 | Preview acompanha a troca Traseira/Frontal | idem: 4/4 | PASS |
| PV-4 | Esconder/mostrar o preview sem afetar a transmissão | idem: 29,7 fps escondido | PASS |
| PV-5 | Segundo plano e volta: transmissão contínua, preview volta | idem: 201 quadros em segundo plano, mesmo PID | PASS |
| PV-6 | Preview segue o Girar (pedido do usuário 2026-12-16) | idem: 4/4 em ~0,6 s | PASS |

## IDs do plano original (49)

| ID | Origem | Resultado |
|---|---|---|
| UT-7.01 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| UT-7.02 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| UT-7.03 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| UT-7.04 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| UT-7.05 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| UT-7.06 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| UT-7.07 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| UT-7.08 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| UT-7.09 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| UT-7.10 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| UT-7.11 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| IT-7.01 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| IT-7.02 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| IT-7.03 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| IT-7.04 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| IT-7.05 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| IT-7.06 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.01 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.02 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.03 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.04 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.05 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.06 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.07 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.08 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.09 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.10 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.11 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.12 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| AT-7.13 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| FT-7.01 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| FT-7.02 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| FT-7.03 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| FT-7.04 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| FT-7.05 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| FT-7.06 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| FT-7.07 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| FT-7.08 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| PT-7.01 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| PT-7.02 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| PT-7.03 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| PT-7.04 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| PT-7.05 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| PT-7.06 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| ST-7.01 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| ST-7.02 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| LT-7.01 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| LT-7.02 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |
| LT-7.03 | plano original da câmera dupla | RETIRADO (decisão do usuário, 2026-12-16: câmera dupla cancelada) |

**Resultado:** **APROVADA** (F7-GATE, 2026-12-16). CL-7.01–04 e PV-1–6 PASS no Samsung real; os 49 IDs do plano original RETIRADOS por decisão do usuário (câmera dupla cancelada), sem desvio de teste. Marco M3 cancelado: sem tag `v0.3.0`.
