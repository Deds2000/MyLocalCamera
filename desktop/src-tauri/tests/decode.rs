use std::fs;
use std::path::PathBuf;

use desktop_lib::decode::annexb::sps_dimensions;
use desktop_lib::decode::queue::FrameQueue;
use desktop_lib::decode::{DecodeEvent, DecodedFrame, H264Decoder};
use lc_testkit::annexb::{is_idr, split_access_units};

#[path = "decode/hardware.rs"]
mod hardware;

fn fixture(name: &str) -> Vec<u8> {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures")
        .join(name);
    fs::read(path).expect("fixture must be present in the repository workspace")
}

fn first_dimensions(data: &[u8], ranges: &[std::ops::Range<usize>]) -> (u32, u32) {
    ranges
        .iter()
        .find_map(|range| sps_dimensions(&data[range.clone()]).ok().flatten())
        .expect("fixture must include a valid SPS")
}

fn configured_decoder(width: u32, height: u32) -> H264Decoder {
    let mut decoder = H264Decoder::new(false).expect("software decoder construction");
    decoder
        .configure(width, height, 30)
        .expect("configure software decoder");
    assert!(!decoder.is_hardware_active());
    decoder
}

fn decode_all(
    decoder: &mut H264Decoder,
    data: &[u8],
    ranges: &[std::ops::Range<usize>],
) -> Vec<DecodedFrame> {
    let mut decoded = Vec::new();
    for (index, range) in ranges.iter().enumerate() {
        let au = &data[range.clone()];
        let frames = decoder
            .send(au, is_idr(au), index as u64 * 33_333)
            .unwrap_or_else(|error| panic!("access unit {index} failed: {error}"));
        decoded.extend(frames);
    }
    decoded.extend(decoder.flush().expect("flush decoder"));
    decoded
}

#[test]
fn queue_drops_oldest_non_key_and_counts_it() {
    let mut queue = FrameQueue::with_capacity(3);
    assert!(queue.push(0, true));
    assert!(queue.push(1, false));
    assert!(queue.push(2, false));
    assert!(queue.push(3, true));

    assert_eq!(queue.len(), 3);
    assert_eq!(queue.dropped_frames(), 1);
    assert_eq!(queue.pop(), Some(0));
    assert_eq!(queue.pop(), Some(2));
    assert_eq!(queue.pop(), Some(3));
    assert!(queue.is_empty());
}

#[test]
fn queue_preserves_keyframes_when_full_of_keyframes() {
    let mut queue = FrameQueue::with_capacity(2);
    assert!(queue.push(1, true));
    assert!(queue.push(2, true));
    assert!(!queue.push(3, false));

    assert_eq!(queue.dropped_frames(), 1);
    assert_eq!(queue.pop(), Some(1));
    assert_eq!(queue.pop(), Some(2));
}

#[test]
fn queue_replaces_oldest_keyframe_with_a_new_keyframe() {
    let mut queue = FrameQueue::with_capacity(2);
    assert!(queue.push(1, true));
    assert!(queue.push(2, true));
    assert!(queue.push(3, true));

    assert_eq!(queue.dropped_frames(), 1);
    assert_eq!(queue.pop(), Some(2));
    assert_eq!(queue.pop(), Some(3));
}

#[test]
fn ut_3_05_software_decodes_hd30_as_nv12() {
    let data = fixture("hd30.h264");
    let ranges = split_access_units(&data);
    assert_eq!(ranges.len(), 300);
    let (width, height) = first_dimensions(&data, &ranges);
    assert_eq!((width, height), (1920, 1080));
    let mut decoder = configured_decoder(width, height);

    let decoded = decode_all(&mut decoder, &data, &ranges);
    assert_eq!(
        decoded.len(),
        300,
        "diagnostics={:?}; events={:?}; output sample={:?}",
        decoder.diagnostics(),
        decoder.take_events(),
        decoded
            .iter()
            .take(12)
            .map(|frame| (frame.pts_us, frame.width, frame.height))
            .collect::<Vec<_>>()
    );
    assert!(decoded.iter().all(|frame| {
        frame.width == 1920 && frame.height == 1080 && frame.data.len() == 1920 * 1080 * 3 / 2
    }));
}

#[test]
fn ut_3_06_skips_until_first_idr() {
    let data = fixture("no-idr-start.h264");
    let ranges = split_access_units(&data);
    let first_idr = ranges
        .iter()
        .position(|range| is_idr(&data[range.clone()]))
        .expect("fixture eventually has an IDR");
    assert!(first_idr > 0);
    let (width, height) = first_dimensions(&data, &ranges);
    let mut decoder = configured_decoder(width, height);

    for (index, range) in ranges.iter().take(first_idr).enumerate() {
        let au = &data[range.clone()];
        assert!(
            decoder
                .send(au, false, index as u64 * 33_333)
                .unwrap()
                .is_none()
        );
    }
    let decoded = decode_all(&mut decoder, &data[ranges[first_idr].start..], &{
        let shifted = &data[ranges[first_idr].start..];
        split_access_units(shifted)
    });
    assert!(!decoded.is_empty());
    assert!(decoder.take_events().is_empty());
}

