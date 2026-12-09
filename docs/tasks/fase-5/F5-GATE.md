# F5-GATE — Aprovação da Fase 5 / marco M2

> **Regras vigentes (AGENTS.md, 2026-12-09):** evidência decisiva de Android/USB/rede vem do Samsung físico operado pela IA via ADB; `fake-adb`/mocks só para os critérios de lógica que o cartão pede explicitamente (UT/IT marcados), classificados como `unitário`/`mock` e sem aprovar teste de aparelho. Cada comando com timeout/watchdog (teto de 10 min por teste). Critério que exigir ação física (puxar cabo, trocar roteador, segundo PC, outra rede, 24 h) sem automação segura fica PENDENTE/bloqueado com a decisão mínima pedida ao usuário; nunca manual delegado. A IA não reinicia, suspende nem troca de usuário no host. Texto de UI só por chave i18n (pt-BR e en); sem segredos em logs.

**Fase:** 5 · **Executor:** agente · **Depende de:** F5-T11, F5-T13 · **Estimativa:** 0,5 dia + tempo de resposta do usuário

## Objetivo

Reconciliar `docs/tests/fase-5.md` (56 IDs: 51 ativos — 11 UT, 6 IT, 14 AT, 9 FT, 5 PT, 5 ST, 1 LT — + 5 retirados: LT-5.02, LT-5.03, FT-5.10, ST-5.05, AT-5.15) e decidir **APROVADA**, **APROVADA COM DESVIOS** (só com decisão explícita do usuário) ou **NÃO APROVADA**. Tag `v0.2.0` local (sem push) só com aprovação ou desvios aceitos. Avisar o usuário antes de iniciar a Fase 6.

## Passos

1. Criar `scripts/tests/fase-5-gate.ps1` no molde de `scripts/tests/fase-4-gate.ps1` (auditoria estática, não executa testes nem toca o aparelho): 56 IDs únicos; estados válidos; os 5 retirados como RETIRADO e fora de PASS; DESVIO ACEITO (simulação) só nos IDs das três simulações aceitas em 2026-12-09; nenhum PENDENTE sem decisão registrada; links de evidência existentes e não vazios; contagens do resumo iguais às da matriz; F5-T01–T13 marcadas `[x]` no `PROGRESS.md`; nenhuma linha de evidência com padrão de serial/IP/token completo.
2. Conferir o checklist de saída da fase (§8): testes obrigatórios, metas de PT registradas (PT-5.01 mediana, PT-5.02, PT-5.03 taxa, PT-5.04 CPU, PT-5.05), README, relatório.
3. Revisão do próprio agente (registrada como tal) dos diffs sensíveis da fase: chamadas ao `adb` (injeção, vetor de argumentos), janela USB, TXT do mDNS e, se o caminho (b) de F5-T07 tiver sido usado, ações de firewall da E1. Para cada um, apontar o teste que cobre.
4. Pedir ao usuário, numa mensagem só, as decisões pendentes (lista de `F5-CARDS.md` e da seção de pendências do relatório): retirar ou aceitar como desvio cada ID P restante (incluindo AT-5.06 e AT-5.07, cujas simulações não foram aceitas) e decidir sobre elevação se F5-T07 ou AT-4.14 tiverem ficado bloqueados. As decisões de 2026-12-09 (download, AT-5.15, simulações aceitas) já valem e não são perguntadas de novo.
5. Com as respostas: atualizar a matriz, rodar o gate de novo, registrar o veredito no relatório e no `PROGRESS.md`, criar a tag `v0.2.0` se aplicável e informar o usuário sobre a Fase 6 (sem iniciá-la).

## Verificação

```powershell
pwsh -NoProfile -File scripts/tests/fase-5-gate.ps1     # timeout 120000 ms
git diff --check
```

## Critério de pronto

- [ ] `fase-5-gate.ps1` sai 0 com a matriz final.
- [ ] Veredito registrado com as decisões do usuário citadas (data e texto).
- [ ] Tag `v0.2.0` criada só se APROVADA ou APROVADA COM DESVIOS; sem push.
- [ ] Usuário avisado antes da Fase 6.

## Commit

`docs(usb-descoberta): consolidar gate da Fase 5 (F5-GATE)`
