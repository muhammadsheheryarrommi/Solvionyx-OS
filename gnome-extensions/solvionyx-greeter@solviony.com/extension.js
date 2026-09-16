/* Solvionyx Greeter -- Aurora branding for GDM and the lock screen
 *
 * WHAT THIS IS
 * ------------
 * A decorative overlay for the login and lock screens. It exists because the
 * concept's layout is not reachable from CSS: GDM's LoginDialog is an
 * St.Widget with its own vfunc_allocate, which positions its children in JS.
 *
 *   _getLogoBinAllocation()     -> bottom-centre, hard-coded
 *   _getBannerAllocation()      -> top-centre, below the panel
 *   _getCenterActorAllocation() -> dead centre
 *
 * So a top-left logo and a left-hand tagline block cannot be produced by
 * restyling; they have to be separate actors. Everything that IS reachable
 * from CSS -- the scrim, the glass panel, the password entry, the avatar
 * ring, the panel, typography -- lives in the Solvionyx-Aurora shell theme
 * instead, and is not duplicated here.
 *
 * WHAT THIS IS NOT
 * ----------------
 * It is not a login screen. It does not authenticate anybody, does not read
 * or store a password, does not touch PAM, GdmClient, ShellUserVerifier, the
 * user list, "Not listed?", session selection, accessibility or keyboard
 * layout. Those are GDM's and stay GDM's.
 *
 * The power controls invoke imports.misc.systemActions -- the same object
 * GNOME's own power menu uses, which calls gnome-session over D-Bus. No shell
 * commands, no reimplementation. A control whose action SystemActions reports
 * as unavailable is not drawn at all.
 *
 * The submit arrow does not authenticate either. It emits `activate` on the
 * native entry's ClutterText, which is byte-for-byte what pressing Enter
 * does; GDM's own handler runs. If the entry cannot be found the arrow is
 * simply not added.
 *
 * FAILURE BEHAVIOUR
 * -----------------
 * This runs in the greeter, which is the worst place in the system to throw.
 * Every step is independently guarded: a step that fails is skipped, the rest
 * continue, and GDM is left exactly as it was. The extension only ADDS actors
 * and only ever hides one of GDM's own (the bottom-centre logo bin, restored
 * on disable). It never reparents or destroys anything belonging to GDM.
 *
 * Rollback: drop solvionyx-greeter@solviony.com from enabled-extensions in
 * /etc/dconf/db/gdm.d/03-solvionyx-shell-theme and run `dconf update`. The
 * greeter returns to the CSS-only look with no other change. See
 * /usr/local/bin/solvionyx-greeter-rollback.
 *
 * Targets GNOME Shell 43 (Debian 12), so legacy `imports.gi`, not ESM.
 */

const { GObject, St, Clutter, GLib, Gio } = imports.gi;
const Main = imports.ui.main;
const SystemActions = imports.misc.systemActions;

// The square white-ink mark, tried first. solvionyx.png is the 714x140
// wordmark, so using it in a square icon slot squashes it -- it is only the
// fallback here. If neither exists the lockup renders as text alone rather
// than failing.
const MARK_PATHS = [
    '/usr/share/pixmaps/solvionyx-mark.png',
    '/usr/share/pixmaps/solvionyx.png',
];

/** Log without ever throwing out of a caller. */
function warn(e, what) {
    try {
        logError(e, `[solvionyx-greeter] ${what}`);
    } catch (_) {
        // Even logging failed. There is nothing sensible left to do, and
        // throwing from the greeter is not it.
    }
}

/** Run fn, swallowing and logging anything it throws. Returns undefined on failure. */
function guarded(what, fn) {
    try {
        return fn();
    } catch (e) {
        warn(e, what);
        return undefined;
    }
}

