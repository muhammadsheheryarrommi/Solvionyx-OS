# Solviony Platform Integration Guide — Solvionyx OS Aurora

> Converted from `solvionyx-os-integrationguide-complete.md.pdf` (prepared July 2026,
> for Sheheryar / Solvionyx OS Aurora development). **The OAuth client secret has been
> removed from this copy on purpose — see "Credentials" below.** This document covers
> Solviony ID, Solviony Cloud, and Solviony Labs / App Store, in the order a user
> actually experiences them: sign in during OS setup, then Drive/Mail once signed in,
> then browsing/installing apps.

## Part 1 — Solviony ID (Account Sign-In)

### The mechanism: OAuth 2.0 Device Authorization Grant

The standard flow for a native OS/app with no embedded browser control over a remote
web service — the same pattern Apple, Google, Microsoft, and streaming devices use for
setup-time account sign-in.

1. OS requests a device code + user code from Solviony ID
2. OS displays the user code and a URL (or opens a browser/webview to it)
3. User completes sign-in on any device
4. OS polls a token endpoint in the background
5. Once approved, the OS receives real access + refresh tokens
6. OS uses the access token to fetch the user's profile and complete setup

No password ever touches the OS.

### Credentials

```
OAuth Server: https://solviony.com
Client ID:    a240a20e-0c62-4798-adb3-4ccdaf5b6d36
Grant Type:   Device Authorization Grant (urn:ietf:params:oauth:grant-type:device_code)
```

**The source document also included a `client_secret`. It is deliberately not
reproduced here or anywhere in this repo.** Per `CLAUDE.md`'s hard rules and this
project's own Milestone 2 brief: Solvionyx OS is a public OAuth client. Every install
ships identical bytes, so any client secret baked into the image is extractable by
anyone with the image and provides zero real security — RFC 8628 device flow does not
require one. If a token request ever appears to need `client_secret`, that's a sign the
Solviony ID server needs to register this client as public (no-secret), not a sign the
secret belongs in this codebase. Flag it upstream rather than embedding it.

The client ID is not sensitive and belongs in the OS's own config, not hardcoded deep
in application code.

### Endpoints

| Purpose | Method | URL |
|---|---|---|
| Request device + user code | POST | `https://solviony.com/oauth/device/code` |
| User-facing verification page | GET (browser) | `https://solviony.com/oauth/device/authorize` |
| Poll for token | POST | `https://solviony.com/oauth/token` |
| Fetch signed-in user's profile | GET | `https://solviony.com/api/user` |
| Refresh an expiring token | POST | `https://solviony.com/oauth/token` |

### Step 1 — Request a device code

```
POST https://solviony.com/oauth/device/code
Content-Type: application/x-www-form-urlencoded

client_id=a240a20e-0c62-4798-adb3-4ccdaf5b6d36
scope=
```

Response:

```json
{
  "device_code": "long-opaque-string",
  "user_code": "ABCD-EFGH",
  "verification_uri": "https://solviony.com/oauth/device/authorize",
  "verification_uri_complete": "https://solviony.com/oauth/device/authorize?user_code=...",
  "expires_in": 1800,
  "interval": 5
}
```

Show `user_code` on screen, and open/display `verification_uri_complete` (pre-fills
the code — the smoothest path if the OS can open a browser/webview).

### Step 2 — User completes sign-in

Happens in a browser, not OS UI. Nothing further for the OS to do here except wait/poll.

### Step 3 — Poll for the token

Every `interval` seconds, until approved or expired:

```
POST https://solviony.com/oauth/token
Content-Type: application/x-www-form-urlencoded

grant_type=urn:ietf:params:oauth:grant-type:device_code
device_code=THE_DEVICE_CODE_FROM_STEP_1
client_id=a240a20e-0c62-4798-adb3-4ccdaf5b6d36
```

Responses while polling:
- `{"error": "authorization_pending"}` → keep polling at the same interval
- `{"error": "slow_down"}` → increase interval by ~5s, continue
- `{"error": "access_denied"}` or `{"error": "expired_token"}` → stop, offer to restart from Step 1

On success (200):

```json
{
  "token_type": "Bearer",
  "expires_in": 31536000,
  "access_token": "eyJ...",
  "refresh_token": "def..."
}
```

Store both tokens in OS-level secure storage (Keychain-equivalent, not a plaintext
config file).

### Step 4 — Fetch the user's profile

```
GET https://solviony.com/api/user
Authorization: Bearer THE_ACCESS_TOKEN
Accept: application/json
```

Returns the full Solviony ID user record (id, name, email, email_verified_at,
avatar_url, first_name, last_name, phone, provider, created_at, etc.) — sensitive
fields like password hashes and 2FA secrets are never included regardless of auth
method.

### Token refresh

```
POST https://solviony.com/oauth/token
Content-Type: application/x-www-form-urlencoded

grant_type=refresh_token
refresh_token=THE_REFRESH_TOKEN
client_id=a240a20e-0c62-4798-adb3-4ccdaf5b6d36
```

