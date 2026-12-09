//! UT (H0) de agregação + IT-4.07 com pipe local real (cliente = o teste).

use std::fs::OpenOptions;
use std::io::Read;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use super::*;
use crate::vcam::Vcam;
use crate::vcam::protocol::{HEADER_SIZE, TICK_US, nv12_len, read_header};

fn at(base: Instant, ms: u64) -> Instant {
    base + Duration::from_millis(ms)
}

#[test]
fn agrega_p50_p95_fps_e_populacao() {
    let m = VcamMetrics::new();
    let base = Instant::now();
    // 100 quadros a cada 33 ms; latência i ms (1..=100).
    for i in 1..=100u64 {
        let end = at(base, i * 33);
        m.record_delivery(end - Duration::from_millis(i), end, i % 2 == 0);
    }
    let now = at(base, 3_400);
    let s = m.snapshot(now, 0, Duration::from_secs(60));
    assert_eq!(s.samples, 100);
    assert_eq!(s.delivered_total, 100);
    let l = s.reception_to_write.unwrap();
    assert_eq!((l.p50, l.p95), (50_000, 95_000)); // nearest-rank, µs
    let fps = s.delivered_fps.unwrap();
    assert!((fps - 1000.0 / 33.0).abs() < 0.01, "fps {fps}");
    assert_eq!(
        (s.origin_reception_frames, s.origin_compose_frames),
        (50, 50)
    );
    assert_eq!(s.drops, 0);
}

#[test]
fn rastro_so_recepcao_na_janela_em_ordem() {
    let m = VcamMetrics::new();
    let base = Instant::now();
    for i in 1..=4u64 {
        let end = at(base, i * 100);
        m.record_delivery(end - Duration::from_millis(i), end, i != 2);
    }
    let t = m.trace(at(base, 400), Duration::from_millis(250));
    let lat: Vec<u64> = t.iter().map(|p| p[1]).collect();
    assert_eq!(lat, vec![3_000, 4_000]); // i=1 fora da janela, i=2 sem recepção
    assert!(t[0][0] < t[1][0]);
}

#[test]
fn janela_exclui_amostras_antigas_e_fps_precisa_de_dois_quadros() {
    let m = VcamMetrics::new();
    let base = Instant::now();
    for i in 0..10u64 {
        m.record_delivery(at(base, i * 100), at(base, i * 100 + 1), true);
    }
    let now = at(base, 1_000);
    // Janela de 250 ms: só as escritas em 801 e 901 ms.
    let s = m.snapshot(now, 0, Duration::from_millis(250));
    assert_eq!(s.samples, 2);
    assert!((s.delivered_fps.unwrap() - 10.0).abs() < 0.01);
    assert_eq!(s.delivered_total, 10);
    let one = m.snapshot(now, 0, Duration::from_millis(150));
    assert_eq!((one.samples, one.delivered_fps), (1, None));
    let none = m.snapshot(at(base, 5_000), 0, Duration::from_millis(100));
    assert_eq!((none.samples, none.reception_to_write), (0, None));
}

#[test]
fn descartes_somam_sobrescritas_e_falhas_e_reset_rebaseia() {
    let m = VcamMetrics::new();
    m.record_write_failure();
    let s = m.snapshot(Instant::now(), 5, Duration::from_secs(1));
    assert_eq!((s.slot_overwrites, s.write_failures, s.drops), (5, 1, 6));
    m.reset(5);
    let s = m.snapshot(Instant::now(), 7, Duration::from_secs(1));
    assert_eq!(
        (
            s.slot_overwrites,
            s.write_failures,
            s.drops,
            s.delivered_total
        ),
        (2, 0, 2, 0)
    );
}

#[test]
fn anel_limitado_mantem_so_as_ultimas_amostras() {
    let m = VcamMetrics::new();
    let base = Instant::now();
    for i in 0..(CAPACITY as u64 + 10) {
        m.record_delivery(at(base, i), at(base, i), false);
    }
    let s = m.snapshot(at(base, CAPACITY as u64 + 20), 0, Duration::from_secs(3600));
    assert_eq!(s.samples, CAPACITY);
    assert_eq!(s.delivered_total, CAPACITY as u64 + 10);
}

