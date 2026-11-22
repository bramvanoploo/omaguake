#!/usr/bin/env python3
# OSC 52 relay: runs a shell in a PTY, watches its output for OSC 52
# clipboard sequences (the escape TUIs like strata use for "copy"), applies
# them with the system clipboard tool, and strips them from the stream.
# Everything else passes through untouched, so ssh -> remote TUI copies
# land on the local clipboard even though qmltermwidget/tmux ignore OSC 52.

import base64
import fcntl
import json
import os
import pty
import re
import select
import selectors
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import time
import tty
import termios

CLI = b"\x1b]52;"  # OSC 52 introducer
# First byte outside the OSC 52 payload alphabet (which includes the BEL/ESC
# of a terminator): the payload scan resumes there. One regex pass replaces
# the per-byte loop so a streamed payload costs O(new bytes), not O(held).
PAYLOAD_STOP = re.compile(rb"[^A-Za-z0-9+/=?]")
MAX_PAYLOAD = 1 << 20  # 1 MiB sanity cap per sequence (write)
MAX_READ_BYTES = 64 * 1024  # 64 KiB cap per clipboard-read query response (output limit)
READ_TIMEOUT = 1.0  # 1.0s timeout for paste command execution (time limit)
COPY_TIMEOUT = 2.0  # 2.0s timeout for copy command execution
MIN_READ_INTERVAL = 1.0  # Rate limit: minimum seconds between permitted reads (time limit)
MAX_IDLE_SECONDS = 30.0  # Require user activity within 30s for permitted read
EXIT_DRAIN_QUIET = 0.25  # Post-shell-exit drain: stop after this long with no PTY output
EXIT_DRAIN_TIMEOUT = 2.0  # Post-shell-exit drain: hard wall-clock cap (idle or not)


def echo_ctl_form(data):
    """ECHOCTL mapping the PTY line discipline applies when echoing input:
    control char c (0 < c < 0x20) echoes as '^' + chr(c + 64)."""
    out = bytearray()
    for c in data:
        if 0 < c < 0x20:
            out += bytes((0x5E, c + 64))
        else:
            out.append(c)
    return bytes(out)


def clip_cmds(allow_read=False):
    copy_env = os.environ.get("OMAGUAKE_CLIP_COPY")
    if copy_env:
        copy = shlex.split(copy_env)
    elif shutil.which("wl-copy"):
        copy = ["wl-copy"]
    elif shutil.which("xclip"):
        copy = ["xclip", "-selection", "clipboard"]
    else:
        copy = ["cat"]

    # Security: clipboard reading is rejected by default.
    # copy-to-clipboard support must not grant clipboard-read access.
    paste = None
    if allow_read:
        paste_env = os.environ.get("OMAGUAKE_CLIP_PASTE")
        if paste_env:
            paste = shlex.split(paste_env)
        elif shutil.which("wl-paste"):
            paste = ["wl-paste", "-n"]
        elif shutil.which("xclip"):
            paste = ["xclip", "-selection", "clipboard", "-o"]
    return copy, paste


def pane_state_path(argv_state=None):
    # Where the relay publishes the pane's real foreground command/cwd so
    # tmux's pane_current_command (which sees the relay, "python3") can be
    # overridden by session-manager.py for the tab title indicators.
    # tmux passes pane commands as argv, so argv wins over env.
    return argv_state or os.environ.get("OMAGUAKE_PANE_STATE")


def fg_info(master):
    """Foreground process group of the inner PTY -> (command, cwd)."""
    try:
        (pgrp,) = struct.unpack("i", fcntl.ioctl(master, termios.TIOCGPGRP, b"\0" * 4))
        if pgrp <= 0:
            return None
        with open(f"/proc/{pgrp}/comm", "rb") as f:
            comm = f.read().decode("utf-8", "replace").strip()
        cwd = os.readlink(f"/proc/{pgrp}/cwd")
        if not comm:
            return None
        return comm, cwd
    except (OSError, struct.error):
        return None


def write_state(path, info):
    try:
        d = os.path.dirname(path)
        os.makedirs(d, mode=0o700, exist_ok=True)
        tmp = f"{path}.tmp{os.getpid()}"
        fd = os.open(
            tmp,
            os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0),
            0o600,
        )
        with open(fd, "w", encoding="utf-8") as f:
            json.dump({"command": info[0], "cwd": info[1]}, f)
        os.replace(tmp, path)
    except OSError:
        pass


