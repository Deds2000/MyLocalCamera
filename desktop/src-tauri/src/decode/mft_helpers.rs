use std::ptr;
use std::slice;

use windows::Win32::Foundation::HMODULE;
use windows::Win32::Graphics::Direct3D::{D3D_DRIVER_TYPE_HARDWARE, D3D_FEATURE_LEVEL_11_0};
use windows::Win32::Graphics::Direct3D11::{
    D3D11_CREATE_DEVICE_VIDEO_SUPPORT, D3D11_SDK_VERSION, D3D11CreateDevice, ID3D11Device,
    ID3D11DeviceContext, ID3D11Multithread,
};
use windows::Win32::Graphics::Dxgi::IDXGIAdapter;
use windows::Win32::Media::MediaFoundation::*;
use windows::Win32::System::Com::CoTaskMemFree;

use windows::core::Interface;

use super::decoder::DecodeError;

pub(super) fn activate_decoder(hardware: bool) -> Result<IMFTransform, DecodeError> {
    let input = MFT_REGISTER_TYPE_INFO {
        guidMajorType: MFMediaType_Video,
        guidSubtype: MFVideoFormat_H264,
    };
    let output = MFT_REGISTER_TYPE_INFO {
        guidMajorType: MFMediaType_Video,
        guidSubtype: MFVideoFormat_NV12,
    };
    let mut flags = MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_SORTANDFILTER;
    if hardware {
        flags |= MFT_ENUM_FLAG_HARDWARE;
    }
    let mut activations: *mut Option<IMFActivate> = ptr::null_mut();
    let mut count = 0;
    unsafe {
        MFTEnumEx(
            MFT_CATEGORY_VIDEO_DECODER,
            flags,
            Some(&input),
            Some(&output),
            &mut activations,
            &mut count,
        )
    }
    .map_err(decode_error("enumerate H.264 MFTs"))?;
    if count == 0 || activations.is_null() {
        unsafe { CoTaskMemFree(Some(activations.cast())) };
        return Err(DecodeError("no matching H.264 decoder MFT".into()));
    }
    let candidates = unsafe { slice::from_raw_parts_mut(activations, count as usize) };
    let mut last_error = "no matching H.264 decoder MFT".to_owned();
    let mut transform = None;
    for activation in candidates.iter_mut().filter_map(Option::take) {
        match unsafe { activation.ActivateObject::<IMFTransform>() } {
            Ok(candidate) => {
                transform = Some(candidate);
                break;
            }
            Err(error) => last_error = error.to_string(),
        }
    }
    unsafe { CoTaskMemFree(Some(activations.cast())) };
    transform.ok_or(DecodeError(last_error))
}

pub(super) fn video_type(
    subtype: windows::core::GUID,
    width: u32,
    height: u32,
    fps: u32,
) -> Result<IMFMediaType, DecodeError> {
    let media_type =
        unsafe { MFCreateMediaType() }.map_err(decode_error("create MFT media type"))?;
    unsafe { media_type.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video) }
        .map_err(decode_error("set video major type"))?;
    unsafe { media_type.SetGUID(&MF_MT_SUBTYPE, &subtype) }
        .map_err(decode_error("set media subtype"))?;
    unsafe { media_type.SetUINT64(&MF_MT_FRAME_SIZE, ((width as u64) << 32) | height as u64) }
        .map_err(decode_error("set frame size"))?;
    unsafe { media_type.SetUINT64(&MF_MT_FRAME_RATE, ((fps as u64) << 32) | 1) }
        .map_err(decode_error("set frame rate"))?;
    unsafe { media_type.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, (1u64 << 32) | 1) }
        .map_err(decode_error("set pixel aspect ratio"))?;
    unsafe { media_type.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32) }
        .map_err(decode_error("set interlace mode"))?;
    Ok(media_type)
}

