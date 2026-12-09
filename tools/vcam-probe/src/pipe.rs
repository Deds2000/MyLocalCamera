//! Modo `--pipe`: lê quadros direto do named pipe do desktop e valida o contrato de fio.
//! Formato: cabeçalho LE de 28 bytes {w:u32,h:u32,format:u32=1,seq:u64,pts_us:u64} + NV12 compacto.
use crate::stats::FrameObs;

pub const HEADER_SIZE: usize = 28;
pub const FORMAT_NV12: u32 = 1;
/// Limite defensivo de dimensão (evita alocar com cabeçalho corrompido).
const MAX_DIM: u32 = 8192;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Header {
    pub w: u32,
    pub h: u32,
    pub format: u32,
    pub seq: u64,
    pub pts_us: u64,
}

pub fn parse_header(b: &[u8; HEADER_SIZE]) -> Header {
    let u32_at = |i: usize| u32::from_le_bytes(b[i..i + 4].try_into().unwrap());
    let u64_at = |i: usize| u64::from_le_bytes(b[i..i + 8].try_into().unwrap());
    Header {
        w: u32_at(0),
        h: u32_at(4),
        format: u32_at(8),
        seq: u64_at(12),
        pts_us: u64_at(20),
    }
}

/// Tamanho do payload NV12 compacto; erro se as dimensões forem inválidas.
pub fn payload_len(h: &Header) -> Result<usize, String> {
    if h.format != FORMAT_NV12 {
        return Err(format!("bad_format:{}", h.format));
    }
    if h.w == 0
        || h.h == 0
        || !h.w.is_multiple_of(2)
        || !h.h.is_multiple_of(2)
        || h.w > MAX_DIM
        || h.h > MAX_DIM
    {
        return Err(format!("bad_dims:{}x{}", h.w, h.h));
    }
    Ok(h.w as usize * h.h as usize * 3 / 2)
}

/// Acumula verificações de sequência/pts entre cabeçalhos consecutivos.
#[derive(Debug, Default)]
pub struct SeqTracker {
    last: Option<Header>,
    pub seq_gaps: usize,
    pub out_of_order: usize,
    pub pts_violations: usize,
}

impl SeqTracker {
    pub fn push(&mut self, h: &Header) {
        if let Some(p) = self.last {
            if h.seq <= p.seq {
                self.out_of_order += 1;
            } else {
                self.seq_gaps += (h.seq - p.seq - 1) as usize;
            }
            if h.pts_us <= p.pts_us {
                self.pts_violations += 1;
            }
        }
        self.last = Some(*h);
    }
}

pub struct PipeCapture {
    pub device: String,
    pub width: u32,
    pub height: u32,
    pub obs: Vec<FrameObs>,
    pub tracker: SeqTracker,
    pub errors: Vec<String>,
}

#[cfg(not(windows))]
pub fn capture(_pipe: &str, _frames: usize, _w: u32, _h: u32) -> Result<PipeCapture, String> {
    Err("unsupported_platform".into())
}

