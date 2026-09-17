/* Solvionyx Dashboard -- Aurora widgets overlay
 *
 * Targets GNOME Shell 43 (Debian 12 ships 43.9), so this uses the legacy
 * `imports.gi` module system rather than the ESM style of Shell 45+.
 *
 * Design tokens come from design/AURORA-DESIGN.md: radius-lg 20px for cards,
 * radius-xl 28px for the sheet, 20px card padding, 16px gaps, Inter.
 *
 * Every widget reads REAL data: Gvc for volume, /proc/stat and /proc/meminfo
 * for CPU and memory, UPower for battery, MPRIS over D-Bus for media,
 * Shell.AppSystem for pinned apps, GLib.DateTime for the clock and calendar,
 * org.gnome.desktop.notifications for Do Not Disturb, and this extension's own
 * GSettings for tasks. Each card is constructed inside a try/catch and degrades
 * to a placeholder line on failure, so one unavailable source -- no battery in
 * a VM, no media player running -- cannot take the whole dashboard down.
 */

const { GObject, St, Clutter, GLib, Gio, Shell } = imports.gi;
const Main = imports.ui.main;
const PanelMenu = imports.ui.panelMenu;
const ModalDialog = imports.ui.modalDialog;
const DND = imports.ui.dnd;
const ExtensionUtils = imports.misc.extensionUtils;

// ── helpers ──────────────────────────────────────────────────────────────────

// The live dashboard, set by the extension object in enable(). Cards use
// closeDashboard() to dismiss the sheet after acting (launching an app, say)
// without holding a reference to it.
let _dashboard = null;

function closeDashboard() {
    if (_dashboard)
        _dashboard.close();
}

/** Let a label wrap instead of forcing its card wider than the screen.
 *
 * St.Label does not wrap by default -- it grows. Three cards each sized to
 * their longest unbroken sentence pushed the sheet past the monitor edge and
 * the right-hand column was clipped.
 */
function wrapped(label) {
    try {
        label.clutter_text.line_wrap = true;
        label.clutter_text.line_wrap_mode = imports.gi.Pango.WrapMode.WORD_CHAR;
        label.clutter_text.ellipsize = imports.gi.Pango.EllipsizeMode.NONE;
    } catch (e) {}
    return label;
}

/** Time-aware greeting for the sheet header. */
function _greeting() {
    const hour = GLib.DateTime.new_now_local().get_hour();
    if (hour < 12) return 'Good morning!';
    if (hour < 18) return 'Good afternoon!';
    return 'Good evening!';
}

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

        // A stable identifier for this card, used to save and restore the
        // user's chosen order. Derived from the title rather than the class
        // name, because GObject.registerClass rewrites class names.
        this.cardId = opts.id || title.toLowerCase().replace(/[^a-z0-9]+/g, '-');

        const header = new St.BoxLayout({ style_class: 'solvionyx-card-header' });

        // AN EXPLICIT DRAG HANDLE, not a draggable card.
        //
        // Making the whole card draggable would put DND's button-press
        // handling in front of everything inside it -- the Tasks entry, the
        // media transport, the Quick Settings toggles. A grip means dragging
        // is deliberate and every control keeps working normally.
        this._grip = new St.Button({
            style_class: 'solvionyx-card-grip',
            can_focus: true,
            reactive: true,
            accessible_name: `Move the ${title} card`,
            child: new St.Icon({ icon_name: 'list-drag-handle-symbolic', icon_size: 12 }),
        });
        header.add_child(this._grip);

        this._title = new St.Label({ text: title, style_class: 'solvionyx-card-title' });
        header.add_child(this._title);
        this._headerExtra = new St.BoxLayout({ x_expand: true, x_align: Clutter.ActorAlign.END });
        header.add_child(this._headerExtra);
        this.add_child(header);

        // DND needs _delegate to find the thing being dragged. Dragging the
        // grip moves the whole card, so the delegate is the card.
        this._grip._delegate = this;
        this._draggable = DND.makeDraggable(this._grip, { restoreOnSuccess: true });
        this._draggable.connect('drag-begin', () => {
            this.add_style_class_name('solvionyx-card-dragging');
        });
        this._draggable.connect('drag-end', () => {
            this.remove_style_class_name('solvionyx-card-dragging');
        });
        this._draggable.connect('drag-cancelled', () => {
            this.remove_style_class_name('solvionyx-card-dragging');
        });

        // NOT `this.content`. Clutter.Actor already defines a GObject property
        // called `content`, of type ClutterContent, and St.BoxLayout inherits
        // it. Assigning an St.BoxLayout to it goes through Clutter's setter,
        // which rejects the type and throws -- which is exactly what happened:
        // every single card failed to construct and the dashboard opened as an
        // empty sheet with nothing but its title.
        this.body = new St.BoxLayout({
            style_class: 'solvionyx-card-content',
            vertical: true,
            x_expand: true,
        });
        this.add_child(this.body);
    }

    /** DND asks for the actor to drag. A snapshot keeps the real card in
     *  place until the drop is accepted, so a cancelled drag leaves the
     *  dashboard exactly as it was. */
    getDragActor() {
        const [w, h] = this.get_transformed_size();
        return new St.Widget({
            style_class: 'solvionyx-card solvionyx-card-dragghost',
            width: Math.max(1, Math.round(w)),
            height: Math.max(1, Math.round(h)),
            opacity: 180,
        });
    }

    getDragActorSource() {
        return this;
    }

    setBadge(text) {
        this._headerExtra.destroy_all_children();
        if (text)
            this._headerExtra.add_child(new St.Label({ text, style_class: 'solvionyx-card-badge' }));
    }

    /** Shown when a data source is genuinely unavailable. */
    setUnavailable(reason) {
        this.body.destroy_all_children();
        this.body.add_child(wrapped(new St.Label({
            text: reason,
            style_class: 'solvionyx-muted',
        })));
    }
});