class Osc52Filter:
    """Incremental OSC 52 scanner: watches a byte stream for complete
    OSC 52 sequences, releases everything outside them verbatim, and
    yields events for the sequences it strips.

    feed(data) returns (bytes_safe_to_emit, events); events are
    (params, payload) for a set, (params, None) for a clipboard query.
    Only the head of one in-progress sequence is ever held (params <=
    64 bytes per xterm's parameter limit, payload <= MAX_PAYLOAD) and
    the next feed() resumes the scan inside the held head, so each byte
    of pane output is scanned once: a peer streaming an unterminated
    OSC 52 sequence cannot grow a rescan buffer or stall the stream
    past the payload cap, at which point the sequence is released
    verbatim and scanning restarts.

    scan(buf) is the one-shot form: (out, remaining_buffer, events).
    """

    HEAD = 0  # holding a partial "\x1b]52;" introducer (<= len(CLI) - 1)
    PARAMS = 1  # introducer matched; holding the sequence head

    def __init__(self):
        self.held = bytearray()
        self.state = self.HEAD
        self.rpos = None  # validated payload scan position within held

    def feed(self, data):
        out = bytearray()
        events = []
        buf = self.held
        buf.extend(data)
        # A held head is bounded (partial introducer, <= 64 parameter
        # bytes per xterm's limit, or a payload capped at MAX_PAYLOAD),
        # and its payload scan resumes at rpos: validated bytes are
        # never rescanned, so each byte costs one regex hop over new
        # data, not a pass over the held head.
        resume = self.rpos
        self.rpos = None
        resumed = self.state == self.PARAMS and resume is not None
        i = 0
        while True:
            idx = buf.find(CLI, i)
            if idx < 0:
                keep = 0
                for k in range(len(CLI) - 1, 0, -1):
                    if buf.endswith(CLI[:k]):
                        keep = k
                        break
                out += buf[i:len(buf) - keep]
                self.held = buf[len(buf) - keep:] if keep else bytearray()
                self.state = self.HEAD
                return bytes(out), events
            out += buf[i:idx]
            # Parameters: printable (no ';' no ESC), terminated by ';'.
            j = k = idx + len(CLI)
            while k < len(buf) and 0x20 <= buf[k] < 0x7F and buf[k] != 0x3B:
                k += 1
            if k >= len(buf) and len(buf) - j < 64:
                self.held = buf[idx:]  # params incomplete
                self.state = self.PARAMS
                return bytes(out), events
            if k >= len(buf) or buf[k] != 0x3B:
                out += buf[idx:k]
                i = k
                continue  # not a real OSC 52: emit verbatim
            params = buf[j:k]
            p = k + 1
            e = p
            if resumed and idx == 0:
                e = max(p, resume)
                resumed = False
            term = 0
            malformed = False
            m = PAYLOAD_STOP.search(buf, e)
            if m is None:
                e = len(buf)
            else:
                e = m.start()
                c = buf[e]
                if c == 0x07:
                    term = 1
                elif c == 0x1B:
                    if e + 1 >= len(buf):
                        self.held = buf[idx:]  # ST incomplete
                        self.state = self.PARAMS
                        self.rpos = e - idx  # reprocess this ESC next feed
                        return bytes(out), events
                    if buf[e + 1] == 0x5C:
                        term = 2
                    else:
                        out += buf[idx:e]
                        i = e
                        malformed = True
                else:
                    out += buf[idx:e]
                    i = e
                    malformed = True
            if malformed:
                continue
            if term == 0:
                if e - p > MAX_PAYLOAD:
                    out += buf[idx:e]
                    i = e
                    continue
                self.held = buf[idx:]  # payload incomplete
                self.state = self.PARAMS
                self.rpos = e - idx
                return bytes(out), events
            payload = buf[p:e]
            if payload != b"?":
                events.append((params, payload))
            else:
                events.append((params, None))
            i = e + term

    def flush(self):
        """End of stream: release any held sequence head verbatim."""
        held, self.held = self.held, bytearray()
        self.state = self.HEAD
        self.rpos = None
        return bytes(held)

    @staticmethod
    def scan(buf):
        """One-shot scan for one-off callers/tests:
        (bytes_safe_to_emit, remaining_buffer, events)."""
        f = Osc52Filter()
        out, events = f.feed(buf)
        return out, f.flush(), events


