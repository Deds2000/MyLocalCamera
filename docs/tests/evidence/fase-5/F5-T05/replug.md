# Replug USB (pedido do usuário, 2026-12-10)

Cenário do usuário: transmitindo pelo cabo, **tirar o cabo, recolocar e clicar Conectar** → o vídeo volta.

Simulação (desvio; nunca PASS puro): sessão USB ao vivo → `am force-stop` do app (derruba o túnel como o cabo
puxado) + `adb reconnect` → reinício do servidor adb ("cabo volta"; único meio de reenumerar o aparelho neste
setup) → Conectar de novo. Harness: `scripts/tests/fase-5/Test-LcUsbLifecycle.ps1 -OnlyReplug` (prazo externo 420 s).
Build: HEAD `447bc7b` + correções de interface desta data (árvore de trabalho). Samsung alvo selecionado pelo
seletor do harness (serial curto `A2HR`). Linhas do tempo: estado da UI via CDP, `reverse --list`, processo do app.

| Execução | 1ª sessão | Sessão caiu | Aparelho voltou | 2ª sessão (vídeo) | Resultado |
|---|---|---|---|---|---|
| run3 ([ui](replug-run3-ui.txt)) | ao vivo em 2,9 s | sim | sim | ao vivo em 2,7 s | PASS_DESVIO_SIMULACAO |
| run5 ([ui](replug-run5-ui.txt)) | ao vivo | sim | sim | ao vivo em 2,7 s | PASS_DESVIO_SIMULACAO |
| run4 / run6 ([json](replug-run6.json), [ui](replug-run6-ui.txt), [eventos](replug-run6-events.txt)) | caiu 36 ms após `streaming` (`idle:peer_closed`) | — | — | — | FAIL **de ambiente**: o usuário estava usando o celular durante o teste (outro app em primeiro plano → app em segundo plano → `peer_closed`) |

Cleanup em todas: desktop encerrado, `reverse` vazio, app parado, nenhum processo adb órfão. O servidor adb é
reiniciado de propósito pela simulação (afeta outros clientes adb do usuário — não rodar com o celular/adb em uso).

Correções de produto feitas a partir deste teste: a tela de erro do preview passou a mostrar a lista de aparelhos
USB com **Conectar** (antes só havia "Tentar de novo", que reinicia o servidor e não ajuda no USB); a tela vazia já
mostra a lista. O teste de **cabo físico de verdade** continua sem automação (ação física).
