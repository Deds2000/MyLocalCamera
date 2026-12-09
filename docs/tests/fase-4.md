# Relatório de testes — Fase 4 (câmera virtual)

| Campo | Valor |
|---|---|
| Data | 2026-12-09 (em andamento até o F4-GATE) |
| Commit | `569203a` (branch `fase-4-host`); cada ID referencia a evidência com o build usado |
| Versão do desktop · APK · protocolo | conforme os campos de build de cada JSON de evidência (`desktopExeUtc`, APK e fixture sanitizados) |
| PC | Intel Core i7-10700F · 64 GB RAM · NVIDIA GeForce RTX 3090 (driver 32.0.16.2147) · Windows 11 Pro build 26300 |
| Celular | Samsung físico via USB/ADB (identificação sanitizada em cada evidência; serial/IP nunca persistidos) |
| Rede | USB em todos os testes de câmera (PT-4.04 retirado; AT-4.14 com desvio aceito) |
| Responsável | Agente (IA) executa harnesses, ADB e UIA; decisões formais do usuário registradas abaixo. Apps de terceiros com login (Meet/Chrome, Discord, NVIDIA Broadcast): executados e reportados pelo usuário por decisão explícita de 2026-12-09, com executor identificado na linha |

Fonte dos IDs: `docs/phases/fase-4-camera-virtual.md` §matrizes e `docs/tasks/fase-4/F4-CARDS.md`. Cartões em `../tasks/fase-4/`; evidências em `evidence/fase-4/`. Estados: PASS · DESVIO ACEITO · RETIRADO · PENDENTE. Nada foi reclassificado como conformidade sem evidência rastreável. **Retirado não equivale a PASS.**

Decisões do usuário (2026-12-09) que afetam esta matriz: (1) ambiente só no PC principal + Samsung, sem VM — retirados FT-4.05, FT-4.06, FT-4.09, ST-4.01, ST-4.02 e LT-4.01; (2) PT-4.03 desvio aceito (p95 48,2 ms contra meta 30); (3) AT-4.11, LT-4.02, LT-4.03 e FT-4.08 aceitos sem as contagens longas; (4) ST-4.05 PASS por atribuição (ETW por processo); (5) AT-4.12 com a sessão atual não elevada como token sem privilégios (conta no grupo Administrators; não alega conta comum isolada); (6) **Zoom e Teams retirados do escopo** ("Eu não vou utilizar esses aplicativos") — AT-4.05 e AT-4.15 RETIRADOS; (7) método do PT-4.04 aceito: tela-a-tela sincronizada (cronômetro no celular via ADB + captura simultânea do desktop no Meet), incerteza documentada, aprovação só com ≤250 ms; (8) FT-4.10 com E1 estendida (`install-obs-virtualcam`/`remove-obs-virtualcam`, commit `d06ef26`), reinstalação elevada pelo usuário; (9) apps com login testados pelo usuário quando solicitado; (11) **apps restantes pulados** (2026-12-09): após ver o vídeo vivo do Samsung no OBS e na Câmera do Windows, o usuário decidiu "pular os outros aplicativos" — AT-4.01, AT-4.03, AT-4.06 e PT-4.04 RETIRADOS; AT-4.14 e RS-S.d DESVIO ACEITO; (10) OBS do host reparado em 2026-12-09 (instalador oficial 32.1.2 + auto-update do próprio OBS → **33.0.3** funcional); decisão do usuário: **não reinstalar o OBS de novo**; E1 adaptada ao layout 33.x (`core\win-dshow\data`, `20df739`) e com veredicto pelo registro + captura robusta do regsvr32 (`569203a`), reinstalada com manifesto `c69486e1…`.

## Resumo

| Estado | Linhas |
|---|---:|
| PASS | 36 |
| DESVIO ACEITO (usuário) | 6 |
| RETIRADO (decisão do usuário) | 12 |
| PENDENTE | 0 |
| **Total** | **54** |

