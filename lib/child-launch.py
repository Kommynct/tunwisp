"""Relay a configured native child through the regular Tunwisp launcher."""

import array
import contextlib
import os
import secrets
import select
import signal
import socket
import stat
import struct
import subprocess
import sys


class LaunchError(Exception):
    pass


SIGNALS = (signal.SIGHUP, signal.SIGINT, signal.SIGTERM)
INT_SIZE = array.array("i").itemsize
RUNTIME = f"/run/user/{os.getuid()}"


def peer(connection):
    credentials = connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
    return struct.unpack("3i", credentials)[:2]


def caller(client, desktop_id, executable, arguments):
    parent = os.getppid()
    with contextlib.ExitStack() as resources:
        parent_fd = os.pidfd_open(parent)
        resources.callback(os.close, parent_fd)
        control, signals = socket.socketpair(type=socket.SOCK_DGRAM)
        resources.enter_context(control)
        resources.enter_context(signals)
        signals.setblocking(False)
        signal.set_wakeup_fd(signals.fileno())
        resources.callback(signal.set_wakeup_fd, -1)
        for sig in SIGNALS:
            signal.signal(sig, lambda *_: None)
        if os.getppid() != parent or parent <= 1:
            return 1
        address = f"{RUNTIME}/tunwisp-child-{secrets.token_hex(12)}"
        launcher = subprocess.Popen(
            [client, "native-child", desktop_id, address, str(os.getpid()), executable, *arguments],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        launch_fd = os.pidfd_open(launcher.pid)
        resources.callback(os.close, launch_fd)
        channel = resources.enter_context(socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET))
        while True:
            try:
                channel.connect(address)
                break
            except (FileNotFoundError, ConnectionRefusedError):
                ready, _, _ = select.select([parent_fd, launch_fd, control], [], [], 0.02)
                if ready:
                    raise LaunchError("The managed child's route or launcher was unavailable")
        if peer(channel)[1] != os.getuid():
            raise ValueError("Unexpected launcher socket owner")
        cwd = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
        resources.callback(os.close, cwd)
        channel.sendmsg([b"start"], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", [0, 1, 2, cwd]))])
        while True:
            ready, _, _ = select.select([channel, parent_fd, control], [], [])
            if parent_fd in ready:
                return 1
            if control in ready:
                sig = control.recv(1)[0]
                channel.send(bytes([sig]))
                return 128 + sig
            if channel in ready:
                status = channel.recv(2)
                return status[0] if len(status) == 1 else 1


def receive(channel):
    payload, messages, flags, _ = channel.recvmsg(16, socket.CMSG_SPACE(4 * INT_SIZE), socket.MSG_CMSG_CLOEXEC)
    descriptors = array.array("i")
    for level, kind, data in messages:
        if (level, kind) == (socket.SOL_SOCKET, socket.SCM_RIGHTS):
            descriptors.frombytes(data)
    return payload, descriptors, flags


def check_stream(fd):
    if stat.S_ISSOCK(os.fstat(fd).st_mode):
        # Tunwisp's own launcher uses an AF_UNIX stream for stdin and stdout.
        # Never transfer a socket that can retain direct IP access.
        with socket.socket(fileno=os.dup(fd)) as stream:
            if stream.getsockopt(socket.SOL_SOCKET, socket.SO_DOMAIN) != socket.AF_UNIX:
                raise ValueError("A managed child cannot inherit non-Unix sockets as standard streams")


def supervise(channel, executable, arguments):
    with contextlib.ExitStack() as resources:
        channel.settimeout(2)
        payload, descriptors, flags = receive(channel)
        for fd in descriptors:
            resources.callback(os.close, fd)
        if payload != b"start" or len(descriptors) != 4 or flags & (socket.MSG_CTRUNC | socket.MSG_TRUNC):
            raise ValueError("Invalid child-launch descriptor message")
        stdin, stdout, stderr, cwd = descriptors
        for fd in (stdin, stdout, stderr):
            check_stream(fd)
        os.fchdir(cwd)
        channel.setblocking(True)
        # A cancelled request can reach the executor after tunnel setup.
        if select.select([channel], [], [], 0)[0]:
            return 1
        child = subprocess.Popen([executable, *arguments], stdin=stdin, stdout=stdout, stderr=stderr,
                                 start_new_session=True)
        child_fd = os.pidfd_open(child.pid)
        resources.callback(os.close, child_fd)
        sig = signal.SIGTERM
        try:
            ready, _, _ = select.select([channel, child_fd], [], [])
            if child_fd in ready:
                status = child.wait()
                code = status if status >= 0 else 128 - status
                channel.send(bytes([code]))
                return code
            packet = channel.recv(2)
            sig = packet[0] if len(packet) == 1 and packet[0] in SIGNALS else signal.SIGTERM
        except OSError:
            sig = signal.SIGTERM
        finally:
            if child.poll() is None:
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(child.pid, sig)
                try:
                    child.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    with contextlib.suppress(ProcessLookupError):
                        os.killpg(child.pid, signal.SIGKILL)
                    child.wait()
        return 1


def worker(address, pid, executable, arguments):
    if not address.startswith(f"{RUNTIME}/tunwisp-child-") or address.rsplit("/", 1)[0] != RUNTIME:
        raise ValueError("Invalid child-launch socket path")
    with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as listener:
        os.umask(0o077)
        listener.bind(address)
        try:
            listener.listen(1)
            listener.settimeout(2)
            channel, _ = listener.accept()
        finally:
            os.unlink(address)
    with channel:
        if peer(channel) != (int(pid), os.getuid()):
            raise ValueError("Unexpected child-launch client")
        try:
            return supervise(channel, executable, arguments)
        except (OSError, ValueError) as error:
            print(f"Tunwisp could not execute the managed child: {error}", file=sys.stderr)
            with contextlib.suppress(OSError):
                channel.send(bytes([126]))
            return 126


if __name__ == "__main__":
    role, *args = sys.argv[1:]
    try:
        if role == "caller":
            result = caller(*args[:3], args[3:])
        elif role == "worker":
            result = worker(*args[:3], args[3:])
        else:
            result = 2
    except (OSError, ValueError, LaunchError) as error:
        print(f"Tunwisp child launch failed: {error}. Run tunwisp logs.", file=sys.stderr)
        result = 1
    sys.exit(result)
