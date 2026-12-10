//! F5-T11 — "Conectar automaticamente ao plugar" (opcional do usuário, padrão desligado).
//!
//! Aparelho **conhecido** é aquele cujo hash de serial foi salvo após um
//! `adb_connect` bem-sucedido (F5-T03): guarda-se só o hash, nunca o serial em
//! claro (cartão F5-T11, passo 1). Com a preferência ligada e sem sessão ativa
//! (checada na UI — `connection.state`, que é a verdade da sessão), a transição
//! `ausente|offline|unauthorized → device` de um aparelho conhecido dispara o
//! fluxo F5-T03 **no máximo uma vez por aparecimento**: a trava só é liberada
//! quando o aparelho deixa de estar `device`, então falha não entra em laço.
//!
//! O primeiro snapshot recebido é apenas baseline (ligar o app com o celular já
//! plugado não conecta; o aparelho precisa sair e voltar). O gatilho emite o
//! evento `usb-auto-connect` (só o serial curto — privacidade) e a UI roda o
//! comando `adb_connect` existente (mesmo fluxo do clique, com a mesma
//! verificação de HELLO e de limpeza de reverse).

use std::collections::HashSet;
use std::hash::{Hash, Hasher};
use std::sync::Arc;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

use serde::Serialize;

use crate::adb::devices::{AdbDevice, DeviceObserver, DeviceState};

/// Payload do evento `usb-auto-connect`: só o serial curto (privacidade).
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoConnectEvent {
    pub serial_short: String,
}

/// Saída de eventos para fora do estado; o sink de produção usa o `AppHandle`.
pub trait AutoConnectSink: Send + Sync {
    fn emit_auto_connect(&self, event: &AutoConnectEvent);
}

/// Sink de produção: emite `usb-auto-connect` para o frontend.
pub struct AppAutoConnectSink(pub tauri::AppHandle);

impl AutoConnectSink for AppAutoConnectSink {
    fn emit_auto_connect(&self, event: &AutoConnectEvent) {
        use tauri::Emitter;
        let _ = self.0.emit("usb-auto-connect", event);
    }
}

/// Hash determinístico do serial para a lista de aparelhos conhecidos: nunca
/// guarda o serial em claro. Vale enquanto o processo vive (o cartão não pede
/// persistência entre reinícios do desktop).
fn serial_hash(serial: &str) -> String {
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    serial.hash(&mut hasher);
    format!("{:016x}", hasher.finish())
}

#[derive(Default)]
struct Inner {
    /// Hash dos aparelhos com ao menos um Conectar bem-sucedido.
    known: HashSet<String>,
    /// Trava: aparelhos que já dispararam no aparecimento atual.
    fired: HashSet<String>,
    /// Último snapshot recebido; transições são computadas contra ele.
    last: Vec<AdbDevice>,
    have_baseline: bool,
}

/// Estado compartilhado do F5-T11: preferência + aparelhos conhecidos + trava.
#[derive(Default)]
pub struct AutoConnectState {
    enabled: AtomicBool,
    inner: Mutex<Inner>,
    sink: Mutex<Option<Arc<dyn AutoConnectSink>>>,
}

impl AutoConnectState {
    pub fn new() -> Self {
        Self::default()
    }

    /// Comando `set_usb_auto_connect`: liga/desliga a preferência.
    pub fn set_enabled(&self, enabled: bool) {
        self.enabled.store(enabled, Ordering::Release);
    }

    pub fn is_enabled(&self) -> bool {
        self.enabled.load(Ordering::Acquire)
    }

    pub fn set_sink(&self, sink: Arc<dyn AutoConnectSink>) {
        *self
            .sink
            .lock()
            .unwrap_or_else(|poison| poison.into_inner()) = Some(sink);
    }

    /// Chamado no sucesso do `adb_connect` (F5-T03): grava o aparelho como
    /// conhecido (hash do serial, nunca o serial em claro).
    pub fn remember(&self, serial: &str) {
        self.inner().known.insert(serial_hash(serial));
    }

