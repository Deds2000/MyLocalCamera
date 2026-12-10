pub mod adb;
mod commands;
pub mod compose;
pub mod decode;
pub mod discovery;
mod error_counter;
mod events_pump;
pub mod health;
pub mod metrics;
mod perf_report;
pub mod preview;
pub mod server;
pub mod vcam;
mod window;

use std::sync::atomic::Ordering;

use lc_server::events::Decision;
use tauri::{Manager, RunEvent, WindowEvent};

use crate::window as window_state;

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    // Install before Tauri plugins/setup so process-wide tracing errors are observed.
    error_counter::install();
    tauri::Builder::default()
        // Instância única: a 2ª execução foca a janela existente (F3-T01).
        // Registrado antes dos demais plugins, por convenção do plugin.
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            if let Some(window) = app.get_webview_window("main") {
                let _ = window.show();
                let _ = window.set_focus();
            }
        }))
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_notification::init())
        // Diálogo de arquivos para o campo "Caminho do ADB" (F5-T01).
        .plugin(tauri_plugin_dialog::init())
        .invoke_handler(tauri::generate_handler![
            commands::get_connection_info,
            commands::regenerate_token,
            commands::approve,
            commands::reject,
            commands::list_trusted,
            commands::revoke_trusted,
            commands::get_health,
            commands::vcam_state,
            commands::vcam_fix,
            commands::vcam_metrics,
            commands::vcam_metrics_reset,
            commands::vcam_latency_trace,
            commands::get_error_instrumentation,
            commands::get_latency_report,
            commands::get_preview_clock,
            commands::get_preview_draw_stats,
            commands::export_perf_report,
            commands::set_log_level,
            commands::get_log_level,
            commands::prepare_log_directory,
            commands::restart_server,
            commands::adb_status,
            commands::set_adb_path,
            commands::adb_devices,
            commands::connect::adb_connect,
            preview::start_preview,
            preview::pause_preview,
            preview::resume_preview,
            preview::stop_preview,
            preview::set_preview_presentation,
        ])
        .setup(|app| {
            // Câmera virtual: melhor esforço; falha só vira log de código.
            if let Err(code) = vcam::start_global() {
                tracing::warn!(code = %code, "vcam_start_failed");
            }
            app.manage(preview::PreviewState::new());
            // ADB (F5-T01): o frontend reenvia o caminho salvo na inicialização.
            app.manage(adb::AdbState::default());
            // Tracker de aparelhos (F5-T02): só inicia se o adb for encontrado;
            // `set_adb_path` o sincroniza quando o usuário configura um caminho.
            let tracker = adb::devices::TrackerState::new(std::sync::Arc::new(
                adb::devices::AppDeviceSink(app.handle().clone()),
            ));
            if let Ok(located) =
                adb::locate::locate(None, &adb::locate::RealEnv, &adb::locate::RealFs)
            {
                tracing::debug!(source = ?located.source, "adb_tracker_start");
                tracker.start(located.path);
            }
            app.manage(tracker);
            // Restaura tamanho/posição/estado salvos (validando o monitor).
            let window = app
                .get_webview_window("main")
                .expect("janela main declarada no tauri.conf.json");
            let data_dir = app
                .handle()
                .path()
                .app_data_dir()
                .expect("app data dir do Tauri");
            let monitors = window_state::monitors_logical(&window.available_monitors()?);
            if let Some(state) = window_state::resolve(window_state::load(&data_dir), &monitors) {
                let _ = window.set_position(tauri::LogicalPosition::new(state.x, state.y));
                let _ = window.set_size(tauri::LogicalSize::new(state.w as f64, state.h as f64));
                if state.maximized {
                    let _ = window.maximize();
                }
            }

            let server = server::AppState::new(
                data_dir.clone(),
                std::env::var("COMPUTERNAME")
                    .ok()
                    .filter(|name| !name.trim().is_empty())
                    .unwrap_or_else(|| "LocalCamera PC".to_owned()),
            );
            app.manage(server);
            let started = {
                let state = app.state::<server::AppState>();
                match tauri::async_runtime::block_on(state.start_server()) {
                    Ok(handle) => {
                        *server::lock_server(&state) = Some(handle);
                        true
                    }
                    Err(error) => {
                        tracing::warn!(error = %error, "initial server start failed");
                        false
                    }
                }
            };
            let video_source = {
                let state = app.state::<server::AppState>();
                server::lock_server(&state)
                    .as_ref()
                    .map(lc_server::ServerHandle::video_frames)
            };
            if started && let Some(video_source) = video_source {
                decode::session::spawn(app.handle().clone(), video_source);
            }
            events_pump::spawn(app.handle().clone());

            // F5-T06: anúncio mDNS — estado inicial (porta efetiva + IPs reais) e um
            // poller que reavalia a cada 5 s (mudança de IP/porta reanuncia).
            {
                let state = app.state::<server::AppState>();
                let desired = commands::desired_discovery_params(&state);
                state.discovery.sync(desired);
            }
            spawn_discovery_poller(app.handle().clone());

            // Salva o estado em CloseRequested e em maximize/restore (Resized).
            let saved_window = window.clone();
            window.on_window_event(move |event| match event {
                WindowEvent::CloseRequested { .. } | WindowEvent::Resized(_) => {
                    window_state::save_current(&saved_window, &data_dir);
                }
                _ => {}
            });
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while building tauri application")
        .run(|app, event| {
            if let RunEvent::Exit = event {
                let state = app.state::<server::AppState>();
                state.shutting_down.store(true, Ordering::Release);
                app.state::<preview::PreviewState>().stop();
                // F5-T02: mata apenas o filho `track-devices` deste módulo.
                app.state::<adb::devices::TrackerState>().stop();
                // F5-T06 passo 6: para o anúncio (goodbye, prazo de 2 s) antes de sair.
                state.discovery.stop();
                vcam::stop_global();
                tauri::async_runtime::block_on(async {
                    let _lifecycle = state.lifecycle.lock().await;
                    let pending_id = state.pending_request_id.swap(0, Ordering::AcqRel);
                    if let Some(mut server) = server::take_server(&state) {
                        if pending_id != 0 {
                            let _ = server.decide(pending_id, Decision::Reject);
                        }
                        server.shutdown().await;
                    }
                });
            }
        });
}

/// F5-T06 passo 5: reavalia IPs/porta a cada 5 s e reanuncia quando mudam (barato:
/// `list_interfaces` + diff dos parâmetros; `sync` só re-registra se algo mudou).
fn spawn_discovery_poller(handle: tauri::AppHandle) {
    std::thread::Builder::new()
        .name("discovery-poll".to_owned())
        .spawn(move || {
            let manager = {
                let state = handle.state::<server::AppState>();
                state.discovery.clone()
            };
            while !manager.is_stopping() {
                std::thread::sleep(std::time::Duration::from_secs(5));
                if manager.is_stopping() {
                    break;
                }
                let state = handle.state::<server::AppState>();
                let desired = commands::desired_discovery_params(&state);
                manager.sync(desired);
            }
        })
        .ok();
}
