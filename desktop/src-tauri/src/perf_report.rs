use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::metrics::{DurationMicros, LatencyReport};

mod camera;
pub(crate) use camera::{CameraDiagnostics, render_camera};

const DRAW_TIMESTAMP_CAPACITY: usize = 60;
const SNAPSHOT_START: &str = "<!-- BEGIN F3-T17 runtime snapshot -->";
const SNAPSHOT_END: &str = "<!-- END F3-T17 runtime snapshot -->";

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct PreviewDrawStats {
    pub(crate) fps: Option<f64>,
    pub(crate) interval: Option<DurationMicros>,
    pub(crate) samples: usize,
    pub(crate) receive_to_canvas: Option<DurationMicros>,
    pub(crate) correlated_samples: usize,
    pub(crate) clock_uncertainty_us: Option<u64>,
}

impl PreviewDrawStats {
    pub(crate) fn from_samples(
        timestamps: &[f64],
        receive_to_canvas_us: &[u64],
        clock_uncertainty_us: &[u64],
    ) -> Result<Self, ()> {
        if timestamps.len() > DRAW_TIMESTAMP_CAPACITY
            || timestamps
                .iter()
                .any(|timestamp| !timestamp.is_finite() || *timestamp < 0.0)
            || timestamps.windows(2).any(|pair| pair[1] < pair[0])
            || timestamps.windows(2).any(|pair| {
                let interval_us = (pair[1] - pair[0]) * 1_000.0;
                !interval_us.is_finite() || interval_us > u64::MAX as f64
            })
            || receive_to_canvas_us.len() > timestamps.len()
            || receive_to_canvas_us.len() != clock_uncertainty_us.len()
        {
            return Err(());
        }

        let mut intervals: Vec<u64> = timestamps
            .windows(2)
            .map(|pair| ((pair[1] - pair[0]) * 1_000.0).round() as u64)
            .collect();
        let elapsed_ms = timestamps
            .first()
            .zip(timestamps.last())
            .map(|(first, last)| last - first)
            .unwrap_or_default();
        let fps = (elapsed_ms > 0.0).then(|| (timestamps.len() - 1) as f64 * 1_000.0 / elapsed_ms);
        if fps.is_some_and(|fps| !fps.is_finite() || fps > 1_000.0) {
            return Err(());
        }
        let mut receive_to_canvas = receive_to_canvas_us.to_vec();
        Ok(Self {
            fps,
            interval: percentiles(&mut intervals),
            samples: timestamps.len(),
            receive_to_canvas: percentiles(&mut receive_to_canvas),
            correlated_samples: receive_to_canvas_us.len(),
            clock_uncertainty_us: clock_uncertainty_us.iter().copied().max(),
        })
    }

    fn is_valid(&self) -> bool {
        self.samples <= DRAW_TIMESTAMP_CAPACITY
            && self
                .fps
                .is_none_or(|fps| fps.is_finite() && (0.0..=1_000.0).contains(&fps))
            && self
                .interval
                .is_none_or(|interval| interval.p50 <= interval.p95)
            && self
                .receive_to_canvas
                .is_none_or(|latency| latency.p50 <= latency.p95 && self.correlated_samples > 0)
            && (self.correlated_samples == 0) == self.receive_to_canvas.is_none()
            && self.correlated_samples <= self.samples
            && (self.correlated_samples > 0) == self.clock_uncertainty_us.is_some()
    }
}

pub(crate) fn export(
    docs_dir: Option<PathBuf>,
    app_data_dir: &Path,
    latency: &LatencyReport,
    draw: &PreviewDrawStats,
    camera: &str,
) -> Result<PathBuf, std::io::Error> {
    if !draw.is_valid() {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "invalid preview draw stats",
        ));
    }

    let docs_dir = docs_dir.unwrap_or_else(|| {
        let repo_docs = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../docs");
        if repo_docs.is_dir() {
            repo_docs
        } else {
            tracing::warn!(
                "LOCALCAMERA_DOCS_DIR is unavailable; exporting performance report to app data"
            );
            app_data_dir.join("docs")
        }
    });
    let target = docs_dir.join("perf").join("fase-3.md");
    let parent = target.parent().expect("report path has a parent");
    fs::create_dir_all(parent)?;

    let existing = match fs::read_to_string(&target) {
        Ok(content) => content,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => String::new(),
        Err(error) => return Err(error),
    };
    // A seção de câmera fica dentro dos marcadores: reexportar substitui em vez de acumular.
    let snapshot = render_snapshot(latency, draw)
        .replace(SNAPSHOT_END, &format!("{camera}{SNAPSHOT_END}"));
    let updated = replace_snapshot(&existing, &snapshot)?;
    let temporary = target.with_extension(format!("md.tmp-{}", std::process::id()));
    let write_result = (|| {
        fs::write(&temporary, updated)?;
        fs::rename(&temporary, &target)
    })();
    if write_result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    write_result?;
    Ok(target)
}

