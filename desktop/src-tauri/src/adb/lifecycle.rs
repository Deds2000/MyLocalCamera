//! F5-T05 — ciclo de vida do `reverse` e vários aparelhos.
//!
//! Cada aparelho conectado tem um `reverse` registrado ([`ReverseRegistry`],
//! em memória com o serial completo). `add`/`remove`/`take_all` são
//! idempotentes; `reverse --remove` tem timeout de 5 s e falha é registrada
//! sem travar — nunca `kill-server` (o servidor do usuário é sagrado).
//!
//! Ligação com o tracker (cartão, passo 2): aparelho registrado que passa a
//! ausente/`offline`/`unauthorized` é marcado `Reconnecting` (evento
//! `usb-lifecycle` para a UI); se não voltar como `device` dentro de
//! [`REMOVAL_DEADLINE`], sai do registro como `Removed`. O `reverse` some com
//! o transporte, mas o registro local também.
//!
//! Sessão: o servidor aceita um celular por vez, então basta guardar a sessão
//! **atual**; um `SessionEnded` de sessão substituída (velha) não limpa nada.
//!
//! **Privacidade:** o serial completo fica só em memória; eventos e logs usam
//! `serial_short`.

use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use serde::Serialize;

use crate::adb::connect::{AdbRunner, ConnectPlan, RealAdbRunner, STEP_TIMEOUT, StepResult};
use crate::adb::devices::{AdbDevice, DeviceObserver, DeviceState, serial_short};

/// Prazo de "aparelho removido" depois que o aparelho deixa de ser `device`
/// (cartão F5-T05, passo 2).
pub const REMOVAL_DEADLINE: Duration = Duration::from_secs(10);

/// Tempo total do `remove_all` no encerramento do app (cartão F5-T05, passo 4).
pub const EXIT_BUDGET: Duration = Duration::from_secs(5);

/// Estado público da entrada (evento `usb-lifecycle`, serializados em snake_case).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum LifecycleState {
    /// Aparelho conectado (reverse registrado).
    Registered,
    /// Aparelho ausente/offline/unauthorized: a UI mostra "Reconectando".
    Reconnecting,
    /// Não voltou no prazo: a UI mostra "Aparelho removido" (entrada sai do registro).
    Removed,
}

/// Payload do evento `usb-lifecycle` (sem serial completo).
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LifecycleEvent {
    pub serial_short: String,
    pub state: LifecycleState,
}

/// Saída de eventos para fora do registro; o sink de produção usa o `AppHandle`.
pub trait LifecycleSink: Send + Sync {
    fn emit_lifecycle(&self, event: &LifecycleEvent);
}

/// Sink de produção: emite `usb-lifecycle` para o frontend.
pub struct AppLifecycleSink(pub tauri::AppHandle);

impl LifecycleSink for AppLifecycleSink {
    fn emit_lifecycle(&self, event: &LifecycleEvent) {
        use tauri::Emitter;
        let _ = self.0.emit("usb-lifecycle", event);
    }
}

/// Entrada do registro: o `reverse` de um aparelho (o serial completo é a
/// chave do mapa; `mark_gen`/`marked_at` são internos do timer de remoção;
/// `reverse_gen` identifica a conexão dona do `reverse` atual — a limpeza de
/// `SessionEnded` só remove se a geração ainda coincidir, para não derrubar o
/// `reverse` de uma conexão mais nova, cartão F5-T05 passo 3).
#[derive(Clone, Debug)]
pub struct ReverseEntry {
    pub port: u16,
    pub state: LifecycleState,
    /// Geração da marca "Reconectando": timer velho que acordar depois de uma
    /// marca nova (ou do retorno do aparelho) não faz nada.
    pub(crate) mark_gen: u64,
    pub(crate) marked_at: Option<Instant>,
    /// Geração da conexão dona do `reverse` (incrementa a cada `add`).
    pub(crate) reverse_gen: u64,
}

