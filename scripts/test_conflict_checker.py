#!/usr/bin/env python3
"""
Regression tests for scripts/conflict-checker.py: chord normalization and the
~/.config/hypr/bindings.lua block rewrite. These are the paths that damage a
working desktop when wrong (a bad regex loses the user's keybindings), so they
are pinned here against a temp file - no real config is ever touched.
"""

import importlib.util
import os
import pathlib
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location(
    "conflict_checker", os.path.join(HERE, "conflict-checker.py")
)
cc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cc)


class TestNormalizeChord(unittest.TestCase):
    def test_symbol_base_keys(self):
        # The QML recorder emits "+", "=" and "-" as the base key.
        # Regression: the old chord.split("+")-style cleanup destroyed the
        # plus key, and the apply flow then silently wrote the block without
        # any hl.bind line after removing the user's old block.
        cases = {
            "CTRL + +": "CTRL + PLUS",
            "CTRL + =": "CTRL + EQUAL",
            "CTRL + -": "CTRL + MINUS",
            "CTRL + SHIFT + +": "CTRL+SHIFT + PLUS",
        }
        for chord, expected in cases.items():
            norm, mods, key = cc.normalize_key_chord(chord)
            self.assertEqual(norm, expected, chord)
            self.assertTrue(cc.is_safe_key(key), chord)

    def test_spaced_and_compact_forms(self):
        self.assertEqual(cc.normalize_key_chord("CTRL + GRAVE")[0], "CTRL + GRAVE")
        self.assertEqual(cc.normalize_key_chord("SUPER + SHIFT + GRAVE")[0], "SHIFT+SUPER + GRAVE")
        self.assertEqual(cc.normalize_key_chord("CTRL+SPACE")[0], "CTRL + SPACE")
        self.assertEqual(cc.normalize_key_chord("CTRL,,SPACE")[0], "CTRL + SPACE")
        self.assertEqual(cc.normalize_key_chord("F12")[0], "F12")

    def test_invalid_chords_rejected(self):
        self.assertIsNone(cc.normalize_key_chord("CTRL + FOO")[0])
        self.assertIsNone(cc.normalize_key_chord("")[0])
        self.assertIsNone(cc.normalize_key_chord(None)[0])


