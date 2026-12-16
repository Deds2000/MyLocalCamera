use std::sync::atomic::Ordering;
use std::time::Instant;

use lc_server::events::Decision;
use serde::Serialize;
use tauri::{AppHandle, Manager, State};

use crate::adb::AdbState;
use crate::health::HealthInfo;
use crate::server::{AppState, lock_server};

#[path = "commands/adb.rs"]
mod adb;
#[path = "commands/audio.rs"]
pub(crate) mod audio;
#[path = "commands/camera_set.rs"]
pub(crate) mod camera_set;
#[path = "commands/connect.rs"]
pub(crate) mod connect;
#[path = "commands/network.rs"]
mod network;
#[path = "commands/vcam_fix.rs"]
mod vcam_fix;
#[path = "commands/vcam_state.rs"]
mod vcam_state;
use adb::AdbStatusView;
use network::{
    InterfaceInfo, announcable_ipv4, list_interfaces, mask_pair_token, pairing_hosts, pairing_uri,
};
use vcam_fix::VcamFixResult;
use vcam_state::VcamStateInfo;

const MAX_DEVICE_ID_BYTES: usize = 256;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum CommandError {
    InvalidInput,
    NoPendingApproval,
    PersistenceFailure,
    InterfaceEnumerationFailed,
    ServerUnavailable,
    LogDirectoryUnavailable,
    ReportExportFailure,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ConnectionInfo {
    port: u16,
    effective_port: u16,
    interfaces: Vec<InterfaceInfo>,
    qrcode_uri: String,
    pair_code_masked: String,
    pc_id: String,
    name: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct TrustedDeviceInfo {
    device_id: String,
    name: String,
    model: Option<String>,
    last_seen: u64,
    last_ip: String,
}

#[tauri::command]
pub(crate) fn get_connection_info(
    state: State<'_, AppState>,
) -> Result<ConnectionInfo, CommandError> {
    connection_info(&state)
}

fn connection_info(state: &AppState) -> Result<ConnectionInfo, CommandError> {
    ensure_available(state)?;
    let interfaces = list_interfaces()?;
    let hosts = pairing_hosts(&interfaces);

    let server_guard = lock_server(state);
    let server = server_guard
        .as_ref()
        .ok_or(CommandError::ServerUnavailable)?;
    let effective_port = server.local_port();
    let trust = server.trust();
    let store = trust.lock().unwrap_or_else(|poison| poison.into_inner());
    let pc_id = store.pc_id().to_owned();
    let token = store.pair_token().to_owned();
    let name = state.pc_name.clone();
    let qrcode_uri = pairing_uri(&hosts, effective_port, &token, &pc_id, &name);

    Ok(ConnectionInfo {
        port: state.requested_port,
        effective_port,
        interfaces,
        qrcode_uri,
        pair_code_masked: mask_pair_token(&token),
        pc_id,
        name,
    })
}

/// F5-T06: calcula os parâmetros desejados do anúncio mDNS a partir do estado atual
/// (porta efetiva, `pcId`, nome do PC e IPs reais). `None` quando não há servidor.
pub(crate) fn desired_discovery_params(
    state: &AppState,
) -> Option<crate::discovery::AnnounceParams> {
    let server_guard = lock_server(state);
    let server = server_guard.as_ref()?;
    let effective_port = server.local_port();
    let trust = server.trust();
    let store = trust.lock().unwrap_or_else(|poison| poison.into_inner());
    let pc_id = store.pc_id().to_owned();
    let name = state.pc_name.clone();
    let interfaces = list_interfaces().ok()?;
    let ips = announcable_ipv4(&interfaces)
        .into_iter()
        .map(std::net::IpAddr::V4)
        .collect();
    Some(crate::discovery::AnnounceParams {
        pc_id,
        name,
        port: effective_port,
        ips,
    })
}

#[tauri::command]
pub(crate) fn regenerate_token(state: State<'_, AppState>) -> Result<String, CommandError> {
    ensure_available(&state)?;
    let server_guard = lock_server(&state);
    let server = server_guard
        .as_ref()
        .ok_or(CommandError::ServerUnavailable)?;
    let trust = server.trust();
    let mut store = trust.lock().unwrap_or_else(|poison| poison.into_inner());
    let token = store
        .regenerate_token()
        .map_err(|_| CommandError::PersistenceFailure)?;
    Ok(mask_pair_token(&token))
}

#[tauri::command(rename_all = "camelCase")]
pub(crate) fn approve(
    state: State<'_, AppState>,
    request_id: u64,
    mode: String,
) -> Result<(), CommandError> {
    let decision = match mode.as_str() {
        "once" => Decision::ApproveOnce,
        "always" => Decision::ApproveAlways,
        _ => return Err(CommandError::InvalidInput),
    };
    decide_approval(&state, request_id, decision)
}

#[tauri::command(rename_all = "camelCase")]
pub(crate) fn reject(state: State<'_, AppState>, request_id: u64) -> Result<(), CommandError> {
    decide_approval(&state, request_id, Decision::Reject)
}

#[tauri::command]
pub(crate) fn list_trusted(
    state: State<'_, AppState>,
) -> Result<Vec<TrustedDeviceInfo>, CommandError> {
    ensure_available(&state)?;
    let server_guard = lock_server(&state);
    let server = server_guard
        .as_ref()
        .ok_or(CommandError::ServerUnavailable)?;
    let trust = server.trust();
    let store = trust.lock().unwrap_or_else(|poison| poison.into_inner());
    Ok(store
        .list()
        .into_iter()
        .map(|device| TrustedDeviceInfo {
            device_id: device.device_id,
            name: device.name,
            model: None,
            last_seen: device.last_seen,
            last_ip: device.last_ip,
        })
        .collect())
}

#[tauri::command(rename_all = "camelCase")]
pub(crate) fn revoke_trusted(
    state: State<'_, AppState>,
    device_id: String,
) -> Result<bool, CommandError> {
    validate_device_id(&device_id)?;
    ensure_available(&state)?;
    let server_guard = lock_server(&state);
    let server = server_guard
        .as_ref()
        .ok_or(CommandError::ServerUnavailable)?;
    let trust = server.trust();
    trust
        .lock()
        .unwrap_or_else(|poison| poison.into_inner())
        .revoke(&device_id)
        .map_err(|_| CommandError::PersistenceFailure)
}

#[tauri::command]
pub(crate) fn get_health(state: State<'_, AppState>) -> Result<HealthInfo, CommandError> {
    ensure_available(&state)?;
    Ok(HealthInfo::from_state(&state))
}

/// Estado do ADB para a UI e rodape (F5-T01): somente codigos e versao.
#[tauri::command]
pub(crate) fn adb_status(state: State<'_, AdbState>) -> AdbStatusView {
    adb::status(state)
}

#[tauri::command]
pub(crate) fn set_adb_path(
    state: State<'_, AdbState>,
    tracker: State<'_, crate::adb::devices::TrackerState>,
    path: Option<String>,
) -> AdbStatusView {
    adb::set_path(state, tracker, path)
}

/// Snapshot atual dos aparelhos + estado do tracker (F5-T02) para a UI.
#[tauri::command]
pub(crate) fn adb_devices(
    state: State<'_, crate::adb::devices::TrackerState>,
) -> crate::adb::devices::tracker::DevicesSnapshot {
    state.snapshot_with_status()
}

/// Estado da camera virtual para o rodape (F4-T05): somente codigos.
#[tauri::command]
pub(crate) fn vcam_state() -> VcamStateInfo {
    vcam_state::current()
}

/// Metricas agregadas do canal de video (F4-T11): somente numeros, sem payload. `None` sem servidor vcam.
#[tauri::command]
pub(crate) fn vcam_metrics(
    window_ms: Option<u64>,
) -> Option<crate::vcam::metrics::VcamMetricsSnapshot> {
    vcam_metrics_for(crate::vcam::global(), window_ms)
}

/// Zera a janela/contadores de metricas (inicio de uma coleta).
#[tauri::command]
pub(crate) fn vcam_metrics_reset() -> bool {
    match crate::vcam::global() {
        Some(v) => {
            v.reset_metrics();
            true
        }
        None => false,
    }
}

/// Rastro por quadro do canal de video (PT-4.03): pares recepcao/escrita em us de QPC, sem payload.
#[tauri::command]
pub(crate) fn vcam_latency_trace(
    window_ms: Option<u64>,
) -> Option<crate::vcam::trace::VcamLatencyTrace> {
    let window =
        std::time::Duration::from_millis(window_ms.unwrap_or(VCAM_METRICS_DEFAULT_WINDOW_MS));
    crate::vcam::global().and_then(|v| v.latency_trace(window))
}

const VCAM_METRICS_DEFAULT_WINDOW_MS: u64 = 120_000;

fn vcam_metrics_for(
    vcam: Option<std::sync::Arc<crate::vcam::Vcam>>,
    window_ms: Option<u64>,
) -> Option<crate::vcam::metrics::VcamMetricsSnapshot> {
    let window =
        std::time::Duration::from_millis(window_ms.unwrap_or(VCAM_METRICS_DEFAULT_WINDOW_MS));
    vcam.map(|v| v.metrics_snapshot(window))
}

/// "Corrigir" da camera virtual (F4-T07): UAC via instalador; roda fora da thread da UI.
#[tauri::command]
pub(crate) async fn vcam_fix() -> VcamFixResult {
    vcam_fix::fix_async().await
}

#[tauri::command]
pub(crate) fn get_error_instrumentation() -> crate::error_counter::ErrorInstrumentation {
    crate::error_counter::snapshot()
}

#[tauri::command]
pub(crate) fn get_latency_report(
    state: State<'_, crate::preview::PreviewState>,
) -> crate::metrics::LatencyReport {
    state.latency_report()
}

#[tauri::command]
pub(crate) fn get_preview_clock() -> u64 {
    crate::metrics::monotonic_micros(Instant::now()).unwrap_or_default()
}

#[tauri::command(rename_all = "camelCase")]
pub(crate) fn get_preview_draw_stats(
    timestamps: Vec<f64>,
    receive_to_canvas_us: Vec<u64>,
    clock_uncertainty_us: Vec<u64>,
) -> Result<crate::perf_report::PreviewDrawStats, CommandError> {
    crate::perf_report::PreviewDrawStats::from_samples(
        &timestamps,
        &receive_to_canvas_us,
        &clock_uncertainty_us,
    )
    .map_err(|_| CommandError::InvalidInput)
}

#[tauri::command(rename_all = "camelCase")]
pub(crate) fn export_perf_report(
    app: AppHandle,
    state: State<'_, crate::preview::PreviewState>,
    draw_stats: crate::perf_report::PreviewDrawStats,
    camera: Option<crate::perf_report::CameraDiagnostics>,
) -> Result<String, CommandError> {
    let section = crate::perf_report::render_camera(
        &camera.unwrap_or_default(),
        crate::decode::keyframe_limiter::LIMITER.counts(),
    );
    let app_data_dir = app
        .path()
        .app_data_dir()
        .map_err(|_| CommandError::ReportExportFailure)?;
    crate::perf_report::export(
        std::env::var_os("LOCALCAMERA_DOCS_DIR")
            .filter(|path| !path.is_empty())
            .map(std::path::PathBuf::from),
        &app_data_dir,
        &state.latency_report(),
        &draw_stats,
        &section,
    )
    .map(|path| path.to_string_lossy().into_owned())
    .map_err(|_| CommandError::ReportExportFailure)
}

#[tauri::command]
pub(crate) fn set_log_level(level: String) -> Result<(), CommandError> {
    crate::error_counter::set_log_level(&level).map_err(|_| CommandError::InvalidInput)
}

#[tauri::command]
pub(crate) fn get_log_level() -> Result<String, CommandError> {
    crate::error_counter::get_log_level().map_err(|_| CommandError::ServerUnavailable)
}

#[tauri::command]
pub(crate) fn prepare_log_directory(app: AppHandle) -> Result<String, CommandError> {
    let path = app
        .path()
        .app_log_dir()
        .map_err(|_| CommandError::LogDirectoryUnavailable)?;
    std::fs::create_dir_all(&path).map_err(|_| CommandError::LogDirectoryUnavailable)?;
    Ok(path.to_string_lossy().into_owned())
}

#[tauri::command]
pub(crate) async fn restart_server(
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<(), CommandError> {
    ensure_available(&state)?;
    if ensure_server_running(&state).await? {
        let frames = lock_server(&state)
            .as_ref()
            .map(lc_server::ServerHandle::video_frames)
            .ok_or(CommandError::ServerUnavailable)?;
        crate::decode::session::spawn(app.clone(), frames);
        crate::audio::pipeline::attach(&app);
    }
    // F5-T06 passo 5: reanuncia com a nova porta efetiva (meta ≤ 2 s após a mudança).
    let desired = desired_discovery_params(&state);
    state.discovery.sync(desired);
    Ok(())
}

async fn ensure_server_running(state: &AppState) -> Result<bool, CommandError> {
    let _lifecycle = state.lifecycle.lock().await;
    if lock_server(state).is_some() {
        return Ok(false);
    }
    match state.start_server().await {
        Ok(server) => install_restarted_server(state, server).await,
        Err(error) => {
            tracing::warn!(error = %error, "server restart failed");
            Err(CommandError::ServerUnavailable)
        }
    }
}

async fn install_restarted_server(
    state: &AppState,
    mut server: lc_server::ServerHandle,
) -> Result<bool, CommandError> {
    if state.shutting_down.load(Ordering::Acquire) {
        server.shutdown().await;
        return Err(CommandError::ServerUnavailable);
    }
    *lock_server(state) = Some(server);
    Ok(true)
}

fn decide_approval(
    state: &AppState,
    request_id: u64,
    decision: Decision,
) -> Result<(), CommandError> {
    ensure_available(state)?;
    validate_pending_request(state.pending_request_id.load(Ordering::Acquire), request_id)?;
    let server_guard = lock_server(state);
    let server = server_guard
        .as_ref()
        .ok_or(CommandError::ServerUnavailable)?;
    let decided = server.decide(request_id, decision);
    if !decided {
        return Err(CommandError::NoPendingApproval);
    }
    let _ = state.pending_request_id.compare_exchange(
        request_id,
        0,
        Ordering::AcqRel,
        Ordering::Acquire,
    );
    Ok(())
}

fn ensure_available(state: &AppState) -> Result<(), CommandError> {
    if state.shutting_down.load(Ordering::Acquire) {
        Err(CommandError::ServerUnavailable)
    } else {
        Ok(())
    }
}

fn validate_pending_request(pending_id: u64, request_id: u64) -> Result<(), CommandError> {
    if request_id == 0 {
        return Err(CommandError::InvalidInput);
    }
    if pending_id != request_id {
        return Err(CommandError::NoPendingApproval);
    }
    Ok(())
}

fn validate_device_id(device_id: &str) -> Result<(), CommandError> {
    if device_id.trim().is_empty()
        || device_id.len() > MAX_DEVICE_ID_BYTES
        || device_id.chars().any(char::is_control)
    {
        return Err(CommandError::InvalidInput);
    }
    Ok(())
}

#[cfg(test)]
#[path = "commands_tests.rs"]
mod tests;
