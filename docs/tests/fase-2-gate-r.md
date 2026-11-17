# F2-GATE-R — Reavaliação do gate da Fase 2

- **Data:** 2026-11-16
- **Commit-base:** `586aec7` (HEAD; a análise partiu de `6225da2`, e os dois commits posteriores são correções de lint sem impacto na Fase 2)
- **Escopo:** reclassificação documental dos 63 IDs da matriz, incorporando F2-FIX-01…04 e decisões existentes. Não foram executados testes.
- **Aviso:** este relatório por si **não aprova a fase**; a decisão do usuário está registrada em “Decisão do usuário”.
- **Fontes:** matriz [`fase-2.md`](fase-2.md); histórico [`F2-GATE.md`](../tasks/fase-2/F2-GATE.md); cartão [`F2-GATE-R.md`](../tasks/fase-2/F2-GATE-R.md); critérios primários [`fase-2-mobile-transmissao-minima.md`](../phases/fase-2-mobile-transmissao-minima.md) §§7.3–7.5, 7.8 e 8.

## Contagem conferida na matriz

A matriz contém 63 IDs do gate (14 UT, 7 IT, 15 AT, 14 FT, 6 PT, 5 ST, 2 LT).
Classificação recalculada a partir das linhas individuais, sem usar o resumo final:

| Estado do gate | IDs | Referência |
|---|---:|---|
| OK | 41 | `fase-2.md:35–56, 58, 67–68, 70, 73, 75–78, 85, 87, 89, 91–98`; inclui FT-2.07 OK com desvio explicitado |
| PARCIAL | 7 | `fase-2.md:57, 59–60, 66, 69, 71, 82` |
| PENDENTE | 9 | `fase-2.md:62–65, 72, 74, 79, 84, 90` |
| DESVIO aceito | 2 | PT-2.02 `fase-2.md:86`; FT-2.13 `fase-2.md:83` |
| N/A / fora de escopo | 4 | AT-2.06, PT-2.04, FT-2.10, FT-2.11 `fase-2.md:61, 80–81, 88`; F2-T16 é tarefa excluída, não um dos 63 IDs (`F2-GATE.md:28–30`) |

FT-2.07 (OK com desvio documentado) conta como OK, não como D6 aceito; sua
linha reconhece explicitamente que o gesto de swipe não foi comprovado.
FT-2.10/11 ficam fora do gate por adiamento explícito, não por conformidade.

## Aprovado (OK)

IDs e referência verificável na matriz; a referência indicada registra teste,
medição ou evidência para o critério, não uma nova execução deste gate:

| IDs | Rastreabilidade |
|---|---|
| UT-2.01–UT-2.07 | `fase-2.md:35–41` |
| UT-2.08–UT-2.10, UT-2.12 | `fase-2.md:42–44, 46` |
| UT-2.11, UT-2.13–UT-2.14 | `fase-2.md:45, 47–48` |
| IT-2.01–IT-2.07 | `fase-2.md:49–55` |
| AT-2.01 | `fase-2.md:56` |
| AT-2.03 | `fase-2.md:58` |
| AT-2.12–AT-2.13 | `fase-2.md:67–68` |
| AT-2.15 | `fase-2.md:70` |
| FT-2.03 | `fase-2.md:73` |
| FT-2.05–FT-2.08 | `fase-2.md:75–78` (FT-2.07 preserva desvio do gesto) |
| PT-2.01, PT-2.03, PT-2.05 | `fase-2.md:85, 87, 89` |
| ST-2.01–ST-2.05 | `fase-2.md:91–95` |
| LT-2.01–LT-2.02 | `fase-2.md:96–97` |

## Parcial

