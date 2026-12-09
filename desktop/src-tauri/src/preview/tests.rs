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

#[test]
fn cadence_wait_is_only_the_residual_after_encoding() {
    let sent = Instant::now();
    assert_eq!(
        remaining_frame_delay(sent, sent + Duration::from_millis(10)),
        Some(Duration::from_micros(23_333))
    );
    assert_eq!(remaining_frame_delay(sent, sent + MIN_FRAME_INTERVAL), None);
    assert_eq!(
        remaining_frame_delay(sent, sent + Duration::from_millis(40)),
        None
    );
}

#[test]
fn cadence_slot_does_not_accumulate_wake_overshoot() {
    let start = Instant::now();
    let overshoot = Duration::from_micros(300);
    let mut slot = advance_slot(None, start);
    // 90 entregas, cada uma acordando 0,3 ms depois do horário agendado.
    for _ in 0..90 {
        let sent_at = slot + MIN_FRAME_INTERVAL + overshoot;
        slot = advance_slot(Some(slot), sent_at);
    }
    assert_eq!(slot, start + MIN_FRAME_INTERVAL * 90);
}

#[test]
fn cadence_slot_reanchors_after_a_stall() {
    let start = Instant::now();
    let late = start + Duration::from_secs(1);
    assert_eq!(advance_slot(Some(start), late), late);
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
    assert_eq!(queued.frame.user_rotation, 270);
    assert!(queued.frame.mirror);
    assert!(
        !state.set_presentation(false, 45),
        "invalid rotations are rejected"
    );
}

#[test]
fn presentation_change_invalidates_an_already_popped_frame() {
    let state = PreviewState::new();
    state.control.active.store(true, Ordering::Release);
    state.publish(test_frame(0));
    let in_flight = state.queue.try_pop().expect("frame published");
    let generation = state.control.generation.load(Ordering::Acquire);
    assert!(state.set_presentation(false, 90));
    assert!(!is_current(
        &state.control,
        generation,
        in_flight.pause_epoch
    ));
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
