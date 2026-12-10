//! UT-5.03 (plano puro: argv exato, URI chega inteira como um argumento),
//! UT-5.04 (falha em cada passo → código certo + reverse limpo) e ST-5.06
//! (charset de serial; injeção não vira argv extra). Testes de lógica: o
//! fluxo no aparelho real é AT-5.01/AT-5.04 (harness), e a chegada literal da
//! URI ao fake-adb é IT-5.01 (`tests/adb_connect_fake.rs`).

use std::collections::VecDeque;
use std::ffi::OsString;
use std::sync::Mutex;
use std::time::Duration;

use super::{
    AdbRunner, CONNECT_PACKAGE, ConnectError, ConnectPlan, StepResult, quote_for_sh,
    run_connect_steps, valid_serial,
};

/// Runner de teste: resultados roteirizados por chamada + registro de argv.
struct MockRunner {
    results: Mutex<VecDeque<StepResult>>,
    calls: Mutex<Vec<Vec<OsString>>>,
}

impl MockRunner {
    fn new(results: Vec<StepResult>) -> Self {
        Self {
            results: Mutex::new(results.into()),
            calls: Mutex::new(Vec::new()),
        }
    }

    fn call_count(&self) -> usize {
        self.calls.lock().unwrap_or_else(|p| p.into_inner()).len()
    }

    fn args_of(&self, index: usize) -> Vec<String> {
        self.calls
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .get(index)
            .map(|args| {
                args.iter()
                    .map(|arg| arg.to_string_lossy().into_owned())
                    .collect()
            })
            .unwrap_or_default()
    }
}

impl AdbRunner for MockRunner {
    fn run(&self, args: &[OsString], _timeout: Duration) -> StepResult {
        self.calls
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .push(args.to_vec());
        self.results
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .pop_front()
            .unwrap_or(StepResult::Ok)
    }
}

fn plan() -> ConnectPlan {
    ConnectPlan::new(
        "SERIAL1",
        48_650,
        "localcamera://connect?v=1&hosts=127.0.0.1&port=48650&token=TOK&pc=PC1&name=Meu%20PC",
    )
}

fn strs(values: &[&str]) -> Vec<String> {
    values.iter().map(|v| (*v).to_owned()).collect()
}

// --- UT-5.03: plano puro produz o argv exato de cada passo -----------------

#[test]
fn ut_5_03_plano_produce_argv_exato() {
    let plan = plan();
    assert_eq!(
        plan.reverse_args(),
        strs(&["-s", "SERIAL1", "reverse", "tcp:48650", "tcp:48650"])
            .into_iter()
            .map(OsString::from)
            .collect::<Vec<OsString>>()
    );
    assert_eq!(
        plan.am_start_args(),
        strs(&[
            "-s",
            "SERIAL1",
            "shell",
            "am",
            "start",
            "-a",
            "android.intent.action.VIEW",
            "-d",
            "'localcamera://connect?v=1&hosts=127.0.0.1&port=48650&token=TOK&pc=PC1&name=Meu%20PC'",
            CONNECT_PACKAGE,
        ])
        .into_iter()
        .map(OsString::from)
        .collect::<Vec<OsString>>()
    );
    assert_eq!(
        plan.reverse_remove_args(),
        strs(&["-s", "SERIAL1", "reverse", "--remove", "tcp:48650"])
            .into_iter()
            .map(OsString::from)
            .collect::<Vec<OsString>>()
    );
}

#[test]
fn ut_5_03_uri_especial_chega_como_um_argumento_quoted() {
    // URI como a produção a monta: name com `&`, espaço, acento e `'` já
    // percent-encodeados (pairing_uri). O plano não pode dividir a URI em
    // vários argumentos nem deixar `&`/`;` cru em nenhum argv.
    let uri = "localcamera://connect?v=1&hosts=127.0.0.1&port=48650&token=TOK&pc=PC1&name=My%20PC%20%26%20c%C3%A2mera%20%27x%27";
    let plan = ConnectPlan::new("SERIAL1", 48_650, uri);
    let args = plan.am_start_args();
    assert_eq!(args.len(), 10, "argv exato, sem fragmentos extras");
    let uri_arg = args[8].to_string_lossy().into_owned();
    assert!(uri_arg.starts_with('\'') && uri_arg.ends_with('\''));
    assert_eq!(&uri_arg[1..uri_arg.len() - 1], uri, "URI literal inteira");
    for arg in &args {
        let text = arg.to_string_lossy().into_owned();
        assert!(
            !text.chars().any(|c| c.is_whitespace()),
            "nenhum argumento com espaço (fragmentaria no sh): {text}"
        );
    }
}

#[test]
fn ut_5_03_quote_for_sh_escapa_aspas_internas() {
    assert_eq!(quote_for_sh("a'b"), "'a'\\''b'");
    assert_eq!(quote_for_sh("simples"), "'simples'");
    // O resultado é um único token para o sh remoto: aspas balanceadas.
    let quoted = quote_for_sh("x'y'z");
    assert_eq!(quoted.matches('\'').count() % 2, 0);
}

