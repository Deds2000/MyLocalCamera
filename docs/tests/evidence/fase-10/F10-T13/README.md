# F10-T13 — Teste real dos controles (2026-12-17, madrugada)

- **Harness:** `scripts/tests/fase-10/Test-LcCameraControls.ps1 -HardwareDecode -TimeoutSeconds 540` (watchdog: 540 s absoluto, 90 s de inatividade por estágio, job kill-on-close).
- **Build:** PC `target\release\desktop.exe` (Release, não instalado; decodificação por GPU), celular APK debug com a Fase 10. A instalação do PC exige UAC e não foi feita (usuário ausente).
- **Aparelho:** único dispositivo ADB, tela desbloqueada; logcat só com as tags `LcLens`, `LcControls` e `LcFocus`. Serial/IP não registrados.

## Execuções
1. **1ª (exit 1):** dois defeitos do próprio harness: (a) `$r` sobrescrevia `$R` (variáveis do PowerShell não diferenciam maiúsculas); (b) o leitor do `LcLens` recebia a saída do adb como uma string só e contava 1 linha. O zoom já mostrava as trocas reais. Cleanup feito (o modo `-CleanupOnly` confirmou: `NO_BACKUP`, ou seja, appData já restaurado).
2. **2ª (exit 1, `controls.json`):**
   - **C1 zoom PASS:** 0,5 (ultra) → 1 (principal) → 3 (principal, digital) → 1; troca no celular 268–355 ms (p95 337 ms); fps no PC ≥ 26 em até 3 s; maior lacuna entre quadros 797 ms (< 2 s).
   - **C3 foco:** `locked`, `auto`, rejeição `unsupported` na ultra-wide e toque com **rotação + espelho** (dourado 0,58/0,58; observado 0,5796/0,5811) PASS. O **tap central** caiu para `auto`: o AF não confirmou o foco (o `FocusControls` reporta `auto` quando o AF falha).
   - **C2 EV:** os estados −2/0/+2 chegaram, mas a luma média dos quadros foi 0 nas três: **cena totalmente escura** (madrugada; Y≈16 vira RGB 0). Não dá para medir brilho.
   - **C4 aeLock:** PASS (opcional).
   - **Cleanup:** app do celular parado, exe encerrado, portas livres, appData restaurado e igual (0 arquivos novos/alterados/ausentes).

## Pendente
Repetir uma vez com a cena iluminada: C2 (EV) e o tap central; depois a regressão RG-10.01 (que também exige cena com textura).
