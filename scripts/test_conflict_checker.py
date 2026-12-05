#!/usr/bin/env python3
"""
Regression tests for scripts/conflict-checker.py: chord normalization and the
~/.config/hypr/bindings.lua block rewrite. These are the paths that damage a
working desktop when wrong (a bad regex loses the user's keybindings), so they
are pinned here against a temp file - no real config is ever touched.
"""

import errno
import importlib.util
import json
import os
import pathlib
import stat
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location(
    "conflict_checker", os.path.join(HERE, "conflict-checker.py")
)
cc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cc)

# POSIX ACL tags + xattr layout for building a system.posix_acl_access value.
# entry = <HHI> (e_tag, e_perm, e_id), preceded by a <I> version (== 2).
ACL_USER_OBJ, ACL_USER, ACL_GROUP_OBJ, ACL_MASK, ACL_OTHER = 0x01, 0x02, 0x04, 0x10, 0x20


def acl_bytes(entries):
    return struct.pack("<I", 2) + b"".join(struct.pack("<HHI", *e) for e in entries)


def set_acl_if_supported(path, value):
    """Return True if the ACL was installed (fs supports ACLs), False to skip."""
    try:
        os.setxattr(path, "system.posix_acl_access", value)
    except OSError:
        return False
    return True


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
        restore_file = pathlib.Path(self.tmp.name) / "state" / "pending-restore.json"
        patchers = [
            mock.patch.object(cc, "BINDINGS_LUA", lua),
            mock.patch.object(cc, "HYPR_DIR", pathlib.Path(self.tmp.name)),
            mock.patch.object(cc, "RESTORE_STATE_FILE", restore_file),
            mock.patch.object(cc, "get_hyprctl_binds", lambda: []),
            mock.patch.object(cc.subprocess, "run", lambda *a, **k: None),  # hyprctl reload
        ]
        for p in patchers:
            p.start()
            self.addCleanup(p.stop)
        self.lua = lua
        self.restore_file = restore_file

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
        res = cc.apply_configuration("CTRL + GRAVE", False, unbind_key=True)
        self.assertTrue(res["success"], res)
        text = self.content()
        self.assertIn('hl.unbind("CTRL + GRAVE")', text)
        self.assertIn('hl.bind("CTRL + GRAVE"', text)

    def test_key_override_never_disables_gestures(self):
        cfg = pathlib.Path(self.tmp.name) / "input.lua"
        gesture_src = 'hl.gesture({ fingers = 3, direction = "down" })\n'
        cfg.write_text(gesture_src)
        res = cc.apply_configuration(
            "CTRL + SPACE", True, 3, unbind_key=True, disable_gestures=False
        )
        self.assertFalse(res["success"])
        self.assertEqual(res.get("conflict_type"), "gesture")
        self.assertEqual(cfg.read_text(), gesture_src)
        self.assertNotIn("BEGIN bramvanoploo.omaguake", self.content())

    def test_gesture_override_never_unbinds_key(self):
        self.lua.write_text('hl.bind("CTRL + SPACE", hl.dsp.exec("term"))\n')
        cfg = pathlib.Path(self.tmp.name) / "input.lua"
        gesture_src = 'hl.gesture({ fingers = 3, direction = "down" })\n'
        cfg.write_text(gesture_src)
        res = cc.apply_configuration(
            "CTRL + SPACE", True, 3, unbind_key=False, disable_gestures=True
        )
        self.assertFalse(res["success"])
        self.assertEqual(res.get("conflict_type"), "key")
        self.assertNotIn('hl.unbind("CTRL + SPACE")', self.content())
        self.assertEqual(cfg.read_text(), gesture_src)

    def test_existing_key_unbind_preserved_when_toggling_gestures(self):
        self.assertTrue(
            cc.apply_configuration("CTRL + SPACE", False, unbind_key=True)["success"]
        )
        res = cc.apply_configuration(
            "CTRL + SPACE", True, 3, unbind_key=False, disable_gestures=False
        )
        self.assertTrue(res["success"], res)
        text = self.content()
        self.assertIn('hl.unbind("CTRL + SPACE")', text)
        self.assertIn('hl.gesture({ fingers = 3', text)

    def test_invalid_chord_with_unbind_key_rejected(self):
        before = self.content()
        res = cc.apply_configuration("CTRL + INVALID_KEY", False, unbind_key=True)
        self.assertFalse(res["success"])
        self.assertFalse(res.get("partial", False))
        self.assertEqual(self.content(), before)

    def test_partial_gesture_failure_reports_partial_and_restores(self):
        cfg_ok = pathlib.Path(self.tmp.name) / "a_ok.lua"
        cfg_fail = pathlib.Path(self.tmp.name) / "z_fail.lua"
        orig_a = 'hl.gesture({ fingers = 3, direction = "down" })\n'
        orig_b = 'hl.gesture({ fingers = 3, direction = "up" })\n'
        orig_lua = self.content()
        cfg_ok.write_text(orig_a)
        cfg_fail.write_text(orig_b)
        real_atomic_write = cc.atomic_write

        def fail_second_gesture(path, content, expected=cc._NO_EXPECTED, on_staged=None):
            if pathlib.Path(path) == cfg_fail:
                raise PermissionError("simulated failure on second gesture file")
            return real_atomic_write(path, content, expected, on_staged=on_staged)

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc, "atomic_write", fail_second_gesture):
            res = cc.apply_configuration(
                "CTRL + SPACE",
                True,
                3,
                unbind_key=False,
                disable_gestures=True,
                approved_gesture_files=approved,
            )

        self.assertFalse(res["success"])
        self.assertTrue(res["partial"])
        self.assertTrue(res["can_restore"])
        self.assertTrue(res["bindings_updated"])
        self.assertEqual(res["gestures_updated"], [str(cfg_ok)])
        self.assertEqual(len(res["gestures_failed"]), 1)
        self.assertEqual(res["gestures_failed"][0]["path"], str(cfg_fail))
        # Failed gesture file was not left with an orphan .bak
        self.assertFalse([p for p in pathlib.Path(self.tmp.name).iterdir()
                          if p.name.startswith("z_fail.lua.") and p.name.endswith(".bak")])
        self.assertTrue(self.restore_file.exists())

        # Restore reverts both bindings.lua and a_ok.lua and cleans up backups.
        r_res = cc.restore_configuration()
        self.assertTrue(r_res["success"], r_res)
        self.assertEqual(self.content(), orig_lua)
        self.assertEqual(cfg_ok.read_text(), orig_a)
        self.assertEqual(cfg_fail.read_text(), orig_b)
        self.assertFalse(self.restore_file.exists())
        self.assertFalse([p for p in pathlib.Path(self.tmp.name).iterdir() if p.name.endswith(".bak")])

    def test_bindings_with_both_own_block_and_gesture_conflict_restores_cleanly(self):
        # Regression (review finding): bindings.lua sits inside HYPR_DIR, so
        # apply_configuration can update its own block in bindings.lua AND
        # comment out a user gesture in bindings.lua in the same run. Both
        # edits target the same resolved file, so recovery must hold ONE entry
        # (with the pre-transaction content and latest post-write identity)
        # and restore cleanly back to the original file without the plugin block.
        orig_lua = (
            '-- user bindings + gesture in the same file\n'
            'hl.bind("SUPER + RETURN", hl.dsp.exec("term"))\n'
            'hl.gesture({ fingers = 3, direction = "down" })\n'
        )
        real_lua = pathlib.Path(self.tmp.name) / "tracked-bindings.lua"
        real_lua.write_text(orig_lua)
        self.lua.unlink()
        self.lua.symlink_to(real_lua)

        cfg_fail = pathlib.Path(self.tmp.name) / "z_fail.lua"
        cfg_fail.write_text('hl.gesture({ fingers = 3, direction = "up" })\n')
        real_atomic_write = cc.atomic_write

        def fail_second_file(path, content, expected=cc._NO_EXPECTED, on_staged=None):
            if pathlib.Path(path) == cfg_fail:
                raise PermissionError("simulated failure on z_fail.lua")
            return real_atomic_write(path, content, expected, on_staged=on_staged)

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc, "atomic_write", fail_second_file):
            res = cc.apply_configuration(
                "CTRL + SPACE",
                True,
                3,
                unbind_key=False,
                disable_gestures=True,
                approved_gesture_files=approved,
            )

        self.assertFalse(res["success"])
        self.assertTrue(res["partial"])
        self.assertTrue(res["can_restore"])

        state = json.loads(self.restore_file.read_text())
        self.assertIn(str(real_lua.resolve()), state["files"])
        # No duplicate entry for bindings.lua (only tracked-bindings.lua + z_fail.lua).
        self.assertEqual(
            [e["resolved"] for e in state["files"].values()].count(str(real_lua.resolve())),
            1,
        )

        r_res = cc.restore_configuration()
        self.assertTrue(r_res["success"], r_res)
        self.assertTrue(self.lua.is_symlink())
        self.assertEqual(real_lua.read_text(), orig_lua)
        self.assertNotIn("BEGIN bramvanoploo.omaguake", real_lua.read_text())
        self.assertFalse(self.restore_file.exists())
        self.assertFalse([p for p in pathlib.Path(self.tmp.name).iterdir() if p.name.endswith(".bak")])

    def test_successful_reload_with_configerrors_reports_partial_and_keeps_recovery(self):
        # hyprctl reload exits 0 ("ok") even when Hyprland hits config parse
        # errors; configerrors -j must be checked before reporting success or
        # clearing recovery state.
        orig_lua = self.content()

        def reload_ok_but_configerrors(cmd, **kwargs):
            if cmd[:2] == ["hyprctl", "reload"]:
                return subprocess.CompletedProcess(cmd, 0, stdout="ok\n", stderr="")
            if cmd[:2] == ["hyprctl", "configerrors"]:
                return subprocess.CompletedProcess(
                    cmd, 0, stdout='["Config error in bindings.lua: syntax error"]', stderr=""
                )
            raise AssertionError(f"unexpected command: {cmd}")

        with mock.patch.object(cc.subprocess, "run", reload_ok_but_configerrors):
            res = cc.apply_configuration("CTRL + SPACE", False)

        self.assertFalse(res["success"])
        self.assertTrue(res["partial"])
        self.assertFalse(res["reload_ok"])
        self.assertTrue(res["can_restore"])
        self.assertIn("syntax error", res["reload_error"])
        self.assertTrue(self.restore_file.exists())

        # Restoring with clean configerrors succeeds and restores original file.
        def reload_clean(cmd, **kwargs):
            if cmd[:2] == ["hyprctl", "reload"]:
                return subprocess.CompletedProcess(cmd, 0, stdout="ok\n", stderr="")
            if cmd[:2] == ["hyprctl", "configerrors"]:
                return subprocess.CompletedProcess(cmd, 0, stdout='[""]\n', stderr="")
            raise AssertionError(f"unexpected command: {cmd}")

        with mock.patch.object(cc.subprocess, "run", reload_clean):
            r_res = cc.restore_configuration()
        self.assertTrue(r_res["success"], r_res)
        self.assertEqual(self.content(), orig_lua)
        self.assertFalse(self.restore_file.exists())

    def test_recovery_record_saved_privately_before_first_edit_and_aborts_if_unwritable(self):
        # Recovery state must be written (0600) BEFORE any config file is
        # touched; if writing recovery fails, zero config files are edited.
        orig_lua = self.content()
        cfg = pathlib.Path(self.tmp.name) / "input.lua"
        orig_cfg = 'hl.gesture({ fingers = 3, direction = "down" })\n'
        cfg.write_text(orig_cfg)

        write_order = []
        real_save = cc._save_restore_state
        real_atomic_write = cc.atomic_write

        def spy_save(state):
            write_order.append("save_restore")
            return real_save(state)

        def spy_write(path, content, expected=cc._NO_EXPECTED, on_staged=None):
            write_order.append(("write", pathlib.Path(path).name))
            return real_atomic_write(path, content, expected, on_staged=on_staged)

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc, "_save_restore_state", spy_save), \
             mock.patch.object(cc, "atomic_write", spy_write):
            res = cc.apply_configuration(
                "CTRL + SPACE",
                True,
                3,
                disable_gestures=True,
                approved_gesture_files=approved,
            )
        self.assertTrue(res["success"], res)
        self.assertGreaterEqual(len(write_order), 3)
        self.assertEqual(write_order[0], "save_restore")

        # Now fail _save_restore_state before first edit: configs stay untouched.
        cfg2 = pathlib.Path(self.tmp.name) / "input2.lua"
        orig_cfg2 = 'hl.gesture({ fingers = 3, direction = "up" })\n'
        cfg2.write_text(orig_cfg2)
        lua_before = self.content()
        approved2 = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc, "_save_restore_state", side_effect=PermissionError("state dir readonly")):
            res2 = cc.apply_configuration(
                "F12", True, 3, disable_gestures=True, approved_gesture_files=approved2
            )
        self.assertFalse(res2["success"])
        self.assertFalse(res2["partial"])
        self.assertEqual(self.content(), lua_before)
        self.assertEqual(cfg2.read_text(), orig_cfg2)

    def test_interrupted_apply_after_bindings_write_keeps_private_recovery_and_restores(self):
        # Simulate an interruption (or post-write state flush failure) right
        # after bindings.lua is replaced and before gesture edits finish:
        # pending-restore.json is already on disk at 0600 and restores cleanly.
        orig_lua = self.content()
        cfg = pathlib.Path(self.tmp.name) / "input.lua"
        orig_cfg = 'hl.gesture({ fingers = 3, direction = "down" })\n'
        cfg.write_text(orig_cfg)

        real_atomic_write = cc.atomic_write

        def interrupt_after_bindings(path, content, expected=cc._NO_EXPECTED, on_staged=None):
            res_id = real_atomic_write(path, content, expected, on_staged=on_staged)
            if pathlib.Path(path) == self.lua:
                raise KeyboardInterrupt("simulated mid-apply interruption")
            return res_id

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc, "atomic_write", interrupt_after_bindings):
            with self.assertRaises(KeyboardInterrupt):
                cc.apply_configuration(
                    "CTRL + SPACE",
                    True,
                    3,
                    disable_gestures=True,
                    approved_gesture_files=approved,
                )

        self.assertTrue(self.restore_file.exists())
        self.assertEqual(stat.S_IMODE(os.stat(self.restore_file).st_mode), 0o600)
        self.assertIn("BEGIN bramvanoploo.omaguake", self.content())
        self.assertEqual(cfg.read_text(), orig_cfg)

        # Restore reverts bindings.lua (even though expected_after was never
        # flushed) and leaves untouched input.lua intact.
        r_res = cc.restore_configuration()
        self.assertTrue(r_res["success"], r_res)
        self.assertEqual(self.content(), orig_lua)
        self.assertEqual(cfg.read_text(), orig_cfg)
        self.assertFalse(self.restore_file.exists())

    def test_post_write_state_flush_failure_retains_recovery_and_fails_loudly(self):
        # 1. Failing the pre-publish staged-identity flush (call #2) aborts
        #    before os.replace: bindings.lua remains completely untouched.
        orig_lua = self.content()
        real_save = cc._save_restore_state
        calls = {"n": 0}

        def fail_staged_save(state):
            calls["n"] += 1
            if calls["n"] == 2:
                raise OSError(errno.ENOSPC, "no space left during on_staged")
            return real_save(state)

        with mock.patch.object(cc, "_save_restore_state", fail_staged_save):
            res_pre = cc.apply_configuration("CTRL + SPACE", False)

        self.assertFalse(res_pre["success"])
        self.assertFalse(res_pre["partial"])
        self.assertEqual(self.content(), orig_lua)
        self.assertFalse(self.restore_file.exists())

        # 2. Failing the post-write flush (call #3, after os.replace) retains
        #    pending_identity persisted before os.replace so Restore succeeds.
        calls["n"] = 0

        def fail_post_write_save(state):
            calls["n"] += 1
            if calls["n"] >= 3:
                raise OSError(errno.ENOSPC, "no space left after publish")
            return real_save(state)

        with mock.patch.object(cc, "_save_restore_state", fail_post_write_save):
            res = cc.apply_configuration("CTRL + SPACE", False)

        self.assertFalse(res["success"])
        self.assertTrue(res["partial"])
        self.assertTrue(res["can_restore"])
        self.assertTrue(self.restore_file.exists())
        self.assertEqual(stat.S_IMODE(os.stat(self.restore_file).st_mode), 0o600)

        r_res = cc.restore_configuration()
        self.assertTrue(r_res["success"], r_res)
        self.assertEqual(self.content(), orig_lua)

    def test_incomplete_journal_rejects_separate_save_with_identical_bytes_or_perm_change(self):
        # Finding: if post-write journal update fails/interrupts, recovery must
        # require the staged identity persisted before os.replace — never
        # accepting another file with identical bytes or altered permissions.
        real_save = cc._save_restore_state
        calls = {"n": 0}

        def fail_post_write_save(state):
            calls["n"] += 1
            if calls["n"] >= 3:
                raise OSError(errno.ENOSPC, "no space left")
            return real_save(state)

        with mock.patch.object(cc, "_save_restore_state", fail_post_write_save):
            res = cc.apply_configuration("CTRL + SPACE", False)
        self.assertFalse(res["success"])
        self.assertTrue(res["partial"])
        written_bytes = self.content()

        # Case A: permission change on the published file (bytes identical).
        os.chmod(self.lua, 0o600)
        r_perm = cc.restore_configuration()
        self.assertFalse(r_perm["success"])
        self.assertTrue(r_perm["journal_mismatch"])
        self.assertEqual(os.stat(self.lua).st_mode & 0o777, 0o600)

        # Case B: separate editor writes identical bytes via a new inode.
        os.chmod(self.lua, 0o644)
        tmp_other = pathlib.Path(self.tmp.name) / "editor.tmp"
        tmp_other.write_text(written_bytes)
        os.replace(tmp_other, self.lua)
        r_inode = cc.restore_configuration()
        self.assertFalse(r_inode["success"])
        self.assertTrue(r_inode["journal_mismatch"])
        self.assertEqual(self.content(), written_bytes)

    def test_malformed_or_unreadable_journal_stops_apply_and_is_preserved(self):
        # Finding: an existing unreadable or malformed recovery journal must
        # NOT be treated as absent or overwritten by Apply or Retry.
        orig_lua = self.content()
        self.restore_file.parent.mkdir(parents=True, exist_ok=True)
        corrupt_payload = '{"files": "corrupt'
        self.restore_file.write_text(corrupt_payload)

        for retry_flag in (False, True):
            res = cc.apply_configuration("CTRL + SPACE", False, retry=retry_flag)
            self.assertFalse(res["success"])
            self.assertTrue(res["partial"])
            self.assertTrue(res["journal_mismatch"])
            self.assertFalse(res["can_restore"])
            self.assertTrue(res["can_discard_recovery"])
            self.assertEqual(self.content(), orig_lua)
            self.assertEqual(self.restore_file.read_text(), corrupt_payload)

        # Schema-invalid JSON (e.g. non-dict / invalid entry) also stops safely.
        self.restore_file.write_text('{"files": ["not-a-dict"]}')
        res_schema = cc.apply_configuration("CTRL + SPACE", False)
        self.assertFalse(res_schema["success"])
        self.assertTrue(res_schema["journal_mismatch"])
        self.assertEqual(self.restore_file.read_text(), '{"files": ["not-a-dict"]}')

        # Unreadable journal (PermissionError / 0000) stops without overwriting.
        self.restore_file.write_text('{"files": {}}')
        with mock.patch.object(cc, "_read_nofollow_text", side_effect=PermissionError("denied")):
            res_unreadable = cc.apply_configuration("CTRL + SPACE", False, retry=True)
        self.assertFalse(res_unreadable["success"])
        self.assertTrue(res_unreadable["journal_mismatch"])
        self.assertTrue(res_unreadable["can_discard_recovery"])
        self.assertEqual(self.content(), orig_lua)
        self.assertEqual(self.restore_file.read_text(), '{"files": {}}')

        # status reports pending_restore=True and restore refuses cleanly.
        self.restore_file.write_text(corrupt_payload)
        self.assertTrue(cc.get_current_omaguake_status()["pending_restore"])
        r_res = cc.restore_configuration()
        self.assertFalse(r_res["success"])
        self.assertTrue(r_res["journal_mismatch"])
        self.assertTrue(r_res["can_discard_recovery"])
        self.assertEqual(self.restore_file.read_text(), corrupt_payload)

        # Explicit discard clears it and allows a fresh apply.
        d_res = cc.discard_recovery()
        self.assertTrue(d_res["success"], d_res)
        self.assertFalse(self.restore_file.exists())
        res_ok = cc.apply_configuration("CTRL + SPACE", False)
        self.assertTrue(res_ok["success"], res_ok)

    def test_malformed_entry_fields_rejected_before_touching_disk(self):
        # Finding: a readable JSON journal with malformed entry fields (e.g.
        # non-boolean existed=0/"false", invalid expected_after, missing rollback
        # content) must fail validation before Retry replaces it or Restore
        # deletes an existing config file.
        orig_lua = self.content()
        self.restore_file.parent.mkdir(parents=True, exist_ok=True)
        resolved = str(self.lua.resolve())
        bad_journals = [
            {"files": {resolved: {
                "path": str(self.lua), "resolved": resolved, "existed": 0,
                "prev_content": None, "expected_before": None,
            }}},
            {"files": {resolved: {
                "path": str(self.lua), "resolved": resolved, "existed": "false",
                "prev_content": None, "expected_before": None,
            }}},
            {"files": {resolved: {
                "path": str(self.lua), "resolved": resolved, "existed": True,
                "prev_content": None, "backup": "",
            }}},
            {"files": {resolved: {
                "path": str(self.lua), "resolved": resolved, "existed": True,
                "prev_content": orig_lua, "expected_after": "not-an-identity",
            }}},
            {"files": {resolved: {
                "path": str(self.lua), "resolved": "/wrong", "existed": True,
                "prev_content": orig_lua,
            }}},
        ]
        for bad in bad_journals:
            raw = json.dumps(bad)
            self.restore_file.write_text(raw)
            res_retry = cc.apply_configuration("CTRL + SPACE", False, retry=True)
            self.assertFalse(res_retry["success"])
            self.assertTrue(res_retry["journal_mismatch"])
            self.assertFalse(res_retry["can_restore"])
            self.assertTrue(res_retry["can_discard_recovery"])
            self.assertEqual(self.restore_file.read_text(), raw)
            self.assertTrue(self.lua.exists())
            self.assertEqual(self.content(), orig_lua)

            res_restore = cc.restore_configuration()
            self.assertFalse(res_restore["success"])
            self.assertTrue(res_restore["journal_mismatch"])
            self.assertTrue(self.lua.exists())
            self.assertEqual(self.content(), orig_lua)
            self.assertEqual(self.restore_file.read_text(), raw)

    def test_discard_recovery_reports_pending_when_journal_is_symlink(self):
        # Finding: discard_recovery must not report success when it leaves a
        # journal symlink in place.
        target = pathlib.Path(self.tmp.name) / "real-target.json"
        target.write_text('{"files": {}}\n')
        self.restore_file.parent.mkdir(parents=True, exist_ok=True)
        self.restore_file.symlink_to(target)

        d_res = cc.discard_recovery()
        self.assertFalse(d_res["success"])
        self.assertTrue(d_res["pending_restore"])
        self.assertIn("pending", d_res["error"].lower())
        self.assertTrue(self.restore_file.is_symlink())
        self.assertTrue(cc.get_current_omaguake_status()["pending_restore"])

    def test_intervening_edit_between_plan_and_gesture_rewrite_is_rejected_not_erased(self):
        # Finding: gesture rewrites must bind strictly to their journaled
        # input; an intervening edit after planning must raise
        # ConcurrentEditError rather than being overwritten and later erased by
        # Restore with the older journaled snapshot.
        orig_lua = self.content()
        cfg = pathlib.Path(self.tmp.name) / "input.lua"
        cfg.write_text('hl.gesture({ fingers = 3, direction = "down" })\n')
        intervening = '-- user edited during apply\nhl.gesture({ fingers = 3, direction = "down" })\n'

        real_atomic_write = cc.atomic_write

        def edit_cfg_after_bindings(path, content, expected=cc._NO_EXPECTED, on_staged=None):
            res_id = real_atomic_write(path, content, expected, on_staged=on_staged)
            if pathlib.Path(path) == self.lua:
                cfg.write_text(intervening)
            return res_id

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc, "atomic_write", edit_cfg_after_bindings):
            res = cc.apply_configuration(
                "CTRL + SPACE",
                True,
                3,
                disable_gestures=True,
                approved_gesture_files=approved,
            )

        self.assertFalse(res["success"])
        self.assertTrue(res["partial"])
        self.assertEqual(len(res["gestures_failed"]), 1)
        self.assertEqual(cfg.read_text(), intervening)
        self.assertFalse([p for p in pathlib.Path(self.tmp.name).iterdir()
                          if p.name.startswith("input.lua.") and p.name.endswith(".bak")])

        # Restore reverts bindings.lua without erasing the user's edit in input.lua.
        r_res = cc.restore_configuration()
        self.assertTrue(r_res["success"], r_res)
        self.assertEqual(self.content(), orig_lua)
        self.assertEqual(cfg.read_text(), intervening)

    def test_interruption_after_second_revision_on_same_file_restores_original(self):
        # Finding: when bindings and gestures both modify bindings.lua, the
        # second revision must be journaled BEFORE writing it, so an
        # interruption after the second write does not leave only the first
        # revision recorded and cause Restore to refuse the second revision.
        orig_lua = (
            '-- user bindings + gesture\n'
            'hl.bind("SUPER + RETURN", hl.dsp.exec("term"))\n'
            'hl.gesture({ fingers = 3, direction = "down" })\n'
        )
        self.lua.write_text(orig_lua)

        real_atomic_write = cc.atomic_write
        writes = {"n": 0}

        def interrupt_after_second_bindings_write(path, content, expected=cc._NO_EXPECTED, on_staged=None):
            res_id = real_atomic_write(path, content, expected, on_staged=on_staged)
            if pathlib.Path(path) == self.lua:
                writes["n"] += 1
                if writes["n"] == 2:
                    raise KeyboardInterrupt("interrupted after second revision")
            return res_id

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc, "atomic_write", interrupt_after_second_bindings_write):
            with self.assertRaises(KeyboardInterrupt):
                cc.apply_configuration(
                    "CTRL + SPACE",
                    True,
                    3,
                    disable_gestures=True,
                    approved_gesture_files=approved,
                )

        self.assertEqual(writes["n"], 2)
        self.assertIn("-- Disabled by OmaGuake", self.content())
        self.assertIn("BEGIN bramvanoploo.omaguake", self.content())

        r_res = cc.restore_configuration()
        self.assertTrue(r_res["success"], r_res)
        self.assertEqual(self.content(), orig_lua)
        self.assertFalse(self.restore_file.exists())
        self.assertFalse([p for p in pathlib.Path(self.tmp.name).iterdir() if p.name.endswith(".bak")])

    def test_interruption_before_second_revision_on_same_file_restores_first(self):
        # Also verify interruption AFTER Step 2 is journaled and BEFORE Step 2
        # writes: Step 1 is already on disk (`expected_in != expected_before`)
        # and Restore reverts it cleanly to original.
        orig_lua = (
            '-- user bindings + gesture\n'
            'hl.bind("SUPER + RETURN", hl.dsp.exec("term"))\n'
            'hl.gesture({ fingers = 3, direction = "down" })\n'
        )
        self.lua.write_text(orig_lua)

        real_atomic_write = cc.atomic_write
        writes = {"n": 0}

        def interrupt_before_second_write(path, content, expected=cc._NO_EXPECTED, on_staged=None):
            if pathlib.Path(path) == self.lua:
                writes["n"] += 1
                if writes["n"] == 2:
                    raise KeyboardInterrupt("interrupted before second write")
            return real_atomic_write(path, content, expected, on_staged=on_staged)

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc, "atomic_write", interrupt_before_second_write):
            with self.assertRaises(KeyboardInterrupt):
                cc.apply_configuration(
                    "CTRL + SPACE",
                    True,
                    3,
                    disable_gestures=True,
                    approved_gesture_files=approved,
                )

        self.assertIn("BEGIN bramvanoploo.omaguake", self.content())
        self.assertNotIn("-- Disabled by OmaGuake", self.content())

        r_res = cc.restore_configuration()
        self.assertTrue(r_res["success"], r_res)
        self.assertEqual(self.content(), orig_lua)
        self.assertFalse(self.restore_file.exists())
        self.assertFalse([p for p in pathlib.Path(self.tmp.name).iterdir() if p.name.endswith(".bak")])

    def test_failed_hyprctl_reload_reports_partial_and_retry_succeeds(self):
        def failing_reload(*a, **k):
            raise subprocess.CalledProcessError(1, ["hyprctl", "reload"], stderr="socket error")

        with mock.patch.object(cc.subprocess, "run", failing_reload):
            res = cc.apply_configuration("CTRL + SPACE", False)
        self.assertFalse(res["success"])
        self.assertTrue(res["partial"])
        self.assertFalse(res["reload_ok"])
        self.assertTrue(res["can_restore"])
        self.assertIn("socket error", res["reload_error"])

        # Fix hyprctl and retry succeeds when reload works and clears the restore manifest.
        res2 = cc.apply_configuration("CTRL + SPACE", False, retry=True)
        self.assertTrue(res2["success"], res2)
        self.assertFalse(self.restore_file.exists())

    def test_retry_refuses_intervening_user_edit_and_keeps_original_journal_intact(self):
        # Finding: Retry must never take ownership of an intervening user edit
        # while retaining Attempt 1's rollback contents. On a mismatch, the
        # original journal stays intact and requires an explicit recovery decision.
        with mock.patch.object(
            cc.subprocess,
            "run",
            side_effect=subprocess.CalledProcessError(1, ["hyprctl", "reload"], stderr="down"),
        ):
            res = cc.apply_configuration("CTRL + SPACE", False)
        self.assertFalse(res["success"])
        self.assertTrue(res["partial"])
        journal_before_retry = self.restore_file.read_text()

        # User edits bindings.lua manually after Attempt 1 failed.
        user_edit = self.content() + "-- user custom edit\n"
        self.lua.write_text(user_edit)

        # Retry (even with reload now working) must refuse and keep the original journal intact.
        res_retry = cc.apply_configuration("CTRL + SPACE", False, retry=True)
        self.assertFalse(res_retry["success"])
        self.assertTrue(res_retry["partial"])
        self.assertTrue(res_retry["journal_mismatch"])
        self.assertTrue(res_retry["can_discard_recovery"])
        self.assertEqual(self.lua.read_text(), user_edit)
        self.assertEqual(self.restore_file.read_text(), journal_before_retry)

        # Restore also refuses to overwrite the user's intervening edit.
        r_res = cc.restore_configuration()
        self.assertFalse(r_res["success"])
        self.assertTrue(r_res["journal_mismatch"])
        self.assertTrue(r_res["can_discard_recovery"])
        self.assertEqual(self.lua.read_text(), user_edit)

        # Explicit discard-recovery clears the journal while keeping user_edit.
        d_res = cc.discard_recovery()
        self.assertTrue(d_res["success"], d_res)
        self.assertFalse(self.restore_file.exists())
        self.assertEqual(self.lua.read_text(), user_edit)

        # After explicit discard, a fresh apply works and preserves user_edit outside the block.
        res_fresh = cc.apply_configuration("CTRL + SPACE", False)
        self.assertTrue(res_fresh["success"], res_fresh)
        self.assertIn("-- user custom edit", self.content())

    def test_apply_refuses_when_other_journaled_file_changed_externally(self):
        cfg_ok = pathlib.Path(self.tmp.name) / "a_ok.lua"
        cfg_fail = pathlib.Path(self.tmp.name) / "z_fail.lua"
        cfg_ok.write_text('hl.gesture({ fingers = 3, direction = "down" })\n')
        cfg_fail.write_text('hl.gesture({ fingers = 3, direction = "up" })\n')
        real_atomic_write = cc.atomic_write

        def fail_second(path, content, expected=cc._NO_EXPECTED, on_staged=None):
            if pathlib.Path(path) == cfg_fail:
                raise PermissionError("denied")
            return real_atomic_write(path, content, expected, on_staged=on_staged)

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc, "atomic_write", fail_second):
            res = cc.apply_configuration(
                "CTRL + SPACE",
                True,
                3,
                disable_gestures=True,
                approved_gesture_files=approved,
            )
        self.assertFalse(res["success"])
        journal_before = self.restore_file.read_text()

        # User edits a_ok.lua manually, then attempts a different apply (retry=False).
        user_a = '-- user rewrote a_ok\nhl.gesture({ fingers = 4, direction = "down" })\n'
        cfg_ok.write_text(user_a)
        res2 = cc.apply_configuration("F12", False)
        self.assertFalse(res2["success"])
        self.assertTrue(res2["journal_mismatch"])
        self.assertTrue(res2["can_restore"])  # bindings.lua still matches journal
        self.assertEqual(self.restore_file.read_text(), journal_before)
        self.assertEqual(cfg_ok.read_text(), user_a)

    def test_post_replace_editor_save_is_not_recorded_as_plugin_revision(self):
        # Finding: atomic_write must return the staged file's identity captured
        # BEFORE os.replace, never sampling the live pathname afterwards. If a
        # separate editor saves over bindings.lua right after os.replace and
        # reload fails, Restore must detect the foreign edit and refuse to
        # overwrite it.
        editor_edit = '-- saved by external editor right after os.replace\n'
        real_renameat2 = cc._renameat2

        def rename_then_external_save(old_dirfd, old_name, new_dirfd, new_name, flags):
            real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)
            if new_name == self.lua.resolve().name:
                self.lua.resolve().write_text(editor_edit)

        with mock.patch.object(cc, "_renameat2", rename_then_external_save), \
             mock.patch.object(
                 cc.subprocess,
                 "run",
                 side_effect=subprocess.CalledProcessError(1, ["hyprctl", "reload"], stderr="down"),
             ):
            res = cc.apply_configuration("CTRL + SPACE", False)

        self.assertFalse(res["success"])
        self.assertTrue(res["partial"])
        self.assertEqual(self.lua.read_text(), editor_edit)

        # Restore must recognize that the live path no longer holds the
        # plugin's staged revision and refuse to overwrite editor_edit.
        r_res = cc.restore_configuration()
        self.assertFalse(r_res["success"])
        self.assertTrue(r_res["journal_mismatch"])
        self.assertEqual(self.lua.read_text(), editor_edit)

    def test_restore_refuses_if_file_edited_after_partial_failure(self):
        orig_lua = self.content()
        with mock.patch.object(
            cc.subprocess,
            "run",
            side_effect=subprocess.CalledProcessError(1, ["hyprctl", "reload"], stderr="down"),
        ):
            res = cc.apply_configuration("CTRL + SPACE", False)
        self.assertFalse(res["success"])
        self.assertTrue(res["can_restore"])

        # User edits bindings.lua manually after the partial failure.
        self.lua.write_text(self.content() + "-- manual user edit\n")
        r_res = cc.restore_configuration()
        self.assertFalse(r_res["success"])
        self.assertIn("-- manual user edit", self.content())
        self.assertNotEqual(self.content(), orig_lua)

    def test_gestures_stay_enabled_when_the_write_fails(self):
        # Ordering (verification finding): our replacement block must be
        # committed BEFORE the user's conflicting gestures are disabled.
        # Disabling first left the user gesture-less with no replacement when
        # the bindings write failed. If the write fails, the user's gestures
        # must still be active next to (the absence of) ours.
        cfg = pathlib.Path(self.tmp.name) / "conflicts.lua"
        cfg.write_text('hl.gesture({ fingers = 3, direction = "down" })\n')
        real_atomic_write = cc.atomic_write

        def fail_our_block(path, content, expected=cc._NO_EXPECTED, on_staged=None):
            if "-- BEGIN bramvanoploo.omaguake" in content:
                raise cc.ConcurrentEditError("simulated concurrent edit")
            return real_atomic_write(path, content, expected, on_staged=on_staged)

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc, "atomic_write", fail_our_block):
            res = cc.apply_configuration(
                "", True, 3, disable_gestures=True, approved_gesture_files=approved
            )
        self.assertFalse(res["success"])
        self.assertFalse(res.get("partial", False))
        self.assertIn('hl.gesture({ fingers = 3', cfg.read_text())
        self.assertNotIn("BEGIN bramvanoploo.omaguake", self.content())


