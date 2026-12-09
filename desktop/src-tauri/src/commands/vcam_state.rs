//! Estado da câmera virtual para o rodapé (F4-T05). Só códigos, nunca frases.
//! Leitura somente do registro (HKLM, sem elevação) e do estado do servidor `vcam/`.

use serde::Serialize;

/// CLSID do produto (HKLM\SOFTWARE\Classes\CLSID).
pub(super) const PRODUCT_CLSID: &str = "{b9f21301-df91-4f89-aa49-94484f37218e}";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum VcamUiState {
    NotRegistered,
    Registered,
    InUse,
    Error,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct VcamStateInfo {
    pub state: VcamUiState,
    pub error_code: Option<&'static str>,
    pub consumers: u32,
}

/// Resultado da leitura do registro.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Registration {
    /// CLSID ausente.
    Absent,
    /// CLSID e DLL existentes.
    Valid,
    /// CLSID presente, mas sem InprocServer32 utilizável.
    NoServerPath,
    /// CLSID presente, mas o arquivo da DLL não existe.
    DllMissing,
    /// Falha ao ler o registro (acesso, etc.).
    ReadFailed,
}

/// Estado do servidor de pipe `vcam/`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum ServerInput {
    Running { consumers: u32 },
    Failed,
}

/// Derivação pura (sem registro nem processo). "Em uso" só vem da contagem de
/// consumidores; a mera existência da câmera nunca basta.
pub(super) fn derive(reg: Registration, server: ServerInput) -> VcamStateInfo {
    let consumers = match server {
        ServerInput::Running { consumers } => consumers,
        ServerInput::Failed => 0,
    };
    let err = |code| VcamStateInfo {
        state: VcamUiState::Error,
        error_code: Some(code),
        consumers,
    };
    let ok = |state| VcamStateInfo {
        state,
        error_code: None,
        consumers,
    };
    match (reg, server) {
        (Registration::DllMissing, _) => err("dll_missing"),
        (Registration::NoServerPath, _) => err("registration_inconsistent"),
        (Registration::ReadFailed, _) => err("registry_read_failed"),
        (_, ServerInput::Failed) => err("server_unavailable"),
        // DLL desregistrada com consumidor ainda conectado (FT-4.03): erro controlado.
        (Registration::Absent, _) if consumers > 0 => err("registration_lost"),
        (Registration::Absent, _) => ok(VcamUiState::NotRegistered),
        (Registration::Valid, _) if consumers > 0 => ok(VcamUiState::InUse),
        (Registration::Valid, _) => ok(VcamUiState::Registered),
    }
}

#[cfg(windows)]
pub(super) fn read_registration() -> Registration {
    use std::path::Path;
    use windows::Win32::Foundation::{ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND, ERROR_SUCCESS};
    use windows::Win32::System::Registry::{
        HKEY, HKEY_LOCAL_MACHINE, KEY_READ, KEY_WOW64_64KEY, RRF_RT_REG_EXPAND_SZ, RRF_RT_REG_SZ,
        RegCloseKey, RegGetValueW, RegOpenKeyExW,
    };
    use windows::core::HSTRING;

    let base = format!(r"SOFTWARE\Classes\CLSID\{PRODUCT_CLSID}");
    let mut key = HKEY::default();
    // SAFETY: somente leitura; `key` é fechado abaixo.
    let rc = unsafe {
        RegOpenKeyExW(
            HKEY_LOCAL_MACHINE,
            &HSTRING::from(&base),
            None,
            KEY_READ | KEY_WOW64_64KEY,
            &mut key,
        )
    };
    if rc == ERROR_FILE_NOT_FOUND || rc == ERROR_PATH_NOT_FOUND {
        return Registration::Absent;
    }
    if rc != ERROR_SUCCESS {
        return Registration::ReadFailed;
    }
    let sub = HSTRING::from("InprocServer32");
    let flags = RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ;
    // Primeiro consulta o tamanho (caminhos longos), depois le o valor.
    let mut size = 0u32;
    // SAFETY: sem buffer; apenas devolve o tamanho necessario em `size`.
    let rc = unsafe { RegGetValueW(key, &sub, None, flags, None, None, Some(&mut size)) };
    let mut buf = vec![0u16; (size as usize / 2) + 2];
    let rc = if rc == ERROR_SUCCESS {
        size = (buf.len() * 2) as u32;
        // SAFETY: `buf`/`size` descrevem o mesmo bloco; REG_EXPAND_SZ e expandido pelo sistema.
        unsafe {
            RegGetValueW(
                key,
                &sub,
                None,
                flags,
                None,
                Some(buf.as_mut_ptr().cast()),
                Some(&mut size),
            )
        }
    } else {
        rc
    };
    // SAFETY: `key` foi aberto acima.
    let _ = unsafe { RegCloseKey(key) };
    if rc == ERROR_FILE_NOT_FOUND || rc == ERROR_PATH_NOT_FOUND {
        return Registration::NoServerPath;
    }
    if rc != ERROR_SUCCESS {
        return Registration::ReadFailed; // inclui ERROR_MORE_DATA / acesso negado
    }
    let len = (size as usize / 2).min(buf.len());
    let path = String::from_utf16_lossy(&buf[..len]);
    let path = path.trim_end_matches('\0').trim();
    if path.is_empty() {
        Registration::NoServerPath
    } else if Path::new(path).is_file() {
        Registration::Valid
    } else {
        Registration::DllMissing
    }
}

