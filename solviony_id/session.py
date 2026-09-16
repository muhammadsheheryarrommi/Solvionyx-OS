"""Session: the one class Milestone 2's UIs are built on top of. Wraps
device_flow.py (the wire protocol) and keyring_store.py (persistence) so
neither the first-boot wizard nor the Settings panel talk to either
directly.
"""

from __future__ import annotations

import socket
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from solviony_id import device_flow, keyring_store
from solviony_id.constants import CLIENT_ID, REFRESH_MARGIN_SECONDS

_MACHINE_ID_PATH = Path("/etc/machine-id")

# Polling ticks in small increments rather than one long time.sleep(interval)
# so a should_cancel() callback (wired to "Skip for Later") is noticed
# promptly instead of only between whole-interval boundaries -- see
# complete_login()'s docstring on why this matters.
_CANCEL_CHECK_GRANULARITY = 0.5


@dataclass(frozen=True)
class LoginResult:
    success: bool
    # One of: "denied", "expired", "offline", "cancelled", "misconfigured",
    # "error" -- unset when success is True.
    error: str | None = None
    # The specific reason, when there is one worth showing. "error" on its own
    # becomes "Something went wrong", which told a user nothing while the
    # server was replying with an exact diagnosis.
    message: str | None = None
    user: dict | None = None
    cloud_connected: bool = False


def device_id() -> str:
    """Stable unique ID for this OS install, per the integration guide's
    own suggestion ('e.g. machine-id'). Falls back to the hostname if
    /etc/machine-id is somehow unreadable, rather than crashing --
    device registration is best-effort (see device_flow.register_cloud_device)."""
    try:
        return _MACHINE_ID_PATH.read_text().strip()
    except OSError:
        return socket.gethostname()


