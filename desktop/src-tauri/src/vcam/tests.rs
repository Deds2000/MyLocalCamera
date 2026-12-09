//! UT-4.05â€“08 (H0) e um teste com pipe local real. Todos com prazo interno.

use std::fs::OpenOptions;
use std::io::Read;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};

use super::Vcam;
use super::protocol::*;
use super::sec::{build_sd, sid_to_string};
use super::slot::FrameSlot;

fn unique_name() -> String {
    static N: AtomicU32 = AtomicU32::new(0);
    format!(
        r"\\.\pipe\LocalCameraTest-{}-{}",
        std::process::id(),
        N.fetch_add(1, Ordering::Relaxed)
    )
}

/// Abre o cliente, repetindo em ERROR_PIPE_BUSY (231): com 1 instância há uma
/// janela curta entre desconectar e voltar a escutar.
fn open_retry(name: &str) -> std::fs::File {
    let end = Instant::now() + Duration::from_secs(2);
    loop {
        match OpenOptions::new().read(true).open(name) {
            Ok(c) => return c,
            Err(e) => {
                assert!(Instant::now() < end, "conexao falhou: {e}");
                std::thread::sleep(Duration::from_millis(5));
            }
        }
    }
}

/// Espera `cond` atÃ© `ms`; falha o teste no prazo.
fn wait_for(ms: u64, what: &str, cond: impl Fn() -> bool) {
    let end = Instant::now() + Duration::from_millis(ms);
    while !cond() {
        assert!(Instant::now() < end, "prazo vencido: {what}");
        std::thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn ut_4_05_header_e_stride() {
    let h = FrameHeader {
        w: 1920,
        h: 1080,
        format: FORMAT_NV12,
        seq: 7,
        pts_us: 123_456,
    };
    let mut b = [0u8; HEADER_SIZE];
    write_header(&mut b, &h);
    assert_eq!(&b[0..4], &1920u32.to_le_bytes());
    assert_eq!(read_header(&b), h);
    assert_eq!(nv12_len(1920, 1080), Some(3_110_400));
    assert_eq!(nv12_len(3, 2), None);
    // 4x2 com stride 8: Y = 2 linhas, UV = 1 linha; padding (0xEE) Ã© descartado.
    let mut src = vec![0xEEu8; 8 * 3];
    src[0..4].copy_from_slice(&[1, 2, 3, 4]);
    src[8..12].copy_from_slice(&[5, 6, 7, 8]);
    src[16..20].copy_from_slice(&[9, 10, 11, 12]);
    let mut out = Vec::new();
    assert!(append_nv12_strided(&mut out, &src, 4, 2, 8));
    assert_eq!(out, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
    assert!(!append_nv12_strided(&mut Vec::new(), &src[..10], 4, 2, 8));
    assert!(!append_nv12_strided(&mut Vec::new(), &src, 4, 2, 3));
}

#[test]
fn ut_4_07_consumidor_lento_conta_descartes_e_limita_memoria() {
    let slot = FrameSlot::default();
    let frame = vec![0x55u8; 640 * 360 * 3 / 2];
    let t0 = Instant::now();
    for i in 0..1000u64 {
        slot.push_message(640, 360, i, i, &frame);
    }
    assert!(t0.elapsed() < Duration::from_secs(5), "push bloqueou");
    assert_eq!(slot.drops(), 999);
    assert!(slot.capacity() <= (HEADER_SIZE + frame.len()) * 2);
    let mut out = Vec::new();
    assert!(slot.take(&mut out, Duration::from_millis(50)));
    assert_eq!(read_header(&out).seq, 999); // sÃ³ o mais recente sobrevive
    assert!(!slot.take(&mut out, Duration::from_millis(10)));
}

#[test]
fn slot_troca_buffers_sem_realocar_em_regime() {
    let slot = FrameSlot::default();
    let frame = vec![0x11u8; 640 * 360 * 3 / 2];
    let mut out = Vec::new();
    let mut ptrs = std::collections::HashSet::new();
    for i in 0..200u64 {
        slot.push_message(640, 360, i, i, &frame);
        assert!(slot.take(&mut out, Duration::from_millis(50)));
        assert_eq!(read_header(&out).seq, i);
        if i >= 3 {
            ptrs.insert(out.as_ptr() as usize);
        }
    }
    // No máximo 3 buffers circulam (ready, reserva, servidor).
    assert!(ptrs.len() <= 3, "{} buffers", ptrs.len());
    assert_eq!(slot.drops(), 0);
}

#[test]
fn ut_4_08_dacl_so_usuario_e_localservice() {
    use super::sec::{PIPE_FULL_ACCESS, PIPE_READ_ACCESS};
    use std::ffi::c_void;
    use windows::Win32::Foundation::{CloseHandle, HLOCAL, LocalFree};
    use windows::Win32::Security::Authorization::{GetSecurityInfo, SE_KERNEL_OBJECT};
    use windows::Win32::Security::{
        ACCESS_ALLOWED_ACE, ACL, AclSizeInformation, DACL_SECURITY_INFORMATION, GetAce,
        GetAclInformation, PSECURITY_DESCRIPTOR,
    };

    let sd = build_sd(PIPE_FULL_ACCESS, PIPE_READ_ACCESS).expect("sd");
    assert_eq!(sid_to_string(&sd.service_sid), "S-1-5-19");
    assert_ne!(sd.user_sid, sd.service_sid);

    // Cria um pipe real e relê a DACL aplicada pelo sistema.
    let h = super::server::create_pipe(&unique_name()).expect("pipe");
    let mut pdacl: *mut ACL = std::ptr::null_mut();
    let mut psd = PSECURITY_DESCRIPTOR::default();
    let err = unsafe {
        GetSecurityInfo(
            h,
            SE_KERNEL_OBJECT,
            DACL_SECURITY_INFORMATION,
            None,
            None,
            Some(&mut pdacl),
            None,
            Some(&mut psd),
        )
    };
    assert_eq!(err.0, 0, "GetSecurityInfo");
    // ACL_SIZE_INFORMATION: AceCount, AclBytesInUse, AclBytesFree (3 x u32).
    let mut info = [0u32; 3];
    unsafe {
        GetAclInformation(
            pdacl,
            info.as_mut_ptr() as *mut c_void,
            12,
            AclSizeInformation,
        )
    }
    .expect("acl info");
    assert_eq!(info[0], 2, "exatamente 2 ACEs");
    let mut found = Vec::new();
    for i in 0..info[0] {
        let mut p: *mut c_void = std::ptr::null_mut();
        unsafe { GetAce(pdacl, i, &mut p) }.expect("ace");
        let ace = unsafe { &*(p as *const ACCESS_ALLOWED_ACE) };
        assert_eq!(ace.Header.AceType, 0, "ACE de permissao");
        let sid = unsafe {
            std::slice::from_raw_parts(&ace.SidStart as *const u32 as *const u8, 8 + 4 * 5)
        };
        let sid_str = sid_to_string(sid);
        found.push((sid_str, ace.Mask));
    }
    unsafe {
        let _ = LocalFree(Some(HLOCAL(psd.0)));
        let _ = CloseHandle(h);
    }
    let user = sid_to_string(&sd.user_sid);
    assert!(
        found.contains(&(user, PIPE_FULL_ACCESS)),
        "usuario full: {found:?}"
    );
    assert!(
        found.contains(&("S-1-5-19".to_string(), PIPE_READ_ACCESS)),
        "localservice leitura: {found:?}"
    );
}

#[test]
fn reconecta_apos_cliente_fechar_logo_e_detecta_sem_quadros() {
    let name = unique_name();
    let v = Vcam::start(&name).expect("start");
    // Conecta e fecha imediatamente; sem nenhum push, a contagem deve voltar a 0 em <= 1 s.
    let c = OpenOptions::new()
        .read(true)
        .open(&name)
        .expect("conectar 1");
    drop(c);
    wait_for(1000, "consumidor=0 sem push (1)", || v.consumers() == 0);
    // Reconecta: o servidor precisa estar apto a aceitar de novo.
    let c = open_retry(&name);
    wait_for(1000, "consumidor=1", || v.consumers() == 1);
    let t0 = Instant::now();
    drop(c);
    wait_for(1000, "consumidor=0 sem push (2)", || v.consumers() == 0);
    assert!(t0.elapsed() < Duration::from_secs(1));
    assert_eq!(v.status().frames_sent, 0);
    v.stop();
}

#[test]
fn sem_consumidor_push_nao_enfileira_nem_conta() {
    let v = Vcam::start(&unique_name()).expect("start");
    let f = vec![0u8; 64 * 36 * 3 / 2];
    assert!(v.push_frame(&f, 64, 36, 0));
    assert!(!v.push_frame(&f[..10], 64, 36, 0));
    let s = v.status();
    assert_eq!((s.consumers, s.frames_sent, s.frames_dropped), (0, 0, 0));
    assert!(!s.in_use && s.running);
    v.stop();
    assert!(!v.status().running);
}

#[test]
fn ut_4_06_pipe_real_conexao_quadros_e_contagem() {
    let name = unique_name();
    let v = Vcam::start(&name).expect("start");
    v.start_test_pattern(64, 36);
    let deadline = Instant::now() + Duration::from_secs(20);
    let mut client = loop {
        match OpenOptions::new().read(true).open(&name) {
            Ok(c) => break c,
            Err(e) => {
                assert!(Instant::now() < deadline, "conexao falhou: {e}");
                std::thread::sleep(Duration::from_millis(10));
            }
        }
    };
    wait_for(5000, "consumidor=1", || v.consumers() == 1);
    assert!(v.status().in_use);
    let size = nv12_len(64, 36).unwrap();
    let mut seqs = Vec::new();
    for _ in 0..4 {
        let mut hdr = [0u8; HEADER_SIZE];
        client.read_exact(&mut hdr).expect("header");
        let h = read_header(&hdr);
        assert_eq!((h.w, h.h, h.format), (64, 36, FORMAT_NV12));
        let mut payload = vec![0u8; size];
        client.read_exact(&mut payload).expect("payload");
        seqs.push(h.seq);
    }
    assert!(
        seqs.windows(2).all(|w| w[1] > w[0]),
        "seq crescente: {seqs:?}"
    );
    drop(client);
    wait_for(5000, "consumidor=0", || v.consumers() == 0);
    assert!(v.status().frames_sent >= 4);
    let t0 = Instant::now();
    v.stop();
    assert!(t0.elapsed() < Duration::from_secs(4), "stop demorou");
}

#[test]
fn ft_4_07_pipe_cheio_nao_bloqueia_e_descartes_sao_contados() {
    let name = unique_name();
    let v = Vcam::start(&name).expect("start");
    v.start_test_pattern(1920, 1080);
    let client = OpenOptions::new().read(true).open(&name).expect("conectar");
    wait_for(5000, "consumidor=1", || v.consumers() == 1);
    // Cliente conectado que nunca lÃª: o escritor trava no pipe, o produtor nÃ£o.
    let f = vec![0u8; 1920 * 1080 * 3 / 2];
    let t0 = Instant::now();
    for i in 0..30 {
        assert!(v.push_frame(&f, 1920, 1080, i));
    }
    assert!(t0.elapsed() < Duration::from_secs(3), "producao bloqueou");
    wait_for(8000, "descartes contados", || v.status().frames_dropped > 0);
    drop(client);
    wait_for(8000, "consumidor=0", || v.consumers() == 0);
    v.stop();
}
