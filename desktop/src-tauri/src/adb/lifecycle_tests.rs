//! Unitários do F5-T05 (cartão, critério de pronto): idempotência de
//! `add`/`remove`/`take_all`, troca de aparelho limpa o anterior,
//! "Reconectando" → "Aparelho removido" com cancelamento no retorno,
//! correlação de sessão e argv de `reverse --remove`. Lógica pura
//! (mock): não prova comportamento no aparelho (isso é AT-5.03/FT-5.02).

use std::collections::VecDeque;
use std::ffi::OsString;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use super::{
    LifecycleEvent, LifecycleObserver, LifecycleSink, ReverseRegistry, StepResult,
    remove_targets_with,
};
use crate::adb::connect::AdbRunner;
use crate::adb::devices::{AdbDevice, DeviceObserver, DeviceState, serial_short};

#[derive(Default)]
struct RecordingSink {
    events: Mutex<Vec<LifecycleEvent>>,
}

impl LifecycleSink for RecordingSink {
    fn emit_lifecycle(&self, event: &LifecycleEvent) {
        self.events.lock().unwrap().push(event.clone());
    }
}

impl RecordingSink {
    fn events(&self) -> Vec<(String, String)> {
        self.events
            .lock()
            .unwrap()
            .iter()
            .map(|e| (e.serial_short.clone(), format!("{:?}", e.state)))
            .collect()
    }
}

struct ArgRunner {
    calls: Mutex<Vec<Vec<OsString>>>,
    results: Mutex<VecDeque<StepResult>>,
}

impl ArgRunner {
    fn new(results: Vec<StepResult>) -> Self {
        Self {
            calls: Mutex::new(Vec::new()),
            results: Mutex::new(results.into()),
        }
    }
}

impl AdbRunner for ArgRunner {
    fn run(&self, args: &[OsString], _timeout: Duration) -> StepResult {
        self.calls.lock().unwrap().push(args.to_vec());
        self.results
            .lock()
            .unwrap()
            .pop_front()
            .unwrap_or(StepResult::Ok)
    }
}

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

fn registry_with_sink(deadline: Duration) -> (Arc<ReverseRegistry>, Arc<RecordingSink>) {
    let registry = Arc::new(ReverseRegistry::new());
    let sink = Arc::new(RecordingSink::default());
    registry.set_sink(Arc::clone(&sink) as Arc<dyn LifecycleSink>);
    registry.set_deadline(deadline);
    (registry, sink)
}

#[test]
fn add_e_remove_sao_idempotentes() {
    let registry = ReverseRegistry::new();
    registry.add("SERIAL1", 48_650);
    registry.add("SERIAL1", 48_651); // substitui, não duplica
    assert_eq!(registry.entry_count(), 1);
    assert_eq!(registry.take_all(), vec![("SERIAL1".to_owned(), 48_651)]);
    registry.add("SERIAL1", 48_651);
    assert!(registry.remove("SERIAL1").is_some());
    assert!(registry.remove("SERIAL1").is_none()); // idempotente
    assert_eq!(registry.entry_count(), 0);
    assert!(registry.take_all().is_empty()); // idempotente de novo
}

#[test]
fn take_others_tira_outros_uma_vez() {
    let registry = ReverseRegistry::new();
    registry.add("SERIAL1", 48_650);
    registry.add("SERIAL2", 48_650);
    assert_eq!(
        registry.take_others("SERIAL2"),
        vec![("SERIAL1".to_owned(), 48_650)]
    );
    assert_eq!(registry.take_all(), vec![("SERIAL2".to_owned(), 48_650)]);
    assert!(registry.take_others("SERIAL2").is_empty()); // idempotente
}

#[test]
fn ausente_marca_reconectando_e_prazo_remove() {
    let (registry, sink) = registry_with_sink(Duration::from_millis(300));
    registry.add("AAAABBBB1234", 48_650);
    let observer = LifecycleObserver(Arc::clone(&registry));
    observer.on_devices(&[device("AAAABBBB1234", DeviceState::Offline)]);
    assert_eq!(
        sink.events(),
        vec![
            ("1234".to_owned(), "Registered".to_owned()),
            ("1234".to_owned(), "Reconnecting".to_owned()),
        ]
    );
    std::thread::sleep(Duration::from_millis(500));
    assert_eq!(
        sink.events(),
        vec![
            ("1234".to_owned(), "Registered".to_owned()),
            ("1234".to_owned(), "Reconnecting".to_owned()),
            ("1234".to_owned(), "Removed".to_owned()),
        ]
    );
    assert_eq!(registry.entry_count(), 0); // o registro local foi limpo
}

