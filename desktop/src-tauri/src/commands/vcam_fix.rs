//! "Corrigir" da camera virtual (F4-T07): executa o instalador de desenvolvimento (F4-T06)
//! elevado via UAC. Somente codigos, nunca frases. Sem retry: um cancelamento nao repete o UAC.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use serde::Serialize;

/// Prazo maximo de espera pelo instalador.
pub(super) const INSTALLER_TIMEOUT: Duration = Duration::from_secs(120);
const SCRIPT_REL: &str = r"scripts\dev-setup.ps1";
/// ERROR_CANCELLED: o usuario recusou o UAC.
pub(super) const ERROR_CANCELLED: u32 = 1223;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum VcamFixCode {
    Ok,
    Cancelled,
    Failed,
    /// Prazo vencido; o instalador elevado ainda pode estar em execucao.
    TimeoutRunning,
    InstallerNotFound,
    /// Ja existe uma correcao em andamento (evita UAC duplicado).
    Busy,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct VcamFixResult {
    pub code: VcamFixCode,
    /// Codigo de saida do instalador ou erro do sistema (somente em `failed`).
    pub exit_code: Option<u32>,
}

/// Resultado bruto do lancador.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum LaunchOutcome {
    Exited(u32),
    /// O sistema recusou/cancelou (ERROR_CANCELLED).
    Cancelled,
    /// Falha ao iniciar (codigo do sistema).
    LaunchFailed(u32),
    TimedOut,
}

/// Costura de teste: o lancador real abre o UAC; os testes injetam resultados.
pub(super) trait InstallerLauncher {
    fn launch(&self, script: &Path, timeout: Duration) -> LaunchOutcome;
}

pub(super) fn map_outcome(o: LaunchOutcome) -> VcamFixResult {
    let (code, exit_code) = match o {
        LaunchOutcome::Exited(0) => (VcamFixCode::Ok, None),
        LaunchOutcome::Exited(n) => (VcamFixCode::Failed, Some(n)),
        LaunchOutcome::Cancelled => (VcamFixCode::Cancelled, None),
        LaunchOutcome::LaunchFailed(n) => (VcamFixCode::Failed, Some(n)),
        LaunchOutcome::TimedOut => (VcamFixCode::TimeoutRunning, None),
    };
    VcamFixResult { code, exit_code }
}

