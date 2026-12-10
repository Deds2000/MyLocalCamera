# Relatório de testes — Fase 5 (USB e descoberta)

| Campo | Valor |
|---|---|
| Data | 2026-12-10 (em andamento até o re-run do T13/T05/T11 no celular) |
| Commit | `367a027` (branch `fase-4-host`); cada ID referencia a evidência com o build usado |
| Versão do desktop · APK · protocolo | conforme os campos de build de cada JSON de evidência (`buildCommit`, APK e fixture sanitizados) |
| PC | Intel Core i7-10700F · 64 GB RAM · NVIDIA GeForce RTX 3090 · Windows 11 Pro build 26300 |
| Celular | Samsung SM-G781B · Android 13 (SDK 33) · via USB/ADB (identificação sanitizada em cada evidência; serial/IP nunca persistidos) |
| Rede | USB em todos os testes de cabo; Wi-Fi na mesma /24 do desktop (IPs mascarados nas evidências) |
| Responsável | Agente (IA) executa harnesses, ADB e CDP; decisões formais do usuário registradas abaixo |

Fonte dos IDs: `docs/phases/fase-5-usb-e-descoberta.md` §matrizes e `docs/tasks/fase-5/F5-CARDS.md`. Cartões em `../tasks/fase-5/`; evidências em `evidence/fase-5/`. Estados: PASS · PASS (mock/unitário) · DESVIO ACEITO (simulação) — só as três simulações aceitas em 2026-12-09 — · PENDENTE · BLOQUEADO · RETIRADO. Nada foi reclassificado como conformidade sem evidência rastreável. **Retirado não equivale a PASS.** Simulação que passa vira DESVIO ACEITO (simulação), nunca PASS puro.

Decisões do usuário (2026-12-09/10) que afetam esta matriz: (1) **sem download do platform-tools** — se o `adb` não for encontrado, a função USB fica indisponível com mensagem explicativa; FT-5.10 e ST-5.05 retirados e AT-5.09 redefinido como "adb ausente → mensagem e resto do app funcionando"; (2) **firewall UDP 5353 testado primeiro sem regra** — o diagnóstico F5-T07 concluiu caminho (a) `NO_NEW_RULE_NEEDED` (nenhuma regra nova necessária; sem elevação); (3) **AT-5.15 retirado** (app de uso pessoal, já instalado); (4) **princípio geral:** app para uso pessoal — na dúvida sobre cenário raro, propor retirar em vez de construir; (5) **simulações:** três aceitas como desvio se passarem (`adb reconnect` no lugar de puxar o cabo — AT-5.03/FT-5.02/LT-5.01/AT-5.14; `hosts` salvo inválido no lugar da mudança de IP do PC — AT-5.05/PT-5.02/FT-5.05; servidor ADB isolado com chave nova no lugar de depuração não autorizada — AT-5.02/IT-5.02/FT-5.03) e **duas não aceitas** (segundo anunciante no lugar do segundo PC — AT-5.07; parar o anúncio no lugar de bloquear o mDNS — AT-5.06: rodam só como dado auxiliar, o ID fica PENDENTE ou é retirado no gate); (6) **sem script com permissão de administrador** (pedido do usuário 2026-12-10): UAC exige um clique do usuário, fisicamente impossível para o agente; a Fase 5 não exige elevação (tudo via ADB) e a tarefa E1 foi removida em 2026-12-09 — RS-S.b/AT-4.14 (câmera virtual) ficam BLOQUEADOS com a decisão registrada; (7) **teto de 10 min por teste** (decisão de 2026-12-02) — LT-5.02/LT-5.03 retirados antes disso por decisão anterior.

## Resumo

| Estado | Linhas |
|---|---:|
| PASS (real) | 16 |
| PASS (mock/unitário) | 18 |
| PASS (integração no host) | 3 |
| DESVIO ACEITO (simulação) | 4 |
| PENDENTE | 10 |
| RETIRADO | 5 |
| **Total** | **56** |

