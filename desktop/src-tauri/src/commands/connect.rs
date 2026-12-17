//! Cola Tauri do fluxo "Conectar" por USB (F5-T03).
//!
//! Resolve o serial a partir dos últimos 4 dígitos (a UI nunca manipula o
//! serial completo), abre a janela de aprovação USB de 15 s e roda os passos
//! adb fora do runtime assíncrono. O serial completo e a URI (que carrega o
//! token de pareamento) nunca vão para log/evento — só `serial_short` e
//! códigos.

use std::collections::HashMap;
use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Duration;

use serde::Serialize;
use tauri::State;

use super::network::pairing_uri;
use crate::adb::AdbState;
use crate::adb::connect::{
    AdbRunner, ConnectError, ConnectPlan, HELLO_TIMEOUT, RealAdbRunner, STEP_TIMEOUT, StepResult,
    run_connect_steps, valid_serial,
};
use crate::adb::devices::{SerialMatch, TrackerState, serial_short};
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
pub(crate) fn adb_path(adb_state: &AdbState) -> Option<std::path::PathBuf> {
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
        ConnectError::DeviceLockedOrAsleep => "device_locked_or_asleep",
        ConnectError::DeviceNotPaired => "device_not_paired",
    }
}

/// Decisão da espera pelo `HELLO` após o `am start`: `Some(Ok)` = sessão
/// iniciada; `Some(Err(DeviceNotPaired))` = tentativa chegou e foi recusada;
/// `None` = nada chegou ainda (ao fim da janela vira `DeviceLockedOrAsleep`).
/// Uma sessão iniciada prevalece sobre uma recusa (outra conexão no meio).
fn hello_verdict(session_started: bool, denied: bool) -> Option<Result<(), ConnectError>> {
    if session_started {
        Some(Ok(()))
    } else if denied {
        Some(Err(ConnectError::DeviceNotPaired))
    } else {
        None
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
    auto: State<'_, std::sync::Arc<crate::adb::auto_connect::AutoConnectState>>,
    serial_short_id: String,
) -> Result<ConnectOutcome, ConnectError> {
    if state.shutting_down.load(Ordering::Acquire) {
        return Err(ConnectError::UsbWindowFailed);
    }
    // F5-T05/FT-5.09: contador de sessões ANTES do `am start` — HELLO novo
    // dentro de [`HELLO_TIMEOUT`] prova que o app abriu (tela desbloqueada).
    let hello_before = state.session_activity.load(Ordering::Acquire);
    let denied_before = state.denied_activity.load(Ordering::Acquire);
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
        serial.clone(),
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
    let runner = Arc::new(RealAdbRunner::new(adb, HashMap::new()));
    // F5-T05 passo 3: conectar B com A ativo desconecta A antes (remove o
    // reverse de A); nunca dois reverses na mesma porta em sessões diferentes.
    let switch_targets = state.usb_lifecycle.take_others(&serial);
    let short = serial_short_id.clone();
    // A primeira closure move `runner`; a limpeza de tela bloqueada/suspensa
    // (abaixo) guarda seu próprio `Arc`.
    let runner_locked = Arc::clone(&runner);
    let result = tokio::task::spawn_blocking(move || {
        for (other, other_port) in &switch_targets {
            let cleanup = ConnectPlan::new(other.clone(), *other_port, String::new());
            if !matches!(
                runner.run(&cleanup.reverse_remove_args(), STEP_TIMEOUT),
                StepResult::Ok
            ) {
                tracing::debug!(
                    code = "reverse_remove_failed",
                    short = %serial_short(other),
                    "usb_switch_cleanup"
                );
            }
        }
        run_connect_steps(runner.as_ref(), &plan)
    })
    .await
    .unwrap_or_else(|_| {
        tracing::error!(code = "connect_task_failed", "adb_connect_task");
        Err(ConnectError::ReverseFailed)
    });
    match result {
        Ok(()) => {
            // FT-5.09: `am start` ok mas nenhum HELLO na janela de 15 s → a
            // tela pode estar bloqueada/suspensa: remove o reverse criado e
            // devolve o código (a UI orienta desbloquear).
            // Recusa do PC (`WELCOME` negado: revogado/desconhecido) é outra
            // causa: o app abriu e chegou, só precisa parear de novo.
            let mut verdict = None;
            let deadline = tokio::time::Instant::now() + HELLO_TIMEOUT;
            while tokio::time::Instant::now() < deadline {
                verdict = hello_verdict(
                    state.session_activity.load(Ordering::Acquire) != hello_before,
                    state.denied_activity.load(Ordering::Acquire) != denied_before,
                );
                if verdict.is_some() {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(200)).await;
            }
            if verdict != Some(Ok(())) {
                let error = verdict
                    .and_then(Result::err)
                    .unwrap_or(ConnectError::DeviceLockedOrAsleep);
                let cleanup = ConnectPlan::new(serial.clone(), port, String::new());
                let _ = tokio::task::spawn_blocking(move || {
                    let _ = runner_locked.run(&cleanup.reverse_remove_args(), STEP_TIMEOUT);
                })
                .await;
                tracing::warn!(
                    code = error_code(&error),
                    short = %short,
                    "adb_connect_failed"
                );
                return Err(error);
            }
            state.usb_lifecycle.add(&serial, port);
            // F5-T11: Conectar bem-sucedido grava o aparelho como conhecido
            // (só o hash do serial — privacidade do cartão).
            auto.remember(&serial);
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

/// F5-T11: liga/desliga a preferência "Conectar automaticamente ao plugar"
/// (padrão desligado). O frontend reenvia o valor salvo em localStorage na
/// inicialização e a cada troca do interruptor.
#[tauri::command]
pub(crate) fn set_usb_auto_connect(
    auto: State<'_, std::sync::Arc<crate::adb::auto_connect::AutoConnectState>>,
    enabled: bool,
) {
    auto.set_enabled(enabled);
}

#[cfg(test)]
mod tests {
    use super::{hello_verdict, usb_pairing_uri};
    use crate::adb::connect::ConnectError;

    #[test]
    fn hello_verdict_distingue_sessao_recusa_e_silencio() {
        assert_eq!(hello_verdict(true, false), Some(Ok(())));
        assert_eq!(hello_verdict(true, true), Some(Ok(())));
        assert_eq!(
            hello_verdict(false, true),
            Some(Err(ConnectError::DeviceNotPaired))
        );
        assert_eq!(hello_verdict(false, false), None);
    }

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
