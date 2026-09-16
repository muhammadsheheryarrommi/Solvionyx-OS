"""Reusable PyQt5 sign-in widget for Solviony ID -- used by both the OOBE
wizard (oobe/solvionyx-oobe.py, Milestone 2 Task 2) and the Control
Center's Account section (control-center/solvionyx-control-center.py,
Milestone 2 Task 3), so the actual sign-in flow only exists once.

This is a separate module from session.py/device_flow.py/cli.py on
purpose: those have no PyQt5 dependency at all (the CLI and the background
agent must not require a GUI toolkit to import), and this is the one file
in the package that does.
"""

from __future__ import annotations

import os
import subprocess

from PyQt5 import QtCore, QtGui, QtWidgets

from solviony_id import device_flow
from solviony_id.session import Session

_STATE_MESSAGES = {
    "polling": "Waiting for you to sign in on another device...",
    "fetching_profile": "Signed in -- fetching your profile...",
    "connecting_cloud": "Connecting Solviony Cloud...",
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


class _LoginWorker(QtCore.QThread):
    """Runs Session.complete_login() off the GUI thread. Qt's signal/slot
    mechanism marshals these emissions back to the GUI thread automatically
    (the Qt-native equivalent of GLib.idle_add) -- state_changed and
    finished_login are never touched directly from the GUI thread."""

    state_changed = QtCore.pyqtSignal(str)
    finished_login = QtCore.pyqtSignal(object)

    def __init__(self, session, code, should_cancel):
        super().__init__()
        self._session = session
        self._code = code
        self._should_cancel = should_cancel

    def run(self):
        result = self._session.complete_login(
            self._code,
            should_cancel=self._should_cancel,
            on_state=self.state_changed.emit,
        )
        self.finished_login.emit(result)


class _CodeWorker(QtCore.QThread):
    """Runs Session.begin_login() off the GUI thread.

    It used to run ON the GUI thread. A cold solviony.com takes 36-44s to
    hand out the first device code (measured; see
    device_flow.DEVICE_CODE_TIMEOUT_SECONDS), so the first-boot wizard froze
    solid for that long -- no repaint, no "not responding" escape, and no way
    to tell a slow server from a hung application. That is the whole of the
    "takes forever requesting a sign in code" report.

    Same shape as _LoginWorker: emit, never touch the GUI thread directly.
    """

    got_code = QtCore.pyqtSignal(object)
    failed = QtCore.pyqtSignal(str)

    def __init__(self, session):
        super().__init__()
        self._session = session

    def run(self):
        try:
            self.got_code.emit(self._session.begin_login())
        except Exception as exc:  # noqa: BLE001 -- network, DNS, unexpected
            # server shape: all mean "no code", and the user needs the same
            # retry affordance for every one.
            self.failed.emit(str(exc))


class SolvionyIDPage(QtWidgets.QWizardPage):
    """Milestone 2, Task 2. States: idle -> requesting -> showing code+QR ->
    polling -> success, plus denied/expired/offline error states. "Skip for
    Later" is always visible (not buried in a menu) and wired to
    Session.complete_login()'s should_cancel -- the worker thread returns
    normally on its own, it is never killed.

    Also usable standalone (not just inside a QWizard) by wrapping a single
    instance in a bare QWizard with no other pages -- see
    control-center/solvionyx-control-center.py's "Connect Solviony ID"
    button for exactly that, so the Settings panel doesn't need a second
    copy of this flow.
    """

    def __init__(self, allow_skip: bool = True):
        super().__init__()
        self.setTitle("Sign in to Solviony ID")
        self._session = Session()
        self._worker: _LoginWorker | None = None
        self._skip_requested = False
        self._done = False  # True once either signed in or explicitly skipped/closed
        self._qr_path: str | None = None

        layout = QtWidgets.QVBoxLayout()

        self.status_label = QtWidgets.QLabel(
            "Sign in to connect your Solviony account, Cloud storage, and the App Store."
        )
        self.status_label.setWordWrap(True)
        layout.addWidget(self.status_label)

        self.code_label = QtWidgets.QLabel("")
        self.code_label.setAlignment(QtCore.Qt.AlignCenter)
        code_font = self.code_label.font()
        code_font.setPointSize(28)
        code_font.setBold(True)
        self.code_label.setFont(code_font)
        layout.addWidget(self.code_label)

        self.qr_label = QtWidgets.QLabel()
        self.qr_label.setAlignment(QtCore.Qt.AlignCenter)
        layout.addWidget(self.qr_label)

        self.url_label = QtWidgets.QLabel("")
        self.url_label.setAlignment(QtCore.Qt.AlignCenter)
        self.url_label.setWordWrap(True)
        layout.addWidget(self.url_label)

        layout.addStretch()

        button_row = QtWidgets.QHBoxLayout()
        self.retry_button = QtWidgets.QPushButton("Try Again")
        self.retry_button.clicked.connect(self._start_login)
        self.retry_button.setVisible(False)
        button_row.addWidget(self.retry_button)
        button_row.addStretch()

        self.skip_button = QtWidgets.QPushButton("Skip for Later")
        self.skip_button.clicked.connect(self._skip)
        # Deliberately its own visible button, not a menu item or a small
        # link, per Milestone 2's brief -- except when this page is being
        # used standalone from Settings (allow_skip=False), where "skip"
        # doesn't mean anything (there's no wizard to advance) and the
        # dialog's own window-close button already covers "not now".
        self.skip_button.setVisible(allow_skip)
        button_row.addWidget(self.skip_button)
        layout.addLayout(button_row)

        self.setLayout(layout)

    def initializePage(self):
        self._start_login()

    def isComplete(self):
        return self._done

    def cleanupPage(self):
        self._cleanup_qr_file()

    # --- login flow -----------------------------------------------------

    def _start_login(self):
        self._skip_requested = False
        self.retry_button.setVisible(False)
        self.code_label.setText("")
        self.qr_label.clear()
        self._cleanup_qr_file()
        self.status_label.setText("Requesting a sign-in code...")

        # Explain a long wait rather than showing the same line for a minute.
        # A QTimer only fires if the event loop is free, which is the other
        # half of why begin_login() had to leave the GUI thread.
        self._slow_timer = QtCore.QTimer(self)
        self._slow_timer.setSingleShot(True)
        self._slow_timer.timeout.connect(
            lambda: self.status_label.setText(device_flow.SLOW_REQUEST_HINT))
        self._slow_timer.start(device_flow.SLOW_REQUEST_HINT_SECONDS * 1000)

        self._code_worker = _CodeWorker(self._session)
        self._code_worker.got_code.connect(self._on_code)
        self._code_worker.failed.connect(
            lambda msg: self._show_error(f"Could not reach Solviony ID: {msg}"))
        self._code_worker.start()

    def _stop_slow_timer(self):
        timer = getattr(self, "_slow_timer", None)
        if timer is not None:
            timer.stop()

    def _on_code(self, code):
        self._stop_slow_timer()
        self.code_label.setText(code.user_code)
        self.url_label.setText(
            f"Go to {code.verification_uri} and enter this code,\n"
            "or scan the QR code below."
        )
        self._show_qr(code.verification_uri_complete)
        self.status_label.setText(_STATE_MESSAGES["polling"])

        self._worker = _LoginWorker(self._session, code, lambda: self._skip_requested)
        self._worker.state_changed.connect(self._on_state)
        self._worker.finished_login.connect(self._on_finished)
        self._worker.start()

    def _show_qr(self, data: str):
        """qrencode is a CLI tool (added to the package list, not a Python
        library) -- shelling out to it is the intended integration, not a
        workaround. The QR code is a convenience; the typed code and URL
        above always work without it, so any failure here is silent."""
        import tempfile

        try:
            fd, path = tempfile.mkstemp(suffix=".png")
            os.close(fd)
            subprocess.run(["qrencode", "-o", path, "-s", "6", data],
                            check=True, timeout=10, capture_output=True)
            self.qr_label.setPixmap(QtGui.QPixmap(path))
            self._qr_path = path
        except Exception:  # noqa: BLE001
            self._cleanup_qr_file()

    def _cleanup_qr_file(self):
        if self._qr_path and os.path.exists(self._qr_path):
            try:
                os.unlink(self._qr_path)
            except OSError:
                pass
        self._qr_path = None

    def _on_state(self, state: str):
        self.status_label.setText(_STATE_MESSAGES.get(state, state))

    def _on_finished(self, result):
        if result.error == "cancelled":
            return  # _skip() already updated the UI; nothing more to do
        if result.success:
            self._done = True
            email = (result.user or {}).get("email", "")
            self.status_label.setText(f"Signed in as {email}." if email else "Signed in.")
            self.qr_label.clear()
            self.code_label.setText("")
            self.completeChanged.emit()
            # On a multi-page wizard (OOBE) this advances to the next page.
            # On the single-page standalone dialog (Settings' "Connect"
            # button) there is no next page, so Qt just enables the Finish
            # button instead (completeChanged already triggered that) --
            # either way this is the correct, non-hacky call to make.
            wiz = self.wizard()
            if wiz:
                QtCore.QTimer.singleShot(1200, wiz.next)
            return
        self._show_error(_ERROR_MESSAGES.get(result.error, "Something went wrong."))

    def _show_error(self, message: str):
        self._stop_slow_timer()
        self.status_label.setText(message)
        self.qr_label.clear()
        self.code_label.setText("")
        self.retry_button.setVisible(True)

    def _skip(self):
        # Sets the flag complete_login()'s polling loop checks between
        # ticks and returns normally on its own -- the worker thread is
        # never terminated, per Milestone 2 Task 2's explicit instruction.
        self._skip_requested = True
        self._done = True
        self.status_label.setText("Skipped -- you can sign in later from Settings.")
        self.completeChanged.emit()
        wiz = self.wizard()
        if wiz:
            wiz.next()


def run_standalone_sign_in_dialog(parent=None) -> bool:
    """Used by Settings' "Connect Solviony ID" button -- a single-page
    QWizard is just a modal dialog with this page in it, reusing the exact
    same tested flow rather than a second copy of it. Returns True if the
    dialog closed with a completed (signed-in or explicitly skipped) page,
    which the caller uses to decide whether to refresh its own display.
    """
    wizard = QtWidgets.QWizard(parent)
    wizard.setWindowTitle("Connect Solviony ID")
    wizard.setWizardStyle(QtWidgets.QWizard.ModernStyle)
    wizard.setOptions(QtWidgets.QWizard.NoBackButtonOnLastPage
                       | QtWidgets.QWizard.NoCancelButton)
    page = SolvionyIDPage(allow_skip=False)
    wizard.addPage(page)
    wizard.exec_()
    return page.isComplete()
