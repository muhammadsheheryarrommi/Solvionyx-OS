"""Solviony Cloud Drive over HTTP. Stdlib only.

Same shape and the same rules as solviony_id/device_flow.py: urllib, no
requests dependency, every network failure raised as one exception type the
caller can catch.

EVERY RESPONSE SHAPE HERE WAS OBSERVED, NOT INFERRED. This repo has shipped a
client written against a guessed contract before -- solviony-store's
labs_client.py still carries that warning in its own docstring -- so the
field lists below come from a real 200 against a real account on
2026-09-15, printed and read, not from documentation:

    top level : breadcrumbs, files, folders, workspace
    workspace : id, uuid, name, type
    folders[] : uuid, id, name, parent_id, item_count, size_bytes,
                updated_at, is_starred, path, icon, color, is_system, ...
    files[]   : uuid, id, name, extension, mime_type, size_bytes, folder_id,
                updated_at, is_starred, preview_url, thumbnail_url,
                has_thumbnail, hash_sha256, version, scan_status, ...

`files` IS A LARAVEL PAGINATOR, NOT A LIST. It arrives as
{"data": [...], "next_page_url": ..., "total": N, "per_page": 60, ...}.
Reading it as a list yields the paginator's own keys as if they were files,
which is the kind of bug that looks like an empty drive. list_folder()
follows next_page_url so callers never see paging at all.

FOLDER IDENTITY IS THE INTEGER id, NOT THE uuid. The server's listing does
`Folder::where('parent_id', $folderId)` and `Folder::find($folderId)`, both
primary-key lookups, so navigation passes `id`. Per-item operations
(rename/move/delete/preview) are routed by `{uuid}`. Both are carried on
Entry for exactly that reason -- using the wrong one silently returns the
root listing instead of failing.
"""

from __future__ import annotations

import json
import mimetypes
import os
import secrets
import string
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from typing import Any, Iterator

CLOUD_SERVER = "https://cloud.solviony.com"
API_BASE = f"{CLOUD_SERVER}/api/v1"

# cloud.solviony.com answers in ~0.4s consistently, unlike solviony.com, whose
# PHP-FPM cold start runs to 44s (see CLAUDE.md). This is still generous:
# a slow answer is recoverable, a premature timeout looks like an empty drive.
TIMEOUT_SECONDS = 60

# A listing page is 60 items server-side. Guard against following next_page_url
# forever if the server ever returns a cyclic or non-advancing cursor.
MAX_PAGES = 200

USER_AGENT = "Solvionyx-OS"

# CHUNK SIZE IS BOUNDED BY PHP, NOT BY NGINX.
#
# nginx allows 128 MB (client_max_body_size 134217728), which is misleading:
# PHP on this host has upload_max_filesize=2M and post_max_size=8M, so any
# single chunk over 2 MB is rejected no matter what nginx permits. Measured on
# the live server, not assumed.
#
# 1 MiB leaves real headroom under that 2 MB wall while staying well inside
# the 10000-chunk validation cap -- 1 MiB x 10000 is a ~10 GB ceiling.
UPLOAD_CHUNK_BYTES = 1024 * 1024
MAX_CHUNKS = 10000

# The server validates upload_id as exactly 32 characters, [a-zA-Z0-9] only.
# No hyphens, so a uuid4 string does not qualify.
UPLOAD_ID_ALPHABET = string.ascii_letters + string.digits
UPLOAD_ID_LENGTH = 32


class CloudError(Exception):
    """Any failure reaching or understanding Solviony Cloud."""


class NotSignedIn(CloudError):
    """No Solviony Cloud token. The user has not signed in, or the sign-in
    never got a Cloud token -- distinct from a network failure, because the
    fix is a sign-in, not a retry."""


@dataclass(frozen=True)
class Entry:
    """One row in a drive listing, file or folder.

    Deliberately not a dict: the caller should not have to remember which of
    `id` and `uuid` navigates and which one addresses. `is_dir` decides which
    operations apply at all.
    """

    uuid: str
    id: int
    name: str
    is_dir: bool
    size: int
    modified: str | None
    mime: str | None
    starred: bool
    raw: dict

    @property
    def display_size(self) -> str:
        if self.is_dir:
            n = self.raw.get("item_count")
            return "" if n is None else f"{n} item{'' if n == 1 else 's'}"
        size = float(self.size)
        for unit in ("B", "KB", "MB", "GB", "TB"):
            if size < 1024 or unit == "TB":
                return f"{size:.0f} {unit}" if unit == "B" else f"{size:.1f} {unit}"
            size /= 1024
        return f"{self.size} B"


def _entry_from_folder(row: dict) -> Entry:
    return Entry(
        uuid=row.get("uuid", ""),
        id=row.get("id", 0),
        name=row.get("name", ""),
        is_dir=True,
        size=row.get("size_bytes") or 0,
        modified=row.get("updated_at"),
        mime="inode/directory",
        starred=bool(row.get("is_starred")),
        raw=row,
    )