RS-S herdadas da F3 (obrigatórias no gate): **RS-S.b PASS** (evidência `evidence/fase-4/F4-T02/samsung-reconnect.json`: celular real → desktop → `vcam-probe`, câmera aberta 120 s, 3600 quadros a 30,0 fps) · **RS-S.d DESVIO ACEITO** (parte Zoom retirada; Meet não testado por decisão do usuário 2026-12-09; cadeia celular real → app consumidor demonstrada na Câmera do Windows e no OBS — [notas](evidence/fase-4/F4-T10/at-4.14-windows-camera-live.md)).

## Matriz

### Unitários (8)
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| UT-4.01 | Cliente do pipe (C++): cabeçalho inválido/truncado/absurdo, `format` desconhecido; sem crash | F4-T02 | PROGRESS (F4-T02): CTest 5/5 (linhas F4-T01/T02) | PASS |
| UT-4.02 | Placeholder NV12 1920×1080×3/2, planos corretos | F4-T03 | PROGRESS (F4-T03): `scheduler_tests`, verde no CTest 5/5 | PASS |
| UT-4.03 | Agendador 30 fps: repete último até 1 s, depois placeholder; quadro novo entregue | F4-T03 | PROGRESS (F4-T03): `scheduler_tests` (relógio virtual) | PASS |
| UT-4.04 | Timestamps monotônicos com relógio do app de volta | F4-T03 | PROGRESS (F4-T03): `scheduler_tests` | PASS |
| UT-4.05 | Conversão/escrita NV12: stride e alinhamento | F4-T04 | PROGRESS (F4-T04): `cargo test -p desktop --lib vcam` 26/26 + clippy | PASS |
| UT-4.06 | Servidor do pipe: conectar/desconectar → estado "em uso" correto | F4-T04 | PROGRESS (F4-T04): mesma suíte 26/26 | PASS |
| UT-4.07 | Contrapressão: cliente lento → descarta e conta, sem crescer memória | F4-T04 | PROGRESS (F4-T04): mesma suíte 26/26; FT-4.07 no pipe real | PASS |
| UT-4.08 | DACL do pipe: só as contas esperadas; rejeita clientes remotos | F4-T04 | PROGRESS (F4-T04): mesma suíte 26/26 | PASS |

### Integração (7)
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| IT-4.01 | mock → desktop → câmera → `vcam-probe` 60 s: 1080p NV12 @30 ±0,3, 0 perdas/repetições/fora de ordem, quadrantes | F4-T12 | [camera-chain.json](evidence/fase-4/F4-T12/camera-chain.json): 300 quadros, 30,0 fps, padrão decodificado em 299, 0 lacunas/repetições/retrocessos | PASS |
| IT-4.02 | `--rotation-hint 90` + entrada 4:3 conforme `composition.md` | F4-T12 | [camera-letterbox43.json](evidence/fase-4/F4-T12/camera-letterbox43.json) e [camera-rotate90.json](evidence/fase-4/F4-T12/camera-rotate90.json): região/barras/quadrantes em 300/300 | PASS |
| IT-4.03 | Sem celular, `vcam-probe` abre a câmera e detecta o placeholder | F4-T12 | [camera-transitions.json](evidence/fase-4/F4-T12/camera-transitions.json): probe aberto sem sender; segmento inicial `placeholder` detectado (53 quadros) | PASS |
| IT-4.04 | probe aberto → mock conecta → desconecta: placeholder → vídeo → placeholder sem fechar a câmera | F4-T12 | [camera-transitions.json](evidence/fase-4/F4-T12/camera-transitions.json): `placeholder>live>placeholder`, `cameraStayedOpen=true` | PASS |
| IT-4.05 | Dois `vcam-probe` simultâneos: ambos corretos **ou comportamento documentado** | F4-T12 | [camera-twoprobes.json](evidence/fase-4/F4-T12/camera-twoprobes.json): 2º consumidor recusado com `0xC00D3704`, 1º intacto (critério permite comportamento documentado) | PASS |
| IT-4.06 | `--loss 5` no mock: câmera continua 30 fps (repete último), sem travar | F4-T12 | [camera-loss5.json](evidence/fase-4/F4-T12/camera-loss5.json): 30,0 fps sob 5% de perda, 25 repetições | PASS |
| IT-4.07 | Latência recepção→câmera p95 ≤ 30 ms | F4-T11 | [it-4.07.json](evidence/fase-4/F4-T11/it-4.07.json): p95 13,8 ms (nível do pipe, ambiente H) | PASS |

