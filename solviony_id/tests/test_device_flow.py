#!/usr/bin/env python3
"""Tests for solviony_id -- run directly with `python3 test_device_flow.py`
(matches Milestone 2 Task 1's own verification step) or via any unittest/
pytest runner. No real network calls anywhere in this file; every HTTP call
is mocked at urllib.request.urlopen.
"""
from __future__ import annotations

import json
import sys
import time
import unittest
import urllib.error
from pathlib import Path
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent.parent))

from solviony_id import device_flow, keyring_store, session as session_module
from solviony_id.session import LoginResult, Session


def _ok_response(body: dict, status: int = 200):
    resp = MagicMock()
    resp.status = status
    resp.read.return_value = json.dumps(body).encode()
    resp.__enter__.return_value = resp
    resp.__exit__.return_value = False
    return resp


def _http_error(status: int, body: dict):
    err = urllib.error.HTTPError(
        url="http://x", code=status, msg="err", hdrs=None, fp=None
    )
    err.read = MagicMock(return_value=json.dumps(body).encode())
    return err


# --- device_flow: request_device_code ---------------------------------------

class TestRequestDeviceCode(unittest.TestCase):
    def test_success_parses_all_fields(self):
        body = {
            "device_code": "dc-1", "user_code": "ABCD-EFGH",
            "verification_uri": "https://solviony.com/oauth/device/authorize",
            "verification_uri_complete": "https://solviony.com/oauth/device/authorize?user_code=ABCD-EFGH",
            "expires_in": 1800, "interval": 5,
        }
        with patch("urllib.request.urlopen", return_value=_ok_response(body)):
            result = device_flow.request_device_code()
        self.assertEqual(result.user_code, "ABCD-EFGH")
        self.assertEqual(result.interval, 5)
        self.assertEqual(result.expires_in, 1800)

    def test_non_200_raises(self):
        with patch("urllib.request.urlopen", side_effect=_http_error(500, {})):
            with self.assertRaises(device_flow.DeviceFlowError):
                device_flow.request_device_code()


# --- device_flow: poll_once ---------------------------------------------------

class TestPollOnce(unittest.TestCase):
    def test_success_returns_token(self):
        body = {"token_type": "Bearer", "expires_in": 31536000,
                "access_token": "eyJ...", "refresh_token": "def..."}
        with patch("urllib.request.urlopen", return_value=_ok_response(body)):
            token = device_flow.poll_once("dc-1")
        self.assertEqual(token.access_token, "eyJ...")
        self.assertEqual(token.refresh_token, "def...")

    def test_authorization_pending(self):
        err = _http_error(400, {"error": "authorization_pending"})
        with patch("urllib.request.urlopen", side_effect=err):
            with self.assertRaises(device_flow.AuthorizationPending):
                device_flow.poll_once("dc-1")

    def test_slow_down(self):
        err = _http_error(400, {"error": "slow_down"})
        with patch("urllib.request.urlopen", side_effect=err):
            with self.assertRaises(device_flow.SlowDown):
                device_flow.poll_once("dc-1")

    def test_access_denied(self):
        err = _http_error(400, {"error": "access_denied"})
        with patch("urllib.request.urlopen", side_effect=err):
            with self.assertRaises(device_flow.AccessDenied):
                device_flow.poll_once("dc-1")

    def test_expired_token(self):
        err = _http_error(400, {"error": "expired_token"})
        with patch("urllib.request.urlopen", side_effect=err):
            with self.assertRaises(device_flow.ExpiredToken):
                device_flow.poll_once("dc-1")

    def test_network_failure_raises_network_error_not_a_generic_one(self):
        with patch("urllib.request.urlopen", side_effect=urllib.error.URLError("no route")):
            with self.assertRaises(device_flow.NetworkError):
                device_flow.poll_once("dc-1")


# --- device_flow: refresh / profile / cloud -----------------------------------