class AltScreenGuard:
    """Neutralize unpaired alt-screen leaves in pane output.

    Leaving the alternate screen (ESC [ ? 47/1047/1049 l) performs a DECRC
    cursor restore, and any alt-screen enter earlier in the pane's output
    (e.g. a remote fish login probe wrapping its terminal queries in a
    ?1049h/?1049l pair) leaves that slot holding a position inside old
    output. On tmux the 1049 restore slot is separate from DECSC, so an
    unpaired leave - routine at ssh exit, since ssh client cleanup emits
    ?1049l unconditionally after dropping the connection (OpenSSH resets
    modes defensively; Omarchy's ssh wrapper likewise) - teleports the
    cursor into the middle of closed-session output and the next prompt
    prints on top of it. A DECSC pre-pin cannot help: tmux's 1049 leave
    ignores the DECSC slot.

    Reference behavior (xterm): a leave with no outstanding enter on the
    primary screen is ignored, and the enter/leave slots nest per mode
    (each leave pops the most recent enter). The guard emulates both:
    enters go on a small stack; a leave pops it (intended restore); a
    leave with an empty stack is dropped outright, taking its spurious
    DECRC with it. Unbalanced nesting happens in practice: a remote
    fish login probe arms ?1049h around its terminal queries and emits
    the matching ?1049l only when it receives the query responses
    (qmltermwidget/tmux do not answer them), so the probe's enter is
    still outstanding when ssh-exit cleanup leaves arrive.

    A leave preceded by the program's own DECSC (ESC 7) still passes
    through: that is terminfo-style save/restore where the DECRC is
    intended.

    Only pane process output passes through here (the relay is the pane's
    command wrapper), so the tracking matches what tmux will interpret.

    Memory/CPU bound: a partial sequence held across read() calls is
    capped (CSI_LIMIT for CSI parameters, STRING_LIMIT for string
    bodies). Past the cap the rest of the sequence streams through
    verbatim while its terminator is still tracked (in_csi/in_str), so
    body bytes stay inert and no growing buffer is ever prepended and
    rescanned: an unterminated CSI/OSC/DCS stream costs one pass per
    byte and bounded memory, not quadratic CPU and unbounded memory.
    A sequence large enough to stream can never be an alt-screen one
    we act on (those carry a parameter block of at most 64 bytes), so
    the decision quality is unchanged.
    """

    ENTER_MODES = (47, 1047, 1049)
    CSI_LIMIT = 1024  # real parameter blocks for our check are <= 64 bytes
    STRING_LIMIT = 64 * 1024  # a body past this streams instead of holding

    def __init__(self):
        self.stack = []  # alt modes entered and not yet left (cap ~16)
        self.saved_pending = False  # last DECSC (ESC 7) not yet consumed by DECRC
        self.pending = b""  # head of a sequence split across read() calls
        self.in_csi = False  # streaming past CSI_LIMIT: body released, end tracked
        self.in_str = False  # streaming past STRING_LIMIT: same for string bodies

    @staticmethod
    def _private_modes(params):
        if not params.startswith(b"?"):
            return ()
        modes = []
        for part in params[1:].split(b";"):
            if part.isdigit():
                modes.append(int(part))
        return modes

    def _stream(self, data, out):
        """While streaming an over-limit sequence, release its body bytes
        verbatim while tracking the end; return the remainder to parse."""
        n = len(data)
        k = 0
        while k < n:
            c = data[k]
            if self.in_csi:
                if 0x20 <= c <= 0x3F:  # parameter/intermediate byte
                    k += 1
                    continue
                out += data[:k + 1]  # final byte (or stray ESC) ends the CSI
                self.in_csi = False
                return data[k + 1:]
            # in_str: ended by BEL or ST (ESC \); a lone ESC is body bytes.
            if c == 0x07:
                out += data[:k + 1]
                self.in_str = False
                return data[k + 1:]
            if c == 0x1B:
                if k + 1 >= n:
                    out += data[:k]  # ESC may begin an ST: hold just it
                    self.pending = b"\x1b"
                    return b""
                if data[k + 1] == 0x5C:
                    out += data[:k + 2]
                    self.in_str = False
                    return data[k + 2:]
            k += 1
        out += data
        return b""

    def feed(self, data, flush=False):
        """Return bytes safe to emit now; hold any partial sequence."""
        data = self.pending + data
        self.pending = b""
        out = bytearray()
        if self.in_csi or self.in_str:
            data = self._stream(data, out)
            if not data:
                if flush:
                    out += self.pending  # e.g. a trailing ESC of a split ST
                    self.pending = b""
                return bytes(out)
        i, n = 0, len(data)
        while i < n:
            idx = data.find(b"\x1b", i)
            if idx < 0:
                out += data[i:]
                break
            out += data[i:idx]
            i = idx
            if i + 1 >= n:
                if flush:
                    out += data[i:]
                    break
                self.pending = data[i:]
                break
            c2 = data[i + 1]
            if c2 == 0x5B:  # ESC [ : CSI ... final
                k = i + 2
                while k < n and 0x20 <= data[k] <= 0x3F:  # params/intermediates
                    k += 1
                if k >= n:
                    if flush:
                        out += data[i:]
                        break
                    if len(data) - i > self.CSI_LIMIT:
                        # Over-limit unterminated CSI: release the head
                        # verbatim and stream the body with its end still
                        # tracked (a parameter block this big can never
                        # be an alt-screen sequence we would act on).
                        out += data[i:]
                        self.in_csi = True
                        break
                    self.pending = data[i:]
                    break
                final = data[k]
                seq = data[i:k + 1]
                if final in (0x68, 0x6C) and k - (i + 2) <= 64:
                    alt = [m for m in self._private_modes(data[i + 2:k]) if m in self.ENTER_MODES]
                    if alt:
                        if final == 0x68:  # set: enter alternate screen
                            self.stack.append(alt[-1])
                            if len(self.stack) > 16:
                                del self.stack[:-16]
                            self.saved_pending = False
                        elif self.stack:  # paired leave: intended
                            self.stack.pop()
                            self.saved_pending = False
                        elif not self.saved_pending:
                            # Unpaired leave with no live save: reference
                            # behavior on the primary screen is to ignore
                            # it, and tmux would run a stale DECRC. Drop.
                            i = k + 1
                            continue
                out += seq
                i = k + 1
            elif c2 in (0x5D, 0x50, 0x58, 0x5E, 0x5F):  # OSC/DCS/SOS/PM/APC string
                # Consume whole string so payload bytes are never mistaken
                # for escape sequence structure (tmux treats them the same).
                j = i + 2
                end = -1
                while j < n:
                    if data[j] == 0x07:
                        end = j + 1
                        break
                    if data[j] == 0x1B and j + 1 < n and data[j + 1] == 0x5C:
                        end = j + 2
                        break
                    j += 1
                if end < 0:
                    if flush:
                        out += data[i:]
                        break
                    if len(data) - i > self.STRING_LIMIT:
                        # Over-limit unterminated string: same as above -
                        # stream verbatim, keep the body inert, track the
                        # terminator, do not grow a rescan buffer.
                        out += data[i:]
                        self.in_str = True
                        break
                    self.pending = data[i:]
                    break
                out += data[i:end]
                i = end
            else:  # other single-char escape
                if c2 == 0x37:  # ESC 7 (DECSC): program saved current pos
                    self.saved_pending = True
                elif c2 == 0x38:  # ESC 8 (DECRC): consumed the save
                    self.saved_pending = False
                out += data[i:i + 2]
                i += 2
        return bytes(out)


