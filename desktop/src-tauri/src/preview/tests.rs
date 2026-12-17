use super::*;
use std::sync::mpsc;

fn test_frame(pts_us: u64) -> PreviewFrame {
    let y_bytes = crate::compose::OUTPUT_WIDTH * crate::compose::OUTPUT_HEIGHT;
    let mut data = vec![16; crate::compose::OUTPUT_BYTES];
    data[y_bytes..].fill(128);
    PreviewFrame {
        session_id: "preview-test".to_owned(),
        stream: 0,
        rotation_hint: 0,
        user_rotation: 0,
        mirror: false,
        frame: DecodedFrame {
            data,
            width: crate::compose::OUTPUT_WIDTH as u32,
            height: crate::compose::OUTPUT_HEIGHT as u32,
            pts_us,
            keyframe: true,
        },
    }
}

/// Simula a entrega: cada quadro sai em max(chegada, liberação do limitador).
fn simulate(arrivals: &[Instant]) -> Vec<Instant> {
    let mut theoretical = None;
    arrivals
        .iter()
        .map(|&arrival| {
            let sent = arrival + rate_limit_delay(theoretical, arrival).unwrap_or_default();
            theoretical = Some(rate_limit_advance(theoretical, sent));
            sent
        })
        .collect()
}

#[test]
fn rate_limit_never_delays_a_30fps_source_with_jitter() {
    let start = Instant::now() + Duration::from_secs(1);
    let arrivals: Vec<Instant> = (0..300u32)
        .map(|i| {
            let jitter = Duration::from_micros(u64::from(i % 5) * 700);
            start + MIN_FRAME_INTERVAL * i + jitter
        })
        .collect();
    assert_eq!(simulate(&arrivals), arrivals);
}

#[test]
fn rate_limit_caps_a_60fps_source_at_30fps() {
    let start = Instant::now() + Duration::from_secs(1);
    let arrivals: Vec<Instant> = (0..600u32)
        .map(|i| start + Duration::from_micros(16_667) * i)
        .collect();
    let sent = simulate(&arrivals);
    let span = sent[sent.len() - 1].duration_since(sent[0]).as_secs_f64();
    let fps = (sent.len() - 1) as f64 / span;
    assert!(fps <= 30.2, "fps {fps}");
}

#[test]
fn rate_limit_allows_at_most_one_early_frame_after_a_stall() {
    let start = Instant::now() + Duration::from_secs(1);
    let resume = start + Duration::from_secs(1);
    let arrivals = [start, resume, resume, resume];
    let sent = simulate(&arrivals);
    assert_eq!(sent[1], resume);
    assert_eq!(sent[2], resume);
    assert!(sent[3] >= resume + MIN_FRAME_INTERVAL);
}

#[test]
fn pause_epoch_rejects_a_popped_frame_after_fast_resume() {
    let state = PreviewState::new();
    state.control.active.store(true, Ordering::Release);
    state.publish(test_frame(0));
    let in_flight = state.queue.try_pop().expect("frame published");
    let generation = state.control.generation.load(Ordering::Acquire);

    state.pause();
    state.resume();
    assert!(
        !is_current(&state.control, generation, in_flight.pause_epoch),
        "an item already popped by the worker must stay stale after resume"
    );
    state.publish(test_frame(1));
    assert_eq!(state.queue.len(), 1, "resumed publication is accepted");
}

#[test]
fn local_presentation_overrides_phone_values_on_published_frames() {
    let state = PreviewState::new();
    state.control.active.store(true, Ordering::Release);

    assert!(state.set_presentation(true, 90));
    let mut frame = test_frame(1);
    frame.user_rotation = 180;
    frame.mirror = false;
    state.publish(frame);

    let queued = state.queue.try_pop().expect("frame published");
    // F6-T04: o valor local é *override*, não soma — o override (90) substitui o
    // 180 do quadro em vez de somar (regra anterior: 180 + 90 = 270).
    assert_eq!(queued.frame.user_rotation, 90);
    assert!(queued.frame.mirror);
    assert!(
        !state.set_presentation(false, 45),
        "invalid rotations are rejected"
    );
}