class TestRefreshAndProfile(unittest.TestCase):
    def test_refresh_returns_new_tokens(self):
        body = {"access_token": "new-access", "refresh_token": "new-refresh", "expires_in": 100}
        with patch("urllib.request.urlopen", return_value=_ok_response(body)):
            token = device_flow.refresh_access_token("old-refresh")
        self.assertEqual(token.access_token, "new-access")
        self.assertEqual(token.refresh_token, "new-refresh")

    def test_refresh_keeps_old_refresh_token_if_none_returned(self):
        body = {"access_token": "new-access", "expires_in": 100}
        with patch("urllib.request.urlopen", return_value=_ok_response(body)):
            token = device_flow.refresh_access_token("old-refresh")
        self.assertEqual(token.refresh_token, "old-refresh")

    def test_fetch_user_profile(self):
        body = {"id": 1, "email": "jane@example.com", "name": "Jane Developer"}
        with patch("urllib.request.urlopen", return_value=_ok_response(body)):
            profile = device_flow.fetch_user_profile("tok")
        self.assertEqual(profile["email"], "jane@example.com")


class TestCloudExchange(unittest.TestCase):
    def test_success(self):
        body = {"token": "1|abc", "user": {"id": 42, "name": "Jane", "email": "j@x.com"}}
        with patch("urllib.request.urlopen", return_value=_ok_response(body)):
            result = device_flow.exchange_for_cloud_token("tok", "My Device")
        self.assertEqual(result["token"], "1|abc")

    def test_invalid_token_raises_specific_error(self):
        err = _http_error(401, {"error": "invalid_token"})
        with patch("urllib.request.urlopen", side_effect=err):
            with self.assertRaises(device_flow.InvalidToken):
                device_flow.exchange_for_cloud_token("tok", "My Device")

    def test_register_device_success_returns_none(self):
        with patch("urllib.request.urlopen", return_value=_ok_response({})):
            device_flow.register_cloud_device("cloud-tok", "My Device", "device-1")  # no raise


# --- keyring_store: round trip against a fake collection ----------------------

class _FakeItem:
    def __init__(self, secret: bytes):
        self._secret = secret
        self.deleted = False

    def get_secret(self):
        return self._secret

    def delete(self):
        self.deleted = True


class _FakeCollection:
    def __init__(self, collection_path="/org/freedesktop/secrets/collection/login"):
        self.items: list[_FakeItem] = []
        # Real secretstorage Collections carry this. The default here is a
        # DURABLE path, so every pre-existing test keeps asserting what it
        # always asserted; the ephemeral case is opted into explicitly.
        self.collection_path = collection_path

    def is_locked(self):
        return False

    def unlock(self):
        pass

    def create_item(self, label, attributes, secret):
        item = _FakeItem(secret)
        self.items.append(item)
        return item

    def search_items(self, attributes):
        return [i for i in self.items if not i.deleted]


class TestKeyringStore(unittest.TestCase):
    def setUp(self):
        self.fake_collection = _FakeCollection()
        patcher = patch.object(keyring_store, "_collection", return_value=self.fake_collection)
        self.addCleanup(patcher.stop)
        patcher.start()

    def test_save_then_load_round_trips(self):
        keyring_store.save({"access_token": "abc", "email": "jane@example.com"})
        loaded = keyring_store.load()
        self.assertEqual(loaded["access_token"], "abc")
        self.assertEqual(loaded["email"], "jane@example.com")

    def test_load_returns_none_when_nothing_stored(self):
        self.assertIsNone(keyring_store.load())

    def test_save_replaces_rather_than_duplicates(self):
        keyring_store.save({"access_token": "first"})
        keyring_store.save({"access_token": "second"})
        self.assertEqual(len(self.fake_collection.items), 2)  # one deleted, one live
        self.assertEqual(keyring_store.load()["access_token"], "second")

    def test_clear_removes_stored_data(self):
        keyring_store.save({"access_token": "abc"})
        keyring_store.clear()
        self.assertIsNone(keyring_store.load())

    def test_is_available_true_when_collection_reachable(self):
        self.assertTrue(keyring_store.is_available())


