//! Áudio do celular no PC (F8-T06): jitter → ganho → atraso → VB-CABLE.
//!
//! Threads: o receptor (tarefa tokio em `pipeline.rs`) é o único que faz
//! `push` no jitter buffer; o callback do `cpal` é o único que faz `pull`
//! (via `try_lock`). Comandos mexem só em atômicos. Eventos usam códigos.

use std::sync::atomic::{AtomicBool, AtomicU8, AtomicU32, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock, mpsc};

use lc_audio::JitterBuffer;
use lc_audio::jitter::DEFAULT_TARGET_MS;
use serde::Serialize;
use tauri::{AppHandle, Emitter, Runtime};

pub(crate) mod output;
pub(crate) mod pipeline;

pub(crate) const STATE_EVENT: &str = "audio://state";
pub(crate) const LEVEL_EVENT: &str = "audio://level";

/// Estados de saída (códigos estáveis para a UI).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum AudioCode {
    Idle = 0,
    Playing = 1,
    CableMissing = 2,
    OutputLost = 3,
}

impl AudioCode {
    fn from_u8(v: u8) -> Self {
        match v {
            1 => Self::Playing,
            2 => Self::CableMissing,
            3 => Self::OutputLost,
            _ => Self::Idle,
        }
    }
}

/// Estado compartilhado entre receptor, callback e comandos.
pub(crate) struct Shared {
    pub(crate) jitter: Mutex<JitterBuffer>,
    /// Bits de um `f32` (0–2).
    pub(crate) gain: AtomicU32,
    pub(crate) delay_ms: AtomicUsize,
    /// Maior pico (0–32767) desde a última leitura do medidor.
    pub(crate) peak: AtomicU32,
    /// Há saída aberta recebendo blocos?
    pub(crate) active: AtomicBool,
    code: AtomicU8,
}

impl Shared {
    pub(crate) fn new() -> Self {
        Self {
            jitter: Mutex::new(JitterBuffer::new(DEFAULT_TARGET_MS)),
            gain: AtomicU32::new(1.0f32.to_bits()),
            delay_ms: AtomicUsize::new(0),
            peak: AtomicU32::new(0),
            active: AtomicBool::new(false),
            code: AtomicU8::new(AudioCode::Idle as u8),
        }
    }

    fn code(&self) -> AudioCode {
        AudioCode::from_u8(self.code.load(Ordering::Acquire))
    }

    fn set_code(&self, code: AudioCode) {
        self.code.store(code as u8, Ordering::Release);
    }
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct AudioStatePayload {
    pub(crate) state: AudioCode,
    pub(crate) gain: f32,
    pub(crate) delay_ms: usize,
    /// Só em `audio_get_state`: o VB-CABLE está instalado?
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) cable_present: Option<bool>,
}

#[derive(Clone, Debug, Serialize)]
pub(crate) struct AudioLevelPayload {
    /// Pico 0–32767.
    pub(crate) peak: u32,
}

type Job = Box<dyn FnOnce(&mut Option<cpal::Stream>) + Send>;

/// Dono do stream. O `cpal` inicializa COM (STA) na thread que o chama e nunca
/// desfaz; por isso todo uso dele fica numa thread dedicada, longe das threads
/// do tokio (pump de eventos, decodificador MF em MTA, preview). Os comandos
/// chegam por canal e o chamador nunca espera pelo WASAPI.
pub(crate) struct AudioManager {
    pub(crate) shared: Arc<Shared>,
    jobs: OnceLock<mpsc::Sender<Job>>,
}

impl AudioManager {
    pub(crate) fn new() -> Self {
        Self {
            shared: Arc::new(Shared::new()),
            jobs: OnceLock::new(),
        }
    }

    /// Enfileira `job` na thread de áudio (criada na 1ª chamada).
    fn run(&self, job: Job) {
        let tx = self.jobs.get_or_init(|| {
            let (tx, rx) = mpsc::channel::<Job>();
            let spawned = std::thread::Builder::new()
                .name("audio-output".to_owned())
                .spawn(move || {
                    let mut stream: Option<cpal::Stream> = None;
                    while let Ok(job) = rx.recv() {
                        job(&mut stream);
                    }
                });
            if spawned.is_err() {
                tracing::error!("audio_thread_spawn_failed");
            }
            tx
        });
        let _ = tx.send(job);
    }

    pub(crate) fn payload(&self) -> AudioStatePayload {
        payload_of(&self.shared)
    }

    pub(crate) fn set_gain(&self, gain: f32) {
        let g = if gain.is_nan() {
            1.0
        } else {
            gain.clamp(0.0, 2.0)
        };
        self.shared.gain.store(g.to_bits(), Ordering::Relaxed);
    }

    pub(crate) fn set_delay_ms(&self, ms: usize) {
        self.shared.delay_ms.store(ms, Ordering::Relaxed);
    }

    /// O VB-CABLE está instalado? Consulta na thread de áudio (COM do `cpal`).
    pub(crate) async fn cable_present(&self) -> Option<bool> {
        let (tx, rx) = tokio::sync::oneshot::channel();
        self.run(Box::new(move |_| {
            let _ = tx.send(output::cable_present());
        }));
        rx.await.ok()
    }

    /// `AudioOpened`: reavalia o cabo e (re)abre a saída, sem bloquear quem
    /// chama. Sessão e vídeo não são afetados por nenhuma falha aqui.
    pub(crate) fn on_audio_opened<R: Runtime>(&self, app: &AppHandle<R>) {
        let (shared, app) = (self.shared.clone(), app.clone());
        self.shared.active.store(false, Ordering::Release);
        self.run(Box::new(move |slot| {
            *slot = None;
            reset_buffer(&shared);
            let (lost_shared, handle) = (shared.clone(), app.clone());
            let on_lost = move || {
                lost_shared.active.store(false, Ordering::Release);
                lost_shared.set_code(AudioCode::OutputLost);
                let _ = handle.emit(STATE_EVENT, payload_of(&lost_shared));
            };
            match output::open(&shared, on_lost) {
                Ok(stream) => {
                    *slot = Some(stream);
                    shared.set_code(AudioCode::Playing);
                    shared.active.store(true, Ordering::Release);
                }
                Err(output::OpenError::CableMissing) => shared.set_code(AudioCode::CableMissing),
                Err(output::OpenError::Failed) => shared.set_code(AudioCode::OutputLost),
            }
            tracing::info!(code = ?shared.code(), "audio_output");
            let _ = app.emit(STATE_EVENT, payload_of(&shared));
        }));
    }

    /// `AudioClosed`/fim de sessão: fila esvazia e a saída fecha (silêncio).
    pub(crate) fn on_audio_closed<R: Runtime>(&self, app: &AppHandle<R>) {
        let (shared, app) = (self.shared.clone(), app.clone());
        self.shared.active.store(false, Ordering::Release);
        self.run(Box::new(move |slot| {
            *slot = None;
            reset_buffer(&shared);
            let changed = shared.code() != AudioCode::Idle;
            shared.set_code(AudioCode::Idle);
            if changed {
                let _ = app.emit(STATE_EVENT, payload_of(&shared));
            }
        }));
    }
}

fn reset_buffer(shared: &Shared) {
    shared
        .jitter
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .reset();
}

fn payload_of(shared: &Shared) -> AudioStatePayload {
    AudioStatePayload {
        state: shared.code(),
        gain: f32::from_bits(shared.gain.load(Ordering::Relaxed)),
        delay_ms: shared.delay_ms.load(Ordering::Relaxed),
        cable_present: None,
    }
}
