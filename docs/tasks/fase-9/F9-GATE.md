# F9-GATE — Fechar a Fase 9 (marco M5: v1.0.0)

**Fase:** 9 · **Executor:** agente principal (Opus) · **Depende de:** F9-T07

## Objetivo
Conferir os 39 IDs, rodar a regressão em escopo, registrar tamanhos e decidir a tag `v1.0.0` **com o sim explícito do usuário**.

## Leia só isto
- `docs/tasks/fase-9/F9-CARDS.md` (tabela de cobertura e decisões)
- `docs/tests/_template.md` e `docs/tests/evidence/fase-9/`
- `docs/tasks/fase-8/F8-GATE.md` (modelo de gate curto)

## Passos
1. `docs/tests/fase-9.md`: uma linha por ID, **39** no total: **U 1** (UT-9.07), **R 9** (IT-9.01, AT-9.08, AT-9.09, ST-9.01..05, PT-9.04) e **29 RETIRADO** (6 + 2 + 3 + 4 + 3 + 5 + 2 + 4), cada um com o motivo da tabela. Nenhum RETIRADO conta como PASS; "validado só neste PC, sem VM" aparece como limite conhecido. PT-9.04: tamanho do instalador (`F9-T03`) e do APK (`F9-T05`), sem meta.
2. Regressão **em escopo**, um comando por vez: `pnpm run ci` e `cargo clippy --workspace --all-targets -- -D warnings`; RS-F completa **retirada**. O smoke de F9-T07 cobre "o app instalado funciona".
3. Higiene: `git status` sem chave/senha/`.apk`/`.jks`; `rg -n "bcdedit|testsigning" scripts crates desktop/src-tauri/src` sem achado novo; `git diff --stat main -- virtualcam` vazio; sem tarefa E1 nem regra `LocalCamera-DevE1-*` criada pela fase; o PC termina na linha de base do F9-T07 (câmera, `FrameServer`).
4. Resultado: **APROVADA** se U e R passaram e a regressão está verde; senão corrigir antes de fechar.
5. **Tag:** propor `v1.0.0` ("LocalCamera 1.0.0: webcam e microfone do celular, instalador do Windows") e **só criar com o sim explícito do usuário**; dizer que o instalador não é assinado e que a chave do APK está fora do repositório (backup é do usuário). Sem o sim, não criar.
6. `PROGRESS.md`: F9-GATE `[x]` com uma linha; **Próxima tarefa** = "Projeto concluído; backlog fora do escopo (segundo plano, polimento) só com nova decisão do usuário". Comunicar o resultado e a lista de itens retirados.

## Verificação
```powershell
pnpm run ci                                                      # timeout da ferramenta: 600000 ms
cargo clippy --workspace --all-targets -- -D warnings            # timeout da ferramenta: 600000 ms
git status --short                                               # esperado: só docs/evidências da fase
git diff --stat main -- virtualcam                               # esperado: vazio
pwsh -NoProfile -File scripts/Test-LcResidue.ps1                 # timeout 60000 ms; esperado: clean=true
```

## Não faça
- Não criar tag sem confirmação explícita; não reclassificar RETIRADO como PASS; não repetir testes já aprovados (T07 não se repete); não pedir ao usuário para operar o aparelho/PC além do clique no UAC já previsto.

## Critério de pronto
- [ ] `docs/tests/fase-9.md` com 39 IDs (1 + 9 + 29 = 39); regressão verde; `PROGRESS.md` atualizado; decisão da tag registrada.

## Commit
`docs(fase-9): fechar a Fase 9 (F9-GATE)`
