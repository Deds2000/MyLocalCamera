//! F5-T03 — fluxo "Conectar" por USB (reverse + deep link).
//!
//! Ao clicar "Conectar" num aparelho `device` (comando `adb_connect`):
//! 1. abrir a janela de aprovação USB de 15 s (`ServerHandle::open_usb_window`,
//!    no comando — precisa do `ServerHandle` mutável);
//! 2. `adb -s <serial> reverse tcp:<porta> tcp:<porta>`;
//! 3. `adb -s <serial> shell am start -a android.intent.action.VIEW -d '<URI>'
//!    com.localcamera.app` (decisão do usuário 2026-12-09: app sempre
//!    instalado, sem checagem `pm list packages`).
//!
//! Falha em qualquer passo derruba o fluxo e devolve um **código**
//! ([`ConnectError`]); falha depois do `reverse` remove o reverse criado.
//! Nada passa por shell local (`Command::args`, sem `cmd /c`); a URI vai como
//! **um** argumento já envolto em aspas simples para o `sh` do aparelho.
//!
//! **Privacidade:** o serial completo e a URI (que carrega o token de
//! pareamento) nunca vão para log/evento — só `serial_short` e códigos.

use std::collections::HashMap;
use std::ffi::OsString;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde::Serialize;

/// Pacote lançado pelo deep link (app de uso pessoal, sempre instalado).
pub const CONNECT_PACKAGE: &str = "com.localcamera.app";

/// Prazo de cada passo adb (cartão F5-T03: reverse 5 s, am start 5 s).
pub const STEP_TIMEOUT: Duration = Duration::from_secs(5);

/// Janela para o primeiro `HELLO` depois do `am start` (cartão F5-T05,
/// FT-5.09): `am start` ok sem nenhum `HELLO` = tela bloqueada/suspensa.
pub const HELLO_TIMEOUT: Duration = Duration::from_secs(15);

/// Comprimento máximo de um serial ADB válido.
const MAX_SERIAL_LEN: usize = 255;

/// Códigos de erro do fluxo Conectar (serializados em snake_case para a UI).
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ConnectError {
    /// Janela de aprovação USB não pôde ser aberta (servidor indisponível).
    UsbWindowFailed,
    /// `adb reverse` falhou (porta não ocupada).
    ReverseFailed,
    /// `adb reverse` falhou: porta já em uso no aparelho.
    ReversePortBusy,
    /// `am start` falhou (o app não abriu a URI).
    AmStartFailed,
    /// Um passo excedeu [`STEP_TIMEOUT`].
    AdbTimeout,
    /// O `serial_short_id` não resolveu para um único aparelho `device`.
    DeviceNotFound,
    /// Serial/identificador fora do charset de seriais ADB (ST-5.06).
    InvalidSerial,
    /// `am start` voltou ok mas nenhum `HELLO` chegou na janela de 15 s
    /// (FT-5.09): a tela do celular pode estar bloqueada ou suspensa.
    DeviceLockedOrAsleep,
    /// O app do celular chegou ao PC, mas o PC recusou o `HELLO` (pareamento
    /// revogado/desconhecido): é preciso parear de novo (QR Code ou código).
    DeviceNotPaired,
}

/// Charset de seriais ADB: alfanumérico, `.`, `:`, `-`, `_` (ST-5.06).
pub fn valid_serial(serial: &str) -> bool {
    !serial.is_empty()
        && serial.len() <= MAX_SERIAL_LEN
        && serial
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | ':' | '-' | '_'))
}

/// Envolta `value` como **um** argumento do `sh` do aparelho: aspas simples,
/// com `'` internas escapadas como `'\''`. `adb shell` junta os argumentos numa
/// linha e passa ao `sh -c`, então a URI (com `&`, `?`, `=`) precisa chegar
/// como um único argumento quoted. Nada aqui roda em shell local.
pub fn quote_for_sh(value: &str) -> String {
    let mut out = String::with_capacity(value.len() + 2);
    out.push('\'');
    for ch in value.chars() {
        if ch == '\'' {
            out.push_str(r"'\''");
        } else {
            out.push(ch);
        }
    }
    out.push('\'');
    out
}

/// Plano puro do fluxo: argv de cada passo, testável sem processo.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConnectPlan {
    pub serial: String,
    pub port: u16,
    pub uri: String,
}

impl ConnectPlan {
    #[must_use]
    pub fn new(serial: impl Into<String>, port: u16, uri: impl Into<String>) -> Self {
        Self {
            serial: serial.into(),
            port,
            uri: uri.into(),
        }
    }

    /// `adb -s <serial> reverse tcp:<porta> tcp:<porta>` (aparelho → PC).
    #[must_use]
    pub fn reverse_args(&self) -> Vec<OsString> {
        let target = format!("tcp:{}", self.port);
        vec![
            "-s".into(),
            self.serial.clone().into(),
            "reverse".into(),
            target.clone().into(),
            target.into(),
        ]
    }

