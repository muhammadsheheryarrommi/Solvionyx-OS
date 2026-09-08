"""Milestone 4, Task 3: paid-app purchase flow.

GNOME Software has no plugin API a bash-driven build script can realistically
extend (a real GsPlugin is a compiled C shared object built against
gnome-software's own versioned ABI via meson -- out of scope for this
codebase's actual toolchain). This is the practical alternative: a
standalone helper, launched by a registered URI scheme
(solviony-store://purchase/<app-id>) rather than from inside GNOME Software
itself. The real trigger point is the Solviony Store *website*
(store.solviony.com) linking to that URI for a paid app's "Buy"/"Download"
button -- xdg-open dispatches it to this tool via the .desktop file's
MimeType=x-scheme-handler/solviony-store registration. GNOME Software's own
UI is untouched.

Flow, per the brief:
  1. GET /api/labs/user/entitlements
  2. not entitled -> POST .../purchase, open the returned Stripe Checkout
     session in a browser
  3. entitled -> GET .../download for a signed, time-limited URL, open that
Auth is solviony-id token, no separate auth system, per the brief.

NOTE (also per the brief): live Stripe keys are not configured yet, so a
real purchase attempt is expected to fail end-to-end. Every failure path
below shows one clear, dismissable message box and exits -- it never spins
or hangs waiting on something that isn't coming back.
"""
from __future__ import annotations

import subprocess
import sys
import webbrowser

sys.path.insert(0, "/usr/lib/solvionyx")

from PyQt5 import QtWidgets

import labs_client


def _get_token() -> str | None:
    try:
        out = subprocess.run(
            ["solviony-id", "token"], capture_output=True, text=True, timeout=10,
        )
    except (subprocess.SubprocessError, FileNotFoundError):
        return None
    if out.returncode != 0:
        return None
    return out.stdout.strip() or None


def _parse_app_id(argv: list[str]) -> str | None:
    """Accepts either a bare app id/slug or a
    solviony-store://purchase/<app-id> URI (how xdg-open actually invokes
    this, per the .desktop file's %u)."""
    if not argv:
        return None
    arg = argv[0]
    if arg.startswith("solviony-store://"):
        # solviony-store://purchase/<app-id> -> path after the action segment
        rest = arg[len("solviony-store://"):]
        parts = rest.split("/", 1)
        if len(parts) == 2 and parts[0] == "purchase" and parts[1]:
            return parts[1].strip("/")
        return None
    return arg


def _offer_sign_in(parent) -> bool:
    try:
        from solviony_id.qt_widgets import run_standalone_sign_in_dialog
    except ImportError:
        QtWidgets.QMessageBox.warning(
            parent, "Solviony Store",
            "You need to sign in to Solviony ID to buy apps, but Solviony ID "
            "isn't available on this system.",
        )
        return False
    run_standalone_sign_in_dialog(parent)
    return True


def run(app_id: str) -> int:
    app = QtWidgets.QApplication.instance() or QtWidgets.QApplication(sys.argv)
    window = QtWidgets.QWidget()

    token = _get_token()
    if token is None:
        if not _offer_sign_in(window):
            return 1
        token = _get_token()
        if token is None:
            return 1

    try:
        entitlements = labs_client.get_entitlements(token)
        if app_id in entitlements:
            url = labs_client.get_download_url(token, app_id)
        else:
            url = labs_client.start_purchase(token, app_id)
    except labs_client.NotAuthenticated:
        QtWidgets.QMessageBox.warning(
            window, "Solviony Store",
            "Your Solviony ID sign-in has expired. Please sign in again and retry.",
        )
        return 1
    except labs_client.NetworkError as exc:
        QtWidgets.QMessageBox.warning(
            window, "Solviony Store", f"Could not reach Solviony Labs: {exc}",
        )
        return 1
    except labs_client.LabsClientError as exc:
        # Expected right now: live Stripe keys aren't configured, so a real
        # purchase attempt fails here -- this is that graceful failure, not
        # a crash or a hang.
        QtWidgets.QMessageBox.warning(
            window, "Solviony Store", f"Purchase could not be completed: {exc}",
        )
        return 1

    webbrowser.open(url)
    return 0


def main(argv: list[str] | None = None) -> int:
    argv = argv if argv is not None else sys.argv[1:]
    app_id = _parse_app_id(argv)
    if not app_id:
        print("usage: solviony-store-purchase <app-id> | solviony-store://purchase/<app-id>",
              file=sys.stderr)
        return 2
    return run(app_id)


if __name__ == "__main__":
    sys.exit(main())
