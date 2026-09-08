#!/usr/bin/env python3
"""Milestone 5 update agent. Run periodically by
solvionyx-update-agent.timer (a systemd --user timer, since PackageKit
itself handles privilege escalation via polkit -- this never needs to run
as root). The timer fires hourly; this script decides whether to actually
do anything based on the user's own check-frequency preference, the same
pattern fwupd-refresh.timer uses upstream.

Journal-only logging (see solviony-ai/ai_service.py's Milestone 3 fix for
why this repo prefers that over a custom log file) -- systemd already
captures a --user unit's stdout/stderr into the user's journal.
"""
from __future__ import annotations

import sys
import time

sys.path.insert(0, "/usr/lib/solvionyx/update-manager")

import gi

gi.require_version("Notify", "0.7")
from gi.repository import Gio, GLib, Notify

import history_store
import pk_updates

SCHEMA_ID = "org.solvionyx.updates"
APP_NAME = "Solvionyx Updates"

_FREQUENCY_SECONDS = {
    "hourly": 3600,
    "daily": 86400,
    "weekly": 7 * 86400,
}


def _due(settings: Gio.Settings) -> bool:
    frequency = settings.get_string("check-frequency")
    if frequency == "never":
        return False
    interval = _FREQUENCY_SECONDS.get(frequency, 86400)
    last_check = settings.get_double("last-check-time")
    return (time.time() - last_check) >= interval


def _may_download_now(settings: Gio.Settings) -> bool:
    behavior = settings.get_string("metered-behavior")
    if behavior == "always":
        return True
    if behavior == "never":
        return not Gio.NetworkMonitor.get_default().get_network_metered()
    # wifi-only
    return not Gio.NetworkMonitor.get_default().get_network_metered()


def _notify_updates_available(updates: list[pk_updates.UpdateInfo]) -> None:
    security_count = sum(1 for u in updates if u.is_security)
    if security_count:
        body = f"{len(updates)} updates available ({security_count} security)"
    else:
        body = f"{len(updates)} updates available"
    _show_notification_best_effort(
        Notify.Notification.new(APP_NAME, body, "software-update-available")
    )


def _notify_restart_required() -> None:
    notification = Notify.Notification.new(
        APP_NAME,
        "A restart is needed to finish installing updates.",
        "system-reboot",
    )
    # Dismissible + non-nagging: one notification, one optional action, no
    # repeat timer, no forced modal -- follows GNOME's own restart-required
    # pattern (gnome-software does the same) rather than inventing a modal.
    notification.add_action("restart", "Restart Now", _on_restart_clicked, None)
    _show_notification_best_effort(notification)


def _show_notification_best_effort(notification) -> None:
    # A --user timer can fire when there's no notification daemon reachable
    # yet (early login, or a non-graphical session) -- that must never abort
    # the actual download/install/history work below it.
    try:
        notification.show()
    except GLib.GError as exc:
        print(f"notification failed, continuing anyway: {exc}", file=sys.stderr)


def _on_restart_clicked(notification, action, user_data):
    Gio.Subprocess.new(
        ["systemctl", "reboot"], Gio.SubprocessFlags.NONE
    )


def main() -> int:
    settings = Gio.Settings.new(SCHEMA_ID)
    if not _due(settings):
        return 0

    Notify.init(APP_NAME)
    history = history_store.HistoryStore()

    try:
        pk_updates.refresh_cache()
    except pk_updates.PackageKitError as exc:
        # Non-fatal: refreshing the cache needs polkit's
        # system-sources-refresh permission, which some contexts (no active
        # logind seat) don't grant. Still check for updates against
        # whatever cache already exists rather than failing outright.
        print(f"cache refresh failed, continuing with existing cache: {exc}", file=sys.stderr)

    try:
        updates = pk_updates.check_for_updates()
    except pk_updates.PackageKitError as exc:
        print(f"update check failed: {exc}", file=sys.stderr)
        return 1

    settings.set_double("last-check-time", time.time())

    if not updates:
        return 0

    _notify_updates_available(updates)

    if settings.get_boolean("auto-download") and _may_download_now(settings):
        try:
            pk_updates.download_updates([u.package_id for u in updates], "/var/cache/pk-updates")
        except pk_updates.PackageKitError as exc:
            print(f"download failed: {exc}", file=sys.stderr)

    if settings.get_boolean("auto-install-security"):
        security_updates = [u for u in updates if u.is_security]
        if security_updates:
            try:
                restarts = pk_updates.install_updates([u.package_id for u in security_updates])
                for update in security_updates:
                    history.record(
                        update.name, from_version=None, to_version=update.version,
                        is_security=True,
                    )
                if restarts:
                    _notify_restart_required()
            except pk_updates.PackageKitError as exc:
                print(f"security install failed: {exc}", file=sys.stderr)

    history.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
