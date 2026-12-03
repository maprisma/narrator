// Maprisma Narrator's desktop side on COSMIC. The reader's helper (cosmic_desktop.py) calls
// this D-Bus service for the focused window, screenshots, an area to drag and page-turn
// keys; it is the same interface the GNOME extension offered, so the reader is unchanged.
// It also draws the passage highlight (highlight.json) over the book window.
//
// The panel applet starts it and starts it again if it ends. Screenshots and keys are only
// given while reading is on and only to the installed reader's helper, and a screenshot
// only goes into the reader's private runtime folder. Tools: grim (screenshots), slurp
// (area) and wtype (keys).

mod hypr;
mod kde;
mod wayland;

use std::fs::OpenOptions;
use std::io::{BufWriter, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use cosmic_client_toolkit::sctk::reexports::calloop::channel::Sender;
use serde_json::Value;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::process::Command as Process;
use tokio::sync::oneshot;
use wayland::{Command, Shared, Snapshot};
use zbus::message::Header;
use zbus::{Connection, interface};

const NAME: &str = "com.maprisma.Narrator.Desktop";
const PATH: &str = "/com/maprisma/Narrator/Desktop";
// How long a page-turn key may wait for the book window to take the focus it lends.
const FOCUS_WAIT: Duration = Duration::from_millis(500);
const FOCUS_SETTLE: Duration = Duration::from_millis(40);
const FOCUS_SETTLE_FOCUSED: Duration = Duration::from_millis(70);
const POST_KEY_WAIT: Duration = Duration::from_millis(80);
const POST_KEY_WAIT_FOCUSED: Duration = Duration::from_millis(100);
const TOOL_TIMEOUT: Duration = Duration::from_secs(5);
const SELECT_TIMEOUT: Duration = Duration::from_secs(90);

fn valid_keysym(key: &str) -> bool {
    !key.is_empty()
        && key.len() <= 32
        && key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
}

fn home() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default()
}

fn capture_file() -> PathBuf {
    wayland::runtime_dir().join("window.png")
}

// $XDG_DATA_HOME when it is an absolute path, else ~/.local/share (where install.sh puts
// Maprisma Narrator's own files).
fn data_home_from(xdg: Option<std::ffi::OsString>, home: &Path) -> PathBuf {
    match xdg.map(PathBuf::from) {
        Some(p) if p.is_absolute() => p,
        _ => home.join(".local/share"),
    }
}

fn data_home() -> PathBuf {
    data_home_from(std::env::var_os("XDG_DATA_HOME"), &home())
}

// The reader's desktop helper. The reader's runtime keeps the Omarchy plugin's fixed folder
// ~/.local/share/kindle-reader (setup_backend.py, the ocrvox unit's %h/.local/share), whatever
// XDG_DATA_HOME says, so the caller check must look there too.
fn helper_in(home: &Path) -> PathBuf {
    home.join(".local/share/kindle-reader/app/cosmic_desktop.py")
}

fn helper() -> PathBuf {
    helper_in(&home())
}

// "X,Y WxH" (slurp's and grim's format).
fn geometry(text: &str) -> Option<(i32, i32, i32, i32)> {
    let (at, size) = text.split_once(' ')?;
    let (x, y) = at.split_once(',')?;
    let (w, h) = size.split_once('x')?;
    let (x, y, w, h) = (
        x.parse().ok()?,
        y.parse().ok()?,
        w.parse::<i32>().ok()?,
        h.parse::<i32>().ok()?,
    );
    (w > 0 && h > 0).then_some((x, y, w, h))
}

// The reader's light poll: is reading on?
async fn reading() -> bool {
    let ask = async {
        let socket = wayland::runtime_dir().join("control.sock");
        let mut stream = tokio::net::UnixStream::connect(socket).await.ok()?;
        stream.write_all(b"{\"command\": \"watch\"}\n").await.ok()?;
        let mut line = String::new();
        BufReader::new(stream).read_line(&mut line).await.ok()?;
        let state: Value = serde_json::from_str(&line).ok()?;
        Some(state.get("enabled").and_then(Value::as_bool) == Some(true))
    };
    tokio::time::timeout(Duration::from_secs(2), ask)
        .await
        .ok()
        .flatten()
        .unwrap_or(false)
}

