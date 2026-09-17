#!/usr/bin/env python3
import json
import os
import sys
import subprocess
import platform
from PyQt5 import QtGui, QtCore, QtWidgets

# Layout pieces QSS cannot express -- a painted hero, a coloured icon
# chip, a card that lays itself out. See widgets.py.
from widgets import Card, Hero, IconChip, RailRow, StatusCard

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


# --- facts for the overview, all read from the machine -----------------------
#
# Each of these returns None when the thing genuinely is not there, and the
# UI omits the row. A control centre that invents a battery on a desktop, or
# shows "Unknown" in five places, is worse than one that shows four true rows.

def firewall_state() -> tuple[str, bool]:
    """(text, ok). Reads the real state, unprivileged.

    The Security card used to say "Active" whenever the ufw BINARY existed,
    which is not the same question at all -- an installed-but-off firewall
    reported as protection. solvionyx-firewall answers it without root by
    reading ufw.conf and asking systemd, so the panel never needs a password
    to tell the truth.
    """
    out = sh_out(["solvionyx-firewall", "--json"])
    if out:
        try:
            state = json.loads(out)
            if not state.get("installed"):
                return "Not installed", False
            if state.get("active") and state.get("enabled"):
                return "Active (incoming blocked)", True
            return state.get("detail", "Inactive"), False
        except ValueError:
            pass
    return ("Not installed" if not shutil_which("ufw") else "Unknown"), False


def battery_state():
    base = "/sys/class/power_supply"
    try:
        entries = sorted(os.listdir(base))
    except OSError:
        return None
    for entry in entries:
        path = os.path.join(base, entry)
        try:
            with open(os.path.join(path, "type")) as fh:
                if fh.read().strip() != "Battery":
                    continue
            with open(os.path.join(path, "capacity")) as fh:
                pct = fh.read().strip()
            status = "Unknown"
            try:
                with open(os.path.join(path, "status")) as fh:
                    status = fh.read().strip()
            except OSError:
                pass
            return f"{status} ({pct}%)"
        except OSError:
            continue
    return None


def network_state():
    out = sh_out(["nmcli", "-t", "-f", "TYPE,STATE,CONNECTION", "device"])
    if not out:
        return None
    for line in out.splitlines():
        parts = line.split(":")
        if len(parts) < 3 or parts[0] in ("loopback", "bridge"):
            continue
        if parts[1].startswith("connected"):
            kind = {"wifi": "Wi-Fi", "ethernet": "Wired"}.get(parts[0], parts[0])
            return f"Connected ({kind})"
    return "Not connected"


def display_state():
    out = sh_out(["xrandr"])
    if out:
        for line in out.splitlines():
            if "*" in line:
                return line.split()[0]
    return None


def audio_state():
    try:
        with open("/proc/asound/cards") as fh:
            for line in fh:
                if "]:" in line:
                    return line.split("]:", 1)[1].strip().split(" - ")[-1][:32]
    except OSError:
        pass
    return None


