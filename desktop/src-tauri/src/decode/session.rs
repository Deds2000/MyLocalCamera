use std::collections::HashMap;
use std::time::Duration;

use lc_protocol::{
    flags,
    json::{Presentation, StreamConfig},
};
use lc_server::frames::{VideoFrame, VideoFrameSource, VideoSourceEvent};
use tauri::{AppHandle, Emitter, Manager, Runtime};

use super::decoder::DecodeTiming;
use super::{DecodeEvent, DecodedFrame, H264Decoder};
use crate::preview::{PreviewFrame, PreviewState};
use crate::server::{AppState, lock_server};

#[derive(Debug)]
pub(crate) enum DecodeAction {
    Configured {
        session_id: String,
        config: StreamConfig,
    },
    Decoded {
        session_id: String,
        stream: u8,
        rotation_hint: u16,
        user_rotation: u16,
        mirror: bool,
        frame: DecodedFrame,
        timing: Option<DecodeTiming>,
    },
    RequestKeyframe {
        session_id: String,
        stream: u8,
    },
    SoftwareFallback {
        session_id: String,
        stream: u8,
    },
    Recovered,
    Error {
        session_id: String,
        stream: u8,
        message: String,
    },
}

pub(crate) struct VideoDecoderSession {
    prefer_hw: bool,
    session_id: Option<String>,
    decoders: HashMap<u8, ConfiguredDecoder>,
    presentation: Presentation,
}

struct ConfiguredDecoder {
    decoder: H264Decoder,
    rotation_hint: u16,
    front: bool,
}

impl VideoDecoderSession {
    pub(crate) fn new(prefer_hw: bool) -> Self {
        Self {
            prefer_hw,
            session_id: None,
            decoders: HashMap::new(),
            presentation: Presentation::default(),
        }
    }

    pub(crate) fn handle(&mut self, event: VideoSourceEvent) -> Vec<DecodeAction> {
        match event {
            VideoSourceEvent::StreamConfig { session_id, config } => {
                self.configure(session_id, config)
            }
            VideoSourceEvent::Presentation {
                session_id,
                presentation,
            } => {
                self.select_session(&session_id);
                if [presentation.rotation.front, presentation.rotation.back]
                    .iter()
                    .all(|angle| matches!(angle, 0 | 90 | 180 | 270))
                {
                    self.presentation = presentation;
                }
                Vec::new()
            }
            VideoSourceEvent::Frame(frame) => self.decode(frame),
        }
    }

    fn select_session(&mut self, session_id: &str) {
        if self.session_id.as_deref() != Some(session_id) {
            self.decoders.clear();
            self.presentation = Presentation::default();
            self.session_id = Some(session_id.to_owned());
        }
    }

    fn configure(&mut self, session_id: String, config: StreamConfig) -> Vec<DecodeAction> {
        self.select_session(&session_id);
        let stream = config.stream;
        let mut decoder = match H264Decoder::new(self.prefer_hw) {
            Ok(decoder) => decoder,
            Err(error) => {
                return vec![DecodeAction::Error {
                    session_id,
                    stream,
                    message: error.to_string(),
                }];
            }
        };
        if let Err(error) = decoder.configure(config.width, config.height, config.fps) {
            let mut actions = Self::decoder_events(&session_id, stream, decoder.take_events());
            actions.push(DecodeAction::Error {
                session_id: session_id.clone(),
                stream,
                message: error.to_string(),
            });
            actions.push(DecodeAction::RequestKeyframe { session_id, stream });
            return actions;
        }
        let mut actions = Self::decoder_events(&session_id, stream, decoder.take_events());
        self.decoders.insert(
            stream,
            ConfiguredDecoder {
                decoder,
                rotation_hint: config.rotation_hint,
                front: config.facing == "front",
            },
        );
        actions.push(DecodeAction::Configured { session_id, config });
        actions
    }

    fn decode(&mut self, frame: VideoFrame) -> Vec<DecodeAction> {
        if self.session_id.as_deref() != Some(frame.session_id.as_str()) {
            return Vec::new();
        }
        #[cfg(feature = "test-hooks")]
        if frame.flags & flags::KEYFRAME == 0 && test_hooks::should_drop_once() {
            tracing::warn!("test hook: dropping one non-key frame");
            return vec![DecodeAction::RequestKeyframe {
                session_id: frame.session_id,
                stream: frame.stream,
            }];
        }
        let (result, events, rotation_hint, front) = {
            let Some(configured) = self.decoders.get_mut(&frame.stream) else {
                return vec![DecodeAction::RequestKeyframe {
                    session_id: frame.session_id,
                    stream: frame.stream,
                }];
            };
            let result = configured.decoder.send_timed(
                &frame.data,
                frame.flags & flags::KEYFRAME != 0,
                frame.pts_us,
                frame.received_at,
            );
            (
                result,
                configured.decoder.take_events(),
                configured.rotation_hint,
                configured.front,
            )
        };
        let mut actions = Self::decoder_events(&frame.session_id, frame.stream, events);
        match result {
            Ok((Some(decoded), timing)) => actions.push(DecodeAction::Decoded {
                session_id: frame.session_id,
                stream: frame.stream,
                rotation_hint,
                user_rotation: if front {
                    self.presentation.rotation.front
                } else {
                    self.presentation.rotation.back
                },
                mirror: if front {
                    self.presentation.mirror.front
                } else {
                    self.presentation.mirror.back
                },
                frame: decoded,
                timing,
            }),
            Ok((None, _)) => {}
            Err(error) => actions.push(DecodeAction::Error {
                session_id: frame.session_id,
                stream: frame.stream,
                message: error.to_string(),
            }),
        }
        actions
    }