fn proc_text(pid: u32, file: &str) -> Option<String> {
    std::fs::read(format!("/proc/{pid}/{file}"))
        .ok()
        .map(|b| String::from_utf8_lossy(&b).into_owned())
}

// The reader's interpreter: the venv's python, as the kernel shows it (/proc/<pid>/exe is
// the resolved binary).
fn reader_python_in(home: &Path) -> PathBuf {
    home.join(".local/share/kindle-reader/venv/bin/python")
}

fn in_path(name: &str) -> Option<PathBuf> {
    std::env::split_paths(&std::env::var_os("PATH")?)
        .map(|dir| dir.join(name))
        .find(|p| p.is_file())
}

// What the caller check needs to know of one process.
struct Caller {
    uid: u32,
    ppid: u32,
    exe: PathBuf,
    // argv[1], resolved (only an absolute path counts).
    script: Option<PathBuf>,
}

fn ppid_of(status: &str) -> Option<u32> {
    status
        .lines()
        .find_map(|l| l.strip_prefix("PPid:"))?
        .trim()
        .parse()
        .ok()
}

fn caller(pid: u32) -> Option<Caller> {
    use std::os::unix::fs::MetadataExt;
    let uid = std::fs::metadata(format!("/proc/{pid}")).ok()?.uid();
    let exe = std::fs::read_link(format!("/proc/{pid}/exe")).ok()?;
    let ppid = ppid_of(&proc_text(pid, "status")?)?;
    let script = proc_text(pid, "cmdline")?
        .split('\0')
        .nth(1)
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .and_then(|p| p.canonicalize().ok());
    Some(Caller { uid, ppid, exe, script })
}

// The installed reader's helper of this user calls through busctl: the caller is the busctl
// binary, its parent the reader venv's python running the installed cosmic_desktop.py, both
// owned by us. Checked on the processes' real binaries, not on their (writable) argv[0].
fn is_reader_call(
    busctl: &Caller,
    parent: &Caller,
    uid: u32,
    busctl_exe: &Path,
    python: &Path,
    helper: &Path,
) -> bool {
    busctl.uid == uid
        && parent.uid == uid
        && busctl.exe == busctl_exe
        && parent.exe == python
        && parent.script.as_deref() == Some(helper)
}

async fn from_reader(connection: &Connection, header: &Header<'_>) -> bool {
    let Some(sender) = header.sender() else {
        return false;
    };
    let Ok(dbus) = zbus::fdo::DBusProxy::new(connection).await else {
        return false;
    };
    let Ok(pid) = dbus
        .get_connection_unix_process_id(sender.clone().into())
        .await
    else {
        return false;
    };
    let check = || -> Option<bool> {
        let busctl = caller(pid)?;
        let parent = caller(busctl.ppid)?;
        Some(is_reader_call(
            &busctl,
            &parent,
            unsafe { libc::geteuid() },
            &in_path("busctl")?.canonicalize().ok()?,
            &reader_python_in(&home()).canonicalize().ok()?,
            &helper().canonicalize().ok()?,
        ))
    };
    check().unwrap_or(false)
}

async fn tool(argv: &[&str], timeout: Duration) -> Option<Vec<u8>> {
    let child = Process::new(argv[0])
        .args(&argv[1..])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true)
        .output();
    match tokio::time::timeout(timeout, child).await {
        Ok(Ok(out)) if out.status.success() => Some(out.stdout),
        Ok(Ok(out)) => {
            eprintln!(
                "[Maprisma Narrator] {} failed: {}",
                argv[0],
                String::from_utf8_lossy(&out.stderr).trim()
            );
            None
        }
        Ok(Err(error)) => {
            eprintln!("[Maprisma Narrator] {} could not run: {error}", argv[0]);
            None
        }
        Err(_) => {
            eprintln!("[Maprisma Narrator] {} took too long", argv[0]);
            None
        }
    }
}

// A binary PPM (grim -t ppm): width, height, RGB bytes.
fn parse_ppm(data: &[u8]) -> Option<(usize, usize, &[u8])> {
    let mut fields = Vec::new();
    let mut at = 0;
    while fields.len() < 4 {
        while at < data.len() && data[at].is_ascii_whitespace() {
            at += 1;
        }
        if data.get(at) == Some(&b'#') {
            while at < data.len() && data[at] != b'\n' {
                at += 1;
            }
            continue;
        }
        let start = at;
        while at < data.len() && !data[at].is_ascii_whitespace() {
            at += 1;
        }
        fields.push(std::str::from_utf8(&data[start..at]).ok()?);
    }
    if fields[0] != "P6" || fields[3] != "255" {
        return None;
    }
    let (width, height): (usize, usize) = (fields[1].parse().ok()?, fields[2].parse().ok()?);
    let start = at.checked_add(1)?;
    let end = width.checked_mul(height)?.checked_mul(3)?.checked_add(start)?;
    let pixels = data.get(start..end)?;
    Some((width, height, pixels))
}

