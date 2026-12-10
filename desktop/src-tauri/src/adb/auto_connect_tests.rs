//! Testes unitários do F5-T11 (cartão: `cargo test -p desktop --lib adb::auto_connect`).
//! Lógica pura (sem adb/Tauri): a máquina de transições do auto-conectar.

use super::*;
use crate::adb::devices::{AdbDevice, DeviceState, serial_short};

fn device(serial: &str, state: DeviceState) -> AdbDevice {
    AdbDevice {
        serial: serial.to_owned(),
        serial_short: serial_short(serial),
        state,
        model: None,
        product: None,
        transport_id: None,
    }
}

fn state_with(enabled: bool, known: &[&str]) -> AutoConnectState {
    let state = AutoConnectState::new();
    state.set_enabled(enabled);
    for serial in known {
        state.remember(serial);
    }
    state
}

#[test]
fn primeiro_snapshot_e_baseline_e_nao_dispara() {
    let state = state_with(true, &["SERIAL1"]);
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Device)]),
        None
    );
}

#[test]
fn desligado_nao_dispara_mesmo_conhecido() {
    let state = state_with(false, &["SERIAL1"]);
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Offline)]),
        None
    );
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Device)]),
        None
    );
}

#[test]
fn ligado_dispara_uma_vez_na_transicao_para_device() {
    let state = state_with(true, &["SERIAL1"]);
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Offline)]),
        None
    );
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Device)]),
        Some(serial_short("SERIAL1"))
    );
    // Continua `device`: não dispara de novo (trava contra repetição).
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Device)]),
        None
    );
}

#[test]
fn aparelho_desconhecido_nao_dispara() {
    let state = state_with(true, &[]);
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Offline)]),
        None
    );
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Device)]),
        None
    );
}

#[test]
fn transicao_de_unauthorized_e_de_ausente_contam() {
    let state = state_with(true, &["SERIAL1"]);
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Unauthorized)]),
        None
    );
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Device)]),
        Some(serial_short("SERIAL1"))
    );

    let ausente = state_with(true, &["SERIAL1"]);
    assert_eq!(ausente.observe(&[]), None); // baseline vazia
    assert_eq!(
        ausente.observe(&[device("SERIAL1", DeviceState::Device)]),
        Some(serial_short("SERIAL1"))
    );
}

#[test]
fn saiu_e_voltou_dispara_de_novo_uma_vez() {
    let state = state_with(true, &["SERIAL1"]);
    state.observe(&[device("SERIAL1", DeviceState::Device)]); // baseline
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Offline)]),
        None
    );
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Device)]),
        Some(serial_short("SERIAL1"))
    );
    // Falha não entra em laço: enquanto `device`, não dispara de novo.
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Device)]),
        None
    );
    // Aparelho saiu (cabo puxado): rearma.
    state.observe(&[]);
    assert_eq!(
        state.observe(&[device("SERIAL1", DeviceState::Device)]),
        Some(serial_short("SERIAL1"))
    );
}

#[test]
fn remember_grava_hash_e_nao_serial_em_claro() {
    let hash = serial_hash("SUPER_SECRET_SERIAL");
    assert_ne!(hash, "SUPER_SECRET_SERIAL");
    assert_eq!(hash.len(), 16);
    assert!(hash.chars().all(|c| c.is_ascii_hexdigit()));
    assert_eq!(hash, serial_hash("SUPER_SECRET_SERIAL")); // determinístico
    assert_ne!(hash, serial_hash("OUTRO_SERIAL"));
}