> **Atualização 2026-12-10:** T13 run6, at503 e ft502 executados. Dos 10 PENDENTE, 3 são bloqueio ambiental do `adb reconnect` (AT-5.03, AT-5.14, LT-5.01), PT-5.05 é vidro a vidro sem método; os demais são bloqueados/P por ação física ou elevação (ver "Pendentes e limitações exatas"). Nenhum resultado desta tabela muda sem evidência executada.

## Matriz

### Unitários (11)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| UT-5.01 | Parser de `adb devices -l` (amostras reais + `fake-adb`: device, unauthorized, offline, no permissions, vários, `model:`/`transport_id:`, CRLF, daemon, vazio) | F5-T02 | PROGRESS (F5-T02, `a4e0193`): `cargo test -p desktop --lib adb::devices` | PASS (unitário) |
| UT-5.02 | Localização do `adb`: config → PATH → ANDROID_HOME → pasta do app; `adb_config_invalid` sem fallback silencioso | F5-T01 | [unit-summary.json](evidence/fase-5/F5-T01/unit-summary.json): 10/10 (FS/env falsos) | PASS (unitário) |
| UT-5.03 | Montagem do comando `am start`: URI com `&`, espaços e acentos no `name` chega inteira (`fake-adb` ecoa argv) | F5-T03 (base F5-T12) | PROGRESS (F5-T03, `086b5d0`) | PASS (unitário) |
| UT-5.04 | Fluxo "Conectar": ordem janela USB → `reverse` → `am start`; falha em cada passo para no passo certo com o código certo | F5-T03 | PROGRESS (F5-T03, `086b5d0`) | PASS (unitário) |
| UT-5.05 | Janela USB (Fase 1) integrada: expira em 15 s, uso único (relógio injetado) | F5-T03 | PROGRESS (F5-T03, `086b5d0`) | PASS (unitário) |
| UT-5.06 | Codificação/decodificação do TXT do mDNS; nenhum `token`/`key`/ticket nos bytes | F5-T06 | PROGRESS (F5-T06, `191a06d`); [discovery-host.json](evidence/fase-5/F5-T06/discovery-host.json) (TXT real só `v,id,name,port`) | PASS (unitário) |
| UT-5.07 | Filtro de IPs (privados, não virtuais, IPv4) para um conjunto de adaptadores simulado | F5-T06 | PROGRESS (F5-T06, `191a06d`) | PASS (unitário) |
| UT-5.08 | Cadeia de reconexão (relógio virtual): mDNS ok / mDNS falha→IPs ok / tudo falha; etapas, tempos e mensagens corretos | F5-T09 | PROGRESS (F5-T09, `45faf8b`): ReconnectChainTest 4/4 + PrimaryConnectionTest 13/13 | PASS (unitário) |
| UT-5.09 | Ranking e atualização de `hosts` em `PairingStore`: último IP que funcionou primeiro | F5-T09 | PROGRESS (F5-T09, `45faf8b`): PairingStoreTest 10/10 | PASS (unitário) |
| UT-5.10 | Deduplicação de resultados do NSD por `pcId`; resultado atrasado ignorado; listener parado em todos os caminhos | F5-T08 | PROGRESS (F5-T08, `85cb931`): 7/7 (JVM, `NsdPort` falso) | PASS (unitário) |
| UT-5.11 | RTL: lista de aparelhos USB (cada estado, ADB ausente, erros) + PCs conhecidos (vazio, 1, vários, esquecer com confirmação) | F5-T04 + F5-T10 | PROGRESS (F5-T04, `a7d2ec5`) + (F5-T10, `367a027`): RTL mobile 7/7 | PASS (unitário) |

