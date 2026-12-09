# Changelog

Earlier releases: see the git tags (`v1.4.6` and older) and their commit messages.

## 1.4.15

- Window handling and app skins of the settings window, panel applet and tray now come from the shared Maprisma kit (no visible change). A window moved shortly before hiding keeps its new place.

## 1.4.14

- Shared Maprisma kit 0.5.1: crashes and errors of the settings window are now written to a private error log (~/.local/state/maprisma-narrator/errors.log).

## 1.4.13

- Tray (KDE Plasma, Hyprland) on the shared maprisma-kit-tray 0.4.0: same menu, clicks and icons; the panel gets only the updates it needs, and opening the menu asks the reader for its status once per opening.

## 1.4.12

- Shared maprisma-kit 0.4.3: llama.cpp only offers models that can load, and shows a clear "no models" note when it has none.

## 1.4.11

- Bar applet on Rust maprisma-kit 0.3.1 (look refresh off the UI thread) and its corners now follow COSMIC theme changes.

## 1.4.10

- Shared maprisma-kit 0.4.1 (performance fixes for watchers, Hyprland polling and look parsing) and a lighter bar/tray helper.

## 1.4.9

- Self-update & desktop compatibility hints: wired `maprisma-kit` v0.4.0 (`UpdateHeaderButton` and
  `UpdateSettingsSection`) in the settings app and `maprisma-kit-rs` v0.3.0 (`update_ui`) in the
  COSMIC panel applet.

## 1.4.8

- Setup: `install.sh` (`setup_backend.py --migrate --sync-app`) now refreshes the reader code in
  `~/.local/share/kindle-reader/app` automatically whenever setup was already completed and the
  runtime receipt is still current (`requirements-base.txt` unchanged), so code-only updates no
  longer ask to run setup again.

## 1.4.7

- Loopback model, speech and translation servers: the owner is checked on the connected socket
  itself, before the first byte. The socket that accepted exactly this connection
  (`/proc/net/tcp`, `tcp6`) must be yours; otherwise the connection is closed unused ("Nothing
  sent: …"). A listener look-up before connecting no longer decides (settings app:
  `checkLoopbackPeer`; reader backend: `require_own_peer`).
- maprisma-kit v0.3.5 (852cb6d): Copilot always runs with `--deny-tool=read --disable-builtin-mcps`;
  the shipped helpers catalog is version 7.
- Tray: the status icon registers with a well-known bus name (Quickshell unregistration bug).
