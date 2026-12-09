use std::time::{Duration, Instant};

use lc_server::config::ServerConfig;
use lc_server::start;
use mock_sender::config::MockConfig;
use mock_sender::faults::Faults;

use super::{DecodeAction, VideoDecoderSession};

struct RecoveryResult {
    requests: usize,
    recoveries: usize,
    decoded_frames: usize,
    sender_active_at_end: bool,
}

#[derive(Default)]
struct RecoveryState {
    awaiting_recovery: bool,
    requests: usize,
    recoveries: usize,
    decoded_frames: usize,
}

fn handle_event(
    event: lc_server::frames::VideoSourceEvent,
    pipeline: &mut VideoDecoderSession,
    server: &lc_server::ServerHandle,
    source: &mut lc_server::frames::VideoFrameSource,
    state: &mut RecoveryState,
) {
    for action in pipeline.handle(event) {
        match action {
            DecodeAction::RequestKeyframe { session_id, stream } => {
                assert!(
                    !state.awaiting_recovery,
                    "decoder requested multiple keyframes before recovery"
                );
                state.awaiting_recovery = true;
                state.requests += 1;
                server
                    .request_keyframe(&session_id, stream)
                    .expect("keyframe request reaches active session");
            }
            DecodeAction::Decoded { frame, .. } => {
                state.decoded_frames += 1;
                if state.awaiting_recovery && frame.keyframe {
                    state.awaiting_recovery = false;
                    state.recoveries += 1;
                }
            }
            DecodeAction::Error { message, .. } => {
                tracing::debug!(%message, "decoder reported a recoverable fault");
            }
            DecodeAction::Recovered => {}
            DecodeAction::Configured { .. } | DecodeAction::SoftwareFallback { .. } => {}
        }
    }
    for request in source.take_keyframe_requests() {
        server
            .request_keyframe(&request.session_id, request.stream)
            .expect("queue keyframe request reaches active session");
    }
}

async fn run_fault_recovery(
    corrupt_percent: u8,
    loss_percent: u8,
    duration: Duration,
) -> RecoveryResult {
    let dir = tempfile::tempdir().expect("test data dir");
    let mut server = start(ServerConfig::for_tests(dir.path().to_owned(), true))
        .await
        .expect("test server starts");
    let port = server.local_port();
    let token = server
        .trust()
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pair_token()
        .to_owned();
    let mut source = server.video_frames();
    let faults = Faults {
        corrupt_percent,
        loss_percent,
        ..Faults::default()
    };
    let sender = tokio::spawn(mock_sender::session::run(MockConfig {
        hosts: vec!["127.0.0.1".to_owned()],
        port,
        token: Some(token),
        device_id: "decode-fault-device".to_owned(),
        device_name: "Decoder fault mock".to_owned(),
        device_key: None,
        state_file: None,
        file: Some(fixture_path()),
        loop_video: true,
        fps: 30,
        audio: false,
        tone: 440.0,
        seconds: None,
        rotation_hint: 0,
        size: (1920, 1080),
        faults,
    }));

    let mut pipeline = VideoDecoderSession::new(false);
    let mut state = RecoveryState::default();
    let deadline = Instant::now() + duration;
    let completed = tokio::time::timeout(duration + Duration::from_secs(5), async {
        while Instant::now() < deadline {
            let remaining = deadline.saturating_duration_since(Instant::now());
            let Ok(event) = tokio::time::timeout(remaining, source.recv_event()).await else {
                break;
            };
            handle_event(event, &mut pipeline, &server, &mut source, &mut state);
        }
        let recovery_deadline = Instant::now() + Duration::from_secs(2);
        while state.awaiting_recovery && Instant::now() < recovery_deadline {
            let remaining = recovery_deadline.saturating_duration_since(Instant::now());
            let Ok(event) = tokio::time::timeout(remaining, source.recv_event()).await else {
                break;
            };
            handle_event(event, &mut pipeline, &server, &mut source, &mut state);
        }
    })
    .await;
    let sender_active_at_end = !sender.is_finished();
    sender.abort();
    let _ = sender.await;
    server.shutdown().await;
    completed.expect("fault run finishes before its hard timeout");

    RecoveryResult {
        requests: state.requests,
        recoveries: state.recoveries,
        decoded_frames: state.decoded_frames,
        sender_active_at_end,
    }
}

fn fixture_path() -> std::path::PathBuf {
    std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/hd30.h264")
}

#[tokio::test]
async fn loss_fault_requests_keyframe_and_recovers() {
    let result = run_fault_recovery(0, 10, Duration::from_secs(5)).await;
    assert!(result.requests > 0, "loss must cause a keyframe request");
    assert_eq!(result.requests, result.recoveries);
    assert!(result.decoded_frames > 10);
    assert!(
        result.sender_active_at_end,
        "session remains live at test end"
    );
}

#[tokio::test(flavor = "multi_thread")]
#[ignore = "FT-3.01 prescribed two-minute corruption soak; run explicitly"]
async fn ft_3_01_corrupt_five_percent_recovers_without_request_spam_for_two_minutes() {
    let result = run_fault_recovery(5, 0, Duration::from_secs(120)).await;
    assert!(
        result.requests > 0,
        "corruption must cause a keyframe request"
    );
    assert_eq!(result.requests, result.recoveries);
    assert!(
        result.sender_active_at_end,
        "session remains live after two minutes"
    );
    assert!(
        result.decoded_frames > 0,
        "decoder produces frames during the soak"
    );
}