// ── clock + calendar ─────────────────────────────────────────────────────────

var ClockCard = GObject.registerClass(
class SolvionyxClockCard extends Card {
    _init() {
        super._init('Clock');
        this._time = new St.Label({ style_class: 'solvionyx-clock-time' });
        this._date = new St.Label({ style_class: 'solvionyx-clock-date' });
        this.body.add_child(this._time);
        this.body.add_child(this._date);
        this._tick();
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 1, () => {
            if (this._destroyed)
                return GLib.SOURCE_REMOVE;
            this._tick();
            return GLib.SOURCE_CONTINUE;
        });

        // Clutter disposes children from C when their parent is destroyed, and
        // a JS destroy() override is NOT called for them -- so the destroy()
        // further down this class never runs for this actor and the timer
        // above survives it, firing against disposed labels forever. The
        // 'destroy' signal is emitted in both paths and is the only reliable
        // hook. See the solvionyx-desktop extension for the failure this
        // caused: 238 disposed-object errors and 714 clutter assertions in a
        // single 13-minute session, growing by one leaked timer per cycle.
        this.connect('destroy', () => {
            this._destroyed = true;
            if (this._timer) { GLib.source_remove(this._timer); this._timer = null; }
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
            this.body.add_child(this._row);

            this._bar = new St.Widget({ style_class: 'solvionyx-meter', x_expand: true });
            this._fill = new St.Widget({ style_class: 'solvionyx-meter-fill' });
            this._bar.add_child(this._fill);
            this.body.add_child(this._bar);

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
            if (this._destroyed)
                return GLib.SOURCE_REMOVE;
            this._tick();
            return GLib.SOURCE_CONTINUE;
        });
        this.connect('destroy', () => {
            this._destroyed = true;
            if (this._timer) { GLib.source_remove(this._timer); this._timer = null; }
        });
    }

    _meter(name) {
        const row = new St.BoxLayout({ style_class: 'solvionyx-row' });
        row.add_child(new St.Label({ text: name, style_class: 'solvionyx-row-label', x_expand: true }));
        const value = new St.Label({ text: '--', style_class: 'solvionyx-row-value' });
        row.add_child(value);
        this.body.add_child(row);
        const bar = new St.Widget({ style_class: 'solvionyx-meter', x_expand: true });
        const fill = new St.Widget({ style_class: 'solvionyx-meter-fill' });
        bar.add_child(fill);
        this.body.add_child(bar);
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
            this.body.add_child(this._row);
            this._bar = new St.Widget({ style_class: 'solvionyx-meter', x_expand: true });
            this._fill = new St.Widget({ style_class: 'solvionyx-meter-fill' });
            this._bar.add_child(this._fill);
            this.body.add_child(this._bar);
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
        this._artist = wrapped(new St.Label({ style_class: 'solvionyx-muted' }));
        this.body.add_child(this._title);
        this.body.add_child(this._artist);

        const controls = new St.BoxLayout({ style_class: 'solvionyx-media-controls' });
        this._mk(controls, 'media-skip-backward-symbolic', 'Previous');
        this._play = this._mk(controls, 'media-playback-start-symbolic', 'PlayPause');
        this._mk(controls, 'media-skip-forward-symbolic', 'Next');
        this.body.add_child(controls);

        this._sync();
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 3, () => {
            if (this._destroyed)
                return GLib.SOURCE_REMOVE;
            this._sync();
            return GLib.SOURCE_CONTINUE;
        });
        this.connect('destroy', () => {
            this._destroyed = true;
            if (this._timer) { GLib.source_remove(this._timer); this._timer = null; }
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
                    closeDashboard();
                });
                grid.add_child(btn);
            }
            this.body.add_child(grid);
        } catch (e) {
            this.setUnavailable('App list unavailable');
        }
    }
});

// ── calendar ─────────────────────────────────────────────────────────────────

var CalendarCard = GObject.registerClass(
class SolvionyxCalendarCard extends Card {
    _init() {
        super._init('Calendar');
        this._month = GLib.DateTime.new_now_local();
        this._grid = new St.Widget({
            layout_manager: new Clutter.GridLayout(),
            style_class: 'solvionyx-calendar',
        });
        this.body.add_child(this._grid);
        this._draw();
    }

    _draw() {
        this._grid.destroy_all_children();
        const layout = this._grid.layout_manager;
        this.setBadge(this._month.format('%B %Y'));

        // GLib weekdays run Monday=1..Sunday=7, matching a Monday-first grid.
        const names = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
        names.forEach((n, i) => {
            layout.attach(new St.Label({
                text: n,
                style_class: 'solvionyx-calendar-head',
            }), i, 0, 1, 1);
        });

        const first = GLib.DateTime.new_local(
            this._month.get_year(), this._month.get_month(), 1, 0, 0, 0);
        const offset = first.get_day_of_week() - 1;
        const daysInMonth = first.add_months(1).add_days(-1).get_day_of_month();

        const today = GLib.DateTime.new_now_local();
        const isThisMonth = today.get_year() === first.get_year() &&
                            today.get_month() === first.get_month();

        for (let day = 1; day <= daysInMonth; day++) {
            const cell = offset + day - 1;
            const label = new St.Label({
                text: `${day}`,
                style_class: isThisMonth && day === today.get_day_of_month()
                    ? 'solvionyx-calendar-today'
                    : 'solvionyx-calendar-day',
            });
            layout.attach(label, cell % 7, Math.floor(cell / 7) + 1, 1, 1);
        }
    }
});