Returns a fresh access token (and typically a new refresh token — always store
whichever comes back).

## Part 2 — Solviony Cloud (Drive, Mail, File Sync)

### Two-step auth model

Solviony Cloud's API uses Laravel Sanctum, a different mechanism from Solviony ID's
OAuth2 server. The OS needs to:

1. Get a Solviony ID access token (Part 1, above)
2. Exchange it for a Cloud-specific Sanctum token (below)

This Sanctum token is what actually authenticates every Drive/Mail/Sync API call.

### Step 1 — Exchange Solviony ID token for a Cloud token

```
POST https://cloud.solviony.com/api/auth/device-token
Content-Type: application/json

{
  "access_token": "THE_SOLVIONY_ID_ACCESS_TOKEN",
  "device_name": "Solvionyx OS - <hostname or device UUID>"
}
```

Success (200):

```json
{
  "token": "1|abcdefghijklmnopqrstuvwxyz1234567890...",
  "user": { "id": 42, "name": "Jane Developer", "email": "jane@example.com" }
}
```

Failure (401) if the Solviony ID token was invalid/expired:

```json
{ "error": "invalid_token" }
```

→ go back through Solviony ID's device flow for a fresh token, retry.

On first-ever exchange for a given Solviony ID account, Cloud automatically creates a
matching Cloud account and default "Personal" workspace — no separate Cloud signup
needed. Users are also automatically enrolled in the free Freemium plan (25GB) at this
point.

### Step 2 — Use the Cloud token for all API calls

```
Authorization: Bearer THE_CLOUD_TOKEN
Accept: application/json
```

### Step 3 — Register the device (recommended)

```
POST https://cloud.solviony.com/api/sync/register
Authorization: Bearer THE_CLOUD_TOKEN
Content-Type: application/json

{
  "device_name": "My Solvionyx Desktop",
  "device_id": "<stable unique ID for this OS install - e.g. machine-id>",
  "platform": "solvionyx_os",
  "version": "1.0.0"
}
```

Records the device on the user's account (for a future "manage your devices" UI).
`platform: "solvionyx_os"` is already a recognized value.

### Confirmed API surface

All require `Authorization: Bearer` from Step 1 unless noted.

**Drive**

| Method | Path | Purpose |
|---|---|---|
| GET | `/api/drive/listing` | List files/folders |
| GET | `/api/drive/search` | Search Drive |
| GET | `/api/files/{uuid}` | File details |
| DELETE | `/api/files/{uuid}` | Delete a file |
| PATCH | `/api/files/{uuid}/move` | Move a file |
| GET | `/api/files/{uuid}/preview` | Get a preview |
| PATCH | `/api/files/{uuid}/rename` | Rename a file |
| POST | `/api/files/{uuid}/restore` | Restore a soft-deleted file |
| POST | `/api/files/{uuid}/star` | Star/favorite a file |
| POST | `/api/folders` | Create a folder |
| GET | `/api/folders/{uuid}` | Folder details |
| DELETE | `/api/folders/{uuid}` | Delete a folder |
| PATCH | `/api/folders/{uuid}/move` | Move a folder |
| PATCH | `/api/folders/{uuid}/rename` | Rename a folder |
| POST | `/api/folders/{uuid}/star` | Star/favorite a folder |

**Uploads (chunked, for large files)**

| Method | Path | Purpose |
|---|---|---|
| POST | `/api/uploads/chunk` | Upload one chunk |
| POST | `/api/uploads/finalize` | Finalize a chunked upload |

Storage quota is enforced — uploads that would exceed the user's plan limit are
rejected before the first chunk completes.

**Sync (most relevant for an OS-level sync client)**

| Method | Path | Purpose |
|---|---|---|
| POST | `/api/sync/delta` | Get changes since last sync — core polling endpoint |
| POST | `/api/sync/register` | Register this device (Step 3 above) |

**Mail**

| Method | Path | Purpose |
|---|---|---|
| GET | `/api/mail/folders/{slug}` | List messages in a folder |
| GET | `/api/mail/messages/{uuid}` | Get a message |
| DELETE | `/api/mail/messages/{uuid}` | Delete a message |
| POST | `/api/mail/messages/{uuid}/star` | Star a message |
| POST | `/api/mail/send` | Send an email |

**Sharing**

| Method | Path | Purpose |
|---|---|---|
| POST | `/api/shares` | Create a share for a file/folder |
| DELETE | `/api/shares/{uuid}` | Revoke a share |

**Workspaces**

| Method | Path | Purpose |
|---|---|---|
| GET | `/api/workspaces` | List workspaces |
| POST | `/api/workspaces` | Create a workspace |
| PATCH | `/api/workspaces/{uuid}` | Update a workspace |
| DELETE | `/api/workspaces/{uuid}` | Delete a workspace |
| POST | `/api/workspaces/{uuid}/members` | Add a member |

**User**

