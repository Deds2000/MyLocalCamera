# F7-CARDS — Fase 7: câmera dupla cancelada, remoção da opção "Dupla"

**Fase:** 7 · Fonte: decisão do usuário de 2026-12-16 (abaixo) · replanejado em 2026-12-16.
**Executor:** agente principal, direto; revisão = "revisão do próprio agente".

## Decisão do usuário (2026-12-16)

> "Eu quero que eu possa escolher entre utilizar a câmera frontal ou a câmera traseira, mas não precisa enviar as duas simultaneamente ao computador mais. [...] Eu quero poder mudar entre as câmeras enquanto eu tô transmitindo, mas não precisa ter essa opção de duas ao mesmo tempo enviando ao computador."

Consequências:
- **A câmera dupla sai do produto** nos dois modos (duas webcams e PiP). O marco **M3 (`v0.3.0`) é cancelado**; não haverá tag `v0.3.0`.
- **O que o usuário quer já existe:** escolher Traseira/Frontal e trocar durante a transmissão, pelo celular e pelo PC, foi entregue e aprovado na Fase 6 (AT-6.01 p95 1028 ms ≤ 1500, `docs/tests/evidence/fase-6/F6-T05/switch-after-fix.json`; AT-6.02 no celular, F6-T06). Não há trabalho novo de captura.
- **A Fase 7 vira limpeza:** hoje a UI mostra "Dupla"/PiP **desabilitados** com o motivo "Disponível na fase 7" em cinco lugares. Isso some, junto com as chaves de i18n e os tipos que só existem para o dual.
- Os 49 IDs do plano da fase (`docs/phases/fase-7-camera-dupla.md` §7) ficam **RETIRADOS (decisão do usuário 2026-12-16)**; nenhum é PASS. A matriz da fase registra só os critérios da limpeza.
- O plano anterior desta mesma data (dual só em PiP, commit `7ebfd40`) fica no histórico do git e não vale mais.

## Decisões de planejamento (agente, 2026-12-16)

| # | Decisão |
|---|---|
| D1 | **Protocolo sem mudança de versão** (continua 1.1). `camera.mode` segue no `STATE` com o valor `single`; `SET camera.mode=dual` continua `rejected unsupported` (já é o comportamento atual, coberto pelos testes do reducer da F6). `protocol.md` §9 troca "(Fase 7)" por "(não suportado; decisão de 2026-12-16)". Campos `caps.concurrent`/`concurrentModes` ficam no fio como opcionais para não quebrar vetores e pares antigos; não são lidos pela UI. |
| D2 | **Nada muda em `virtualcam/`, no registro, na E1 nem no Rust de decodificação/composição.** Nenhuma ação elevada na fase. |
| D3 | **`CameraMode` da UI do celular** passa a `"back" \| "front"`. O plugin/serviço Android não muda (o reducer já recusa `dual`). |
| D4 | **Atalho "S" (trocar principal/miniatura)** do preview do PC é removido junto com o botão. |
| D5 | **Docs de UI e plano mestre** registram o cancelamento; `docs/phases/fase-7-camera-dupla.md` fica como histórico com aviso no topo. Item "câmera dupla" vai para o backlog pós-v1.0 (§11 do plano mestre) só como registro, sem compromisso. |

## Cartões

| Cartão | Título | Depende de |
|---|---|---|
| [F7-T01](F7-T01.md) | Remover a opção "Dupla" das UIs | F6-GATE |
| [F7-T02](F7-T02.md) | Documentação do cancelamento | F7-T01 |
| [F7-T03](F7-T03.md) | Preview da câmera na tela Transmitindo (pedido do usuário, 2026-12-16) | F7-T02 |
| [F7-GATE](F7-GATE.md) | Fechar a Fase 7 (sem marco) | F7-T03 |

## Critérios da fase (substituem a matriz do plano)

| ID | Critério | Cartão | Classe |
|---|---|---|---|
| CL-7.01 | Nenhuma UI (PC ou celular) mostra Dupla, PiP, "Saída no modo dual" ou "Disponível na fase 7" | F7-T01 | U (RTL) + R (inspeção da UI real via CDP) |
| CL-7.02 | Paridade pt-BR/en sem chaves órfãs do dual | F7-T01 | U |
| CL-7.03 | Troca Traseira↔Frontal durante a transmissão, pelo celular e pelo PC, sem regressão | F7-T01 | R (um run curto dos harnesses da F6) |
| CL-7.04 | `SET camera.mode=dual` continua recusado sem derrubar a sessão | F7-T01 | U (teste do reducer existente) |

## Convenções

Iguais às da Fase 6 (`docs/tasks/fase-6/F6-GUIA.md` §4–§5): avisar o usuário antes de usar o Samsung, nunca `adb kill-server`, `logcat` filtrado, watchdog e teto de 10 min, evidência sanitizada em `docs/tests/evidence/fase-7/<cartão>/`.
