//! `DeviceTracker` (F5-T02): lista viva de aparelhos via `adb track-devices -l`
//! com fallback de polling (`adb devices -l` a cada 2 s).
//!
//! - Cada bloco de `track-devices` vira snapshot e emite `adb-devices` só em
//!   mudança (diff). Leitura: 4 dígitos hex + N bytes + terminador `\r`/`\n`
//!   opcional (ver doc de `devices/mod.rs` para as duas contagens do prefixo).
//! - EOF/erro após produzir bloco = o servidor ADB pode ter morrido: pausa
//!   curta + backoff 1-2-4-8 s e relançamento do `track-devices` — o cliente
//!   adb sobe o servidor sozinho se ele estiver de fato fora (mesmo mecanismo
//!   de `start-server`, nunca mata servidor de outra ferramenta).
//! - `track-devices` que sai sem produzir bloco (ex.: fake-adb sem regra) =
//!   modo indisponível → polling a cada 2 s, com nova tentativa de
//!   `track-devices` a cada 30 s (falha transitória não degrava para sempre).
//! - Thread dedicada; `stop()` mata apenas o filho deste módulo e espera a
//!   thread terminar (prazo limitado).

use std::collections::{HashMap, VecDeque};
use std::io::Read;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use super::{AdbDevice, DeviceSink, DeviceState, DeviceView, parse_devices_l, parse_track_block};

/// Intervalo do polling de reserva (cartão: "a cada 2 s").
pub const POLL_INTERVAL: Duration = Duration::from_secs(2);
/// Prazo de uma chamada curta de `adb` (sondagens e polling). Cobre a subida
/// do servidor após ele morrer por fora (~5 s medidos nesta máquina).
const QUICK_TIMEOUT: Duration = Duration::from_secs(6);
/// De quanto em quanto tempo o polling tenta `track-devices` de novo.
const TRACK_RETRY: Duration = Duration::from_secs(30);

/// Estado do tracker para a UI (cartão F5-T02 passo 4: EOF do `track-devices`
/// vira "servidor reiniciando"). Serializável como código (`snake_case`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum TrackerStatus {
    /// Parado (sem adb ou app encerrando).
    Stopped,
    /// Thread iniciada; ainda sem primeiro bloco (não é `tracking` de verdade:
    /// evita "recuperação" falsa com snapshot velho).
    Starting,
    /// `track-devices` ativo, recebendo blocos.
    Tracking,
    /// `track-devices` indisponível: polling `devices -l` a cada 2 s.
    Polling,
    /// Servidor ADB pode ter morrido: backoff + relançamento.
    RestartingServer,
}

/// Item do histórico de diagnósticos (código curto + ms desde a criação do
/// tracker). Sem serial nem texto do adb.
#[derive(Clone, Debug, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryItem {
    pub at_ms: u64,
    pub code: String,
}

/// Resultado de [`TrackerState::resolve_connectable`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SerialMatch {
    /// Único aparelho `device` com esses 4 dígitos: serial completo.
    Found(String),
    /// Nenhum aparelho `device` com esses dígitos.
    NotFound,
    /// Mais de um aparelho `device` com os mesmos dígitos.
    Ambiguous,
}

/// Resposta do comando `adb_devices`: estado + snapshot atual.
/// `restartCount`/`lastOutcome`/`history` são diagnósticos (harness/FT).
#[derive(Clone, Debug, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DevicesSnapshot {
    pub status: TrackerStatus,
    pub restart_count: u32,
    pub last_outcome: String,
    pub history: Vec<HistoryItem>,
    pub devices: Vec<DeviceView>,
}

pub struct TrackerState {
    inner: Arc<Inner>,
}

