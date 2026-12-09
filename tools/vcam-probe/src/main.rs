//! vcam-probe: consumidor Media Foundation independente (valida o contrato da câmera virtual).
mod cli;
mod geometry;
mod mf;
mod pattern;
mod pipe;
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

    if let Some(pipe_name) = args.pipe.clone() {
        run_pipe(&args, &pipe_name);
    }

    // Captura em thread própria: ReadSample síncrono pode bloquear; o prazo é imposto aqui.
    let (tx, rx) = mpsc::channel();
    let (name, frames) = (args.name.clone(), args.frames);
    let region = match args.expect_region.as_deref().map(geometry::parse_region) {
        None => None,
        Some(Some(r)) => Some(r),
        Some(None) => finish(
            &args,
            Report::failure(&args.name, "expect_region_invalid".into()),
            EXIT_OTHER,
        ),
    };
    let stop_file = args.stop_file.clone();
    std::thread::spawn(move || {
        let _ = tx.send(mf::capture(&name, frames, region, stop_file.as_deref()));
    });
    let result = match rx.recv_timeout(Duration::from_secs(args.timeout_s.max(1))) {
        Ok(r) => r,
        Err(_) => finish(
            &args,
            Report::failure(&args.name, format!("timeout:{}s", args.timeout_s)),
            EXIT_NOT_FOUND_OR_TIMEOUT,
        ),
    };
    let cap = match result {
        Ok(c) => c,
        Err(mf::ProbeError::NotFound(n)) => finish(
            &args,
            Report::failure(&n, "device_not_found".into()),
            EXIT_NOT_FOUND_OR_TIMEOUT,
        ),
        Err(mf::ProbeError::Other(m)) => finish(
            &args,
            Report::failure(&args.name, format!("error:{m}")),
            EXIT_OTHER,
        ),
    };

    if let Some(path) = args.latency_trace.as_deref() {
        let mut prev = None;
        let rows: Vec<[u64; 3]> = cap
            .obs
            .iter()
            .zip(&cap.recv_qpc_us)
            .map(|(o, r)| {
                let new = prev != Some(o.hash);
                prev = Some(o.hash);
                [o.ts.max(0) as u64, *r, new as u64]
            })
            .collect();
        let _ = std::fs::write(path, serde_json::json!({ "samples": rows }).to_string());
    }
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
        frames: if args.stop_file.is_some() {
            cap.obs.len().min(args.frames)
        } else {
            args.frames
        },
        mode,
    };
    let measured = Measured {
        width: cap.width,
        height: cap.height,
        subtype: cap.subtype.clone(),
    };
    let mut errors = validate::validate(&measured, &summary, &expect);
    let order: Vec<usize> = args
        .expect_colors
        .split(',')
        .filter_map(|c| {
            pattern::COLORS
                .iter()
                .position(|(n, _)| n.eq_ignore_ascii_case(c.trim()))
        })
        .collect();
    let expected = <[usize; 4]>::try_from(order).ok();
    let pat = pattern::summarize(&cap.pattern, expected.unwrap_or([0, 1, 2, 3]));
    if args.expect_pattern {
        if expected.is_some() {
            errors.extend(pattern_errors(&pat, cap.obs.len()));
        } else {
            errors.push("expect_colors_invalid".into());
        }
    }
    let mut report = Report::new(
        &cap.device,
        cap.width,
        cap.height,
        &cap.subtype,
        &summary,
        cap.ticks,
        errors,
    );
    report.pattern = Some(pat);
    if let (Some(r), Some(exp)) = (region, expected) {
        let g = geometry::summarize(&cap.geometry, r, exp);
        report.errors.extend(geometry_errors(&g));
        report.pass = report.errors.is_empty();
        report.geometry = Some(g);
    }
    let code = report.exit_code();
    finish(&args, report, code)
}

/// IT-4.02: quadrantes na ordem esperada dentro da região e barras pretas em todo quadro analisado.
fn geometry_errors(g: &geometry::Summary) -> Vec<String> {
    let mut out = Vec::new();
    if g.frames_checked == 0 || g.leading_undecoded > MAX_LEADING_UNDECODED {
        out.push(format!("geometry_start:{}", g.leading_undecoded));
    }
    if g.undecoded_after_start > 0 {
        out.push(format!("geometry_undecoded:{}", g.undecoded_after_start));
    }
    if g.quadrant_mismatches > 0 {
        out.push(format!("geometry_quadrants:{}", g.quadrant_mismatches));
    }
    if g.bar_violations > 0 {
        out.push(format!("letterbox_not_black:{}", g.bar_violations));
    }
    out
}

