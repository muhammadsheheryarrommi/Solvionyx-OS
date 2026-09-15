"""Low-level HTTP client for Solviony ID's OAuth 2.0 Device Authorization
Grant and the Solviony Cloud token exchange.

Pure stdlib (urllib) -- python3-requests is not in this image's package list
and there's no reason to add it for a handful of POST/GET calls. See
CLAUDE.md's "Python: stdlib-first" convention.

Every endpoint and response shape here is taken directly from
docs/integration-guide.md, not guessed.
"""

from __future__ import annotations

import json
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass

from solviony_id.constants import (
    CLIENT_ID,
    CLOUD_DEVICE_TOKEN_URL,
    CLOUD_SYNC_REGISTER_URL,
    DEVICE_CODE_URL,
    DEVICE_GRANT_TYPE,
    PLATFORM,
    REFRESH_GRANT_TYPE,
    TOKEN_URL,
    USER_URL,
)

TIMEOUT_SECONDS = 15

# The device-code request gets far longer than the rest.
#
# Measured against the live endpoint, it returns anywhere between 0.4 and 9.1
# seconds -- TLS connect is a steady 0.1s, so the variance is server-side
# processing. 15 seconds is comfortable on a desktop and not comfortable at
# all inside an emulated VM, where it surfaced as "The read operation timed
# out" before any code was ever shown. This is a one-shot, user-initiated
# request, so waiting longer costs nothing and failing early costs the whole
# sign-in.
DEVICE_CODE_TIMEOUT_SECONDS = 45


class DeviceFlowError(Exception):
    """Base for every error this module raises -- callers that just want
    'something went wrong, show a generic error state' can catch this one
    class rather than enumerating every subtype."""


class AuthorizationPending(DeviceFlowError):
    """Keep polling at the same interval."""


class SlowDown(DeviceFlowError):
    """Keep polling, but increase the interval by ~5s first."""


class AccessDenied(DeviceFlowError):
    """The user declined on the verification page. Stop; offer to restart."""


class ExpiredToken(DeviceFlowError):
    """The device code expired before the user finished. Stop; offer to restart."""


class NetworkError(DeviceFlowError):
    """Could not reach the server at all -- distinct from the server
    actively responding with an OAuth error, so the UI can show "offline"
    rather than "denied"."""


class ClientMisconfigured(DeviceFlowError):
    """The OAuth client itself is wrong, server-side.

    Distinct from the transient errors above because no amount of retrying or
    re-authorising helps -- the registration has to change.
    """


class InvalidToken(DeviceFlowError):
    """A Solviony ID access token was rejected by Cloud's device-token
    exchange (401 invalid_token, per the integration guide) -- the caller
    should go back through the device flow for a fresh token."""


@dataclass(frozen=True)
class DeviceCodeResponse:
    device_code: str
    user_code: str
    verification_uri: str
    verification_uri_complete: str
    expires_in: int
    interval: int


@dataclass(frozen=True)
class TokenResponse:
    access_token: str
    refresh_token: str
    expires_in: int
    token_type: str = "Bearer"


def _post_form(url: str, fields: dict, timeout: int | None = None) -> tuple[int, dict]:
    """Returns (http_status, parsed_json_body). Raises NetworkError if the
    request never got a response at all (DNS failure, connection refused,
    timeout) -- as opposed to the server responding with an error status,
    which is returned normally so the caller can inspect the JSON body
    (OAuth error semantics live in the body, not just the status code)."""
    data = urllib.parse.urlencode(fields).encode()
    req = urllib.request.Request(url, data=data, method="POST")
    req.add_header("Content-Type", "application/x-www-form-urlencoded")
    req.add_header("Accept", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout or TIMEOUT_SECONDS) as resp:
            return resp.status, json.loads(resp.read().decode())
    except urllib.error.HTTPError as exc:
        try:
            body = json.loads(exc.read().decode())
        except (ValueError, UnicodeDecodeError):
            body = {}
        return exc.code, body
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise NetworkError(str(exc)) from exc


def _post_json(url: str, payload: dict, bearer: str | None = None) -> tuple[int, dict]:
    data = json.dumps(payload).encode()
    req = urllib.request.Request(url, data=data, method="POST")
    req.add_header("Content-Type", "application/json")
    req.add_header("Accept", "application/json")
    if bearer:
        req.add_header("Authorization", f"Bearer {bearer}")
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:
            body = resp.read()
            return resp.status, (json.loads(body.decode()) if body else {})
    except urllib.error.HTTPError as exc:
        try:
            body = json.loads(exc.read().decode())
        except (ValueError, UnicodeDecodeError):
            body = {}
        return exc.code, body
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise NetworkError(str(exc)) from exc


def _get_json(url: str, bearer: str) -> tuple[int, dict]:
    req = urllib.request.Request(url, method="GET")
    req.add_header("Accept", "application/json")
    req.add_header("Authorization", f"Bearer {bearer}")
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:
            return resp.status, json.loads(resp.read().decode())
    except urllib.error.HTTPError as exc:
        try:
            body = json.loads(exc.read().decode())
        except (ValueError, UnicodeDecodeError):
            body = {}
        return exc.code, body
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise NetworkError(str(exc)) from exc


