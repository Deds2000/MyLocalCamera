//! Servidor de rede do LocalCamera (desktop): listener TCP com fallback de
//! porta, limite de conexões não autenticadas, handshake (`HELLO` →
//! `WELCOME`) e laço de sessão por conexão.
//! Sem dependência de Tauri; será usado por `desktop/src-tauri`.

pub mod audio;
pub mod config;
pub mod conn;
pub mod events;
pub mod frames;
pub mod handshake;
pub mod keepalive;
pub mod redact;
pub mod sessions;
pub mod state;
pub mod stats;
pub mod trust;
pub mod version;

use std::io;
use std::sync::atomic::AtomicU64;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::net::TcpListener;
use tokio::sync::{mpsc, watch, Semaphore};
use tokio::task::JoinHandle;

use crate::audio::TicketStore;
use crate::config::ServerConfig;
use crate::events::{Decision, EventSink, ServerEvent};
use crate::frames::{VideoFrameQueue, VideoFrameSource};
use crate::handshake::ServerCtx;
use crate::sessions::{SessionCommandError, SessionRegistry};
use crate::trust::ratelimit::{AuthLimiter, ConnRateLimiter, Limiters};
use crate::trust::{ApprovalManager, TrustError, TrustStore, UsbWindow};

/// Capacidade da fila de eventos.
const EVENTS_CAPACITY: usize = 64;

