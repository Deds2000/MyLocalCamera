//! cable-probe: captura "CABLE Output (VB-Audio Virtual Cable)" por N s e imprime só números (JSON).
//! Saída 0 = captura feita (os limiares ficam no harness); 2 = dispositivo ausente; 3 = prazo; 1 = outro erro.
mod analysis;
mod capture;

use clap::Parser;
use serde::Serialize;
use std::sync::mpsc;
use std::time::Duration;

#[derive(Parser)]
#[command(
    about = "Captura CABLE Output e mede frequência do bipe, continuidade e contagem de amostras"
)]
struct Cli {
    /// Duração da captura em segundos.
    #[arg(long, default_value_t = 30)]
    seconds: u64,
    /// Frequência esperada do bipe (Hz).
    #[arg(long, default_value_t = 1000.0)]
    freq: f64,
    /// Também grava o JSON neste arquivo.
    #[arg(long)]
    json: Option<std::path::PathBuf>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Report {
    status: &'static str,
    error: Option<String>,
    rate: u32,
    channels: u16,
    format: &'static str,
    requested_seconds: u64,
    elapsed_s: f64,
    expected_samples: u64,
    captured_samples: usize,
    /// captured/expected - 1 (relógio de parede, a partir do primeiro callback).
    samples_deviation: f64,
    callbacks: usize,
    stream_errors: usize,
    target_hz: f64,
    analysis: Option<analysis::Analysis>,
}

fn empty(status: &'static str, error: String, seconds: u64, freq: f64) -> Report {
    Report {
        status,
        error: Some(error),
        rate: 0,
        channels: 0,
        format: "",
        requested_seconds: seconds,
        elapsed_s: 0.0,
        expected_samples: 0,
        captured_samples: 0,
        samples_deviation: 0.0,
        callbacks: 0,
        stream_errors: 0,
        target_hz: freq,
        analysis: None,
    }
}

fn finish(cli: &Cli, r: &Report, code: i32) -> ! {
    let json = serde_json::to_string(r).unwrap_or_default();
    if let Some(p) = &cli.json {
        if let Err(e) = std::fs::write(p, &json) {
            eprintln!("erro ao gravar JSON: {e}");
        }
    }
    println!("{json}");
    std::process::exit(code);
}

fn main() {
    let cli = Cli::parse();
    let (tx, rx) = mpsc::channel();
    let secs = cli.seconds.clamp(1, 120);
    std::thread::spawn(move || {
        let _ = tx.send(capture::run(secs));
    });
    let res = match rx.recv_timeout(Duration::from_secs(secs + 20)) {
        Ok(r) => r,
        Err(_) => finish(
            &cli,
            &empty("TIMEOUT", "capture deadline".into(), secs, cli.freq),
            3,
        ),
    };
    match res {
        Err(capture::CaptureError::DeviceNotFound) => finish(
            &cli,
            &empty(
                "DEVICE_NOT_FOUND",
                "CABLE Output absent".into(),
                secs,
                cli.freq,
            ),
            2,
        ),
        Err(capture::CaptureError::Failed(m)) => {
            finish(&cli, &empty("ERROR", m, secs, cli.freq), 1)
        }
        Ok(c) => {
            let expected = (c.elapsed_s * f64::from(c.rate)).round() as u64;
            let dev = if expected > 0 {
                c.mono.len() as f64 / expected as f64 - 1.0
            } else {
                0.0
            };
            let a = analysis::analyze(&c.mono, c.rate, cli.freq);
            let r = Report {
                status: "CAPTURED",
                error: None,
                rate: c.rate,
                channels: c.channels,
                format: c.format,
                requested_seconds: secs,
                elapsed_s: (c.elapsed_s * 1000.0).round() / 1000.0,
                expected_samples: expected,
                captured_samples: c.mono.len(),
                samples_deviation: (dev * 1e5).round() / 1e5,
                callbacks: c.callbacks,
                stream_errors: c.stream_errors,
                target_hz: cli.freq,
                analysis: Some(a),
            };
            finish(&cli, &r, 0)
        }
    }
}
