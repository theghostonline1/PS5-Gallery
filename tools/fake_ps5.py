#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 theghostonline
"""A stand-in PS5: serves a folder over FTP the way ftpsrv does (PASV, REST, LIST, RETR), read-only.

fake_ps5.py ROOT [--port 2199] [--cut BYTES] [--cuts N] [--rate BYTES_PER_S] [--refuse-db]
  --cut   break the data connection after this many bytes, N times in all (tests carrying on after a drop)
  --stall accept logins but never answer LIST or RETR, like a console whose storage has locked up
  --rate  slow every download to this speed
Prints CONCURRENT when two transfers overlap and WRITE ATTEMPT when a client tries to change anything.
"""
import argparse, os, socket, threading, time

ap = argparse.ArgumentParser()
ap.add_argument("root"); ap.add_argument("--port", type=int, default=2199)
ap.add_argument("--cut", type=int, default=0); ap.add_argument("--cuts", type=int, default=1)
ap.add_argument("--rate", type=int, default=0); ap.add_argument("--refuse-db", action="store_true"); ap.add_argument("--log", action="store_true"); ap.add_argument("--stall", action="store_true")
A = ap.parse_args(); ROOT = os.path.realpath(A.root); LOCK = threading.Lock(); left = [A.cuts if A.cut else 0]; active = [0]
WRITES = ("STOR", "DELE", "RMD", "MKD", "RNFR", "RNTO", "APPE", "SITE")


def serve(c):
    f = c.makefile("rb"); say = lambda s: c.sendall((s + "\r\n").encode()); pas = None; rest = 0
    say("220 Service is ready")
    for raw in f:
        cmd, _, arg = raw.decode().strip().partition(" "); cmd = cmd.upper()
        path = os.path.realpath(ROOT + "/" + arg)
        if cmd in WRITES: print("WRITE ATTEMPT", cmd, arg, flush=True); say("550 read-only")
        elif cmd == "USER": say("230 User logged in")
        elif cmd == "TYPE": say("200 OK")
        elif cmd == "REST": rest = int(arg); say("350 REST OK")
        elif cmd == "PASV":
            pas = socket.create_server(("127.0.0.1", 0)); p = pas.getsockname()[1]
            say(f"227 Entering Passive Mode (0,0,0,0,{p >> 8},{p & 255}).")
        elif cmd in ("LIST", "RETR"):
            if A.stall: print("STALLED", flush=True); time.sleep(3600)
            ok = path.startswith(ROOT) and os.path.exists(path) and not (A.refuse_db and path.endswith(".db"))
            if not ok: say("550 No such file or directory"); pas and pas.close(); continue
            say("150 Opening data transfer"); d, _ = pas.accept(); pas.close(); cut = False
            with LOCK: active[0] += 1; many = active[0]
            if many > 1: print("CONCURRENT", many, flush=True)
            if A.log: print(cmd, arg, rest, flush=True)
            try:
                if cmd == "LIST":
                    out = "drwxr-xr-x 2 0 0 65536 Dec 07 17:13 .\r\n"
                    for n in sorted(os.listdir(path)):
                        q = os.path.join(path, n); st = os.stat(q)
                        out += f"{'d' if os.path.isdir(q) else '-'}rw-rw-rw- 1 0 0 {st.st_size} Dec 07 17:13 {n}\r\n"
                    d.sendall(out.encode())
                else:
                    sent = 0; t0 = time.time()
                    with open(path, "rb") as h:
                        h.seek(rest)
                        while b := h.read(1 << 16):
                            with LOCK:
                                if left[0] and sent >= A.cut: left[0] -= 1; cut = True
                            if cut: break
                            d.sendall(b); sent += len(b)
                            if A.rate: time.sleep(max(0, sent / A.rate - (time.time() - t0)))
            except OSError: pass
            with LOCK: active[0] -= 1
            d.close(); rest = 0
            if cut: print("CUT", arg, flush=True); c.close(); return
            say("226 Transfer complete")
        elif cmd == "QUIT": say("221 Bye"); return
        else: say("502 Command not implemented")


def client(c):
    try: serve(c)
    except OSError: pass
    finally: c.close()


def leave_with_parent(me=os.getppid()):
    while os.getppid() == me: time.sleep(1)
    os._exit(0)


threading.Thread(target=leave_with_parent, daemon=True).start()
s = socket.create_server(("127.0.0.1", A.port)); print("ready", A.port, flush=True)
while True: threading.Thread(target=client, args=(s.accept()[0],), daemon=True).start()
