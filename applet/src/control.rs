use crate::i18n::{message, tr, trf};
use serde_json::{Value, json};
use std::{path::PathBuf, process::Stdio, time::Duration};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
pub fn home() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default()
}

pub fn data_home() -> PathBuf {
    std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join(".local/share"))
}

// SCREEN_NARRATOR_BACKEND (development) or the installed copy.
pub fn bridge_script() -> PathBuf {
    std::env::var_os("SCREEN_NARRATOR_BACKEND")
        .map(PathBuf::from)
        .unwrap_or_else(|| data_home().join("maprisma-narrator/backend"))
        .join("bridge.py")
}

// Entry points of earlier releases (the simple-reader launcher, the ocrvox.service drop-in) get
// the runtime receipt check when the applet or the tray starts: setup_backend.py --migrate with the
// system Python, standard library only; it starts nothing (the bridge runs it before every request too).
pub fn migrate_command() -> (PathBuf, Vec<std::ffi::OsString>) {
    let script = bridge_script().with_file_name("setup_backend.py");
    (
        PathBuf::from("/usr/bin/python3"),
        vec!["-I".into(), "-B".into(), script.into_os_string(), "--migrate".into()],
    )
}

pub async fn migrate() {
    let (python, args) = migrate_command();
    let child = tokio::process::Command::new(python)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::inherit())
        .kill_on_drop(true)
        .spawn();
    if let Ok(mut child) = child {
        let _ = tokio::time::timeout(Duration::from_secs(120), child.wait()).await;
    }
}

pub fn runtime() -> PathBuf {
    use std::os::unix::fs::MetadataExt;
    std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            // This user's runtime folder (the owner of our own /proc entry), never a fixed uid.
            let uid = std::fs::metadata("/proc/self").map_or(u32::MAX, |m| m.uid());
            PathBuf::from(format!("/run/user/{uid}"))
        })
        .join("kindle-reader")
}

pub fn sibling(name: &str) -> PathBuf {
    std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(|dir| dir.join(name)))
        .filter(|p| p.is_file())
        .unwrap_or_else(|| name.into())
}

// ------------------------------------------------------------------------- reader

// One request through the bridge (one JSON line in, one out): the reader's full state, or {error}.
pub async fn request(payload: Value) -> Value {
    let run = async {
        let mut child = tokio::process::Command::new("python3")
            .arg(bridge_script())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()
            .map_err(|e| e.to_string())?;
        if let Some(mut stdin) = child.stdin.take() {
            stdin
                .write_all(format!("{payload}\n").as_bytes())
                .await
                .map_err(|e| e.to_string())?;
        }
        let out = child.wait_with_output().await.map_err(|e| e.to_string())?;
        let text = String::from_utf8_lossy(&out.stdout);
        serde_json::from_str::<Value>(text.trim().lines().last().unwrap_or("{}"))
            .map_err(|e| e.to_string())
    };
    // Setup and installs return at once (they run on their own); the rest answers quickly.
    match tokio::time::timeout(Duration::from_secs(60), run).await {
        Ok(Ok(state)) => state,
        Ok(Err(error)) => json!({ "error": error }),
        Err(_) => json!({ "error": tr("The reader did not answer.") }),
    }
}

// The light poll ({enabled, paused, status}) straight on the reader's socket, so nothing is
// started while the reader is off. None when the reader does not run.
pub async fn watch() -> Option<Value> {
    let ask = async {
        let mut stream = tokio::net::UnixStream::connect(runtime().join("control.sock"))
            .await
            .ok()?;
        stream.write_all(b"{\"command\": \"watch\"}\n").await.ok()?;
        let mut line = String::new();
        BufReader::new(stream).read_line(&mut line).await.ok()?;
        serde_json::from_str(&line).ok()
    };
    tokio::time::timeout(Duration::from_secs(2), ask)
        .await
        .ok()
        .flatten()
}