class TestKeyringUnavailable(unittest.TestCase):
    def test_is_available_false_when_secret_service_unreachable(self):
        with patch.object(keyring_store, "_collection", side_effect=keyring_store.KeyringUnavailable("no bus")):
            self.assertFalse(keyring_store.is_available())

    def test_load_returns_none_rather_than_raising_when_unavailable(self):
        with patch.object(keyring_store, "_collection", side_effect=keyring_store.KeyringUnavailable("no bus")):
            self.assertIsNone(keyring_store.load())


# --- Session: full login flow, mocked at the device_flow layer ----------------

class TestSessionCompleteLogin(unittest.TestCase):
    def setUp(self):
        self.code = device_flow.DeviceCodeResponse(
            device_code="dc-1", user_code="ABCD-EFGH",
            verification_uri="https://solviony.com/oauth/device/authorize",
            verification_uri_complete="https://solviony.com/oauth/device/authorize?user_code=ABCD-EFGH",
            expires_in=30, interval=0,  # interval=0 keeps the test fast
        )
        self.fake_collection = _FakeCollection()
        patcher = patch.object(keyring_store, "_collection", return_value=self.fake_collection)
        self.addCleanup(patcher.stop)
        patcher.start()

    def test_success_path_stores_session_and_returns_user(self):
        token = device_flow.TokenResponse(access_token="tok", refresh_token="ref", expires_in=3600)
        profile = {"email": "jane@example.com", "name": "Jane Developer"}
        cloud = {"token": "1|cloud", "user": {"id": 1}}

        with patch.object(device_flow, "poll_once", return_value=token), \
             patch.object(device_flow, "fetch_user_profile", return_value=profile), \
             patch.object(device_flow, "exchange_for_cloud_token", return_value=cloud), \
             patch.object(device_flow, "register_cloud_device"):
            result = Session().complete_login(self.code)

        self.assertTrue(result.success)
        self.assertTrue(result.cloud_connected)
        self.assertEqual(result.user["email"], "jane@example.com")
        stored = keyring_store.load()
        self.assertEqual(stored["access_token"], "tok")
        self.assertEqual(stored["cloud_token"], "1|cloud")

    def test_cloud_exchange_failure_does_not_fail_the_whole_login(self):
        token = device_flow.TokenResponse(access_token="tok", refresh_token="ref", expires_in=3600)
        profile = {"email": "jane@example.com", "name": "Jane Developer"}

        with patch.object(device_flow, "poll_once", return_value=token), \
             patch.object(device_flow, "fetch_user_profile", return_value=profile), \
             patch.object(device_flow, "exchange_for_cloud_token",
                           side_effect=device_flow.DeviceFlowError("cloud down")):
            result = Session().complete_login(self.code)

        self.assertTrue(result.success)
        self.assertFalse(result.cloud_connected)

    def test_pending_then_success(self):
        token = device_flow.TokenResponse(access_token="tok", refresh_token="ref", expires_in=3600)
        with patch.object(device_flow, "poll_once",
                           side_effect=[device_flow.AuthorizationPending(), token]), \
             patch.object(device_flow, "fetch_user_profile", return_value={"email": "j@x.com"}), \
             patch.object(device_flow, "exchange_for_cloud_token", return_value={"token": "c"}), \
             patch.object(device_flow, "register_cloud_device"):
            result = Session().complete_login(self.code)
        self.assertTrue(result.success)

    def test_denied_returns_denied_error(self):
        with patch.object(device_flow, "poll_once", side_effect=device_flow.AccessDenied()):
            result = Session().complete_login(self.code)
        self.assertEqual(result, LoginResult(success=False, error="denied"))

    def test_expired_returns_expired_error(self):
        with patch.object(device_flow, "poll_once", side_effect=device_flow.ExpiredToken()):
            result = Session().complete_login(self.code)
        self.assertEqual(result, LoginResult(success=False, error="expired"))

    def test_offline_returns_offline_error(self):
        with patch.object(device_flow, "poll_once", side_effect=device_flow.NetworkError("dns")):
            result = Session().complete_login(self.code)
        self.assertEqual(result, LoginResult(success=False, error="offline"))

    def test_should_cancel_stops_promptly_without_killing_the_thread(self):
        """The whole point of should_cancel over thread termination: this
        call must return normally (not raise, not hang) the moment
        should_cancel() goes true, even mid-poll-interval."""
        cancelled = {"flag": False}

        def should_cancel():
            return cancelled["flag"]

        def fake_poll(*a, **k):
            cancelled["flag"] = True  # cancel takes effect on the very next check
            raise device_flow.AuthorizationPending()

        with patch.object(device_flow, "poll_once", side_effect=fake_poll):
            code = device_flow.DeviceCodeResponse(
                device_code="dc-1", user_code="X", verification_uri="u",
                verification_uri_complete="u2", expires_in=30, interval=10,
            )
            start = time.monotonic()
            result = Session().complete_login(code, should_cancel=should_cancel)
            elapsed = time.monotonic() - start

        self.assertEqual(result, LoginResult(success=False, error="cancelled"))
        self.assertLess(elapsed, 2)  # nowhere near the full 10s interval


