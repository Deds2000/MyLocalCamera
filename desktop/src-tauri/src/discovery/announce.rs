//! `Announcer`: publica (e mantém) o serviço `_localcamera._tcp.local.` via `mdns-sd`.
//!
//! Decisões de API confirmadas na crate (ver `super` / `docs.rs/mdns-sd/0.22.1`):
//! - `register` **re-anuncia** quando chamado de novo com `ServiceInfo` atualizado — é o
//!   mecanismo de `update` (porta/IPs), sem precisar de `unregister` antes.
//! - `unregister(fullname)` envia o *goodbye* (RFC 6762 §10.1) e devolve um canal de status.
//! - Colisão de nome de instância é resolvida pela crate (RFC 6762 §9) e notificada por
//!   `DaemonEvent::NameChange(DnsNameChange { new_name, .. })`; guardamos `new_name` para
//!   que o `unregister` use o fullname atual.
//! - `ServiceInfo::new` aceita vários IPs (A records) e TXT como slice de pares.

use std::fmt;
use std::net::IpAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use mdns_sd::{DaemonEvent, ServiceDaemon, ServiceInfo};

use super::txt::build_txt;
use super::{AnnounceParams, SERVICE_TYPE};

/// Prazo total para o *goodbye* do `unregister` (cartão F5-T06 passo 6: 2 s).
const STOP_GRACE: Duration = Duration::from_secs(2);

/// Erro do anunciador.
#[derive(Debug)]
pub enum AnnounceError {
    /// Sem IPs reais para anunciar (não há o que publicar).
    NoAddresses,
    /// Falha da crate `mdns-sd` (daemon, register, unregister…).
    Mdns(mdns_sd::Error),
}

impl fmt::Display for AnnounceError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NoAddresses => write!(f, "sem IPs reais para anunciar"),
            Self::Mdns(error) => write!(f, "mdns-sd: {error}"),
        }
    }
}

impl std::error::Error for AnnounceError {}

impl From<mdns_sd::Error> for AnnounceError {
    fn from(error: mdns_sd::Error) -> Self {
        Self::Mdns(error)
    }
}

/// Anunciador mDNS de um PC. Dono do `ServiceDaemon`; `stop` consome e faz o goodbye.
pub struct Announcer {
    daemon: ServiceDaemon,
    /// Fullname atual (pode mudar por colisão — `NameChange`), lido no `unregister`.
    fullname: Arc<Mutex<String>>,
}

impl Announcer {
    /// Cria o daemon (porta mDNS padrão 5353) e registra o serviço.
    pub fn start(params: AnnounceParams) -> Result<Self, AnnounceError> {
        Self::start_with_port(params, None)
    }

    /// Como [`Announcer::start`], mas num daemon de porta específica (testes de integração
    /// no host usam porta própria para não conflitar com o mDNS do sistema).
    pub fn start_with_port(
        params: AnnounceParams,
        daemon_port: Option<u16>,
    ) -> Result<Self, AnnounceError> {
        if params.ips.is_empty() {
            return Err(AnnounceError::NoAddresses);
        }
        let daemon = match daemon_port {
            Some(port) => ServiceDaemon::new_with_port(port)?,
            None => ServiceDaemon::new()?,
        };
        // Monitor antes do register: pega `NameChange` precoces (probe de nome).
        let monitor = daemon.monitor()?;
        let fullname = Arc::new(Mutex::new(String::new()));
        spawn_monitor(monitor, Arc::clone(&fullname));

        let info = build_service_info(&params)?;
        let initial = info.get_fullname().to_owned();
        set_fullname(&fullname, initial);
        daemon.register(info)?;
        Ok(Self { daemon, fullname })
    }

    /// Re-anuncia com porta/IPs novos (mesma instância). Não bloqueia (`try_send`).
    pub fn update(&self, params: &AnnounceParams) -> Result<(), AnnounceError> {
        if params.ips.is_empty() {
            return Err(AnnounceError::NoAddresses);
        }
        let info = build_service_info(params)?;
        self.daemon.register(info)?;
        Ok(())
    }

    /// Goodbye (`unregister`, TTL 0) com prazo de [`STOP_GRACE`], depois encerra o daemon.
    pub fn stop(self) {
        let fullname = get_fullname(&self.fullname);
        if !fullname.is_empty()
            && let Ok(status) = self.daemon.unregister(&fullname)
        {
            let _ = status.recv_timeout(STOP_GRACE);
        }
        let _ = self.daemon.shutdown();
    }
}

