# Maprisma Narrator

Reads any window, PDF or Kindle page aloud, and can **translate it first**. Maprisma Narrator
recognizes the text of a window with local OCR (Tesseract) and speaks it with a
local voice (Kokoro or Piper) in 51 languages. With **Translation → Speak in** it reads, say,
an English page and you hear it in German: translation runs through an LLM server you choose
(llama.cpp, LM Studio, Ollama or any OpenAI-compatible one; the settings name its address and that
it may pass the text on to other services), or with the NLLB-200 translator built into Narrator.

Part of the [Maprisma](https://github.com/maprisma) apps for the COSMIC desktop. It grew out of the
Omarchy plugin [Screen Narrator](https://github.com/uBruckhaus/omarchy-simple-reader). Its parts:

- **`applet/` (`maprisma-narrator-applet`)** — the headphones icon and popup menu in the COSMIC panel (`libcosmic`).
- **`desktop/` (`maprisma-narrator-desktop`)** — the Wayland (`ext-foreign-toplevel-list`, `zcosmic-toplevel-info`, `zcosmic-toplevel-manager`, `wlr-layer-shell`) and D-Bus (`com.maprisma.Narrator.Desktop`) helper started by the applet for window tracking, screenshots (`grim`), area selection (`slurp`), page-turn keys (`wtype`), and live passage highlighting.
- **`settings/` (`maprisma-narrator`)** — the Flutter desktop settings window (`Reading`, `Voice`, `Qwen voice`, `Speech server`, `Translation`, and top status/playback controls).
- **`backend/`** — the Python OCR/TTS reader (`ocrvox.service`), first-use setup (`setup_backend.py`), and JSON line bridge (`bridge.py`).

## Install

```sh
./install.sh
```

Installs for the current user (`install.sh` itself needs no root; first-use setup may ask for it, see **First use**):

- `~/.local/bin/maprisma-narrator-applet`
- `~/.local/bin/maprisma-narrator-desktop`
- `~/.local/bin/maprisma-narrator` (and bundle in `~/.local/share/maprisma-narrator/settings/`)
- `~/.local/share/maprisma-narrator/backend/`
- `~/.local/share/applications/io.github.ubruckhaus.CosmicMaprismaNarrator.desktop`
- `~/.local/share/applications/com.maprisma.Narrator.desktop`

Right after installing the backend it runs `/usr/bin/python3 -I -B
~/.local/share/maprisma-narrator/backend/setup_backend.py --migrate`, so launchers and the service of
an earlier release are under the runtime check before a shortcut can use them (see **Updating without
setup**); if that fails, `install.sh` stops with an error.

Add **Maprisma Narrator** in **COSMIC Settings → Desktop → Panel → Applets**, or open **Maprisma Narrator** (`maprisma-narrator`) from the application launcher.

## Use

- **Headphones icon in the panel.** Left click opens the menu with **Start**, **Pause**, **Stop**,
  the reader's status, **Read the active window**, **Select reading area…**, the reading speed and
  **Settings…**; a second click or **Esc** closes it. Right click starts or stops reading; middle
  click pauses. A green line appears under the icon while reading (amber while paused).
- **Closing and size.** **Esc** in the settings window closes an open drop-down or dialog first,
  then the window (as its close button; reading goes on). `maprisma-narrator --toggle` opens the
  window, or closes it when it is in front (the KDE/Hyprland tray's click). The window keeps the
  size you give it (`window.json` next to `settings.json`; not while maximised, fullscreen or tiled).
- **First use.** The menu and the top card of **Maprisma Narrator** show what is missing and a
  **Set up automatically** button (`backend/setup_backend.py`). It:
  - installs missing system packages (`imagemagick`, `tesseract`, `tesseract-data-<language>`, `mpv`,
    `libpulse`, `libnotify`, `grim`, `slurp`, `wtype`) on Arch with
    `pkexec pacman -S --needed --noconfirm …` (polkit asks for your password; elsewhere it lists the
    packages for you to install),
  - makes a private Python runtime in `~/.local/share/kindle-reader` (`venv/`, the reader in `app/`,
    replaced files backed up in `backups/`) and a voice for your language. After a successful install
    each runtime (`venv/`, `piper-runtime/`) gets a receipt (`.verified-<name>`, mode 0600) with the
    SHA256 of the requirements it was installed from (`backend/reader/requirements-*.txt`) and the
    identity (inode) of its folder. Nothing starts a runtime's Python before that receipt is checked
    with the system Python: read without following links, owned by you and writable by no one else,
    matching the current requirements of the installed backend
    (`~/.local/share/maprisma-narrator/backend/reader`, not the copies in the reader's `app/`) and
    this runtime folder. The `simple-reader` launcher runs `/usr/bin/python3 -I
    <backend>/reader/runtime_receipt.py check …` first and otherwise stops with a notification;
    `ocrvox.service` has the same check as `ExecCondition=`, so it is skipped instead of started; the
    bridge starts the service only after the same check and otherwise shows **Reader did not become
    ready. Run setup to repair it.** The launcher and the service pass that folder to the reader
    (`MAPRISMA_NARRATOR_REQUIREMENTS`): a Piper program inside `~/.local/share/kindle-reader` runs
    only from `venv/` or `piper-runtime/` with that runtime's current receipt (also when chosen as a
    custom Piper); anything else there (for example `backups/`) never runs. An update with new
    requirements therefore stops the affected runtime until setup has run. Set up from the AppImage,
    whose folder is gone once it closes, the checks use the copies in `app/` instead, so after a new
    AppImage the settings ask for setup before anything changes. The backend's path may contain only
    letters, digits and `. _ + - /` (setup refuses others). A runtime without a current receipt is
    never run or upgraded in place, not even its `pip`: setup moves it aside, makes it again with the
    system Python's `venv` module and deletes the old one (or puts it back if the install fails or is
    cancelled). Runtimes from 1.4.2 and earlier have no receipt, so the first setup after updating
    makes them again once,
  - writes and runs the user service `~/.config/systemd/user/ocrvox.service` with the drop-in
    `ocrvox.service.d/read-aloud-runtime.conf` (`systemctl --user daemon-reload`, `stop`/`start`;
    an `ocrvox.service` it did not write is left alone and setup stops),
  - writes the launchers `~/.local/bin/simple-reader` and
    `~/.local/share/applications/simple-reader.desktop`, and removes the old
    `~/.local/bin/kindle-kokoro-tts` of 1.4.2 and earlier (backed up; the reader speaks Kokoro through
    its own worker).
- **Updating without setup.** Entry points written by earlier releases get the receipt check without
  running setup: `install.sh` (right after installing the backend), the applet and the tray (when they
  start) run `/usr/bin/python3 -I -B <backend>/setup_backend.py --migrate`, and every request of the
  menu or the settings (they run `<backend>/bridge.py`; only a paste into a text field does not) runs
  the same migration first. It uses the standard library only, works under the setup lock and starts
  nothing. Only files carrying this app's marker change (read without following links, the old ones
  backed up with mode 0600 in `backups/`): a managed `~/.local/bin/simple-reader` (the command of the
  desktop entry, its actions and your shortcut bindings) is rewritten with the check, and a managed
  `ocrvox.service` gets the current drop-in, whose `ExecCondition=` and `ExecStart=` replace the
  unit's (`systemctl --user daemon-reload`). The old unchecked `~/.local/bin/kindle-kokoro-tts` is
  removed too, also one written by the Omarchy plugin (the same markers setup removes; the reader
  speaks Kokoro through its own worker). Whenever this app's drop-in governs the service, a reader
  running without a current receipt is stopped. Other files (yours, or the Omarchy plugin's
  `simple-reader` and drop-in, which the plugin puts under its own check) are left alone. Run from the
  AppImage, the migration never points launchers or the drop-in of an `install.sh` installation at the
  AppImage's copies, and while the runtime has no current receipt for the AppImage's requirements it
  writes entry points that never start (`/usr/bin/false`) until setup has refreshed `app/` and the
  runtime. Before connecting to a reader that already runs, the bridge checks the receipt too and
  otherwise shows **Reader did not become ready. Run setup to repair it.** Until the migration has
  worked the menu and the settings start nothing; while setup or another migration holds the lock
  they show **Setup or an update is in progress. Try again in a moment.** (setup's own progress still
  shows).
- **Settings (`maprisma-narrator`)** apply at once: text language, speed, reading new pages,
  passage highlighting, PDF page only, Kindle toolbar crop, automatic page turning, reading area,
  voice and audio output, voices for other languages, Qwen3-TTS voice cloning, OpenAI-compatible
  speech servers, and translation (server and model, or the offline NLLB-200 translator, with a test).
  While a speech or translation server is in use, its group names its address ("Text being read goes
  to …", "Text to translate goes to …"; with a speech server also the Voice row, whose Test uses it)
  with the note that the server may pass the text on to other services (for example a cloud model)
  and Narrator cannot check this. The speech server group also names the typed address next to
  **Find models**, **Test** and **Use**, before it is in use, and the translation server fields
  name the typed address next to **Apply** and **Find models** before applying. Switching
  **Translator** to **LLM server** or picking a server chip only shows and fills the URL until you
  click **Apply** or **Find models**; a translation server is asked for its models only when you
  click **Find models** / **Refresh**, whatever its address, and turning translation on (also
  through Ask AI) never sets up a server by itself.

## Ask AI

The settings window has an **Ask AI** card: ask which voice, model or translation setup suits you,
and apply the answer's suggestions (install a translator, Kokoro or Piper voice, set a language)
with one click. Nothing is asked until you press **Ask**.

- **No promise of locality.** Narrator promises for no helper that a question stays on this PC:
  a model server on `127.0.0.1` may itself pass it on (Ollama to a cloud model, any server through a
  proxy), and an agent uses whatever its own setup says. So before every **Ask** the card names
  where the question goes, the helper and for a model server its address ("Your question goes to
  llama-server · qwen3 at 127.0.0.1:8080."), followed by a note that is always shown: "<helper> may
  pass your question on to other services (for example a cloud model); Maprisma Narrator cannot
  check this." For AI agents a separate, closable notice says that the question uses your
  account/tokens (llama-server and LM Studio use no API tokens of an online service).
- **Model servers.** Narrator talks itself to llama-server (`127.0.0.1:8080`), LM Studio (`:1234`)
  and Ollama (`:11434`), and lists each model with its server's address. A question is sent exactly
  once: any error (also HTTP 503 while a model loads) ends it, nothing is sent again, and no server
  or service (also not `ollama.service`) is started; a server that is down is "Ollama is not
  running." (or llama-server / LM Studio). The settings window looks for them when it opens (`GET /v1/models`, `/api/tags`; the same list
  fills **Translation → Detected model servers**, so this also runs with Ask AI off), but only on a
  port where **every listening socket belongs to you** (`/proc/net/tcp`, `tcp6`, wildcard listeners
  included). That look-up is only a first filter: after connecting and before the first byte (probe
  or question), the socket that accepted exactly that connection must be yours, otherwise the
  connection is closed unused. Another user's program on that port never gets a byte, also when it
  took the port over after the look-up ("Nothing sent: …"). No proxy, no redirects.
  This check keeps other accounts out; it says nothing about where your own server sends a question.
- **AI agents.** `claude`, `codex`, `pi` and `hermes` are offered when installed and signed in,
  found by their login files and API-key variables: `~/.claude/.credentials.json`,
  `~/.codex/auth.json`, `~/.pi/agent/auth.json`, `~/.hermes/auth.json`, `ANTHROPIC_API_KEY`,
  `OPENAI_API_KEY`, `GEMINI_API_KEY`, … (only whether they exist is checked; their contents are not
  read or sent). The other helpers of the Maprisma catalog (`maprisma_core_kit`) are offered
  whenever their command is installed. Whatever model an agent is set to (also `pi` with a model
  on `127.0.0.1`), it needs its sign-in. The helper is run without a shell,
  with its tools switched off; `codex` runs in a `bwrap` jail (it is offered only when bubblewrap
  is installed). Most get the question on stdin; a catalog helper that takes no stdin gets it as an
  argument, which other users of this computer can see in the process list while it runs.
- **What is sent.** Your question and Narrator's state (languages, voices, installed engines), to
  the helper the card names; nothing else, and no private data such as book text.
- **Which one, and Off.** You can pick a helper; otherwise it follows the shared Maprisma choice
  (`~/.config/maprisma-ai/settings.json`). A chosen helper (here or there) that is not ready is
  never replaced by another one: the card says "… is not available. Start it or choose another
  helper." and nothing is sent. Without a choice, Automatic takes llama-server / LM Studio first,
  then Ollama, then the first signed-in agent (an order of preference, no promise); the helper list, the helper shown and the helper a
  question goes to use this one order. **Ask AI: Automatic / On / Off** in
  the settings; stored as `"ai_enabled"` (absent = Automatic: on when a helper is ready, `false` =
  Off: the card is hidden, no helper is run and no question is sent) in `~/.config/maprisma-narrator/settings.json`.

## F12: a screenshot with a note

While the panel popup or the settings window (`maprisma-narrator`) has the keyboard, **F12** (without Ctrl, Shift, Alt or Super) saves a picture of it, for telling what is wrong with it, as in the other Maprisma apps:

- **Only on F12, and only that popup or window.** The popup is drawn once more by iced into the picture (`window::screenshot`, encoded as PNG in the applet), the settings window by Flutter (`RepaintBoundary.toImage`, dialogs included). No screenshot program runs (the reader's `grim` captures are not involved), nothing else on the screen is in it, and nothing is uploaded or sent anywhere. Not captured: the KDE tray's menu (drawn by Plasma), the passage highlight and the area selection (layer surfaces without keyboard).
- **Where:** `~/Pictures/Maprisma Narrator/maprisma-narrator-<date>-<time>.png`. The pictures folder comes from `~/.config/user-dirs.dirs` when it is set there (read only as a regular file of at most 64 KiB, never through a link). The app then names the file and asks **What is wrong? (optional)**; **Enter** or **Done** saves the text next to the picture as a `.txt` with the same name (at most 4000 characters; no text, no file), **Esc** skips it, and closing the popup keeps what was typed. F12 waits until that is closed.
- **Private files:** the folder is made `0700` when missing and only used when it is a real folder of yours (not a link) that no one else can write to, checked on the opened folder; pictures and notes are new `0600` files made inside that folder, never through a link and never over an existing file (`-2`, `-3` … are added instead, also when only a note has the name), synced to disk, and removed again when they cannot be written completely.
- **Off:** switch **F12 saves a screenshot** off in the settings window (top group, below Language); stored as `"screenshot_key": false` in `$XDG_CONFIG_HOME/maprisma-narrator/settings.json` (next to `interface_language`); the applet picks it up within a second.

## Corners

**Corners** in the settings window (below Language): *Like the desktop (N px)* (the default: the COSMIC theme exactly as it is, the native look; N is the theme's medium corner radius, 16, 8 or 2 px by COSMIC Settings › Appearance, 16 px where there is no COSMIC theme, e.g. on KDE), *Slightly rounded (6 px)*, *Rounded (12 px)* or *Square*, as in the other Maprisma COSMIC apps. With one of the last three, popups, cards, the note card and drop-down menus take that radius; drop-downs, text fields and menu rows at most 8 px; small parts (bars and their tracks, slider tracks, check boxes) at most 4 px; pills (libcosmic's buttons and toggles, round dots) stay round, or square in *Square*. In the applet's popup: libcosmic's widgets take their corners from the theme, so the popup's content is drawn with a copy of the active theme with these corner radii (iced's `themer`); slider knobs take the full radius. The panel button keeps the panel's look. In the settings window, *Like the desktop* keeps Material's own corners; otherwise cards and dialogs take the radius, buttons and choice buttons at most 8 px, check boxes at most 4 px; Material's switches stay pills, and the borderless text fields have no corners. The reading highlight keeps its own look. Stored as `"corners"` (`desktop`, `slight`, `rounded`, `square`) in the same `settings.json`; a file without it stays valid and means *Like the desktop*.

## Tests

```sh
# Flutter settings tests & static analysis
cd settings
/mnt/Data/flutter/bin/flutter test
/mnt/Data/flutter/bin/flutter analyze

# Python setup & reader tests
cd ../backend
PYTHONPATH=.:reader python3 -m unittest test_setup
QT_QPA_PLATFORM=offscreen ~/.local/share/kindle-reader/venv/bin/python -m unittest discover -s reader -p 'test_*.py'
```

MIT license.

## KDE Plasma

On **KDE Plasma 6.8 Wayland**, `./install.sh` also installs
`~/.local/bin/maprisma-narrator-tray` and a KDE-only autostart entry at
`~/.config/autostart/com.maprisma.Narrator.Tray.desktop` (respecting XDG overrides).
Log in again, or run the installed tray executable. Use either the tray or the
COSMIC applet in a session. The tray supervises the same desktop helper.

The tray's context menu offers Start (when off), Pause/Resume and Stop (while reading)
and Settings…. **Activate (normally left click) opens the settings window, or closes it
when it is in front (`maprisma-narrator --toggle`); middle click pauses/resumes; right
click opens the menu, where reading is started and stopped.**
The icon changes for reading/paused state and exposes the reader status in its tooltip.

The helper selects KWin on KDE, or when the COSMIC window globals are absent.
It keeps the window list through one KWin watcher script (`maprisma_narrator_watch`, which
reports changes as they happen; every 10 s it is reloaded if KWin lost it, and the list refreshed
once as a safety net), captures windows/areas through
KWin ScreenShot2, sends page keys through KDE fake-input, and keeps the existing
layer-shell passage highlight and `slurp` area selector. It preserves the Python
reader and `com.maprisma.Narrator.Desktop` interface. COSMIC retains its existing
window protocols, `grim` captures and `wtype` keys.

The installed hidden `com.maprisma.Narrator.Desktop.desktop` grants ScreenShot2
and fake-input access to the helper's **real installed executable path**. Run the
installed helper through the tray: a binary under `target/` does not match that
permission entry. KDE does not require `grim` or `wtype` for helper operations;
the backend setup may still list/install them. `slurp` is required.
Minimized windows and windows on other desktops are excluded from capture/key
operations; temporary focus for a page turn is restored when still appropriate.

## Hyprland

On **Hyprland** (for example the Caelestia session) the same tray runs; its icon sits
in the bar's system tray (Waybar). The autostart entry is `OnlyShowIn=KDE;Hyprland;`,
so a Hyprland session that runs XDG autostart starts it at login.

The helper selects Hyprland when `HYPRLAND_INSTANCE_SIGNATURE` names a running
Hyprland. It reads the windows from Hyprland's IPC socket (the `hyprctl clients -j`
JSON the reader was first written for) and keeps the list current from the event
socket; a page turn focuses the book through a dispatch. Area captures use `grim`,
the area selector `slurp`, page keys `wtype`, and the passage highlight is the same
layer surface. On Hyprland 0.57+ *Read the window* captures just that window
(`grim -T <stableId>`, through ext-image-copy-capture), so a window over the book is
not in the picture; on older Hyprland it captures the window's part of the screen,
where a floating window over the book would show. Windows on other workspaces and
hidden group tabs count as not on screen.

Rust verification (offline registry required):

```sh
cargo test --offline
cargo build --release --offline
```

Live validation on Plasma is still required for compositor permissions, scaling,
focus restoration, area selection, highlights and the tray host; Rust tests cover
window mapping, page-key mapping, screenshot pixels and the menu model.

## Interface languages

The settings window has a **Language** choice at the top: **System (<name>)** or
English, Deutsch, Français, Español, Italiano, Português, Nederlands, or Polski.
System uses the first non-empty `LC_ALL`, `LC_MESSAGES`, or `LANG`; unsupported
languages fall back to English. This choice is separate from the reader's text,
voice, and translation languages. It is stored as `interface_language` (`auto` or
a language code) in `$XDG_CONFIG_HOME/maprisma-narrator/settings.json`, defaulting
to `~/.config/maprisma-narrator/settings.json`. The settings window changes
immediately; the applet and tray pick up changes on their next refresh.

English wording is the gettext-style key: `tr('Start')` or
`trf('Reading: {0}', [window])`. Catalogs are bundled; nothing is downloaded.
No reader/narrator catalog was found in `/mnt/Data/Projects/omarchy*` (the only
translation directories found were AI Playground and AI Agents Map), so the base
`translations/<code>.json` files are empty and this port's translations live in
`translations/extra/<code>.json`. No original repository was modified.

After editing catalogs, run `tools/gen-translations`. It generates
`translations/compiled.json` for Rust, `settings/lib/translations.g.dart` for
Flutter, and `backend/translations_generated.py` for the setup bridge. Commit
these generated files with their catalogs. Check coverage, placeholders, desktop
entries, locale fallback, and generated-file consistency with:

```sh
python3 -m unittest discover -s tests -v
python3 -m unittest discover -s backend -p 'test_*.py'
cargo test --offline
cd settings && flutter test --no-pub
```

`backend/reader/` is the Screen Narrator reader with this app's additions (the COSMIC/KDE/Hyprland
desktop service client `cosmic_desktop.py`, and the fixes ported both ways, e.g. 1.4.1's check that
a local speech or translation server belongs to you before anything is sent; since 1.4.7 it is
checked on the connected socket itself, before the first byte). The port translates common
runtime statuses and readiness messages at its presentation boundaries; unknown
runtime messages, external tool output, and operating-system diagnostics retain
their original text. Device/model names, paths, filenames, book titles, and other
data retain their supplied values. The reader's known errors (also speech and
translation provider errors, and those inside "Voice test failed: …") are translated in the
settings window; reader-generated desktop notifications and unknown errors may remain English.
