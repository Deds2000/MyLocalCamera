//! Localização do `adb` sem download (F5-T01).
//!
//! Ordem de busca: configuração do usuário → `PATH` → `ANDROID_HOME` /
//! `ANDROID_SDK_ROOT` (`platform-tools`). Cada candidato é validado com
//! `adb version` (prazo de 5 s) antes de ser aceito. Um caminho configurado
//! inválido devolve `ConfigInvalid` sem queda silenciosa para o `PATH`.
//!
//! Traits `EnvLike`/`FsLike` permitem os testes unitários com FS/env falsos
//! (UT-5.02); em produção usam `RealEnv`/`RealFs`.

use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

/// Prazo máximo de uma chamada de verificação `adb version`.
pub const VERIFY_TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum LocateSource {
    Config,
    Path,
    Sdk,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Located {
    pub path: PathBuf,
    pub source: LocateSource,
    pub version: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LocateError {
    /// Nenhum `adb` verificável encontrado em nenhuma fonte.
    Absent,
    /// O caminho configurado não existe ou não respondeu; não há fallback.
    ConfigInvalid,
}

pub trait EnvLike {
    fn env_var(&self, key: &str) -> Option<OsString>;
}

pub trait FsLike {
    fn is_file(&self, path: &Path) -> bool;
    /// Saída de `adb version` quando o executável responde; `None` = falhou,
    /// travou ou não é um ADB utilizável.
    fn version_output(&self, path: &Path) -> Option<String>;
}

pub struct RealEnv;

impl EnvLike for RealEnv {
    fn env_var(&self, key: &str) -> Option<OsString> {
        std::env::var_os(key)
    }
}

pub struct RealFs;

impl FsLike for RealFs {
    fn is_file(&self, path: &Path) -> bool {
        path.is_file()
    }

    fn version_output(&self, path: &Path) -> Option<String> {
        run_version(path, VERIFY_TIMEOUT)
    }
}

/// Acha o `adb` na ordem configurado → `PATH` → SDKs, validando cada candidato.
pub fn locate(
    cfg: Option<&Path>,
    env: &dyn EnvLike,
    fs: &dyn FsLike,
) -> Result<Located, LocateError> {
    if let Some(configured) = cfg {
        return verify(configured, LocateSource::Config, fs).ok_or(LocateError::ConfigInvalid);
    }
    if let Some(path_var) = env.env_var("PATH") {
        for dir in std::env::split_paths(&path_var) {
            for name in executable_names() {
                if let Some(located) = verify(&dir.join(name), LocateSource::Path, fs) {
                    return Ok(located);
                }
            }
        }
    }
    for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
        let Some(sdk) = env.env_var(key).map(PathBuf::from) else {
            continue;
        };
        for name in executable_names() {
            let candidate = sdk.join("platform-tools").join(name);
            if let Some(located) = verify(&candidate, LocateSource::Sdk, fs) {
                return Ok(located);
            }
        }
    }
    Err(LocateError::Absent)
}

#[cfg(windows)]
fn executable_names() -> &'static [&'static str] {
    &["adb.exe", "adb"]
}

#[cfg(not(windows))]
fn executable_names() -> &'static [&'static str] {
    &["adb"]
}

fn verify(path: &Path, source: LocateSource, fs: &dyn FsLike) -> Option<Located> {
    if !fs.is_file(path) {
        return None;
    }
    let raw = fs.version_output(path)?;
    Some(Located {
        path: path.to_path_buf(),
        source,
        version: parse_version(&raw),
    })
}

/// Versão curta para o rodapé (`ADB v{versão}`): a linha `Version X` do
/// `adb version` sem o sufixo de build; senão a linha do protocolo; senão a
/// primeira linha útil da saída.
pub fn parse_version(output: &str) -> String {
    let mut first_useful = None;
    for line in output.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        if first_useful.is_none() {
            first_useful = Some(line.to_owned());
        }
        if let Some(rest) = line.strip_prefix("Version ") {
            let version = rest.trim().split('-').next().unwrap_or_default().trim();
            if !version.is_empty() {
                return version.to_owned();
            }
        }
    }
    for line in output.lines() {
        if let Some((_, rest)) = line.split_once("Android Debug Bridge version ") {
            let version = rest.trim();
            if !version.is_empty() {
                return version.to_owned();
            }
        }
    }
    first_useful.unwrap_or_default()
}