// Written to a new private temp file beside the target (never through a symlink, never
// into an existing file) and renamed over it.
fn write_png(path: &Path, width: usize, height: usize, rgb: &[u8]) -> std::io::Result<()> {
    static COUNTER: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
    let name = path.file_name().ok_or(std::io::ErrorKind::InvalidInput)?;
    let temp = path.with_file_name(format!(
        ".{}.{}.{}.tmp",
        name.to_string_lossy(),
        std::process::id(),
        COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    ));
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .custom_flags(libc::O_NOFOLLOW)
        .mode(0o600)
        .open(&temp)?;
    let written = (|| {
        let mut encoder = png::Encoder::new(BufWriter::new(file), width as u32, height as u32);
        encoder.set_color(png::ColorType::Rgb);
        encoder.set_depth(png::BitDepth::Eight);
        let mut writer = encoder.write_header().map_err(std::io::Error::other)?;
        writer
            .write_image_data(rgb)
            .map_err(std::io::Error::other)?;
        writer.finish().map_err(std::io::Error::other)?;
        std::fs::rename(&temp, path)
    })();
    if written.is_err() {
        let _ = std::fs::remove_file(&temp);
    }
    written
}

struct Desktop {
    shared: Shared,
    kde: Option<kde::Kde>,
    hypr: Option<hypr::Hypr>,
    commands: Mutex<Sender<Command>>,
}

impl Desktop {
    fn snapshot<T>(&self, f: impl FnOnce(&Snapshot) -> T) -> T {
        f(&self.shared.lock().unwrap_or_else(|e| e.into_inner()))
    }

    fn send(&self, command: Command) {
        if let Ok(sender) = self.commands.lock() {
            let _ = sender.send(command);
        }
    }

    async fn hide(&self, hidden: bool) {
        let (done, wait) = oneshot::channel();
        self.send(Command::Hide(hidden, done));
        let _ = tokio::time::timeout(Duration::from_millis(500), wait).await;
        if hidden {
            // Let the compositor draw a frame without the boxes.
            tokio::time::sleep(Duration::from_millis(60)).await;
        }
    }

    fn shown(&self, address: &str) -> bool {
        self.snapshot(|s| s.find(address).is_some_and(|w| w.shown))
    }

    fn focused(&self) -> Option<String> {
        self.snapshot(|s| s.focused().map(|w| w.address.clone()))
    }

    async fn capture_area(&self, area: &str, path: &Path) -> bool {
        self.hide(true).await;
        let ok = if let Some(kde) = &self.kde {
            match kde.capture(None, geometry(area).unwrap()).await {
                Ok((w, h, rgb)) => write_png(path, w, h, &rgb).is_ok(),
                Err(e) => {
                    eprintln!("[Maprisma Narrator] ScreenShot2: {e}");
                    false
                }
            }
        } else {
            tool(&["grim", "-g", area, &path.to_string_lossy()], TOOL_TIMEOUT)
                .await
                .is_some()
        };
        self.hide(false).await;
        ok
    }

