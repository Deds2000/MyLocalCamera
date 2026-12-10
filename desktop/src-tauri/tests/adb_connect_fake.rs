//! IT-5.01 (Bloco B do F5-T03): o fluxo "Conectar" inteiro contra `fake-adb`
//! e o servidor local real: ordem das chamadas adb, URI literal (com `&`,
//! espaço, acento e `'` no `name`) e sender de teste de `127.0.0.1` na janela
//! USB aprovado **sem diálogo**.
//!
//! Requer `cargo build -p fake-adb` antes (binário do workspace). Mock de
//! lógica: não prova comportamento no aparelho (isso é AT-5.01/AT-5.04).

use std::collections::HashMap;
use std::path::PathBuf;
use std::time::Duration;

use desktop_lib::adb::connect::{ConnectPlan, RealAdbRunner, run_connect_steps};
use lc_protocol::json::{AppInfo, Auth, Caps, DeviceInfo, Hello, ProtocolVersion};
use lc_protocol::{FrameReader, Message};
use lc_server::config::ServerConfig;
use lc_server::events::ServerEvent;
use lc_server::start;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;

/// Prazo das esperas do teste.
const TIMEOUT: Duration = Duration::from_secs(3);

fn fake_adb_path() -> Option<PathBuf> {
    let mut path = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    path.push("../../target/debug");
    path.push(format!("fake-adb{}", std::env::consts::EXE_SUFFIX));
    path.canonicalize().ok()
}

/// Copia o cenário para um diretório temporário único (o contador de chamadas
/// do fake-adb escreve `<roteiro>.state` ao lado do roteiro).
fn temp_scenario(name: &str) -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().expect("tempdir fake-adb");
    let source = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join(format!("../../tools/fake-adb/scenarios/{name}.json"));
    let target = dir.path().join(format!("{name}.json"));
    std::fs::copy(source, &target).expect("copia do cenário");
    (dir, target)
}

/// `HELLO` de pareamento (auth `pair`), versão 1.0 — mesmo formato dos
/// clientes de teste do lc-server.
fn hello_pair(token: &str, device_id: &str) -> Message {
    Message::Hello(Hello {
        protocol: ProtocolVersion { major: 1, minor: 0 },
        app: AppInfo {
            version: "0.0.0-test".to_owned(),
            platform: "android".to_owned(),
        },
        device: DeviceInfo {
            id: device_id.to_owned(),
            name: "Fone de teste".to_owned(),
            model: String::new(),
            android_api: 33,
        },
        auth: Auth::Pair {
            token: token.to_owned(),
        },
        caps: Caps::default(),
    })
}