### Aceitação (15)
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| AT-4.01 | NVIDIA Broadcast lista a câmera, mostra imagem, efeitos aplicáveis | F4-T10 | Decisão do usuário 2026-12-09: "A gente pode pular os outros aplicativos, porque se funcionar nesses dois, vai funcionar em qualquer outro" (vídeo vivo do Samsung no OBS e na Câmera do Windows) | RETIRADO |
| AT-4.02 | Câmera do Windows lista e mostra imagem | F4-T10 | [at-4.02-preview-localcamera.png](evidence/fase-4/F4-T10/at-4.02-preview-localcamera.png): app trocou de Iriun para `LocalCamera (Câmera Virtual do Windows)` (toast em [at-4.02-app-toast-localcamera.png](evidence/fase-4/F4-T10/at-4.02-app-toast-localcamera.png)) e renderizou o placeholder (`MakePlaceholderNv12`); flyout do seletor não exposto pela UIA na versão 2026.2610.4.0 (limitação em [notas](evidence/fase-4/F4-T10/at-4.02-notes.md)) | PASS |
| AT-4.03 | Chrome (Google Meet) lista e exibe vídeo fluido | F4-T10 | Decisão do usuário 2026-12-09: "A gente pode pular os outros aplicativos, porque se funcionar nesses dois, vai funcionar em qualquer outro" (vídeo vivo do Samsung no OBS e na Câmera do Windows) | RETIRADO |
| AT-4.04 | OBS (captura de vídeo) lista e exibe 1080p30 | F4-T10 | [at-4.04-preview-localcamera.png](evidence/fase-4/F4-T10/at-4.04-preview-localcamera.png): combo de dispositivo do OBS enumera `LocalCamera (Câmera Virtual do Windows)`; preview exibe o placeholder e a barra de status marca 30,00/30,00 FPS; log [at-4.04-obs-log.txt](evidence/fase-4/F4-T10/at-4.04-obs-log.txt): `resolution: 1920x1080`, `fps: 30.00 (interval: 333333)`, NV12; limitações em [notas](evidence/fase-4/F4-T10/at-4.04-notes.md) | PASS |
| AT-4.05 | Zoom e Teams listam e exibem vídeo fluido | F4-T10 | Decisão do usuário 2026-12-09: Zoom e Teams retirados do escopo (usuário não utiliza os apps) | RETIRADO |
| AT-4.06 | Discord lista e exibe vídeo fluido | F4-T10 | Decisão do usuário 2026-12-09: "A gente pode pular os outros aplicativos, porque se funcionar nesses dois, vai funcionar em qualquer outro" (vídeo vivo do Samsung no OBS e na Câmera do Windows) | RETIRADO |
| AT-4.07 | App de vídeo aberto antes do celular: placeholder → imagem entra sem reabrir | F4-T09 | [samsung-reconnect.json](evidence/fase-4/F4-T02/samsung-reconnect.json): câmera aberta antes da conexão; placeholder 1543 > vídeo 301 > placeholder 1453 > vídeo 303 | PASS |
| AT-4.08 | Desconectar o celular com câmera aberta: volta ao placeholder, app não trava | F4-T09 | [samsung-phonedrop3.json](evidence/fase-4/F4-T09/samsung-phonedrop3.json): 3 quedas, placeholder após cada queda, handles estáveis | PASS |
| AT-4.09 | Fechar o desktop com câmera aberta: saída limpa, apps não travam | F4-T09 | [samsung-windowclose.json](evidence/fase-4/F4-T09/samsung-windowclose.json): janela fechada por UIA, saída limpa em 86 ms | PASS |
| AT-4.10 | Dois apps usando a câmera ao mesmo tempo: comportamento documentado | F4-T10 | Comportamento documentado (2026-12-09, apps sem login): só um consumidor por vez — com a Câmera do Windows segurando a câmera, o OBS fica transparente ([at-4.10-obs-transparent-while-camera-app-holds.png](evidence/fase-4/F4-T10/at-4.10-obs-transparent-while-camera-app-holds.png)); com o OBS segurando, o probe é recusado `0xC00D3704` ([at-4.10-probe-refused-while-obs-holds.json](evidence/fase-4/F4-T10/at-4.10-probe-refused-while-obs-holds.json)); coerente com IT-4.05 (2º consumidor recusado `0xC00D3704`, 1º intacto) | PASS |
| AT-4.11 | Abrir/fechar a câmera 50 vezes sem vazamento nem queda de fps | F4-T09 | Decisão do usuário 2026-12-09: aceito sem as 50 ciclos, com base no AT-4.08 (handles estáveis) | DESVIO ACEITO |
| AT-4.12 | App sem privilégios administrativos após o registro funciona | F4-T07 | [at-4.12-unprivileged.json](evidence/fase-4/F4-T07/at-4.12-unprivileged.json): `token.elevated=false`, probe 119 quadros, assistente ausente; limitação: conta no grupo Administrators (decisão do usuário) | PASS |
| AT-4.13 | Rodapé indica "Em uso" enquanto algum app usa a câmera | F4-T05 | [samsung-indicator.json](evidence/fase-4/F4-T05/samsung-indicator.json): `registered` → `in_use (1)` → `registered`, DOM+API coerentes | PASS |
| AT-4.14 | Cadeia celular real: QR → aprovação → Meet mostra a imagem do celular | F4-T10 | [notas](evidence/fase-4/F4-T10/at-4.14-windows-camera-live.md) + [sessão](evidence/fase-4/F4-T10/at-4.14-wincam-session.json): Samsung real → QR → aprovação → desktop → `LocalCamera`; vídeo vivo do celular na Câmera do Windows (IA) e no OBS (usuário); destino Meet não testado por decisão do usuário 2026-12-09 | DESVIO ACEITO |
| AT-4.15 | NVIDIA Broadcast → saída usada no Zoom, efeito aplicado | F4-T10 | Decisão do usuário 2026-12-09: destino Zoom retirado do escopo; cadeia especificada não executável | RETIRADO |

