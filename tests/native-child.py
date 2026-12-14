#!/usr/bin/env python3
"""Exercise the production process relay with a disposable launch service."""

import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import time

RELAY = Path(__file__).resolve().parents[1] / "lib/child-launch.py"


def wait_for(condition, timeout=5):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if condition():
            return
        time.sleep(0.02)
    raise AssertionError("Timed out waiting for the managed child")


with tempfile.TemporaryDirectory(prefix="tw-test-") as directory:
    root = Path(directory)
    launcher = root / "launcher"
    launcher.write_text(
        f"#!{sys.executable}\n"
        "import runpy, sys\n"
        f"lib = runpy.run_path({str(RELAY)!r})\n"
        f"lib['worker'].__globals__['RUNTIME'] = {directory!r}\n"
        "if sys.argv[2] == 'rejected.desktop':\n"
        "    sys.exit(1)\n"
        "sys.exit(lib['worker'](*sys.argv[3:6], sys.argv[6:]))\n"
    )
    launcher.chmod(0o700)
    program = (
        "import runpy, sys; "
        f"f = runpy.run_path({str(RELAY)!r})['caller']; "
        f"f.__globals__['RUNTIME'] = {directory!r}; "
        f"sys.exit(f({str(launcher)!r}, *sys.argv[1:3], sys.argv[3:]))"
    )

    def command(source, policy="child.desktop", executable=sys.executable):
        return [sys.executable, "-c", program, policy, executable, "-c", source]

    result = subprocess.run(command("import os; print(os.getcwd()); print(input()); raise SystemExit(23)"),
                            input="relay\n", text=True, capture_output=True, cwd=root, timeout=8)
    assert result.returncode == 23 and result.stdout.splitlines() == [directory, "relay"], result

    first = subprocess.Popen(command("import time; time.sleep(30)"))
    second = subprocess.Popen(command("import time; time.sleep(30)"))
    try:
        time.sleep(0.15)
        assert first.poll() is None and second.poll() is None
        assert subprocess.run(command("pass"), timeout=5).returncode == 0
    finally:
        for process in (first, second):
            process.terminate()
            process.wait(timeout=5)

    result = subprocess.run(command("pass", executable="/missing"), timeout=5)
    assert result.returncode == 126
    rejected = subprocess.run(command("raise AssertionError", policy="rejected.desktop"),
                              capture_output=True, timeout=5)
    assert rejected.returncode != 0 and b"route or launcher was unavailable" in rejected.stderr

    # Do not let a child inherit a caller's already-connected IP socket.
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        result = subprocess.run(command("pass"), stdin=sock, timeout=5)
        assert result.returncode == 126
    sock, other = socket.socketpair()
    with sock, other:
        other.sendall(b"unix stream\n")
        result = subprocess.run(command("print(input())"), stdin=sock, capture_output=True, timeout=5)
        assert result.returncode == 0 and result.stdout == b"unix stream\n"

    for sig in (signal.SIGTERM, signal.SIGKILL):
        pid_file = root / f"pid-{sig}"
        child_command = command(
            f"import os, pathlib, time; pathlib.Path({str(pid_file)!r}).write_text(str(os.getpid())); time.sleep(30)"
        )
        with subprocess.Popen(child_command) as proxy:
            wait_for(pid_file.exists)
            pid = int(pid_file.read_text())
            proxy.send_signal(sig)
            proxy.wait(timeout=5)
            wait_for(lambda: not Path(f"/proc/{pid}").exists())

    # Crash the calling parent while its child is alive.
    pid_file = root / "orphan-pid"
    child_command = command(
        f"import os, pathlib, time; pathlib.Path({str(pid_file)!r}).write_text(str(os.getpid())); time.sleep(30)"
    )
    parent = subprocess.Popen([sys.executable, "-c",
                               f"import subprocess; subprocess.run({child_command!r})"])
    wait_for(pid_file.exists)
    child_pid = int(pid_file.read_text())
    parent.kill()
    parent.wait(timeout=5)
    wait_for(lambda: not Path(f"/proc/{child_pid}").exists())
    assert not list(root.glob("tunwisp-child-*"))

print("Child relay preserved streams, cwd, and exit status, rejected socket descriptors and failures, and reaped children.")