| Method | Path | Purpose |
|---|---|---|
| GET | `/api/user` | Current user's profile |

> Note (from the source doc): exact request/response JSON field names for each
> endpoint body haven't been individually verified against every controller — confirm
> empirically via a REST client, or ask Solviony to verify specific ones.

### Storage plans

Users are auto-enrolled in Freemium (25GB, free) on first sign-in. Paid tiers: Basic
($0.99/mo, 100GB), Standard ($3.99/mo, 250GB), Premium ($8.99/mo, 1TB), Solviony Plus
($19.99/mo, 2TB). If Solvionyx OS surfaces storage usage/upgrade prompts in Settings,
the user's current plan and usage can be read from the `/api/user` response combined
with Cloud's storage quota fields.

## Part 3 — Solviony Labs / App Store

### The feed: how apps are discovered

```
GET https://solviony.com/labs/appstream.xml
```

A standard **AppStream Collection XML** feed — public, no auth needed — listing every
approved, publicly-visible Labs app (plugins and desktop apps, free and paid).
Generated live on every request; approving an app in the Labs admin panel makes it
appear immediately.

### Wiring it into GNOME Software

GNOME Software natively supports fetching AppStream data from a remote URL (the same
mechanism Endless OS uses for their curated app store). No packaging/repackaging
needed for basic browsing.

```
gsettings set org.gnome.software external-appstream-urls "['https://solviony.com/labs/appstream.xml']"
```

For a system-wide default baked into the OS image, use a dconf override instead:

```ini
# /etc/dconf/db/local.d/00-solviony-appstream
[org/gnome/software]
external-appstream-urls=['https://solviony.com/labs/appstream.xml']
```

Then `dconf update` during image build. GNOME Software downloads and refreshes this
automatically at runtime.

### What's in each feed entry

Standard AppStream fields: `id` (`com.solviony.labs.{slug}`), `name`, `summary`,
`description`, `icon` (when uploaded), `categories`, `releases` (current version).

Plus custom informational fields under `<custom>`:

| Key | Meaning |
|---|---|
| `x-solviony-price-cents` | 0 for free apps, otherwise price in cents |
| `x-solviony-app-id` | Internal Labs submission ID |
| `x-solviony-slug` | Labs submission slug |

### Paid apps need custom install handling

Standard GNOME Software expects "Install" to fetch a package/bundle directly — no
concept of "this costs money, check entitlement." Free apps can use a standard
direct-download bundle reference. Paid apps need custom logic in Solvionyx OS's
Software client fork, on "Install":

1. Check `x-solviony-price-cents` — if `0`, proceed with normal download
2. If non-zero, check entitlements:
   ```
   GET https://solviony.com/api/labs/user/entitlements
   Authorization: Bearer <Solviony ID token>
   ```
3. If not entitled, initiate purchase:
   ```
   POST https://solviony.com/api/labs/apps/{x-solviony-app-id}/purchase
   Authorization: Bearer <Solviony ID token>
   ```
   Creates a Stripe Checkout session — open in a browser/webview.
4. Once purchased (or already entitled), fetch the download:
   ```
   GET https://solviony.com/api/labs/apps/{x-solviony-app-id}/download
   Authorization: Bearer <Solviony ID token>
   ```
   Returns a signed, time-limited download URL.

Uses the same Solviony ID Bearer token from Part 1 — no separate auth system.

### Other Labs API endpoints

| Method | Path | Purpose |
|---|---|---|
| GET | `/api/labs/apps` | List all public apps (same data source as the feed, JSON form) |
| GET | `/api/labs/apps/{id}` | Single app detail |
| GET | `/api/labs/apps/{id}/updates` | Check for a newer version |
| POST | `/api/labs/apps/{id}/install-event` | Log an install (for analytics) |

## Scope & Known Gaps

**SolvyAI Assistant — not covered here.** Solvy already exists as a native Solvionyx OS
component, separate from Solviony's web backend. Nothing in Milestone 3 (voice, LLM
integration, desktop awareness) touches any API documented in this file — that work is
scoped entirely on the OS side.

**Account disconnect/revoke — not yet built.** Milestone 2 asks for "Disconnect
account" in OS Settings. There's currently no API endpoint for cleanly revoking a
Solviony ID or Cloud token from the client side. If this is needed, raise it with
Solviony to build a proper revocation endpoint — don't rely on simply discarding the
locally-stored token, since it would remain valid server-side. (This is the open
question M2's brief calls out explicitly.)

**No live Stripe keys yet.** The purchase/entitlement flow (Part 3) is fully built and
routed but hasn't been tested end-to-end with real payments — live Stripe keys aren't
configured on Solviony's side yet. Free apps (including the already-published
"Solviony Hub") work today with zero additional setup. Cloud's paid storage plans have
the same status.

**No staging environment.** Everything documented here runs against production
(`solviony.com` / `cloud.solviony.com`). Test with a real or disposable Solviony ID
account — there's no sandbox to test against separately.
