//! Rastreamento de aparelhos ADB (F5-T02).
//!
//! **Formato confirmado no adb instalado (37.0.1, coletado em 2026-12-10):**
//! - `adb track-devices [-l][--proto-text][--proto-binary]` aceita `-l`. A saída é
//!   uma sequência de blocos: 4 dígitos hex ASCII com o tamanho do bloco e, em
//!   seguida, o payload. Amostra real: prefixo `0056` e payload de 87 bytes
//!   terminando em `\r\n` (o prefixo conta 86); o parser lê N bytes após o prefixo
//!   e consome um `\r`/`\n` subsequente, o que é correto para as duas contagens.
//! - `adb devices -l`: cabeçalho `List of devices attached` e linhas
//!   `<serial>\t<estado> [product:… model:… device:… transport_id:…]` (CRLF ou LF).
//! - Mensagens de daemon (`* daemon not running; starting now…`, `* daemon started
//!   successfully`) podem aparecer antes da lista e são ignoradas.
//! - Estados observados/pretendidos: `device`, `unauthorized`, `offline`,
//!   `no permissions` (duas palavras); demais estados viram `Other(raw)`.
//!
//! **Privacidade:** o serial completo fica só na memória do backend; UI e logs
//! usam `serial_short` (últimos 4 caracteres) — nunca o serial inteiro em evento.

use serde::Serialize;

/// Estado de um aparelho, conforme `adb devices -l`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum DeviceState {
    Device,
    Unauthorized,
    Offline,
    NoPermissions,
    /// Estado fora da lista conhecida; mantém o texto cru do adb.
    Other(String),
}

impl DeviceState {
    fn from_token(token: &str) -> Self {
        match token {
            "device" => Self::Device,
            "unauthorized" => Self::Unauthorized,
            "offline" => Self::Offline,
            other => Self::Other(other.to_owned()),
        }
    }

    /// Texto para UI/evento: os conhecidos em snake_case; `Other` usa o cru.
    pub fn as_str(&self) -> &str {
        match self {
            Self::Device => "device",
            Self::Unauthorized => "unauthorized",
            Self::Offline => "offline",
            Self::NoPermissions => "no_permissions",
            Self::Other(raw) => raw,
        }
    }
}

impl Serialize for DeviceState {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(self.as_str())
    }
}

/// Aparelho como o backend o guarda (serial completo, apenas em memória).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AdbDevice {
    pub serial: String,
    pub serial_short: String,
    pub state: DeviceState,
    pub model: Option<String>,
    pub product: Option<String>,
    pub transport_id: Option<u32>,
}

/// Visão pública do aparelho (evento `adb-devices` e comando `adb_devices`):
/// sem o serial completo.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceView {
    pub serial_short: String,
    pub state: DeviceState,
    pub model: Option<String>,
    pub product: Option<String>,
    pub transport_id: Option<u32>,
}

impl From<&AdbDevice> for DeviceView {
    fn from(device: &AdbDevice) -> Self {
        Self {
            serial_short: device.serial_short.clone(),
            state: device.state.clone(),
            model: device.model.clone(),
            product: device.product.clone(),
            transport_id: device.transport_id,
        }
    }
}

/// Payload do evento Tauri `adb-devices` (só quando o snapshot muda).
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DevicesPayload {
    pub devices: Vec<DeviceView>,
}

/// Saída de eventos para fora do tracker; o sink de produção usa o `AppHandle`.
pub trait DeviceSink: Send + Sync {
    fn emit_devices(&self, devices: &[DeviceView]);
}

/// Sink de produção: emite `adb-devices` para o frontend.
pub struct AppDeviceSink(pub tauri::AppHandle);

impl DeviceSink for AppDeviceSink {
    fn emit_devices(&self, devices: &[DeviceView]) {
        use tauri::Emitter;
        let _ = self.0.emit(
            "adb-devices",
            DevicesPayload {
                devices: devices.to_vec(),
            },
        );
    }
}

/// Observa as mudanças do snapshot do tracker (F5-T05): chamado pelo tracker
/// após publicar, fora da seção crítica. Implementação: [`crate::adb::lifecycle`].
pub trait DeviceObserver: Send + Sync {
    fn on_devices(&self, devices: &[AdbDevice]);
}

pub(crate) fn serial_short(serial: &str) -> String {
    serial
        .chars()
        .rev()
        .take(4)
        .collect::<Vec<char>>()
        .into_iter()
        .rev()
        .collect()
}

/// Faz o parse de `adb devices -l` (amostras reais + cenários do fake-adb).
/// Tolerante a CRLF/LF, linhas vazias, cabeçalho e mensagens de daemon.
pub fn parse_devices_l(output: &str) -> Vec<AdbDevice> {
    parse_device_lines(output)
}

/// Faz o parse do payload de um bloco `track-devices -l` (sem cabeçalho).
pub fn parse_track_block(block: &str) -> Vec<AdbDevice> {
    parse_device_lines(block)
}

fn parse_device_lines(text: &str) -> Vec<AdbDevice> {
    let mut devices = Vec::new();
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty()
            || line.starts_with("List of devices")
            || line.starts_with('*')
            || line.starts_with("adb:")
            || line.starts_with("error:")
            || line.starts_with("WARNING:")
        {
            continue;
        }
        let mut tokens = line.split_whitespace().peekable();
        let Some(serial) = tokens.next() else {
            continue;
        };
        // `no permissions` tem duas palavras; os demais estados, uma.
        let state = match (tokens.next(), tokens.peek()) {
            (Some("no"), Some(&"permissions")) => {
                tokens.next();
                DeviceState::NoPermissions
            }
            (Some(token), _) => DeviceState::from_token(token),
            (None, _) => continue,
        };
        let mut model = None;
        let mut product = None;
        let mut transport_id = None;
        for token in tokens {
            if let Some((key, value)) = token.split_once(':') {
                match key {
                    "model" => model = Some(value.to_owned()),
                    "product" => product = Some(value.to_owned()),
                    "transport_id" => transport_id = value.parse().ok(),
                    _ => {}
                }
            }
        }
        devices.push(AdbDevice {
            serial: serial.to_owned(),
            serial_short: serial_short(serial),
            state,
            model,
            product,
            transport_id,
        });
    }
    devices
}

pub mod tracker;

pub use tracker::{SerialMatch, TrackerState};

#[cfg(test)]
#[path = "tests.rs"]
mod tests;