fn percentiles(values: &mut [u64]) -> Option<DurationMicros> {
    if values.is_empty() {
        return None;
    }
    values.sort_unstable();
    let rank = |percent: usize| values[(percent * values.len()).div_ceil(100) - 1];
    Some(DurationMicros {
        p50: rank(50),
        p95: rank(95),
    })
}

fn replace_snapshot(existing: &str, snapshot: &str) -> Result<String, std::io::Error> {
    let start = existing.find(SNAPSHOT_START);
    let end = existing.find(SNAPSHOT_END);
    match (start, end) {
        (None, None) => Ok(format!("{}\n\n{snapshot}\n", existing.trim_end())),
        (Some(start), Some(end)) if start < end => {
            let after = end + SNAPSHOT_END.len();
            Ok(format!(
                "{}{snapshot}{}",
                &existing[..start],
                &existing[after..]
            ))
        }
        _ => Err(std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            "incomplete F3-T17 runtime snapshot markers",
        )),
    }
}

fn render_snapshot(latency: &LatencyReport, draw: &PreviewDrawStats) -> String {
    format!(
        "{SNAPSHOT_START}\n\
## F3-T17 — snapshot de métricas locais\n\n\
Janela Rust: **{} amostras** (até 10 min); descartes da fila Rust: **{}**.\n\n\
| Etapa | p50 / p95 |\n\
|---|---:|\n\
| Recepção → decodificação | {} |\n\
| Decodificação → composição | {} |\n\
| Recepção → composição (PT-3.02) | {} |\n\
| Composição → despacho JPEG | {} |\n\
| Recepção → despacho JPEG | {} |\n\n\
FPS Rust por despacho: **{}**.\n\n\
WebView: **{} desenhos**; FPS **{}**; intervalo entre desenhos p50/p95 **{}**.\n\n\
Recepção → canvas (`drawImage`, PT-3.03): **{}** em {} quadros correlacionados; \
incerteza estimada máxima da calibração: **{} µs**. A calibração usa cinco round-trips \
Tauri (meio RTT como estimativa; assimetria pode adicionar viés) e renova a cada 60 s; \
não mede scanout físico.\n\
<!-- END F3-T17 runtime snapshot -->",
        latency.samples,
        latency.drops,
        format_duration(latency.receive_to_decode),
        format_duration(latency.decode_to_compose),
        format_duration(latency.receive_to_compose),
        format_duration(latency.compose_to_send),
        format_duration(latency.receive_to_send),
        format_fps(latency.fps),
        draw.samples,
        format_fps(draw.fps),
        format_duration(draw.interval),
        format_duration(draw.receive_to_canvas),
        draw.correlated_samples,
        format_uncertainty(draw.clock_uncertainty_us),
    )
}

fn format_duration(value: Option<DurationMicros>) -> String {
    value.map_or_else(
        || "sem amostras atribuídas".to_owned(),
        |value| {
            format!(
                "{:.2} ms / {:.2} ms",
                value.p50 as f64 / 1_000.0,
                value.p95 as f64 / 1_000.0
            )
        },
    )
}

fn format_fps(value: Option<f64>) -> String {
    value.map_or_else(|| "indisponível".to_owned(), |fps| format!("{fps:.2}"))
}

fn format_uncertainty(value: Option<u64>) -> String {
    value.map_or_else(|| "indisponível".to_owned(), |micros| micros.to_string())
}

