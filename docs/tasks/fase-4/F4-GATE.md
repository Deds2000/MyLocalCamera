# F4-GATE — Aprovação da Fase 4 / marco M1

**Fase:** 4 · **Executor:** agente · **Depende de:** F4-T10, F4-T11, F4-T12

## Objetivo

Consolidar evidências e limitações da câmera virtual antes da decisão de aprovação da fase e da tag `v0.1.0`.

## Passos

1. Conferir que F4-T01–T12 estão concluídas ou têm classificação explícita; F4-T08 é N/A conforme ADR 0002.
2. Auditar os 54 IDs UT/IT/AT/FT/PT/ST/LT contra `docs/tests/fase-4.md`; cada ID deve ter resultado, evidência e versão, ou limitação precisa como PENDENTE/PARCIAL/bloqueado/N/A justificado.
   - IDs retirados por decisão do usuário devem constar em lista própria, sem classificação PASS, e continuam contabilizados na reconciliação.
3. Confirmar que nenhuma simulação foi promovida a resultado de app real, celular, outra conta, rede remota, suspensão, RDP ou latência física.
4. Verificar relatório, README/matriz de apps, comandos de reprodução, versões e cleanup.
5. Conferir `RS-S` e os smoke tests `AT-1/2/3`, além dos gates exigidos pela especificação para Fases 0–4. Não repetir soaks nem testes longos se houver evidência aprovada que cubra exatamente versão e critério.
6. Se restar critério sem automação fiel, manter a fase não aprovada e registrar a decisão técnica/aceitação necessária; não solicitar operação manual do usuário.
7. Criar a tag `v0.1.0` somente quando todos os critérios obrigatórios estiverem aprovados ou houver desvio formal aceito.

## Verificação

```powershell
pwsh -NoProfile -File scripts/tests/fase-4-gate.ps1
git diff --check
```

Revisar manualmente apenas os artefatos do repositório; evidências de UI/aparelho devem ter sido coletadas e inspecionadas pela IA via automação/ADB nos cartões correspondentes.

## Critério de pronto

- Matriz de 54 IDs reconciliada sem omissões e sem aprovação inferida.
- Gate registra claramente APROVADA, APROVADA COM DESVIOS (com decisão) ou NÃO APROVADA.
- Tag/versão só é criada quando o critério de release estiver satisfeito.

## Commit

`docs(camera-virtual): consolidar gate da Fase 4 (F4-GATE)`
