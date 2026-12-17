#!/usr/bin/env python3
"""Stream VPN status when its socket or published status changes."""
import ctypes
import os
import select
import struct
import sys

socket, view = sys.argv[1:]
libc = ctypes.CDLL(None, use_errno=True)
fd = libc.inotify_init1(os.O_CLOEXEC | os.O_NONBLOCK)
if fd < 0:
    raise OSError(ctypes.get_errno(), 'inotify_init1')
mask = 0x00000100 | 0x00000200 | 0x00000040 | 0x00000080 | 0x00000400 | 0x00000800 | 0x00000008
watches = {}
def watch(path):
    if path in watches:
        return
    wd = libc.inotify_add_watch(fd, os.fsencode(path), mask)
    if wd >= 0:
        watches[path] = wd

def emit():
    global previous
    try:
        import stat
        if not stat.S_ISSOCK(os.stat(socket).st_mode):
            raise OSError('socket unavailable')
        with open(os.path.join(view, 'status.json')) as f:
            value = f.read().strip() or 'null'
    except OSError:
        value = 'null'
    if value != previous:
        print(value, flush=True)
        previous = value

previous = object()
needs_update = True
while True:
    watch(os.path.dirname(socket) or '.')
    watch(os.path.dirname(view) or '.')
    watch(view)
    if needs_update:
        emit()
    needs_update = False
    select.select([fd], [], [])
    data = os.read(fd, 65536)
    pos = 0
    relevant = False
    while pos < len(data):
        wd, flags, cookie, length = struct.unpack_from('iIII', data, pos)
        name = os.fsdecode(data[pos + 16:pos + 16 + length].split(b'\0', 1)[0])
        pos += 16 + length
        path = next((p for p, w in watches.items() if w == wd), None)
        if path is not None and (os.path.join(path, name) in (socket, view, os.path.join(view, 'status.json')) or flags & (0x00008000 | 0x00000400 | 0x00000800)):
            relevant = True
        if flags & (0x00008000 | 0x00000400 | 0x00000800):
            watches = {p: w for p, w in watches.items() if w != wd}
    needs_update = relevant
