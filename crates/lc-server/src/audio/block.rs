//! Bloco de áudio entregue ao desktop (F8-T04).

use tokio::sync::mpsc;

/// Capacidade do canal de blocos de áudio: 50 blocos de 10 ms = 500 ms.
pub const AUDIO_CHANNEL_CAPACITY: usize = 50;

/// Um bloco `AUDIO` recebido, com o PCM intacto (o servidor não o
/// processa nem o loga).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioBlock {
    /// Sessão dona do bloco.
    pub session_id: String,
    /// `ptsUs` do cabeçalho do quadro.
    pub pts_us: u64,
    /// Bytes do payload (PCM s16le).
    pub data: Vec<u8>,
}

/// Receptor dos blocos de áudio (um consumidor por servidor).
pub type AudioBlockReceiver = mpsc::Receiver<AudioBlock>;

/// Cria o canal limitado.
pub(crate) fn channel() -> (mpsc::Sender<AudioBlock>, AudioBlockReceiver) {
    mpsc::channel(AUDIO_CHANNEL_CAPACITY)
}
