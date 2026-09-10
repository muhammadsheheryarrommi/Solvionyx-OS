/* Solvionyx Dashboard -- Aurora widgets overlay
 *
 * Targets GNOME Shell 43 (Debian 12 ships 43.9), so this uses the legacy
 * `imports.gi` module system rather than the ESM style of Shell 45+.
 *
 * Design tokens come from design/AURORA-DESIGN.md: radius-lg 20px for cards,
 * radius-xl 28px for the sheet, 20px card padding, 16px gaps, Inter.
 *
 * Every widget reads REAL data (Gvc for volume, /proc for CPU and memory,
 * UPower for battery, MPRIS for media). Each one is constructed inside a
 * try/catch and degrades to a placeholder line on failure, so one unavailable
 * source -- no battery in a VM, no media player running -- cannot take the
 * whole dashboard down with it.
 */

const { GObject, St, Clutter, GLib, Gio, Shell } = imports.gi;
const Main = imports.ui.main;
const PanelMenu = imports.ui.panelMenu;
const ModalDialog = imports.ui.modalDialog;
const ExtensionUtils = imports.misc.extensionUtils;

const Me = ExtensionUtils.getCurrentExtension();

// ── helpers ──────────────────────────────────────────────────────────────────

const _decoder = new TextDecoder('utf-8');

function _readFile(path) {
    try {
        const [ok, bytes] = GLib.file_get_contents(path);
        if (!ok) return null;
        return _decoder.decode(bytes);
    } catch (e) {
        return null;
    }
}

/** A single Aurora card. */
var Card = GObject.registerClass(
class SolvionyxCard extends St.BoxLayout {
    _init(title, opts = {}) {
        super._init({
            style_class: 'solvionyx-card',
            vertical: true,
            x_expand: true,
            y_expand: !!opts.expand,
        });

        const header = new St.BoxLayout({ style_class: 'solvionyx-card-header' });
        this._title = new St.Label({ text: title, style_class: 'solvionyx-card-title' });
        header.add_child(this._title);
        this._headerExtra = new St.BoxLayout({ x_expand: true, x_align: Clutter.ActorAlign.END });
        header.add_child(this._headerExtra);
        this.add_child(header);

        this.content = new St.BoxLayout({
            style_class: 'solvionyx-card-content',
            vertical: true,
            x_expand: true,
        });
        this.add_child(this.content);
    }

    setBadge(text) {
        this._headerExtra.destroy_all_children();
        if (text)
            this._headerExtra.add_child(new St.Label({ text, style_class: 'solvionyx-card-badge' }));
    }

    /** Shown when a data source is genuinely unavailable. */
    setUnavailable(reason) {
        this.content.destroy_all_children();
        this.content.add_child(new St.Label({
            text: reason,
            style_class: 'solvionyx-muted',
        }));
    }
});

// ── clock + calendar ─────────────────────────────────────────────────────────

var ClockCard = GObject.registerClass(
class SolvionyxClockCard extends Card {
    _init() {
        super._init('Clock');
        this._time = new St.Label({ style_class: 'solvionyx-clock-time' });
        this._date = new St.Label({ style_class: 'solvionyx-clock-date' });
        this.content.add_child(this._time);
        this.content.add_child(this._date);
        this._tick();
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 1, () => {
            this._tick();
            return GLib.SOURCE_CONTINUE;
        });
    }

    _tick() {
        const now = GLib.DateTime.new_now_local();
        this._time.text = now.format('%H:%M:%S');
        this._date.text = now.format('%A, %e %B %Y');
    }

    destroy() {
        if (this._timer) { GLib.source_remove(this._timer); this._timer = null; }
        super.destroy();
    }
});

// ── volume ───────────────────────────────────────────────────────────────────

