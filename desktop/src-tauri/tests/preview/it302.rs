//! IT-3.02: mock `--rotation-hint 90` + 4:3 (1440x1080) -> composition.md.
//!
//! mock-sender -> lc-server -> software decode -> `compose` (same call and
//! `Fit::Contain` used by the preview processor) -> and the preview JPEG.
//! Expected geometry (composition.md): total rotation 90 makes the source
//! 1080x1440; Contain is height-limited: scaled 810x1080, region
//! x = (1920-810)/2 = 555, y = 0; pillarbox bars x<555 and x>=1365 are
//! Y=0, U=V=128. Mapping: `scaled_x*sw/scaled_w`, `scaled_y*sh/scaled_h`,
//! then rotate-back for 90: `(sx, sy) = (ry, src_h - 1 - rx)`.

use super::pattern::decode_jpeg;
use desktop_lib::compose::{
    self, Fit, OUTPUT_BYTES, OUTPUT_HEIGHT, OUTPUT_WIDTH, Region, total_rotation,
};
use desktop_lib::decode::{DecodeEvent, DecodedFrame, H264Decoder};
use desktop_lib::preview::{
    PREVIEW_FRAME_HEADER_BYTES, PREVIEW_HEIGHT, PREVIEW_WIDTH, PreviewFrame, PreviewState,
};
use lc_protocol::flags;
use lc_server::config::ServerConfig;
use lc_server::events::{Decision, ServerEvent};
use lc_server::frames::{VideoFrame, VideoSourceEvent};
use lc_server::start;
use mock_sender::config::MockConfig;
use mock_sender::faults::Faults;
use std::path::PathBuf;
use std::time::Duration;
use tauri::ipc::{Channel, InvokeResponseBody};
use tokio::sync::mpsc;

const SRC_W: usize = 1440;
const SRC_H: usize = 1080;
const DEVICE: &str = "preview-rotation-test";

fn fixture_path(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures")
        .join(name)
}

fn src_y(frame: &DecodedFrame, x: usize, y: usize) -> u8 {
    frame.data[y * SRC_W + x]
}

fn check_composed(frame: &DecodedFrame, rotation_hint: u16) -> Result<(), String> {
    if (frame.width as usize, frame.height as usize) != (SRC_W, SRC_H) {
        return Err(format!("decoded {}x{}", frame.width, frame.height));
    }
    let rotation = total_rotation(rotation_hint, 0).map_err(|e| e.to_string())?;
    let mut out = vec![0u8; OUTPUT_BYTES];
    let info = compose::compose(
        &frame.data,
        frame.width,
        frame.height,
        rotation,
        false,
        Fit::Contain,
        &mut out,
    )
    .map_err(|e| e.to_string())?;
    let expected = Region {
        x: 555,
        y: 0,
        width: 810,
        height: 1080,
    };
    if info.region != expected || info.rotation_deg != 90 {
        return Err(format!(
            "region/rotation {info:?}, expected {expected:?}/90"
        ));
    }
    if out.len() != OUTPUT_WIDTH * OUTPUT_HEIGHT * 3 / 2 {
        return Err("output is not 1920x1080 NV12".to_owned());
    }
    let uv = OUTPUT_WIDTH * OUTPUT_HEIGHT;
    // Pillarbox bars: Y ~ 0 and U=V ~ 128 (tolerance 2) on every row.
    for y in (0..OUTPUT_HEIGHT).step_by(7) {
        for x in (0..555)
            .step_by(5)
            .chain((1365..OUTPUT_WIDTH).step_by(5))
            .chain([554, 1365, 1366])
        {
            let luma = out[y * OUTPUT_WIDTH + x];
            let (u, v) = (
                out[uv + (y / 2) * OUTPUT_WIDTH + (x / 2) * 2],
                out[uv + (y / 2) * OUTPUT_WIDTH + (x / 2) * 2 + 1],
            );
            let cell_outside = !(554..=1365).contains(&x); // border UV cells straddle the region (composition.md)
            if luma > 2 || (cell_outside && (u.abs_diff(128) > 2 || v.abs_diff(128) > 2)) {
                return Err(format!("bar ({x},{y}) is Y={luma} U={u} V={v}"));
            }
        }
    }
    // Active area: every sample equals the rotated source pixel (hand mapping).
    let (mut min, mut max) = (255u8, 0u8);
    for dy in (0..1080).step_by(13) {
        for dx in (0..810).step_by(11) {
            let (rx, ry) = (dx * 1080 / 810, dy * 1440 / 1080);
            let expected = src_y(frame, ry, SRC_H - 1 - rx);
            let got = out[dy * OUTPUT_WIDTH + 555 + dx];
            if got != expected {
                return Err(format!("active ({dx},{dy}): Y={got}, expected {expected}"));
            }
            min = min.min(got);
            max = max.max(got);
        }
    }
    if max - min < 60 {
        return Err(format!("active area has no content (Y {min}..{max})"));
    }
    Ok(())
}