    // Part of one window from the window's own picture: windows over it or the focus
    // elsewhere do not matter.
    async fn crop_window(
        &self,
        address: &str,
        area: (i32, i32, i32, i32),
        path: &Path,
    ) -> Result<(), String> {
        let window = self
            .snapshot(|s| s.find(address).cloned())
            .ok_or(format!("window {address} is gone"))?;
        if !window.shown {
            return Err(format!("window {address} is not on screen"));
        }
        // Hyprland (0.57+) captures one window through ext-image-copy-capture by its
        // stableId, like COSMIC by its identifier: the highlight overlay is not in that
        // picture, so it need not be hidden (hiding it on every scan made it blink).
        // Without that, the window's part of the screen with the overlay hidden.
        let hypr_picture = match (&self.hypr, &window.capture_id) {
            (Some(_), Some(id)) => tool(&["grim", "-t", "ppm", "-T", id, "-"], TOOL_TIMEOUT).await,
            _ => None,
        };
        if self.hypr.is_some() && hypr_picture.is_none() {
            let (x, y, w, h) = area;
            // In i64: no wrap with extreme geometry.
            let (wx, wy) = (i64::from(window.at.0), i64::from(window.at.1));
            let inside = x >= window.at.0
                && y >= window.at.1
                && i64::from(x) + i64::from(w) <= wx + i64::from(window.size.0)
                && i64::from(y) + i64::from(h) <= wy + i64::from(window.size.1);
            if !inside {
                return Err(format!("{x},{y} {w}x{h} is outside window {address}"));
            }
            return if self.capture_area(&format!("{x},{y} {w}x{h}"), path).await {
                Ok(())
            } else {
                Err("screen capture failed".into())
            };
        }
        let kde_picture;
        let cosmic_picture;
        let (width, height, pixels) = if let Some(picture) = &hypr_picture {
            parse_ppm(picture).ok_or("grim gave no picture")?
        } else if let Some(kde) = &self.kde {
            kde_picture = kde.capture(Some(address), area).await?;
            (kde_picture.0, kde_picture.1, kde_picture.2.as_slice())
        } else {
            cosmic_picture = tool(&["grim", "-t", "ppm", "-T", address, "-"], TOOL_TIMEOUT)
                .await
                .ok_or("window could not be captured")?;
            parse_ppm(&cosmic_picture).ok_or("grim gave no picture")?
        };
        // The picture is the window at its own scale; a picture larger than the window's
        // frame on both sides has a border (shadows) around it, split evenly.
        let scale = width as f64 / window.size.0.max(1) as f64;
        let scale_y = height as f64 / window.size.1.max(1) as f64;
        let scale = scale.min(scale_y).max(0.01);
        let pad_x = ((width as f64 - window.size.0 as f64 * scale) / 2.0).max(0.0);
        let pad_y = ((height as f64 - window.size.1 as f64 * scale) / 2.0).max(0.0);
        let (x, y, w, h) = area;
        let left = ((i64::from(x) - i64::from(window.at.0)) as f64 * scale + pad_x)
            .round()
            .clamp(0.0, width as f64) as usize;
        let top = ((i64::from(y) - i64::from(window.at.1)) as f64 * scale + pad_y)
            .round()
            .clamp(0.0, height as f64) as usize;
        let right = ((i64::from(x) + i64::from(w) - i64::from(window.at.0)) as f64 * scale + pad_x)
            .round()
            .clamp(0.0, width as f64) as usize;
        let bottom = ((i64::from(y) + i64::from(h) - i64::from(window.at.1)) as f64 * scale + pad_y)
            .round()
            .clamp(0.0, height as f64) as usize;
        if right <= left || bottom <= top {
            return Err(format!("{x},{y} {w}x{h} is outside window {address}"));
        }
        let mut crop = Vec::with_capacity((right - left) * (bottom - top) * 3);
        for row in top..bottom {
            crop.extend_from_slice(&pixels[(row * width + left) * 3..(row * width + right) * 3]);
        }
        write_png(path, right - left, bottom - top, &crop).map_err(|e| e.to_string())
    }

