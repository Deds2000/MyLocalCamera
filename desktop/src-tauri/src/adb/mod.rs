//! ADB no desktop (Fase 5): localização do executável e estado compartilhado.
//!
//! O app nunca baixa o platform-tools (decisão do usuário 2026-12-09) e nunca
//! encerra o servidor ADB do usuário: sem `adb` o estado é `absent` e a UI
//! explica que a instalação é por conta própria.

use std::path::PathBuf;
use std::sync::Mutex;

pub mod auto_connect;
pub mod connect;
pub mod devices;
pub mod lifecycle;
pub mod locate;

/// Caminho do ADB configurado pelo usuário (o frontend reenvia o valor salvo em
/// localStorage na inicialização). `None` = nada configurado.
#[derive(Default)]
pub struct AdbState {
    pub config: Mutex<Option<PathBuf>>,
}
