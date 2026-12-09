use std::mem::ManuallyDrop;
use std::ptr;
use std::time::Instant;

use windows::Win32::Media::MediaFoundation::*;

use super::{MftDecoder, MftFrame};
use crate::decode::DecodeError;
use crate::decode::mft_helpers::{copy_nv12, decode_error};

impl MftDecoder {
    pub(super) fn read_output(&mut self) -> Result<Option<MftFrame>, DecodeError> {
        for _ in 0..4 {
            match self.read_output_once() {
                Err(error) if error.0 == "MFT stream changed" => self.negotiate_output_type()?,
                result => return result,
            }
        }
        Err(DecodeError(
            "MFT repeatedly changed output media type".into(),
        ))
    }

    fn read_output_once(&mut self) -> Result<Option<MftFrame>, DecodeError> {
        self.diagnostic_stage("GetOutputStreamInfo.begin");
        let info_result = unsafe { self.transform.GetOutputStreamInfo(0) };
        self.diagnostic_stage("GetOutputStreamInfo.end");
        let info = info_result.map_err(decode_error("query MFT output stream"))?;
        let caller_sample = info.dwFlags
            & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0 as u32
                | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES.0 as u32)
            == 0;
        let sample = if caller_sample {
            self.diagnostic_stage("AllocateOutputSample.begin");
            let sample = self.allocate_output_sample(info.cbSize);
            self.diagnostic_stage("AllocateOutputSample.end");
            Some(sample?)
        } else {
            None
        };
        let mut output = MFT_OUTPUT_DATA_BUFFER {
            dwStreamID: 0,
            pSample: ManuallyDrop::new(sample),
            dwStatus: 0,
            pEvents: ManuallyDrop::new(None),
        };
        let mut status = 0;
        self.diagnostic_stage("ProcessOutput.begin");
        let result = unsafe {
            self.transform
                .ProcessOutput(0, std::slice::from_mut(&mut output), &mut status)
        };
        self.diagnostic_stage("ProcessOutput.end");
        let sample = unsafe { ManuallyDrop::take(&mut output.pSample) };
        drop(unsafe { ManuallyDrop::take(&mut output.pEvents) });
        if let Err(error) = result {
            if error.code() == MF_E_TRANSFORM_NEED_MORE_INPUT {
                return Ok(None);
            }
            if error.code() == MF_E_TRANSFORM_STREAM_CHANGE {
                return Err(DecodeError("MFT stream changed".into()));
            }
            return Err(DecodeError(format!("MFT output failed: {error}")));
        }
        let Some(sample) = sample else {
            return Ok(None);
        };
        self.diagnostic_stage("GetSampleTime.begin");
        let sample_time = unsafe { sample.GetSampleTime() };
        self.diagnostic_stage("GetSampleTime.end");
        let real_sample_time = sample_time.is_ok();
        let pts_ticks = sample_time.unwrap_or(self.last_pts_ticks);
        self.diagnostic_stage("GetCorruptionInfo.begin");
        let corruption_info = unsafe { sample.GetUINT32(&MFSampleExtension_FrameCorruption) };
        self.diagnostic_stage("GetCorruptionInfo.end");
        let keyframe = self.input_keyframes.remove(&pts_ticks).unwrap_or(false);
        let timing = if real_sample_time {
            self.input_timing
                .iter()
                .position(|(pts, _)| *pts == pts_ticks)
                .and_then(|index| self.input_timing.remove(index))
                .map(|(_, received)| crate::decode::decoder::DecodeTiming {
                    received,
                    decoded: Instant::now(),
                })
        } else {
            // A fallback PTS is useful for playback but cannot identify an AU.
            self.invalidate_timing();
            None
        };
        let corruption = corruption_info.ok().map(|value| value != 0);
        self.diagnostic_stage("ConvertToContiguousBuffer.begin");
        let buffer_result = unsafe { sample.ConvertToContiguousBuffer() };
        self.diagnostic_stage("ConvertToContiguousBuffer.end");
        let buffer = buffer_result.map_err(decode_error("get decoded output buffer"))?;
        let mut max_length = 0;
        let mut current_length = 0;
        let mut source = ptr::null_mut();
        self.diagnostic_stage("BufferLock.begin");
        let lock_result = unsafe {
            buffer.Lock(
                &mut source,
                Some(&mut max_length),
                Some(&mut current_length),
            )
        };
        self.diagnostic_stage("BufferLock.end");
        let data = match lock_result {
            Ok(()) => {
                let copy = copy_nv12(
                    source,
                    current_length as usize,
                    self.width,
                    self.height,
                    self.stride,
                    self.display_width,
                    self.display_height,
                );
                self.diagnostic_stage("BufferUnlock.begin");
                let unlock_result = unsafe { buffer.Unlock() };
                self.diagnostic_stage("BufferUnlock.end");
                unlock_result.map_err(decode_error("unlock decoded output buffer"))?;
                copy?
            }
            Err(_) => self.readback_dxgi(&buffer)?,
        };
        Ok(Some(MftFrame {
            data,
            width: self.display_width,
            height: self.display_height,
            pts_us: (pts_ticks.max(0) as u64) / 10,
            keyframe,
            corruption,
            timing,
        }))
    }

    fn negotiate_output_type(&mut self) -> Result<(), DecodeError> {
        for index in 0..32 {
            let media_type = match unsafe { self.transform.GetOutputAvailableType(0, index) } {
                Ok(media_type) => media_type,
                Err(_) => break,
            };
            let subtype = unsafe { media_type.GetGUID(&MF_MT_SUBTYPE) }
                .map_err(decode_error("read changed MFT output subtype"))?;
            if subtype != MFVideoFormat_NV12 {
                continue;
            }
            let size = unsafe { media_type.GetUINT64(&MF_MT_FRAME_SIZE) }
                .map_err(decode_error("read changed MFT output dimensions"))?;
            let width = (size >> 32) as u32;
            let height = size as u32;
            unsafe { self.transform.SetOutputType(0, &media_type, 0) }
                .map_err(decode_error("renegotiate NV12 output type"))?;
            self.stride = unsafe { media_type.GetUINT32(&MF_MT_DEFAULT_STRIDE) }
                .map(|stride| (stride as i32).unsigned_abs() as usize)
                .unwrap_or(width as usize);
            self.width = width;
            self.height = height;
            return Ok(());
        }
        Err(DecodeError(
            "MFT offered no NV12 output type after stream change".into(),
        ))
    }

    fn allocate_output_sample(&self, requested: u32) -> Result<IMFSample, DecodeError> {
        let bytes = self
            .stride
            .saturating_mul(self.height as usize)
            .saturating_mul(3)
            / 2;
        let size = requested.max(u32::try_from(bytes).unwrap_or(u32::MAX));
        let buffer = unsafe { MFCreateMemoryBuffer(size) }
            .map_err(decode_error("allocate output buffer"))?;
        let sample = unsafe { MFCreateSample() }.map_err(decode_error("create output sample"))?;
        unsafe { sample.AddBuffer(&buffer) }.map_err(decode_error("attach output buffer"))?;
        Ok(sample)
    }
}
