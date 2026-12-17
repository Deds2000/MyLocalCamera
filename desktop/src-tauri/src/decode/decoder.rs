use std::collections::VecDeque;
use std::env;
use std::fmt;
use std::time::Instant;

use super::annexb::{parameter_sets, sps_dimensions};
use super::hw_watch::{HwWatch, hardware_should_fall_back};
use super::mft::{MftDecoder, MftFrame};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodeError(pub(crate) String);

impl fmt::Display for DecodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for DecodeError {}

impl From<String> for DecodeError {
    fn from(value: String) -> Self {
        Self(value)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DecodeEvent {
    RequestKeyframe,
    SoftwareFallback,
    Recovered,
}

/// Contadores agregados de perdas e recuperação; não incluem conteúdo dos quadros.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct DecodeDiagnostics {
    pub submitted_access_units: u64,
    pub decoded_frames: u64,
    pub skipped_until_keyframe: u64,
    pub reconfigurations: u64,
    pub timestamp_gaps: u64,
    pub decode_errors: u64,
    pub keyframe_requests: u64,
    pub corruption_info_enabled: bool,
    pub corruption_status_samples: u64,
    pub corrupt_output_frames: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodedFrame {
    pub data: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub pts_us: u64,
    pub keyframe: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct DecodeTiming {
    pub received: Instant,
    pub decoded: Instant,
}

struct PendingFrame {
    frame: DecodedFrame,
    timing: Option<DecodeTiming>,
}

#[derive(Clone, Copy)]
struct VideoConfig {
    width: u32,
    height: u32,
    fps: u32,
}

pub struct H264Decoder {
    prefer_hw: bool,
    force_sw: bool,
    hw_demoted: bool,
    hw_watch: HwWatch,
    config: Option<VideoConfig>,
    backend: Option<MftDecoder>,
    waiting_for_keyframe: bool,
    restart_on_keyframe: bool,
    parameter_sets: Option<Vec<Vec<u8>>>,
    pending_dimensions: Option<(u32, u32)>,
    keyframe_request_outstanding: bool,
    recovery_pending: bool,
    last_output_pts_us: Option<u64>,
    diagnostics: DecodeDiagnostics,
    diagnostic_au_index: u64,
    events: Vec<DecodeEvent>,
    pending: VecDeque<PendingFrame>,
}

impl H264Decoder {
    pub fn new(prefer_hw: bool) -> Result<Self, DecodeError> {
        Ok(Self {
            prefer_hw,
            force_sw: env::var("LOCALCAMERA_FORCE_SW_DECODE").is_ok_and(|value| value == "1"),
            hw_demoted: false,
            hw_watch: HwWatch::new(Instant::now()),
            config: None,
            backend: None,
            waiting_for_keyframe: true,
            restart_on_keyframe: false,
            parameter_sets: None,
            pending_dimensions: None,
            keyframe_request_outstanding: false,
            recovery_pending: false,
            last_output_pts_us: None,
            diagnostics: DecodeDiagnostics::default(),
            diagnostic_au_index: 0,
            events: Vec::new(),
            pending: VecDeque::new(),
        })
    }

    /// Configura (ou reinicia) o MFT após STREAM_CONFIG ou novo SPS/PPS.
    pub fn configure(&mut self, width: u32, height: u32, fps: u32) -> Result<(), DecodeError> {
        if width == 0
            || height == 0
            || !width.is_multiple_of(2)
            || !height.is_multiple_of(2)
            || fps == 0
        {
            return Err(DecodeError(
                "invalid H.264 stream dimensions or frame rate".into(),
            ));
        }
        let config = VideoConfig { width, height, fps };
        let backend = self.create_backend(config)?;
        self.diagnostics.corruption_info_enabled = backend.corruption_info_enabled();
        self.backend = Some(backend);
        self.diagnostics.reconfigurations += 1;
        self.hw_watch = HwWatch::new(Instant::now());
        self.config = Some(config);
        self.waiting_for_keyframe = true;
        self.restart_on_keyframe = false;
        self.parameter_sets = None;
        self.pending_dimensions = None;
        self.keyframe_request_outstanding = false;
        self.last_output_pts_us = None;
        self.pending.clear();
        Ok(())
    }

    /// Reinicia o MFT mantendo a configuração atual; chamado ao mudar SPS/PPS.
    pub fn restart(&mut self) -> Result<(), DecodeError> {
        let config = self
            .config
            .ok_or_else(|| DecodeError("decoder is not configured".into()))?;
        let backend = self.create_backend(config)?;
        self.diagnostics.corruption_info_enabled = backend.corruption_info_enabled();
        self.backend = Some(backend);
        self.diagnostics.reconfigurations += 1;
        self.hw_watch = HwWatch::new(Instant::now());
        self.waiting_for_keyframe = true;
        self.restart_on_keyframe = false;
        self.pending_dimensions = None;
        self.last_output_pts_us = None;
        self.pending.clear();
        Ok(())
    }

    pub fn send(
        &mut self,
        annexb_au: &[u8],
        keyframe: bool,
        pts_us: u64,
    ) -> Result<Option<DecodedFrame>, DecodeError> {
        self.submit(annexb_au, keyframe, pts_us, None)
            .map(|frame| frame.map(|item| item.frame))
    }

    /// Submits an AU and returns timing only when its output has an exact, real PTS match.
    pub(crate) fn send_timed(
        &mut self,
        annexb_au: &[u8],
        keyframe: bool,
        pts_us: u64,
        received_at: Instant,
    ) -> Result<(Option<DecodedFrame>, Option<DecodeTiming>), DecodeError> {
        self.submit(annexb_au, keyframe, pts_us, Some(received_at))
            .map(|frame| frame.map_or((None, None), |item| (Some(item.frame), item.timing)))
    }

    fn submit(
        &mut self,
        annexb_au: &[u8],
        keyframe: bool,
        pts_us: u64,
        received_at: Option<Instant>,
    ) -> Result<Option<PendingFrame>, DecodeError> {
        self.diagnostic_au_index = self.diagnostic_au_index.saturating_add(1);
        let au_index = self.diagnostic_au_index;
        let diagnostic =
            self.is_hardware_active() && env::var_os("LOCALCAMERA_IT_304_DIAGNOSTIC_AUS").is_some();
        if diagnostic {
            eprintln!("IT-3.04 H264Decoder.send.enter au_index={au_index} pts_us={pts_us}");
        }
        let result = self.send_inner(annexb_au, keyframe, pts_us, received_at, au_index);
        if diagnostic {
            eprintln!("IT-3.04 H264Decoder.send.return au_index={au_index} pts_us={pts_us}");
        }
        result
    }

    fn send_inner(
        &mut self,
        annexb_au: &[u8],
        keyframe: bool,
        pts_us: u64,
        received_at: Option<Instant>,
        au_index: u64,
    ) -> Result<Option<PendingFrame>, DecodeError> {
        if self.config.is_none() || self.backend.is_none() {
            return Err(DecodeError("decoder is not configured".into()));
        }
        let sets = parameter_sets(annexb_au);
        let dimensions = match sps_dimensions(annexb_au) {
            Ok(dimensions) => dimensions,
            Err(error) => return self.note_decode_error(error),
        };
        if !sets.is_empty() {
            let config = self.config.expect("configured decoder");
            let dimensions_changed =
                dimensions.is_some_and(|(w, h)| (w, h) != (config.width, config.height));
            let sets_changed = self
                .parameter_sets
                .as_ref()
                .is_some_and(|previous| *previous != sets);
            if self.parameter_sets.is_none() || (dimensions_changed && !sets_changed) {
                if dimensions_changed {
                    self.configure(
                        dimensions.expect("dimension change").0,
                        dimensions.expect("dimension change").1,
                        config.fps,
                    )?;
                }
                self.parameter_sets = Some(sets);
            } else if sets_changed {
                let new_sets = sets;
                let next_size = dimensions.unwrap_or((config.width, config.height));
                if keyframe {
                    self.configure(next_size.0, next_size.1, config.fps)?;
                    self.parameter_sets = Some(new_sets);
                    self.waiting_for_keyframe = false;
                } else {
                    self.parameter_sets = Some(new_sets);
                    self.pending_dimensions = dimensions;
                    self.waiting_for_keyframe = true;
                    self.restart_on_keyframe = true;
                    self.request_keyframe_once();
                    return Ok(None);
                }
            }
        }
        if self.waiting_for_keyframe {
            if !keyframe {
                self.diagnostics.skipped_until_keyframe += 1;
                return Ok(self.pending.pop_front());
            }
            if let Some((width, height)) = self.pending_dimensions.take() {
                let config = self.config.expect("configured decoder");
                let sets = self.parameter_sets.take();
                self.configure(width, height, config.fps)?;
                self.parameter_sets = sets;
            } else if self.restart_on_keyframe {
                self.restart()?;
            }
            self.waiting_for_keyframe = false;
        }

        self.diagnostics.submitted_access_units += 1;
        let result = self.backend.as_mut().expect("configured backend").decode(
            annexb_au,
            pts_us,
            keyframe,
            au_index,
            received_at,
        );
        match &result {
            Ok(frames) => self.hw_watch.record_input(frames.len(), Instant::now()),
            Err(_) => self.hw_watch.record_error(),
        }
        let fall_back = self.is_hardware_active()
            && hardware_should_fall_back(&self.hw_watch.snapshot(Instant::now()));
        if fall_back {
            drop(result);
            return self.fall_back_to_software();
        }
        match result {
            Ok(frames) => {
                self.process_frames(frames);
                let decoded = self.pending.pop_front();
                if decoded.is_some() && self.recovery_pending {
                    self.events.push(DecodeEvent::Recovered);
                    self.recovery_pending = false;
                }
                Ok(decoded)
            }
            Err(error) => self.note_decode_error(error),
        }
    }

    pub fn take_events(&mut self) -> Vec<DecodeEvent> {
        std::mem::take(&mut self.events)
    }

    pub fn diagnostics(&self) -> DecodeDiagnostics {
        self.diagnostics
    }

    pub fn flush(&mut self) -> Result<Vec<DecodedFrame>, DecodeError> {
        self.config
            .ok_or_else(|| DecodeError("decoder is not configured".into()))?;
        let backend = self
            .backend
            .as_mut()
            .ok_or_else(|| DecodeError("decoder is not configured".into()))?;
        let drained = backend.drain()?;
        self.process_frames(drained);
        Ok(self.pending.drain(..).map(|item| item.frame).collect())
    }

    pub fn is_hardware_active(&self) -> bool {
        self.backend.as_ref().is_some_and(MftDecoder::is_hardware)
    }

    fn create_backend(&mut self, config: VideoConfig) -> Result<MftDecoder, DecodeError> {
        if self.prefer_hw && !self.hw_demoted {
            if self.force_sw {
                self.events.push(DecodeEvent::SoftwareFallback);
            } else {
                match MftDecoder::new(config.width, config.height, config.fps, true) {
                    Ok(backend) => return Ok(backend),
                    Err(_) => self.events.push(DecodeEvent::SoftwareFallback),
                }
            }
        }
        MftDecoder::new(config.width, config.height, config.fps, false)
    }

    /// O MFT de GPU parou de produzir quadros ou falhou repetidamente: recria o
    /// decoder em software e pede um keyframe para o preview nunca congelar.
    fn fall_back_to_software(&mut self) -> Result<Option<PendingFrame>, DecodeError> {
        tracing::warn!(
            code = "hw_decode_stalled",
            "hardware decoder stalled; switching to software"
        );
        self.hw_demoted = true;
        let config = self
            .config
            .ok_or_else(|| DecodeError("decoder is not configured".into()))?;
        self.backend = Some(MftDecoder::new(
            config.width,
            config.height,
            config.fps,
            false,
        )?);
        self.diagnostics.reconfigurations += 1;
        self.waiting_for_keyframe = true;
        self.restart_on_keyframe = false;
        self.pending.clear();
        self.last_output_pts_us = None;
        self.hw_watch = HwWatch::new(Instant::now());
        self.events.push(DecodeEvent::SoftwareFallback);
        self.keyframe_request_outstanding = false;
        self.request_keyframe_once();
        Ok(None)
    }

    fn request_keyframe_once(&mut self) {
        if !self.keyframe_request_outstanding {
            self.events.push(DecodeEvent::RequestKeyframe);
            self.keyframe_request_outstanding = true;
            self.diagnostics.keyframe_requests += 1;
        }
    }

    fn process_frames(&mut self, frames: Vec<MftFrame>) {
        self.diagnostics.decoded_frames += frames.len() as u64;
        let fps = self.config.expect("configured decoder").fps;
        let frame_interval = 1_000_000u64 / fps as u64;
        for frame in frames {
            if let Some(corrupt) = frame.corruption {
                self.diagnostics.corruption_status_samples += 1;
                if corrupt {
                    self.diagnostics.corrupt_output_frames += 1;
                    self.waiting_for_keyframe = true;
                    self.restart_on_keyframe = true;
                    self.recovery_pending = true;
                    self.request_keyframe_once();
                    self.pending.clear();
                    if let Some(backend) = self.backend.as_mut() {
                        backend.invalidate_timing();
                    }
                    self.last_output_pts_us = Some(frame.pts_us);
                    break;
                }
            }
            let timestamp_gap = self.last_output_pts_us.is_some_and(|last| {
                frame.pts_us > last.saturating_add(frame_interval + frame_interval / 2)
            });
            if timestamp_gap && !frame.keyframe {
                self.diagnostics.timestamp_gaps += 1;
                self.waiting_for_keyframe = true;
                self.restart_on_keyframe = true;
                self.recovery_pending = true;
                self.request_keyframe_once();
                self.pending.clear();
                if let Some(backend) = self.backend.as_mut() {
                    backend.invalidate_timing();
                }
                self.last_output_pts_us = Some(frame.pts_us);
                break;
            }
            self.last_output_pts_us = Some(frame.pts_us);
            self.pending.push_back(PendingFrame {
                frame: DecodedFrame {
                    data: frame.data,
                    width: frame.width,
                    height: frame.height,
                    pts_us: frame.pts_us,
                    keyframe: frame.keyframe,
                },
                timing: frame.timing,
            });
        }
        if let Some(frame) = self.pending.back() {
            self.config = Some(VideoConfig {
                width: frame.frame.width,
                height: frame.frame.height,
                fps,
            });
            self.keyframe_request_outstanding = false;
        }
    }

    fn note_decode_error<T>(&mut self, error: DecodeError) -> Result<T, DecodeError> {
        self.diagnostics.decode_errors += 1;
        self.waiting_for_keyframe = true;
        self.restart_on_keyframe = true;
        self.recovery_pending = true;
        self.pending.clear();
        if let Some(backend) = self.backend.as_mut() {
            backend.invalidate_timing();
        }
        self.request_keyframe_once();
        Err(error)
    }
}
