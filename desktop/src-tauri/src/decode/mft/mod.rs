use std::collections::{HashMap, VecDeque};
use std::marker::PhantomData;
use std::ptr;
use std::rc::Rc;
use std::sync::OnceLock;
use std::time::Instant;

use windows::Win32::Graphics::Direct3D11::{ID3D11Device, ID3D11DeviceContext};
use windows::Win32::Media::MediaFoundation::*;
use windows::Win32::System::Com::{COINIT_MULTITHREADED, CoInitializeEx};
use windows::core::Interface;

use super::decoder::DecodeError;
use super::mft_helpers::{activate_decoder, create_d3d_device, decode_error, video_type};

mod output;
mod readback;

static MF_STARTED: OnceLock<Result<(), String>> = OnceLock::new();

pub(super) struct MftDecoder {
    transform: IMFTransform,
    width: u32,
    height: u32,
    display_width: u32,
    display_height: u32,
    fps: u32,
    stride: usize,
    hardware: bool,
    corruption_info_enabled: bool,
    device: Option<ID3D11Device>,
    context: Option<ID3D11DeviceContext>,
    input_keyframes: HashMap<i64, bool>,
    input_timing: VecDeque<(i64, Instant)>,
    timing_high_watermark: Option<i64>,
    last_pts_ticks: i64,
    // Must be last: COM interfaces above are released before CoUninitialize.
    _apartment: ComApartment,
}

pub(super) struct MftFrame {
    pub(super) data: Vec<u8>,
    pub(super) width: u32,
    pub(super) height: u32,
    pub(super) pts_us: u64,
    pub(super) keyframe: bool,
    pub(super) corruption: Option<bool>,
    pub(super) timing: Option<super::decoder::DecodeTiming>,
}

struct ComApartment {
    // COM objects must stay on the apartment thread where they were created.
    _thread_affinity: PhantomData<Rc<()>>,
}

impl ComApartment {
    fn enter() -> Result<Self, DecodeError> {
        unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).ok() }
            .map_err(|e| DecodeError(format!("COM initialization failed: {e}")))?;
        Ok(Self {
            _thread_affinity: PhantomData,
        })
    }
}

impl Drop for ComApartment {
    fn drop(&mut self) {
        unsafe { windows::Win32::System::Com::CoUninitialize() };
    }
}

impl MftDecoder {
    pub(super) fn new(
        width: u32,
        height: u32,
        fps: u32,
        hardware: bool,
    ) -> Result<Self, DecodeError> {
        let apartment = ComApartment::enter()?;
        MF_STARTED
            .get_or_init(|| unsafe {
                MFStartup(MF_VERSION, MFSTARTUP_FULL).map_err(|e| e.to_string())
            })
            .clone()
            .map_err(DecodeError)?;

        let (device, context, manager) = if hardware {
            let (device, context) = create_d3d_device()?;
            let mut token = 0;
            let mut manager = None;
            unsafe { MFCreateDXGIDeviceManager(&mut token, &mut manager) }
                .map_err(decode_error("create DXGI device manager"))?;
            let manager =
                manager.ok_or_else(|| DecodeError("DXGI device manager is absent".into()))?;
            unsafe { manager.ResetDevice(&device, token) }
                .map_err(decode_error("reset DXGI device manager"))?;
            (Some(device), Some(context), Some(manager))
        } else {
            (None, None, None)
        };

        let transform = activate_decoder(hardware)?;
        let corruption_info_enabled = unsafe { transform.GetAttributes() }
            .and_then(|attributes| unsafe {
                attributes.SetUINT32(&MF_DISABLE_FRAME_CORRUPTION_INFO, 0)?;
                attributes.GetUINT32(&MF_DISABLE_FRAME_CORRUPTION_INFO)
            })
            .is_ok_and(|value| value == 0);
        // F3-T17: sem CODECAPI_AVLowLatencyMode o MFT H.264 retém dezenas de
        // quadros antes da primeira saída (p95 ~1,17 s recepção→decode no
        // PT-3.06). Best effort: o decoder segue válido se o atributo for
        // recusado. A GPU ficava fora por causa do travamento do IT-3.04, cuja
        // causa era o device D3D11 sem proteção multithread (corrigida em
        // 2026-12-16); sem o atributo a GPU acumulava atraso visível.
        let _ = unsafe { transform.GetAttributes() }
            .and_then(|attributes| unsafe { attributes.SetUINT32(&CODECAPI_AVLowLatencyMode, 1) });
        if let Some(manager) = manager {
            unsafe {
                transform.ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, manager.as_raw() as usize)
            }
            .map_err(decode_error("attach D3D manager to decoder"))?;
        }

