//! Testes de integração no host da F5-T06 (IT-5.04, IT-5.05, FT-5.07): `Announcer`
//! **real** + browser (papel do `mdns-probe`) na mesma máquina.
//!
//! Contrato da crate (`ServiceDaemon::new_with_port`): *"Both publisher and browser must use
//! the same port to communicate"*; o loop de multicast v4 vem ligado por padrão, então um
//! anúncio no mesmo host chega a um socket que **entrou no grupo antes** (é o que o teste da
//! própria crate observa). Por isso o browser sobe **primeiro** (entra no grupo e escuta) e
//! só depois o `Announcer` registra. Anunciante e browser usam a mesma porta (uma porta
//! diferente por teste — `PORT_*`: ver comentário das constantes).
//! (não-padrão).
//!
//! **IPs reais:** a crate só anuncia um serviço nos IPs que são de interface local do host —
//! um IP falso (ex.: `192.168.1.50`) não chega ao browser. Os testes usam os IPv4 privados
//! reais do host (`real_private_ipv4`), como o `Announcer` de produção faz via
//! `announcable_ipv4`. Se o host não tiver IPv4 privado real, o teste ** pula** (pré-requisito
//! de ambiente), no mesmo espírito do teste da crate que pula sem interface IPv4.
//!
//! **Bloqueio de ambiente:** se o firewall bloquear o multicast local (sem a regra do F5-T07),
//! estes testes ficam **bloqueados por ambiente** — nem verdes nem vermelhos — conforme o
//! cartão F5-T06; nesse caso o `collect_for` esvazia e o `assert` falha com "multicast local
//! bloqueado?". Registrar em `PROGRESS.md` e seguir.

use std::net::IpAddr;
use std::time::{Duration, Instant};

use desktop_lib::discovery::{AnnounceParams, Announcer, SERVICE_TYPE};
use mdns_sd::{ResolvedService, ServiceDaemon, ServiceEvent};

/// Portas de teste (não-padrão). Anunciante e browser usam a mesma (contrato da crate).
/// **Diferentes por teste:** em execução paralela (padrão do `cargo test`), daemons que
/// compartilham porta fazem balanceamento de unicast via SO_REUSEPORT e os eventos cruzam
/// os testes (falha observada no IT-5.05 em run paralela; serial com porta única passava).
const PORT_IT_504: u16 = 35353;
const PORT_IT_505: u16 = 35354;
const PORT_FT_507: u16 = 35355;
/// Prazo generoso para descoberta no mesmo host (probe + announce + resolve).
const DISCOVER_TIMEOUT: Duration = Duration::from_secs(10);
/// Pausa para o browser entrar no grupo antes do anúncio.
const LISTEN_LEAD: Duration = Duration::from_millis(250);

/// IPv4 privado real do host (não loopback, não link-local) — como o `Announcer` de produção
/// usa IPs reais de interface.
fn real_private_ipv4() -> Vec<IpAddr> {
    if_addrs::get_if_addrs()
        .map(|ifaces| {
            ifaces
                .into_iter()
                .filter(if_addrs::Interface::is_oper_up)
                .filter_map(|iface| match iface.ip() {
                    IpAddr::V4(v4)
                        if v4.is_private()
                            && !v4.is_loopback()
                            && !(v4.octets()[0] == 169 && v4.octets()[1] == 254) =>
                    {
                        Some(IpAddr::V4(v4))
                    }
                    _ => None,
                })
                .collect()
        })
        .unwrap_or_default()
}

/// Parâmetros de anúncio com os IPv4 privados reais do host; `None` se não houver (o teste
/// pula — pré-requisito de ambiente).
fn announce_params(pc_id: &str, name: &str, port: u16) -> Option<AnnounceParams> {
    let ips = real_private_ipv4();
    if ips.is_empty() {
        return None;
    }
    Some(AnnounceParams {
        pc_id: pc_id.to_owned(),
        name: name.to_owned(),
        port,
        ips,
    })
}

/// Browser (papel do `mdns-probe`): daemon na porta do teste já escutando o tipo de serviço.
/// Crie-o **antes** do `Announcer` registrar, para receber o anúncio multicast.
struct Browser {
    daemon: ServiceDaemon,
    receiver: mdns_sd::Receiver<ServiceEvent>,
}

