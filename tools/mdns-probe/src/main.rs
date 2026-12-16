//! `mdns-probe`: cliente mDNS de teste (F5-T06/T07/T08).
//!
//! Procura um tipo de serviço (padrão `_localcamera._tcp.local.`), coleta as instâncias
//! resolvidas durante um prazo e imprime um JSON com instância, hostname, IP(s), porta e o
//! TXT (lista branca `v,id,name,port`). Sai com código 0 quando encontra o que se pede.
//!
//! Uso:
//! ```text
//! mdns-probe [--type <svc>] [--timeout <s>] [--port <daemon_port>]
//!            [--expect-id <pcId>] [--json <caminho>]
//! ```
//! `--port` usa um daemon em porta mDNS alternativa (testes no mesmo host, sem conflito
//! com o mDNS do sistema); anunciante e probe precisam da mesma porta para se enxergar.

use std::time::{Duration, Instant};

use mdns_sd::{ServiceDaemon, ServiceEvent};
use serde_json::{json, Value};

const DEFAULT_TYPE: &str = "_localcamera._tcp.local.";

struct Args {
    service_type: String,
    timeout: Duration,
    daemon_port: Option<u16>,
    expect_id: Option<String>,
    json_out: Option<String>,
}

fn parse_args() -> Args {
    let argv: Vec<String> = std::env::args().skip(1).collect();
    let mut args = Args {
        service_type: DEFAULT_TYPE.to_owned(),
        timeout: Duration::from_secs(5),
        daemon_port: None,
        expect_id: None,
        json_out: None,
    };
    let mut i = 0;
    while i < argv.len() {
        let next = |args: &[String], i: &mut usize| -> Option<String> {
            *i += 1;
            args.get(*i).cloned()
        };
        match argv[i].as_str() {
            "--type" => {
                if let Some(v) = next(&argv, &mut i) {
                    args.service_type = v;
                }
            }
            "--timeout" => {
                if let Some(v) = next(&argv, &mut i) {
                    args.timeout = Duration::from_secs(v.parse().unwrap_or(5));
                }
            }
            "--port" => {
                if let Some(v) = next(&argv, &mut i) {
                    args.daemon_port = v.parse().ok();
                }
            }
            "--expect-id" => {
                if let Some(v) = next(&argv, &mut i) {
                    args.expect_id = Some(v);
                }
            }
            "--json" => {
                if let Some(v) = next(&argv, &mut i) {
                    args.json_out = Some(v);
                }
            }
            _ => {}
        }
        i += 1;
    }
    args
}

fn txt_field(info: &mdns_sd::ResolvedService, key: &str) -> Value {
    match info.get_property_val_str(key) {
        Some(value) => Value::String(value.to_owned()),
        None => Value::Null,
    }
}

fn main() {
    let args = parse_args();
    let daemon = if let Some(port) = args.daemon_port {
        ServiceDaemon::new_with_port(port)
    } else {
        ServiceDaemon::new()
    };
    let daemon = match daemon {
        Ok(daemon) => daemon,
        Err(error) => {
            eprintln!("mdns-probe: falha ao criar daemon: {error}");
            std::process::exit(2);
        }
    };
    let receiver = match daemon.browse(&args.service_type) {
        Ok(receiver) => receiver,
        Err(error) => {
            eprintln!("mdns-probe: falha no browse: {error}");
            std::process::exit(2);
        }
    };

    let mut found: Vec<Value> = Vec::new();
    let mut matched = false;
    let deadline = Instant::now() + args.timeout;
    while Instant::now() < deadline {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            break;
        }
        match receiver.recv_timeout(remaining) {
            Ok(ServiceEvent::ServiceResolved(info)) => {
                let id = info.get_property_val_str("id").map(str::to_owned);
                let entry = json!({
                    "fullname": info.get_fullname(),
                    "instance": mdns_sd::instance_name_unescaped(info.get_fullname()),
                    "hostname": info.get_hostname(),
                    "port": info.get_port(),
                    "addresses": info.get_addresses().iter().map(|ip| ip.to_string()).collect::<Vec<_>>(),
                    "txt": {
                        "v": txt_field(&info, "v"),
                        "id": txt_field(&info, "id"),
                        "name": txt_field(&info, "name"),
                        "port": txt_field(&info, "port"),
                    },
                });
                if let Some(expect) = &args.expect_id {
                    if id.as_deref() == Some(expect.as_str()) {
                        matched = true;
                    }
                }
                found.push(entry);
            }
            Ok(_) => {}
            Err(_) => break,
        }
    }

    let _ = daemon.stop_browse(&args.service_type);
    let _ = daemon.shutdown();

    let hit = matched || (args.expect_id.is_none() && !found.is_empty());
    let result = json!({
        "serviceType": args.service_type,
        "expectId": args.expect_id,
        "matched": hit,
        "count": found.len(),
        "services": found,
    });
    let text = serde_json::to_string_pretty(&result).unwrap_or_else(|_| "{}".to_owned());
    if let Some(path) = &args.json_out {
        if let Err(error) = std::fs::write(path, &text) {
            eprintln!("mdns-probe: falha ao gravar JSON: {error}");
        }
    }
    println!("{text}");
    std::process::exit(if hit { 0 } else { 1 });
}
