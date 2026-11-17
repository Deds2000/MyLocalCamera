# F4-CARDS — Gerar cartões da Fase 4

**Fase:** 4 · **Executor:** agente · **Depende de:** —

## Objetivo

Gerar em `docs/tasks/fase-4/` os cartões da fase, alinhados à especificação `docs/phases/fase-4-camera-virtual.md`, às decisões já aprovadas nos ADRs e ao fluxo do `AGENTS.md`.

## Passos

1. Auditar a matriz da fase, os ADRs aceitos e as dependências externas.
2. Mapear cada ID de teste a um único cartão com resultado observável e limites de automação.
3. Construir e conferir o DAG, gerar cartões e incluir links no `PROGRESS.md`.

## Critério de pronto

- DAG sem ciclos e cada cartão com no máximo três dependências diretas.
- 100% dos IDs de teste da Fase 4 mapeados a cartões e critérios verificáveis.
- Executor, passos, verificação, critério de pronto e mensagem de commit por cartão.
- Nenhuma decisão arquitetural nova inferida pelo agente; lacunas são perguntadas antes de implementar.

## Decisões aplicáveis

- ADR 0002 manda usar Media Foundation, `MFCreateVirtualCamera`, CLSID em HKLM e DLL em caminho de máquina. **Sem `regsvr32` e sem fallback DirectShow**; F4-T08 é N/A.
- ADR 0003/S2 manda o app criar/servir o named pipe com DACL restrita ao SID do usuário instalador e LocalService; a DLL conecta como cliente; clientes remotos são rejeitados.
- `docs/composition.md` ainda é responsabilidade de F3-T08. F4-T04/F4-T12 dependem dela para composição NV12/orientação; não criar regra alternativa.
- Testes dependentes de consumidor real, outra conta, elevação, RDP, suspensão, rede remota, app de terceiros ou latência física só passam com harness fiel e seguro. Sem ele, registrar bloqueado/PENDENTE/PARCIAL; nunca delegar ação ou coleta ao usuário.
- S1/S2 são evidência histórica dos spikes, não aprovação automática do produto.

## Matriz de cobertura primária — 54 IDs

Cada ID aparece uma vez abaixo e tem critérios detalhados no cartão indicado.

| Cartão | IDs cobertos |
|---|---|
| F4-T01 | ST-4.05 |
| F4-T02 | UT-4.01, ST-4.04 |
| F4-T03 | UT-4.02, UT-4.03, UT-4.04 |
| F4-T04 | UT-4.05, UT-4.06, UT-4.07, UT-4.08, FT-4.07, ST-4.01, ST-4.02 |
| F4-T05 | AT-4.13, FT-4.03 |
| F4-T06 | FT-4.04, ST-4.03, ST-4.06 |
| F4-T07 | AT-4.12 |
| F4-T08 (N/A) | — |
| F4-T09 | AT-4.07, AT-4.08, AT-4.09, AT-4.11, FT-4.01, FT-4.02, FT-4.05, FT-4.06, FT-4.08, LT-4.01, LT-4.02, LT-4.03 |
| F4-T10 | AT-4.01, AT-4.02, AT-4.03, AT-4.04, AT-4.05, AT-4.06, AT-4.10, AT-4.14, AT-4.15, FT-4.09, FT-4.10, PT-4.04 |
| F4-T11 | IT-4.07, PT-4.02, PT-4.05 |
| F4-T12 | IT-4.01, IT-4.02, IT-4.03, IT-4.04, IT-4.05, IT-4.06, PT-4.01, PT-4.03 |

**Contagem:** UT 8 · IT 7 · AT 15 · FT 10 · PT 5 · ST 6 · LT 3 = **54**.

## DAG

```text
graph TD
  C[F4-CARDS] --> T01
  T01 --> T02
  T01 --> T03
  T02 --> T03
  T02 --> T04
  F3T08[F3-T08] --> T04
  T01 --> T06
  T04 --> T06
  T04 --> T05
  T06 --> T05
  T05 --> T07
  T03 --> T09
  T06 --> T09
  T12 --> T09
  T07 --> T10
  T09 --> T10
  T12 --> T10
  T04 --> T11
  T03 --> T12
  T04 --> T12
  T11 --> T12
  C --> T08["T08 (N/A)"]
  T10 --> GATE[F4-GATE]
  T11 --> GATE
  T12 --> GATE
```

Dependências diretas exatas:

- T01 ← F4-CARDS; T02 ← T01; T03 ← T01,T02.
- T04 ← T02,F3-T08; T06 ← T01,T04; T05 ← T04,T06; T07 ← T05.
- T08 ← F4-CARDS (N/A); T09 ← T03,T06,T12; T10 ← T07,T09,T12.
- T11 ← T04; T12 ← T03,T04,T11; F4-GATE ← T10,T11,T12.

O grafo é acíclico; nenhuma tarefa tem mais de três dependências diretas. Dependência externa F3-T08 permanece explícita.
Ordenação topológica válida: F4-CARDS, F3-T08, T01, T02, T03, T04, T06, T05, T07, T08, T11, T12, T09, T10, F4-GATE.

## Cartões gerados

`F4-T01.md`–`F4-T12.md` e `F4-GATE.md`. Cada cartão inclui executor, dependências, passos, verificação, critério de pronto e commit. F4-T08 registra N/A pelo ADR 0002 e não implementa DirectShow.

## Verificação

Auditar por grep que cada ID entre UT-4.01 e LT-4.03 está listado uma única vez na matriz e tem cartão; conferir a DAG (sem ciclos e máximo 3) e validar que todo link do bloco Fase 4 em `PROGRESS.md` existe.

```powershell
rg -n "UT-4\\.|IT-4\\.|AT-4\\.|FT-4\\.|PT-4\\.|ST-4\\.|LT-4\\." docs/tasks/fase-4
pnpm exec prettier --check docs/tasks/fase-4/*.md PROGRESS.md
git diff --check
```

## Commit

`docs: gerar cartões da Fase 4 (F4-CARDS)`
