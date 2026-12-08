#[path = "../../translations/i18n.rs"]
mod i18n;
use i18n::{message, tr, trf};
use maprisma_kit::{corners, look, update, update_ui};
mod shot;
mod skin;
use shot::{Shot, ShotMsg};
use skin::{SKIN_KEY, SKINS, normalize_skin, skin_label, skin_style};
// Maprisma Narrator: the headphones in the panel. Left click opens the menu (again: closes it; Esc
// closes it too)
// (Start / Pause / Stop, what needs setting up, reading area, speed, settings); right
// click starts or stops reading, middle click pauses. An accent-coloured line under the icon while
// reading, yellow while paused.
//
// The reader is a user service (ocrvox.service, set up from the menu); the applet talks
// to it through backend/bridge.py like the GNOME extension did, and keeps the desktop
// service (maprisma-narrator-desktop: windows, screenshots, keys, highlight) running.

use std::process::Stdio;
use std::sync::LazyLock;
use std::time::Duration;

use cosmic::app::{Core, Task};
use cosmic::applet::cosmic_panel_config::PanelAnchor;
use cosmic::applet::{menu_button, padded_control};
use cosmic::iced::platform_specific::shell::wayland::commands::popup::destroy_popup;
use cosmic::iced::widget::{container as iced_container, svg as iced_svg, text as iced_text};
use cosmic::iced::{
    Alignment, Background, Border, Color, Length, Rectangle, Subscription, stream, window,
};
use cosmic::widget::rectangle_tracker::{
    RectangleTracker, RectangleUpdate, rectangle_tracker_subscription,
};
use cosmic::widget::{
    Id, autosize, button, column, container, divider, icon, mouse_area, row, scrollable, slider,
    space, text, toggler,
};
use cosmic::{Element, theme};
use serde_json::{Value, json};

const APP_ID: &str = "io.github.ubruckhaus.CosmicMaprismaNarrator";
const ICON: &str = "io.github.ubruckhaus.CosmicMaprismaNarrator-symbolic";
const MIN_SPEED: f32 = 0.6;
const MAX_SPEED: f32 = 2.0;
const POPUP_WIDTH: f32 = 360.0;
/// F12's folder in ~/Pictures and (as a slug) its file names (the settings window's too).
const SHOT_FOLDER: &str = "Maprisma Narrator";
static AUTOSIZE_ID: LazyLock<Id> = LazyLock::new(|| Id::new("maprisma-narrator-autosize"));

static UPDATE_APP: update::UpdateApp = update::UpdateApp::new(
    "narrator",
    Some("maprisma/narrator"),
    "Maprisma-Narrator",
    env!("CARGO_PKG_VERSION"),
)
.with_tray(true);

struct UpdateState {
    status: update::Status,
    prefs: update::Prefs,
    labels: update_ui::UpdateLabels,
    menu_open: bool,
    progress: Option<update::Progress>,
    busy: bool,
}

impl Default for UpdateState {
    fn default() -> Self {
        Self {
            status: update::load_status(&UPDATE_APP),
            prefs: update::prefs(&UPDATE_APP),
            labels: update_ui::UpdateLabels::default(),
            menu_open: false,
            progress: None,
            busy: false,
        }
    }
}

/// The line under the panel icon: reading in the theme's success colour, paused in its
/// warning colour (the theme accent and yellow).
#[derive(Debug, Clone, Copy, PartialEq)]
enum Line {
    Reading,
    Paused,
}

impl Line {
    fn color(self, theme: &cosmic::Theme) -> Color {
        match self {
            Line::Reading => theme.cosmic().accent_color(),
            Line::Paused => theme.cosmic().warning_color(),
        }
        .into()
    }
}

/// Debug builds only: `MAPRISMA_SHOT_PAGE=settings` opens the popup on the settings page (for
/// screenshots).
fn shot_page_settings() -> bool {
    cfg!(debug_assertions) && std::env::var("MAPRISMA_SHOT_PAGE").as_deref() == Ok("settings")
}

fn main() -> cosmic::iced::Result {
    crate::look::keep_fonts();
    cosmic::applet::run::<Narrator>(())
}

// ------------------------------------------------------------------------- paths

mod control;
use control::*;