#[test]
fn ut_3_07_corruption_requests_keyframe_and_recovers() {
    let data = fixture("corrupt.h264");
    let ranges = split_access_units(&data);
    let (width, height) = first_dimensions(&data, &ranges);
    let mut decoder = configured_decoder(width, height);
    let mut request_count = 0;
    let mut recovered = 0;
    let mut errors = 0;
    let mut request_index = None;
    let mut recovery_keyframe_pts = None;
    let mut recovered_after_keyframe = false;

    for (index, range) in ranges.iter().enumerate() {
        let au = &data[range.clone()];
        let output = match decoder.send(au, is_idr(au), index as u64 * 33_333) {
            Ok(Some(frame)) => {
                recovered += 1;
                Some(frame)
            }
            Ok(None) => None,
            Err(_) => {
                errors += 1;
                None
            }
        };
        let requests = decoder
            .take_events()
            .into_iter()
            .filter(|event| *event == DecodeEvent::RequestKeyframe)
            .count();
        request_count += requests;
        if requests > 0 && request_index.is_none() {
            request_index = Some(index);
            recovery_keyframe_pts = ranges
                .iter()
                .enumerate()
                .skip(index + 1)
                .find(|(_, next_range)| is_idr(&data[(*next_range).clone()]))
                .map(|(next_index, _)| next_index as u64 * 33_333);
        }
        if output.as_ref().is_some_and(|frame| {
            frame.keyframe && recovery_keyframe_pts.is_some_and(|pts| frame.pts_us >= pts)
        }) {
            recovered_after_keyframe = true;
        }
    }
    let drained = decoder.flush().expect("flush after corrupt fixture");
    recovered += drained.len();
    if drained
        .iter()
        .any(|frame| frame.keyframe && recovery_keyframe_pts.is_some_and(|pts| frame.pts_us >= pts))
    {
        recovered_after_keyframe = true;
    }
    let diagnostics = decoder.diagnostics();

    assert_eq!(
        request_count, 1,
        "one request per corruption burst; errors={errors}, recovered={recovered}, diagnostics={diagnostics:?}"
    );
    assert!(diagnostics.corruption_info_enabled);
    assert!(diagnostics.corruption_status_samples > 0);
    assert!(diagnostics.corrupt_output_frames > 0);
    assert!(
        recovery_keyframe_pts.is_some() && recovered_after_keyframe,
        "decoder must emit a decoded keyframe after the request; request_index={request_index:?}, recovery_pts={recovery_keyframe_pts:?}, diagnostics={diagnostics:?}"
    );
}

#[test]
fn ut_3_08_sps_change_reconfigures_output_dimensions() {
    let data = fixture("sps-change.h264");
    let ranges = split_access_units(&data);
    let (width, height) = first_dimensions(&data, &ranges);
    let mut decoder = configured_decoder(width, height);
    let decoded = decode_all(&mut decoder, &data, &ranges);
    let dimensions: std::collections::BTreeSet<_> = decoded
        .iter()
        .map(|frame| (frame.width, frame.height))
        .collect();

    assert!(
        dimensions.len() >= 2,
        "fixture changes resolution: {dimensions:?}"
    );
    assert!(
        decoded.iter().all(|frame| {
            frame.data.len() == frame.width as usize * frame.height as usize * 3 / 2
        })
    );
}

/// Run explicitly with `LOCALCAMERA_FORCE_SW_DECODE=1`; kept out of the
/// default test run so software fallback is verified in an isolated process.
#[test]
#[ignore = "requires LOCALCAMERA_FORCE_SW_DECODE=1; invoke this case explicitly"]
fn ft_3_05_forced_software_fallback_meets_frame_rate() {
    assert_eq!(
        std::env::var("LOCALCAMERA_FORCE_SW_DECODE").as_deref(),
        Ok("1")
    );
    let data = fixture("hd30.h264");
    let ranges = split_access_units(&data);
    let mut decoder = H264Decoder::new(true).expect("decoder construction");
    decoder
        .configure(1920, 1080, 30)
        .expect("forced software configuration");
    assert!(!decoder.is_hardware_active());
    assert_eq!(decoder.take_events(), vec![DecodeEvent::SoftwareFallback]);

    let started = std::time::Instant::now();
    let decoded = decode_all(&mut decoder, &data, &ranges);
    let elapsed_s = started.elapsed().as_secs_f64();
    let fps = decoded.len() as f64 / elapsed_s;

    assert_eq!(decoded.len(), 300);
    assert!(fps >= 25.0, "software fallback ran at {fps:.1} fps");
}

#[test]
// Hardware qualification remains mandatory for F3-GATE, but must never be
// retried incidentally by the software suite while the driver hang is blocked.
#[ignore = "IT-3.04 GPU qualification is blocked; explicit --ignored run requires a resolved cause"]
fn it_3_04_hardware_and_software_luma_match() {
    hardware::compare_hardware_and_software();
}
