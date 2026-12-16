# F7-T01 — evidência (2026-12-16)

Samsung SM-G781B (selecionado pelo modelo, USB; um Moto G5 também estava conectado e não foi usado). Desktop `tauri dev --release` isolado pelos harnesses da Fase 6. Build da árvore de trabalho sobre `c84748f`.

| Arquivo | O quê | Resultado |
|---|---|---|
| `switch-pc.json` | `Test-LcCameraTab.ps1 -Part Switch`: 20 trocas Traseira/Frontal pelo PC | PASS (cada troca ~1 s), cleanup completo |
| `switch-phone.json` | `Test-LcPhoneControls.ps1 -SpacingSeconds 8` (cadência encurtada pelo agente) | FAIL em 2 checagens de coerência da tela do celular (14:49); todas as trocas de câmera chegaram ao PC |
| `switch-phone-default.json` | mesmo harness, cadência original de 19 s | FAIL em 2 checagens (14:54); o usuário informou que estava usando o celular (tirou e enviou um print) nesse intervalo — app fora do primeiro plano congela a renderização do WebView |
| `switch-phone-clean.json` | mesmo harness, APK com o ajuste do seletor, celular sem uso | **PASS** 14/14 toques coerentes; AT-6.02 e FT-6.01 PASS; cleanup completo |

Verificação estática (CL-7.01/02): `mobile/dist` sem nenhuma ocorrência de `Dupla|dualUnavailable|dualBoth|Disponível na fase 7`; `pt-BR.json` sem `dual|pip|phase7`; RTL/cobertura i18n verdes (desktop 216/216, mobile 70/70, shared 37/37).
