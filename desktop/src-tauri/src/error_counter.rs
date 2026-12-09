use std::sync::OnceLock;
use std::sync::atomic::{AtomicU64, Ordering};

use serde::Serialize;
use tracing::{Event, Level, Subscriber};
use tracing_subscriber::{
    filter::LevelFilter,
    layer::{Context, Layer},
    prelude::*,
    registry::Registry,
};

static ERROR_COUNT: AtomicU64 = AtomicU64::new(0);
static INSTALLED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
type FilterHandle = tracing_subscriber::reload::Handle<LevelFilter, Registry>;
static FILTER_HANDLE: OnceLock<FilterHandle> = OnceLock::new();

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum LogLevel {
    Error,
    Warn,
    Info,
    Debug,
}

impl LogLevel {
    fn parse(value: &str) -> Option<Self> {
        match value {
            "error" => Some(Self::Error),
            "warn" => Some(Self::Warn),
            "info" => Some(Self::Info),
            "debug" => Some(Self::Debug),
            _ => None,
        }
    }

    fn filter(self) -> LevelFilter {
        match self {
            Self::Error => LevelFilter::ERROR,
            Self::Warn => LevelFilter::WARN,
            Self::Info => LevelFilter::INFO,
            Self::Debug => LevelFilter::DEBUG,
        }
    }

    fn from_filter(filter: LevelFilter) -> Option<Self> {
        match filter {
            LevelFilter::ERROR => Some(Self::Error),
            LevelFilter::WARN => Some(Self::Warn),
            LevelFilter::INFO => Some(Self::Info),
            LevelFilter::DEBUG => Some(Self::Debug),
            _ => None,
        }
    }

    fn as_str(self) -> &'static str {
        match self {
            Self::Error => "error",
            Self::Warn => "warn",
            Self::Info => "info",
            Self::Debug => "debug",
        }
    }
}

pub(crate) fn set_log_level(value: &str) -> Result<(), ()> {
    let level = LogLevel::parse(value).ok_or(())?;
    FILTER_HANDLE
        .get()
        .ok_or(())?
        .reload(level.filter())
        .map_err(|_| ())
}

pub(crate) fn get_log_level() -> Result<String, ()> {
    FILTER_HANDLE
        .get()
        .ok_or(())?
        .with_current(|filter| LogLevel::from_filter(*filter).map(LogLevel::as_str))
        .map_err(|_| ())?
        .ok_or(())
        .map(str::to_owned)
}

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
    let (filter, handle) = tracing_subscriber::reload::Layer::new(LevelFilter::INFO);
    if tracing::subscriber::set_global_default(Registry::default().with(layer.with_filter(filter)))
        .is_err()
    {
        return false;
    }
    let _ = FILTER_HANDLE.set(handle);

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

    #[test]
    fn log_level_allowlist_and_filter_transitions() {
        let (filter, handle) =
            tracing_subscriber::reload::Layer::<LevelFilter, Registry>::new(LevelFilter::OFF);
        let _subscriber = Registry::default().with(filter);
        for (value, expected) in [
            ("error", LevelFilter::ERROR),
            ("warn", LevelFilter::WARN),
            ("info", LevelFilter::INFO),
            ("debug", LevelFilter::DEBUG),
        ] {
            let level = LogLevel::parse(value).expect("allowlisted level");
            assert_eq!(level.filter(), expected);
            handle.reload(level.filter()).expect("reload filter");
            assert_eq!(
                handle
                    .with_current(|filter| LogLevel::from_filter(*filter).map(LogLevel::as_str))
                    .expect("read current filter"),
                Some(value)
            );
        }
        assert_eq!(LogLevel::parse("trace"), None);
        assert_eq!(LogLevel::parse(" INFO"), None);
    }
}