struct Inner {
    sink: Arc<dyn DeviceSink>,
    snapshot: Mutex<Vec<AdbDevice>>,
    /// Filho atual (track-devices); `stop()` mata só este.
    child: Mutex<Option<Child>>,
    stop: AtomicBool,
    thread: Mutex<Option<JoinHandle<()>>>,
    /// Estado atual (índice de `TrackerStatus`); a UI/harness lê via comando.
    status: AtomicU8,
    /// Quantas vezes o servidor foi relançado após EOF (diagnóstico FT).
    restart_count: AtomicU32,
    /// Geração da thread atual: `start()` incrementa; threads antigas (ainda
    /// desenrolando após um `stop()`/re-start) veem a geração mudar e saem sem
    /// tocar em `child`/status — duas threads nunca brigam pelo mesmo filho.
    generation: AtomicU64,
    /// Caminho do adb da thread atual (evita restart inútil quando o frontend
    /// reenvia o mesmo caminho na inicialização).
    current_path: Mutex<Option<std::path::PathBuf>>,
    /// Histórico de transições (diagnóstico FT): carimba tempo em cada
    /// mudança de status/desfecho/relançamento; capacidade limitada.
    history: Mutex<VecDeque<HistoryItem>>,
    epoch: std::sync::OnceLock<Instant>,
    /// Código curto do último desfecho do stream (diagnóstico FT).
    last_outcome: Mutex<String>,
    /// Ambiente extra dos filhos (injeção de `FAKE_ADB_SCRIPT` nos testes).
    env: HashMap<String, String>,
    /// Observador do snapshot (F5-T05 lifecycle); `None` até ser ligado.
    observer: Mutex<Option<Arc<dyn crate::adb::devices::DeviceObserver>>>,
}

impl Inner {
    fn set_status(&self, status: TrackerStatus) {
        let code = match status {
            TrackerStatus::Stopped => 0,
            TrackerStatus::Tracking => 1,
            TrackerStatus::Polling => 2,
            TrackerStatus::RestartingServer => 3,
            TrackerStatus::Starting => 4,
        };
        self.status.store(code, Ordering::Release);
        let name = match status {
            TrackerStatus::Stopped => "stopped",
            TrackerStatus::Tracking => "tracking",
            TrackerStatus::Polling => "polling",
            TrackerStatus::RestartingServer => "restarting_server",
            TrackerStatus::Starting => "starting",
        };
        self.record(&format!("st:{name}"));
    }

    fn status(&self) -> TrackerStatus {
        match self.status.load(Ordering::Acquire) {
            1 => TrackerStatus::Tracking,
            2 => TrackerStatus::Polling,
            3 => TrackerStatus::RestartingServer,
            4 => TrackerStatus::Starting,
            _ => TrackerStatus::Stopped,
        }
    }

    fn bump_restart(&self) {
        self.restart_count.fetch_add(1, Ordering::Relaxed);
        self.record("restart_server");
    }

    fn set_last_outcome(&self, outcome: &str) {
        *self.last_outcome.lock().unwrap_or_else(|p| p.into_inner()) = outcome.to_owned();
        self.record(outcome);
    }

    fn is_current(&self, generation: u64) -> bool {
        self.generation.load(Ordering::Acquire) == generation
    }

    /// Carimba uma transição no histórico (código curto, sem serial/adb).
    fn record(&self, code: &str) {
        let epoch = self.epoch.get_or_init(Instant::now);
        let item = HistoryItem {
            at_ms: epoch.elapsed().as_millis() as u64,
            code: code.to_owned(),
        };
        let mut history = self.history.lock().unwrap_or_else(|p| p.into_inner());
        history.push_back(item);
        if history.len() > 48 {
            history.pop_front();
        }
    }
}

impl TrackerState {
    pub fn new(sink: Arc<dyn DeviceSink>) -> Self {
        Self::with_env(sink, HashMap::new())
    }

    pub fn with_env(sink: Arc<dyn DeviceSink>, env: HashMap<String, String>) -> Self {
        Self {
            inner: Arc::new(Inner {
                sink,
                snapshot: Mutex::new(Vec::new()),
                child: Mutex::new(None),
                stop: AtomicBool::new(false),
                thread: Mutex::new(None),
                status: AtomicU8::new(0),
                restart_count: AtomicU32::new(0),
                generation: AtomicU64::new(0),
                current_path: Mutex::new(None),
                history: Mutex::new(VecDeque::new()),
                epoch: std::sync::OnceLock::new(),
                last_outcome: Mutex::new(String::new()),
                env,
                observer: Mutex::new(None),
            }),
        }
    }

    /// Liga o observador de snapshot (F5-T05): chamado em cada mudança do
    /// snapshot, depois do evento para a UI.
    pub fn set_observer(&self, observer: Arc<dyn crate::adb::devices::DeviceObserver>) {
        *self
            .inner
            .observer
            .lock()
            .unwrap_or_else(|poison| poison.into_inner()) = Some(observer);
    }

