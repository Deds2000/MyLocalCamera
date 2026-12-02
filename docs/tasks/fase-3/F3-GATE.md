# F3-GATE — Aprovação da Fase 3

**Fase:** 3 · **Executor:** agente · **Depende de:** F3-T07, F3-T14c, F3-T17

## Objetivo

Consolidar a decisão de aprovação usando os requisitos existentes de `docs/phases/fase-3-desktop-ui-e-preview.md` §§7–8. Este cartão reconcilia o gate ausente; não cria requisito novo nem dispensa GPU.

F3-T14 era uma referência agregadora sem cartão/entrega própria. O trabalho correspondente é rastreado por T14a, T14b, T14a2 e T14c; não implementar um segundo agregador. Conferir todos esses subcartões no fechamento.

## Leia só isto

Este cartão, a matriz/checklist §§7–8 da especificação e os relatórios/evidências referenciados por cada critério.

## Passos

1. Executar o guard de gate. F3-T07-SW pronta não substitui F3-T07 completa.
2. Conferir todos os cartões F3, inclusive T14a/b/a2/c, e reconciliar todos os IDs da matriz em `docs/tests/fase-3.md`.
3. Para IT-3.04, exigir evidência integral hardware/software com 300 AUs, PTS comparáveis e média de luma ≤2/255. Ignorado, filtrado ou diagnóstico parcial continuam pendentes; não repetir GPU sem causa concreta resolvida.
4. Conferir `docs/composition.md`, capturas do catálogo, `docs/perf/fase-3.md`, decisão do preview e metas de desempenho. Medição software não aprova PT-3.01, cujo cenário especifica decodificação GPU.
   Aplicar a decisão do usuário (2026-12-02): AT-3.10, LT-3.01 e PT-3.07 estão retirados do escopo. PT-3.01/3.06 usam medições breves no cenário exigido; PT-3.01 conserva o requisito de decodificação GPU. Preservar a evidência histórica de LT-3.02, concluído com desvios aceitos.
5. Conferir RS-S e smoke AT-1.xx/AT-2.xx. A aprovação da Fase 2 com desvios não aprova automaticamente a regressão da Fase 3.
6. Reutilizar evidência aplicável; não repetir soaks/medições apenas para formatar relatório.
7. Registrar APROVADA, APROVADA COM DESVIOS (somente com decisão explícita) ou NÃO APROVADA. Não reclassificar pendência como conformidade.
8. Avisar o usuário quando a Fase 3 estiver concluída e antes de iniciar a Fase 4, conforme solicitado.

## Verificação

```powershell
pwsh -NoProfile -File scripts/tests/fase-3-readiness.ps1 -Mode Release
git diff --check
```

O guard é necessário, mas não suficiente: verifica pré-requisitos documentais, não aprova a fase nem executa GPU. A matriz e as evidências devem ser revisadas pela IA.

## Não faça

- Não aprovar release pelo verde da suíte software.
- Não aceitar desvio, alterar meta ou introduzir FFmpeg implicitamente.
- Não pedir execução/coleta manual ao usuário.

## Critério de pronto

- [ ] Todos os IDs obrigatórios têm evidência aplicável ou desvio formalmente aceito.
- [ ] IT-3.04 está aprovado ou tem decisão formal de desvio; nenhuma aprovação inferida de SW.
- [ ] Relatórios, composição, capturas e regressão reconciliados.
- [ ] Resultado do gate e limitações são explícitos.
- [ ] Usuário avisado antes da transição à Fase 4.

## Commit

`docs(testes): consolidar gate da Fase 3 (F3-GATE)`
