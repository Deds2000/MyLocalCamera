use desktop_lib::compose::{self, Fit, OUTPUT_BYTES, OUTPUT_HEIGHT, OUTPUT_WIDTH};

fn pattern(w: usize, h: usize) -> Vec<u8> {
    let mut data = vec![128; w * h * 3 / 2];
    for y in 0..h {
        for x in 0..w {
            data[y * w + x] = match (x >= w / 2, y >= h / 2) {
                (false, false) => 32,
                (true, false) => 80,
                (false, true) => 150,
                (true, true) => 220,
            };
        }
    }
    let uv = w * h;
    for y in (0..h).step_by(2) {
        for x in (0..w).step_by(2) {
            let i = uv + y / 2 * w + x;
            data[i] = (40 + (x * 3 + y) % 170) as u8;
            data[i + 1] = (210 - (x + y * 2) % 160) as u8;
        }
    }
    for &(x, y, v) in &[
        (0, 0, 11),
        (w - 1, 0, 22),
        (0, h - 1, 33),
        (w - 1, h - 1, 44),
        (w / 2, h / 2, 55),
    ] {
        data[y * w + x] = v;
    }
    data
}

// Independent per-pixel reference, derived directly from the documented
// destination-to-source nearest-neighbor rule. It does not call production helpers.
fn reference(src: &[u8], w: usize, h: usize, rot: u16, mirror: bool, fit: Fit) -> Vec<u8> {
    let (sw, sh) = if rot.is_multiple_of(180) {
        (w, h)
    } else {
        (h, w)
    };
    let width_limited = OUTPUT_WIDTH * sh <= OUTPUT_HEIGHT * sw;
    let by_width = match fit {
        Fit::Contain => width_limited,
        Fit::Cover => !width_limited,
    };
    let (scaled_w, scaled_h) = if by_width {
        (OUTPUT_WIDTH, (sh * OUTPUT_WIDTH / sw).max(1))
    } else {
        ((sw * OUTPUT_HEIGHT / sh).max(1), OUTPUT_HEIGHT)
    };
    let (rw, rh) = (scaled_w.min(OUTPUT_WIDTH), scaled_h.min(OUTPUT_HEIGHT));
    let ox = (OUTPUT_WIDTH - rw) / 2;
    let oy = (OUTPUT_HEIGHT - rh) / 2;
    let crop_x = scaled_w.saturating_sub(OUTPUT_WIDTH) / 2;
    let crop_y = scaled_h.saturating_sub(OUTPUT_HEIGHT) / 2;
    let mut out = vec![128; OUTPUT_BYTES];
    out[..OUTPUT_WIDTH * OUTPUT_HEIGHT].fill(0);

    for dy in 0..rh {
        for dx in 0..rw {
            let scaled_x = dx + crop_x;
            let scaled_x = if mirror {
                scaled_w - 1 - scaled_x
            } else {
                scaled_x
            };
            let rotated_x = scaled_x * sw / scaled_w;
            let rotated_y = (dy + crop_y) * sh / scaled_h;
            let (sx, sy) = match rot {
                0 => (rotated_x, rotated_y),
                90 => (rotated_y, h - 1 - rotated_x),
                180 => (w - 1 - rotated_x, h - 1 - rotated_y),
                270 => (w - 1 - rotated_y, rotated_x),
                _ => unreachable!(),
            };
            out[(oy + dy) * OUTPUT_WIDTH + ox + dx] = src[sy * w + sx];
        }
    }

    // Each destination UV cell samples the top-left luma point it owns, clamped
    // to the visible region when the region starts inside a 2x2 cell.
    for cy in oy / 2..(oy + rh).div_ceil(2) {
        for cx in ox / 2..(ox + rw).div_ceil(2) {
            let dx = (cx * 2).saturating_sub(ox).min(rw - 1);
            let dy = (cy * 2).saturating_sub(oy).min(rh - 1);
            let scaled_x = dx + crop_x;
            let scaled_x = if mirror {
                scaled_w - 1 - scaled_x
            } else {
                scaled_x
            };
            let rotated_x = scaled_x * sw / scaled_w;
            let rotated_y = (dy + crop_y) * sh / scaled_h;
            let (sx, sy) = match rot {
                0 => (rotated_x, rotated_y),
                90 => (rotated_y, h - 1 - rotated_x),
                180 => (w - 1 - rotated_x, h - 1 - rotated_y),
                270 => (w - 1 - rotated_y, rotated_x),
                _ => unreachable!(),
            };
            let si = w * h + (sy / 2) * w + (sx / 2) * 2;
            let di = OUTPUT_WIDTH * OUTPUT_HEIGHT + cy * OUTPUT_WIDTH + cx * 2;
            out[di] = src[si];
            out[di + 1] = src[si + 1];
        }
    }
    out
}