    /// Inicia (ou reinicia) o tracker para o caminho de adb dado.
    /// Mesmo adb e thread viva = no-op (o frontend reenvia o caminho salvo na
    /// inicialização; sem isso o boot faria um restart inútil e arriscado).
    pub fn start(&self, adb: impl Into<std::path::PathBuf>) {
        let adb = adb.into();
        {
            let current = self
                .inner
                .current_path
                .lock()
                .unwrap_or_else(|p| p.into_inner());
            let thread = self.inner.thread.lock().unwrap_or_else(|p| p.into_inner());
            let alive = thread.as_ref().is_some_and(|handle| !handle.is_finished());
            if alive && current.as_deref() == Some(adb.as_path()) {
                return;
            }
        }
        self.stop();
        let generation = self.inner.generation.fetch_add(1, Ordering::AcqRel) + 1;
        self.inner.stop.store(false, Ordering::Release);
        *self
            .inner
            .current_path
            .lock()
            .unwrap_or_else(|p| p.into_inner()) = Some(adb.clone());
        self.inner.set_status(TrackerStatus::Starting);
        let inner = Arc::clone(&self.inner);
        let handle = thread::Builder::new()
            .name("adb-tracker".to_owned())
            .spawn(move || run(adb, generation, inner))
            .expect("thread adb-tracker");
        *self.inner.thread.lock().unwrap_or_else(|p| p.into_inner()) = Some(handle);
    }

    /// Snapshot atual para a UI montar o estado inicial (comando `adb_devices`).
    pub fn snapshot(&self) -> Vec<DeviceView> {
        let snapshot = self
            .inner
            .snapshot
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        snapshot.iter().map(DeviceView::from).collect()
    }

    /// Resolve o serial completo a partir dos últimos 4 dígitos, entre os
    /// aparelhos em estado `device` (comando `adb_connect`, F5-T03). A UI
    /// nunca vê o serial completo; ambiguidade é erro, não escolha.
    pub fn resolve_connectable(&self, serial_short: &str) -> SerialMatch {
        let snapshot = self
            .inner
            .snapshot
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        let matches: Vec<&AdbDevice> = snapshot
            .iter()
            .filter(|device| {
                device.serial_short == serial_short && device.state == DeviceState::Device
            })
            .collect();
        match matches.len() {
            0 => SerialMatch::NotFound,
            1 => SerialMatch::Found(matches[0].serial.clone()),
            _ => SerialMatch::Ambiguous,
        }
    }

    /// Estado + snapshot (comando `adb_devices`).
    pub fn snapshot_with_status(&self) -> DevicesSnapshot {
        DevicesSnapshot {
            status: self.inner.status(),
            restart_count: self.inner.restart_count.load(Ordering::Relaxed),
            last_outcome: self
                .inner
                .last_outcome
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .clone(),
            history: self
                .inner
                .history
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .iter()
                .cloned()
                .collect(),
            devices: self.snapshot(),
        }
    }

    /// Encerra: mata apenas o filho iniciado por este módulo e espera a thread.
    pub fn stop(&self) {
        self.inner.set_status(TrackerStatus::Stopped);
        self.inner.stop.store(true, Ordering::Release);
        *self
            .inner
            .current_path
            .lock()
            .unwrap_or_else(|p| p.into_inner()) = None;
        kill_child(&self.inner);
        let handle = self
            .inner
            .thread
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .take();
        if let Some(handle) = handle {
            let deadline = Instant::now() + Duration::from_secs(3);
            while !handle.is_finished() && Instant::now() < deadline {
                thread::sleep(Duration::from_millis(50));
            }
        }
    }
}

fn spawn_adb(adb: &Path, env: &HashMap<String, String>, args: &[&str]) -> std::io::Result<Child> {
    let mut command = Command::new(adb);
    command
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        // GUI: nunca piscar um console de adb.
        command.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    for (key, value) in env {
        command.env(key, value);
    }
    command.spawn()
}

fn kill_child(inner: &Inner) {
    let mut guard = inner.child.lock().unwrap_or_else(|p| p.into_inner());
    if let Some(mut child) = guard.take() {
        let _ = child.kill();
        let _ = child.wait();
    }
}

