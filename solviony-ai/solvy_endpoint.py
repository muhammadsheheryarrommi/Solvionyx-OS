"""Where Solvy's local AI service listens, and how to talk to it.

WHY A UNIX SOCKET AND NOT 127.0.0.1:8765
----------------------------------------
The service used to be a SYSTEM unit listening on 127.0.0.1:8765 with no
authentication of any kind. That was survivable only while it held a single
machine-wide API key: every local user shared one budget and one conversation
history, which is sloppy but not dangerous.

It stops being survivable the moment Solvy authenticates as the signed-in user.
The Solviony ID token lives in that user's keyring, and:

  * a system service running as `solvionyx-ai` cannot read a user keyring at
    all, so the cloud provider is simply impossible in that shape; and
  * if it could, an unauthenticated localhost port would let any other local
    user spend that person's quota and read their conversation history.

So the service is now a per-user systemd unit, and it listens on a socket
inside $XDG_RUNTIME_DIR -- a directory the kernel already restricts to that
user (0700, per-session). The socket itself is created 0600. That gives
per-user isolation from the filesystem permissions rather than from a check we
would have to write and keep correct, and it removes the fixed TCP port, which
two simultaneously logged-in users would otherwise fight over.

The wire format is unchanged: the same JSON POST the TCP service accepted, so
the handler code did not have to change shape.
"""

from __future__ import annotations

import json
import os
import socket
import subprocess
import time

SOCKET_NAME = "solvionyx-ai.sock"
REQUEST_TIMEOUT = 60


def runtime_dir() -> str:
    """$XDG_RUNTIME_DIR, or a per-uid fallback when it is not set.

    It is normally set for any real login session. The fallback keeps the CLI
    usable over SSH or from a cron-like context, where it often is not.
    """
    d = os.environ.get("XDG_RUNTIME_DIR")
    if d and os.path.isdir(d):
        return d
    fallback = f"/run/user/{os.getuid()}"
    if os.path.isdir(fallback):
        return fallback
    return "/tmp"


def socket_path() -> str:
    return os.path.join(runtime_dir(), SOCKET_NAME)


def is_running() -> bool:
    """True if something is actually accepting on the socket.

    A stale socket file survives a crash, so existence alone is not enough --
    connect and find out.
    """
    path = socket_path()
    if not os.path.exists(path):
        return False
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(2)
        s.connect(path)
        s.close()
        return True
    except OSError:
        return False


def ensure_running(timeout: float = 15.0) -> bool:
    """Start the service if it is not up, and wait briefly for its socket.

    Printing "systemctl --user start solvionyx-ai.service" at somebody and
    expecting them to open a terminal is not a recovery path -- especially on
    a machine where the terminal itself was broken. The unit is a per-user
    one, so starting it needs no privileges and no prompt.

    The budget was 6 seconds, which was not the cause of the "Service not
    running" reports -- ai_service.py was spending up to 30 seconds probing
    the network BEFORE it bound the socket, so no budget short of 30s would
    have helped (see _probe_network there; it binds first now). 15 seconds is
    headroom for a cold start on slow storage, not a workaround.

    Returns True if the service is answering by the time this gives up.
    """
    if is_running():
        return True
    try:
        subprocess.run(
            ["systemctl", "--user", "start", "solvionyx-ai.service"],
            capture_output=True, timeout=10, check=False)
    except Exception:
        return False

    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if is_running():
            return True
        time.sleep(0.25)
    return False


def request(route: str, payload: dict | None = None,
            timeout: int = REQUEST_TIMEOUT) -> dict:
    """POST JSON to the local service and return its JSON reply.

    Raises ConnectionError when the service is not there, so callers can say
    "Solvy is not running" rather than surfacing a socket traceback.
    """
    path = socket_path()
    body = json.dumps(payload or {}).encode()

    try:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(timeout)
        sock.connect(path)
    except OSError:
        # One attempt to bring it up before giving up, so a service that
        # simply is not started yet does not look like a broken install.
        if ensure_running():
            try:
                sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                sock.settimeout(timeout)
                sock.connect(path)
            except OSError as exc2:
                raise ConnectionError(
                    f"Solvy's AI service did not come up ({path}: {exc2})."
                ) from exc2
        else:
            raise ConnectionError(
                "Solvy's AI service could not be started. Check it with: "
                "systemctl --user status solvionyx-ai.service")

    try:
        req = (
            f"POST {route} HTTP/1.1\r\n"
            "Host: localhost\r\n"
            "Content-Type: application/json\r\n"
            f"Content-Length: {len(body)}\r\n"
            "Connection: close\r\n"
            "\r\n"
        ).encode() + body
        sock.sendall(req)

        chunks = []
        while True:
            chunk = sock.recv(65536)
            if not chunk:
                break
            chunks.append(chunk)
        raw = b"".join(chunks)
    finally:
        sock.close()

    sep = raw.find(b"\r\n\r\n")
    if sep == -1:
        raise ConnectionError("Malformed reply from Solvy's AI service")
    try:
        return json.loads(raw[sep + 4:].decode() or "{}")
    except json.JSONDecodeError as exc:
        raise ConnectionError(f"Unreadable reply from Solvy: {exc}") from exc


def query(prompt: str, timeout: int = REQUEST_TIMEOUT) -> dict:
    """Ask Solvy something. Returns the service's result dict."""
    return request("/query", {"prompt": prompt}, timeout=timeout)


def status(timeout: int = 5) -> dict:
    """Which providers are configured, if any."""
    return request("/status", {}, timeout=timeout)