    async fn deliver_key(
        &self,
        connection: &Connection,
        header: &Header<'_>,
        address: &str,
        key: &str,
        force_focus: bool,
    ) -> bool {
        if !valid_keysym(key) || !reading().await || !from_reader(connection, header).await {
            return false;
        }
        // On Hyprland the list can be up to 10 s old (event socket gone, a refresh failed):
        // where a key goes is decided on a fresh one, or no key is sent.
        if let Some(hypr) = &self.hypr
            && let Err(e) = hypr.refresh().await
        {
            eprintln!("[Maprisma Narrator] Hyprland: {e}");
            return false;
        }
        if !self.shown(address) {
            return false;
        }
        // Hyprland hands a key to one window directly when force_focus is false.
        // SendKeyFocused skips this path so Chromium/Electron/Wine windows that ignore
        // unfocused send_shortcut still receive real keyboard input safely.
        if !force_focus
            && let Some(hypr) = &self.hypr
        {
            if !reading().await {
                return false;
            }
            match hypr.send_key(address, key).await {
                Ok(()) => return true,
                Err(e) => eprintln!("[Maprisma Narrator] Hyprland key: {e}; trying wtype"),
            }
        }
        let previous = self.focused();
        let lent = previous.as_deref() != Some(address);
        let settle = if force_focus {
            FOCUS_SETTLE_FOCUSED
        } else {
            FOCUS_SETTLE
        };
        let post_wait = if force_focus {
            POST_KEY_WAIT_FOCUSED
        } else {
            POST_KEY_WAIT
        };
        let mut ok = true;
        if lent {
            self.hide(true).await;
            if let Some(kde) = &self.kde {
                let _ = kde.refresh(Some(address)).await;
            } else if let Some(hypr) = &self.hypr {
                if let Err(e) = hypr.activate(address).await {
                    eprintln!("[Maprisma Narrator] Hyprland focus: {e}");
                }
            } else {
                self.send(Command::Activate(address.to_string()));
            }
            let mut waited = Duration::ZERO;
            while self.focused().as_deref() != Some(address) && waited < FOCUS_WAIT {
                tokio::time::sleep(Duration::from_millis(20)).await;
                waited += Duration::from_millis(20);
            }
            if self.focused().as_deref() == Some(address) {
                tokio::time::sleep(settle).await;
            }
        }
        // The waits let reading stop, the book leave the screen or the focus move meanwhile:
        // the focus is checked last, right before the key.
        ok &= self.shown(address)
            && reading().await
            && self.focused().as_deref() == Some(address);
        if ok {
            ok = if self.kde.is_some() {
                let key = key.to_string();
                tokio::task::spawn_blocking(move || kde::send_key(&key))
                    .await
                    .unwrap_or(false)
            } else {
                tool(&["wtype", "-s", "20", "-k", key], TOOL_TIMEOUT)
                    .await
                    .is_some()
            };
        }
        if lent {
            // Let the key reach the book before the focus goes back, and only give it back if
            // nothing else took the focus meanwhile and that window is still on screen.
            tokio::time::sleep(post_wait).await;
            if let Some(previous) = previous
                && self.focused().as_deref() == Some(address)
                && self.shown(&previous)
            {
                if let Some(kde) = &self.kde {
                    let _ = kde.refresh(Some(&previous)).await;
                } else if let Some(hypr) = &self.hypr {
                    let _ = hypr.activate(&previous).await;
                } else {
                    self.send(Command::Activate(previous));
                }
            }
            self.hide(false).await;
        }
        ok
    }
}

#[interface(name = "com.maprisma.Narrator.Desktop")]
impl Desktop {
    fn active_window(&self) -> String {
        self.snapshot(|s| s.focused().map_or("{}".into(), |w| w.json().to_string()))
    }

    // The book window the reader pinned, wherever the focus is; {} once it is closed.
    fn window(&self, address: &str) -> String {
        self.snapshot(|s| {
            s.find(address)
                .map_or("{}".into(), |w| w.json().to_string())
        })
    }

    fn clients(&self) -> String {
        self.snapshot(|s| Value::Array(s.windows.iter().map(|w| w.json()).collect()).to_string())
    }

    async fn capture(
        &self,
        #[zbus(connection)] connection: &Connection,
        #[zbus(header)] header: Header<'_>,
        area: String,
        path: String,
    ) -> bool {
        let file = capture_file();
        if geometry(&area).is_none() || Path::new(&path) != file {
            eprintln!(
                "[Maprisma Narrator] capture refused: not the reader's capture: {area} {path}"
            );
            return false;
        }
        if !reading().await || !from_reader(connection, &header).await {
            eprintln!(
                "[Maprisma Narrator] capture refused: reading is off or not asked by the installed reader"
            );
            return false;
        }
        self.capture_area(&area, &file).await
    }

    async fn capture_window(
        &self,
        #[zbus(connection)] connection: &Connection,
        #[zbus(header)] header: Header<'_>,
        address: String,
        area: String,
        path: String,
    ) -> bool {
        let file = capture_file();
        let Some(area) = geometry(&area).filter(|_| Path::new(&path) == file) else {
            eprintln!(
                "[Maprisma Narrator] window capture refused: not the reader's capture: {area} {path}"
            );
            return false;
        };
        if !reading().await || !from_reader(connection, &header).await {
            eprintln!(
                "[Maprisma Narrator] window capture refused: reading is off or not asked by the installed reader"
            );
            return false;
        }
        match self.crop_window(&address, area, &file).await {
            Ok(()) => true,
            Err(error) => {
                eprintln!("[Maprisma Narrator] window capture failed: {error}");
                false
            }
        }
    }