### Integração (6)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| IT-5.01 | `fake-adb` com um aparelho `device`: Conectar → janela USB, `reverse`, `am start` na ordem; mock conecta de `127.0.0.1` e é aprovado sem diálogo | F5-T03 | PROGRESS (F5-T03, `086b5d0`) | PASS (mock) |
| IT-5.02 | `fake-adb` `unauthorized` → `device`: UI muda de estado em ≤2 s | F5-T02 | PROGRESS (F5-T02, `a4e0193`); a parcela real (S) está em AT-5.02, que ficou PENDENTE | PASS (mock) |
| IT-5.03 | Dois aparelhos simultâneos: cada um com seu `reverse`; só o selecionado conecta; a troca limpa o anterior | F5-T05 | `cargo test -p desktop --test adb_two_devices_fake` 11/11 — PROGRESS (F5-T05) | PASS (mock) |
| IT-5.04 | Anúncio mDNS + cliente de teste na mesma máquina: descobre `pcId`, IP e porta corretos | F5-T06 | PROGRESS (F5-T06, `191a06d`): anunciante real + `mdns-probe`, 3/3 | PASS (integração no host) |
| IT-5.05 | Mudar a porta do servidor: reanúncio com a nova porta em ≤2 s | F5-T06 | PROGRESS (F5-T06, `191a06d`) | PASS (integração no host) |
| IT-5.06 | `androidTest` `Discovery` contra um anunciante de teste na rede: resolve em ≤3 s | F5-T08 | [nsd-real.json](evidence/fase-5/F5-T08/nsd-real.json): 5/5, pior 96 ms | PASS (real) |

