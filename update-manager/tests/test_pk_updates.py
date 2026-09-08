"""Tests for pk_updates.py. Requires the real PackageKitGlib GI typelib
(gir1.2-packagekitglib-1.0) to even import the module under test -- run
these in the Debian chroot / Lima build VM, not on a bare macOS dev
machine, same constraint as solviony_id's PyQt5-dependent tests.

Real GLib.MainLoop-driven async calls aren't mocked here -- that's the one
part of pk_updates.py verified by hand against the live PackageKit daemon
instead (see CLAUDE.md's Milestone 5 section for what was checked and how).
These tests cover the pure decision logic around it: turning a
Pk.Results/GLib.Error pair into a return value or a PackageKitError, and
turning a Pk.Package into an UpdateInfo.
"""
from __future__ import annotations

import sys
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import gi

gi.require_version("PackageKitGlib", "1.0")
from gi.repository import GLib
from gi.repository import PackageKitGlib as Pk

import pk_updates


def _fake_package(pid, name, version, arch, info):
    pkg = MagicMock()
    pkg.get_id.return_value = pid
    pkg.get_name.return_value = name
    pkg.get_version.return_value = version
    pkg.get_arch.return_value = arch
    pkg.get_info.return_value = info
    return pkg


def _fake_results(exit_code=Pk.ExitEnum.SUCCESS, error_details=None, packages=None, restarts=None):
    results = MagicMock()
    results.get_exit_code.return_value = exit_code
    if exit_code != Pk.ExitEnum.SUCCESS:
        error = MagicMock()
        error.get_property.return_value = error_details
        results.get_error_code.return_value = error
    results.get_package_array.return_value = packages or []
    results.get_require_restart_array.return_value = restarts or []
    return results


class TestUpdateInfo(unittest.TestCase):
    def test_security_flag_set_from_info_enum(self):
        pkg = _fake_package("vim;2:9.1-1;amd64;bookworm", "vim", "2:9.1-1", "amd64", Pk.InfoEnum.SECURITY)
        info = pk_updates.UpdateInfo(pkg)
        self.assertTrue(info.is_security)
        self.assertEqual(info.name, "vim")

    def test_non_security_update_not_flagged(self):
        pkg = _fake_package("bash;5.2-1;amd64;bookworm", "bash", "5.2-1", "amd64", Pk.InfoEnum.NORMAL)
        info = pk_updates.UpdateInfo(pkg)
        self.assertFalse(info.is_security)


class TestFinishOrRaise(unittest.TestCase):
    def test_success_returns_results(self):
        results = _fake_results()
        self.assertIs(pk_updates._finish_or_raise(results, None), results)

    def test_glib_error_raises_packagekit_error_with_message(self):
        error = GLib.Error.new_literal(GLib.quark_from_string("test"), "no route to host", 1)
        with self.assertRaises(pk_updates.PackageKitError) as ctx:
            pk_updates._finish_or_raise(None, error)
        self.assertIn("no route to host", str(ctx.exception))

    def test_non_success_exit_code_raises_with_error_detail(self):
        results = _fake_results(exit_code=Pk.ExitEnum.FAILED, error_details="lock held by dpkg")
        with self.assertRaises(pk_updates.PackageKitError) as ctx:
            pk_updates._finish_or_raise(results, None)
        self.assertIn("lock held by dpkg", str(ctx.exception))

    def test_non_success_without_error_detail_falls_back_to_exit_code_name(self):
        results = MagicMock()
        results.get_exit_code.return_value = Pk.ExitEnum.CANCELLED
        results.get_error_code.return_value = None
        with self.assertRaises(pk_updates.PackageKitError) as ctx:
            pk_updates._finish_or_raise(results, None)
        self.assertIn("cancelled", str(ctx.exception))


class TestCheckForUpdates(unittest.TestCase):
    def test_maps_package_array_to_update_info_list(self):
        packages = [
            _fake_package("a;1;amd64;x", "a", "1", "amd64", Pk.InfoEnum.SECURITY),
            _fake_package("b;2;amd64;x", "b", "2", "amd64", Pk.InfoEnum.NORMAL),
        ]
        with patch.object(pk_updates, "_run", return_value=_fake_results(packages=packages)):
            updates = pk_updates.check_for_updates()
        self.assertEqual(len(updates), 2)
        self.assertTrue(updates[0].is_security)
        self.assertFalse(updates[1].is_security)


class TestInstallUpdates(unittest.TestCase):
    def test_empty_package_ids_short_circuits_without_calling_run(self):
        with patch.object(pk_updates, "_run") as mock_run:
            result = pk_updates.install_updates([])
        mock_run.assert_not_called()
        self.assertEqual(result, set())

    def test_restart_values_deduplicated(self):
        restart_a = MagicMock()
        restart_a.get_property.return_value = Pk.RestartEnum.SYSTEM
        restart_b = MagicMock()
        restart_b.get_property.return_value = Pk.RestartEnum.SYSTEM
        results = _fake_results(restarts=[restart_a, restart_b])
        with patch.object(pk_updates, "_run", return_value=results):
            restarts = pk_updates.install_updates(["a;1;amd64;x"])
        self.assertEqual(restarts, {Pk.RestartEnum.SYSTEM})


if __name__ == "__main__":
    unittest.main(verbosity=2)
