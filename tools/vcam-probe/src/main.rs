//! vcam-probe: consumidor Media Foundation independente (valida o contrato da câmera virtual).
mod cli;
mod mf;
mod report;
mod stats;
mod validate;

use clap::Parser;
use report::{Report, EXIT_NOT_FOUND_OR_TIMEOUT, EXIT_OK, EXIT_OTHER};
use std::sync::mpsc;
use std::time::Duration;
use validate::{Expect, Measured, Mode};

fn write_json(path: &Option<std::path::PathBuf>, r: &Report) {
    if let Some(p) = path {
        if let Err(e) = std::fs::write(p, r.to_json()) {
            eprintln!("erro ao gravar JSON: {e}");
        }
    }
}

fn finish(args: &cli::Cli, r: Report, code: i32) -> ! {
    write_json(&args.json, &r);
    println!("{}", r.to_json());
    std::process::exit(code);
}

fn main() {
    let args = cli::Cli::parse();
    if args.list {
        // Mesmo caminho com prazo rígido da captura.
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            let _ = tx.send(mf::list());
        });
        match rx.recv_timeout(Duration::from_secs(args.timeout_s.max(1))) {
            Ok(Ok(devs)) => {
                for d in devs {
                    println!("{}	{}", d.name, d.link);
                }
                std::process::exit(EXIT_OK);
            }
            Ok(Err(e)) => {
                eprintln!("erro: {e:?}");
                std::process::exit(EXIT_OTHER);
            }
            Err(_) => {
                eprintln!("timeout:{}s", args.timeout_s);
                std::process::exit(EXIT_NOT_FOUND_OR_TIMEOUT);
            }
        }
    }

    // Captura em thread própria: ReadSample síncrono pode bloquear; o prazo é imposto aqui.
    let (tx, rx) = mpsc::channel();
    let (name, frames) = (args.name.clone(), args.frames);
    std::thread::spawn(move || {
        let _ = tx.send(mf::capture(&name, frames));
    });
    let result = match rx.recv_timeout(Duration::from_secs(args.timeout_s.max(1))) {
        Ok(r) => r,
        Err(_) => finish(&args, Report::failure(&args.name, format!("timeout:{}s", args.timeout_s)), EXIT_NOT_FOUND_OR_TIMEOUT),
    };
    let cap = match result {
        Ok(c) => c,
        Err(mf::ProbeError::NotFound(n)) => {
            finish(&args, Report::failure(&n, "device_not_found".into()), EXIT_NOT_FOUND_OR_TIMEOUT)
        }
        Err(mf::ProbeError::Other(m)) => finish(&args, Report::failure(&args.name, format!("error:{m}")), EXIT_OTHER),
    };

    let nominal = 1000.0 / args.expect_fps.max(1.0);
    let summary = stats::summarize(&cap.obs, 66.0, nominal);
    let mode = match (args.expect_placeholder, args.expect_live) {
        (true, _) => Mode::Placeholder,
        (_, true) => Mode::Live,
        _ => Mode::Any,
    };
    let expect = Expect {
        width: args.expect_width,
        height: args.expect_height,
        fps: args.expect_fps,
        fps_tol: 0.3,
        format: args.expect_format.clone(),
        max_jitter_ms: args.max_jitter_ms,
        frames: args.frames,
        mode,
    };
    let measured = Measured { width: cap.width, height: cap.height, subtype: cap.subtype.clone() };
    let errors = validate::validate(&measured, &summary, &expect);
    let report = Report::new(&cap.device, cap.width, cap.height, &cap.subtype, &summary, cap.ticks, errors);
    let code = report.exit_code();
    finish(&args, report, code)
}