| ID | Lacuna precisa | Referência |
|---|---|---|
| AT-2.02 | QR válido foi pareado; aprovação manual pelo desktop e estado Transmitindo não demonstrados integralmente; leitura no Moto pendente. | `fase-2.md:57`; auditoria FIX-04 `evidence/fase-2/F2-FIX-04-audit.md:31` |
| AT-2.04 | Rejeição no harness comprovada, mas não pela UI de aprovação real do desktop. | `fase-2.md:59` |
| AT-2.05 | Exibição de FPS no desktop não observável na evidência ADB; permanece parcial apesar da medição celular. | `fase-2.md:60` |
| AT-2.11 | TalkBack não instalado; revisão visual sem cortes/alvos e evidência completa de acessibilidade ausentes. Screenshots de fonte/locale não fecham checklist. | `fase-2.md:66, 126` |
| AT-2.14 | Rotação física e STREAM_CONFIG não foram correlacionados na mesma sessão. | `fase-2.md:69` |
| FT-2.01 | Após retorno da rede, reconexão automática não ocorreu; app ficou Reconectando. F2-FIX-01 documenta correção e testes, mas não prova reconexão automática no aparelho. | `fase-2.md:71, 113, 134`; `PROGRESS.md:11, 66` |
| FT-2.12 | `not_approved` observado; `bad_token` não foi observado ponta a ponta e `busy`, `revoked`, `timeout`, `version_mismatch` continuam sem prova ponta a ponta. | `fase-2.md:82, 131` |

## Pendente

| ID | Lacuna precisa | Referência |
|---|---|---|
| AT-2.07 | Sem shaping e observação integrada que comprovem descarte, keyframe, bitrate reduzido e PING/PONG juntos. | `fase-2.md:62`; `evidence/fase-2/F2-FIX-04-audit.md:28` |
| AT-2.08 | Unitário com peer/store fake não comprova revogação pela UI desktop nem AndroidKeyStore real. | `fase-2.md:63`; `evidence/fase-2/F2-FIX-04-ut209.json`; audit `:29` |
| AT-2.09 | Sem peer/harness fiel para incompatibilidade simulada e assert da UI com ambas as versões. | `fase-2.md:64`; audit `:30` |
| AT-2.10 | ACTION_VIEW não exerce câmera/decoder; QR nativo não testado. Proposta D6 de FIX-04 não aceita. | `fase-2.md:65`; audit `:31` |
| FT-2.02 | Não demonstrada segunda rede controlável nem mudança de Wi-Fi com rejeição do host antigo. Proposta D6 não aceita. | `fase-2.md:72`; audit `:32` |
| FT-2.04 | Chamada real não executada; outro app de câmera não equivale. Proposta D6 não aceita. | `fase-2.md:74`; audit `:33` |
| FT-2.09 | Não houve pressão de memória fiel em ambiente isolado; trim-memory ou LT-2.02 não substituem o cenário. Proposta D6 não aceita. | `fase-2.md:79`; audit `:34` |
| FT-2.14 | Sem sequência de 20 QR inválidos apresentada à câmera com verificação de UX. Proposta D6 não aceita. | `fase-2.md:84`; audit `:35` |
| PT-2.06 | Sem medição monotônica do fluxo QR→aprovação desktop→Transmitindo; auto-approve e fluxo manual sem cronômetro não equivalem. | `fase-2.md:90`; audit `:36` |

## Desvio aceito — distinto de conformidade

| ID | Registro | Interpretação e rastreabilidade |
|---|---|---|
| PT-2.02 | D6 aceita pelo usuário em 2026-11-16. Seis execuções p95 acima de 80 ms; limite original mantido. | Aceitação do desvio **não** significa atender ≤80 ms. Medições e aceitação: `fase-2.md:86, 141`; `PROGRESS.md:12, 70`; cartão `F2-FIX-02.md`. |
| FT-2.13 | Desvio documentado porque a sessão ativa não oferece meio seguro de enviar REQUEST_KEYFRAME do PC. | Não houve comprovação ponta a ponta nem aceitação D6 registrada; desvio documentado não é conformidade. `fase-2.md:83, 139`; `docs/tasks/fase-2/F2-FIX-04.md` classifica propostas sem aceitá-las. |

**F2-FIX-04 não obteve aceitação D6** para AT-2.10, FT-2.02, FT-2.04,
FT-2.09 ou FT-2.14: todos permanecem PENDENTES (`F2-FIX-04.md:11–26`;
`evidence/fase-2/F2-FIX-04-audit.md:31–35`).