fn notify(text: &str) {
    let _ = std::process::Command::new("notify-send")
        .args([
            "--app-name=Maprisma Narrator",
            "-i",
            ICON,
            "--",
            tr("Maprisma Narrator"),
            &plain_text(&message(text)),
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn();
}

// ------------------------------------------------------------------------- widgets

fn dim_text(theme: &cosmic::Theme) -> iced_text::Style {
    let mut color = Color::from(theme.cosmic().on_bg_color());
    color.a = 0.6;
    iced_text::Style {
        color: Some(color),
        ..Default::default()
    }
}

fn lit_svg() -> theme::Svg {
    theme::Svg::custom(|theme: &cosmic::Theme| iced_svg::Style {
        color: Some(theme.cosmic().accent_color().into()),
    })
}

fn fill(line: Line, radius: f32) -> theme::Container<'static> {
    theme::Container::custom(move |theme| iced_container::Style {
        background: Some(Background::Color(line.color(theme))),
        border: Border {
            radius: radius.into(),
            ..Default::default()
        },
        ..Default::default()
    })
}

fn with_alpha(mut color: Color, alpha: f32) -> Color {
    color.a = alpha;
    color
}

fn active_theme(skin: &str, corners_choice: &str) -> Option<cosmic::Theme> {
    if let Some(st) = skin_style(skin) {
        Some(look::theme_from(
            &st.palette(),
            Some(corners::radius(corners_choice, corners::desktop_radius())),
        ))
    } else {
        corners::theme(corners_choice)
    }
}

fn skin_card(skin: &str, sub: bool) -> theme::Container<'static> {
    let style = skin_style(skin);
    theme::Container::custom(move |theme: &cosmic::Theme| {
        let base = Color::from(theme.cosmic().on_bg_color());
        let (bg, border, width) = match style {
            Some(st) if sub => (
                with_alpha(st.bg_tint, 0.22),
                with_alpha(st.border_tint, 0.40),
                1.0,
            ),
            Some(st) => (
                with_alpha(st.bg_tint, 0.28),
                with_alpha(st.border_tint, 0.48),
                st.border_width,
            ),
            None => (with_alpha(base, 0.05), with_alpha(base, 0.12), 1.0),
        };
        iced_container::Style {
            background: Some(Background::Color(bg)),
            border: Border {
                radius: (if sub {
                    corners::now().small
                } else {
                    corners::now().radius
                })
                .into(),
                width,
                color: border,
            },
            ..Default::default()
        }
    })
}

fn skin_pill(skin: &str) -> theme::Container<'static> {
    let style = skin_style(skin);
    theme::Container::custom(move |theme: &cosmic::Theme| {
        let base = Color::from(theme.cosmic().on_bg_color());
        let (bg, border) = match style {
            Some(st) => (
                with_alpha(st.accent, 0.24),
                with_alpha(st.border_tint, 0.48),
            ),
            None => (with_alpha(base, 0.12), Color::TRANSPARENT),
        };
        iced_container::Style {
            background: Some(Background::Color(bg)),
            border: Border {
                radius: corners::now().pill.into(),
                width: 1.0,
                color: border,
            },
            ..Default::default()
        }
    })
}

// ------------------------------------------------------------------------- applet

/// What Esc in a surface of the applet does: the screenshot note goes first (shot.rs skips it),
/// then an open Language / Corners list, then Back from the settings page, then the popup
/// closes; elsewhere (the panel button) nothing.
#[derive(Debug, PartialEq)]
enum Escape {
    Note,
    Menus,
    Back,
    ClosePopup,
    Nothing,
}

fn escape(
    id: window::Id,
    popup: Option<window::Id>,
    note: bool,
    menus: bool,
    settings: bool,
) -> Escape {
    if note {
        Escape::Note
    } else if popup != Some(id) {
        Escape::Nothing
    } else if menus {
        Escape::Menus
    } else if settings {
        Escape::Back
    } else {
        Escape::ClosePopup
    }
}

#[derive(Default)]
struct Narrator {
    core: Core,
    popup: Option<window::Id>,
    rectangle: Rectangle,
    tracker: Option<RectangleTracker<u32>>,
    state: Value, // the full state, while the menu is open
    reading: bool,
    paused: bool,
    speed: Option<f32>, // while the slider is being moved
    busy: bool,         // a request is on its way
    shot: Shot,
    corners: String, // Settings › Corners (corners.rs)
    skin: String,
    screenshot_key: bool,
    /// The settings page (Language, F12, Corners) is shown instead of the menu.
    settings_open: bool,
    language_open: bool,
    corners_open: bool,
    skin_open: bool,
    setting_error: bool,
    update: UpdateState,
    /// settings.json's stamp at the last read (None: never read); the 1 s poll re-reads
    /// the file only when it changed.
    settings_stamp: Option<FileStamp>,
}

/// A file's identity and last change (device, inode, size, mtime in ns); `None` when it is
/// missing. A different stamp means the file was replaced or written since.
type FileStamp = Option<(u64, u64, u64, i128)>;

fn file_stamp(file: &std::path::Path) -> FileStamp {
    use std::os::unix::fs::MetadataExt;
    let m = std::fs::metadata(file).ok()?;
    Some((
        m.dev(),
        m.ino(),
        m.size(),
        i128::from(m.mtime()) * 1_000_000_000 + i128::from(m.mtime_nsec()),
    ))
}

/// App skin, Corners and F12 save a screenshot share the settings window's JSON file.
fn settings_file() -> std::path::PathBuf {
    std::env::var_os("XDG_CONFIG_HOME")
        .filter(|v| !v.is_empty())
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            std::path::PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".config")
        })
        .join("maprisma-narrator/settings.json")
}

fn look_settings() -> (bool, String, String) {
    let saved = std::fs::read_to_string(settings_file())
        .ok()
        .and_then(|s| serde_json::from_str::<Value>(&s).ok())
        .unwrap_or(Value::Null);
    (
        saved.get("screenshot_key").and_then(Value::as_bool) != Some(false),
        corners::normalize(saved.get("corners").and_then(Value::as_str).unwrap_or("")).to_string(),
        normalize_skin(saved.get(SKIN_KEY).and_then(Value::as_str).unwrap_or("")).to_string(),
    )
}

/// Saves one setting into settings.json, keeping every other key (as the settings window does).
fn save_setting(key: &str, value: Option<Value>) -> std::io::Result<()> {
    let file = settings_file();
    let mut settings = std::fs::read_to_string(&file)
        .ok()
        .and_then(|s| serde_json::from_str::<Value>(&s).ok())
        .filter(Value::is_object)
        .unwrap_or_else(|| json!({}));
    if let Some(value) = value {
        settings[key] = value;
    } else if let Some(map) = settings.as_object_mut() {
        map.remove(key);
    }
    if let Some(parent) = file.parent() {
        std::fs::create_dir_all(parent)?;
    }
    replace_file(&file, &serde_json::to_vec(&settings)?)
}

