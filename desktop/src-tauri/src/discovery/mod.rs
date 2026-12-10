//! F5-T06 — Descoberta (mDNS) no PC: anuncia `_localcamera._tcp.local.`.
//!
//! **Decisão de crate (2026-12-10):** `mdns-sd` 0.22.1 — MIT/Apache-2.0 (aceita), sem
//! runtime async (daemon próprio em thread + canais `flume`), depende de `if-addrs` 0.15
//! (a mesma versão que o projeto já usa). API confirmada em docs.rs/fonte:
//! - `ServiceDaemon::new()` (porta 5353) / `new_with_port(p)` para testes de integração;
//! - `register(ServiceInfo)` anuncia; chamar de novo **re-anuncia** com info atualizada
//!   (mecanismo de `update`, sem `unregister` antes);
//! - `unregister(fullname)` envia o *goodbye* (RFC 6762 §10.1) e devolve canal de status;
//! - `monitor()` → `DaemonEvent::NameChange` resolve colisão de instância (sufixo `(N)`);
//! - multicast loop ligado por padrão (um probe no mesmo host recebe o anúncio).
//!
//! O anúncio usa só IPs **reais** (`commands::network::announcable_ipv4`: IPv4 privado,
//! não virtual, não loopback/link-local) e um TXT sem segredos (`discovery::txt`).
//!
//! **QR:** o filtro puro também serve o QR, mas o comportamento atual do QR é preservado
//! (`pairing_hosts` segue como estava — restrição explícita do cartão: "não mudar o
//! comportamento do QR"); a função estrita alimenta o anúncio. UT-5.07 cobre o filtro.

pub mod announce;
pub mod txt;

use std::net::IpAddr;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

pub use announce::{AnnounceError, Announcer};

/// Tipo de serviço mDNS (`docs/protocol.md` §5).
pub const SERVICE_TYPE: &str = "_localcamera._tcp.local.";

/// O que o anunciador precisa; recalculado a cada refresh (porta efetiva + IPs reais).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AnnounceParams {
    pub pc_id: String,
    pub name: String,
    pub port: u16,
    pub ips: Vec<IpAddr>,
}

/// Disponibilidade da descoberta para o rodapé (`health.rs`).
#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct DiscoveryStatus {
    pub active: bool,
    pub reason: Option<String>,
}

/// Decide quando iniciar/atualizar/parar o [`Announcer`], e guarda o estado p/ o rodapé.
///
/// `sync` recebe os parâmetros já computados pelo chamador (mantém `discovery` desacoplado
/// de `AppState`): `None` (servidor fora) ou sem IPs reais → para; mudança de porta/IPs →
/// re-anuncia; parâmetros idênticos → no-op.
#[derive(Default)]
pub struct DiscoveryManager {
    inner: Mutex<ManagerInner>,
    stopping: AtomicBool,
}

#[derive(Default)]
struct ManagerInner {
    announcer: Option<Announcer>,
    last: Option<AnnounceParams>,
    status: DiscoveryStatus,
}

impl DiscoveryManager {
    pub fn new() -> Self {
        Self::default()
    }

    /// Alinha o anúncio com `desired`. Não relança após [`DiscoveryManager::stop`].
    pub fn sync(&self, desired: Option<AnnounceParams>) {
        if self.stopping.load(Ordering::Acquire) {
            return;
        }
        let mut inner = self.lock();
        let should_stop = match &desired {
            None => true,
            Some(params) => params.ips.is_empty(),
        };
        if should_stop {
            if let Some(announcer) = inner.announcer.take() {
                announcer.stop();
            }
            inner.last = None;
            inner.status = DiscoveryStatus {
                active: false,
                reason: Some(reason_of_stop(&desired)),
            };
            return;
        }
        let params = desired.expect("should_stop false implica Some");
        if inner.last.as_ref() == Some(&params) && inner.announcer.is_some() {
            inner.status = DiscoveryStatus {
                active: true,
                reason: None,
            };
            return;
        }
        let outcome: Result<Option<Announcer>, AnnounceError> = match inner.announcer.as_mut() {
            Some(announcer) => announcer.update(&params).map(|()| None),
            None => Announcer::start(params.clone()).map(Some),
        };
        match outcome {
            Ok(maybe_new) => {
                if let Some(announcer) = maybe_new {
                    inner.announcer = Some(announcer);
                }
                inner.last = Some(params);
                inner.status = DiscoveryStatus {
                    active: true,
                    reason: None,
                };
            }
            Err(error) => {
                inner.status = DiscoveryStatus {
                    active: false,
                    reason: Some(error.to_string()),
                };
            }
        }
    }

    /// Estado atual para o rodapé.
    pub fn status(&self) -> DiscoveryStatus {
        self.lock().status.clone()
    }

    /// `true` depois de [`DiscoveryManager::stop`]/[`DiscoveryManager::begin_stop`]; o
    /// poller usa para parar e `sync` vira no-op (não relança o anúncio no encerramento).
    pub fn is_stopping(&self) -> bool {
        self.stopping.load(Ordering::Acquire)
    }

    /// Marca como encerrando (o poller para) e devolve o announcer, se houver.
    pub fn begin_stop(&self) -> Option<Announcer> {
        self.stopping.store(true, Ordering::Release);
        self.lock().announcer.take()
    }

    /// Encerra de fato o announcer obtido em [`DiscoveryManager::begin_stop`].
    pub fn finish_stop(announcer: Option<Announcer>) {
        if let Some(announcer) = announcer {
            announcer.stop();
        }
    }

    /// Encerramento completo: marca, tira o announcer e manda o goodbye (bloqueia até 2 s).
    pub fn stop(&self) {
        let announcer = self.begin_stop();
        Self::finish_stop(announcer);
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, ManagerInner> {
        self.inner
            .lock()
            .unwrap_or_else(|poison| poison.into_inner())
    }
}

fn reason_of_stop(desired: &Option<AnnounceParams>) -> String {
    match desired {
        None => "server_down".to_owned(),
        Some(_) => "no_network".to_owned(),
    }
}
