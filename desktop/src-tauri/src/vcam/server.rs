//! Thread dona da instÃ¢ncia do named pipe: aceita o consumidor, envia os
//! quadros do slot e atualiza a contagem. Escritas bloqueantes ficam sÃ³ aqui;
//! o caminho de quadros/UI nunca espera pelo pipe.
//!
//! `nMaxInstances = 1`: há uma só instância, logo a contagem de consumidores é
//! 0 ou 1 (o Frame Server é o único consumidor esperado).
//!
//! O pipe é DUPLEX só para permitir `PeekNamedPipe` (detecta `ERROR_BROKEN_PIPE`
//! sem enviar quadros falsos); a DACL dá ao LocalService apenas leitura.

use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use windows::Win32::Foundation::{CloseHandle, ERROR_PIPE_CONNECTED, GetLastError, HANDLE};
use windows::Win32::Storage::FileSystem::{
    FILE_FLAG_FIRST_PIPE_INSTANCE, FILE_FLAGS_AND_ATTRIBUTES, PIPE_ACCESS_DUPLEX, WriteFile,
};
use windows::Win32::System::IO::CancelIoEx;
use windows::Win32::System::Pipes::{
    ConnectNamedPipe, CreateNamedPipeW, DisconnectNamedPipe, PIPE_READMODE_BYTE,
    PIPE_REJECT_REMOTE_CLIENTS, PIPE_TYPE_BYTE, PIPE_WAIT, PeekNamedPipe,
};
use windows::core::HSTRING;

use super::VcamShared;
use super::sec::{PIPE_FULL_ACCESS, PIPE_READ_ACCESS, build_sd};

const PIPE_BUFFER: u32 = 1 << 20;

/// Handle do pipe compartilhado com `stop()` para cancelar E/S bloqueada.
pub type HandleCell = Arc<Mutex<Option<usize>>>;

pub(super) fn create_pipe(name: &str) -> Result<HANDLE, String> {
    let sd = build_sd(PIPE_FULL_ACCESS, PIPE_READ_ACCESS)?;
    let h = unsafe {
        CreateNamedPipeW(
            &HSTRING::from(name),
            FILE_FLAGS_AND_ATTRIBUTES(PIPE_ACCESS_DUPLEX.0 | FILE_FLAG_FIRST_PIPE_INSTANCE.0),
            PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
            1,
            PIPE_BUFFER,
            0,
            0,
            Some(&sd.sa as *const _),
        )
    };
    if h.is_invalid() {
        return Err(format!(
            "pipe_create_failed:{}",
            unsafe { GetLastError() }.0
        ));
    }
    Ok(h)
}

/// Cria o pipe de forma sÃ­ncrona (erro de criaÃ§Ã£o volta ao chamador) e
/// devolve a thread do servidor.
pub fn spawn(
    name: &str,
    shared: Arc<VcamShared>,
    cell: HandleCell,
) -> Result<std::thread::JoinHandle<()>, String> {
    let handle = create_pipe(name)?;
    *cell.lock().unwrap_or_else(|e| e.into_inner()) = Some(handle.0 as usize);
    let raw = handle.0 as usize;
    std::thread::Builder::new()
        .name("vcam-pipe".into())
        .spawn(move || run(HANDLE(raw as *mut _), shared, cell))
        .map_err(|e| format!("thread_spawn_failed:{e}"))
}

fn write_all(h: HANDLE, mut data: &[u8]) -> bool {
    while !data.is_empty() {
        let mut n = 0u32;
        if unsafe { WriteFile(h, Some(data), Some(&mut n), None) }.is_err() || n == 0 {
            return false;
        }
        data = &data[n as usize..];
    }
    true
}

/// `false` se o cliente fechou o pipe. Não consome dados.
fn peer_alive(h: HANDLE) -> bool {
    let mut avail = 0u32;
    unsafe { PeekNamedPipe(h, None, 0, None, Some(&mut avail), None) }.is_ok()
}

fn run(h: HANDLE, shared: Arc<VcamShared>, cell: HandleCell) {
    let mut out: Vec<u8> = Vec::new();
    while !shared.stop.load(Ordering::Acquire) {
        // Bloqueia atÃ© um cliente conectar (cancelado por stop()).
        let connected = match unsafe { ConnectNamedPipe(h, None) } {
            Ok(()) => true,
            Err(_) => (unsafe { GetLastError() }) == ERROR_PIPE_CONNECTED,
        };
        if !connected {
            // Falha (ex.: ERROR_NO_DATA): limpa o estado da instância antes de tentar de novo.
            let _ = unsafe { DisconnectNamedPipe(h) };
            if shared.stop.load(Ordering::Acquire) {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
            continue;
        }
        shared.consumers.fetch_add(1, Ordering::AcqRel);
        shared.metrics.clear_window(); // conexões não se misturam nas amostras
        shared.slot.clear(); // sÃ³ quadros posteriores Ã  conexÃ£o
        while !shared.stop.load(Ordering::Acquire) {
            let Some((stamp, from_rx)) = shared
                .slot
                .take_stamped(&mut out, Duration::from_millis(100))
            else {
                // Sem quadros: detecta o cliente que fechou (ERROR_BROKEN_PIPE).
                if !peer_alive(h) {
                    break;
                }
                continue;
            };
            if !write_all(h, &out) {
                shared.metrics.record_write_failure();
                break; // cliente saiu (ou stop cancelou a escrita)
            }
            shared
                .metrics
                .record_delivery(stamp, std::time::Instant::now(), from_rx);
            shared.frames_sent.fetch_add(1, Ordering::Relaxed);
        }
        shared.consumers.fetch_sub(1, Ordering::AcqRel);
        let _ = unsafe { DisconnectNamedPipe(h) };
    }
    // Retira o handle da cÃ©lula antes de fechar, evitando CancelIoEx em handle morto.
    *cell.lock().unwrap_or_else(|e| e.into_inner()) = None;
    let _ = unsafe { CloseHandle(h) };
}

/// Cancela E/S bloqueada da thread do servidor (chamado por `stop()`).
pub fn cancel_io(cell: &HandleCell) {
    if let Some(raw) = *cell.lock().unwrap_or_else(|e| e.into_inner()) {
        let _ = unsafe { CancelIoEx(HANDLE(raw as *mut _), None) };
    }
}
