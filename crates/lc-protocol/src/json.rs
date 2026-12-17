//! Estruturas JSON do protocolo (camelCase).
//!
//! Campos desconhecidos são **ignorados** (sem `deny_unknown_fields`);
//! campos opcionais usam `#[serde(default)]`.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProtocolVersion {
    pub major: u16,
    pub minor: u16,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppInfo {
    pub version: String,
    pub platform: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceInfo {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub model: String,
    #[serde(default)]
    pub android_api: u32,
}

/// Autenticação no HELLO: `{kind:"pair", token}` ou `{kind:"device", deviceId, key}`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum Auth {
    Pair {
        token: String,
    },
    Device {
        #[serde(rename = "deviceId")]
        device_id: String,
        key: String,
    },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CameraMode {
    pub w: u32,
    pub h: u32,
    pub fps: Vec<u32>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CameraCaps {
    pub id: String,
    pub facing: String,
    pub modes: Vec<CameraMode>,
    /// Controles de câmera (protocolo 1.2); ausente = celular antigo.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub controls: Option<CameraControlsCaps>,
}

/// Lente anunciada em `controls.zoom.lenses` (`kind` ∈ ultrawide|main|tele; texto livre).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ZoomLens {
    pub kind: String,
    pub from: f32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ZoomCaps {
    pub min: f32,
    pub max: f32,
    pub step: f32,
    #[serde(default)]
    pub lenses: Vec<ZoomLens>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EvCaps {
    pub min: f32,
    pub max: f32,
    pub step: f32,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FocusCaps {
    #[serde(default)]
    pub tap: bool,
    #[serde(default)]
    pub lock: bool,
    #[serde(default)]
    pub no_focus_lenses: Vec<String>,
}

/// `caps.cameras[].controls` (protocolo 1.2); cada bloco é opcional.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CameraControlsCaps {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub zoom: Option<ZoomCaps>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ev: Option<EvCaps>,
    #[serde(default)]
    pub ae_lock: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub focus: Option<FocusCaps>,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Caps {
    #[serde(default)]
    pub cameras: Vec<CameraCaps>,
    #[serde(default)]
    pub concurrent: bool,
    #[serde(default)]
    pub concurrent_modes: Vec<CameraMode>,
    #[serde(default)]
    pub audio: bool,
    #[serde(default)]
    pub codecs: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Hello {
    pub protocol: ProtocolVersion,
    pub app: AppInfo,
    pub device: DeviceInfo,
    pub auth: Auth,
    #[serde(default)]
    pub caps: Caps,
}

/// Motivo de recusa (WELCOME) / término (BYE); valor desconhecido vira `Other`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Reason {
    BadToken,
    NotApproved,
    Revoked,
    Busy,
    VersionMismatch,
    BadAudioTicket,
    Timeout,
    ProtocolError,
    #[serde(other)]
    Other,
}

/// Motivo de rejeição de uma chave em `STATE.rejected` (protocolo 1.1 §9);
/// valor desconhecido vira `Other` (não derruba a mensagem).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RejectReason {
    Unsupported,
    OutOfRange,
    Busy,
    Failed,
    #[serde(other)]
    Other,
}

/// Chave rejeitada no `STATE` (protocolo 1.1 §9): só as culpadas aparecem.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Rejected {
    pub key: String,
    pub reason: RejectReason,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PcInfo {
    pub id: String,
    pub name: String,
    pub app_version: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Welcome {
    pub accepted: bool,
    #[serde(default)]
    pub protocol: Option<ProtocolVersion>,
    #[serde(default)]
    pub session_id: Option<String>,
    #[serde(default)]
    pub audio_ticket: Option<String>,
    #[serde(default)]
    pub device_key: Option<String>,
    #[serde(default)]
    pub pc: Option<PcInfo>,
    #[serde(default)]
    pub reason: Option<Reason>,
    #[serde(default)]
    pub min_supported: Option<ProtocolVersion>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioHello {
    pub session_id: String,
    pub ticket: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Pending {
    pub timeout_s: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioTicket {
    pub ticket: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StreamConfig {
    pub stream: u8,
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub rotation_hint: u16,
    pub facing: String,
    #[serde(default)]
    pub profile: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SetItem {
    pub key: String,
    pub value: serde_json::Value,
}

/// SET aceita um item `{key,value}` ou uma lista deles.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum SetPayload {
    Many(Vec<SetItem>),
    One(SetItem),
}

/// Lados (traseira/frontal) para espelhamento e rotação.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Sides<T> {
    pub back: T,
    pub front: T,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CameraState {
    pub mode: String,
    pub active: String,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoState {
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub bitrate_kbps: u32,
    /// Ajuste automático de bitrate (ABR roda no celular); ausente = `true`
    /// (compatível com 1.0).
    #[serde(default = "default_true")]
    pub bitrate_auto: bool,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Presentation {
    pub mirror: Sides<bool>,
    pub rotation: Sides<u16>,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioState {
    pub enabled: bool,
    pub gain: f32,
}

/// Foco em `STATE.controls` (1.2): `mode` ∈ auto|tap|locked; `x`,`y` (0..1) só em `tap`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FocusState {
    pub mode: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub x: Option<f32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub y: Option<f32>,
}

/// `STATE.controls` (protocolo 1.2) da câmera ativa.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ControlsState {
    pub zoom: f32,
    pub lens: String,
    pub ev: f32,
    pub ae_lock: bool,
    pub focus: FocusState,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct State {
    pub rev: u64,
    #[serde(default)]
    pub camera: CameraState,
    #[serde(default)]
    pub video: VideoState,
    #[serde(default)]
    pub presentation: Presentation,
    #[serde(default)]
    pub audio: AudioState,
    /// Chaves rejeitadas neste `STATE` (protocolo 1.1 §9); vazio = nada
    /// rejeitado (omitido da serialização). Rejeição pura repete o `rev`.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub rejected: Vec<Rejected>,
    /// Controles da câmera ativa (protocolo 1.2); ausente = celular 1.0/1.1.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub controls: Option<ControlsState>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Stats {
    pub recv_fps: f32,
    pub dropped: u32,
    pub queue_ms: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Bye {
    pub reason: String,
}