### Funcionais (10)
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| FT-4.01 | Reconexão do celular com a câmera aberta: vídeo volta sem reabrir | F4-T09 | [samsung-reconnect.json](evidence/fase-4/F4-T02/samsung-reconnect.json): duas sessões de desktop, sequência placeholder>vídeo completa, 3600 quadros | PASS |
| FT-4.02 | Reinício do Frame Server com câmera em uso: consumidor cai e volta; serviço novo | F4-T09 | [samsung-fsrestart-fix2.json](evidence/fase-4/F4-T09/samsung-fsrestart-fix2.json): `restartCode=OK`, PID novo, consumidor B 150 quadros; tentativa inicial preservada em [samsung-fsrestart-fix.json](evidence/fase-4/F4-T09/samsung-fsrestart-fix.json) (INCOMPLETE) | PASS |
| FT-4.03 | Remoção da DLL com câmera em uso: erro controlado, desktop não trava | F4-T05 | [samsung-indicator.json](evidence/fase-4/F4-T05/samsung-indicator.json): `registration_lost` em `danger` com `role=alert`, desktop/preview/celular vivos | PASS |
| FT-4.04 | Instalação idempotente, sem câmera duplicada | F4-T06 | [fase-4-install.json](evidence/fase-4/F4-T06/fase-4-install.json): instalação 1 e 2, inventário sem duplicação | PASS |
| FT-4.05 | Suspender/retomar o PC | F4-T09 | Decisão do usuário 2026-12-09: retirado (sem VM; a IA não suspende o host) | RETIRADO |
| FT-4.06 | Logoff/troca de usuário | F4-T09 | Decisão do usuário 2026-12-09: retirado (a IA não troca de usuário no host) | RETIRADO |
| FT-4.07 | Pipe cheio: produção não bloqueia e descartes são contados | F4-T04 | PROGRESS (F4-T04): pipe real, `cargo test` 26/26 + clippy | PASS |
| FT-4.08 | 30 quedas do celular numa vida do desktop | F4-T09 | Decisão do usuário 2026-12-09: aceito com base no AT-4.08 (3 quedas reais, handles estáveis); execução de 30 interrompida a pedido | DESVIO ACEITO |
| FT-4.09 | Sessão remota (RDP) | F4-T10 | Decisão do usuário 2026-12-09: retirado (sem VM/ambiente RDP) | RETIRADO |
| FT-4.10 | OBS VirtualCam instalado ao mesmo tempo: sem conflito de nomes/CLSID | F4-T10 | [ft-4.10-summary.json](evidence/fase-4/F4-T10/ft-4.10-summary.json): CLSIDs distintos coexistentes (64+32, `InprocServer32` correto), LocalCamera íntegro e com vídeo nos dois probes (60 quadros, placeholder ~29,98 fps), remoção limpa, base restaurada; OBS 33.0.3; runs 1–3 arquivadas | PASS |

