# Solviony Cloud: the Drive API cannot be reached by anything but the website

Found 2026-09-15, while starting Solvionyx OS's Cloud integration.

## What is actually true

`cloud.solviony.com` has 42 API routes. **Five of them accept a token.**

| Route | Middleware | Usable by the OS |
|---|---|---|
| `POST /api/auth/device-token` | (none) | yes |
| `GET /api/user` | `api`, `auth:sanctum` | yes |
| `POST /api/sync/delta`, `/api/sync/register` | `api`, `auth:sanctum` | yes |
| `POST /api/ai/chat` | `api`, `auth:sanctum` | yes |
| `GET /api/drive/listing`, `/api/drive/search` | **`web`**, `Authenticate` | **no** |
| `/api/files/*`, `/api/folders/*`, `/api/mail/*`, `/api/notifications*`, `/api/shares*`, `/api/workspaces*`, `/api/uploads/*` | **`web`**, `Authenticate` | **no** |

Everything in the second half is defined in `routes/web.php`, not
`routes/api.php`, under a `Route::prefix("api")` inside the `web` group. Its
own comment says what it is:

```php
// Drive SPA API (session-authenticated)
```

They authenticate by **session cookie**, same-origin, for the Cloud website's
own JavaScript. A bearer token gets `401 Unauthenticated` from every one of
them — verified live with a valid Sanctum token that returns `200` from
`/api/user` in the same script, seconds apart:

```
GET /api/user            200   {"id":2,...,"name":"Maurice Joway",...}
GET /api/drive/listing   401   {"message":"Unauthenticated."}
GET /api/workspaces      401   {"message":"Unauthenticated."}
```

**So there is no file, folder, upload, share or mail API for Solvionyx OS to
integrate with today.** Not a broken one — an absent one. Any OS-side client
written against these paths would 401 on every call.

## The fix

Add a token-authenticated **`/api/v1/`** namespace to `routes/api.php`,
inside the `auth:sanctum` group that already exists, reusing the controllers
unchanged.

**Why a new prefix rather than opening up the existing URIs.** Registering
the same method+URI in `api.php` would not create an alternative: Laravel
matches the first registered route and `api.php` loads before `web.php`, so
the website's own cookie-authenticated requests would start hitting a
sanctum-guarded route and get 401. That breaks the Cloud website to fix the
OS. `/api/v1/` collides with nothing.

**Why the controllers need no changes.** They read `$request->user()`, which
Sanctum populates exactly as the session guard does, and they touch no
session state. Verified by grep across `DriveController`, `FileController`
and `FolderController`: zero matches for `session(`, `Session::` or
`cookie(`. `resolveWorkspace()` reads only `$request->query('workspace_id')`
and the user's own workspaces, and re-checks ownership/membership itself.

This is **purely additive**. No existing route, controller, model or
migration is touched, so the website cannot regress.

## Apply

```bash
bash docs/server-fixes/cloud-drive-api/apply.sh
```

It backs up `routes/api.php`, appends `routes-api-append.php` inside the
`auth:sanctum` group, runs `php -l`, clears the route cache, and verifies
with `route:list` that the new routes exist **and** that the SPA's originals
still carry `web`. It refuses to run twice.

## Verify from a signed-in Solvionyx machine

```bash
TOKEN=$(python3 -c "import sys;sys.path.insert(0,'/usr/lib/solvionyx');\
from solviony_id.session import Session;print(Session().cloud_token())")
curl -s -H "Authorization: Bearer $TOKEN" -H "Accept: application/json" \
     https://cloud.solviony.com/api/v1/drive/listing | head -c 400
```

Expect `200` and `{"folders":[...],"files":{...},"breadcrumbs":[...],"workspace":{...}}`.
`files` is a Laravel paginator (`paginate(60)`), not a bare array — the OS
client must read `files.data` and follow `files.next_page_url`.

## Then, and only then, the OS side

`solviony_cloud/` — a stdlib-only client in the shape of
`solviony_id/device_flow.py` — and a "Solviony Cloud" location in
`solvionyx-files`. Deliberately not written yet: this repo has been burned
before by clients built against **inferred** response shapes
(`solviony-store/labs_client.py` still carries that warning in its
docstring). The shapes above come from reading `DriveController@listing`
directly, but they should be confirmed against a real `200` before a client
depends on them.
