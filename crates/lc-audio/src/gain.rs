//! Ganho 0–2,0 com limitador suave (sem *clipping* abrupto).

/// Ganho máximo (200%).
pub const MAX_GAIN: f32 = 2.0;
/// Joelho do limitador (fração do fundo de escala): abaixo dele o sinal
/// passa intacto; acima, a curva tende suavemente a 1,0.
const KNEE: f32 = 0.8;
/// Rampa de mudança de ganho, em amostras (5 ms a 48 kHz), contra cliques.
const RAMP_SAMPLES: f32 = 240.0;

/// Limitador suave: identidade até o joelho e `tanh` acima dele
/// (contínuo, monótono, derivada contínua no joelho, saída < 1,0).
#[must_use]
pub fn soft_limit(x: f32) -> f32 {
    let a = x.abs();
    if a <= KNEE {
        x
    } else {
        let y = KNEE + (1.0 - KNEE) * ((a - KNEE) / (1.0 - KNEE)).tanh();
        y.copysign(x)
    }
}

/// Estágio de ganho com rampa e limitador.
pub struct Gain {
    target: f32,
    current: f32,
}

impl Gain {
    /// Cria com o ganho dado (limitado a 0–2,0), sem rampa inicial.
    #[must_use]
    pub fn new(gain: f32) -> Self {
        let g = Self::clamp(gain);
        Self {
            target: g,
            current: g,
        }
    }

    fn clamp(g: f32) -> f32 {
        if g.is_nan() {
            1.0
        } else {
            g.clamp(0.0, MAX_GAIN)
        }
    }

    /// Define o novo ganho (0–2,0); a mudança é feita com rampa curta.
    pub fn set(&mut self, gain: f32) {
        self.target = Self::clamp(gain);
    }

    /// Ganho alvo atual.
    #[must_use]
    pub fn get(&self) -> f32 {
        self.target
    }

    /// Aplica ganho + limitador in-place; devolve o pico de saída
    /// (0–32767), que serve de medidor. Ganho 0 estável = silêncio exato.
    pub fn apply(&mut self, buf: &mut [i16]) -> u16 {
        let step = (self.target - self.current) / RAMP_SAMPLES;
        let mut peak = 0u16;
        for s in buf.iter_mut() {
            if (self.current - self.target).abs() <= step.abs() {
                self.current = self.target;
            } else {
                self.current += step;
            }
            let out = if self.current == 0.0 {
                0
            } else {
                let x = f32::from(*s) / 32768.0 * self.current;
                #[allow(clippy::cast_possible_truncation)]
                {
                    (soft_limit(x) * 32767.0).round() as i16
                }
            };
            *s = out;
            peak = peak.max(out.unsigned_abs());
        }
        peak
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(amp: f32, n: usize) -> Vec<i16> {
        (0..n)
            .map(|i| {
                let t = i as f32 * 440.0 * std::f32::consts::TAU / 48_000.0;
                (t.sin() * amp * 32767.0) as i16
            })
            .collect()
    }

    /// UT-8.04 — ganho 0/100/200% e limitador sem *clipping* abrupto.
    #[test]
    fn ut_8_04_gain_and_limiter() {
        let src = sine(0.5, 4_800);

        // 0% = silêncio exato.
        let mut b = src.clone();
        assert_eq!(Gain::new(0.0).apply(&mut b), 0);
        assert!(b.iter().all(|&s| s == 0));

        // 100%: abaixo do joelho passa praticamente intacto (±1 LSB).
        let mut b = src.clone();
        Gain::new(1.0).apply(&mut b);
        assert!(src
            .iter()
            .zip(&b)
            .all(|(a, b)| (i32::from(*a) - i32::from(*b)).abs() <= 1));

        // 200% com amplitude 0,5 (pico 1,0 antes do limitador): sem
        // amostra no fundo de escala (sem *clipping* abrupto).
        let mut b = src.clone();
        let peak = Gain::new(2.0).apply(&mut b);
        assert!(peak > 28_000 && peak < 32_767, "pico {peak}");
        assert!(b.iter().all(|&s| s.unsigned_abs() < 32_767));

        // 200% com sinal muito quente (0,9 → 1,8): sem estouro e contínuo
        // (nenhum salto brusco entre amostras vizinhas).
        let hot = sine(0.9, 4_800);
        let mut b = hot.clone();
        Gain::new(2.0).apply(&mut b);
        let max_step = b
            .windows(2)
            .map(|w| (i32::from(w[1]) - i32::from(w[0])).abs())
            .max();
        assert!(max_step.unwrap_or(0) < 5_000, "salto {max_step:?}");

        // O limitador é monótono e fica abaixo de 1,0.
        let mut prev = soft_limit(0.0);
        for i in 1..=400 {
            let y = soft_limit(i as f32 / 100.0);
            assert!(y >= prev && y <= 1.0);
            prev = y;
        }
        assert!(
            (soft_limit(-3.0) + soft_limit(3.0)).abs() < 1e-6,
            "simétrico"
        );

        // Mudança de ganho tem rampa (sem degrau de 100% → 0%).
        let mut g = Gain::new(1.0);
        g.set(0.0);
        let mut b = vec![20_000i16; 480];
        g.apply(&mut b);
        assert!(b[0] > 19_000 && b[479] == 0);
    }
}
