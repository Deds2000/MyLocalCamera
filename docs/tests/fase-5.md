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
| DESVIO ACEITO (simulação) | 5 |
| DESVIO ACEITO (usuário) | 2 |
| PENDENTE | 0 |
| RETIRADO | 12 |
| **Total** | **56** |

> **Atualização 2026-12-10:** decisões do usuário aplicadas (ver "Pendentes e limitações exatas"); replug USB verificado no Samsung por simulação. Nenhum resultado desta tabela muda sem evidência executada.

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
| AT-5.02 | Cabo com depuração **não** autorizada: UI mostra "autorize no celular" | F5-T04 | **Decisão do usuário (2026-12-10):** retirado — não precisa do teste com servidor ADB isolado e chave nova (uso pessoal, um aparelho já autorizado) | RETIRADO |
| AT-5.03 | Puxar o cabo durante a transmissão: sessão cai de forma limpa; "aparelho removido" | F5-T05 | Simulação aceita (2026-12-09) — o que importa ao usuário (2026-12-10) é voltar a funcionar ao recolocar o cabo e clicar Conectar: [replug.md](evidence/fase-5/F5-T05/replug.md) — sessão ao vivo → túnel derrubado + `adb reconnect` → aparelho volta → Conectar → vídeo de novo em 2,7 s (run3 e run5); at503 anterior: "Reconectando" em 20 ms ([at503.json](evidence/fase-5/F5-T05/at503.json)) | DESVIO ACEITO (simulação) |
| AT-5.04 | Conexão em `127.0.0.1` **fora** da janela de 15 s: fluxo normal (aprovação) | F5-T03 | [usb-connect.json](evidence/fase-5/F5-T03/usb-connect.json): reverse listado, app iniciado, diálogo visto e rejeitado pelo CDP | PASS (real) |
| AT-5.05 | Mudar o IP do PC e tocar em Reconectar no celular: reconecta via mDNS sem QR | F5-T09 | [reconnect-real.json](evidence/fase-5/F5-T09/reconnect-real.json): simulação (S) com `hosts` veneno; nenhum diálogo; IP real no topo | DESVIO ACEITO (simulação) |
| AT-5.06 | Bloquear mDNS (desligar a regra): cai para os últimos IPs; se mudaram, pede QR | F5-T07 | **Decisão do usuário (2026-12-10):** retirado — firewall real exige elevação; o diagnóstico F5-T07 já mostrou o mDNS liberado neste host | RETIRADO |
| AT-5.07 | Dois PCs na mesma rede com o app: conecta ao `pcId` correto | F5-T08 | **Decisão do usuário (2026-12-10):** retirado — o usuário não vai usar dois PCs (dado auxiliar de dois anunciantes preservado em F5-T08) | RETIRADO |
| AT-5.08 | Esquecer o PC no celular: próxima conexão exige novo pareamento e aprovação | F5-T10 | [forget-pc.json](evidence/fase-5/F5-T10/forget-pc.json): esquecer → vazio → só QR → re-pareamento com aprovação de novo → restaurado (71 s) | PASS (real) |
| AT-5.09 | `adb` ausente: mensagem explica que é preciso instalar o ADB; resto do app (Wi-Fi/QR) funciona; após indicar o caminho, a lista USB aparece | F5-T01 | [at-5.09.json](evidence/fase-5/F5-T01/at-5.09.json): "ADB ausente" + cartão explicativo + sessão Wi-Fi + "ADB v37.0.1" (fonte `config`) | PASS (real) |
| AT-5.10 | Rodapé: "Descoberta" e "ADB" corretos | F5-T04 + F5-T06 | [usb-ui.json](evidence/fase-5/F5-T04/usb-ui.json) ("ADB v37.0.1"/"ADB ausente") + [discovery-host.json](evidence/fase-5/F5-T06/discovery-host.json) ("Visível na rede"/"Descoberta indisponível") | PASS (real) |
| AT-5.11 | Cabo USB 2.0 e 3.0: transmitir 1080p30 por 5 min; sem quedas; latência menor que no Wi-Fi (registrar) | F5-T13 | [remaining.json](evidence/fase-5/F5-T13/remaining.json) run6 (HEAD `367a027`, 2026-12-10): USB 1080p30, janela 302 s, 29,5 fps, chip nunca visto, sem diálogo, 1º frame 3850 ms; latência de pipeline USB p50 20,7 ms < Wi-Fi 28,2 ms. O segundo tipo de cabo (2.0 vs 3.0) segue P (ação física) | PASS (real; 2º cabo = P) |
| AT-5.12 | Roteador com **isolamento de clientes** ligado: descoberta/IPs falham com mensagem clara; USB continua funcionando | F5-T07 | **Decisão do usuário (2026-12-10):** retirado — não há uso de roteador com isolamento de clientes (README documenta) | RETIRADO |
| AT-5.13 | PC com VPN e adaptadores virtuais: QR/mDNS usam o IP correto; seletor de interface permite corrigir | F5-T06 | **Decisão do usuário (2026-12-10):** retirado — o usuário não usa VPN | RETIRADO |
| AT-5.14 | "Conectar automaticamente ao plugar" ligado: plugar o cabo inicia a conexão sozinha | F5-T11 | **Decisão do usuário (2026-12-10):** retirado — conectar automaticamente ao plugar não é necessário; o usuário clica em Conectar (código F5-T11 e 7/7 unitários preservados) | RETIRADO |
| AT-5.15 | ~~App do celular não instalado~~ | — | Retirado (decisão do usuário 2026-12-09: app de uso pessoal, já instalado) | RETIRADO |

