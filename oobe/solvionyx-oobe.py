#!/usr/bin/env python3
"""Solvionyx OS first-boot OOBE wizard. Runs as the temporary OEM user via
/usr/libexec/solvionyx-oobe/launch-oobe -- see that script and
solvionyx-oobe.service for how this gets invoked.

Extracted from what used to be an inline heredoc in build/builder_v6_ultra.sh
(untestable, unreviewable as a diff) into this tracked file, while adding
Milestone 2 Task 2's Solviony ID sign-in page. Pages 1-3 and the account-
creation logic (accept()) are otherwise unchanged from the original.

Pages 1-3 and 5 are plain PyQt5, matching the original -- the sign-in page
(page 4) is also PyQt5, not GTK3, because that's what this wizard actually
is. GTK3 (as an earlier version of this brief called for, before checking)
cannot be cleanly embedded into a QWizard -- see CLAUDE.md's Milestone 2
notes for the full reasoning behind that decision.
"""
import os
import sys
import subprocess

from PyQt5 import QtWidgets

sys.path.insert(0, "/usr/lib/solvionyx")
try:
    from solviony_id.qt_widgets import SolvionyIDPage
except ImportError:  # pragma: no cover -- only happens if solviony_id
    # somehow isn't installed; the wizard degrades to skipping that page
    # entirely rather than crashing the whole OOBE flow over it.
    SolvionyIDPage = None

MARKER = "/var/lib/solvionyx/oobe-complete"


class OOBE(QtWidgets.QWizard):
    def __init__(self):
        super().__init__()
        self.setWindowTitle("Welcome to Solvionyx OS")
        self.setWizardStyle(QtWidgets.QWizard.ModernStyle)

        p1 = QtWidgets.QWizardPage()
        p1.setTitle("Welcome to Solvionyx OS Aurora")
        l1 = QtWidgets.QVBoxLayout()
        l1.addWidget(QtWidgets.QLabel(
            "Let’s finish setting up your device.\n\n"
            "You will create your user account and choose regional settings."
        ))
        p1.setLayout(l1)
        self.addPage(p1)

        p2 = QtWidgets.QWizardPage()
        p2.setTitle("Region & Input")
        self.locale = QtWidgets.QLineEdit("en_US.UTF-8")
        tz_default = "Etc/UTC"
        try:
            if os.path.exists("/etc/timezone"):
                with open("/etc/timezone", "r", encoding="utf-8") as f:
                    t = f.read().strip()
                    if t:
                        tz_default = t
        except Exception:
            pass
        self.timezone = QtWidgets.QLineEdit(tz_default)
        self.keyboard = QtWidgets.QLineEdit("us")

        form = QtWidgets.QFormLayout()
        form.addRow("Language / Locale (optional):", self.locale)
        form.addRow("Timezone:", self.timezone)
        form.addRow("Keyboard Layout:", self.keyboard)

        hint = QtWidgets.QLabel(
            "Examples:\n"
            "  Locale: en_US.UTF-8, en_GB.UTF-8, fr_FR.UTF-8\n"
            "  Timezone: America/Chicago, America/New_York, Europe/London\n"
            "  Keyboard: us, gb, fr, de"
        )
        hint.setWordWrap(True)

        v2 = QtWidgets.QVBoxLayout()
        v2.addLayout(form)
        v2.addWidget(hint)
        p2.setLayout(v2)
        self.addPage(p2)

        p3 = QtWidgets.QWizardPage()
        p3.setTitle("Create Your Account")
        self.username = QtWidgets.QLineEdit()
        self.password = QtWidgets.QLineEdit()
        self.password.setEchoMode(QtWidgets.QLineEdit.Password)
        self.password2 = QtWidgets.QLineEdit()
        self.password2.setEchoMode(QtWidgets.QLineEdit.Password)

        form3 = QtWidgets.QFormLayout()
        form3.addRow("Username:", self.username)
        form3.addRow("Password:", self.password)
        form3.addRow("Confirm Password:", self.password2)

        note = QtWidgets.QLabel("Username should be lowercase (e.g., mauri).")
        note.setWordWrap(True)

        v3 = QtWidgets.QVBoxLayout()
        v3.addLayout(form3)
        v3.addWidget(note)
        p3.setLayout(v3)
        self.addPage(p3)

        # Milestone 2, Task 2 -- after account creation, before the final
        # "ready to apply" / finish page.
        if SolvionyIDPage is not None:
            self.addPage(SolvionyIDPage())

        p5 = QtWidgets.QWizardPage()
        p5.setTitle("Ready to Apply")
        self.summary = QtWidgets.QLabel("")
        self.summary.setWordWrap(True)
        v5 = QtWidgets.QVBoxLayout()
        v5.addWidget(self.summary)
        p5.setLayout(v5)
        self.addPage(p5)

        self.currentIdChanged.connect(self.on_page_changed)

    def on_page_changed(self, idx):
        if idx == self.pageIds()[-1]:
            self.summary.setText(
                "Click Finish to create your account and apply settings.\n\n"
                f"Username: {self.username.text().strip()}\n"
                f"Timezone: {self.timezone.text().strip()}\n"
                f"Keyboard: {self.keyboard.text().strip()}\n"
                f"Locale: {self.locale.text().strip()}\n"
            )

    def validateCurrentPage(self):
        if self.currentId() == 2:
            u = self.username.text().strip()
            p1 = self.password.text()
            p2 = self.password2.text()
            if not u:
                QtWidgets.QMessageBox.critical(self, "Error", "Username is required.")
                return False
            if p1 != p2 or not p1:
                QtWidgets.QMessageBox.critical(self, "Error", "Passwords do not match (or are empty).")
                return False
        return True

    def accept(self):
        if os.path.exists(MARKER):
            QtWidgets.QMessageBox.information(self, "Setup Complete", "Setup is already complete.")
            sys.exit(0)

        u = self.username.text().strip()
        pw = self.password.text()
        tz = self.timezone.text().strip() or "Etc/UTC"
        kb = self.keyboard.text().strip() or "us"
        loc = self.locale.text().strip() or "en_US.UTF-8"

        cmd = [
            "pkexec",
            "/usr/libexec/solvionyx-oobe/apply-setup",
            "--username", u,
            "--password", pw,
            "--timezone", tz,
            "--keyboard", kb,
            "--locale", loc,
        ]

        try:
            subprocess.check_call(cmd)
        except subprocess.CalledProcessError as e:
            QtWidgets.QMessageBox.critical(self, "Setup Failed", f"Failed to apply setup.\n\n{e}")
            return

        super().accept()


def main():
    if os.path.exists(MARKER):
        return 0
    app = QtWidgets.QApplication(sys.argv)
    w = OOBE()
    w.show()
    return app.exec_()


if __name__ == "__main__":
    raise SystemExit(main())