/// Erros de inicialização do servidor.
#[derive(Debug, thiserror::Error)]
pub enum ServerError {
    /// Falha ao ligar o listener (mesmo após o fallback de porta).
    #[error("falha ao ligar o listener: {0}")]
    Bind(#[from] io::Error),
    /// Falha ao abrir a loja de confiança (`trust.json`).
    #[error("loja de confiança: {0}")]
    Trust(#[from] TrustError),
}

/// Alça do servidor em execução.
pub struct ServerHandle {
    shutdown_tx: watch::Sender<bool>,
    accept: Option<JoinHandle<()>>,
    conns: Arc<Mutex<Vec<JoinHandle<()>>>>,
    events_tx: EventSink,
    events_rx: mpsc::Receiver<ServerEvent>,
    port: u16,
    ctx: Arc<ServerCtx>,
    video_frames: Arc<VideoFrameQueue>,
    audio_rx: Option<audio::AudioBlockReceiver>,
}

impl ServerHandle {
    /// Porta TCP efetiva (pode diferir da pedida quando houve fallback).
    #[must_use]
    pub fn local_port(&self) -> u16 {
        self.port
    }

    /// Total de quadros de vídeo descartados pela fila limitada desde o
    /// início do servidor. Não inclui quadros consumidos normalmente.
    #[must_use]
    pub fn dropped_video_frames(&self) -> u64 {
        self.video_frames.dropped_frames()
    }

    /// Loja de confiança (token de pareamento e dispositivos confiáveis) —
    /// usada pela UI no fluxo de aprovação (F1-T06) e em testes.
    #[must_use]
    pub fn trust(&self) -> Arc<Mutex<TrustStore>> {
        self.ctx.trust.clone()
    }

    /// Registro da sessão ativa (F1-T09b/F1-T10): contadores
    /// (`SessionRegistry::counters`) e canal de áudio. Usado pela UI e
    /// pelos testes.
    #[must_use]
    pub fn sessions(&self) -> Arc<SessionRegistry> {
        self.ctx.sessions.clone()
    }

    /// Fonte limitada de quadros recebidos. Deve haver um consumidor por
    /// servidor; cada quadro inclui o ID da sessão, PTS e flags.
    #[must_use]
    pub fn video_frames(&self) -> VideoFrameSource {
        self.video_frames.source()
    }

    /// Receptor limitado dos blocos de áudio (`{sessionId, ptsUs, pcm}`).
    /// Há um só consumidor: a 1ª chamada devolve `Some`, as seguintes
    /// `None`. Canal cheio → o bloco novo é descartado e contado em
    /// `audio_dropped`; o socket nunca espera o consumidor.
    pub fn take_audio_blocks(&mut self) -> Option<audio::AudioBlockReceiver> {
        self.audio_rx.take()
    }

    /// Envia `REQUEST_KEYFRAME` à sessão ativa.
    pub fn request_keyframe(
        &self,
        session_id: &str,
        stream: u8,
    ) -> Result<(), SessionCommandError> {
        self.ctx.sessions.request_keyframe(session_id, stream)
    }

    /// Envia um `SET` à sessão ativa.
    pub fn send_set(
        &self,
        session_id: &str,
        payload: lc_protocol::json::SetPayload,
    ) -> Result<(), SessionCommandError> {
        self.ctx.sessions.send_set(session_id, payload)
    }

    /// Decide um pedido de aprovação pendente (`ApprovalRequested`).
    ///
    /// Devolve `false` se o `request_id` é desconhecido ou já foi
    /// resolvido (decisão ignorada; o estado não muda).
    pub fn decide(&self, request_id: u64, decision: Decision) -> bool {
        self.ctx.approvals.decide(request_id, decision)
    }

    /// Abre a janela de aprovação USB por 15 s (F1-T07): o primeiro
    /// `HELLO` válido de `127.0.0.1`/`::1` é aprovado sem diálogo
    /// (`ApproveAlways`; o celular recebe `deviceKey`). O token de
    /// pareamento continua obrigatório; peers remotos não consomem a
    /// janela. Emite [`ServerEvent::UsbWindowOpened`] (e
    /// [`ServerEvent::UsbWindowClosed`] no fim da janela).
    pub async fn open_usb_window(&mut self) {
        let now = handshake::now_secs();
        self.ctx
            .usb_window
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .open(now);
        let _ = self.events_tx.send(ServerEvent::UsbWindowOpened).await;
    }

    /// Recebedor dos eventos do servidor, na ordem de emissão.
    pub fn events(&mut self) -> &mut mpsc::Receiver<ServerEvent> {
        &mut self.events_rx
    }

    /// Número de conexões TCP ainda em andamento (handshake, sessão ou áudio).
    /// Tasks concluídas são removidas pelo recolhedor periódico, que também
    /// observa eventuais panics.
    #[must_use]
    pub fn active_connections(&self) -> usize {
        let guard = self.conns.lock().unwrap_or_else(|p| p.into_inner());
        guard.iter().filter(|handle| !handle.is_finished()).count()
    }

    /// Sinaliza o shutdown, para de aceitar e espera todas as conexões
    /// fecharem (cada uma com motivo [`crate::events::CloseReason::Shutdown`]).
    /// Repetir a chamada é inócuo.
    pub async fn shutdown(&mut self) {
        let _ = self.shutdown_tx.send(true);
        if let Some(handle) = self.accept.take() {
            if let Err(e) = handle.await {
                tracing::error!(error = %e, "task do accept loop panicou");
            }
        }
        // solta o lock antes de awaitar as tasks
        let conns = {
            let mut guard = self.conns.lock().unwrap_or_else(|p| p.into_inner());
            std::mem::take(&mut *guard)
        };
        for conn in conns {
            if let Err(e) = conn.await {
                tracing::error!(error = %e, "task de conexão panicou");
            }
        }
    }
}

/// Inicia o servidor conforme a configuração.
///
/// Liga em `(bind_ip, port)`; se a porta estiver ocupada e `port != 0`,
/// escolhe uma porta livre (`0`), emite [`ServerEvent::PortChanged`] e
/// emite [`ServerEvent::Listening`] com a porta efetiva.
pub async fn start(cfg: ServerConfig) -> Result<ServerHandle, ServerError> {
    let (events_tx, events_rx) = mpsc::channel(EVENTS_CAPACITY);
    let video_frames = VideoFrameQueue::new();
    let (audio_tx, audio_rx) = audio::block::channel();
    let listener = bind_listener(&cfg, &events_tx).await?;
    let port = listener.local_addr()?.port();
    let _ = events_tx.send(ServerEvent::Listening { port }).await;

    let trust = Arc::new(Mutex::new(TrustStore::open(&cfg.data_dir)?));
    let pc_id = trust
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pc_id()
        .to_owned();
    let limiters = Arc::new(Limiters {
        auth: Mutex::new(AuthLimiter::new(
            cfg.auth_fail_max,
            cfg.auth_fail_window,
            cfg.auth_block,
        )),
        conn_rate: Mutex::new(ConnRateLimiter::new(
            cfg.conn_rate_max,
            cfg.conn_rate_window,
        )),
    });
    let ctx = Arc::new(ServerCtx {
        trust,
        tickets: Arc::new(Mutex::new(TicketStore::new())),
        sessions: Arc::new(SessionRegistry::new()),
        video_frames: video_frames.clone(),
        audio_tx,
        approvals: Arc::new(ApprovalManager::new()),
        usb_window: Arc::new(Mutex::new(UsbWindow::new())),
        limiters,
        approval_timeout: cfg.approval_timeout,
        auto_approve: cfg.auto_approve,
        pc_id,
        pc_name: cfg.pc_name.clone(),
        app_version: cfg.app_version.clone(),
    });

    let unauth = Arc::new(Semaphore::new(cfg.max_unauth_conns));
    let next_id = Arc::new(AtomicU64::new(1));
    let (shutdown_tx, shutdown_rx) = watch::channel(false);
    let event_sink = EventSink::new(events_tx.clone(), shutdown_rx.clone());
    let conns: Arc<Mutex<Vec<JoinHandle<()>>>> = Arc::new(Mutex::new(Vec::new()));
    let hello_timeout: Duration = cfg.hello_timeout;

    let shared = conn::ConnShared::new(
        ctx.clone(),
        event_sink.clone(),
        shutdown_rx,
        hello_timeout,
        cfg.audio_block_max,
        conn::KeepaliveTiming {
            ping_interval: cfg.ping_interval,
            liveness_timeout: cfg.liveness_timeout,
            stats_interval: cfg.stats_interval,
        },
    );
    let accept = tokio::spawn(conn::accept_loop(
        listener,
        shared,
        unauth,
        next_id,
        conns.clone(),
    ));

    Ok(ServerHandle {
        shutdown_tx,
        accept: Some(accept),
        conns,
        events_tx: event_sink,
        events_rx,
        port,
        ctx,
        video_frames,
        audio_rx: Some(audio_rx),
    })
}

/// Liga na porta pedida; se estiver ocupada (e a porta não for `0`), usa uma
/// porta livre e emite [`ServerEvent::PortChanged`].
async fn bind_listener(
    cfg: &ServerConfig,
    events_tx: &mpsc::Sender<ServerEvent>,
) -> Result<TcpListener, ServerError> {
    match TcpListener::bind((cfg.bind_ip, cfg.port)).await {
        Ok(listener) => Ok(listener),
        Err(e) if e.kind() == io::ErrorKind::AddrInUse && cfg.port != 0 => {
            let listener = TcpListener::bind((cfg.bind_ip, 0)).await?;
            let actual = listener.local_addr()?.port();
            let _ = events_tx
                .send(ServerEvent::PortChanged {
                    requested: cfg.port,
                    actual,
                })
                .await;
            Ok(listener)
        }
        Err(e) => Err(ServerError::Bind(e)),
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use tokio::io::AsyncWriteExt;
    use tokio::net::TcpStream;

    use super::*;

    #[tokio::test]
    async fn finished_connection_tasks_are_reaped_without_observation_calls() {
        let temp_dir = tempfile::tempdir().expect("temp dir");
        let mut cfg = ServerConfig::for_tests(temp_dir.path().to_owned(), false);
        cfg.hello_timeout = Duration::from_secs(10);
        let mut server = start(cfg).await.expect("start");
        let port = server.local_port();
        {
            let events = server.events();
            assert!(matches!(
                events.recv().await,
                Some(ServerEvent::Listening { .. })
            ));

            for _ in 0..24 {
                let mut stream = TcpStream::connect(("127.0.0.1", port))
                    .await
                    .expect("connect");
                assert!(matches!(
                    events.recv().await,
                    Some(ServerEvent::ConnectionOpened { .. })
                ));
                stream.shutdown().await.expect("close client write side");
                loop {
                    if matches!(
                        events.recv().await,
                        Some(ServerEvent::ConnectionClosed { .. })
                    ) {
                        break;
                    }
                }
            }
        }

        tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                let tracked = server.conns.lock().unwrap_or_else(|p| p.into_inner()).len();
                if tracked == 0 {
                    break;
                }
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("tarefas concluídas devem ser recolhidas automaticamente");
        server.shutdown().await;
    }
}
