//! Protocolo do canal da câmera virtual (idêntico ao spike S2,
//! `spikes/s2/pipe-server/src/protocol.rs`).
//!
//! Mensagem (little-endian): cabeçalho de 28 bytes
//! `{w:u32, h:u32, format:u32 (1 = NV12), seq:u64, pts_us:u64}` + payload NV12
//! compacto de `w*h*3/2` bytes.

pub const FORMAT_NV12: u32 = 1;
pub const HEADER_SIZE: usize = 28;
pub const FPS: u64 = 30;
/// Intervalo entre quadros a 30 fps, em microssegundos.
pub const TICK_US: u64 = 1_000_000 / FPS;

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct FrameHeader {
    pub w: u32,
    pub h: u32,
    pub format: u32,
    pub seq: u64,
    pub pts_us: u64,
}

/// Tamanho do payload NV12 compacto; `None` se as dimensões forem inválidas (zero/ímpares).
pub fn nv12_len(w: u32, h: u32) -> Option<usize> {
    if w == 0 || h == 0 || !w.is_multiple_of(2) || !h.is_multiple_of(2) {
        return None;
    }
    (w as usize)
        .checked_mul(h as usize)?
        .checked_mul(3)
        .map(|n| n / 2)
}

pub fn write_header(buf: &mut [u8], h: &FrameHeader) {
    debug_assert_eq!(buf.len(), HEADER_SIZE);
    buf[0..4].copy_from_slice(&h.w.to_le_bytes());
    buf[4..8].copy_from_slice(&h.h.to_le_bytes());
    buf[8..12].copy_from_slice(&h.format.to_le_bytes());
    buf[12..20].copy_from_slice(&h.seq.to_le_bytes());
    buf[20..28].copy_from_slice(&h.pts_us.to_le_bytes());
}

pub fn read_header(buf: &[u8]) -> FrameHeader {
    debug_assert!(buf.len() >= HEADER_SIZE);
    let u32_at = |i: usize| u32::from_le_bytes(buf[i..i + 4].try_into().unwrap());
    let u64_at = |i: usize| u64::from_le_bytes(buf[i..i + 8].try_into().unwrap());
    FrameHeader {
        w: u32_at(0),
        h: u32_at(4),
        format: u32_at(8),
        seq: u64_at(12),
        pts_us: u64_at(20),
    }
}

/// Copia NV12 com stride (planos Y e UV) para NV12 compacto, anexando a `out`.
/// `stride` >= `w`; o plano UV começa em `stride * h` e tem `h/2` linhas.
pub fn append_nv12_strided(out: &mut Vec<u8>, src: &[u8], w: u32, h: u32, stride: usize) -> bool {
    let (wu, hu) = (w as usize, h as usize);
    if nv12_len(w, h).is_none() || stride < wu {
        return false;
    }
    let y_plane = stride * hu;
    let need = y_plane + stride * (hu / 2);
    if src.len() < need {
        return false;
    }
    for row in 0..hu {
        out.extend_from_slice(&src[row * stride..row * stride + wu]);
    }
    for row in 0..hu / 2 {
        let o = y_plane + row * stride;
        out.extend_from_slice(&src[o..o + wu]);
    }
    true
}
