#!/usr/bin/env python3
"""
Regression tests for scripts/sync-theme.py build_reset_bytes(): the "Follow
System Theme" off-switch reverts live terminals by pushing the base qmltermwidget
scheme back over OSC. Slot math is the fragile part - ColorNIntense must land in
slot N+8 (not overwrite ColorN), and the Foreground/Background sections must go
out as OSC 10/11 (default text/background), not as palette entries 4;10/4;11.
"""

import importlib.util
import os
import pathlib
import re
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURE = os.path.join(HERE, os.pardir, "tests", "fixtures", "DarkPastels.colorscheme")
spec = importlib.util.spec_from_file_location("sync_theme", os.path.join(HERE, "sync-theme.py"))
st = importlib.util.module_from_spec(spec)
spec.loader.exec_module(st)

SEG = re.compile(r"\x1b\](.*?)(\x07|\x1b\\)")


def segments(osc_bytes):
    return [m.group(1) for m in SEG.finditer(osc_bytes.decode())]


class TestBuildResetBytes(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.NamedTemporaryFile("w", suffix=".colorscheme", delete=False)
        self.addCleanup(os.unlink, self.tmp.name)
        self._orig_path = st.BASE_SCHEME_PATH
        self.addCleanup(setattr, st, "BASE_SCHEME_PATH", self._orig_path)
        st.BASE_SCHEME_PATH = self.tmp.name

    def write_scheme(self, text):
        self.tmp.write(text)
        self.tmp.flush()

    def test_slot_mapping_and_fg_bg(self):
        lines = ["[General]\n"]
        for n in range(8):
            lines.append(f"[Color{n}]\nColor={n},{n},{n}\n")
            lines.append(f"[Color{n}Intense]\nColor={n + 16},{n + 16},{n + 16}\n")
        lines.append("[Foreground]\nColor=200,200,200\n")
        lines.append("[ForegroundIntense]\nColor=201,201,201\n")
        lines.append("[Background]\nColor=44,44,44\n")
        lines.append("[BackgroundIntense]\nColor=45,45,45\n")
        self.write_scheme("".join(lines))

        segs = segments(st.build_reset_bytes())

        for n in range(8):
            self.assertIn(f"4;{n};#{n:02x}{n:02x}{n:02x}", segs)
            self.assertIn(f"4;{n + 8};#{n + 16:02x}{n + 16:02x}{n + 16:02x}", segs)
        # Default fg/bg travel as OSC 10/11, and each palette slot appears once.
        self.assertIn("10;#c8c8c8", segs)
        self.assertIn("11;#2c2c2c", segs)
        # The theme push sets selection via OSC 17/19; the base scheme defines
        # none and qtermwidget then draws it inverted: selection bg = scheme
        # fg, selection fg = scheme bg. The reset must restore that pair.
        self.assertIn("17;#c8c8c8", segs)
        self.assertIn("19;#2c2c2c", segs)
        self.assertEqual(len([s for s in segs if s.startswith("4;")]), 16)
        # The never-drawn Intense fg/bg variants must not leak in at all.
        joined = "\x07".join(segs)
        self.assertNotIn("#c9c9c9", joined)
        self.assertNotIn("#2d2d2d", joined)

    def test_missing_file_is_a_noop(self):
        st.BASE_SCHEME_PATH = self.tmp.name + ".missing"
        self.assertEqual(st.build_reset_bytes(), b"")

    def test_committed_fixture_scheme(self):
        # tests/fixtures/DarkPastels.colorscheme is a copy of the installed
        # base scheme, committed so this runs in CI (no qmltermwidget there).
        st.BASE_SCHEME_PATH = FIXTURE
        segs = segments(st.build_reset_bytes())
        for slot in range(16):
            self.assertEqual(len([s for s in segs if s.startswith(f"4;{slot};")]), 1)
        for osc in ("10;", "11;", "17;", "19;"):
            self.assertEqual(len([s for s in segs if s.startswith(osc)]), 1)


def scheme_fg_bg(path):
    """Foreground/Background colors of a .colorscheme file as #rrggbb."""
    scheme = {}
    section = None
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            m = re.match(r"^\[(Foreground|Background)\]$", line.strip())
            if m:
                section = m.group(1)
            elif section:
                m = re.match(r"^Color=(\d+),(\d+),(\d+)", line)
                if m:
                    scheme[section] = "#%02x%02x%02x" % tuple(int(x) for x in m.groups())
                    section = None
    return scheme


class TestRestoreConstantsDrift(unittest.TestCase):
    """TerminalView.qml's off-restore constants must match the base scheme
    file - otherwise turning "Follow System Theme" off leaves theme colors
    behind and nothing in the QML suite can catch it."""

    QML = os.path.join(HERE, os.pardir, "TerminalView.qml")
    # Same path sync-theme.py reads at runtime - one source, no drift.
    INSTALLED = st.BASE_SCHEME_PATH

    def test_constants_match_fixture(self):
        scheme = scheme_fg_bg(FIXTURE)
        with open(self.QML, encoding="utf-8") as fh:
            qml = fh.read()
        for prop, key in (("baseSchemeForeground", "Foreground"),
                          ("baseSchemeBackground", "Background")):
            m = re.search(prop + r':\s*"(#[0-9a-fA-F]{6})"', qml)
            self.assertIsNotNone(m, prop + " missing in TerminalView.qml")
            self.assertEqual(m.group(1).lower(), scheme[key].lower(),
                             prop + " drifted from scheme " + key + " " + scheme[key])

    @unittest.skipUnless(os.path.isfile(INSTALLED), "needs qmltermwidget installed")
    def test_fixture_matches_installed_scheme(self):
        # The runtime reads the installed file; if it diverges from the
        # committed fixture, the fixture stops modelling reality - refresh it.
        self.assertEqual(
            pathlib.Path(self.INSTALLED).read_bytes(),
            pathlib.Path(FIXTURE).read_bytes(),
            "tests/fixtures copy differs from the installed DarkPastels scheme",
        )


class TestResetFlag(unittest.TestCase):
    """main()'s --reset flag must route build_reset_bytes() to the TTY
    writer; without it, emit runs with no argument (live theme palette)."""

    def setUp(self):
        self.tmp = tempfile.NamedTemporaryFile("w", suffix=".colorscheme", delete=False)
        self.tmp.write("[Foreground]\nColor=200,200,200\n[Background]\nColor=44,44,44\n")
        self.tmp.flush()
        self.addCleanup(os.unlink, self.tmp.name)
        self._orig_path = st.BASE_SCHEME_PATH
        self.addCleanup(setattr, st, "BASE_SCHEME_PATH", self._orig_path)
        st.BASE_SCHEME_PATH = self.tmp.name

    def test_reset_flag_pushes_base_scheme(self):
        with mock.patch.object(st, "emit_live_osc_to_ttys") as emit:
            with mock.patch.object(sys, "argv", ["sync-theme.py", "--reset"]):
                st.main()
        self.assertEqual(emit.call_count, 1)
        osc = emit.call_args[0][0]
        self.assertIn("10;#c8c8c8", segments(osc))
        self.assertIn("11;#2c2c2c", segments(osc))
        self.assertIn("17;#c8c8c8", segments(osc))

    def test_no_flag_pushes_no_explicit_bytes(self):
        with mock.patch.object(st, "emit_live_osc_to_ttys") as emit:
            with mock.patch.object(sys, "argv", ["sync-theme.py"]):
                st.main()
        # emit computes the live theme palette itself: called with no args.
        self.assertEqual(emit.call_args, mock.call())


if __name__ == "__main__":
    unittest.main()
