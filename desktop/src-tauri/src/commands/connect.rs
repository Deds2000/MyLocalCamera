//! Cola Tauri do fluxo "Conectar" por USB (F5-T03).
//!
//! Resolve o serial a partir dos últimos 4 dígitos (a UI nunca manipula o
//! serial completo), abre a janela de aprovação USB de 15 s e roda os passos
//! adb fora do runtime assíncrono. O serial completo e a URI (que carrega o
//! token de pareamento) nunca vão para log/evento — só `serial_short` e
//! códigos.

use std::collections::HashMap;
use std::sync::atomic::Ordering;

use serde::Serialize;
use tauri::State;

use super::network::pairing_uri;
use crate::adb::AdbState;
use crate::adb::connect::{
    ConnectError, ConnectPlan, RealAdbRunner, run_connect_steps, valid_serial,
};
use crate::adb::devices::{SerialMatch, TrackerState};
use crate::adb::locate::{self, RealEnv, RealFs};
use crate::server::{AppState, lock_server, take_server};

/// Resultado de um fluxo Conectar bem-sucedido.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ConnectOutcome {
    /// Estado para a UI; hoje só `connected` (erros são [`ConnectError`]).
    pub status: &'static str,
}

/// URI de pareamento por USB: `hosts=127.0.0.1` (protocolo §5: nada de mDNS
/// por USB) e a porta efetiva do servidor.
pub(crate) fn usb_pairing_uri(port: u16, token: &str, pc_id: &str, name: &str) -> String {
    pairing_uri(&["127.0.0.1".to_owned()], port, token, pc_id, name)
}

/// Caminho do adb (config → PATH → SDK), como `adb_status`.
fn adb_path(adb_state: &AdbState) -> Option<std::path::PathBuf> {
    let config = adb_state
        .config
        .lock()
        .unwrap_or_else(|poison| poison.into_inner())
        .clone();
    match locate::locate(config.as_deref(), &RealEnv, &RealFs) {
        Ok(located) => Some(located.path),
        Err(_) => None,
    }
}

fn error_code(error: &ConnectError) -> &'static str {
    match error {
        ConnectError::UsbWindowFailed => "usb_window_failed",
        ConnectError::ReverseFailed => "reverse_failed",
        ConnectError::ReversePortBusy => "reverse_port_busy",
        ConnectError::AmStartFailed => "am_start_failed",
        ConnectError::AdbTimeout => "adb_timeout",
        ConnectError::DeviceNotFound => "device_not_found",
        ConnectError::InvalidSerial => "invalid_serial",
    }
}

/// "Conectar" num aparelho `device` (F5-T03): janela USB de 15 s →
/// `adb reverse` → deep link `am start`. Falha em qualquer passo devolve um
/// código; falha depois do `reverse` remove o reverse criado.
#[tauri::command(rename_all = "camelCase")]
pub(crate) async fn adb_connect(
    state: State<'_, AppState>,
    adb_state: State<'_, AdbState>,
    tracker: State<'_, TrackerState>,
    serial_short_id: String,
) -> Result<ConnectOutcome, ConnectError> {
    if state.shutting_down.load(Ordering::Acquire) {
        return Err(ConnectError::UsbWindowFailed);
    }
    // 1. Serial: a UI só conhece os últimos 4 dígitos; ambiguidade é erro.
    let serial = match tracker.resolve_connectable(&serial_short_id) {
        SerialMatch::Found(serial) if valid_serial(&serial) => serial,
        SerialMatch::Found(_) => {
            tracing::warn!(code = "invalid_serial", "adb_connect_rejected");
            return Err(ConnectError::InvalidSerial);
        }
        _ => {
            tracing::warn!(code = "device_not_found", "adb_connect_rejected");
            return Err(ConnectError::DeviceNotFound);
        }
    };

    // 2. Porta efetiva + credenciais do servidor (escopo curto, sem await).
    let (port, pc_id, token) = {
        let guard = lock_server(&state);
        let server = guard.as_ref().ok_or(ConnectError::UsbWindowFailed)?;
        let trust = server.trust();
        let store = trust.lock().unwrap_or_else(|poison| poison.into_inner());
        (
            server.local_port(),
            store.pc_id().to_owned(),
            store.pair_token().to_owned(),
        )
    };
    let plan = ConnectPlan::new(
        serial,
        port,
        usb_pairing_uri(port, &token, &pc_id, &state.pc_name),
    );

    // 3. Janela USB: o handle sai do estado durante o await (mesmo padrão de
    //    `restart_server`; o lifecycle serializa com restart/shutdown — nada
    //    de guardar o lock do estado através de um ponto de espera).
    let opened = {
        let _lifecycle = state.lifecycle.lock().await;
        let mut server = take_server(&state);
        let mut opened = false;
        if let Some(server) = server.as_mut() {
            server.open_usb_window().await;
            opened = true;
        }
        if state.shutting_down.load(Ordering::Acquire) {
            if let Some(mut server) = server {
                server.shutdown().await;
            }
        } else {
            *lock_server(&state) = server;
        }
        opened
    };
    if !opened {
        tracing::warn!(code = "server_unavailable", "adb_connect_window_failed");
        return Err(ConnectError::UsbWindowFailed);
    }

    // 4. Passos adb (bloqueantes, ≤ 5 s cada): fora do runtime assíncrono.
    let Some(adb) = adb_path(&adb_state) else {
        tracing::warn!(code = "adb_absent", short = %serial_short_id, "adb_connect_failed");
        return Err(ConnectError::ReverseFailed);
    };
    let runner = RealAdbRunner::new(adb, HashMap::new());
    let short = serial_short_id.clone();
    let result = tokio::task::spawn_blocking(move || run_connect_steps(&runner, &plan))
        .await
        .unwrap_or_else(|_| {
            tracing::error!(code = "connect_task_failed", "adb_connect_task");
            Err(ConnectError::ReverseFailed)
        });
    match result {
        Ok(()) => {
            tracing::debug!(code = "connected", short = %short, port = port, "adb_connect_ok");
            Ok(ConnectOutcome {
                status: "connected",
            })
        }
        Err(error) => {
            tracing::warn!(
                code = error_code(&error),
                short = %short,
                "adb_connect_failed"
            );
            Err(error)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::usb_pairing_uri;

    #[test]
    fn usb_uri_usa_loopback_e_a_porta_efetiva() {
        let uri = usb_pairing_uri(48_651, "TOK", "PC1", "Meu PC & câmera 'x'");
        assert!(uri.starts_with("localcamera://connect?v=1&"), "{uri}");
        assert!(uri.contains("&hosts=127.0.0.1&"), "sem mDNS por USB: {uri}");
        assert!(uri.contains("&port=48651&"), "{uri}");
        assert!(uri.contains("&token=TOK&"), "{uri}");
        assert!(uri.contains("&pc=PC1&"), "{uri}");
        // name percent-encodeado: nada de espaço/&/' cru na URI.
        assert!(
            uri.contains("name=Meu%20PC%20%26%20c%C3%A2mera%20%27x%27"),
            "{uri}"
        );
    }
}