/// Replaces a file atomically through a new private temp file beside it: a unique name
/// (the settings window may write at the same time), created exclusively (O_EXCL, so never
/// through a link or into an existing file), 0600, then renamed over the target.
fn replace_file(file: &std::path::Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    static COUNTER: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
    let name = file.file_name().ok_or(std::io::ErrorKind::InvalidInput)?;
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.subsec_nanos());
    let temporary = file.with_file_name(format!(
        ".{}.{}.{}.{nanos}.tmp",
        name.to_string_lossy(),
        std::process::id(),
        COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    ));
    let written = (|| {
        let mut out = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&temporary)?;
        out.write_all(bytes)?;
        drop(out);
        std::fs::rename(&temporary, file)
    })();
    if written.is_err() {
        let _ = std::fs::remove_file(&temporary);
    }
    written
}

const LANGUAGES: &[(&str, &str)] = &[
    ("en", "English"),
    ("de", "Deutsch"),
    ("fr", "Français"),
    ("es", "Español"),
    ("it", "Italiano"),
    ("pt", "Português"),
    ("nl", "Nederlands"),
    ("pl", "Polski"),
];

/// Settings › Language: the system's and the eight languages, "✓ " before the chosen one.
fn language_options() -> Vec<(&'static str, String)> {
    let saved = std::fs::read_to_string(settings_file())
        .ok()
        .and_then(|s| serde_json::from_str::<Value>(&s).ok())
        .and_then(|v| {
            v.get("interface_language")
                .and_then(Value::as_str)
                .map(str::to_owned)
        })
        .filter(|c| LANGUAGES.iter().any(|(code, _)| code == c))
        .unwrap_or_else(|| "auto".into());
    let system = i18n::system_language(|k| std::env::var(k).ok());
    let name = LANGUAGES
        .iter()
        .find(|(c, _)| *c == system)
        .map_or("English", |(_, n)| n);
    std::iter::once(("auto", trf("System ({0})", &[name])))
        .chain(LANGUAGES.iter().map(|(c, n)| (*c, n.to_string())))
        .map(|(c, label)| {
            (
                c,
                if saved == c {
                    format!("✓ {label}")
                } else {
                    label
                },
            )
        })
        .collect()
}