/// Alvo de limpeza de fim de sessão com a geração do `reverse` no momento do
/// `SessionEnded` (ver [`ReverseEntry::reverse_gen`]).
#[derive(Clone, Debug)]
pub struct ReverseTarget {
    pub serial: String,
    pub port: u16,
    pub reverse_gen: u64,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poison| poison.into_inner())
}

pub struct ReverseRegistry {
    inner: Mutex<HashMap<String, ReverseEntry>>,
    sink: Mutex<Option<Arc<dyn LifecycleSink>>>,
    /// Sessão ativa no momento (o servidor aceita uma por vez).
    current_session: Mutex<Option<String>>,
    deadline: Mutex<Duration>,
}

impl Default for ReverseRegistry {
    fn default() -> Self {
        Self {
            inner: Mutex::new(HashMap::new()),
            sink: Mutex::new(None),
            current_session: Mutex::new(None),
            deadline: Mutex::new(REMOVAL_DEADLINE),
        }
    }
}

impl ReverseRegistry {
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    pub fn set_sink(&self, sink: Arc<dyn LifecycleSink>) {
        *lock(&self.sink) = Some(sink);
    }

    /// Encurta o prazo de "aparelho removido" (apenas testes; produção usa
    /// [`REMOVAL_DEADLINE`]).
    pub fn set_deadline(&self, deadline: Duration) {
        *lock(&self.deadline) = deadline;
    }

    fn emit(&self, serial: &str, state: LifecycleState) {
        if let Some(sink) = lock(&self.sink).clone() {
            sink.emit_lifecycle(&LifecycleEvent {
                serial_short: serial_short(serial),
                state,
            });
        }
    }

    /// Registra o `reverse` do aparelho (idempotente: substitui a entrada do
    /// mesmo serial, incrementando `reverse_gen`). Emite `registered` para a
    /// UI limpar fantasmas antigos.
    pub fn add(&self, serial: &str, port: u16) {
        {
            let mut inner = lock(&self.inner);
            let next_gen = inner
                .get(serial)
                .map(|e| e.reverse_gen.wrapping_add(1))
                .unwrap_or(0);
            inner.insert(
                serial.to_owned(),
                ReverseEntry {
                    port,
                    state: LifecycleState::Registered,
                    mark_gen: 0,
                    marked_at: None,
                    reverse_gen: next_gen,
                },
            );
        }
        self.emit(serial, LifecycleState::Registered);
    }

    /// Remoção idempotente e silenciosa (troca de aparelho, falha pós-reverse,
    /// encerramento). O `Removed` da UI é só para aparelho que sumiu do
    /// tracker, não para limpeza explícita.
    pub fn remove(&self, serial: &str) -> Option<ReverseEntry> {
        lock(&self.inner).remove(serial)
    }

    /// Tira do registro as entradas dos **outros** aparelhos (cartão F5-T05,
    /// passo 3: conectar B com A ativo desconecta A antes — o chamador remove
    /// o `reverse` de A com o adb antes de conectar B).
    pub fn take_others(&self, serial: &str) -> Vec<(String, u16)> {
        let mut inner = lock(&self.inner);
        let others: Vec<(String, u16)> = inner
            .iter()
            .filter(|(s, _)| s.as_str() != serial)
            .map(|(s, e)| (s.clone(), e.port))
            .collect();
        for (s, _) in &others {
            inner.remove(s);
        }
        others
    }

    /// Tira todas as entradas (encerramento do app); idempotente: a segunda
    /// chamada vem vazia.
    pub fn take_all(&self) -> Vec<(String, u16)> {
        lock(&self.inner)
            .drain()
            .map(|(serial, entry)| (serial, entry.port))
            .collect()
    }

    /// Quantidade de entradas registradas (testes/diagnóstico; não destrutivo).
    pub fn entry_count(&self) -> usize {
        lock(&self.inner).len()
    }

    /// Marca a sessão ativa (pump de eventos, `SessionStarted`).
    pub fn note_session_started(&self, session_id: &str) {
        *lock(&self.current_session) = Some(session_id.to_owned());
    }