fn hash(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xcbf29ce484222325u64, |h, b| {
        (h ^ u64::from(*b)).wrapping_mul(0x100000001b3)
    })
}

#[test]
fn ut301_golden_48_combinations_match_independent_reference() {
    for &(w, h) in &[(64, 36), (48, 36), (36, 64)] {
        for rot in [0, 90, 180, 270] {
            for mirror in [false, true] {
                for fit in [Fit::Contain, Fit::Cover] {
                    let input = pattern(w, h);
                    let mut actual = vec![0; OUTPUT_BYTES];
                    compose::compose(&input, w as u32, h as u32, rot, mirror, fit, &mut actual)
                        .unwrap();
                    let expected = reference(&input, w, h, rot, mirror, fit);
                    assert_eq!(
                        hash(&actual),
                        hash(&expected),
                        "{w}x{h} rot={rot} mirror={mirror} fit={fit:?}"
                    );
                    for &(x, y) in &[(0, 0), (960, 540), (1919, 1079)] {
                        assert_eq!(actual[y * OUTPUT_WIDTH + x], expected[y * OUTPUT_WIDTH + x]);
                    }
                }
            }
        }
    }
}

#[test]
fn ut305_identity_geometry_copies_the_entire_nv12_frame() {
    let input: Vec<u8> = (0..OUTPUT_BYTES)
        .map(|index| (index.wrapping_mul(37) & 0xff) as u8)
        .collect();
    let mut actual = vec![0; OUTPUT_BYTES];
    let info = compose::compose(
        &input,
        OUTPUT_WIDTH as u32,
        OUTPUT_HEIGHT as u32,
        0,
        false,
        Fit::Contain,
        &mut actual,
    )
    .expect("identity compose succeeds");
    assert_eq!(actual, input);
    assert_eq!(info.region.x, 0);
    assert_eq!(info.region.y, 0);
    assert_eq!(info.region.width, OUTPUT_WIDTH);
    assert_eq!(info.region.height, OUTPUT_HEIGHT);
    assert_eq!(
        (info.scaled_width, info.scaled_height),
        (OUTPUT_WIDTH, OUTPUT_HEIGHT)
    );
    assert_eq!((info.crop_x, info.crop_y), (0, 0));
}

#[test]
fn ut302_hint_and_user_rotations_sum_modulo_360() {
    for hint in [0, 90, 180, 270] {
        for user in [0, 90, 180, 270] {
            let expected = (hint + user) % 360;
            assert_eq!(compose::total_rotation(hint, user).unwrap(), expected);
            let input = pattern(64, 36);
            let mut actual = vec![0; OUTPUT_BYTES];
            compose::compose(
                &input,
                64,
                36,
                compose::total_rotation(hint, user).unwrap(),
                true,
                Fit::Cover,
                &mut actual,
            )
            .unwrap();
            assert_eq!(
                hash(&actual),
                hash(&reference(&input, 64, 36, expected, true, Fit::Cover)),
                "hint={hint} user={user}"
            );
        }
    }
}

#[test]
fn ut303_mirror_is_horizontal_in_rotated_coordinates() {
    let input = pattern(64, 36);
    let mut plain = vec![0; OUTPUT_BYTES];
    let mut flipped = vec![0; OUTPUT_BYTES];
    compose::compose(&input, 64, 36, 90, false, Fit::Contain, &mut plain).unwrap();
    compose::compose(&input, 64, 36, 90, true, Fit::Contain, &mut flipped).unwrap();
    let r = compose::compose(
        &input,
        64,
        36,
        90,
        false,
        Fit::Contain,
        &mut vec![0; OUTPUT_BYTES],
    )
    .unwrap()
    .region;
    for y in r.y..r.y + r.height {
        for x in 0..r.width {
            assert_eq!(
                plain[y * OUTPUT_WIDTH + r.x + x],
                flipped[y * OUTPUT_WIDTH + r.x + r.width - 1 - x]
            );
        }
    }
}

#[test]
fn ut304_4_3_contain_has_centered_equal_side_bars() {
    let input = pattern(48, 36);
    let mut out = vec![0; OUTPUT_BYTES];
    let info = compose::compose(&input, 48, 36, 0, false, Fit::Contain, &mut out).unwrap();
    assert_eq!(info.region.x, 240);
    assert_eq!(info.region.width, 1440);
    assert!(
        out[..OUTPUT_WIDTH * OUTPUT_HEIGHT]
            .as_chunks::<OUTPUT_WIDTH>()
            .0
            .iter()
            .all(|row| row[..240].iter().all(|p| *p == 0) && row[1680..].iter().all(|p| *p == 0))
    );
    assert_eq!(
        hash(&out),
        hash(&reference(&input, 48, 36, 0, false, Fit::Contain))
    );
}
