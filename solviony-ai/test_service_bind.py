#!/usr/bin/env python3
"""How long after Solvy's service starts is its socket answering?

WHAT THIS CATCHES
-----------------
Solvy reported "Service not running" on a machine where the service was
running perfectly well. Every front end decides the service is alive by
connecting to its socket, and solvy_endpoint.ensure_running() gives the unit a
few seconds to produce one. ai_service.py's main() probed the network for up
to 30 seconds BEFORE binding -- so a service sitting in that loop was, from
the outside, indistinguishable from one that had failed to start. On a fresh
login, with NetworkManager still connecting, that is exactly the state Solvy
was opened in.

Measured against the pre-fix code: 33.73s to first answer. After moving the
bind ahead of the probe: 0.16s.

HOW IT FORCES THE FAILURE
-------------------------
The probe is made slow on purpose by rewriting NETWORK_CHECK_URL to an address
in 203.0.113.0/24 -- TEST-NET-3, reserved by RFC 5737 and guaranteed never to
route -- so every urlopen() burns its full timeout. A test that only passes on
a machine with working DNS would not have caught this.

    python3 solviony-ai/test_service_bind.py solviony-ai/ai_service.py 15
      exit 0 -> socket answered inside the budget
      exit 2 -> answered, but too late for any front end to see it
      exit 1 -> never answered
"""
import os, subprocess, sys, tempfile, time, socket

SRC = sys.argv[1]           # path to ai_service.py
BUDGET = float(sys.argv[2]) # seconds a front end is willing to wait

rt = tempfile.mkdtemp(prefix="solvy-rt-")
sock = os.path.join(rt, "solvionyx-ai.sock")

# Force the network probe to be slow: 203.0.113.0/24 is TEST-NET-3, guaranteed
# unroutable, so each urlopen() burns its full 2s timeout.
shim = os.path.join(rt, "shim.py")
with open(shim, "w") as fh:
    fh.write(
        "import runpy, sys\n"
        "src = %r\n" % SRC +
        "text = open(src).read().replace(\n"
        "    'NETWORK_CHECK_URL = \"https://solviony.com\"',\n"
        "    'NETWORK_CHECK_URL = \"http://203.0.113.9:81/\"')\n"
        "g = {'__name__': '__main__', '__file__': src}\n"
        "exec(compile(text, src, 'exec'), g)\n")

env = dict(os.environ, XDG_RUNTIME_DIR=rt)
t0 = time.monotonic()
proc = subprocess.Popen([sys.executable, shim], env=env,
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
answered = None
try:
    while time.monotonic() - t0 < 40:
        if os.path.exists(sock):
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.settimeout(2)
                s.connect(sock)
                s.close()
                answered = time.monotonic() - t0
                break
            except OSError:
                pass
        time.sleep(0.05)
finally:
    proc.terminate()
    proc.wait(timeout=5)

if answered is None:
    print("RESULT: socket never answered within 40s")
    sys.exit(1)
print(f"RESULT: socket answered after {answered:.2f}s "
      f"(front-end budget {BUDGET:.0f}s)")
sys.exit(0 if answered <= BUDGET else 2)
