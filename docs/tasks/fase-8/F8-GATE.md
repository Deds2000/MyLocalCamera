# F8-GATE — Fechar a Fase 8 (marco M4: "Áudio do celular via VB-CABLE")

**Fase:** 8 · **Executor:** agente principal (Opus) · **Depende de:** F8-T08

## Objetivo
Conferir os 62 IDs, rodar a regressão em escopo e decidir o marco/tag.

## Leia só isto
- `docs/tasks/fase-8/F8-CARDS.md` (tabela de cobertura)
- `docs/tests/_template.md` e `docs/tests/evidence/fase-8/F8-T08/`
- `docs/tasks/fase-7/F7-GATE.md` (modelo de gate curto)

## Passos
1. `docs/tests/fase-8.md`: uma linha por ID, 62 no total: **U 3** (UT-8.01, 8.04, 8.06), **R 1** (IT-8.01 adaptado) e **58 RETIRADO** (14 driver próprio/S4; 38 testes mínimos; 6 retirados antes), cada um com o motivo. Nenhum RETIRADO conta como PASS. O áudio fora desse escopo é "investigado se o usuário relatar problema".
2. Regressão em escopo, um comando por vez: `pnpm run ci`; um run curto dos harnesses de câmera da F6 com o áudio ligado (fps ≥ 28 e mesmo `STREAM_CONFIG`); `git diff --stat main -- virtualcam` vazio.
3. Provar que não há driver nosso nem ação elevada no repositório: `rg` por `bcdedit|testsigning|HKLM` nos arquivos da fase (esperado: nenhum).
4. Resultado: **APROVADA** se U e R passaram e a regressão está verde; senão corrigir antes de fechar.
5. Marco: **decidir a tag aqui** (`v0.4.0` com o título "Áudio do celular via VB-CABLE", outra numeração ou nenhuma, já que o M3 foi cancelado) e dizer ao usuário. Só criar tag com o sim explícito dele.
6. `PROGRESS.md`: F8-GATE `[x]` com uma linha; **Próxima tarefa** = "Planejar a Fase 9, após conversa com o usuário". Avisar o usuário: resultado e Fase 9 não iniciada.

## Verificação
```powershell
pnpm run ci                                            # timeout da ferramenta: 600000 ms
cargo clippy --workspace --all-targets -- -D warnings  # timeout da ferramenta: 600000 ms
git diff --stat main -- virtualcam                     # esperado: vazio
rg -n "bcdedit|testsigning|HKLM" crates desktop/src-tauri/src mobile/src scripts/tests/fase-8   # esperado: nenhum
```

## Não faça
- Não criar tag sem confirmação explícita. Não iniciar a Fase 9. Não reclassificar RETIRADO como PASS. Não repetir testes já aprovados.

## Critério de pronto
- [ ] `docs/tests/fase-8.md` com os 62 IDs (3 + 1 + 58 = 62); regressão verde; `PROGRESS.md` atualizado.

## Commit
`docs(fase-8): fechar a Fase 8 (F8-GATE)`
