use std::sync::atomic::{AtomicU64, Ordering};

use serde::Serialize;
use tracing::{Event, Level, Subscriber};
use tracing_subscriber::{
    layer::{Context, Layer},
    prelude::*,
    registry::Registry,
};

static ERROR_COUNT: AtomicU64 = AtomicU64::new(0);
static INSTALLED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum InstrumentationStatus {
    Active,
    Inactive,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ErrorInstrumentation {
    pub status: InstrumentationStatus,
    pub error_events: Option<u64>,
}

#[derive(Clone)]
struct ErrorCounter {
    target: CounterTarget,
}

#[derive(Clone)]
enum CounterTarget {
    Process,
    #[cfg(test)]
    Local(std::sync::Arc<AtomicU64>),
}

impl<S: Subscriber> Layer<S> for ErrorCounter {
    fn on_event(&self, event: &Event<'_>, _ctx: Context<'_, S>) {
        if *event.metadata().level() == Level::ERROR {
            match &self.target {
                CounterTarget::Process => {
                    ERROR_COUNT.fetch_add(1, Ordering::Relaxed);
                }
                #[cfg(test)]
                CounterTarget::Local(count) => {
                    count.fetch_add(1, Ordering::Relaxed);
                }
            }
        }
    }
}

pub(crate) fn install() -> bool {
    let layer = ErrorCounter {
        target: CounterTarget::Process,
    };
    if tracing::subscriber::set_global_default(Registry::default().with(layer)).is_err() {
        return false;
    }

    // Bridge legacy `log` records (including Tauri/Wry/plugins) into tracing.
    // Do not report active unless both halves of the instrumentation succeeded.
    if tracing_log::LogTracer::init().is_err() {
        return false;
    }
    INSTALLED.store(true, Ordering::Release);
    true
}

pub(crate) fn snapshot() -> ErrorInstrumentation {
    let active = INSTALLED.load(Ordering::Acquire);
    ErrorInstrumentation {
        status: if active {
            InstrumentationStatus::Active
        } else {
            InstrumentationStatus::Inactive
        },
        error_events: active.then(|| ERROR_COUNT.load(Ordering::Relaxed)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_layer_counts_only_error_metadata_without_global_subscriber() {
        let count = std::sync::Arc::new(AtomicU64::new(0));
        let subscriber = Registry::default().with(ErrorCounter {
            target: CounterTarget::Local(count.clone()),
        });
        tracing::subscriber::with_default(subscriber, || {
            tracing::error!(secret = "must not be retained", "private message");
            tracing::warn!(secret = "also ignored", "not counted");
        });
        assert_eq!(count.load(Ordering::Relaxed), 1);
    }
}