    fn decoder_events(session_id: &str, stream: u8, events: Vec<DecodeEvent>) -> Vec<DecodeAction> {
        events
            .into_iter()
            .map(|event| match event {
                DecodeEvent::RequestKeyframe => DecodeAction::RequestKeyframe {
                    session_id: session_id.to_owned(),
                    stream,
                },
                DecodeEvent::SoftwareFallback => DecodeAction::SoftwareFallback {
                    session_id: session_id.to_owned(),
                    stream,
                },
                DecodeEvent::Recovered => DecodeAction::Recovered,
            })
            .collect()
    }
}

pub(crate) fn spawn<R: Runtime>(app: AppHandle<R>, mut source: VideoFrameSource) {
    tauri::async_runtime::spawn_blocking(move || {
        let mut pipeline = VideoDecoderSession::new(true);
        loop {
            if app
                .state::<AppState>()
                .shutting_down
                .load(std::sync::atomic::Ordering::Acquire)
            {
                break;
            }
            let event = match tauri::async_runtime::block_on(tokio::time::timeout(
                Duration::from_millis(100),
                source.recv_event(),
            )) {
                Ok(event) => event,
                Err(_) => continue,
            };
            for request in source.take_keyframe_requests() {
                send_keyframe_request(&app, &request.session_id, request.stream);
            }
            for action in pipeline.handle(event) {
                dispatch_action(&app, action);
            }
        }
    });
}

fn dispatch_action<R: Runtime>(app: &AppHandle<R>, action: DecodeAction) {
    match action {
        DecodeAction::Configured { session_id, config } => tracing::debug!(
            %session_id,
            stream = config.stream,
            width = config.width,
            height = config.height,
            fps = config.fps,
            rotation_hint = config.rotation_hint,
            "decoder configured from STREAM_CONFIG"
        ),
        DecodeAction::Decoded {
            session_id,
            stream,
            rotation_hint,
            user_rotation,
            mirror,
            frame,
            timing,
        } => {
            tracing::debug!(
                %session_id,
                stream,
                pts_us = frame.pts_us,
                width = frame.width,
                height = frame.height,
                rotation_hint,
                "decoded video frame"
            );
            app.state::<PreviewState>().publish_timed(
                PreviewFrame {
                    session_id,
                    stream,
                    rotation_hint,
                    user_rotation,
                    mirror,
                    frame,
                },
                timing.map(|timing| (timing.received, timing.decoded)),
            );
        }
        DecodeAction::RequestKeyframe { session_id, stream } => {
            send_keyframe_request(app, &session_id, stream);
        }
        DecodeAction::SoftwareFallback { session_id, stream } => {
            tracing::warn!(%session_id, stream, "hardware decoder unavailable; using software");
        }
        DecodeAction::Recovered => {
            let _ = app.emit("session://decode-recovered", ());
        }
        DecodeAction::Error {
            session_id,
            stream,
            message,
        } => tracing::warn!(%session_id, stream, error = %message, "video decode failed"),
    }
}

fn send_keyframe_request<R: Runtime>(app: &AppHandle<R>, session_id: &str, stream: u8) {
    // F6-T08: ponto único por onde passam todos os pedidos do PC (erros do
    // decoder e `take_keyframe_requests`) — no máximo um por segundo por stream.
    if !super::keyframe_limiter::LIMITER.try_acquire(stream, std::time::Instant::now()) {
        tracing::debug!(%session_id, stream, "keyframe request suppressed by rate limit");
        return;
    }
    let state = app.state::<AppState>();
    let result = {
        let server = lock_server(&state);
        server
            .as_ref()
            .map(|server| server.request_keyframe(session_id, stream))
    };
    match result {
        Some(Ok(())) => tracing::debug!(%session_id, stream, "requested video keyframe"),
        Some(Err(error)) => {
            tracing::warn!(%session_id, stream, error = %error, "keyframe request failed")
        }
        None => tracing::debug!(%session_id, stream, "keyframe request skipped; server stopped"),
    }
}

#[cfg(test)]
#[path = "session_tests.rs"]
mod tests;

#[cfg(test)]
#[path = "session_fault_tests.rs"]
mod fault_tests;

#[cfg(feature = "test-hooks")]
mod test_hooks {
    use std::sync::atomic::{AtomicU64, Ordering};

    static FRAMES: AtomicU64 = AtomicU64::new(0);

    /// `true` uma única vez, por volta do 300º quadro (~10 s a 30 fps), se a variável estiver definida.
    pub(super) fn should_drop_once() -> bool {
        std::env::var_os("LOCALCAMERA_TEST_DROP_FRAME_ONCE").is_some()
            && FRAMES.fetch_add(1, Ordering::Relaxed) == 300
    }
}