var VolumeCard = GObject.registerClass(
class SolvionyxVolumeCard extends Card {
    _init() {
        super._init('Volume');
        try {
            const Volume = imports.ui.status.volume;
            this._control = Volume.getMixerControl();
            this._row = new St.BoxLayout({ style_class: 'solvionyx-row' });
            this._icon = new St.Icon({ icon_name: 'audio-volume-high-symbolic',
                                       style_class: 'solvionyx-row-icon' });
            this._label = new St.Label({ style_class: 'solvionyx-row-label', x_expand: true });
            this._pct = new St.Label({ style_class: 'solvionyx-row-value' });
            this._row.add_child(this._icon);
            this._row.add_child(this._label);
            this._row.add_child(this._pct);
            this.content.add_child(this._row);

            this._bar = new St.Widget({ style_class: 'solvionyx-meter', x_expand: true });
            this._fill = new St.Widget({ style_class: 'solvionyx-meter-fill' });
            this._bar.add_child(this._fill);
            this.content.add_child(this._bar);

            this._sinkId = this._control.connect('default-sink-changed', () => this._sync());
            this._sync();
        } catch (e) {
            this.setUnavailable('Audio control unavailable');
        }
    }

    _sync() {
        try {
            const sink = this._control.get_default_sink();
            if (!sink) { this._label.text = 'No output device'; this._pct.text = ''; return; }
            this._label.text = sink.get_description() || 'Output';
            const frac = sink.volume / this._control.get_vol_max_norm();
            const pct = Math.round(frac * 100);
            this._pct.text = `${pct}%`;
            this._fill.style = `width: ${Math.max(0, Math.min(100, pct))}%;`;
            // Re-arm the volume listener only when the sink itself changed --
            // disconnecting with an id that belongs to a different object is a
            // silent no-op at best and a warning at worst.
            if (this._sink !== sink) {
                if (this._sink && this._volId) {
                    try { this._sink.disconnect(this._volId); } catch (e) {}
                }
                this._sink = sink;
                this._volId = sink.connect('notify::volume', () => this._sync());
            }
        } catch (e) {
            this.setUnavailable('Audio control unavailable');
        }
    }

    destroy() {
        try {
            if (this._sink && this._volId) this._sink.disconnect(this._volId);
            if (this._control && this._sinkId) this._control.disconnect(this._sinkId);
        } catch (e) {}
        super.destroy();
    }
});

// ── performance (CPU / memory from /proc) ────────────────────────────────────

var PerformanceCard = GObject.registerClass(
class SolvionyxPerformanceCard extends Card {
    _init() {
        super._init('Performance');
        this._cpu = this._meter('CPU');
        this._mem = this._meter('Memory');
        this._prev = null;
        this._tick();
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 2, () => {
            this._tick();
            return GLib.SOURCE_CONTINUE;
        });
    }

    _meter(name) {
        const row = new St.BoxLayout({ style_class: 'solvionyx-row' });
        row.add_child(new St.Label({ text: name, style_class: 'solvionyx-row-label', x_expand: true }));
        const value = new St.Label({ text: '--', style_class: 'solvionyx-row-value' });
        row.add_child(value);
        this.content.add_child(row);
        const bar = new St.Widget({ style_class: 'solvionyx-meter', x_expand: true });
        const fill = new St.Widget({ style_class: 'solvionyx-meter-fill' });
        bar.add_child(fill);
        this.content.add_child(bar);
        return { value, fill };
    }

    _tick() {
        // CPU: delta of busy vs total jiffies between samples.
        const stat = _readFile('/proc/stat');
        if (stat) {
            const line = stat.split('\n')[0].trim().split(/\s+/).slice(1).map(Number);
            if (line.length >= 4 && line.every(n => !isNaN(n))) {
                const idle = line[3] + (line[4] || 0);
                const total = line.reduce((a, b) => a + b, 0);
                if (this._prev) {
                    const dt = total - this._prev.total;
                    const di = idle - this._prev.idle;
                    if (dt > 0) {
                        const pct = Math.max(0, Math.min(100, Math.round((1 - di / dt) * 100)));
                        this._cpu.value.text = `${pct}%`;
                        this._cpu.fill.style = `width: ${pct}%;`;
                    }
                }
                this._prev = { idle, total };
            }
        }

        const mem = _readFile('/proc/meminfo');
        if (mem) {
            const get = k => {
                const m = mem.match(new RegExp(`^${k}:\\s+(\\d+)`, 'm'));
                return m ? parseInt(m[1], 10) : null;
            };
            const total = get('MemTotal'), avail = get('MemAvailable');
            if (total && avail !== null) {
                const pct = Math.max(0, Math.min(100, Math.round((1 - avail / total) * 100)));
                const usedGb = ((total - avail) / 1048576).toFixed(1);
                const totalGb = (total / 1048576).toFixed(1);
                this._mem.value.text = `${usedGb} / ${totalGb} GB`;
                this._mem.fill.style = `width: ${pct}%;`;
            }
        }
    }

    destroy() {
        if (this._timer) { GLib.source_remove(this._timer); this._timer = null; }
        super.destroy();
    }
});

// ── battery (UPower) ─────────────────────────────────────────────────────────