class Session:
    def __init__(self, client_id: str = CLIENT_ID, device_name: str | None = None):
        self.client_id = client_id
        self.device_name = device_name or f"Solvionyx OS - {socket.gethostname()}"

    # --- login flow ---------------------------------------------------------

    def begin_login(self) -> device_flow.DeviceCodeResponse:
        """Kicks off the device flow. The caller displays user_code and a
        QR of verification_uri_complete, then calls complete_login() with
        the returned object -- typically from a worker thread, since this
        one call is fast but complete_login() blocks until the user acts."""
        return device_flow.request_device_code(self.client_id)

    def complete_login(
        self,
        code: device_flow.DeviceCodeResponse,
        should_cancel: Callable[[], bool] = lambda: False,
        on_state: Callable[[str], None] | None = None,
    ) -> LoginResult:
        """Blocking poll loop -- call from a worker thread, never the GTK
        main thread. Marshal on_state() calls back to the UI thread with
        GLib.idle_add(); this function itself does no GTK calls at all.

        should_cancel() is checked between every short sleep tick, not just
        between whole poll intervals, so wiring "Skip for Later" to it
        actually feels responsive rather than only taking effect once every
        several seconds. This never kills the thread -- it just returns a
        LoginResult(success=False, error="cancelled") and lets the caller's
        own thread function return normally.
        """
        deadline = time.monotonic() + code.expires_in
        interval = code.interval
        notify = on_state or (lambda _state: None)

        notify("polling")
        while True:
            if should_cancel():
                return LoginResult(success=False, error="cancelled")
            if time.monotonic() >= deadline:
                return LoginResult(success=False, error="expired")

            try:
                token = device_flow.poll_once(code.device_code, self.client_id)
            except device_flow.AuthorizationPending:
                pass
            except device_flow.SlowDown:
                interval += 5
            except device_flow.AccessDenied:
                return LoginResult(success=False, error="denied")
            except device_flow.ExpiredToken:
                return LoginResult(success=False, error="expired")
            except device_flow.NetworkError:
                return LoginResult(success=False, error="offline")
            except device_flow.ClientMisconfigured as exc:
                # Carry the explanation through instead of flattening it to
                # "error". Retrying cannot help -- the OAuth client
                # registration is wrong server-side -- so the UI needs to say
                # that rather than offering Try Again and failing identically.
                return LoginResult(success=False, error="misconfigured",
                                   message=str(exc))
            except device_flow.DeviceFlowError as exc:
                return LoginResult(success=False, error="error",
                                   message=str(exc))
            else:
                return self._finish_login(token, notify)

            if not self._sleep_cancellable(interval, should_cancel):
                return LoginResult(success=False, error="cancelled")

    def _sleep_cancellable(self, seconds: float, should_cancel: Callable[[], bool]) -> bool:
        """Returns False the moment should_cancel() goes true, having slept
        for less than `seconds` -- True if the full duration elapsed."""
        elapsed = 0.0
        while elapsed < seconds:
            if should_cancel():
                return False
            tick = min(_CANCEL_CHECK_GRANULARITY, seconds - elapsed)
            time.sleep(tick)
            elapsed += tick
        return True

    def _finish_login(self, token: device_flow.TokenResponse, notify: Callable[[str], None]) -> LoginResult:
        notify("fetching_profile")
        try:
            profile = device_flow.fetch_user_profile(token.access_token)
        except device_flow.DeviceFlowError:
            return LoginResult(success=False, error="error")

        data = {
            "access_token": token.access_token,
            "refresh_token": token.refresh_token,
            "expires_at": time.time() + token.expires_in,
            "email": profile.get("email"),
            "name": profile.get("name"),
            "device_id": device_id(),
            "cloud_token": None,
        }

        # Cloud connection is "plus" per Milestone 2's own title, not a
        # precondition for Solviony ID sign-in succeeding -- a Cloud hiccup
        # here must not fail the whole first-boot flow. cloud_connected in
        # the stored/returned state reflects reality either way, honestly.
        notify("connecting_cloud")
        cloud_connected = False
        try:
            cloud = device_flow.exchange_for_cloud_token(token.access_token, self.device_name)
            data["cloud_token"] = cloud["token"]
            cloud_connected = True
            try:
                device_flow.register_cloud_device(cloud["token"], self.device_name, data["device_id"])
            except device_flow.DeviceFlowError:
                pass  # registration is explicitly best-effort per the integration guide
        except device_flow.DeviceFlowError:
            pass

        try:
            keyring_store.save(data)
        except keyring_store.KeyringUnavailable:
            # Distinct from "error" on purpose. The sign-in itself SUCCEEDED
            # -- the server issued a token and it is valid. What failed is
            # this machine's ability to remember it. Reporting that as a
            # generic failure is what let three real sign-ins look identical
            # to three failures.
            return LoginResult(success=False, error="storage")

        notify("success")
        return LoginResult(success=True, user=profile, cloud_connected=cloud_connected)

    # --- status / logout -----------------------------------------------------

    def status(self) -> dict:
        """No network call -- see Milestone 2 Task 4: the background agent
        (agent.py) handles refresh; this just reports what's already
        stored. secure_storage reports honestly whether the keyring itself
        is reachable, rather than assuming yes.

        durable_storage is the separate, harder question: a keyring can be
        perfectly readable and still lose the token at logout, because the
        Secret Service always offers an in-memory `session` collection even
        when every real keyring failed to unlock. Reporting only
        secure_storage is why three successful sign-ins looked identical to
        never having signed in at all."""
        secure_storage = keyring_store.is_available()
        durable_storage = keyring_store.can_store()
        data = keyring_store.load() if secure_storage else None

        if not data:
            return {
                "authenticated": False,
                "email": None,
                "name": None,
                "cloud_connected": False,
                "secure_storage": secure_storage,
                "durable_storage": durable_storage,
                "device_id": device_id(),
                "expires_in": 0,
            }

        expires_in = max(0, int(data.get("expires_at", 0) - time.time()))
        return {
            "authenticated": True,
            "email": data.get("email"),
            "name": data.get("name"),
            "cloud_connected": bool(data.get("cloud_token")),
            "secure_storage": secure_storage,
            "durable_storage": durable_storage,
            "device_id": data.get("device_id", device_id()),
            "expires_in": expires_in,
        }

    def logout(self) -> None:
        """LOCAL ONLY. Solviony ID has no revocation endpoint (confirmed in
        docs/integration-guide.md's Scope & Known Gaps) -- this clears local
        storage and nothing else. Tokens remain valid server-side until
        they naturally expire. Any UI calling this must say so; see
        Milestone 2 Task 3's answered question in CLAUDE.md."""
        keyring_store.clear()

    # --- background refresh (used by agent.py) --------------------------------

    def refresh_if_needed(self) -> bool:
        """Returns True if a refresh happened (or none was needed), False
        if refresh was needed but failed -- the agent decides what to do
        with that (log and retry next cycle, not crash)."""
        data = keyring_store.load()
        if not data or not data.get("refresh_token"):
            return True  # nothing to refresh -- not signed in, not an error

        if data.get("expires_at", 0) - time.time() > REFRESH_MARGIN_SECONDS:
            return True  # not close to expiring yet

        try:
            token = device_flow.refresh_access_token(data["refresh_token"], self.client_id)
        except device_flow.DeviceFlowError:
            return False

        data["access_token"] = token.access_token
        data["refresh_token"] = token.refresh_token
        data["expires_at"] = time.time() + token.expires_in
        try:
            keyring_store.save(data)
        except keyring_store.KeyringUnavailable:
            return False
        return True

    def token(self) -> str | None:
        """The SOLVIONY ID access token. Used by Milestone 4 (Labs/Store) per
        its own brief: `solviony-id token`. Returns the stored access token
        as-is -- refreshing it is the agent's job (refresh_if_needed()), not
        this accessor's.

        NOT accepted by cloud.solviony.com. See cloud_token()."""
        data = keyring_store.load()
        return data.get("access_token") if data else None

    def cloud_token(self) -> str | None:
        """The SOLVIONY CLOUD token. A DIFFERENT CREDENTIAL FROM token().

        solviony.com issues an OAuth access token through the device flow.
        cloud.solviony.com issues its own Sanctum token, obtained by
        exchanging the first one at /api/auth/device-token. Every
        `auth:sanctum` route on Cloud rejects the OAuth token with 401.

        Solvy sent `token()` to Cloud's chat endpoint and therefore got 401
        on every single message, which surfaced to the user as "Solvy's cloud
        service could not be reached... may not be available in your region
        yet" -- a confident, entirely wrong explanation for a bad Bearer
        header. The two accessors are named and documented separately now
        precisely so the next caller has to choose on purpose.

        Pure read, NO NETWORK: this is reachable from Solvy's provider probe,
        and that probe must never block. Use ensure_cloud_token() where a
        network round trip is acceptable.
        """
        data = keyring_store.load()
        return data.get("cloud_token") if data else None

    def ensure_cloud_token(self) -> str | None:
        """cloud_token(), obtaining one if the session has none.

        MAKES A NETWORK CALL when the cache is empty, so never call this from
        a probe, a constructor, or anything a service's startup waits on.

        Worth doing at all because complete_login() treats the Cloud exchange
        as best-effort -- a Cloud hiccup during sign-in must not fail the
        whole first-boot flow -- which leaves a perfectly signed-in user with
        no cloud token and no way to get one short of signing out and back
        in. This repairs that on the next request instead.
        """
        cached = self.cloud_token()
        if cached:
            return cached

        data = keyring_store.load()
        access = (data or {}).get("access_token")
        if not access:
            return None

        try:
            cloud = device_flow.exchange_for_cloud_token(access, self.device_name)
        except device_flow.DeviceFlowError:
            return None

        data["cloud_token"] = cloud["token"]
        try:
            keyring_store.save(data)
        except keyring_store.KeyringUnavailable:
            pass  # usable right now, just not remembered -- better than nothing
        return data["cloud_token"]
