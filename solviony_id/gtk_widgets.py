"""GTK 3 sign-in dialog for Solviony ID.

The GTK counterpart to qt_widgets.py. Both drive the SAME flow: Session,
device_flow, keyring storage. Neither implements authentication -- the OAuth
2.0 Device Authorization Grant lives in device_flow.py and is shared.

This exists because the Welcome screen is now GTK 3 while the OOBE wizard and
Control Center are still PyQt5. Rather than port those at the same time, or
have the GTK app spawn a Qt window into a GTK session, each toolkit gets a thin
dialog over one shared flow. session.py, device_flow.py, keyring_store.py and
cli.py keep no GUI dependency at all, which is what lets the CLI and the
background agent import them.

Threading: Session.complete_login() blocks while it polls, so it runs on a
worker thread. GTK is not thread-safe, so every UI touch is marshalled back to
the main loop with GLib.idle_add -- the GTK equivalent of the Qt signal
emission qt_widgets.py relies on.
"""

from __future__ import annotations

import os
import subprocess
import tempfile
import threading

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf, GLib, Gtk  # noqa: E402

from solviony_id import device_flow
from solviony_id.session import Session

# Same wording as the Qt dialog, so the two toolkits do not describe identical
# states differently.
_STATE_MESSAGES = {
    "polling": "Waiting for you to sign in on another device…",
    "fetching_profile": "Signed in — fetching your profile…",
    "connecting_cloud": "Connecting Solviony Cloud…",
    "success": "Signed in.",
}

_ERROR_MESSAGES = {
    "denied": "Sign-in was declined. You can try again or skip for now.",
    "expired": "The sign-in code expired. You can try again or skip for now.",
    "offline": "Could not reach Solviony ID. Check your connection and try again.",
    # Sign-in worked; storing it did not. See keyring_store._is_ephemeral().
    "storage": ("Signed in, but this device could not store the session so it "
                "would be forgotten at logout. Open a Terminal and run:\n\n"
                "    solviony-id doctor"),
    "error": "Something went wrong. You can try again or skip for now.",
    # No Try Again for this one: the OAuth client registration is wrong
    # server-side and retrying fails identically.
    "misconfigured": "Solviony ID is not accepting sign-ins from this device "
                     "yet. This needs fixing on the server -- nothing on this "
                     "machine can work around it.",
}


