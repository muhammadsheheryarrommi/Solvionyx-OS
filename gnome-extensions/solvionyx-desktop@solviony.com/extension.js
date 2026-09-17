/* Solvionyx Desktop -- the Aurora desktop surface
 *
 * WHAT THIS IS
 * ------------
 * The desktop from the Aurora concept: a time-aware greeting addressed to the
 * signed-in person, the "Ask Solvy" bar, four quick-start tiles, and a glass
 * card carrying the date, a large clock, live weather and a line of copy.
 *
 * WHY IT IS CHROME AND NOT A BACKGROUND ACTOR
 * -------------------------------------------
 * The obvious place for desktop widgets is Main.layoutManager._backgroundGroup,
 * which sits inside global.window_group beneath every window. Actors there are
 * drawn correctly and are completely dead to input: mutter builds the shell's
 * input region from the chrome LayoutManager tracks, and an untracked actor
 * contributes nothing to it, so clicks fall straight through. A search bar and
 * four buttons that cannot be clicked are not worth shipping.
 *
 * So this is real chrome -- addChrome() with the two widget columns tracked
 * for input -- which puts it in uiGroup, above windows. That would be wrong on
 * its own, so visibility is driven explicitly: the surface is shown only when
 * the desktop is actually what you are looking at, meaning no ordinary window
 * is present on the active workspace and the overview is closed. Open anything
 * and it gets out of the way; close everything and it comes back. That is also
 * how people expect desktop widgets to behave, so the constraint and the
 * design agree.
 *
 * affectsStruts is false: this must never shrink the work area that windows
 * are tiled and maximised into.
 *
 * WHAT IT DOES NOT DO
 * -------------------
 * No file management, no desktop icons, no second launcher. Every tile
 * activates a real installed application through Shell.AppSystem and is not
 * drawn at all when that application is absent, so the row never offers
 * something that cannot happen. The Solvy bar hands its text to the existing
 * Solvy launcher; it does not talk to any model itself.
 *
 * Targets GNOME Shell 43 (Debian 12), so legacy `imports.gi`, not ESM.
 */

const { GObject, St, Clutter, GLib, Gio, Shell, Meta, Pango } = imports.gi;
const Main = imports.ui.main;
const Layout = imports.ui.layout;
const Util = imports.misc.util;

const SOLVY_LAUNCHER = '/opt/solvionyx-ai/ai_launcher.py';

// Rotated by day-of-year so the line is stable for a whole day rather than
// changing under the user every time the clock ticks.
const LINES = [
    'A brighter tomorrow starts with what you create today.',
    'Every big thing began as somebody’s small idea.',
    'Build once. Share everywhere.',
    'The best tool is the one that gets out of your way.',
    'Progress is a series of good mornings.',
    'Create. Connect. Accelerate.',
    'Your machine should feel like it is on your side.',
];

/** Log without ever throwing out of a caller. */
function warn(e, what) {
    try {
        logError(e, `[solvionyx-desktop] ${what}`);
    } catch (_) {
        // Throwing out of the desktop surface is not an improvement.
    }
}

/** Run fn, swallowing and logging anything it throws. */
function guarded(what, fn) {
    try {
        return fn();
    } catch (e) {
        warn(e, what);
        return undefined;
    }
}

/** The person's name, as they would want to be greeted. */
function displayName() {
    // g_get_real_name() returns the literal string "Unknown" (not null, not
    // empty) when the GECOS field is blank, which is the default for an
    // account Calamares created without a full name. Checking for it is not
    // paranoia -- it is the common case on a fresh install.
    let name = '';
    try {
        name = GLib.get_real_name() || '';
    } catch (e) {
        name = '';
    }
    if (!name || name === 'Unknown')
        name = guarded('user name', () => GLib.get_user_name()) || '';
    if (!name)
        return 'there';
    // "reese" -> "Reese"; a real GECOS name is left exactly as written.
    const first = name.split(/[\s,]+/)[0];
    return first.charAt(0).toUpperCase() + first.slice(1);
}

