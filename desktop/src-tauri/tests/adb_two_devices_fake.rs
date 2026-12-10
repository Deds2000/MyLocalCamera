//! IT-5.03 (mock): dois aparelhos com `fake-adb` — cada um com seu `reverse`,
//! só o selecionado conecta e a troca limpa o anterior (cartão F5-T05 passo 3).
//!
//! Requer `cargo build -p fake-adb` antes (binário do workspace). Mock de
//! lógica: não prova comportamento no aparelho (isso é AT-5.03/FT-5.02/LT-5.01).

use std::collections::HashMap;
use std::path::PathBuf;

use desktop_lib::adb::connect::{
    AdbRunner, ConnectPlan, RealAdbRunner, STEP_TIMEOUT, StepResult, run_connect_steps,
};
use desktop_lib::adb::lifecycle::ReverseRegistry;

fn fake_adb_path() -> Option<PathBuf> {
    let mut path = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    path.push("../../target/debug");
    path.push(format!("fake-adb{}", std::env::consts::EXE_SUFFIX));
    path.canonicalize().ok()
}

/// Copia o cenário para um diretório temporário único (o contador de chamadas
/// do fake-adb escreve `<roteiro>.state` ao lado do roteiro).
fn temp_scenario(name: &str) -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().expect("tempdir fake-adb");
    let source = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join(format!("../../tools/fake-adb/scenarios/{name}.json"));
    let target = dir.path().join(format!("{name}.json"));
    std::fs::copy(source, &target).expect("copia do cenário");
    (dir, target)
}

#[test]
fn it_5_03_troca_de_aparelho_limpa_o_anterior() {
    let Some(adb) = fake_adb_path() else {
        panic!(
            "IT-5.03 requer `cargo build -p fake-adb` antes (binário não encontrado em target/debug)"
        );
    };
    let (_scenario_dir, script) = temp_scenario("two_devices_connect");
    let work = tempfile::tempdir().expect("tempdir trabalho");
    let log_path = work.path().join("fake-adb.log");
    let mut env = HashMap::new();
    env.insert(
        "FAKE_ADB_SCRIPT".to_owned(),
        script.to_string_lossy().into_owned(),
    );
    env.insert(
        "FAKE_ADB_LOG".to_owned(),
        log_path.to_string_lossy().into_owned(),
    );
    let runner = RealAdbRunner::new(adb, env);
    let registry = ReverseRegistry::new();
    let port = 48_650u16;

    // Conecta o aparelho 1 (fluxo completo: reverse + am start).
    let plan1 = ConnectPlan::new(
        "SERIAL1",
        port,
        "localcamera://connect?v=1&token=T1&hosts=127.0.0.1".to_owned(),
    );
    assert_eq!(run_connect_steps(&runner, &plan1), Ok(()));
    registry.add("SERIAL1", port);

    // Troca para o aparelho 2: desconecta o 1 antes (remove o reverse de A).
    for (other, other_port) in registry.take_others("SERIAL2") {
        let cleanup = ConnectPlan::new(other, other_port, String::new());
        assert!(
            matches!(
                runner.run(&cleanup.reverse_remove_args(), STEP_TIMEOUT),
                StepResult::Ok
            ),
            "reverse --remove do aparelho anterior"
        );
    }
    let plan2 = ConnectPlan::new(
        "SERIAL2",
        port,
        "localcamera://connect?v=1&token=T2&hosts=127.0.0.1".to_owned(),
    );
    assert_eq!(run_connect_steps(&runner, &plan2), Ok(()));
    registry.add("SERIAL2", port);

    // Só o selecionado fica registrado (o servidor aceita um celular por vez).
    assert_eq!(registry.take_all(), vec![("SERIAL2".to_owned(), port)]);

    // Ordem exata das chamadas: cada aparelho com seu reverse; a troca
    // remove o reverse do anterior antes de conectar o novo.
    let calls: Vec<Vec<String>> = std::fs::read_to_string(&log_path)
        .expect("log do fake-adb")
        .lines()
        .map(|line| serde_json::from_str(line).expect("argv json"))
        .collect();
    assert_eq!(calls.len(), 5, "5 chamadas adb: {calls:?}");
    let heads: Vec<Vec<String>> = calls
        .iter()
        .map(|call| call.iter().take(3).cloned().collect())
        .collect();
    assert_eq!(
        heads,
        vec![
            vec!["-s", "SERIAL1", "reverse"],
            vec!["-s", "SERIAL1", "shell"],
            vec!["-s", "SERIAL1", "reverse"],
            vec!["-s", "SERIAL2", "reverse"],
            vec!["-s", "SERIAL2", "shell"],
        ],
        "cada um com seu reverse; troca limpa o anterior"
    );
    assert_eq!(
        calls[2],
        vec![
            "-s", "SERIAL1", "reverse", "--remove", "tcp:48650",
        ],
        "removal do reverse do aparelho anterior"
    );
}