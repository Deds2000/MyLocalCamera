use crate::metrics::{FrameTimes, LatencyTracker};

#[derive(Default)]
pub(super) struct PreviewLatency {
    generation: u64,
    session: Option<String>,
    drop_baseline: u64,
    tracker: LatencyTracker,
}

impl PreviewLatency {
    pub(super) fn reset(&mut self, generation: u64, drops: u64) {
        self.generation = generation;
        self.session = None;
        self.drop_baseline = drops;
        self.tracker.clear();
    }

    pub(super) fn record(&mut self, generation: u64, session: &str, drops: u64, times: FrameTimes) {
        if generation != self.generation {
            return;
        }
        if self.session.as_deref() != Some(session) {
            if self.session.is_some() {
                self.tracker.clear();
                self.drop_baseline = drops;
            }
            self.session = Some(session.to_owned());
        }
        // A delayed or unattributed frame cannot contribute a duration.
        let _ = self.tracker.push(times);
    }

    pub(super) fn snapshot(&self, drops: u64) -> (LatencyTracker, u64) {
        (
            self.tracker.clone(),
            drops.saturating_sub(self.drop_baseline),
        )
    }
}
