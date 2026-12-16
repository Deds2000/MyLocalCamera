# F7-GATE — Fechar a Fase 7 (sem marco)

**Fase:** 7 · **Depende de:** F7-T03

## Objetivo
Conferir que a limpeza está completa e fechar a fase. O M3 foi cancelado: **não há tag `v0.3.0`**.

## Passos
1. Conferir em `docs/tests/fase-7.md`: CL-7.01–04 e PV-1–5 (F7-T03) PASS com evidência; os 49 IDs do plano como RETIRADO com a decisão e a data. Não é preciso script de gate novo para quatro critérios; se quiser reaproveitar `scripts/tests/fase-6-gate.ps1`, copie para `fase-7-gate.ps1` trocando só os dados.
2. Resultado: **APROVADA** se CL-7.01–04 e PV-1–5 passaram (não há desvio: a retirada do dual é escopo decidido pelo usuário, não desvio de teste). Algum CL falhou → corrigir antes; não fechar.
3. `PROGRESS.md`: F7-GATE `[x]` com uma linha; **Próxima tarefa** = "Planejar a Fase 8 (áudio), após conversa com o usuário".
4. Avisar o usuário: resultado, o que mudou na tela, Fase 8 não iniciada.

## Não faça
- Não criar tag. Não iniciar a Fase 8.

## Commit
`docs(fase-7): fechar a Fase 7 (F7-GATE)`
