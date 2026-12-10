use serde::Serialize;

use crate::server::{AppState, lock_server};

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ServerHealth {
    pub state: &'static str,
    pub port: u16,
    pub effective_port: u16,
}

/// F5-T06: disponibilidade do anúncio mDNS para o rodapé (indicador "Descoberta").
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveryHealth {
    /// `"active"` (Visível na rede) ou `"unavailable"` (Descoberta indisponível).
    pub state: &'static str,
    /// Motivo sanitizado quando indisponível (código estável, sem segredos/IPs).
    pub reason: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HealthInfo {
    pub server: ServerHealth,
    pub discovery: DiscoveryHealth,
    pub stubs: Vec<&'static str>,
}

impl HealthInfo {
    pub fn from_state(state: &AppState) -> Self {
        let effective_port = lock_server(state)
            .as_ref()
            .map_or(0, |server| server.local_port());
        let state_name = if effective_port == 0 {
            "failed"
        } else if effective_port == state.requested_port {
            "listening"
        } else {
            "altPort"
        };
        let discovery_status = state.discovery.status();
        Self {
            server: ServerHealth {
                state: state_name,
                port: state.requested_port,
                effective_port,
            },
            discovery: DiscoveryHealth {
                state: if discovery_status.active {
                    "active"
                } else {
                    "unavailable"
                },
                reason: discovery_status.reason,
            },
            stubs: vec!["em breve"],
        }
    }
}