class TestCli(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = pathlib.Path(self.tmp.name)
        self.hypr_dir = self.home / ".config" / "hypr"
        self.hypr_dir.mkdir(parents=True)
        self.fake_bin = self.home / "bin"
        self.fake_bin.mkdir()
        self.env = os.environ.copy()
        self.env["HOME"] = str(self.home)
        self.env["XDG_STATE_HOME"] = str(self.home / "state")
        self.env["PATH"] = str(self.fake_bin) + os.pathsep + self.env.get("PATH", "")

    def _install_hyprctl(self, body):
        hyprctl = self.fake_bin / "hyprctl"
        hyprctl.write_text("#!/bin/sh\n" + body)
        hyprctl.chmod(0o755)

    def test_cli_apply_stdout_clean_when_hyprctl_prints_ok(self):
        self._install_hyprctl(
            'if [ "$1" = "binds" ]; then echo "[]"; '
            'elif [ "$1" = "configerrors" ]; then printf \'[\\n\\t""\\n]\\n\'; '
            'else echo ok; fi\n'
        )
        (self.hypr_dir / "bindings.lua").write_text("")
        proc = subprocess.run(
            [sys.executable, os.path.join(HERE, "conflict-checker.py"),
             "apply", "CTRL + SPACE", "0", "3", "0", "0", "0"],
            env=self.env,
            capture_output=True,
            text=True,
            check=True,
        )
        parsed = json.loads(proc.stdout)
        self.assertTrue(parsed["success"], parsed)

    def test_cli_partial_reload_failure_and_restore(self):
        self._install_hyprctl(
            'if [ "$1" = "binds" ]; then echo "[]"; '
            'else echo "reload err" >&2; exit 1; fi\n'
        )
        orig = '-- original bindings\n'
        (self.hypr_dir / "bindings.lua").write_text(orig)
        proc = subprocess.run(
            [sys.executable, os.path.join(HERE, "conflict-checker.py"),
             "apply", "CTRL + SPACE", "0", "3", "0", "0", "0"],
            env=self.env,
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(proc.returncode, 0)
        parsed = json.loads(proc.stdout)
        self.assertFalse(parsed["success"])
        self.assertTrue(parsed["partial"])
        self.assertFalse(parsed["reload_ok"])
        self.assertTrue(parsed["can_restore"])

        # Fix hyprctl and restore via CLI
        self._install_hyprctl(
            'if [ "$1" = "configerrors" ]; then printf \'[\\n\\t""\\n]\\n\'; '
            'else echo ok; fi\n'
        )
        r_proc = subprocess.run(
            [sys.executable, os.path.join(HERE, "conflict-checker.py"), "restore"],
            env=self.env,
            capture_output=True,
            text=True,
            check=True,
        )
        r_parsed = json.loads(r_proc.stdout)
        self.assertTrue(r_parsed["success"], r_parsed)
        self.assertEqual((self.hypr_dir / "bindings.lua").read_text(), orig)

    def test_cli_apply_fails_when_reload_ok_but_configerrors_nonempty(self):
        self._install_hyprctl(
            'if [ "$1" = "binds" ]; then echo "[]"; '
            'elif [ "$1" = "configerrors" ]; then echo \'["Invalid keybinding in bindings.lua"]\'; '
            'else echo ok; fi\n'
        )
        (self.hypr_dir / "bindings.lua").write_text("-- orig\n")
        proc = subprocess.run(
            [sys.executable, os.path.join(HERE, "conflict-checker.py"),
             "apply", "CTRL + SPACE", "0", "3", "0", "0", "0"],
            env=self.env,
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(proc.returncode, 0)
        parsed = json.loads(proc.stdout)
        self.assertFalse(parsed["success"])
        self.assertTrue(parsed["partial"])
        self.assertFalse(parsed["reload_ok"])
        self.assertTrue(parsed["can_restore"])
        self.assertIn("Invalid keybinding", parsed["reload_error"])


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

    def test_acl_named_entries_are_preserved_not_widened(self):
        # Review note on the atomic-write hardening: rewriting a file that
        # carries a POSIX access ACL dropped its named entries, and because
        # st_mode's group bits record the ACL mask, chmod'ing that mode onto
        # the fresh temp file handed the owning group the mask's access. The
        # owning group must keep none of it and the named entry must survive.
        self.lua.write_text('hl.bind("SUPER + RETURN", hl.dsp.exec("term"))\n')
        os.chmod(self.lua, 0o600)
        acl = acl_bytes([
            (ACL_USER_OBJ, 0o6, 0),
            (ACL_USER, 0o6, os.getuid()),
            (ACL_GROUP_OBJ, 0o0, 0),   # owning group: no access
            (ACL_MASK, 0o6, 0),        # mask rw, so ls shows group bits as rw
            (ACL_OTHER, 0o0, 0),
        ])
        if not set_acl_if_supported(self.lua, acl):
            self.skipTest("filesystem does not support POSIX ACLs")
        orig = os.getxattr(self.lua, "system.posix_acl_access")
        res = cc.ensure_blur_rule()
        self.assertTrue(res["success"], res)
        # The stored ACL (named entry + mask + base perms) is preserved byte
        # for byte, so no access class widened and nothing was dropped.
        self.assertEqual(os.getxattr(self.lua, "system.posix_acl_access"), orig)
        self.assertIn(cc.BLUR_RULE, self.lua.read_text())
        self.assertFalse([p for p in pathlib.Path(self.tmp.name).iterdir()
                          if ".tmp." in p.name])


class TestGestureBackup(unittest.TestCase):
    """disable_gesture_conflicts_in_configs backs up a config file before it
    comments out a conflicting gesture. The backup must be exclusive and must
    not follow a planted backup symlink, and repeated runs must not clobber
    earlier backups (review note on the marketplace verification)."""

    GESTURE = 'hl.gesture({ fingers = 3, direction = "down" })\n'

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.hypr = pathlib.Path(self.tmp.name)
        p = mock.patch.object(cc, "HYPR_DIR", self.hypr)
        p.start()
        self.addCleanup(p.stop)

    def _backups(self):
        return sorted(p for p in self.hypr.iterdir()
                      if p.name.endswith(".bak") and p.is_file() and not p.is_symlink())

    def test_backup_is_exclusive_and_does_not_follow_planted_symlink(self):
        cfg = self.hypr / "conflicts.lua"
        cfg.write_text(self.GESTURE)
        # A pre-existing fixed-name backup symlink must never be overwritten.
        secret = self.hypr / "secret"
        secret.write_text("DO-NOT-TOUCH")
        (self.hypr / "conflicts.lua.bak").symlink_to(secret)

        cc.disable_gesture_conflicts_in_configs(3)

        self.assertIn("-- Disabled by OmaGuake", cfg.read_text())
        self.assertTrue((self.hypr / "conflicts.lua.bak").is_symlink())
        self.assertEqual(secret.read_text(), "DO-NOT-TOUCH")
        backups = self._backups()
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_text(), self.GESTURE)

    def test_repeated_runs_preserve_earlier_backups(self):
        cfg = self.hypr / "conflicts.lua"
        cfg.write_text(self.GESTURE)
        cc.disable_gesture_conflicts_in_configs(3)
        first = self._backups()
        self.assertEqual(len(first), 1)
        # Re-arm the file and edit again: the older backup must survive.
        cfg.write_text(self.GESTURE)
        cc.disable_gesture_conflicts_in_configs(3)
        second = self._backups()
        self.assertEqual(len(second), 2)
        self.assertTrue(any(p in first and p.exists() for p in second))

    def test_backup_carries_source_acl_not_just_mode_bits(self):
        # Review note: the gesture backup copied the source's st_mode bits but
        # not its POSIX access ACL, so a backup of an ACL'd private config
        # became readable by the owning group - the mode's group bits record
        # the ACL mask, not a real group permission. The backup must carry the
        # same ACL, byte for byte.
        cfg = self.hypr / "conflicts.lua"
        cfg.write_text(self.GESTURE)
        os.chmod(cfg, 0o600)
        acl = acl_bytes([
            (ACL_USER_OBJ, 0o6, 0),
            (ACL_USER, 0o6, os.getuid()),
            (ACL_GROUP_OBJ, 0o0, 0),   # owning group: no access
            (ACL_MASK, 0o6, 0),        # mask rw, so ls would show group bits rw
            (ACL_OTHER, 0o0, 0),
        ])
        if not set_acl_if_supported(cfg, acl):
            self.skipTest("filesystem does not support POSIX ACLs")
        orig = os.getxattr(cfg, "system.posix_acl_access")

        cc.disable_gesture_conflicts_in_configs(3)

        backups = self._backups()
        self.assertEqual(len(backups), 1)
        stored = os.getxattr(backups[0], "system.posix_acl_access")
        # ACL copied in full: named entry kept, owning group still has no
        # access, mask not handed to the group.
        self.assertEqual(stored, orig)
        # Ownership is mirrored too, so the ACL's owning-group entry and mask
        # map to the same group they did on the source (not our creation group).
        self.assertEqual(os.stat(backups[0]).st_uid, os.stat(cfg).st_uid)
        self.assertEqual(os.stat(backups[0]).st_gid, os.stat(cfg).st_gid)

    def test_backup_kept_private_when_ownership_unmatchable(self):
        # If the backup's ownership can't be matched to the source, an ACL (or
        # the mode bits) would grant group access to the wrong group. The
        # backup must then stay owner-only, not carry the source's access.
        cfg = self.hypr / "conflicts.lua"
        cfg.write_text(self.GESTURE)
        os.chmod(cfg, 0o640)
        acl = acl_bytes([
            (ACL_USER_OBJ, 0o6, 0),
            (ACL_USER, 0o6, os.getuid()),
            (ACL_GROUP_OBJ, 0o0, 0),
            (ACL_MASK, 0o6, 0),
            (ACL_OTHER, 0o0, 0),
        ])
        if not set_acl_if_supported(cfg, acl):
            self.skipTest("filesystem does not support POSIX ACLs")
        with mock.patch.object(cc.os, "chown", side_effect=PermissionError):
            cc.backup_file(cfg)
        backups = self._backups()
        self.assertEqual(len(backups), 1)
        self.assertEqual(os.stat(backups[0]).st_mode & 0o777, 0o600)
        try:
            os.getxattr(backups[0], "system.posix_acl_access")
            self.fail("backup must not carry the ACL when ownership is unmatchable")
        except OSError as e:
            self.assertEqual(e.errno, errno.ENODATA)


class TestConcurrentEditGuard(unittest.TestCase):
    """atomic_write must not clobber a concurrent edit made after the file was
    read. read_stable captures the file's identity and atomic_write refuses
    (raises) if it changed underneath us, so a startup rewrite of bindings.lua
    that another process edited in the meantime is skipped, not overwritten."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.d = pathlib.Path(self.tmp.name)
        self.lua = self.d / "bindings.lua"

    def test_change_after_read_is_detected_and_not_clobbered(self):
        self.lua.write_text("original\n")
        content, expected = cc.read_stable(self.lua)
        self.assertEqual(content, "original\n")
        self.assertIsNotNone(expected)
        # A concurrent editor replaces the file after our read.
        self.lua.write_text("edited by another process\n")
        with self.assertRaises(cc.ConcurrentEditError):
            cc.atomic_write(self.lua, "our stale rewrite\n", expected)
        # Their edit survives untouched and no temp file was left behind.
        self.assertEqual(self.lua.read_text(), "edited by another process\n")
        self.assertFalse([p for p in self.d.iterdir() if ".tmp." in p.name])

    def test_unchanged_file_writes_normally(self):
        self.lua.write_text("original\n")
        content, expected = cc.read_stable(self.lua)
        cc.atomic_write(self.lua, "new content\n", expected)
        self.assertEqual(self.lua.read_text(), "new content\n")

    def test_change_during_staging_is_caught(self):
        # The freshness check must sit right before the rename, not only after
        # the read: a save that lands while the temp file is being staged has
        # to be seen too, or the rename overwrites it.
        self.lua.write_text("original\n")
        content, expected = cc.read_stable(self.lua)
        real_mkstemp = cc.tempfile.mkstemp

        def mkstemp_then_save(*a, **k):
            r = real_mkstemp(*a, **k)
            self.lua.write_text("saved while we were staging\n")
            return r

        with mock.patch.object(cc.tempfile, "mkstemp", mkstemp_then_save):
            with self.assertRaises(cc.ConcurrentEditError):
                cc.atomic_write(self.lua, "our stale rewrite\n", expected)
        self.assertEqual(self.lua.read_text(), "saved while we were staging\n")
        self.assertFalse([p for p in self.d.iterdir() if ".tmp." in p.name])

    def test_access_restriction_during_staging_is_caught(self):
        # A restriction (chmod) lands after the read but while we stage: the
        # file's content identity is unchanged, so the freshness check must
        # also watch mode/uid/gid - otherwise the rewrite would restore the
        # looser access we read earlier over the tighter one.
        self.lua.write_text("content\n")
        os.chmod(self.lua, 0o644)
        content, expected = cc.read_stable(self.lua)
        real_mkstemp = cc.tempfile.mkstemp

        def mkstemp_then_restrict(*a, **k):
            r = real_mkstemp(*a, **k)
            os.chmod(self.lua, 0o400)  # no content, mtime, size or inode change
            return r

        with mock.patch.object(cc.tempfile, "mkstemp", mkstemp_then_restrict):
            with self.assertRaises(cc.ConcurrentEditError):
                cc.atomic_write(self.lua, "our stale rewrite\n", expected)
        self.assertEqual(os.stat(self.lua).st_mode & 0o777, 0o400)
        self.assertEqual(self.lua.read_text(), "content\n")
        self.assertFalse([p for p in self.d.iterdir() if ".tmp." in p.name])

    def test_acl_only_restriction_during_staging_is_caught(self):
        # A named-user ACL entry tightened rw -> r leaves st_mode untouched
        # (the mask still says rw), so mode-only identity checks miss it and
        # the swap would hand the entry its write access back. The identity
        # carries the full ACL bytes, so this restriction aborts the swap.
        self.lua.write_text("original\n")
        os.chmod(self.lua, 0o600)
        open_acl = acl_bytes([
            (ACL_USER_OBJ, 0o6, 0), (ACL_USER, 0o6, os.getuid()),
            (ACL_GROUP_OBJ, 0o0, 0), (ACL_MASK, 0o6, 0), (ACL_OTHER, 0o0, 0)])
        tight_acl = acl_bytes([
            (ACL_USER_OBJ, 0o6, 0), (ACL_USER, 0o4, os.getuid()),
            (ACL_GROUP_OBJ, 0o0, 0), (ACL_MASK, 0o6, 0), (ACL_OTHER, 0o0, 0)])
        if not set_acl_if_supported(self.lua, open_acl):
            self.skipTest("filesystem does not support POSIX ACLs")
        # The kernel normalizes undefined e_ids on setxattr; compare against
        # the stored form of tight_acl, obtained through a scratch file.
        scratch = self.d / "tight-normalize"
        scratch.write_bytes(b"")
        set_acl_if_supported(scratch, tight_acl)
        tight_stored = os.getxattr(scratch, "system.posix_acl_access")
        scratch.unlink()
        _, expected = cc.read_stable(self.lua)
        real_mkstemp = cc.tempfile.mkstemp

        def mkstemp_then_tighten(*a, **k):
            r = real_mkstemp(*a, **k)
            os.setxattr(self.lua, "system.posix_acl_access", tight_acl)
            return r

        with mock.patch.object(cc.tempfile, "mkstemp", mkstemp_then_tighten):
            with self.assertRaises(cc.ConcurrentEditError):
                cc.atomic_write(self.lua, "our stale rewrite\n", expected)
        # The tightened ACL and the old content both survive the refused swap.
        self.assertEqual(
            os.getxattr(self.lua, "system.posix_acl_access"), tight_stored)
        self.assertEqual(self.lua.read_text(), "original\n")
        self.assertFalse([p for p in self.d.iterdir() if ".tmp." in p.name])

    def test_fresh_file_race_during_staging_is_caught(self):
        # read_stable observed the file missing (expected=None); if another
        # process creates it before os.replace, atomic_write must refuse.
        _, expected = cc.read_stable(self.lua)
        self.assertIsNone(expected)
        real_mkstemp = cc.tempfile.mkstemp

        def mkstemp_then_create(*a, **k):
            r = real_mkstemp(*a, **k)
            self.lua.write_text("created concurrently\n")
            return r

        with mock.patch.object(cc.tempfile, "mkstemp", mkstemp_then_create):
            with self.assertRaises(cc.ConcurrentEditError):
                cc.atomic_write(self.lua, "our content\n", expected)
        self.assertEqual(self.lua.read_text(), "created concurrently\n")

    def test_ensure_blur_rule_skips_when_file_changes_underneath(self):
        # End-to-end startup path: force a change to land between the read and
        # the write and check ensure_blur_rule skips instead of clobbering.
        self.lua.write_text('hl.bind("SUPER + RETURN", hl.dsp.exec("term"))\n')
        orig_read_stable = cc.read_stable

        def racing_read_stable(path):
            content, expected = orig_read_stable(path)
            pathlib.Path(path).write_text("someone else rewrote this\n")
            return content, expected

        with mock.patch.object(cc, "BINDINGS_LUA", self.lua), \
             mock.patch.object(cc.subprocess, "run", lambda *a, **k: None), \
             mock.patch.object(cc, "read_stable", racing_read_stable):
            res = cc.ensure_blur_rule()
        self.assertFalse(res["success"], res)
        self.assertEqual(self.lua.read_text(), "someone else rewrote this\n")


class TestCopyAccess(unittest.TestCase):
    """_copy_access must distinguish a genuine 'this file has no ACL' answer
    from an error reading an ACL that may exist: falling back to the mode bits
    after a real error would silently apply an ACL mask we never read."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        d = pathlib.Path(self.tmp.name)
        self.src = d / "src"
        self.src.write_text("x\n")
        # Group bits set: the fallback chmod raises an inherited mask from 000
        # to r, which is what would activate inherited named entries.
        os.chmod(self.src, 0o644)
        self.dst = d / "dst"
        self.dst.write_text("y\n")

    def test_real_read_error_refuses_instead_of_guessing(self):
        before = os.stat(self.dst).st_mode & 0o777
        with mock.patch.object(cc.os, "getxattr", side_effect=OSError(errno.EIO, "io")):
            with self.assertRaises(RuntimeError):
                cc._copy_access(self.src, self.dst)
        # dst left completely untouched - the source's mode bits were never
        # applied on a guess.
        self.assertEqual(os.stat(self.dst).st_mode & 0o777, before)

    def test_no_acl_answers_fall_back_to_mode_bits(self):
        # ENODATA (no attribute) and ENOTSUP (no ACL support on this fs) both
        # faithfully mean "no ACL", so copying the mode bits is correct.
        for en in (errno.ENODATA, errno.ENOTSUP):
            os.chmod(self.dst, 0o666)
            with mock.patch.object(cc.os, "getxattr", side_effect=OSError(en, "none")):
                cc._copy_access(self.src, self.dst)
            self.assertEqual(os.stat(self.dst).st_mode & 0o777, 0o644)

    def test_inherited_directory_acl_stripped_when_source_has_none(self):
        # A file created fresh in a directory that carries a default ACL
        # inherits that ACL: named entries exist but are masked off while the
        # creation mode is 0600. _copy_access's mode fallback then raises the
        # mask and would activate entries the source never granted. The
        # inherited access ACL must be stripped, leaving exactly the mode bits.
        d = pathlib.Path(self.tmp.name)
        default_acl = acl_bytes([
            (ACL_USER_OBJ, 0o7, 0),
            (ACL_USER, 0o4, os.getuid()),
            (ACL_GROUP_OBJ, 0o4, 0),
            (ACL_MASK, 0o4, 0),
            (ACL_OTHER, 0o0, 0),
        ])
        try:
            os.setxattr(d, "system.posix_acl_default", default_acl)
        except OSError:
            self.skipTest("filesystem does not support default ACLs")
        # src predates the default ACL (created in setUp), so it has none.
        try:
            os.getxattr(self.src, "system.posix_acl_access")
            self.skipTest("src unexpectedly carries an ACL")
        except OSError as e:
            if e.errno != errno.ENODATA:
                raise
        # A staged file created the way mkstemp does: inside the dir, mode 0600.
        fd, tmp_name = tempfile.mkstemp(dir=str(d), prefix="dst.tmp.")
        os.close(fd)
        try:
            cc._copy_access(self.src, tmp_name)
            self.assertEqual(os.stat(tmp_name).st_mode & 0o777, 0o644)
            try:
                os.getxattr(tmp_name, "system.posix_acl_access")
                self.fail("staged file kept the inherited named ACL entries")
            except OSError as e:
                self.assertEqual(e.errno, errno.ENODATA)
        finally:
            os.unlink(tmp_name)


class TestHyprConfigScopeAndUninstall(unittest.TestCase):
    """Covers review findings on loaded-config scoping, multi-file gesture
    disclosure/approval, clean uninstall/disable restoration, and durable
    fsync ordering."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.hypr = pathlib.Path(self.tmp.name) / ".config" / "hypr"
        self.hypr.mkdir(parents=True)
        self.lua = self.hypr / "bindings.lua"
        self.lua.write_text('hl.bind("SUPER + RETURN", hl.dsp.exec("term"))\n')
        self.state_dir = pathlib.Path(self.tmp.name) / ".local" / "state"
        self.restore_file = self.state_dir / "pending-restore.json"

        patches = [
            mock.patch.object(cc, "HOME", pathlib.Path(self.tmp.name)),
            mock.patch.object(cc, "HYPR_DIR", self.hypr),
            mock.patch.object(cc, "BINDINGS_LUA", self.lua),
            mock.patch.object(cc, "STATE_DIR", self.state_dir),
            mock.patch.object(cc, "RESTORE_STATE_FILE", self.restore_file),
            mock.patch.object(cc, "get_hyprctl_binds", return_value=[]),
        ]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)

    def test_unloaded_hypr_configs_are_ignored(self):
        (self.hypr / "hyprland.lua").write_text(
            'require("hypr.input")\n'
            'require("hypr.bindings")\n'
            '-- require("hypr.commented_out")\n'
        )
        (self.hypr / "input.lua").write_text("# clean input config\n")
        unloaded_lua = self.hypr / "unloaded.lua"
        unloaded_lua.write_text('hl.gesture({ fingers = 3, direction = "up" })\n')
        unused_conf = self.hypr / "hyprsunset.conf"
        unused_conf.write_text('hl.gesture({ fingers = 3, direction = "down" })\n')
        commented_lua = self.hypr / "commented_out.lua"
        commented_lua.write_text('drag_3fg = 1\nhl.gesture({ fingers = 3, direction = "up" })\n')

        res_check = cc.check_gesture_conflict(3)
        self.assertFalse(res_check["conflict"], res_check)
        self.assertEqual(res_check["rewrite_files"], [])

        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res_apply = cc.apply_configuration(
                "F12", True, 3, disable_gestures=True, approved_gesture_files=[]
            )
        self.assertTrue(res_apply["success"], res_apply)
        # Unloaded files stay completely untouched on disk.
        self.assertIn('direction = "up"', unloaded_lua.read_text())
        self.assertIn('direction = "down"', unused_conf.read_text())
        self.assertIn('direction = "up"', commented_lua.read_text())

    def test_hyprland_conf_source_glob_traces_only_sourced_files(self):
        conf_d = self.hypr / "conf.d"
        conf_d.mkdir()
        (self.hypr / "hyprland.conf").write_text(
            "# comment: source = ~/.config/hypr/ignored.conf\n"
            "source = ~/.config/hypr/conf.d/*.conf\n"
        )
        sourced = conf_d / "gestures.conf"
        sourced.write_text('hl.gesture({ fingers = 3, direction = "down" })\n')
        ignored = self.hypr / "ignored.conf"
        ignored.write_text('hl.gesture({ fingers = 3, direction = "up" })\n')

        res = cc.check_gesture_conflict(3)
        self.assertTrue(res["conflict"])
        self.assertEqual(res["rewrite_files"], [str(sourced)])
        self.assertNotIn("ignored.conf", res["message"])

    def test_multi_file_gesture_conflict_discloses_all_and_blocks_undisclosed(self):
        (self.hypr / "hyprland.lua").write_text(
            'require("hypr.input")\n'
            'require("hypr.t2-trackpad")\n'
            'require("hypr.bindings")\n'
        )
        input_lua = self.hypr / "input.lua"
        t2_lua = self.hypr / "t2-trackpad.lua"
        input_orig = 'hl.gesture({ fingers = 3, direction = "up", action = "workspace +1" })\n'
        t2_orig = 'hl.gesture({ fingers = 3, direction = "down", action = "workspace -1" })\n'
        input_lua.write_text(input_orig)
        t2_lua.write_text(t2_orig)

        res_check = cc.check_gesture_conflict(3)
        self.assertTrue(res_check["conflict"])
        self.assertIn("input.lua", res_check["message"])
        self.assertIn("t2-trackpad.lua", res_check["message"])
        self.assertEqual(
            {pathlib.Path(p).resolve() for p in res_check["rewrite_files"]},
            {input_lua.resolve(), t2_lua.resolve()},
        )
        status = cc.get_current_omaguake_status()
        self.assertEqual(
            {pathlib.Path(p).resolve() for p in status["suggested_gesture_rewrite_files"]},
            {input_lua.resolve(), t2_lua.resolve()},
        )
        self.assertEqual(len(status["suggested_gesture_rewrite_targets"]), 2)

        # Partial approval (only input.lua) must refuse before touching any file.
        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res_partial = cc.apply_configuration(
                "F12",
                True,
                3,
                disable_gestures=True,
                approved_gesture_files=[res_check["rewrite_targets"][0]],
            )
        self.assertFalse(res_partial["success"])
        self.assertEqual(res_partial.get("conflict_type"), "gesture")
        self.assertEqual(input_lua.read_text(), input_orig)
        self.assertEqual(t2_lua.read_text(), t2_orig)
        self.assertNotIn("BEGIN bramvanoploo.omaguake", self.lua.read_text())

        # Bare path strings without file identity/planned diff must also be refused.
        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res_strings = cc.apply_configuration(
                "F12",
                True,
                3,
                disable_gestures=True,
                approved_gesture_files=res_check["rewrite_files"],
            )
        self.assertFalse(res_strings["success"])
        self.assertEqual(res_strings.get("conflict_type"), "gesture")

        # Full target approval rewrites both loaded files cleanly.
        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res_ok = cc.apply_configuration(
                "F12",
                True,
                3,
                disable_gestures=True,
                approved_gesture_files=res_check["rewrite_targets"],
            )
        self.assertTrue(res_ok["success"], res_ok)
        self.assertIn(cc.DISABLED_GESTURE_MARKER, input_lua.read_text())
        self.assertIn(cc.DISABLED_GESTURE_MARKER, t2_lua.read_text())

    def test_gesture_approval_rejects_modified_gesture_or_retargeted_symlink_at_same_path(self):
        real_a = self.hypr / "real_a.lua"
        real_b = self.hypr / "real_b.lua"
        real_a.write_text('hl.gesture({ fingers = 3, direction = "up", action = "workspace +1" })\n')
        real_b.write_text('hl.gesture({ fingers = 3, direction = "down", action = "workspace -1" })\n')
        link_cfg = self.hypr / "input.lua"
        link_cfg.symlink_to(real_a)
        (self.hypr / "hyprland.lua").write_text('require("hypr.input")\nrequire("hypr.bindings")\n')

        res_check = cc.check_gesture_conflict(3)
        self.assertTrue(res_check["conflict"])
        approved = res_check["rewrite_targets"]

        # Case 1: Same resolved file, but conflicting gesture changed before apply.
        edited = 'hl.gesture({ fingers = 3, direction = "up", action = "killactive" })\n'
        real_a.write_text(edited)
        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res_changed = cc.apply_configuration(
                "F12", True, 3, disable_gestures=True, approved_gesture_files=approved
            )
        self.assertFalse(res_changed["success"])
        self.assertEqual(res_changed.get("conflict_type"), "gesture")
        self.assertEqual(real_a.read_text(), edited)
        self.assertNotIn("BEGIN bramvanoploo.omaguake", self.lua.read_text())

        # Refresh approval, then retarget the symlink to a different file at the same path.
        approved_new = res_changed["rewrite_targets"]
        link_cfg.unlink()
        link_cfg.symlink_to(real_b)
        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res_retargeted = cc.apply_configuration(
                "F12", True, 3, disable_gestures=True, approved_gesture_files=approved_new
            )
        self.assertFalse(res_retargeted["success"])
        self.assertEqual(res_retargeted.get("conflict_type"), "gesture")
        self.assertNotIn(cc.DISABLED_GESTURE_MARKER, real_b.read_text())

        # Approving the refreshed targets succeeds.
        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res_ok = cc.apply_configuration(
                "F12",
                True,
                3,
                disable_gestures=True,
                approved_gesture_files=res_retargeted["rewrite_targets"],
            )
        self.assertTrue(res_ok["success"], res_ok)
        self.assertIn(cc.DISABLED_GESTURE_MARKER, real_b.read_text())

    def test_disable_gestures_and_uninstall_restore_user_gestures(self):
        (self.hypr / "hyprland.lua").write_text(
            'require("hypr.input")\n'
            'require("hypr.t2-trackpad")\n'
            'require("hypr.bindings")\n'
        )
        input_lua = self.hypr / "input.lua"
        t2_lua = self.hypr / "t2-trackpad.lua"
        input_orig = (
            "-- user gestures\n"
            "hl.gesture({\n"
            "  fingers = 3,\n"
            '  direction = "up",\n'
            '  action = "workspace +1"\n'
            "})\n"
        )
        t2_orig = 'hl.gesture({ fingers = 3, direction = "down" })\n'
        input_lua.write_text(input_orig)
        t2_lua.write_text(t2_orig)

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res = cc.apply_configuration(
                "F12", True, 3, disable_gestures=True, approved_gesture_files=approved
            )
        self.assertTrue(res["success"], res)
        # Normal recovery journal is cleared after Apply succeeds.
        self.assertFalse(self.restore_file.exists())

        # Switching OmaGuake gestures off restores user gestures cleanly.
        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res_off = cc.apply_configuration("F12", False)
        self.assertTrue(res_off["success"], res_off)
        self.assertEqual(input_lua.read_text(), input_orig)
        self.assertEqual(t2_lua.read_text(), t2_orig)

        # Re-enable with replacement, then run documented uninstall command.
        approved2 = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            self.assertTrue(
                cc.apply_configuration(
                    "F12", True, 3, disable_gestures=True, approved_gesture_files=approved2
                )["success"]
            )
        self.assertFalse(self.restore_file.exists())
        self.assertIn(cc.DISABLED_GESTURE_MARKER, input_lua.read_text())

        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res_un = cc.uninstall_configuration()
        self.assertTrue(res_un["success"], res_un)
        self.assertEqual(input_lua.read_text(), input_orig)
        self.assertEqual(t2_lua.read_text(), t2_orig)
        self.assertNotIn("BEGIN bramvanoploo.omaguake", self.lua.read_text())
        self.assertFalse(self.restore_file.exists())

    def test_switching_to_4_fingers_restores_disabled_3_finger_gestures(self):
        (self.hypr / "hyprland.lua").write_text('require("hypr.input")\nrequire("hypr.bindings")\n')
        input_lua = self.hypr / "input.lua"
        input_orig = 'hl.gesture({ fingers = 3, direction = "up" })\n'
        input_lua.write_text(input_orig)

        approved = cc.check_gesture_conflict(3)["rewrite_targets"]
        with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            self.assertTrue(
                cc.apply_configuration(
                    "F12", True, 3, disable_gestures=True, approved_gesture_files=approved
                )["success"]
            )
            self.assertIn(cc.DISABLED_GESTURE_MARKER, input_lua.read_text())
            res_4 = cc.apply_configuration("F12", True, 4, disable_gestures=False)
        self.assertTrue(res_4["success"], res_4)
        self.assertEqual(input_lua.read_text(), input_orig)

    def test_durable_fsync_ordering_on_journal_and_config_writes(self):
        events = []
        real_fsync = cc.os.fsync
        real_replace = cc.os.replace
        real_renameat2 = cc._renameat2
        real_unlink = cc.os.unlink

        def spy_fsync(fd):
            events.append(("fsync", fd))
            return real_fsync(fd)

        def spy_replace(src, dst):
            events.append(("replace", str(pathlib.Path(dst).name)))
            return real_replace(src, dst)

        def spy_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags):
            events.append(("renameat2", str(new_name), flags))
            return real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)

        def spy_unlink(p, **kwargs):
            events.append(("unlink", str(pathlib.Path(p).name)))
            return real_unlink(p, **kwargs)

        with mock.patch.object(cc.os, "fsync", side_effect=spy_fsync), \
             mock.patch.object(cc.os, "replace", side_effect=spy_replace), \
             mock.patch.object(cc, "_renameat2", side_effect=spy_renameat2), \
             mock.patch.object(cc.os, "unlink", side_effect=spy_unlink), \
             mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
            res = cc.apply_configuration("CTRL + SPACE", False)

        self.assertTrue(res["success"], res)
        # Journal saved & dir-fsynced before bindings.lua exchanged; every
        # journal replace preceded by file fsync and followed by dir fsync;
        # bindings.lua exchange followed by old-inode unlink and dir fsync;
        # final journal unlink also dir-fsynced.
        journal_replaces = [i for i, ev in enumerate(events) if ev == ("replace", "pending-restore.json")]
        self.assertGreaterEqual(len(journal_replaces), 2)
        bindings_idx = next(i for i, ev in enumerate(events) if ev[0] == "renameat2" and ev[1] == "bindings.lua")
        self.assertLess(journal_replaces[0], bindings_idx)
        for idx in journal_replaces:
            self.assertEqual(events[idx - 1][0], "fsync", f"missing pre-replace fsync at {events[:idx+1]}")
            self.assertEqual(events[idx + 1][0], "fsync", f"missing post-replace dir fsync at {events[idx:]}")
        self.assertEqual(events[bindings_idx - 1][0], "fsync")
        self.assertEqual(events[bindings_idx + 1][0], "renameat2")
        self.assertEqual(events[bindings_idx + 1][2], cc._RENAME_NOREPLACE)
        self.assertEqual(events[bindings_idx + 2][0], "fsync")
        self.assertEqual(events[bindings_idx + 3][0], "fsync")
        unlink_idx = next(i for i, ev in enumerate(events) if ev == ("unlink", "pending-restore.json"))
        self.assertEqual(events[unlink_idx + 1][0], "fsync")

    def test_gesture_replacement_refuses_missing_or_wrong_type_approval_payload(self):
        (self.hypr / "hyprland.lua").write_text('require("hypr.input")\nrequire("hypr.bindings")\n')
        input_lua = self.hypr / "input.lua"
        input_orig = 'hl.gesture({ fingers = 3, direction = "up", action = "workspace +1" })\n'
        input_lua.write_text(input_orig)
        lua_orig = self.lua.read_text()

        # Python API: None, wrong types, malformed dicts, duplicates all rejected fail-closed.
        bad_payloads = [
            None,
            {},
            "[]",
            123,
            True,
            [str(input_lua)],
            [{"resolved": str(input_lua.resolve())}],
            [{
                "resolved": str(input_lua.resolve()),
                "identity": [1, 2, 3, 4, 5, 6, None],
                "content_sha256": "not-hex",
                "planned_sha256": "a" * 64,
            }],
        ]
        for payload in bad_payloads:
            with mock.patch.object(cc.subprocess, "run", lambda *a, **k: None):
                res = cc.apply_configuration(
                    "F12", True, 3, disable_gestures=True, approved_gesture_files=payload
                )
            self.assertFalse(res["success"], f"expected refusal for payload={payload!r}")
            self.assertEqual(res.get("conflict_type"), "gesture")
            self.assertEqual(input_lua.read_text(), input_orig)
            self.assertEqual(self.lua.read_text(), lua_orig)

        # CLI subprocess: missing arg 8, non-list JSON, invalid JSON all rejected fail-closed.
        env = dict(os.environ, HOME=self.tmp.name, XDG_STATE_HOME=str(self.state_dir.parent.parent))
        script = str(pathlib.Path(cc.__file__).resolve())
        cli_cases = [
            [sys.executable, script, "apply", "F12", "1", "3", "0", "1", "0"],
            [sys.executable, script, "apply", "F12", "1", "3", "0", "1", "0", "{}"],
            [sys.executable, script, "apply", "F12", "1", "3", "0", "1", "0", "not-json"],
            [sys.executable, script, "apply", "F12", "1", "3", "0", "1", "0", json.dumps([str(input_lua)])],
        ]
        for cmd in cli_cases:
            proc = subprocess.run(cmd, env=env, capture_output=True, text=True)
            self.assertNotEqual(proc.returncode, 0, f"expected CLI failure for {cmd}: {proc.stdout}")
            parsed = json.loads(proc.stdout)
            self.assertFalse(parsed["success"])
            self.assertEqual(parsed.get("conflict_type"), "gesture")
            self.assertEqual(input_lua.read_text(), input_orig)
            self.assertEqual(self.lua.read_text(), lua_orig)

    def test_concurrent_save_between_final_check_and_replace_is_preserved_not_clobbered(self):
        # Simulates an external editor saving to target AFTER atomic_write's
        # pre-swap identity check passes and RIGHT BEFORE renameat2(RENAME_EXCHANGE).
        (self.hypr / "hyprland.lua").write_text('require("hypr.input")\nrequire("hypr.bindings")\n')
        input_lua = self.hypr / "input.lua"
        orig = 'hl.gesture({ fingers = 3, direction = "up", action = "workspace +1" })\n'
        input_lua.write_text(orig)
        content, expected = cc.read_stable(input_lua)

        # Case 1: External atomic save replaces target right before RENAME_EXCHANGE.
        external_save = 'hl.gesture({ fingers = 3, direction = "up", action = "killactive" })\n'
        real_renameat2 = cc._renameat2
        injected = {"done": False}

        def race_before_exchange(old_dirfd, old_name, new_dirfd, new_name, flags):
            if not injected["done"] and new_name == input_lua.name and flags == cc._RENAME_EXCHANGE:
                injected["done"] = True
                tmp_ext = input_lua.with_name("external.tmp")
                tmp_ext.write_text(external_save)
                os.replace(tmp_ext, input_lua)
            return real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)

        with mock.patch.object(cc, "_renameat2", side_effect=race_before_exchange):
            with self.assertRaises(cc.ConcurrentEditError):
                cc.atomic_write(input_lua, "-- stale approved rewrite\n", expected)

        self.assertEqual(input_lua.read_text(), external_save)
        self.assertFalse([p for p in self.hypr.iterdir() if ".tmp." in p.name])

        # Case 2: Same-size in-place edit preserving exact mtime_ns after read_stable.
        input_lua.write_text("AAAA\n")
        st_orig = os.stat(input_lua)
        _, exp_same = cc.read_stable(input_lua)
        with open(input_lua, "r+b") as fh:
            fh.seek(0)
            fh.write(b"BBBB\n")
        os.utime(input_lua, ns=(st_orig.st_atime_ns, st_orig.st_mtime_ns))

        with self.assertRaises(cc.ConcurrentEditError):
            cc.atomic_write(input_lua, "OUR!\n", exp_same)

        self.assertEqual(input_lua.read_text(), "BBBB\n")
        self.assertFalse([p for p in self.hypr.iterdir() if ".tmp." in p.name])

        # Case 3: Fresh file created concurrently right before RENAME_NOREPLACE.
        fresh = self.hypr / "brand_new.lua"
        _, exp_none = cc.read_stable(fresh)
        self.assertIsNone(exp_none)
        injected3 = {"done": False}

        def race_before_noreplace(old_dirfd, old_name, new_dirfd, new_name, flags):
            if not injected3["done"] and new_name == fresh.name and flags == cc._RENAME_NOREPLACE:
                injected3["done"] = True
                fresh.write_text("-- created concurrently\n")
            return real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)

        with mock.patch.object(cc, "_renameat2", side_effect=race_before_noreplace):
            with self.assertRaises(cc.ConcurrentEditError):
                cc.atomic_write(fresh, "-- ours\n", exp_none)

        self.assertEqual(fresh.read_text(), "-- created concurrently\n")
        self.assertFalse([p for p in self.hypr.iterdir() if ".tmp." in p.name])

    def test_atomic_unlink_preserves_file_modified_right_before_unlink(self):
        created = self.hypr / "created_by_plugin.lua"
        created.write_text("-- plugin created\n")
        _, expected = cc.read_stable(created)
        real_renameat2 = cc._renameat2
        injected = {"done": False}

        def race_before_unlink(old_dirfd, old_name, new_dirfd, new_name, flags):
            if not injected["done"] and old_name == created.name and flags == cc._RENAME_NOREPLACE:
                injected["done"] = True
                tmp_u = self.hypr / "user_edit.tmp"
                tmp_u.write_text("-- user edited right before restore unlink\n")
                os.replace(tmp_u, created)
            return real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)

        with mock.patch.object(cc, "_renameat2", side_effect=race_before_unlink):
            with self.assertRaises(cc.ConcurrentEditError):
                cc._atomic_unlink_if_matches(created, expected)

        self.assertEqual(created.read_text(), "-- user edited right before restore unlink\n")

    def test_displaced_fifo_does_not_stall_and_rolls_back_cleanly(self):
        target = self.hypr / "fifo_race.lua"
        target.write_text("original\n")
        _, expected = cc.read_stable(target)
        real_renameat2 = cc._renameat2
        injected = {"done": False}

        def replace_with_fifo_before_exchange(old_dirfd, old_name, new_dirfd, new_name, flags):
            if not injected["done"] and new_name == target.name and flags == cc._RENAME_EXCHANGE:
                injected["done"] = True
                fifo_tmp = self.hypr / "planted.fifo"
                os.mkfifo(fifo_tmp)
                os.replace(fifo_tmp, target)
            return real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)

        with mock.patch.object(cc, "_renameat2", side_effect=replace_with_fifo_before_exchange):
            with self.assertRaises(cc.ConcurrentEditError):
                cc.atomic_write(target, "staged\n", expected)

        self.assertTrue(stat.S_ISFIFO(os.lstat(target).st_mode))
        self.assertFalse([p for p in self.hypr.iterdir() if ".tmp." in p.name])

    def test_displaced_oversized_and_growing_file_are_rejected_bounded(self):
        target = self.hypr / "size_race.lua"
        target.write_text("short\n")
        _, expected = cc.read_stable(target)
        oversized = "X" * (1024 * 1024)
        real_renameat2 = cc._renameat2
        real_open = cc.os.open
        opened_tmp_for_verify = []
        injected = {"done": False}

        def replace_with_large_before_exchange(old_dirfd, old_name, new_dirfd, new_name, flags):
            if not injected["done"] and new_name == target.name and flags == cc._RENAME_EXCHANGE:
                injected["done"] = True
                big_tmp = self.hypr / "big.tmp"
                big_tmp.write_text(oversized)
                os.replace(big_tmp, target)
            return real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)

        def spy_open(path, flags, *args, **kwargs):
            if isinstance(path, str) and ".tmp." in path and (flags & os.O_NONBLOCK):
                opened_tmp_for_verify.append(path)
            return real_open(path, flags, *args, **kwargs)

        with mock.patch.object(cc, "_renameat2", side_effect=replace_with_large_before_exchange), \
             mock.patch.object(cc.os, "open", side_effect=spy_open):
            with self.assertRaises(cc.ConcurrentEditError):
                cc.atomic_write(target, "staged\n", expected)

        # Oversized displaced file was rejected at lstat before opening/reading it.
        self.assertEqual(target.read_text(), oversized)
        self.assertEqual(len(opened_tmp_for_verify), 2)  # only _fsync_file_at + _is_regular_identity_at on staged

        # Direct bounded-read test: growing fd past expected_size stops at expected_size + 1.
        grow = self.hypr / "grow.lua"
        grow.write_text("12345")
        _, exp_grow = cc.read_stable(grow)
        exp_sha = cc._EXPECTED_SHA256_BY_IDENT[exp_grow]
        dir_fd = os.open(str(self.hypr), os.O_RDONLY | os.O_DIRECTORY)
        try:
            read_sizes = []
            real_read = cc.os.read

            def fake_growing_read(fd, n):
                read_sizes.append(n)
                if len(read_sizes) == 1:
                    return b"12345"
                return b"Z"  # simulates appended bytes beyond expected_size

            with mock.patch.object(cc.os, "read", side_effect=fake_growing_read):
                ok = cc._verify_displaced_fd(grow.name, dir_fd, exp_grow, exp_sha)
            self.assertFalse(ok)
            self.assertEqual(read_sizes, [5, 1])
        finally:
            os.close(dir_fd)

    def test_rollback_race_preserves_newer_save_and_reports_recovery_filename(self):
        # Case A: Editor A saves V2 before Swap #1, and Editor B saves V3
        # between Swap #1's ownership check and rollback Swap #2!
        target = self.hypr / "rollback_race.lua"
        target.write_text("V1\n")
        _, expected = cc.read_stable(target)
        v2 = "V2-editor-a\n"
        v3 = "V3-editor-b\n"
        real_renameat2 = cc._renameat2
        exchange_count = {"n": 0}

        def double_race(old_dirfd, old_name, new_dirfd, new_name, flags):
            if new_name == target.name and flags == cc._RENAME_EXCHANGE:
                exchange_count["n"] += 1
                if exchange_count["n"] == 1:
                    # Editor A saves V2 right before Swap #1
                    tmp_a = self.hypr / "ed_a.tmp"
                    tmp_a.write_text(v2)
                    os.replace(tmp_a, target)
                elif exchange_count["n"] == 2:
                    # Editor B saves V3 right between rollback ownership check and Swap #2
                    tmp_b = self.hypr / "ed_b.tmp"
                    tmp_b.write_text(v3)
                    os.replace(tmp_b, target)
            return real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)

        with mock.patch.object(cc, "_renameat2", side_effect=double_race):
            with self.assertRaises(cc.ConcurrentEditError) as ctx:
                cc.atomic_write(target, "staged\n", expected)

        # Editor B's newer V3 is restored to the live path, AND V2 is preserved
        # at the recovery filename reported in the error message.
        self.assertEqual(target.read_text(), v3)
        msg = str(ctx.exception)
        self.assertIn("displaced revision preserved at ", msg)
        rec_path = pathlib.Path(msg.split("displaced revision preserved at ", 1)[1].strip())
        self.assertTrue(rec_path.exists(), f"missing reported recovery file: {rec_path}")
        self.assertTrue(rec_path.name.endswith(".concurrent.bak"))
        self.assertEqual(rec_path.read_text(), v2)

        # Case B: Editor B saves V3 immediately after Swap #1 (before rollback check).
        target2 = self.hypr / "rollback_race2.lua"
        target2.write_text("V1\n")
        _, expected2 = cc.read_stable(target2)
        ex2 = {"n": 0}

        def post_swap_editor_b(old_dirfd, old_name, new_dirfd, new_name, flags):
            if new_name == target2.name and flags == cc._RENAME_EXCHANGE:
                ex2["n"] += 1
                if ex2["n"] == 1:
                    tmp_a = self.hypr / "ed_a2.tmp"
                    tmp_a.write_text(v2)
                    os.replace(tmp_a, target2)
                    res = real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)
                    tmp_b = self.hypr / "ed_b2.tmp"
                    tmp_b.write_text(v3)
                    os.replace(tmp_b, target2)
                    return res
            return real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)

        with mock.patch.object(cc, "_renameat2", side_effect=post_swap_editor_b):
            with self.assertRaises(cc.ConcurrentEditError) as ctx2:
                cc.atomic_write(target2, "staged\n", expected2)

        self.assertEqual(target2.read_text(), v3)
        msg2 = str(ctx2.exception)
        self.assertIn("displaced revision preserved at ", msg2)
        rec_path2 = pathlib.Path(msg2.split("displaced revision preserved at ", 1)[1].strip())
        self.assertTrue(rec_path2.exists())
        self.assertEqual(rec_path2.read_text(), v2)

    def test_atomic_unlink_rollback_collision_reports_recovery_path(self):
        created = self.hypr / "unlink_collide.lua"
        created.write_text("orig\n")
        _, expected = cc.read_stable(created)
        real_renameat2 = cc._renameat2
        calls = {"n": 0}

        def collide_during_unlink(old_dirfd, old_name, new_dirfd, new_name, flags):
            if flags == cc._RENAME_NOREPLACE:
                calls["n"] += 1
                if calls["n"] == 1:
                    tmp_v2 = self.hypr / "v2.tmp"
                    tmp_v2.write_text("V2-before-unlink\n")
                    os.replace(tmp_v2, created)
                elif calls["n"] == 2:
                    created.write_text("V3-new-file\n")
            return real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)

        with mock.patch.object(cc, "_renameat2", side_effect=collide_during_unlink):
            with self.assertRaises(cc.ConcurrentEditError) as ctx:
                cc._atomic_unlink_if_matches(created, expected)

        self.assertEqual(created.read_text(), "V3-new-file\n")
        msg = str(ctx.exception)
        self.assertIn("displaced revision preserved at ", msg)
        rec_path = pathlib.Path(msg.split("displaced revision preserved at ", 1)[1].strip())
        self.assertTrue(rec_path.exists())
        self.assertEqual(rec_path.read_text(), "V2-before-unlink\n")

    def test_open_writer_blocks_replace_so_editor_keeps_edit_on_live_file(self):
        # Editor opens target for writing BEFORE atomic_write starts (without
        # having written yet), then finishes writing after atomic_write aborts.
        target = self.hypr / "editor_open.lua"
        target.write_text("original\n")
        _, expected = cc.read_stable(target)
        editor_fd = os.open(str(target), os.O_RDWR)
        try:
            with self.assertRaises(cc.ConcurrentEditError):
                cc.atomic_write(target, "staged\n", expected)
            # Editor writes after atomic_write refused: live file receives it.
            os.ftruncate(editor_fd, 0)
            os.lseek(editor_fd, 0, os.SEEK_SET)
            os.write(editor_fd, b"editor-finished-later\n")
        finally:
            os.close(editor_fd)

        self.assertEqual(target.read_text(), "editor-finished-later\n")
        self.assertFalse([p for p in self.hypr.iterdir() if ".tmp." in p.name])

    def test_concurrent_writer_open_during_swap_breaks_lease_rolls_back_and_unblocks(self):
        # Another process opens target O_RDWR AFTER F_SETLEASE(F_RDLCK) and
        # BEFORE RENAME_EXCHANGE: kernel pauses its open and breaks our lease;
        # atomic_write detects the broken lease, rolls back the original inode
        # to the live path, and releases the lease so the child's write lands
        # on the live file.
        target = self.hypr / "lease_break.lua"
        target.write_text("original\n")
        _, expected = cc.read_stable(target)
        real_renameat2 = cc._renameat2
        child_holder = {}

        def spawn_writer_before_exchange(old_dirfd, old_name, new_dirfd, new_name, flags):
            if "proc" not in child_holder and new_name == target.name and flags == cc._RENAME_EXCHANGE:
                child_script = (
                    "import os, sys; sys.stdout.write('go\\n'); sys.stdout.flush(); "
                    f"fd = os.open({str(target)!r}, os.O_RDWR); "
                    "os.ftruncate(fd, 0); os.lseek(fd, 0, os.SEEK_SET); "
                    "os.write(fd, b'child-writer-edit\\n'); os.close(fd)"
                )
                proc = subprocess.Popen(
                    [sys.executable, "-c", child_script],
                    stdout=subprocess.PIPE,
                    text=True,
                )
                child_holder["proc"] = proc
                # Wait until child has started Python and is entering os.open(O_RDWR).
                self.assertEqual(proc.stdout.readline().strip(), "go")
                time.sleep(0.08)
            return real_renameat2(old_dirfd, old_name, new_dirfd, new_name, flags)

        try:
            with mock.patch.object(cc, "_renameat2", side_effect=spawn_writer_before_exchange):
                with self.assertRaises(cc.ConcurrentEditError):
                    cc.atomic_write(target, "staged\n", expected)
        finally:
            if "proc" in child_holder:
                proc = child_holder["proc"]
                proc.wait(timeout=3.0)
                if proc.stdout:
                    proc.stdout.close()

        self.assertEqual(child_holder["proc"].returncode, 0)
        self.assertEqual(target.read_text(), "child-writer-edit\n")
        self.assertFalse([p for p in self.hypr.iterdir() if ".tmp." in p.name])

    def test_open_writer_blocks_atomic_unlink_so_editor_keeps_edit(self):
        created = self.hypr / "unlink_open_writer.lua"
        created.write_text("plugin-created\n")
        _, expected = cc.read_stable(created)
        editor_fd = os.open(str(created), os.O_RDWR)
        try:
            with self.assertRaises(cc.ConcurrentEditError):
                cc._atomic_unlink_if_matches(created, expected)
            os.ftruncate(editor_fd, 0)
            os.lseek(editor_fd, 0, os.SEEK_SET)
            os.write(editor_fd, b"kept-by-editor\n")
        finally:
            os.close(editor_fd)

        self.assertTrue(created.exists())
        self.assertEqual(created.read_text(), "kept-by-editor\n")

    def test_lease_break_between_verification_and_quarantine_rolls_back_onto_live_file(self):
        # Regression for #7436634351: an in-flight writer requests a lease break
        # AFTER _verify_displaced_fd returned True and BEFORE disposing of
        # tmp_base. Because orig_inode is quarantined (st_nlink stays 1) rather
        # than unlinked, post-quarantine F_GETLEASE detects the break and rolls
        # orig_inode right back onto the live path BEFORE F_UNLCK unblocks the writer.
        target = self.hypr / "gap_break.lua"
        target.write_text("original\n")
        _, expected = cc.read_stable(target)
        real_quarantine = cc._quarantine_displaced_inode
        child_holder = {}

        def break_lease_after_verification(src_dir_fd, tmp_base, disp_dir_fd, target_base, expected_sha256):
            disp_name = real_quarantine(src_dir_fd, tmp_base, disp_dir_fd, target_base, expected_sha256)
            if "proc" not in child_holder:
                # Open the exact quarantined orig_inode O_RDWR in a child process
                # to simulate an in-flight open reaching break_lease() in the gap.
                disp_path = str(self.state_dir / "displaced" / disp_name)
                child_script = (
                    "import os, sys; sys.stdout.write('go\\n'); sys.stdout.flush(); "
                    f"fd = os.open({disp_path!r}, os.O_RDWR); "
                    "os.ftruncate(fd, 0); os.lseek(fd, 0, os.SEEK_SET); "
                    "os.write(fd, b'saved-in-gap\\n'); os.close(fd)"
                )
                proc = subprocess.Popen(
                    [sys.executable, "-c", child_script],
                    stdout=subprocess.PIPE,
                    text=True,
                )
                child_holder["proc"] = proc
                self.assertEqual(proc.stdout.readline().strip(), "go")
                time.sleep(0.08)
            return disp_name

        try:
            with mock.patch.object(cc, "_quarantine_displaced_inode", side_effect=break_lease_after_verification):
                with self.assertRaises(cc.ConcurrentEditError):
                    cc.atomic_write(target, "staged\n", expected)
        finally:
            if "proc" in child_holder:
                proc = child_holder["proc"]
                proc.wait(timeout=3.0)
                if proc.stdout:
                    proc.stdout.close()

        self.assertEqual(child_holder["proc"].returncode, 0)
        self.assertEqual(target.read_text(), "saved-in-gap\n")
        self.assertFalse([p for p in self.hypr.iterdir() if ".tmp." in p.name])

    def test_atomic_unlink_lease_break_between_verification_and_quarantine_rolls_back(self):
        created = self.hypr / "unlink_gap_break.lua"
        created.write_text("plugin-created\n")
        _, expected = cc.read_stable(created)
        real_quarantine = cc._quarantine_displaced_inode
        child_holder = {}

        def break_lease_after_verification(src_dir_fd, tmp_base, disp_dir_fd, target_base, expected_sha256):
            disp_name = real_quarantine(src_dir_fd, tmp_base, disp_dir_fd, target_base, expected_sha256)
            if "proc" not in child_holder:
                disp_path = str(self.state_dir / "displaced" / disp_name)
                child_script = (
                    "import os, sys; sys.stdout.write('go\\n'); sys.stdout.flush(); "
                    f"fd = os.open({disp_path!r}, os.O_RDWR); "
                    "os.ftruncate(fd, 0); os.lseek(fd, 0, os.SEEK_SET); "
                    "os.write(fd, b'saved-in-unlink-gap\\n'); os.close(fd)"
                )
                proc = subprocess.Popen(
                    [sys.executable, "-c", child_script],
                    stdout=subprocess.PIPE,
                    text=True,
                )
                child_holder["proc"] = proc
                self.assertEqual(proc.stdout.readline().strip(), "go")
                time.sleep(0.08)
            return disp_name

        try:
            with mock.patch.object(cc, "_quarantine_displaced_inode", side_effect=break_lease_after_verification):
                with self.assertRaises(cc.ConcurrentEditError):
                    cc._atomic_unlink_if_matches(created, expected)
        finally:
            if "proc" in child_holder:
                proc = child_holder["proc"]
                proc.wait(timeout=3.0)
                if proc.stdout:
                    proc.stdout.close()

        self.assertEqual(child_holder["proc"].returncode, 0)
        self.assertTrue(created.exists())
        self.assertEqual(created.read_text(), "saved-in-unlink-gap\n")

    def test_prune_displaced_dir_keeps_modified_or_open_entries_and_prunes_aged_unmodified(self):
        disp_dir = self.state_dir / "displaced"
        disp_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        old_time = int(time.time()) - 600
        now_sec = int(time.time())

        def make_entry(prefix, text, quarantine_sec, mtime, write_after=None):
            sha = cc._sha256_text(text)
            p = disp_dir / f"{prefix}.123.1.{quarantine_sec}.{sha}.displaced"
            p.write_text(text if write_after is None else write_after)
            os.utime(p, (mtime, mtime))
            return p

        aged_clean = make_entry("aged_clean", "clean\n", old_time, old_time)
        # Long-unchanged config (old mtime) quarantined just now must survive!
        old_mtime_fresh_quarantine = make_entry("old_mtime_fresh_q", "ancient\n", now_sec, old_time - 86400)
        aged_modified = make_entry("aged_mod", "orig\n", old_time, old_time, write_after="late-editor-save\n")
        aged_open = make_entry("aged_open", "open\n", old_time, old_time)

        disp_fd = os.open(str(disp_dir), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        open_wfd = os.open(str(aged_open), os.O_RDWR)
        try:
            cc._prune_displaced_dir(disp_fd, disp_dir, max_age_seconds=300)
        finally:
            os.close(open_wfd)
            os.close(disp_fd)

        self.assertFalse(aged_clean.exists())
        self.assertTrue(old_mtime_fresh_quarantine.exists())
        self.assertTrue(aged_modified.exists())
        self.assertEqual(aged_modified.read_text(), "late-editor-save\n")
        self.assertTrue(aged_open.exists())

    def test_long_unchanged_config_survives_same_operation_quarantine_and_prune(self):
        # Regression for #7436837627: a config file whose mtime is months old
        # must NOT be pruned during the same atomic_write / _atomic_unlink_if_matches
        # operation that quarantined it.
        old_cfg = self.hypr / "ancient.lua"
        old_cfg.write_text("unchanged-for-months\n")
        ancient_ts = time.time() - 86400 * 180
        os.utime(old_cfg, (ancient_ts, ancient_ts))
        _, expected = cc.read_stable(old_cfg)

        cc.atomic_write(old_cfg, "updated\n", expected)
        disp_dir = self.state_dir / "displaced"
        kept = [p for p in disp_dir.iterdir() if p.name.startswith("ancient.lua.") and p.name.endswith(".displaced")]
        self.assertEqual(len(kept), 1)
        self.assertEqual(kept[0].read_text(), "unchanged-for-months\n")

        # Same guarantee for _atomic_unlink_if_matches on an ancient file.
        old_created = self.hypr / "ancient_created.lua"
        old_created.write_text("created-months-ago\n")
        os.utime(old_created, (ancient_ts, ancient_ts))
        _, exp_created = cc.read_stable(old_created)
        cc._atomic_unlink_if_matches(old_created, exp_created)
        self.assertFalse(old_created.exists())
        kept_un = [p for p in disp_dir.iterdir() if p.name.startswith("ancient_created.lua.") and p.name.endswith(".displaced")]
        self.assertEqual(len(kept_un), 1)
        self.assertEqual(kept_un[0].read_text(), "created-months-ago\n")


if __name__ == "__main__":
    unittest.main()
