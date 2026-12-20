#!/usr/bin/env python3
"""Drive the OmniOS installer VM over the QEMU monitor socket.

Usage: vm-drive.py <cmd> [args]
  shot <ppm-path>          screendump via monitor
  key <keys...>            sendkey (e.g. ret, tab, a, b, shift-a, spc)
  type <text>              type a string key-by-key
  wait <seconds>
  info                     monitor info status
Screenshots are converted to PNG next to the .ppm for viewing.
"""
import socket
import subprocess
import sys
import time

SOCK = "/tmp/omnios-mon.sock"


def mon(cmd: str) -> str:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(SOCK)
    s.settimeout(10)
    buf = b""
    try:
        while b"(qemu)" not in buf:
            chunk = s.recv(4096)
            if not chunk:
                break
            buf += chunk
    except socket.timeout:
        pass
    s.sendall((cmd + "\n").encode())
    time.sleep(0.6)
    out = b""
    s.settimeout(2)
    try:
        while True:
            chunk = s.recv(65536)
            if not chunk:
                break
            out += chunk
            if b"(qemu)" in out:
                break
    except socket.timeout:
        pass
    s.close()
    return out.decode("utf-8", "replace")


KEYMAP = {c: c for c in "abcdefghijklmnopqrstuvwxyz0123456789"}
KEYMAP.update({
    " ": "spc", "-": "minus", "_": "shift-minus", ".": "dot", ",": "comma",
    "@": "shift-2", "!": "shift-1", "/": "slash", ":": "shift-semicolon",
    ";": "semicolon", "=": "equal", "+": "shift-equal",
})


def send_key(name: str):
    mon(f"sendkey {name}")


def type_text(text: str):
    for ch in text:
        k = KEYMAP.get(ch.lower())
        if not k:
            continue
        if ch.isupper():
            k = "shift-" + k
        send_key(k)
        time.sleep(0.12)


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    cmd = sys.argv[1]
    if cmd == "shot":
        ppm = sys.argv[2]
        print(mon(f"screendump {ppm}").strip()[-200:])
        png = ppm.rsplit(".", 1)[0] + ".png"
        subprocess.run(["convert", ppm, png], check=False)
        print(f"saved {png}")
    elif cmd == "key":
        for k in sys.argv[2:]:
            send_key(k)
            time.sleep(0.3)
    elif cmd == "type":
        type_text(sys.argv[2])
    elif cmd == "wait":
        time.sleep(float(sys.argv[2]))
    elif cmd == "info":
        print(mon("info status"))
    else:
        print(f"unknown command {cmd}")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
