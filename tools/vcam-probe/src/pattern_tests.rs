use super::*;

fn yuv(rgb: [f64; 3]) -> [u8; 3] {
    let [r, g, b] = rgb;
    [
        (16.0 + 0.257 * r + 0.504 * g + 0.098 * b).round() as u8,
        (128.0 - 0.148 * r - 0.291 * g + 0.439 * b).round() as u8,
        (128.0 + 0.439 * r - 0.368 * g - 0.071 * b).round() as u8,
    ]
}

/// Quadro NV12 sintético do lc-pattern (`order` = cor de cada quadrante), com `pad` bytes por linha.
fn frame(w: usize, h: usize, pad: usize, order: [usize; 4], counter: u16) -> Vec<u8> {
    let stride = w + pad;
    let mut d = vec![0u8; stride * h * 3 / 2];
    for y in 0..h {
        for x in 0..w {
            let q = usize::from(x >= w / 2) + 2 * usize::from(y >= h / 2);
            let c = yuv(COLORS[order[q]].1);
            d[y * stride + x] = c[0];
            if y % 2 == 0 && x % 2 == 0 {
                let i = stride * h + (y / 2) * stride + x;
                d[i] = c[1];
                d[i + 1] = c[2];
            }
        }
    }
    let (bw, bh) = (w / 32, h / 27);
    for bit in 0..16 {
        let v = if counter & (1 << bit) != 0 { 235 } else { 16 };
        for y in 0..bh {
            for x in bit * bw..(bit + 1) * bw {
                d[y * stride + x] = v;
            }
        }
    }
    d
}

#[test]
fn decodes_counter_and_quadrants() {
    let d = decode(&frame(640, 360, 0, [0, 1, 2, 3], 0xA5C3), 640, 360, 640).unwrap();
    assert_eq!(
        d,
        Decoded {
            counter: 0xA5C3,
            quadrants: [0, 1, 2, 3]
        }
    );
    let padded = decode(&frame(640, 360, 64, [3, 2, 1, 0], 7), 640, 360, 704).unwrap();
    assert_eq!(
        padded,
        Decoded {
            counter: 7,
            quadrants: [3, 2, 1, 0]
        }
    );
}

#[test]
fn gray_frame_is_not_pattern() {
    let d = vec![128u8; 640 * 360 * 3 / 2];
    assert_eq!(decode(&d, 640, 360, 640), None);
    assert_eq!(decode(&d[..100], 640, 360, 640), None);
}

#[test]
fn sequence_summary() {
    let ok = [0, 1, 2, 3];
    let f = |c: u16, q: [usize; 4]| {
        Some(Decoded {
            counter: c,
            quadrants: q,
        })
    };
    let frames = vec![
        f(597, ok),
        f(598, ok),
        None, // placeholder no meio não conta
        f(599, ok),
        f(0, ok), // recomeço do laço
        f(1, ok),
        f(1, ok),           // repetido
        f(4, ok),           // pula 2 e 3
        f(2, [1, 0, 3, 2]), // fora de ordem e espelhado
    ];
    let s = summarize(&frames, ok);
    assert_eq!(
        s,
        Summary {
            frames_decoded: 8,
            quadrant_mismatches: 1,
            seq_gaps: 2,
            seq_repeats: 1,
            seq_out_of_order: 1,
            loop_wraps: 1,
            leading_undecoded: 0,
            undecoded_indices: vec![2],
        }
    );
}
