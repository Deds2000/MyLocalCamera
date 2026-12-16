# Changelog

Formato baseado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/).

## [1.0.0] — 2026-12-xx

### Adicionado

- Vídeo do celular Android como câmera do Windows, por Wi-Fi (descoberta mDNS e QR/link de pareamento) ou USB (com `adb`).
- Câmera virtual `LocalCamera` (Media Foundation), visível para apps de vídeo do Windows.
- Áudio do celular para o microfone virtual, via VB-CABLE de terceiros (`CABLE Output`).
- Instalador NSIS do desktop (por máquina, pede UAC), que registra a câmera virtual e a regra de firewall TCP 48650 (rede Privada).
- Desinstalador que remove câmera, regra de firewall e arquivos instalados.
- APK de release do Android, assinado com chave local.
- Documentação de instalação e uso no `README.md`, e de segurança em `docs/security.md`.

### Fora desta versão

Retirado do escopo por decisão do usuário:

- Segundo plano configurável.
- Acessibilidade completa.
- Diagnóstico exportável.
- Auditoria completa de i18n.