// ── focus (do not disturb) ───────────────────────────────────────────────────

var FocusCard = GObject.registerClass(
class SolvionyxFocusCard extends Card {
    _init() {
        super._init('Focus');
        try {
            // show-banners=false is exactly what GNOME's own "Do Not Disturb"
            // toggle writes, so this stays in sync with the Quick Settings one.
            this._settings = new Gio.Settings({
                schema_id: 'org.gnome.desktop.notifications',
            });
            this._label = wrapped(new St.Label({ style_class: 'solvionyx-row-label' }));
            this.body.add_child(this._label);

            this._button = new St.Button({ style_class: 'solvionyx-pill-button' });
            this._button.connect('clicked', () => {
                this._settings.set_boolean(
                    'show-banners', !this._settings.get_boolean('show-banners'));
            });
            this.body.add_child(this._button);

            this._id = this._settings.connect('changed::show-banners', () => this._sync());
            this._sync();
        } catch (e) {
            this.setUnavailable('Notification settings unavailable');
        }
    }

    _sync() {
        const quiet = !this._settings.get_boolean('show-banners');
        this._label.text = quiet ? 'Do Not Disturb is on' : 'Notifications are showing';
        this._button.label = quiet ? 'Turn off' : 'Turn on Do Not Disturb';
        this._button.remove_style_class_name('solvionyx-pill-button-active');
        if (quiet)
            this._button.add_style_class_name('solvionyx-pill-button-active');
    }

    destroy() {
        try { if (this._settings && this._id) this._settings.disconnect(this._id); } catch (e) {}
        super.destroy();
    }
});

// ── tasks ────────────────────────────────────────────────────────────────────

var TasksCard = GObject.registerClass(
class SolvionyxTasksCard extends Card {
    _init() {
        super._init('Tasks');
        this._settings = ExtensionUtils.getSettings();

        this._list = new St.BoxLayout({
            style_class: 'solvionyx-task-list',
            vertical: true,
            x_expand: true,
        });
        this.body.add_child(this._list);

        this._entry = new St.Entry({
            style_class: 'solvionyx-entry',
            hint_text: 'Add a task…',
            can_focus: true,
            x_expand: true,
        });
        this._entry.clutter_text.connect('activate', () => this._add());
        this.body.add_child(this._entry);

        this._id = this._settings.connect('changed::tasks', () => this._draw());
        this._draw();
    }

    _add() {
        const text = this._entry.get_text().trim();
        if (!text)
            return;
        const tasks = this._settings.get_strv('tasks');
        tasks.push(`0:${text}`);
        this._settings.set_strv('tasks', tasks);
        this._entry.set_text('');
    }

    _draw() {
        this._list.destroy_all_children();
        const tasks = this._settings.get_strv('tasks');
        if (tasks.length === 0) {
            this._list.add_child(wrapped(new St.Label({
                text: 'Nothing on the list',
                style_class: 'solvionyx-muted',
            })));
            this.setBadge(null);
            return;
        }

        const open = tasks.filter(t => !t.startsWith('1:')).length;
        this.setBadge(`${open} open`);

        // Only the first few fit the card; the rest stay in the setting.
        tasks.slice(0, 5).forEach((raw, index) => {
            const done = raw.startsWith('1:');
            const text = raw.slice(2);
            const row = new St.BoxLayout({ style_class: 'solvionyx-task-row' });

            // Unchecked is a bordered empty box drawn in CSS rather than the
            // stock checkbox-symbolic icon, so the empty and ticked states
            // share one shape and only the fill changes. (checkbox-symbolic
            // does exist in both Adwaita and Papirus -- this is a look
            // choice, not a workaround.)
            const check = new St.Button({
                style_class: done
                    ? 'solvionyx-check solvionyx-check-done'
                    : 'solvionyx-check',
            });
            if (done) {
                check.set_child(new St.Icon({
                    icon_name: 'object-select-symbolic',
                    icon_size: 14,
                }));
            } else {
                check.set_child(new St.Widget({ style_class: 'solvionyx-check-empty' }));
            }
            check.connect('clicked', () => this._toggle(index));
            row.add_child(check);

            row.add_child(new St.Label({
                text,
                style_class: done ? 'solvionyx-task-done' : 'solvionyx-task',
                x_expand: true,
            }));

            const remove = new St.Button({
                style_class: 'solvionyx-icon-button',
                child: new St.Icon({ icon_name: 'window-close-symbolic', icon_size: 12 }),
            });
            remove.connect('clicked', () => this._remove(index));
            row.add_child(remove);

            this._list.add_child(row);
        });
    }

    _toggle(index) {
        const tasks = this._settings.get_strv('tasks');
        if (index >= tasks.length)
            return;
        const done = tasks[index].startsWith('1:');
        tasks[index] = `${done ? '0' : '1'}:${tasks[index].slice(2)}`;
        this._settings.set_strv('tasks', tasks);
    }

    _remove(index) {
        const tasks = this._settings.get_strv('tasks');
        if (index >= tasks.length)
            return;
        tasks.splice(index, 1);
        this._settings.set_strv('tasks', tasks);
    }

    destroy() {
        try { if (this._settings && this._id) this._settings.disconnect(this._id); } catch (e) {}
        super.destroy();
    }
});

