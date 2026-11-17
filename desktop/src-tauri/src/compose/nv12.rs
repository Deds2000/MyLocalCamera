use super::{ComposeError, OUTPUT_BYTES};

pub(super) fn validate(
    input: &[u8],
    width: u32,
    height: u32,
    output: &[u8],
) -> Result<(), ComposeError> {
    if width == 0 || height == 0 {
        return Err(ComposeError::EmptyInput);
    }
    if !width.is_multiple_of(2) || !height.is_multiple_of(2) {
        return Err(ComposeError::OddInput);
    }
    let pixels = (width as usize)
        .checked_mul(height as usize)
        .ok_or(ComposeError::SizeOverflow)?;
    let size = pixels
        .checked_add(pixels / 2)
        .ok_or(ComposeError::SizeOverflow)?;
    if input.len() != size {
        return Err(ComposeError::InputLength {
            expected: size,
            actual: input.len(),
        });
    }
    if output.len() != OUTPUT_BYTES {
        return Err(ComposeError::OutputLength {
            expected: OUTPUT_BYTES,
            actual: output.len(),
        });
    }
    Ok(())
}

#[inline]
pub(super) fn y(input: &[u8], width: usize, x: usize, y: usize) -> u8 {
    input[y * width + x]
}

#[inline]
pub(super) fn uv_at(input: &[u8], width: usize, height: usize, x: usize, y: usize) -> (u8, u8) {
    let index = width * height + (y / 2) * width + (x / 2) * 2;
    (input[index], input[index + 1])
}