def handle_event(
    params,
    payload,
    master,
    copy_cmd,
    paste_cmd=None,
    allow_read=False,
    last_read_state=None,
    last_key=0.0,
):
    """Handles an OSC 52 event.
    - Write (payload is bytes): decodes and applies to local clipboard via copy_cmd.
    - Read query (payload is None): REJECTED by default to prevent remote terminal output
      from reading local desktop clipboard contents. If explicitly permitted, applies
      output byte cap, command execution timeout, rate limits, and idle checks.
    """
    try:
        if payload is not None:
            if len(payload) > MAX_PAYLOAD:
                return None
            try:
                data = base64.b64decode(payload, validate=True)
            except Exception:
                return None
            if data and copy_cmd:
                try:
                    subprocess.run(copy_cmd, input=data, check=False, timeout=COPY_TIMEOUT)
                except (subprocess.SubprocessError, OSError):
                    pass
            return None

        # Clipboard query (read) request:
        # Security: reject by default. Remote terminal output must not read
        # local desktop clipboard contents without an explicit user paste action.
        if not allow_read or not paste_cmd:
            return None

        now = time.monotonic()
        # Rate limit check (minimum interval between permitted reads)
        if last_read_state is not None:
            last_time = last_read_state.get("time", 0.0)
            if now - last_time < MIN_READ_INTERVAL:
                return None

        # User activity check (must have typed within MAX_IDLE_SECONDS)
        if last_key > 0 and (now - last_key) > MAX_IDLE_SECONDS:
            return None

        # Validate params to prevent escape sequence injection (only allow safe characters)
        safe_params = bytearray()
        for b in params:
            if (0x30 <= b <= 0x39) or (0x41 <= b <= 0x5A) or (0x61 <= b <= 0x7A) or b in b"+-":
                safe_params.append(b)
            if len(safe_params) >= 16:
                break
        valid_params = bytes(safe_params) if safe_params else b"c"

        try:
            cp = subprocess.run(
                paste_cmd,
                capture_output=True,
                check=False,
                timeout=READ_TIMEOUT,
            )
            stdout = cp.stdout or b""
        except (subprocess.SubprocessError, OSError):
            return None

        # Output limit: enforce max byte cap
        stdout = stdout[:MAX_READ_BYTES]

        if last_read_state is not None:
            last_read_state["time"] = now

        b64 = base64.b64encode(stdout)
        resp = b"\x1b]52;" + valid_params + b";" + b64 + b"\x07"

        # Disable ECHO around the write; the relay also strips the exact
        # response bytes if the PTY echoes them anyway (race/tcsetattr
        # failure), so the response never leaks into the app's output.
        echo_off = False
        attrs = None
        try:
            attrs = termios.tcgetattr(master)
            attrs[3] &= ~termios.ECHO
            termios.tcsetattr(master, termios.TCSANOW, attrs)
            echo_off = True
        except termios.error:
            echo_off = False

        try:
            os.write(master, resp)
        finally:
            if echo_off and attrs is not None:
                try:
                    attrs[3] |= termios.ECHO
                    termios.tcsetattr(master, termios.TCSANOW, attrs)
                except termios.error:
                    pass
        return resp
    except Exception:
        pass
    return None