#[derive(Debug, Clone)]
enum Message {
    Poll,
    Watched(Option<Value>),
    State(Value),
    Answer(Value),
    Send(Value),
    TogglePopup,
    CloseRequested(window::Id),
    Rectangle(RectangleUpdate<u32>),
    Speed(f32),
    SpeedDone,
    Step,
    OpenSettings,
    ToggleSettings,
    ToggleLanguage,
    ToggleCorners,
    ToggleSkin,
    Language(&'static str),
    Corners(&'static str),
    Skin(&'static str),
    SetShotKey(bool),
    Shot(ShotMsg),
    Update(update_ui::UpdateMsg),
    /// A background desktop-look refresh finished; the view reads the result itself.
    LookRefreshed,
}

impl Narrator {
    fn line_color(&self) -> Option<Line> {
        if self.paused {
            Some(Line::Paused)
        } else if self.reading {
            Some(Line::Reading)
        } else {
            None
        }
    }

    fn set_reading(&mut self, state: Option<&Value>) {
        self.reading = state.is_some_and(|s| flag(s, "enabled"));
        self.paused = state.is_some_and(|s| flag(s, "paused"));
    }

    fn settings_speed(&self) -> f32 {
        self.state
            .get("settings")
            .and_then(|s| s.get("speed"))
            .and_then(Value::as_f64)
            .unwrap_or(1.0) as f32
    }

    fn panel_content(&self) -> Element<'_, Message> {
        let size = self.core.applet.suggested_size(true).0;
        let mut headphones = icon::from_name(ICON).size(size).symbolic(true).icon();
        if self.reading && !self.paused {
            // Green while reading, as every Maprisma bar icon that is on (Hue's lit bulb).
            headphones = headphones.class(lit_svg());
        }
        let line: Element<Message> = match self.line_color() {
            Some(color) => container(space::horizontal())
                .width(Length::Fixed(size as f32))
                .height(Length::Fixed(2.0))
                .class(fill(color, corners::now().small.min(1.0)))
                .into(),
            None => space::vertical().height(Length::Fixed(2.0)).into(),
        };
        // 2 px: the panel's icon slot (not a layout gap), as the Omarchy original.
        column![headphones, line]
            .spacing(2)
            .align_x(Alignment::Center)
            .into()
    }

    fn menu(&self) -> Element<'_, Message> {
        let state = &self.state;
        let loaded = state.get("status").is_some();
        let ready = flag(state, "backend_ready") && !flag(state, "setup_busy");
        let mut status = Some(string(state, "status"))
            .filter(|s| !s.is_empty())
            .map(message)
            .unwrap_or_else(|| tr("Maprisma Narrator").into());
        let book = string(state, "window");
        if self.reading && !book.is_empty() {
            status += &format!(" · {book}");
        }
        let mut header = row![
            icon::from_name(ICON).size(24).symbolic(true).icon(),
            text::body(status).width(Length::Fill),
        ]
        .spacing(12)
        .align_y(Alignment::Center);
        if let Some(badge) = update_ui::header_button(
            &self.update.status,
            self.update.menu_open,
            &self.update.labels,
            Message::Update,
        ) {
            header = header.push(badge);
        }
        // Settings at the header's right end, as in Maprisma Launcher.
        let header = header.push(cosmic::widget::tooltip(
            button::icon(icon::from_name("emblem-system-symbolic").symbolic(true))
                .on_press(Message::ToggleSettings),
            text::body(tr("Settings")),
            cosmic::widget::tooltip::Position::Bottom,
        ));

        let idle = !self.busy;
        let can_start = ready
            && !self.reading
            && state.get("can_start").and_then(Value::as_bool) != Some(false);
        let control =
            |icon_name: &'static str, label: &'static str, payload: Value, enabled: bool| {
                button::standard(label)
                    .leading_icon(icon::from_name(icon_name).size(16).symbolic(true))
                    .width(Length::Fill)
                    .on_press_maybe((enabled && idle).then_some(Message::Send(payload)))
            };
        let controls = row![
            control(
                "media-playback-start-symbolic",
                tr("Start"),
                json!({"command": "on"}),
                can_start
            ),
            if self.paused {
                control(
                    "media-playback-start-symbolic",
                    tr("Resume"),
                    json!({"command": "pause"}),
                    self.reading,
                )
            } else {
                control(
                    "media-playback-pause-symbolic",
                    tr("Pause"),
                    json!({"command": "pause"}),
                    self.reading,
                )
            },
            control(
                "media-playback-stop-symbolic",
                tr("Stop"),
                json!({"command": "off"}),
                self.reading
            ),
        ]
        .spacing(8);

        let mut top = column![header].spacing(12);
        if self.update.menu_open {
            top = top.push(update_ui::header_menu(
                &self.update.status,
                self.update.busy,
                &self.update.labels,
                Message::Update,
            ));
        }
        if let Some(ref p) = self.update.progress {
            top = top.push(update_ui::progress_view(
                p,
                &self.update.labels,
                Message::Update,
            ));
        }
        top = top.push(controls);
        if self.reading {
            let page_controls = row![
                control(
                    "go-previous-symbolic",
                    tr("Previous page"),
                    json!({"command": "prev-page"}),
                    self.reading
                ),
                control(
                    "go-next-symbolic",
                    tr("Next page"),
                    json!({"command": "next-page"}),
                    self.reading
                ),
            ]
            .spacing(8);
            top = top.push(page_controls);
        }
        if let Some(step) = loaded.then(|| next_step(state)).flatten() {
            let mut block =
                column![text::caption(step.text).class(theme::Text::Custom(dim_text))].spacing(8);
            if !step.label.is_empty() {
                block = block.push(
                    button::suggested(step.label).on_press_maybe(idle.then_some(Message::Step)),
                );
            }
            top = top.push(container(block).padding(8).class(skin_card(&self.skin, true)));
        }

        let mut actions = column![divider::horizontal::default()];
        actions = actions
            .push(
                menu_button(text::body(tr("Read the active window"))).on_press_maybe(
                    self.reading
                        .then_some(Message::Send(json!({"command": "read"}))),
                ),
            )
            .push(
                menu_button(text::body(tr("Select reading area…"))).on_press_maybe(
                    ready.then_some(Message::Send(json!({"command": "select-area"}))),
                ),
            );
        let custom_area = flag(state, "custom_area")
            || state
                .get("settings")
                .and_then(|s| s.get("kindle_area"))
                .is_some_and(|a| !a.is_null());
        if custom_area {
            actions = actions.push(
                menu_button(text::body(tr("Reset reading area")))
                    .on_press(Message::Send(json!({"command": "clear-area"}))),
            );
        }
        if ready {
            let speed = self.speed.unwrap_or_else(|| self.settings_speed());
            actions = actions.push(padded_control(
                row![
                    icon::from_name("media-seek-forward-symbolic")
                        .size(16)
                        .symbolic(true),
                    slider(MIN_SPEED..=MAX_SPEED, speed, Message::Speed)
                        .step(0.05_f32)
                        .on_release(Message::SpeedDone),
                    container(text::body(format!("{speed:.2}×"))).padding([2, 6])
                        .width(Length::Fixed(48.0))
                        .class(skin_pill(&self.skin)),
                ]
                .spacing(12)
                .align_y(Alignment::Center),
            ));
        }
        actions = actions
            .push(divider::horizontal::default())
            .push(menu_button(text::body(tr("Settings…"))).on_press(Message::OpenSettings));

        column![
            padded_control(container(top).padding(12).class(skin_card(&self.skin, false))).padding([12, 16]),
            actions
        ]
        .width(Length::Fixed(POPUP_WIDTH))
        .padding([0, 0, 8, 0])
        .into()
    }

    /// Settings (as Maprisma Launcher's page): ← Back and the title, then one row per setting,
    /// words at the left and the control at the right; a list opens under its row.
    fn settings_page(&self) -> Element<'_, Message> {
        let header = row![
            button::text(tr("Back"))
                .leading_icon(icon::from_name("go-previous-symbolic").size(16))
                .on_press(Message::ToggleSettings),
            space::horizontal().width(Length::Fill),
            text::caption(tr("Settings").to_uppercase()).class(theme::Text::Custom(dim_text)),
        ]
        .align_y(Alignment::Center);
        let choice = |label: String, open: bool, message: Message| -> Element<'static, Message> {
            button::text(label)
                .trailing_icon(
                    icon::from_name(if open {
                        "pan-up-symbolic"
                    } else {
                        "pan-down-symbolic"
                    })
                    .size(16),
                )
                .on_press(message)
                .into()
        };
        let setting = |label: &str, control: Element<'static, Message>| {
            padded_control(
                row![
                    text::body(label.to_owned()),
                    space::horizontal().width(Length::Fill),
                    control
                ]
                .spacing(12)
                .align_y(Alignment::Center),
            )
        };
        let options = language_options();
        let current = options
            .iter()
            .find_map(|(_, l)| l.strip_prefix("✓ ").map(str::to_owned))
            .unwrap_or_default();
        let mut page = column![padded_control(header), divider::horizontal::default()];
        if let Some(ref p) = self.update.progress {
            page = page.push(padded_control(update_ui::progress_view(
                p,
                &self.update.labels,
                Message::Update,
            )));
        }
        page = page.push(setting(
            tr("Language"),
            choice(current, self.language_open, Message::ToggleLanguage),
        ));
        if self.language_open {
            for (code, label) in options {
                page = page.push(menu_button(text::body(label)).on_press(Message::Language(code)));
            }
        }
        page = page.push(setting(
            tr("F12 saves a screenshot"),
            toggler(self.screenshot_key)
                .on_toggle(Message::SetShotKey)
                .into(),
        ));
        let desktop = corners::desktop_radius().round().to_string();
        let corner_choices = [
            ("desktop", trf("Like the desktop ({0} px)", &[&desktop])),
            ("slight", trf("Slightly rounded ({0} px)", &["6"])),
            ("rounded", trf("Rounded ({0} px)", &["12"])),
            ("square", tr("Square").to_owned()),
        ];
        let current = corner_choices
            .iter()
            .find(|(c, _)| *c == self.corners)
            .map(|(_, l)| l.clone())
            .unwrap_or_default();
        page = page.push(setting(
            tr("Corners"),
            choice(current, self.corners_open, Message::ToggleCorners),
        ));
        if self.corners_open {
            for (choice, label) in corner_choices {
                let label = if self.corners == choice {
                    format!("✓ {label}")
                } else {
                    label
                };
                page = page.push(menu_button(text::body(label)).on_press(Message::Corners(choice)));
            }
        }
        page = page.push(setting(
            tr("App skin"),
            choice(skin_label(&self.skin), self.skin_open, Message::ToggleSkin),
        ));
        if self.skin_open {
            for skin in SKINS {
                let label = if self.skin == skin {
                    format!("✓ {}", skin_label(skin))
                } else {
                    skin_label(skin)
                };
                let content: Element<Message> = if let Some(st) = skin_style(skin) {
                    row![
                        container(space::horizontal())
                            .width(Length::Fixed(10.0))
                            .height(Length::Fixed(10.0))
                            .class(theme::Container::custom(move |_| iced_container::Style {
                                background: Some(Background::Color(st.accent)),
                                border: Border {
                                    radius: 5.0.into(),
                                    ..Default::default()
                                },
                                ..Default::default()
                            })),
                        text::body(label)
                    ]
                    .spacing(8)
                    .align_y(Alignment::Center)
                    .into()
                } else {
                    text::body(label).into()
                };
                page = page.push(menu_button(content).on_press(Message::Skin(skin)));
            }
        }
        page = page.push(divider::horizontal::default());
        page = page.push(padded_control(update_ui::settings_section(
            &self.update.status,
            &self.update.prefs,
            self.update.busy,
            &self.update.labels,
            Message::Update,
        )));
        if self.setting_error {
            page = page.push(padded_control(text::body(tr(
                "Could not save the setting.",
            ))));
        }
        scrollable(page.width(Length::Fixed(POPUP_WIDTH)).padding([0, 0, 8, 0]))
            .height(Length::Shrink)
            .into()
    }

    fn save(&mut self, key: &str, value: Value) {
        self.setting_error = save_setting(key, Some(value)).is_err();
    }

    fn read_look(&mut self) -> Task<Message> {
        let stamp = file_stamp(&settings_file());
        if self.settings_stamp != Some(stamp) {
            self.settings_stamp = Some(stamp);
            let (screenshot_key, corners, skin) = look_settings();
            self.screenshot_key = screenshot_key;
            self.corners = corners;
            self.skin = skin;
            corners::set_current(&self.corners);
        }
        // The desktop's colours and corners (Maprisma Theme can change them any time); the
        // popup's view reads them (corners::apply, active_theme), this only re-reads them (at
        // most every 5 s) on a background thread. LookRefreshed then redraws.
        look::refresh_task(|_changed| Message::LookRefreshed)
    }

    fn close_popup(&mut self) -> Task<Message> {
        self.reset_page();
        match self.popup.take() {
            Some(popup) => {
                self.shot.closed(popup);
                destroy_popup(popup)
            }
            None => Task::none(),
        }
    }

    /// The popup opens on the menu again.
    fn reset_page(&mut self) {
        self.settings_open = shot_page_settings();
        self.language_open = false;
        self.corners_open = false;
        self.skin_open = false;
        self.update.menu_open = false;
    }

    fn send(&mut self, payload: Value) -> Task<Message> {
        self.busy = true;
        Task::perform(request(payload), |state| {
            cosmic::Action::App(Message::Answer(state))
        })
    }
}

