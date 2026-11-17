//! Vídeo do mock: access units Annex-B, flags e PTS.

use std::io;
use std::ops::Range;
use std::path::Path;

use lc_testkit::annexb::{nal_types, split_access_units};

/// `ptsUs` do quadro `index` a `fps` quadros/s (`index × 1e6 / fps`).
#[must_use]
pub fn pts_for_frame(index: u64, fps: u32) -> u64 {
    index * 1_000_000 / u64::from(fps)
}

/// Flags do quadro: `1` = IDR, `+2` = o AU contém SPS **e** PPS.
#[must_use]
pub fn flags_from_au(au: &[u8]) -> u8 {
    let nals = nal_types(au);
    let mut flags = 0u8;
    if nals.contains(&5) {
        flags |= 1;
    }
    if nals.contains(&7) && nals.contains(&8) {
        flags |= 2;
    }
    flags
}

/// Seleciona exatamente `percent` posições em cada ciclo de 100 quadros.
#[must_use]
pub fn percentage_selected(index: u64, percent: u8) -> bool {
    let position = index % 100;
    let percent = u64::from(percent.min(100));
    (position + 1) * percent / 100 > position * percent / 100
}

/// Substitui até 32 bytes do primeiro payload VCL, mantendo start code e NAL header.
///
/// Retorna `false` se o AU não tiver payload VCL mutável.
pub fn corrupt_slice_payload(au: &mut [u8]) -> bool {
    let mut search_from = 0;
    while let Some((start, start_code_len)) = find_start_code(au, search_from) {
        let header = start + start_code_len;
        if header >= au.len() {
            return false;
        }
        let end = find_start_code(au, header + 1).map_or(au.len(), |(next, _)| next);
        let nal_type = au[header] & 0x1f;
        if matches!(nal_type, 1 | 5) && header + 1 < end {
            let payload_end = (header + 33).min(end);
            au[header + 1..payload_end].fill(0xff);
            return true;
        }
        search_from = end;
    }
    false
}

fn find_start_code(data: &[u8], from: usize) -> Option<(usize, usize)> {
    let mut index = from;
    while index + 3 <= data.len() {
        if index + 4 <= data.len() && data[index..index + 4] == [0, 0, 0, 1] {
            return Some((index, 4));
        }
        if data[index..index + 3] == [0, 0, 1] {
            return Some((index, 3));
        }
        index += 1;
    }
    None
}

/// Lê o arquivo e separa os access units.
///
/// # Errors
/// Erro de I/O ou arquivo sem nenhum access unit (AUD/NAL 9).
pub fn load_frames(path: &Path) -> io::Result<(Vec<u8>, Vec<Range<usize>>)> {
    let data = std::fs::read(path)?;
    let aus = split_access_units(&data);
    if aus.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            format!("{} não contém access units", path.display()),
        ));
    }
    Ok((data, aus))
}

#[cfg(test)]
mod tests {
    use super::{corrupt_slice_payload, flags_from_au, percentage_selected, pts_for_frame};

    /// UT `pts_progression`: 90 AUs a 30 fps seguem `i * 1e6 / 30`.
    #[test]
    fn pts_progression() {
        let fps = 30;
        for i in 0..90u64 {
            let pts = pts_for_frame(i, fps);
            assert_eq!(pts, i * 1_000_000 / 30);
            // O passo fixo de 33_333 µs acumula até ~i/3 µs de diferença;
            // muito abaixo de um quadro, mas não é igual byte a byte.
            assert!(
                pts.abs_diff(i * 33_333) <= 30,
                "i={i}: {pts} difere do passo fixo"
            );
        }
    }

    /// UT `flags_from_au`: AU com NAL 7,8,5 → `3`; só slice → `0`.
    #[test]
    fn flags_from_au_examples() {
        let with_params = [
            0, 0, 0, 1, 0x09, 0x10, 0, 0, 0, 1, 0x67, 0x11, 0, 0, 0, 1, 0x68, 0x12, 0, 0, 0, 1,
            0x65, 0xAA,
        ];
        assert_eq!(flags_from_au(&with_params), 3);
        let plain = [0, 0, 0, 1, 0x09, 0x30, 0, 0, 0, 1, 0x41, 0xCC];
        assert_eq!(flags_from_au(&plain), 0);
    }

    #[test]
    fn percentage_selection_is_exact_and_distributed_per_hundred() {
        for (percent, expected) in [(0, 0), (5, 5), (10, 10), (100, 100)] {
            assert_eq!(
                (0..100)
                    .filter(|index| percentage_selected(*index, percent))
                    .count(),
                expected
            );
        }
        assert!(percentage_selected(19, 5));
        assert!(percentage_selected(39, 5));
        assert!(percentage_selected(9, 10));
    }

    #[test]
    fn corruption_preserves_annex_b_and_nal_header() {
        let mut au = [0, 0, 0, 1, 0x09, 0x10, 0, 0, 1, 0x41, 0x12, 0x34, 0x56];
        let original_flags = flags_from_au(&au);
        assert!(corrupt_slice_payload(&mut au));
        assert_eq!(&au[..9], &[0, 0, 0, 1, 0x09, 0x10, 0, 0, 1]);
        assert_eq!(au[9], 0x41);
        assert_eq!(&au[10..], &[0xff, 0xff, 0xff]);
        assert_eq!(flags_from_au(&au), original_flags);
    }

    #[test]
    fn corruption_leaves_aus_without_vcl_unchanged() {
        let mut au = [0, 0, 0, 1, 0x67, 0x12, 0, 0, 1, 0x68, 0x34];
        let original = au;
        assert!(!corrupt_slice_payload(&mut au));
        assert_eq!(au, original);
    }
}