fn sleep_with_stop(inner: &Inner, total: Duration) {
    let deadline = Instant::now() + total;
    while Instant::now() < deadline && !inner.stop.load(Ordering::Relaxed) {
        thread::sleep(Duration::from_millis(100));
    }
}

fn publish(inner: &Inner, devices: Vec<AdbDevice>) {
    {
        let mut snapshot = inner.snapshot.lock().unwrap_or_else(|p| p.into_inner());
        if *snapshot == devices {
            return; // sem mudança → sem evento (diff do cartão)
        }
        *snapshot = devices.clone();
    }
    let views: Vec<DeviceView> = devices.iter().map(DeviceView::from).collect();
    inner.sink.emit_devices(&views);
    // F5-T05: lifecycle observa a mudança (fora da seção crítica do snapshot).
    if let Some(observer) = inner
        .observer
        .lock()
        .unwrap_or_else(|poison| poison.into_inner())
        .clone()
    {
        observer.on_devices(&devices);
    }
    // Nenhum serial completo em log (privacidade do cartão).
    tracing::debug!(count = views.len(), "adb_devices_updated");
}

/// Chamada curta com prazo: sondagem `adb devices` e polling `devices -l`.
fn run_quick(
    adb: &Path,
    env: &HashMap<String, String>,
    args: &[&str],
    timeout: Duration,
) -> std::io::Result<String> {
    let mut child = spawn_adb(adb, env, args)?;
    let deadline = Instant::now() + timeout;
    loop {
        match child.try_wait() {
            Ok(Some(_)) => {
                let mut output = String::new();
                if let Some(mut stdout) = child.stdout.take() {
                    let _ = stdout.read_to_string(&mut output);
                }
                return Ok(output);
            }
            Ok(None) if Instant::now() < deadline => thread::sleep(Duration::from_millis(50)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(std::io::Error::new(
                    std::io::ErrorKind::TimedOut,
                    "adb quick call timed out",
                ));
            }
        }
    }
}

// `start-server` explícito não é necessário: o cliente adb sobe o servidor
// sozinho quando ele está de fato fora (e é no-op quando está no ar), sem
// nunca tocar no servidor de outra ferramenta. A subida leva ~5 s nesta
// máquina, por isso os prazos de `QUICK_TIMEOUT`/`FIRST_BLOCK_TIMEOUT`.

/// Stream de blocos com reserva de 1 byte (terminador não-terminador vira o
/// primeiro byte do próximo bloco lido).
struct Stream<R: Read> {
    inner: R,
    residual: Option<u8>,
}

impl<R: Read> Stream<R> {
    fn new(inner: R) -> Self {
        Self {
            inner,
            residual: None,
        }
    }

    fn read_exact(&mut self, buf: &mut [u8]) -> std::io::Result<()> {
        let mut filled = 0;
        while filled < buf.len() {
            if let Some(byte) = self.residual.take() {
                buf[filled] = byte;
                filled += 1;
                continue;
            }
            match self.inner.read(&mut buf[filled..]) {
                Ok(0) => {
                    return Err(if filled == 0 {
                        std::io::Error::from(std::io::ErrorKind::UnexpectedEof)
                    } else {
                        std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "bloco parcial")
                    });
                }
                Ok(count) => filled += count,
                Err(err) if err.kind() == std::io::ErrorKind::Interrupted => {}
                Err(err) => return Err(err),
            }
        }
        Ok(())
    }

    fn read_one(&mut self) -> std::io::Result<Option<u8>> {
        if let Some(byte) = self.residual.take() {
            return Ok(Some(byte));
        }
        let mut buf = [0u8; 1];
        loop {
            match self.inner.read(&mut buf) {
                Ok(0) => return Ok(None),
                Ok(_) => return Ok(Some(buf[0])),
                Err(err) if err.kind() == std::io::ErrorKind::Interrupted => {}
                Err(err) => return Err(err),
            }
        }
    }
}