function greetingFor(hour) {
    if (hour < 12)
        return 'Good Morning,';
    if (hour < 18)
        return 'Good Afternoon,';
    return 'Good Evening,';
}

/** Give a label a real wrap, which St does not do by default. */
function wrapped(label) {
    try {
        label.clutter_text.line_wrap = true;
        label.clutter_text.line_wrap_mode = Pango.WrapMode.WORD_CHAR;
        label.clutter_text.ellipsize = Pango.EllipsizeMode.NONE;
    } catch (e) {
        // A label that does not wrap still reads; failing here would not.
    }
    return label;
}

/** First installed app among `ids`, or null. */
function firstApp(ids) {
    const system = Shell.AppSystem.get_default();
    for (const id of ids) {
        const app = system.lookup_app(id);
        if (app)
            return app;
    }
    return null;
}

// ── greeting, Solvy bar and tiles (left column) ──────────────────────────────

var LeftColumn = GObject.registerClass(
class SolvionyxDesktopLeft extends St.BoxLayout {
    _init() {
        super._init({
            style_class: 'solvionyx-desktop-left',
            vertical: true,
            x_expand: true,
            y_expand: true,
            x_align: Clutter.ActorAlign.START,
            y_align: Clutter.ActorAlign.START,
        });

        const now = GLib.DateTime.new_now_local();
        this._greeting = new St.Label({
            text: greetingFor(now.get_hour()),
            style_class: 'solvionyx-desktop-greeting',
        });
        this.add_child(this._greeting);

        this.add_child(new St.Label({
            text: displayName(),
            style_class: 'solvionyx-desktop-name',
        }));

        this.add_child(new St.Label({
            text: 'C r e a t e   ·   C o n n e c t   ·   A c c e l e r a t e',
            style_class: 'solvionyx-desktop-motto',
        }));

        this._buildSolvyBar();
        this._buildTiles();

        // The greeting is wrong for at most an hour if the session spans
        // noon or 6pm. Cheap to keep honest.
        this._greetingTimer = GLib.timeout_add_seconds(
            GLib.PRIORITY_LOW, 300, () => {
                if (this._destroyed)
                    return GLib.SOURCE_REMOVE;
                this._greeting.text =
                    greetingFor(GLib.DateTime.new_now_local().get_hour());
                return GLib.SOURCE_CONTINUE;
            });

        // See the note on the clock timer: a destroy() override does not run
        // for an actor Clutter disposes as part of its parent.
        this.connect('destroy', () => {
            this._destroyed = true;
            if (this._greetingTimer) {
                GLib.source_remove(this._greetingTimer);
                this._greetingTimer = 0;
            }
        });
    }

    _buildSolvyBar() {
        const bar = new St.BoxLayout({ style_class: 'solvionyx-desktop-askbar' });

        bar.add_child(new St.Icon({
            icon_name: 'system-search-symbolic',
            icon_size: 18,
            style_class: 'solvionyx-desktop-ask-icon',
        }));

        this._entry = new St.Entry({
            style_class: 'solvionyx-desktop-ask-entry',
            hint_text: 'Ask Solvy anything...',
            can_focus: true,
            x_expand: true,
        });
        this._entry.clutter_text.connect('activate', () => {
            const text = this._entry.get_text().trim();
            this._entry.set_text('');
            this._askSolvy(text);
        });
        bar.add_child(this._entry);

        // The mic is drawn only when the voice agent is actually installed.
        // A microphone button that does nothing is a lie about a capability,
        // and this is the one control on the desktop most likely to be taken
        // literally.
        if (GLib.file_test('/opt/solvionyx-ai/voice_agent.py', GLib.FileTest.EXISTS)) {
            const mic = new St.Button({
                style_class: 'solvionyx-desktop-ask-mic',
                can_focus: true,
                reactive: true,
                accessible_name: 'Ask Solvy by voice',
                child: new St.Icon({
                    icon_name: 'audio-input-microphone-symbolic',
                    icon_size: 18,
                }),
            });
            mic.connect('clicked', () => this._askByVoice());
            bar.add_child(mic);
        }

        this.add_child(bar);
    }

    _askSolvy(text) {
        guarded('launch Solvy', () => {
            if (!GLib.file_test(SOLVY_LAUNCHER, GLib.FileTest.EXISTS)) {
                const app = firstApp(['solvionyx-ai.desktop']);
                if (app)
                    app.activate();
                return;
            }
            // Fixed argv, no shell. The typed text is an ARGUMENT, never part
            // of a command string -- there is no interpreter between here and
            // execve to interpret it. Util.spawn rather than a bare
            // GLib.spawn_async: it adds the child watch that reaps the
            // process (DO_NOT_REAP_CHILD without one leaves a zombie per
            // question asked) and reports a missing binary to the user
            // instead of failing silently.
            const argv = ['/usr/bin/python3', SOLVY_LAUNCHER];
            if (text)
                argv.push('--ask', text);
            Util.spawn(argv);
        });
    }

    _askByVoice() {
        guarded('voice ask', () => {
            // The voice agent is a per-user unit; asking it to listen now is
            // a restart of its one-shot path rather than a second recorder
            // built here.
            Util.spawn(['systemctl', '--user', 'start', 'solvy-voice-agent.service']);
            // "Hey Jarvis", not "Hey Solvy". openWakeWord ships pretrained
            // models for a fixed set of phrases and there is no Solvy one;
            // saying otherwise would send people talking to a machine that
            // is not listening for those words.
            Main.notify('Solvy', 'Say "Hey Jarvis" to start talking.');
        });
    }

    _buildTiles() {
        const row = new St.BoxLayout({ style_class: 'solvionyx-desktop-tiles' });

        const tiles = [
            ['Create', 'Get things done', 'document-edit-symbolic',
             ['org.gnome.TextEditor.desktop', 'libreoffice-writer.desktop',
              'org.gnome.gedit.desktop', 'org.gnome.TextEditor.desktop']],
            ['Explore', 'Discover apps', 'compass-symbolic',
             ['solviony-store.desktop', 'org.gnome.Software.desktop']],
            ['Connect', 'Work together', 'system-users-symbolic',
             ['thunderbird.desktop', 'org.gnome.Evolution.desktop',
              'org.gnome.Contacts.desktop']],
            ['Learn', 'Grow with AI', 'accessories-dictionary-symbolic',
             ['solvionyx-ai.desktop', 'yelp.desktop']],
        ];

        for (const [title, subtitle, iconName, appIds] of tiles) {
            const app = firstApp(appIds);
            // Not drawn when nothing can answer it. A dead tile teaches the
            // user that this row is decorative, which poisons the three that
            // do work.
            if (!app)
                continue;

            const tile = new St.Button({
                style_class: 'solvionyx-desktop-tile',
                can_focus: true,
                reactive: true,
                accessible_name: `${title}: ${subtitle}`,
            });
            // EVERY child left-aligned, including the icon.
            //
            // The icon had no alignment, so it was centred in the tile while
            // both labels sat left -- which read as four ragged tiles rather
            // than four aligned ones. x_align without x_expand does nothing
            // in Clutter (alignment only applies to an actor given extra
            // space), so both are set on each child.
            const box = new St.BoxLayout({ vertical: true, x_expand: true });
            const icon = new St.Icon({
                icon_name: iconName,
                icon_size: 26,
                style_class: 'solvionyx-desktop-tile-icon',
                x_expand: true,
                x_align: Clutter.ActorAlign.START,
            });
            box.add_child(icon);
            box.add_child(new St.Label({
                text: title,
                style_class: 'solvionyx-desktop-tile-title',
                x_expand: true,
                x_align: Clutter.ActorAlign.START,
            }));
            box.add_child(new St.Label({
                text: subtitle,
                style_class: 'solvionyx-desktop-tile-sub',
                x_expand: true,
                x_align: Clutter.ActorAlign.START,
            }));
            tile.set_child(box);
            tile.connect('clicked', () => guarded(`launch ${title}`,
                                                  () => app.activate()));
            row.add_child(tile);
        }

        if (row.get_n_children() > 0)
            this.add_child(row);
    }

    destroy() {
        if (this._greetingTimer) {
            GLib.source_remove(this._greetingTimer);
            this._greetingTimer = 0;
        }
        super.destroy();
    }
});

