use std::sync::atomic::Ordering;
use std::time::Duration;

use lc_server::events::{ApprovalOutcome, CloseReason, Decision, ServerEvent};
use lc_server::stats::SessionStats;
use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager, Runtime};

use crate::adb::AdbState;
use crate::health::HealthInfo;
use crate::server::{AppState, lock_server};

const CONNECTION_EVENT: &str = "session://connection";
const STATS_EVENT: &str = "session://stats";
const STATE_EVENT: &str = "session://state";
const PENDING_EVENT: &str = "trust://pending";
const HEALTH_EVENT: &str = "health://changed";
/// Estado da janela de aprovação USB para a UI (F5-T03); sem segredos.
const USB_WINDOW_EVENT: &str = "usb-window";
const EMPTY_POLL_INTERVAL: Duration = Duration::from_millis(10);

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct ConnectionPayload {
    state: &'static str,
    session_id: Option<String>,
    device_id: Option<String>,
    name: Option<String>,
    model: Option<String>,
    transport: Option<&'static str>,
    ip: Option<String>,
    error_code: Option<String>,
    requested_port: Option<u16>,
    effective_port: Option<u16>,
    /// F6-T05: câmeras/modos do aparelho no `SessionStarted` (a UI monta as opções a partir delas).
    caps: Option<lc_protocol::json::Caps>,
}

