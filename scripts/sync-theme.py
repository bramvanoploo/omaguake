#!/usr/bin/env python3
"""
Sync Omarchy theme colors and ANSI palette to OmaGuake dropdown terminal.
Emits OSC escape sequences directly to active OmaGuake tmux client and pane PTYs.
"""

import os
import pathlib
import re
import subprocess
import sys

HOME = pathlib.Path.home()
THEME_DIR = HOME / ".local/state/omarchy/current/theme"
THEME_NAME_FILE = HOME / ".local/state/omarchy/current/theme.name"


def parse_colors_toml(path):
    colors = {}
    if not path.is_file():
        return colors
    try:
        for line in path.read_text(encoding="utf-8").splitlines():
            m = re.match(r"^\s*([a-zA-Z0-9_-]+)\s*=\s*[\"']?#?([0-9a-fA-F]{6})", line)
            if m:
                colors[m.group(1)] = f"#{m.group(2)}"
    except Exception as e:
        sys.stderr.write(f"Error reading colors.toml: {e}\n")
    return colors


def get_current_theme_slug():
    name = "default"
    if THEME_NAME_FILE.is_file():
        try:
            content = THEME_NAME_FILE.read_text(encoding="utf-8").strip()
            if content:
                name = content
        except Exception:
            pass
    slug = re.sub(r"[^a-zA-Z0-9]+", "_", name.lower()).strip("_")
    return slug or "default"


def build_osc_bytes():
    """Obtain OSC palette escape sequences via omarchy-theme-osc or fallback parser."""
    colors_toml_path = THEME_DIR / "colors.toml"
    try:
        proc = subprocess.run(
            ["omarchy-theme-osc", str(colors_toml_path)],
            capture_output=True,
            timeout=1.5,
        )
        if proc.returncode == 0 and proc.stdout:
            return proc.stdout
    except Exception:
        pass

    colors = parse_colors_toml(colors_toml_path)
    if not colors:
        return b""

    parts = []
    osc_map = [
        (10, "foreground"),
        (11, "background"),
        (12, "cursor"),
        (17, "selection_background"),
        (19, "selection_foreground"),
    ]
    for code, key in osc_map:
        if key in colors:
            parts.append(f"\033]{code};{colors[key]}\007")

    for i in range(16):
        key = f"color{i}"
        if key in colors:
            parts.append(f"\033]4;{i};{colors[key]}\007")

    return "".join(parts).encode("utf-8")


# Base qmltermwidget scheme the terminal starts with (must match the
# colorScheme chosen in TerminalView.qml); tests point this at a temp file.
BASE_SCHEME_PATH = "/usr/lib/qt6/qml/QMLTermWidget/color-schemes/DarkPastels.colorscheme"


def build_reset_bytes():
    """OSC bytes restoring the terminal's base qmltermwidget scheme.

    Used when the user turns off "Follow System Theme": pushing the base
    scheme's own colors through the same OSC channel reverts the palette
    deterministically (OSC 110/111/112 reset semantics are unreliable in
    qtermwidget).
    """
    if not os.path.isfile(BASE_SCHEME_PATH):
        return b""
    try:
        text = pathlib.Path(BASE_SCHEME_PATH).read_text(encoding="utf-8")
    except OSError:
        return b""
    out = bytearray()
    defaults = {}
    osc_target = None  # "4;N" for a palette slot, "10"/"11" for default fg/bg
    for line in text.splitlines():
        m = re.match(r"^\[(Color\d+(?:Intense)?|Foreground(?:Intense)?|Background(?:Intense)?)\]", line)
        if m:
            name = m.group(1)
            if name.startswith("Color"):
                n = int(name[5])
                # ColorN is palette slot N, ColorNIntense is slot N+8.
                osc_target = f"4;{8 + n if name.endswith('Intense') else n}"
            elif name == "Foreground":
                # Default text/background are OSC 10/11, not palette slots.
                osc_target = "10"
            elif name == "Background":
                osc_target = "11"
            else:
                # ForegroundIntense/BackgroundIntense are never drawn.
                osc_target = None
            continue
        m = re.match(r"^Color=(\d+),(\d+),(\d+)", line)
        if m and osc_target is not None:
            r, g, b = (int(x) for x in m.groups())
            hexcol = f"#{r:02x}{g:02x}{b:02x}"
            out += f"\x1b]{osc_target};{hexcol}\x07".encode()
            if osc_target == "10":
                defaults["fg"] = hexcol
            elif osc_target == "11":
                defaults["bg"] = hexcol
            osc_target = None
    # The theme push also sets the selection via OSC 17/19. The base
    # scheme defines no [Selection] entry, and qtermwidget then draws it
    # inverted: selection bg = scheme fg, selection fg = scheme bg.
    if "fg" in defaults and "bg" in defaults:
        out += f"\x1b]17;{defaults['fg']}\x07\x1b]19;{defaults['bg']}\x07".encode()
    return bytes(out)


def emit_live_osc_to_ttys(osc_bytes=None):
    """Emit OSC sequences directly to all active OmaGuake tmux client and pane TTYs."""
    if osc_bytes is None:
        osc_bytes = build_osc_bytes()
    if not osc_bytes:
        return

    ttys = set()
    for subcmd in [
        ["tmux", "-L", "omaguake", "list-clients", "-F", "#{client_tty}"],
        ["tmux", "-L", "omaguake", "list-panes", "-a", "-F", "#{pane_tty}"],
    ]:
        try:
            proc = subprocess.run(
                subcmd,
                capture_output=True,
                text=True,
                timeout=1.0,
            )
            if proc.returncode == 0:
                for line in proc.stdout.splitlines():
                    t = line.strip()
                    if t.startswith("/dev/pts/"):
                        ttys.add(t)
        except Exception:
            pass

    for tty in ttys:
        try:
            fd = os.open(tty, os.O_WRONLY | os.O_NONBLOCK)
            try:
                os.write(fd, osc_bytes)
            finally:
                os.close(fd)
        except Exception:
            pass


def main():
    if "--reset" in sys.argv[1:]:
        emit_live_osc_to_ttys(build_reset_bytes())
    else:
        emit_live_osc_to_ttys()
    print(f"Omaguake_{get_current_theme_slug()}")


if __name__ == "__main__":
    main()