// ── weather ──────────────────────────────────────────────────────────────────

var WeatherCard = GObject.registerClass(
class SolvionyxWeatherCard extends Card {
    /* Real forecast data, no API key and no account.
     *
     * libgweather is already in the image -- gnome-shell depends on
     * gir1.2-gweather-4.0 -- and it talks to met.no, which needs no
     * credential. The location comes from org.gnome.shell.weather, the same
     * setting GNOME Weather and the Shell's own date menu write, so a place
     * set in either turns up here with no separate configuration.
     *
     * GWeather 4 requires application_id before enabled-providers; without it
     * set_enabled_providers() fails an assertion and silently does nothing.
     */
    _init() {
        super._init('Weather');
        this._info = null;
        this._updatedId = 0;
        this._timer = 0;

        try {
            imports.gi.versions.GWeather = '4.0';
            this._GWeather = imports.gi.GWeather;
        } catch (e) {
            this.setUnavailable('Weather is unavailable on this system');
            return;
        }

        // WATCH THE KEY, do not read it once. Reading only at construction
        // meant the card stayed on "No location set yet" after the user set
        // one -- the same bug as the desktop card, from the same cause.
        try {
            this._weatherSettings = new Gio.Settings({
                schema_id: 'org.gnome.shell.weather',
            });
            this._locationsId = this._weatherSettings.connect(
                'changed::locations', () => this._rebuild());
        } catch (e) {
            logError(e, '[solvionyx-dashboard] watching the weather location');
        }

        this._start();
    }

    /** Build (or rebuild) from whatever the location setting now says. */
    _rebuild() {
        try {
            if (this._timer) { GLib.source_remove(this._timer); this._timer = 0; }
            if (this._info && this._updatedId) {
                try { this._info.disconnect(this._updatedId); } catch (e) {}
            }
            this._info = null;
            this._updatedId = 0;
            this.body.destroy_all_children();
            this._start();
        } catch (e) {
            logError(e, '[solvionyx-dashboard] rebuilding weather');
        }
    }

    _start() {
        const location = this._configuredLocation();
        if (!location) {
            this._promptForLocation();
            return;
        }

        this._buildUi();

        try {
            this._info = new this._GWeather.Info({
                application_id: 'com.solviony.SolvionyxDashboard',
                contact_info: 'https://solviony.com',
                location,
            });
            this._info.set_enabled_providers(this._GWeather.Provider.MET_NO);
            this._updatedId = this._info.connect('updated', () => this._render());
            this._info.update();
        } catch (e) {
            this.setUnavailable('Could not start the weather service');
            return;
        }

        // met.no asks for no more than hourly polling, and the data does not
        // change faster than that either.
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_LOW, 1800, () => {
            // _info is nulled on destroy; update() on it afterwards is the
            // same use-after-destroy, just half an hour apart.
            if (this._destroyed || !this._info)
                return GLib.SOURCE_REMOVE;
            try { this._info.update(); } catch (e) {}
            return GLib.SOURCE_CONTINUE;
        });
        this.connect('destroy', () => {
            this._destroyed = true;
            if (this._timer) { GLib.source_remove(this._timer); this._timer = null; }
        });
    }

    /** The place set in GNOME Weather or the Shell's date menu, or null. */
    _configuredLocation() {
        try {
            const world = this._GWeather.Location.get_world();
            if (!world)
                return null;
            const settings = new Gio.Settings({ schema_id: 'org.gnome.shell.weather' });
            const stored = settings.get_value('locations');
            const n = stored ? stored.n_children() : 0;
            for (let i = 0; i < n; i++) {
                // deserialize() is an instance method on the world root, not
                // a static on Location.
                const loc = world.deserialize(stored.get_child_value(i));
                if (loc)
                    return loc;
            }
        } catch (e) {
            logError(e, '[solvionyx-dashboard] reading weather location');
        }
        return null;
    }

    _promptForLocation() {
        this.body.destroy_all_children();
        this.body.add_child(wrapped(new St.Label({
            text: 'No location set yet.',
            style_class: 'solvionyx-muted',
        })));
        const button = new St.Button({
            style_class: 'solvionyx-pill-button',
            label: 'Choose a location',
            can_focus: true,
        });
        button.connect('clicked', () => {
            // Hand off to whichever weather UI exists rather than building a
            // location picker here; whatever is set there lands in the same
            // GSettings key this card reads.
            const app = Shell.AppSystem.get_default().lookup_app('org.gnome.Weather.desktop');
            if (app)
                app.activate();
            else
                Gio.AppInfo.launch_default_for_uri('https://solviony.com/support', null);
            closeDashboard();
        });
        this.body.add_child(button);
    }

    _buildUi() {
        const now = new St.BoxLayout({ style_class: 'solvionyx-weather-now' });
        this._icon = new St.Icon({
            icon_name: 'weather-severe-alert-symbolic',
            style_class: 'solvionyx-weather-icon',
            icon_size: 42,
        });
        now.add_child(this._icon);

        const text = new St.BoxLayout({ vertical: true, x_expand: true });
        this._temp = new St.Label({ text: '--', style_class: 'solvionyx-weather-temp' });
        this._conditions = wrapped(new St.Label({
            text: 'Fetching forecast…',
            style_class: 'solvionyx-muted',
        }));
        text.add_child(this._temp);
        text.add_child(this._conditions);
        now.add_child(text);
        this.body.add_child(now);

        this._hours = new St.BoxLayout({ style_class: 'solvionyx-weather-hours' });
        this.body.add_child(this._hours);
    }

    _render() {
        try {
            if (!this._info || !this._info.is_valid()) {
                this._conditions.text = 'Forecast unavailable right now';
                return;
            }
            this.setBadge(this._info.get_location_name());
            this._temp.text = this._info.get_temp();
            // get_sky() is the useful half ("Overcast"); get_conditions() is
            // often just "-" when there is nothing notable happening.
            const conditions = this._info.get_conditions();
            this._conditions.text = (conditions && conditions !== '-')
                ? conditions : this._info.get_sky();
            this._icon.icon_name = this._info.get_symbolic_icon_name();

            this._hours.destroy_all_children();
            const forecast = this._info.get_forecast_list() || [];
            for (const entry of forecast.slice(0, 4)) {
                const [ok, stamp] = entry.get_value_update();
                if (!ok)
                    continue;
                const when = GLib.DateTime.new_from_unix_local(stamp);
                const col = new St.BoxLayout({
                    vertical: true,
                    style_class: 'solvionyx-weather-hour',
                });
                col.add_child(new St.Label({
                    text: when.format('%H:%M'),
                    style_class: 'solvionyx-weather-hour-time',
                }));
                col.add_child(new St.Icon({
                    icon_name: entry.get_symbolic_icon_name(),
                    icon_size: 16,
                    style_class: 'solvionyx-weather-hour-icon',
                }));
                col.add_child(new St.Label({
                    text: entry.get_temp(),
                    style_class: 'solvionyx-weather-hour-temp',
                }));
                this._hours.add_child(col);
            }
        } catch (e) {
            logError(e, '[solvionyx-dashboard] rendering weather');
        }
    }

    destroy() {
        if (this._timer) { GLib.source_remove(this._timer); this._timer = 0; }
        if (this._weatherSettings && this._locationsId) {
            try { this._weatherSettings.disconnect(this._locationsId); } catch (e) {}
            this._locationsId = 0;
        }
        this._weatherSettings = null;
        try {
            if (this._info && this._updatedId)
                this._info.disconnect(this._updatedId);
        } catch (e) {}
        this._info = null;
        super.destroy();
    }
});

