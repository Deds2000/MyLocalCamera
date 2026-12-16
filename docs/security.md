# Segurança — LocalCamera 1.0.0

Resumo honesto da segurança do LocalCamera para uso pessoal em rede doméstica. A análise completa de ameaças está em [docs/security/threat-model-lan.md](security/threat-model-lan.md); este arquivo só resume o que um usuário precisa saber.

## Escopo

- Uso pessoal: um PC Windows 11 e um celular Android do próprio usuário.
- Não é um produto para terceiros nem para redes públicas.

## O que o app faz

- O celular envia vídeo e áudio ao PC pela rede local (TCP, porta 48650) ou por USB, usando `adb` do próprio usuário.
- O pareamento usa um token de pareamento (exibido como QR ou link) e uma chave do aparelho guardada em forma de hash no PC.
- A primeira conexão precisa de aprovação manual no PC ("sempre", "só desta vez" ou recusar).
- O PC pode revogar um aparelho e regenerar o token.

## Limitações conhecidas (o que não protege)

- **Tráfego sem criptografia na LAN.** O protocolo não usa TLS. Vídeo, áudio, token e chave trafegam em texto claro na rede. Ver `docs/protocol.md` e o modelo de ameaça.
- **Não protege contra sniffing nem MITM na mesma rede.** Quem estiver na mesma rede local (Wi-Fi compartilhado, ARP spoofing) pode observar ou alterar o tráfego e personificar o PC.
- **Não protege contra vazamento do QR/token.** Quem vir ou fotografar o QR pode parear enquanto o token estiver válido. Regenerar o token não apaga cópias já obtidas.
- **Pareamento não é desafio-resposta.** Não há proteção específica contra replay de credencial capturada no transporte.
- **Limitadores por IP** (5 falhas em 60 s, bloqueio de 300 s) não são defesa global contra ataques distribuídos.
- **Não há isolamento de dispositivo comprometido**: um aparelho aprovado comprometido continua com acesso enquanto estiver na lista de confiáveis.
- **Trust store em repouso** não tem criptografia específica verificada: o token de pareamento fica como texto na store do PC.

## Mitigações recomendadas

- Use somente redes domésticas confiáveis, com o PC em perfil de rede **Privada**.
- Se a rede for compartilhada ou pública, prefira **USB**.
- Após uma suspeita de vazamento do QR, use **Regenerar** no desktop.
- Revogue aparelhos que não usa mais.
- Não publique prints do QR nem o token.

## Elevação e instalador

- O instalador do desktop pede **UAC (administrador)**. Ele:
  - copia a DLL da câmera virtual para `%ProgramFiles%\LocalCamera` e registra a câmera no Windows (Frame Server, modo usuário);
  - cria a regra de firewall `LocalCamera-TCP-48650` (entrada, TCP 48650, perfil **Privado**).
- A desinstalação (Configurações > Aplicativos, ou `scripts/install.ps1 -Action Uninstall`) também pede UAC e remove esses itens.
- O botão **Corrigir** do app pede UAC apenas para repetir o registro da câmera.

## Distribuição

- O instalador do desktop e o APK são de **uso pessoal**.
- Nenhum deles tem certificado de editor (o instalador não é assinado); o Windows pode exibir aviso do SmartScreen.
- A chave de assinatura do APK fica fora do repositório, sob responsabilidade do usuário. Não a publique.
- VB-CABLE é driver de terceiros; não é incluído nem auditado por este projeto.

