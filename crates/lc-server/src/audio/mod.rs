//! Áudio: tickets de uso único e laço do socket de áudio (F1-T09b).

pub mod block;
pub mod conn;
pub mod tickets;

pub use block::{AudioBlock, AudioBlockReceiver, AUDIO_CHANNEL_CAPACITY};
pub use tickets::*;