// ── system (the concept's left column) ───────────────────────────────────────

var SystemCard = GObject.registerClass(
class SolvionyxSystemCard extends Card {
    /* CPU, memory, storage and battery in one place, with a plain-language
     * verdict underneath.
     *
     * Storage is read with GLib's own filesystem query rather than by shelling
     * out to df -- one fewer process per refresh, and no output parsing to get
     * wrong. Battery reuses the same UPower display device the Battery card
     * uses, and is simply omitted on a machine without one instead of showing
     * a meaningless 0%.
     */
    _init() {
        super._init('System');
        this._prev = null;
        this._rows = {};

        this._rows.cpu = this._meter('CPU', 'cpu');
        this._rows.memory = this._meter('Memory', 'memory');
        this._rows.storage = this._meter('Storage', 'storage');

        this._battery = null;
        try {
            const UPower = imports.gi.UPowerGlib;
            const client = UPower.Client.new_full(null);
            const device = client.get_display_device();
            if (device && device.kind !== UPower.DeviceKind.UNKNOWN) {
                this._battery = device;
                this._rows.battery = this._meter('Battery', 'battery');
            }
        } catch (e) {
            // No battery, or no UPower. Either way the row is simply absent.
        }

        this._health = wrapped(new St.Label({
            text: 'Checking…',
            style_class: 'solvionyx-health',
        }));
        this.body.add_child(this._health);

        this._tick();
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 3, () => {
            if (this._destroyed)
                return GLib.SOURCE_REMOVE;
            this._tick();
            return GLib.SOURCE_CONTINUE;
        });

        // Same reason as every other timer here: Clutter disposes children
        // from C and the destroy() override below never runs for them.
        this.connect('destroy', () => {
            this._destroyed = true;
            if (this._timer) { GLib.source_remove(this._timer); this._timer = null; }
        });
    }

    _meter(name, key) {
        const row = new St.BoxLayout({ style_class: 'solvionyx-sys-row' });
        row.add_child(new St.Label({
            text: name,
            style_class: 'solvionyx-sys-name',
            x_expand: true,
        }));
        const value = new St.Label({ text: '--', style_class: 'solvionyx-sys-value' });
        row.add_child(value);
        this.body.add_child(row);

        const bar = new St.Widget({ style_class: 'solvionyx-meter', x_expand: true });
        const fill = new St.Widget({ style_class: `solvionyx-meter-fill solvionyx-fill-${key}` });
        bar.add_child(fill);
        this.body.add_child(bar);
        return { value, fill };
    }

    _set(row, pct, text) {
        if (!row) return;
        const clamped = Math.max(0, Math.min(100, Math.round(pct)));
        row.value.text = text;
        row.fill.style = `width: ${clamped}%;`;
        return clamped;
    }

    _tick() {
        const pressure = [];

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
                        const pct = (1 - di / dt) * 100;
                        pressure.push(this._set(this._rows.cpu, pct, `${Math.round(pct)}%`));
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
                const pct = (1 - avail / total) * 100;
                pressure.push(this._set(this._rows.memory, pct,
                    `${((total - avail) / 1048576).toFixed(1)} / ${(total / 1048576).toFixed(1)} GB`));
            }
        }

        try {
            const info = Gio.File.new_for_path('/').query_filesystem_info(
                'filesystem::size,filesystem::free', null);
            const size = info.get_attribute_uint64('filesystem::size');
            const free = info.get_attribute_uint64('filesystem::free');
            if (size > 0) {
                const gb = n => (n / 1073741824).toFixed(0);
                const pct = (1 - free / size) * 100;
                pressure.push(this._set(this._rows.storage, pct,
                    `${gb(size - free)} / ${gb(size)} GB`));
            }
        } catch (e) {}

        if (this._battery) {
            try {
                const pct = this._battery.percentage;
                // Battery is the one meter where a FULL bar is good news, so
                // it is deliberately left out of the pressure verdict below.
                this._set(this._rows.battery, pct, `${Math.round(pct)}%`);
            } catch (e) {}
        }

        const worst = pressure.length ? Math.max(...pressure) : 0;
        if (worst >= 90) {
            this._health.text = 'Running low on resources.';
            this._health.style_class = 'solvionyx-health solvionyx-health-warn';
        } else {
            this._health.text = 'System is healthy. All systems running smoothly.';
            this._health.style_class = 'solvionyx-health';
        }
    }

    destroy() {
        if (this._timer) { GLib.source_remove(this._timer); this._timer = 0; }
        super.destroy();
    }
});

