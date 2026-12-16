// F8-T06: comandos do áudio do PC. Erros são códigos (`invalid`).

use tauri::State;

use crate::audio::{AudioStatePayload, output};
use crate::commands::camera_set::send_set_items;
use crate::server::AppState;

const MAX_DELAY_MS: u32 = 500;
const DELAY_STEP_MS: u32 = 5;

fn valid_delay(ms: u32) -> bool {
    ms <= MAX_DELAY_MS && ms.is_multiple_of(DELAY_STEP_MS)
}

#[tauri::command]
pub(crate) async fn audio_get_state(
    state: State<'_, AppState>,
) -> Result<AudioStatePayload, String> {
    let mut payload = state.audio.payload();
    payload.cable_present = tauri::async_runtime::spawn_blocking(output::cable_present)
        .await
        .ok();
    Ok(payload)
}

/// Aplica o ganho (0–2) na saída e o envia ao celular (`SET audio.gain`).
/// Sem sessão ativa o ganho local vale mesmo assim.
#[tauri::command]
pub(crate) fn audio_set_gain(gain: f32, state: State<'_, AppState>) -> Result<(), String> {
    if !gain.is_finite() || !(0.0..=2.0).contains(&gain) {
        return Err("invalid".to_owned());
    }
    state.audio.set_gain(gain);
    let rounded = (f64::from(gain) * 100.0).round() / 100.0;
    let _ = send_set_items(&state, "audio.gain", serde_json::json!(rounded));
    Ok(())
}

/// Atraso manual do áudio (0–500 ms, passo 5), só no PC.
#[tauri::command]
pub(crate) fn audio_set_delay(ms: u32, state: State<'_, AppState>) -> Result<(), String> {
    if !valid_delay(ms) {
        return Err("invalid".to_owned());
    }
    state.audio.set_delay_ms(ms as usize);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn delay_range_and_step() {
        assert!(valid_delay(0) && valid_delay(5) && valid_delay(500));
        assert!(!valid_delay(3) && !valid_delay(505));
    }
}
