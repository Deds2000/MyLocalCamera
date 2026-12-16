# F7-GATE — Portão da Fase 7 (M3)

**Fase:** 7 · **Depende de:** F7-T13

## Objetivo
Conferir por script que a matriz é coerente, decidir o resultado e fechar o marco M3 (`v0.3.0`).

## Leia só isto
- `scripts/tests/fase-6-gate.ps1` (modelo, inteiro)
- `docs/tests/fase-7.md`

## Passos
1. Copiar `fase-6-gate.ps1` para `scripts/tests/fase-7-gate.ps1` e trocar só os dados:

| No script | Valor |
|---|---|
| matriz / evidência | `docs/tests/fase-7.md` / `docs/tests/evidence/fase-7/` |
| IDs esperados (49) | UT-7.01–11, IT-7.01–06, AT-7.01–13, FT-7.01–08, PT-7.01–06, ST-7.01–02, LT-7.01–03 |
| retirados (19) | AT-7.09, PT-7.05, LT-7.01, LT-7.03, UT-7.08, IT-7.02, IT-7.03, AT-7.05, AT-7.06, AT-7.12, AT-7.13, FT-7.05, FT-7.07, PT-7.06, LT-7.02, ST-7.01, FT-7.04, FT-7.06, AT-7.10 |
| `$simulations` | FT-7.02, AT-7.07, FT-7.08, AT-7.08, FT-7.03, IT-7.04, FT-7.01, AT-7.03, AT-7.02, IT-7.06 |
| cartões `[x]` | F7-T01 … F7-T13 |

Conferir a contagem: 11 UT + 6 IT + 13 AT + 8 FT + 6 PT + 2 ST + 3 LT = 49 (o AT-7.09 e o PT-7.05 entram como RETIRADO).
2. `pwsh -NoProfile -File scripts/tests/fase-7-gate.ps1` (timeout 120000). Falhou → corrigir matriz ou `PROGRESS.md`, nunca afrouxar o script.
3. Decidir: sem PENDENTE e sem desvio → APROVADA; só RETIRADO e desvios aceitos → APROVADA COM DESVIOS; algum PENDENTE → listar ao usuário com o número medido e perguntar (não fechar). **Confirmar com o usuário** as duas aplicações da decisão de apps de 2026-12-09 (AT-7.03 simulação, AT-7.10 retirado) e as simulações por gancho (aceitas em princípio em 2026-12-16, Q2/Q3).
4. Registrar o resultado no fim de `docs/tests/fase-7.md` e no `PROGRESS.md` (F7-GATE `[x]`, **Próxima tarefa** = "Planejar a Fase 8, após conversa com o usuário").
5. Commit e depois tag local: `git tag -a v0.3.0 -m "M3: camera dupla (PiP)"`. **Sem push.**
6. Avisar o usuário: resultado, o que dá para usar, desvios em linguagem simples, Fase 8 não iniciada.

## Não faça
- Não iniciar a Fase 8. Não fazer push.

## Critério de pronto
- [ ] `fase-7-gate.ps1` exit 0; resultado registrado; tag local; usuário avisado.

## Commit
`docs(fase-7): consolidar gate da Fase 7 (F7-GATE)`
