//! Acesso à Media Foundation (somente Windows). Leitura síncrona, sem alterar estado externo.
use crate::stats::FrameObs;

#[derive(Debug)]
pub enum ProbeError {
    NotFound(String),
    Other(String),
}

pub struct DeviceInfo {
    pub name: String,
    pub link: String,
}

pub struct Capture {
    pub device: String,
    pub width: u32,
    pub height: u32,
    pub subtype: String,
    pub obs: Vec<FrameObs>,
    /// lc-pattern decodificado por quadro (`None`: placeholder/ilegível).
    pub pattern: Vec<Option<crate::pattern::Decoded>>,
    /// Geometria por quadro (só com --expect-region).
    pub geometry: Vec<Option<crate::geometry::FrameGeometry>>,
    /// Quantidade de STREAMTICK recebidos.
    pub ticks: usize,
    /// Chegada de cada amostra (µs de QPC, mesmo relógio do `steady_clock` da DLL).
    pub recv_qpc_us: Vec<u64>,
}

#[cfg(not(windows))]
pub fn list() -> Result<Vec<DeviceInfo>, ProbeError> {
    Err(ProbeError::Other("windows_only".into()))
}

#[cfg(not(windows))]
pub fn capture(
    _name: &str,
    _frames: usize,
    _region: Option<crate::geometry::Region>,
    _stop_file: Option<&std::path::Path>,
) -> Result<Capture, ProbeError> {
    Err(ProbeError::Other("windows_only".into()))
}

#[cfg(windows)]
pub use imp::{capture, list};

#[cfg(windows)]
mod imp {
    use super::{Capture, DeviceInfo, ProbeError};
    use crate::stats::{fourcc_name, FrameObs};
    use std::hash::{Hash, Hasher};
    use windows::core::{GUID, PWSTR};
    use windows::Win32::Media::MediaFoundation::*;
    use windows::Win32::System::Com::{
        CoInitializeEx, CoTaskMemFree, CoUninitialize, COINIT_MULTITHREADED,
    };

