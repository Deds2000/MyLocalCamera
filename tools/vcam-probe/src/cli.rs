//! Argumentos de linha de comando.
use clap::Parser;
use std::path::PathBuf;

/// Consumidor Media Foundation independente para validar a câmera virtual.
#[derive(Debug, Parser)]
#[command(name = "vcam-probe", version)]
pub struct Cli {
    /// Lista os dispositivos de captura de vídeo e sai.
    #[arg(long)]
    pub list: bool,
    /// Substring (sem distinção de caixa) do nome do dispositivo.
    #[arg(long, default_value = "LocalCamera")]
    pub name: String,
    /// Lê quadros direto do named pipe do desktop (sem Media Foundation).
    #[arg(long, num_args = 0..=1, default_missing_value = r"\\.\pipe\LocalCamera", conflicts_with_all = ["list", "name"])]
    pub pipe: Option<String>,
    /// Quantidade de quadros a ler.
    #[arg(long, default_value_t = 90)]
    pub frames: usize,
    /// Prazo máximo total (s), aplicado internamente.
    #[arg(long = "timeout-s", default_value_t = 20)]
    pub timeout_s: u64,
    #[arg(long = "expect-width", default_value_t = 1920)]
    pub expect_width: u32,
    #[arg(long = "expect-height", default_value_t = 1080)]
    pub expect_height: u32,
    #[arg(long = "expect-fps", default_value_t = 30.0)]
    pub expect_fps: f64,
    /// Subtipo esperado (FourCC), ex.: NV12.
    #[arg(long = "expect-format", default_value = "NV12")]
    pub expect_format: String,
    /// Jitter máximo aceito (ms): |intervalo - mediana|.
    #[arg(long = "max-jitter-ms", default_value_t = 10.0)]
    pub max_jitter_ms: f64,
    /// Caminho do relatório JSON.
    #[arg(long)]
    pub json: Option<PathBuf>,
    /// Heurística: espera placeholder (quadros quase todos idênticos).
    #[arg(long = "expect-placeholder", conflicts_with = "expect_live")]
    pub expect_placeholder: bool,
    /// Heurística: espera vídeo vivo (poucos quadros idênticos).
    #[arg(long = "expect-live")]
    pub expect_live: bool,
    /// Exige o lc-pattern: quadrantes na ordem esperada e contador sem retrocesso.
    #[arg(long = "expect-pattern")]
    pub expect_pattern: bool,
    /// Cores esperadas (sup-esq, sup-dir, inf-esq, inf-dir), separadas por vírgula.
    #[arg(long = "expect-colors", default_value = "red,green,blue,yellow")]
    pub expect_colors: String,
    /// IT-4.02: região escrita "x,y,w,h"; exige quadrantes do padrão nela e barras pretas fora.
    #[arg(long = "expect-region")]
    pub expect_region: Option<String>,
    /// PT-4.03: grava em JSON, por amostra, [tempo da amostra (100 ns), chegada em µs de QPC, novo?].
    #[arg(long = "latency-trace")]
    pub latency_trace: Option<std::path::PathBuf>,
    /// Encerra a captura quando este arquivo existir; a contagem esperada passa a ser a capturada.
    #[arg(long = "stop-file")]
    pub stop_file: Option<std::path::PathBuf>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults() {
        let c = Cli::try_parse_from(["vcam-probe"]).unwrap();
        assert_eq!(
            (c.name.as_str(), c.frames, c.timeout_s),
            ("LocalCamera", 90, 20)
        );
        assert_eq!(
            (c.expect_width, c.expect_height, c.expect_fps),
            (1920, 1080, 30.0)
        );
        assert_eq!(c.max_jitter_ms, 10.0);
    }

    #[test]
    fn pipe_flag_with_and_without_value() {
        let c = Cli::try_parse_from(["vcam-probe", "--pipe"]).unwrap();
        assert_eq!(c.pipe.as_deref(), Some(r"\\.\pipe\LocalCamera"));
        let c = Cli::try_parse_from(["vcam-probe", "--pipe", "x"]).unwrap();
        assert_eq!(c.pipe.as_deref(), Some("x"));
        assert!(Cli::try_parse_from(["vcam-probe", "--pipe", "--list"]).is_err());
    }

    #[test]
    fn placeholder_and_live_conflict() {
        assert!(
            Cli::try_parse_from(["vcam-probe", "--expect-placeholder", "--expect-live"]).is_err()
        );
    }
}
