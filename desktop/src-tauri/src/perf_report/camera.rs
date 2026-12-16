//! Seção "Câmera" do diagnóstico exportável (F6-T09). Só números e códigos.

use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CameraDiagnostics {
    rev: Option<u64>,
    active: Option<String>,
    width: Option<u32>,
    height: Option<u32>,
    fps: Option<u32>,
    bitrate_kbps: Option<u32>,
    bitrate_auto: Option<bool>,
    #[serde(default)]
    rejections: Vec<RejectionEntry>,
    #[serde(default)]
    bitrate_history_kbps: Vec<u32>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct RejectionEntry {
    at: u64,
    key: String,
    reason: String,
}

/// Só caracteres de código (`video.fps`, `out_of_range`): texto livre não entra no relatório.
fn safe_code(value: &str) -> &str {
    let ok = !value.is_empty()
        && value.len() <= 64
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'_');
    if ok { value } else { "invalid" }
}

pub(crate) fn render_camera(camera: &CameraDiagnostics, keyframes: (u64, u64)) -> String {
    use std::fmt::Write as _;
    let show = |value: Option<u32>| value.map_or_else(|| "-".to_owned(), |v| v.to_string());
    let rev = camera.rev.map_or_else(|| "-".to_owned(), |v| v.to_string());
    let active = camera.active.as_deref().map_or("-", safe_code);
    let auto = camera
        .bitrate_auto
        .map_or("-", |v| if v { "sim" } else { "não" });
    let history: Vec<String> = camera
        .bitrate_history_kbps
        .iter()
        .take(60)
        .map(u32::to_string)
        .collect();
    let mut out = String::from("\n## Câmera\n\n");
    let _ = writeln!(out, "- rev: {rev}");
    let _ = writeln!(out, "- câmera ativa: {active}");
    let _ = writeln!(
        out,
        "- vídeo: {}x{} @ {}",
        show(camera.width),
        show(camera.height),
        show(camera.fps)
    );
    let _ = writeln!(
        out,
        "- bitrate alvo (kbps): {}; automático: {auto}",
        show(camera.bitrate_kbps)
    );
    let _ = writeln!(
        out,
        "- keyframes pedidos: {} enviados, {} suprimidos",
        keyframes.0, keyframes.1
    );
    let _ = writeln!(
        out,
        "- bitrate medido (kbps, últimos {}): {}",
        history.len(),
        history.join(", ")
    );
    let _ = writeln!(
        out,
        "- rejeições recentes: {}",
        camera.rejections.len().min(20)
    );
    for item in camera.rejections.iter().take(20) {
        let _ = writeln!(
            out,
            "  - {} {} {}",
            item.at,
            safe_code(&item.key),
            safe_code(&item.reason)
        );
    }
    out
}