impl cosmic::Application for Narrator {
    type Executor = cosmic::SingleThreadExecutor;
    type Flags = ();
    type Message = Message;
    const APP_ID: &'static str = APP_ID;

    fn core(&self) -> &Core {
        &self.core
    }

    fn core_mut(&mut self) -> &mut Core {
        &mut self.core
    }

    fn init(core: Core, _flags: ()) -> (Self, Task<Message>) {
        let mut core = core;
        crate::look::solid(&mut core);
        let mut app = Self {
            core,
            shot: Shot::new(SHOT_FOLDER),
            settings_open: shot_page_settings(),
            ..Default::default()
        };
        let look = app.read_look();
        let update_check = Task::perform(update_ui::check_if_due(&UPDATE_APP, false), |res| {
            match res {
                Some(st) => cosmic::Action::App(Message::Update(
                    update_ui::UpdateMsg::CheckFinished(st),
                )),
                None => cosmic::Action::None,
            }
        });
        (
            app,
            Task::batch([
                look,
                Task::done(cosmic::Action::App(Message::Poll)),
                Task::perform(migrate(), |_| cosmic::Action::App(Message::Poll)),
                update_check,
            ]),
        )
    }

    fn on_close_requested(&self, id: window::Id) -> Option<Message> {
        Some(Message::CloseRequested(id))
    }