/// Placeholder aceito na abertura, antes do 1º quadro do padrão (0,5 s a 30 fps).
const MAX_LEADING_UNDECODED: usize = 15;

/// Com --expect-pattern: após o 1º quadro do padrão, todo quadro decodificado, quadrantes certos e
/// contador sem retrocesso; antes dele, no máximo `MAX_LEADING_UNDECODED` quadros (placeholder).
fn pattern_errors(p: &pattern::Summary, frames: usize) -> Vec<String> {
    let mut out = Vec::new();
    let after_start = frames.saturating_sub(p.frames_decoded + p.leading_undecoded);
    if after_start > 0 {
        out.push(format!("pattern_undecoded:{after_start}/{frames}"));
    }
    if p.leading_undecoded > MAX_LEADING_UNDECODED || p.frames_decoded == 0 {
        out.push(format!("pattern_start:{}", p.leading_undecoded));
    }
    if p.quadrant_mismatches > 0 {
        out.push(format!("quadrants:{}", p.quadrant_mismatches));
    }
    if p.seq_out_of_order > 0 {
        out.push(format!("pattern_out_of_order:{}", p.seq_out_of_order));
    }
    out
}

/// Modo `--pipe`: mesma validação/relatório/códigos de saída do modo câmera.
fn run_pipe(args: &cli::Cli, pipe_name: &str) -> ! {
    let (tx, rx) = mpsc::channel();
    let (n, frames, w, h) = (
        pipe_name.to_string(),
        args.frames,
        args.expect_width,
        args.expect_height,
    );
    std::thread::spawn(move || {
        let _ = tx.send(pipe::capture(&n, frames, w, h));
    });
    let cap = match rx.recv_timeout(Duration::from_secs(args.timeout_s.max(1))) {
        Ok(Ok(c)) => c,
        Ok(Err(e)) if e.starts_with("pipe_unavailable") => finish(
            args,
            Report::failure(pipe_name, e),
            EXIT_NOT_FOUND_OR_TIMEOUT,
        ),
        Ok(Err(e)) => finish(
            args,
            Report::failure(pipe_name, format!("error:{e}")),
            EXIT_OTHER,
        ),
        Err(_) => finish(
            args,
            Report::failure(pipe_name, format!("timeout:{}s", args.timeout_s)),
            EXIT_NOT_FOUND_OR_TIMEOUT,
        ),
    };
    let nominal = 1000.0 / args.expect_fps.max(1.0);
    let summary = stats::summarize(&cap.obs, 66.0, nominal);
    let expect = Expect {
        width: args.expect_width,
        height: args.expect_height,
        fps: args.expect_fps,
        fps_tol: 0.3,
        format: args.expect_format.clone(),
        max_jitter_ms: args.max_jitter_ms,
        frames: args.frames,
        mode: match (args.expect_placeholder, args.expect_live) {
            (true, _) => Mode::Placeholder,
            (_, true) => Mode::Live,
            _ => Mode::Any,
        },
    };
    let measured = Measured {
        width: cap.width,
        height: cap.height,
        subtype: "NV12".into(),
    };
    let mut errors = validate::validate(&measured, &summary, &expect);
    errors.extend(cap.errors.iter().cloned());
    if cap.tracker.seq_gaps > 0 {
        errors.push(format!("seq_gaps:{}", cap.tracker.seq_gaps));
    }
    if cap.tracker.out_of_order > 0 {
        errors.push(format!("seq_order:{}", cap.tracker.out_of_order));
    }
    if cap.tracker.pts_violations > 0 {
        errors.push(format!("pts_not_monotonic:{}", cap.tracker.pts_violations));
    }
    let mut report = Report::new(
        &cap.device,
        cap.width,
        cap.height,
        "NV12",
        &summary,
        0,
        errors,
    );
    report.seq_gaps = cap.tracker.seq_gaps;
    report.pts_violations = cap.tracker.pts_violations;
    let code = report.exit_code();
    finish(args, report, code)
}
