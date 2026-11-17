use std::ptr;

use windows::Win32::Graphics::Direct3D11::{
    D3D11_CPU_ACCESS_READ, D3D11_MAP_READ, D3D11_TEXTURE2D_DESC, D3D11_USAGE_STAGING, ID3D11Device,
    ID3D11Texture2D,
};
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_NV12;
use windows::Win32::Media::MediaFoundation::{
    IMF2DBuffer2, IMFDXGIBuffer, IMFMediaBuffer, MF2DBuffer_LockFlags_Read,
};
use windows::core::Interface;

use super::MftDecoder;
use crate::decode::DecodeError;
use crate::decode::mft_helpers::{copy_nv12, decode_error, validate_dxgi_output_subresource};

fn device_removed_detail(device: &ID3D11Device) -> String {
    match unsafe { device.GetDeviceRemovedReason() } {
        Ok(()) => "device removal reason: S_OK".into(),
        Err(error) => format!(
            "device removal reason: 0x{:08X} ({error})",
            error.code().0 as u32
        ),
    }
}

impl MftDecoder {
    pub(super) fn readback_dxgi(&self, buffer: &IMFMediaBuffer) -> Result<Vec<u8>, DecodeError> {
        self.diagnostic_stage("readback.begin");
        if let Ok(buffer_2d) = buffer.cast::<IMF2DBuffer2>() {
            let mut scanline = ptr::null_mut();
            let mut pitch = 0;
            let mut base = ptr::null_mut();
            let mut length = 0;
            self.diagnostic_stage("Lock2DSize.begin");
            let lock_result = unsafe {
                buffer_2d.Lock2DSize(
                    MF2DBuffer_LockFlags_Read,
                    &mut scanline,
                    &mut pitch,
                    &mut base,
                    &mut length,
                )
            };
            self.diagnostic_stage("Lock2DSize.end");
            if lock_result.is_ok() {
                let copy = if pitch > 0 {
                    copy_nv12(
                        scanline,
                        length as usize,
                        self.width,
                        self.height,
                        pitch as usize,
                        self.display_width,
                        self.display_height,
                    )
                } else {
                    Err(DecodeError(
                        "negative or zero pitch in DXGI 2D buffer".into(),
                    ))
                };
                self.diagnostic_stage("Unlock2D.begin");
                let unlock_result = unsafe { buffer_2d.Unlock2D() };
                self.diagnostic_stage("Unlock2D.end");
                unlock_result.map_err(decode_error("unlock DXGI 2D buffer"))?;
                if copy.is_ok() {
                    return copy;
                }
            }
        }
        let device = self
            .device
            .as_ref()
            .ok_or_else(|| DecodeError("DXGI output without D3D device".into()))?;
        let context = self
            .context
            .as_ref()
            .ok_or_else(|| DecodeError("DXGI output without D3D context".into()))?;
        let dxgi = buffer
            .cast::<IMFDXGIBuffer>()
            .map_err(decode_error("query DXGI output buffer"))?;
        self.diagnostic_stage("GetSubresourceIndex.begin");
        let subresource_result = unsafe { dxgi.GetSubresourceIndex() };
        self.diagnostic_stage("GetSubresourceIndex.end");
        let source_subresource =
            subresource_result.map_err(decode_error("get DXGI output subresource"))?;
        let mut resource = ptr::null_mut();
        self.diagnostic_stage("GetResource.begin");
        let resource_result = unsafe { dxgi.GetResource(&ID3D11Texture2D::IID, &mut resource) };
        self.diagnostic_stage("GetResource.end");
        resource_result.map_err(decode_error("get decoded D3D texture"))?;
        let texture = unsafe { ID3D11Texture2D::from_raw(resource) };
        let mut desc = D3D11_TEXTURE2D_DESC::default();
        unsafe { texture.GetDesc(&mut desc) };
        if desc.Format != DXGI_FORMAT_NV12 || desc.Width != self.width || desc.Height != self.height
        {
            return Err(DecodeError("unexpected D3D decoder output format".into()));
        }
        let source_mip_levels = desc.MipLevels;
        let source_array_size = desc.ArraySize;
        validate_dxgi_output_subresource(source_subresource, source_mip_levels, source_array_size)?;
        desc.Usage = D3D11_USAGE_STAGING;
        desc.MipLevels = 1;
        desc.ArraySize = 1;
        desc.SampleDesc.Count = 1;
        desc.SampleDesc.Quality = 0;
        desc.BindFlags = 0;
        desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
        desc.MiscFlags = 0;
        let mut staging = None;
        self.diagnostic_stage("CreateTexture2D.begin");
        let staging_result = unsafe { device.CreateTexture2D(&desc, None, Some(&mut staging)) };
        self.diagnostic_stage("CreateTexture2D.end");
        staging_result.map_err(|error| {
            DecodeError(format!(
                "create D3D readback texture {}x{} format={:?} samples={} source_subresource={} source_array_size={} source_mip_levels={}: {error}; {}",
                desc.Width,
                desc.Height,
                desc.Format,
                desc.SampleDesc.Count,
                source_subresource,
                source_array_size,
                source_mip_levels,
                device_removed_detail(device)
            ))
        })?;
        let staging =
            staging.ok_or_else(|| DecodeError("D3D readback texture is absent".into()))?;
        self.diagnostic_stage("CopySubresourceRegion.begin");
        unsafe {
            context.CopySubresourceRegion(&staging, 0, 0, 0, 0, &texture, source_subresource, None)
        };
        self.diagnostic_stage("CopySubresourceRegion.end");
        let mut mapped = Default::default();
        self.diagnostic_stage("Map.begin");
        let map_result = unsafe { context.Map(&staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped)) };
        self.diagnostic_stage("Map.end");
        map_result.map_err(|error| {
            DecodeError(format!(
                "map D3D readback texture: {error}; {}",
                device_removed_detail(device)
            ))
        })?;
        let copy = copy_nv12(
            mapped.pData.cast(),
            mapped.DepthPitch as usize,
            self.width,
            self.height,
            mapped.RowPitch as usize,
            self.display_width,
            self.display_height,
        );
        unsafe { context.Unmap(&staging, 0) };
        self.diagnostic_stage("Unmap.end");
        copy
    }
}