### Aceitação (14)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| AT-5.01 | Plugar o cabo (depuração autorizada) e clicar "Conectar": app abre sozinho; vídeo flui **sem diálogo** | F5-T03 | [usb-connect.json](evidence/fase-5/F5-T03/usb-connect.json): primeiro quadro 2.799 ms, `noDialog=true`, reverse criado | PASS (real) |
| AT-5.02 | Cabo com depuração **não** autorizada: UI mostra "autorize no celular" | F5-T04 | [usb-ui.json](evidence/fase-5/F5-T04/usb-ui.json): técnica de servidor ADB isolado inviável no Windows (adb não isola chaves via USERPROFILE/HOME; dois servidores disputam o USB; `~/.android` do usuário intocado) | PENDENTE (bloqueado) |
| AT-5.03 | Puxar o cabo durante a transmissão: sessão cai de forma limpa; "aparelho removido" | F5-T05 | `adb reconnect` (simulação aceita 2026-12-09), run 17:39Z ([at503.json](evidence/fase-5/F5-T05/at503.json)): linha "Reconectando" em 20 ms e mantida ~10 s (`REMOVAL_DEADLINE`), depois o aparelho reaparece no adb como `offline` e a lista mostra "Offline"; o transporte não volta a `device` sozinho (bloqueio ambiental). Nem "volta" nem "removido" ocorreram → critério **não** cumprido | PENDENTE (bloqueio ambiental; PARCIAL) |
| AT-5.04 | Conexão em `127.0.0.1` **fora** da janela de 15 s: fluxo normal (aprovação) | F5-T03 | [usb-connect.json](evidence/fase-5/F5-T03/usb-connect.json): reverse listado, app iniciado, diálogo visto e rejeitado pelo CDP | PASS (real) |
| AT-5.05 | Mudar o IP do PC e tocar em Reconectar no celular: reconecta via mDNS sem QR | F5-T09 | [reconnect-real.json](evidence/fase-5/F5-T09/reconnect-real.json): simulação (S) com `hosts` veneno; nenhum diálogo; IP real no topo | DESVIO ACEITO (simulação) |
| AT-5.06 | Bloquear mDNS (desligar a regra): cai para os últimos IPs; se mudaram, pede QR | F5-T07 | [diagnostico.json](evidence/fase-5/F5-T07/diagnostico.json): 52 regras cobrem UDP 5353 (caminho (a), sem regra nova); desligar a regra de verdade exige admin; simulação não aceita | PENDENTE (P) |
| AT-5.07 | Dois PCs na mesma rede com o app: conecta ao `pcId` correto | F5-T08 | [nsd-real.json](evidence/fase-5/F5-T08/nsd-real.json) + dado auxiliar (dois anunciantes no mesmo host, `pcId`s distintos); exige segundo PC real; simulação não aceita | PENDENTE (P) |
| AT-5.08 | Esquecer o PC no celular: próxima conexão exige novo pareamento e aprovação | F5-T10 | [forget-pc.json](evidence/fase-5/F5-T10/forget-pc.json): esquecer → vazio → só QR → re-pareamento com aprovação de novo → restaurado (71 s) | PASS (real) |
| AT-5.09 | `adb` ausente: mensagem explica que é preciso instalar o ADB; resto do app (Wi-Fi/QR) funciona; após indicar o caminho, a lista USB aparece | F5-T01 | [at-5.09.json](evidence/fase-5/F5-T01/at-5.09.json): "ADB ausente" + cartão explicativo + sessão Wi-Fi + "ADB v37.0.1" (fonte `config`) | PASS (real) |
| AT-5.10 | Rodapé: "Descoberta" e "ADB" corretos | F5-T04 + F5-T06 | [usb-ui.json](evidence/fase-5/F5-T04/usb-ui.json) ("ADB v37.0.1"/"ADB ausente") + [discovery-host.json](evidence/fase-5/F5-T06/discovery-host.json) ("Visível na rede"/"Descoberta indisponível") | PASS (real) |
| AT-5.11 | Cabo USB 2.0 e 3.0: transmitir 1080p30 por 5 min; sem quedas; latência menor que no Wi-Fi (registrar) | F5-T13 | [remaining.json](evidence/fase-5/F5-T13/remaining.json) run6 (HEAD `367a027`, 2026-12-10): USB 1080p30, janela 302 s, 29,5 fps, chip nunca visto, sem diálogo, 1º frame 3850 ms; latência de pipeline USB p50 20,7 ms < Wi-Fi 28,2 ms. O segundo tipo de cabo (2.0 vs 3.0) segue P (ação física) | PASS (real; 2º cabo = P) |
| AT-5.12 | Roteador com **isolamento de clientes** ligado: descoberta/IPs falham com mensagem clara; USB continua funcionando | F5-T07 | roteador com isolamento não disponível; documentação no README ("Rede e descoberta") | PENDENTE (P) |
| AT-5.13 | PC com VPN e adaptadores virtuais: QR/mDNS usam o IP correto; seletor de interface permite corrigir | F5-T06 | [discovery-host.json](evidence/fase-5/F5-T06/discovery-host.json): anúncio **não** usa IPs virtuais (probe real; Tailscale/WSL/Default Switch/Loopback fora); QR mantém 3 IPs virtuais (comportamento pré-existente, preservado pela restrição do cartão); VPN não instalada | PENDENTE (P parcial) |
| AT-5.14 | "Conectar automaticamente ao plugar" ligado: plugar o cabo inicia a conexão sozinha | F5-T11 | manual-connect, frames e interruptor LIGADO ✓; ramo auto-conectar não exercitável: o aparelho não volta a `device` após `adb reconnect` ([at514.json](evidence/fase-5/F5-T11/at514.json)); código + 7/7 unitários verdes | PENDENTE (bloqueio ambiental; PARCIAL) |
| AT-5.15 | ~~App do celular não instalado~~ | — | Retirado (decisão do usuário 2026-12-09: app de uso pessoal, já instalado) | RETIRADO |

