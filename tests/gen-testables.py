#!/usr/bin/env python3
"""Generate test-instantiable variants of the window-rooted sources.

Overlay.qml and DependencyDialog.qml root on quickshell's PanelWindow, whose
attached/built-in members (anchors {..}, margins {..}, exclusionMode,
surfaceFormat, mask: Region) cannot exist on the pure-QML shim PanelWindow
used for qmltestrunner runs. This script rewrites just those bits, keeping
all logic byte-identical:

  PanelWindow            -> QS.PanelWindow   (import Quickshell as QS)
  anchors {..} blocks    -> removed
  margins {..} blocks    -> removed
  exclusionMode: ...     -> removed (single line)
  surfaceFormat.*: ...   -> removed (single line)
  mask: Region {..}      -> removed
  visible: <expr>        -> visible: false (only direct PanelWindow members;
                         the shim has no real surface to map)
  import "i18n.js"       -> import "../i18n.js" (file lives in tests/)
  (adds) import "../"    -> repo-root types (ConfigManager, SettingsOverlay, ...)
  DependencyDialog {     -> DependencyDialogTestable { (window-rooted child)
  SettingsOverlay {      -> SettingsOverlayTestable { (window-rooted child)
  BarWidget { (root)     -> QSU.BarWidget { in BarWidgetTestable, to keep the
                         qs.Ui base even though import "../" adds the real
                         BarWidget type (which needs the Testable swap)

The shim PanelWindow supplies width/height/screen so the sources' geometry
bindings keep working.

Run from the repo root: python3 tests/gen-testables.py
Outputs: tests/OverlayTestable.qml, tests/DependencyDialogTestable.qml,
         tests/BarWidgetTestable.qml
"""
import re
import sys

BLOCKS = ("anchors {", "margins {", "mask: Region {", "WlrLayershell.")
LINE_RE = re.compile(r"^\s*(exclusionMode:|surfaceFormat\.|WlrLayershell\.[a-zA-Z]+:)")


def transform(path, out_path, bar_root=False):
    src = open(path, encoding="utf-8").read()
    src = src.replace("\nimport Quickshell\n", "\nimport Quickshell\nimport Quickshell as QS\n", 1)
    # The generated files live in tests/, so i18n.js sits next to the ".."
    # import (the repo root), one level up from the test file. The explicit
    # ".." import also gives access to the repo-root QML types.
    src = re.sub(r'import "i18n\.js"( as \w+)?',
                 r'import "../i18n.js"\1\nimport "../"', src, count=1)
    src = src.replace('import ".."', 'import "../.."')
    src = re.sub(r"^(\s*)PanelWindow \{", r"\1QS.PanelWindow {", src, count=2, flags=re.M)
    # Window-rooted DependencyDialog cannot compile against the shim; the
    # generated Testable variant can, and shares the same file directory.
    src = re.sub(r"\bDependencyDialog \{", "DependencyDialogTestable {", src)
    src = re.sub(r"\bSettingsOverlay \{", "SettingsOverlayTestable {", src)
    # Lazy createComponent URLs resolve against the *generated* file's dir,
    # so repo-root components must go one level up here too (this lets the
    # Overlay testable run createTab for real in tests).
    src = src.replace('Qt.createComponent("TerminalView.qml")',
                      'Qt.createComponent("../TerminalView.qml")')
    if bar_root:
        # Alias the qs.Ui base so it does not collide with the repo-root
        # BarWidget type added by import ".." above.
        src = src.replace("\nimport qs.Ui\n", "\nimport qs.Ui\nimport qs.Ui as QSU\n", 1)
        src = re.sub(r"^(\s*)BarWidget \{", r"\1QSU.BarWidget {", src, count=1, flags=re.M)
    lines = src.splitlines()
    kept, i, removed = [], 0, []
    while i < len(lines):
        stripped = lines[i].strip()
        for b in BLOCKS:
            if stripped.startswith(b):
                depth = lines[i].count("{") - lines[i].count("}")
                parens = lines[i].count("(") - lines[i].count(")")
                brackets = lines[i].count("[") - lines[i].count("]")
                j = i
                while depth > 0 or parens > 0 or brackets > 0:
                    j += 1
                    if j >= len(lines):
                        sys.exit(f"unbalanced block at {path}:{i + 1}: {stripped}")
                    depth += lines[j].count("{") - lines[j].count("}")
                    parens += lines[j].count("(") - lines[j].count(")")
                    brackets += lines[j].count("[") - lines[j].count("]")
                removed.append(lines[i].strip())
                i = j + 1
                break
        else:
            if LINE_RE.match(lines[i]):
                removed.append(stripped)
            else:
                kept.append(lines[i])
            i += 1

    open(out_path, "w", encoding="utf-8").write("\n".join(kept) + "\n")
    print(f"{out_path}: removed {len(removed)} window-only assignments")
    for r in removed:
        print("  -", r)


transform("Overlay.qml", "tests/OverlayTestable.qml")
transform("DependencyDialog.qml", "tests/DependencyDialogTestable.qml")
transform("SettingsOverlay.qml", "tests/SettingsOverlayTestable.qml")
transform("BarWidget.qml", "tests/BarWidgetTestable.qml", bar_root=True)