#[cfg(windows)]
pub fn capture(pipe: &str, frames: usize, _exp_w: u32, _exp_h: u32) -> Result<PipeCapture, String> {
    use std::hash::{Hash, Hasher};
    use std::io::Read;
    use std::os::windows::fs::OpenOptionsExt;
    use std::time::{Duration, Instant};

    const GENERIC_READ: u32 = 0x8000_0000;
    const SECURITY_SQOS_PRESENT: u32 = 0x0010_0000;
    const SECURITY_IDENTIFICATION: u32 = 0x0001_0000;
    const ERROR_FILE_NOT_FOUND: i32 = 2;
    const ERROR_PIPE_BUSY: i32 = 231;

    // Abre com paridade com a DLL: leitura apenas, nível de identificação.
    let start = Instant::now();
    let mut f = loop {
        let r = std::fs::OpenOptions::new()
            .access_mode(GENERIC_READ)
            .security_qos_flags(SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION)
            .open(pipe);
        match r {
            Ok(f) => break f,
            Err(e)
                if matches!(
                    e.raw_os_error(),
                    Some(ERROR_PIPE_BUSY | ERROR_FILE_NOT_FOUND)
                ) =>
            {
                if start.elapsed() > Duration::from_secs(60) {
                    return Err(format!(
                        "pipe_unavailable:{}",
                        e.raw_os_error().unwrap_or(0)
                    ));
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            Err(e) => return Err(format!("pipe_open:{}", e.raw_os_error().unwrap_or(-1))),
        }
    };

    let mut cap = PipeCapture {
        device: pipe.to_string(),
        width: 0,
        height: 0,
        obs: Vec::new(),
        tracker: SeqTracker::default(),
        errors: Vec::new(),
    };
    let mut hb = [0u8; HEADER_SIZE];
    let mut buf: Vec<u8> = Vec::new();
    let t0 = Instant::now();
    while cap.obs.len() < frames {
        if f.read_exact(&mut hb).is_err() {
            cap.errors.push("pipe_closed_early".into());
            break;
        }
        let at = t0.elapsed();
        let h = parse_header(&hb);
        let len = match payload_len(&h) {
            Ok(l) => l,
            Err(e) => {
                cap.errors.push(e);
                break;
            }
        };
        buf.resize(len, 0);
        if f.read_exact(&mut buf).is_err() {
            cap.errors.push("payload_truncated".into());
            break;
        }
        if cap.obs.is_empty() {
            (cap.width, cap.height) = (h.w, h.h);
        } else if (h.w, h.h) != (cap.width, cap.height) {
            cap.errors.push(format!("dims_changed:{}x{}", h.w, h.h));
        }
        cap.tracker.push(&h);
        let mut hs = std::collections::hash_map::DefaultHasher::new();
        buf.hash(&mut hs);
        // Tempo de chegada em unidades de 100 ns.
        cap.obs.push(FrameObs {
            ts: (at.as_nanos() / 100) as i64,
            hash: hs.finish(),
        });
    }
    Ok(cap)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bytes(w: u32, h: u32, f: u32, seq: u64, pts: u64) -> [u8; HEADER_SIZE] {
        let mut b = [0u8; HEADER_SIZE];
        b[0..4].copy_from_slice(&w.to_le_bytes());
        b[4..8].copy_from_slice(&h.to_le_bytes());
        b[8..12].copy_from_slice(&f.to_le_bytes());
        b[12..20].copy_from_slice(&seq.to_le_bytes());
        b[20..28].copy_from_slice(&pts.to_le_bytes());
        b
    }

    #[test]
    fn parses_little_endian_header() {
        let h = parse_header(&bytes(1920, 1080, 1, 7, 233_333));
        assert_eq!(
            h,
            Header {
                w: 1920,
                h: 1080,
                format: 1,
                seq: 7,
                pts_us: 233_333
            }
        );
        assert_eq!(payload_len(&h), Ok(1920 * 1080 * 3 / 2));
    }

    #[test]
    fn rejects_bad_format_and_dims() {
        assert!(payload_len(&parse_header(&bytes(1920, 1080, 2, 0, 0)))
            .unwrap_err()
            .starts_with("bad_format"));
        for (w, h) in [(0, 1080), (1921, 1080), (1920, 0), (100_000, 2)] {
            assert!(payload_len(&parse_header(&bytes(w, h, 1, 0, 0)))
                .unwrap_err()
                .starts_with("bad_dims"));
        }
    }

    #[test]
    fn tracker_counts_gaps_order_and_pts() {
        let mut t = SeqTracker::default();
        for (s, p) in [(1, 10), (2, 20), (5, 30), (4, 25), (6, 25)] {
            t.push(&parse_header(&bytes(2, 2, 1, s, p)));
        }
        assert_eq!(t.seq_gaps, 2 + 1); // 2->5 perde 2; 4->6 perde 1
        assert_eq!(t.out_of_order, 1);
        assert_eq!(t.pts_violations, 2);
    }
}