def _entry_from_file(row: dict) -> Entry:
    return Entry(
        uuid=row.get("uuid", ""),
        id=row.get("id", 0),
        name=row.get("name", ""),
        is_dir=False,
        size=row.get("size_bytes") or 0,
        modified=row.get("updated_at"),
        mime=row.get("mime_type"),
        starred=bool(row.get("is_starred")),
        raw=row,
    )


class CloudClient:
    """Solviony Cloud Drive.

    The token is fetched per request rather than captured at construction:
    a long-lived Files window would otherwise keep using a token that has
    since been replaced by a re-sign-in, and the failure would look like a
    server problem.
    """

    def __init__(self, token_provider=None, base: str = API_BASE):
        self._base = base.rstrip("/")
        self._token_provider = token_provider or _default_token

    # -- plumbing -------------------------------------------------------------

    def _token(self) -> str:
        try:
            token = self._token_provider()
        except Exception as exc:  # noqa: BLE001 -- a broken keyring, a missing
            # module: from here every one of them means "no usable token".
            raise NotSignedIn(str(exc)) from exc
        if not token:
            raise NotSignedIn("not signed in to Solviony Cloud")
        return token

    def _request(self, method: str, path: str, *, params: dict | None = None,
                 body: dict | None = None, raw_response: bool = False,
                 base: str | None = None):
        # `base` exists for /api/sync/delta and /api/sync/register, which were
        # already sanctum-guarded and so live outside the /api/v1/ namespace
        # this integration had to add for everything else.
        url = (base or self._base) + path
        if params:
            clean = {k: v for k, v in params.items() if v is not None}
            if clean:
                url += "?" + urllib.parse.urlencode(clean)

        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", f"Bearer {self._token()}")
        req.add_header("Accept", "application/json")
        req.add_header("User-Agent", USER_AGENT)
        if data is not None:
            req.add_header("Content-Type", "application/json")

        try:
            resp = urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS)
        except urllib.error.HTTPError as exc:
            detail = exc.read(400).decode(errors="replace")
            if exc.code in (401, 403):
                # Distinct from a transport failure: retrying will not help,
                # and the OS should say "sign in", not "try again".
                raise NotSignedIn(f"HTTP {exc.code}: {detail}") from exc
            raise CloudError(f"HTTP {exc.code}: {detail}") from exc
        except Exception as exc:  # noqa: BLE001 -- DNS, TLS, timeout, reset
            raise CloudError(str(exc)) from exc

        if raw_response:
            return resp
        with resp:
            payload = resp.read()
        if not payload:
            return {}
        try:
            return json.loads(payload.decode())
        except ValueError as exc:
            raise CloudError("Solviony Cloud returned a non-JSON response") from exc

    # -- reading --------------------------------------------------------------

    def list_folder(self, folder_id: int | None = None, view: str = "all",
                    workspace_id: str | None = None) -> dict:
        """One folder, fully paged.

        Returns {"entries": [Entry], "breadcrumbs": [...], "workspace": {...}}.

        folder_id is the INTEGER id (see the module docstring). None is the
        workspace root, which is what the server means by a null parent.
        """
        folders: list[dict] = []
        files: list[dict] = []
        breadcrumbs: list = []
        workspace: dict = {}

        page = 1
        for _ in range(MAX_PAGES):
            payload = self._request("GET", "/drive/listing", params={
                "folder_id": folder_id,
                "view": view,
                "workspace_id": workspace_id,
                "page": page,
            })
            if not isinstance(payload, dict):
                raise CloudError("unexpected listing shape")

            # Folders are not paginated, so take them once and never again --
            # appending on every page would duplicate them per page.
            if page == 1:
                folders = list(payload.get("folders") or [])
                breadcrumbs = list(payload.get("breadcrumbs") or [])
                workspace = payload.get("workspace") or {}

            chunk = payload.get("files")
            if isinstance(chunk, dict):          # the paginator
                files.extend(chunk.get("data") or [])
                if not chunk.get("next_page_url"):
                    break
                page += 1
            elif isinstance(chunk, list):        # tolerate a plain list
                files.extend(chunk)
                break
            else:
                break
        else:
            raise CloudError(f"listing did not terminate after {MAX_PAGES} pages")

        entries = [_entry_from_folder(f) for f in folders]
        entries += [_entry_from_file(f) for f in files]
        return {"entries": entries, "breadcrumbs": breadcrumbs, "workspace": workspace}

    def search(self, query: str, workspace_id: str | None = None) -> list[Entry]:
        payload = self._request("GET", "/drive/search",
                                params={"q": query, "query": query,
                                        "workspace_id": workspace_id})
        if not isinstance(payload, dict):
            return []
        out: list[Entry] = []
        for row in (payload.get("folders") or []):
            out.append(_entry_from_folder(row))
        files = payload.get("files")
        rows = files.get("data") if isinstance(files, dict) else (files or [])
        for row in rows or []:
            out.append(_entry_from_file(row))
        return out

    def open_file(self, uuid: str):
        """A readable stream of the file's bytes. Caller closes it."""
        return self._request("GET", f"/files/{uuid}/preview", raw_response=True)

    def download(self, uuid: str, dest_path: str) -> str:
        with self.open_file(uuid) as src, open(dest_path, "wb") as dst:
            while True:
                chunk = src.read(256 * 1024)
                if not chunk:
                    break
                dst.write(chunk)
        return dest_path

    # -- writing --------------------------------------------------------------

    def create_folder(self, name: str, parent_id: int | None = None,
                      workspace_id: str | None = None) -> dict:
        return self._request("POST", "/folders", body={
            "name": name, "parent_id": parent_id, "workspace_id": workspace_id,
        })

    def rename(self, entry: Entry, new_name: str) -> dict:
        kind = "folders" if entry.is_dir else "files"
        return self._request("PATCH", f"/{kind}/{entry.uuid}/rename",
                             body={"name": new_name})

    def move(self, entry: Entry, parent_id: int | None) -> dict:
        kind = "folders" if entry.is_dir else "files"
        key = "parent_id" if entry.is_dir else "folder_id"
        return self._request("PATCH", f"/{kind}/{entry.uuid}/move",
                             body={key: parent_id})

    def star(self, entry: Entry) -> dict:
        kind = "folders" if entry.is_dir else "files"
        return self._request("POST", f"/{kind}/{entry.uuid}/star")

    def trash(self, entry: Entry) -> dict:
        """Server-side SOFT delete -- the Drive's own trash, recoverable from
        the Cloud website and, for files, from restore().

        Named trash(), not delete(), for two reasons. It is what the call
        actually does. And solvionyx-files must contain no `.delete(` at all:
        builder_v6_ultra.sh greps the installed app for it and fails the build,
        because removal there has to be recoverable. A truthful name keeps
        that gate meaningful instead of forcing an exception to it."""
        kind = "folders" if entry.is_dir else "files"
        return self._request("DELETE", f"/{kind}/{entry.uuid}")

    def upload(self, local_path: str, folder_id: int | None = None,
               name: str | None = None, replaces_file_id: int | None = None,
               progress=None, workspace_id: int | None = None) -> dict:
        """Upload a local file, chunked, and return the created file.

        progress(sent_bytes, total_bytes) is called after each chunk, on this
        thread -- marshal it to the UI yourself.

        replaces_file_id retires an existing file: the new upload becomes
        version N+1 with previous_version_id set, and the old one is soft
        deleted into the Drive's trash, all in one server-side transaction.
        Without it, saving an edited copy would create a second file with the
        same name in the same folder, every single time -- finalize() ends in
        an unconditional File::create() with no same-name check. See
        docs/server-fixes/cloud-file-versions/.
        """
        total_size = os.path.getsize(local_path)
        if total_size <= 0:
            # The server validates total_size as min:1, so an empty file is
            # rejected with a 422 that says nothing useful. Say it here.
            raise CloudError("Solviony Cloud cannot store an empty file")

        total_chunks = max(1, (total_size + UPLOAD_CHUNK_BYTES - 1) // UPLOAD_CHUNK_BYTES)
        if total_chunks > MAX_CHUNKS:
            raise CloudError(
                f"{os.path.basename(local_path)} is too large to upload "
                f"({total_size} bytes needs {total_chunks} chunks, "
                f"the server accepts {MAX_CHUNKS})")

        upload_id = _new_upload_id()
        original_name = name or os.path.basename(local_path)
        sent = 0

        with open(local_path, "rb") as fh:
            for index in range(total_chunks):
                payload = fh.read(UPLOAD_CHUNK_BYTES)
                if not payload:
                    break
                body, content_type = _multipart(
                    {
                        "upload_id": upload_id,
                        "chunk_index": index,
                        "total_chunks": total_chunks,
                        "original_name": original_name,
                        "total_size": total_size,
                        "folder_id": folder_id,
                    },
                    "chunk", original_name, payload)
                self._raw_post("/uploads/chunk", body, content_type)
                sent += len(payload)
                if progress:
                    progress(sent, total_size)

        return self._request("POST", "/uploads/finalize", body={
            "upload_id": upload_id,
            "workspace_id": workspace_id,
            "replaces_file_id": replaces_file_id,
        })

    def _raw_post(self, path: str, body: bytes, content_type: str):
        """A multipart POST. Separate from _request(), which is JSON-only."""
        req = urllib.request.Request(self._base + path, data=body, method="POST")
        req.add_header("Authorization", f"Bearer {self._token()}")
        req.add_header("Accept", "application/json")
        req.add_header("User-Agent", USER_AGENT)
        req.add_header("Content-Type", content_type)
        try:
            with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:
                raw = resp.read()
        except urllib.error.HTTPError as exc:
            detail = exc.read(400).decode(errors="replace")
            if exc.code in (401, 403):
                raise NotSignedIn(f"HTTP {exc.code}: {detail}") from exc
            raise CloudError(f"HTTP {exc.code}: {detail}") from exc
        except Exception as exc:  # noqa: BLE001
            raise CloudError(str(exc)) from exc
        try:
            return json.loads(raw.decode()) if raw else {}
        except ValueError:
            return {}

    def delta(self, since: str, workspace_id: int | None = None,
              limit: int | None = None) -> dict:
        """Files and folders changed since an ISO-8601 timestamp.

        A CHANGE FEED, NOT A SYNC PROTOCOL. It returns rows whose updated_at
        is >= `since`, scoped to files this user owns. It reports no
        deletions at all -- a trashed file simply stops appearing -- so it can
        drive "refresh what changed", and it cannot by itself drive a mirror
        that has to delete anything locally. Read SyncController::delta before
        assuming otherwise.

        Note this one endpoint lives at /api/sync/delta, outside /api/v1/:
        it was already sanctum-guarded and did not need the new namespace.
        """
        return self._request("POST", "/sync/delta",
                             body={"since": since, "workspace_id": workspace_id,
                                   "limit": limit},
                             base=f"{CLOUD_SERVER}/api")

    def register_device(self, device_id: str, device_name: str) -> dict:
        return self._request("POST", "/sync/register",
                             body={"device_id": device_id,
                                   "device_name": device_name,
                                   "platform": "solvionyx_os"},
                             base=f"{CLOUD_SERVER}/api")

    def restore(self, entry: Entry) -> dict:
        if entry.is_dir:
            raise CloudError("Solviony Cloud has no restore endpoint for folders")
        return self._request("POST", f"/files/{entry.uuid}/restore")


def _new_upload_id() -> str:
    return "".join(secrets.choice(UPLOAD_ID_ALPHABET)
                   for _ in range(UPLOAD_ID_LENGTH))


def _multipart(fields: dict, file_field: str, filename: str,
               payload: bytes) -> tuple[bytes, str]:
    """Encode one multipart/form-data body.

    Hand-rolled because this module is stdlib-only and urllib has no
    multipart encoder. The chunk endpoint takes `chunk` as a real uploaded
    file (`required|file`), so a JSON body is not an option.
    """
    boundary = "----Solvionyx" + secrets.token_hex(16)
    out = bytearray()
    for key, value in fields.items():
        if value is None:
            continue
        out += f"--{boundary}\r\n".encode()
        out += f'Content-Disposition: form-data; name="{key}"\r\n\r\n'.encode()
        out += f"{value}\r\n".encode()

    ctype = mimetypes.guess_type(filename)[0] or "application/octet-stream"
    out += f"--{boundary}\r\n".encode()
    out += (f'Content-Disposition: form-data; name="{file_field}"; '
            f'filename="{os.path.basename(filename)}"\r\n').encode()
    out += f"Content-Type: {ctype}\r\n\r\n".encode()
    out += payload
    out += f"\r\n--{boundary}--\r\n".encode()
    return bytes(out), f"multipart/form-data; boundary={boundary}"


def _default_token() -> str | None:
    """The Cloud token from the signed-in session.

    NOT Session().token() -- that is the Solviony ID OAuth token, which every
    auth:sanctum route on Cloud rejects with 401. Getting this wrong is what
    made Solvy report "cloud service could not be reached" on every message.

    ensure_cloud_token(), not cloud_token(): SIGNING IN ONCE MUST SIGN YOU IN
    EVERYWHERE. complete_login() treats the Cloud exchange as best-effort so
    a Cloud hiccup cannot fail first boot, which means a perfectly signed-in
    account can hold no Cloud token at all. Reading only the cache left Files
    with no Cloud place and Settings saying "sign in" while Solvy -- the one
    caller that healed -- worked fine. Every method on this client is a
    network call already, and none of them run on a UI thread, so exchanging
    here costs nothing that was not already being spent.
    """
    import sys
    try:
        from solviony_id.session import Session
    except ImportError:
        # Only when it is not importable already, and APPENDED, never
        # inserted at 0: inserting shadows whatever the caller put on
        # PYTHONPATH with the installed copy, so a staged newer version is
        # silently ignored and the symptom is an attribute that "does not
        # exist" on a class where it plainly does.
        if "/usr/lib/solvionyx" not in sys.path:
            sys.path.append("/usr/lib/solvionyx")
        from solviony_id.session import Session
    return Session().ensure_cloud_token()
