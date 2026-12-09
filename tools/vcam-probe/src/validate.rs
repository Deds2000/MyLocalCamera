//! Validação pura do contrato de saída contra as expectativas da CLI.
use crate::stats::Summary;

/// Heurística de repetição de quadros (ver `check_mode`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Any,
    /// Espera placeholder: quase todos os quadros idênticos.
    Placeholder,
    /// Espera vídeo vivo: poucos quadros idênticos.
    Live,
}

#[derive(Debug, Clone)]
pub struct Expect {
    pub width: u32,
    pub height: u32,
    pub fps: f64,
    pub fps_tol: f64,
    pub format: String,
    pub max_jitter_ms: f64,
    pub frames: usize,
    pub mode: Mode,
}

/// Medidas do dispositivo necessárias à validação.
#[derive(Debug, Clone)]
pub struct Measured {
    pub width: u32,
    pub height: u32,
    pub subtype: String,
}

/// Heurística: placeholder = repetições >= 95% dos intervalos; live = < 50%.
/// Uma cena estática viva pode ser classificada como placeholder (limitação conhecida).
fn check_mode(s: &Summary, mode: Mode, out: &mut Vec<String>) {
    let intervals = s.frames.saturating_sub(1).max(1) as f64;
    let ratio = s.repeats as f64 / intervals;
    match mode {
        Mode::Any => {}
        Mode::Placeholder if ratio < 0.95 => {
            out.push(format!("not_placeholder:repeat_ratio={ratio:.2}"))
        }
        Mode::Live if ratio >= 0.5 => out.push(format!("not_live:repeat_ratio={ratio:.2}")),
        _ => {}
    }
}

/// Retorna códigos de erro (vazio = aprovado).
pub fn validate(m: &Measured, s: &Summary, e: &Expect) -> Vec<String> {
    let mut out = Vec::new();
    if s.frames < e.frames {
        out.push(format!("frames_short:{}/{}", s.frames, e.frames));
    }
    if (m.width, m.height) != (e.width, e.height) {
        out.push(format!(
            "resolution:{}x{}!={}x{}",
            m.width, m.height, e.width, e.height
        ));
    }
    if !m.subtype.eq_ignore_ascii_case(&e.format) {
        out.push(format!("format:{}!={}", m.subtype, e.format));
    }
    if s.frames >= 2 && (s.fps - e.fps).abs() > e.fps_tol {
        out.push(format!("fps:{:.2}!={:.2}", s.fps, e.fps));
    }
    if s.jitter_ms.max > e.max_jitter_ms {
        out.push(format!(
            "jitter:{:.2}>{:.2}",
            s.jitter_ms.max, e.max_jitter_ms
        ));
    }
    if s.out_of_order > 0 {
        out.push(format!("out_of_order:{}", s.out_of_order));
    }
    if s.dropped_estimate > 0 {
        out.push(format!("dropped:{}", s.dropped_estimate));
    }
    check_mode(s, e.mode, &mut out);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::stats::Dist;

    fn expect() -> Expect {
        Expect {
            width: 1920,
            height: 1080,
            fps: 30.0,
            fps_tol: 0.3,
            format: "NV12".into(),
            max_jitter_ms: 10.0,
            frames: 90,
            mode: Mode::Any,
        }
    }
    fn good() -> (Measured, Summary) {
        (
            Measured {
                width: 1920,
                height: 1080,
                subtype: "NV12".into(),
            },
            Summary {
                frames: 90,
                fps: 30.0,
                jitter_ms: Dist {
                    p50: 0.1,
                    p95: 1.0,
                    max: 2.0,
                },
                ..Summary::default()
            },
        )
    }

    #[test]
    fn passes_when_ok() {
        let (m, s) = good();
        assert!(validate(&m, &s, &expect()).is_empty());
    }

    #[test]
    fn flags_each_violation() {
        let (mut m, mut s) = good();
        m.width = 1280;
        m.subtype = "YUY2".into();
        s.frames = 10;
        s.fps = 25.0;
        s.jitter_ms.max = 50.0;
        s.out_of_order = 1;
        s.dropped_estimate = 2;
        let errs = validate(&m, &s, &expect());
        for p in [
            "frames_short",
            "resolution",
            "format",
            "fps",
            "jitter",
            "out_of_order",
            "dropped",
        ] {
            assert!(
                errs.iter().any(|e| e.starts_with(p)),
                "faltou {p}: {errs:?}"
            );
        }
    }

    #[test]
    fn placeholder_and_live_heuristics() {
        let (m, mut s) = good();
        let mut e = expect();
        s.repeats = 89;
        e.mode = Mode::Placeholder;
        assert!(validate(&m, &s, &e).is_empty());
        e.mode = Mode::Live;
        assert!(validate(&m, &s, &e)
            .iter()
            .any(|x| x.starts_with("not_live")));
        s.repeats = 0;
        assert!(validate(&m, &s, &e).is_empty());
        e.mode = Mode::Placeholder;
        assert!(validate(&m, &s, &e)
            .iter()
            .any(|x| x.starts_with("not_placeholder")));
    }
}
