use std::time::Instant;

use image::ExtendedColorType;
use image::codecs::jpeg::JpegEncoder;

use crate::compose::{self, Fit, OUTPUT_BYTES, OUTPUT_HEIGHT, OUTPUT_WIDTH};

use super::{PREVIEW_HEIGHT, PREVIEW_WIDTH};

const DEFAULT_JPEG_QUALITY: u8 = 75;
const RGB_BYTES: usize = PREVIEW_WIDTH * PREVIEW_HEIGHT * 3;

pub struct PreviewProcessor {
    /// Servidor da câmera virtual (F4-T04); recebe o canvas já composto.
    #[cfg(windows)]
    vcam: Option<std::sync::Arc<crate::vcam::Vcam>>,
    composed: Vec<u8>,
    rgb: Vec<u8>,
    jpeg: Vec<u8>,
    quality: u8,
    /// F6-T05: ajuste da saída escolhido na UI (Conter = `Fit::Contain`).
    fit: Fit,
}

impl PreviewProcessor {
    pub fn new() -> Self {
        Self::with_quality(DEFAULT_JPEG_QUALITY)
    }

    pub fn with_quality(quality: u8) -> Self {
        Self {
            #[cfg(windows)]
            vcam: crate::vcam::global(),
            composed: vec![0; OUTPUT_BYTES],
            rgb: vec![0; RGB_BYTES],
            jpeg: Vec::with_capacity(32 * 1024),
            quality: quality.clamp(1, 100),
            fit: Fit::Contain,
        }
    }

    pub fn jpeg_capacity(&self) -> usize {
        self.jpeg.capacity()
    }

    /// F6-T05: aplica o ajuste da saída (Conter/Preencher) escolhido na UI.
    pub(super) fn set_fit(&mut self, fit: Fit) {
        self.fit = fit;
    }

    pub fn encode_nv12(
        &mut self,
        data: &[u8],
        width: u32,
        height: u32,
        rotation_hint: u16,
    ) -> Result<&[u8], String> {
        self.encode_presented(data, width, height, rotation_hint, false, None)
            .map(|(jpeg, _)| jpeg)
    }

    fn encode_presented(
        &mut self,
        data: &[u8],
        width: u32,
        height: u32,
        rotation: u16,
        mirror: bool,
        timing: Option<(Instant, Instant)>,
    ) -> Result<(&[u8], Instant), String> {
        compose::compose(
            data,
            width,
            height,
            rotation,
            mirror,
            self.fit,
            &mut self.composed,
        )
        .map_err(|error| error.to_string())?;
        let composed_at = Instant::now();
        // Tap não bloqueante: só copia se houver consumidor conectado.
        #[cfg(windows)]
        if let Some(vcam) = &self.vcam {
            vcam.push_composed(
                &self.composed,
                OUTPUT_WIDTH as u32,
                OUTPUT_HEIGHT as u32,
                timing.map(|t| t.0),
                timing.map(|t| t.1),
                composed_at,
            );
        }

        for y in 0..PREVIEW_HEIGHT {
            for x in 0..PREVIEW_WIDTH {
                let source_x = x * 2;
                let source_y = y * 2;
                let y_value = self.composed[source_y * OUTPUT_WIDTH + source_x];
                let uv = OUTPUT_WIDTH * OUTPUT_HEIGHT + y * OUTPUT_WIDTH + x * 2;
                let (red, green, blue) =
                    bt709_limited_to_rgb(y_value, self.composed[uv], self.composed[uv + 1]);
                let target = (y * PREVIEW_WIDTH + x) * 3;
                self.rgb[target] = red;
                self.rgb[target + 1] = green;
                self.rgb[target + 2] = blue;
            }
        }

        self.jpeg.clear();
        JpegEncoder::new_with_quality(&mut self.jpeg, self.quality)
            .encode(
                &self.rgb,
                PREVIEW_WIDTH as u32,
                PREVIEW_HEIGHT as u32,
                ExtendedColorType::Rgb8,
            )
            .map_err(|error| error.to_string())?;
        Ok((&self.jpeg, composed_at))
    }

    pub fn encode_frame(&mut self, frame: &super::PreviewFrame) -> Result<&[u8], String> {
        self.encode_frame_timed(frame, None).map(|(jpeg, _)| jpeg)
    }

    pub(super) fn encode_frame_timed(
        &mut self,
        frame: &super::PreviewFrame,
        timing: Option<(Instant, Instant)>,
    ) -> Result<(&[u8], Instant), String> {
        let rotation = compose::total_rotation(frame.rotation_hint, frame.user_rotation)
            .map_err(|error| error.to_string())?;
        self.encode_presented(
            &frame.frame.data,
            frame.frame.width,
            frame.frame.height,
            rotation,
            frame.mirror,
            timing,
        )
    }
}

impl Default for PreviewProcessor {
    fn default() -> Self {
        Self::new()
    }
}

fn bt709_limited_to_rgb(y: u8, u: u8, v: u8) -> (u8, u8, u8) {
    let luma = i32::from(y.saturating_sub(16));
    let cb = i32::from(u) - 128;
    let cr = i32::from(v) - 128;
    let channel = |value: i32| value.clamp(0, 255) as u8;
    (
        channel((298 * luma + 459 * cr + 128) >> 8),
        channel((298 * luma - 55 * cb - 136 * cr + 128) >> 8),
        channel((298 * luma + 541 * cb + 128) >> 8),
    )
}