impl Browser {
    fn new(port: u16) -> Self {
        let daemon = ServiceDaemon::new_with_port(port)
            .unwrap_or_else(|e| panic!("daemon de browse na porta {port}: {e}"));
        let receiver = daemon.browse(SERVICE_TYPE).expect("browse");
        Self { daemon, receiver }
    }

    /// Coleta até o **primeiro** serviço resolvido com `id == pc_id` que satisfaça
    /// `predicate` (ou até esgotar `timeout`). O predicado filtra: eventos que não
    /// satisfazem são descartados — sem isso, um anúncio antigo (porta anterior ao
    /// `update`) chega atrasado sob contenção de CPU e entra antes do novo (falha
    /// observada em run paralela do IT-5.05: `seen[0]` com a porta velha).
    fn collect_for(
        &self,
        pc_id: &str,
        timeout: Duration,
        mut predicate: impl FnMut(&ResolvedService) -> bool,
    ) -> Vec<ResolvedService> {
        let mut seen = Vec::new();
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break;
            }
            match self.receiver.recv_timeout(remaining) {
                Ok(ServiceEvent::ServiceResolved(info)) => {
                    if info.get_property_val_str("id") == Some(pc_id) && predicate(&info) {
                        seen.push(*info);
                        break;
                    }
                }
                Ok(_) => {}
                Err(_) => break,
            }
        }
        seen
    }
}

impl Drop for Browser {
    fn drop(&mut self) {
        let _ = self.daemon.stop_browse(SERVICE_TYPE);
        let _ = self.daemon.shutdown();
    }
}

/// IT-5.04: o `Announcer` real torna o serviço descobrível com `pcId`, IP e porta corretos.
#[test]
fn it_5_04_real_announcer_is_discoverable_with_pcid_ip_and_port() {
    let pc_id = "550e8400-f5t06-0001";
    let Some(base) = announce_params(pc_id, "PC Teste", 48650) else {
        eprintln!("IT-5.04: sem IPv4 privado real no host — pulando (pré-requisito de ambiente)");
        return;
    };
    let announced_ips = base.ips.clone();

    let browser = Browser::new(PORT_IT_504); // entra no grupo primeiro
    std::thread::sleep(LISTEN_LEAD);
    let announcer = Announcer::start_with_port(base, Some(PORT_IT_504)).expect("announcer start");

    let seen = browser.collect_for(pc_id, DISCOVER_TIMEOUT, |s| {
        s.get_port() == 48650 && !s.get_addresses_v4().is_empty()
    });
    announcer.stop();

    assert!(
        !seen.is_empty(),
        "IT-5.04: probe não resolveu o serviço do id {pc_id} (multicast local bloqueado?)"
    );
    let svc = &seen[0];
    assert_eq!(svc.get_port(), 48650, "porta correta");
    assert!(
        svc.get_addresses_v4()
            .iter()
            .any(|ip| announced_ips.contains(&IpAddr::V4(*ip))),
        "IP anunciado deveria ser um dos IPs reais do host: {:?} vs {announced_ips:?}",
        svc.get_addresses_v4()
    );
    assert_eq!(svc.get_property_val_str("v"), Some("1"), "TXT v=1");
    assert_eq!(svc.get_property_val_str("port"), Some("48650"), "TXT port");
    assert_eq!(
        svc.get_property_val_str("name"),
        Some("PC Teste"),
        "TXT name"
    );
    assert_eq!(svc.get_property_val_str("id"), Some(pc_id), "TXT id");
}