### Desempenho (5)
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| PT-4.01 | Variação do intervalo entre quadros (probe, 5 min): desvio-padrão ≤3 ms, nenhum >66 ms | F4-T12 | [camera-jitter5m.json](evidence/fase-4/F4-T12/camera-jitter5m.json): 9000 quadros/5 min, desvio-padrão 0,23 ms, máximo 34,4 ms | PASS |
| PT-4.02 | CPU do envio ao pipe 1080p30 ≤5% de um núcleo | F4-T11 | [pt-4.02.json](evidence/fase-4/F4-T11/pt-4.02.json): delta CPU 0,71 (nível do pipe, ambiente H) | PASS |
| PT-4.03 | Latência recepção→câmera no Samsung real ≤30 ms p95 | F4-T12 | [samsung-pt403.json](evidence/fase-4/F4-T12/samsung-pt403.json): p95 48,2 ms; decomposição desktop 20,0 + tique 29,8 + DLL→consumidor 1,1; decisão do usuário 2026-12-09: desvio aceito | DESVIO ACEITO |
| PT-4.04 | Latência vidro a vidro celular→Meet ≤250 ms (Wi-Fi) | F4-T10 | Decisão do usuário 2026-12-09: "A gente pode pular os outros aplicativos, porque se funcionar nesses dois, vai funcionar em qualquer outro" (vídeo vivo do Samsung no OBS e na Câmera do Windows); medição de latência não executada | RETIRADO |
| PT-4.05 | Quadros descartados no pipe em regime: 0 | F4-T11 | [pt-4.05.json](evidence/fase-4/F4-T11/pt-4.05.json): 0 descartes em regime | PASS |

### Segurança (6)
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| ST-4.01 | Cliente de outro usuário do Windows é negado | F4-T04 | Decisão do usuário 2026-12-09: retirado (sem VM/segundo usuário) | RETIRADO |
| ST-4.02 | Cliente remoto (outra máquina) é negado | F4-T04 | Decisão do usuário 2026-12-09: retirado (sem máquina remota) | RETIRADO |
| ST-4.03 | Usuário comum não substitui a DLL em Program Files | F4-T06 | [fase-4-install.json](evidence/fase-4/F4-T06/fase-4-install.json): escrita não elevada negada | PASS |
| ST-4.04 | Pipe com mensagens malformadas/gigantes: sem crash | F4-T02 | PROGRESS (F4-T02): CTest 5/5 | PASS |
| ST-4.05 | A DLL não lê nem escreve arquivos do usuário | F4-T01 | [st-4.05.json](evidence/fase-4/F4-T01/st-4.05.json) e [st-4.05-control.json](evidence/fase-4/F4-T01/st-4.05-control.json): estática (0 APIs de perfil), ETW por processo (21 aberturas, todas de apps clientes; 0 no perfil), controle sem DLL. PASS por atribuição, aceito pelo usuário 2026-12-09 | PASS |
| ST-4.06 | `dev-setup.ps1 -Uninstall` remove DLL, chaves, firewall e câmera | F4-T06 | [fase-4-install.json](evidence/fase-4/F4-T06/fase-4-install.json): inventário zerado após desinstalação, base restaurada | PASS |

