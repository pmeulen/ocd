#!/usr/bin/env python3
"""Run a command with a pseudo terminal as stdin/stdout/stderr, feeding it input.

usage: pty_run.py <input> <command> [args...]
<input> is typed into the terminal (use \n for enter). The terminal output is copied to
stdout with CRs removed, and the exit status is the command's.
"""
import os, pty, sys

data = sys.argv[1].encode().decode("unicode_escape").encode()
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])
os.write(fd, data)  # the tty buffers it until the command reads
out = b""
while True:
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
_, status = os.waitpid(pid, 0)
sys.stdout.write(out.replace(b"\r", b"").decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(status))