    fn err<E: std::fmt::Display>(ctx: &str) -> impl FnOnce(E) -> ProbeError + '_ {
        move |e| ProbeError::Other(format!("{ctx}: {e}"))
    }

    /// Inicializa COM e MF; encerra ambos ao sair do escopo.
    struct MfGuard;
    impl MfGuard {
        fn new() -> Result<Self, ProbeError> {
            unsafe {
                CoInitializeEx(None, COINIT_MULTITHREADED)
                    .ok()
                    .map_err(err("CoInitializeEx"))?;
                if let Err(e) = MFStartup(MF_VERSION, MFSTARTUP_FULL) {
                    CoUninitialize();
                    return Err(ProbeError::Other(format!("MFStartup: {e}")));
                }
            }
            Ok(MfGuard)
        }
    }
    impl Drop for MfGuard {
        fn drop(&mut self) {
            unsafe {
                let _ = MFShutdown();
                CoUninitialize();
            }
        }
    }

    unsafe fn get_string(a: &IMFActivate, key: &GUID) -> String {
        let mut p = PWSTR::null();
        let mut len = 0u32;
        if a.GetAllocatedString(key, &mut p, &mut len).is_err() || p.is_null() {
            return String::new();
        }
        let s = p.to_string().unwrap_or_default();
        CoTaskMemFree(Some(p.0 as *const _));
        s
    }

    unsafe fn enum_activates() -> Result<Vec<IMFActivate>, ProbeError> {
        let mut attrs: Option<IMFAttributes> = None;
        MFCreateAttributes(&mut attrs, 1).map_err(err("MFCreateAttributes"))?;
        let attrs = attrs.ok_or_else(|| ProbeError::Other("MFCreateAttributes: null".into()))?;
        attrs
            .SetGUID(
                &MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE,
                &MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID,
            )
            .map_err(err("SetGUID"))?;
        let mut arr: *mut Option<IMFActivate> = std::ptr::null_mut();
        let mut count = 0u32;
        MFEnumDeviceSources(&attrs, &mut arr, &mut count).map_err(err("MFEnumDeviceSources"))?;
        let mut out = Vec::new();
        if !arr.is_null() {
            for slot in std::slice::from_raw_parts_mut(arr, count as usize) {
                if let Some(a) = slot.take() {
                    out.push(a);
                }
            }
            CoTaskMemFree(Some(arr as *const _));
        }
        Ok(out)
    }

    pub fn list() -> Result<Vec<DeviceInfo>, ProbeError> {
        let _g = MfGuard::new()?;
        unsafe {
            // Ativadores vivem num local declarado após o guard: liberados antes de MFShutdown.
            let acts = enum_activates()?;
            let infos: Vec<DeviceInfo> = acts
                .iter()
                .map(|a| DeviceInfo {
                    name: get_string(a, &MF_DEVSOURCE_ATTRIBUTE_FRIENDLY_NAME),
                    link: get_string(a, &MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_SYMBOLIC_LINK),
                })
                .collect();
            drop(acts);
            Ok(infos)
        }
    }

    /// Resolução (largura, altura) e GUID de subtipo do tipo de mídia.
    unsafe fn media_info(t: &IMFMediaType) -> (u32, u32, String) {
        let (w, h) = t
            .GetUINT64(&MF_MT_FRAME_SIZE)
            .map(|v| ((v >> 32) as u32, v as u32))
            .unwrap_or((0, 0));
        let sub = t
            .GetGUID(&MF_MT_SUBTYPE)
            .map(|g| fourcc_name(g.data1))
            .unwrap_or_default();
        (w, h, sub)
    }

    /// `floor(contador * 1e6 / frequência)`, como o `steady_clock` do MSVC; 0 se indisponível.
    fn qpc_us_now() -> u64 {
        use windows::Win32::System::Performance::{
            QueryPerformanceCounter, QueryPerformanceFrequency,
        };
        let (mut c, mut f) = (0i64, 0i64);
        // SAFETY: ponteiros para locais válidos.
        let ok = unsafe {
            QueryPerformanceCounter(&mut c).is_ok() && QueryPerformanceFrequency(&mut f).is_ok()
        };
        if !ok || c < 0 || f <= 0 {
            return 0;
        }
        (c as u128 * 1_000_000 / f as u128) as u64
    }

    pub fn capture(
        name: &str,
        frames: usize,
        region: Option<crate::geometry::Region>,
        stop_file: Option<&std::path::Path>,
    ) -> Result<Capture, ProbeError> {
        let _g = MfGuard::new()?;
        unsafe {
            let needle = name.to_lowercase();
            let act = enum_activates()?
                .into_iter()
                .find(|a| {
                    get_string(a, &MF_DEVSOURCE_ATTRIBUTE_FRIENDLY_NAME)
                        .to_lowercase()
                        .contains(&needle)
                })
                .ok_or_else(|| ProbeError::NotFound(name.to_string()))?;
            let device = get_string(&act, &MF_DEVSOURCE_ATTRIBUTE_FRIENDLY_NAME);
            let source: IMFMediaSource = act.ActivateObject().map_err(err("ActivateObject"))?;
            let reader = MFCreateSourceReaderFromMediaSource(&source, None::<&IMFAttributes>)
                .map_err(err("MFCreateSourceReader"))?;
            let stream = MF_SOURCE_READER_FIRST_VIDEO_STREAM.0 as u32;
            let mut cap = Capture {
                device,
                width: 0,
                height: 0,
                subtype: String::new(),
                obs: Vec::new(),
                pattern: Vec::new(),
                geometry: Vec::new(),
                ticks: 0,
                recv_qpc_us: Vec::new(),
            };

            // Tipo nativo antes de pedir NV12 (reportado se a conversão falhar).
            if let Ok(t) = reader.GetCurrentMediaType(stream) {
                (cap.width, cap.height, cap.subtype) = media_info(&t);
            }
            let want = MFCreateMediaType().map_err(err("MFCreateMediaType"))?;
            want.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)
                .map_err(err("SetGUID"))?;
            want.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_NV12)
                .map_err(err("SetGUID"))?;
            if reader.SetCurrentMediaType(stream, None, &want).is_err() {
                let _ = source.Shutdown();
                return Ok(cap); // sem quadros; a validação acusa o formato
            }
            if let Ok(t) = reader.GetCurrentMediaType(stream) {
                (cap.width, cap.height, cap.subtype) = media_info(&t);
            }

            let max_reads = frames.saturating_mul(10).saturating_add(100);
            for read in 0..max_reads {
                if cap.obs.len() >= frames {
                    break;
                }
                // --stop-file: o harness encerra a captura criando o arquivo (checado a cada 15 leituras).
                if read % 15 == 0 && stop_file.is_some_and(|f| f.exists()) {
                    break;
                }
                let (mut flags, mut ts) = (0u32, 0i64);
                let mut sample: Option<IMFSample> = None;
                reader
                    .ReadSample(
                        stream,
                        0,
                        None,
                        Some(&mut flags),
                        Some(&mut ts),
                        Some(&mut sample),
                    )
                    .map_err(err("ReadSample"))?;
                let recv_us = qpc_us_now();
                if flags & MF_SOURCE_READERF_STREAMTICK.0 as u32 != 0 {
                    cap.ticks += 1;
                }
                if flags & (MF_SOURCE_READERF_ERROR.0 | MF_SOURCE_READERF_ENDOFSTREAM.0) as u32 != 0
                {
                    break;
                }
                if flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED.0 as u32 != 0 {
                    if let Ok(t) = reader.GetCurrentMediaType(stream) {
                        (cap.width, cap.height, cap.subtype) = media_info(&t);
                    }
                }
                let Some(sample) = sample else { continue };
                let buf = sample
                    .ConvertToContiguousBuffer()
                    .map_err(err("ConvertToContiguousBuffer"))?;
                let (mut p, mut len) = (std::ptr::null_mut::<u8>(), 0u32);
                buf.Lock(&mut p, None, Some(&mut len))
                    .map_err(err("Lock"))?;
                let bytes = std::slice::from_raw_parts(p, len as usize);
                let mut h = std::collections::hash_map::DefaultHasher::new();
                bytes.hash(&mut h);
                // Buffer contíguo NV12: len = stride * altura * 3/2.
                let (fw, fh) = (cap.width as usize, cap.height as usize);
                let stride = if fh > 0 && (bytes.len() * 2) % (3 * fh) == 0 {
                    bytes.len() * 2 / (3 * fh)
                } else {
                    fw
                };
                cap.pattern
                    .push(crate::pattern::decode(bytes, fw, fh, stride));
                if let Some(r) = region {
                    cap.geometry
                        .push(crate::geometry::check(bytes, fw, fh, stride, r));
                }
                let _ = buf.Unlock();
                cap.obs.push(FrameObs {
                    ts,
                    hash: h.finish(),
                });
                cap.recv_qpc_us.push(recv_us);
            }
            let _ = source.Shutdown();
            Ok(cap)
        }
    }
}