// ── quick toggles (the concept's Wi-Fi / Bluetooth / Dark / Night Light row) ──

var TogglesCard = GObject.registerClass(
class SolvionyxTogglesCard extends Card {
    /* Four switches that drive the REAL settings, not a mock.
     *
     * Dark Mode and Night Light are plain GSettings keys. Wi-Fi and Bluetooth
     * are not -- they belong to NetworkManager and bluez over D-Bus - so those
     * two report state and hand off to the relevant Settings panel rather than
     * pretending to flip a radio this card does not own.
     */
    _init() {
        super._init('Quick Settings');
        const grid = new St.Widget({
            layout_manager: new Clutter.GridLayout(),
            style_class: 'solvionyx-toggle-grid',
        });
        const layout = grid.layout_manager;

        const tiles = [
            ['Wi-Fi', 'network-wireless-symbolic', () => this._openPanel('wifi'), null],
            ['Bluetooth', 'bluetooth-symbolic', () => this._openPanel('bluetooth'), null],
            ['Dark Mode', 'weather-clear-night-symbolic', null, {
                schema: 'org.gnome.desktop.interface',
                key: 'color-scheme',
                get: v => v === 'prefer-dark',
                set: on => on ? 'prefer-dark' : 'default',
                type: 'string',
            }],
            ['Night Light', 'night-light-symbolic', null, {
                schema: 'org.gnome.settings-daemon.plugins.color',
                key: 'night-light-enabled',
                type: 'boolean',
            }],
        ];

        this._settings = [];
        tiles.forEach(([label, icon, onClick, binding], i) => {
            const tile = this._tile(label, icon, onClick, binding);
            layout.attach(tile, i % 2, Math.floor(i / 2), 1, 1);
        });
        this.body.add_child(grid);
    }

    _tile(label, iconName, onClick, binding) {
        const button = new St.Button({
            style_class: 'solvionyx-toggle',
            can_focus: true,
            accessible_name: label,
        });
        const box = new St.BoxLayout({ vertical: true, style_class: 'solvionyx-toggle-inner' });
        box.add_child(new St.Icon({
            icon_name: iconName,
            icon_size: 20,
            style_class: 'solvionyx-toggle-icon',
        }));
        box.add_child(new St.Label({ text: label, style_class: 'solvionyx-toggle-label' }));
        const state = new St.Label({ text: '', style_class: 'solvionyx-toggle-state' });
        box.add_child(state);
        button.set_child(box);

        if (binding) {
            let settings = null;
            try {
                settings = new Gio.Settings({ schema_id: binding.schema });
            } catch (e) {
                state.text = 'Unavailable';
                return button;
            }
            const read = () => binding.type === 'boolean'
                ? settings.get_boolean(binding.key)
                : binding.get(settings.get_string(binding.key));
            const sync = () => {
                const on = read();
                state.text = on ? 'On' : 'Off';
                button.remove_style_class_name('solvionyx-toggle-on');
                if (on) button.add_style_class_name('solvionyx-toggle-on');
            };
            button.connect('clicked', () => {
                const next = !read();
                if (binding.type === 'boolean')
                    settings.set_boolean(binding.key, next);
                else
                    settings.set_string(binding.key, binding.set(next));
            });
            const id = settings.connect(`changed::${binding.key}`, sync);
            this._settings.push([settings, id]);
            sync();
        } else {
            state.text = 'Settings';
            button.connect('clicked', () => { onClick(); closeDashboard(); });
        }
        return button;
    }

    _openPanel(panel) {
        try {
            GLib.spawn_command_line_async(`gnome-control-center ${panel}`);
        } catch (e) {
            logError(e, `[solvionyx-dashboard] opening ${panel}`);
        }
    }

    destroy() {
        for (const [settings, id] of this._settings || []) {
            try { settings.disconnect(id); } catch (e) {}
        }
        this._settings = [];
        super.destroy();
    }
});

// ── the dashboard sheet ──────────────────────────────────────────────────────

