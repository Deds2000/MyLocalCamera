//! UT-5.01 (parser puro, amostras reais sanitizadas + cenários do fake-adb) e
//! IT-5.02 (mock: fake-adb `unauthorized` → `device`, evento no próximo ciclo de
//! polling). Testes de lógica: não provam comportamento no aparelho (isso é
//! FT-5.01/FT-5.04, no harness com o Samsung real).
//!
//! IT-5.02 requer `cargo build -p fake-adb` antes (binário do workspace).

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use super::tracker::TrackerState;
use super::{DeviceSink, DeviceState, DeviceView, parse_devices_l, parse_track_block};

/// Amostra real do Samsung (platform-tools 37.0.1), serial trocado por
/// `REDACTED_SERIAL`; capturas em 2026-12-10.
const REAL_DEVICES_L: &str = "List of devices attached\r\nREDACTED_SERIAL            device product:r8qxxx model:SM_G781B device:r8q transport_id:2\r\n";
/// Payload real de bloco `track-devices -l` (prefixo `0056` já consumido), serial trocado.
const REAL_TRACK_BLOCK: &str =
    "REDACTED_SERIAL            device product:r8qxxx model:SM_G781B device:r8q transport_id:2\r\n";

#[test]
fn ut_5_01_amostra_real_devices_l() {
    let devices = parse_devices_l(REAL_DEVICES_L);
    assert_eq!(devices.len(), 1);
    let device = &devices[0];
    assert_eq!(device.serial, "REDACTED_SERIAL");
    assert_eq!(device.serial_short, "RIAL");
    assert_eq!(device.state, DeviceState::Device);
    assert_eq!(device.model.as_deref(), Some("SM_G781B"));
    assert_eq!(device.product.as_deref(), Some("r8qxxx"));
    assert_eq!(device.transport_id, Some(2));
}

#[test]
fn ut_5_01_amostra_real_track_block() {
    let devices = parse_track_block(REAL_TRACK_BLOCK);
    assert_eq!(devices.len(), 1);
    assert_eq!(devices[0].state, DeviceState::Device);
    assert_eq!(devices[0].model.as_deref(), Some("SM_G781B"));
    assert_eq!(devices[0].transport_id, Some(2));
}

#[test]
fn ut_5_01_view_nunca_expoe_serial_completo() {
    // Privacidade do cartão: a visão pública só tem `serial_short` (não existe
    // campo de serial completo em `DeviceView`).
    let devices = parse_devices_l("SERIAL1\tdevice transport_id:1\r\n");
    let view = DeviceView::from(&devices[0]);
    assert_eq!(view.serial_short, "IAL1");
    let json = serde_json::to_string(&view).expect("serializa");
    assert!(!json.contains("SERIAL1"), "serial completo vazou: {json}");
    assert!(json.contains("serialShort"));
}

#[test]
fn ut_5_01_unauthorized_com_tab() {
    // Cenário fake-adb `unauthorized_then_device`, resposta 1.
    let devices =
        parse_devices_l("List of devices attached\r\nSERIAL1\tunauthorized transport_id:1\r\n\r\n");
    assert_eq!(devices.len(), 1);
    assert_eq!(devices[0].state, DeviceState::Unauthorized);
    assert_eq!(devices[0].transport_id, Some(1));
    assert_eq!(devices[0].model, None);
}

#[test]
fn ut_5_01_offline() {
    let devices =
        parse_devices_l("List of devices attached\r\nSERIAL1\toffline transport_id:1\r\n\r\n");
    assert_eq!(devices[0].state, DeviceState::Offline);
}

#[test]
fn ut_5_01_no_permissions_sao_duas_palavras() {
    let devices =
        parse_devices_l("List of devices attached\r\nSERIAL1\tno permissions transport_id:3\r\n");
    assert_eq!(devices.len(), 1);
    assert_eq!(devices[0].state, DeviceState::NoPermissions);
    assert_eq!(devices[0].serial, "SERIAL1");
    assert_eq!(devices[0].transport_id, Some(3));
}

#[test]
fn ut_5_01_dois_aparelhos() {
    // Cenário fake-adb `two_devices`.
    let output = "List of devices attached\r\nSERIAL1\tdevice model:SM_A transport_id:1\r\nSERIAL2\tdevice model:SM_B transport_id:2\r\n\r\n";
    let devices = parse_devices_l(output);
    assert_eq!(devices.len(), 2);
    assert_eq!(devices[0].serial, "SERIAL1");
    assert_eq!(devices[0].model.as_deref(), Some("SM_A"));
    assert_eq!(devices[1].serial, "SERIAL2");
    assert_eq!(devices[1].transport_id, Some(2));
}

#[test]
fn ut_5_01_daemon_starting_e_linhas_vazias() {
    // Cenário fake-adb `daemon_starting`.
    let output = "* daemon not running; starting now at tcp:5037\r\n* daemon started successfully\r\nList of devices attached\r\nSERIAL1\tdevice model:SM_FAKE transport_id:1\r\n\r\n";
    let devices = parse_devices_l(output);
    assert_eq!(devices.len(), 1);
    assert_eq!(devices[0].model.as_deref(), Some("SM_FAKE"));
}