### Funcionais (9)

| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| FT-5.01 | Servidor ADB morre durante a sessão: sessão cai; `adb` reiniciado de forma limpa; UI se recupera | F5-T02 | [tracker.json](evidence/fase-5/F5-T02/tracker.json): detecta em 68 ms, recupera em 6.604 ms ≤10 s, sem processo órfão | PASS (real) |
| FT-5.02 | Cabo "intermitente" (plugar/desplugar 30× em 2 min): sem travar nem vazar `reverse`; UI coerente | F5-T05 | 30 `adb reconnect` em 157 s ([ft502.json](evidence/fase-5/F5-T05/ft502.json)): sem travar, 0 erros de UI, 0 processos adb zumbis, saída graciosa; o aparelho não recuperou entre ciclos (ambiente), logo vazamento de `reverse` verificado só por processos adb, não no aparelho | DESVIO ACEITO (simulação; PASS_DESVIO_SIMULACAO) |
| FT-5.03 | Depuração USB revogada com o cabo conectado: estado vai a `unauthorized`; sessão cai | F5-T05 | **Decisão do usuário (2026-12-10):** retirado junto com o AT-5.02 (mesma técnica de servidor ADB isolado) | RETIRADO |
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
| PT-5.05 | Latência vidro a vidro por USB ≤150 ms | F5-T13 | **Decisão do usuário (2026-12-10):** aceito — a latência pode ser um pouco maior; registrado só o pipeline USB (run6: p50 20,7 ms < Wi-Fi 28,2 ms); vidro a vidro sem método automatizado | DESVIO ACEITO (usuário) |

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
| LT-5.01 | 30 plugs/unplugs do cabo, limite total ≤10 min: sem vazamento de processos `adb` nem de `reverse` | F5-T05 | **Decisão do usuário (2026-12-10):** aceito com desvio — não executado (30 ciclos exigem recuperação do aparelho entre ciclos, que o `adb reconnect` não dá neste setup); sem vazamento de `reverse`/processos adb coberto por FT-5.02 e pelo cleanup do replug | DESVIO ACEITO (usuário) |
| LT-5.02 | ~~60 min por USB~~ | — | Retirado (limite de 10 min por teste; decisão anterior do usuário) | RETIRADO |
| LT-5.03 | ~~24 h anunciando mDNS~~ | — | Retirado (decisão anterior do usuário) | RETIRADO |

## Pendentes e limitações exatas

Decisões do usuário (2026-12-10, texto: "pode aceitar com os desvios, pode retirar isso que você sugeriu e que eu sugeri … A única coisa que realmente eu gostaria que funcionasse é conectar quando ele cai … eu tiro o cabo, eu coloco de novo e ele volta a funcionar … Não precisa também conectar automaticamente"): **retirados** AT-5.02, FT-5.03, AT-5.06, AT-5.07, AT-5.12, AT-5.13, AT-5.14; **desvio aceito** PT-5.05, LT-5.01, a parte do 2º cabo do AT-5.11; AT-5.03 coberto pela simulação de replug ([replug.md](evidence/fase-5/F5-T05/replug.md)).