#[cfg(test)]
mod tests {
    use super::camera::{CameraDiagnostics, render_camera};
    use super::{PreviewDrawStats, replace_snapshot};

    #[test]
    fn camera_section_keeps_codes_and_drops_free_text() {
        let camera: CameraDiagnostics = serde_json::from_value(serde_json::json!({
            "rev": 7, "active": "front", "width": 1280, "height": 720, "fps": 30,
            "bitrateKbps": 6000, "bitrateAuto": true,
            "rejections": [
                { "at": 1, "key": "video.fps", "reason": "out_of_range" },
                { "at": 2, "key": "token=abc 192.168.0.9", "reason": "failed" }
            ],
            "bitrateHistoryKbps": [5900, 6010]
        }))
        .unwrap();
        let text = render_camera(&camera, (3, 1));
        assert!(text.contains("video.fps out_of_range"));
        assert!(text.contains("3 enviados, 1 suprimidos"));
        assert!(!text.contains("192.168"));
        assert!(!text.contains("token"));
    }

    #[test]
    fn draw_stats_report_intervals_and_correlated_canvas_latency() {
        let report =
            PreviewDrawStats::from_samples(&[0.0, 10.0, 30.0], &[40_000, 50_000], &[500, 400])
                .unwrap();

        assert_eq!(report.samples, 3);
        assert_eq!(report.interval.unwrap().p50, 10_000);
        assert_eq!(report.interval.unwrap().p95, 20_000);
        assert!((report.fps.unwrap() - 66.666_666_7).abs() < 0.001);
        assert_eq!(report.receive_to_canvas.unwrap().p50, 40_000);
        assert_eq!(report.receive_to_canvas.unwrap().p95, 50_000);
        assert_eq!(report.correlated_samples, 2);
        assert_eq!(report.clock_uncertainty_us, Some(500));
    }

    #[test]
    fn draw_stats_reject_unordered_or_unbounded_timestamps() {
        assert!(PreviewDrawStats::from_samples(&[2.0, 1.0], &[], &[]).is_err());
        assert!(PreviewDrawStats::from_samples(&vec![0.0; 61], &[], &[]).is_err());
        assert!(PreviewDrawStats::from_samples(&[1.0], &[1], &[]).is_err());
    }

    #[test]
    fn snapshot_updates_preserve_unmanaged_report_content() {
        let before = format!(
            "# Existing report\n\n{0}\nold\n{1}\n\nmanual section\n",
            super::SNAPSHOT_START,
            super::SNAPSHOT_END
        );
        let updated = replace_snapshot(
            &before,
            "<!-- BEGIN F3-T17 runtime snapshot -->\nnew\n<!-- END F3-T17 runtime snapshot -->",
        )
        .unwrap();

        assert!(updated.starts_with("# Existing report"));
        assert!(updated.contains("\nnew\n"));
        assert!(updated.ends_with("\n\nmanual section\n"));
    }

    #[test]
    fn export_updates_only_the_generated_section() {
        let directory = tempfile::tempdir().unwrap();
        let docs_dir = directory.path().join("docs");
        let report_path = docs_dir.join("perf/fase-3.md");
        std::fs::create_dir_all(report_path.parent().unwrap()).unwrap();
        std::fs::write(&report_path, "# Existing\n\nHandwritten evidence.\n").unwrap();
        let draw = PreviewDrawStats::from_samples(&[1.0, 34.0], &[33_000], &[200]).unwrap();

        super::export(
            Some(docs_dir),
            directory.path(),
            &crate::metrics::LatencyReport::default(),
            &draw,
            "",
        )
        .unwrap();
        let first = std::fs::read_to_string(&report_path).unwrap();
        super::export(
            Some(directory.path().join("docs")),
            directory.path(),
            &crate::metrics::LatencyReport::default(),
            &draw,
            "",
        )
        .unwrap();
        let second = std::fs::read_to_string(&report_path).unwrap();

        assert!(second.starts_with("# Existing\n\nHandwritten evidence."));
        assert_eq!(
            first
                .matches("<!-- BEGIN F3-T17 runtime snapshot -->")
                .count(),
            1
        );
        assert_eq!(
            second
                .matches("<!-- BEGIN F3-T17 runtime snapshot -->")
                .count(),
            1
        );
    }
}
