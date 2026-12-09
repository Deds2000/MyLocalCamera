# F5-GATE — Aprovação da Fase 5 / marco M2

> **Regras vigentes (AGENTS.md, 2026-12-09):** evidência decisiva de Android/USB/rede vem do Samsung físico operado pela IA via ADB; `fake-adb`/mocks só para os critérios de lógica que o cartão pede explicitamente (UT/IT marcados), classificados como `unitário`/`mock` e sem aprovar teste de aparelho. Cada comando com timeout/watchdog (teto de 10 min por teste). Critério que exigir ação física (puxar cabo, trocar roteador, segundo PC, outra rede, 24 h) sem automação segura fica PENDENTE/bloqueado com a decisão mínima pedida ao usuário; nunca manual delegado. A IA não reinicia, suspende nem troca de usuário no host. Texto de UI só por chave i18n (pt-BR e en); sem segredos em logs.

**Fase:** 5 · **Executor:** agente · **Depende de:** F5-T11, F5-T13

## Objetivo

Reconciliar `docs/tests/fase-5.md` (56 IDs: 11 UT, 6 IT, 15 AT, 10 FT, 5 PT, 6 ST, 1 LT + LT-5.02/03 retirados) e decidir APROVADA, APROVADA COM DESVIOS (com decisão do usuário) ou NÃO APROVADA. Não rodar RS-S/AT-2.xx/AT-4.14 de novo se houver evidência aprovada da mesma árvore; senão, rodar o mínimo no Samsung real. Tag `v0.2.0` só com aprovação ou desvio aceito; avisar o usuário antes de iniciar a Fase 6. Reavaliar com o usuário a remoção da tarefa E1.

## Verificação

```powershell
pwsh -NoProfile -File scripts/tests/fase-5-gate.ps1
git diff --check
```

## Commit

`docs(usb-descoberta): consolidar gate da Fase 5 (F5-GATE)`