| ID | Limitação que permanece | Situação |
|---|---|---|
| AT-5.03 | Cabo puxado de verdade não é automatizável; simulação = túnel derrubado + `adb reconnect` + reinício do servidor adb | DESVIO ACEITO (simulação) |
| AT-5.11 | Segundo tipo de cabo (2.0 vs 3.0) é ação física | Desvio aceito (2026-12-10); 5 min no cabo conectado PASS |
| RS-S.b | Resolvido em 2026-12-10: câmera instalada com `dev-setup.ps1` (UAC aprovado pelo usuário) e cadeia **celular → cabo USB → desktop → LocalCamera** PASS ([resumo](evidence/fase-5/RS-S-usb/resumo.md)) | PASS (real) |

## Defeitos encontrados

| ID | Descrição | Severidade | Situação | Teste de regressão criado |
|---|---|---|---|---|
| UI-1 | Painel lateral transbordava sobre o banner/rodapé e o QR saía da largura do painel; estado vazio preso na moldura 16:9 com rolagem interna; QR duplicado; menu de idioma truncado (relato do usuário, 2026-12-10) | Média | Corrigido (2026-12-10) | `App.test.tsx` (estado vazio fora da moldura), `connection.test.tsx` (sem QR duplicado no painel) |
| UI-2 | Após a queda do cabo a tela de erro só oferecia "Tentar de novo" (reinicia o servidor), sem o Conectar do USB | Média | Corrigido (2026-12-10): lista USB com Conectar na tela de erro | Replug no Samsung ([replug.md](evidence/fase-5/F5-T05/replug.md)) |

## Desvios aceitos

| Item | Motivo | ADR |
|---|---|---|
| AT-5.05, PT-5.02, FT-5.05 | `hosts` salvo inválido (rota de debug de veneno) no lugar da mudança de IP do PC; simulação aceita pelo usuário em 2026-12-09; passaram no Samsung real ([reconnect-real.json](evidence/fase-5/F5-T09/reconnect-real.json)) | — |
| FT-5.02 | `adb reconnect` no lugar de puxar o cabo (simulação aceita 2026-12-09); PASS_DESVIO_SIMULACAO, nunca PASS puro | — |
| AT-5.03 | Replug simulado (túnel derrubado + `adb reconnect` + reinício do servidor adb) no lugar de tirar/pôr o cabo; Conectar devolve o vídeo em 2,7 s | — |
| PT-5.05, LT-5.01, AT-5.11 (2º cabo) | Decisão do usuário (2026-12-10): aceitar com desvios — latência pode ser um pouco maior; 30 ciclos não executáveis neste setup; segundo cabo é ação física | — |

## Veredito

- [x] Todos os testes obrigatórios aprovados ou com desvio/retirada decididos pelo usuário (2026-12-10) — 0 PENDENTE
- [x] RS-S executada — QR→aprovação→vídeo Wi-Fi + sessão USB PASS no run6; **RS-S.b PASS pelo cabo** (2026-12-10): `vcam-probe` leu 60 quadros vivos 1920x1080 a 29,99 fps da LocalCamera com `adb reverse tcp:48650` ativo, 0 lacunas ([usb-vcam.json](evidence/fase-5/RS-S-usb/usb-vcam.json))
- [x] Documentação e ADRs atualizados — matriz + README

**Resultado:** **APROVADA COM DESVIOS** (F5-GATE, 2026-12-10) — decisão do usuário: "pode aceitar com os desvios, pode retirar isso que você sugeriu e que eu sugeri"; `fase-5-gate.ps1` exit 0 (56 IDs, 0 PENDENTE).

**Revisão do próprio agente (diffs sensíveis da fase):** chamadas ao `adb` montadas como vetor de argumentos sem shell, serial validado e só 4 caracteres em log/evento (`ConnectPlan`, UT-5.03/5.04, IT-5.01–5.03); janela USB de 15 s só no `adb_connect` e fechada por prazo (IT-5.02, AT-5.11 sem diálogo); TXT do mDNS em lista fechada `v,id,name,port` sem segredos (UT-5.06, ST-5.01 PASS real); caminho (b) do F5-T07 não usado (sem regra de firewall nova). Câmera virtual instalada pelo `dev-setup.ps1` (SHA-256 `35a4a08a…`, manifesto `c69486e1…`), executado elevado com aprovação de UAC feita pelo usuário.
