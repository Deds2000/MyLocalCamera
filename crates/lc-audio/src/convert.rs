//! Conversão de formato para o endpoint de saída (taxa nativa 48 kHz
//! esperada; outra taxa é tratada pelo F8-T06).

/// Mono s16 → `f32` intercalado em `channels` canais (mesma amostra em
/// todos). `dst` deve ter `src.len() * channels` posições; devolve quantas
/// foram escritas (`min` dos dois tamanhos, em quadros inteiros).
pub fn mono_i16_to_f32(src: &[i16], channels: usize, dst: &mut [f32]) -> usize {
    if channels == 0 {
        return 0;
    }
    let frames = src.len().min(dst.len() / channels);
    for (frame, &s) in dst.chunks_exact_mut(channels).zip(src).take(frames) {
        frame.fill(f32::from(s) / 32768.0);
    }
    frames * channels
}

/// Mono s16 → s16 intercalado em `channels` canais.
pub fn mono_i16_to_i16(src: &[i16], channels: usize, dst: &mut [i16]) -> usize {
    if channels == 0 {
        return 0;
    }
    let frames = src.len().min(dst.len() / channels);
    for (frame, &s) in dst.chunks_exact_mut(channels).zip(src).take(frames) {
        frame.fill(s);
    }
    frames * channels
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mono_to_stereo_values() {
        let src = [0i16, 16_384, -32_768, 32_767];
        let mut f = [9.0f32; 8];
        assert_eq!(mono_i16_to_f32(&src, 2, &mut f), 8);
        assert_eq!(f[..6], [0.0, 0.0, 0.5, 0.5, -1.0, -1.0]);
        assert!((f[6] - 32_767.0 / 32_768.0).abs() < 1e-9 && f[6] == f[7]);
        let mut i = [0i16; 6];
        assert_eq!(
            mono_i16_to_i16(&src, 2, &mut i),
            6,
            "dst menor: só quadros inteiros"
        );
        assert_eq!(i, [0, 0, 16_384, 16_384, -32_768, -32_768]);
    }
}