/// Lê um bloco `track-devices`; `Ok(None)` = EOF limpo no início do bloco.
fn read_block(stream: &mut Stream<impl Read>) -> std::io::Result<Option<Vec<u8>>> {
    let mut prefix = [0u8; 4];
    match stream.read_exact(&mut prefix) {
        Ok(()) => {}
        Err(err) if err.kind() == std::io::ErrorKind::UnexpectedEof => return Ok(None),
        Err(err) => return Err(err),
    }
    let Some(text) = std::str::from_utf8(&prefix).ok() else {
        return Err(std::io::Error::other("bloco track-devices sem prefixo hex"));
    };
    let Ok(size) = u32::from_str_radix(text, 16) else {
        return Err(std::io::Error::other(
            "prefixo track-devices não hexadecimal",
        ));
    };
    let mut payload = vec![0u8; size as usize];
    stream.read_exact(&mut payload)?;
    // Terminador já em trânsito (\r ou \n) das duas contagens possíveis do
    // prefixo; se vier outro byte, é o início do próximo bloco: fica na reserva.
    if let Ok(Some(byte)) = stream.read_one()
        && !matches!(byte, b'\r' | b'\n')
    {
        stream.residual = Some(byte);
    }
    Ok(Some(payload))
}

enum TrackOutcome {
    /// Produziu bloco e luego EOF/erro: o servidor pode ter morrido.
    ServerGone,
    /// Saiu sem produzir bloco: `track-devices` indisponível → polling.
    Unsupported,
    /// Parada por `stop()`.
    Stopped,
}

/// Prazo para o primeiro bloco de um `track-devices` novo: um filho silencioso
/// que não emite nada (servidor acceptou mas não envia) não pode congelar o
/// tracker — após o prazo, o filho é morto e o modo cai para polling. Cobre a
/// subida do servidor pelo cliente (~5 s medidos) + margem.
const FIRST_BLOCK_TIMEOUT: Duration = Duration::from_secs(8);

enum TrackEvent {
    Block(Vec<u8>),
    Eof,
}

/// Loop de stream com deadline do primeiro bloco: a leitura bloqueante roda em
/// thread dedicada; a thread atual espera com prazo até o primeiro bloco e,
/// depois, sem prazo (silêncio após o primeiro bloco é o estado normal do
/// `track-devices`: só envia quando a lista muda).
fn run_track(
    inner: &Inner,
    stdout: impl Read + Send + 'static,
    backoff: &mut u64,
    generation: u64,
) -> TrackOutcome {
    let (tx, rx) = std::sync::mpsc::channel::<TrackEvent>();
    std::thread::Builder::new()
        .name("adb-track-read".to_owned())
        .spawn(move || {
            let mut stream = Stream::new(stdout);
            loop {
                match read_block(&mut stream) {
                    Ok(Some(payload)) => {
                        if tx.send(TrackEvent::Block(payload)).is_err() {
                            break;
                        }
                    }
                    Ok(None) | Err(_) => {
                        let _ = tx.send(TrackEvent::Eof);
                        break;
                    }
                }
            }
        })
        .expect("thread adb-track-read");

    let mut produced = false;
    let mut first_block_deadline = Some(Instant::now() + FIRST_BLOCK_TIMEOUT);
    loop {
        if inner.stop.load(Ordering::Relaxed) {
            if inner.is_current(generation) {
                kill_child(inner); // destrava a thread de leitura (pipe fecha)
            }
            return TrackOutcome::Stopped;
        }
        let received = match first_block_deadline {
            Some(deadline) => {
                let rest = deadline.saturating_duration_since(Instant::now());
                match rx.recv_timeout(rest) {
                    Ok(event) => Ok(Some(event)),
                    Err(std::sync::mpsc::RecvTimeoutError::Timeout) => Err("first_block_timeout"),
                    Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => Ok(None),
                }
            }
            None => match rx.recv() {
                Ok(event) => Ok(Some(event)),
                Err(_) => Ok(None),
            },
        };
        match received {
            Err(code) => {
                // Filho silencioso: mata (a thread de leitura destrava) e degrada.
                inner.set_last_outcome(code);
                if inner.is_current(generation) {
                    kill_child(inner);
                }
                return TrackOutcome::Unsupported;
            }
            Ok(None) => break, // leitor terminou sem mais eventos
            Ok(Some(TrackEvent::Block(payload))) => {
                produced = true;
                first_block_deadline = None; // silêncio a partir daqui é normal
                *backoff = 1; // stream saudável: backoff volta à base
                inner.set_last_outcome("track_block");
                inner.set_status(TrackerStatus::Tracking);
                let text = String::from_utf8_lossy(&payload);
                publish(inner, parse_track_block(&text));
            }
            Ok(Some(TrackEvent::Eof)) => break,
        }
    }
    if produced {
        inner.set_last_outcome("eof_after_block");
        return TrackOutcome::ServerGone;
    }
    // Sem bloco algum: sai com sucesso? o servidor é que caiu; com falha
    // (fake-adb sem regra), track-devices é indisponível.
    if !inner.is_current(generation) {
        return TrackOutcome::Unsupported; // thread substituída: não toca em child
    }
    let child = inner.child.lock().unwrap_or_else(|p| p.into_inner()).take();
    let Some(mut child) = child else {
        inner.set_last_outcome("child_missing");
        return TrackOutcome::Unsupported;
    };
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                inner.set_last_outcome(if status.success() {
                    "no_block_exit0"
                } else {
                    "no_block_exitfail"
                });
                return if status.success() {
                    TrackOutcome::ServerGone
                } else {
                    TrackOutcome::Unsupported
                };
            }
            Ok(None) if Instant::now() < deadline => thread::sleep(Duration::from_millis(50)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                inner.set_last_outcome("no_block_timeout");
                return TrackOutcome::Unsupported;
            }
        }
    }
}

