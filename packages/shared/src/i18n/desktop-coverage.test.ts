import { describe, expect, it } from "vitest";
import en from "./en.json";
import ptBR from "./pt-BR.json";

type JsonObject = Record<string, unknown>;

/**
 * Cobertura do namespace `desktop.*` (UT-3.25, parte automatizada) —
 * espelho estático de todas as seções `desktop` de `docs/ui/copy.md`
 * (fonte; 5 tabelas: conexão/vazio/aprovação, preview e barra, titlebar,
 * câmera/áudio/ajustes, saúde/assistente/erros). O `**negrito**` da fonte
 * é ênfase do Markdown do documento, não texto literal.
 * `desktop.smoke.*` não está aqui: não pertence ao `copy.md` (tela F0
 * removida na F3-T01) — ver Observações do PROGRESS.md.
 */
const DESKTOP_SOURCE: Record<string, { pt: string; en: string }> = {
  // desktop — conexão, vazio e aprovação
  "desktop.tabs.connection": { pt: "Conexão", en: "Connection" },
  "desktop.tabs.camera": { pt: "Câmera", en: "Camera" },
  "desktop.tabs.audio": { pt: "Áudio", en: "Audio" },
  "desktop.tabs.settings": { pt: "Ajustes", en: "Settings" },
  "desktop.empty.title": { pt: "Conecte seu celular", en: "Connect your phone" },
  "desktop.empty.subtitle": {
    pt: "Escaneie o QR code com o app LocalCamera ou plugue o cabo USB.",
    en: "Scan the QR code with the LocalCamera app or plug in a USB cable.",
  },
  "desktop.empty.network": {
    pt: "Rede: {{ip}} · Porta {{port}}",
    en: "Network: {{ip}} · Port {{port}}",
  },
  "desktop.empty.usbHint": {
    pt: "Ative a depuração USB no celular e plugue o cabo.",
    en: "Turn on USB debugging on your phone and plug in the cable.",
  },
  "desktop.preview.canvasLabel": { pt: "Prévia da câmera", en: "Camera preview" },
  "desktop.preview.unavailable": {
    pt: "A prévia não pôde ser exibida. Desconecte e conecte novamente o celular.",
    en: "The preview could not be displayed. Disconnect and reconnect your phone.",
  },
  "desktop.connection.pairTitle": { pt: "Parear novo aparelho", en: "Pair a new device" },
  "desktop.connection.regenerate": { pt: "Regenerar QR code", en: "Regenerate QR code" },
  "desktop.connection.regenerateConfirm": {
    pt: "Regenerar invalida o QR atual. Aparelhos já pareados continuam funcionando.",
    en: "Regenerating invalidates the current QR. Already paired devices keep working.",
  },
  "desktop.connection.code": { pt: "Código de pareamento", en: "Pairing code" },
  "desktop.connection.interface": { pt: "Interface de rede", en: "Network interface" },
  "desktop.connection.disconnect": { pt: "Desconectar", en: "Disconnect" },
  "desktop.connection.usbTitle": { pt: "Aparelhos USB", en: "USB devices" },
  "desktop.connection.usbNone": { pt: "Nenhum aparelho detectado.", en: "No device detected." },
  "desktop.connection.usbAuto": {
    pt: "Conectar automaticamente ao plugar",
    en: "Connect automatically when plugged in",
  },
  "desktop.connection.connect": { pt: "Conectar", en: "Connect" },
  "desktop.adb.ready": { pt: "Pronto", en: "Ready" },
  "desktop.adb.unauthorized": { pt: "Autorize no celular", en: "Authorize on your phone" },
  "desktop.adb.unauthorizedHelp": {
    pt: 'Toque em "Permitir" na caixa de diálogo exibida no celular.',
    en: 'Tap "Allow" in the dialog shown on your phone.',
  },
  "desktop.adb.offline": { pt: "Offline", en: "Offline" },
  // F5-T01 (decisão do usuário 2026-12-09): sem download do platform-tools;
  // a mensagem explica que a instalação do ADB é por conta própria.
  "desktop.adb.missing": {
    pt: "O ADB (Android Debug Bridge) não foi encontrado. O app não instala o ADB: instale o platform-tools do Android por sua conta e indique o caminho em Ajustes → Caminho do ADB, ou adicione o adb ao PATH.",
    en: "ADB (Android Debug Bridge) was not found. The app does not install ADB for you: install the Android platform-tools yourself, then point to it in Settings → ADB path, or add adb to your PATH.",
  },
  "desktop.trusted.title": { pt: "Dispositivos confiáveis", en: "Trusted devices" },
  "desktop.trusted.empty": { pt: "Nenhum aparelho pareado.", en: "No paired devices." },
  "desktop.trusted.lastSeen": { pt: "Visto {{when}}", en: "Last seen {{when}}" },
  "desktop.trusted.removeConfirm": {
    pt: 'Remover "{{name}}"? Ele precisará ser pareado e aprovado de novo.',
    en: 'Remove "{{name}}"? It will need to be paired and approved again.',
  },
  "desktop.approval.title": {
    pt: 'Permitir que "{{name}}" se conecte?',
    en: 'Allow "{{name}}" to connect?',
  },
  "desktop.approval.body": {
    pt: "Modelo {{model}} · IP {{ip}}. Só aprove se for o seu aparelho.",
    en: "Model {{model}} · IP {{ip}}. Only approve if it's your device.",
  },
  "desktop.approval.always": { pt: "Permitir sempre", en: "Always allow" },
  "desktop.approval.once": { pt: "Só desta vez", en: "Just this time" },
  "desktop.approval.reject": { pt: "Recusar", en: "Decline" },
  "desktop.approval.timer": { pt: "Expira em {{seconds}} s", en: "Expires in {{seconds}} s" },
  "desktop.approval.notification": {
    pt: "Um aparelho quer se conectar",
    en: "A device wants to connect",
  },
  // desktop — preview e barra de ferramentas
  "desktop.preview.connecting": { pt: "Conectando…", en: "Connecting…" },
  "desktop.preview.pendingTitle": {
    pt: "Aguardando sua aprovação",
    en: "Waiting for your approval",
  },
  "desktop.preview.pendingAction": { pt: "Mostrar aviso", en: "Show prompt" },
  "desktop.preview.reconnecting": {
    pt: "Reconectando… ({{stage}})",
    en: "Reconnecting… ({{stage}})",
  },
  "desktop.preview.stopWaiting": { pt: "Parar de esperar", en: "Stop waiting" },
  "desktop.preview.dropped": { pt: "{{count}} perdidos", en: "{{count}} dropped" },
  "desktop.toolbar.mirror": { pt: "Espelhar", en: "Mirror" },
  "desktop.toolbar.rotate": { pt: "Girar 90°", en: "Rotate 90°" },
  "desktop.toolbar.switchCamera": { pt: "Alternar câmera", en: "Switch camera" },
  "desktop.toolbar.fullscreen": { pt: "Tela cheia do preview", en: "Preview fullscreen" },
  "desktop.toolbar.exitFullscreen": { pt: "Sair da tela cheia", en: "Exit fullscreen" },
  "desktop.toolbar.mute": { pt: "Silenciar microfone", en: "Mute microphone" },
  "desktop.toolbar.unmute": { pt: "Ativar microfone", en: "Unmute microphone" },
  "desktop.toolbar.applying": { pt: "Aplicando…", en: "Applying…" },
  // desktop — titlebar
  "desktop.titlebar.logoLocal": { pt: "Local", en: "Local" },
  "desktop.titlebar.logoCamera": { pt: "Camera", en: "Camera" },
  "desktop.window.minimize": { pt: "Minimizar", en: "Minimize" },
  "desktop.window.maximize": { pt: "Maximizar", en: "Maximize" },
  "desktop.window.restore": { pt: "Restaurar", en: "Restore" },
  "desktop.window.close": { pt: "Fechar", en: "Close" },
  // desktop — câmera, áudio e ajustes
  "desktop.camera.source": { pt: "Câmera", en: "Camera" },
  "desktop.camera.quality": { pt: "Qualidade", en: "Quality" },
  "desktop.camera.resolution": { pt: "Resolução", en: "Resolution" },
  "desktop.camera.fps": { pt: "Taxa de quadros", en: "Frame rate" },
  "desktop.camera.bitrateAuto": { pt: "Bitrate automático", en: "Automatic bitrate" },
  "desktop.camera.bitrate": { pt: "Bitrate", en: "Bitrate" },
  "desktop.camera.lowered": {
    pt: "Reduzido para {{value}} neste modo.",
    en: "Lowered to {{value}} in this mode.",
  },
  "desktop.camera.image": { pt: "Imagem", en: "Image" },
  "desktop.camera.mirror": { pt: "Espelhar", en: "Mirror" },
  "desktop.camera.rotation": { pt: "Rotação", en: "Rotation" },
  "desktop.camera.fit": { pt: "Ajuste da saída", en: "Output fit" },
  "desktop.camera.fitContain": { pt: "Conter", en: "Contain" },
  "desktop.camera.fitCover": { pt: "Preencher", en: "Fill" },
  "desktop.camera.appliedOnPhone": { pt: "Aplicado no celular", en: "Applied on the phone" },
  "desktop.camera.appliedOnPc": { pt: "Aplicado no PC", en: "Applied on the PC" },
  "desktop.audio.enabled": { pt: "Microfone do celular", en: "Phone microphone" },
  "desktop.audio.gain": { pt: "Ganho", en: "Gain" },
  "desktop.audio.gainWarn": { pt: "Pode distorcer.", en: "May distort." },
  "desktop.audio.delay": { pt: "Atraso do áudio", en: "Audio delay" },
  "desktop.audio.delayHint": {
    pt: "Aumente se o som chegar antes da imagem.",
    en: "Increase it if the sound arrives before the picture.",
  },
  "desktop.settings.language": { pt: "Idioma", en: "Language" },
  "desktop.settings.languageSystem": { pt: "Sistema", en: "System" },
  "desktop.settings.languagePortuguese": { pt: "Português", en: "Português" },
  "desktop.settings.languageEnglish": { pt: "English", en: "English" },
  "desktop.settings.startWithWindows": { pt: "Iniciar com o Windows", en: "Start with Windows" },
  "desktop.settings.trayOnClose": {
    pt: "Minimizar para a bandeja ao fechar",
    en: "Minimize to tray on close",
  },
  "desktop.settings.port": { pt: "Porta", en: "Port" },
  "desktop.settings.portRestart": {
    pt: "Reinicie o servidor para aplicar a nova porta.",
    en: "Restart the server to apply the new port.",
  },
  "desktop.settings.firewall": { pt: "Regra de firewall", en: "Firewall rule" },
  "desktop.settings.adbPath": { pt: "Caminho do ADB", en: "ADB path" },
  "desktop.settings.browse": { pt: "Procurar…", en: "Browse…" },
  "desktop.settings.adbPathClear": { pt: "Limpar", en: "Clear" },
  "desktop.settings.adbPathInvalid": {
    pt: "Caminho do ADB inválido: o arquivo não existe ou não respondeu. Verifique e tente de novo.",
    en: "Invalid ADB path: the file does not exist or did not respond. Check it and try again.",
  },
  "desktop.settings.vcam": { pt: "Câmera virtual", en: "Virtual camera" },
  "desktop.settings.repair": { pt: "Reparar", en: "Repair" },
  "desktop.settings.logLevel": { pt: "Nível de log", en: "Log level" },
  "desktop.settings.openLogs": { pt: "Abrir pasta de logs", en: "Open logs folder" },
  "desktop.settings.exportDiagnostics": { pt: "Exportar diagnóstico", en: "Export diagnostics" },
  "desktop.settings.exportDiagnosticsFailed": {
    pt: "Não foi possível exportar o diagnóstico.",
    en: "The diagnostics report could not be exported.",
  },
  "desktop.settings.exportDiagnosticsSaved": {
    pt: "Relatório salvo em {{path}}.",
    en: "Report saved to {{path}}.",
  },
  "desktop.settings.about": { pt: "Sobre", en: "About" },
  // desktop — saúde, assistente e erros
  "desktop.health.server.ok": { pt: "Servidor :{{port}}", en: "Server :{{port}}" },
  "desktop.health.server.altPort": {
    pt: ":{{port}} (porta alterada)",
    en: ":{{port}} (port changed)",
  },
  "desktop.health.server.down": { pt: "Servidor parado", en: "Server stopped" },
  "desktop.health.discovery.ok": { pt: "Visível na rede", en: "Visible on the network" },
  "desktop.health.discovery.off": { pt: "Descoberta indisponível", en: "Discovery unavailable" },
  "desktop.health.vcam.notRegistered": { pt: "Câmera não registrada", en: "Camera not registered" },
  "desktop.health.vcam.ready": { pt: "Câmera pronta", en: "Camera ready" },
  "desktop.health.vcam.inUse": { pt: "Câmera em uso ({{count}})", en: "Camera in use ({{count}})" },
  "desktop.health.vcam.error": { pt: "Erro na câmera: {{code}}", en: "Camera error: {{code}}" },
  "desktop.health.vcam.cause.dll_missing": { pt: "DLL ausente", en: "DLL missing" },
  "desktop.health.vcam.cause.registration_inconsistent": { pt: "Registro inconsistente", en: "Inconsistent registration" },
  "desktop.health.vcam.cause.registry_read_failed": { pt: "Falha ao ler o registro", en: "Registry read failed" },
  "desktop.health.vcam.cause.registration_lost": { pt: "Registro removido em uso", en: "Registration removed while in use" },
  "desktop.health.vcam.cause.server_unavailable": { pt: "Servidor da câmera indisponível", en: "Camera server unavailable" },
  "desktop.health.vcam.cause.state_unavailable": { pt: "Estado indisponível", en: "State unavailable" },
  "desktop.health.vcam.cause.unknown": { pt: "Desconhecida", en: "Unknown" },
  "desktop.health.adb.ok": { pt: "ADB v{{version}}", en: "ADB v{{version}}" },
  "desktop.health.adb.missing": { pt: "ADB ausente", en: "ADB missing" },
  "desktop.wizard.title": { pt: "Vamos deixar tudo pronto", en: "Let's get everything ready" },
  "desktop.wizard.step.network": { pt: "Rede", en: "Network" },
  "desktop.wizard.step.camera": { pt: "Câmera virtual", en: "Virtual camera" },
  "desktop.wizard.step.adb": { pt: "ADB (opcional)", en: "ADB (optional)" },
  "desktop.wizard.skip": { pt: "Pular por enquanto", en: "Skip for now" },
  "desktop.wizard.done": {
    pt: "Tudo pronto. Escaneie o QR code com o app do celular.",
    en: "All set. Scan the QR code with the phone app.",
  },
  "desktop.vcam.notRegistered": {
    pt: "A câmera virtual ainda não foi registrada.",
    en: "The virtual camera hasn't been registered yet.",
  },
  "desktop.vcam.setup.title": { pt: "Registre a câmera virtual", en: "Register the virtual camera" },
  "desktop.vcam.setup.body": { pt: "O Windows ainda não conhece a câmera do LocalCamera. Corrigir pede permissão de administrador uma única vez.", en: "Windows doesn't know the LocalCamera camera yet. Fix asks for administrator permission once." },
  "desktop.vcam.setup.fix": { pt: "Corrigir", en: "Fix" },
  "desktop.vcam.setup.retry": { pt: "Tentar novamente", en: "Try again" },
  "desktop.vcam.setup.later": { pt: "Depois", en: "Later" },
  "desktop.vcam.setup.running": { pt: "Aguardando o instalador…", en: "Waiting for the installer…" },
  "desktop.vcam.setup.verifying": { pt: "Instalador concluído. Verificando o registro…", en: "Installer finished. Checking the registration…" },
  "desktop.vcam.setup.cancelled": { pt: "Permissão negada. Nada foi alterado; você pode tentar novamente.", en: "Permission declined. Nothing was changed; you can try again." },
  "desktop.vcam.setup.failed": { pt: "Não foi possível registrar a câmera: {{cause}}", en: "Could not register the camera: {{cause}}" },
  "desktop.vcam.setup.notDetected": { pt: "O instalador terminou, mas o registro não foi detectado. Tente novamente.", en: "The installer finished, but the registration was not detected. Try again." },
  "desktop.vcam.setup.failedExit": { pt: "Não foi possível registrar a câmera: {{cause}} (código {{exit}})", en: "Could not register the camera: {{cause}} (code {{exit}})" },
  "desktop.vcam.setup.cause.failed": { pt: "o instalador falhou", en: "the installer failed" },
  "desktop.vcam.setup.cause.timeout_running": { pt: "o instalador ainda pode estar em execução; aguarde e tente novamente", en: "the installer may still be running; wait and try again" },
  "desktop.vcam.setup.cause.installer_not_found": { pt: "instalador não encontrado", en: "installer not found" },
  "desktop.vcam.setup.cause.busy": { pt: "já há uma correção em andamento", en: "a fix is already running" },
  "desktop.errors.portInUse": {
    pt: "A porta {{port}} está em uso. Usando {{alt}}.",
    en: "Port {{port}} is in use. Using {{alt}}.",
  },
  "desktop.errors.firewall": {
    pt: "O firewall pode estar bloqueando as conexões.",
    en: "The firewall may be blocking connections.",
  },
  "desktop.errors.decode": {
    pt: "Imagem retomada após um erro.",
    en: "Video resumed after an error.",
  },
  "desktop.toast.deviceConnected": { pt: "{{name}} conectado", en: "{{name}} connected" },
  "desktop.toast.deviceDisconnected": { pt: "{{name}} desconectado", en: "{{name}} disconnected" },
  "desktop.toast.settingRejected": {
    pt: "O celular não aceitou essa configuração.",
    en: "The phone didn't accept that setting.",
  },
  "desktop.toast.settingNotSent": {
    pt: "Não foi possível enviar a configuração ao celular.",
    en: "Couldn't send the setting to the phone.",
  },
  "desktop.audio.gainValue": { pt: "{{value}}%", en: "{{value}}%" },
  "desktop.audio.error.rejected": { pt: "O celular não aceitou ligar o áudio. Confira a permissão do microfone no celular.", en: "The phone did not turn the audio on. Check the microphone permission on the phone." },
  "desktop.audio.error.notSent": { pt: "Não foi possível enviar o comando ao celular.", en: "Could not send the command to the phone." },
  "desktop.audio.cable.status": { pt: "Estado do VB-CABLE", en: "VB-CABLE status" },
  "desktop.audio.cable.state.unknown": { pt: "Verificando…", en: "Checking…" },
  "desktop.audio.cable.state.missing": { pt: "VB-CABLE não instalado", en: "VB-CABLE not installed" },
  "desktop.audio.cable.state.present": { pt: "VB-CABLE instalado", en: "VB-CABLE installed" },
  "desktop.audio.cable.state.playing": { pt: "Tocando no VB-CABLE", en: "Playing on VB-CABLE" },
  "desktop.audio.cable.state.outputLost": { pt: "A saída de áudio foi perdida.", en: "The audio output was lost." },
  "desktop.audio.cable.missingTitle": { pt: "VB-CABLE não instalado", en: "VB-CABLE not installed" },
  "desktop.audio.cable.missingStep1": { pt: "1. Baixe o VB-CABLE no site oficial da VB-Audio (vb-audio.com).", en: "1. Download VB-CABLE from the official VB-Audio site (vb-audio.com)." },
  "desktop.audio.cable.missingStep2": { pt: "2. Execute o instalador como administrador e reinicie o app se o áudio não aparecer.", en: "2. Run the installer as administrator and restart the app if the audio does not appear." },
  "desktop.audio.cable.check": { pt: "Para conferir, execute scripts\\vbcable-setup.ps1 -Status.", en: "To check, run scripts\\vbcable-setup.ps1 -Status." },
  "desktop.audio.cable.skip": { pt: "Pular por enquanto", en: "Skip for now" },
  "desktop.health.label.audio": { pt: "Áudio", en: "Audio" },
  "desktop.health.audio.off": { pt: "Áudio desligado", en: "Audio off" },
  "desktop.health.audio.cableMissing": { pt: "VB-CABLE não instalado", en: "VB-CABLE not installed" },
  "desktop.health.audio.ready": { pt: "Áudio pronto", en: "Audio ready" },
  "desktop.health.audio.playing": { pt: "Áudio tocando", en: "Audio playing" },
  "desktop.health.audio.outputLost": { pt: "Saída de áudio perdida", en: "Audio output lost" },
  "desktop.wizard.step.audio": { pt: "VB-CABLE (opcional)", en: "VB-CABLE (optional)" },
};

