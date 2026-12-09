"""PTY helper for modular-context. Wraps zsh in a real PTY with resize support.

MC_TERM_CMD (optional): exec this command instead of an interactive shell —
still through a login shell so PATH resolves (claude lives in npm-global), but
`exec` replaces zsh, so the user never sees a shell prompt or typed commands.

Teardown: when the host closes the terminal (SIGTERM/SIGHUP/SIGINT, stdin EOF)
or the helper is orphaned (parent died → reparented to launchd), the WHOLE
terminal session is killed — not just the shell. An interactive zsh runs each
foreground job (e.g. `claude`) in its own process group, so signalling only the
shell's pid or group leaves claude running forever with no tab attached.
"""
import os, select, signal, struct, fcntl, termios, pty, subprocess, time

STOP_SIGNALS = (signal.SIGTERM, signal.SIGHUP, signal.SIGINT)
ORPHAN_CHECK_S = 5.0
GRACE_S = 2.0


class _Stop(Exception):
    pass


def _on_stop(signum, frame):
    raise _Stop()


def _process_table():
    """{ppid: [pid, ...]} and the list of all pids, from ps."""
    out = subprocess.run(["/bin/ps", "-Ao", "pid=,ppid="],
                         capture_output=True, text=True, timeout=3).stdout
    children, pids = {}, []
    for line in out.splitlines():
        parts = line.split()
        if len(parts) != 2:
            continue
        try:
            p, pp = int(parts[0]), int(parts[1])
        except ValueError:
            continue
        pids.append(p)
        children.setdefault(pp, []).append(p)
    return children, pids


def _session_pids(root):
    """Every process of the terminal: members of the PTY session (sid == root,
    set by setsid() in the child) plus all descendants of root (catches
    children that called setsid() themselves)."""
    me = os.getpid()
    found = {root}
    try:
        children, pids = _process_table()
    except Exception:
        return found
    for p in pids:
        if p == me:
            continue
        try:
            if os.getsid(p) == root:
                found.add(p)
        except OSError:
            pass
    stack = [root]
    while stack:
        for c in children.get(stack.pop(), []):
            if c != me and c not in found:
                found.add(c)
                stack.append(c)
    return found


def _signal_all(pids, sig):
    for p in pids:
        try:
            os.kill(p, sig)
        except OSError:
            pass


def _reap(pid):
    try:
        os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        pass


def _alive(p):
    try:
        os.kill(p, 0)
        return True
    except ProcessLookupError:
        return False
    except OSError:
        return True


def _kill_session(root):
    """HUP+TERM the whole session, give it GRACE_S to exit, then KILL what's
    left (claude does not always exit on TERM)."""
    targets = _session_pids(root)
    _signal_all(targets, signal.SIGHUP)
    _signal_all(targets, signal.SIGTERM)
    deadline = time.monotonic() + GRACE_S
    while time.monotonic() < deadline:
        _reap(root)
        if not any(_alive(p) for p in targets):
            return
        time.sleep(0.1)
    targets |= _session_pids(root)  # pick up anything spawned meanwhile
    _signal_all(targets, signal.SIGKILL)
    time.sleep(0.1)
    _reap(root)


def main():
    cols = int(os.environ.get("MC_TERM_COLS", "80"))
    rows = int(os.environ.get("MC_TERM_ROWS", "24"))
    master, slave = pty.openpty()
    fcntl.ioctl(master, termios.TIOCSWINSZ,
                struct.pack("HHHH", rows, cols, 0, 0))
    pid = os.fork()
    if pid == 0:
        os.close(master)
        os.setsid()
        fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
        os.dup2(slave, 0)
        os.dup2(slave, 1)
        os.dup2(slave, 2)
        if slave > 2:
            os.close(slave)
        cmd = os.environ.get("MC_TERM_CMD")
        if cmd:
            os.execvp("/bin/zsh", ["/bin/zsh", "-lc", "exec " + cmd])
        else:
            os.execvp("/bin/zsh", ["/bin/zsh", "-i", "-l"])
    os.close(slave)
    # Default SIGTERM would kill this helper instantly and skip teardown —
    # which is exactly how sessions leaked. Turn stop signals into an exception.
    for sig in STOP_SIGNALS:
        signal.signal(sig, _on_stop)

    def resize(c, r):
        fcntl.ioctl(master, termios.TIOCSWINSZ,
                    struct.pack("HHHH", r, c, 0, 0))
        os.kill(pid, signal.SIGWINCH)
    buf = b""
    SEQ_START = b"\x1b]R;"
    SEQ_END = b"\x07"
    try:
        while True:
            rlist, _, _ = select.select([0, master], [], [], ORPHAN_CHECK_S)
            if not rlist:
                if os.getppid() == 1:  # host died without closing our stdin
                    break
                continue
            if 0 in rlist:
                data = os.read(0, 4096)
                if not data:
                    break
                buf += data
                while SEQ_START in buf:
                    idx = buf.index(SEQ_START)
                    end = buf.find(SEQ_END, idx)
                    if end < 0:
                        if idx > 0:
                            os.write(master, buf[:idx])
                        buf = buf[idx:]
                        break
                    if idx > 0:
                        os.write(master, buf[:idx])
                    seq = buf[idx + len(SEQ_START):end]
                    buf = buf[end + 1:]
                    try:
                        parts = seq.split(b";")
                        if len(parts) == 2:
                            resize(int(parts[0]), int(parts[1]))
                    except (ValueError, IndexError):
                        pass
                else:
                    if buf:
                        os.write(master, buf)
                        buf = b""
            if master in rlist:
                try:
                    data = os.read(master, 4096)
                    if not data:
                        break
                    os.write(1, data)
                except OSError:
                    break
    except (_Stop, Exception):
        pass
    for sig in STOP_SIGNALS:
        signal.signal(sig, signal.SIG_IGN)  # don't let a second TERM abort teardown
    try:
        _kill_session(pid)
    finally:
        try:
            os.close(master)
        except OSError:
            pass

if __name__ == "__main__":
    main()