    /// `adb -s <serial> shell am start -a android.intent.action.VIEW -d
    /// '<URI>' <pacote>` — a URI é um único argumento quoted para o `sh`
    /// remoto; o resto são argumentos locais (sem `cmd /c`).
    #[must_use]
    pub fn am_start_args(&self) -> Vec<OsString> {
        vec![
            "-s".into(),
            self.serial.clone().into(),
            "shell".into(),
            "am".into(),
            "start".into(),
            "-a".into(),
            "android.intent.action.VIEW".into(),
            "-d".into(),
            quote_for_sh(&self.uri).into(),
            CONNECT_PACKAGE.into(),
        ]
    }

    /// `adb -s <serial> reverse --remove tcp:<porta>` (limpeza pós-falha).
    #[must_use]
    pub fn reverse_remove_args(&self) -> Vec<OsString> {
        vec![
            "-s".into(),
            self.serial.clone().into(),
            "reverse".into(),
            "--remove".into(),
            format!("tcp:{}", self.port).into(),
        ]
    }
}

/// Resultado de um passo adb.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum StepResult {
    Ok,
    TimedOut,
    /// Saiu com falha; `output` é stdout+stderr (diagnóstico do código).
    Failed {
        output: String,
    },
    /// Nem foi possível iniciar o processo (adb sumiu).
    SpawnError,
}

fn is_port_busy(output: &str) -> bool {
    let lower = output.to_ascii_lowercase();
    lower.contains("address already in use") || lower.contains("cannot bind listener")
}

/// Executa os passos adb do fluxo (bloqueante). Injetável: UT-5.04 usa mock.
pub trait AdbRunner: Send {
    fn run(&self, args: &[OsString], timeout: Duration) -> StepResult;
}

/// Runner real: `adb <args>` com `CREATE_NO_WINDOW`, stderr/stdout capturados.
pub struct RealAdbRunner {
    adb: PathBuf,
    env: HashMap<String, String>,
}

impl RealAdbRunner {
    pub fn new(adb: impl Into<PathBuf>, env: HashMap<String, String>) -> Self {
        Self {
            adb: adb.into(),
            env,
        }
    }
}

impl AdbRunner for RealAdbRunner {
    fn run(&self, args: &[OsString], timeout: Duration) -> StepResult {
        let mut command = Command::new(&self.adb);
        command
            .args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            // GUI: nunca piscar um console de adb.
            command.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
        }
        for (key, value) in &self.env {
            command.env(key, value);
        }
        let mut child = match command.spawn() {
            Ok(child) => child,
            Err(_) => return StepResult::SpawnError,
        };
        let deadline = Instant::now() + timeout;
        loop {
            match child.try_wait() {
                Ok(Some(status)) => {
                    use std::io::Read as _;
                    let mut output = String::new();
                    if let Some(mut pipe) = child.stdout.take() {
                        let _ = pipe.read_to_string(&mut output);
                    }
                    if let Some(mut pipe) = child.stderr.take() {
                        let _ = pipe.read_to_string(&mut output);
                    }
                    if status.success() && !output.contains("Error:") {
                        return StepResult::Ok;
                    }
                    return StepResult::Failed { output };
                }
                Ok(None) if Instant::now() < deadline => thread::sleep(Duration::from_millis(50)),
                _ => {
                    let _ = child.kill();
                    let _ = child.wait();
                    return StepResult::TimedOut;
                }
            }
        }
    }
}

/// Passos 2 e 3 do fluxo (o passo 1 — janela USB — é do comando, que precisa
/// do `ServerHandle`). Em falha depois do `reverse`, remove o reverse criado
/// (melhor esforço; o reverse de uma falha de `reverse` não foi criado).
pub fn run_connect_steps(runner: &impl AdbRunner, plan: &ConnectPlan) -> Result<(), ConnectError> {
    match runner.run(&plan.reverse_args(), STEP_TIMEOUT) {
        StepResult::Ok => {}
        StepResult::TimedOut => return Err(ConnectError::AdbTimeout),
        StepResult::SpawnError => return Err(ConnectError::ReverseFailed),
        StepResult::Failed { output } => {
            return Err(if is_port_busy(&output) {
                ConnectError::ReversePortBusy
            } else {
                ConnectError::ReverseFailed
            });
        }
    }
    match runner.run(&plan.am_start_args(), STEP_TIMEOUT) {
        StepResult::Ok => Ok(()),
        StepResult::TimedOut => {
            remove_reverse(runner, plan);
            Err(ConnectError::AdbTimeout)
        }
        StepResult::SpawnError | StepResult::Failed { .. } => {
            remove_reverse(runner, plan);
            Err(ConnectError::AmStartFailed)
        }
    }
}

fn remove_reverse(runner: &impl AdbRunner, plan: &ConnectPlan) {
    let _ = runner.run(&plan.reverse_remove_args(), STEP_TIMEOUT);
}

#[cfg(test)]
#[path = "connect_tests.rs"]
mod tests;