#[test]
fn snapshot_serializa_sem_payload() {
    let json = serde_json::to_string(&VcamMetricsSnapshot::default()).unwrap();
    assert!(json.contains("\"drops\":0") && json.contains("\"reception_to_write\":null"));
}

fn unique_name() -> String {
    static N: AtomicU32 = AtomicU32::new(0);
    format!(
        r"\\.\pipe\LocalCameraMetrics-{}-{}",
        std::process::id(),
        N.fetch_add(1, Ordering::Relaxed)
    )
}

/// IT-4.07 (local, H0): 1080p30 sintético por pipe real; cliente lê ~3 s.
#[test]
fn it_4_07_pipe_real_1080p30_fps_drops_e_latencia() {
    const RUN: Duration = Duration::from_secs(3);
    let name = unique_name();
    let v = Vcam::start(&name).expect("start");
    // Produtor: 1 quadro 1080p do padrão existente, reenviado a 30 fps (o gerador do
    // padrão em build debug não sustenta 30 fps; aqui o que se mede é o canal).
    let mut frame = Vec::new();
    crate::vcam::pattern::fill_pattern(&mut frame, 1920, 1080, 0);
    let stop = Arc::new(AtomicBool::new(false));
    let producer = {
        let (v, stop) = (v.clone(), stop.clone());
        std::thread::spawn(move || {
            let mut next = Instant::now();
            while !stop.load(Ordering::Acquire) {
                next += Duration::from_micros(TICK_US);
                v.push_frame(&frame, 1920, 1080, 0);
                std::thread::sleep(next.saturating_duration_since(Instant::now()));
            }
        })
    };
    let payload = nv12_len(1920, 1080).unwrap();
    let (tx, rx) = mpsc::channel::<usize>();
    let client = std::thread::spawn(move || {
        let end = Instant::now() + Duration::from_secs(2);
        let mut f = loop {
            match OpenOptions::new().read(true).open(&name) {
                Ok(f) => break f,
                Err(e) => {
                    assert!(Instant::now() < end, "conexao falhou: {e}");
                    std::thread::sleep(Duration::from_millis(5));
                }
            }
        };
        let (mut hdr, mut body) = ([0u8; HEADER_SIZE], vec![0u8; payload]);
        let stop = Instant::now() + RUN;
        let mut n = 0;
        while Instant::now() < stop {
            f.read_exact(&mut hdr).expect("header");
            let h = read_header(&hdr);
            assert_eq!((h.w, h.h), (1920, 1080));
            f.read_exact(&mut body).expect("payload");
            n += 1;
        }
        let _ = tx.send(n);
    });
    // Prazo duro interno de 15 s (a falha derruba o servidor via Drop e destrava o cliente).
    let received = rx
        .recv_timeout(Duration::from_secs(15))
        .expect("prazo de 15 s vencido");
    let _ = client.join();
    stop.store(true, Ordering::Release);
    let _ = producer.join();
    let s = v.metrics_snapshot(Duration::from_secs(60));
    v.stop();
    eprintln!("IT-4.07 snapshot: {}", serde_json::to_string(&s).unwrap());
    assert!(received >= 80, "cliente leu {received}");
    let fps = s.delivered_fps.expect("fps");
    assert!((fps - 30.0).abs() <= 2.0, "fps {fps}");
    assert_eq!(s.drops, 0, "{s:?}");
    assert!(s.reception_to_write.expect("p95").p95 > 0);
}

#[test]
fn decoded_to_write_e_distribuicao_separada() {
    use crate::vcam::slot::Stamp;
    let m = VcamMetrics::new();
    let base = Instant::now();
    for i in 1..=100u64 {
        let end = at(base, i * 33);
        // recepção 40 ms antes do fim; decodificado i ms antes; os pares ímpares sem `decoded`.
        let stamp = Stamp {
            origin: end - Duration::from_millis(40),
            decoded: (i % 2 == 0).then(|| end - Duration::from_millis(i)),
            from_reception: true,
        };
        m.record_stamped(stamp, end);
    }
    let s = m.snapshot(at(base, 3_400), 0, Duration::from_secs(60));
    assert_eq!(s.samples, 100);
    assert_eq!(s.decoded_samples, 50);
    assert_eq!(s.reception_to_write.unwrap().p95, 40_000);
    assert_eq!(s.decoded_to_write_max_us, Some(100_000));
    assert_eq!(s.decoded_to_write.unwrap().p50, 50_000);
}