# --- Session: status / logout / refresh ---------------------------------------

class TestSessionStatus(unittest.TestCase):
    def setUp(self):
        self.fake_collection = _FakeCollection()
        patcher = patch.object(keyring_store, "_collection", return_value=self.fake_collection)
        self.addCleanup(patcher.stop)
        patcher.start()

    def test_not_authenticated_when_nothing_stored(self):
        status = Session().status()
        self.assertFalse(status["authenticated"])
        self.assertIsNone(status["email"])

    def test_authenticated_reports_stored_fields_without_a_network_call(self):
        keyring_store.save({
            "access_token": "tok", "refresh_token": "ref",
            "expires_at": time.time() + 3600,
            "email": "jane@example.com", "name": "Jane Developer",
            "cloud_token": "1|c", "device_id": "device-1",
        })
        with patch("urllib.request.urlopen", side_effect=AssertionError("must not hit the network")):
            status = Session().status()
        self.assertTrue(status["authenticated"])
        self.assertEqual(status["email"], "jane@example.com")
        self.assertTrue(status["cloud_connected"])
        self.assertGreater(status["expires_in"], 3500)

    def test_logout_clears_local_state_only(self):
        keyring_store.save({"access_token": "tok", "expires_at": time.time() + 3600})
        Session().logout()
        self.assertFalse(Session().status()["authenticated"])


class TestRefreshIfNeeded(unittest.TestCase):
    def setUp(self):
        self.fake_collection = _FakeCollection()
        patcher = patch.object(keyring_store, "_collection", return_value=self.fake_collection)
        self.addCleanup(patcher.stop)
        patcher.start()

    def test_no_op_when_not_signed_in(self):
        self.assertTrue(Session().refresh_if_needed())

    def test_no_op_when_far_from_expiry(self):
        keyring_store.save({"refresh_token": "ref", "expires_at": time.time() + 100000})
        with patch.object(device_flow, "refresh_access_token") as mock_refresh:
            Session().refresh_if_needed()
        mock_refresh.assert_not_called()

    def test_refreshes_when_close_to_expiry(self):
        keyring_store.save({"access_token": "old", "refresh_token": "ref",
                             "expires_at": time.time() + 60})
        new_token = device_flow.TokenResponse(access_token="new", refresh_token="ref2", expires_in=3600)
        with patch.object(device_flow, "refresh_access_token", return_value=new_token):
            ok = Session().refresh_if_needed()
        self.assertTrue(ok)
        self.assertEqual(keyring_store.load()["access_token"], "new")

    def test_returns_false_on_refresh_failure_without_raising(self):
        keyring_store.save({"refresh_token": "ref", "expires_at": time.time() + 60})
        with patch.object(device_flow, "refresh_access_token",
                           side_effect=device_flow.DeviceFlowError("boom")):
            ok = Session().refresh_if_needed()
        self.assertFalse(ok)



