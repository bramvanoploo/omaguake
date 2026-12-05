#!/usr/bin/env python3
import base64
import contextlib
import copy
import ctypes
import fcntl
import glob
import hashlib
import sys
import os
import re
import json
import errno
import signal
import stat
import subprocess
import tempfile
import time
from pathlib import Path

HOME = Path(os.environ.get("HOME", str(Path.home())))
HYPR_DIR = HOME / ".config" / "hypr"
BINDINGS_LUA = HYPR_DIR / "bindings.lua"

PLUGIN_ID = "bramvanoploo.omaguake"
STATE_DIR = Path(os.environ.get("XDG_STATE_HOME") or (HOME / ".local" / "state")) / "omarchy" / PLUGIN_ID
RESTORE_STATE_FILE = STATE_DIR / "pending-restore.json"

HYPR_CONFIG_PRIORITY = ["input.lua", "bindings.lua", "t2-trackpad.lua", "hyprland.lua", "hyprland-gui.lua"]

# Blur rule for the panel's dedicated blur surface (Overlay.qml blurWindow,
# namespace "omaguake"). Kept in the own block below so apply and ensure-blur
# can never drift apart.
BLUR_RULE = 'hl.layer_rule({ match = { namespace = "omaguake" }, blur = true, no_anim = true, animation = "none" })'

# The single marker pattern for our own bindings.lua block. One source string,
# compiled three ways (plain match, split-keep, match-inner) so the block
# markers can never drift apart between readers and writers.
OWN_BLOCK_SRC = r"-- BEGIN bramvanoploo\.omaguake.*?-- END bramvanoploo\.omaguake"
OWN_BLOCK = re.compile(OWN_BLOCK_SRC, re.DOTALL)
OWN_BLOCK_KEEP = re.compile("(" + OWN_BLOCK_SRC + ")", re.DOTALL)
OWN_BLOCK_INNER = re.compile(
    r"-- BEGIN bramvanoploo\.omaguake(.*?)-- END bramvanoploo\.omaguake", re.DOTALL)

HL_BIND_RE = re.compile(r'hl\.bind\(\s*["\']([^"\']+)["\']')


def warn(context, exc=None):
    """Fail-open paths must at least be observable: without this a malformed
    config reads as 'no conflict' with zero trace."""
    msg = f"conflict-checker: {context}"
    if exc is not None:
        msg += f": {exc}"
    sys.stderr.write(msg + "\n")

MOD_MAP = {
    "super": 64,
    "mod4": 64,
    "logo": 64,
    "win": 64,
    "ctrl": 4,
    "control": 4,
    "shift": 1,
    "alt": 8,
    "mod1": 8,
}

# Key aliases normalized to a canonical hyprctl/QML name
KEY_ALIASES = {
    "BACKQUOTE": "GRAVE",
    "BACKTICK": "GRAVE",
    "GRAVE_ACCENT": "GRAVE",
    "`": "GRAVE",
    "~": "GRAVE",
    "ESC": "ESCAPE",
    "ENTER": "RETURN",
    "DEL": "DELETE",
    "PGUP": "PAGEUP",
    "PGDN": "PAGEDOWN",
    # The QML recorder emits these symbol chars as the base key ("CTRL + =").
    # Map them to the keysym names hyprland resolves (case-insensitively).
    "+": "PLUS",
    "-": "MINUS",
    "=": "EQUAL",
}

# Keys accepted verbatim (letters, digits, function keys) + this allowlist.
SAFE_KEY_EXTRA = {
    "SPACE", "GRAVE", "RETURN", "TAB", "ESCAPE", "BACKSPACE", "INSERT",
    "DELETE", "HOME", "END", "PAGEUP", "PAGEDOWN", "MINUS", "EQUAL",
    "COMMA", "PERIOD", "SLASH", "SEMICOLON", "APOSTROPHE", "BACKSLASH",
    "PLUS",
}


def is_safe_key(key):
    """Keys reaching the Lua template must be inert: no quotes, backslashes,
    spaces, braces, or newlines that could break out of the generated binding."""
    if not key:
        return False
    if key in SAFE_KEY_EXTRA:
        return True
    if re.fullmatch(r"[A-Z0-9]", key):
        return True
    if re.fullmatch(r"F(?:[1-9]|1[0-2])", key):
        return True
    return False


def normalize_key_chord(chord_str):
    if not chord_str:
        return None, 0, ""
    # Split on " + " separators first so a lone "+" token (the plus key)
    # survives; compact hyprland-style chords ("CTRL+SPACE", "CTRL,,SPACE")
    # only ever arrive when there is no spaced separator at all.
    cleaned = chord_str.strip()
    tokens = [t.strip() for t in cleaned.split(" + ") if t.strip()]
    if len(tokens) == 1:
        tokens = [t.strip() for t in re.split(r"[+,]", cleaned) if t.strip()]
    if not tokens:
        return None, 0, ""
    
    mods = 0
    mod_names = []
    key = ""
    for token in tokens:
        tl = token.lower()
        if tl in MOD_MAP:
            mods |= MOD_MAP[tl]
            mod_names.append(tl.upper())
        else:
            key = token.upper()

    key = KEY_ALIASES.get(key, key)
    if not is_safe_key(key):
        return None, 0, ""
    
    return "+".join(sorted(mod_names)) + " + " + key if mod_names else key, mods, key

def get_hyprctl_binds():
    try:
        out = subprocess.check_output(["hyprctl", "binds", "-j"], timeout=3)
        return json.loads(out)
    except Exception as e:
        warn("hyprctl binds failed; conflict scan continues without live binds", e)
        return []

def non_own_binds(binds):
    """hyprctl binds that were not created by OmaGuake itself."""
    for b in binds:
        if PLUGIN_ID in (b.get("arg", "") or "") or PLUGIN_ID in (b.get("description", "") or ""):
            continue
        yield b

def bind_desc(b):
    return b.get("description", "") or b.get("arg", "") or b.get("dispatcher", "") or "system action"

def lua_bind_pairs():
    """(modmask, key, normalized, desc) for every non-OmaGuake hl.bind in bindings.lua."""
    pairs = []
    if not BINDINGS_LUA.exists():
        return pairs
    try:
        content = OWN_BLOCK.sub("", BINDINGS_LUA.read_text(encoding="utf-8"))
    except Exception as e:
        warn(f"could not read {BINDINGS_LUA}", e)
        return pairs
    for line in content.splitlines():
        line = line.strip()
        if line.startswith("--"):
            continue
        m = re.search(r'bind\s*\(\s*["\']([^"\']+)["\']\s*,\s*(?:["\']([^"\']*)["\']|[^,\)]+)', line)
        if not m:
            continue
        norm, mods, key = normalize_key_chord(m.group(1))
        if not key:
            continue
        desc = m.group(2) if m.group(2) else "custom Hyprland binding"
        pairs.append((mods, key, norm, desc))
    return pairs

def check_key_conflict(candidate_chord):
    norm, target_mods, target_key = normalize_key_chord(candidate_chord)
    if not target_key:
        return {
            "conflict": True,
            "message": "Invalid keybinding string."
        }
    
    # Check if this chord is already our own binding in bindings.lua
    current_own_chord = None
    if BINDINGS_LUA.exists():
        try:
            m_blk = OWN_BLOCK_INNER.search(BINDINGS_LUA.read_text(encoding="utf-8"))
            m_own = HL_BIND_RE.search(m_blk.group(1)) if m_blk else None
            if m_own:
                current_own_chord, _, _ = normalize_key_chord(m_own.group(1))
        except Exception as e:
            warn(f"could not read own-binding block from {BINDINGS_LUA}", e)
            
    if current_own_chord and norm == current_own_chord:
        return {
            "conflict": False,
            "message": f"Keybinding '{norm}' is currently assigned to OmaGuake."
        }

    for b in non_own_binds(get_hyprctl_binds()):
        b_key = str(b.get("key", "")).upper()
        b_modmask = int(b.get("modmask", 0))
        
        # Check match
        if b_key == target_key and b_modmask == target_mods:
            return {
                "conflict": True,
                "message": f"Conflicts with existing binding: '{norm}' is assigned to '{bind_desc(b)}'."
            }
    
    # Also scan bindings.lua for un-dispatched or commented out bindings
    for mods, key, _norm, desc in lua_bind_pairs():
        if key == target_key and mods == target_mods:
            return {
                "conflict": True,
                "message": f"Conflicts with binding in ~/.config/hypr/bindings.lua: '{norm}' -> '{desc}'."
            }

    return {
        "conflict": False,
        "message": f"Keybinding '{norm}' is available."
    }

def find_free_suggestions(exclude_chord=None):
    candidates = [
        "F12",
        "CTRL + SPACE",
        "CTRL + GRAVE",
        "SUPER + GRAVE",
        "ALT + SPACE",
        "CTRL + ALT + T",
        "SUPER + F12",
        "ALT + F12"
    ]
    norm_exclude = normalize_key_chord(exclude_chord)[0] if exclude_chord else ""
    free_suggestions = []
    
    bind_keys = set()
    for b in get_hyprctl_binds():
        bk = str(b.get("key", "")).upper()
        bm = int(b.get("modmask", 0))
        bind_keys.add((bm, bk))
    # hyprctl misses bindings.lua chords that are not currently dispatched;
    # checking those too keeps a suggestion from offering a chord that
    # check_key_conflict would then reject.
    for mods, key, _norm, _desc in lua_bind_pairs():
        bind_keys.add((mods, key))
        
    for cand in candidates:
        norm, mods, key = normalize_key_chord(cand)
        if not norm or norm == norm_exclude:
            continue
        if (mods, key) not in bind_keys:
            free_suggestions.append(norm)
            if len(free_suggestions) >= 3:
                break
    return free_suggestions

def extract_gesture_action_description(block):
    m_exec = re.search(r'(?:exec_cmd|exec)\s*\(\s*[\"\']([^\"\']+)[\"\']', block)
    if m_exec:
        cmd = m_exec.group(1).strip()
        return re.sub(r'^omarchy-shell\s+(?:shell\s+)?', '', cmd)
    m_global = re.search(r'global\s*\(\s*[\"\']([^\"\']+)[\"\']', block)
    if m_global:
        return m_global.group(1).strip()
    m_act = re.search(r'action\s*=\s*[\"\']([^\"\']+)[\"\']', block)
    if m_act:
        return m_act.group(1).strip()
    return ""

def _is_active_config_name(name):
    """Return True if filename is an active .lua/.conf config (not backup/temp)."""
    if not (name.endswith(".lua") or name.endswith(".conf")):
        return False
    return (
        not any(name.endswith(ext) for ext in [".bak", ".tmp", ".old", "~"])
        and "bak" not in name
        and ".tmp." not in name
    )


_LUA_COMMENT_RE = re.compile(
    r'("(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\')|--\[(=*)\[.*?\]\2\]|--[^\n]*',
    re.DOTALL,
)


def _strip_lua_comments(text):
    """Strip Lua comments while preserving quoted string literals."""
    return _LUA_COMMENT_RE.sub(lambda m: m.group(1) if m.group(1) is not None else " ", text)


def _strip_conf_comments(text):
    """Strip unescaped Hyprland # comments line-by-line."""
    out = []
    for line in text.splitlines():
        cleaned = re.sub(r'(?<!#)#.*$', "", line)
        out.append(cleaned)
    return "\n".join(out)


def _resolve_hypr_include(raw_target, base_dir, hypr_root):
    """Resolve an include/source path or glob under Hyprland's config tree."""
    target = (raw_target or "").strip().strip('"').strip("'")
    if not target:
        return []
    home_str = str(HOME)
    target = target.replace("${HOME}", home_str).replace("$HOME", home_str)
    if target == "~":
        target = home_str
    elif target.startswith("~/"):
        target = home_str + target[1:]

    candidate = Path(target)
    if any(ch in target for ch in ("*", "?", "[")):
        patterns = [candidate] if candidate.is_absolute() else [base_dir / candidate, hypr_root / candidate]
        matched = []
        for pat in patterns:
            for m in sorted(glob.glob(str(pat))):
                matched.append(Path(m))
            if matched:
                break
        return matched

    if candidate.is_absolute():
        return [candidate]
    rel_base = base_dir / candidate
    if rel_base.exists():
        return [rel_base]
    return [hypr_root / candidate]


def _extract_hypr_includes(cfg_path, hypr_root):
    """Extract user config files included by cfg_path within hypr_root."""
    try:
        raw = cfg_path.read_text(encoding="utf-8")
    except Exception:
        return []
    candidates = []
    if cfg_path.suffix == ".lua":
        code = _strip_lua_comments(raw)
        for m in re.finditer(
            r'\b(?:require|require_optional\.module)\s*(?:\(\s*)?["\']([^"\']+)["\']',
            code,
        ):
            mod = m.group(1).strip()
            if mod == "hypr" or mod.startswith("hypr."):
                parts = mod.split(".")[1:]
                if parts:
                    candidates.append(hypr_root.joinpath(*parts).with_suffix(".lua"))
                    candidates.append(hypr_root.joinpath(*parts, "init.lua"))
        for m in re.finditer(r'\b(?:dofile|loadfile|hl\.source)\s*\(\s*["\']([^"\']+)["\']\s*\)', code):
            candidates.extend(_resolve_hypr_include(m.group(1), cfg_path.parent, hypr_root))
    elif cfg_path.suffix == ".conf":
        code = _strip_conf_comments(raw)
        for line in code.splitlines():
            m = re.match(r'^\s*source\s*=\s*(.+)$', line, flags=re.IGNORECASE)
            if m:
                candidates.extend(_resolve_hypr_include(m.group(1), cfg_path.parent, hypr_root))

    valid = []
    for p in candidates:
        try:
            rp = p.resolve()
            if rp.is_file() and _is_active_config_name(rp.name) and rp.is_relative_to(hypr_root):
                valid.append(p)
        except OSError:
            continue
    return valid


