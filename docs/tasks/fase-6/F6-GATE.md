# F6-GATE — Portão da Fase 6 (M2)

**Fase:** 6 · **Depende de:** F6-T12

## Objetivo

Conferir com um script que a matriz da fase é coerente, decidir o resultado e fechar o marco M2 (Fases 5 e 6).

## Leia só isto

- `scripts/tests/fase-5-gate.ps1` (é o modelo, inteiro)
- `docs/tests/fase-6.md`

## Passos

### Passo 1 — o script

Copie `scripts/tests/fase-5-gate.ps1` para `scripts/tests/fase-6-gate.ps1` e troque só os dados:

| No script | Valor para a Fase 6 |
|---|---|
| caminho da matriz | `docs/tests/fase-6.md` |
| pasta de evidência | `docs/tests/evidence/fase-6/` |
| IDs esperados (53) | UT-6.01–15, IT-6.01–06, AT-6.01–13, FT-6.01–09, PT-6.01–05, ST-6.01–03, LT-6.01–02 |
| retirados | `LT-6.01`, `LT-6.02`, `FT-6.05` |
| `$userDeviations` | `FT-6.08` |
| `$simulations` | `IT-6.03`, `AT-6.06`, `AT-6.07`, `AT-6.11`, `FT-6.01`, `FT-6.02`, `FT-6.06`, `PT-6.04` |
| cartões que precisam estar `[x]` | `F6-T01a`, `F6-T01b`, `F6-T02` … `F6-T12` |

Atenção a duas coisas que o script da Fase 5 pode assumir: IDs com `-5.` em expressões regulares (trocar por `-6.`) e cartões com sufixo só numérico (`T\d+`); aqui existem `T01a` e `T01b`.

### Passo 2 — rodar

```powershell
pwsh -NoProfile -File scripts/tests/fase-6-gate.ps1
```
Timeout 120000. Esperado: código de saída 0. Se falhar, corrija a **matriz ou o `PROGRESS.md`**, não afrouxe o script.

### Passo 3 — decidir

| Situação da matriz | Resultado |
|---|---|
| nenhum PENDENTE, nenhum desvio | APROVADA |
| nenhum PENDENTE, só RETIRADO e desvios já aceitos pelo usuário | APROVADA COM DESVIOS |
| algum PENDENTE | **não feche a fase.** Liste os pendentes ao usuário, com o número medido de cada um, e pergunte se aceita o desvio ou se quer a correção |

Os desvios das linhas `$simulations` e `$userDeviations` já foram aceitos em 2026-12-11 (P1–P8), **desde que o teste tenha rodado e passado**.

### Passo 4 — registrar

- Resultado e data no fim de `docs/tests/fase-6.md`.
- `PROGRESS.md`: `F6-GATE` `[x]` com uma linha de resumo; **Próxima tarefa** = "Planejar a Fase 7, após conversa com o usuário".

### Passo 5 — commit e tag

Faça o commit e **depois** mova a tag (decisão P9), só local:

```powershell
git tag -f -a v0.2.0 -m "M2: Fases 5 e 6"
```

Confira com `git show v0.2.0 --stat` que ela aponta para o commit do gate. **Sem push.**

### Passo 6 — avisar

Mensagem ao usuário: resultado, o que ele pode usar agora, lista de desvios em linguagem simples e que a Fase 7 não foi iniciada.

## Não faça

- Não inicie a Fase 7.
- Não faça push da tag.

## Critério de pronto

- [ ] `fase-6-gate.ps1` com saída 0.
- [ ] Resultado registrado, tag local movida, usuário avisado.

## Commit

`docs(fase-6): consolidar gate da Fase 6 (F6-GATE)`