// ── date / clock / weather card (right) ──────────────────────────────────────

var GlassCard = GObject.registerClass(
class SolvionyxDesktopCard extends St.BoxLayout {
    _init() {
        super._init({
            style_class: 'solvionyx-desktop-card',
            vertical: true,
            x_expand: true,
            y_expand: true,
            x_align: Clutter.ActorAlign.END,
            y_align: Clutter.ActorAlign.START,
        });

        this._date = new St.Label({ style_class: 'solvionyx-desktop-date' });
        this._clock = new St.Label({ style_class: 'solvionyx-desktop-clock' });
        this.add_child(this._date);
        this.add_child(this._clock);
        this.add_child(new St.Widget({ style_class: 'solvionyx-desktop-rule' }));

        this._buildWeather();

        this.add_child(new St.Widget({ style_class: 'solvionyx-desktop-rule-soft' }));
        const day = GLib.DateTime.new_now_local().get_day_of_year();
        this.add_child(wrapped(new St.Label({
            text: `“${LINES[day % LINES.length]}”`,
            style_class: 'solvionyx-desktop-quote',
        })));
        this.add_child(new St.Label({
            text: '— Solvionyx',
            style_class: 'solvionyx-desktop-quote-attr',
        }));

        this._tick();
        // Once a second so the minute never lags behind the panel clock the
        // user can see at the same time.
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 1,
                                               () => this._tick());

        // CLUTTER DESTROYS CHILDREN FROM C, AND A JS destroy() OVERRIDE IS
        // NEVER CALLED FOR THEM.
        //
        // disable() calls this._surface.destroy(); everything inside it is
        // disposed by Clutter directly, so the destroy() defined further down
        // this class simply does not run and the timer below is never removed.
        // It then fires forever against disposed St.Labels, logging
        //
        //   Object St.Label ... has been already disposed
        //   clutter_text_set_text: assertion 'CLUTTER_IS_TEXT (self)' failed
        //
        // once a second, for the life of the gnome-shell process -- and one
        // more leaked timer per enable/disable cycle. That is what made the
        // desktop progressively stop responding.
        //
        // The 'destroy' SIGNAL is emitted in both paths, so it is the only
        // reliable hook. The flag makes the callback bail even if a source
        // somehow outlives the removal.
        this.connect('destroy', () => {
            this._destroyed = true;
            if (this._timer) { GLib.source_remove(this._timer); this._timer = 0; }
            if (this._weatherTimer) {
                GLib.source_remove(this._weatherTimer);
                this._weatherTimer = 0;
            }
        });
    }

    _tick() {
        if (this._destroyed)
            return GLib.SOURCE_REMOVE;
        try {
            const now = GLib.DateTime.new_now_local();
            this._date.text = now.format('%A, %B %-e, %Y');
            this._clock.text = now.format('%-I:%M %p');
        } catch (e) {
            warn(e, 'clock tick');
        }
        return GLib.SOURCE_CONTINUE;
    }

    /* Weather comes from libgweather talking to met.no -- no API key and no
     * account, and gnome-shell already depends on gir1.2-gweather-4.0. The
     * place is read from org.gnome.shell.weather, the same key GNOME Weather
     * and the Shell's own date menu write, so a location set in either turns
     * up here with no separate configuration.
     *
     * GWeather 4 needs application_id set BEFORE set_enabled_providers();
     * without it that call fails an assertion and silently does nothing. */
    _buildWeather() {
        this._row = new St.BoxLayout({ style_class: 'solvionyx-desktop-weather' });
        this.add_child(this._row);

        // WATCH THE KEY, do not read it once.
        //
        // The location is read from org.gnome.shell.weather, which GNOME
        // Weather writes when the user picks a place. Reading it only at
        // construction meant the card said "Set your location" forever: the
        // user set one, nothing changed, and the only way to see weather was
        // to restart the shell. Reported from a real desktop.
        try {
            this._weatherSettings = new Gio.Settings({
                schema_id: 'org.gnome.shell.weather',
            });
            this._locationsId = this._weatherSettings.connect(
                'changed::locations', () => this._rebuildWeather());
        } catch (e) {
            warn(e, 'watching the weather location');
        }

        this._setupWeather();
    }

    /** Tear the weather row down and build it again from current settings. */
    _rebuildWeather() {
        guarded('rebuild weather', () => {
            if (this._weatherTimer) {
                GLib.source_remove(this._weatherTimer);
                this._weatherTimer = 0;
            }
            if (this._info && this._updatedId) {
                try { this._info.disconnect(this._updatedId); } catch (e) {}
            }
            this._info = null;
            this._updatedId = 0;
            this._row.destroy_all_children();
            this._setupWeather();
        });
    }

    _setupWeather() {
        let GWeather;
        try {
            imports.gi.versions.GWeather = '4.0';
            GWeather = imports.gi.GWeather;
        } catch (e) {
            this._weatherUnavailable('Weather is unavailable on this system');
            return;
        }
        this._GWeather = GWeather;

        const location = this._configuredLocation();
        if (!location) {
            this._offerLocationPicker();
            return;
        }

        this._icon = new St.Icon({
            icon_name: 'weather-clear-symbolic',
            icon_size: 28,
            style_class: 'solvionyx-desktop-weather-icon',
        });
        this._row.add_child(this._icon);

        this._temp = new St.Label({
            text: '--',
            style_class: 'solvionyx-desktop-temp',
        });
        this._row.add_child(this._temp);

        const text = new St.BoxLayout({ vertical: true, x_expand: true });
        this._place = new St.Label({
            text: '…',
            style_class: 'solvionyx-desktop-place',
        });
        this._sky = new St.Label({
            text: 'Fetching forecast…',
            style_class: 'solvionyx-desktop-sky',
        });
        text.add_child(this._place);
        text.add_child(this._sky);
        this._row.add_child(text);

        try {
            this._info = new GWeather.Info({
                application_id: 'com.solviony.SolvionyxDesktop',
                contact_info: 'https://solviony.com',
                location,
            });
            this._info.set_enabled_providers(GWeather.Provider.MET_NO);
            this._updatedId = this._info.connect('updated', () => this._renderWeather());
            this._info.update();
        } catch (e) {
            this._weatherUnavailable('Could not start the weather service');
            return;
        }

        // met.no asks for no more than hourly polling, and the data does not
        // move faster than that either.
        this._weatherTimer = GLib.timeout_add_seconds(GLib.PRIORITY_LOW, 1800, () => {
            // this._info is nulled on destroy; calling update() on it after
            // that is the same use-after-destroy as the clock, just half an
            // hour apart instead of every second.
            if (this._destroyed || !this._info)
                return GLib.SOURCE_REMOVE;
            guarded('weather refresh', () => this._info.update());
            return GLib.SOURCE_CONTINUE;
        });
    }

    _configuredLocation() {
        try {
            const world = this._GWeather.Location.get_world();
            if (!world)
                return null;
            const settings = new Gio.Settings({ schema_id: 'org.gnome.shell.weather' });
            const stored = settings.get_value('locations');
            const n = stored ? stored.n_children() : 0;
            for (let i = 0; i < n; i++) {
                // deserialize() is an INSTANCE method on the world root, not
                // a static on Location.
                const loc = world.deserialize(stored.get_child_value(i));
                if (loc)
                    return loc;
            }
        } catch (e) {
            warn(e, 'reading weather location');
        }
        return null;
    }

    _weatherUnavailable(message) {
        this._row.destroy_all_children();
        this._row.add_child(wrapped(new St.Label({
            text: message,
            style_class: 'solvionyx-desktop-sky',
        })));
    }

    _offerLocationPicker() {
        this._row.destroy_all_children();
        const button = new St.Button({
            style_class: 'solvionyx-desktop-weather-cta',
            label: 'Set your location',
            can_focus: true,
        });
        button.connect('clicked', () => guarded('open weather', () => {
            // Hand off to whichever weather UI exists rather than building a
            // location picker here; whatever is set there lands in the same
            // GSettings key this card reads.
            const app = firstApp(['org.gnome.Weather.desktop']);
            if (app)
                app.activate();
            else
                Gio.AppInfo.launch_default_for_uri('https://solviony.com/support', null);
        }));
        this._row.add_child(button);
    }

    _renderWeather() {
        try {
            if (!this._info || !this._info.is_valid()) {
                this._sky.text = 'Forecast unavailable right now';
                return;
            }
            this._temp.text = this._info.get_temp();
            this._place.text = this._info.get_location_name();
            // get_sky() is the useful half ("Overcast"); get_conditions() is
            // often just "-" when nothing notable is happening.
            const conditions = this._info.get_conditions();
            this._sky.text = (conditions && conditions !== '-')
                ? conditions : this._info.get_sky();
            this._icon.icon_name = this._info.get_symbolic_icon_name();
        } catch (e) {
            warn(e, 'rendering weather');
        }
    }

    destroy() {
        if (this._timer) { GLib.source_remove(this._timer); this._timer = 0; }
        if (this._weatherTimer) {
            GLib.source_remove(this._weatherTimer);
            this._weatherTimer = 0;
        }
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

// ── the surface ──────────────────────────────────────────────────────────────

var DesktopSurface = GObject.registerClass(
class SolvionyxDesktopSurface extends St.Widget {
    _init() {
        super._init({
            style_class: 'solvionyx-desktop',
            layout_manager: new Clutter.BinLayout(),
            // Not reactive itself: a full-screen reactive actor would swallow
            // clicks meant for the wallpaper (and for anything a future
            // desktop-icons extension puts there). Clutter still picks the
            // reactive CHILDREN below, so the entry, the mic and the tiles
            // keep working.
            reactive: false,
            x_expand: true,
            y_expand: true,
        });

        this.add_constraint(new Layout.MonitorConstraint({ primary: true }));

        this._left = new LeftColumn();
        this._card = new GlassCard();
        this.add_child(this._left);
        this.add_child(this._card);

        // LIGHT AND DARK.
        //
        // St's CSS engine has no media queries, so `prefers-color-scheme` does
        // not exist here -- the only way to restyle for dark is to put a class
        // on the actor and write rules for it. The first build hard-coded dark
        // ink (#12202B) on everything, which is why the greeting was almost
        // invisible against the dark wallpaper it shipped with.
        this._interface = new Gio.Settings({ schema_id: 'org.gnome.desktop.interface' });
        this._schemeId = this._interface.connect('changed::color-scheme',
                                                 () => this._applyScheme());
        this._applyScheme();
    }

    _applyScheme() {
        try {
            const dark = this._interface.get_string('color-scheme') === 'prefer-dark';
            for (const actor of [this, this._left, this._card]) {
                if (dark)
                    actor.add_style_class_name('solvionyx-dark');
                else
                    actor.remove_style_class_name('solvionyx-dark');
            }
        } catch (e) {
            warn(e, 'applying colour scheme');
        }
    }

    destroy() {
        if (this._interface && this._schemeId) {
            try { this._interface.disconnect(this._schemeId); } catch (e) {}
            this._schemeId = 0;
        }
        this._interface = null;
        super.destroy();
    }
});

class SolvionyxDesktopExtension {
    enable() {
        this._surface = null;
        this._signals = [];

        guarded('build desktop surface', () => {
            this._surface = new DesktopSurface();

            // THE SURFACE ITSELF CONTRIBUTES NOTHING TO THE INPUT REGION.
            //
            // _updateRegions() builds the shell's input region from each
            // tracked actor's whole transformed bounding box -- and this
            // actor is monitor-sized. Tracking it would hand the shell every
            // click on the entire screen, including the empty wallpaper
            // between the widgets, which is not ours to take.
            //
            // So the surface is untracked and the two widget columns are
            // tracked individually: the input region ends up covering exactly
            // the greeting block and the glass card, and nothing else.
            //
            // affectsStruts stays false throughout -- this must never shrink
            // the work area windows are maximised into. trackFullscreen lets
            // a fullscreen window hide it.
            Main.layoutManager.addChrome(this._surface, {
                affectsInputRegion: false,
                affectsStruts: false,
                trackFullscreen: true,
            });
            for (const child of [this._surface._left, this._surface._card]) {
                Main.layoutManager.trackChrome(child, {
                    affectsInputRegion: true,
                    affectsStruts: false,
                    trackFullscreen: true,
                });
            }
        });

        if (!this._surface)
            return;

        const connect = (obj, signal) => {
            const id = obj.connect(signal, () => this._sync());
            this._signals.push([obj, id]);
        };

        // Everything that can change "is the desktop what I am looking at".
        connect(Main.overview, 'showing');
        connect(Main.overview, 'hidden');
        connect(global.display, 'restacked');
        connect(global.window_manager, 'switch-workspace');
        connect(global.display, 'window-created');
        connect(global.display, 'notify::focus-window');

        this._sync();
    }

    /* Show the surface only when the desktop is genuinely visible.
     *
     * This is chrome living in uiGroup, so without this it would float on top
     * of every application window. The rule is deliberately simple and
     * predictable -- any ordinary, unminimised window on the active workspace
     * hides it -- rather than trying to compute overlap, which changes answer
     * as windows are dragged and produces a surface that flickers. */
    _sync() {
        if (!this._surface)
            return;
        guarded('sync desktop visibility', () => {
            if (Main.overview.visible) {
                this._surface.hide();
                return;
            }

            const workspace = global.workspace_manager.get_active_workspace();
            const busy = global.get_window_actors().some(actor => {
                const win = actor.meta_window;
                if (!win || win.minimized)
                    return false;
                if (win.get_window_type() !== Meta.WindowType.NORMAL)
                    return false;
                if (win.is_on_all_workspaces())
                    return true;
                return win.get_workspace() === workspace;
            });

            if (busy)
                this._surface.hide();
            else
                this._surface.show();
        });
    }

    disable() {
        for (const [obj, id] of this._signals) {
            try { obj.disconnect(id); } catch (e) {}
        }
        this._signals = [];

        guarded('remove desktop surface', () => {
            if (!this._surface)
                return;
            // Untrack the children before the parent: removeChrome() only
            // untracks the actor it is given, and a tracked actor left in
            // _trackedActors after its parent is gone makes every later
            // _updateRegions() walk a destroyed actor.
            for (const child of [this._surface._left, this._surface._card]) {
                try { Main.layoutManager.untrackChrome(child); } catch (e) {}
            }
            Main.layoutManager.removeChrome(this._surface);
            this._surface.destroy();
            this._surface = null;
        });
    }
}

function init() {
    return new SolvionyxDesktopExtension();
}
