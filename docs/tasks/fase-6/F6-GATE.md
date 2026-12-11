# F6-GATE — Portão da Fase 6 (M2)

> **Regras vigentes (AGENTS.md):** um cartão por vez; leia só o que o cartão manda. O Qwen4 só edita arquivos (sem comandos, builds, testes, ADB ou commit): entregue o diff e pare; o agente principal roda a Verificação com timeout explícito (teto de 10 min por teste) e faz o commit seletivo. Evidência de aparelho vem do Samsung real via ADB, com aviso prévio ao usuário; mock/unitário só para os IDs U do cartão. Texto de UI só por chave i18n (pt-BR e en); Rust/Kotlin enviam códigos. Sem segredo, serial ou IP em log/evidência. Não invente API: confira no código da dependência.

**Fase:** 6 · **Executor:** agente · **Depende de:** F6-T12 · **Tempo:** ~2 h

## Objetivo
Auditar a Fase 6 e decidir: APROVADA, APROVADA COM DESVIOS (só desvios aceitos pelo usuário) ou REPROVADA.

## Passos
1. Criar `scripts/tests/fase-6-gate.ps1` copiando `scripts/tests/fase-5-gate.ps1` e trocando: lista de 53 IDs (UT-6.01–15, IT-6.01–06, AT-6.01–13, FT-6.01–09, PT-6.01–05, ST-6.01–03, LT-6.01–02), retirados (`LT-6.01`, `LT-6.02` + os que o usuário retirar nas decisões P*), `$userDeviations` e `$simulations` conforme as respostas P1–P8, cartões F6-T01a…F6-T12 marcados `[x]` em `PROGRESS.md` (F6-T11 pode estar retirado por P1).
2. Rodar: `pwsh -NoProfile -File scripts/tests/fase-6-gate.ps1` (timeout 120000). Saída 0 = coerente.
3. Critérios do gate (do plano da fase): convergência sem divergência (UT-6.05 + AT-6.03 + IT-6.03 conforme P1); troca de câmera ≤ 1,5 s p95 (PT-6.01); espelho/rotação ≤ 50 ms (PT-6.03); câmera virtual não pisca (IT-6.05/AT-6.10); ABR converge (PT-6.04 conforme P2); sem regressão (RS-S, smoke AT-5, RS-F).
4. Registrar o resultado em `docs/tests/fase-6.md` e em `PROGRESS.md`; avisar o usuário com a lista de desvios.
5. Tag (decisão P9): se (a), `git tag -f -a v0.2.0 -m "M2: Fases 5 e 6"` **local, sem push**; se (b), `v0.2.1`.
6. **Não** iniciar a Fase 7: avisar o usuário e esperar a decisão de planejamento.

## Critério de pronto
- [ ] Gate script com saída 0; nenhum PENDENTE sem decisão registrada; resultado comunicado ao usuário.

## Commit
`docs(fase-6): consolidar gate da Fase 6 (F6-GATE)`
