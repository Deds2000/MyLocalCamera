//! DACL do pipe (ADR 0003): usuário atual + `NT AUTHORITY\LocalService`
//! (S-1-5-19). O usuário tem acesso total; o LocalService só leitura
//! (FILE_GENERIC_READ), para que o cliente não consiga escrever no pipe. Portado de `spikes/s2/common/src/sec.rs`.

use windows::Win32::Foundation::{CloseHandle, HANDLE};
use windows::Win32::Security::{
    ACL, ACL_REVISION, AddAccessAllowedAce, CreateWellKnownSid, GetTokenInformation, InitializeAcl,
    InitializeSecurityDescriptor, PSECURITY_DESCRIPTOR, PSID, SECURITY_ATTRIBUTES,
    SECURITY_DESCRIPTOR, SID, SetSecurityDescriptorDacl, SetSecurityDescriptorOwner, TOKEN_QUERY,
    TOKEN_USER, TokenUser, WinLocalServiceSid,
};
use windows::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};

/// Acesso total ao pipe (0x1F01FF = FILE_ALL_ACCESS).
pub const PIPE_FULL_ACCESS: u32 = 0x1F01FF;
/// FILE_GENERIC_READ (0x120089): leitura sem escrita, para o LocalService.
pub const PIPE_READ_ACCESS: u32 = 0x120089;
const SD_REVISION: u32 = 1;

/// Buffer proprietário do descritor; `sa` aponta para `data` (não mover `data`).
pub struct SecBuf {
    /// Alinhado a 8 bytes (Vec<u64>) para SECURITY_DESCRIPTOR/ACL.
    pub data: Vec<u64>,
    pub sa: SECURITY_ATTRIBUTES,
    pub user_sid: Vec<u8>,
    pub service_sid: Vec<u8>,
}

fn sid_len(sid: &SID) -> usize {
    8 + sid.SubAuthorityCount as usize * 4
}

pub fn current_user_sid() -> Result<Vec<u8>, String> {
    let mut token = HANDLE::default();
    unsafe { OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) }
        .map_err(|e| format!("OpenProcessToken: {e}"))?;
    let mut len: u32 = 0;
    let _ = unsafe { GetTokenInformation(token, TokenUser, None, 0, &mut len) };
    if len == 0 {
        let _ = unsafe { CloseHandle(token) };
        return Err("GetTokenInformation: tamanho 0".into());
    }
    let mut buf = vec![0u8; len as usize];
    let ret = unsafe {
        GetTokenInformation(
            token,
            TokenUser,
            Some(buf.as_mut_ptr() as *mut _),
            len,
            &mut len,
        )
    };
    let _ = unsafe { CloseHandle(token) };
    ret.map_err(|e| format!("GetTokenInformation: {e}"))?;
    let tu: TOKEN_USER = unsafe { core::ptr::read_unaligned(buf.as_ptr() as *const TOKEN_USER) };
    let sid = unsafe { &*(tu.User.Sid.0 as *const SID) };
    let n = sid_len(sid);
    let mut out = vec![0u8; n];
    unsafe { core::ptr::copy_nonoverlapping(sid as *const SID as *const u8, out.as_mut_ptr(), n) };
    Ok(out)
}

pub fn local_service_sid() -> Result<Vec<u8>, String> {
    let mut buf = vec![0u8; 68];
    let mut size = buf.len() as u32;
    unsafe {
        CreateWellKnownSid(
            WinLocalServiceSid,
            None,
            Some(PSID(buf.as_mut_ptr() as *mut _)),
            &mut size,
        )
    }
    .map_err(|e| format!("CreateWellKnownSid: {e}"))?;
    buf.truncate(size as usize);
    Ok(buf)
}

/// Constrói o SECURITY_DESCRIPTOR com DACL de exatamente 2 ACEs.
pub fn build_sd(user_mask: u32, service_mask: u32) -> Result<Box<SecBuf>, String> {
    let user_sid = current_user_sid()?;
    let service_sid = local_service_sid()?;
    let sd_size = core::mem::size_of::<SECURITY_DESCRIPTOR>();
    let dacl_size = core::mem::size_of::<ACL>() + (8 + user_sid.len()) + (8 + service_sid.len());
    // DACL alinhada a 8 bytes dentro do buffer (Vec<u64> garante o alinhamento base).
    let dacl_off = sd_size.div_ceil(8) * 8;
    let mut data = vec![0u64; (dacl_off + dacl_size).div_ceil(8)];
    unsafe {
        let sd = PSECURITY_DESCRIPTOR(data.as_mut_ptr() as *mut _);
        InitializeSecurityDescriptor(sd, SD_REVISION)
            .map_err(|e| format!("InitializeSecurityDescriptor: {e}"))?;
        let dacl = (data.as_mut_ptr() as *mut u8).add(dacl_off) as *mut ACL;
        InitializeAcl(dacl, dacl_size as u32, ACL_REVISION)
            .map_err(|e| format!("InitializeAcl: {e}"))?;
        AddAccessAllowedAce(
            dacl,
            ACL_REVISION,
            user_mask,
            PSID(user_sid.as_ptr() as *mut _),
        )
        .map_err(|e| format!("AddAccessAllowedAce usuario: {e}"))?;
        AddAccessAllowedAce(
            dacl,
            ACL_REVISION,
            service_mask,
            PSID(service_sid.as_ptr() as *mut _),
        )
        .map_err(|e| format!("AddAccessAllowedAce servico: {e}"))?;
        SetSecurityDescriptorDacl(sd, true, Some(dacl as *const ACL), false)
            .map_err(|e| format!("SetSecurityDescriptorDacl: {e}"))?;
        // Dono explicito = usuario (a DLL confere o dono do pipe; elevado, o
        // padrao seria Administradores). O ponteiro aponta para o buffer de
        // `user_sid`, que vive em SecBuf junto com o descritor.
        SetSecurityDescriptorOwner(sd, Some(PSID(user_sid.as_ptr() as *mut _)), false)
            .map_err(|e| format!("SetSecurityDescriptorOwner: {e}"))?;
    }
    let sa = SECURITY_ATTRIBUTES {
        nLength: core::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: data.as_ptr() as *mut core::ffi::c_void,
        bInheritHandle: false.into(),
    };
    Ok(Box::new(SecBuf {
        data,
        sa,
        user_sid,
        service_sid,
    }))
}

/// Texto `S-1-...` de um SID (só para testes/diagnóstico; nunca logar o do usuário).
pub fn sid_to_string(b: &[u8]) -> String {
    let sid = unsafe { &*(b.as_ptr() as *const SID) };
    let subs = unsafe {
        core::slice::from_raw_parts(sid.SubAuthority.as_ptr(), sid.SubAuthorityCount as usize)
    };
    let mut s = format!("S-1-{}", sid.IdentifierAuthority.Value[5]);
    for v in subs {
        s.push('-');
        s.push_str(&v.to_string());
    }
    s
}
