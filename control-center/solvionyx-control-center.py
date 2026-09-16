#!/usr/bin/env python3
import json
import os
import sys
import subprocess
import platform
from PyQt5 import QtGui, QtCore, QtWidgets, uic

sys.path.insert(0, "/usr/lib/solvionyx")
sys.path.insert(0, "/usr/lib/solvionyx/update-manager")

BASE = os.path.dirname(os.path.abspath(__file__))
CAPS_DIR = "/usr/lib/solvionyx/desktop-capabilities.d"

# See welcome-app/solvionyx-welcome.py for the full survey. Short version,
# checked 2026-09-15: solviony.com/support 404s, and store.solviony.com presents the OVH
# default certificate (CN=vps-eda7d376.vps.ovh.us) rather than one for its own
# hostname, so opening it puts a browser security warning in front of the user.
# The product page is the one Solviony URL that answers, and is where the OS is
# released. Repoint these when the real pages exist.
PRODUCT_URL = "https://solviony.com/products/solvionyx-os"
STORE_URL = PRODUCT_URL            # was store.solviony.com (bad cert)
SUPPORT_URL = PRODUCT_URL          # was solviony.com/support (404)


def provider_pixmap(name: str, size: int):
    """The provider icon, by absolute path first and theme lookup second.

    QIcon.fromTheme() returned a null icon for an icon that was installed and
    present -- Qt resolves the XDG theme through its platform theme plugin,
    and when that is not active (offscreen, some non-GNOME sessions, a session
    where XDG_CURRENT_DESKTOP is unset) the lookup simply fails and the label
    renders blank with no error. The package installs these at a known path,
    so read that path.
    """
    for px in (size, 64, 128, 48, 256):
        candidate = f"/usr/share/icons/hicolor/{px}x{px}/apps/{name}.png"
        if os.path.exists(candidate):
            pixmap = QtGui.QPixmap(candidate)
            if not pixmap.isNull():
                return pixmap.scaled(size, size,
                                     QtCore.Qt.KeepAspectRatio,
                                     QtCore.Qt.SmoothTransformation)

    icon = QtGui.QIcon.fromTheme(name)
    return None if icon.isNull() else icon.pixmap(size, size)


def solviony_id_status() -> dict:
    """Shells out to `solviony-id status --json` rather than importing
    solviony_id directly -- Milestone 2 Task 3's own brief specifies this
    exact command as the interface, and it keeps this app decoupled from
    whether solviony_id is even installed (a missing/failing CLI just
    reads as "not signed in" below, not a crash)."""
    try:
        out = subprocess.check_output(
            ["solviony-id", "status", "--json"], stderr=subprocess.DEVNULL,
            text=True, timeout=10,
        )
        return json.loads(out)
    except Exception:
        return {
            "authenticated": False, "email": None, "name": None,
            "cloud_connected": False, "secure_storage": False,
            "device_id": None, "expires_in": 0,
        }


def run_cmd(cmd, silent=False):
    try:
        if silent:
            return subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return subprocess.Popen(cmd)
    except Exception:
        return None


def sh_out(cmd):
    try:
        return subprocess.check_output(cmd, stderr=subprocess.DEVNULL, text=True).strip()
    except Exception:
        return ""