#[test]
fn presentation_change_keeps_an_already_popped_frame_current() {
    let state = PreviewState::new();
    state.control.active.store(true, Ordering::Release);
    state.publish(test_frame(0));
    let in_flight = state.queue.try_pop().expect("frame published");
    let generation = state.control.generation.load(Ordering::Acquire);
    assert!(state.set_presentation(false, 90));
    // F6-T04: a regra mudou — set_presentation não incrementa pause_epoch nem
    // limpa a fila (jogar a fila fora a cada clique atrasa o efeito sem razão).
    // Quadros já extraídos continuam válidos; os seguintes é que saem com o novo.
    assert!(is_current(
        &state.control,
        generation,
        in_flight.pause_epoch
    ));
}

#[test]
fn clear_presentation_restores_frame_values() {
    let state = PreviewState::new();
    state.control.active.store(true, Ordering::Release);

    assert!(state.set_presentation(true, 90));
    state.clear_presentation();

    let mut frame = test_frame(2);
    frame.user_rotation = 180;
    frame.mirror = true;
    state.publish(frame);

    let queued = state.queue.try_pop().expect("frame published");
    // Sem override, o quadro mantém o espelho/rotação que vieram no STATE.
    assert_eq!(queued.frame.user_rotation, 180);
    assert!(queued.frame.mirror);
}

#[test]
fn pump_pause_clears_bounded_queue_and_stop_prevents_later_publication() {
    let state = PreviewState::new();
    let (entered_tx, entered_rx) = mpsc::sync_channel(1);
    let (release_tx, release_rx) = mpsc::sync_channel(1);
    let (gate_status_tx, gate_status_rx) = mpsc::channel();
    let (delivered_tx, delivered_rx) = mpsc::channel();
    let release_rx = std::sync::Mutex::new(release_rx);
    let first_callback = AtomicBool::new(true);
    let channel = Channel::new(move |body| {
        if first_callback.swap(false, Ordering::AcqRel) {
            entered_tx.send(()).ok();
            let released = release_rx
                .lock()
                .unwrap_or_else(|poison| poison.into_inner())
                .recv_timeout(Duration::from_secs(2))
                .is_ok();
            gate_status_tx.send(released).ok();
            if !released {
                return Ok(());
            }
        }
        delivered_tx.send(body).ok();
        Ok(())
    });
    state.start(channel);
    state.publish(test_frame(0));
    entered_rx
        .recv_timeout(Duration::from_secs(2))
        .expect("pump enters real Channel callback");

    for index in 1..=(PREVIEW_QUEUE_CAPACITY + 2) {
        state.publish(test_frame(index as u64));
    }
    assert_eq!(state.queue.len(), PREVIEW_QUEUE_CAPACITY);
    assert!(state.queue.dropped() >= 2);

    state.pause();
    assert!(state.queue.is_empty(), "pause clears queued frames");
    state.publish(test_frame(50));
    assert!(
        state.queue.is_empty(),
        "publishing while paused is rejected"
    );
    release_tx.send(()).expect("release blocked consumer");
    delivered_rx
        .recv_timeout(Duration::from_secs(2))
        .expect("first callback completes");
    assert!(
        gate_status_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("callback reports whether the consumer gate was released"),
        "consumer gate must not time out"
    );
    state.resume();
    state.publish(test_frame(100));
    delivered_rx
        .recv_timeout(Duration::from_secs(2))
        .expect("resumed pump delivers a new frame");

    state.stop();
    let queued = state.queue.len();
    state.publish(test_frame(101));
    assert_eq!(
        state.queue.len(),
        queued,
        "stopped pump rejects later publication"
    );
}

#[test]
fn geometry_reports_last_delivered_frame_and_clears_on_stop() {
    let state = PreviewState::new();
    assert_eq!(state.geometry(), None);
    let (delivered_tx, delivered_rx) = mpsc::channel();
    state.start(Channel::new(move |body| {
        delivered_tx.send(body).ok();
        Ok(())
    }));
    state.set_cover(true);
    let mut frame = test_frame(0);
    frame.rotation_hint = 90;
    frame.user_rotation = 180;
    frame.mirror = true;
    state.publish(frame);
    delivered_rx
        .recv_timeout(Duration::from_secs(2))
        .expect("frame delivered");
    assert_eq!(
        state.geometry(),
        Some(PreviewGeometry {
            frame_width: crate::compose::OUTPUT_WIDTH as u32,
            frame_height: crate::compose::OUTPUT_HEIGHT as u32,
            rotation_total: 270,
            mirror: true,
            cover: true,
        })
    );
    state.stop();
    assert_eq!(state.geometry(), None);
}