var BatteryCard = GObject.registerClass(
class SolvionyxBatteryCard extends Card {
    _init() {
        super._init('Battery');
        try {
            const UPower = imports.gi.UPowerGlib;
            this._client = UPower.Client.new_full(null);
            this._device = this._client.get_display_device();
            if (!this._device || this._device.kind === UPower.DeviceKind.UNKNOWN) {
                this.setUnavailable('No battery on this system');
                return;
            }
            this._row = new St.BoxLayout({ style_class: 'solvionyx-row' });
            this._state = new St.Label({ style_class: 'solvionyx-row-label', x_expand: true });
            this._pct = new St.Label({ style_class: 'solvionyx-row-value' });
            this._row.add_child(this._state);
            this._row.add_child(this._pct);
            this.content.add_child(this._row);
            this._bar = new St.Widget({ style_class: 'solvionyx-meter', x_expand: true });
            this._fill = new St.Widget({ style_class: 'solvionyx-meter-fill' });
            this._bar.add_child(this._fill);
            this.content.add_child(this._bar);
            this._id = this._device.connect('notify', () => this._sync());
            this._sync();
        } catch (e) {
            this.setUnavailable('Battery information unavailable');
        }
    }

    _sync() {
        try {
            const UPower = imports.gi.UPowerGlib;
            const pct = Math.round(this._device.percentage);
            this._pct.text = `${pct}%`;
            this._fill.style = `width: ${pct}%;`;
            const charging = this._device.state === UPower.DeviceState.CHARGING ||
                             this._device.state === UPower.DeviceState.FULLY_CHARGED;
            this._state.text = charging ? 'Charging' : 'On battery';
        } catch (e) {}
    }

    destroy() {
        try { if (this._device && this._id) this._device.disconnect(this._id); } catch (e) {}
        super.destroy();
    }
});

// ── media (MPRIS) ────────────────────────────────────────────────────────────

var MediaCard = GObject.registerClass(
class SolvionyxMediaCard extends Card {
    _init() {
        super._init('Media');
        this._title = new St.Label({ style_class: 'solvionyx-media-title' });
        this._artist = new St.Label({ style_class: 'solvionyx-muted' });
        this.content.add_child(this._title);
        this.content.add_child(this._artist);

        const controls = new St.BoxLayout({ style_class: 'solvionyx-media-controls' });
        this._mk(controls, 'media-skip-backward-symbolic', 'Previous');
        this._play = this._mk(controls, 'media-playback-start-symbolic', 'PlayPause');
        this._mk(controls, 'media-skip-forward-symbolic', 'Next');
        this.content.add_child(controls);

        this._sync();
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 3, () => {
            this._sync();
            return GLib.SOURCE_CONTINUE;
        });
    }

    _mk(box, iconName, method) {
        const btn = new St.Button({
            style_class: 'solvionyx-icon-button',
            child: new St.Icon({ icon_name: iconName, icon_size: 18 }),
        });
        btn.connect('clicked', () => this._call(method));
        box.add_child(btn);
        return btn;
    }

    /** First MPRIS player on the bus, if any. */
    _player() {
        try {
            const bus = Gio.DBus.session;
            const reply = bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus',
                'org.freedesktop.DBus', 'ListNames', null, null,
                Gio.DBusCallFlags.NONE, 500, null);
            const names = reply.deep_unpack()[0];
            return names.find(n => n.startsWith('org.mpris.MediaPlayer2.')) || null;
        } catch (e) {
            return null;
        }
    }

    _call(method) {
        const name = this._player();
        if (!name) return;
        try {
            Gio.DBus.session.call_sync(name, '/org/mpris/MediaPlayer2',
                'org.mpris.MediaPlayer2.Player', method, null, null,
                Gio.DBusCallFlags.NONE, 500, null);
            this._sync();
        } catch (e) {}
    }

    _sync() {
        const name = this._player();
        if (!name) {
            this._title.text = 'Nothing playing';
            this._artist.text = 'Start a media player to control it here';
            return;
        }
        try {
            const reply = Gio.DBus.session.call_sync(name, '/org/mpris/MediaPlayer2',
                'org.freedesktop.DBus.Properties', 'Get',
                new GLib.Variant('(ss)', ['org.mpris.MediaPlayer2.Player', 'Metadata']),
                null, Gio.DBusCallFlags.NONE, 500, null);
            const md = reply.deep_unpack()[0].deep_unpack();
            const title = md['xesam:title'] ? md['xesam:title'].deep_unpack() : 'Unknown track';
            const artists = md['xesam:artist'] ? md['xesam:artist'].deep_unpack() : [];
            this._title.text = title;
            this._artist.text = Array.isArray(artists) ? artists.join(', ') : String(artists);
        } catch (e) {
            this._title.text = 'Nothing playing';
            this._artist.text = '';
        }
    }

    destroy() {
        if (this._timer) { GLib.source_remove(this._timer); this._timer = null; }
        super.destroy();
    }
});

// ── apps (favourites launcher) ───────────────────────────────────────────────