/** First descendant whose style class list contains `cls`, or null. */
function findByStyleClass(root, cls, depth = 0) {
    if (!root || depth > 12)
        return null;
    try {
        if (typeof root.has_style_class_name === 'function' &&
            root.has_style_class_name(cls))
            return root;
        for (const child of root.get_children()) {
            const hit = findByStyleClass(child, cls, depth + 1);
            if (hit)
                return hit;
        }
    } catch (e) {
        // A destroyed or exotic actor mid-walk is not worth failing over.
    }
    return null;
}

// ── branding overlay ─────────────────────────────────────────────────────────

var GreeterOverlay = GObject.registerClass(
class SolvionyxGreeterOverlay extends St.Widget {
    _init() {
        super._init({
            style_class: 'solvionyx-greeter-overlay',
            layout_manager: new Clutter.BinLayout(),
            // Not pickable: every click must reach GDM underneath. Clutter
            // still picks reactive CHILDREN of a non-reactive actor, so the
            // power buttons below keep working.
            reactive: false,
            x_expand: true,
            y_expand: true,
        });

        this.add_constraint(new imports.ui.layout.MonitorConstraint({ primary: true }));

        this._buildTopLeft();
        this._buildTagline();
        this._buildPower();
        this._buildFooter();
    }

    _buildTopLeft() {
        const box = new St.BoxLayout({
            style_class: 'solvionyx-greeter-brand',
            // x_expand/y_expand are not optional decoration: Clutter applies
            // x_align/y_align only to an actor that has been GIVEN extra
            // space, and expand is what asks for it. Without them BinLayout
            // centres the child and every one of these boxes piles up in the
            // middle of the screen on top of the login panel.
            x_expand: true,
            y_expand: true,
            x_align: Clutter.ActorAlign.START,
            y_align: Clutter.ActorAlign.START,
        });

        for (const path of MARK_PATHS) {
            const file = Gio.File.new_for_path(path);
            if (!file.query_exists(null))
                continue;
            box.add_child(new St.Icon({
                gicon: new Gio.FileIcon({ file }),
                icon_size: 56,
                style_class: 'solvionyx-greeter-mark',
            }));
            break;
        }

        const words = new St.BoxLayout({
            vertical: true,
            style_class: 'solvionyx-greeter-wordmark',
        });
        const name = new St.BoxLayout();
        name.add_child(new St.Label({
            text: 'Solvionyx ',
            style_class: 'solvionyx-greeter-name',
        }));
        name.add_child(new St.Label({
            text: 'OS',
            style_class: 'solvionyx-greeter-name-accent',
        }));
        words.add_child(name);
        words.add_child(new St.Label({
            text: 'A U R O R A',
            style_class: 'solvionyx-greeter-edition',
        }));
        box.add_child(words);

        this.add_child(box);
    }

    _buildTagline() {
        const box = new St.BoxLayout({
            style_class: 'solvionyx-greeter-tagline',
            vertical: true,
            x_expand: true,
            y_expand: true,
            x_align: Clutter.ActorAlign.START,
            y_align: Clutter.ActorAlign.CENTER,
        });

        for (const [text, cls] of [['Create', 'solvionyx-greeter-verb'],
                                   ['Connect', 'solvionyx-greeter-verb'],
                                   ['Accelerate', 'solvionyx-greeter-verb-accent']]) {
            box.add_child(new St.Label({ text, style_class: cls }));
        }

        box.add_child(new St.Widget({ style_class: 'solvionyx-greeter-rule' }));
        box.add_child(new St.Label({
            text: 'The Engine behind the Vision',
            style_class: 'solvionyx-greeter-subtitle',
        }));

        this.add_child(box);
    }

    _buildPower() {
        // GNOME's own actions object. Same one the shell's power menu drives.
        let actions;
        try {
            actions = SystemActions.getDefault();
        } catch (e) {
            warn(e, 'SystemActions unavailable; power controls omitted');
            return;
        }

        const row = new St.BoxLayout({
            style_class: 'solvionyx-greeter-power',
            x_expand: true,
            y_expand: true,
            x_align: Clutter.ActorAlign.START,
            y_align: Clutter.ActorAlign.END,
        });

        // Drawn only when the action is genuinely available -- a greeter that
        // offers Restart on a system where gnome-session refuses it would be
        // a lie, and activate*() throws in that case anyway.
        const controls = [
            ['Sleep', 'weather-clear-night-symbolic',
                () => actions.canSuspend, () => actions.activateSuspend()],
            ['Restart', 'system-reboot-symbolic',
                () => actions.canRestart, () => actions.activateRestart()],
            ['Shut Down', 'system-shutdown-symbolic',
                () => actions.canPowerOff, () => actions.activatePowerOff()],
        ];

        for (const [label, iconName, available, invoke] of controls) {
            let ok = false;
            try {
                ok = available();
            } catch (e) {
                ok = false;
            }
            if (!ok)
                continue;

            const item = new St.BoxLayout({
                vertical: true,
                style_class: 'solvionyx-greeter-power-item',
            });
            const button = new St.Button({
                style_class: 'solvionyx-greeter-power-button',
                can_focus: true,
                reactive: true,
                accessible_name: label,
                child: new St.Icon({ icon_name: iconName, icon_size: 22 }),
            });
            button.connect('clicked', () => guarded(`${label} action`, invoke));
            item.add_child(button);
            item.add_child(new St.Label({
                text: label,
                style_class: 'solvionyx-greeter-power-label',
            }));
            row.add_child(item);
        }

        if (row.get_n_children() > 0)
            this.add_child(row);
    }

    _buildFooter() {
        const box = new St.BoxLayout({
            style_class: 'solvionyx-greeter-footer',
            vertical: true,
            x_expand: true,
            y_expand: true,
            x_align: Clutter.ActorAlign.END,
            y_align: Clutter.ActorAlign.END,
        });

        const name = new St.BoxLayout({ x_align: Clutter.ActorAlign.END });
        name.add_child(new St.Label({
            text: 'Solvionyx ',
            style_class: 'solvionyx-greeter-footer-name',
        }));
        name.add_child(new St.Label({
            text: 'OS',
            style_class: 'solvionyx-greeter-footer-accent',
        }));
        box.add_child(name);
        // No strapline under the wordmark. The bottom-right lockup used to
        // carry "PEOPLE TECHNOLOGY A BRIGHTER TOMORROW" as a second line;
        // it was removed on request -- the login screen already says
        // "Solvionyx OS" here and "The Engine behind the Vision" on the left,
        // and a third slogan in a corner just adds noise.

        this.add_child(box);
    }
});