### Funcionais (9)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| FT-5.01 | Servidor ADB morre durante a sessão: sessão cai; `adb` reiniciado de forma limpa; UI se recupera | F5-T02 | [tracker.json](evidence/fase-5/F5-T02/tracker.json): detecta em 68 ms, recupera em 6.604 ms ≤10 s, sem processo órfão | PASS (real) |
| FT-5.02 | Cabo "intermitente" (plugar/desplugar 30× em 2 min): sem travar nem vazar `reverse`; UI coerente | F5-T05 | 30 `adb reconnect` em 157 s ([ft502.json](evidence/fase-5/F5-T05/ft502.json)): sem travar, 0 erros de UI, 0 processos adb zumbis, saída graciosa; o aparelho não recuperou entre ciclos (ambiente), logo vazamento de `reverse` verificado só por processos adb, não no aparelho | DESVIO ACEITO (simulação; PASS_DESVIO_SIMULACAO) |
| FT-5.03 | Depuração USB revogada com o cabo conectado: estado vai a `unauthorized`; sessão cai | F5-T05 | mesma técnica do AT-5.02 (servidor ADB isolado com chave nova) — inviável no Windows; "senão PENDENTE" conforme o cartão | PENDENTE (bloqueado) |
| FT-5.04 | `adb` ocupado por outra ferramenta (Android Studio): sem briga pelo servidor; mensagem se necessário | F5-T02 | [tracker.json](evidence/fase-5/F5-T02/tracker.json): servidor estável (mesmo PID antes/depois), 12 amostras consistentes | PASS (real) |
| FT-5.05 | Rede troca de IP **durante** a transmissão por Wi-Fi: reconexão automática pela cadeia | F5-T09 | [reconnect-real.json](evidence/fase-5/F5-T09/reconnect-real.json): Wi-Fi off→on **real** com `hosts` veneno (S); stages `discovery→lastAddresses`; recuperação 9,4 s | DESVIO ACEITO (simulação) |
| FT-5.06 | PC no cabo e celular no Wi-Fi (mesmo roteador): mDNS funciona ou cai para IPs; comportamento documentado | F5-T09 | [reconnect-real.json](evidence/fase-5/F5-T09/reconnect-real.json): Ethernet Intel I211 ↔ wlan0, mesma /24, "Visível na rede" | PASS (real) |
| FT-5.07 | Dois anunciantes com o mesmo nome de PC: nomes únicos; conexão correta por `pcId` | F5-T06 | PROGRESS (F5-T06, `191a06d`): dois anunciantes `mdns-sd` reais no mesmo host, instâncias distintas resolvidas por `id` | PASS (integração no host) |
| FT-5.08 | `reverse` falha (porta já em uso no aparelho): mensagem clara e tentativa de limpeza | F5-T03 | PROGRESS (F5-T03, `086b5d0`): `reverse_port_busy` + limpeza (só mock; sem jeito seguro de ocupar a porta no aparelho — registrado "só mock") | PASS (mock) |
| FT-5.09 | Aparelho dorme/bloqueia durante a conexão USB: o app é aberto assim mesmo ou a UI orienta a desbloquear | F5-T05 | [resumo.md](evidence/fase-5/F5-T05/resumo.md): tela bloqueada → `device_locked_or_asleep` → UI orienta desbloquear (nunca digitar PIN); reverse limpo | PASS (real) |
| FT-5.10 | ~~Download do platform-tools falha no meio~~ | — | Retirado (decisão do usuário 2026-12-09: sem download) | RETIRADO |

