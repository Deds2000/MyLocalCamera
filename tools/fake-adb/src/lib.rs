//! Núcleo do `fake-adb`: lê um roteiro JSON e devolve saídas/erros determinísticos.
//!
//! Ambiente: `FAKE_ADB_SCRIPT` (obrigatório, caminho do roteiro), `FAKE_ADB_LOG` (opcional, um JSON
//! por linha com os argumentos de cada chamada) e o estado de contagem em `<roteiro>.state`.
//! Roteiro: `{"rules":[{"args":["devices","-l"],"responses":[{"stdout":"...","exit":0}]}]}`.
//! Uma regra casa quando `args` é prefixo do argv; vence a primeira. Cada chamada que casa avança
//! para a resposta seguinte da regra (a última se repete). Resposta: `stdout`, `stderr`, `exit`,
//! `delay_ms`, `hang` (dorme até ser morto) e `echo_args` (imprime o argv, um por linha).
//! Sem regra: `error: unknown command` e saída 1. Roteiro ausente/ inválido: saída 2.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::io::Write;
use std::path::{Path, PathBuf};

#[derive(Debug, Default, Deserialize, Clone)]
pub struct Response {
    #[serde(default)]
    pub stdout: String,
    #[serde(default)]
    pub stderr: String,
    #[serde(default)]
    pub exit: i32,
    #[serde(default)]
    pub delay_ms: u64,
    #[serde(default)]
    pub hang: bool,
    #[serde(default)]
    pub echo_args: bool,
}

#[derive(Debug, Deserialize)]
pub struct Rule {
    pub args: Vec<String>,
    pub responses: Vec<Response>,
}

#[derive(Debug, Deserialize)]
pub struct Script {
    pub rules: Vec<Rule>,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct State {
    calls: BTreeMap<usize, usize>,
}

/// Índice da primeira regra cujo `args` é prefixo de `argv`.
pub fn match_rule(script: &Script, argv: &[String]) -> Option<usize> {
    script
        .rules
        .iter()
        .position(|r| argv.len() >= r.args.len() && argv[..r.args.len()] == r.args[..])
}

fn state_path(script: &Path) -> PathBuf {
    let mut s = script.as_os_str().to_owned();
    s.push(".state");
    PathBuf::from(s)
}

fn next_call(script: &Path, rule: usize) -> usize {
    let path = state_path(script);
    let mut st: State = std::fs::read_to_string(&path)
        .ok()
        .and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or_default();
    let n = st.calls.entry(rule).or_insert(0);
    let current = *n;
    *n += 1;
    let _ = std::fs::write(&path, serde_json::to_string(&st).unwrap_or_default());
    current
}

fn log_call(argv: &[String]) {
    if let Ok(p) = std::env::var("FAKE_ADB_LOG") {
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(p)
        {
            let _ = writeln!(f, "{}", serde_json::to_string(argv).unwrap_or_default());
        }
    }
}

/// Executa uma chamada do fake-adb e devolve o código de saída.
pub fn run(argv: &[String]) -> i32 {
    log_call(argv);
    let Ok(path) = std::env::var("FAKE_ADB_SCRIPT") else {
        eprintln!("fake-adb: FAKE_ADB_SCRIPT não definido");
        return 2;
    };
    let script: Script = match std::fs::read_to_string(&path)
        .map_err(|e| e.to_string())
        .and_then(|t| serde_json::from_str(&t).map_err(|e| e.to_string()))
    {
        Ok(s) => s,
        Err(e) => {
            eprintln!("fake-adb: roteiro inválido: {e}");
            return 2;
        }
    };
    let Some(idx) = match_rule(&script, argv) else {
        eprintln!("error: unknown command");
        return 1;
    };
    let rule = &script.rules[idx];
    if rule.responses.is_empty() {
        return 0;
    }
    let call = next_call(Path::new(&path), idx);
    let resp = &rule.responses[call.min(rule.responses.len() - 1)];
    if resp.delay_ms > 0 {
        std::thread::sleep(std::time::Duration::from_millis(resp.delay_ms));
    }
    if resp.hang {
        loop {
            std::thread::sleep(std::time::Duration::from_secs(3600));
        }
    }
    let mut out = std::io::stdout().lock();
    if resp.echo_args {
        for a in argv {
            let _ = writeln!(out, "{a}");
        }
    }
    let _ = out.write_all(resp.stdout.as_bytes());
    let _ = out.flush();
    let _ = std::io::stderr().write_all(resp.stderr.as_bytes());
    resp.exit
}
