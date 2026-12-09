use std::collections::HashMap;
use std::time::{Duration, Instant};

use bytes::Bytes;
use lc_protocol::json::StreamConfig;
use lc_server::config::ServerConfig;
use lc_server::frames::{VideoFrame, VideoSourceEvent};
use lc_server::start;
use lc_testkit::annexb::{is_idr, split_access_units};
use mock_sender::config::MockConfig;
use mock_sender::faults::Faults;

use super::{DecodeAction, VideoDecoderSession};

#[test]
fn stream_config_and_video_events_reach_the_software_decoder() {
    let data = fixture();
    let access_units = split_access_units(&data);
    let session_id = "decode-session".to_owned();
    let mut pipeline = VideoDecoderSession::new(false);
    let configured = pipeline.handle(VideoSourceEvent::StreamConfig {
        session_id: session_id.clone(),
        config: stream_config(),
    });
    assert!(matches!(
        configured.as_slice(),
        [DecodeAction::Configured { .. }]
    ));

    let mut decoded = Vec::new();
    let base = Instant::now() - Duration::from_secs(1);
    let mut received_by_pts = HashMap::new();
    for (index, range) in access_units.iter().take(30).enumerate() {
        let au = &data[range.clone()];
        let pts_us = index as u64 * 33_333;
        let received_at = base + Duration::from_micros(index as u64);
        received_by_pts.insert(pts_us, received_at);
        decoded.extend(pipeline.handle(VideoSourceEvent::Frame(VideoFrame {
            session_id: session_id.clone(),
            stream: 1,
            flags: u8::from(is_idr(au)),
            pts_us,
            received_at,
            data: Bytes::copy_from_slice(au),
        })));
    }
    let frames: Vec<_> = decoded
        .into_iter()
        .filter_map(|action| match action {
            DecodeAction::Decoded {
                frame,
                rotation_hint,
                timing,
                ..
            } => Some((frame, rotation_hint, timing)),
            _ => None,
        })
        .collect();
    assert!(!frames.is_empty(), "video AUs produce decoded frames");
    assert!(frames.iter().all(|(frame, rotation_hint, _)| {
        frame.width == 1920
            && frame.height == 1080
            && frame.data.len() == 1920 * 1080 * 3 / 2
            && *rotation_hint == 90
    }));
    assert!(frames.iter().any(|(_, _, timing)| timing.is_some()));
    for (frame, _, timing) in frames {
        if let Some(timing) = timing {
            assert_eq!(received_by_pts.get(&frame.pts_us), Some(&timing.received));
            assert!(timing.decoded >= timing.received);
        }
    }
}

#[test]
fn decoder_keyframe_action_keeps_its_session_and_stream_identity() {
    let data = fixture_named("corrupt.h264");
    let access_units = split_access_units(&data);
    let session_id = "recovery-session".to_owned();
    let mut config = stream_config();
    config.stream = 2;
    let mut pipeline = VideoDecoderSession::new(false);
    pipeline.handle(VideoSourceEvent::StreamConfig {
        session_id: session_id.clone(),
        config,
    });

    let mut requests = Vec::new();
    let mut recovery_keyframe_pts = None;
    let mut recovered_after_keyframe = false;
    let mut recovery_events = 0;
    for (index, range) in access_units.iter().enumerate() {
        let au = &data[range.clone()];
        for action in pipeline.handle(VideoSourceEvent::Frame(VideoFrame {
            session_id: session_id.clone(),
            stream: 2,
            flags: u8::from(is_idr(au)),
            pts_us: index as u64 * 33_333,
            received_at: std::time::Instant::now(),
            data: Bytes::copy_from_slice(au),
        })) {
            match action {
                DecodeAction::RequestKeyframe { session_id, stream } => {
                    requests.push((session_id, stream));
                    recovery_keyframe_pts = access_units
                        .iter()
                        .enumerate()
                        .skip(index + 1)
                        .find(|(_, next)| is_idr(&data[(*next).clone()]))
                        .map(|(next_index, _)| next_index as u64 * 33_333);
                }
                DecodeAction::Decoded { frame, .. }
                    if frame.keyframe
                        && recovery_keyframe_pts.is_some_and(|pts| frame.pts_us >= pts) =>
                {
                    recovered_after_keyframe = true;
                }
                DecodeAction::Recovered => recovery_events += 1,
                _ => {}
            }
        }
    }
    assert_eq!(requests, vec![(session_id, 2)]);
    assert!(recovery_keyframe_pts.is_some() && recovered_after_keyframe);
    assert_eq!(
        recovery_events, 1,
        "recovery emits once for the fault burst"
    );
}