class TestKeyringDurability(unittest.TestCase):
    """The in-memory `session` collection must never be treated as storage.

    Regression test for the defect that made three successful sign-ins look
    like none: gnome-keyring exposes an unlocked, writable, in-memory
    collection even when every on-disk keyring has failed to unlock. Writing
    the token there succeeds, and it is gone at logout.
    """

    SESSION_PATH = "/org/freedesktop/secrets/collection/session"

    def test_session_collection_is_recognised_as_ephemeral(self):
        self.assertTrue(
            keyring_store._is_ephemeral(_FakeCollection(self.SESSION_PATH)))
        self.assertFalse(keyring_store._is_ephemeral(_FakeCollection()))

    def test_save_refuses_the_in_memory_collection(self):
        ephemeral = _FakeCollection(self.SESSION_PATH)
        with patch.object(keyring_store, "_collection", return_value=ephemeral):
            with self.assertRaises(keyring_store.KeyringUnavailable) as ctx:
                keyring_store.save({"access_token": "abc"})
        self.assertIn("logout", str(ctx.exception))
        self.assertEqual(ephemeral.items, [], "nothing should have been written")

    def test_save_raises_when_the_write_cannot_be_read_back(self):
        """A write the read path cannot find is a failed write, whatever the
        Secret Service reported."""
        class _Amnesiac(_FakeCollection):
            def create_item(self, label, attributes, secret):
                return _FakeItem(secret)  # accepted, never retained

        with patch.object(keyring_store, "_collection", return_value=_Amnesiac()):
            with self.assertRaises(keyring_store.KeyringUnavailable):
                keyring_store.save({"access_token": "abc"})

    def test_load_still_reads_a_token_left_in_the_session_collection(self):
        """Older builds stored it there. Refusing to WRITE there must not
        mean refusing to READ what is already there."""
        ephemeral = _FakeCollection(self.SESSION_PATH)
        ephemeral.create_item("x", {}, b'{"access_token": "legacy"}')
        with patch.object(keyring_store, "_collection", return_value=ephemeral):
            self.assertEqual(keyring_store.load()["access_token"], "legacy")

    def test_an_unlocked_collection_wins_over_an_earlier_locked_one(self):
        """Never prompt past a keyring that is already open.

        unlock() is a D-Bus prompt. A stale locked keyring sitting on the
        default alias must not raise a dialog when the real login keyring,
        unlocked, is right behind it in the list.
        """
        class _Locked(_FakeCollection):
            def __init__(self):
                super().__init__("/org/freedesktop/secrets/aliases/default")
                self.unlock_calls = 0

            def is_locked(self):
                return True

            def unlock(self):
                self.unlock_calls += 1

        locked, unlocked = _Locked(), _FakeCollection()
        with patch.object(keyring_store, "secretstorage"), \
             patch.object(keyring_store, "_durable_collections",
                          return_value=[locked, unlocked]):
            chosen = keyring_store._collection(create=True)

        self.assertIs(chosen, unlocked)
        self.assertEqual(locked.unlock_calls, 0, "must not prompt to unlock")

    def test_status_reports_durable_storage_separately(self):
        with patch.object(keyring_store, "is_available", return_value=True), \
             patch.object(keyring_store, "can_store", return_value=False), \
             patch.object(keyring_store, "load", return_value=None):
            data = Session().status()
        self.assertTrue(data["secure_storage"])
        self.assertFalse(data["durable_storage"])