fn run(adb: std::path::PathBuf, generation: u64, inner: Arc<Inner>) {
    inner.record(&format!("thread_start_gen{generation}"));
    let mut backoff = 1u64;
    let mut polling = false;
    let mut track_retry_at = Instant::now();
    while !inner.stop.load(Ordering::Relaxed) && inner.is_current(generation) {
        if polling {
            if let Ok(output) = run_quick(&adb, &inner.env, &["devices", "-l"], QUICK_TIMEOUT) {
                // Só publica lista válida (com cabeçalho): erro transitório do
                // adb não pode apagar o último snapshot conhecido.
                if output.contains("List of devices attached") {
                    publish(&inner, parse_devices_l(&output));
                }
            }
            sleep_with_stop(&inner, POLL_INTERVAL);
            if Instant::now() >= track_retry_at {
                polling = false; // nova tentativa de track-devices (não gruda)
                inner.record("poll_retry_track");
            }
            continue;
        }
        let mut child = match spawn_adb(&adb, &inner.env, &["track-devices", "-l"]) {
            Ok(child) => child,
            Err(_) => {
                if !inner.is_current(generation) {
                    break;
                }
                inner.set_last_outcome("spawn_fail");
                inner.set_status(TrackerStatus::Polling);
                polling = true;
                track_retry_at = Instant::now() + TRACK_RETRY;
                continue;
            }
        };
        let Some(stdout) = child.stdout.take() else {
            if !inner.is_current(generation) {
                break;
            }
            inner.set_last_outcome("no_stdout");
            inner.set_status(TrackerStatus::Polling);
            polling = true;
            track_retry_at = Instant::now() + TRACK_RETRY;
            continue;
        };
        *inner.child.lock().unwrap_or_else(|p| p.into_inner()) = Some(child);
        let outcome = run_track(&inner, stdout, &mut backoff, generation);
        if !inner.is_current(generation) {
            break; // substituída: não mata child nem muda status
        }
        kill_child(&inner); // garante filho morto antes de relançar
        match outcome {
            TrackOutcome::Stopped => break,
            TrackOutcome::Unsupported => {
                inner.set_status(TrackerStatus::Polling);
                polling = true;
                track_retry_at = Instant::now() + TRACK_RETRY;
            }
            TrackOutcome::ServerGone => {
                inner.set_status(TrackerStatus::RestartingServer);
                inner.bump_restart();
                // Pausa curta para o servidor antigo morrer de vez; o
                // relançamento do track-devices sobe o servidor se preciso.
                sleep_with_stop(&inner, Duration::from_millis(300));
                tracing::debug!(
                    code = "track_relaunch",
                    backoff_s = backoff,
                    "adb_tracker_relaunch"
                );
                sleep_with_stop(&inner, Duration::from_secs(backoff));
                backoff = (backoff * 2).min(8);
            }
        }
    }
    if inner.is_current(generation) {
        inner.set_status(TrackerStatus::Stopped);
        kill_child(&inner);
    }
    inner.record(&format!("thread_end_gen{generation}"));
}
