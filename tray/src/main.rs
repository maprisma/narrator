#[path = "../../translations/i18n.rs"]
mod i18n;
use i18n::{message, tr};
// KDE StatusNotifierItem: left click (Activate) opens the settings window, or closes it when it is
// in front (`maprisma-narrator --toggle`); middle click (SecondaryActivate) pauses or resumes; the
// menu (DBusMenu) has Start, Pause/Resume, Stop and Settings.
// Shared with the applet, which uses all of it; the tray only a part.
#[allow(dead_code)]
#[path = "../../applet/src/control.rs"]
mod control;
use maprisma_kit_tray::{Event, Look, MenuItem, Status, Tray};
use serde_json::{Value, json};
use std::time::Duration;
const NAME: &str = "com.maprisma.Narrator.Tray";
/// The bar icon when idle: a name of its own (the playing/paused states keep the theme's names).
const ICON: &str = "io.github.ubruckhaus.CosmicMaprismaNarrator-symbolic";
/// The headphones in the theme accent while reading: every Maprisma bar icon is "on" in this
/// one colour (class ColorScheme-Highlight; Maprisma Shell tints -active-symbolic green).
const ICON_ACTIVE: &str = "io.github.ubruckhaus.CosmicMaprismaNarrator-active-symbolic";

/// Reading: green headphones; paused: the pause sign; idle: white headphones.
fn icon_for(state: &Value) -> &'static str {
    if control::flag(state, "paused") {
        "media-playback-pause"
    } else if control::flag(state, "enabled") {
        ICON_ACTIVE
    } else {
        ICON
    }
}
#[derive(Clone, Debug, PartialEq)]
struct Entry {
    id: i32,
    label: String,
    enabled: bool,
    action: Option<Value>,
}
/// The settings window's command line: the icon's click toggles it, Settings… opens (or raises) it.
fn window_args(payload: &Value) -> Option<&'static [&'static str]> {
    match payload.get("window").and_then(Value::as_str)? {
        "toggle" => Some(&["--toggle"]),
        _ => Some(&[]),
    }
}
/// Starts the settings window and reaps it when it ends (a `--toggle` ends at once), on the
/// tray's one thread.
fn open_window(args: &[&str]) {
    if let Ok(mut child) = tokio::process::Command::new(control::sibling("maprisma-narrator"))
        .args(args)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn()
    {
        tokio::spawn(async move {
            let _ = child.wait().await;
        });
    }
}
fn model(s: &Value) -> Vec<Entry> {
    // The reader (Start; or Pause/Resume and Stop while reading) and Settings.
    let enabled = control::flag(s, "enabled");
    let paused = control::flag(s, "paused");
    let ready = !control::flag(s, "setup_busy")
        && s.get("backend_ready")
            .and_then(Value::as_bool)
            .unwrap_or(false)
        && s.get("missing_packages")
            .and_then(Value::as_array)
            .is_none_or(|a| a.is_empty());
    let mut rows: Vec<(i32, String, bool, Option<Value>)> = if !enabled {
        vec![(1, tr("Start").into(), ready, Some(json!({"command":"on"})))]
    } else {
        let pause = if paused { tr("Resume") } else { tr("Pause") };
        vec![
            (2, pause.into(), true, Some(json!({"command":"pause"}))),
            (3, tr("Stop").into(), true, Some(json!({"command":"off"}))),
            (4, tr("Next page").into(), true, Some(json!({"command":"next-page"}))),
            (5, tr("Previous page").into(), true, Some(json!({"command":"prev-page"}))),
        ]
    };
    rows.push((9, tr("Settings…").into(), true, Some(json!({"window":"open"}))));
    rows.into_iter()
        .map(|(id, label, enabled, action)| Entry {
            id,
            label,
            enabled,
            action,
        })
        .collect()
}
/// The menu as the shared tray shows it (the entries' actions stay in [model]).
fn menu_of(rows: &[Entry]) -> MenuItem {
    MenuItem::root(rows.iter().map(|e| MenuItem::item(e.id, e.label.clone()).enabled(e.enabled)).collect())
}
/// Everything the tray shows for this reader state: reading is `NeedsAttention` (with the same
/// icon as attention icon), the tooltip the reader's status line as plain text.
fn look_of(s: &Value) -> Look {
    let icon = icon_for(s);
    Look {
        id: NAME.into(),
        title: tr("Maprisma Narrator").into(),
        status: if control::flag(s, "enabled") { Status::NeedsAttention } else { Status::Active },
        icon_name: icon.into(),
        attention_icon_name: icon.into(),
        tooltip_icon: ICON.into(),
        tooltip_title: tr("Maprisma Narrator").into(),
        tooltip_body: s["status"]
            .as_str()
            .map(|t| control::plain_text(&message(t)))
            .unwrap_or_else(|| tr("Reader unavailable").into()),
        menu: menu_of(&model(s)),
        ..Default::default()
    }
}
/// What a click or the menu asks for, for the reader state shown: left click toggles the
/// window, middle click pauses, a menu entry its action (enabled ones only), the menu opening
/// the full status.
fn payload_of(event: Event, s: &Value) -> Option<Value> {
    match event {
        Event::Activate { .. } => Some(json!({"window":"toggle"})),
        Event::SecondaryActivate { .. } => Some(json!({"command":"pause"})),
        Event::Menu(id) => model(s).into_iter().find(|e| e.id == id && e.enabled).and_then(|e| e.action),
        Event::MenuOpened(_) => Some(json!({"command":"status"})),
        _ => None,
    }
}
/// After a [Event::MenuOpened]: the openings queued right behind it are the same one (one
/// status request for a burst). Returns the first other queued event.
fn after_opened(mut next: impl FnMut() -> Option<Event>) -> Option<Event> {
    loop {
        match next()? {
            Event::MenuOpened(_) => continue,
            other => return Some(other),
        }
    }
}
async fn update(tray: &Tray, value: &mut Value, mut next: Value) {
    next["_interface_language"] = json!(i18n::language());
    if *value == next {
        return;
    }
    *value = next;
    let look = look_of(value);
    let _ = tray.update(|l| *l = look).await;
}
/// Opens the window, or asks the reader and shows its answer.
async fn handle(tray: &Tray, value: &mut Value, payload: Value) {
    if let Some(args) = window_args(&payload) {
        open_window(args);
    } else {
        let next = control::request(payload).await;
        if let Some(e) = next["error"].as_str() {
            eprintln!("[Maprisma Narrator] {e}");
        } else {
            update(tray, value, next).await;
        }
    }
}
#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut value = json!({});
    // One tray per session: a second one ends here (with no second helper). Registered now and
    // whenever a StatusNotifierWatcher (re)appears (Plasma or the shell restarted).
    let Some((tray, mut events)) = maprisma_kit_tray::start(NAME, look_of(&value)).await? else {
        return Ok(());
    };
    tokio::spawn(control::migrate());
    tokio::spawn(control::run_desktop_service());
    let mut timer = tokio::time::interval(Duration::from_secs(1));
    loop {
        tokio::select! {
            Some(event) = events.recv() => {
                let mut next = Some(event);
                while let Some(event) = next.take() {
                    if let Event::MenuOpened(_) = event {
                        // Openings queued together: one status request.
                        next = after_opened(|| events.try_recv().ok());
                    }
                    if let Some(payload) = payload_of(event, &value) {
                        handle(&tray, &mut value, payload).await;
                    }
                }
            }
            _ = timer.tick() => {
                // Also refresh labels when the language file changes while the reader is off.
                let snapshot = value.clone();
                update(&tray, &mut value, snapshot).await;
                // While setup runs, the full status every tick (its progress, readiness
                // and errors), as the COSMIC applet does while its popup is open.
                if control::flag(&value, "setup_busy") {
                    handle(&tray, &mut value, json!({"command":"status"})).await;
                } else if let Some(next) = control::watch().await {
                    let mut merged = value.clone();
                    if let (Some(a), Some(b)) = (merged.as_object_mut(), next.as_object()) {
                        a.extend(b.clone());
                    }
                    update(&tray, &mut value, merged).await;
                }
            }
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn tooltip_status_is_plain_text() {
        assert_eq!(
            control::plain_text(&message("Reading <b>x</b> &amp;")),
            "Reading b x /b amp;"
        );
    }
    #[test]
    fn menu_actions() {
        let row = |v: Value| model(&v);
        let off = row(json!({"enabled":false,"backend_ready":true}));
        assert_eq!(off.len(), 2);
        assert_eq!(off[0].label, tr("Start"));
        assert!(off[0].enabled);
        assert_eq!(off[0].action, Some(json!({"command":"on"})));
        assert!(!row(json!({"enabled":false,"backend_ready":false}))[0].enabled);
        // Reading: Pause, Stop, Next page, Previous page (and Settings).
        let reading = row(json!({"enabled":true,"paused":false,"backend_ready":true}));
        assert_eq!(reading.len(), 5);
        assert_eq!(reading[0].label, tr("Pause"));
        assert_eq!(reading[0].action, Some(json!({"command":"pause"})));
        assert_eq!(reading[1].label, tr("Stop"));
        assert_eq!(reading[1].action, Some(json!({"command":"off"})));
        assert_eq!(reading[2].label, tr("Next page"));
        assert_eq!(reading[2].action, Some(json!({"command":"next-page"})));
        assert_eq!(reading[3].label, tr("Previous page"));
        assert_eq!(reading[3].action, Some(json!({"command":"prev-page"})));
        let paused = row(json!({"enabled":true,"paused":true,"backend_ready":true}));
        assert_eq!(paused[0].label, tr("Resume"));
        assert_eq!(paused[0].action, Some(json!({"command":"pause"})));
        assert_eq!(paused[1].action, Some(json!({"command":"off"})));
        let settings = off.last().unwrap();
        assert_eq!(settings.id, 9);
        assert_eq!(settings.label, tr("Settings…"));
        assert_eq!(settings.action, Some(json!({"window":"open"})));
        let ids: Vec<i32> = reading.iter().map(|e| e.id).collect();
        assert_eq!(ids, [2, 3, 4, 5, 9]);
    }

    #[test]
    fn bar_icon_is_green_while_reading() {
        assert_eq!(icon_for(&json!({"enabled":true,"paused":false})), ICON_ACTIVE);
        assert_eq!(icon_for(&json!({"enabled":true,"paused":true})), "media-playback-pause");
        assert_eq!(icon_for(&json!({"enabled":false})), ICON);
        assert_eq!(icon_for(&Value::Null), ICON);
        let svg = include_str!("../../data/icons/io.github.ubruckhaus.CosmicMaprismaNarrator-active-symbolic.svg");
        assert!(svg.contains(r#"class="ColorScheme-Highlight""#) && !svg.contains("ColorScheme-Text"));
        let install = include_str!("../../install.sh");
        assert!(install.contains("CosmicMaprismaNarrator-active-symbolic"));
    }

    #[test]
    fn startup_migration_runs_setup_backend_with_the_system_python() {
        let (python, args) = control::migrate_command();
        assert_eq!(python, std::path::PathBuf::from("/usr/bin/python3"));
        assert_eq!(&args[..2], &["-I", "-B"]);
        assert_eq!(std::path::Path::new(&args[2]), control::bridge_script().with_file_name("setup_backend.py"));
        assert_eq!(args[3], "--migrate");
        assert!(include_str!("main.rs").contains("tokio::spawn(control::migrate());"));
        assert!(include_str!("../../applet/src/main.rs").contains("Task::perform(migrate(),"));
    }

    #[test]
    fn window_requests() {
        assert_eq!(window_args(&json!({"window":"toggle"})), Some(&["--toggle"][..]));
        assert_eq!(window_args(&json!({"window":"open"})), Some(&[][..]));
        assert_eq!(window_args(&json!({"command":"toggle"})), None);
    }

    #[test]
    fn left_click_toggles_the_window_middle_click_pauses() {
        let s = json!({});
        assert_eq!(payload_of(Event::Activate { x: 0, y: 0 }, &s), Some(json!({"window":"toggle"})));
        assert_eq!(payload_of(Event::SecondaryActivate { x: 0, y: 0 }, &s), Some(json!({"command":"pause"})));
        assert_eq!(payload_of(Event::Scroll { delta: 1, orientation: "vertical".into() }, &s), None);
    }

    #[test]
    fn settings_entry_opens_the_window() {
        let s = json!({"enabled":false,"backend_ready":true});
        assert_eq!(payload_of(Event::Menu(9), &s), Some(json!({"window":"open"})));
        assert_eq!(payload_of(Event::Menu(1), &s), Some(json!({"command":"on"})));
        // A disabled Start and unknown ids do nothing.
        assert_eq!(payload_of(Event::Menu(1), &json!({"enabled":false,"backend_ready":false})), None);
        assert_eq!(payload_of(Event::Menu(2), &s), None);
    }

    #[test]
    fn opening_the_menu_asks_for_the_full_status() {
        // The menu's Start depends on backend_ready, which only the full status carries.
        assert_eq!(payload_of(Event::MenuOpened(0), &json!({})), Some(json!({"command":"status"})));
        assert_eq!(payload_of(Event::MenuOpened(9), &json!({})), Some(json!({"command":"status"})));
        assert_eq!(payload_of(Event::MenuClosed(0), &json!({})), None);
    }

    #[test]
    fn openings_queued_together_ask_once() {
        let mut queue = vec![Event::MenuOpened(0), Event::MenuOpened(0), Event::Menu(9), Event::MenuOpened(0)].into_iter();
        // The burst is skipped up to the click, which still runs; the later opening stays queued.
        assert_eq!(after_opened(|| queue.next()), Some(Event::Menu(9)));
        assert_eq!(queue.next(), Some(Event::MenuOpened(0)));
        assert_eq!(after_opened(|| None), None);
    }

    #[test]
    fn reading_entries_send_their_commands() {
        let reading = json!({"enabled":true,"paused":false,"backend_ready":true});
        assert_eq!(payload_of(Event::Menu(2), &reading), Some(json!({"command":"pause"})));
        assert_eq!(payload_of(Event::Menu(3), &reading), Some(json!({"command":"off"})));
        assert_eq!(payload_of(Event::Menu(4), &reading), Some(json!({"command":"next-page"})));
        assert_eq!(payload_of(Event::Menu(5), &reading), Some(json!({"command":"prev-page"})));
        assert_eq!(payload_of(Event::Menu(1), &reading), None, "no Start while reading");
        assert_eq!(payload_of(Event::Menu(9), &reading), Some(json!({"window":"open"})));
    }

    #[test]
    fn paused_shows_the_pause_sign_and_still_needs_attention() {
        let l = look_of(&json!({"enabled":true,"paused":true,"backend_ready":true}));
        assert_eq!((l.status, l.icon_name.as_str(), l.attention_icon_name.as_str()), (Status::NeedsAttention, "media-playback-pause", "media-playback-pause"));
        assert_eq!((l.tooltip_icon.as_str(), l.tooltip_title.as_str()), (ICON, tr("Maprisma Narrator")));
        assert_eq!(l.menu.find(2).unwrap().label, tr("Resume"));
    }

    #[test]
    fn the_shared_menu_and_look_mirror_the_reader() {
        let reading = json!({"enabled":true,"paused":false,"backend_ready":true,"status":"Reading <b>x</b>"});
        let l = look_of(&reading);
        let rows = model(&reading);
        assert_eq!(l.menu.children.len(), rows.len());
        for (shown, row) in l.menu.children.iter().zip(&rows) {
            assert_eq!((shown.id, shown.label.as_str(), shown.enabled), (row.id, row.label.as_str(), row.enabled));
            assert_eq!(shown.kind, maprisma_kit_tray::Kind::Normal);
        }
        assert_eq!((l.id.as_str(), l.title.as_str()), (NAME, tr("Maprisma Narrator")));
        assert_eq!((l.status, l.icon_name.as_str(), l.attention_icon_name.as_str()), (Status::NeedsAttention, ICON_ACTIVE, ICON_ACTIVE));
        assert_eq!((l.tooltip_icon.as_str(), l.tooltip_body.as_str()), (ICON, control::plain_text(&message("Reading <b>x</b>")).as_str()));
        assert_eq!(l.icon_theme_path, "");
        let idle = look_of(&json!({}));
        assert_eq!((idle.status, idle.icon_name.as_str()), (Status::Active, ICON));
        assert_eq!(idle.tooltip_body, tr("Reader unavailable"));
        assert!(!idle.menu.find(1).unwrap().enabled, "Start waits for the full status");
    }
}