impl ConnectionPayload {
    fn state(state: &'static str) -> Self {
        Self {
            state,
            session_id: None,
            device_id: None,
            name: None,
            model: None,
            transport: None,
            ip: None,
            error_code: None,
            requested_port: None,
            effective_port: None,
            caps: None,
        }
    }
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct PendingPayload {
    request_id: u64,
    device_id: String,
    name: String,
    model: String,
    ip: String,
    timeout_s: u32,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct StatsPayload {
    session_id: String,
    fps: f32,
    bitrate_kbps: f32,
    rtt_ms: Option<f32>,
    /// Video frames dropped by the bounded desktop queue since the prior stats event.
    lost: u64,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct UsbWindowPayload {
    /// Janela aberta agora (F5-T03).
    open: bool,
    /// Só no fechamento: `true` = consumida por um `HELLO` de loopback.
    used: Option<bool>,
}

pub(crate) fn spawn<R: Runtime>(app: AppHandle<R>) {
    tauri::async_runtime::spawn(async move {
        let mut last_dropped_frames = 0;
        let mut last_health: Option<HealthInfo> = None;
        loop {
            let next = {
                let state = app.state::<AppState>();
                if state.shutting_down.load(Ordering::Acquire) {
                    break;
                }
                let mut server = lock_server(&state);
                match server.as_mut() {
                    Some(server) => server.events().try_recv(),
                    None => Err(tokio::sync::mpsc::error::TryRecvError::Empty),
                }
            };

            match next {
                Ok(event) => {
                    // F5-T05: rastreio de sessões fora do `dispatch` (genérico
                    // sobre o sink para os testes): contador de HELLO e
                    // limpeza de `reverse` no fim de sessão.
                    match &event {
                        ServerEvent::SessionStarted { session_id, .. } => {
                            let state = app.state::<AppState>();
                            state.session_activity.fetch_add(1, Ordering::Release);
                            state.usb_lifecycle.note_session_started(session_id);
                        }
                        ServerEvent::SessionEnded { session_id, .. } => {
                            let state = app.state::<AppState>();
                            state.audio.on_audio_closed(&app);
                            if let Some(targets) = state.usb_lifecycle.session_ended(session_id) {
                                let registry = state.usb_lifecycle.clone();
                                let handle = app.clone();
                                let _ = std::thread::Builder::new()
                                    .name("usb-reverse-cleanup".to_owned())
                                    .spawn(move || {
                                        let adb = crate::commands::connect::adb_path(
                                            &handle.state::<AdbState>(),
                                        );
                                        registry.remove_session_reverses(&targets, adb.as_deref());
                                    });
                            }
                        }
                        ServerEvent::ConnectionClosed {
                            reason: CloseReason::AuthDenied,
                            ..
                        } => {
                            app.state::<AppState>()
                                .denied_activity
                                .fetch_add(1, Ordering::Release);
                        }
                        ServerEvent::AudioOpened { .. } => {
                            // Reavalia o cabo ao abrir o áudio (sem polling).
                            app.state::<AppState>().audio.on_audio_opened(&app);
                        }
                        ServerEvent::AudioClosed { .. } => {
                            app.state::<AppState>().audio.on_audio_closed(&app);
                        }
                        _ => {}
                    }
                    let state = app.state::<AppState>();
                    dispatch(
                        &app,
                        &state,
                        event,
                        &mut last_dropped_frames,
                        &mut last_health,
                    );
                }
                Err(tokio::sync::mpsc::error::TryRecvError::Empty) => {
                    tokio::time::sleep(EMPTY_POLL_INTERVAL).await;
                }
                Err(tokio::sync::mpsc::error::TryRecvError::Disconnected) => {
                    tokio::time::sleep(EMPTY_POLL_INTERVAL).await;
                }
            }
        }
    });
}

trait TauriEventSink {
    fn emit<T: Serialize + Clone>(&self, event: &str, payload: T);
}

impl<R: Runtime> TauriEventSink for AppHandle<R> {
    fn emit<T: Serialize + Clone>(&self, event: &str, payload: T) {
        let _ = Emitter::emit(self, event, payload);
    }
}

fn session_active(state: &AppState) -> bool {
    lock_server(state)
        .as_ref()
        .is_some_and(|server| server.sessions().active_session_id().is_some())
}

fn dispatch<E: TauriEventSink>(
    app: &E,
    state: &AppState,
    event: ServerEvent,
    last_dropped_frames: &mut u64,
    last_health: &mut Option<HealthInfo>,
) {
    match event {
        ServerEvent::Listening { port } => {
            let mut payload = ConnectionPayload::state("listening");
            payload.effective_port = Some(port);
            emit(app, CONNECTION_EVENT, payload);
            emit_health_if_changed(app, state, last_health);
        }
        ServerEvent::PortChanged { requested, actual } => {
            let mut payload = ConnectionPayload::state("altPort");
            payload.requested_port = Some(requested);
            payload.effective_port = Some(actual);
            emit(app, CONNECTION_EVENT, payload);
            emit_health_if_changed(app, state, last_health);
        }
        // O socket de áudio também gera Opened/Closed; com sessão ativa eles
        // não podem rebaixar o estado "streaming" (o fim da sessão vem em
        // `SessionEnded`).
        ServerEvent::ConnectionOpened { .. } | ServerEvent::ConnectionClosed { .. }
            if session_active(state) => {}
        ServerEvent::ConnectionOpened { peer, .. } => {
            let mut payload = ConnectionPayload::state("connecting");
            payload.transport = Some("tcp");
            payload.ip = Some(peer.ip().to_string());
            emit(app, CONNECTION_EVENT, payload);
        }
        ServerEvent::ConnectionClosed { reason, .. } => {
            let mut payload = ConnectionPayload::state(connection_closed_state(&reason));
            payload.error_code = close_reason_code(&reason).map(str::to_owned);
            emit(app, CONNECTION_EVENT, payload);
        }
        ServerEvent::SessionStarted {
            session_id,
            device_id,
            device_name,
            peer,
            caps,
            ..
        } => {
            let mut payload = ConnectionPayload::state("streaming");
            payload.session_id = Some(session_id);
            payload.device_id = Some(device_id);
            payload.name = Some(device_name);
            payload.transport = Some("tcp");
            payload.ip = Some(peer.ip().to_string());
            payload.caps = Some(caps);
            emit(app, CONNECTION_EVENT, payload);
        }
        ServerEvent::SessionEnded { session_id, reason } => {
            let mut payload = ConnectionPayload::state(connection_closed_state(&reason));
            payload.session_id = Some(session_id);
            payload.error_code = close_reason_code(&reason).map(str::to_owned);
            emit(app, CONNECTION_EVENT, payload);
        }
        ServerEvent::Stats { session_id, stats } => {
            let total_dropped_frames = {
                lock_server(state)
                    .as_ref()
                    .map_or(*last_dropped_frames, |server| server.dropped_video_frames())
            };
            let lost = total_dropped_frames.saturating_sub(*last_dropped_frames);
            *last_dropped_frames = total_dropped_frames;
            emit(app, STATS_EVENT, stats_payload(session_id, stats, lost));
        }
        ServerEvent::State {
            session_id,
            state: camera_state,
        } => {
            let active = lock_server(state)
                .as_ref()
                .is_some_and(|server| server.sessions().is_active(&session_id));
            if active {
                emit(app, STATE_EVENT, camera_state);
            }
        }
        ServerEvent::ApprovalRequested(request) => {
            state
                .pending_request_id
                .store(request.request_id, Ordering::Release);
            emit(app, CONNECTION_EVENT, ConnectionPayload::state("pending"));
            emit(
                app,
                PENDING_EVENT,
                PendingPayload {
                    request_id: request.request_id,
                    device_id: request.device_id,
                    name: request.name,
                    model: request.model,
                    ip: request.ip,
                    timeout_s: request.timeout_s,
                },
            );
        }
        ServerEvent::ApprovalResolved {
            request_id,
            outcome,
        } => {
            let _ = state.pending_request_id.compare_exchange(
                request_id,
                0,
                Ordering::AcqRel,
                Ordering::Acquire,
            );
            let (connection_state, error_code) = approval_state(&outcome);
            let mut payload = ConnectionPayload::state(connection_state);
            payload.error_code = error_code.map(str::to_owned);
            emit(app, CONNECTION_EVENT, payload);
        }
        ServerEvent::AuthBlocked { ip } => {
            let mut payload = ConnectionPayload::state("error");
            payload.ip = Some(ip);
            payload.error_code = Some("auth_blocked".to_owned());
            emit(app, CONNECTION_EVENT, payload);
        }
        ServerEvent::AudioOpened { .. } | ServerEvent::AudioClosed { .. } => {}
        // Janela de aprovação USB (F5-T03): estado para a UI + log sem segredo.
        ServerEvent::UsbWindowOpened => {
            tracing::debug!(code = "usb_window_opened", "usb_window");
            emit(
                app,
                USB_WINDOW_EVENT,
                UsbWindowPayload {
                    open: true,
                    used: None,
                },
            );
        }
        ServerEvent::UsbWindowClosed { used } => {
            tracing::debug!(
                used,
                code = if used {
                    "usb_window_used"
                } else {
                    "usb_window_expired"
                },
                "usb_window"
            );
            emit(
                app,
                USB_WINDOW_EVENT,
                UsbWindowPayload {
                    open: false,
                    used: Some(used),
                },
            );
        }
    }
}

fn emit_health_if_changed<E: TauriEventSink>(
    app: &E,
    state: &AppState,
    last_health: &mut Option<HealthInfo>,
) {
    let health = HealthInfo::from_state(state);
    if last_health.as_ref() != Some(&health) {
        emit(app, HEALTH_EVENT, health.clone());
        *last_health = Some(health);
    }
}

fn stats_payload(session_id: String, stats: SessionStats, lost: u64) -> StatsPayload {
    StatsPayload {
        session_id,
        fps: stats.video_fps[0],
        bitrate_kbps: stats.video_kbps[0],
        rtt_ms: stats.rtt_ms,
        lost,
    }
}

fn approval_state(outcome: &ApprovalOutcome) -> (&'static str, Option<&'static str>) {
    match outcome {
        ApprovalOutcome::Approved(Decision::ApproveAlways | Decision::ApproveOnce) => {
            ("connecting", None)
        }
        ApprovalOutcome::Approved(Decision::Reject) => ("idle", Some("not_approved")),
        ApprovalOutcome::Rejected => ("idle", Some("not_approved")),
        ApprovalOutcome::TimedOut => ("idle", Some("timeout")),
        ApprovalOutcome::Cancelled => ("idle", Some("cancelled")),
    }
}

fn connection_closed_state(reason: &CloseReason) -> &'static str {
    if matches!(reason, CloseReason::ConnectionLost) {
        "reconnecting"
    } else {
        "idle"
    }
}

fn close_reason_code(reason: &CloseReason) -> Option<&'static str> {
    Some(match reason {
        CloseReason::PeerClosed => "peer_closed",
        CloseReason::HelloTimeout => "timeout",
        CloseReason::ProtocolError => "protocol_error",
        CloseReason::TooManyUnauth => "too_many_unauth",
        CloseReason::Shutdown => "shutdown",
        CloseReason::Replaced => "replaced",
        CloseReason::ConnectionLost => "connection_lost",
        CloseReason::AuthDenied => "auth_denied",
        CloseReason::RateLimited => "rate_limited",
    })
}

fn emit<E: TauriEventSink, T: Serialize + Clone>(app: &E, event: &str, payload: T) {
    app.emit(event, payload);
}

#[cfg(test)]
#[path = "events_pump_tests.rs"]
mod tests;
