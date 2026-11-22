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


if __name__ == "__main__":
    unittest.main()
