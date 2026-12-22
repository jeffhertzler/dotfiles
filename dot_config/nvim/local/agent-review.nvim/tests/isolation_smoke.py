#!/usr/bin/env python3
"""Exercise the sandboxed developer launcher in its own PTY, not editor RPC."""
import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import tempfile
import termios
import time

plugin = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix="agent-review-interactive-") as temporary:
    root = Path(temporary)
    source = root / "sample.lua"
    source.write_text("header\nlocal value = 200\ntarget line\nfooter\n")
    result = root / "result.txt"
    env = os.environ.copy()
    env.update({
        "AGENT_REVIEW_EXPECTED_GH_CONFIG": env.get("GH_CONFIG_DIR", str(Path(env.get("XDG_CONFIG_HOME", str(Path.home() / ".config"))) / "gh")),
        "AGENT_REVIEW_DEV_HOME": str(root / "profile"),
        "AGENT_REVIEW_ISOLATION_RESULT": str(result),
        "TERM": "xterm-256color",
        # Deliberately inherit poison markers: the launcher must remove them.
        "NVIM": "/invalid/live-editor",
        "NVIM_SERVER": "/invalid/live-editor",
        "NVIM_AGENT_REVIEW_STATE": "/invalid/live-annotations.json",
        "PI_FEEDBACK_CATALOG": "/invalid/live-catalogue.json",
        "PI_FEEDBACK_METADATA": "/invalid/live-metadata.json",
        "PI_SESSION_ID": "not-a-disposable-session",
    })
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
    command = [str(plugin / "dev.sh"), str(source),
               "+lua dofile([[" + str(plugin / "tests/isolation_smoke.lua") + "]])"]
    process = subprocess.Popen(command, env=env, stdin=slave, stdout=slave, stderr=slave)
    os.close(slave)
    output = bytearray()
    deadline = time.monotonic() + 25
    try:
        while time.monotonic() < deadline and process.poll() is None:
            if select.select([master], [], [], 0.1)[0]:
                try:
                    chunk = os.read(master, 65536)
                    output.extend(chunk)
                    # Minimal terminal replies avoid Neovim startup warnings
                    # and hit-enter prompts in this deliberately bare PTY.
                    if b"\x1b]11;?" in chunk:
                        os.write(master, b"\x1b]11;rgb:1414/1616/1b1b\x07")
                    if b"\x1b[5n" in chunk:
                        os.write(master, b"\x1b[0n")
                except OSError:
                    break
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=5)
        assert process.returncode == 0, result.read_text() if result.exists() else output.decode(errors="replace")[-8000:]
        assert result.read_text().strip() == "interactive isolation, picker and thread viewer passed"
        print(result.read_text().strip())
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        os.close(master)
