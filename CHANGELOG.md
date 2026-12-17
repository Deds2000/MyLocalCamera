# Changelog

Formato baseado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/).

## 1.1.0 — 2026-12-17 (Fase 10)

### Adicionado

- Controles da câmera no celular (tela Transmitindo) e no PC (aba Câmera): zoom de 0,5× a 3×, exposição de −2 a +2 EV com travamento e foco (automático, travado e toque na prévia).
- Zoom de 0,5× usa a lente ultra-angular real. Acima de 1× é zoom digital sobre a lente principal, porque o Samsung testado não expõe a teleobjetiva a apps (desvio D10, aceito pelo usuário em 2026-12-17).
- Foco existe só na lente principal traseira; ultra-angular e frontal têm foco fixo e mostram o motivo.

## [1.0.1] — 2026-12-16

### Corrigido

- Preview e câmera virtual travavam após ~10 quadros com a decodificação na GPU (padrão do app instalado). Se a GPU voltar a parar, o app passa sozinho para a decodificação por software.
- Atraso de ~500 ms na decodificação pela GPU (modo de baixa latência agora ligado também nela).
- Celular mantinha a câmera aberta depois de desistir de conectar, e o leitor de QR não conseguia abri-la.
- "Conectar por cabo" pedia para desbloquear a tela quando o PC tinha recusado o celular; agora orienta parear de novo.
- O ícone do executável do PC não era atualizado quando os ícones mudavam.

### Alterado

- Ícone próprio do app (lente e sinal) no PC e no celular, incluindo o ícone adaptativo e monocromático do Android e o da notificação.
- Tela de transmissão do celular: "Transmitindo para <PC>" no topo, sem o selo "ao vivo" e sem os quadros de latência e quadros perdidos; o preview ficou maior.

## [1.0.0] — 2026-12-16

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