#[test]
fn ut_5_01_lista_vazia() {
    // Cenário fake-adb `no_devices`.
    assert!(parse_devices_l("List of devices attached\r\n\r\n").is_empty());
    assert!(parse_devices_l("").is_empty());
    assert!(parse_devices_l("\n\n").is_empty());
}

#[test]
fn ut_5_01_lf_so_e_erro_adb() {
    let devices =
        parse_devices_l("List of devices attached\nSERIAL1\tdevice model:SM_X transport_id:1\n");
    assert_eq!(devices.len(), 1);
    assert_eq!(devices[0].model.as_deref(), Some("SM_X"));
    // Mensagens de erro/aviso do adb não viram aparelho.
    assert!(parse_devices_l("adb: error: no devices/emulators found\n").is_empty());
    assert!(parse_devices_l("error: something\n").is_empty());
}

#[test]
fn ut_5_01_estado_desconhecido_mantem_texto_cru() {
    let devices = parse_devices_l("SERIAL1\tbootloader transport_id:1\n");
    assert_eq!(
        devices[0].state,
        DeviceState::Other("bootloader".to_owned())
    );
    assert_eq!(devices[0].state.as_str(), "bootloader");
}

// --- IT-5.02 (mock): fake-adb unauthorized → device -----------------------

struct CollectSink(CollectedEvents);

/// Eventos coletados pelo `CollectSink`: (instante, views do evento).
type CollectedEvents = Arc<Mutex<Vec<(Instant, Vec<DeviceView>)>>>;

impl DeviceSink for CollectSink {
    fn emit_devices(&self, devices: &[DeviceView]) {
        self.0
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .push((Instant::now(), devices.to_vec()));
    }
}

fn fake_adb_path() -> Option<PathBuf> {
    let mut path = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    path.push("../../target/debug");
    path.push(format!("fake-adb{}", std::env::consts::EXE_SUFFIX));
    path.canonicalize().ok()
}

fn scenario_path(name: &str) -> PathBuf {
    let mut path = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    path.push(format!("../../tools/fake-adb/scenarios/{name}.json"));
    path
}

/// Copia o cenário para um diretório temporário único (o contador de chamadas
/// do fake-adb escreve `<roteiro>.state` ao lado do roteiro).
fn temp_scenario(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!(
        "lc-it502-{}-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.subsec_nanos())
            .unwrap_or(0),
        name
    ));
    std::fs::create_dir_all(&dir).expect("dir temporário");
    let target = dir.join(format!("{name}.json"));
    std::fs::copy(scenario_path(name), &target).expect("copia do cenário");
    target
}

#[test]
fn it_5_02_fake_adb_unauthorized_vira_device_no_ciclo_de_polling() {
    let Some(adb) = fake_adb_path() else {
        panic!(
            "IT-5.02 requer `cargo build -p fake-adb` antes (fake-adb não encontrado em target/debug)"
        );
    };
    let script = temp_scenario("unauthorized_then_device");
    let mut env = HashMap::new();
    env.insert(
        "FAKE_ADB_SCRIPT".to_owned(),
        script.to_string_lossy().into_owned(),
    );
    let events = Arc::new(Mutex::new(Vec::new()));
    let tracker = TrackerState::with_env(Arc::new(CollectSink(Arc::clone(&events))), env);
    tracker.start(&adb);

    // Primeiro evento: unauthorized (polling 1, imediato). track-devices do
    // fake-adb não tem regra → sai com falha → modo polling, como o cartão pede.
    let first = wait_for_state(&events, "unauthorized", Duration::from_secs(15));
    // Segundo evento: device (polling 2, +2 s). O delta é o período de polling
    // + custo de processo; registrar o valor medido na evidência.
    let second = wait_for_state(&events, "device", Duration::from_secs(10));
    let delta = second.0.duration_since(first.0);
    tracker.stop();
    let _ = std::fs::remove_dir_all(script.parent().expect("dir do cenário"));
    println!(
        "IT-5.02 unauthorized→device delta = {} ms",
        delta.as_millis()
    );
    assert!(
        delta <= Duration::from_millis(2600),
        "evento device tardio: {} ms (período de polling 2 s + overhead)",
        delta.as_millis()
    );
}

fn wait_for_state(
    events: &CollectedEvents,
    state: &str,
    timeout: Duration,
) -> (Instant, Vec<DeviceView>) {
    let deadline = Instant::now() + timeout;
    loop {
        let found = events
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .iter()
            .find(|(_, views)| views.iter().any(|view| view.state.as_str() == state))
            .cloned();
        if let Some(event) = found {
            return event;
        }
        assert!(
            Instant::now() < deadline,
            "estado {state} não chegou em {timeout:?}"
        );
        std::thread::sleep(Duration::from_millis(50));
    }
}