def main():
    argv_state = None
    allow_read = os.environ.get("OMAGUAKE_CLIP_ALLOW_READ", "").strip().lower() in (
        "1",
        "true",
        "yes",
        "on",
    )
    args = sys.argv[1:]
    # Leading options (tmux passes pane commands as per-pane argv):
    while args and args[0].startswith("--"):
        if args[0] == "--state":
            if len(args) < 2:
                sys.stderr.write("usage: osc52-relay.py [--state PATH] [--allow-read] shell [args...]\n")
                sys.exit(2)
            argv_state = args[1]
            args = args[2:]
        elif args[0] == "--allow-read":
            allow_read = True
            args = args[1:]
        elif args[0] in ("--no-read", "--no-allow-read"):
            allow_read = False
            args = args[1:]
        elif args[0] == "--":
            args = args[1:]
            break
        else:
            break
    if len(args) < 1:
        sys.stderr.write("usage: osc52-relay.py [--state PATH] [--allow-read] shell [args...]\n")
        sys.exit(2)
    argv = args
    copy_cmd, paste_cmd = clip_cmds(allow_read)
    read_state = {"time": 0.0}

    try:
        winsize = fcntl.ioctl(0, termios.TIOCGWINSZ, b"\0" * 8)
    except OSError:
        winsize = struct.pack("HHHH", 24, 80, 0, 0)

    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, winsize)

    try:
        pid = os.fork()
    except OSError:
        sys.stderr.write("osc52-relay: fork failed\n")
        sys.exit(1)
    if pid == 0:
        os.close(master)
        try:
            os.setsid()
            fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
            for fd in (0, 1, 2):
                os.dup2(slave, fd)
            if slave > 2:
                os.close(slave)
            os.execvp(argv[0], argv)
        except OSError:
            os._exit(127)

    os.close(slave)
    try:
        tty.setraw(0)
    except termios.error:
        pass

    def on_winch(signum, frame):
        try:
            ws = fcntl.ioctl(0, termios.TIOCGWINSZ, b"\0" * 8)
            fcntl.ioctl(master, termios.TIOCSWINSZ, ws)
        except OSError:
            pass

    def forward(signum, frame):
        try:
            os.killpg(pid, signum)
        except OSError:
            pass

    signal.signal(signal.SIGWINCH, on_winch)
    for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP, signal.SIGQUIT):
        signal.signal(s, forward)

    sel = selectors.DefaultSelector()
    sel.register(0, selectors.EVENT_READ)
    sel.register(master, selectors.EVENT_READ)

    osc52 = Osc52Filter()
    guard = AltScreenGuard()
    pending_echo = b""
    status = 0
    done = False
    state_path = pane_state_path(argv_state)
    last_state = None
    timeout = 1.0
    last_key = 0.0
    while not done:
        for key, _ in sel.select(timeout):
            fd = key.fd
            if fd == 0:
                try:
                    data = os.read(0, 65536)
                except OSError:
                    data = b""
                if data:
                    os.write(master, data)
                    last_key = time.monotonic()
                else:
                    sel.unregister(0)
                continue
            try:
                data = os.read(master, 65536)
            except OSError:
                data = b""
            if not data:
                done = True
                break
            # Drop our own clipboard-query response if the PTY echoed it,
            # in raw form or in the ECHOCTL-mapped form the line discipline
            # produces (control chars echo as '^X').
            if pending_echo:
                for pe in (pending_echo, echo_ctl_form(pending_echo)):
                    if data.startswith(pe):
                        data = data[len(pe):]
                        break
                pending_echo = b""
            out, events = osc52.feed(data)
            out = guard.feed(out)
            if out:
                os.write(1, out)
            for params, payload in events:
                resp = handle_event(
                    params,
                    payload,
                    master,
                    copy_cmd,
                    paste_cmd,
                    allow_read=allow_read,
                    last_read_state=read_state,
                    last_key=last_key,
                )
                if resp:
                    pending_echo = resp
        # Publish the pane's real foreground command/cwd (tmux sees the relay
        # as python3, so session-manager.py reads this file instead). Poll
        # faster right after keypresses so titles update promptly on Enter.
        if state_path:
            info = fg_info(master)
            if info:
                if info != last_state:
                    write_state(state_path, info)
                    last_state = info
                timeout = 0.25 if time.monotonic() - last_key < 2.0 else 1.0
        p, st = os.waitpid(pid, os.WNOHANG)
        if p:
            # Shell exited: drain what the PTY still holds so trailing
            # output (e.g. an OSC 52 copy issued right before exit) still
            # applies, but BOUNDED. A descendant that inherited the slave
            # fd (daemonized job, nohup'd process) keeps EOF from ever
            # arriving, so never block in read() and never buffer the
            # remainder: forward incrementally through the filters and
            # stop at EOF, after a quiet gap, or at the deadline. A silent
            # holder cannot hang the exit; a chatty one cannot grow memory
            # or hold the session open past the drain cap.
            sel.unregister(master)
            deadline = time.monotonic() + EXIT_DRAIN_TIMEOUT
            while True:
                budget = deadline - time.monotonic()
                if budget <= 0:
                    break
                if not select.select([master], [], [], min(EXIT_DRAIN_QUIET, budget))[0]:
                    break
                try:
                    data = os.read(master, 65536)
                except OSError:
                    break
                if not data:
                    break
                o, ev = osc52.feed(data)
                o = guard.feed(o)
                if o:
                    os.write(1, o)
                for params, payload in ev:
                    # Each event can spawn a copy_cmd subprocess of up to
                    # COPY_TIMEOUT seconds: a chunk full of OSC 52 sets
                    # would blow past the drain cap, so re-check the
                    # deadline per event.
                    if time.monotonic() > deadline:
                        break
                    handle_event(
                        params,
                        payload,
                        master,
                        copy_cmd,
                        paste_cmd,
                        allow_read=allow_read,
                        last_read_state=read_state,
                        last_key=last_key,
                    )
            done = True
            status = os.WEXITSTATUS(st) if os.WIFEXITED(st) else 128 + os.WTERMSIG(st)

    if state_path:
        try:
            os.unlink(state_path)
        except OSError:
            pass
    # Release the filter tails so a trailing OSC 52 head and any held
    # partial sequence go out verbatim, in stream order: feed the osc52
    # tail through the guard so a held alt-screen prefix still precedes it.
    tail = guard.feed(osc52.flush()) + guard.feed(b"", flush=True)
    if tail:
        os.write(1, tail)
    sys.exit(status)


if __name__ == "__main__":
    main()
