//! IT-4.02: geometria da composição (docs/composition.md) sobre o lc-pattern. Confere a região
//! escrita (quadrantes do padrão, na ordem que a rotação produz) e as barras pretas fora dela
//! (Y baixo, U=V≈128). A faixa do contador gira com a imagem, então aqui ela não é lida.
use crate::pattern::{avg, classify};
use serde::Serialize;

/// Região de saída `x, y, w, h` em pixels.
pub type Region = [usize; 4];

/// Resultado de um quadro.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FrameGeometry {
    /// `None` se algum quadrante não é cor do padrão (placeholder/ilegível).
    pub quadrants: Option<[usize; 4]>,
    /// Todas as barras amostradas estão pretas (ou não há barras).
    pub bars_black: bool,
}

/// Resumo da geometria.
#[derive(Debug, Clone, Default, Serialize, PartialEq)]
pub struct Summary {
    pub region: Region,
    pub frames_checked: usize,
    pub quadrant_mismatches: usize,
    pub bar_violations: usize,
    pub leading_undecoded: usize,
    pub undecoded_after_start: usize,
}

/// Lê "x,y,w,h".
pub fn parse_region(s: &str) -> Option<Region> {
    let v: Vec<usize> = s
        .split(',')
        .map(|p| p.trim().parse().ok())
        .collect::<Option<_>>()?;
    <[usize; 4]>::try_from(v)
        .ok()
        .filter(|r| r[2] >= 64 && r[3] >= 64)
}

fn black_at(y: &[u8], uv: &[u8], stride: usize, x: usize, yy: usize) -> bool {
    let luma = avg(y, stride, x - 4, yy - 4, 8, 1);
    let (cx, cy) = (x / 2 - 2, yy / 2 - 2);
    let u = avg(uv, stride, cx, cy, 4, 2);
    let v = avg(&uv[1..], stride, cx, cy, 4, 2);
    luma <= 24.0 && (u - 128.0).abs() <= 12.0 && (v - 128.0).abs() <= 12.0
}

/// Analisa um quadro NV12 `w×h` contra a região `r`. `None` se a região não cabe ou o buffer é curto.
pub fn check(data: &[u8], w: usize, h: usize, stride: usize, r: Region) -> Option<FrameGeometry> {
    let [rx, ry, rw, rh] = r;
    if stride < w
        || data.len() < stride * h * 3 / 2
        || rx + rw > w
        || ry + rh > h
        || rw < 64
        || rh < 64
    {
        return None;
    }
    let (yp, uvp) = data.split_at(stride * h);
    let mut q = [0usize; 4];
    let mut decoded = true;
    for (i, slot) in q.iter_mut().enumerate() {
        let (cx, cy) = (
            rx + rw / 4 + (i % 2) * rw / 2,
            ry + rh / 4 + (i / 2) * rh / 2,
        );
        let luma = avg(yp, stride, cx - 4, cy - 4, 8, 1);
        let (ux, uy) = (cx / 2 - 2, cy / 2 - 2);
        match classify(
            luma,
            avg(uvp, stride, ux, uy, 4, 2),
            avg(&uvp[1..], stride, ux, uy, 4, 2),
        ) {
            Some(c) => *slot = c,
            None => decoded = false,
        }
    }
    // Centro de cada barra com pelo menos 16 px (esquerda, direita, topo, base).
    let mut points = Vec::new();
    if rx >= 16 {
        points.push((rx / 2, h / 2));
    }
    if w - rx - rw >= 16 {
        points.push((rx + rw + (w - rx - rw) / 2, h / 2));
    }
    if ry >= 16 {
        points.push((w / 2, ry / 2));
    }
    if h - ry - rh >= 16 {
        points.push((w / 2, ry + rh + (h - ry - rh) / 2));
    }
    let bars_black = points
        .iter()
        .all(|(x, y)| black_at(yp, uvp, stride, *x, *y));
    Some(FrameGeometry {
        quadrants: decoded.then_some(q),
        bars_black,
    })
}

/// Resume os quadros (`None` = quadro não analisável, conta como não decodificado).
pub fn summarize(
    frames: &[Option<FrameGeometry>],
    region: Region,
    expected: [usize; 4],
) -> Summary {
    let mut s = Summary {
        region,
        ..Summary::default()
    };
    for f in frames {
        match f.and_then(|g| g.quadrants.map(|q| (q, g.bars_black))) {
            None if s.frames_checked == 0 => s.leading_undecoded += 1,
            None => s.undecoded_after_start += 1,
            Some((q, bars)) => {
                s.frames_checked += 1;
                s.quadrant_mismatches += usize::from(q != expected);
                s.bar_violations += usize::from(!bars);
            }
        }
    }
    s
}

#[cfg(test)]
#[path = "geometry_tests.rs"]
mod tests;
