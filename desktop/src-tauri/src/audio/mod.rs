//! Áudio do celular no PC (F8-T06): jitter → ganho → atraso → VB-CABLE.
//!
//! Threads: o receptor (tarefa tokio em `pipeline.rs`) é o único que faz
//! `push` no jitter buffer; o callback do `cpal` é o único que faz `pull`
//! (via `try_lock`). Comandos mexem só em atômicos. Eventos usam códigos.

use std::sync::atomic::{AtomicBool, AtomicU8, AtomicU32, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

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

pub(crate) struct AudioManager {
    pub(crate) shared: Arc<Shared>,
    /// Dono do stream. Nunca é travado pelo callback de erro (evita
    /// impasse ao descartar o stream).
    stream: Mutex<Option<cpal::Stream>>,
}

impl AudioManager {
    pub(crate) fn new() -> Self {
        Self {
            shared: Arc::new(Shared::new()),
            stream: Mutex::new(None),
        }
    }

    pub(crate) fn payload(&self) -> AudioStatePayload {
        AudioStatePayload {
            state: self.shared.code(),
            gain: f32::from_bits(self.shared.gain.load(Ordering::Relaxed)),
            delay_ms: self.shared.delay_ms.load(Ordering::Relaxed),
            cable_present: None,
        }
    }

    fn emit_state<R: Runtime>(&self, app: &AppHandle<R>) {
        let _ = app.emit(STATE_EVENT, self.payload());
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

    fn lock_stream(&self) -> std::sync::MutexGuard<'_, Option<cpal::Stream>> {
        self.stream.lock().unwrap_or_else(|p| p.into_inner())
    }

    fn reset_buffer(&self) {
        self.shared
            .jitter
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .reset();
    }

    /// `AudioOpened`: reavalia o cabo e (re)abre a saída. Sessão e vídeo
    /// não são afetados por nenhuma falha aqui.
    pub(crate) fn on_audio_opened<R: Runtime>(&self, app: &AppHandle<R>) {
        let mut slot = self.lock_stream();
        self.shared.active.store(false, Ordering::Release);
        *slot = None;
        self.reset_buffer();
        let (shared, handle) = (self.shared.clone(), app.clone());
        let on_lost = move || {
            shared.active.store(false, Ordering::Release);
            shared.set_code(AudioCode::OutputLost);
            let _ = handle.emit(
                STATE_EVENT,
                AudioStatePayload {
                    state: AudioCode::OutputLost,
                    gain: f32::from_bits(shared.gain.load(Ordering::Relaxed)),
                    delay_ms: shared.delay_ms.load(Ordering::Relaxed),
                    cable_present: None,
                },
            );
        };
        match output::open(&self.shared, on_lost) {
            Ok(stream) => {
                *slot = Some(stream);
                self.shared.set_code(AudioCode::Playing);
                self.shared.active.store(true, Ordering::Release);
            }
            Err(output::OpenError::CableMissing) => self.shared.set_code(AudioCode::CableMissing),
            Err(output::OpenError::Failed) => self.shared.set_code(AudioCode::OutputLost),
        }
        drop(slot);
        tracing::info!(code = ?self.shared.code(), "audio_output");
        self.emit_state(app);
    }

    /// `AudioClosed`/fim de sessão: fila esvazia e a saída fecha (silêncio).
    pub(crate) fn on_audio_closed<R: Runtime>(&self, app: &AppHandle<R>) {
        let mut slot = self.lock_stream();
        self.shared.active.store(false, Ordering::Release);
        *slot = None;
        drop(slot);
        self.reset_buffer();
        let changed = self.shared.code() != AudioCode::Idle;
        self.shared.set_code(AudioCode::Idle);
        if changed {
            self.emit_state(app);
        }
    }
}
