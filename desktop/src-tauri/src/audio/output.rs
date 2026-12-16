//! Saída no endpoint de renderização do VB-CABLE (F8-T06) via `cpal`
//! (WASAPI **compartilhado**; o `cpal 0.18.2` não abre modo exclusivo).
//!
//! Escolha do dispositivo: o `DeviceId` do WASAPI é estável, mas só se
//! conhece depois de instalar o cabo; por isso a seleção usa o nome amigável
//! (`DeviceDescription::name`): contém "VB-Audio Virtual Cable" e não
//! contém "16 Ch". Nunca há dispositivo alternativo.
//!
//! O callback de saída não aloca nem bloqueia: buffers de trabalho são
//! fixos, o jitter buffer usa `try_lock` (contenção => silêncio) e ganho e
//! atraso chegam por atômicos.

use std::sync::Arc;
use std::sync::atomic::Ordering;

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{BufferSize, ErrorKind, SampleFormat, StreamConfig};
use lc_audio::{Delay, Gain, SAMPLE_RATE, convert};

use super::Shared;

const CABLE_MARK: &str = "VB-Audio Virtual Cable";
const CABLE_EXCLUDE: &str = "16 Ch";
/// Amostras mono por passada do callback (buffer fixo na pilha do renderer).
const CHUNK: usize = 1024;

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum OpenError {
    CableMissing,
    Failed,
}

/// Nome amigável do endpoint é o do VB-CABLE de 2 canais (não o "16 Ch")?
pub(crate) fn is_cable_name(name: &str) -> bool {
    name.contains(CABLE_MARK) && !name.contains(CABLE_EXCLUDE)
}

fn find_cable() -> Option<cpal::Device> {
    let host = cpal::default_host();
    host.output_devices()
        .ok()?
        .find(|d| d.description().is_ok_and(|desc| is_cable_name(desc.name())))
}

/// O VB-CABLE está instalado (há endpoint de renderização utilizável)?
pub(crate) fn cable_present() -> bool {
    find_cable().is_some()
}

/// Estado do callback: tudo pré-alocado.
pub(crate) struct Renderer {
    shared: Arc<Shared>,
    gain: Gain,
    delay: Delay,
    last_gain_bits: u32,
    last_delay_ms: usize,
    scratch: [i16; CHUNK],
}

impl Renderer {
    pub(crate) fn new(shared: Arc<Shared>) -> Self {
        let gain_bits = shared.gain.load(Ordering::Relaxed);
        let delay_ms = shared.delay_ms.load(Ordering::Relaxed);
        Self {
            gain: Gain::new(f32::from_bits(gain_bits)),
            delay: Delay::new(delay_ms),
            last_gain_bits: gain_bits,
            last_delay_ms: delay_ms,
            scratch: [0; CHUNK],
            shared,
        }
    }

    fn fill(&mut self, n: usize) {
        let bits = self.shared.gain.load(Ordering::Relaxed);
        if bits != self.last_gain_bits {
            self.last_gain_bits = bits;
            self.gain.set(f32::from_bits(bits));
        }
        let ms = self.shared.delay_ms.load(Ordering::Relaxed);
        if ms != self.last_delay_ms {
            self.last_delay_ms = ms;
            self.delay.set_ms(ms);
        }
        let mono = &mut self.scratch[..n];
        match self.shared.jitter.try_lock() {
            Ok(mut jitter) => jitter.pull(mono),
            Err(_) => mono.fill(0),
        }
        let peak = self.gain.apply(mono);
        self.delay.process(mono);
        self.shared
            .peak
            .fetch_max(u32::from(peak), Ordering::Relaxed);
    }

    /// Preenche `out` (intercalado em `channels`) com o mono atual.
    pub(crate) fn render<T>(
        &mut self,
        out: &mut [T],
        channels: usize,
        convert: fn(&[i16], usize, &mut [T]) -> usize,
    ) {
        let ch = channels.max(1);
        for chunk in out.chunks_mut(CHUNK * ch) {
            let frames = chunk.len() / ch;
            self.fill(frames);
            convert(&self.scratch[..frames], ch, chunk);
        }
    }
}

