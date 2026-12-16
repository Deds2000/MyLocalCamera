// F6-T03: comando `send_camera_set` — empacota a lista validada e a
// encaminha à sessão ativa via `ServerHandle::send_set`. Erros são
// códigos estáveis para a UI (`invalid`, `no_active_session`,
// `queue_full`, `closed`).

use lc_protocol::json::{SetItem, SetPayload};
use serde::Deserialize;
use tauri::State;

use crate::server::{AppState, lock_server};

const MAX_ITEMS: usize = 16;
const MAX_KEY_BYTES: usize = 64;

#[derive(Clone, Debug, Deserialize)]
pub(crate) struct SetItemDto {
    key: String,
    value: serde_json::Value,
}

fn build_payload(items: Vec<SetItemDto>) -> Result<SetPayload, &'static str> {
    if items.is_empty() || items.len() > MAX_ITEMS {
        return Err("invalid");
    }
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        let key_ok = !item.key.is_empty()
            && item.key.len() <= MAX_KEY_BYTES
            && item
                .key
                .bytes()
                .all(|b| b.is_ascii_alphabetic() || b == b'.');
        let value_ok = matches!(
            item.value,
            serde_json::Value::Bool(_)
                | serde_json::Value::Number(_)
                | serde_json::Value::String(_)
        );
        if !key_ok || !value_ok {
            return Err("invalid");
        }
        out.push(SetItem {
            key: item.key,
            value: item.value,
        });
    }
    Ok(SetPayload::Many(out))
}

/// Erros são códigos: `invalid`, `no_active_session`, `queue_full`, `closed`.
#[tauri::command]
pub(crate) fn send_camera_set(
    items: Vec<SetItemDto>,
    state: State<'_, AppState>,
) -> Result<(), String> {
    let payload = build_payload(items).map_err(str::to_owned)?;
    send_payload(&state, payload)
}

/// Envia um único `SET key=value` à sessão ativa (uso interno de outros comandos).
pub(crate) fn send_set_items(
    state: &AppState,
    key: &str,
    value: serde_json::Value,
) -> Result<(), String> {
    let payload = build_payload(vec![SetItemDto {
        key: key.to_owned(),
        value,
    }])
    .map_err(str::to_owned)?;
    send_payload(state, payload)
}

fn send_payload(state: &AppState, payload: SetPayload) -> Result<(), String> {
    let guard = lock_server(state);
    let server = guard
        .as_ref()
        .ok_or_else(|| "no_active_session".to_owned())?;
    let session_id = server
        .sessions()
        .active_session_id()
        .ok_or_else(|| "no_active_session".to_owned())?;
    server.send_set(&session_id, payload).map_err(|error| {
        use lc_server::sessions::SessionCommandError as E;
        match error {
            E::NoActiveSession => "no_active_session",
            E::QueueFull => "queue_full",
            E::Closed => "closed",
        }
        .to_owned()
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn dto(key: &str, value: serde_json::Value) -> SetItemDto {
        SetItemDto {
            key: key.to_owned(),
            value,
        }
    }

    #[test]
    fn accepts_protocol_keys() {
        assert!(build_payload(vec![dto("video.bitrateKbps", json!(6000))]).is_ok());
        assert!(build_payload(vec![dto("presentation.mirror.back", json!(true))]).is_ok());
    }

    #[test]
    fn rejects_bad_keys_values_and_sizes() {
        assert!(build_payload(vec![]).is_err());
        assert!(build_payload(vec![dto("../x", json!(1))]).is_err());
        assert!(build_payload(vec![dto("video.fps", json!({ "a": 1 }))]).is_err());
        assert!(build_payload(vec![dto("video.fps", json!(null))]).is_err());
        assert!(build_payload((0..17).map(|_| dto("video.fps", json!(30))).collect()).is_err());
    }
}