class TestApplyConfiguration(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        lua = pathlib.Path(self.tmp.name) / "bindings.lua"
        lua.write_text("-- user's own bindings\nhl.bind(\"SUPER + RETURN\", hl.dsp.exec(\"term\"))\n")
        patchers = [
            mock.patch.object(cc, "BINDINGS_LUA", lua),
            mock.patch.object(cc, "get_hyprctl_binds", lambda: []),
            mock.patch.object(cc.subprocess, "run", lambda *a, **k: None),  # hyprctl reload
        ]
        for p in patchers:
            p.start()
            self.addCleanup(p.stop)
        self.lua = lua

    def content(self):
        return self.lua.read_text(encoding="utf-8")

    def test_symbol_chord_writes_a_bind(self):
        res = cc.apply_configuration("CTRL + =", False)
        self.assertTrue(res["success"], res)
        text = self.content()
        self.assertIn('hl.bind("CTRL + EQUAL"', text)
        self.assertIn("-- BEGIN bramvanoploo.omaguake", text)
        self.assertIn("-- END bramvanoploo.omaguake", text)
        # user's own binding survives untouched
        self.assertIn('hl.bind("SUPER + RETURN"', text)

    def test_apply_twice_keeps_single_block(self):
        self.assertTrue(cc.apply_configuration("CTRL + EQUAL", False)["success"])
        self.assertTrue(cc.apply_configuration("CTRL + SPACE", False)["success"])
        text = self.content()
        self.assertEqual(text.count("-- BEGIN bramvanoploo.omaguake"), 1)
        self.assertIn('hl.bind("CTRL + SPACE"', text)
        self.assertNotIn("CTRL + EQUAL", text)

    def test_unbind_conflicts_emits_hl_unbind(self):
        res = cc.apply_configuration("CTRL + GRAVE", False, unbind_conflicts=True)
        self.assertTrue(res["success"], res)
        text = self.content()
        self.assertIn('hl.unbind("CTRL + GRAVE")', text)
        self.assertIn('hl.bind("CTRL + GRAVE"', text)


class TestEnsureBlurRule(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.lua = pathlib.Path(self.tmp.name) / "bindings.lua"
        patchers = [
            mock.patch.object(cc, "BINDINGS_LUA", self.lua),
            mock.patch.object(cc.subprocess, "run", lambda *a, **k: None),  # hyprctl reload
        ]
        for p in patchers:
            p.start()
            self.addCleanup(p.stop)

    def test_creates_block_and_keeps_user_content(self):
        self.lua.write_text('hl.bind("SUPER + RETURN", hl.dsp.exec("term"))\n')
        res = cc.ensure_blur_rule()
        self.assertTrue(res["success"], res)
        self.assertTrue(res["changed"])
        text = self.lua.read_text()
        self.assertIn(cc.BLUR_RULE, text)
        self.assertIn('hl.bind("SUPER + RETURN"', text)
        self.assertEqual(text.count("-- BEGIN bramvanoploo.omaguake"), 1)

    def test_idempotent(self):
        self.lua.write_text("x\n")
        cc.ensure_blur_rule()
        res = cc.ensure_blur_rule()
        self.assertTrue(res["success"])
        self.assertFalse(res["changed"])
        self.assertEqual(self.lua.read_text().count(cc.BLUR_RULE), 1)

    def test_old_block_without_blur_gains_it_and_keeps_bind(self):
        # Blocks written before the blur rule existed: only the bind line.
        self.lua.write_text(
            "-- user stuff\n"
            "-- BEGIN bramvanoploo.omaguake\n"
            'hl.bind("CTRL + SPACE", hl.dsp.global("bramvanoploo.omaguake:toggle"), { dont_inhibit = true })\n'
            "-- OmaGuake Gestures: 3-finger swipe down to show, swipe up to hide\n"
            "-- END bramvanoploo.omaguake\n"
        )
        res = cc.ensure_blur_rule()
        self.assertTrue(res["success"], res)
        self.assertTrue(res["changed"])
        text = self.lua.read_text()
        self.assertIn(cc.BLUR_RULE, text)
        self.assertIn('hl.bind("CTRL + SPACE"', text)
        self.assertIn("-- OmaGuake Gestures:", text)
        self.assertEqual(text.count("-- BEGIN bramvanoploo.omaguake"), 1)

    def test_hand_edited_block_is_refused_untouched(self):
        # A bind hand-wrapped across lines: continuation lines match none of
        # the generated prefixes. Rewriting would drop them and break every
        # keybind in the file on reload, so refuse and leave the file alone.
        src = (
            "-- BEGIN bramvanoploo.omaguake\n"
            'hl.bind("CTRL + SPACE",\n'
            '    hl.dsp.global("bramvanoploo.omaguake:toggle"))\n'
            "-- END bramvanoploo.omaguake\n"
        )
        self.lua.write_text(src)
        res = cc.ensure_blur_rule()
        self.assertFalse(res["success"], res)
        self.assertEqual(self.lua.read_text(), src)

    def test_symlinked_bindings_rewritten_through_the_link(self):
        # A dotfile tracked in a git repo is commonly a symlink. The update
        # must change the real file behind it and leave the link intact;
        # renaming the pathname would silently un-symlink it (review note
        # on the v1.2.0 marketplace verification).
        real = pathlib.Path(self.tmp.name) / "tracked-bindings.lua"
        real.write_text('hl.bind("SUPER + RETURN", hl.dsp.exec("term"))\n')
        self.lua.symlink_to(real)
        res = cc.ensure_blur_rule()
        self.assertTrue(res["success"], res)
        self.assertTrue(self.lua.is_symlink())
        text = real.read_text()
        self.assertIn(cc.BLUR_RULE, text)
        self.assertIn('hl.bind("SUPER + RETURN"', text)
        res2 = cc.ensure_blur_rule()
        self.assertTrue(res2["success"])
        self.assertFalse(res2["changed"])
        self.assertTrue(self.lua.is_symlink())

    def test_rewrite_preserves_private_mode_and_owner(self):
        # Review note on v1.2.1: the replacement file used to be created
        # under the process umask, so rewriting a 0600 bindings.lua (through
        # its symlink or not) silently broadened it to e.g. 0644. The temp
        # file must inherit the target's exact mode and ownership instead.
        real = pathlib.Path(self.tmp.name) / "tracked-bindings.lua"
        real.write_text('hl.bind("SUPER + RETURN", hl.dsp.exec("term"))\n')
        os.chmod(real, 0o600)
        self.lua.symlink_to(real)
        res = cc.ensure_blur_rule()
        self.assertTrue(res["success"], res)
        self.assertEqual(os.stat(real).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(real).st_uid, os.getuid())
        self.assertTrue(self.lua.is_symlink())
        # No temp file left behind next to the real config.
        self.assertFalse([p for p in pathlib.Path(self.tmp.name).iterdir()
                          if ".tmp." in p.name])

    def test_plain_file_mode_not_broadened(self):
        self.lua.write_text("x\n")
        os.chmod(self.lua, 0o640)
        res = cc.ensure_blur_rule()
        self.assertTrue(res["success"], res)
        self.assertEqual(os.stat(self.lua).st_mode & 0o777, 0o640)


if __name__ == "__main__":
    unittest.main()