    // "X,Y WxH" like slurp, or "" when cancelled.
    async fn select_area(
        &self,
        #[zbus(connection)] connection: &Connection,
        #[zbus(header)] header: Header<'_>,
    ) -> String {
        if !from_reader(connection, &header).await {
            return String::new();
        }
        tool(&["slurp"], SELECT_TIMEOUT)
            .await
            .map(|out| String::from_utf8_lossy(&out).trim().to_string())
            .filter(|area| geometry(area).is_some())
            .unwrap_or_default()
    }

    // key: an X keysym name ("Right", "n", "Next") for the book window. On Hyprland this
    // uses send_shortcut directly with no focus flicker; elsewhere the book gets the focus
    // for a moment and the window that had it gets it back. Not for a book on another
    // workspace or minimized.
    async fn send_key(
        &self,
        #[zbus(connection)] connection: &Connection,
        #[zbus(header)] header: Header<'_>,
        address: String,
        key: String,
    ) -> bool {
        self.deliver_key(connection, &header, &address, &key, false)
            .await
    }

    // Same auth/reading/shown checks as SendKey, but skips Hyprland's unfocused
    // send_shortcut and briefly lends focus before sending the key with wtype/KWin,
    // then cleanly restores focus without cursor warping.
    async fn send_key_focused(
        &self,
        #[zbus(connection)] connection: &Connection,
        #[zbus(header)] header: Header<'_>,
        address: String,
        key: String,
    ) -> bool {
        self.deliver_key(connection, &header, &address, &key, true)
            .await
    }

    fn open_settings(&self) {
        open_settings();
    }
}

// The Flutter settings window: next to this program, in the data folder, or on PATH.
fn open_settings() {
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Some(dir) = std::env::current_exe()
        .ok()
        .and_then(|e| e.parent().map(Path::to_path_buf))
    {
        candidates.push(dir.join("maprisma-narrator"));
    }
    candidates.push(data_home().join("maprisma-narrator/settings/maprisma-narrator"));
    let program = candidates
        .into_iter()
        .find(|p| p.is_file())
        .unwrap_or_else(|| "maprisma-narrator".into());
    let _ = std::process::Command::new(program)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn();
}

/// Debug builds only: the installed (release) binary, which KWin lets capture and send keys,
/// offers no command-line way to do either.
#[cfg(debug_assertions)]
/// `maprisma-narrator-desktop --self-test DIR` (KDE): lists the windows through
/// KWin and captures the active window and a screen area through ScreenShot2
/// into DIR/window.png and DIR/area.png, to check the KDE backend and its
/// authorisation (KWin only lets this installed program capture). Sends no keys.
fn self_test(dir: &Path) -> i32 {
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().expect("tokio runtime");
    runtime.block_on(async {
        let report = |ok: bool, what: &str| {
            println!("{} {what}", if ok { "ok  " } else { "FAIL" });
            ok
        };
        let Ok(builder) = zbus::connection::Builder::session() else { return 1 };
        let Ok(connection) = builder.build().await else { return 1 };
        let shared: Shared = Arc::new(Mutex::new(Snapshot::default()));
        let Ok(kde) = kde::Kde::new(connection, shared.clone()).await else { return 1 };
        let listed = kde.refresh(None).await.is_ok();
        let active = shared.lock().ok().and_then(|s| s.focused().cloned());
        let mut ok = report(listed && active.is_some(), "windows from KWin (an active window)");
        if let Some(w) = active {
            let picture = kde.capture(Some(&w.address), (w.at.0, w.at.1, w.size.0, w.size.1)).await;
            ok &= report(
                matches!(&picture, Ok((wd, ht, _)) if *wd > 0 && *ht > 0)
                    && picture.as_ref().is_ok_and(|(wd, ht, rgb)| write_png(&dir.join("window.png"), *wd, *ht, rgb).is_ok()),
                &format!("window capture (ScreenShot2): {}", picture.as_ref().err().cloned().unwrap_or_default()),
            );
        }
        let area = kde.capture(None, (0, 0, 400, 300)).await;
        ok &= report(
            area.as_ref().is_ok_and(|(wd, ht, rgb)| write_png(&dir.join("area.png"), *wd, *ht, rgb).is_ok()),
            &format!("area capture (ScreenShot2): {}", area.as_ref().err().cloned().unwrap_or_default()),
        );
        if ok { 0 } else { 1 }
    })
}