pub(super) fn create_d3d_device() -> Result<(ID3D11Device, ID3D11DeviceContext), DecodeError> {
    let mut device = None;
    let mut context = None;
    unsafe {
        D3D11CreateDevice(
            None::<&IDXGIAdapter>,
            D3D_DRIVER_TYPE_HARDWARE,
            HMODULE::default(),
            D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
            Some(&[D3D_FEATURE_LEVEL_11_0]),
            D3D11_SDK_VERSION,
            Some(&mut device),
            None,
            Some(&mut context),
        )
    }
    .map_err(decode_error("create D3D11 video device"))?;
    let device = device.ok_or_else(|| DecodeError("D3D11 device is absent".into()))?;
    // O MFT de GPU usa este device de outras threads; sem proteção multithread
    // o Lock/readback trava ou o driver remove o device (exigido pela MF).
    if let Ok(multithread) = device.cast::<ID3D11Multithread>() {
        let _ = unsafe { multithread.SetMultithreadProtected(true) };
    }
    Ok((
        device,
        context.ok_or_else(|| DecodeError("D3D11 context is absent".into()))?,
    ))
}

pub(super) fn validate_dxgi_output_subresource(
    subresource: u32,
    mip_levels: u32,
    array_size: u32,
) -> Result<(), DecodeError> {
    let Some(subresource_count) = mip_levels.checked_mul(array_size) else {
        return Err(DecodeError("DXGI output subresource count overflow".into()));
    };
    if mip_levels == 0 || array_size == 0 || subresource >= subresource_count {
        return Err(DecodeError(format!(
            "invalid DXGI output subresource {subresource} (array size {array_size}, mip levels {mip_levels})"
        )));
    }
    if !subresource.is_multiple_of(mip_levels) {
        return Err(DecodeError(format!(
            "DXGI output subresource {subresource} is not the base mip (mip levels {mip_levels})"
        )));
    }
    Ok(())
}

pub(super) fn copy_nv12(
    source: *const u8,
    length: usize,
    source_width: u32,
    source_height: u32,
    stride: usize,
    display_width: u32,
    display_height: u32,
) -> Result<Vec<u8>, DecodeError> {
    let source_width = source_width as usize;
    let source_height = source_height as usize;
    let width = display_width as usize;
    let height = display_height as usize;
    let stride = stride.max(source_width);
    if width > source_width
        || height > source_height
        || !width.is_multiple_of(2)
        || !height.is_multiple_of(2)
    {
        return Err(DecodeError("invalid NV12 display aperture".into()));
    }
    let required = stride
        .checked_mul(source_height)
        .and_then(|v| v.checked_add(stride.checked_mul(source_height / 2)?))
        .ok_or_else(|| DecodeError("NV12 buffer size overflow".into()))?;
    if source.is_null() || length < required {
        return Err(DecodeError(format!(
            "short NV12 output buffer: {length} bytes, need {required}"
        )));
    }
    let input = unsafe { slice::from_raw_parts(source, required) };
    let mut output = Vec::with_capacity(width * height * 3 / 2);
    for row in 0..height {
        output.extend_from_slice(&input[row * stride..row * stride + width]);
    }
    let uv_start = stride * source_height;
    for row in 0..height / 2 {
        let start = uv_start + row * stride;
        output.extend_from_slice(&input[start..start + width]);
    }
    Ok(output)
}

pub(super) fn decode_error(
    context: &'static str,
) -> impl FnOnce(windows::core::Error) -> DecodeError {
    move |error| DecodeError(format!("{context}: {error}"))
}

#[cfg(test)]
mod tests {
    use super::validate_dxgi_output_subresource;

    #[test]
    fn accepts_base_mip_in_single_texture() {
        assert!(validate_dxgi_output_subresource(0, 1, 1).is_ok());
    }

    #[test]
    fn accepts_base_mip_in_nonzero_array_slice() {
        // D3D subresource index = mip level + array slice * mip levels.
        assert!(validate_dxgi_output_subresource(2, 2, 3).is_ok());
    }

    #[test]
    fn rejects_non_base_mip() {
        assert!(validate_dxgi_output_subresource(1, 2, 3).is_err());
    }

    #[test]
    fn rejects_out_of_range_and_empty_layouts() {
        assert!(validate_dxgi_output_subresource(6, 2, 3).is_err());
        assert!(validate_dxgi_output_subresource(0, 0, 1).is_err());
        assert!(validate_dxgi_output_subresource(0, 1, 0).is_err());
    }
}
