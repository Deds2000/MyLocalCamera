//! Captura em "CABLE Output (VB-Audio Virtual Cable)" via `cpal` (WASAPI compartilhado).
//! O PCM fica só na memória (mono f32); nada é gravado em disco.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{SampleFormat, StreamConfig};

pub const NAME_MARK: &str = "CABLE Output";
pub const NAME_VENDOR: &str = "VB-Audio Virtual Cable";

pub enum CaptureError {
    DeviceNotFound,
    Failed(String),
}

pub struct Capture {
    pub mono: Vec<f32>,
    pub rate: u32,
    pub channels: u16,
    pub format: &'static str,
    pub callbacks: usize,
    pub stream_errors: usize,
    /// Do primeiro callback até o pedido de parada.
    pub elapsed_s: f64,
}

pub fn is_cable_output(name: &str) -> bool {
    name.contains(NAME_MARK) && name.contains(NAME_VENDOR)
}

fn mix_down<T: Copy>(data: &[T], channels: usize, conv: fn(T) -> f32, out: &mut Vec<f32>) {
    for frame in data.chunks_exact(channels.max(1)) {
        out.push(frame.iter().map(|&s| conv(s)).sum::<f32>() / channels.max(1) as f32);
    }
}

pub fn run(seconds: u64) -> Result<Capture, CaptureError> {
    let host = cpal::default_host();
    let device = host
        .input_devices()
        .map_err(|e| CaptureError::Failed(format!("{:?}", e.kind())))?
        .find(|d| d.description().is_ok_and(|x| is_cable_output(x.name())))
        .ok_or(CaptureError::DeviceNotFound)?;
    let supported = device
        .default_input_config()
        .map_err(|e| CaptureError::Failed(format!("config {:?}", e.kind())))?;
    let channels = supported.channels();
    let rate = supported.sample_rate();
    let config: StreamConfig = supported.config();
    let buf = Arc::new(Mutex::new(Vec::<f32>::with_capacity(
        rate as usize * (seconds as usize + 5),
    )));
    let first: Arc<Mutex<Option<Instant>>> = Arc::new(Mutex::new(None));
    let callbacks = Arc::new(AtomicUsize::new(0));
    let errors = Arc::new(AtomicUsize::new(0));
    let cap = rate as usize * (seconds as usize + 5);
    let ch = usize::from(channels);
    let (b, f, c) = (buf.clone(), first.clone(), callbacks.clone());
    let on_start = move || {
        c.fetch_add(1, Ordering::Relaxed);
        if let Ok(mut g) = f.lock() {
            g.get_or_insert_with(Instant::now);
        }
    };
    let e = errors.clone();
    let err_cb = move |_e: cpal::Error| {
        e.fetch_add(1, Ordering::Relaxed);
    };
    let (stream, format) = match supported.sample_format() {
        SampleFormat::F32 => (
            device.build_input_stream(
                config,
                move |d: &[f32], _| {
                    on_start();
                    if let Ok(mut v) = b.lock() {
                        if v.len() < cap {
                            mix_down(d, ch, |s| s, &mut v);
                        }
                    }
                },
                err_cb,
                None,
            ),
            "f32",
        ),
        SampleFormat::I16 => (
            device.build_input_stream(
                config,
                move |d: &[i16], _| {
                    on_start();
                    if let Ok(mut v) = b.lock() {
                        if v.len() < cap {
                            mix_down(d, ch, |s| f32::from(s) / 32768.0, &mut v);
                        }
                    }
                },
                err_cb,
                None,
            ),
            "i16",
        ),
        other => return Err(CaptureError::Failed(format!("formato {other:?}"))),
    };
    let stream = stream.map_err(|e| CaptureError::Failed(format!("build {:?}", e.kind())))?;
    stream
        .play()
        .map_err(|e| CaptureError::Failed(format!("play {:?}", e.kind())))?;
    let t0 = Instant::now();
    std::thread::sleep(Duration::from_secs(seconds));
    let stop = Instant::now();
    drop(stream);
    let started = first.lock().ok().and_then(|g| *g).unwrap_or(t0);
    let mono = buf.lock().map(|v| v.clone()).unwrap_or_default();
    Ok(Capture {
        mono,
        rate,
        channels,
        format,
        callbacks: callbacks.load(Ordering::Relaxed),
        stream_errors: errors.load(Ordering::Relaxed),
        elapsed_s: stop.duration_since(started).as_secs_f64(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn selects_capture_endpoint_by_name() {
        assert!(is_cable_output("CABLE Output (VB-Audio Virtual Cable)"));
        assert!(!is_cable_output("Alto-falantes (VB-Audio Virtual Cable)"));
        assert!(!is_cable_output("Microfone (Realtek Audio)"));
    }

    #[test]
    fn mixes_stereo_to_mono() {
        let mut out = Vec::new();
        mix_down(&[1.0f32, 0.0, 0.5, 0.5], 2, |s| s, &mut out);
        assert_eq!(out, vec![0.5, 0.5]);
    }
}