/// Monta o `ServiceInfo` a partir dos parâmetros (função pura, testável).
///
/// Instância = nome do PC; hostname = `<pcId>.local.` (único por PC, para os A records de
/// um anunciante não se misturarem); TXT = lista branca `v,id,name,port` (sem segredos).
pub fn build_service_info(params: &AnnounceParams) -> Result<ServiceInfo, AnnounceError> {
    if params.ips.is_empty() {
        return Err(AnnounceError::NoAddresses);
    }
    let instance = instance_name(&params.name, &params.pc_id);
    let hostname = format!("{}.local.", params.pc_id);
    let txt = build_txt(&params.pc_id, &params.name, params.port);
    let ips: Vec<IpAddr> = params.ips.clone();
    let info = ServiceInfo::new(
        SERVICE_TYPE,
        &instance,
        &hostname,
        ips.as_slice(),
        params.port,
        txt.as_slice(),
    )
    .map_err(AnnounceError::Mdns)?;
    Ok(info)
}

/// Nome de instância seguro: nunca vazio, no máximo 63 bytes na fiação (RFC 6763).
fn instance_name(name: &str, pc_id: &str) -> String {
    let trimmed = name.trim();
    let base = if trimmed.is_empty() {
        // Fallback determinístico e único por PC quando o nome do PC está vazio.
        if pc_id.is_empty() {
            "LocalCamera PC"
        } else {
            pc_id
        }
    } else {
        trimmed
    };
    truncate_bytes(base, 63)
}

/// Trunca a `max` bytes em fronteira de caractere UTF-8.
fn truncate_bytes(value: &str, max: usize) -> String {
    if value.len() <= max {
        return value.to_owned();
    }
    let mut end = max;
    while !value.is_char_boundary(end) {
        end -= 1;
    }
    value[..end].to_owned()
}

fn spawn_monitor(monitor: mdns_sd::Receiver<mdns_sd::DaemonEvent>, fullname: Arc<Mutex<String>>) {
    std::thread::spawn(move || {
        while let Ok(event) = monitor.recv() {
            if let DaemonEvent::NameChange(change) = event {
                set_fullname(&fullname, change.new_name);
            }
        }
    });
}

fn set_fullname(slot: &Arc<Mutex<String>>, value: String) {
    if let Ok(mut guard) = slot.lock() {
        *guard = value;
    }
}

fn get_fullname(slot: &Arc<Mutex<String>>) -> String {
    slot.lock().map(|guard| guard.clone()).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::{build_service_info, instance_name, truncate_bytes};
    use crate::discovery::SERVICE_TYPE;
    use std::net::IpAddr;

    fn params(ips: &[&str]) -> super::super::AnnounceParams {
        super::super::AnnounceParams {
            pc_id: "550e8400-e29b-41d4-a716-446655440000".to_owned(),
            name: "Meu PC".to_owned(),
            port: 48_650,
            ips: ips.iter().map(|ip| ip.parse::<IpAddr>().unwrap()).collect(),
        }
    }

    #[test]
    fn service_info_le_porta_ips_e_txt_sem_segredo() {
        let info = build_service_info(&params(&["192.168.1.10", "10.0.0.5"])).expect("info");
        assert_eq!(info.get_port(), 48_650);
        assert_eq!(info.get_addresses().len(), 2);
        assert_eq!(info.get_property_val_str("v"), Some("1"));
        assert_eq!(info.get_property_val_str("port"), Some("48650"));
        assert!(info.get_fullname().ends_with(SERVICE_TYPE));
        // Nenhum segredo: o TXT só tem a lista branca.
        assert!(info.get_property("token").is_none());
        assert!(info.get_property("deviceKey").is_none());
    }

    #[test]
    fn service_info_sem_ips_e_erro() {
        assert!(build_service_info(&params(&[])).is_err());
    }

    #[test]
    fn instance_name_nunca_vazio_e_truncado() {
        assert!(!instance_name("   ", "pc-1").is_empty());
        assert_eq!(instance_name("", ""), "LocalCamera PC");
        assert_eq!(instance_name("  Meu PC  ", "pc"), "Meu PC");
        let longo = "x".repeat(200);
        assert_eq!(instance_name(&longo, "pc").len(), 63);
    }

    #[test]
    fn truncate_bytes_respeita_fronteira_utf8() {
        assert_eq!(truncate_bytes("abc", 10), "abc");
        assert_eq!(truncate_bytes("ééé", 2), "é"); // 1 char = 2 bytes
        assert_eq!(truncate_bytes("aé", 3).len(), 3);
    }
}
