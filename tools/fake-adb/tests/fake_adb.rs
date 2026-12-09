use std::process::{Command, Output, Stdio};

fn run(script: &str, args: &[&str]) -> (Output, tempfile::TempDir) {
    let dir = tempfile::tempdir().unwrap();
    let p = dir.path().join("script.json");
    std::fs::write(&p, script).unwrap();
    (call(&p, args), dir)
}
fn call(script: &std::path::Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_fake-adb"))
        .args(args)
        .env("FAKE_ADB_SCRIPT", script)
        .env("FAKE_ADB_LOG", script.with_extension("log"))
        .output()
        .unwrap()
}
fn out(o: &Output) -> String {
    String::from_utf8_lossy(&o.stdout).into_owned()
}

#[test]
fn devices_unauthorized_then_device_sequence() {
    let s = r#"{"rules":[{"args":["devices","-l"],"responses":[
      {"stdout":"List of devices attached\r\nSER1\tunauthorized transport_id:1\r\n\r\n"},
      {"stdout":"List of devices attached\r\nSER1\tdevice model:SM_X transport_id:1\r\n\r\n"}]}]}"#;
    let (a, dir) = run(s, &["devices", "-l"]);
    assert!(out(&a).contains("unauthorized"));
    let p = dir.path().join("script.json");
    assert!(out(&call(&p, &["devices", "-l"])).contains("device model:SM_X"));
    assert!(
        out(&call(&p, &["devices", "-l"])).contains("device model:SM_X"),
        "a última resposta se repete"
    );
}

#[test]
fn echo_args_keeps_uri_with_ampersand_and_spaces_intact() {
    let s = r#"{"rules":[{"args":["-s","SER1","shell","am","start"],"responses":[{"echo_args":true}]}]}"#;
    let uri = "'localcamera://pair?host=1.2.3.4&port=48650&name=Câmera da Sala'";
    let (o, dir) = run(s, &["-s", "SER1", "shell", "am", "start", "-d", uri]);
    let lines: Vec<String> = out(&o).lines().map(String::from).collect();
    assert_eq!(lines.last().unwrap(), uri);
    let log = std::fs::read_to_string(dir.path().join("script.log")).unwrap();
    assert!(log.contains("&port=48650"));
}

#[test]
fn error_exit_codes_and_stderr_are_returned() {
    let s = r#"{"rules":[{"args":["reverse"],"responses":[{"stderr":"adb: error: cannot bind listener\n","exit":1}]}]}"#;
    let (o, _d) = run(s, &["reverse", "tcp:48650", "tcp:48650"]);
    assert_eq!(o.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&o.stderr).contains("cannot bind"));
}

#[test]
fn unknown_command_and_missing_script() {
    let (o, _d) = run(r#"{"rules":[]}"#, &["nope"]);
    assert_eq!(o.status.code(), Some(1));
    let o = Command::new(env!("CARGO_BIN_EXE_fake-adb"))
        .env_remove("FAKE_ADB_SCRIPT")
        .output()
        .unwrap();
    assert_eq!(o.status.code(), Some(2));
}

#[test]
fn hang_is_killable_and_delay_applies() {
    let dir = tempfile::tempdir().unwrap();
    let p = dir.path().join("s.json");
    std::fs::write(
        &p,
        r#"{"rules":[{"args":["wait"],"responses":[{"hang":true}]}]}"#,
    )
    .unwrap();
    let mut child = Command::new(env!("CARGO_BIN_EXE_fake-adb"))
        .arg("wait")
        .env("FAKE_ADB_SCRIPT", &p)
        .stdout(Stdio::null())
        .spawn()
        .unwrap();
    std::thread::sleep(std::time::Duration::from_millis(300));
    assert!(child.try_wait().unwrap().is_none(), "ainda travado");
    child.kill().unwrap();
    child.wait().unwrap();
    std::fs::write(
        &p,
        r#"{"rules":[{"args":["slow"],"responses":[{"delay_ms":200,"stdout":"ok"}]}]}"#,
    )
    .unwrap();
    let t = std::time::Instant::now();
    assert_eq!(out(&call(&p, &["slow"])), "ok");
    assert!(t.elapsed().as_millis() >= 200);
}

#[test]
fn first_matching_rule_wins_and_specific_rule_can_precede() {
    let s = r#"{"rules":[
      {"args":["-s","B","reverse"],"responses":[{"stderr":"more than one device\n","exit":1}]},
      {"args":["-s"],"responses":[{"stdout":"generic"}]}]}"#;
    let (o, d) = run(s, &["-s", "B", "reverse", "x"]);
    assert_eq!(o.status.code(), Some(1));
    assert_eq!(
        out(&call(&d.path().join("script.json"), &["-s", "A", "shell"])),
        "generic"
    );
}

#[test]
fn bundled_scenarios_are_valid_and_cover_the_required_cases() {
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("scenarios");
    let mut names = Vec::new();
    for e in std::fs::read_dir(dir).unwrap() {
        let p = e.unwrap().path();
        let s: fake_adb::Script =
            serde_json::from_str(&std::fs::read_to_string(&p).unwrap()).unwrap();
        assert!(!s.rules.is_empty(), "{p:?}");
        names.push(p.file_stem().unwrap().to_string_lossy().into_owned());
    }
    for need in [
        "device",
        "unauthorized_then_device",
        "offline",
        "two_devices",
        "no_devices",
        "reverse_fails",
        "app_missing",
        "hang",
    ] {
        assert!(names.iter().any(|n| n == need), "falta o cenário {need}");
    }
}