    fn subscription(&self) -> Subscription<Message> {
        Subscription::batch(vec![
            rectangle_tracker_subscription(0).map(|update| Message::Rectangle(update.1)),
            cosmic::iced::time::every(Duration::from_secs(1)).map(|_| Message::Poll),
            Shot::subscription().map(Message::Shot),
            Subscription::run_with("maprisma-narrator-desktop", |_| {
                stream::channel(
                    1,
                    |_output: cosmic::iced::futures::channel::mpsc::Sender<Message>| async move {
                        run_desktop_service().await;
                    },
                )
            }),
        ])
    }

    fn update(&mut self, message: Message) -> Task<Message> {
        match message {
            // Light poll for the icon; while the menu is open the full state instead.
            Message::Poll => {
                let look = self.read_look();
                if self.popup.is_some() {
                    if !self.busy {
                        let status = Task::perform(request(json!({"command": "status"})), |s| {
                            cosmic::Action::App(Message::State(s))
                        });
                        return Task::batch([look, status]);
                    }
                } else {
                    let watched =
                        Task::perform(watch(), |s| cosmic::Action::App(Message::Watched(s)));
                    return Task::batch([look, watched]);
                }
                return look;
            }
            Message::Shot(ShotMsg::Escape(id)) => {
                let menus = self.language_open
                    || self.corners_open
                    || self.skin_open
                    || self.update.menu_open;
                return match escape(
                    id,
                    self.popup,
                    self.shot.showing(id),
                    menus,
                    self.settings_open,
                ) {
                    Escape::Note => self.shot.update(
                        ShotMsg::Escape(id),
                        self.screenshot_key,
                        true,
                        Message::Shot,
                    ),
                    Escape::Menus => {
                        self.language_open = false;
                        self.corners_open = false;
                        self.skin_open = false;
                        self.update.menu_open = false;
                        Task::none()
                    }
                    Escape::Back => {
                        self.settings_open = false;
                        Task::none()
                    }
                    Escape::ClosePopup => self.close_popup(),
                    Escape::Nothing => Task::none(),
                };
            }
            Message::Shot(message) => {
                // F12 takes the open popup, not the panel button.
                let ours = match &message {
                    ShotMsg::Key(id) => self.popup == Some(*id),
                    _ => true,
                };
                return self
                    .shot
                    .update(message, self.screenshot_key, ours, Message::Shot);
            }
            // The view reads the look itself (active_theme, corners); this message's redraw
            // is all a change needs, in the popup and on the panel icon.
            Message::LookRefreshed => {}
            Message::Watched(state) => self.set_reading(state.as_ref()),
            Message::State(state) => {
                if state.get("error").is_none() {
                    self.set_reading(Some(&state));
                    self.state = state;
                }
            }
            Message::Answer(state) => {
                self.busy = false;
                if let Some(error) = state.get("error").and_then(Value::as_str) {
                    notify(error);
                } else {
                    self.set_reading(Some(&state));
                    self.state = state;
                }
            }
            Message::Send(payload) => {
                // The area picker needs the screen: the menu goes first.
                let close = payload.get("command").and_then(Value::as_str) == Some("select-area");
                let task = self.send(payload);
                if close {
                    return Task::batch([self.close_popup(), task]);
                }
                return task;
            }
            Message::Step => {
                if let Some(step) = next_step(&self.state) {
                    return match step.payload {
                        Some(payload) => self.send(payload),
                        None => self.update(Message::OpenSettings),
                    };
                }
            }
            Message::Speed(speed) => self.speed = Some((speed * 20.0).round() / 20.0),
            Message::SpeedDone => {
                if let Some(speed) = self.speed.take() {
                    if let Some(settings) = self
                        .state
                        .get_mut("settings")
                        .and_then(Value::as_object_mut)
                    {
                        settings.insert("speed".into(), json!(speed));
                    }
                    return self
                        .send(json!({"command": "configure", "settings": {"speed": speed}}));
                }
            }
            Message::OpenSettings => {
                let _ = std::process::Command::new(sibling("maprisma-narrator"))
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .spawn();
                return self.close_popup();
            }
            Message::ToggleSettings => {
                self.settings_open = !self.settings_open;
                self.language_open = false;
                self.corners_open = false;
                self.skin_open = false;
                self.update.menu_open = false;
            }
            Message::ToggleLanguage => {
                self.language_open = !self.language_open;
                self.corners_open = false;
                self.skin_open = false;
            }
            Message::ToggleCorners => {
                self.corners_open = !self.corners_open;
                self.language_open = false;
                self.skin_open = false;
            }
            Message::Language(code) => {
                self.save("interface_language", json!(code));
                self.language_open = false;
            }
            Message::Corners(choice) => {
                self.setting_error =
                    save_setting("corners", (choice != "desktop").then(|| json!(choice))).is_err();
                self.corners_open = false;
                self.corners = choice.to_string();
                corners::set_current(&self.corners);
            }
            Message::ToggleSkin => {
                self.skin_open = !self.skin_open;
                self.language_open = false;
                self.corners_open = false;
            }
            Message::Skin(choice) => {
                let choice = normalize_skin(choice);
                self.setting_error =
                    save_setting(SKIN_KEY, (choice != "native").then(|| json!(choice))).is_err();
                self.skin = choice.to_owned();
                self.skin_open = false;
            }
            Message::SetShotKey(on) => {
                self.save("screenshot_key", json!(on));
                self.screenshot_key = on;
            }
            Message::Rectangle(update) => match update {
                RectangleUpdate::Rectangle(r) => self.rectangle = r.1,
                RectangleUpdate::Init(tracker) => self.tracker = Some(tracker),
            },
            Message::CloseRequested(id) => {
                self.shot.closed(id);
                if self.popup == Some(id) {
                    self.popup = None;
                    self.reset_page();
                }
            }
            Message::TogglePopup => {
                if self.popup.is_some() {
                    return self.close_popup();
                }
                let refresh = Task::perform(request(json!({"command": "status"})), |s| {
                    cosmic::Action::App(Message::State(s))
                });
                let open = cosmic::surface::surface_task(cosmic::surface::action::app_popup(
                    |_| Default::default(),
                    |app: &mut Self| {
                        let id = window::Id::unique();
                        app.popup = Some(id);
                        let mut settings = app.core.applet.get_popup_settings(
                            app.core.main_window_id().unwrap(),
                            id,
                            None,
                            None,
                            None,
                        );
                        let Rectangle {
                            x,
                            y,
                            width,
                            height,
                        } = app.rectangle;
                        settings.positioner.anchor_rect = Rectangle::<i32> {
                            x: x.max(1.0) as i32,
                            y: y.max(1.0) as i32,
                            width: width.max(1.0) as i32,
                            height: height.max(1.0) as i32,
                        };
                        settings.positioner.size = None;
                        settings
                    },
                    None,
                ));
                return Task::batch([open, refresh]);
            }
            Message::Update(msg) => match msg {
                update_ui::UpdateMsg::ToggleMenu => {
                    self.update.menu_open = !self.update.menu_open;
                }
                update_ui::UpdateMsg::Check => {
                    if !self.update.busy {
                        self.update.busy = true;
                        self.update.progress = Some(update::Progress::Checking);
                        return Task::perform(update_ui::check_if_due(&UPDATE_APP, true), |res| {
                            let st = res.unwrap_or_else(|| update::load_status(&UPDATE_APP));
                            cosmic::Action::App(Message::Update(
                                update_ui::UpdateMsg::CheckFinished(st),
                            ))
                        });
                    }
                }
                update_ui::UpdateMsg::UpdateNow => {
                    if !self.update.busy {
                        self.update.busy = true;
                        self.update.menu_open = false;
                        self.update.progress = Some(update::Progress::Checking);
                        return update_ui::run_update_task(&UPDATE_APP, |m| {
                            cosmic::Action::App(Message::Update(m))
                        });
                    }
                }
                update_ui::UpdateMsg::UpdateViaSettings => {
                    self.update.menu_open = false;
                    if let Err(err) = update::launch_settings_update(UPDATE_APP.id) {
                        self.update.progress = Some(update::Progress::Failed(err.to_string()));
                    }
                }
                update_ui::UpdateMsg::OpenReleaseNotes => {
                    self.update.menu_open = false;
                    let url = self
                        .update
                        .status
                        .latest
                        .as_ref()
                        .map(|r| r.release_url.clone())
                        .or_else(|| {
                            UPDATE_APP
                                .validated_repo()
                                .map(|repo| format!("https://github.com/{repo}/releases"))
                        });
                    if let Some(url) = url
                        && let Err(err) = update::open_url(&url)
                    {
                        self.update.progress = Some(update::Progress::Failed(err.to_string()));
                    }
                }
                update_ui::UpdateMsg::OpenSettings => {
                    self.update.menu_open = false;
                    self.settings_open = true;
                    self.language_open = false;
                    self.corners_open = false;
                    self.skin_open = false;
                }
                update_ui::UpdateMsg::SetSchedule(schedule) => {
                    self.update.prefs.schedule = schedule;
                    if let Err(err) = update::set_prefs(&UPDATE_APP, self.update.prefs) {
                        self.update.progress = Some(update::Progress::Failed(err.to_string()));
                    }
                }
                update_ui::UpdateMsg::SetCompat(compat) => {
                    self.update.prefs.compat = compat;
                    if let Err(err) = update::set_prefs(&UPDATE_APP, self.update.prefs) {
                        self.update.progress = Some(update::Progress::Failed(err.to_string()));
                    } else {
                        self.update.status = update::load_status(&UPDATE_APP);
                    }
                }
                update_ui::UpdateMsg::CheckFinished(status) => {
                    self.update.busy = false;
                    if matches!(self.update.progress, Some(update::Progress::Checking)) {
                        self.update.progress = None;
                    }
                    self.update.status = status;
                }
                update_ui::UpdateMsg::Progress(p) => {
                    self.update.progress = Some(p);
                }
                update_ui::UpdateMsg::UpdateFinished(res) => {
                    self.update.busy = false;
                    match res {
                        Ok(restart) => {
                            self.update.progress = Some(update::Progress::Restarting);
                            if let Err(err) = update::relaunch(&restart) {
                                self.update.progress =
                                    Some(update::Progress::Failed(err.to_string()));
                            } else {
                                return cosmic::iced::exit();
                            }
                        }
                        Err(reason) => {
                            self.update.progress = Some(update::Progress::Failed(reason));
                        }
                    }
                }
                update_ui::UpdateMsg::DismissError => {
                    if matches!(self.update.progress, Some(update::Progress::Failed(_))) {
                        self.update.progress = None;
                    }
                }
            },
        }
        Task::none()
    }

