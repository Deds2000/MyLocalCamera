//! Decodifica um fixture H.264 real pelo MFT de hardware (sem aparelho).
//! Pula sem falhar quando não há decoder de GPU.

use std::fs;
use std::path::PathBuf;
use std::sync::mpsc;
use std::time::Duration;

use desktop_lib::decode::H264Decoder;
use desktop_lib::decode::annexb::sps_dimensions;
use lc_testkit::annexb::{is_idr, split_access_units};

#[test]
fn hardware_decoder_outputs_at_least_sixty_frames() {
    // Executa em thread própria para que um travamento do driver vire falha.
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/hd30.h264");
        let data = fs::read(path).expect("fixture hd30.h264");
        let ranges = split_access_units(&data);
        let (width, height) = ranges
            .iter()
            .find_map(|r| sps_dimensions(&data[r.clone()]).ok().flatten())
            .expect("SPS");
        let mut decoder = H264Decoder::new(true).expect("decoder");
        decoder.configure(width, height, 30).expect("configure");
        if !decoder.is_hardware_active() {
            let _ = tx.send(None);
            return;
        }
        let mut frames = 0usize;
        let mut first_out: Option<usize> = None;
        let mut lag_max = 0usize;
        for (index, range) in ranges.iter().enumerate() {
            let au = &data[range.clone()];
            match decoder.send(au, is_idr(au), index as u64 * 33_333) {
                Ok(frame) => {
                    if frame.is_some() {
                        frames += 1;
                        first_out.get_or_insert(index);
                    }
                    // Quadros retidos: entradas enviadas menos quadros devolvidos.
                    lag_max = lag_max.max(index + 1 - frames);
                }
                Err(error) => eprintln!("hw decode error at {index}: {error}"),
            }
        }
        eprintln!("hw first output at input #{first_out:?}, max frames held {lag_max}");
        // Modo de baixa latência: sem ele a GPU retinha até 15 quadros (~500 ms).
        assert!(
            lag_max <= 2,
            "hardware decoder held {lag_max} frames (low-latency mode off?)"
        );
        frames += decoder.flush().map_or(0, |v| v.len());
        let _ = tx.send(Some(frames));
    });
    match rx.recv_timeout(Duration::from_secs(60)) {
        Ok(None) => eprintln!("skip: no hardware H.264 decoder available"),
        Ok(Some(frames)) => {
            eprintln!("hw frames out: {frames}");
            assert!(
                frames >= 60,
                "hardware decoder yielded only {frames} frames"
            );
        }
        Err(_) => panic!("hardware decoder hung (no result in 60 s)"),
    }
}
