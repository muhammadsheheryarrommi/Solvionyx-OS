#!/bin/bash
# Solvionyx OS first-run sequence.
#
# This is the single entry point for the Welcome screen, referenced by
# /etc/xdg/autostart/solvionyx-welcome.desktop. It runs on every login; what it
# does depends on state.
#
#   FIRST login after install   /var/lib/solvionyx/firstboot exists
#                               -> gnome-initial-setup (account, keyboard,
#                                  timezone, language), then Welcome, then the
#                                  marker is cleared.
#   Later logins                -> Welcome only, and only while the user has
#                                  left "Show this screen at startup" on.
#
# The autostart entry used to exec solvionyx-welcome.py directly, skipping this
# script. That is why gnome-initial-setup never ran from the autostart path,
# why the marker was never cleared, and why Welcome reappeared on every login
# with nothing able to stop it.
#
# The marker is cleared ONLY after gnome-initial-setup has been given its turn.
# Clearing it earlier would skip account creation on a machine that rebooted
# mid-setup.

set -uo pipefail

MARKER="/var/lib/solvionyx/firstboot"
WELCOME="/usr/share/solvionyx/welcome-app/solvionyx-welcome.py"
USER_OVERRIDE="${XDG_CONFIG_HOME:-$HOME/.config}/autostart/solvionyx-welcome.desktop"

run_cmd() { command -v "$1" >/dev/null 2>&1; }

# The Welcome screen writes this override when the user unticks "Show this
# screen at startup". The session honours it for the autostart entry itself,
# but this script can also be invoked directly, so respect it here too.
if [ -f "$USER_OVERRIDE" ] &&
   grep -qi '^X-GNOME-Autostart-enabled=false' "$USER_OVERRIDE"; then
    exit 0
fi

# ---- first boot only -------------------------------------------------------
if [ -f "$MARKER" ]; then
    DESKTOP_LC="$(printf '%s' "${XDG_CURRENT_DESKTOP:-}" | tr '[:upper:]' '[:lower:]')"

    # gnome-initial-setup owns account creation, keyboard, timezone and
    # language. The Welcome screen deliberately does not duplicate any of it.
    if printf '%s' "$DESKTOP_LC" | grep -q gnome; then
        if run_cmd gnome-initial-setup; then
            gnome-initial-setup || true
        fi
    fi

    # Solviony ID, right after gnome-initial-setup's own "Connect Your Online
    # Accounts" page. It cannot BE a row on that page -- GNOME Online Accounts
    # providers are compiled into libgoa-backend with no registration point --
    # so it is the next step in the same sequence instead. Exits at once if
    # the user is already signed in, and never blocks first boot on failure.
    if [ -x /usr/libexec/solvionyx-firstrun-signin ]; then
        /usr/libexec/solvionyx-firstrun-signin || true
    fi

    # Only now is first boot genuinely over.
    rm -f "$MARKER" 2>/dev/null || true
fi

# ---- every run -------------------------------------------------------------
if [ -x "$WELCOME" ]; then
    exec "$WELCOME"
fi

# Not executable but present: still worth trying rather than silently doing
# nothing on a login the user expected a Welcome screen for.
if [ -f "$WELCOME" ]; then
    exec /usr/bin/python3 "$WELCOME"
fi

exit 0