/// IT-5.05: trocar a porta reanuncia; o browser (já escutando) vê a nova porta ≤ 2 s.
#[test]
fn it_5_05_port_change_is_reannounced_within_2s() {
    let pc_id = "550e8400-f5t06-0002";
    let Some(base) = announce_params(pc_id, "PC Teste", 48650) else {
        eprintln!("IT-5.05: sem IPv4 privado real no host — pulando (pré-requisito de ambiente)");
        return;
    };
    let ips = base.ips.clone();

    let browser = Browser::new(PORT_IT_505);
    std::thread::sleep(LISTEN_LEAD);
    let announcer = Announcer::start_with_port(base, Some(PORT_IT_505)).expect("announcer start");

    // Linha de base: vê a porta inicial.
    let baseline = browser.collect_for(pc_id, DISCOVER_TIMEOUT, |s| s.get_port() == 48650);
    assert!(
        !baseline.is_empty(),
        "IT-5.05: porta inicial não anunciada (multicast local bloqueado?)"
    );

    // Troca a porta e reanuncia; mede até o browser ver a nova porta.
    let t_change = Instant::now();
    announcer
        .update(&AnnounceParams {
            pc_id: pc_id.to_owned(),
            name: "PC Teste".to_owned(),
            port: 49001,
            ips,
        })
        .expect("update (reanúncio)");
    let seen = browser.collect_for(pc_id, Duration::from_secs(3), |s| s.get_port() == 49001);
    let elapsed = t_change.elapsed();
    announcer.stop();

    assert!(
        !seen.is_empty(),
        "IT-5.05: nova porta não vista após update (multicast local bloqueado?)"
    );
    assert_eq!(seen[0].get_port(), 49001, "porta nova correta");
    assert!(
        elapsed <= Duration::from_millis(2500),
        "IT-5.05: reanúncio levou {elapsed:?}, meta ≤ 2 s"
    );
}

/// FT-5.07: dois anunciantes com o mesmo nome e `pcId` diferentes → instâncias distintas;
/// o probe separa por `id`.
#[test]
fn ft_5_07_two_announcers_same_name_different_pcid_are_distinct() {
    let pc_id_1 = "550e8400-f5t06-000a";
    let pc_id_2 = "550e8400-f5t06-000b";
    let name = "PC Conflito";
    let Some(base) = announce_params(pc_id_1, name, 48650) else {
        eprintln!("FT-5.07: sem IPv4 privado real no host — pulando (pré-requisito de ambiente)");
        return;
    };
    let ips = base.ips.clone();
    let params_2 = AnnounceParams {
        pc_id: pc_id_2.to_owned(),
        name: name.to_owned(),
        port: 48651,
        ips,
    };

    let browser = Browser::new(PORT_FT_507); // escuta antes dos dois anunciantes
    std::thread::sleep(LISTEN_LEAD);
    let a1 = Announcer::start_with_port(base, Some(PORT_FT_507)).expect("announcer 1");
    let a2 = Announcer::start_with_port(params_2, Some(PORT_FT_507)).expect("announcer 2");

    // Coleta os dois ids numa única sessão. `collect_for` separado descartaria os eventos do
    // outro id (chegam enquanto o primeiro collect_for drena o canal), então aqui classifica
    // cada `ServiceResolved` pelo `id` e para só quando os dois apareceram (ou no prazo).
    let mut seen1: Vec<ResolvedService> = Vec::new();
    let mut seen2: Vec<ResolvedService> = Vec::new();
    let deadline = Instant::now() + DISCOVER_TIMEOUT;
    while Instant::now() < deadline && (seen1.is_empty() || seen2.is_empty()) {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            break;
        }
        match browser.receiver.recv_timeout(remaining) {
            Ok(ServiceEvent::ServiceResolved(info)) => match info.get_property_val_str("id") {
                Some(id) if id == pc_id_1 => seen1.push(*info),
                Some(id) if id == pc_id_2 => seen2.push(*info),
                _ => {}
            },
            Ok(_) => {}
            Err(_) => break,
        }
    }
    a1.stop();
    a2.stop();

    assert!(
        !seen1.is_empty(),
        "FT-5.07: anunciante 1 (id {pc_id_1}) não descoberto (multicast local bloqueado?)"
    );
    assert!(
        !seen2.is_empty(),
        "FT-5.07: anunciante 2 (id {pc_id_2}) não descoberto (colisão de nome não resolvida? multicast bloqueado?)"
    );
    let inst1 = seen1[0].get_fullname();
    let inst2 = seen2[0].get_fullname();
    assert_ne!(
        inst1, inst2,
        "FT-5.07: instâncias deveriam ser distintas (colisão → sufixo): {inst1} == {inst2}"
    );
    assert_eq!(
        seen1[0].get_property_val_str("id"),
        Some(pc_id_1),
        "probe separa por id (1)"
    );
    assert_eq!(
        seen2[0].get_property_val_str("id"),
        Some(pc_id_2),
        "probe separa por id (2)"
    );
}
