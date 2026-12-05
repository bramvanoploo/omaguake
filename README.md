# OmaGuake

!!NO MANUAL SETUP REQUIRED !!

Just run...

```bash
omarchy plugin add https://github.com/bramvanoploo/omaguake.git --enable
```

... and the plugin will guide you if needed.


An [Omarchy](https://omarchy.org) status bar plugin and drop-down terminal mimicking **Guake** and **Yakuake**.

![OmaGuake Drop-down Terminal](preview.png)

## Features

- **Dropdown Overlay**:
  - Full-width (100%), 50% screen height by default (configurable width and height from 20% to 100%).
  - Smooth animated slide-down on summon and slide-up on hide.
  - Background-only translucency with desktop blur while keeping terminal text 100% opaque and crisp.
  - Live Omarchy theme synchronization (background, foreground, cursor, and 16-color ANSI palette).
  - Automatically hides when focus is lost (clicking outside the terminal window).

- **Tabbed Layout & Process Persistence**:
  - Starts with one tab open by default running the user's default Omarchy shell/terminal.
  - Tabs align to the **left** with active command and directory indicators.
  - **Persistent Sessions**: Backed by `tmux` under an isolated socket; commands, jobs, and shell states remain alive and survive Quickshell restarts or crashes.
  - **Auto-Reattach**: Reopens and reconnects to all existing open tabs automatically when Quickshell reloads.
  - Tabs bar is horizontally scrollable to accommodate many open sessions.
  - Pinned **`+`** button on the far right of the tab bar to quickly open new tabs.
  - Tab close button (`×`, shown whenever more than one tab is open) to terminate and close individual sessions cleanly.
  - **Pin** button in the tab bar toggles auto-hide on focus loss (accent-colored while pinned, so the panel stays open while you click around elsewhere).
  - Configurable tab bar position: **Bottom** (Guake style, default) or **Top** (Yakuake style).
  - Configurable panel alignment: **Left**, **Center** (default) or **Right** within the work area - relevant when the width is set below 100%, and always kept clear of the Omarchy bar wherever it is docked.
  - Built-in keyboard shortcuts for tab management (`Ctrl+Shift+T`, `Ctrl+Shift+W`, `Ctrl+Tab`, `Ctrl+Shift+Tab`, `Ctrl+1..9`; plain `Ctrl+T`/`Ctrl+W` stay in the shell for readline), panel height adjustment (`CTRL + SHIFT + +` / `CTRL + SHIFT + -` in 5% increments), and universal copy/paste (`Super+C`/`Super+V`, `Ctrl+Shift+C`/`Ctrl+Shift+V`, and active Hyprland universal clipboard bindings), plus middle-click to paste the system clipboard into tmux sessions.
  - **OSC 52 clipboard passthrough**: TUIs inside nested SSH sessions (e.g. `strata launch`) can copy to the local system clipboard via OSC 52 escape sequences; a lightweight relay (`scripts/osc52-relay.py`) applies them with `wl-copy`/`xclip`, since `qmltermwidget` and tmux both ignore OSC 52. Tab title indicators (command/directory) keep reporting the real foreground process through the relay. Clipboard-read queries are rejected by default for security to prevent remote terminal output from reading local clipboard contents without an explicit user paste action; opt in per session with the relay's `--allow-read` flag or `OMAGUAKE_CLIP_ALLOW_READ=1`. The clipboard tools themselves can be overridden with `OMAGUAKE_CLIP_COPY` / `OMAGUAKE_CLIP_PASTE`. The relay also neutralizes unpaired alternate-screen escape sequences, so crashed TUIs or dropped SSH connections cannot corrupt the scrollback view.

- **Summon Triggers**:
  - Global Keybinding: **`CTRL + SPACE`** suggested (or record any custom shortcut).
  - Trackpad Gestures:
    - **3-finger or 4-finger swipe down**: Show / summon terminal.
    - **3-finger or 4-finger swipe up**: Hide / dismiss terminal.
    - *Not enabled by default; configured with conflict checking via the settings overlay.*

- **Smart Conflict Validation & Resolution**:
  - When configuring keybindings, OmaGuake checks against active Hyprland bindings and Omarchy shortcuts.
  - If a conflict is detected, OmaGuake alerts you with the conflicting action, offers conflict-free alternatives, or lets you take ownership automatically.
  - Trackpad gestures are checked against existing gestures and 3-finger drag (`drag_3fg`) configurations.

- **Status Bar Integration**:
  - Status bar widget with terminal icon.
  - **Left-click**: Toggle OmaGuake dropdown terminal (automatically checks for `qmltermwidget` and offers a one-click installation dialog if missing).
  - **Right-click**: Open the plugin configuration overlay.

## Installation

```bash
omarchy plugin add https://github.com/bramvanoploo/omaguake.git --enable
```

> [!NOTE]
> - `qmltermwidget` (from the official `extra` repository) is required to render terminals inside the Quickshell overlay. If it is not yet installed, clicking the OmaGuake bar icon will prompt to install it automatically.
> - `tmux` is recommended to enable background session persistence and auto-restoration across shell restarts. If `tmux` is not present, OmaGuake automatically falls back to running `$SHELL` directly.

## Uninstall

1. Clean up Hyprland bindings and restore any user gestures that were disabled by OmaGuake (before removing the plugin directory)

```bash
python3 ~/.config/omarchy/plugins/bramvanoploo.omaguake/scripts/conflict-checker.py uninstall
```

2. Remove the plugin

```bash
omarchy plugin remove bramvanoploo.omaguake
```

If you already removed the plugin directory without running step 1, remove the `-- BEGIN bramvanoploo.omaguake ... -- END bramvanoploo.omaguake` block from `~/.config/hypr/bindings.lua` and uncomment any `-- Disabled by OmaGuake (replaced with OmaGuake gesture)` lines in your active Hyprland config files, then run `hyprctl reload`.

## Configuration

Right-click the OmaGuake bar icon (or click `⚙` in the terminal tab bar) to open the configuration overlay (all changes apply immediately in real time):

Settings persist in `~/.local/state/omarchy/bramvanoploo.omaguake/settings.json` (outside the watched plugin directory, so saving settings never reloads the plugin). Settings from older versions are migrated automatically on first launch.

- **Interface Language**: Follow system locale or choose from 15 supported languages.
- **Height**: Adjust dropdown panel height (20% – 100%, in 5% increments, with quick 30/50/75/100% preset buttons; can also be adjusted on the fly while the terminal is focused using **`CTRL + SHIFT + +`** to increase and **`CTRL + SHIFT + -`** to decrease, or by dragging the panel's bottom edge).
- **Width**: Adjust dropdown panel width (20% – 100%, default 100%, in 5% increments, with quick 50/75/90/100% preset buttons), placed by the panel alignment below (or by dragging a free side edge of the terminal area; a centered panel resizes from both edges).
- **Opacity**: Adjust terminal background opacity (20% – 100%, in 5% increments, with quick 50/75/90/100% preset buttons) while keeping terminal text and the tab bar 100% opaque.
- **Scroll Speed**: Adjust mouse wheel and trackpad scroll speed across 5 levels (from smooth/slow to tmux default).
- **Tabs Position**: Choose between Bottom (Guake) or Top (Yakuake).
- **Panel Alignment**: Place the panel on the **Left**, **Center** (default) or **Right** of the work area. Takes effect when the width is below 100%, and the placement always stays clear of the Omarchy bar whether it is docked top, bottom, left or right.
- **Keybinding**: Apply the suggested shortcut (`CTRL + SPACE`) or record any custom key chord with automatic conflict resolution.
- **Trackpad Gestures**: Configure 3-finger or 4-finger vertical swipe gestures with conflict checking.
- **Auto-hide**: Toggle auto-hide on focus loss.
- **Follow System Theme**: When on (default), the terminal is recolored to match the active Omarchy theme (background, text, ANSI palette); theme changes are pushed to live terminals by `scripts/sync-theme.py`. When off, the base qmltermwidget scheme is restored instead (`sync-theme.py --reset`).

## Architecture & Third-Party Dependencies

### [QMLTermWidget](https://github.com/Swordfish90/qmltermwidget)
- **License**: [GPL-2.0](https://github.com/Swordfish90/qmltermwidget/blob/master/LICENSE)
- **How it is used**: OmaGuake uses `qmltermwidget` from the official repositories (`extra`) to provide native hardware-accelerated terminal emulation directly inside the Quickshell Qt overlay. It handles PTY allocation, font glyph rendering, VT100/ANSI sequences, selection, and clipboard integration. The plugin automatically checks for this dependency on first launch and offers one-click automatic installation via `pacman`.

### [tmux](https://github.com/tmux/tmux) (Session Backend)
- **License**: ISC / BSD
- **How it is used**: OmaGuake manages background sessions using an isolated `tmux` socket (`-L omaguake`) with its status bar strictly disabled (`status off`). This preserves running commands, buffers, and tab states across desktop shell crashes and restarts, automatically reconnecting them upon startup.

## License

MIT © Bram van Oploo
