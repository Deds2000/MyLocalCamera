use super::pattern::{check_pattern_counter, decode_jpeg};
use desktop_lib::decode::{DecodeEvent, H264Decoder};
use desktop_lib::preview::{PREVIEW_FRAME_HEADER_BYTES, PreviewFrame, PreviewState};
use lc_protocol::flags;
use lc_server::config::ServerConfig;
use lc_server::events::{Decision, ServerEvent};
use lc_server::frames::{VideoFrame, VideoSourceEvent};
use lc_server::start;
use mock_sender::config::MockConfig;
use mock_sender::faults::Faults;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;
use tauri::ipc::{Channel, InvokeResponseBody};
use tokio::sync::mpsc;

fn fixture_path(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures")
        .join(name)
}

#[tokio::test]
async fn it301_pattern_stream_runs_through_preview_pump_and_channel() {
    const FPS: u64 = 4;
    const EXPECTED_FRAMES: usize = 30;

    let dir = tempfile::tempdir().expect("isolated server data");
    let mut server = start(ServerConfig::for_tests(dir.path().to_owned(), false))
        .await
        .expect("test server starts");
    let port = server.local_port();
    let token = server
        .trust()
        .lock()
        .unwrap_or_else(|poison| poison.into_inner())
        .pair_token()
        .to_owned();
    let mut source = server.video_frames();

    let (preview_tx, mut preview_rx) = mpsc::channel::<Vec<u8>>(40);
    let delivery_overflow = Arc::new(AtomicBool::new(false));
    let callback_overflow = Arc::clone(&delivery_overflow);
    let channel = Channel::new(move |body| {
        if let InvokeResponseBody::Raw(bytes) = body {
            if preview_tx.try_send(bytes).is_err() {
                callback_overflow.store(true, Ordering::Release);
            }
        } else {
            callback_overflow.store(true, Ordering::Release);
        }
        Ok(())
    });
    let state = PreviewState::new();
    state.start(channel);

    let sender = tokio::spawn(mock_sender::session::run(MockConfig {
        hosts: vec!["127.0.0.1".to_owned()],
        port,
        token: Some(token),
        device_id: "preview-pattern-test".to_owned(),
        device_name: "Preview test pattern".to_owned(),
        device_key: None,
        state_file: None,
        file: Some(fixture_path("pattern1080.h264")),
        loop_video: true,
        fps: FPS as u32,
        audio: false,
        tone: 440.0,
        seconds: None,
        rotation_hint: 0,
        size: (1920, 1080),
        faults: Faults::default(),
    }));

    let mut decoder = None;
    let mut rotation_hint = 0;
    let mut previous_pts = None;
    let mut decoded_frames = 0usize;
    let mut preview_frames = 0usize;
    let mut approval_requests = 0usize;
    let mut config_received = 0usize;
    let mut aus_received = 0usize;
    let mut jpeg_bytes = 0usize;
    let mut stage = "waiting for approval request or video event".to_owned();

    let timed = tokio::time::timeout(Duration::from_secs(15), async {
        while decoded_frames < EXPECTED_FRAMES || preview_frames < EXPECTED_FRAMES {
            let mut approval_to_decide = None;
            let mut keyframe_to_request = None;
            tokio::select! {
                event = server.events().recv() => {
                    stage = "handling server event".to_owned();
                    match event {
                        Some(ServerEvent::ApprovalRequested(request)) => {
                            approval_requests += 1;
                            if request.device_id == "preview-pattern-test" {
                                approval_to_decide = Some(request.request_id);
                            }
                        }
                        Some(_) => {}
                        None => return Err("server event stream closed".to_owned()),
                    }
                }
                event = source.recv_event(), if decoded_frames < EXPECTED_FRAMES => {
                    match event {
                        VideoSourceEvent::Presentation { .. } => {}
                        VideoSourceEvent::StreamConfig { config, .. } => {
                            config_received += 1;
                            stage = "configuring software decoder".to_owned();
                            let mut configured = H264Decoder::new(false)
                                .map_err(|error| error.to_string())?;
                            configured
                                .configure(config.width, config.height, config.fps)
                                .map_err(|error| error.to_string())?;
                            rotation_hint = config.rotation_hint;
                            decoder = Some(configured);
                        }
                        VideoSourceEvent::Frame(VideoFrame {
                            session_id,
                            stream,
                            flags: frame_flags,
                            pts_us,
                            received_at: _,
                            data,
                        }) => {
                            aus_received += 1;
                            stage = format!("decoding source AU at PTS {pts_us}");
                            let configured = decoder
                                .as_mut()
                                .ok_or_else(|| "AU arrived before STREAM_CONFIG".to_owned())?;
                            let decoded = configured
                                .send(&data, frame_flags & flags::KEYFRAME != 0, pts_us)
                                .map_err(|error| error.to_string())?;
                            for event in configured.take_events() {
                                if matches!(event, DecodeEvent::RequestKeyframe) {
                                    keyframe_to_request = Some((session_id.clone(), stream));
                                }
                            }
                            if let Some(frame) = decoded {
                                let expected_pts = decoded_frames as u64 * 1_000_000 / FPS;
                                if frame.pts_us != expected_pts {
                                    return Err(format!(
                                        "decoded frame {decoded_frames}: PTS {} != expected {expected_pts}",
                                        frame.pts_us
                                    ));
                                }
                                if let Some(previous) = previous_pts
                                    && frame.pts_us - previous != 1_000_000 / FPS
                                {
                                    return Err(format!(
                                        "non-contiguous decoded PTS: {previous} -> {}",
                                        frame.pts_us
                                    ));
                                }
                                previous_pts = Some(frame.pts_us);
                                state.publish(PreviewFrame {
                                    session_id,
                                    stream,
                                    rotation_hint,
                                    user_rotation: 0,
                                    mirror: false,
                                    frame,
                                });
                                decoded_frames += 1;
                            }
                        }
                    }
                }
                jpeg = preview_rx.recv(), if preview_frames < EXPECTED_FRAMES => {
                    stage = format!("receiving pump JPEG {}", preview_frames);
                    let bytes = jpeg.ok_or_else(|| "preview channel closed".to_owned())?;
                    if bytes.len() < PREVIEW_FRAME_HEADER_BYTES || &bytes[..4] != b"LCF3" {
                        return Err("preview frame timing header missing".to_owned());
                    }
                    let received_at_us = u64::from_le_bytes(
                        bytes[4..PREVIEW_FRAME_HEADER_BYTES]
                            .try_into()
                            .expect("timing header is eight bytes"),
                    );
                    if received_at_us != u64::MAX {
                        return Err("untimed software frame was incorrectly attributed".to_owned());
                    }
                    let jpeg = &bytes[PREVIEW_FRAME_HEADER_BYTES..];
                    let (width, height, pixels) = decode_jpeg(jpeg)?;
                    check_pattern_counter(&pixels, width, height, preview_frames as u64)?;
                    jpeg_bytes += jpeg.len();
                    preview_frames += 1;
                }
            }
            if let Some(request_id) = approval_to_decide
                && !server.decide(request_id, Decision::ApproveOnce)
            {
                return Err("pairing approval request was no longer pending".to_owned());
            }
            if let Some((session_id, stream)) = keyframe_to_request {
                server
                    .request_keyframe(&session_id, stream)
                    .map_err(|error| error.to_string())?;
            }
            stage = format!(
                "waiting for next event (approvals={approval_requests}, configs={config_received}, AUs={aus_received}, decoded={decoded_frames}, preview={preview_frames})"
            );
        }
        Ok::<(), String>(())
    })
    .await;

    let result = match timed {
        Ok(result) => result,
        Err(error) => Err(format!("15 s timeout: {error}")),
    };
    let queue_dropped = state.dropped_frames();
    state.stop();
    sender.abort();
    let sender_result = sender.await;
    server.shutdown().await;

    if let Err(error) = result {
        panic!("IT-3.01 failed while {stage}: {error}; sender={sender_result:?}");
    }
    assert_eq!(approval_requests, 1, "expected explicit pairing approval");
    assert_eq!(config_received, 1, "expected one STREAM_CONFIG");
    assert!(aus_received >= EXPECTED_FRAMES, "expected at least 30 AUs");
    assert_eq!(decoded_frames, EXPECTED_FRAMES);
    assert_eq!(preview_frames, EXPECTED_FRAMES);
    assert!(
        !delivery_overflow.load(Ordering::Acquire),
        "stub channel overflowed"
    );
    assert_eq!(queue_dropped, 0, "real pump queue should not drop at 4 fps");
    eprintln!(
        "IT-3.01 pump: frames={preview_frames}, source_fps={FPS} (correctness only; debug budget ~150 ms/frame; not production throughput—AT-3.04 app-real 30 fps remains separate), jpeg_mean_bytes={}, queue_dropped={queue_dropped}",
        jpeg_bytes / preview_frames
    );
}