class TestCloudToken(unittest.TestCase):
    """cloud.solviony.com takes a DIFFERENT credential from solviony.com.

    Regression test for Solvy reporting "cloud service could not be reached"
    on every message: it sent the Solviony ID OAuth access token to Cloud's
    auth:sanctum chat route, which 401s it. The endpoint, the token and the
    network were all fine.
    """

    def test_cloud_token_is_not_the_access_token(self):
        stored = {"access_token": "oauth-abc", "cloud_token": "sanctum-xyz"}
        with patch.object(keyring_store, "load", return_value=stored):
            session = Session()
            self.assertEqual(session.token(), "oauth-abc")
            self.assertEqual(session.cloud_token(), "sanctum-xyz")

    def test_cloud_token_never_makes_a_network_call(self):
        """It is reachable from Solvy's provider probe, which must not block."""
        with patch.object(keyring_store, "load",
                          return_value={"access_token": "oauth-abc"}), \
             patch.object(device_flow, "exchange_for_cloud_token") as exchange:
            self.assertIsNone(Session().cloud_token())
        exchange.assert_not_called()

    def test_ensure_cloud_token_exchanges_and_persists_when_missing(self):
        """complete_login() treats the Cloud exchange as best-effort, so a
        signed-in session legitimately may have no cloud token."""
        stored = {"access_token": "oauth-abc"}
        saved = {}
        with patch.object(keyring_store, "load", return_value=stored), \
             patch.object(keyring_store, "save", side_effect=saved.update), \
             patch.object(device_flow, "exchange_for_cloud_token",
                          return_value={"token": "sanctum-new"}) as exchange:
            self.assertEqual(Session().ensure_cloud_token(), "sanctum-new")
        exchange.assert_called_once()
        self.assertEqual(saved.get("cloud_token"), "sanctum-new")

    def test_ensure_cloud_token_returns_the_cached_one_without_exchanging(self):
        stored = {"access_token": "oauth-abc", "cloud_token": "sanctum-xyz"}
        with patch.object(keyring_store, "load", return_value=stored), \
             patch.object(device_flow, "exchange_for_cloud_token") as exchange:
            self.assertEqual(Session().ensure_cloud_token(), "sanctum-xyz")
        exchange.assert_not_called()

    def test_one_sign_in_reaches_every_surface(self):
        """Signing in once must sign you in everywhere.

        complete_login() treats the Cloud exchange as best-effort, so a
        genuinely signed-in account can hold an access token and no cloud
        token. Every Cloud surface that runs off the UI thread must repair
        that rather than reporting "not signed in" -- which is what Files,
        Settings and the CLI all did while Solvy, the one caller that healed,
        worked perfectly.
        """
        stored = {"access_token": "oauth-abc"}
        saved = {}
        with patch.object(keyring_store, "load", return_value=stored), \
             patch.object(keyring_store, "save", side_effect=saved.update), \
             patch.object(device_flow, "exchange_for_cloud_token",
                          return_value={"token": "sanctum-new"}):
            session = Session()
            # The pure read still reports nothing -- it must stay non-blocking
            # for Solvy's provider probe and the Files sidebar.
            self.assertIsNone(session.cloud_token())
            # The healing accessor produces one and persists it.
            self.assertEqual(session.ensure_cloud_token(), "sanctum-new")
        self.assertEqual(saved.get("cloud_token"), "sanctum-new")

    def test_ensure_cloud_token_survives_an_unwritable_keyring(self):
        """Usable now beats not usable at all."""
        with patch.object(keyring_store, "load",
                          return_value={"access_token": "oauth-abc"}), \
             patch.object(keyring_store, "save",
                          side_effect=keyring_store.KeyringUnavailable("locked")), \
             patch.object(device_flow, "exchange_for_cloud_token",
                          return_value={"token": "sanctum-new"}):
            self.assertEqual(Session().ensure_cloud_token(), "sanctum-new")

if __name__ == "__main__":
    unittest.main(verbosity=2)