        let input = video_type(MFVideoFormat_H264, width, height, fps)?;
        let output = video_type(MFVideoFormat_NV12, width, height, fps)?;
        unsafe { transform.SetInputType(0, &input, 0) }
            .map_err(decode_error("set H.264 input type"))?;
        unsafe { transform.SetOutputType(0, &output, 0) }
            .map_err(decode_error("set NV12 output type"))?;
        unsafe { transform.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0) }
            .map_err(decode_error("begin MFT streaming"))?;
        unsafe { transform.ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0) }
            .map_err(decode_error("start MFT stream"))?;

        let stride = unsafe { transform.GetOutputCurrentType(0) }
            .and_then(|t| unsafe { t.GetUINT32(&MF_MT_DEFAULT_STRIDE) })
            .map(|v| (v as i32).unsigned_abs() as usize)
            .unwrap_or(width as usize);

        Ok(Self {
            transform,
            width,
            height,
            display_width: width,
            display_height: height,
            fps,
            stride,
            hardware,
            corruption_info_enabled,
            device,
            context,
            input_keyframes: HashMap::new(),
            input_timing: VecDeque::with_capacity(64),
            timing_high_watermark: None,
            last_pts_ticks: 0,
            _apartment: apartment,
        })
    }

    pub(super) fn decode(
        &mut self,
        annexb: &[u8],
        pts_us: u64,
        keyframe: bool,
        au_index: u64,
        received_at: Option<Instant>,
    ) -> Result<Vec<MftFrame>, DecodeError> {
        let diagnostic =
            self.hardware && std::env::var_os("LOCALCAMERA_IT_304_DIAGNOSTIC_AUS").is_some();
        if diagnostic {
            eprintln!("IT-3.04 MftDecoder.decode.enter au_index={au_index} pts_us={pts_us}");
        }
        let result = self.decode_inner(annexb, pts_us, keyframe, received_at);
        if diagnostic {
            eprintln!("IT-3.04 MftDecoder.decode.return au_index={au_index} pts_us={pts_us}");
        }
        result
    }

    fn decode_inner(
        &mut self,
        annexb: &[u8],
        pts_us: u64,
        keyframe: bool,
        received_at: Option<Instant>,
    ) -> Result<Vec<MftFrame>, DecodeError> {
        let length = u32::try_from(annexb.len())
            .map_err(|_| DecodeError("access unit exceeds MFT limit".into()))?;
        let buffer = unsafe { MFCreateMemoryBuffer(length) }
            .map_err(decode_error("allocate input buffer"))?;
        let mut destination = ptr::null_mut();
        unsafe { buffer.Lock(&mut destination, None, None) }
            .map_err(decode_error("lock input buffer"))?;
        unsafe { ptr::copy_nonoverlapping(annexb.as_ptr(), destination, annexb.len()) };
        unsafe { buffer.Unlock() }.map_err(decode_error("unlock input buffer"))?;
        unsafe { buffer.SetCurrentLength(length) }
            .map_err(decode_error("set input buffer length"))?;

        let sample = unsafe { MFCreateSample() }.map_err(decode_error("create input sample"))?;
        unsafe { sample.AddBuffer(&buffer) }.map_err(decode_error("attach input buffer"))?;
        let pts_ticks = pts_us.saturating_mul(10).min(i64::MAX as u64) as i64;
        unsafe { sample.SetSampleTime(pts_ticks) }.map_err(decode_error("set input timestamp"))?;
        unsafe { sample.SetSampleDuration((10_000_000u64 / self.fps as u64) as i64) }
            .map_err(decode_error("set input duration"))?;
        self.input_keyframes.insert(pts_ticks, keyframe);
        self.last_pts_ticks = pts_ticks;
        self.diagnostic_stage("ProcessInput.begin");
        let input_result = unsafe { self.transform.ProcessInput(0, &sample, 0) };
        self.diagnostic_stage("ProcessInput.end");
        if let Err(error) = input_result {
            self.input_keyframes.remove(&pts_ticks);
            return Err(decode_error("submit H.264 access unit")(error));
        }
        if self
            .timing_high_watermark
            .is_some_and(|previous| pts_ticks <= previous)
        {
            // Once a PTS has been reused, neither matching output can be attributed.
            self.input_timing.retain(|(pts, _)| *pts != pts_ticks);
        } else {
            self.timing_high_watermark = Some(pts_ticks);
            if let Some(received_at) = received_at {
                if self.input_timing.len() == 64 {
                    self.input_timing.pop_front();
                }
                self.input_timing.push_back((pts_ticks, received_at));
            }
        }

        let mut frames = Vec::new();
        loop {
            match self.read_output() {
                Ok(Some(frame)) => frames.push(frame),
                Ok(None) => break,
                Err(error) => return Err(error),
            }
        }
        Ok(frames)
    }

    pub(super) fn drain(&mut self) -> Result<Vec<MftFrame>, DecodeError> {
        unsafe { self.transform.ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0) }
            .map_err(decode_error("drain MFT"))?;
        let mut frames = Vec::new();
        loop {
            match self.read_output() {
                Ok(Some(frame)) => frames.push(frame),
                Ok(None) => return Ok(frames),
                Err(error) => return Err(error),
            }
        }
    }

    pub(super) fn is_hardware(&self) -> bool {
        self.hardware
    }

    pub(super) fn corruption_info_enabled(&self) -> bool {
        self.corruption_info_enabled
    }

    pub(super) fn invalidate_timing(&mut self) {
        self.input_timing.clear();
    }

    fn diagnostic_stage(&self, stage: &'static str) {
        if self.hardware && std::env::var_os("LOCALCAMERA_IT_304_DIAGNOSTIC_AUS").is_some() {
            let pts_us = self.last_pts_ticks.max(0) as u64 / 10;
            eprintln!("IT-3.04 hardware stage={stage} pts_us={pts_us}");
        }
    }
}