### Desempenho (5)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| PT-5.01 | Tempo clique "Conectar" → vídeo no preview (USB) ≤3 s (mediana de 10 tentativas) | F5-T03 | [usb-connect.json](evidence/fase-5/F5-T03/usb-connect.json): mediana 2.500 ms, máx 2.572 ms (10/10) | PASS (real) |
| PT-5.02 | Tempo "Reconectar" → vídeo via mDNS ≤4 s | F5-T09 | [reconnect-real.json](evidence/fase-5/F5-T09/reconnect-real.json): 5/5, 3.684–3.927 ms (simulação S com `hosts` veneno) | DESVIO ACEITO (simulação) |
| PT-5.03 | Taxa de sucesso do mDNS em 20 tentativas na rede doméstica ≥95% | F5-T09 | [reconnect-real.json](evidence/fase-5/F5-T09/reconnect-real.json): 20/20, pior 118 ms | PASS (real) |
| PT-5.04 | CPU do `track-devices` e do anúncio em repouso ≈0% | F5-T02 + F5-T06 | [tracker.json](evidence/fase-5/F5-T02/tracker.json): track-devices 0,0%, desktop 0,42% médio; [discovery-host.json](evidence/fase-5/F5-T06/discovery-host.json): anúncio 0,052 p.p. vs. desligado | PASS (real) |
| PT-5.05 | Latência vidro a vidro por USB ≤150 ms | F5-T13 | run6 registrou só o dado auxiliar de pipeline USB (p50 20,7 ms); vidro a vidro sem método automatizado (mesma situação do PT-3.04) | PENDENTE (P) |

### Segurança (5)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| ST-5.01 | TXT do mDNS capturado: sem token, chave ou ticket | F5-T06 | [discovery-host.json](evidence/fase-5/F5-T06/discovery-host.json): probe capturou o TXT real (`v,id,name,port`), sem segredos | PASS (real) |
| ST-5.02 | Deep link com `token` nos logs do desktop e no `logcat`: não aparece completo | F5-T13 | run6: token só na tag `adbd` (canal do adb, não é log do app); app 0, logs do desktop 0, `appLeaks=0` ([remaining.json](evidence/fase-5/F5-T13/remaining.json)) | PASS (real) |
| ST-5.03 | Janela USB: conexão de `127.0.0.1` por **outro processo** fora dos 15 s: segue o fluxo normal (aprovação) | F5-T03 | PROGRESS (F5-T03, `086b5d0`) | PASS (unitário) |
| ST-5.04 | Aprovação automática só uma vez: segundo `HELLO` na mesma janela não é auto-aprovado | F5-T03 | PROGRESS (F5-T03, `086b5d0`) | PASS (unitário) |
| ST-5.05 | ~~Verificação do download do platform-tools~~ | — | Retirado (decisão do usuário 2026-12-09: sem download) | RETIRADO |
| ST-5.06 | Injeção em argumentos de `adb` (serial/URI com aspas e `;`): nada é executado além do pretendido | F5-T03 | PROGRESS (F5-T03, `086b5d0`) | PASS (unitário) |

### Longo prazo (1)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| LT-5.01 | 30 plugs/unplugs do cabo, limite total ≤10 min: sem vazamento de processos `adb` nem de `reverse` | F5-T05 | **não executado**: 30 ciclos exigem recuperação do aparelho entre ciclos, que o ambiente não oferece (4 confirmações do `adb reconnect`); ia dar INCOMPLETE em ~10 min | PENDENTE (BLOQUEADO ambiental) |
| LT-5.02 | ~~60 min por USB~~ | — | Retirado (limite de 10 min por teste; decisão anterior do usuário) | RETIRADO |
| LT-5.03 | ~~24 h anunciando mDNS~~ | — | Retirado (decisão anterior do usuário) | RETIRADO |

## Pendentes e limitações exatas