    /// `SessionEnded`: se a sessão era a atual, devolve as entradas cujo
    /// `reverse` deve sair, com a geração capturada agora (a limpeza só
    /// remove se a geração ainda coincidir — ver [`Self::remove_session_reverses`]).
    /// As entradas ficam no registro para o marcador de "Reconectando". Um
    /// `SessionEnded` de sessão já substituída devolve `None` (não limpa a
    /// sessão nova).
    pub fn session_ended(&self, session_id: &str) -> Option<Vec<ReverseTarget>> {
        let mut current = lock(&self.current_session);
        if current.as_deref() != Some(session_id) {
            return None;
        }
        *current = None;
        drop(current);
        Some(
            lock(&self.inner)
                .iter()
                .map(|(s, e)| ReverseTarget {
                    serial: s.clone(),
                    port: e.port,
                    reverse_gen: e.reverse_gen,
                })
                .collect(),
        )
    }

    /// Limpeza de `SessionEnded`: remove o `reverse` de cada alvo cujo
    /// `reverse_gen` ainda coincide com o registro (conexão mais nova substituiu
    /// a entrada → pulado, cartão F5-T05 passo 3). Falha é registrada (serial
    /// curto) sem travar; nunca `kill-server`. Janela residal: entre a
    /// checagem de geração e o `adb` decorrem < 0,5 s — uma conexão nova nesse
    /// ínterim é substituída no passo seguinte do próprio fluxo de connect.
    pub fn remove_session_reverses(&self, targets: &[ReverseTarget], adb: Option<&Path>) {
        let Some(adb) = adb else {
            if !targets.is_empty() {
                tracing::debug!(
                    count = targets.len(),
                    code = "adb_absent",
                    "usb_reverse_cleanup_skipped"
                );
            }
            return;
        };
        let runner = RealAdbRunner::new(adb, HashMap::new());
        let mut failures = 0;
        for target in targets {
            {
                let inner = lock(&self.inner);
                if target_is_stale(&inner, target) {
                    continue;
                }
            }
            let plan = ConnectPlan::new(target.serial.clone(), target.port, String::new());
            if !matches!(
                runner.run(&plan.reverse_remove_args(), STEP_TIMEOUT),
                StepResult::Ok
            ) {
                failures += 1;
                tracing::debug!(
                    code = "reverse_remove_failed",
                    short = %serial_short(&target.serial),
                    "usb_reverse_cleanup"
                );
            }
        }
        if failures > 0 {
            tracing::debug!(
                code = "reverse_session_cleanup_failed",
                "usb_reverse_cleanup"
            );
        }
    }

    /// Observação do tracker (via [`LifecycleObserver`]): transições dos
    /// aparelhos registrados entre `device` e ausente/offline/unauthorized.
    pub fn on_devices_arc(self: &Arc<Self>, devices: &[AdbDevice]) {
        let deadline = *lock(&self.deadline);
        let mut pending: Vec<LifecycleEvent> = Vec::new();
        let mut timers: Vec<(String, u64)> = Vec::new();
        {
            let mut inner = lock(&self.inner);
            for (serial, entry) in inner.iter_mut() {
                let ready = devices
                    .iter()
                    .any(|d| d.serial == *serial && d.state == DeviceState::Device);
                match (ready, entry.state) {
                    (true, LifecycleState::Reconnecting) => {
                        entry.state = LifecycleState::Registered;
                        entry.marked_at = None;
                        pending.push(LifecycleEvent {
                            serial_short: serial_short(serial),
                            state: LifecycleState::Registered,
                        });
                    }
                    (false, LifecycleState::Registered) => {
                        entry.state = LifecycleState::Reconnecting;
                        entry.mark_gen = entry.mark_gen.wrapping_add(1);
                        entry.marked_at = Some(Instant::now());
                        timers.push((serial.clone(), entry.mark_gen));
                        pending.push(LifecycleEvent {
                            serial_short: serial_short(serial),
                            state: LifecycleState::Reconnecting,
                        });
                    }
                    _ => {}
                }
            }
        }
        for (serial, generation) in timers {
            let registry = Arc::clone(self);
            let spawned = thread::Builder::new()
                .name("usb-removal".to_owned())
                .spawn(move || {
                    thread::sleep(deadline);
                    registry.finish_removal(&serial, generation);
                });
            if spawned.is_err() {
                tracing::warn!(code = "removal_timer_spawn_failed", "usb_lifecycle");
            }
        }
        if let Some(sink) = lock(&self.sink).clone() {
            for event in pending {
                sink.emit_lifecycle(&event);
            }
        }
    }