/// Remove o prefixo `\\?\` de caminhos canonicos (o PowerShell `-File` nao precisa dele).
fn plain(p: PathBuf) -> PathBuf {
    match p.to_str().and_then(|s| s.strip_prefix(r"\\?\")) {
        Some(rest) => PathBuf::from(rest),
        None => p,
    }
}

/// Build de desenvolvimento: so uma raiz de repositorio (`.git`, `Cargo.toml` e o script) e
/// um script que continue dentro dela depois de canonicalizar.
pub(super) fn find_in_repo(start: &Path) -> Option<PathBuf> {
    let root = start.ancestors().find(|d| {
        d.join(".git").exists() && d.join("Cargo.toml").is_file() && d.join(SCRIPT_REL).is_file()
    })?;
    let root = root.canonicalize().ok()?;
    let script = root.join(SCRIPT_REL).canonicalize().ok()?;
    script.starts_with(&root).then(|| plain(script))
}

/// Build de producao: so o recurso ao lado do executavel.
pub(super) fn find_beside_exe(exe: &Path) -> Option<PathBuf> {
    let p = exe.parent()?.join("resources").join("dev-setup.ps1");
    p.is_file().then_some(p)
}

pub(super) fn find_installer(exe: &Path) -> Option<PathBuf> {
    if cfg!(debug_assertions) {
        find_in_repo(exe)
    } else {
        find_beside_exe(exe)
    }
}

pub(super) fn run_fix(
    launcher: &dyn InstallerLauncher,
    exe: Option<&Path>,
    timeout: Duration,
) -> VcamFixResult {
    run_fix_with(launcher, exe.and_then(find_installer), timeout)
}

pub(super) fn run_fix_with(
    launcher: &dyn InstallerLauncher,
    script: Option<PathBuf>,
    timeout: Duration,
) -> VcamFixResult {
    let Some(script) = script else {
        return VcamFixResult {
            code: VcamFixCode::InstallerNotFound,
            exit_code: None,
        };
    };
    map_outcome(launcher.launch(&script, timeout))
}

static RUNNING: AtomicBool = AtomicBool::new(false);

/// Executa fora da thread da UI; recusa chamadas concorrentes (nenhum UAC em duplicidade).
pub(super) async fn fix_async() -> VcamFixResult {
    if real::installer_still_running() || RUNNING.swap(true, Ordering::AcqRel) {
        return VcamFixResult {
            code: VcamFixCode::Busy,
            exit_code: None,
        };
    }
    let joined = tauri::async_runtime::spawn_blocking(|| {
        let start = std::env::current_exe().ok();
        run_fix(&real::ShellLauncher, start.as_deref(), INSTALLER_TIMEOUT)
    })
    .await;
    RUNNING.store(false, Ordering::Release);
    joined.unwrap_or(VcamFixResult {
        code: VcamFixCode::Failed,
        exit_code: None,
    })
}

#[cfg(windows)]
mod real {
    use super::*;
    use std::sync::Mutex;
    use windows::Win32::Foundation::{CloseHandle, HANDLE, WAIT_OBJECT_0};
    use windows::Win32::System::Com::{
        COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE, CoInitializeEx, CoUninitialize,
    };
    use windows::Win32::System::Threading::{GetExitCodeProcess, WaitForSingleObject};
    use windows::Win32::UI::Shell::{SEE_MASK_NOCLOSEPROCESS, SHELLEXECUTEINFOW, ShellExecuteExW};
    use windows::core::{HRESULT, HSTRING, PCWSTR};

    pub(super) struct ShellLauncher;

    /// Handle de um instalador que estourou o prazo e pode continuar rodando.
    static PENDING: Mutex<Option<usize>> = Mutex::new(None);

    /// `true` enquanto o instalador pendente (se houver) nao terminou; fecha o handle ao terminar.
    pub(super) fn installer_still_running() -> bool {
        let mut slot = PENDING.lock().unwrap_or_else(|e| e.into_inner());
        let Some(raw) = *slot else { return false };
        let h = HANDLE(raw as *mut _);
        // SAFETY: `h` e um handle de processo nosso, ainda aberto (guardado em PENDING).
        if unsafe { WaitForSingleObject(h, 0) } == WAIT_OBJECT_0 {
            // SAFETY: fechado uma unica vez; o slot e esvaziado logo em seguida.
            let _ = unsafe { CloseHandle(h) };
            *slot = None;
            false
        } else {
            true
        }
    }

    impl InstallerLauncher for ShellLauncher {
        fn launch(&self, script: &Path, timeout: Duration) -> LaunchOutcome {
            // SAFETY: init COM da thread bloqueante (docs do ShellExecute); desfeito abaixo.
            let com =
                unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE) }
                    .is_ok();
            let out = self.launch_inner(script, timeout);
            if com {
                // SAFETY: par do CoInitializeEx bem-sucedido acima.
                unsafe { CoUninitialize() };
            }
            out
        }
    }

    impl ShellLauncher {
        fn launch_inner(&self, script: &Path, timeout: Duration) -> LaunchOutcome {
            let verb = HSTRING::from("runas");
            let file = HSTRING::from("powershell.exe");
            let args = HSTRING::from(format!(
                "-NoProfile -ExecutionPolicy Bypass -File \"{}\"",
                script.display()
            ));
            let mut info = SHELLEXECUTEINFOW {
                cbSize: std::mem::size_of::<SHELLEXECUTEINFOW>() as u32,
                fMask: SEE_MASK_NOCLOSEPROCESS,
                lpVerb: PCWSTR(verb.as_ptr()),
                lpFile: PCWSTR(file.as_ptr()),
                lpParameters: PCWSTR(args.as_ptr()),
                nShow: 0, // SW_HIDE
                ..Default::default()
            };
            // SAFETY: `info` e as HSTRING vivem ate o fim da chamada.
            if let Err(e) = unsafe { ShellExecuteExW(&mut info) } {
                return if e.code() == HRESULT::from_win32(ERROR_CANCELLED) {
                    LaunchOutcome::Cancelled
                } else {
                    LaunchOutcome::LaunchFailed(e.code().0 as u32)
                };
            }
            let h = info.hProcess;
            if h.is_invalid() {
                return LaunchOutcome::LaunchFailed(0);
            }
            let ms = timeout.as_millis().min(u32::MAX as u128 - 1) as u32;
            // SAFETY: `h` e um handle de processo valido devolvido por NOCLOSEPROCESS.
            let wait = unsafe { WaitForSingleObject(h, ms) };
            if wait != WAIT_OBJECT_0 {
                *PENDING.lock().unwrap_or_else(|e| e.into_inner()) = Some(h.0 as usize);
                return LaunchOutcome::TimedOut;
            }
            let out = {
                let mut code = 0u32;
                // SAFETY: idem; `code` e valido para escrita.
                match unsafe { GetExitCodeProcess(h, &mut code) } {
                    Ok(()) => LaunchOutcome::Exited(code),
                    Err(e) => LaunchOutcome::LaunchFailed(e.code().0 as u32),
                }
            };
            // SAFETY: handle nosso, fechado uma unica vez.
            let _ = unsafe { CloseHandle(h) };
            out
        }
    }
}