fn check_preview_jpeg(bytes: &[u8]) -> Result<(), String> {
    if bytes.len() < PREVIEW_FRAME_HEADER_BYTES || &bytes[..4] != b"LCF3" {
        return Err("preview timing header missing".to_owned());
    }
    let (w, h, rgb) = decode_jpeg(&bytes[PREVIEW_FRAME_HEADER_BYTES..])?;
    if (w as usize, h as usize) != (PREVIEW_WIDTH, PREVIEW_HEIGHT) {
        return Err(format!("preview is {w}x{h}"));
    }
    // 960x540 is the 1920x1080 canvas halved: bars x<277 and x>=683 (margin).
    let px = |x: usize, y: usize| &rgb[(y * PREVIEW_WIDTH + x) * 3..][..3];
    for y in (0..PREVIEW_HEIGHT).step_by(9) {
        for x in (0..272).chain(688..PREVIEW_WIDTH).step_by(6) {
            if px(x, y).iter().any(|c| *c > 12) {
                return Err(format!("preview bar ({x},{y}) is {:?}", px(x, y)));
            }
        }
    }
    let lit = (0..PREVIEW_HEIGHT)
        .step_by(9)
        .flat_map(|y| (290..670).step_by(6).map(move |x| (x, y)))
        .filter(|(x, y)| px(*x, *y).iter().any(|c| *c > 40))
        .count();
    if lit < 20 {
        return Err(format!(
            "preview active area looks black ({lit} lit samples)"
        ));
    }
    Ok(())
}

#[tokio::test]
async fn it302_rotation_90_with_4_3_stream_matches_composition_md() {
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

    let (tx, mut rx) = mpsc::channel::<Vec<u8>>(8);
    let state = PreviewState::new();
    state.start(Channel::new(move |body| {
        if let InvokeResponseBody::Raw(bytes) = body {
            let _ = tx.try_send(bytes);
        }
        Ok(())
    }));

    let sender = tokio::spawn(mock_sender::session::run(MockConfig {
        hosts: vec!["127.0.0.1".to_owned()],
        port,
        token: Some(token),
        device_id: DEVICE.to_owned(),
        device_name: "Preview rotation test".to_owned(),
        device_key: None,
        state_file: None,
        file: Some(fixture_path("pattern43.h264")),
        loop_video: true,
        fps: 4,
        audio: false,
        tone: 440.0,
        seconds: None,
        rotation_hint: 90,
        size: (SRC_W as u32, SRC_H as u32),
        faults: Faults::default(),
    }));

    let mut decoder = None;
    let mut config_seen = None;
    let mut composed_ok = false;
    let mut preview_ok = false;
    let timed = tokio::time::timeout(Duration::from_secs(20), async {
        while !(composed_ok && preview_ok) {
            let mut approve = None;
            let mut keyframe = None;
            tokio::select! {
                event = server.events().recv() => match event {
                    Some(ServerEvent::ApprovalRequested(r)) if r.device_id == DEVICE => {
                        approve = Some(r.request_id);
                    }
                    Some(_) => {}
                    None => return Err("server event stream closed".to_owned()),
                },
                event = source.recv_event(), if !composed_ok => match event {
                    VideoSourceEvent::Presentation { .. } => {}
                    VideoSourceEvent::StreamConfig { config, .. } => {
                        if (config.width, config.height, config.rotation_hint) != (1440, 1080, 90) {
                            return Err(format!("STREAM_CONFIG {config:?}"));
                        }
                        let mut d = H264Decoder::new(false).map_err(|e| e.to_string())?;
                        d.configure(config.width, config.height, config.fps)
                            .map_err(|e| e.to_string())?;
                        config_seen = Some(config.rotation_hint);
                        decoder = Some(d);
                    }
                    VideoSourceEvent::Frame(VideoFrame { session_id, stream, flags: f, pts_us, data, .. }) => {
                        let d = decoder.as_mut().ok_or("AU before STREAM_CONFIG")?;
                        let decoded = d
                            .send(&data, f & flags::KEYFRAME != 0, pts_us)
                            .map_err(|e| e.to_string())?;
                        for e in d.take_events() {
                            if matches!(e, DecodeEvent::RequestKeyframe) {
                                keyframe = Some((session_id.clone(), stream));
                            }
                        }
                        if let Some(frame) = decoded {
                            check_composed(&frame, config_seen.unwrap_or(0))?;
                            composed_ok = true;
                            state.publish(PreviewFrame {
                                session_id,
                                stream,
                                rotation_hint: config_seen.unwrap_or(0),
                                user_rotation: 0,
                                mirror: false,
                                frame,
                            });
                        }
                    }
                },
                jpeg = rx.recv(), if composed_ok => {
                    let bytes = jpeg.ok_or("preview channel closed")?;
                    check_preview_jpeg(&bytes)?;
                    preview_ok = true;
                }
            }
            if let Some(id) = approve
                && !server.decide(id, Decision::ApproveOnce)
            {
                return Err("approval no longer pending".to_owned());
            }
            if let Some((session, stream)) = keyframe {
                server
                    .request_keyframe(&session, stream)
                    .map_err(|e| e.to_string())?;
            }
        }
        Ok::<(), String>(())
    })
    .await;

    state.stop();
    sender.abort();
    let sender_result = sender.await;
    server.shutdown().await;
    match timed {
        Ok(Ok(())) => {}
        Ok(Err(error)) => panic!("IT-3.02 failed: {error}; sender={sender_result:?}"),
        Err(error) => panic!("IT-3.02 20 s timeout: {error}; sender={sender_result:?}"),
    }
}
