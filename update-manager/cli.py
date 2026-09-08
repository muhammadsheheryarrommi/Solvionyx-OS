"""CLI for the update manager. `check` and `install` print JSON on stdout.

Exists specifically so GUI callers (Control Center's Updates section) can
shell out and parse JSON rather than importing pk_updates directly.

This isn't decoupling for its own sake -- it's a real, found-by-testing
requirement: calling pk_updates.check_for_updates() from inside a QThread
hangs forever. PackageKitGlib's async calls dispatch their GDBus completion
callback onto whatever GLib main context was current when the underlying
D-Bus connection was established, and that doesn't reliably line up with a
plain QThread's own default context the way solviony_id's pattern (a stdlib
device-flow HTTP client with no GLib main loop at all) doesn't need to
worry about. Confirmed by direct reproduction: an isolated QThread doing
nothing but `import pk_updates; pk_updates.check_for_updates()` never
returns, while the exact same call from a plain script thread returns in
under a second. Shelling out via subprocess.run() inside the QThread sidesteps
the whole problem -- the GLib main loop then lives and dies inside a
separate process, same as solviony_id_status() already does for
`solviony-id status --json`.
"""
from __future__ import annotations

import json
import sys

import pk_updates


def _cmd_check() -> int:
    try:
        updates = pk_updates.check_for_updates()
    except pk_updates.PackageKitError as exc:
        print(json.dumps({"error": str(exc)}))
        return 1
    print(json.dumps([
        {
            "package_id": u.package_id, "name": u.name,
            "version": u.version, "is_security": u.is_security,
        }
        for u in updates
    ]))
    return 0


def _cmd_install(package_ids: list[str]) -> int:
    try:
        restarts = pk_updates.install_updates(package_ids)
    except pk_updates.PackageKitError as exc:
        print(json.dumps({"error": str(exc)}))
        return 1
    print(json.dumps({"restart_required": bool(restarts)}))
    return 0


def main(argv: list[str] | None = None) -> int:
    argv = argv if argv is not None else sys.argv[1:]
    if not argv:
        print("usage: solvionyx-updates check|install <package_id> [...]", file=sys.stderr)
        return 2
    if argv[0] == "check":
        return _cmd_check()
    if argv[0] == "install":
        return _cmd_install(argv[1:])
    print(f"unknown command: {argv[0]}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