    // COSMIC Settings' corner radius (and mode/accent) changes: refresh the cached desktop corners.
    fn system_theme_update(
        &mut self,
        _keys: &[&'static str],
        new_theme: &cosmic::cosmic_theme::Theme,
    ) -> cosmic::app::Task<Message> {
        corners::system_theme_update(&self.corners, new_theme, false)
    }

    fn view(&self) -> Element<'_, Message> {
        crate::look::keep_fonts();
        let horizontal = matches!(
            self.core.applet.anchor,
            PanelAnchor::Top | PanelAnchor::Bottom
        );
        let padding = self.core.applet.suggested_padding(true).0;
        let button = button::custom(self.panel_content())
            .padding(if horizontal {
                [0, padding]
            } else {
                [padding, 0]
            })
            .on_press_down(Message::TogglePopup)
            .class(theme::Button::AppletIcon);
        // Right click starts or stops, middle click pauses.
        let button = mouse_area(button)
            .on_right_press(Message::Send(json!({"command": "toggle"})))
            .on_middle_press(Message::Send(json!({"command": "pause"})));
        let content: Element<Message> = match self.tracker.as_ref() {
            Some(tracker) => tracker.container(0, button).ignore_bounds(true).into(),
            None => button.into(),
        };
        autosize::autosize(content, AUTOSIZE_ID.clone()).into()
    }

