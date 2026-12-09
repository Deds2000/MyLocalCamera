use std::time::{Duration, Instant};

use desktop_lib::metrics::{FrameTimes, LatencyTracker, PushError};

fn frame(base: Instant, ms: u64) -> FrameTimes {
    FrameTimes {
        received: base + Duration::from_millis(ms),
        decoded: base + Duration::from_millis(ms + 1),
        composed: base + Duration::from_millis(ms + 3),
        jpeg_sent: base + Duration::from_millis(ms + 6),
    }
}

#[test]
fn percentiles_fps_and_caller_drops() {
    let base = Instant::now();
    let mut tracker = LatencyTracker::new(10, Duration::from_secs(600));
    for i in 0..20 {
        let mut f = frame(base, i * 10);
        f.decoded += Duration::from_millis(i);
        f.composed += Duration::from_millis(i);
        f.jpeg_sent += Duration::from_millis(i);
        tracker.push(f).unwrap();
    }
    let report = tracker.report(base + Duration::from_millis(215), 7);
    assert_eq!(report.samples, 10);
    let decode = report.receive_to_decode.unwrap();
    assert_eq!(decode.p50, 15_000);
    assert_eq!(decode.p95, 20_000);
    assert_eq!(report.decode_to_compose.unwrap().p50, 2_000);
    assert_eq!(report.receive_to_compose.unwrap().p50, 17_000);
    assert_eq!(report.compose_to_send.unwrap().p95, 3_000);
    assert_eq!(report.receive_to_send.unwrap().p50, 20_000);
    assert_eq!(report.drops, 7);
    assert!((report.fps.unwrap() - 1000.0 / 11.0).abs() < 0.01);
}

#[test]
fn rejects_bad_order_and_prunes_old_samples() {
    let base = Instant::now();
    let mut tracker = LatencyTracker::new(3, Duration::from_secs(2));
    let mut invalid = frame(base, 0);
    invalid.composed = invalid.decoded - Duration::from_millis(1);
    assert_eq!(tracker.push(invalid), Err(PushError::InvalidOrder));
    tracker.push(frame(base, 0)).unwrap();
    tracker.push(frame(base, 1_000)).unwrap();
    tracker.push(frame(base, 3_000)).unwrap();
    assert_eq!(
        tracker.push(frame(base, 2_000)),
        Err(PushError::InvalidOrder)
    );
    let report = tracker.report(base + Duration::from_millis(3_006), 0);
    assert_eq!(report.samples, 2);
    assert!(report.fps.is_some());
}

#[test]
fn fps_absent_for_single_send() {
    let mut tracker = LatencyTracker::default();
    let sample = frame(Instant::now(), 0);
    tracker.push(sample).unwrap();
    assert_eq!(tracker.report(sample.jpeg_sent, 0).fps, None);
}

#[test]
fn report_prunes_after_stream_stops() {
    let base = Instant::now();
    let mut tracker = LatencyTracker::new(10, Duration::from_secs(2));
    tracker.push(frame(base, 0)).unwrap();
    let report = tracker.report(base + Duration::from_secs(3), 0);
    assert_eq!(report.samples, 0);
    assert_eq!(report.receive_to_compose, None);
    assert_eq!(report.fps, None);
}