// --- UT-5.04: falha em cada passo → para no passo certo, código certo ------

#[test]
fn ut_5_04_caminho_feliz_ordem_reverse_entao_am_start() {
    let runner = MockRunner::new(vec![StepResult::Ok, StepResult::Ok]);
    assert_eq!(run_connect_steps(&runner, &plan()), Ok(()));
    assert_eq!(runner.call_count(), 2);
    assert_eq!(
        runner.args_of(0),
        strs(&["-s", "SERIAL1", "reverse", "tcp:48650", "tcp:48650"])
    );
    assert_eq!(runner.args_of(1)[2], "shell");
}

#[test]
fn ut_5_04_reverse_ocupado_para_sem_am_start() {
    let runner = MockRunner::new(vec![StepResult::Failed {
        output: "adb: error: cannot bind listener: Address already in use\n".to_owned(),
    }]);
    assert_eq!(
        run_connect_steps(&runner, &plan()),
        Err(ConnectError::ReversePortBusy)
    );
    assert_eq!(runner.call_count(), 1, "não chega ao am start");
}

#[test]
fn ut_5_04_reverse_falho_generico() {
    let runner = MockRunner::new(vec![StepResult::Failed {
        output: "adb: error: device not found\n".to_owned(),
    }]);
    assert_eq!(
        run_connect_steps(&runner, &plan()),
        Err(ConnectError::ReverseFailed)
    );
    assert_eq!(runner.call_count(), 1);
}

#[test]
fn ut_5_04_reverse_timeout() {
    let runner = MockRunner::new(vec![StepResult::TimedOut]);
    assert_eq!(
        run_connect_steps(&runner, &plan()),
        Err(ConnectError::AdbTimeout)
    );
    assert_eq!(runner.call_count(), 1);
}

#[test]
fn ut_5_04_am_start_falho_remove_o_reverse() {
    let runner = MockRunner::new(vec![
        StepResult::Ok,
        StepResult::Failed {
            output: "Error: Activity class {com.localcamera.app/.MainActivity} does not exist\n"
                .to_owned(),
        },
    ]);
    assert_eq!(
        run_connect_steps(&runner, &plan()),
        Err(ConnectError::AmStartFailed)
    );
    assert_eq!(
        runner.call_count(),
        3,
        "reverse, am start e reverse --remove"
    );
    assert_eq!(
        runner.args_of(2),
        strs(&["-s", "SERIAL1", "reverse", "--remove", "tcp:48650"])
    );
}

#[test]
fn ut_5_04_am_start_timeout_remove_o_reverse() {
    let runner = MockRunner::new(vec![StepResult::Ok, StepResult::TimedOut]);
    assert_eq!(
        run_connect_steps(&runner, &plan()),
        Err(ConnectError::AdbTimeout)
    );
    assert_eq!(runner.call_count(), 3);
    assert_eq!(runner.args_of(2)[3], "--remove");
}

#[test]
fn ut_5_04_spawn_error_vira_reverse_failed() {
    let runner = MockRunner::new(vec![StepResult::SpawnError]);
    assert_eq!(
        run_connect_steps(&runner, &plan()),
        Err(ConnectError::ReverseFailed)
    );
    assert_eq!(runner.call_count(), 1);
}

// --- ST-5.06: charset de serial e injeção ----------------------------------

#[test]
fn st_5_06_charset_de_serials_adb() {
    for ok in [
        "SERIAL1",
        "emu-5554",
        "192.168.1.5:5555",
        "a_b.c:d",
        "ABC123",
    ] {
        assert!(valid_serial(ok), "deveria aceitar {ok}");
    }
    for bad in [
        "",               // vazio
        "a b",            // espaço
        "a;b",            // separador de comandos
        "a\"b",           // aspa dupla
        "a'b",            // aspa simples
        "$(id)",          // substituição
        "a`b",            // crase
        "a|b",            // pipe
        "a\nb",           // quebra de linha
        "ação",           // não-ASCII
        &"x".repeat(256), // longo demais
    ] {
        assert!(!valid_serial(bad), "deveria rejeitar {bad:?}");
    }
}

#[test]
fn st_5_06_injecao_nao_vira_argv_extra() {
    // Mesmo que uma URI maliciosa tente sair do argumento quoted, o plano a
    // mantém como um único argv; o charset de serial barra injeção via serial.
    let evil = "localcamera://connect?v=1&hosts=127.0.0.1&name=x';$(id);`id`;'y";
    let plan = ConnectPlan::new("SERIAL1", 48_650, evil);
    let args = plan.am_start_args();
    assert_eq!(args.len(), 10);
    // O argv do -d é exatamente a URI quoted (o sh remoto vê um token só).
    assert_eq!(args[8], OsString::from(quote_for_sh(evil)));
    // Serial inválido nunca chega ao plano: a camada de comando valida antes.
    assert!(!valid_serial("SERIAL1;rm"));
}
