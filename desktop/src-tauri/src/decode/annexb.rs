use super::DecodeError;

pub(super) fn parameter_sets(au: &[u8]) -> Vec<Vec<u8>> {
    nal_units(au)
        .into_iter()
        .filter(|nal| {
            nal.first()
                .is_some_and(|header| matches!(header & 0x1f, 7 | 8))
        })
        .map(<[u8]>::to_vec)
        .collect()
}

pub fn sps_dimensions(au: &[u8]) -> Result<Option<(u32, u32)>, DecodeError> {
    let Some(sps) = nal_units(au)
        .into_iter()
        .find(|nal| nal.first().is_some_and(|header| header & 0x1f == 7))
    else {
        return Ok(None);
    };
    parse_sps_dimensions(sps).map(Some)
}

fn nal_units(data: &[u8]) -> Vec<&[u8]> {
    let mut starts = Vec::new();
    let mut i = 0;
    while i + 3 < data.len() {
        if data[i..i + 3] == [0, 0, 1] {
            starts.push((if i > 0 && data[i - 1] == 0 { i - 1 } else { i }, i + 3));
            i += 3;
        } else {
            i += 1;
        }
    }
    starts
        .iter()
        .enumerate()
        .filter_map(|(index, &(_, payload))| {
            let end = starts.get(index + 1).map_or(data.len(), |next| next.0);
            (payload < end).then_some(&data[payload..end])
        })
        .collect()
}

fn parse_sps_dimensions(nal: &[u8]) -> Result<(u32, u32), DecodeError> {
    let mut rbsp = Vec::with_capacity(nal.len());
    let mut zero_count = 0;
    for &byte in nal.iter().skip(1) {
        if zero_count >= 2 && byte == 3 {
            zero_count = 0;
            continue;
        }
        rbsp.push(byte);
        zero_count = if byte == 0 { zero_count + 1 } else { 0 };
    }
    let mut bits = BitReader::new(&rbsp);
    let profile = bits.read_bits(8)? as u8;
    bits.skip(8)?; // constraint flags and reserved bits
    bits.skip(8)?; // level_idc
    bits.read_ue()?; // seq_parameter_set_id

    let mut chroma_format = 1;
    let mut separate_colour_plane = false;
    if matches!(
        profile,
        100 | 110 | 122 | 244 | 44 | 83 | 86 | 118 | 128 | 138 | 139 | 134 | 135
    ) {
        chroma_format = bits.read_ue()?;
        if chroma_format > 3 {
            return Err(DecodeError("invalid H.264 chroma_format_idc".into()));
        }
        if chroma_format == 3 {
            separate_colour_plane = bits.read_bit()?;
        }
        bits.read_ue()?; // bit_depth_luma_minus8
        bits.read_ue()?; // bit_depth_chroma_minus8
        bits.skip(1)?; // qpprime_y_zero_transform_bypass_flag
        if bits.read_bit()? {
            for index in 0..if chroma_format == 3 { 12 } else { 8 } {
                if bits.read_bit()? {
                    skip_scaling_list(&mut bits, if index < 6 { 16 } else { 64 })?;
                }
            }
        }
    }

    bits.read_ue()?; // log2_max_frame_num_minus4
    match bits.read_ue()? {
        0 => {
            bits.read_ue()?;
        }
        1 => {
            bits.skip(1)?;
            bits.read_se()?;
            bits.read_se()?;
            let count = bits.read_ue()?;
            for _ in 0..count {
                bits.read_se()?;
            }
        }
        2 => {}
        _ => return Err(DecodeError("invalid H.264 pic_order_cnt_type".into())),
    }
    bits.read_ue()?; // max_num_ref_frames
    bits.skip(1)?; // gaps_in_frame_num_value_allowed_flag
    let width_mbs = bits.read_ue()?.saturating_add(1);
    let height_map_units = bits.read_ue()?.saturating_add(1);
    let frame_mbs_only = bits.read_bit()?;
    if !frame_mbs_only {
        bits.skip(1)?;
    }
    bits.skip(1)?; // direct_8x8_inference_flag
    let cropping = bits.read_bit()?;
    let (left, right, top, bottom) = if cropping {
        (
            bits.read_ue()?,
            bits.read_ue()?,
            bits.read_ue()?,
            bits.read_ue()?,
        )
    } else {
        (0, 0, 0, 0)
    };

    let coded_width = width_mbs.saturating_mul(16);
    let coded_height = height_map_units
        .saturating_mul(16)
        .saturating_mul(if frame_mbs_only { 1 } else { 2 });
    let chroma_array = if separate_colour_plane {
        0
    } else {
        chroma_format
    };
    let (sub_width, sub_height) = match chroma_array {
        0 => (1, 1),
        1 => (2, 2),
        2 => (2, 1),
        3 => (1, 1),
        _ => return Err(DecodeError("invalid H.264 chroma format".into())),
    };
    let crop_x = if chroma_array == 0 { 1 } else { sub_width };
    let crop_y = sub_height * if frame_mbs_only { 1 } else { 2 };
    let width = coded_width.saturating_sub((left + right).saturating_mul(crop_x));
    let height = coded_height.saturating_sub((top + bottom).saturating_mul(crop_y));
    if width == 0 || height == 0 {
        return Err(DecodeError("invalid H.264 SPS dimensions".into()));
    }
    Ok((width, height))
}

fn skip_scaling_list(bits: &mut BitReader<'_>, size: usize) -> Result<(), DecodeError> {
    let mut last_scale = 8i32;
    let mut next_scale = 8i32;
    for _ in 0..size {
        if next_scale != 0 {
            next_scale = (last_scale + bits.read_se()? + 256) % 256;
        }
        if next_scale != 0 {
            last_scale = next_scale;
        }
    }
    Ok(())
}

struct BitReader<'a> {
    bytes: &'a [u8],
    bit: usize,
}

impl<'a> BitReader<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        Self { bytes, bit: 0 }
    }

    fn read_bit(&mut self) -> Result<bool, DecodeError> {
        if self.bit >= self.bytes.len() * 8 {
            return Err(DecodeError("truncated H.264 SPS".into()));
        }
        let value = self.bytes[self.bit / 8] & (0x80 >> (self.bit % 8)) != 0;
        self.bit += 1;
        Ok(value)
    }

    fn read_bits(&mut self, count: usize) -> Result<u32, DecodeError> {
        let mut value = 0u32;
        for _ in 0..count {
            value = (value << 1) | u32::from(self.read_bit()?);
        }
        Ok(value)
    }

    fn skip(&mut self, count: usize) -> Result<(), DecodeError> {
        for _ in 0..count {
            self.read_bit()?;
        }
        Ok(())
    }

    fn read_ue(&mut self) -> Result<u32, DecodeError> {
        let mut leading = 0;
        while !self.read_bit()? {
            leading += 1;
            if leading > 31 {
                return Err(DecodeError("oversized H.264 Exp-Golomb value".into()));
            }
        }
        Ok(((1u32 << leading) - 1) + self.read_bits(leading as usize)?)
    }

    fn read_se(&mut self) -> Result<i32, DecodeError> {
        let code = self.read_ue()? as i32;
        Ok(if code & 1 == 0 {
            -(code / 2)
        } else {
            (code + 1) / 2
        })
    }
}
