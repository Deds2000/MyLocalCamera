use std::net::{IpAddr, Ipv4Addr};

use if_addrs::{Interface, get_if_addrs};
use serde::Serialize;

use super::CommandError;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct InterfaceInfo {
    name: String,
    ip: String,
    is_virtual: bool,
}

pub(super) fn list_interfaces() -> Result<Vec<InterfaceInfo>, CommandError> {
    let interfaces = get_if_addrs().map_err(|_| CommandError::InterfaceEnumerationFailed)?;
    Ok(interfaces
        .into_iter()
        .filter(Interface::is_oper_up)
        .filter_map(|interface| {
            let ip = interface.ip();
            if !ip.is_ipv4() {
                return None;
            }
            Some(InterfaceInfo {
                name: interface.name.clone(),
                ip: ip.to_string(),
                is_virtual: is_virtual_interface(&interface),
            })
        })
        .collect())
}

pub(super) fn pairing_hosts(interfaces: &[InterfaceInfo]) -> Vec<String> {
    interfaces
        .iter()
        .filter_map(|interface| {
            let ip = interface.ip.parse::<IpAddr>().ok()?;
            (!ip.is_loopback() && !is_ipv4_link_local(ip)).then(|| ip.to_string())
        })
        .collect()
}

fn is_ipv4_link_local(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => {
            let octets = ip.octets();
            octets[0] == 169 && octets[1] == 254
        }
        IpAddr::V6(_) => false,
    }
}

/// F5-T06 (UT-5.07): filtro **puro** e reutilizável para o anúncio mDNS — mantém apenas
/// IPv4 privado, não virtual, não loopback e não link-local. Sem I/O: opera sobre a lista
/// de adaptadores já enumerada (`list_interfaces`). O QR mantém `pairing_hosts` (comportamento
/// atual preservado, conforme restrição do cartão); a função estrita alimenta o anúncio.
pub(super) fn announcable_ipv4(interfaces: &[InterfaceInfo]) -> Vec<Ipv4Addr> {
    interfaces
        .iter()
        .filter_map(|interface| {
            if interface.is_virtual {
                return None;
            }
            let ip = interface.ip.parse::<Ipv4Addr>().ok()?;
            if !ip.is_private() || ip.is_loopback() || is_ipv4_link_local(IpAddr::V4(ip)) {
                return None;
            }
            Some(ip)
        })
        .collect()
}

fn is_virtual_interface(interface: &Interface) -> bool {
    const VIRTUAL_MARKERS: &[&str] = &[
        "virtual",
        "vmware",
        "vbox",
        "virtualbox",
        "hyper-v",
        "wsl",
        "docker",
        "tap",
        "tun",
        "tailscale",
        "zerotier",
        "wireguard",
        "vethernet",
        "npcap",
        "loopback",
    ];
    let name = interface.name.to_ascii_lowercase();
    interface.is_p2p() || VIRTUAL_MARKERS.iter().any(|marker| name.contains(marker))
}

pub(super) fn pairing_uri(
    hosts: &[String],
    port: u16,
    token: &str,
    pc_id: &str,
    name: &str,
) -> String {
    format!(
        "localcamera://connect?v=1&hosts={}&port={port}&token={token}&pc={pc_id}&name={}",
        hosts.join(","),
        percent_encode(name),
    )
}

pub(super) fn mask_pair_token(token: &str) -> String {
    format!("{}••••", token.chars().take(4).collect::<String>())
}

fn percent_encode(value: &str) -> String {
    let mut encoded = String::with_capacity(value.len());
    for byte in value.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
            encoded.push(char::from(byte));
        } else {
            use std::fmt::Write as _;
            let _ = write!(encoded, "%{byte:02X}");
        }
    }
    encoded
}

#[cfg(test)]
mod tests {
    use super::InterfaceInfo;
    use super::{announcable_ipv4, percent_encode};

    fn iface(name: &str, ip: &str, is_virtual: bool) -> InterfaceInfo {
        InterfaceInfo {
            name: name.to_owned(),
            ip: ip.to_owned(),
            is_virtual,
        }
    }

    #[test]
    fn percent_encodes_utf8_and_reserved_query_characters() {
        assert_eq!(
            percent_encode("My PC & câmera"),
            "My%20PC%20%26%20c%C3%A2mera"
        );
    }

    #[test]
    fn ut_5_07_announcable_keeps_only_real_private_ipv4() {
        let interfaces = vec![
            iface("Wi-Fi", "192.168.1.50", false), // real privado → mantém
            iface("Ethernet", "10.0.0.5", false),  // real privado → mantém
            iface("Ethernet 2", "172.16.3.4", false), // real privado (172.16/12) → mantém
            iface("vEthernet (WSL)", "172.29.128.1", true), // virtual → fora
            iface("vEthernet (Hyper-V)", "172.31.0.1", true), // virtual → fora
            iface("Docker", "172.17.0.1", true),   // virtual → fora
            iface("Loopback Pseudo", "127.0.0.1", false), // loopback → fora
            iface("Local", "169.254.10.10", false), // link-local → fora
            iface("WAN", "8.8.8.8", false),        // não privado → fora
        ];
        let kept = announcable_ipv4(&interfaces);
        let kept_str: Vec<String> = kept.iter().map(|ip| ip.to_string()).collect();
        assert_eq!(
            kept_str,
            vec!["192.168.1.50", "10.0.0.5", "172.16.3.4"],
            "só os IPv4 reais/privados, na ordem"
        );
    }

    #[test]
    fn ut_5_07_announcable_empty_when_nothing_real() {
        let interfaces = vec![
            iface("vEthernet (WSL)", "172.29.128.1", true),
            iface("Loopback Pseudo", "127.0.0.1", false),
        ];
        assert!(announcable_ipv4(&interfaces).is_empty());
    }
}