var AppsCard = GObject.registerClass(
class SolvionyxAppsCard extends Card {
    _init() {
        super._init('Apps');
        try {
            const grid = new St.BoxLayout({ style_class: 'solvionyx-app-grid' });
            const favs = global.settings.get_strv('favorite-apps').slice(0, 8);
            if (favs.length === 0) {
                this.setUnavailable('No pinned apps yet');
                return;
            }
            for (const id of favs) {
                const app = Shell.AppSystem.get_default().lookup_app(id);
                if (!app) continue;
                const btn = new St.Button({ style_class: 'solvionyx-app-button' });
                btn.set_child(app.create_icon_texture(40));
                btn.connect('clicked', () => {
                    app.activate();
                    if (Me._dashboard) Me._dashboard.close();
                });
                grid.add_child(btn);
            }
            this.content.add_child(grid);
        } catch (e) {
            this.setUnavailable('App list unavailable');
        }
    }
});

// ── the dashboard sheet ──────────────────────────────────────────────────────

var Dashboard = GObject.registerClass(
class SolvionyxDashboard extends ModalDialog.ModalDialog {
    _init() {
        super._init({ styleClass: 'solvionyx-dashboard', destroyOnClose: false });

        const sheet = new St.BoxLayout({ style_class: 'solvionyx-sheet', vertical: true });

        const head = new St.BoxLayout({ style_class: 'solvionyx-sheet-header' });
        head.add_child(new St.Label({ text: 'Dashboard', style_class: 'solvionyx-sheet-title' }));
        sheet.add_child(head);

        // Two rows of cards, 16px gaps per AURORA-DESIGN.md Sec 3.
        this._cards = [];
        const row1 = new St.BoxLayout({ style_class: 'solvionyx-row-group' });
        const row2 = new St.BoxLayout({ style_class: 'solvionyx-row-group' });

        const add = (row, Klass) => {
            try {
                const c = new Klass();
                row.add_child(c);
                this._cards.push(c);
            } catch (e) {
                // One broken widget must not take the dashboard down.
                logError(e, `[solvionyx-dashboard] ${Klass.name} failed to construct`);
            }
        };

        add(row1, ClockCard);
        add(row1, VolumeCard);
        add(row1, PerformanceCard);
        add(row2, AppsCard);
        add(row2, MediaCard);
        add(row2, BatteryCard);

        sheet.add_child(row1);
        sheet.add_child(row2);
        this.contentLayout.add_child(sheet);

        this.addButton({
            label: 'Close',
            action: () => this.close(),
            key: Clutter.KEY_Escape,
        });
    }

    destroy() {
        for (const c of this._cards) {
            try { c.destroy(); } catch (e) {}
        }
        this._cards = [];
        super.destroy();
    }
});

// ── panel indicator ──────────────────────────────────────────────────────────

var Indicator = GObject.registerClass(
class SolvionyxIndicator extends PanelMenu.Button {
    _init(onClick) {
        super._init(0.0, 'Solvionyx Dashboard', true);
        this.add_child(new St.Icon({
            icon_name: 'view-grid-symbolic',
            style_class: 'system-status-icon',
        }));
        this._onClick = onClick;
    }

    vfunc_event(event) {
        if (event.type() === Clutter.EventType.BUTTON_PRESS ||
            event.type() === Clutter.EventType.TOUCH_BEGIN) {
            this._onClick();
            return Clutter.EVENT_STOP;
        }
        return Clutter.EVENT_PROPAGATE;
    }
});

// ── extension entry points ───────────────────────────────────────────────────

class SolvionyxDashboardExtension {
    enable() {
        this._settings = ExtensionUtils.getSettings();
        this._dashboard = null;

        this._toggle = () => {
            if (!this._dashboard)
                this._dashboard = new Dashboard();
            Me._dashboard = this._dashboard;
            if (this._dashboard.state === ModalDialog.State.OPENED ||
                this._dashboard.state === ModalDialog.State.OPENING)
                this._dashboard.close();
            else
                this._dashboard.open();
        };

        if (this._settings.get_boolean('show-indicator')) {
            this._indicator = new Indicator(this._toggle);
            Main.panel.addToStatusArea('solvionyx-dashboard', this._indicator, 0, 'right');
        }

        // Keyboard shortcut (default <Super>w).
        Main.wm.addKeybinding('toggle-dashboard', this._settings,
            imports.gi.Meta.KeyBindingFlags.NONE,
            Shell.ActionMode.NORMAL | Shell.ActionMode.OVERVIEW,
            this._toggle);
    }

    disable() {
        try { Main.wm.removeKeybinding('toggle-dashboard'); } catch (e) {}
        if (this._dashboard) {
            try { this._dashboard.close(); } catch (e) {}
            try { this._dashboard.destroy(); } catch (e) {}
            this._dashboard = null;
            Me._dashboard = null;
        }
        if (this._indicator) {
            this._indicator.destroy();
            this._indicator = null;
        }
        this._settings = null;
    }
}

function init() {
    return new SolvionyxDashboardExtension();
}
