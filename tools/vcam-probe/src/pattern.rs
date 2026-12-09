//! Decodificação do `lc-pattern` (docs/testing.md §4.3) em quadros NV12: quatro quadrantes de cores
//! fixas e, no topo, 16 blocos (w/32 × h/27, ver scripts/make-fixtures.ps1) com o contador do quadro.
use serde::Serialize;

/// Cores do padrão, na ordem sup-esq, sup-dir, inf-esq, inf-dir.
pub const COLORS: [(&str, [f64; 3]); 4] = [
    ("red", [255.0, 0.0, 0.0]),
    ("green", [0.0, 128.0, 0.0]),
    ("blue", [0.0, 0.0, 255.0]),
    ("yellow", [255.0, 255.0, 0.0]),
];
/// Distância RGB máxima para aceitar uma cor (tolera compressão e matriz BT.601/709).
const COLOR_TOLERANCE: f64 = 110.0;

/// Quadro decodificado: contador e cor (índice em `COLORS`) de cada quadrante.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Decoded {
    pub counter: u16,
    pub quadrants: [usize; 4],
}

/// Resumo da sequência do padrão.
#[derive(Debug, Clone, Default, Serialize, PartialEq)]
pub struct Summary {
    /// Quadros com os quatro quadrantes reconhecidos (os demais: placeholder ou ilegível).
    pub frames_decoded: usize,
    /// Quadros reconhecidos com quadrantes fora da ordem esperada (orientação/espelhamento).
    pub quadrant_mismatches: usize,
    /// Contadores pulados entre quadros reconhecidos consecutivos.
    pub seq_gaps: usize,
    /// Contador igual ao anterior (quadro repetido).
    pub seq_repeats: usize,
    /// Contador que volta sem ser recomeço do laço do mock.
    pub seq_out_of_order: usize,
    /// Recomeços do laço da fixture (contador volta a ~0).
    pub loop_wraps: usize,
    /// Quadros não decodificados antes do primeiro quadro do padrão (placeholder da abertura).
    pub leading_undecoded: usize,
    /// Índices (base 0) dos primeiros quadros não decodificados (até 8), para diagnóstico.
    pub undecoded_indices: Vec<usize>,
}

pub(crate) fn avg(data: &[u8], stride: usize, x0: usize, y0: usize, n: usize, step: usize) -> f64 {
    let mut sum = 0.0;
    for dy in 0..n {
        for dx in 0..n {
            sum += f64::from(data[(y0 + dy) * stride + (x0 + dx) * step]);
        }
    }
    sum / (n * n) as f64
}

pub(crate) fn classify(y: f64, u: f64, v: f64) -> Option<usize> {
    let c = 1.164 * (y - 16.0);
    let rgb = [
        c + 1.596 * (v - 128.0),
        c - 0.392 * (u - 128.0) - 0.813 * (v - 128.0),
        c + 2.017 * (u - 128.0),
    ];
    COLORS
        .iter()
        .enumerate()
        .map(|(i, (_, ref_rgb))| {
            let d = (0..3)
                .map(|k| (rgb[k] - ref_rgb[k]).powi(2))
                .sum::<f64>()
                .sqrt();
            (i, d)
        })
        .min_by(|a, b| a.1.total_cmp(&b.1))
        .filter(|(_, d)| *d <= COLOR_TOLERANCE)
        .map(|(i, _)| i)
}

/// Decodifica um quadro NV12 (`stride` = bytes por linha do plano Y). `None` se ilegível.
pub fn decode(data: &[u8], w: usize, h: usize, stride: usize) -> Option<Decoded> {
    if w < 64 || h < 54 || stride < w || data.len() < stride * h * 3 / 2 {
        return None;
    }
    let (y_plane, uv_plane) = data.split_at(stride * h);
    let mut quadrants = [0usize; 4];
    for (q, slot) in quadrants.iter_mut().enumerate() {
        let (cx, cy) = (w / 4 + (q % 2) * w / 2, h / 4 + (q / 2) * h / 2);
        let yv = avg(y_plane, stride, cx - 4, cy - 4, 8, 1);
        // Plano UV intercalado: o pixel de croma (x, y) tem U em y*stride + 2x e V no byte seguinte.
        let (ux, uy) = (cx / 2 - 2, cy / 2 - 2);
        let u = avg(uv_plane, stride, ux, uy, 4, 2);
        let v = avg(&uv_plane[1..], stride, ux, uy, 4, 2);
        *slot = classify(yv, u, v)?;
    }
    let (bw, bh) = (w / 32, h / 27);
    let mut counter = 0u16;
    for bit in 0..16 {
        if avg(y_plane, stride, bit * bw + bw / 2 - 2, bh / 2 - 2, 4, 1) > 128.0 {
            counter |= 1 << bit;
        }
    }
    Some(Decoded { counter, quadrants })
}

/// Resume a sequência; `expected` = índices de cor esperados por quadrante.
pub fn summarize(frames: &[Option<Decoded>], expected: [usize; 4]) -> Summary {
    let mut s = Summary::default();
    let mut prev: Option<u16> = None;
    for (i, f) in frames.iter().enumerate() {
        let Some(d) = f else {
            if s.frames_decoded == 0 {
                s.leading_undecoded += 1;
            }
            if s.undecoded_indices.len() < 8 {
                s.undecoded_indices.push(i);
            }
            continue;
        };
        s.frames_decoded += 1;
        if d.quadrants != expected {
            s.quadrant_mismatches += 1;
        }
        if let Some(p) = prev {
            match d.counter.cmp(&p) {
                std::cmp::Ordering::Equal => s.seq_repeats += 1,
                std::cmp::Ordering::Greater => s.seq_gaps += usize::from(d.counter - p - 1),
                // O mock repete a fixture em laço (--loop): volta a ~0 conta como recomeço.
                std::cmp::Ordering::Less if d.counter <= 5 && p >= 30 => {
                    s.loop_wraps += 1;
                    s.seq_gaps += usize::from(d.counter);
                }
                std::cmp::Ordering::Less => s.seq_out_of_order += 1,
            }
        }
        prev = Some(d.counter);
    }
    s
}

#[cfg(test)]
#[path = "pattern_tests.rs"]
mod tests;
