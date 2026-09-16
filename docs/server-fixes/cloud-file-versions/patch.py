#!/usr/bin/env python3
"""Add optional replaces_file_id to POST /api/v1/uploads/finalize.

WHY. ChunkedUploadService::finalize() ends in File::create(), unconditionally
and with no same-name check. So "save the edited copy back" would upload a
SECOND file with the same name in the same folder, forever, once per save.
Silently duplicating someone's files is worse than not offering write-back.

The schema already anticipates versions: files.version and
files.previous_version_id exist, and File::previousVersion() is defined. They
were simply never written by the upload path.

WHERE. The CONTROLLER, not the service. The service is used by the website's
own uploader; leaving its signature and behaviour untouched means the website
cannot regress. The controller wraps the existing call in a transaction
(Laravel nests these as savepoints) and does the version bookkeeping after it.

Idempotent: refuses to apply twice.
"""

import re
import sys

MARKER = "replaces_file_id"


def patch(src: str) -> str:
    if MARKER in src:
        raise SystemExit("ALREADY_APPLIED")

    # 1. Imports the new code needs.
    old_use = "use App\\Services\\ChunkedUploadService;"
    if old_use not in src:
        raise SystemExit("unexpected UploadController: ChunkedUploadService import not found")
    src = src.replace(old_use,
                      "use App\\Models\\File;\n"
                      "use App\\Models\\Folder;\n"
                      "use App\\Services\\ChunkedUploadService;\n"
                      "use Illuminate\\Support\\Facades\\DB;", 1)

    # 2. Accept the new optional field.
    old_validate = """        $data = $request->validate([
            'upload_id' => 'required|string|size:32',
            'workspace_id' => 'nullable|integer|exists:workspaces,id',
        ]);"""
    if old_validate not in src:
        raise SystemExit("unexpected UploadController: finalize validate block not found")
    src = src.replace(old_validate, """        $data = $request->validate([
            'upload_id' => 'required|string|size:32',
            'workspace_id' => 'nullable|integer|exists:workspaces,id',
            // Solvionyx OS write-back: the file this upload REPLACES. Without
            // it, saving an edited copy creates a duplicate every time.
            'replaces_file_id' => 'nullable|integer|exists:files,id',
        ]);""", 1)

    # 3. Version bookkeeping around the existing call.
    old_call = """            $file = $this->uploads->finalize($request->user(), $data['upload_id'], $data['workspace_id'] ?? null);
            return response()->json($file, 201);"""
    if old_call not in src:
        raise SystemExit("unexpected UploadController: finalize service call not found")
    src = src.replace(old_call, """            $user = $request->user();
            $replaces = $data['replaces_file_id'] ?? null;

            // One transaction over both steps. Laravel nests the service's own
            // transaction as a savepoint, so a failure here cannot leave the
            // new file created and the old one still live -- which would be
            // the duplicate this whole change exists to prevent.
            $file = DB::transaction(function () use ($user, $data, $replaces) {
                $file = $this->uploads->finalize($user, $data['upload_id'], $data['workspace_id'] ?? null);

                if ($replaces) {
                    $old = File::where('id', $replaces)
                        ->where('owner_id', $user->id)
                        ->first();

                    // Same workspace only. Ownership is checked above; without
                    // the workspace check a caller could retire a file out of
                    // a workspace this upload never touched.
                    if ($old && (int) $old->workspace_id === (int) $file->workspace_id) {
                        $file->update([
                            'previous_version_id' => $old->id,
                            'version' => ((int) ($old->version ?? 1)) + 1,
                        ]);

                        // finalize() already counted the new file into the
                        // folder rollup and the user's quota. A replacement
                        // must take the old one back out, or every save
                        // inflates both.
                        if ($old->folder_id) {
                            Folder::where('id', $old->folder_id)->decrement('item_count');
                            Folder::where('id', $old->folder_id)->decrement('size_bytes', (int) $old->size_bytes);
                        }
                        $user->addStorage(-((int) $old->size_bytes));

                        // Soft delete: the superseded version lands in the
                        // Drive's trash, recoverable from the website, rather
                        // than being destroyed.
                        $old->delete();
                    }
                }

                return $file;
            });

            return response()->json($file, 201);""", 1)

    return src


if __name__ == "__main__":
    path = sys.argv[1]
    original = open(path, encoding="utf-8").read()
    open(path, "w", encoding="utf-8").write(patch(original))
    print("patched")
