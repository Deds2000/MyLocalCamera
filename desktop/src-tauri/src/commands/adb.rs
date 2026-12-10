//! Comandos Tauri do ADB (F5-T01): estado para a UI e caminho do usuário.
//!
//! O caminho configurado nunca vai inteiro para o log (contém o nome do
//! usuário do Windows); só a fonte, a versão e os dois últimos componentes.

use std::path::Path;
use std::path::PathBuf;

use serde::Serialize;
use tauri::State;

use crate::adb::AdbState;
use crate::adb::locate::{self, LocateError, LocateSource, Located, RealEnv, RealFs};

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum AdbStatusView {
    Found {
        source: LocateSource,
        version: String,
    },
    Absent,
    #[serde(rename = "adb_config_invalid")]
    ConfigInvalid,
}

fn status_of(result: Result<Located, LocateError>) -> AdbStatusView {
    match result {
        Ok(located) => AdbStatusView::Found {
            source: located.source,
            version: located.version,
        },
        Err(LocateError::Absent) => AdbStatusView::Absent,
        Err(LocateError::ConfigInvalid) => AdbStatusView::ConfigInvalid,
    }
}

/// Últimos dois componentes do caminho; o resto (incluindo o nome do usuário)
/// fica fora do log.
fn mask_path(path: &Path) -> String {
    let tail: Vec<String> = path
        .components()
        .rev()
        .take(2)
        .map(|part| part.as_os_str().to_string_lossy().into_owned())
        .collect::<Vec<String>>()
        .into_iter()
        .rev()
        .collect();
    tail.join(std::path::MAIN_SEPARATOR.to_string().as_str())
}

fn log_result(result: &Result<Located, LocateError>) {
    match result {
        Ok(located) => tracing::debug!(
            source = ?located.source,
            version = %located.version,
            path_masked = %mask_path(&located.path),
            "adb_located"
        ),
        Err(LocateError::Absent) => tracing::debug!(code = "absent", "adb_absent"),
        Err(LocateError::ConfigInvalid) => {
            tracing::debug!(code = "adb_config_invalid", "adb_config_invalid")
        }
    }
}

fn current_config(state: &AdbState) -> Option<PathBuf> {
    state
        .config
        .lock()
        .unwrap_or_else(|poison| poison.into_inner())
        .clone()
}

pub(crate) fn status(state: State<'_, AdbState>) -> AdbStatusView {
    let result = locate::locate(current_config(&state).as_deref(), &RealEnv, &RealFs);
    log_result(&result);
    status_of(result)
}

pub(crate) fn set_path(
    state: State<'_, AdbState>,
    tracker: State<'_, crate::adb::devices::TrackerState>,
    path: Option<String>,
) -> AdbStatusView {
    let normalized = path
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty())
        .map(PathBuf::from);
    {
        let mut guard = state
            .config
            .lock()
            .unwrap_or_else(|poison| poison.into_inner());
        *guard = normalized;
    }
    let result = locate::locate(current_config(&state).as_deref(), &RealEnv, &RealFs);
    log_result(&result);
    // Sincroniza o tracker (F5-T02): adb encontrado → reinicia com o caminho
    // novo; ausente/inválido → para (sem `kill-server` em nenhum caminho).
    match &result {
        Ok(located) => tracker.start(located.path.clone()),
        Err(_) => tracker.stop(),
    }
    status_of(result)
}
