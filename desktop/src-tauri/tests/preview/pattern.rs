use desktop_lib::preview::{PREVIEW_HEIGHT, PREVIEW_WIDTH};
use image::ImageDecoder;
use image::codecs::jpeg::JpegDecoder;
use std::io::Cursor;

pub fn decode_jpeg(data: &[u8]) -> Result<(u32, u32, Vec<u8>), String> {
    let decoder = JpegDecoder::new(Cursor::new(data)).map_err(|error| error.to_string())?;
    let dimensions = decoder.dimensions();
    let byte_count = decoder.total_bytes() as usize;
    let mut decoded = vec![0; byte_count];
    decoder
        .read_image(&mut decoded)
        .map_err(|error| error.to_string())?;
    Ok((dimensions.0, dimensions.1, decoded))
}

pub fn check_pattern_counter(
    pixels: &[u8],
    width: u32,
    height: u32,
    index: u64,
) -> Result<(), String> {
    if (width, height) != (PREVIEW_WIDTH as u32, PREVIEW_HEIGHT as u32) {
        return Err(format!("unexpected preview dimensions {width}x{height}"));
    }
    if pixels.len() != PREVIEW_WIDTH * PREVIEW_HEIGHT * 3 {
        return Err(format!("unexpected RGB byte count {}", pixels.len()));
    }
    for bit in 0..16u32 {
        let x = ((2 * bit + 1) as usize * PREVIEW_WIDTH) / 64;
        let y = PREVIEW_HEIGHT / 54;
        let at = (y * PREVIEW_WIDTH + x) * 3;
        let white =
            u16::from(pixels[at]) + u16::from(pixels[at + 1]) + u16::from(pixels[at + 2]) > 3 * 128;
        let expected = !(index / (1u64 << bit)).is_multiple_of(2);
        if white != expected {
            return Err(format!(
                "lc-pattern bit {bit} mismatch at AU {index}: RGB={:?}",
                &pixels[at..at + 3]
            ));
        }
    }
    Ok(())
}