// ── entry decoration ─────────────────────────────────────────────────────────

/* Adds the lock glyph and the circular submit arrow the concept shows.
 *
 * Both are cosmetic. The arrow emits `activate` on the native ClutterText,
 * which is exactly what Enter does, so GDM's own handler performs the
 * verification. Nothing here reads, stores or forwards a password.
 */
class EntryDecorator {
    constructor() {
        this._entry = null;
        this._arrow = null;
        this._addedPrimaryIcon = false;
    }

    tryDecorate() {
        if (this._entry && this._entry.get_parent())
            return true;

        const entry = findByStyleClass(Main.layoutManager.uiGroup,
                                       'login-dialog-prompt-entry');
        if (!entry)
            return false;

        this._entry = entry;

        guarded('lock glyph', () => {
            if (!entry.get_primary_icon()) {
                entry.set_primary_icon(new St.Icon({
                    icon_name: 'system-lock-screen-symbolic',
                    style_class: 'solvionyx-greeter-entry-icon',
                    icon_size: 16,
                }));
                this._addedPrimaryIcon = true;
            }
        });

        // NO SUBMIT ARROW. It was added to the entry's own parent box, and
        // that box is not clipped by the glass panel behind it -- so adding a
        // child made the row wider than the panel, which pushed the password
        // entry off centre AND left the arrow floating outside the panel
        // entirely. Visible in a real login screenshot.
        //
        // The arrow was never load-bearing: it emitted `activate` on the
        // entry, which is exactly what pressing Enter already does. Removing
        // it costs nothing and the entry centres correctly again.
        //
        // Putting it back means placing it INSIDE the panel's own layout
        // rather than beside the entry, and GDM positions that layout from
        // vfunc_allocate in JS, so it is not a CSS change.

        return true;
    }

