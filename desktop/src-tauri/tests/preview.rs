#[path = "preview/it301.rs"]
mod it301;
#[path = "preview/it302.rs"]
mod it302;
#[path = "preview/pattern.rs"]
mod pattern;

use desktop_lib::preview::{
    PREVIEW_HEIGHT, PREVIEW_QUEUE_CAPACITY, PREVIEW_WIDTH, PreviewProcessor, PreviewQueue,
};
use image::ImageDecoder;
use image::codecs::jpeg::JpegDecoder;
use std::io::Cursor;

const WIDTH: usize = 1920;
const HEIGHT: usize = 1080;

fn gray_nv12(y_value: u8) -> Vec<u8> {
    let y_bytes = WIDTH * HEIGHT;
    let mut frame = vec![y_value; y_bytes + y_bytes / 2];
    frame[y_bytes..].fill(128);
    frame
}

fn decode_jpeg(data: &[u8]) -> (u32, u32, Vec<u8>) {
    let decoder = JpegDecoder::new(Cursor::new(data)).expect("valid JPEG output");
    let dimensions = decoder.dimensions();
    let byte_count = decoder.total_bytes() as usize;
    let mut decoded = vec![0; byte_count];
    decoder
        .read_image(&mut decoded)
        .expect("decode JPEG pixels");
    (dimensions.0, dimensions.1, decoded)
}

#[test]
fn ut309_preview_queue_is_bounded_and_drops_oldest() {
    let queue = PreviewQueue::new(PREVIEW_QUEUE_CAPACITY);
    for frame in 0..(PREVIEW_QUEUE_CAPACITY + 2) {
        queue.push(frame);
        assert!(queue.len() <= PREVIEW_QUEUE_CAPACITY);
    }
    assert_eq!(queue.len(), PREVIEW_QUEUE_CAPACITY);
    assert_eq!(queue.dropped(), 2);
    assert_eq!(
        (0..PREVIEW_QUEUE_CAPACITY)
            .map(|_| queue.try_pop().expect("queued frame"))
            .collect::<Vec<_>>(),
        vec![2, 3, 4, 5]
    );
    assert_eq!(queue.try_pop(), None);
}

#[test]
fn preview_processor_emits_960x540_jpeg_from_composed_nv12() {
    let black = gray_nv12(16);
    let white = gray_nv12(235);
    let mut processor = PreviewProcessor::with_quality(75);
    let black_jpeg = processor
        .encode_nv12(&black, WIDTH as u32, HEIGHT as u32, 0)
        .expect("encode black frame")
        .to_vec();
    let white_jpeg = processor
        .encode_nv12(&white, WIDTH as u32, HEIGHT as u32, 0)
        .expect("encode white frame")
        .to_vec();

    let (width, height, black_pixels) = decode_jpeg(&black_jpeg);
    assert_eq!(
        (width, height),
        (PREVIEW_WIDTH as u32, PREVIEW_HEIGHT as u32)
    );
    assert!(black_pixels.iter().all(|value| *value <= 3));
    let (_, _, white_pixels) = decode_jpeg(&white_jpeg);
    assert!(white_pixels.iter().all(|value| *value >= 250));
    assert!(!black_jpeg.is_empty() && !white_jpeg.is_empty());
}

#[test]
fn preview_processor_reuses_jpeg_capacity_between_frames() {
    let frame = gray_nv12(96);
    let mut processor = PreviewProcessor::with_quality(75);
    let _ = processor
        .encode_nv12(&frame, WIDTH as u32, HEIGHT as u32, 0)
        .expect("first frame encodes");
    let capacity = processor.jpeg_capacity();
    for rotation in [0, 90, 180, 270] {
        let _ = processor
            .encode_nv12(&frame, WIDTH as u32, HEIGHT as u32, rotation)
            .expect("frame encodes");
        assert_eq!(processor.jpeg_capacity(), capacity);
    }
}
