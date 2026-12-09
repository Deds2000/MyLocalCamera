//! Relatório JSON e códigos de saída.
use crate::stats::{Dist, Summary};
use serde::Serialize;

pub const EXIT_OK: i32 = 0;
pub const EXIT_OTHER: i32 = 1;
pub const EXIT_VALIDATION: i32 = 2;
pub const EXIT_NOT_FOUND_OR_TIMEOUT: i32 = 3;

#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct Report {
    pub device: String,
    pub width: u32,
    pub height: u32,
    pub subtype: String,
    pub frames: usize,
    pub fps: f64,
    pub jitter_ms: Dist,
    pub delta_ms: Dist,
    pub repeats: usize,
    pub out_of_order: usize,
    pub gaps: usize,
    pub dropped_estimate: usize,
    pub delta_std_ms: f64,
    pub segments: Vec<crate::stats::Segment>,
    pub stream_ticks: usize,
    /// Quadros ausentes na sequência do pipe (modo `--pipe`).
    pub seq_gaps: usize,
    /// Violações de pts monotônico (modo `--pipe`).
    pub pts_violations: usize,
    /// lc-pattern (modo câmera); `None` no modo pipe ou em falhas.
    pub pattern: Option<crate::pattern::Summary>,
    /// Geometria (IT-4.02); `None` sem --expect-region.
    pub geometry: Option<crate::geometry::Summary>,
    pub errors: Vec<String>,
    pub pass: bool,
}

impl Report {
    pub fn new(
        device: &str,
        w: u32,
        h: u32,
        subtype: &str,
        s: &Summary,
        ticks: usize,
        errors: Vec<String>,
    ) -> Self {
        Report {
            device: device.to_string(),
            width: w,
            height: h,
            subtype: subtype.to_string(),
            frames: s.frames,
            fps: s.fps,
            jitter_ms: s.jitter_ms,
            delta_ms: s.delta_ms,
            repeats: s.repeats,
            out_of_order: s.out_of_order,
            gaps: s.gaps,
            dropped_estimate: s.dropped_estimate,
            delta_std_ms: s.delta_std_ms,
            segments: s.segments.clone(),
            stream_ticks: ticks,
            seq_gaps: 0,
            pts_violations: 0,
            pattern: None,
            geometry: None,
            pass: errors.is_empty(),
            errors,
        }
    }

    /// Relatório vazio para falhas antes/sem captura (dispositivo ausente, timeout, erro).
    pub fn failure(device: &str, error: String) -> Self {
        Report::new(device, 0, 0, "", &Summary::default(), 0, vec![error])
    }

    pub fn to_json(&self) -> String {
        serde_json::to_string_pretty(self).unwrap_or_else(|_| "{}".into())
    }

    /// Código de saída para um relatório de validação.
    pub fn exit_code(&self) -> i32 {
        if self.pass {
            EXIT_OK
        } else {
            EXIT_VALIDATION
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json_has_contract_fields_and_exit_codes() {
        let ok = Report::new("cam", 1920, 1080, "NV12", &Summary::default(), 0, vec![]);
        let v: serde_json::Value = serde_json::from_str(&ok.to_json()).unwrap();
        for k in [
            "device",
            "width",
            "height",
            "subtype",
            "frames",
            "fps",
            "jitter_ms",
            "repeats",
            "errors",
            "pass",
        ] {
            assert!(v.get(k).is_some(), "falta {k}");
        }
        assert!(v["jitter_ms"].get("p95").is_some());
        assert_eq!(ok.exit_code(), EXIT_OK);
        let bad = Report::failure("cam", "device_not_found".into());
        assert!(!bad.pass);
        assert_eq!(bad.exit_code(), EXIT_VALIDATION);
    }
}