fn run_version(path: &Path, timeout: Duration) -> Option<String> {
    let mut command = Command::new(path);
    command
        .arg("version")
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        // Sem janela de console: o app é GUI e nunca deve piscar um console.
        command.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    let mut child = command.spawn().ok()?;
    let deadline = Instant::now() + timeout;
    loop {
        match child.try_wait().ok()? {
            Some(status) => {
                let output = child.wait_with_output().ok()?;
                return status
                    .success()
                    .then(|| String::from_utf8_lossy(&output.stdout).into_owned());
            }
            None if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(50)),
            None => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    /// Saída real de `adb version` (platform-tools 37.0.1), sanitizada.
    const REAL_OUTPUT: &str = "Android Debug Bridge version 1.0.41\nVersion 37.0.1-15733141\nInstalled as C:\\sdk\\platform-tools\\adb.exe\nRunning on Windows 10.0.26300\n";

    struct FakeEnv(HashMap<String, OsString>);

    impl EnvLike for FakeEnv {
        fn env_var(&self, key: &str) -> Option<OsString> {
            self.0.get(key).cloned()
        }
    }

    /// `files`: caminho → saída de `version`; valor `None` = existe mas não responde.
    struct FakeFs {
        files: HashMap<PathBuf, Option<String>>,
    }

    impl FsLike for FakeFs {
        fn is_file(&self, path: &Path) -> bool {
            self.files.contains_key(path)
        }

        fn version_output(&self, path: &Path) -> Option<String> {
            self.files.get(path).cloned().flatten()
        }
    }

    fn fs(entries: &[(&str, Option<&str>)]) -> FakeFs {
        FakeFs {
            files: entries
                .iter()
                .map(|(path, out)| (PathBuf::from(path), out.map(str::to_owned)))
                .collect(),
        }
    }

    fn env(entries: &[(&str, &str)]) -> FakeEnv {
        FakeEnv(
            entries
                .iter()
                .map(|&(key, value)| (key.to_owned(), OsString::from(value)))
                .collect(),
        )
    }

    #[test]
    fn config_valida_vence_path_e_sdk() {
        let fs = fs(&[
            ("C:\\cfg\\adb.exe", Some(REAL_OUTPUT)),
            ("C:\\bin\\adb.exe", Some(REAL_OUTPUT)),
            ("C:\\sdk\\platform-tools\\adb.exe", Some(REAL_OUTPUT)),
        ]);
        let env = env(&[("PATH", "C:\\bin"), ("ANDROID_HOME", "C:\\sdk")]);
        let located = locate(Some(Path::new("C:\\cfg\\adb.exe")), &env, &fs).unwrap();
        assert_eq!(located.source, LocateSource::Config);
        assert_eq!(located.version, "37.0.1");
    }

    #[test]
    fn config_invalida_nao_cai_no_path() {
        // adb existe no PATH, mas a config não: erro, nunca fallback silencioso.
        let fs = fs(&[("C:\\bin\\adb.exe", Some(REAL_OUTPUT))]);
        let env = env(&[("PATH", "C:\\bin")]);
        assert_eq!(
            locate(Some(Path::new("C:\\cfg\\ausente.exe")), &env, &fs),
            Err(LocateError::ConfigInvalid)
        );
    }

    #[test]
    fn config_existe_mas_nao_responde_e_invalida() {
        let fs = fs(&[
            ("C:\\cfg\\adb.exe", None),
            ("C:\\bin\\adb.exe", Some(REAL_OUTPUT)),
        ]);
        let env = env(&[("PATH", "C:\\bin")]);
        assert_eq!(
            locate(Some(Path::new("C:\\cfg\\adb.exe")), &env, &fs),
            Err(LocateError::ConfigInvalid)
        );
    }

    #[test]
    fn sem_config_acha_adb_no_path() {
        let fs = fs(&[("C:\\bin\\adb.exe", Some(REAL_OUTPUT))]);
        let env = env(&[("PATH", "C:\\Windows;C:\\bin")]);
        let located = locate(None, &env, &fs).unwrap();
        assert_eq!(located.source, LocateSource::Path);
        assert_eq!(located.path, PathBuf::from("C:\\bin\\adb.exe"));
        assert_eq!(located.version, "37.0.1");
    }

    #[test]
    fn path_vence_android_home() {
        let fs = fs(&[
            ("C:\\bin\\adb.exe", Some(REAL_OUTPUT)),
            ("C:\\sdk\\platform-tools\\adb.exe", Some(REAL_OUTPUT)),
        ]);
        let env = env(&[("PATH", "C:\\bin"), ("ANDROID_HOME", "C:\\sdk")]);
        let located = locate(None, &env, &fs).unwrap();
        assert_eq!(located.source, LocateSource::Path);
    }

    #[test]
    fn usa_android_home_quando_path_nao_tem_adb() {
        let fs = fs(&[("C:\\sdk\\platform-tools\\adb.exe", Some(REAL_OUTPUT))]);
        let env = env(&[("PATH", "C:\\Windows"), ("ANDROID_HOME", "C:\\sdk")]);
        let located = locate(None, &env, &fs).unwrap();
        assert_eq!(located.source, LocateSource::Sdk);
        assert_eq!(located.version, "37.0.1");
    }

    #[test]
    fn usa_android_sdk_root_quando_home_falta() {
        let fs = fs(&[("C:\\root\\platform-tools\\adb.exe", Some(REAL_OUTPUT))]);
        let env = env(&[("PATH", "C:\\Windows"), ("ANDROID_SDK_ROOT", "C:\\root")]);
        let located = locate(None, &env, &fs).unwrap();
        assert_eq!(located.source, LocateSource::Sdk);
    }

    #[test]
    fn nada_encontrado_devolve_absent() {
        let fs = fs(&[]);
        let env = env(&[("PATH", "C:\\Windows")]);
        assert_eq!(locate(None, &env, &fs), Err(LocateError::Absent));
    }

    #[test]
    fn caminho_sem_extensao_no_path_conta() {
        let fs = fs(&[("/usr/bin/adb", Some(REAL_OUTPUT))]);
        let env = env(&[("PATH", "/usr/bin")]);
        let located = locate(None, &env, &fs).unwrap();
        assert_eq!(located.source, LocateSource::Path);
    }

    #[test]
    fn parse_version_prefere_linha_de_pacote_sem_build() {
        assert_eq!(parse_version(REAL_OUTPUT), "37.0.1");
        assert_eq!(
            parse_version("Android Debug Bridge version 1.0.41\n"),
            "1.0.41"
        );
        assert_eq!(
            parse_version("linha solta qualquer"),
            "linha solta qualquer"
        );
        assert_eq!(parse_version(""), "");
    }
}