var Dashboard = GObject.registerClass(
class SolvionyxDashboard extends ModalDialog.ModalDialog {
    _init() {
        super._init({ styleClass: 'solvionyx-dashboard', destroyOnClose: false });

        const sheet = new St.BoxLayout({ style_class: 'solvionyx-sheet', vertical: true });

        // Header: title and subtitle on the left, a time-aware greeting on the
        // right, per the concept.
        const head = new St.BoxLayout({ style_class: 'solvionyx-sheet-header' });
        const titleBox = new St.BoxLayout({ vertical: true, x_expand: true });
        titleBox.add_child(new St.Label({
            text: 'Dashboard',
            style_class: 'solvionyx-sheet-title',
        }));
        titleBox.add_child(new St.Label({
            text: 'Your system at a glance',
            style_class: 'solvionyx-sheet-subtitle',
        }));
        head.add_child(titleBox);

        const greetBox = new St.BoxLayout({ vertical: true, x_align: Clutter.ActorAlign.END });
        greetBox.add_child(new St.Label({
            text: _greeting(),
            style_class: 'solvionyx-greeting',
        }));
        greetBox.add_child(new St.Label({
            text: 'A brighter tomorrow starts here.',
            style_class: 'solvionyx-greeting-sub',
        }));
        head.add_child(greetBox);
        sheet.add_child(head);

        // THREE COLUMNS, not stacked rows. The concept groups by topic --
        // system state on the left, apps in the middle, everything ambient on
        // the right -- which reads far better than nine equal tiles in a grid.
        this._cards = [];
        const columns = new St.BoxLayout({ style_class: 'solvionyx-columns' });
        const colLeft = new St.BoxLayout({
            vertical: true, style_class: 'solvionyx-column solvionyx-column-left',
        });
        const colMid = new St.BoxLayout({
            vertical: true, style_class: 'solvionyx-column solvionyx-column-mid',
        });
        const colRight = new St.BoxLayout({
            vertical: true, style_class: 'solvionyx-column solvionyx-column-right',
        });

        // One broken widget must not take the dashboard down -- but it must not
        // vanish either. The first version only called logError() here, so when
        // a bug in the Card base class made all nine cards throw, the dashboard
        // opened as a bare sheet with nothing in it and no indication why. The
        // failure now shows up in the sheet where someone will actually see it.
        // Columns are drop targets. DND looks for _delegate on the actor
        // under the pointer, walking up until it finds one.
        this._columns = [colLeft, colMid, colRight];
        this._columns.forEach((col, index) => {
            col._delegate = {
                handleDragOver: (source) =>
                    (source instanceof Card)
                        ? DND.DragMotionResult.MOVE_DROP
                        : DND.DragMotionResult.NO_DROP,
                acceptDrop: (source) => this._moveCard(source, index),
            };
        });

        const add = (row, Klass, label) => {
            try {
                const c = new Klass();
                row.add_child(c);
                this._cards.push(c);
            } catch (e) {
                logError(e, `[solvionyx-dashboard] ${label} failed to construct`);
                const fallback = new St.BoxLayout({
                    style_class: 'solvionyx-card solvionyx-card-broken',
                    vertical: true,
                });
                fallback.add_child(new St.Label({
                    text: label,
                    style_class: 'solvionyx-card-title',
                }));
                fallback.add_child(new St.Label({
                    text: 'This widget failed to load.',
                    style_class: 'solvionyx-muted',
                }));
                fallback.add_child(new St.Label({
                    text: String(e.message || e),
                    style_class: 'solvionyx-error-detail',
                }));
                row.add_child(fallback);
            }
        };

        this._addCard = add;
        add(colLeft, SystemCard, 'System');
        add(colLeft, ClockCard, 'Clock');
        add(colLeft, CalendarCard, 'Calendar');

        add(colMid, AppsCard, 'Apps');
        add(colMid, TasksCard, 'Tasks');
        add(colMid, MediaCard, 'Media');

        add(colRight, WeatherCard, 'Weather');
        add(colRight, PerformanceCard, 'Performance');
        add(colRight, TogglesCard, 'Quick Settings');
        add(colRight, VolumeCard, 'Volume');
        add(colRight, FocusCard, 'Focus');

        // Battery only earns a card of its own where SystemCard has not
        // already got a battery row -- otherwise it is the same number twice.
        if (!this._cards.some(c => c._rows && c._rows.battery))
            add(colRight, BatteryCard, 'Battery');

        columns.add_child(colLeft);
        columns.add_child(colMid);
        columns.add_child(colRight);

        // Apply whatever arrangement the user last chose.
        this._restoreOrder();

        // Scrolled, so a short screen gets a scrollbar instead of clipping the
        // bottom of the right-hand column.
        const scroller = new St.ScrollView({
            style_class: 'solvionyx-scroll',
            hscrollbar_policy: St.PolicyType.NEVER,
            vscrollbar_policy: St.PolicyType.AUTOMATIC,
            x_expand: true,
            y_expand: true,
        });
        scroller.add_actor(columns);
        sheet.add_child(scroller);

        // The sheet used to end with a "PEOPLE TECHNOLOGY A BRIGHTER TOMORROW"
        // strapline. Removed on request: it repeated on the login screen and
        // in Welcome, and a slogan on a system panel is noise rather than
        // information.

        this.contentLayout.add_child(sheet);

        const closeButton = this.addButton({
            label: 'Close',
            action: () => this.close(),
            key: Clutter.KEY_Escape,
        });
        // ModalDialog's button box is a homogeneous Clutter.BoxLayout, so a
        // single button is allocated the full width of the sheet and rendered
        // as one enormous bar. It still gets that allocation -- it just no
        // longer fills it.
        if (closeButton) {
            closeButton.x_expand = false;
            closeButton.x_align = Clutter.ActorAlign.CENTER;
        }

        // CLICK ANYWHERE OUTSIDE THE SHEET TO DISMISS IT.
        //
        // ModalDialog does not do this: it is built for confirmation dialogs
        // that must be answered, so the only ways out are its buttons and
        // Escape. The dashboard is a glanceable panel, not a question, and
        // every comparable GNOME surface (Quick Settings, the calendar, an
        // app menu) closes when you click away from it.
        //
        // The whole ModalDialog actor is reactive and spans the stage, and
        // Clutter bubbles button presses up to it -- including presses that
        // landed on a card -- so the handler has to decide by POSITION, not
        // by which actor is under the pointer. Comparing against the sheet's
        // transformed rectangle avoids depending on picking APIs that have
        // moved between shell versions.
        this.connect('button-press-event', (actor, event) => {
            const [x, y] = event.get_coords();
            const [dx, dy] = this.dialogLayout.get_transformed_position();
            const [dw, dh] = this.dialogLayout.get_transformed_size();

            if (x >= dx && x <= dx + dw && y >= dy && y <= dy + dh)
                return Clutter.EVENT_PROPAGATE;   // inside: leave it alone

            this.close(event.get_time());
            return Clutter.EVENT_STOP;
        });
    }

    /** Settings for this extension, or null if the schema is unavailable.
     *  Named _orderSettings, not _settings: a Card subclass already uses
     *  `this._settings` as a property, and a method sharing that name is a
     *  trap for whoever moves code between the two next. */
    _orderSettings() {
        if (this._settingsObj !== undefined)
            return this._settingsObj;
        try {
            this._settingsObj = ExtensionUtils.getSettings();
        } catch (e) {
            logError(e, '[solvionyx-dashboard] card order will not persist');
            this._settingsObj = null;
        }
        return this._settingsObj;
    }

    /** Move a card into a column and remember it. */
    _moveCard(card, columnIndex) {
        try {
            const target = this._columns[columnIndex];
            if (!target || !(card instanceof Card))
                return false;
            const parent = card.get_parent();
            if (parent === target)
                return true;              // dropped where it already was
            if (parent)
                parent.remove_child(card);
            target.add_child(card);
            this._saveOrder();
            return true;
        } catch (e) {
            logError(e, '[solvionyx-dashboard] moving a card');
            return false;
        }
    }

    _saveOrder() {
        const settings = this._orderSettings();
        if (!settings)
            return;
        const order = [];
        this._columns.forEach((col, index) => {
            for (const child of col.get_children()) {
                if (child instanceof Card && child.cardId)
                    order.push(`${index}|${child.cardId}`);
            }
        });
        try {
            settings.set_strv('card-order', order);
        } catch (e) {
            logError(e, '[solvionyx-dashboard] saving card order');
        }
    }

    _restoreOrder() {
        const settings = this._orderSettings();
        if (!settings)
            return;
        let saved = [];
        try {
            saved = settings.get_strv('card-order');
        } catch (e) {
            return;
        }
        if (!saved.length)
            return;                        // never rearranged; built-in layout

        // Index the cards that actually exist right now. A saved entry naming
        // a card this version no longer builds is ignored, and a card the
        // saved order never heard of keeps its default place -- so neither an
        // old nor a new layout can make a card disappear.
        const byId = new Map();
        for (const c of this._cards) {
            if (c.cardId)
                byId.set(c.cardId, c);
        }

        for (const entry of saved) {
            const sep = entry.indexOf('|');
            if (sep < 0)
                continue;
            const col = parseInt(entry.slice(0, sep), 10);
            const id = entry.slice(sep + 1);
            const card = byId.get(id);
            const target = this._columns[col];
            if (!card || !target)
                continue;
            try {
                const parent = card.get_parent();
                if (parent)
                    parent.remove_child(card);
                target.add_child(card);
            } catch (e) {
                logError(e, `[solvionyx-dashboard] restoring ${id}`);
            }
        }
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

        this._toggle = () => {
            if (!_dashboard)
                _dashboard = new Dashboard();
            if (_dashboard.state === ModalDialog.State.OPENED ||
                _dashboard.state === ModalDialog.State.OPENING)
                _dashboard.close();
            else
                _dashboard.open();
        };

        if (this._settings.get_boolean('show-indicator')) {
            this._indicator = new Indicator(this._toggle);
            Main.panel.addToStatusArea('solvionyx-dashboard', this._indicator, 0, 'right');
        }

        // Keyboard shortcut (default <Super>w). A clash with an existing
        // binding must not stop the panel button from working, so this is
        // allowed to fail on its own.
        try {
            Main.wm.addKeybinding('toggle-dashboard', this._settings,
                imports.gi.Meta.KeyBindingFlags.NONE,
                Shell.ActionMode.NORMAL | Shell.ActionMode.OVERVIEW,
                this._toggle);
        } catch (e) {
            logError(e, '[solvionyx-dashboard] could not register <Super>W');
        }
    }

    disable() {
        try { Main.wm.removeKeybinding('toggle-dashboard'); } catch (e) {}
        if (_dashboard) {
            try { _dashboard.close(); } catch (e) {}
            try { _dashboard.destroy(); } catch (e) {}
            _dashboard = null;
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