#[cfg(windows)]
pub(super) fn current() -> VcamStateInfo {
    let server = match crate::vcam::global() {
        Some(v) => ServerInput::Running {
            consumers: v.consumers(),
        },
        None => ServerInput::Failed,
    };
    derive(read_registration(), server)
}

#[cfg(not(windows))]
pub(super) fn current() -> VcamStateInfo {
    derive(Registration::Absent, ServerInput::Running { consumers: 0 })
}

#[cfg(test)]
mod tests {
    use super::*;
    use Registration as R;
    use VcamUiState as S;

    fn run(r: R, consumers: u32) -> (S, Option<&'static str>, u32) {
        let i = derive(r, ServerInput::Running { consumers });
        (i.state, i.error_code, i.consumers)
    }

    #[test]
    fn derives_four_states() {
        assert_eq!(run(R::Absent, 0), (S::NotRegistered, None, 0));
        assert_eq!(run(R::Valid, 0), (S::Registered, None, 0));
        assert_eq!(run(R::Valid, 2), (S::InUse, None, 2));
        assert_eq!(run(R::DllMissing, 0), (S::Error, Some("dll_missing"), 0));
    }

    #[test]
    fn in_use_only_from_consumers_and_leaves_when_zero() {
        assert_eq!(run(R::Valid, 1).0, S::InUse);
        assert_eq!(run(R::Valid, 0).0, S::Registered);
    }

    #[test]
    fn errors_carry_codes() {
        assert_eq!(run(R::NoServerPath, 0).1, Some("registration_inconsistent"));
        assert_eq!(run(R::ReadFailed, 0).1, Some("registry_read_failed"));
        assert_eq!(run(R::Absent, 1), (S::Error, Some("registration_lost"), 1));
        assert_eq!(run(R::DllMissing, 3), (S::Error, Some("dll_missing"), 3));
        let i = derive(R::Valid, ServerInput::Failed);
        assert_eq!(
            (i.state, i.error_code),
            (S::Error, Some("server_unavailable"))
        );
        let i = derive(R::Absent, ServerInput::Failed);
        assert_eq!(i.error_code, Some("server_unavailable"));
    }

    #[test]
    fn serializes_codes_only() {
        let v = serde_json::to_value(derive(R::DllMissing, ServerInput::Running { consumers: 0 }))
            .unwrap();
        assert_eq!(v["state"], "error");
        assert_eq!(v["errorCode"], "dll_missing");
        let v =
            serde_json::to_value(derive(R::Valid, ServerInput::Running { consumers: 1 })).unwrap();
        assert_eq!(v["state"], "in_use");
        assert!(v["errorCode"].is_null());
    }
}