## Fora de escopo / N/A

| ID | Decisão | Rastreabilidade |
|---|---|---|
| FT-2.10 | VPN adiada para pós-lançamento; fora do gate. | `fase-2.md:80, 128`; critério original `fase-2-mobile-transmissao-minima.md:127` |
| FT-2.11 | Wi-Fi sem internet/dados móveis adiado; fora do gate. | `fase-2.md:81, 128`; critério original `fase-2-mobile-transmissao-minima.md:128` |
| F2-T16 | Tarefa explicitamente excluída do gate; não integra os 63 IDs da matriz. | `F2-GATE.md:30` |
| AT-2.06 | N/A por decisão do usuário em 2026-11-11. | `fase-2.md:61`; audit `F2-FIX-04-audit.md:27` |
| PT-2.04 | N/A por decisão do usuário em 2026-11-11; medição com USB não satisfaz critério de bateria. | `fase-2.md:88` |

## RS-S e regressão

RS-S **não está integralmente executada**: faltam o cenário integrado
mock→desktop→probe por 1 minuto e o fluxo QR→aprovação manual→vídeo. IT-2.05
usou auto-approve e AT-2.02 segue parcial; não são equivalentes ao fluxo
completo. Referências: `F2-GATE.md:26–27, 70`; `fase-2.md:150, 153`.

Regressão de segurança/Fase 2 coberta: ST-2.01–ST-2.05 têm evidências
individuais (`fase-2.md:91–95`); suite instrumentada Samsung de 2026-11-11
registrou 23 testes, 19 aprovados e 4 ignorados (`fase-2.md:98`); o último CI
completo `CI: OK` registrado é de 2026-11-11 (`F2-GATE.md:13, 17`). O CI de
2026-11-12 falhou no lint Android (`F2-GATE.md:62`) e, após a correção, passou
em `:app:lintDebug` e `scripts/ci.ps1 -Only android` (`F2-GATE.md:68`), sem
reexecução integral registrada. Isso não promove os critérios incompletos nem
comprova RS-S integral. §7.8 determina RS-S e AT-1.xx após mudança de
protocolo; o histórico diz que não houve mudança de protocolo F2 e que suites
Rust foram cobertas pelo CI (`F2-GATE.md:66`). O gate não depende do R-03 em
andamento; não há neste relatório alegação de run hospedado ou CI hospedado.

## Reconciliação F3-GATE / F3-T14

Permanece divergência documental: registro antigo menciona F3-T14 agregador
e F3-GATE como cartões; busca posterior não encontrou `F3-T14.md` nem
`F3-GATE.md` no diretório de cartões. Tratar como pendência de reconciliação,
sem criar/inventar cartões, dependências ou aprovações. Referências:
`PROGRESS.md:18, 81`; `docs/tasks/fase-2/F2-FIX-04.md` e
`evidence/fase-2/F2-FIX-04-audit.md:50–64`.

## Decisão do usuário

**Decisão em 2026-11-16: APROVAR COM DESVIOS.** O usuário aceitou
explicitamente, como desvios do gate, os **7 IDs PARCIAIS** (AT-2.02,
AT-2.04, AT-2.05, AT-2.11, AT-2.14, FT-2.01, FT-2.12), os **9 IDs
PENDENTES** (AT-2.07, AT-2.08, AT-2.09, AT-2.10, FT-2.02, FT-2.04, FT-2.09,
FT-2.14, PT-2.06) e a **RS-S incompleta**. Somam-se os desvios já
registrados: PT-2.02 (D6) e FT-2.13.

A matriz **não foi reclassificada**: os IDs continuam PARCIAL/PENDENTE e a
aprovação é **com desvios**, não conformidade. Os 4 IDs N/A/fora de escopo
permanecem como tais. A reconciliação F3-GATE/F3-T14 é pendência documental
da Fase 3 e não foi coberta por esta decisão.

**Veredito: Fase 2 APROVADA COM DESVIOS (2026-11-16).** Nenhum teste foi
executado nesta reavaliação e nenhum resultado parcial ou pendente foi
promovido a OK.
