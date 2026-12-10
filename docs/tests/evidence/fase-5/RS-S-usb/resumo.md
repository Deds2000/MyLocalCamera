# RS-S-usb — Samsung real -> USB (adb reverse) -> desktop -> câmera virtual "LocalCamera"

- Versão: `448bfbd` (árvore com o harness novo, não commitado). Aparelho: Samsung USB (serial curto `A2HR`), selecionado por `-s`.
- Instalação (UAC aprovado pelo usuário): `dev-setup.ps1` SHA-256 `35a4a08a...bdafbedc` (conferiu com o impresso pelo próprio script); manifesto E1 `c69486e1...b217e3`. JSON: OK (install-files, register-clsid, create-camera, firewall-add OK) — `dev-setup-result.json`. Verificado sem elevação: DLL em Program Files, CLSID em HKLM, "LocalCamera" enumerada (vcam-probe --list).
- Base (`baseline.json`): 1 câmera (Iriun Webcam), FrameServer Running.
- Harness: `scripts/tests/fase-5/Test-LcUsbVcam.ps1` (desktop isolado + `adb_connect` USB via CDP + `vcam-probe --expect-live --frames 60`). Início 18:54:38Z, fim 18:55:32Z (54 s), código de saída 0.
- Resultado: PASS. Reverse `tcp:48650 tcp:48650` ativo e conexão loopback estabelecida na 48650 (transporte USB), sem diálogo (auto-aprovação USB), preview 27 -> 87 quadros. vcam-probe: 60 quadros vivos, 1920x1080 NV12, 29,99 fps, jitter p95 0,57 ms, 0 lacunas/fora de ordem, `pass: true`.
- Cleanup: desktop encerrado, app Android parado, reverse vazio, portas 9239/9241/1420/48650 livres. Câmera virtual mantida instalada (pedido do usuário).
- Evidência bruta: `usb-vcam.json`.