def _iter_hypr_config_files():
    """Return active Hyprland config files in deterministic priority order.

    When a Hyprland entrypoint (hyprland.lua or hyprland.conf) exists in
    HYPR_DIR, trace only the user config files loaded from it (never
    unloaded or unrelated configs). Fall back to scanning HYPR_DIR only when
    no entrypoint file exists (e.g. minimal standalone test fixtures).
    """
    if not HYPR_DIR.exists():
        return []
    hypr_root = HYPR_DIR.resolve()
    entry = next(
        (HYPR_DIR / name for name in ("hyprland.lua", "hyprland.conf") if (HYPR_DIR / name).is_file()),
        None,
    )
    if entry is not None:
        files = []
        queue = [entry]
        seen_resolved = set()
        while queue:
            cur = queue.pop(0)
            try:
                cur_res = cur.resolve()
            except OSError:
                continue
            if cur_res in seen_resolved or not cur_res.is_file():
                continue
            if not _is_active_config_name(cur_res.name) or not cur_res.is_relative_to(hypr_root):
                continue
            seen_resolved.add(cur_res)
            files.append(cur)
            queue.extend(_extract_hypr_includes(cur, hypr_root))
    else:
        files = [
            p for p in HYPR_DIR.iterdir()
            if p.is_file() and _is_active_config_name(p.name)
        ]

    files.sort(key=lambda x: (
        HYPR_CONFIG_PRIORITY.index(x.name) if x.name in HYPR_CONFIG_PRIORITY else 99,
        x.name,
        str(x),
    ))
    return files


def check_gesture_conflict(fingers=3):
    """Inspect all active loaded Hyprland config files for gesture conflicts.

    Reports every conflicting file/setting and lists all files that would be
    rewritten on approval instead of stopping after the first match.
    """
    files_to_check = _iter_hypr_config_files()
    conflicts = []
    rewrite_files = []
    rewrite_targets = []
    seen_rewrite = set()
    summary_parts = []

    for f in files_to_check:
        try:
            res = str(f.resolve())
            raw_content, file_ident = read_stable(Path(res))
            content = OWN_BLOCK.sub("", raw_content)
            restored_preview = _restore_disabled_gestures_in_text(raw_content, keep_active_fingers=fingers)
            rewritten = _rewrite_gestures_in_text(restored_preview, fingers)
            will_rewrite = (rewritten != restored_preview)
            file_has_gesture_conflict = False

            # Check 3-finger drag if fingers == 3
            if fingers == 3:
                for line in content.splitlines():
                    sline = line.strip()
                    if sline.startswith("--") or sline.startswith("#"):
                        continue
                    if re.search(r'drag_3fg\s*=\s*([123]|true)', sline):
                        msg = f"Three-finger drag is enabled in {f.name}, which prevents 3-finger swipe gestures."
                        conflicts.append({
                            "file": f.name,
                            "path": str(f),
                            "kind": "drag_3fg",
                            "will_rewrite": False,
                            "message": msg,
                        })
                        summary_parts.append(msg)
                        break

            # Strip comments for block parsing
            uncommented_lines = []
            for line in content.splitlines():
                stripped = line.strip()
                if stripped.startswith("--") or stripped.startswith("#"):
                    continue
                code_part = re.sub(r'--.*$', '', line)
                code_part = re.sub(r'#.*$', '', code_part)
                uncommented_lines.append(code_part)
            clean_content = "\n".join(uncommented_lines)

            # Search for hl.gesture({ ... }) blocks
            blocks = re.findall(r'hl\.gesture\s*\(\s*\{([^}]+)\}\s*\)', clean_content, flags=re.DOTALL)
            for block in blocks:
                m_f = re.search(r'fingers\s*=\s*(\d+)', block)
                if not m_f:
                    continue
                block_fingers = int(m_f.group(1))
                if block_fingers != fingers:
                    continue

                m_dir = re.search(r'direction\s*=\s*[\"\']([^\"\']+)[\"\']', block)
                if not m_dir:
                    continue
                direction = m_dir.group(1).lower()

                # Check if direction conflicts with vertical swipe (up, down, or vertical)
                if direction in ["up", "down", "vertical"]:
                    action_desc = extract_gesture_action_description(block)
                    assigned_str = f" (assigned to '{action_desc}')" if action_desc else ""
                    msg = f"{fingers}-finger swipe {direction} is already configured in {f.name}{assigned_str}."
                    conflicts.append({
                        "file": f.name,
                        "path": str(f),
                        "kind": "gesture",
                        "direction": direction,
                        "action": action_desc,
                        "will_rewrite": True,
                        "message": msg,
                    })
                    summary_parts.append(msg)
                    file_has_gesture_conflict = True

            if (file_has_gesture_conflict or will_rewrite) and will_rewrite:
                if res not in seen_rewrite:
                    seen_rewrite.add(res)
                    rewrite_files.append(str(f))
                    rewrite_targets.append({
                        "path": str(f),
                        "resolved": res,
                        "identity": _identity_to_json(file_ident),
                        "content_sha256": _sha256_text(raw_content),
                        "planned_sha256": _sha256_text(rewritten),
                    })
        except Exception as e:
            warn(f"could not scan {f} for gesture conflicts", e)

    if conflicts:
        full_msg = " ".join(summary_parts)
        if rewrite_files:
            names = ", ".join(Path(p).name for p in rewrite_files)
            full_msg += f" Replacing will comment out conflicting gestures in: {names}."
        return {
            "conflict": True,
            "message": full_msg,
            "conflicts": conflicts,
            "rewrite_files": rewrite_files,
            "rewrite_targets": rewrite_targets,
        }

    return {
        "conflict": False,
        "message": f"{fingers}-finger swipe down (show) and swipe up (hide) gestures are available.",
        "conflicts": [],
        "rewrite_files": [],
        "rewrite_targets": [],
    }

def get_current_omaguake_status():
    applied_key = ""
    applied_gestures = False
    applied_fingers = 3
    
    if BINDINGS_LUA.exists():
        try:
            m_block = OWN_BLOCK_INNER.search(BINDINGS_LUA.read_text(encoding="utf-8"))
            if m_block:
                block_txt = m_block.group(1)
                m_bind = HL_BIND_RE.search(block_txt)
                if m_bind:
                    applied_key = normalize_key_chord(m_bind.group(1))[0] or ""
                m_gest = re.search(r'hl\.gesture\(\s*\{\s*fingers\s*=\s*(\d+)', block_txt)
                if m_gest:
                    applied_gestures = True
                    applied_fingers = int(m_gest.group(1))
        except Exception as e:
            warn(f"could not read own-binding block from {BINDINGS_LUA}", e)
            
    suggested_chord = "CTRL + SPACE"
    suggested_norm, s_mods, s_key = normalize_key_chord(suggested_chord)
    s_conflict = False
    s_conflict_msg = ""
    if applied_key != suggested_norm:  # it's currently ours
        for b in non_own_binds(get_hyprctl_binds()):
            b_key = str(b.get("key", "")).upper()
            b_modmask = int(b.get("modmask", 0))
            if b_key == s_key and b_modmask == s_mods:
                s_conflict = True
                s_conflict_msg = f"'{suggested_norm}' is in use by '{bind_desc(b)}'."
                break

    # Check the finger count actually in use (or the 3-finger default we suggest),
    # so the overlay banner stays correct when 4-finger gestures are applied.
    gest_res = check_gesture_conflict(applied_fingers)

    return {
        "applied_key": applied_key,
        "applied_gestures": applied_gestures,
        "applied_gesture_fingers": applied_fingers,
        "suggested_key": suggested_chord,
        "suggested_key_conflict": s_conflict,
        "suggested_key_conflict_message": s_conflict_msg,
        "suggested_gesture_conflict": gest_res["conflict"],
        "suggested_gesture_conflict_message": gest_res["message"] if gest_res["conflict"] else "",
        "suggested_gesture_rewrite_files": gest_res.get("rewrite_files", []) if gest_res["conflict"] else [],
        "suggested_gesture_rewrite_targets": gest_res.get("rewrite_targets", []) if gest_res["conflict"] else [],
        "key_suggestions": find_free_suggestions(suggested_chord if s_conflict else ""),
        "pending_restore": _has_pending_restore(),
    }

class ConcurrentEditError(RuntimeError):
    """Raised when a rewrite is about to overwrite a change that landed after
    the file was read; the rewrite is skipped, not applied."""

_NO_EXPECTED = object()


def _identity_to_json(ident):
    if ident is None:
        return None
    ino, mtime_ns, size, mode, uid, gid, acl = ident
    return [
        ino,
        mtime_ns,
        size,
        mode,
        uid,
        gid,
        base64.b64encode(acl).decode("ascii") if acl is not None else None,
    ]


_SHA256_HEX_RE = re.compile(r"^[0-9a-f]{64}$")


def _identity_from_json(data):
    if data is None:
        return None
    if not isinstance(data, list) or len(data) != 7:
        raise ValueError("recovery journal identity must be a 7-element list")
    nums = data[:6]
    if any(not isinstance(v, int) or isinstance(v, bool) or v < 0 for v in nums):
        raise ValueError("recovery journal identity numeric fields must be non-negative integers")
    acl_b64 = data[6]
    if acl_b64 is not None:
        if not isinstance(acl_b64, str):
            raise ValueError("recovery journal ACL field must be a base64 string or null")
        acl = base64.b64decode(acl_b64, validate=True)
    else:
        acl = None
    return (nums[0], nums[1], nums[2], nums[3], nums[4], nums[5], acl)


def _identity(st, path):
    """Cheap change-detector identity for a config file. Carries the access
    metadata (mode, uid, gid) plus the full access ACL bytes: a revoked
    named ACL entry that leaves the mask alone changes no st_mode bit, so
    comparing the ACL itself is what detects that restriction - anything
    less lets the swap restore access that was taken away while we staged."""
    try:
        acl = os.getxattr(path, "system.posix_acl_access")
    except OSError as e:
        # Same classification as _copy_access: ENODATA/ENOTSUP faithfully
        # mean "no ACL"; any other error must not be guessed through.
        if e.errno in (errno.ENODATA, errno.ENOTSUP):
            acl = None
        else:
            raise RuntimeError(
                f"cannot read the POSIX ACL of {path} ({e}); refusing to "
                "swallow an access change we could not see") from e
    return (st.st_ino, st.st_mtime_ns, st.st_size,
            st.st_mode, st.st_uid, st.st_gid, acl)

def _copy_access(src, dst, st=None):
    """Give `dst` the same POSIX access ACL as `src`, or the classic mode bits
    when src genuinely has no ACL. A chmod of st_mode onto an ACL'd file would
    drop its named user/group entries and, because the group bits of st_mode
    record the ACL mask (not a real group permission), hand that mask's access
    to the owning group - so an ACL is carried over in full instead.

    The ACL's owning-group entry and mask apply to `dst`'s OWNING group, so
    `dst` must already be owned like `src` before this runs (callers chown).
    Raises RuntimeError when the ACL cannot be read or applied - including any
    getxattr error that is not simply "there is no ACL" - because falling back
    to the mode bits could then silently carry an ACL mask we failed to read."""
    if st is None:
        st = os.stat(src)
    try:
        acl = os.getxattr(src, "system.posix_acl_access")
    except OSError as e:
        # ENODATA: no ACL. ENOTSUP: filesystem has no ACL/xattr support, so
        # src cannot carry one either. Both make a plain chmod faithful. Any
        # other error is a real failure: guessing from st_mode risks applying
        # a mask we did not read, so refuse instead of falling back.
        if e.errno in (errno.ENODATA, errno.ENOTSUP):
            # A freshly staged file inherits the PARENT DIRECTORY's default
            # ACL, so dst may carry named entries the source never granted.
            # The 0600 creation mode masks them off, but the chmod below
            # raises that mask and activates them. Strip the inherited
            # access ACL first, so dst's access is exactly the source's
            # mode bits and nothing else.
            try:
                os.removexattr(dst, "system.posix_acl_access")
            except OSError as e2:
                if e2.errno not in (errno.ENODATA, errno.ENOTSUP):
                    raise RuntimeError(
                        f"cannot clear the ACL {dst} inherited ({e2}); "
                        "refusing to leave it wider than the source") from e2
            os.chmod(dst, stat.S_IMODE(st.st_mode))
            return st
        raise RuntimeError(
            f"cannot read the POSIX ACL of {src} ({e}); refusing to guess its "
            "access from the mode bits") from e
    try:
        os.setxattr(dst, "system.posix_acl_access", acl)
    except OSError as e:
        raise RuntimeError(
            f"cannot preserve the POSIX ACL of {src} on {dst} ({e})") from e
    return st

_EXPECTED_SHA256_BY_IDENT = {}


def _record_ident_sha256(ident, sha256_hex):
    if ident is None or not sha256_hex:
        return
    if len(_EXPECTED_SHA256_BY_IDENT) >= 256:
        _EXPECTED_SHA256_BY_IDENT.pop(next(iter(_EXPECTED_SHA256_BY_IDENT)))
    _EXPECTED_SHA256_BY_IDENT[ident] = sha256_hex


_LIBC = None
_RENAME_NOREPLACE = 1
_RENAME_EXCHANGE = 2


def _get_libc():
    global _LIBC
    if _LIBC is None:
        lib = ctypes.CDLL("libc.so.6", use_errno=True)
        lib.renameat2.argtypes = [
            ctypes.c_int,
            ctypes.c_char_p,
            ctypes.c_int,
            ctypes.c_char_p,
            ctypes.c_uint,
        ]
        lib.renameat2.restype = ctypes.c_int
        _LIBC = lib
    return _LIBC


