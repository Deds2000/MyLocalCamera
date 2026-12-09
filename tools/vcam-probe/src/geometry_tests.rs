use super::*;
use crate::pattern::COLORS;

fn yuv(rgb: [f64; 3]) -> [u8; 3] {
    let [r, g, b] = rgb;
    [
        (16.0 + 0.257 * r + 0.504 * g + 0.098 * b).round() as u8,
        (128.0 - 0.148 * r - 0.291 * g + 0.439 * b).round() as u8,
        (128.0 + 0.439 * r - 0.368 * g - 0.071 * b).round() as u8,
    ]
}

/// Quadro 640×360 preto (Y=0, UV=128) com o padrão `order` escrito na região `r`.
fn frame(r: Region, order: [usize; 4], bar_luma: u8) -> Vec<u8> {
    let (w, h) = (640usize, 360usize);
    let mut d = vec![bar_luma; w * h];
    d.extend(std::iter::repeat_n(128u8, w * h / 2));
    let [rx, ry, rw, rh] = r;
    for y in ry..ry + rh {
        for x in rx..rx + rw {
            let q = usize::from(x - rx >= rw / 2) + 2 * usize::from(y - ry >= rh / 2);
            let c = yuv(COLORS[order[q]].1);
            d[y * w + x] = c[0];
            if y % 2 == 0 && x % 2 == 0 {
                let i = w * h + (y / 2) * w + x;
                d[i] = c[1];
                d[i + 1] = c[2];
            }
        }
    }
    d
}

#[test]
fn letterbox_region_and_black_bars() {
    let r = [80, 0, 480, 360];
    let g = check(&frame(r, [0, 1, 2, 3], 0), 640, 360, 640, r).unwrap();
    assert_eq!(
        g,
        FrameGeometry {
            quadrants: Some([0, 1, 2, 3]),
            bars_black: true
        }
    );
    // Barra cinza: violação; região errada: quadrantes errados ou não decodificados.
    assert!(
        !check(&frame(r, [0, 1, 2, 3], 90), 640, 360, 640, r)
            .unwrap()
            .bars_black
    );
    let wrong = check(&frame([0, 0, 640, 360], [2, 0, 3, 1], 0), 640, 360, 640, r).unwrap();
    assert_ne!(wrong.quadrants, Some([0, 1, 2, 3]));
}

#[test]
fn summary_counts() {
    let ok = Some(FrameGeometry {
        quadrants: Some([2, 0, 3, 1]),
        bars_black: true,
    });
    let mirrored = Some(FrameGeometry {
        quadrants: Some([0, 2, 1, 3]),
        bars_black: true,
    });
    let grey_bars = Some(FrameGeometry {
        quadrants: Some([2, 0, 3, 1]),
        bars_black: false,
    });
    let ph = Some(FrameGeometry {
        quadrants: None,
        bars_black: true,
    });
    let s = summarize(
        &[ph, ok, mirrored, grey_bars, ph, None],
        [1, 2, 3, 4],
        [2, 0, 3, 1],
    );
    assert_eq!(
        (
            s.leading_undecoded,
            s.frames_checked,
            s.quadrant_mismatches,
            s.bar_violations,
            s.undecoded_after_start
        ),
        (1, 3, 1, 1, 2)
    );
}

#[test]
fn region_parsing() {
    assert_eq!(parse_region("240,0,1440,1080"), Some([240, 0, 1440, 1080]));
    assert_eq!(parse_region("1,2,3"), None);
    assert_eq!(parse_region("0,0,10,10"), None);
}