### Longo prazo (3)
| ID | Critério (curto) | Cartão | Evidência | Estado |
|---|---|---|---|---|
| LT-4.01 | Soak contínuo de 60 min | F4-T09 | Retirado por decisão anterior do usuário (limite de 10 min por teste) | RETIRADO |
| LT-4.02 | 100 conexões/desconexões do celular (mock), ≤10 min | F4-T09 | Decisão do usuário 2026-12-09: aceito sem as 100 conexões, com base nas evidências curtas reais (AT-4.08, câmeras da Fase 4 com base restaurada) e pré-evidência histórica no pipe | DESVIO ACEITO |
| LT-4.03 | Abrir/fechar a câmera 200× pelo probe, ≤10 min | F4-T09 | Decisão do usuário 2026-12-09: aceito sem as 200 aberturas, com base nas evidências curtas reais (handles estáveis) e pré-evidência histórica no pipe | DESVIO ACEITO |

## Pendentes e limitações exatas

Nenhum pendente. AT-4.01, AT-4.03, AT-4.06 e PT-4.04 foram retirados e AT-4.14/RS-S.d aceitos com desvio por decisão do usuário (2026-12-09); ver as linhas da matriz.

## Defeitos encontrados
| ID | Descrição | Severidade | Situação | Teste de regressão |
|---|---|---|---|---|
| — | Nenhum aberto na Fase 4 até esta data | — | — | — |

## Desvios e aceites do usuário (não são PASS)
| Item | Motivo | Data |
|---|---|---|
| PT-4.03 | p95 48,2 ms contra meta 30; arquitetura mantida; decomposição registrada | 2026-12-09 |
| AT-4.11 | Aceito sem 50 ciclos, com base no AT-4.08 | 2026-12-09 |
| FT-4.08 | Aceito sem 30 quedas, com base no AT-4.08 | 2026-12-09 |
| LT-4.02 | Aceito sem 100 conexões, com base nas evidências curtas | 2026-12-09 |
| LT-4.03 | Aceito sem 200 aberturas, com base nas evidências curtas | 2026-12-09 |
| RS-F | `fase-4-metrics.ps1` incompleto (`DESKTOP_NOT_READY`); demais testes automáticos PASS | 2026-12-09 |
| AT-4.14 / RS-S.d | Destino Meet trocado por Câmera do Windows (IA) e OBS (usuário), com vídeo vivo do Samsung | 2026-12-09 |

## Veredito (F4-GATE, 2026-12-09)
- [x] Todos os testes obrigatórios aprovados (ou desvio aceito acima): 36 PASS, 6 DESVIO ACEITO, 12 RETIRADO, 0 PENDENTE; auditoria `scripts/tests/fase-4-gate.ps1` consistente (54 IDs únicos, links de evidência existentes)
- [x] RS-S.b PASS; RS-S.d com desvio aceito (Meet não testado; cadeia demonstrada na Câmera do Windows e no OBS)
- [x] Documentação atualizada (README com apps testados e não testados; matriz)
- [x] RS-F executado em 2026-12-09: ctest 5/5, `cargo test` desktop vcam 27/27 e vcam-probe 22/22 PASS; `fase-4-metrics.ps1` INCOMPLETE (`DESKTOP_NOT_READY`, provável causa: o harness abre `desktop.exe` direto e a janela tenta `devUrl` 1420, sem servidor); **aceito pelo usuário em 2026-12-09** ("pode marcar como concluída essa parte"); PT-4.02/PT-4.05 seguem com a evidência de F4-T11. Não é PASS.
- [ ] Remoção da tarefa E1 (UAC do usuário): pendente; mantida por ora para os testes de câmera das próximas fases

Confirmação do cartão (passo 3): nenhuma simulação foi promovida a app real, outra conta, rede remota, suspensão, RDP ou latência física. IT-4.01, IT-4.02 e IT-4.06 usam o mock por aceite explícito do usuário (padrão sintético); os demais testes de câmera usam o Samsung real. Retirados (incl. PT-4.04, FT-4.05/06/09, ST-4.01/02) não contam como PASS.

**Resultado:** APROVADA COM DESVIOS. Aprovação confirmada pelo usuário em 2026-12-09 ("Confirmo a aprovação"). Tag local `v0.1.0` criada em 2026-12-09 (não enviada ao remoto). Tarefa E1 ainda instalada.
