mod nv12;

pub const OUTPUT_WIDTH: usize = 1920;
pub const OUTPUT_HEIGHT: usize = 1080;
pub const OUTPUT_BYTES: usize = OUTPUT_WIDTH * OUTPUT_HEIGHT * 3 / 2;
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum Fit {
    #[default]
    Contain,
    Cover,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Region {
    pub x: usize,
    pub y: usize,
    pub width: usize,
    pub height: usize,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ComposeInfo {
    pub region: Region,
    pub rotation_deg: u16,
    pub scaled_width: usize,
    pub scaled_height: usize,
    pub crop_x: usize,
    pub crop_y: usize,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ComposeError {
    EmptyInput,
    OddInput,
    InvalidRotation(u16),
    SizeOverflow,
    InputLength { expected: usize, actual: usize },
    OutputLength { expected: usize, actual: usize },
}

impl std::fmt::Display for ComposeError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for ComposeError {}

pub fn total_rotation(hint: u16, user: u16) -> Result<u16, ComposeError> {
    if ![0, 90, 180, 270].contains(&hint) {
        return Err(ComposeError::InvalidRotation(hint));
    }
    if ![0, 90, 180, 270].contains(&user) {
        return Err(ComposeError::InvalidRotation(user));
    }
    Ok((hint + user) % 360)
}

/// Compose tightly packed even-dimension NV12 into the fixed 1920x1080 canvas.
pub fn compose(
    input: &[u8],
    width: u32,
    height: u32,
    rotation_deg: u16,
    mirror: bool,
    fit: Fit,
    output: &mut [u8],
) -> Result<ComposeInfo, ComposeError> {
    nv12::validate(input, width, height, output)?;
    if ![0, 90, 180, 270].contains(&rotation_deg) {
        return Err(ComposeError::InvalidRotation(rotation_deg));
    }
    if width as usize == OUTPUT_WIDTH
        && height as usize == OUTPUT_HEIGHT
        && rotation_deg == 0
        && !mirror
    {
        // This geometry is exactly the identity mapping for either Fit mode.
        // Copying replaces 3.1M per-pixel iterations with one contiguous copy.
        output.copy_from_slice(input);
        return Ok(ComposeInfo {
            region: Region {
                x: 0,
                y: 0,
                width: OUTPUT_WIDTH,
                height: OUTPUT_HEIGHT,
            },
            rotation_deg,
            scaled_width: OUTPUT_WIDTH,
            scaled_height: OUTPUT_HEIGHT,
            crop_x: 0,
            crop_y: 0,
        });
    }
    let (sw, sh) = if rotation_deg.is_multiple_of(180) {
        (width as usize, height as usize)
    } else {
        (height as usize, width as usize)
    };
    let mapping = geometry(sw, sh, fit)?;
    let region = mapping.region;
    let (rw, rh) = (region.width, region.height);
    output[..OUTPUT_WIDTH * OUTPUT_HEIGHT].fill(0);
    output[OUTPUT_WIDTH * OUTPUT_HEIGHT..].fill(128);
    let srcw = width as usize;
    let srch = height as usize;
    let uvbase = OUTPUT_WIDTH * OUTPUT_HEIGHT;
    for dy in 0..rh {
        for dx in 0..rw {
            let x = region.x + dx;
            let y = region.y + dy;
            let (rx, ry) = source_coord(dx, dy, &mapping, sw, sh, mirror);
            let (sx, sy) = rotate_back(rx, ry, srcw, srch, rotation_deg);
            output[y * OUTPUT_WIDTH + x] = nv12::y(input, srcw, sx, sy);
        }
    }
    // Chroma is sampled at each destination 2x2 cell's top-left luma coordinate.
    for cy in (region.y / 2)..((region.y + rh).div_ceil(2)) {
        for cx in (region.x / 2)..((region.x + rw).div_ceil(2)) {
            let dx = (cx * 2).saturating_sub(region.x).min(rw - 1);
            let dy = (cy * 2).saturating_sub(region.y).min(rh - 1);
            let (rx, ry) = source_coord(dx, dy, &mapping, sw, sh, mirror);
            let (sx, sy) = rotate_back(rx, ry, srcw, srch, rotation_deg);
            let (u, v) = nv12::uv_at(input, srcw, srch, sx, sy);
            let at = uvbase + cy * OUTPUT_WIDTH + cx * 2;
            output[at] = u;
            output[at + 1] = v;
        }
    }
    Ok(ComposeInfo {
        region,
        rotation_deg,
        scaled_width: mapping.scaled_width,
        scaled_height: mapping.scaled_height,
        crop_x: mapping.crop_x,
        crop_y: mapping.crop_y,
    })
}

struct Mapping {
    region: Region,
    scaled_width: usize,
    scaled_height: usize,
    crop_x: usize,
    crop_y: usize,
}

fn geometry(sw: usize, sh: usize, fit: Fit) -> Result<Mapping, ComposeError> {
    let (cw, ch) = (OUTPUT_WIDTH, OUTPUT_HEIGHT);
    let width_limited = (cw as u128) * sh as u128 <= (ch as u128) * sw as u128;
    let by_width = match fit {
        Fit::Contain => width_limited,
        Fit::Cover => !width_limited,
    };
    let (scaled_width, scaled_height) = if by_width {
        (
            cw,
            usize::try_from(sh as u128 * cw as u128 / sw as u128)
                .map_err(|_| ComposeError::SizeOverflow)?
                .max(1),
        )
    } else {
        (
            usize::try_from(sw as u128 * ch as u128 / sh as u128)
                .map_err(|_| ComposeError::SizeOverflow)?
                .max(1),
            ch,
        )
    };
    let rw = scaled_width.min(cw);
    let rh = scaled_height.min(ch);
    Ok(Mapping {
        region: Region {
            x: (cw - rw) / 2,
            y: (ch - rh) / 2,
            width: rw,
            height: rh,
        },
        scaled_width,
        scaled_height,
        crop_x: scaled_width.saturating_sub(cw) / 2,
        crop_y: scaled_height.saturating_sub(ch) / 2,
    })
}

fn source_coord(
    dx: usize,
    dy: usize,
    mapping: &Mapping,
    sw: usize,
    sh: usize,
    mirror: bool,
) -> (usize, usize) {
    let scaled_x = dx + mapping.crop_x;
    let scaled_x = if mirror {
        mapping.scaled_width - 1 - scaled_x
    } else {
        scaled_x
    };
    (
        (scaled_x as u128 * sw as u128 / mapping.scaled_width as u128) as usize,
        ((dy + mapping.crop_y) as u128 * sh as u128 / mapping.scaled_height as u128) as usize,
    )
}

fn rotate_back(x: usize, y: usize, w: usize, h: usize, rotation: u16) -> (usize, usize) {
    match rotation {
        0 => (x, y),
        90 => (y, h - 1 - x),
        180 => (w - 1 - x, h - 1 - y),
        270 => (w - 1 - y, x),
        _ => unreachable!(),
    }
}

#[cfg(test)]
mod tests {
    use super::total_rotation;

    #[test]
    fn ut_6_12_total_rotation_is_hint_plus_user_mod_360() {
        for hint in [0u16, 90, 180, 270] {
            for user in [0u16, 90, 180, 270] {
                assert_eq!(total_rotation(hint, user).unwrap(), (hint + user) % 360);
            }
        }
    }
}