def _renameat2(old_dirfd, old_name, new_dirfd, new_name, flags):
    """Invoke Linux renameat2(2) using directory FDs and basename bytes."""
    rc = _get_libc().renameat2(
        old_dirfd,
        os.fsencode(old_name),
        new_dirfd,
        os.fsencode(new_name),
        flags,
    )
    if rc != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err), str(old_name), None, str(new_name))


MAX_CONFIG_BYTES = 16 * 1024 * 1024


def read_stable(path):
    """Read a regular config file from a single non-blocking open file
    descriptor with a strict size cap and capture its identity + content hash
    so a later atomic_write can prove the exact revision displaced at swap
    time matches what was read.
    Returns (content, expected); expected is None when the file does not exist.
    Raises ConcurrentEditError if the file mutates while being read."""
    try:
        fd = os.open(str(path), os.O_RDONLY | os.O_NONBLOCK)
    except FileNotFoundError:
        return "", None
    try:
        st1 = os.fstat(fd)
        if not stat.S_ISREG(st1.st_mode):
            raise RuntimeError(f"refusing to read non-regular file {path}")
        if st1.st_size > MAX_CONFIG_BYTES:
            raise RuntimeError(f"refusing to read oversized file {path} ({st1.st_size} bytes)")
        chunks = []
        total = 0
        while True:
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            total += len(chunk)
            if total > MAX_CONFIG_BYTES:
                raise RuntimeError(f"refusing to read oversized file {path} (>{MAX_CONFIG_BYTES} bytes)")
            chunks.append(chunk)
        raw = b"".join(chunks)
        st2 = os.fstat(fd)
        if (st1.st_ino, st1.st_mtime_ns, st1.st_size, st1.st_mode, st1.st_uid, st1.st_gid) != (
            st2.st_ino, st2.st_mtime_ns, st2.st_size, st2.st_mode, st2.st_uid, st2.st_gid
        ):
            raise ConcurrentEditError(f"{path} changed while it was being read")
        ident = _identity(st2, fd)
        _record_ident_sha256(ident, hashlib.sha256(raw).hexdigest())
        return raw.decode("utf-8"), ident
    finally:
        os.close(fd)


def _fsync_dir(dir_path):
    """Flush directory metadata (creations, renames, unlinks) to disk."""
    fd = os.open(str(dir_path), os.O_RDONLY)
    try:
        os.fsync(fd)
    except OSError as e:
        if e.errno != errno.EINVAL:
            raise
    finally:
        os.close(fd)


def _fsync_file_at(name, dir_fd):
    """Flush a staged regular file's data and inode metadata via dir_fd."""
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _lstat_key(st):
    return (st.st_ino, st.st_mtime_ns, st.st_size, st.st_mode, st.st_uid, st.st_gid)


def _is_regular_identity_at(name, dir_fd, expected_identity):
    """Return True iff `name` in `dir_fd` is a regular file matching
    `expected_identity` without following symlinks or blocking on FIFOs."""
    try:
        lst = os.lstat(name, dir_fd=dir_fd)
    except OSError:
        return False
    if not stat.S_ISREG(lst.st_mode) or _lstat_key(lst) != expected_identity[:6]:
        return False
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    except OSError:
        return False
    try:
        st = os.fstat(fd)
        return stat.S_ISREG(st.st_mode) and _identity(st, fd) == expected_identity
    except OSError:
        return False
    finally:
        os.close(fd)


DISPLACED_PRUNE_AGE_SECONDS = 300


def _preserve_displaced_file(dir_fd, src_base, target, src_dir_fd=None, src_dir_path=None):
    """Move a displaced concurrent edit at `(src_dir_fd, src_base)` to a
    durable, non-active `.concurrent.bak` filename beside `target` via
    RENAME_NOREPLACE and fsync the directory. Always returns the preserved
    recovery path."""
    if src_dir_fd is None:
        src_dir_fd = dir_fd
    if src_dir_path is None:
        src_dir_path = target.parent
    stamp = time.strftime("%Y%m%dT%H%M%S", time.gmtime())
    for n in range(1000):
        suffix = "" if n == 0 else f".{n}"
        rec_base = f"{target.name}.{stamp}{suffix}.concurrent.bak"
        try:
            _renameat2(src_dir_fd, src_base, dir_fd, rec_base, _RENAME_NOREPLACE)
            os.fsync(dir_fd)
            if src_dir_fd != dir_fd:
                os.fsync(src_dir_fd)
            return str(target.parent / rec_base)
        except OSError as e:
            if e.errno == errno.EEXIST:
                continue
            break
    try:
        os.fsync(dir_fd)
        if src_dir_fd != dir_fd:
            os.fsync(src_dir_fd)
    except OSError:
        pass
    return str(src_dir_path / src_base)