    /// Fim do timer de "aparelho removido": só remove se a marca ainda vale
    /// (mesma geração e estado `Reconnecting`); aparelho que voltou cancela.
    fn finish_removal(&self, serial: &str, generation: u64) {
        let mut inner = lock(&self.inner);
        let stale = match inner.get(serial) {
            None => true,
            Some(entry) => {
                entry.state != LifecycleState::Reconnecting || entry.mark_gen != generation
            }
        };
        if stale {
            return;
        }
        inner.remove(serial);
        drop(inner);
        self.emit(serial, LifecycleState::Removed);
    }

    /// Remove os `reverse` dos alvos (fim de sessão / troca de aparelho).
    /// Falha é registrada (serial curto) sem travar; nunca `kill-server`.
    pub fn remove_reverses_for(&self, targets: &[(String, u16)], adb: Option<&Path>) {
        let Some(adb) = adb else {
            if !targets.is_empty() {
                tracing::debug!(
                    count = targets.len(),
                    code = "adb_absent",
                    "usb_reverse_cleanup_skipped"
                );
            }
            return;
        };
        remove_targets_with(
            &RealAdbRunner::new(adb, HashMap::new()),
            targets,
            EXIT_BUDGET,
        );
    }

    /// Encerramento do app (cartão F5-T05, passo 4): tira todas as entradas e
    /// remove seus `reverse` com prazo total de [`EXIT_BUDGET`]; idempotente.
    pub fn remove_all_at_exit(&self, adb: Option<&Path>) {
        let targets = self.take_all();
        if targets.is_empty() {
            return;
        }
        self.remove_reverses_for(&targets, adb);
    }
}

/// Executa `reverse --remove` de cada alvo compartilhando `budget`; devolve a
/// contagem de falhas (registrada, sem travar o chamador).
fn remove_targets_with(
    runner: &impl AdbRunner,
    targets: &[(String, u16)],
    budget: Duration,
) -> usize {
    let start = Instant::now();
    let mut failures = 0;
    for (serial, port) in targets {
        let remaining = budget.saturating_sub(start.elapsed());
        if remaining.is_zero() {
            tracing::debug!(
                code = "reverse_cleanup_budget_exceeded",
                "usb_reverse_cleanup"
            );
            break;
        }
        let plan = ConnectPlan::new(serial.clone(), *port, String::new());
        match runner.run(&plan.reverse_remove_args(), remaining.min(STEP_TIMEOUT)) {
            StepResult::Ok => {}
            _ => {
                failures += 1;
                tracing::debug!(
                    code = "reverse_remove_failed",
                    short = %serial_short(serial),
                    "usb_reverse_cleanup"
                );
            }
        }
    }
    failures
}

/// Alvo velho: a entrada saiu do registro (remoção/troca já trataram o
/// `reverse`) ou uma conexão mais nova a substituiu (`reverse_gen` difere).
fn target_is_stale(inner: &HashMap<String, ReverseEntry>, target: &ReverseTarget) -> bool {
    match inner.get(&target.serial) {
        None => true,
        Some(entry) => entry.reverse_gen != target.reverse_gen,
    }
}

/// Adaptador do tracker: [`DeviceObserver`] só tem `&self`, mas o timer de
/// "aparelho removido" precisa de `Arc<Self>`.
pub struct LifecycleObserver(pub Arc<ReverseRegistry>);

impl DeviceObserver for LifecycleObserver {
    fn on_devices(&self, devices: &[AdbDevice]) {
        self.0.on_devices_arc(devices);
    }
}

#[cfg(test)]
#[path = "lifecycle_tests.rs"]
mod tests;