| ID | Ação física/limitação que falta | Simulação feita | Diferença em relação ao critério | Decisão mínima pedida |
|---|---|---|---|---|
| AT-5.02, FT-5.03 | Depuração não autorizada/revogada: exige servidor ADB isolado com chave nova; no Windows o `adb` não isola chaves via USERPROFILE/HOME e dois servidores disputam o USB (evidência: [usb-ui.json](evidence/fase-5/F5-T04/usb-ui.json)) | Tentativa registrada e abortada sem tocar `~/.android` nem o servidor do usuário | Nenhum estado `unauthorized` real foi produzido | Aceitar desvio (UI exibida sem estado real) ou retirar |
| AT-5.06 | Desligar a regra de firewall de verdade exige elevação (E1 removida); simulação "parar o anúncio" **não** é aceita (2026-12-09) | Nenhuma (o diagnóstico F5-T07 já mostrou que o mDNS não é bloqueado neste host) | Firewall não é exercitado; o caminho (a) dispensa regra nova | Retirar ou aceitar desvio |
| AT-5.07 | Segundo PC real na mesma rede | Dois anunciantes no mesmo host (dado auxiliar) | Prova o filtro por `pcId`, não duas máquinas | Retirar ou aceitar desvio |
| AT-5.11 | Segundo tipo de cabo (2.0 vs 3.0) é ação física; o run6 mede 5 min no cabo conectado | — | O 5 min sai no run6; o 2º cabo fica P | Retirar a parte do 2º cabo ou aceitar desvio |
| AT-5.12 | Roteador com isolamento de clientes não está disponível | Nenhuma | Só documentação (README) | Retirar ou aceitar desvio |
| AT-5.13 | VPN não instalada (não instalar); QR mantém IPs virtuais (pré-existente, restrição do cartão) | Adaptadores virtuais reais do host (Tailscale/WSL/Default Switch) | Anúncio provado sem virtuais; QR não | Retirar ou aceitar desvio |
| AT-5.03, LT-5.01, AT-5.14 | O `adb reconnect` não recupera o transporte USB neste setup Windows+Samsung (4 confirmações; só `kill-server`/`start-server` com servidor ocioso recupera) | `adb reconnect` (aceita 2026-12-09); at503 mostrou o ciclo Reconectando→Offline | Ramos "volta"/"removido" do critério não observados; LT-5.01 não executado | Aceitar desvio ambiental ou registrar BLOQUEADO no gate |
| PT-5.05 | Vidro a vidro não tem método automatizado (mesma situação do PT-3.04) | Dado auxiliar de latência de pipeline USB (run6: p50 20,7 ms) | Pipeline ≠ vidro a vidro | Aceitar desvio ou retirar |
| RS-S.b, AT-4.14 | Câmera virtual exige re-registro elevado (E1 removida em 2026-12-09; UAC é clique do usuário) | — | Fluxo real com `vcam-probe`/Meet não executável | Aceitar desvio ou registrar BLOQUEADO no gate |

## Defeitos encontrados

| ID | Descrição | Severidade | Situação | Teste de regressão criado |
|---|---|---|---|---|
| — | Nenhum defeito de produto aberto na Fase 5 até esta data (os bloqueios acima são de ambiente/física, não do app) | — | — | — |

## Desvios aceitos

| Item | Motivo | ADR |
|---|---|---|
| AT-5.05, PT-5.02, FT-5.05 | `hosts` salvo inválido (rota de debug de veneno) no lugar da mudança de IP do PC; simulação aceita pelo usuário em 2026-12-09; passaram no Samsung real ([reconnect-real.json](evidence/fase-5/F5-T09/reconnect-real.json)) | — |
| FT-5.02 | `adb reconnect` no lugar de puxar o cabo (simulação aceita 2026-12-09); PASS_DESVIO_SIMULACAO, nunca PASS puro | — |

## Veredito

- [ ] Todos os testes obrigatórios aprovados (ou desvio aceito acima) — 10 PENDENTE (3 bloqueio ambiental + PT-5.05 + 6 bloqueados/P)
- [ ] RS-S executada — parcela real (QR→aprovação→vídeo Wi-Fi + sessão USB) PASS no run6 (2026-12-10); RS-S.b/AT-4.14 BLOQUEADO (E1 removida)
- [ ] Documentação e ADRs atualizados — matriz + README (esta revisão)

**Resultado:** PARCIAL — T13 run6 PASS, ft502 desvio aceito, at503/AT-5.14/LT-5.01 bloqueados por ambiente; o F5-GATE reconcilia com as decisões acima.