def _open_displaced_dir(target_parent, dir_fd):
    """Open (creating 0700 if needed) a private, symlink-safe directory on the
    same filesystem as `dir_fd` to hold displaced old inodes without unlinking
    them while an in-flight open could still resume on them.
    Prefers STATE_DIR/displaced when on the same device; falls back to
    `target_parent/.omaguake-displaced` on cross-device setups."""
    target_dev = os.fstat(dir_fd).st_dev
    chosen = None
    state_parent = Path(RESTORE_STATE_FILE).parent
    probe = state_parent
    while not probe.exists() and probe != probe.parent:
        probe = probe.parent
    try:
        if probe.exists() and not state_parent.is_symlink() and os.stat(probe).st_dev == target_dev:
            chosen = state_parent / "displaced"
    except OSError:
        chosen = None
    if chosen is None:
        chosen = target_parent / ".omaguake-displaced"

    if chosen.parent.is_symlink():
        raise RuntimeError(f"refusing to create displaced dir inside symlink {chosen.parent}")
    chosen.mkdir(parents=True, exist_ok=True, mode=0o700)
    if chosen == state_parent / "displaced":
        try:
            if os.stat(state_parent).st_uid == os.getuid():
                os.chmod(state_parent, 0o700)
        except OSError:
            pass
    if chosen.is_symlink():
        raise RuntimeError(f"refusing to use symlink displaced dir {chosen}")
    disp_dir_fd = os.open(str(chosen), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        st = os.fstat(disp_dir_fd)
        if st.st_dev != target_dev:
            os.close(disp_dir_fd)
            fallback = target_parent / ".omaguake-displaced"
            fallback.mkdir(parents=True, exist_ok=True, mode=0o700)
            if fallback.is_symlink():
                raise RuntimeError(f"refusing to use symlink displaced dir {fallback}")
            disp_dir_fd = os.open(str(fallback), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            chosen = fallback
            st = os.fstat(disp_dir_fd)
        if st.st_uid == os.getuid():
            try:
                os.fchmod(disp_dir_fd, 0o700)
            except OSError:
                pass
        return disp_dir_fd, chosen
    except BaseException:
        try:
            os.close(disp_dir_fd)
        except OSError:
            pass
        raise


def _quarantine_displaced_inode(src_dir_fd, tmp_base, disp_dir_fd, target_base, expected_sha256):
    """Atomically move `(src_dir_fd, tmp_base)` into `disp_dir_fd` via
    RENAME_NOREPLACE so its link count stays 1 (never unlinked while an
    in-flight open could still resume on it), embedding the quarantine epoch
    timestamp and expected SHA-256 in the filename, and fsync both dirs."""
    sha_tag = expected_sha256 if (expected_sha256 and _SHA256_HEX_RE.match(expected_sha256)) else "none"
    prefix = target_base[:80]
    for n in range(1000):
        suffix = "" if n == 0 else f".{n}"
        quarantine_sec = int(time.time())
        disp_name = f"{prefix}.{time.time_ns()}.{os.getpid()}{suffix}.{quarantine_sec}.{sha_tag}.displaced"
        try:
            _renameat2(src_dir_fd, tmp_base, disp_dir_fd, disp_name, _RENAME_NOREPLACE)
            os.fsync(disp_dir_fd)
            os.fsync(src_dir_fd)
            return disp_name
        except OSError as e:
            if e.errno == errno.EEXIST:
                continue
            raise
    raise RuntimeError(f"could not allocate unique displaced entry for {target_base}")


def _prune_displaced_dir(
    disp_dir_fd,
    disp_dir_path,
    max_age_seconds=DISPLACED_PRUNE_AGE_SECONDS,
    skip_name=None,
):
    """Best-effort cleanup of aged, unmodified, non-open-for-write entries in
    `disp_dir_path`. Measures the grace period from the quarantine timestamp
    embedded in the filename (never from an old config's pre-existing mtime),
    and also refuses to prune any file whose mtime is recent, whose content
    changed after displacement (digest mismatch), or that is open for writing."""
    cutoff = time.time() - max_age_seconds
    try:
        names = os.listdir(disp_dir_fd)
    except OSError:
        return
    unlinked_any = False
    for name in names:
        if not name.endswith(".displaced") or (skip_name is not None and name == skip_name):
            continue
        parts = name.rsplit(".", 3)
        if len(parts) != 4 or not parts[1].isdigit() or not _SHA256_HEX_RE.match(parts[2]):
            continue
        quarantine_sec = int(parts[1])
        expected_sha = parts[2]
        if quarantine_sec > cutoff:
            continue
        try:
            lst = os.lstat(name, dir_fd=disp_dir_fd)
        except OSError:
            continue
        if not stat.S_ISREG(lst.st_mode) or lst.st_mtime > cutoff or lst.st_size > MAX_CONFIG_BYTES:
            continue
        try:
            fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=disp_dir_fd)
        except OSError:
            continue
        old_sigio = None
        lease_held = False
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_mtime > cutoff:
                continue
            try:
                old_sigio = signal.signal(signal.SIGIO, signal.SIG_IGN)
            except ValueError:
                old_sigio = None
            fcntl.fcntl(fd, fcntl.F_SETLEASE, fcntl.F_RDLCK)
            lease_held = True
            if (
                _verify_fd_sha256_bounded(fd, st.st_size, expected_sha)
                and fcntl.fcntl(fd, fcntl.F_GETLEASE) == fcntl.F_RDLCK
            ):
                os.unlink(name, dir_fd=disp_dir_fd)
                unlinked_any = True
        except OSError:
            continue
        finally:
            if lease_held:
                try:
                    fcntl.fcntl(fd, fcntl.F_SETLEASE, fcntl.F_UNLCK)
                except OSError:
                    pass
            os.close(fd)
            if old_sigio is not None:
                try:
                    signal.signal(signal.SIGIO, old_sigio)
                except ValueError:
                    pass
    if unlinked_any:
        try:
            os.fsync(disp_dir_fd)
        except OSError:
            pass


def _rollback_displaced_entry(
    src_dir_fd, src_base, src_dir_path, dir_fd, target_base, target, staged_identity
):
    """Roll back a displaced file at `(src_dir_fd, src_base)` onto
    `(dir_fd, target_base)` while preserving any concurrent editor saves.
    Returns None on clean rollback, or the preserved recovery filename string
    when a concurrent save prevented a clean swap-back."""
    try:
        disp_lstat_key = _lstat_key(os.lstat(src_base, dir_fd=src_dir_fd))
    except OSError:
        disp_lstat_key = None

    if _is_regular_identity_at(target_base, dir_fd, staged_identity):
        _renameat2(src_dir_fd, src_base, dir_fd, target_base, _RENAME_EXCHANGE)
        if _is_regular_identity_at(src_base, src_dir_fd, staged_identity):
            os.unlink(src_base, dir_fd=src_dir_fd)
            os.fsync(dir_fd)
            if src_dir_fd != dir_fd:
                os.fsync(src_dir_fd)
            return None
        try:
            cur_live_key = _lstat_key(os.lstat(target_base, dir_fd=dir_fd))
        except OSError:
            cur_live_key = None
        if disp_lstat_key is not None and cur_live_key == disp_lstat_key:
            _renameat2(src_dir_fd, src_base, dir_fd, target_base, _RENAME_EXCHANGE)
        return _preserve_displaced_file(
            dir_fd, src_base, target, src_dir_fd=src_dir_fd, src_dir_path=src_dir_path
        )

    return _preserve_displaced_file(
        dir_fd, src_base, target, src_dir_fd=src_dir_fd, src_dir_path=src_dir_path
    )


def _verify_fd_sha256_bounded(fd, expected_size, expected_sha256):
    """Stream SHA-256 of open regular fd capped strictly at expected_size + 1."""
    if expected_sha256 is None:
        return True
    hasher = hashlib.sha256()
    remaining = expected_size
    while remaining > 0:
        chunk = os.read(fd, min(65536, remaining))
        if not chunk:
            return False
        hasher.update(chunk)
        remaining -= len(chunk)
    if os.read(fd, 1):
        return False
    return hasher.hexdigest() == expected_sha256


@contextlib.contextmanager
def _acquire_read_lease(name, dir_fd, expected, expected_sha256, target_label):
    """Open `name` in `dir_fd`, verify its exact identity + bounded SHA-256,
    and hold a Linux F_RDLCK lease proving no other process has the inode open
    for writing. Any concurrent O_WRONLY/O_RDWR open either fails F_SETLEASE
    immediately with EAGAIN or flips F_GETLEASE away from F_RDLCK while
    pausing the writer until rollback completes and the lease is released."""
    try:
        lst = os.lstat(name, dir_fd=dir_fd)
    except FileNotFoundError:
        raise ConcurrentEditError(f"refusing to modify {target_label}: it was removed after it was read")
    if not stat.S_ISREG(lst.st_mode) or _lstat_key(lst) != expected[:6]:
        raise ConcurrentEditError(f"refusing to modify {target_label}: it changed after it was read")

    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    except OSError as e:
        raise ConcurrentEditError(f"refusing to modify {target_label}: {e}") from e

    old_sigio = None
    lease_held = False
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or _identity(st, fd) != expected:
            raise ConcurrentEditError(f"refusing to modify {target_label}: it changed after it was read")
        try:
            old_sigio = signal.signal(signal.SIGIO, signal.SIG_IGN)
        except ValueError:
            old_sigio = None
        try:
            fcntl.fcntl(fd, fcntl.F_SETLEASE, fcntl.F_RDLCK)
            lease_held = True
        except OSError as e:
            if e.errno == errno.EAGAIN:
                raise ConcurrentEditError(
                    f"refusing to modify {target_label}: file is currently open for writing by another process"
                ) from e
            raise ConcurrentEditError(
                f"refusing to modify {target_label}: cannot verify exclusive no-writer lease ({e})"
            ) from e

        if not _verify_fd_sha256_bounded(fd, expected[2], expected_sha256):
            raise ConcurrentEditError(f"refusing to modify {target_label}: content changed after it was read")
        if fcntl.fcntl(fd, fcntl.F_GETLEASE) != fcntl.F_RDLCK:
            raise ConcurrentEditError(
                f"refusing to modify {target_label}: another process opened the file for writing"
            )
        yield fd, st
    finally:
        if lease_held:
            try:
                fcntl.fcntl(fd, fcntl.F_SETLEASE, fcntl.F_UNLCK)
            except OSError:
                pass
        os.close(fd)
        if old_sigio is not None:
            try:
                signal.signal(signal.SIGIO, old_sigio)
            except ValueError:
                pass


def _verify_displaced_fd(name, dir_fd, expected, expected_sha256, lease_fd=None, expected_ino=None):
    """Return True iff `name` in `dir_fd` is a regular file matching `expected`
    (inode, mtime_ns, size, mode, uid, gid, POSIX ACL), `expected_sha256`,
    and (when provided) `expected_ino` with an unbroken F_RDLCK lease on `lease_fd`.

    Checks lstat type and metadata before opening, opens with O_NOFOLLOW |
    O_NONBLOCK so a FIFO/device/symlink can never block or be followed, and
    streams the digest in fixed chunks capped strictly at expected_size."""
    try:
        lst = os.lstat(name, dir_fd=dir_fd)
    except OSError:
        return False
    if not stat.S_ISREG(lst.st_mode):
        return False
    if expected_ino is not None and lst.st_ino != expected_ino:
        return False
    if _lstat_key(lst) != expected[:6]:
        return False
    if lease_fd is not None:
        try:
            if fcntl.fcntl(lease_fd, fcntl.F_GETLEASE) != fcntl.F_RDLCK:
                return False
        except OSError:
            return False

    try:
        disp_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    except OSError:
        return False
    try:
        disp_st = os.fstat(disp_fd)
        if not stat.S_ISREG(disp_st.st_mode):
            return False
        if expected_ino is not None and disp_st.st_ino != expected_ino:
            return False
        if _identity(disp_st, disp_fd) != expected:
            return False
        if not _verify_fd_sha256_bounded(disp_fd, expected[2], expected_sha256):
            return False
        if lease_fd is not None:
            if fcntl.fcntl(lease_fd, fcntl.F_GETLEASE) != fcntl.F_RDLCK:
                return False
        return True
    except OSError:
        return False
    finally:
        os.close(disp_fd)


def _atomic_unlink_if_matches(target, expected):
    """Atomically isolate `target` via RENAME_NOREPLACE while holding an
    F_RDLCK lease proving no other process has the inode open for writing,
    verify it matches `expected` + SHA-256, and quarantine it into the private
    displaced directory (preserving link count >= 1 rather than unlinking
    immediately). Re-checks F_GETLEASE after quarantine and BEFORE releasing
    the lease so any in-flight open that requested a lease break during the
    move triggers rollback back onto the live path."""
    target = Path(target).resolve()
    dir_fd = os.open(str(target.parent), os.O_RDONLY | os.O_DIRECTORY)
    disp_dir_fd = None
    try:
        target_base = target.name
        try:
            os.lstat(target_base, dir_fd=dir_fd)
        except FileNotFoundError:
            return
        expected_sha256 = _EXPECTED_SHA256_BY_IDENT.get(expected)
        disp_dir_fd, disp_dir_path = _open_displaced_dir(target.parent, dir_fd)
        quarantined_ok = False
        quarantined_name = None
        with _acquire_read_lease(target_base, dir_fd, expected, expected_sha256, target) as (orig_fd, orig_st):
            tmp_base = f".{target_base}.unlink.{os.getpid()}.{time.time_ns()}"
            try:
                _renameat2(dir_fd, target_base, dir_fd, tmp_base, _RENAME_NOREPLACE)
            except OSError as e:
                if e.errno == errno.ENOENT:
                    return
                raise
            if _verify_displaced_fd(
                tmp_base,
                dir_fd,
                expected,
                expected_sha256,
                lease_fd=orig_fd,
                expected_ino=orig_st.st_ino,
            ):
                disp_name = _quarantine_displaced_inode(
                    dir_fd, tmp_base, disp_dir_fd, target_base, expected_sha256
                )
                # Post-quarantine lease check while F_RDLCK is STILL held and
                # orig_inode still has link count 1 at (disp_dir_fd, disp_name).
                if fcntl.fcntl(orig_fd, fcntl.F_GETLEASE) == fcntl.F_RDLCK:
                    quarantined_ok = True
                    quarantined_name = disp_name
                else:
                    # In-flight open requested a lease break during quarantine:
                    # restore orig_inode to target_base BEFORE releasing F_UNLCK.
                    try:
                        _renameat2(disp_dir_fd, disp_name, dir_fd, target_base, _RENAME_NOREPLACE)
                        os.fsync(dir_fd)
                        os.fsync(disp_dir_fd)
                    except OSError:
                        recovery_path = _preserve_displaced_file(
                            dir_fd, disp_name, target, src_dir_fd=disp_dir_fd, src_dir_path=disp_dir_path
                        )
                        raise ConcurrentEditError(
                            f"refusing to unlink {target}: another process opened it for writing; "
                            f"displaced revision preserved at {recovery_path}"
                        )
                    raise ConcurrentEditError(
                        f"refusing to unlink {target}: another process opened it for writing before restore"
                    )
            else:
                # Mismatch or writer opened the file: restore BEFORE releasing lease.
                try:
                    _renameat2(dir_fd, tmp_base, dir_fd, target_base, _RENAME_NOREPLACE)
                    os.fsync(dir_fd)
                except OSError:
                    recovery_path = _preserve_displaced_file(dir_fd, tmp_base, target)
                    raise ConcurrentEditError(
                        f"refusing to unlink {target}: it changed concurrently before restore; "
                        f"displaced revision preserved at {recovery_path}"
                    )
                raise ConcurrentEditError(
                    f"refusing to unlink {target}: it changed concurrently before restore"
                )
        if quarantined_ok:
            _prune_displaced_dir(disp_dir_fd, disp_dir_path, skip_name=quarantined_name)
    finally:
        if disp_dir_fd is not None:
            os.close(disp_dir_fd)
        os.close(dir_fd)


def atomic_write(path, content, expected=_NO_EXPECTED, on_staged=None):
    """Replace `path` atomically while protecting against concurrent edits.

    A symlinked path (dotfile tracked in a repo) is resolved first so the
    symlink stays intact. The staged file is created 0600 via mkstemp,
    fsynced, matched to the target's ownership and POSIX access ACL, and its
    identity is captured and passed to `on_staged` BEFORE publishing.

    Publishing closes the check-then-rename race using Linux renameat2(2):
    - `expected is None` (fresh create): uses RENAME_NOREPLACE so a concurrent
      creation fails atomically in the kernel with EEXIST.
    - `expected is not None`: uses RENAME_EXCHANGE to swap our staged file
      with `target` without destroying the displaced inode, then verifies the
      displaced inode's exact identity + SHA-256 via O_NOFOLLOW fd. If a
      concurrent save landed before the swap, its exact inode is atomically
      swapped back onto `target` and ConcurrentEditError is raised."""
    target = path.resolve()
    target_base = target.name
    dir_fd = os.open(str(target.parent), os.O_RDONLY | os.O_DIRECTORY)
    try:
        try:
            st = os.lstat(target_base, dir_fd=dir_fd)
        except FileNotFoundError:
            st = None  # fresh file: keep mkstemp's private 0600 default
        if st is not None and not stat.S_ISREG(st.st_mode):
            raise ConcurrentEditError(f"refusing to replace non-regular file {target}")

        fd, tmp_name = tempfile.mkstemp(dir=str(target.parent), prefix=target.name + ".tmp.")
        tmp_base = Path(tmp_name).name
        swapped_user_in_tmp = False
        tmp_present = True
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(content)
                f.flush()
                os.fsync(f.fileno())
            if st is not None:
                # Own the temp file as the target is owned BEFORE applying the
                # ACL: its owning-group entry and mask map to the file's owning
                # group, so they must land on the target's group, not ours.
                try:
                    os.chown(tmp_name, st.st_uid, st.st_gid)
                except PermissionError as e:
                    raise RuntimeError(
                        f"refusing to replace {target}: owned by uid {st.st_uid}, "
                        "ownership cannot be preserved") from e
                _copy_access(target, tmp_name, st)
                _fsync_file_at(tmp_base, dir_fd)
            # Capture the staged file's identity and persist it (via on_staged)
            # BEFORE publishing.
            staged_identity = _identity(os.lstat(tmp_base, dir_fd=dir_fd), tmp_name)
            if on_staged is not None:
                on_staged(staged_identity)

            if expected is _NO_EXPECTED:
                os.replace(tmp_name, target)
                tmp_present = False
                os.fsync(dir_fd)
            elif expected is None:
                # Fresh create: fail atomically in the kernel if target exists.
                try:
                    _renameat2(dir_fd, tmp_base, dir_fd, target_base, _RENAME_NOREPLACE)
                except OSError as e:
                    if e.errno == errno.EEXIST:
                        raise ConcurrentEditError(
                            f"refusing to create {target}: it appeared after it was read"
                        ) from e
                    if e.errno in (errno.ENOSYS, errno.EINVAL, errno.EOPNOTSUPP):
                        try:
                            os.link(tmp_name, target)
                        except FileExistsError as fe:
                            raise ConcurrentEditError(
                                f"refusing to create {target}: it appeared after it was read"
                            ) from fe
                        os.unlink(tmp_base, dir_fd=dir_fd)
                    else:
                        raise
                tmp_present = False
                os.fsync(dir_fd)
            else:
                expected_sha256 = _EXPECTED_SHA256_BY_IDENT.get(expected)
                disp_dir_fd, disp_dir_path = _open_displaced_dir(target.parent, dir_fd)
                quarantined_name = None
                try:
                    with _acquire_read_lease(
                        target_base, dir_fd, expected, expected_sha256, target
                    ) as (orig_fd, orig_st):
                        # Atomic swap while holding F_RDLCK lease on orig_fd:
                        # displaced inode moves to tmp_base intact.
                        try:
                            _renameat2(dir_fd, tmp_base, dir_fd, target_base, _RENAME_EXCHANGE)
                        except OSError as e:
                            if e.errno == errno.ENOENT:
                                raise ConcurrentEditError(
                                    f"refusing to replace {target}: it was removed before replacement"
                                ) from e
                            raise
                        swapped_user_in_tmp = True

                        if _verify_displaced_fd(
                            tmp_base,
                            dir_fd,
                            expected,
                            expected_sha256,
                            lease_fd=orig_fd,
                            expected_ino=orig_st.st_ino,
                        ):
                            # Never unlink orig_inode immediately: quarantine it
                            # (keeping link count 1) and re-check F_GETLEASE
                            # BEFORE releasing F_RDLCK so any in-flight open
                            # requesting a lease break in the gap is rolled back
                            # cleanly onto the live target path.
                            disp_name = _quarantine_displaced_inode(
                                dir_fd, tmp_base, disp_dir_fd, target_base, expected_sha256
                            )
                            quarantined_name = disp_name
                            swapped_user_in_tmp = False
                            tmp_present = False
                            if fcntl.fcntl(orig_fd, fcntl.F_GETLEASE) != fcntl.F_RDLCK:
                                recovery_path = _rollback_displaced_entry(
                                    disp_dir_fd,
                                    disp_name,
                                    disp_dir_path,
                                    dir_fd,
                                    target_base,
                                    target,
                                    staged_identity,
                                )
                                if recovery_path is not None:
                                    raise ConcurrentEditError(
                                        f"refusing to replace {target}: another process opened it for writing; "
                                        f"displaced revision preserved at {recovery_path}"
                                    )
                                raise ConcurrentEditError(
                                    f"refusing to replace {target}: another process opened it for writing during replacement"
                                )
                        else:
                            # A concurrent save or open-for-write landed before/during
                            # swap. Roll back BEFORE releasing orig_fd's lease so any
                            # paused writer unblocks onto the live target path.
                            recovery_path = _rollback_displaced_entry(
                                dir_fd,
                                tmp_base,
                                target.parent,
                                dir_fd,
                                target_base,
                                target,
                                staged_identity,
                            )
                            swapped_user_in_tmp = False
                            tmp_present = False
                            if recovery_path is not None:
                                raise ConcurrentEditError(
                                    f"refusing to replace {target}: concurrent saves occurred during rollback; "
                                    f"displaced revision preserved at {recovery_path}"
                                )
                            raise ConcurrentEditError(
                                f"refusing to replace {target}: it changed concurrently before replacement"
                            )
                    _prune_displaced_dir(disp_dir_fd, disp_dir_path, skip_name=quarantined_name)
                finally:
                    os.close(disp_dir_fd)
        except BaseException:
            if tmp_present and not swapped_user_in_tmp:
                try:
                    os.unlink(tmp_base, dir_fd=dir_fd)
                except OSError:
                    pass
            raise
        _record_ident_sha256(staged_identity, _sha256_text(content))
        return staged_identity
    finally:
        os.close(dir_fd)

def backup_file(path):
    """Exclusive, symlink-safe copy of `path` beside it so a one-way edit
    can be undone. A timestamped name keeps earlier backups instead of
    clobbering one fixed .bak; O_EXCL never follows a pre-existing backup
    symlink, so a planted `foo.lua.bak -> other` cannot be overwritten
    through us. The source's ownership is mirrored first and then its POSIX
    access ACL (see _copy_access), so a private, ACL'd config's backup cannot
    become readable by the wrong group; if ownership or the ACL cannot be
    applied, the backup is kept private (0600) rather than widened. mtime
    matches the source."""
    src = path.resolve()
    try:
        src_fd = os.open(str(src), os.O_RDONLY | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    try:
        st = os.fstat(src_fd)
        if not stat.S_ISREG(st.st_mode):
            raise RuntimeError(f"refusing to back up non-regular file {src}")
        if st.st_size > MAX_CONFIG_BYTES:
            raise RuntimeError(f"refusing to back up oversized file {src} ({st.st_size} bytes)")
        stamp = time.strftime("%Y%m%dT%H%M%S", time.gmtime())
        base = path.with_suffix(path.suffix + f".{stamp}")
        for n in range(1000):
            bak = base.with_name(base.name + ("" if n == 0 else f".{n}") + ".bak")
            try:
                fd = os.open(str(bak), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                break
            except FileExistsError:
                continue
        else:
            raise RuntimeError(f"could not create a unique backup beside {path}")
        try:
            with os.fdopen(fd, "wb") as f:
                total = 0
                while True:
                    chunk = os.read(src_fd, 65536)
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > MAX_CONFIG_BYTES:
                        raise RuntimeError(f"refusing to back up oversized file {src} (>{MAX_CONFIG_BYTES} bytes)")
                    f.write(chunk)
                f.flush()
                os.fsync(f.fileno())
            # Mirror the source's OWNERSHIP first: an ACL's owning-group entry and
            # mask apply to the file's owning group, so carrying an ACL over onto a
            # differently-owned backup would hand its access to our group. If the
            # ownership can't be matched, the backup cannot safely carry the
            # source's group access by ACL or by mode bits, so keep it owner-only
            # (the 0600 it was created with) rather than expose a private config.
            try:
                os.chown(bak, st.st_uid, st.st_gid)
                _copy_access(src, bak, st)
            except (OSError, RuntimeError):
                os.chmod(bak, 0o600)
            os.utime(bak, ns=(st.st_atime_ns, st.st_mtime_ns))
            _fsync_dir(bak.parent)
        except BaseException:
            try:
                os.unlink(bak)
            except OSError:
                pass
            raise
        return bak
    finally:
        os.close(src_fd)

DISABLED_GESTURE_MARKER = "-- Disabled by OmaGuake (replaced with OmaGuake gesture)"


def _rewrite_gestures_in_text(content, target_fingers):
    pattern = re.compile(r'(\n?[ \t]*hl\.gesture\s*\(\s*\{([^}]+)\}\s*\)[ \t]*)', re.DOTALL)

    def repl(m):
        full_match = m.group(1)
        inner = m.group(2)
        mf = re.search(r'fingers\s*=\s*(\d+)', inner)
        if not mf or int(mf.group(1)) != target_fingers:
            return full_match
        md = re.search(r'direction\s*=\s*[\"\']([^\"\']+)[\"\']', inner)
        if not md or md.group(1).lower() not in ["up", "down", "vertical"]:
            return full_match
        lines = full_match.strip("\n").splitlines()
        commented = "\n".join("-- " + l for l in lines)
        return "\n" + DISABLED_GESTURE_MARKER + "\n" + commented

    parts = OWN_BLOCK_KEEP.split(content)
    for i in range(len(parts)):
        if not parts[i].startswith("-- BEGIN " + PLUGIN_ID):
            parts[i] = pattern.sub(repl, parts[i])
    return "".join(parts)


_GESTURE_EXPR_RE = re.compile(r'^[ \t]*hl\.gesture\s*\(\s*\{([^}]+)\}\s*\)[ \t]*$', re.DOTALL)


def _restore_disabled_gestures_in_text(content, keep_active_fingers=None):
    """Uncomment user gestures previously disabled by OmaGuake.

    When keep_active_fingers is set (e.g. 3 or 4), gestures matching that
    finger count remain disabled while others are re-enabled. When None,
    every OmaGuake-disabled gesture block is restored.
    """
    parts = OWN_BLOCK_KEEP.split(content)
    for idx in range(len(parts)):
        if parts[idx].startswith("-- BEGIN " + PLUGIN_ID):
            continue
        lines = parts[idx].split("\n")
        out = []
        i = 0
        while i < len(lines):
            if lines[i].strip() == DISABLED_GESTURE_MARKER:
                uncommented = []
                matched_block = None
                j = i + 1
                while j < len(lines) and lines[j].startswith("-- "):
                    uncommented.append(lines[j][3:])
                    candidate = "\n".join(uncommented)
                    m_expr = _GESTURE_EXPR_RE.fullmatch(candidate)
                    if m_expr:
                        matched_block = (j, m_expr.group(1), uncommented)
                        break
                    j += 1
                if matched_block is not None:
                    end_j, inner, orig_lines = matched_block
                    should_restore = True
                    if keep_active_fingers is not None:
                        mf = re.search(r'fingers\s*=\s*(\d+)', inner)
                        if mf and int(mf.group(1)) == keep_active_fingers:
                            should_restore = False
                    if should_restore:
                        # _rewrite_gestures_in_text prepends "\n" even at start-of-file
                        if out == [""]:
                            out.pop()
                        out.extend(orig_lines)
                        i = end_j + 1
                        continue
            out.append(lines[i])
            i += 1
        parts[idx] = "\n".join(out)
    return "".join(parts)


def _transform_gestures_in_text(content, target_fingers=None, restore_disabled=False, keep_active_fingers=None):
    updated = content
    if restore_disabled:
        updated = _restore_disabled_gestures_in_text(updated, keep_active_fingers=keep_active_fingers)
    if target_fingers is not None:
        updated = _rewrite_gestures_in_text(updated, target_fingers)
    return updated


def _plan_gesture_edits(target_fingers=None, restore_disabled=False, keep_active_fingers=None, extra_paths=()):
    planned = []
    plan_failed = []
    seen_resolved = set()
    candidates = list(_iter_hypr_config_files())
    candidates.extend(extra_paths)
    for p in candidates:
        if not p.exists():
            continue
        resolved = str(p.resolve())
        if resolved in seen_resolved:
            continue
        seen_resolved.add(resolved)
        try:
            content, expected = read_stable(Path(resolved))
            if str(p.resolve()) != resolved:
                raise ConcurrentEditError(f"refusing to read {p}: target path changed")
            new_content = _transform_gestures_in_text(
                content,
                target_fingers=target_fingers,
                restore_disabled=restore_disabled,
                keep_active_fingers=keep_active_fingers,
            )
            if new_content != content:
                will_disable = (
                    target_fingers is not None
                    and _rewrite_gestures_in_text(
                        _restore_disabled_gestures_in_text(content, keep_active_fingers=keep_active_fingers)
                        if restore_disabled else content,
                        target_fingers,
                    ) != (
                        _restore_disabled_gestures_in_text(content, keep_active_fingers=keep_active_fingers)
                        if restore_disabled else content
                    )
                )
                planned.append({
                    "path": p,
                    "resolved": resolved,
                    "content": content,
                    "expected": expected,
                    "new_content": new_content,
                    "create_backup": will_disable,
                })
        except Exception as e:
            warn(f"could not read gesture config {p}", e)
            plan_failed.append({"path": str(p), "error": str(e)})
    return planned, plan_failed


def _plan_gesture_conflict_edits(target_fingers):
    return _plan_gesture_edits(target_fingers=target_fingers)


def disable_gesture_conflicts_in_configs(
    target_fingers,
    planned=None,
    on_before_write=None,
    on_backup=None,
    on_staged=None,
    on_written=None,
    on_write_failed=None,
):
    if planned is None:
        planned, failed = _plan_gesture_conflict_edits(target_fingers)
    else:
        failed = []
    updated = []
    for item in planned:
        p = item["path"]
        resolved = item["resolved"]
        expected = item["expected"]
        new_content = item["new_content"]
        create_backup = item.get("create_backup", True)
        if new_content == item["content"]:
            continue
        bak = None
        try:
            # Verify the symlink target and file identity have not changed
            # since it was journaled before creating a backup, and bind
            # atomic_write strictly to the journaled `expected` identity.
            if str(p.resolve()) != resolved:
                raise ConcurrentEditError(
                    f"refusing to replace {p}: target path changed after it was read")
            try:
                cur_ident = _identity(os.stat(p), p)
            except FileNotFoundError:
                cur_ident = None
            if cur_ident != expected:
                raise ConcurrentEditError(
                    f"refusing to replace {p}: it changed after it was read")

            if on_before_write is not None:
                on_before_write(resolved, expected)

            if create_backup:
                # One-way edit: keep a copy so the user can undo it.
                bak = backup_file(p)
                if on_backup is not None and bak is not None:
                    on_backup(resolved, str(bak))
            staged_cb = (
                (lambda st_id, _res=resolved, _txt=new_content: on_staged(_res, st_id, _txt))
                if on_staged is not None
                else None
            )
            id_after = atomic_write(p, new_content, expected, on_staged=staged_cb)
            if on_written is not None:
                on_written(resolved, id_after, new_content)
            updated.append({
                "path": str(p),
                "resolved": resolved,
                "backup": str(bak) if bak is not None else "",
                "expected_after": _identity_to_json(id_after),
            })
        except Exception as e:
            bak_str = str(bak) if bak is not None else ""
            if bak is not None:
                try:
                    os.unlink(bak)
                except OSError:
                    pass
            if on_write_failed is not None:
                on_write_failed(resolved, bak_str)
            warn(f"could not rewrite gesture conflicts in {p}", e)
            failed.append({"path": str(p), "error": str(e)})
    return {"updated": updated, "failed": failed}


def _extract_hyprctl_config_errors(proc):
    """Parse `hyprctl configerrors -j` (or plain-text fallback) into a list
    of non-empty error strings. Returns [] when proc is None (test mocks)."""
    if proc is None:
        return []
    raw = (getattr(proc, "stdout", "") or "").strip()
    if not raw:
        return []
    try:
        parsed = json.loads(raw)
    except ValueError:
        return [raw]
    if isinstance(parsed, list):
        return [str(item).strip() for item in parsed if str(item).strip()]
    if isinstance(parsed, dict):
        return [f"{k}: {v}".strip() for k, v in parsed.items() if str(v).strip()]
    text = str(parsed).strip()
    return [text] if text else []


def _run_hyprctl_reload():
    """Reload Hyprland and verify `hyprctl configerrors -j` is clean without
    polluting JSON stdout."""
    try:
        subprocess.run(
            ["hyprctl", "reload"],
            capture_output=True,
            text=True,
            check=True,
            timeout=3,
        )
        err_proc = subprocess.run(
            ["hyprctl", "configerrors", "-j"],
            capture_output=True,
            text=True,
            check=True,
            timeout=3,
        )
        errors = _extract_hyprctl_config_errors(err_proc)
        if errors:
            return False, "Hyprland configuration errors: " + "; ".join(errors)
        return True, ""
    except subprocess.CalledProcessError as e:
        detail = (e.stderr or e.stdout or str(e)).strip()
        return False, detail or f"hyprctl exited with code {e.returncode}"
    except Exception as e:
        return False, str(e)


def _read_nofollow_text(path):
    fd = os.open(str(path), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise RuntimeError(f"refusing to read non-regular file {path}")
        if st.st_size > MAX_CONFIG_BYTES:
            raise RuntimeError(f"refusing to read oversized file {path} ({st.st_size} bytes)")
        chunks = []
        total = 0
        while True:
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            total += len(chunk)
            if total > MAX_CONFIG_BYTES:
                raise RuntimeError(f"refusing to read oversized file {path} (>{MAX_CONFIG_BYTES} bytes)")
            chunks.append(chunk)
        return b"".join(chunks).decode("utf-8")
    finally:
        os.close(fd)


def _sha256_text(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


_STATE_LOCK_DEPTH = 0


@contextlib.contextmanager
def _state_lock():
    """Re-entrant exclusive advisory lock serializing OmaGuake config writes."""
    global _STATE_LOCK_DEPTH
    if _STATE_LOCK_DEPTH > 0:
        _STATE_LOCK_DEPTH += 1
        try:
            yield
        finally:
            _STATE_LOCK_DEPTH -= 1
        return

    lock_dir = Path(RESTORE_STATE_FILE).parent
    lock_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    if lock_dir.is_symlink():
        raise RuntimeError(f"refusing to lock through symlink state dir {lock_dir}")
    lock_path = lock_dir / ".lock"
    fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        _STATE_LOCK_DEPTH += 1
        try:
            yield
        finally:
            _STATE_LOCK_DEPTH -= 1
            fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


def _with_state_lock(fn):
    def wrapper(*args, **kwargs):
        cm = _state_lock()
        try:
            cm.__enter__()
        except Exception as e:
            return {
                "success": False,
                "partial": False,
                "error": f"Could not acquire state lock: {e}",
            }
        try:
            return fn(*args, **kwargs)
        finally:
            cm.__exit__(None, None, None)
    wrapper.__name__ = fn.__name__
    wrapper.__doc__ = fn.__doc__
    return wrapper


def _save_restore_state(state):
    state_file = Path(RESTORE_STATE_FILE)
    state_file.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if state_file.parent.is_symlink():
        raise RuntimeError(f"refusing to write restore state into symlink dir {state_file.parent}")
    try:
        if os.stat(state_file.parent).st_uid == os.getuid():
            os.chmod(state_file.parent, 0o700)
    except OSError:
        pass
    if state_file.is_symlink():
        raise RuntimeError(f"refusing to write restore state through symlink {state_file}")
    fd, tmp_name = tempfile.mkstemp(dir=str(state_file.parent), prefix=state_file.name + ".tmp.")
    try:
        os.chmod(tmp_name, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(state, f)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp_name, state_file)
        _fsync_dir(state_file.parent)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _has_pending_restore():
    state_file = Path(RESTORE_STATE_FILE)
    try:
        os.lstat(state_file)
    except FileNotFoundError:
        return False
    except OSError:
        return True
    try:
        state = _load_restore_state()
        return bool(state and state.get("files"))
    except Exception:
        return True


def _validate_restore_state(state):
    if not isinstance(state, dict):
        raise ValueError("recovery journal root must be a JSON object")
    files = state.get("files")
    if not isinstance(files, dict):
        raise ValueError("recovery journal 'files' must be a JSON object")
    gest_paths = state.get("gestures_updated_paths")
    if gest_paths is not None and (
        not isinstance(gest_paths, list) or any(not isinstance(p, str) for p in gest_paths)
    ):
        raise ValueError("recovery journal 'gestures_updated_paths' must be a list of strings")

    for k, entry in files.items():
        if not isinstance(k, str) or not k or not isinstance(entry, dict):
            raise ValueError("recovery journal contains a malformed file entry")
        if not isinstance(entry.get("path"), str) or not entry["path"]:
            raise ValueError(f"recovery entry {k!r} missing valid 'path'")
        if not isinstance(entry.get("resolved"), str) or entry["resolved"] != k:
            raise ValueError(f"recovery entry {k!r} has mismatched or invalid 'resolved'")
        existed = entry.get("existed")
        if not isinstance(existed, bool):
            raise ValueError(f"recovery entry {k!r} has non-boolean 'existed'")
        prev_content = entry.get("prev_content")
        backup = entry.get("backup")
        if existed:
            if prev_content is not None and not isinstance(prev_content, str):
                raise ValueError(f"recovery entry {k!r} has non-string 'prev_content'")
            if backup is not None and not isinstance(backup, str):
                raise ValueError(f"recovery entry {k!r} has non-string 'backup'")
            if prev_content is None and not backup:
                raise ValueError(f"recovery entry {k!r} missing rollback content/backup")
        else:
            if prev_content is not None:
                raise ValueError(f"recovery entry {k!r} with existed=false must not carry prev_content")
            if entry.get("expected_before") is not None:
                raise ValueError(f"recovery entry {k!r} with existed=false must have expected_before=null")
        for id_field in ("expected_before", "expected_in", "pending_identity", "expected_after"):
            if id_field in entry and entry[id_field] is not None:
                _identity_from_json(entry[id_field])
        for hash_field in ("pending_sha256", "expected_sha256"):
            if hash_field in entry and entry[hash_field] is not None:
                hv = entry[hash_field]
                if not isinstance(hv, str) or not _SHA256_HEX_RE.match(hv):
                    raise ValueError(f"recovery entry {k!r} has invalid '{hash_field}'")
        cleanup = entry.get("cleanup_backups")
        if cleanup is not None and (
            not isinstance(cleanup, list) or any(not isinstance(b, str) for b in cleanup)
        ):
            raise ValueError(f"recovery entry {k!r} has invalid 'cleanup_backups'")
    return state


def _load_restore_state():
    state_file = Path(RESTORE_STATE_FILE)
    try:
        st = os.lstat(state_file)
    except FileNotFoundError:
        return None
    if stat.S_ISLNK(st.st_mode):
        raise RuntimeError(f"refusing to read restore state from symlink {state_file}")
    if not stat.S_ISREG(st.st_mode):
        raise RuntimeError(f"recovery journal {state_file} is not a regular file")
    parsed = json.loads(_read_nofollow_text(state_file))
    return _validate_restore_state(parsed)


def _clear_restore_state():
    state_file = Path(RESTORE_STATE_FILE)
    try:
        st = os.lstat(state_file)
    except FileNotFoundError:
        return
    if stat.S_ISLNK(st.st_mode):
        raise RuntimeError(f"refusing to remove recovery symlink {state_file}; recovery is still pending")
    if not stat.S_ISREG(st.st_mode):
        raise RuntimeError(f"refusing to remove non-regular recovery path {state_file}; recovery is still pending")
    os.unlink(state_file)
    _fsync_dir(state_file.parent)

def ensure_blur_rule():
    """Idempotently guarantee the blur layer rule in our bindings.lua block.

    Runs at plugin startup so the panel is blurred even when the user never
    applied a keybinding through the settings UI (which used to be the only
    place writing the block). Keeps any bind/unbind/gesture lines already in
    the block; reloads Hyprland only when the file actually changed.
    Refuses (without touching the file) if the block was hand-edited beyond
    the generated lines.
    """
    if not BINDINGS_LUA.exists():
        return {"success": False, "error": f"{BINDINGS_LUA} not found"}
    try:
        existing, expected = read_stable(BINDINGS_LUA)
    except Exception as e:
        warn(f"could not read {BINDINGS_LUA}", e)
        return {"success": False, "error": str(e)}
    m = OWN_BLOCK_INNER.search(existing)
    if m and BLUR_RULE in m.group(1):
        return {"success": True, "changed": False}
    inner_lines = m.group(1).splitlines() if m else []
    owned = ("hl.bind(", "hl.unbind(", "hl.gesture(", "--")
    entries = [l for l in inner_lines if l.strip().startswith(owned)]
    alien = [l for l in inner_lines if l.strip() and not l.strip().startswith(owned)]
    if alien:
        # A hand-wrapped bind leaves continuation lines here; dropping them
        # would break the Lua for every keybind on the box, and we call
        # hyprctl reload ourselves. Refuse; apply_configuration (settings UI)
        # regenerates the whole block instead.
        warn(f"refusing to rewrite {BINDINGS_LUA}: own block has "
             f"{len(alien)} hand-edited line(s); re-apply the keybinding in "
             "OmaGuake settings to regenerate it")
        return {"success": False, "error": "OmaGuake block in bindings.lua was hand-edited"}
    cleaned = OWN_BLOCK.sub("\n", existing).strip()
    new_content = cleaned + "\n\n-- BEGIN " + PLUGIN_ID + "\n" + BLUR_RULE + "\n"
    if entries:
        new_content += "\n".join(entries) + "\n"
    new_content += "-- END " + PLUGIN_ID + "\n"
    try:
        atomic_write(BINDINGS_LUA, new_content, expected)
    except Exception as e:
        # Same reasoning as apply_configuration: a half-written bindings.lua
        # breaks every keybinding, so fail without replacing the file.
        return {"success": False, "error": f"Could not update {BINDINGS_LUA}: {e}"}
    reload_ok, reload_err = _run_hyprctl_reload()
    if not reload_ok:
        warn(f"hyprctl reload failed ({reload_err}); blur applies on next Hyprland reload")
        return {"success": False, "changed": True, "reload_ok": False, "error": f"Hyprland reload failed: {reload_err}"}
    return {"success": True, "changed": True, "reload_ok": True}

@_with_state_lock
def apply_configuration(
    keychord,
    enable_gestures,
    gesture_fingers=3,
    unbind_key=False,
    disable_gestures=False,
    retry=False,
    approved_gesture_files=None,
):
    norm_chord = ""
    if keychord and keychord.strip() and keychord.strip().lower() not in ["none", ""]:
        norm_chord, _, _ = normalize_key_chord(keychord)
        if not norm_chord:
            return {"success": False, "partial": False, "error": "Invalid keybinding string."}
        # If not unbinding key conflicts, verify key conflicts.
        if not unbind_key:
            key_res = check_key_conflict(norm_chord)
            if key_res["conflict"]:
                return {"success": False, "partial": False, "conflict_type": "key", "error": key_res["message"]}
        # With unbind_key, the hl.unbind line emitted in our own block below
        # supersedes conflicting bindings; never edit user files for keys.

    if enable_gestures:
        if gesture_fingers not in (3, 4):
            return {"success": False, "partial": False, "error": f"Unsupported gesture finger count: {gesture_fingers}."}
        if not disable_gestures:
            gest_res = check_gesture_conflict(gesture_fingers)
            if gest_res["conflict"]:
                return {
                    "success": False,
                    "partial": False,
                    "conflict_type": "gesture",
                    "error": gest_res["message"],
                    "conflicts": gest_res.get("conflicts", []),
                    "rewrite_files": gest_res.get("rewrite_files", []),
                    "rewrite_targets": gest_res.get("rewrite_targets", []),
                }

    # Read bindings.lua safely before touching anything on disk.
    try:
        BINDINGS_LUA.parent.mkdir(parents=True, exist_ok=True)
        existing, expected = read_stable(BINDINGS_LUA)
    except Exception as e:
        return {"success": False, "partial": False, "error": f"Could not read {BINDINGS_LUA}: {e}"}

    # Preserve an already-present hl.unbind for the same chord when editing
    # unrelated settings (e.g. toggling gestures with unbind_key=False),
    # without ever emitting a new unbind unless unbind_key=True.
    m_blk = OWN_BLOCK_INNER.search(existing)
    existing_inner = m_blk.group(1) if m_blk else ""
    current_own_chord = ""
    has_own_unbind = False
    if existing_inner:
        m_own = HL_BIND_RE.search(existing_inner)
        if m_own:
            current_own_chord = normalize_key_chord(m_own.group(1))[0] or ""
        if current_own_chord:
            for line in existing_inner.splitlines():
                m_unb = re.match(r'\s*hl\.unbind\(\s*["\']([^"\']+)["\']\s*\)', line)
                if m_unb and (normalize_key_chord(m_unb.group(1))[0] or "") == current_own_chord:
                    has_own_unbind = True
                    break

    # Remove old block if exists
    cleaned = OWN_BLOCK.sub("\n", existing).strip()

    block_lines = [
        "",
        "-- BEGIN bramvanoploo.omaguake",
        BLUR_RULE,
    ]
    emit_unbind = bool(norm_chord) and (unbind_key or (has_own_unbind and norm_chord == current_own_chord))
    if norm_chord:
        if emit_unbind:
            block_lines.append(f'hl.unbind("{norm_chord}")')
        # dont_inhibit: let this bind fire even while OmaGuake's ShortcutInhibitor is active,
        # so the same chord also closes the panel (and never reaches the terminal / fcitx5).
        block_lines.append(f'hl.bind("{norm_chord}", hl.dsp.global("bramvanoploo.omaguake:toggle"), {{ dont_inhibit = true }})')

    if enable_gestures:
        block_lines.append(f'-- OmaGuake Gestures: {gesture_fingers}-finger swipe down to show, swipe up to hide')
        block_lines.append(f'hl.gesture({{ fingers = {gesture_fingers}, direction = "down", action = function() hl.dispatch(hl.dsp.global("bramvanoploo.omaguake:show")) end, disable_inhibit = true }})')
        block_lines.append(f'hl.gesture({{ fingers = {gesture_fingers}, direction = "up", action = function() hl.dispatch(hl.dsp.global("bramvanoploo.omaguake:hide")) end, disable_inhibit = true }})')

    block_lines.append("-- END bramvanoploo.omaguake")
    block_lines.append("")

    new_content = cleaned + "\n" + "\n".join(block_lines)
    will_write_bindings = expected is None or new_content != existing
    bindings_resolved = str(BINDINGS_LUA.resolve())

    # Plan all edits and save a private (0600) recovery record BEFORE touching
    # any config file on disk, so an interruption or state-write failure can
    # never leave settings modified without Restore available.
    # Always re-enable OmaGuake-disabled user gestures when gestures are
    # turned off (or when switching to a different finger count).
    target_disable_fingers = gesture_fingers if (enable_gestures and disable_gestures) else None
    keep_active_fingers = gesture_fingers if enable_gestures else None
    gesture_plans, gesture_plan_failed = _plan_gesture_edits(
        target_fingers=target_disable_fingers,
        restore_disabled=True,
        keep_active_fingers=keep_active_fingers,
    )

    if enable_gestures and disable_gestures:
        def _approved_gesture_plan_matches():
            if not isinstance(approved_gesture_files, list):
                return False
            approved_map = {}
            for entry in approved_gesture_files:
                if not isinstance(entry, dict):
                    return False
                res = entry.get("resolved")
                ident_raw = entry.get("identity")
                c_hash = entry.get("content_sha256")
                p_hash = entry.get("planned_sha256")
                if (
                    not isinstance(res, str)
                    or not res.startswith("/")
                    or res in approved_map
                    or ident_raw is None
                    or not isinstance(c_hash, str)
                    or not _SHA256_HEX_RE.match(c_hash)
                    or not isinstance(p_hash, str)
                    or not _SHA256_HEX_RE.match(p_hash)
                ):
                    return False
                try:
                    ident = _identity_from_json(ident_raw)
                except Exception:
                    return False
                if ident is None:
                    return False
                approved_map[res] = (ident, c_hash, p_hash)

            disabling_items = [item for item in gesture_plans if item.get("create_backup")]
            planned_map = {
                item["resolved"]: (
                    item["expected"],
                    _sha256_text(item["content"]),
                    _sha256_text(item["new_content"]),
                )
                for item in disabling_items
            }
            if retry:
                # On retry after a partial run, already-rewritten files have no
                # active conflicts left, so require any remaining disabling edit
                # to match the approved target/diff.
                return all(approved_map.get(res) == sig for res, sig in planned_map.items())
            return planned_map == approved_map

        if not _approved_gesture_plan_matches():
            gest_res = check_gesture_conflict(gesture_fingers)
            return {
                "success": False,
                "partial": False,
                "conflict_type": "gesture",
                "error": gest_res["message"],
                "conflicts": gest_res.get("conflicts", []),
                "rewrite_files": gest_res.get("rewrite_files", []),
                "rewrite_targets": gest_res.get("rewrite_targets", []),
            }

    # Load any existing recovery journal BEFORE modifying anything: if a
    # journal file already exists on disk and cannot be read or parsed, keep it
    # intact and stop instead of treating it as absent and overwriting it.
    try:
        prev_restore = _load_restore_state()
    except Exception as e:
        msg = (
            f"Existing recovery journal ({RESTORE_STATE_FILE}) could not be read or parsed ({e}). "
            "The recovery record was kept intact; discard recovery explicitly before applying changes."
        )
        return {
            "success": False,
            "partial": True,
            "journal_mismatch": True,
            "mismatch_files": [],
            "bindings_updated": False,
            "gestures_updated": [],
            "gestures_failed": [],
            "reload_ok": False,
            "reload_error": "",
            "can_restore": False,
            "can_discard_recovery": True,
            "error": msg,
            "message": msg,
        }
    had_prior_restore = bool(prev_restore and prev_restore.get("files"))
    prev_restore_snapshot = copy.deepcopy(prev_restore) if had_prior_restore else None

    def _entry_matches_disk(entry, cur_content, cur_ident):
        exp_after = _identity_from_json(entry.get("expected_after"))
        if exp_after is not None:
            exp_hash = entry.get("expected_sha256")
            if exp_hash and cur_content is not None and _sha256_text(cur_content) != exp_hash:
                return False
            return cur_ident == exp_after
        exp_in = _identity_from_json(entry.get("expected_in"))
        if "expected_in" not in entry:
            exp_in = _identity_from_json(entry.get("expected_before"))
        if exp_in is not None and cur_ident == exp_in:
            return True
        pending_id = _identity_from_json(entry.get("pending_identity"))
        pending_sha256 = entry.get("pending_sha256")
        if pending_id is not None and cur_ident == pending_id:
            if pending_sha256 and cur_content is not None and _sha256_text(cur_content) != pending_sha256:
                return False
            return True
        return False

    # If an unrecovered journal is already on disk, verify every entry still
    # matches disk before planning/modifying anything. On any mismatch (e.g.
    # an intervening user edit), keep the original journal completely intact
    # and require an explicit recovery decision instead of taking ownership.
    if had_prior_restore:
        mismatched = []
        matching_restorable = False
        for entry in prev_restore_snapshot.get("files", {}).values():
            p = Path(entry["path"])
            try:
                cur_c, cur_id = read_stable(p)
            except Exception:
                mismatched.append(str(p))
                continue
            if not _entry_matches_disk(entry, cur_c, cur_id):
                mismatched.append(str(p))
            else:
                exp_before = _identity_from_json(entry.get("expected_before"))
                if entry.get("expected_after") is not None or cur_id != exp_before:
                    matching_restorable = True
        if mismatched:
            names = ", ".join(Path(m).name for m in mismatched)
            msg = (
                f"Configuration changed outside OmaGuake since the previous incomplete update ({names}). "
                "The original recovery journal was kept intact; choose whether to discard recovery or restore matching files."
            )
            return {
                "success": False,
                "partial": True,
                "journal_mismatch": True,
                "mismatch_files": mismatched,
                "bindings_updated": False,
                "gestures_updated": prev_restore_snapshot.get("gestures_updated_paths", []),
                "gestures_failed": [],
                "reload_ok": False,
                "reload_error": "",
                "can_restore": matching_restorable,
                "can_discard_recovery": True,
                "error": msg,
                "message": msg,
            }

    files = copy.deepcopy(prev_restore_snapshot.get("files", {})) if had_prior_restore else {}
    gest_paths = list(prev_restore_snapshot.get("gestures_updated_paths", [])) if had_prior_restore else []
    prior_resolved = set(files.keys())

    def _register_planned_file(path_obj, resolved, existed, prev_content, exp_before):
        if resolved in files:
            prev_entry = files[resolved]
            if not _entry_matches_disk(prev_entry, prev_content, exp_before):
                raise ConcurrentEditError(
                    f"refusing to overwrite pending recovery entry for {path_obj}: file changed outside OmaGuake"
                )
            prev_entry["expected_in"] = _identity_to_json(exp_before)
            prev_entry["pending_identity"] = None
            prev_entry["pending_sha256"] = None
            prev_entry["expected_after"] = None
            prev_entry["expected_sha256"] = None
            return
        files[resolved] = {
            "path": str(path_obj),
            "resolved": resolved,
            "existed": existed,
            "prev_content": prev_content if existed else None,
            "expected_before": _identity_to_json(exp_before),
            "expected_in": _identity_to_json(exp_before),
            "pending_identity": None,
            "pending_sha256": None,
            "expected_after": None,
            "expected_sha256": None,
            "cleanup_backups": [],
        }

    try:
        if will_write_bindings:
            _register_planned_file(
                BINDINGS_LUA, bindings_resolved, expected is not None, existing, expected
            )

        for item in gesture_plans:
            if item["resolved"] == bindings_resolved and will_write_bindings:
                # Step 2 for bindings.lua will be journaled right after Step 1
                # finishes with Step 1's post-write identity and content.
                continue
            _register_planned_file(
                item["path"],
                item["resolved"],
                True,
                item["content"],
                item["expected"],
            )
    except ConcurrentEditError as e:
        return {
            "success": False,
            "partial": True,
            "journal_mismatch": True,
            "mismatch_files": [str(BINDINGS_LUA)],
            "bindings_updated": False,
            "gestures_updated": gest_paths,
            "gestures_failed": [],
            "reload_ok": False,
            "reload_error": "",
            "can_restore": False,
            "can_discard_recovery": True,
            "error": str(e),
            "message": str(e),
        }

    if files:
        try:
            _save_restore_state({"files": files, "gestures_updated_paths": gest_paths})
        except Exception as e:
            return {
                "success": False,
                "partial": had_prior_restore,
                "can_restore": had_prior_restore,
                "error": f"Could not save recovery record before editing configs: {e}",
            }

    bindings_updated = False
    bindings_id_after = expected
    state_write_error = ""
    if will_write_bindings:
        def _on_bindings_staged(staged_id):
            entry = files[bindings_resolved]
            entry["pending_identity"] = _identity_to_json(staged_id)
            entry["pending_sha256"] = _sha256_text(new_content)
            _save_restore_state({"files": files, "gestures_updated_paths": gest_paths})

        try:
            bindings_id_after = atomic_write(
                BINDINGS_LUA, new_content, expected, on_staged=_on_bindings_staged
            )
            bindings_updated = True
        except Exception as e:
            # No direct-write fallback: a half-written bindings.lua breaks
            # every keybinding on the machine. If nothing was previously pending,
            # remove the pre-edit recovery record since nothing changed on disk.
            if not had_prior_restore:
                try:
                    _clear_restore_state()
                except Exception:
                    pass
            elif prev_restore_snapshot is not None:
                try:
                    _save_restore_state(prev_restore_snapshot)
                except Exception:
                    pass
            return {
                "success": False,
                "partial": had_prior_restore,
                "can_restore": had_prior_restore,
                "error": f"Could not update {BINDINGS_LUA}: {e}",
            }
        files[bindings_resolved]["expected_after"] = _identity_to_json(bindings_id_after)
        files[bindings_resolved]["expected_sha256"] = _sha256_text(new_content)
        files[bindings_resolved]["pending_identity"] = None
        files[bindings_resolved]["pending_sha256"] = None
        try:
            _save_restore_state({"files": files, "gestures_updated_paths": gest_paths})
        except Exception as e:
            state_write_error = f"Could not update recovery record: {e}"

    # Bind any gesture-pass edit of bindings.lua strictly to Step 1's written
    # bytes and post-write identity (never re-reading newer bytes from disk).
    if will_write_bindings:
        after_gest = _transform_gestures_in_text(
            new_content,
            target_fingers=target_disable_fingers,
            restore_disabled=True,
            keep_active_fingers=keep_active_fingers,
        )
        gesture_plans = [item for item in gesture_plans if item["resolved"] != bindings_resolved]
        if after_gest != new_content:
            will_disable_bindings = (
                target_disable_fingers is not None
                and _rewrite_gestures_in_text(
                    _restore_disabled_gestures_in_text(
                        new_content, keep_active_fingers=keep_active_fingers
                    ),
                    target_disable_fingers,
                ) != _restore_disabled_gestures_in_text(
                    new_content, keep_active_fingers=keep_active_fingers
                )
            )
            gesture_plans.insert(0, {
                "path": BINDINGS_LUA,
                "resolved": bindings_resolved,
                "content": new_content,
                "expected": bindings_id_after,
                "new_content": after_gest,
                "create_backup": will_disable_bindings,
            })

    gestures_updated = []
    gestures_failed = list(gesture_plan_failed)
    if gesture_plans:
        def _on_before_write(resolved, expected_in):
            entry = files.get(resolved)
            if entry is not None:
                entry["expected_in"] = _identity_to_json(expected_in)
                entry["pending_identity"] = None
                entry["pending_sha256"] = None
                entry["expected_after"] = None
                entry["expected_sha256"] = None
                _save_restore_state({"files": files, "gestures_updated_paths": gest_paths})

        def _on_backup(resolved, bak_path):
            entry = files.get(resolved)
            if entry is not None and bak_path not in entry.setdefault("cleanup_backups", []):
                entry["cleanup_backups"].append(bak_path)
                _save_restore_state({"files": files, "gestures_updated_paths": gest_paths})

        def _on_staged(resolved, staged_id, next_text):
            entry = files.get(resolved)
            if entry is not None:
                entry["pending_identity"] = _identity_to_json(staged_id)
                entry["pending_sha256"] = _sha256_text(next_text)
                _save_restore_state({"files": files, "gestures_updated_paths": gest_paths})

        def _on_written(resolved, id_after, written_text):
            entry = files.get(resolved)
            if entry is not None:
                entry["expected_after"] = _identity_to_json(id_after)
                entry["expected_sha256"] = _sha256_text(written_text)
                entry["pending_identity"] = None
                entry["pending_sha256"] = None
                if entry["path"] not in gest_paths:
                    gest_paths.append(entry["path"])
                try:
                    _save_restore_state({"files": files, "gestures_updated_paths": gest_paths})
                except Exception as e:
                    nonlocal state_write_error
                    if not state_write_error:
                        state_write_error = f"Could not update recovery record: {e}"

        def _on_write_failed(resolved, bak_str):
            entry = files.get(resolved)
            if entry is None:
                return
            if bak_str and bak_str in entry.get("cleanup_backups", []):
                entry["cleanup_backups"].remove(bak_str)
            if resolved == bindings_resolved and bindings_updated:
                entry["expected_after"] = _identity_to_json(bindings_id_after)
                entry["expected_sha256"] = _sha256_text(new_content)
                entry["pending_identity"] = None
                entry["pending_sha256"] = None
            elif resolved not in prior_resolved:
                files.pop(resolved, None)
            try:
                if files:
                    _save_restore_state({"files": files, "gestures_updated_paths": gest_paths})
                else:
                    _clear_restore_state()
            except Exception as e:
                nonlocal state_write_error
                if not state_write_error:
                    state_write_error = f"Could not update recovery record: {e}"

        # Disable the user's conflicting gestures only after our replacement
        # block is committed: doing it before the write left the gestures
        # disabled with no replacement when the write failed. The pass skips
        # our own block, so the hl.gesture lines above stay untouched.
        gest_res = disable_gesture_conflicts_in_configs(
            gesture_fingers,
            planned=gesture_plans,
            on_before_write=_on_before_write,
            on_backup=_on_backup,
            on_staged=_on_staged,
            on_written=_on_written,
            on_write_failed=_on_write_failed,
        )
        gestures_updated = gest_res["updated"]
        gestures_failed.extend(gest_res["failed"])
        for g in gestures_updated:
            if g["path"] not in gest_paths:
                gest_paths.append(g["path"])

    # Reload hyprland
    reload_ok, reload_err = _run_hyprctl_reload()
    if not reload_ok:
        warn(f"hyprctl reload failed: {reload_err}")

    if gestures_failed or not reload_ok or state_write_error:
        can_restore = bool(files)
        if not can_restore and not had_prior_restore:
            try:
                _clear_restore_state()
            except Exception:
                pass
        elif files and state_write_error:
            # Try one more flush; even if it fails, the pre-edit recovery
            # record saved before the first write remains on disk.
            try:
                _save_restore_state({"files": files, "gestures_updated_paths": gest_paths})
            except Exception:
                pass

        errs = []
        if gestures_failed:
            errs.append("; ".join(f"{Path(item['path']).name}: {item['error']}" for item in gestures_failed))
        if not reload_ok:
            errs.append(f"Hyprland reload failed: {reload_err}")
        if state_write_error:
            errs.append(state_write_error)
        err_msg = " ".join(errs)
        return {
            "success": False,
            "partial": True,
            "bindings_updated": bindings_updated or (bindings_resolved in files),
            "gestures_updated": gest_paths,
            "gestures_failed": gestures_failed,
            "reload_ok": reload_ok,
            "reload_error": reload_err,
            "can_restore": can_restore,
            "error": err_msg,
            "message": err_msg,
        }

    try:
        _clear_restore_state()
    except Exception as e:
        warn("could not clear restore state", e)
        return {
            "success": False,
            "partial": True,
            "bindings_updated": bindings_updated or (bindings_resolved in files),
            "gestures_updated": gest_paths,
            "gestures_failed": [],
            "reload_ok": True,
            "reload_error": "",
            "can_restore": True,
            "error": f"Could not clear recovery record after update: {e}",
            "message": f"Could not clear recovery record after update: {e}",
        }

    return {
        "success": True,
        "partial": False,
        "bindings_updated": bindings_updated,
        "gestures_updated": [g["path"] for g in gestures_updated],
        "reload_ok": True,
        "message": "OmaGuake bindings updated successfully.",
    }


@_with_state_lock
def restore_configuration():
    """Restore files modified by the last partial or interrupted apply run."""
    try:
        state = _load_restore_state()
    except Exception as e:
        return {
            "success": False,
            "journal_mismatch": True,
            "can_restore": False,
            "can_discard_recovery": True,
            "error": f"Could not read restore state: {e}",
        }
    if not state or not state.get("files"):
        return {"success": False, "error": "No pending configuration changes to restore."}

    restored = []
    failed = []
    mismatch_files = []
    non_mismatch_failed = []
    remaining_files = {}

    for res_key, entry in state.get("files", {}).items():
        p = Path(entry["path"])
        try:
            cur_content, current_expected = read_stable(p)
            exp_after = _identity_from_json(entry.get("expected_after"))
            exp_sha256 = entry.get("expected_sha256")
            exp_before = _identity_from_json(entry.get("expected_before"))
            exp_in = _identity_from_json(entry.get("expected_in"))
            if "expected_in" not in entry:
                exp_in = exp_before
            pending_id = _identity_from_json(entry.get("pending_identity"))
            pending_sha256 = entry.get("pending_sha256")

            expected_resolved = entry.get("resolved")
            if expected_resolved and str(p.resolve()) != expected_resolved:
                raise ConcurrentEditError(
                    f"refusing to restore {p}: target path changed after OmaGuake modified it")

            if exp_after is not None:
                if current_expected != exp_after or (
                    exp_sha256 and _sha256_text(cur_content) != exp_sha256
                ):
                    raise ConcurrentEditError(
                        f"refusing to restore {p}: it changed after OmaGuake modified it")
                needs_restore = True
            else:
                # Incomplete journal (post-write flush failed or interrupted):
                # require either the exact pre-write identity (`exp_in`) or the
                # exact staged identity (`pending_identity`) persisted before
                # os.replace — never accept arbitrary files with matching bytes.
                if current_expected == exp_in:
                    needs_restore = (exp_in != exp_before)
                elif (
                    pending_id is not None
                    and current_expected == pending_id
                    and (not pending_sha256 or _sha256_text(cur_content) == pending_sha256)
                ):
                    needs_restore = True
                else:
                    raise ConcurrentEditError(
                        f"refusing to restore {p}: live file does not match the staged revision")

            if needs_restore:
                if entry["existed"] is False:
                    _atomic_unlink_if_matches(p.resolve(), current_expected)
                else:
                    if entry.get("prev_content") is not None:
                        restore_content = entry["prev_content"]
                    else:
                        bak = Path(entry["backup"]) if entry.get("backup") else None
                        if bak is None or not bak.exists() or bak.is_symlink():
                            raise RuntimeError(f"backup {bak} is missing or unsafe")
                        restore_content = _read_nofollow_text(bak)
                    atomic_write(p, restore_content, current_expected)

            for bak_str in entry.get("cleanup_backups", []):
                if not bak_str:
                    continue
                bp = Path(bak_str)
                try:
                    if not bp.is_symlink():
                        os.unlink(bp)
                except OSError:
                    pass
            if needs_restore:
                restored.append(str(p))
        except ConcurrentEditError as e:
            failed.append({"path": str(p), "error": str(e)})
            mismatch_files.append(str(p))
            remaining_files[res_key] = entry
        except Exception as e:
            failed.append({"path": str(p), "error": str(e)})
            non_mismatch_failed.append(str(p))
            remaining_files[res_key] = entry

    if failed:
        new_state = {
            "files": remaining_files,
            "gestures_updated_paths": state.get("gestures_updated_paths", []),
        }
        try:
            _save_restore_state(new_state)
        except Exception as e:
            warn("could not update restore state", e)
        err_msg = "; ".join(f"{Path(item['path']).name}: {item['error']}" for item in failed)
        return {
            "success": False,
            "journal_mismatch": bool(mismatch_files),
            "mismatch_files": mismatch_files,
            "restored": restored,
            "failed": failed,
            "can_restore": bool(non_mismatch_failed),
            "can_discard_recovery": True,
            "reload_ok": False,
            "error": err_msg,
        }

    try:
        _clear_restore_state()
    except Exception as e:
        warn("could not clear restore state", e)

    reload_ok, reload_err = _run_hyprctl_reload()
    if not reload_ok:
        return {
            "success": False,
            "files_restored": True,
            "restored": restored,
            "failed": [],
            "reload_ok": False,
            "error": f"Files restored, but Hyprland reload failed: {reload_err}",
        }

    return {
        "success": True,
        "restored": restored,
        "reload_ok": True,
        "message": "Previous configuration restored.",
    }


@_with_state_lock
def discard_recovery():
    """Explicit user recovery decision: discard the pending recovery journal
    and keep the current configuration files on disk as-is."""
    try:
        _clear_restore_state()
    except Exception as e:
        return {
            "success": False,
            "pending_restore": True,
            "error": f"Could not discard recovery record; recovery is still pending: {e}",
        }
    if _has_pending_restore():
        return {
            "success": False,
            "pending_restore": True,
            "error": f"Recovery record ({RESTORE_STATE_FILE}) is still present; recovery is still pending.",
        }
    return {"success": True, "pending_restore": False, "message": "Recovery record discarded."}


def _strip_own_block_text(content):
    """Remove OmaGuake's managed block from bindings.lua text cleanly."""
    if not OWN_BLOCK.search(content):
        return content
    cleaned = OWN_BLOCK.sub("", content).rstrip()
    return (cleaned + "\n") if cleaned else ""


@_with_state_lock
def uninstall_configuration():
    """Restore Hyprland configs modified by OmaGuake before plugin removal.

    If an interrupted recovery journal is still pending, restores it first.
    Otherwise restores all user gestures disabled by OmaGuake across active
    Hyprland configs, removes the OmaGuake block from bindings.lua, and
    reloads Hyprland cleanly inside a crash-safe recovery transaction.
    """
    try:
        pending = _load_restore_state()
    except Exception as e:
        return {
            "success": False,
            "error": f"Could not inspect recovery record ({RESTORE_STATE_FILE}): {e}",
        }
    if pending and pending.get("files"):
        rest = restore_configuration()
        if not rest.get("success") and not rest.get("files_restored"):
            return {
                "success": False,
                "error": rest.get("error") or "Could not restore pending configuration before uninstall.",
                "restore_result": rest,
            }

    planned = []
    failed = []
    seen_resolved = set()
    candidates = list(_iter_hypr_config_files())
    if BINDINGS_LUA.exists():
        candidates.append(BINDINGS_LUA)
    bindings_resolved = str(BINDINGS_LUA.resolve()) if BINDINGS_LUA.exists() else None

    for p in candidates:
        if not p.exists():
            continue
        resolved = str(p.resolve())
        if resolved in seen_resolved:
            continue
        seen_resolved.add(resolved)
        try:
            content, expected = read_stable(Path(resolved))
            if str(p.resolve()) != resolved:
                raise ConcurrentEditError(f"refusing to read {p}: target path changed")
            next_content = _restore_disabled_gestures_in_text(content)
            if resolved == bindings_resolved:
                next_content = _strip_own_block_text(next_content)
            if next_content != content:
                planned.append({
                    "path": p,
                    "resolved": resolved,
                    "content": content,
                    "expected": expected,
                    "new_content": next_content,
                })
        except Exception as e:
            failed.append({"path": str(p), "error": str(e)})

    if failed and not planned:
        return {
            "success": False,
            "error": "; ".join(f"{Path(item['path']).name}: {item['error']}" for item in failed),
            "failed": failed,
        }

    files = {
        item["resolved"]: {
            "path": str(item["path"]),
            "resolved": item["resolved"],
            "existed": True,
            "prev_content": item["content"],
            "expected_before": _identity_to_json(item["expected"]),
            "expected_in": _identity_to_json(item["expected"]),
            "pending_identity": None,
            "pending_sha256": None,
            "expected_after": None,
            "expected_sha256": None,
            "cleanup_backups": [],
        }
        for item in planned
    }

    if files:
        try:
            _save_restore_state({"files": files, "gestures_updated_paths": []})
        except Exception as e:
            return {
                "success": False,
                "error": f"Could not save recovery record before uninstall cleanup: {e}",
            }

    updated = []
    for item in planned:
        p = item["path"]
        resolved = item["resolved"]
        entry = files[resolved]
        new_content = item["new_content"]

        def _on_staged(staged_id, _entry=entry, _txt=new_content):
            _entry["pending_identity"] = _identity_to_json(staged_id)
            _entry["pending_sha256"] = _sha256_text(_txt)
            _save_restore_state({"files": files, "gestures_updated_paths": updated})

        try:
            id_after = atomic_write(p, new_content, item["expected"], on_staged=_on_staged)
            entry["expected_after"] = _identity_to_json(id_after)
            entry["expected_sha256"] = _sha256_text(new_content)
            entry["pending_identity"] = None
            entry["pending_sha256"] = None
            updated.append(str(p))
            _save_restore_state({"files": files, "gestures_updated_paths": updated})
        except Exception as e:
            failed.append({"path": str(p), "error": str(e)})

    reload_ok, reload_err = (True, "")
    if updated:
        reload_ok, reload_err = _run_hyprctl_reload()
        if not reload_ok:
            warn(f"hyprctl reload failed during uninstall: {reload_err}")

    if failed or not reload_ok:
        if not updated:
            try:
                _clear_restore_state()
            except Exception:
                pass
        errs = [f"{Path(item['path']).name}: {item['error']}" for item in failed]
        if not reload_ok:
            errs.append(f"Hyprland reload failed: {reload_err}")
        return {
            "success": False,
            "partial": bool(updated),
            "updated": updated,
            "failed": failed,
            "reload_ok": reload_ok,
            "can_restore": bool(updated),
            "error": " ".join(errs),
        }

    try:
        _clear_restore_state()
    except Exception as e:
        return {
            "success": False,
            "partial": True,
            "updated": updated,
            "reload_ok": True,
            "can_restore": bool(updated),
            "error": f"Cleaned configs, but could not clear recovery record: {e}",
        }

    return {
        "success": True,
        "updated": updated,
        "reload_ok": True,
        "message": "OmaGuake bindings removed and previously disabled user gestures restored.",
    }

if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(json.dumps({"error": "No action specified"}))
        sys.exit(1)
        
    action = sys.argv[1]
    if action == "status":
        print(json.dumps(get_current_omaguake_status()))
    elif action == "check-key":
        chord = sys.argv[2] if len(sys.argv) > 2 else ""
        res = check_key_conflict(chord)
        if res.get("conflict"):
            res["suggestions"] = find_free_suggestions(chord)
        print(json.dumps(res))
    elif action == "check-gesture":
        f_count = int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2].isdigit() else 3
        print(json.dumps(check_gesture_conflict(f_count)))
    elif action == "apply":
        chord = sys.argv[2] if len(sys.argv) > 2 else ""
        if chord.lower() in ["none", '""', "''"]:
            chord = ""
        enable_gest = False
        if len(sys.argv) > 3:
            enable_gest = sys.argv[3].lower() in ["1", "true", "yes"]
        f_count = 3
        if len(sys.argv) > 4 and sys.argv[4].isdigit():
            f_count = int(sys.argv[4])
        unbind_key = False
        if len(sys.argv) > 5:
            unbind_key = sys.argv[5].lower() in ["1", "true", "yes"]
        disable_gest = False
        if len(sys.argv) > 6:
            disable_gest = sys.argv[6].lower() in ["1", "true", "yes"]
        is_retry = False
        if len(sys.argv) > 7:
            is_retry = sys.argv[7].lower() in ["1", "true", "yes"]
        approved_gest_files = None
        if len(sys.argv) > 8 and sys.argv[8].strip():
            try:
                approved_gest_files = json.loads(sys.argv[8])
            except Exception:
                approved_gest_files = object()
        res = apply_configuration(
            chord,
            enable_gest,
            f_count,
            unbind_key=unbind_key,
            disable_gestures=disable_gest,
            retry=is_retry,
            approved_gesture_files=approved_gest_files,
        )
        print(json.dumps(res))
        if not res.get("success"):
            sys.exit(1)
    elif action == "uninstall":
        res = uninstall_configuration()
        print(json.dumps(res))
        if not res.get("success"):
            sys.exit(1)
    elif action == "restore":
        res = restore_configuration()
        print(json.dumps(res))
        if not res.get("success"):
            sys.exit(1)
    elif action == "discard-recovery":
        res = discard_recovery()
        print(json.dumps(res))
        if not res.get("success"):
            sys.exit(1)
    elif action == "ensure-blur":
        res = ensure_blur_rule()
        print(json.dumps(res))
        if not res.get("success"):
            sys.exit(1)
    else:
        print(json.dumps({"error": f"Unknown action: {action}"}))
        sys.exit(1)
