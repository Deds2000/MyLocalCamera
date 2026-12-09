# F5-GATE — Aprovação da Fase 5 / marco M2

> **Regras vigentes (AGENTS.md, 2026-12-09):** evidência decisiva de Android/USB/rede vem do Samsung físico operado pela IA via ADB; `fake-adb`/mocks só para os critérios de lógica que o cartão pede explicitamente (UT/IT marcados), classificados como `unitário`/`mock` e sem aprovar teste de aparelho. Cada comando com timeout/watchdog (teto de 10 min por teste). Critério que exigir ação física (puxar cabo, trocar roteador, segundo PC, outra rede, 24 h) sem automação segura fica PENDENTE/bloqueado com a decisão mínima pedida ao usuário; nunca manual delegado. A IA não reinicia, suspende nem troca de usuário no host. Texto de UI só por chave i18n (pt-BR e en); sem segredos em logs.

**Fase:** 5 · **Executor:** agente · **Depende de:** F5-T11, F5-T13 · **Estimativa:** 0,5 dia + tempo de resposta do usuário

## Objetivo

Reconciliar `docs/tests/fase-5.md` (56 IDs: 11 UT, 6 IT, 15 AT, 10 FT, 5 PT, 6 ST, 1 LT + LT-5.02/03 retirados) e decidir **APROVADA**, **APROVADA COM DESVIOS** (só com decisão explícita do usuário) ou **NÃO APROVADA**. Tag `v0.2.0` local (sem push) só com aprovação ou desvios aceitos. Avisar o usuário antes de iniciar a Fase 6.

## Passos

1. Criar `scripts/tests/fase-5-gate.ps1` no molde de `scripts/tests/fase-4-gate.ps1` (auditoria estática, não executa testes nem toca o aparelho): 56 IDs únicos; estados válidos; LT-5.02/03 como RETIRADO e fora de PASS; nenhum SIMULAÇÃO/PENDENTE sem decisão registrada; links de evidência existentes e não vazios; contagens do resumo iguais às da matriz; F5-T01–T13 marcadas `[x]` no `PROGRESS.md`; nenhuma linha de evidência com padrão de serial/IP/token completo.
2. Conferir o checklist de saída da fase (§8): testes obrigatórios, metas de PT registradas (PT-5.01 mediana, PT-5.02, PT-5.03 taxa, PT-5.04 CPU, PT-5.05), README, relatório.
3. Revisão do próprio agente (registrada como tal) dos diffs sensíveis da fase: chamadas ao `adb` (injeção, vetor de argumentos), janela USB, download (origem/destino), TXT do mDNS, ações de firewall da E1. Para cada um, apontar o teste que cobre.
4. Pedir ao usuário, numa mensagem só, as decisões pendentes (lista de `F5-CARDS.md` e da seção de pendências do relatório): aceitar cada simulação S como desvio, retirar ou manter PENDENTE cada P; decidir sobre elevação (firewall UDP 5353/AT-4.14) e download real se ainda não decididos.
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