#[test]
fn retorno_como_device_cancela_a_removal() {
    let (registry, sink) = registry_with_sink(Duration::from_millis(300));
    registry.add("AAAABBBB1234", 48_650);
    let observer = LifecycleObserver(Arc::clone(&registry));
    observer.on_devices(&[]); // sumiu
    observer.on_devices(&[device("AAAABBBB1234", DeviceState::Device)]); // voltou
    std::thread::sleep(Duration::from_millis(500)); // prazo estourado
    assert_eq!(
        sink.events(),
        vec![
            ("1234".to_owned(), "Registered".to_owned()),
            ("1234".to_owned(), "Reconnecting".to_owned()),
            ("1234".to_owned(), "Registered".to_owned()),
        ]
    );
    assert_eq!(registry.entry_count(), 1); // entrada segue registrada
}

#[test]
fn marca_nova_invalida_timer_velho() {
    let (registry, sink) = registry_with_sink(Duration::from_millis(200));
    registry.add("AAAABBBB1234", 48_650);
    let observer = LifecycleObserver(Arc::clone(&registry));
    observer.on_devices(&[]); // marca g0
    observer.on_devices(&[device("AAAABBBB1234", DeviceState::Device)]);
    observer.on_devices(&[]); // marca g1 (timer antigo é velho)
    std::thread::sleep(Duration::from_millis(450));
    let events = sink.events();
    assert_eq!(
        events
            .iter()
            .filter(|(_, state)| state == "Removed")
            .count(),
        1, // só o timer da geração atual remove
        "{events:?}"
    );
}

#[test]
fn session_ended_so_limpa_a_sessao_atual() {
    let registry = ReverseRegistry::new();
    registry.add("SERIAL1", 48_650);
    registry.note_session_started("sess-1");
    assert!(registry.session_ended("sess-2").is_none()); // outra sessão: nada
    let ended = registry.session_ended("sess-1").expect("sessão atual");
    assert_eq!(ended.len(), 1);
    assert_eq!(ended[0].serial, "SERIAL1");
    assert_eq!(ended[0].port, 48_650);
    // Substituída: o `SessionEnded` velho não pode limpar a sessão nova.
    registry.note_session_started("sess-2");
    assert!(registry.session_ended("sess-1").is_none());
    assert!(registry.session_ended("sess-2").is_some());
}

#[test]
fn guard_de_geracao_pula_reverse_de_conexao_nova() {
    // Cartão F5-T05 passo 3: a limpeza de SessionEnded não pode derrubar o
    // reverse de uma conexão mais nova (lógica pura; o adb é do teste real).
    let registry = ReverseRegistry::new();
    registry.add("SERIAL1", 48_650); // gen 0
    registry.note_session_started("sess-1");
    let target = registry.session_ended("sess-1").expect("alvo")[0].clone();
    assert_eq!(target.reverse_gen, 0);
    {
        let inner = registry.inner.lock().unwrap();
        // Mesma geração: alvo atual, seria removido.
        assert!(!super::target_is_stale(&inner, &target));
    }
    // Conexão mais nova substitui a entrada (gen 1): o alvo velho é pulado.
    registry.add("SERIAL1", 48_650);
    {
        let inner = registry.inner.lock().unwrap();
        assert!(super::target_is_stale(&inner, &target));
    }
    // Entrada removida (troca de aparelho/exit já tratou o reverse): pulado.
    registry.remove("SERIAL1");
    {
        let inner = registry.inner.lock().unwrap();
        assert!(super::target_is_stale(&inner, &target));
    }
}

#[test]
fn remove_targets_argv_e_contagem_de_falhas() {
    let runner = ArgRunner::new(vec![StepResult::Ok]);
    let targets = vec![
        ("SERIAL1".to_owned(), 48_650u16),
        ("SERIAL2".to_owned(), 48_651),
    ];
    assert_eq!(
        remove_targets_with(&runner, &targets, Duration::from_secs(5)),
        0
    );
    let calls = runner.calls.lock().unwrap();
    assert_eq!(calls.len(), 2);
    assert_eq!(
        calls[0],
        vec![
            OsString::from("-s"),
            OsString::from("SERIAL1"),
            OsString::from("reverse"),
            OsString::from("--remove"),
            OsString::from("tcp:48650"),
        ]
    );
    assert_eq!(
        calls[1],
        vec![
            OsString::from("-s"),
            OsString::from("SERIAL2"),
            OsString::from("reverse"),
            OsString::from("--remove"),
            OsString::from("tcp:48651"),
        ]
    );
    let failing = ArgRunner::new(vec![
        StepResult::Failed { output: "x".into() },
        StepResult::Failed { output: "x".into() },
    ]);
    assert_eq!(
        remove_targets_with(&failing, &targets, Duration::from_secs(5)),
        2 // falha registrada sem travar
    );
}

#[test]
fn eventos_nunca_levam_serial_completo() {
    let (registry, sink) = registry_with_sink(Duration::from_millis(100));
    registry.add("RXCT800A2HR", 48_650); // serial de amostra real
    let observer = LifecycleObserver(Arc::clone(&registry));
    observer.on_devices(&[]);
    std::thread::sleep(Duration::from_millis(300));
    let events = sink.events();
    assert!(!events.is_empty());
    for (short, _) in &events {
        assert_eq!(short, "A2HR"); // só os últimos 4
        assert!(!short.contains("RXCT"));
    }
}
