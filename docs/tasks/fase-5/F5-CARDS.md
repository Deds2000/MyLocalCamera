# F5-CARDS — Cartões da Fase 5 (USB e descoberta)

**Fase:** 5 · Fonte: `docs/phases/fase-5-usb-e-descoberta.md` · gerado em 2026-12-09 (planejamento; nada implementado)

## DAG (máx. 3 dependências diretas)

```
F5-T12 -> F5-T01, F5-T02
F5-T01, F5-T02 -> F5-T03 -> F5-T04, F5-T05 -> F5-T11
F5-T06 -> F5-T07
F5-T06, F5-T08 -> F5-T09 -> F5-T10
F5-T04, F5-T09, F5-T10 -> F5-T13 ; F5-T11, F5-T13 -> F5-GATE
```
Ordem sugerida: T12, T01, T02, T03, T04, T05, T11, T06, T07, T08, T09, T10, T13, GATE.

## Cobertura primária dos IDs
| Cartão | IDs |
|---|---|
| F5-T12 | UT-5.03 (base do eco de argumentos) |
| F5-T01 | UT-5.02; AT-5.09; FT-5.10; ST-5.05 |
| F5-T02 | UT-5.01; IT-5.02; FT-5.01; FT-5.04; PT-5.04 |
| F5-T03 | UT-5.03; UT-5.04; UT-5.05; ST-5.03; ST-5.04; ST-5.06; FT-5.08; AT-5.01; AT-5.04; AT-5.15; IT-5.01; PT-5.01 |
| F5-T04 | UT-5.11 (parte desktop); AT-5.02; AT-5.10 (ADB); AT-5.15 |
| F5-T05 | IT-5.03; FT-5.02; FT-5.03; FT-5.09; AT-5.03; LT-5.01 |
| F5-T11 | AT-5.14 |
| F5-T06 | UT-5.06; UT-5.07; IT-5.04; IT-5.05; FT-5.07; PT-5.04; ST-5.01; AT-5.10 (Descoberta); AT-5.13 |
| F5-T07 | AT-5.06; AT-5.12 |
| F5-T08 | UT-5.10; IT-5.06; AT-5.07 |
| F5-T09 | UT-5.08; UT-5.09; AT-5.05; FT-5.05; FT-5.06; PT-5.02; PT-5.03 |
| F5-T10 | UT-5.11 (parte mobile); AT-5.08 |
| F5-T13 | todos os IDs restantes da matriz |

## Pontos de atenção
- **Ações físicas** (puxar/plugar cabo, trocar IP do PC, roteador com isolamento, segundo PC, VPN, cabos USB 2.0/3.0, mDNS por 24 h) não têm automação fiel garantida: tentar `adb`/serviços do Windows seguros; se não houver, marcar PENDENTE e pedir só a decisão técnica (retirar ou aceitar desvio), como na Fase 4.
- IDs retirados desde já: **LT-5.02** e **LT-5.03** (decisão anterior do usuário).
- Interações da Fase 4: a câmera virtual usa a E1 (ainda instalada); nada na Fase 5 muda o pipe nem a DLL.
- **Confirmar antes de usar:** crate `mdns-sd`, hash do platform-tools, limite de resoluções NSD por versão do Android.