def uptime_text():
    try:
        with open("/proc/uptime") as fh:
            seconds = int(float(fh.read().split()[0]))
    except (OSError, ValueError, IndexError):
        return None
    hours, minutes = divmod(seconds // 60, 60)
    if hours:
        return f"{hours} hour{'s' if hours != 1 else ''}, {minutes} minutes"
    return f"{minutes} minutes"


def disk_usage():
    """(used_bytes, total_bytes) for the root filesystem."""
    try:
        st = os.statvfs("/")
    except OSError:
        return None
    total = st.f_blocks * st.f_frsize
    free = st.f_bavail * st.f_frsize
    return total - free, total


def human_bytes(value) -> str:
    size = float(value)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if size < 1024 or unit == "TB":
            return f"{size:.0f} {unit}" if unit == "B" else f"{size:.1f} {unit}"
        size /= 1024
    return f"{value} B"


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
    """Aurora layout: a dark rail of sections, a hero, and a grid of cards.

    The previous window was one long dark column built from ui/main.ui, which
    put every section on screen at once and pushed Quick Actions below the
    fold. main.ui is no longer loaded -- this layout is nested and
    property-driven in ways Designer expresses badly -- but every piece of
    logic behind it is unchanged: the same status readers, the same update
    worker, the same Solviony ID and Cloud code paths, wired to widgets with
    the same names.
    """

    NAV = [
        ("overview",        "Overview"),
        ("system",          "System"),
        ("accounts",        "Accounts"),
        ("cloud",           "Cloud"),
        ("updates",         "Updates"),
        ("security",        "Security"),
        ("devices",         "Devices"),
        ("applications",    "Applications"),
        ("network",         "Network"),
        ("personalization", "Personalization"),
        ("power",           "Power"),
        ("troubleshooting", "Troubleshooting"),
    ]

    HERO_IMAGES = [
        "/usr/share/backgrounds/solvionyx/aurora/aurora-planetary-lake.png",
        "/usr/share/backgrounds/solvionyx/aurora/aurora-lakefront-city.png",
        "/usr/share/backgrounds/solvionyx/aurora/aurora-waves.png",
        os.path.join(BASE, "..", "branding", "wallpapers", "aurora",
                     "aurora-planetary-lake.png"),
    ]

    def __init__(self):
        super().__init__()
        self.setWindowTitle("Solvionyx Control Center")
        self.resize(1240, 820)
        self.setMinimumSize(1020, 680)

        qss = os.path.join(BASE, "ui/style.qss")
        if os.path.exists(qss):
            with open(qss) as fh:
                self.setStyleSheet(fh.read())

        root = QtWidgets.QWidget()
        root.setObjectName("root")
        self.setCentralWidget(root)
        outer = QtWidgets.QHBoxLayout(root)
        outer.setContentsMargins(0, 0, 0, 0)
        outer.setSpacing(0)

        outer.addWidget(self._build_sidebar())

        right = QtWidgets.QVBoxLayout()
        right.setContentsMargins(0, 0, 0, 0)
        right.setSpacing(0)
        right.addWidget(self._build_hero())

        self.stack = QtWidgets.QStackedWidget()
        right.addWidget(self.stack, 1)
        right.addWidget(self._build_footer())
        outer.addLayout(right, 1)

        # The update preferences live in a real gschema (org.solvionyx.updates),
        # not a config file. It may legitimately be absent -- update-manager is
        # a separate package -- so the prefs degrade instead of raising, which
        # is why _load_update_prefs guards on it too.
        self._update_settings = None
        try:
            import gi
            gi.require_version("Gio", "2.0")
            from gi.repository import Gio
            source = Gio.SettingsSchemaSource.get_default()
            if source is not None and source.lookup("org.solvionyx.updates", True):
                self._update_settings = Gio.Settings.new("org.solvionyx.updates")
        except Exception:  # noqa: BLE001 -- no GI, no schema, no dconf
            self._update_settings = None

        self._pages = {}
        self._pages["overview"] = self._build_overview()
        for key, title in self.NAV[1:]:
            self._pages[key] = self._build_section_page(key, title)
        for key, _ in self.NAV:
            self.stack.addWidget(self._pages[key])

        self._select("overview")
        self.refresh()

    # -- chrome ---------------------------------------------------------------

    def _build_sidebar(self) -> QtWidgets.QWidget:
        side = QtWidgets.QWidget()
        side.setObjectName("sidebar")
        side.setFixedWidth(236)
        col = QtWidgets.QVBoxLayout(side)
        col.setContentsMargins(16, 20, 16, 16)
        col.setSpacing(6)

        brand = QtWidgets.QVBoxLayout()
        brand.setSpacing(2)
        logo = QtWidgets.QLabel()
        logo.setAlignment(QtCore.Qt.AlignCenter)
        pixmap = provider_pixmap("solvionyx", 64) or provider_pixmap("solviony-cloud", 64)
        if pixmap is not None:
            logo.setPixmap(pixmap)
        brand.addWidget(logo)
        name = QtWidgets.QLabel("Solvionyx")
        name.setObjectName("brandName")
        name.setAlignment(QtCore.Qt.AlignCenter)
        brand.addWidget(name)
        sub = QtWidgets.QLabel("Control Center")
        sub.setObjectName("brandSub")
        sub.setAlignment(QtCore.Qt.AlignCenter)
        brand.addWidget(sub)
        col.addLayout(brand)
        col.addSpacing(16)

        self._nav_buttons = {}
        for key, title in self.NAV:
            btn = QtWidgets.QToolButton()
            btn.setObjectName("navItem")
            btn.setText(f"   {title}")
            btn.setCheckable(True)
            btn.setAutoExclusive(True)
            btn.setToolButtonStyle(QtCore.Qt.ToolButtonTextOnly)
            btn.setSizePolicy(QtWidgets.QSizePolicy.Expanding,
                              QtWidgets.QSizePolicy.Fixed)
            btn.clicked.connect(lambda _c, k=key: self._select(k))
            col.addWidget(btn)
            self._nav_buttons[key] = btn

        col.addStretch(1)
        divider = QtWidgets.QFrame()
        divider.setObjectName("navDivider")
        divider.setFixedHeight(1)
        col.addWidget(divider)

        settings = QtWidgets.QToolButton()
        settings.setObjectName("navItem")
        settings.setText("   Settings")
        settings.clicked.connect(self.open_appearance)
        col.addWidget(settings)

        foot = QtWidgets.QLabel(f"{os_release().get('PRETTY_NAME', 'Solvionyx OS')}\n"
                                "Control Center v2.0")
        foot.setObjectName("sidebarFoot")
        col.addWidget(foot)
        return side

    def _build_hero(self) -> QtWidgets.QWidget:
        hero = Hero(self.HERO_IMAGES)
        row = QtWidgets.QHBoxLayout(hero)
        row.setContentsMargins(30, 20, 30, 20)

        left = QtWidgets.QVBoxLayout()
        left.setSpacing(2)
        left.addStretch(1)
        kicker = QtWidgets.QLabel("WELCOME TO")
        kicker.setObjectName("heroKicker")
        left.addWidget(kicker)
        title = QtWidgets.QLabel("Solvionyx Control Center")
        title.setObjectName("heroTitle")
        left.addWidget(title)
        subtitle = QtWidgets.QLabel("Your system. Your cloud. Your world.")
        subtitle.setObjectName("heroSub")
        left.addWidget(subtitle)
        left.addStretch(1)
        row.addLayout(left, 1)

        right = QtWidgets.QVBoxLayout()
        right.setSpacing(2)
        right.addStretch(1)
        for text, obj, align in (
            (os_release().get("PRETTY_NAME", "Solvionyx OS"), "heroOs", QtCore.Qt.AlignRight),
            ("Create  ·  Connect  ·  Accelerate", "heroWords", QtCore.Qt.AlignRight),
            ("“A smarter OS for a brighter tomorrow.”", "heroQuote", QtCore.Qt.AlignRight),
        ):
            lbl = QtWidgets.QLabel(text)
            lbl.setObjectName(obj)
            lbl.setAlignment(align)
            right.addWidget(lbl)
        right.addStretch(1)
        row.addLayout(right)
        return hero

    def _build_footer(self) -> QtWidgets.QWidget:
        foot = QtWidgets.QWidget()
        foot.setObjectName("footer")
        foot.setFixedHeight(42)
        row = QtWidgets.QHBoxLayout(foot)
        row.setContentsMargins(22, 0, 22, 0)
        left = QtWidgets.QLabel("Solvionyx  ·  Aurora Series")
        left.setObjectName("footText")
        row.addWidget(left)
        row.addStretch(1)
        right = QtWidgets.QLabel("Create  ·  Connect  ·  Accelerate")
        right.setObjectName("footText")
        row.addWidget(right)
        return foot

    def _select(self, key: str):
        self.stack.setCurrentWidget(self._pages[key])
        button = self._nav_buttons.get(key)
        if button:
            button.setChecked(True)

    @staticmethod
    def _scroll(widget) -> QtWidgets.QScrollArea:
        area = QtWidgets.QScrollArea()
        area.setWidgetResizable(True)
        area.setWidget(widget)
        return area

    # -- overview -------------------------------------------------------------

    def _build_overview(self) -> QtWidgets.QWidget:
        page = QtWidgets.QWidget()
        outer = QtWidgets.QHBoxLayout(page)
        outer.setContentsMargins(20, 18, 20, 14)
        outer.setSpacing(16)

        main = QtWidgets.QVBoxLayout()
        main.setSpacing(14)

        cards = QtWidgets.QHBoxLayout()
        cards.setSpacing(14)
        self.systemCard = StatusCard("System", "\U0001F5A5", "#3b82f6")
        self.securityCard = StatusCard("Security", "\U0001F6E1", "#16a34a")
        self.cloudCard = StatusCard("Cloud", "☁", "#0ea5e9")
        self.updatesCard = StatusCard("Updates", "⟳", "#8b5cf6")
        for card in (self.systemCard, self.securityCard, self.cloudCard, self.updatesCard):
            cards.addWidget(card, 1)
        main.addLayout(cards)

        middle = QtWidgets.QHBoxLayout()
        middle.setSpacing(14)
        middle.addWidget(self._build_storage_card(), 3)
        middle.addWidget(self._build_device_card(), 2)
        main.addLayout(middle)

        main.addWidget(self._build_accounts_card())
        main.addWidget(self._build_actions_card())
        main.addStretch(1)

        outer.addLayout(main, 1)
        outer.addWidget(self._build_rail(), 0)
        return self._scroll(page)

    def _build_storage_card(self) -> Card:
        card = Card()
        head = QtWidgets.QHBoxLayout()
        head.addWidget(QtWidgets.QLabel("\U0001F5C4"))
        title = QtWidgets.QLabel("Storage")
        title.setObjectName("sectionTitle")
        head.addWidget(title)
        head.addStretch(1)
        self.diskSummary = QtWidgets.QLabel("—")
        self.diskSummary.setObjectName("muted")
        head.addWidget(self.diskSummary)
        card.add_layout(head)

        self.diskBar = QtWidgets.QProgressBar()
        self.diskBar.setObjectName("storageBar")
        self.diskBar.setRange(0, 100)
        self.diskBar.setTextVisible(False)
        card.add(self.diskBar)

        self.diskDetail = QtWidgets.QLabel("")
        self.diskDetail.setObjectName("muted")
        card.add(self.diskDetail)
        return card

    def _build_device_card(self) -> Card:
        card = Card()
        title = QtWidgets.QLabel("This device")
        title.setObjectName("sectionTitle")
        card.add(title)

        self.deviceFacts = QtWidgets.QFormLayout()
        self.deviceFacts.setHorizontalSpacing(18)
        self.deviceFacts.setVerticalSpacing(6)
        card.add_layout(self.deviceFacts)
        return card

    def _build_accounts_card(self) -> Card:
        card = Card()
        head = QtWidgets.QHBoxLayout()
        head.addWidget(QtWidgets.QLabel("\U0001F510"))
        title = QtWidgets.QLabel("Online Accounts")
        title.setObjectName("sectionTitle")
        head.addWidget(title)
        head.addStretch(1)
        card.add_layout(head)

        row = QtWidgets.QHBoxLayout()
        row.setSpacing(12)

        cloud_box = QtWidgets.QFrame()
        cloud_box.setObjectName("railCard")
        cl = QtWidgets.QHBoxLayout(cloud_box)
        cl.setContentsMargins(12, 10, 12, 10)
        cl.setSpacing(10)
        self.accountIconLabel = QtWidgets.QLabel()
        pixmap = provider_pixmap("solviony-cloud", 34)
        if pixmap is not None:
            self.accountIconLabel.setPixmap(pixmap)
        cl.addWidget(self.accountIconLabel)
        words = QtWidgets.QVBoxLayout()
        words.setSpacing(1)
        name = QtWidgets.QLabel("Solviony Cloud")
        name.setObjectName("cardTitle")
        words.addWidget(name)
        self.accountProviderSub = QtWidgets.QLabel("Drive, Solvy and the App Store")
        self.accountProviderSub.setObjectName("muted")
        words.addWidget(self.accountProviderSub)
        self.accountCloudLabel = QtWidgets.QLabel("")
        self.accountCloudLabel.setObjectName("muted")
        words.addWidget(self.accountCloudLabel)
        cl.addLayout(words, 1)
        row.addWidget(cloud_box, 1)

        id_box = QtWidgets.QFrame()
        id_box.setObjectName("railCard")
        il = QtWidgets.QHBoxLayout(id_box)
        il.setContentsMargins(12, 10, 12, 10)
        il.setSpacing(10)
        id_icon = QtWidgets.QLabel()
        pixmap = provider_pixmap("solviony-id", 34)
        if pixmap is not None:
            id_icon.setPixmap(pixmap)
        il.addWidget(id_icon)
        id_words = QtWidgets.QVBoxLayout()
        id_words.setSpacing(1)
        self.accountStatusLabel = QtWidgets.QLabel("Checking…")
        self.accountStatusLabel.setObjectName("cardTitle")
        self.accountStatusLabel.setWordWrap(True)
        id_words.addWidget(self.accountStatusLabel)
        self.accountNoteLabel = QtWidgets.QLabel("")
        self.accountNoteLabel.setObjectName("muted")
        self.accountNoteLabel.setWordWrap(True)
        id_words.addWidget(self.accountNoteLabel)
        il.addLayout(id_words, 1)
        row.addWidget(id_box, 1)

        card.add_layout(row)
        return card

    def _build_actions_card(self) -> Card:
        card = Card()
        head = QtWidgets.QHBoxLayout()
        head.addWidget(QtWidgets.QLabel("⚡"))
        title = QtWidgets.QLabel("Quick Actions")
        title.setObjectName("sectionTitle")
        head.addWidget(title)
        head.addStretch(1)
        card.add_layout(head)

        row = QtWidgets.QHBoxLayout()
        row.setSpacing(12)
        self.cloudOpenBtn = QtWidgets.QPushButton("Open Solviony Cloud")
        self.cloudOpenBtn.setObjectName("primary")
        self.cloudOpenBtn.clicked.connect(self.open_cloud_files)
        self.cloudWebBtn = QtWidgets.QPushButton("Manage on the Web")
        self.cloudWebBtn.setObjectName("quiet")
        self.cloudWebBtn.clicked.connect(self.open_cloud_web)
        self.accountConnectBtn = QtWidgets.QPushButton("Connect Solviony ID")
        self.accountConnectBtn.setObjectName("quiet")
        self.accountConnectBtn.clicked.connect(self.connect_account)
        self.accountSignOutBtn = QtWidgets.QPushButton("Sign Out on This Device")
        self.accountSignOutBtn.setObjectName("quiet")
        self.accountSignOutBtn.clicked.connect(self.sign_out_account)
        store = QtWidgets.QPushButton("App Store")
        store.setObjectName("quiet")
        store.clicked.connect(self.open_store)
        for btn in (self.cloudOpenBtn, self.cloudWebBtn, self.accountConnectBtn,
                    self.accountSignOutBtn, store):
            row.addWidget(btn, 1)
        card.add_layout(row)
        return card

    def _build_rail(self) -> QtWidgets.QWidget:
        rail = QtWidgets.QWidget()
        rail.setFixedWidth(276)
        col = QtWidgets.QVBoxLayout(rail)
        col.setContentsMargins(0, 0, 0, 0)
        col.setSpacing(12)

        card = Card("railCard", spacing=2, margins=(0, 6, 0, 6))
        self.railStatus = RailRow("■", "System Status", "Checking…")
        self.railNetwork = RailRow("\U0001F4F6", "Network", "—", self.open_network)
        self.railBattery = RailRow("\U0001F50B", "Power", "—")
        self.railDisplay = RailRow("\U0001F5B5", "Display", "—")
        self.railAudio = RailRow("\U0001F50A", "Audio", "—")
        for row in (self.railStatus, self.railNetwork, self.railBattery,
                    self.railDisplay, self.railAudio):
            card.add(row)
        col.addWidget(card)

        promo = QtWidgets.QFrame()
        promo.setObjectName("promo")
        pl = QtWidgets.QVBoxLayout(promo)
        pl.setContentsMargins(16, 16, 16, 16)
        pl.setSpacing(6)
        icon = QtWidgets.QLabel()
        icon.setAlignment(QtCore.Qt.AlignCenter)
        pixmap = provider_pixmap("solviony-cloud", 56)
        if pixmap is not None:
            icon.setPixmap(pixmap)
        pl.addWidget(icon)
        head = QtWidgets.QLabel("Solviony")
        head.setObjectName("promoTitle")
        head.setAlignment(QtCore.Qt.AlignCenter)
        pl.addWidget(head)
        blurb = QtWidgets.QLabel("All your services. One account.")
        blurb.setObjectName("muted")
        blurb.setAlignment(QtCore.Qt.AlignCenter)
        pl.addWidget(blurb)
        open_btn = QtWidgets.QPushButton("Open Solviony Cloud")
        open_btn.setObjectName("primary")
        open_btn.clicked.connect(self.open_cloud_web)
        pl.addWidget(open_btn)
        col.addWidget(promo)

        col.addStretch(1)
        return rail

    # -- other sections -------------------------------------------------------

    def _build_section_page(self, key: str, title: str) -> QtWidgets.QWidget:
        """Real content where this app has it; a launcher where the system
        tool is the right answer.

        Inventing empty pages for Devices or Personalization would be worse
        than sending people to the tool that actually configures them -- a
        section that looks implemented and does nothing is a bug report.
        """
        page = QtWidgets.QWidget()
        col = QtWidgets.QVBoxLayout(page)
        col.setContentsMargins(24, 20, 24, 20)
        col.setSpacing(14)

        heading = QtWidgets.QLabel(title)
        heading.setObjectName("sectionTitle")
        col.addWidget(heading)

        if key == "system":
            col.addWidget(self._system_detail_card())
        elif key == "accounts":
            col.addWidget(self._build_accounts_card())
        elif key == "cloud":
            col.addWidget(self._cloud_detail_card())
        elif key == "updates":
            col.addWidget(self._updates_card())
        elif key == "security":
            col.addWidget(self._security_card())
        else:
            card = Card()
            targets = {
                "devices": ("Printers, removable drives and Bluetooth are managed by "
                            "the system settings.", "gnome-control-center", ["devices"]),
                "applications": ("Browse, install and update applications in the "
                                 "Solvionyx App Store.", None, None),
                "network": ("Wi-Fi, wired connections and VPN are managed by the "
                            "system settings.", "gnome-control-center", ["network"]),
                "personalization": ("Wallpaper, themes, fonts and the dock are managed "
                                    "by the system settings.", "gnome-control-center",
                                    ["background"]),
                "power": ("Suspend, screen blanking and battery behaviour are managed "
                          "by the system settings.", "gnome-control-center", ["power"]),
                "troubleshooting": ("Support articles, release notes and contact "
                                    "details are on the Solviony website.", None, None),
            }
            blurb, tool, args = targets.get(key, ("", None, None))
            text = QtWidgets.QLabel(blurb)
            text.setObjectName("cardValue")
            text.setWordWrap(True)
            card.add(text)

            btn = QtWidgets.QPushButton("Open")
            btn.setObjectName("primary")
            btn.setMaximumWidth(220)
            if key == "applications":
                btn.setText("Open App Store")
                btn.clicked.connect(self.open_store)
            elif key == "troubleshooting":
                btn.setText("Open Support")
                btn.clicked.connect(self.open_support)
            elif tool:
                btn.setText(f"Open {title} Settings")
                btn.clicked.connect(lambda _c, t=tool, a=args: run_cmd([t] + (a or []), silent=True))
            card.add(btn)
            col.addWidget(card)

        col.addStretch(1)
        return self._scroll(page)

    def _system_detail_card(self) -> Card:
        card = Card()
        form = QtWidgets.QFormLayout()
        form.setHorizontalSpacing(24)
        form.setVerticalSpacing(8)
        rel = os_release()
        for label, value in (
            ("Operating system", rel.get("PRETTY_NAME", "Solvionyx OS")),
            ("Version", rel.get("VERSION", rel.get("VERSION_ID", "Aurora"))),
            ("Kernel", platform.release()),
            ("Architecture", platform.machine()),
            ("Desktop", detect_desktop()),
            ("Hostname", platform.node()),
            ("Secure Boot", secure_boot_state()),
            ("Uptime", uptime_text() or "—"),
        ):
            key_lbl = QtWidgets.QLabel(label)
            key_lbl.setObjectName("muted")
            val_lbl = QtWidgets.QLabel(str(value))
            val_lbl.setObjectName("cardValue")
            form.addRow(key_lbl, val_lbl)
        card.add_layout(form)
        return card

    def _cloud_detail_card(self) -> Card:
        card = Card()
        self.cloudStorageBar = QtWidgets.QProgressBar()
        self.cloudStorageBar.setObjectName("storageBar")
        self.cloudStorageBar.setRange(0, 100)
        self.cloudStorageBar.setTextVisible(True)
        self.cloudStorageBar.setFormat("Storage: checking…")
        card.add(self.cloudStorageBar)

        self.cloudDetailLabel = QtWidgets.QLabel("")
        self.cloudDetailLabel.setObjectName("muted")
        self.cloudDetailLabel.setWordWrap(True)
        card.add(self.cloudDetailLabel)

        row = QtWidgets.QHBoxLayout()
        row.setSpacing(12)
        open_files = QtWidgets.QPushButton("Open Solviony Cloud")
        open_files.setObjectName("primary")
        open_files.clicked.connect(self.open_cloud_files)
        manage = QtWidgets.QPushButton("Manage on the Web")
        manage.setObjectName("quiet")
        manage.clicked.connect(self.open_cloud_web)
        row.addWidget(open_files)
        row.addWidget(manage)
        row.addStretch(1)
        card.add_layout(row)
        return card

    def _updates_card(self) -> Card:
        card = Card()
        self.updatesStatusLabel = QtWidgets.QLabel("Checking…")
        self.updatesStatusLabel.setObjectName("cardValue")
        self.updatesStatusLabel.setWordWrap(True)
        card.add(self.updatesStatusLabel)

        row = QtWidgets.QHBoxLayout()
        row.setSpacing(12)
        self.updatesCheckBtn = QtWidgets.QPushButton("Check Now")
        self.updatesCheckBtn.setObjectName("primary")
        self.updatesCheckBtn.clicked.connect(self.refresh_updates)
        self.updatesInstallBtn = QtWidgets.QPushButton("Install All")
        self.updatesInstallBtn.setObjectName("quiet")
        self.updatesInstallBtn.clicked.connect(self.install_all_updates)
        self.updatesInstallBtn.setEnabled(False)
        row.addWidget(self.updatesCheckBtn)
        row.addWidget(self.updatesInstallBtn)
        row.addStretch(1)
        card.add_layout(row)

        prefs = QtWidgets.QHBoxLayout()
        prefs.setSpacing(12)
        prefs.addWidget(QtWidgets.QLabel("Check:"))
        self.updatesFrequencyCombo = QtWidgets.QComboBox()
        self.updatesFrequencyCombo.addItems(["hourly", "daily", "weekly", "never"])
        prefs.addWidget(self.updatesFrequencyCombo)
        self.updatesAutoDownloadCheck = QtWidgets.QCheckBox("Auto-download")
        prefs.addWidget(self.updatesAutoDownloadCheck)
        self.updatesAutoSecurityCheck = QtWidgets.QCheckBox("Auto-install security")
        prefs.addWidget(self.updatesAutoSecurityCheck)
        prefs.addWidget(QtWidgets.QLabel("On metered:"))
        self.updatesMeteredCombo = QtWidgets.QComboBox()
        self.updatesMeteredCombo.addItems(["never", "wifi-only", "always"])
        prefs.addWidget(self.updatesMeteredCombo)
        prefs.addStretch(1)
        card.add_layout(prefs)

        self.updatesHistoryLabel = QtWidgets.QLabel("")
        self.updatesHistoryLabel.setObjectName("muted")
        self.updatesHistoryLabel.setWordWrap(True)
        card.add(self.updatesHistoryLabel)

        self._load_update_prefs()
        for widget in (self.updatesFrequencyCombo, self.updatesMeteredCombo):
            widget.currentTextChanged.connect(self._save_update_prefs)
        for widget in (self.updatesAutoDownloadCheck, self.updatesAutoSecurityCheck):
            widget.stateChanged.connect(self._save_update_prefs)
        return card

    def _security_card(self) -> Card:
        card = Card()
        form = QtWidgets.QFormLayout()
        form.setHorizontalSpacing(24)
        form.setVerticalSpacing(8)
        for label, value in (
            ("Secure Boot", secure_boot_state()),
            ("Firewall", firewall_state()[0]),
            ("Automatic security updates",
             "Enabled" if os.path.exists("/etc/apt/apt.conf.d/51solvionyx-unattended")
             else "Not configured"),
        ):
            key_lbl = QtWidgets.QLabel(label)
            key_lbl.setObjectName("muted")
            val_lbl = QtWidgets.QLabel(str(value))
            val_lbl.setObjectName("cardValue")
            form.addRow(key_lbl, val_lbl)
        card.add_layout(form)
        return card

    # -- data -----------------------------------------------------------------

    def refresh(self):
        rel = os_release()
        secure = secure_boot_state()

        self.systemCard.set_state("Healthy", "good")
        self.systemCard.set_lines([
            (rel.get("PRETTY_NAME", "Solvionyx OS"), None),
            (f"Kernel {platform.release()}", "muted"),
            (f"Architecture {platform.machine()}", "muted"),
        ])

        secure_ok = "enabled" in str(secure).lower()
        fw_text, fw_ok = firewall_state()
        auto_ok = os.path.exists("/etc/apt/apt.conf.d/51solvionyx-unattended")

        # "Protected" is claimed only when the firewall is genuinely up. Secure
        # Boot reports Unknown on hardware that exposes no EFI variable, and
        # refusing to claim protection we cannot verify is the point.
        self.securityCard.set_state("Protected" if fw_ok else "Review",
                                    "good" if fw_ok else "warn")
        self.securityCard.set_lines([
            (f"Firewall: {fw_text}", "tick" if fw_ok else "cross"),
            (f"Secure Boot: {secure}", "tick" if secure_ok else "cross"),
            ("Automatic security updates", "tick" if auto_ok else "cross"),
        ])

        usage = disk_usage()
        if usage:
            used, total = usage
            percent = int(round(used / total * 100)) if total else 0
            self.diskBar.setValue(percent)
            self.diskSummary.setText(
                f"{human_bytes(used)} of {human_bytes(total)} used ({percent}%)")
            self.diskDetail.setText(f"Free: {human_bytes(total - used)}")

        while self.deviceFacts.count():
            item = self.deviceFacts.takeAt(0)
            if item.widget():
                item.widget().deleteLater()
        for label, value in (
            ("Device", platform.node()),
            ("Architecture", platform.machine()),
            ("Desktop", detect_desktop()),
            ("Uptime", uptime_text() or "—"),
        ):
            key_lbl = QtWidgets.QLabel(label)
            key_lbl.setObjectName("muted")
            val_lbl = QtWidgets.QLabel(str(value))
            val_lbl.setObjectName("cardValue")
            self.deviceFacts.addRow(key_lbl, val_lbl)

        self.railStatus.set_value("All systems operational")
        self.railNetwork.set_value(network_state() or "Unknown")
        battery = battery_state()
        # No battery is a fact about the machine, not a gap to paper over.
        self.railBattery.set_value(battery or "On AC power")
        self.railDisplay.set_value(display_state() or "Unknown")
        self.railAudio.set_value(audio_state() or "Unknown")

        self.refresh_account()
        self.refresh_updates()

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

    def _load_update_prefs(self):
        s = self._update_settings
        if not s:
            return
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
