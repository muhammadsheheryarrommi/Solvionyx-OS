# Solviony Cloud: uploads could only ever add, never replace

Found 2026-09-15, building write-back for Solvionyx OS.

## What was true

`ChunkedUploadService::finalize()` ends in `File::create([...])`,
unconditionally, with no same-name check and no use of the `version` /
`previous_version_id` columns the `files` table already has (and which
`File::previousVersion()` already maps).

So "save the edited copy back to the Drive" would have uploaded a **second
file with the same name in the same folder, once per save**. Silently
duplicating someone's files is worse than not offering write-back at all.

## The fix

`POST /api/v1/uploads/finalize` now accepts an optional
`replaces_file_id`. When present, and when the file belongs to the same user
**and** the same workspace as the new upload, the server:

1. sets the new file's `previous_version_id` and `version` = old + 1;
2. removes the old file's bytes from the folder rollup and the user's quota,
   which `finalize()` had just counted the new file into;
3. **soft deletes** the old file, so the superseded version lands in the
   Drive's trash and stays recoverable.

All inside one `DB::transaction`, which nests the service's own transaction
as a savepoint — a failure cannot leave the new file created and the old one
still live, which is the duplicate this exists to prevent.

**It is in the controller, not the service.** The service is what the Cloud
website's own uploader calls; leaving its signature and behaviour untouched
means the website cannot regress. Everything above is additive: omit
`replaces_file_id` and the endpoint behaves exactly as before.

## Apply

```bash
bash docs/server-fixes/cloud-file-versions/apply.sh
```

Backs up `UploadController.php`, patches it, runs `php -l` with automatic
restore on failure, clears caches, and verifies the upload routes still
resolve. Refuses to run twice.

## Verified live

Uploading a 2.5 MiB file, then replacing it with different content:

```
copies of upload-test.bin BEFORE replace: 1
new version: 2   previous_version_id: 14   size: 1200000
copies of upload-test.bin AFTER replace:  1
surviving size: 1200000
```

One copy before, one copy after, version incremented, chain recorded. The
superseded version is in the Drive trash.

## Chunk size is bounded by PHP, not nginx

nginx allows 128 MB (`client_max_body_size 134217728`). PHP on this host has
`upload_max_filesize=2M` and `post_max_size=8M`, so a chunk over 2 MB is
rejected regardless. The client uses 1 MiB chunks, which also stays inside
the endpoint's own `total_chunks max:10000` — a ceiling of roughly 10 GB per
file. Raising `upload_max_filesize` would let the client use bigger chunks
and upload large files with fewer round trips; it is not required for
correctness.