function leafAt(root: JsonObject, path: string): unknown {
  let node: unknown = root;
  for (const part of path.split(".")) {
    if (node === null || typeof node !== "object") return undefined;
    node = (node as JsonObject)[part];
  }
  return node;
}

function variables(text: string): string[] {
  const found = text.match(/\{\{(\w+)\}\}/g) ?? [];
  return found.map((v) => v.slice(2, -2)).sort();
}

describe("F3-T14b cobertura desktop.* (fonte: docs/ui/copy.md)", () => {
  it("a lista estática espelha as seções desktop do copy.md (165 chaves)", () => {
    expect(Object.keys(DESKTOP_SOURCE).length).toBe(165);
  });

  it("toda chave desktop existe como string em pt-BR e em en", () => {
    for (const key of Object.keys(DESKTOP_SOURCE)) {
      expect(leafAt(ptBR as JsonObject, key), `pt-BR: ${key}`).toBeTypeOf("string");
      expect(leafAt(en as JsonObject, key), `en: ${key}`).toBeTypeOf("string");
    }
  });

  it("os valores batem com a fonte do copy.md", () => {
    for (const [key, source] of Object.entries(DESKTOP_SOURCE)) {
      expect(leafAt(ptBR as JsonObject, key), `pt-BR: ${key}`).toBe(source.pt);
      expect(leafAt(en as JsonObject, key), `en: ${key}`).toBe(source.en);
    }
  });

  it("as variáveis de interpolação batem entre pt-BR e en", () => {
    for (const key of Object.keys(DESKTOP_SOURCE)) {
      const ptValue = leafAt(ptBR as JsonObject, key) as string;
      const enValue = leafAt(en as JsonObject, key) as string;
      expect(variables(ptValue), `interpolação pt-BR: ${key}`).toEqual(variables(enValue));
    }
  });
});