def request_device_code(client_id: str = CLIENT_ID) -> DeviceCodeResponse:
    # One retry on a network failure. The endpoint's response time swings by
    # more than an order of magnitude, and losing the whole sign-in to a
    # single slow request is a poor trade when retrying costs one round trip.
    last: Exception | None = None
    for attempt in range(2):
        try:
            status, body = _post_form(
                DEVICE_CODE_URL, {"client_id": client_id, "scope": ""},
                timeout=DEVICE_CODE_TIMEOUT_SECONDS)
            break
        except NetworkError as exc:
            last = exc
            if attempt == 0:
                time.sleep(1)
    else:
        raise NetworkError(
            f"Could not reach Solviony ID after two attempts: {last}")
    if status != 200:
        raise DeviceFlowError(f"device code request failed: HTTP {status} {body}")
    return DeviceCodeResponse(
        device_code=body["device_code"],
        user_code=body["user_code"],
        verification_uri=body["verification_uri"],
        verification_uri_complete=body["verification_uri_complete"],
        expires_in=int(body["expires_in"]),
        interval=int(body.get("interval", 5)),
    )


def poll_once(device_code: str, client_id: str = CLIENT_ID) -> TokenResponse:
    """One poll attempt. Raises AuthorizationPending/SlowDown/AccessDenied/
    ExpiredToken per docs/integration-guide.md's documented responses;
    returns a TokenResponse only on success. Callers own the sleep/retry
    loop (see Session.complete_login()) so they can check a should_cancel
    callback between attempts."""
    status, body = _post_form(
        TOKEN_URL,
        {
            "grant_type": DEVICE_GRANT_TYPE,
            "device_code": device_code,
            "client_id": client_id,
        },
    )
    if status == 200:
        return TokenResponse(
            access_token=body["access_token"],
            refresh_token=body["refresh_token"],
            expires_in=int(body.get("expires_in", 0)),
            token_type=body.get("token_type", "Bearer"),
        )

    error = body.get("error")
    if error == "authorization_pending":
        raise AuthorizationPending()
    if error == "slow_down":
        raise SlowDown()
    if error == "access_denied":
        raise AccessDenied()
    if error == "expired_token":
        raise ExpiredToken()
    # Anything else is a server-side misconfiguration, not something the user
    # did. Surface the hint rather than burying it: a Passport client
    # registered as CONFIDENTIAL rejects the device grant with
    #   400 invalid_request ... hint: "Check the `client_secret` parameter"
    # on the very first poll, which reaches the user as a generic "Something
    # went wrong" two seconds after the code appears. The device grant exists
    # precisely so a distributed OS holds no secret, so the fix is to register
    # the client as public -- not to ship one.
    hint = body.get("hint") or body.get("error_description") or ""
    if error == "invalid_request" and "client_secret" in str(hint):
        raise ClientMisconfigured(
            "Solviony ID rejected this device because its OAuth client is "
            "registered as confidential (it expects a client_secret). The "
            "device authorization grant requires a PUBLIC client. This needs "
            "fixing on the server; nothing can be changed on this machine to "
            "work around it."
        )
    raise DeviceFlowError(
        f"unexpected token response: HTTP {status} {body}"
        + (f" -- {hint}" if hint else ""))


def refresh_access_token(refresh_token: str, client_id: str = CLIENT_ID) -> TokenResponse:
    status, body = _post_form(
        TOKEN_URL,
        {
            "grant_type": REFRESH_GRANT_TYPE,
            "refresh_token": refresh_token,
            "client_id": client_id,
        },
    )
    if status != 200:
        raise DeviceFlowError(f"token refresh failed: HTTP {status} {body}")
    return TokenResponse(
        access_token=body["access_token"],
        # Per the integration guide: "typically a new refresh token --
        # always store whichever comes back". Not every refresh response
        # is guaranteed to include one, so fall back to the token we just
        # used rather than dropping refresh capability entirely.
        refresh_token=body.get("refresh_token", refresh_token),
        expires_in=int(body.get("expires_in", 0)),
        token_type=body.get("token_type", "Bearer"),
    )


def fetch_user_profile(access_token: str) -> dict:
    status, body = _get_json(USER_URL, access_token)
    if status != 200:
        raise DeviceFlowError(f"profile fetch failed: HTTP {status} {body}")
    return body


def exchange_for_cloud_token(access_token: str, device_name: str) -> dict:
    """Returns {"token": ..., "user": {...}}. Raises InvalidToken on 401
    (per the integration guide's documented failure shape) so the caller
    can distinguish "go re-auth with Solviony ID" from a generic error."""
    status, body = _post_json(
        CLOUD_DEVICE_TOKEN_URL,
        {"access_token": access_token, "device_name": device_name},
    )
    if status == 401 or body.get("error") == "invalid_token":
        raise InvalidToken()
    if status != 200:
        raise DeviceFlowError(f"cloud token exchange failed: HTTP {status} {body}")
    return body


def register_cloud_device(cloud_token: str, device_name: str, device_id: str,
                           version: str = "1.0.0") -> None:
    """Best-effort per the integration guide ("recommended", not required
    for the exchange itself to work) -- callers should not treat a failure
    here as a login failure."""
    status, body = _post_json(
        CLOUD_SYNC_REGISTER_URL,
        {
            "device_name": device_name,
            "device_id": device_id,
            "platform": PLATFORM,
            "version": version,
        },
        bearer=cloud_token,
    )
    if status != 200:
        raise DeviceFlowError(f"device registration failed: HTTP {status} {body}")