/// Abre o stream no VB-CABLE. `on_lost` é chamado (fora do caminho quente)
/// quando o `cpal` reporta perda do dispositivo/stream.
pub(crate) fn open(
    shared: &Arc<Shared>,
    on_lost: impl Fn() + Send + 'static,
) -> Result<cpal::Stream, OpenError> {
    let device = find_cable().ok_or(OpenError::CableMissing)?;
    let supported = device
        .supported_output_configs()
        .map_err(|_| OpenError::Failed)?
        .filter(|r| r.contains_rate(SAMPLE_RATE))
        .filter(|r| matches!(r.sample_format(), SampleFormat::F32 | SampleFormat::I16))
        // f32 primeiro (formato de mixagem do WASAPI), depois i16.
        .min_by_key(|r| u8::from(r.sample_format() != SampleFormat::F32))
        .ok_or(OpenError::Failed)?;
    let channels = usize::from(supported.channels());
    let format = supported.sample_format();
    let config = StreamConfig {
        channels: supported.channels(),
        sample_rate: SAMPLE_RATE,
        buffer_size: BufferSize::Default,
    };
    let err_cb = move |e: cpal::Error| {
        if !matches!(
            e.kind(),
            ErrorKind::Xrun | ErrorKind::DeviceChanged | ErrorKind::RealtimeDenied
        ) {
            on_lost();
        }
    };
    let mut renderer = Renderer::new(shared.clone());
    let stream = match format {
        SampleFormat::F32 => device.build_output_stream(
            config,
            move |out: &mut [f32], _| renderer.render(out, channels, convert::mono_i16_to_f32),
            err_cb,
            None,
        ),
        _ => device.build_output_stream(
            config,
            move |out: &mut [i16], _| renderer.render(out, channels, convert::mono_i16_to_i16),
            err_cb,
            None,
        ),
    }
    .map_err(|e| match e.kind() {
        ErrorKind::DeviceNotAvailable => OpenError::CableMissing,
        _ => OpenError::Failed,
    })?;
    stream.play().map_err(|_| OpenError::Failed)?;
    Ok(stream)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cable_name_selection() {
        assert!(is_cable_name("Alto-falantes (VB-Audio Virtual Cable)"));
        assert!(is_cable_name("CABLE Input (VB-Audio Virtual Cable)"));
        assert!(!is_cable_name("CABLE In 16 Ch (VB-Audio Virtual Cable)"));
        assert!(!is_cable_name("Alto-falantes (Realtek Audio)"));
    }

    #[test]
    fn renderer_silence_then_tone_to_all_channels() {
        let shared = Arc::new(Shared::new());
        let mut r = Renderer::new(shared.clone());
        let mut out = vec![1.0f32; 2 * 480];
        r.render(&mut out, 2, convert::mono_i16_to_f32);
        assert!(out.iter().all(|&s| s == 0.0), "sem dados: silêncio");
        {
            let mut j = shared.jitter.lock().unwrap();
            let tone: Vec<i16> = (0..4800).map(|_| 8_000).collect();
            j.push(0, &tone);
        }
        let mut out = vec![0.0f32; 2 * 480];
        for _ in 0..4 {
            r.render(&mut out, 2, convert::mono_i16_to_f32);
        }
        assert!(out[out.len() - 2] > 0.1 && out[out.len() - 2] == out[out.len() - 1]);
    }

    /// Sanidade local no dispositivo real: toca ~1 s de tom baixo (440 Hz,
    /// amplitude ~3%) **só** no VB-CABLE. `cargo test ... -- --ignored`.
    #[test]
    #[ignore = "abre o VB-CABLE real"]
    fn real_cable_plays_quiet_tone() {
        let shared = Arc::new(Shared::new());
        let stream = open(&shared, || {}).expect("abrir VB-CABLE");
        for k in 0..100u64 {
            let block: Vec<i16> = (0..480)
                .map(|i| {
                    let t = (k * 480 + i) as f32 / 48_000.0;
                    ((t * 440.0 * std::f32::consts::TAU).sin() * 1000.0) as i16
                })
                .collect();
            shared.jitter.lock().unwrap().push(k * 10_000, &block);
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        let peak = shared.peak.load(Ordering::Relaxed);
        drop(stream);
        assert!(peak > 0, "callback nao produziu som (pico {peak})");
    }
}
