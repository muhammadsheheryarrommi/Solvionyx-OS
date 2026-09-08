"""PackageKit wrapper for Milestone 5's update checking/installing.

Per the brief: use PackageKit via python3-gi rather than shelling out to
apt. PackageKit handles its own privilege escalation via polkit, so nothing
here runs as root.

Every public function runs its own short-lived GLib.MainLoop and blocks
until the transaction completes. That makes them safe to call from a plain
script (the update-agent, run under a systemd --user timer) or from inside
a QThread.run() (Control Center's Updates section) without needing a
long-lived shared main loop or Qt/GLib event-loop integration -- the same
problem solviony_id/qt_widgets.py solves with QThread + pyqtSignal, just
one level lower since this module has no Qt dependency of its own.

Every method/enum/property name below was checked against the real
PackageKitGlib 1.0 GI typelib (introspected live, not assumed from memory)
before being used here, including the progress_callback calling
convention, which is a real PyGObject marshaling quirk: passing an empty
tuple as progress_user_data means the callback must accept the progress
and progress-type positionals only (`*args` absorbs the rest), not a third
`user_data` positional -- passing a 3-arg callback with `()` as user_data
raises a TypeError on every progress tick.
"""
from __future__ import annotations

import gi

gi.require_version("PackageKitGlib", "1.0")
from gi.repository import GLib
from gi.repository import PackageKitGlib as Pk


class PackageKitError(Exception):
    pass


class UpdateInfo:
    __slots__ = ("package_id", "name", "version", "arch", "info", "is_security")

    def __init__(self, package):
        self.package_id = package.get_id()
        self.name = package.get_name()
        self.version = package.get_version()
        self.arch = package.get_arch()
        self.info = package.get_info()
        self.is_security = self.info == Pk.InfoEnum.SECURITY

    def __repr__(self):
        return f"<UpdateInfo {self.package_id} {self.info.value_nick}>"


def _on_progress(progress, progress_type, *args):
    pass


def _finish_or_raise(results, error):
    """Pure decision logic, pulled out of _run() so it's testable without a
    real GLib main loop or real PackageKitGlib objects -- both `results` and
    `error` here just need to duck-type Pk.Results / GLib.Error."""
    if error is not None:
        raise PackageKitError(error.message)

    if results.get_exit_code() != Pk.ExitEnum.SUCCESS:
        error_code = results.get_error_code()
        detail = error_code.get_property("details") if error_code else None
        raise PackageKitError(detail or f"exit code {results.get_exit_code().value_nick}")
    return results


def _run(build_call):
    """Run one PackageKit async call to completion and return its Results.

    build_call(client, cancellable, progress_cb, progress_data, callback,
    user_data) must invoke the actual client.*_async method with those
    trailing args appended after whatever fixed arguments it needs.
    """
    loop = GLib.MainLoop()
    client = Pk.Client()
    outcome = {"results": None, "error": None}

    def on_done(source, res, data):
        try:
            outcome["results"] = client.generic_finish(res)
        except GLib.Error as exc:
            outcome["error"] = exc
        loop.quit()

    build_call(client, None, _on_progress, (), on_done, None)
    loop.run()

    return _finish_or_raise(outcome["results"], outcome["error"])


def check_for_updates() -> list[UpdateInfo]:
    """Return every package with an update available."""
    results = _run(lambda c, *a: c.get_updates_async(Pk.FilterEnum.NONE, *a))
    return [UpdateInfo(p) for p in results.get_package_array()]


def refresh_cache() -> None:
    _run(lambda c, *a: c.refresh_cache_async(True, *a))


def download_updates(package_ids: list[str], directory: str) -> None:
    if not package_ids:
        return
    _run(lambda c, *a: c.download_packages_async(package_ids, directory, *a))


def install_updates(package_ids: list[str]):
    """Install the given package ids. Returns the set of Pk.RestartEnum
    values PackageKit reports as required, deduplicated."""
    if not package_ids:
        return set()
    results = _run(
        lambda c, *a: c.update_packages_async(Pk.TransactionFlagEnum.NONE, package_ids, *a)
    )
    return {r.get_property("restart") for r in results.get_require_restart_array()}