#[cfg(not(windows))]
mod real {
    use super::*;
    pub(super) struct ShellLauncher;
    impl InstallerLauncher for ShellLauncher {
        fn launch(&self, _: &Path, _: Duration) -> LaunchOutcome {
            LaunchOutcome::LaunchFailed(0)
        }
    }
    pub(super) fn installer_still_running() -> bool {
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    struct Fake(LaunchOutcome, Cell<u32>);
    impl InstallerLauncher for Fake {
        fn launch(&self, _: &Path, _: Duration) -> LaunchOutcome {
            self.1.set(self.1.get() + 1);
            self.0
        }
    }

    #[test]
    fn maps_outcomes_to_codes() {
        let m = |o| map_outcome(o);
        assert_eq!(m(LaunchOutcome::Exited(0)).code, VcamFixCode::Ok);
        let f = m(LaunchOutcome::Exited(7));
        assert_eq!((f.code, f.exit_code), (VcamFixCode::Failed, Some(7)));
        assert_eq!(m(LaunchOutcome::Cancelled).code, VcamFixCode::Cancelled);
        assert_eq!(m(LaunchOutcome::TimedOut).code, VcamFixCode::TimeoutRunning);
        assert_eq!(m(LaunchOutcome::LaunchFailed(5)).exit_code, Some(5));
    }

    #[test]
    fn serializes_codes_only() {
        let v = serde_json::to_value(map_outcome(LaunchOutcome::Exited(3))).unwrap();
        assert_eq!(v["code"], "failed");
        assert_eq!(v["exitCode"], 3);
        let v = serde_json::to_value(VcamFixResult {
            code: VcamFixCode::InstallerNotFound,
            exit_code: None,
        })
        .unwrap();
        assert_eq!(v["code"], "installer_not_found");
    }

    #[test]
    fn installer_not_found_never_launches() {
        let dir = tempfile::tempdir().unwrap();
        let fake = Fake(LaunchOutcome::Exited(0), Cell::new(0));
        let r = run_fix(
            &fake,
            Some(&dir.path().join("a").join("app.exe")),
            Duration::from_secs(1),
        );
        assert_eq!(r.code, VcamFixCode::InstallerNotFound);
        assert_eq!(fake.1.get(), 0);
        assert_eq!(
            run_fix(&fake, None, Duration::from_secs(1)).code,
            VcamFixCode::InstallerNotFound
        );
    }

    #[test]
    fn finds_script_walking_up_and_launches_once() {
        let dir = tempfile::tempdir().unwrap();
        make_repo(dir.path());
        let exe = dir.path().join("target").join("debug").join("app.exe");
        std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
        let found = find_in_repo(&exe).unwrap();
        assert!(found.ends_with(SCRIPT_REL) && found.is_file());
        assert!(!found.to_string_lossy().starts_with(r"\\?\"));
        let fake = Fake(LaunchOutcome::Cancelled, Cell::new(0));
        let r = run_fix_with(&fake, find_in_repo(&exe), Duration::from_secs(1));
        assert_eq!(r.code, VcamFixCode::Cancelled);
        assert_eq!(fake.1.get(), 1);
    }

    fn make_repo(root: &Path) {
        std::fs::create_dir_all(root.join("scripts")).unwrap();
        std::fs::create_dir_all(root.join(".git")).unwrap();
        std::fs::write(root.join("Cargo.toml"), "").unwrap();
        std::fs::write(root.join(SCRIPT_REL), "").unwrap();
    }

    #[test]
    fn repo_root_requires_git_cargo_and_script() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(dir.path().join("scripts")).unwrap();
        std::fs::write(dir.path().join(SCRIPT_REL), "").unwrap();
        let exe = dir.path().join("x").join("app.exe");
        assert_eq!(find_in_repo(&exe), None); // so o script nao basta
        std::fs::create_dir_all(dir.path().join(".git")).unwrap();
        assert_eq!(find_in_repo(&exe), None); // falta Cargo.toml
        std::fs::write(dir.path().join("Cargo.toml"), "").unwrap();
        assert!(find_in_repo(&exe).is_some());
    }

    #[test]
    fn beside_exe_only_accepts_resources_script() {
        let dir = tempfile::tempdir().unwrap();
        let exe = dir.path().join("app.exe");
        assert_eq!(find_beside_exe(&exe), None);
        std::fs::write(dir.path().join("dev-setup.ps1"), "").unwrap();
        assert_eq!(find_beside_exe(&exe), None); // fora de resources\
        std::fs::create_dir_all(dir.path().join("resources")).unwrap();
        std::fs::write(dir.path().join("resources").join("dev-setup.ps1"), "").unwrap();
        assert!(find_beside_exe(&exe).is_some());
    }
}