fn main() {
    // Debug builds only (see self_test).
    #[cfg(debug_assertions)]
    {
        let args: Vec<String> = std::env::args().collect();
        if args.len() == 3 && args[1] == "--self-test" {
            std::process::exit(self_test(Path::new(&args[2])));
        }
        // `--self-test-key KEY`: one key to the focused window through KWin's
        // fake input (checks its authorisation); only by hand, for tests.
        if args.len() == 3 && args[1] == "--self-test-key" {
            let ok = kde::send_key(&args[2]);
            println!("{} key {} (fake input)", if ok { "ok  " } else { "FAIL" }, args[2]);
            std::process::exit(if ok { 0 } else { 1 });
        }
    }
    // Ends with the applet that started it, also when the applet is killed (a panel restart):
    // otherwise an old service would keep running beside the new one.
    unsafe {
        libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
    }
    if std::os::unix::process::parent_id() == 1 {
        return;
    }
    let shared: Shared = Arc::new(Mutex::new(Snapshot::default()));
    let (sender, receiver) = wayland::channel();
    let wayland_shared = shared.clone();
    let wayland_thread = std::thread::spawn(move || wayland::run(wayland_shared, receiver));

    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("tokio runtime");
    let result: zbus::Result<()> = runtime.block_on(async {
        let mut waited = Duration::ZERO;
        while !shared.lock().map(|s| s.ready).unwrap_or(true)
            && !wayland_thread.is_finished()
            && waited < Duration::from_secs(5)
        {
            tokio::time::sleep(Duration::from_millis(20)).await;
            waited += Duration::from_millis(20);
        }
        let connection = zbus::connection::Builder::session()?.build().await?;
        // A second service ends with NameTaken (zbus would otherwise queue it).
        connection.request_name_with_flags(NAME, zbus::fdo::RequestNameFlags::DoNotQueue.into()).await?;
        let kde = if kde::enabled() {
            Some(kde::Kde::new(connection.clone(), shared.clone()).await?)
        } else {
            None
        };
        if let Some(kde) = &kde {
            let _ = kde.refresh(None).await;
            tokio::spawn(kde.clone().poll());
        }
        let hypr = hypr::enabled().then(|| hypr::Hypr::new(shared.clone()));
        if let Some(hypr) = &hypr {
            if let Err(e) = hypr.refresh().await {
                eprintln!("[Maprisma Narrator] Hyprland: {e}");
            }
            tokio::spawn(hypr.clone().poll());
        }
        let desktop_kde = kde.clone();
        let desktop = Desktop {
            shared,
            kde,
            hypr,
            commands: Mutex::new(sender),
        };
        connection.object_server().at(PATH, desktop).await?;
        // Serves until the Wayland side ends (the session is over) or it is told
        // to stop (its tray or applet ended): then KWin's watcher script goes too.
        let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()).ok();
        while !wayland_thread.is_finished() {
            let stop = async {
                match term.as_mut() {
                    Some(t) => {
                        t.recv().await;
                    }
                    None => std::future::pending::<()>().await,
                }
            };
            tokio::select! {
                _ = tokio::time::sleep(Duration::from_secs(1)) => {}
                _ = stop => {
                    if let Some(kde) = &desktop_kde {
                        kde.stop_watcher().await;
                    }
                    return Ok(());
                }
            }
        }
        if let Ok(Err(error)) = wayland_thread.join() {
            eprintln!("[Maprisma Narrator] Wayland: {error}");
        }
        if let Some(kde) = &desktop_kde {
            kde.stop_watcher().await;
        }
        Ok(())
    });
    match result {
        Err(zbus::Error::NameTaken) => {
            eprintln!("[Maprisma Narrator] the desktop service runs already")
        }
        Err(error) => eprintln!("[Maprisma Narrator] desktop service: {error}"),
        Ok(()) => {}
    }
    let _ = std::io::stderr().flush();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn data_folders() {
        let home = Path::new("/h");
        assert_eq!(data_home_from(None, home), PathBuf::from("/h/.local/share"));
        assert_eq!(data_home_from(Some("/x/data".into()), home), PathBuf::from("/x/data"));
        assert_eq!(data_home_from(Some("relative".into()), home), PathBuf::from("/h/.local/share"));
        // The reader runtime stays where setup puts it, even with a custom XDG_DATA_HOME.
        assert_eq!(helper_in(home), PathBuf::from("/h/.local/share/kindle-reader/app/cosmic_desktop.py"));
    }

    #[test]
    fn reader_caller_check() {
        let (busctl, python, helper) = (
            Path::new("/usr/bin/busctl"),
            Path::new("/usr/bin/python3.14"),
            Path::new("/h/.local/share/kindle-reader/app/cosmic_desktop.py"),
        );
        let child = |uid, exe: &str| Caller { uid, ppid: 7, exe: exe.into(), script: None };
        let parent = |uid, exe: &str, script: Option<&Path>| Caller {
            uid,
            ppid: 1,
            exe: exe.into(),
            script: script.map(Path::to_path_buf),
        };
        let ok = |c: &Caller, p: &Caller| is_reader_call(c, p, 1000, busctl, python, helper);
        let reader = parent(1000, "/usr/bin/python3.14", Some(helper));
        assert!(ok(&child(1000, "/usr/bin/busctl"), &reader));
        // Another binary named busctl, or another user's busctl.
        assert!(!ok(&child(1000, "/tmp/busctl"), &reader));
        assert!(!ok(&child(1001, "/usr/bin/busctl"), &reader));
        // A parent that only mentions the helper, runs another interpreter, or is not ours.
        let fake = parent(1000, "/usr/bin/python3.14", Some(Path::new("/tmp/x.py")));
        assert!(!ok(&child(1000, "/usr/bin/busctl"), &fake));
        assert!(!ok(&child(1000, "/usr/bin/busctl"), &parent(1000, "/usr/bin/perl", Some(helper))));
        assert!(!ok(&child(1000, "/usr/bin/busctl"), &parent(0, "/usr/bin/python3.14", Some(helper))));
        assert!(!ok(&child(1000, "/usr/bin/busctl"), &parent(1000, "/usr/bin/python3.14", None)));
        assert_eq!(ppid_of("Name:\tbusctl\nPPid:\t4242\nUid:\t1000\n"), Some(4242));
        assert_eq!(ppid_of("Name:\tbusctl\n"), None);
        // The live lookup reads this test process itself.
        let me = caller(std::process::id()).unwrap();
        assert_eq!(me.uid, unsafe { libc::geteuid() });
        assert_eq!(me.exe, std::env::current_exe().unwrap().canonicalize().unwrap());
        assert_eq!(me.ppid, std::os::unix::process::parent_id());
    }

    #[test]
    fn png_is_written_through_a_new_file_never_a_symlink() {
        let dir = std::env::temp_dir().join(format!("narrator-png-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let victim = dir.join("victim");
        std::fs::write(&victim, b"keep").unwrap();
        let target = dir.join("area.png");
        std::os::unix::fs::symlink(&victim, &target).unwrap();
        write_png(&target, 1, 1, &[1, 2, 3]).unwrap();
        // The symlink is replaced by the picture; what it pointed to is untouched.
        assert_eq!(std::fs::read(&victim).unwrap(), b"keep");
        assert!(!std::fs::symlink_metadata(&target).unwrap().file_type().is_symlink());
        assert!(std::fs::read(&target).unwrap().starts_with(b"\x89PNG"));
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 2);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn ppm_sizes_never_overflow() {
        assert_eq!(parse_ppm(b"P6 2 1 255\n123456").map(|(w, h, p)| (w, h, p.len())), Some((2, 1, 6)));
        assert!(parse_ppm(b"P6 2 1 255\n12345").is_none());
        let huge = format!("P6 {} {} 255\nxyz", usize::MAX, usize::MAX);
        assert!(parse_ppm(huge.as_bytes()).is_none());
    }

    #[test]
    fn keysym_validation() {
        for ok in ["Right", "Left", "Next", "Page_Down", "Prior", "Page_Up", "space", "n"] {
            assert!(valid_keysym(ok), "{ok}");
        }
        for bad in ["", "Right; rm -rf /", "a b", "Right\n", "a".repeat(33).as_str()] {
            assert!(!valid_keysym(bad), "{bad}");
        }
    }
}