    undecorate() {
        guarded('remove lock glyph', () => {
            if (this._entry && this._addedPrimaryIcon &&
                this._entry.get_parent())
                this._entry.set_primary_icon(null);
        });
        this._entry = null;
        this._addedPrimaryIcon = false;
    }
}

// ── extension ────────────────────────────────────────────────────────────────

class SolvionyxGreeterExtension {
    enable() {
        this._overlay = null;
        this._decorator = null;
        this._pollId = 0;
        this._hiddenLogoBin = null;

        // metadata.json declares session-modes ["gdm", "unlock-dialog"], and
        // extensionSystem's _extensionSupportsSessionMode() enables an
        // extension only in the modes it lists (or their parentMode), calling
        // enable()/disable() on every mode change. So the shell already
        // guarantees this runs on the greeter and the lock screen and not
        // over a working desktop; the check below is only a second pair of
        // eyes in case that metadata is ever edited.
        const mode = Main.sessionMode.currentMode;
        if (mode !== 'gdm' && mode !== 'unlock-dialog' && !Main.sessionMode.isGreeter)
            return;

        guarded('build overlay', () => {
            this._overlay = new GreeterOverlay();
            Main.layoutManager.uiGroup.add_child(this._overlay);
            // Behind the panel so the native clock and the accessibility,
            // keyboard, network, sound and power controls stay on top and
            // fully usable.
            guarded('stack overlay', () => {
                Main.layoutManager.uiGroup.set_child_below_sibling(
                    this._overlay, Main.layoutManager.panelBox);
            });
        });

        // GDM builds its login dialog lazily, and the auth prompt later still
        // (only once a user is picked). Neither exists at enable() time, so
        // both jobs below have to be retried rather than done once.
        //
        // The first version hid the logo once, here, and it never found
        // anything -- which is why the greeter shipped with GDM's own
        // bottom-centre wordmark filling the lower third of the screen
        // underneath the new branding.
        this._decorator = new EntryDecorator();
        this._pollId = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 1, () => {
            let entryDone = false;

            // GDM's bottom-centre logo duplicates the lockup the overlay puts
            // top-left. Hidden, not removed, and only while the overlay
            // actually exists -- a failed overlay leaves stock GDM intact.
            if (this._overlay && !this._hiddenLogoBin) {
                guarded('hide native logo bin', () => {
                    const bin = findByStyleClass(Main.layoutManager.uiGroup,
                                                 'login-dialog-logo-bin');
                    if (bin && bin.visible) {
                        bin.hide();
                        this._hiddenLogoBin = bin;
                    }
                });
            }

            guarded('decorate entry', () => {
                entryDone = this._decorator.tryDecorate();
            });

            // Keep polling until both are settled, but not forever: a greeter
            // sitting on an idle timer for the life of the session is a leak.
            this._pollTicks = (this._pollTicks || 0) + 1;
            const settled = entryDone && (this._hiddenLogoBin || !this._overlay);
            if (settled || this._pollTicks > 120) {
                this._pollId = 0;
                return GLib.SOURCE_REMOVE;
            }
            return GLib.SOURCE_CONTINUE;
        });
    }

    disable() {
        if (this._pollId) {
            GLib.source_remove(this._pollId);
            this._pollId = 0;
        }
        if (this._decorator) {
            this._decorator.undecorate();
            this._decorator = null;
        }
        guarded('restore native logo bin', () => {
            if (this._hiddenLogoBin && this._hiddenLogoBin.get_parent())
                this._hiddenLogoBin.show();
            this._hiddenLogoBin = null;
        });
        guarded('remove overlay', () => {
            if (this._overlay) {
                this._overlay.destroy();
                this._overlay = null;
            }
        });
    }
}

function init() {
    return new SolvionyxGreeterExtension();
}