def read_kv(path):
    data = {}
    try:
        with open(path, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                data[k.strip()] = v.strip()
    except Exception:
        pass
    return data


def detect_desktop():
    return (os.environ.get("XDG_CURRENT_DESKTOP", "") or "").lower()


def load_caps():
    caps = {}
    caps.update(read_kv(os.path.join(CAPS_DIR, "default.conf")))

    d = detect_desktop()
    if "gnome" in d:
        caps.update(read_kv(os.path.join(CAPS_DIR, "gnome.conf")))
    elif "kde" in d or "plasma" in d:
        caps.update(read_kv(os.path.join(CAPS_DIR, "kde.conf")))
    elif "xfce" in d:
        caps.update(read_kv(os.path.join(CAPS_DIR, "xfce.conf")))
    return caps


def os_release():
    p = "/etc/os-release"
    data = {}
    if not os.path.exists(p):
        return data
    try:
        with open(p, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                data[k] = v.strip().strip('"')
    except Exception:
        pass
    return data


def secure_boot_state():
    # Best-effort; returns "Enabled"/"Disabled"/"Unknown"
    # Secure Boot state is commonly exported at /sys/firmware/efi/efivars; some systems restrict read.
    try:
        if os.path.isdir("/sys/firmware/efi"):
            # If mokutil exists, use it; otherwise unknown.
            if shutil_which("mokutil"):
                out = sh_out(["mokutil", "--sb-state"]).lower()
                if "enabled" in out:
                    return "Enabled"
                if "disabled" in out:
                    return "Disabled"
            return "Unknown"
        return "Disabled"
    except Exception:
        return "Unknown"


def shutil_which(name):
    try:
        from shutil import which
        return which(name) is not None
    except Exception:
        return False


class _UpdatesWorker(QtCore.QThread):
    """Shells out to the solvionyx-updates CLI and parses its JSON, off the
    GUI thread -- same reasoning and pattern as solviony_id_status()
    shelling out to `solviony-id status --json` elsewhere in this file.

    This is not decoupling for its own sake: calling pk_updates directly
    from a QThread was tried first and found (by direct reproduction, not
    assumption) to hang forever -- PackageKitGlib's async completion
    dispatches onto whatever GLib main context was current when its D-Bus
    connection was set up, and that doesn't reliably line up with a QThread's
    own default context. Shelling out puts the GLib main loop in its own
    process instead, sidestepping the whole problem. See update-manager/cli.py's
    own docstring for the full story."""

    check_done = QtCore.pyqtSignal(list)
    install_done = QtCore.pyqtSignal(bool)
    failed = QtCore.pyqtSignal(str)

    def __init__(self, mode, updates=None):
        super().__init__()
        self._mode = mode
        self._updates = updates or []

    def run(self):
        if self._mode == "check":
            try:
                out = subprocess.check_output(
                    ["solvionyx-updates", "check"], stderr=subprocess.DEVNULL,
                    text=True, timeout=60,
                )
                result = json.loads(out)
            except Exception as exc:
                self.failed.emit(str(exc))
                return
            if isinstance(result, dict) and "error" in result:
                self.failed.emit(result["error"])
                return
            self.check_done.emit(result)
            return

        # mode == "install"
        package_ids = [u["package_id"] for u in self._updates]
        try:
            out = subprocess.check_output(
                ["solvionyx-updates", "install", *package_ids],
                stderr=subprocess.DEVNULL, text=True, timeout=600,
            )
            result = json.loads(out)
        except Exception as exc:
            self.failed.emit(str(exc))
            return
        if isinstance(result, dict) and "error" in result:
            self.failed.emit(result["error"])
            return
        try:
            import history_store
            history = history_store.HistoryStore()
            for update in self._updates:
                history.record(
                    update["name"], from_version=None, to_version=update["version"],
                    is_security=update["is_security"],
                )
            history.close()
        except Exception:
            pass  # history is a nice-to-have, never block on it
        self.install_done.emit(bool(result.get("restart_required")))


class ControlCenter(QtWidgets.QMainWindow):
    def __init__(self):
        super().__init__()
        uic.loadUi(os.path.join(BASE, "ui/main.ui"), self)

        qss = os.path.join(BASE, "ui/style.qss")
        if os.path.exists(qss):
            with open(qss, "r", encoding="utf-8") as f:
                self.setStyleSheet(f.read())

        self.caps = load_caps()

        self._build_account_group()
        self._build_updates_group()

        # Bind buttons
        self.networkBtn.clicked.connect(self.open_network)
        self.updatesBtn.clicked.connect(self.open_updates)
        self.appearanceBtn.clicked.connect(self.open_appearance)
        self.storeBtn.clicked.connect(self.open_store)
        self.supportBtn.clicked.connect(self.open_support)

        self.solvyLaunchBtn.clicked.connect(self.launch_solvy)
        self.solvyInfoBtn.clicked.connect(self.solvy_info)

        self.refresh()

    def refresh(self):
        o = os_release()
        pretty = o.get("PRETTY_NAME", "Solvionyx OS")
        version = o.get("VERSION", o.get("VERSION_ID", ""))
        kernel = platform.release()

        self.osLabel.setText(pretty)
        self.verLabel.setText(version if version else "Aurora")
        self.kernelLabel.setText(kernel)

        # Secure Boot (best-effort)
        sb = "Unknown"
        if os.path.isdir("/sys/firmware/efi"):
            if shutil_which("mokutil"):
                out = sh_out(["mokutil", "--sb-state"]).lower()
                if "enabled" in out:
                    sb = "Enabled"
                elif "disabled" in out:
                    sb = "Disabled"
            else:
                sb = "UEFI (mokutil not installed)"
        else:
            sb = "Legacy/BIOS"
        self.secureBootLabel.setText(sb)

        # Solvy presence
        self.solvyStatusLabel.setText("Installed" if shutil_which("solvy") else "Not installed")

        self.refresh_account()
        self.refresh_updates()

    # --- Solviony Account (Milestone 2, Task 3) ---------------------------

    def _build_account_group(self):
        """Built in Python rather than added to ui/main.ui -- this section's
        content genuinely varies by sign-in state (label text, which
        buttons show), which is easier to keep correct here than juggling
        visibility toggles on a bunch of static Designer widgets."""
        # "Online Accounts", not "Solviony Account".
        #
        # GNOME'S OWN ONLINE ACCOUNTS PANEL CANNOT LIST THIS, and no amount of
        # packaging changes that: libgoa-backend-1.0.so compiles its provider
        # list in (exchange, fedora, imap_smtp, kerberos, owncloud,
        # windows_live on this image -- read out of the library with strings)
        # and ships no plugin, config or drop-in directory to register another.
        # Verified again on a running install before writing this.
        #
        # So the panel people are looking for is built here instead, named the
        # same thing, reachable from the app grid through its own
        # "Online Accounts" launcher.
        box = QtWidgets.QGroupBox("Online Accounts")
        layout = QtWidgets.QVBoxLayout()

        provider_row = QtWidgets.QHBoxLayout()
        self.accountIconLabel = QtWidgets.QLabel()
        pixmap = provider_pixmap("solviony-cloud", 48)
        if pixmap is not None:
            self.accountIconLabel.setPixmap(pixmap)
        provider_row.addWidget(self.accountIconLabel)

        name_col = QtWidgets.QVBoxLayout()
        title = QtWidgets.QLabel("<b>Solviony Cloud</b>")
        name_col.addWidget(title)
        self.accountProviderSub = QtWidgets.QLabel(
            "Drive, Solvy and the App Store")
        self.accountProviderSub.setStyleSheet("color: gray; font-size: 11px;")
        name_col.addWidget(self.accountProviderSub)
        provider_row.addLayout(name_col)
        provider_row.addStretch(1)
        layout.addLayout(provider_row)

        self.accountStatusLabel = QtWidgets.QLabel("")
        self.accountStatusLabel.setWordWrap(True)
        layout.addWidget(self.accountStatusLabel)

        self.accountCloudLabel = QtWidgets.QLabel("")
        layout.addWidget(self.accountCloudLabel)

        self.accountNoteLabel = QtWidgets.QLabel("")
        self.accountNoteLabel.setWordWrap(True)
        self.accountNoteLabel.setStyleSheet("color: gray; font-size: 11px;")
        layout.addWidget(self.accountNoteLabel)

        # SOLVIONY CLOUD, WITH ACTUAL FACTS.
        #
        # "Solviony Cloud: connected" answers the least interesting question
        # about an account. There was nowhere in the OS to see how much
        # storage is used, what plan it is on, or when it last synced.
        self.cloudStorageBar = QtWidgets.QProgressBar()
        self.cloudStorageBar.setTextVisible(True)
        self.cloudStorageBar.setRange(0, 100)
        self.cloudStorageBar.setFormat("Storage: checking…")
        layout.addWidget(self.cloudStorageBar)

        self.cloudDetailLabel = QtWidgets.QLabel("")
        self.cloudDetailLabel.setWordWrap(True)
        self.cloudDetailLabel.setStyleSheet("color: gray; font-size: 11px;")
        layout.addWidget(self.cloudDetailLabel)

        cloud_row = QtWidgets.QHBoxLayout()
        self.cloudOpenBtn = QtWidgets.QPushButton("Open Solviony Cloud")
        self.cloudOpenBtn.clicked.connect(self.open_cloud_files)
        cloud_row.addWidget(self.cloudOpenBtn)
        self.cloudWebBtn = QtWidgets.QPushButton("Manage on the web")
        self.cloudWebBtn.clicked.connect(self.open_cloud_web)
        cloud_row.addWidget(self.cloudWebBtn)
        layout.addLayout(cloud_row)

        button_row = QtWidgets.QHBoxLayout()
        self.accountConnectBtn = QtWidgets.QPushButton("Connect Solviony ID")
        self.accountConnectBtn.clicked.connect(self.connect_account)
        button_row.addWidget(self.accountConnectBtn)

        # Never "Disconnect account" -- Solviony ID has no revocation
        # endpoint yet (confirmed in docs/integration-guide.md's Scope &
        # Known Gaps), so this only ever clears local state. Milestone 2
        # Task 3 is explicit that the label and a one-line explanation
        # must say so, not imply a real server-side disconnect.
        self.accountSignOutBtn = QtWidgets.QPushButton("Sign out on this device")
        self.accountSignOutBtn.clicked.connect(self.sign_out_account)
        button_row.addWidget(self.accountSignOutBtn)
        layout.addLayout(button_row)

        box.setLayout(layout)

        central_layout = self.centralwidget.layout()
        insert_at = central_layout.indexOf(self.systemGroup) + 1
        central_layout.insertWidget(insert_at, box)

    def refresh_account(self):
        self.refresh_cloud()
        status = solviony_id_status()

        if status.get("authenticated"):
            name = status.get("name") or ""
            email = status.get("email") or ""
            who = f"{name} <{email}>" if name and email else (email or name or "your account")
            self.accountStatusLabel.setText(f"Signed in as {who}")
            self.accountCloudLabel.setText(
                "Solviony Cloud: connected" if status.get("cloud_connected")
                else "Solviony Cloud: not connected"
            )
            self.accountNoteLabel.setText(
                "Signing out here only clears this device's saved sign-in -- it "
                "does not revoke access anywhere else, since Solviony ID doesn't "
                "support that yet."
            )
            self.accountConnectBtn.setVisible(False)
            self.accountSignOutBtn.setVisible(True)
        else:
            self.accountStatusLabel.setText("Not signed in to Solviony ID.")
            self.accountCloudLabel.setText("")
            self.accountNoteLabel.setText(
                "Connect to sync Solviony Cloud and use the App Store."
            )
            self.accountConnectBtn.setVisible(True)
            self.accountSignOutBtn.setVisible(False)

        if not status.get("secure_storage", True):
            current = self.accountNoteLabel.text()
            self.accountNoteLabel.setText(
                current + " Warning: secure storage isn't reachable right now."
            )

    def refresh_cloud(self):
        """Fetch Cloud account facts on a worker thread.

        A network call on the GUI thread froze the first-boot wizard for 40
        seconds when Solviony ID did it; not repeating that here.
        """
        import threading

        def worker():
            try:
                import cloud_panel
                data = cloud_panel.account()
            except Exception as exc:  # noqa: BLE001
                data = {"ok": False, "error": str(exc)}
            QtCore.QMetaObject.invokeMethod(
                self, "_apply_cloud", QtCore.Qt.QueuedConnection,
                QtCore.Q_ARG(str, json.dumps(data)))

        threading.Thread(target=worker, daemon=True).start()

    @QtCore.pyqtSlot(str)
    def _apply_cloud(self, payload: str):
        try:
            data = json.loads(payload)
        except ValueError:
            return

        for widget in (self.cloudOpenBtn, self.cloudWebBtn):
            widget.setVisible(bool(data.get("ok")))

        if not data.get("ok"):
            self.cloudStorageBar.setVisible(False)
            if data.get("error") == "not_signed_in":
                self.cloudDetailLabel.setText(
                    "Sign in with Solviony ID to use Solviony Cloud.")
            else:
                self.cloudDetailLabel.setText(
                    f"Solviony Cloud is unreachable right now ({data.get('error')}).")
            return

        self.cloudStorageBar.setVisible(True)
        percent = int(round(min(1.0, data.get("fraction", 0.0)) * 100))
        self.cloudStorageBar.setValue(percent)
        self.cloudStorageBar.setFormat(
            f"Storage: {data['used_human']} of {data['quota_human']} used ({percent}%)")

        bits = [f"Plan: {data.get('tier') or 'Free'}"]
        if data.get("devices") is not None:
            bits.append(f"Devices syncing: {data['devices']}")
        if data.get("last_sync"):
            bits.append(f"Last sync: {data['last_sync'][:10]}")
        self.cloudDetailLabel.setText("   ·   ".join(bits))

    def open_cloud_files(self):
        """Open the Cloud drive in Files, via the scheme solvionyx-files
        registers for it."""
        run_cmd(["/usr/share/solvionyx/files/solvionyx-files.py",
                 "solviony-cloud:///"], silent=True)

    def open_cloud_web(self):
        run_cmd(["xdg-open", "https://cloud.solviony.com"], silent=True)

    def connect_account(self):
        try:
            from solviony_id.qt_widgets import run_standalone_sign_in_dialog
        except ImportError:
            QtWidgets.QMessageBox.warning(
                self, "Solviony ID",
                "Solviony ID isn't available on this system.",
            )
            return
        run_standalone_sign_in_dialog(self)
        self.refresh_account()

    def sign_out_account(self):
        reply = QtWidgets.QMessageBox.question(
            self, "Sign out on this device",
            "This clears your saved sign-in on this device only. It does not "
            "sign you out anywhere else, since Solviony ID doesn't support "
            "remote sign-out yet. Continue?",
            QtWidgets.QMessageBox.Yes | QtWidgets.QMessageBox.No,
        )
        if reply == QtWidgets.QMessageBox.Yes:
            run_cmd(["solviony-id", "logout"])
            self.refresh_account()

    # --- Update Manager (Milestone 5) --------------------------------------

    def _build_updates_group(self):
        """Same reasoning as _build_account_group above: status text and
        which buttons are visible genuinely depend on runtime state
        (checking / up to date / N updates found), so it's built here
        rather than as static ui/main.ui widgets."""
        box = QtWidgets.QGroupBox("Updates")
        layout = QtWidgets.QVBoxLayout()

        self.updatesStatusLabel = QtWidgets.QLabel("")
        self.updatesStatusLabel.setWordWrap(True)
        layout.addWidget(self.updatesStatusLabel)

        button_row = QtWidgets.QHBoxLayout()
        self.updatesCheckBtn = QtWidgets.QPushButton("Check Now")
        self.updatesCheckBtn.clicked.connect(self.refresh_updates)
        button_row.addWidget(self.updatesCheckBtn)

        self.updatesInstallBtn = QtWidgets.QPushButton("Install All")
        self.updatesInstallBtn.clicked.connect(self.install_all_updates)
        self.updatesInstallBtn.setVisible(False)
        button_row.addWidget(self.updatesInstallBtn)
        layout.addLayout(button_row)

        # Preferences: check-frequency, auto-download, auto-install-security,
        # metered-behavior -- per the brief, stored as gsettings with a
        # schema (org.solvionyx.updates), not a config file. PyQt5 has no
        # native GSettings binding, so these are synced by hand on open/change.
        prefs_row = QtWidgets.QHBoxLayout()
        prefs_row.addWidget(QtWidgets.QLabel("Check:"))
        self.updatesFrequencyCombo = QtWidgets.QComboBox()
        self.updatesFrequencyCombo.addItems(["hourly", "daily", "weekly", "never"])
        self.updatesFrequencyCombo.currentTextChanged.connect(self._save_update_prefs)
        prefs_row.addWidget(self.updatesFrequencyCombo)

        self.updatesAutoDownloadCheck = QtWidgets.QCheckBox("Auto-download")
        self.updatesAutoDownloadCheck.toggled.connect(self._save_update_prefs)
        prefs_row.addWidget(self.updatesAutoDownloadCheck)

        self.updatesAutoSecurityCheck = QtWidgets.QCheckBox("Auto-install security")
        self.updatesAutoSecurityCheck.toggled.connect(self._save_update_prefs)
        prefs_row.addWidget(self.updatesAutoSecurityCheck)

        prefs_row.addWidget(QtWidgets.QLabel("On metered:"))
        self.updatesMeteredCombo = QtWidgets.QComboBox()
        self.updatesMeteredCombo.addItems(["always", "wifi-only", "never"])
        self.updatesMeteredCombo.currentTextChanged.connect(self._save_update_prefs)
        prefs_row.addWidget(self.updatesMeteredCombo)
        layout.addLayout(prefs_row)

        self.updatesHistoryLabel = QtWidgets.QLabel("")
        self.updatesHistoryLabel.setWordWrap(True)
        self.updatesHistoryLabel.setStyleSheet("color: gray; font-size: 11px;")
        layout.addWidget(self.updatesHistoryLabel)

        box.setLayout(layout)

        central_layout = self.centralwidget.layout()
        insert_at = central_layout.indexOf(self.systemGroup) + 2
        central_layout.insertWidget(insert_at, box)

        self._update_settings = None
        try:
            from gi.repository import Gio
            self._update_settings = Gio.Settings.new("org.solvionyx.updates")
            self._load_update_prefs()
        except Exception:
            # Schema not installed (e.g. running this file outside the
            # built image) -- preferences just stay at their widget
            # defaults and are not persisted.
            for widget in (self.updatesFrequencyCombo, self.updatesAutoDownloadCheck,
                           self.updatesAutoSecurityCheck, self.updatesMeteredCombo):
                widget.setEnabled(False)

    def _load_update_prefs(self):
        s = self._update_settings
        self.updatesFrequencyCombo.blockSignals(True)
        self.updatesMeteredCombo.blockSignals(True)
        self.updatesAutoDownloadCheck.blockSignals(True)
        self.updatesAutoSecurityCheck.blockSignals(True)

        self.updatesFrequencyCombo.setCurrentText(s.get_string("check-frequency"))
        self.updatesMeteredCombo.setCurrentText(s.get_string("metered-behavior"))
        self.updatesAutoDownloadCheck.setChecked(s.get_boolean("auto-download"))
        self.updatesAutoSecurityCheck.setChecked(s.get_boolean("auto-install-security"))

        self.updatesFrequencyCombo.blockSignals(False)
        self.updatesMeteredCombo.blockSignals(False)
        self.updatesAutoDownloadCheck.blockSignals(False)
        self.updatesAutoSecurityCheck.blockSignals(False)

    def _save_update_prefs(self, *_):
        if not self._update_settings:
            return
        s = self._update_settings
        s.set_string("check-frequency", self.updatesFrequencyCombo.currentText())
        s.set_string("metered-behavior", self.updatesMeteredCombo.currentText())
        s.set_boolean("auto-download", self.updatesAutoDownloadCheck.isChecked())
        s.set_boolean("auto-install-security", self.updatesAutoSecurityCheck.isChecked())

    def refresh_updates(self):
        self.updatesStatusLabel.setText("Checking for updates...")
        self.updatesCheckBtn.setEnabled(False)
        self.updatesInstallBtn.setVisible(False)
        self._updates_worker = _UpdatesWorker(mode="check")
        self._updates_worker.check_done.connect(self._on_updates_checked)
        self._updates_worker.failed.connect(self._on_updates_failed)
        self._updates_worker.start()

    def _on_updates_checked(self, updates):
        self.updatesCheckBtn.setEnabled(True)
        self._pending_updates = updates
        if not updates:
            self.updatesStatusLabel.setText("Up to date.")
            self.updatesInstallBtn.setVisible(False)
        else:
            security = sum(1 for u in updates if u.get("is_security"))
            suffix = f" ({security} security)" if security else ""
            self.updatesStatusLabel.setText(f"{len(updates)} updates available{suffix}.")
            self.updatesInstallBtn.setVisible(True)
        self._refresh_update_history()

    def _on_updates_failed(self, message):
        self.updatesCheckBtn.setEnabled(True)
        self.updatesStatusLabel.setText(f"Could not check for updates: {message}")

    def install_all_updates(self):
        updates = getattr(self, "_pending_updates", [])
        if not updates:
            return
        self.updatesStatusLabel.setText("Installing updates...")
        self.updatesInstallBtn.setEnabled(False)
        self._updates_worker = _UpdatesWorker(mode="install", updates=updates)
        self._updates_worker.install_done.connect(self._on_updates_installed)
        self._updates_worker.failed.connect(self._on_updates_failed)
        self._updates_worker.start()

    def _on_updates_installed(self, restart_required):
        self.updatesInstallBtn.setEnabled(True)
        self.updatesInstallBtn.setVisible(False)
        if restart_required:
            self.updatesStatusLabel.setText("Updates installed. A restart is needed to finish.")
        else:
            self.updatesStatusLabel.setText("Updates installed.")
        self.refresh_updates()

    def _refresh_update_history(self):
        try:
            import history_store
            rows = history_store.HistoryStore().recent(limit=3)
            if rows:
                lines = [f"{r['package_name']} -> {r['to_version']}" for r in rows]
                self.updatesHistoryLabel.setText("Recently installed: " + ", ".join(lines))
            else:
                self.updatesHistoryLabel.setText("")
        except Exception:
            self.updatesHistoryLabel.setText("")

    def open_network(self):
        cmd = (self.caps.get("NETWORK_UI") or "").strip()
        if cmd and run_cmd(cmd.split()) is not None:
            return
        run_cmd(["nm-connection-editor"]) or run_cmd(["gnome-control-center", "wifi"]) or run_cmd(["gnome-control-center"])

    def open_updates(self):
        cmd = (self.caps.get("UPDATES_UI") or "").strip()
        if cmd and run_cmd(cmd.split(), silent=True) is not None:
            return
        run_cmd(["gnome-software"], silent=True) or run_cmd(["xdg-open", STORE_URL], silent=True)

    def open_appearance(self):
        cmd = (self.caps.get("SETTINGS_UI") or "").strip()
        if cmd and run_cmd(cmd.split(), silent=True) is not None:
            return
        run_cmd(["gnome-control-center"], silent=True)

    def open_store(self):
        run_cmd(["xdg-open", STORE_URL], silent=True)

    def open_support(self):
        run_cmd(["xdg-open", SUPPORT_URL], silent=True)

    def launch_solvy(self):
        if shutil_which("solvy"):
            run_cmd(["solvy"], silent=True)
        else:
            QtWidgets.QMessageBox.information(
                self,
                "Solvy",
                "Solvy is not installed yet.\n\nIf you have a Solvy package, install it and it will appear here automatically."
            )

    def solvy_info(self):
        QtWidgets.QMessageBox.information(
            self,
            "Solvy",
            "Solvy is Solviony’s AI assistant.\n\nEnable it when available for AI-powered workflows across Solvionyx OS."
        )


def main():
    app = QtWidgets.QApplication(sys.argv)
    w = ControlCenter()
    w.show()
    sys.exit(app.exec_())


if __name__ == "__main__":
    main()

BOOT_CHIME_CONF = "/etc/solvionyx/audio/boot-chime.conf"

def get_boot_chime():
    try:
        with open(BOOT_CHIME_CONF) as f:
            return "enabled=true" in f.read()
    except:
        return True  # default ON

def set_boot_chime(enabled: bool):
    with open(BOOT_CHIME_CONF, "w") as f:
        f.write(f"enabled={'true' if enabled else 'false'}\n")
