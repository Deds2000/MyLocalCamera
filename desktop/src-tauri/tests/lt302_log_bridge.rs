use std::sync::atomic::{AtomicU64, Ordering};

use tracing::{Event, Level, Subscriber};
use tracing_subscriber::{
    layer::{Context, Layer},
    prelude::*,
    registry::Registry,
};

struct ErrorCounter(std::sync::Arc<AtomicU64>);

impl<S: Subscriber> Layer<S> for ErrorCounter {
    fn on_event(&self, event: &Event<'_>, _ctx: Context<'_, S>) {
        if *event.metadata().level() == Level::ERROR {
            self.0.fetch_add(1, Ordering::Relaxed);
        }
    }
}

#[test]
fn log_bridge_counts_error_but_not_warning() {
    let count = std::sync::Arc::new(AtomicU64::new(0));
    let subscriber = Registry::default().with(ErrorCounter(count.clone()));
    tracing::subscriber::set_global_default(subscriber).expect("test subscriber installs");
    tracing_log::LogTracer::init().expect("log bridge installs");

    // The marker is deliberately synthetic; it must never be captured or emitted.
    log::error!("lt302 synthetic privacy marker");
    log::warn!("lt302 synthetic warning");

    assert_eq!(count.load(Ordering::Relaxed), 1);
}