    fn view_window(&self, id: window::Id) -> Element<'_, Message> {
        crate::look::keep_fonts();
        let page = if self.settings_open {
            self.settings_page()
        } else {
            self.menu()
        };
        let content = match self.shot.card(id, Message::Shot) {
            Some(card) => column![card, page].width(Length::Fixed(POPUP_WIDTH)).into(),
            None => page,
        };
        let content = self.core.applet.popup_container(content);
        match active_theme(&self.skin, &self.corners) {
            Some(theme) => cosmic::iced::widget::themer(Some(theme), content).into(),
            None => content.into(),
        }
    }

    fn style(&self) -> Option<cosmic::iced::theme::Style> {
        Some(cosmic::applet::style())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plain_text_drops_markup_and_control_characters() {
        assert_eq!(
            plain_text("Reading <b>book</b> & notes\n<img src=x>"),
            "Reading b book /b notes img src=x"
        );
        assert_eq!(plain_text("  Ready  "), "Ready");
        assert_eq!(plain_text(&"x".repeat(400)).len(), 300);
    }

    #[test]
    fn settings_are_replaced_through_a_private_temp_file() {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("narrator-applet-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("settings.json");
        // A link where the old fixed temp name was is neither followed nor written.
        let decoy = dir.join("decoy");
        std::os::unix::fs::symlink(&decoy, dir.join("settings.json.tmp")).unwrap();
        replace_file(&file, b"{\"a\":1}").unwrap();
        replace_file(&file, b"{\"a\":2}").unwrap();
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "{\"a\":2}");
        assert_eq!(std::fs::metadata(&file).unwrap().permissions().mode() & 0o777, 0o600);
        assert!(!decoy.exists());
        let left: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .filter_map(|e| e.ok())
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|n| n.starts_with('.'))
            .collect();
        assert!(left.is_empty(), "temp files left: {left:?}");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn escape_closes_the_innermost_thing_first() {
        let popup = window::Id::unique();
        let other = window::Id::unique();
        assert_eq!(escape(popup, Some(popup), true, true, true), Escape::Note);
        assert_eq!(escape(popup, Some(popup), false, true, true), Escape::Menus);
        assert_eq!(escape(popup, Some(popup), false, false, true), Escape::Back);
        assert_eq!(
            escape(popup, Some(popup), false, false, false),
            Escape::ClosePopup
        );
        // Not from the open popup (e.g. the panel button): nothing.
        assert_eq!(
            escape(other, Some(popup), false, true, true),
            Escape::Nothing
        );
        assert_eq!(escape(popup, None, false, false, false), Escape::Nothing);
    }
}