#[tokio::test]
async fn mock_sender_stream_config_and_video_decode_end_to_end() {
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
    let sender = tokio::spawn(mock_sender::session::run(MockConfig {
        hosts: vec!["127.0.0.1".to_owned()],
        port,
        token: Some(token),
        device_id: "decode-mock-device".to_owned(),
        device_name: "Decoder mock".to_owned(),
        device_key: None,
        state_file: None,
        file: Some(fixture_path("hd30.h264")),
        loop_video: true,
        fps: 30,
        audio: false,
        tone: 440.0,
        seconds: None,
        rotation_hint: 0,
        size: (1920, 1080),
        faults: Faults::default(),
    }));

    let mut stage = "waiting for STREAM_CONFIG".to_owned();
    let result = tokio::time::timeout(Duration::from_secs(5), async {
        let mut pipeline = VideoDecoderSession::new(false);
        let first = loop {
            let event = source.recv_event().await;
            if matches!(event, VideoSourceEvent::Presentation { .. }) {
                pipeline.handle(event);
            } else {
                break event;
            }
        };
        let session_id = match &first {
            VideoSourceEvent::StreamConfig { session_id, .. } => session_id.clone(),
            _ => {
                return Err("VIDEO arrived before STREAM_CONFIG".to_owned());
            }
        };
        stage = "configuring decoder from STREAM_CONFIG".to_owned();
        let configured = pipeline.handle(first);
        if !configured
            .iter()
            .any(|action| matches!(action, DecodeAction::Configured { .. }))
        {
            return Err("STREAM_CONFIG did not configure decoder".to_owned());
        }
        for index in 0..30 {
            stage = format!("waiting for video AU {}", index + 1);
            let event = source.recv_event().await;
            if let VideoSourceEvent::Frame(frame) = &event
                && frame.session_id != session_id
            {
                return Err("frame session differs from config session".to_owned());
            }
            for action in pipeline.handle(event) {
                match action {
                    DecodeAction::Decoded { frame, .. } => {
                        return Ok((frame.width, frame.height, frame.data.len()));
                    }
                    DecodeAction::Error { message, .. } => return Err(message),
                    DecodeAction::RequestKeyframe { session_id, stream } => server
                        .request_keyframe(&session_id, stream)
                        .map_err(|error| error.to_string())?,
                    _ => {}
                }
            }
            for request in source.take_keyframe_requests() {
                server
                    .request_keyframe(&request.session_id, request.stream)
                    .map_err(|error| error.to_string())?;
            }
            stage = format!("decoding video AU {}", index + 1);
        }
        Err("no decoded output within 30 video events".to_owned())
    })
    .await;

    sender.abort();
    let _ = sender.await;
    server.shutdown().await;

    let (width, height, length) = match result {
        Ok(result) => result.expect("STREAM_CONFIG and VIDEO are decoded"),
        Err(_) => panic!("mock sender timed out while {stage}"),
    };
    assert_eq!((width, height), (1920, 1080));
    assert_eq!(length, 1920 * 1080 * 3 / 2);
}

fn stream_config() -> StreamConfig {
    StreamConfig {
        stream: 1,
        width: 1920,
        height: 1080,
        fps: 30,
        rotation_hint: 90,
        facing: "back".to_owned(),
        profile: None,
    }
}

fn fixture() -> Vec<u8> {
    fixture_named("hd30.h264")
}

fn fixture_named(name: &str) -> Vec<u8> {
    std::fs::read(fixture_path(name)).expect("video fixture")
}

fn fixture_path(name: &str) -> std::path::PathBuf {
    std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures")
        .join(name)
}