    /// Computa as transições entre o último snapshot e o novo. Devolve o
    /// serial curto do aparelho que deve disparar o fluxo (no máximo um por
    /// snapshot — o servidor só aceita um celular por vez) e consome sua trava.
    /// Condições: preferência ligada, aparelho conhecido, transição para
    /// `device` (ausente ou não-`device` no snapshot anterior) e ainda não
    /// disparado neste aparecimento. A trava é liberada quando o aparelho
    /// deixa de estar `device` (rearme para o próximo aparecimento).
    pub fn observe(&self, devices: &[AdbDevice]) -> Option<String> {
        let mut inner = self.inner();
        if !self.is_enabled() {
            // Mantém a baseline atualizada mesmo desligado: ligar no meio não
            // deve disparar com transição velha.
            inner.have_baseline = true;
            inner.last = devices.to_vec();
            return None;
        }
        if !inner.have_baseline {
            inner.have_baseline = true;
            inner.last = devices.to_vec();
            return None;
        }
        let mut trigger: Option<String> = None;
        for device in devices {
            if trigger.is_some() {
                break; // no máximo uma tentativa por snapshot
            }
            if device.state != DeviceState::Device {
                continue;
            }
            let was_device = inner
                .last
                .iter()
                .any(|d| d.serial == device.serial && d.state == DeviceState::Device);
            if was_device {
                continue; // já estava: não é transição
            }
            let hash = serial_hash(&device.serial);
            if inner.known.contains(&hash) && inner.fired.insert(hash) {
                trigger = Some(device.serial_short.clone());
            }
        }
        // Rearme: esquece a trava dos aparelhos que não estão mais `device`
        // (saíram, offline, unauthorized) — o próximo aparecimento dispara.
        inner.fired.retain(|hash| {
            devices
                .iter()
                .any(|d| d.state == DeviceState::Device && serial_hash(&d.serial) == *hash)
        });
        inner.last = devices.to_vec();
        trigger
    }

    fn inner(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner
            .lock()
            .unwrap_or_else(|poison| poison.into_inner())
    }
}

/// Observador do tracker: encaminha cada snapshot a [`AutoConnectState::observe`]
/// e emite `usb-auto-connect` quando o fluxo deve disparar.
pub struct AutoConnectObserver {
    state: Arc<AutoConnectState>,
}

impl AutoConnectObserver {
    pub fn new(state: Arc<AutoConnectState>) -> Self {
        Self { state }
    }
}

impl DeviceObserver for AutoConnectObserver {
    fn on_devices(&self, devices: &[AdbDevice]) {
        let Some(serial_short) = self.state.observe(devices) else {
            return;
        };
        tracing::debug!(short = %serial_short, code = "usb_auto_connect", "usb_auto_connect_trigger");
        let sink = self
            .state
            .sink
            .lock()
            .unwrap_or_else(|poison| poison.into_inner())
            .clone();
        match sink {
            Some(sink) => sink.emit_auto_connect(&AutoConnectEvent { serial_short }),
            None => tracing::warn!(code = "usb_auto_connect_no_sink", "usb_auto_connect"),
        }
    }
}

/// Roda vários observadores em ordem de registro (o tracker tem um único slot
/// de observador; o lifecycle do F5-T05 continua primeiro).
pub struct CompositeObserver(Vec<Arc<dyn DeviceObserver>>);

impl CompositeObserver {
    pub fn new(observers: Vec<Arc<dyn DeviceObserver>>) -> Self {
        Self(observers)
    }
}

impl DeviceObserver for CompositeObserver {
    fn on_devices(&self, devices: &[AdbDevice]) {
        for observer in &self.0 {
            observer.on_devices(devices);
        }
    }
}

#[cfg(test)]
#[path = "auto_connect_tests.rs"]
mod tests;