#[tokio::test]
async fn it_5_01_fluxo_completo_fake_adb_e_janela_aprova_sem_dialogo() {
    let Some(adb) = fake_adb_path() else {
        panic!(
            "IT-5.01 requer `cargo build -p fake-adb` antes (binário não encontrado em target/debug)"
        );
    };
    let (_scenario_dir, script) = temp_scenario("connect_flow");
    let work = tempfile::tempdir().expect("tempdir trabalho");
    let log_path = work.path().join("fake-adb.log");

    // Servidor real local (127.0.0.1, porta efêmera, aprovação padrão).
    let server_dir = tempfile::tempdir().expect("tempdir servidor");
    let mut handle = start(ServerConfig::for_tests(server_dir.path().to_owned(), false))
        .await
        .expect("start servidor");
    let port = match handle.events().recv().await.expect("evento") {
        ServerEvent::Listening { port } => port,
        other => panic!("esperava Listening, veio {other:?}"),
    };
    let (token, pc_id) = {
        let trust = handle.trust();
        let store = trust.lock().unwrap_or_else(|p| p.into_inner());
        (store.pair_token().to_owned(), store.pc_id().to_owned())
    };

    // Passo 1 do fluxo: janela de aprovação USB de 15 s.
    handle.open_usb_window().await;

    // Passo 2-3: reverse + am start via fake-adb (echo_args). A URI usa o
    // mesmo formato do QR (protocolo §4) com `hosts=127.0.0.1` e um `name`
    // cheio de caracteres especiais (percent-encode como na produção).
    let uri = format!(
        "localcamera://connect?v=1&hosts=127.0.0.1&port={port}&token={token}&pc={pc_id}&name=Meu%20PC%20%26%20c%C3%A2mera%20%27x%27"
    );
    let plan = ConnectPlan::new("SERIAL1", port, uri.clone());
    let mut env = HashMap::new();
    env.insert(
        "FAKE_ADB_SCRIPT".to_owned(),
        script.to_string_lossy().into_owned(),
    );
    env.insert(
        "FAKE_ADB_LOG".to_owned(),
        log_path.to_string_lossy().into_owned(),
    );
    assert_eq!(
        run_connect_steps(&RealAdbRunner::new(adb, env), &plan),
        Ok(()),
        "fluxo completo com fake-adb"
    );

    // Ordem exata e URI literal: o `sh` do aparelho recebe a URI como um
    // único argumento quoted; nada de fragmento ou comando extra.
    let calls: Vec<Vec<String>> = std::fs::read_to_string(&log_path)
        .expect("log do fake-adb")
        .lines()
        .map(|line| serde_json::from_str(line).expect("argv json"))
        .collect();
    assert_eq!(calls.len(), 2, "reverse + am start, nada mais: {calls:?}");
    assert_eq!(
        calls[0],
        vec![
            "-s".to_owned(),
            "SERIAL1".to_owned(),
            "reverse".to_owned(),
            format!("tcp:{port}"),
            format!("tcp:{port}"),
        ],
        "ordem: reverse primeiro"
    );
    assert_eq!(
        calls[1],
        vec![
            "-s".to_owned(),
            "SERIAL1".to_owned(),
            "shell".to_owned(),
            "am".to_owned(),
            "start".to_owned(),
            "-a".to_owned(),
            "android.intent.action.VIEW".to_owned(),
            "-d".to_owned(),
            format!("'{uri}'"),
            "com.localcamera.app".to_owned(),
        ],
        "URI literal e quoted como um argumento"
    );

    // Sender de teste de 127.0.0.1 dentro da janela: aceito sem diálogo.
    // (Async: o runtime do teste é current-thread — uma leitura bloqueante
    // travaria o próprio servidor.)
    let mut stream = TcpStream::connect(("127.0.0.1", port))
        .await
        .expect("connect loopback");
    stream
        .write_all(&hello_pair(&token, "dev-usb").encode(0).expect("encode"))
        .await
        .expect("write hello");
    stream.flush().await.expect("flush");
    let mut reader = FrameReader::new();
    let mut buf = [0u8; 64 * 1024];
    let welcome = tokio::time::timeout(TIMEOUT, async {
        loop {
            let n = stream.read(&mut buf).await.expect("read welcome");
            assert!(n > 0, "servidor fechou a conexão antes do WELCOME");
            let frames = reader.push(&buf[..n]).expect("parse de quadros");
            for frame in frames {
                if let Message::Welcome(welcome) = Message::from_frame(&frame).expect("from_frame")
                {
                    return welcome;
                }
            }
        }
    })
    .await
    .expect("WELCOME dentro do prazo");
    assert!(
        welcome.accepted,
        "na janela o pareamento é aceito sem diálogo"
    );
    assert_eq!(
        welcome.device_key.expect("deviceKey (ApproveAlways)").len(),
        64,
        "deviceKey = 256 bits em hex"
    );

    // Eventos: janela aberta e consumida; nenhum `ApprovalRequested`.
    let deadline = tokio::time::Instant::now() + TIMEOUT * 2;
    let mut saw_opened = false;
    let mut saw_closed_used = false;
    while tokio::time::Instant::now() < deadline {
        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        let Ok(Some(event)) = tokio::time::timeout(remaining, handle.events().recv()).await else {
            break;
        };
        match event {
            ServerEvent::UsbWindowOpened => saw_opened = true,
            ServerEvent::UsbWindowClosed { used: true } => saw_closed_used = true,
            ServerEvent::ApprovalRequested(_) => {
                panic!("janela auto-aprova: não deveria haver ApprovalRequested")
            }
            _ => {}
        }
    }
    assert!(saw_opened, "UsbWindowOpened emitido");
    assert!(
        saw_closed_used,
        "UsbWindowClosed {{ used: true }} (janela consumida)"
    );

    handle.shutdown().await;
}