class SignInDialog(Gtk.Dialog):
    """Device-flow sign-in. Shows the user code and a QR shortcut, polls until
    the user authorises on another device, then closes.

    No password is typed here, requested here, or stored here: the device grant
    exists precisely so the OS never handles the credential. The token that
    comes back goes to the keyring through the existing keyring_store.
    """

    def __init__(self, parent=None):
        super().__init__(title="Sign in with Solviony ID",
                         transient_for=parent, modal=True)
        self.get_style_context().add_class("solviony-id-dialog")
        self.set_default_size(460, 520)

        self._session = Session()
        self._cancel = threading.Event()
        self._thread = None
        self._qr_path = None
        self.signed_in = False

        box = self.get_content_area()
        box.set_spacing(14)
        box.set_margin_top(24)
        box.set_margin_bottom(18)
        box.set_margin_start(28)
        box.set_margin_end(28)

        self._heading = Gtk.Label(label="Sign in to Solviony ID")
        self._heading.get_style_context().add_class("id-heading")
        self._heading.set_xalign(0.0)
        box.pack_start(self._heading, False, False, 0)

        self._body = Gtk.Label(label="Requesting a sign-in code…")
        self._body.get_style_context().add_class("id-body")
        self._body.set_xalign(0.0)
        self._body.set_line_wrap(True)
        box.pack_start(self._body, False, False, 0)

        self._code = Gtk.Label(label="")
        self._code.get_style_context().add_class("id-code")
        self._code.set_selectable(True)     # so it can be copied, not just read
        self._code.set_no_show_all(True)
        box.pack_start(self._code, False, False, 0)

        self._qr = Gtk.Image()
        self._qr.set_no_show_all(True)
        box.pack_start(self._qr, False, False, 0)

        self._status = Gtk.Label(label="")
        self._status.get_style_context().add_class("id-status")
        self._status.set_xalign(0.0)
        self._status.set_line_wrap(True)
        box.pack_start(self._status, False, False, 0)

        self._retry = Gtk.Button(label="Try Again")
        self._retry.set_halign(Gtk.Align.START)
        self._retry.set_no_show_all(True)
        self._retry.connect("clicked", lambda _b: self._start())
        box.pack_start(self._retry, False, False, 0)

        self.add_button("Skip for now", Gtk.ResponseType.CANCEL)
        self.connect("response", self._on_response)
        self.connect("destroy", lambda _w: self._stop())

        self.show_all()
        self._start()

    # -- flow -----------------------------------------------------------------

    def _start(self):
        self._cancel.clear()
        self._retry.hide()
        self._code.hide()
        self._qr.hide()
        self._clear_qr_file()
        self._body.set_text("Requesting a sign-in code…")
        self._status.set_text("")
        self._heading.set_text("Sign in to Solviony ID")

        # The device-code request is a network call and must not block the UI
        # either, so it goes on the same worker thread as the polling.
        # A cold solviony.com takes ~36-44s to hand out the first code (see
        # device_flow.DEVICE_CODE_TIMEOUT_SECONDS). Leaving "Requesting a
        # sign-in code..." on screen that whole time reads as a hang, and the
        # user's own report was exactly that: "takes forever". Explain the
        # wait instead. One-shot; _show_code/_show_error cancel it.
        self._slow_hint_id = GLib.timeout_add_seconds(
            device_flow.SLOW_REQUEST_HINT_SECONDS, self._show_slow_hint)

        self._thread = threading.Thread(target=self._worker, daemon=True)
        self._thread.start()

    def _show_slow_hint(self):
        self._status.set_text(device_flow.SLOW_REQUEST_HINT)
        self._slow_hint_id = 0
        return GLib.SOURCE_REMOVE

    def _cancel_slow_hint(self):
        if getattr(self, "_slow_hint_id", 0):
            GLib.source_remove(self._slow_hint_id)
            self._slow_hint_id = 0

    def _worker(self):
        try:
            code = self._session.begin_login()
        except Exception as exc:  # noqa: BLE001 -- network, DNS, unexpected
            # server shape: all of them mean "we could not get a code", and the
            # user needs the same retry affordance for every one.
            GLib.idle_add(self._show_error,
                          f"Could not reach Solviony ID.\n\n{exc}")
            return

        GLib.idle_add(self._show_code, code)

        result = self._session.complete_login(
            code,
            should_cancel=self._cancel.is_set,
            on_state=lambda s: GLib.idle_add(self._on_state, s),
        )
        GLib.idle_add(self._on_finished, result)

    # -- UI updates, always on the main loop ----------------------------------

    def _show_code(self, code):
        self._cancel_slow_hint()
        self._body.set_text(
            f"Go to {code.verification_uri} and enter this code, "
            "or scan the QR code below.")
        self._code.set_text(code.user_code)
        self._code.show()
        self._show_qr(code.verification_uri_complete)
        self._status.set_text(_STATE_MESSAGES["polling"])
        return GLib.SOURCE_REMOVE

    def _show_qr(self, data):
        """qrencode is a CLI tool, already in the package list -- shelling out
        to it is the intended integration, not a workaround. The QR is a
        convenience: the code and URL above work without it, so any failure
        here is silent."""
        try:
            fd, path = tempfile.mkstemp(suffix=".png")
            os.close(fd)
            subprocess.run(["qrencode", "-o", path, "-s", "6", data],
                           check=True, timeout=10, capture_output=True)
            self._qr.set_from_pixbuf(
                GdkPixbuf.Pixbuf.new_from_file_at_scale(path, 220, 220, True))
            self._qr.show()
            self._qr_path = path
        except Exception:  # noqa: BLE001
            self._clear_qr_file()

    def _clear_qr_file(self):
        if self._qr_path and os.path.exists(self._qr_path):
            try:
                os.unlink(self._qr_path)
            except OSError:
                pass
        self._qr_path = None

    def _on_state(self, state):
        self._status.set_text(_STATE_MESSAGES.get(state, state))
        return GLib.SOURCE_REMOVE

    def _on_finished(self, result):
        if getattr(result, "error", None) == "cancelled":
            return GLib.SOURCE_REMOVE
        if getattr(result, "error", None):
            detail = getattr(result, "message", None)
            self._show_error(_ERROR_MESSAGES.get(result.error,
                                                 _ERROR_MESSAGES["error"]),
                             detail=detail,
                             retryable=result.error != "misconfigured")
            return GLib.SOURCE_REMOVE

        self.signed_in = True
        self._status.set_text(_STATE_MESSAGES["success"])
        self._code.hide()
        self._qr.hide()
        # A beat on "Signed in." so the outcome is legible rather than the
        # dialog just vanishing.
        GLib.timeout_add_seconds(1, self._close_after_success)
        return GLib.SOURCE_REMOVE

    def _close_after_success(self):
        self.response(Gtk.ResponseType.OK)
        return GLib.SOURCE_REMOVE

    def _show_error(self, message, detail=None, retryable=True):
        self._cancel_slow_hint()
        self._heading.set_text("Sign-in did not complete")
        self._body.set_text(message)
        self._body.get_style_context().add_class("id-error")
        self._code.hide()
        self._qr.hide()
        # The server's own words, when it gave any. Small and secondary, but
        # present -- it is what turns "Something went wrong" into something
        # somebody can act on.
        self._status.set_text(detail or "")
        if retryable:
            self._retry.show()
        else:
            self._retry.hide()
        return GLib.SOURCE_REMOVE

    # -- teardown -------------------------------------------------------------

    def _stop(self):
        self._cancel.set()
        self._clear_qr_file()

    def _on_response(self, _dialog, _response):
        # Any response ends the flow. The polling thread is told to stop, but
        # it is never killed -- complete_login() checks should_cancel between
        # ticks and returns normally.
        self._stop()


def run_sign_in_dialog(parent=None) -> bool:
    """Show the dialog and block until it closes. True if sign-in succeeded.

    Mirrors run_standalone_sign_in_dialog() in qt_widgets.py so callers can
    swap toolkits without changing their own logic.

    Gtk.Dialog.run() drives its own nested main loop and returns on a response
    or on destroy, so the worker thread's GLib.idle_add() callbacks still run
    while this blocks -- which is what keeps the code, the QR and the status
    line updating.
    """
    dialog = SignInDialog(parent)
    try:
        dialog.run()
        return dialog.signed_in
    finally:
        dialog.destroy()