/// Status lines and errors (they can carry file names, endpoints and server replies) as plain
/// text for places that render markup: the KDE tray tooltip and notification bodies.
pub fn plain_text(text: &str) -> String {
    let spaced: String = text
        .chars()
        .map(|c| {
            if matches!(c, '<' | '>' | '&') || c.is_control() {
                ' '
            } else {
                c
            }
        })
        .collect();
    spaced
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .take(300)
        .collect()
}

pub fn flag(state: &Value, key: &str) -> bool {
    state.get(key).and_then(Value::as_bool) == Some(true)
}

pub fn string<'a>(state: &'a Value, key: &str) -> &'a str {
    state.get(key).and_then(Value::as_str).unwrap_or("")
}

pub struct Step {
    pub text: String,
    pub label: String,
    pub payload: Option<Value>,
}

// The first thing standing in the way of reading, with the one button that does it.
pub fn next_step(state: &Value) -> Option<Step> {
    let settings = state.get("settings").unwrap_or(&Value::Null);
    let language = settings
        .get("language")
        .and_then(Value::as_str)
        .unwrap_or("en");
    let phase = string(state, "setup_phase");
    if flag(state, "setup_busy") {
        let text = Some(string(state, "setup_message"))
            .filter(|m| !m.is_empty())
            .map(tr).unwrap_or(tr("Setting up…"));
        return Some(Step {
            text: message(text),
            label: if phase == "packages" {
                String::new()
            } else {
                tr("Cancel").into()
            },
            payload: Some(json!({ "command": "cancel-setup" })),
        });
    }
    let missing: Vec<&str> = state
        .get("missing_packages")
        .and_then(Value::as_array)
        .map(|a| a.iter().filter_map(Value::as_str).collect())
        .unwrap_or_default();
    if state.get("backend_ready").and_then(Value::as_bool) == Some(false) || !missing.is_empty() {
        let payload = Some(json!({ "command": "setup", "language": language }));
        if phase == "error" || phase == "cancelled" {
            return Some(Step {
                text: message(string(state, "setup_message")),
                label: tr("Retry setup").into(),
                payload,
            });
        }
        let extra = if missing.is_empty() {
            String::new()
        } else {
            trf(" It installs {0}.", &[&missing.join(", ")])
        };
        return Some(Step {
            text: format!("{}{extra}", tr("Maprisma Narrator needs its reader, a voice and text recognition.")),
            label: tr("Set up automatically").into(),
            payload,
        });
    }
    let failed = state
        .get("checks")
        .and_then(Value::as_array)
        .and_then(|checks| {
            checks
                .iter()
                .find(|c| c.get("ok").and_then(Value::as_bool) != Some(true))
        })?;
    if flag(state, "enabled") {
        return None;
    }
    let problem = message(string(failed, "problem"));
    let fix = failed
        .get("fixes")
        .and_then(Value::as_array)
        .and_then(|fixes| {
            fixes
                .iter()
                .find(|f| f.get("command").is_some() || f.get("settings").is_some())
        });
    let Some(fix) = fix else {
        return Some(Step {
            text: problem,
            label: tr("Settings…").into(),
            payload: None,
        });
    };
    let payload = match fix.get("command").and_then(Value::as_str) {
        Some(command) => {
            let mut payload = json!({ "command": command });
            if let (Some(map), Some(args)) = (
                payload.as_object_mut(),
                fix.get("args").and_then(Value::as_object),
            ) {
                map.extend(args.clone());
            }
            payload
        }
        None => {
            json!({ "command": "configure", "settings": fix.get("settings").cloned().unwrap_or(Value::Null) })
        }
    };
    Some(Step {
        text: problem,
        label: message(string(fix, "label")),
        payload: Some(payload),
    })
}

pub async fn run_desktop_service() {
    loop {
        let child = tokio::process::Command::new(sibling("maprisma-narrator-desktop"))
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::inherit())
            .kill_on_drop(true)
            .spawn();
        if let Ok(mut child) = child {
            let _ = child.wait().await;
        }
        tokio::time::sleep(Duration::from_secs(5)).await;
    }
}
