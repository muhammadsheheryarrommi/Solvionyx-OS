#!/bin/bash
# Add optional replaces_file_id to /api/v1/uploads/finalize so Solvionyx OS
# can save an edited file back without duplicating it. See patch.py for why
# this lives in the controller and not in ChunkedUploadService.
set -uo pipefail

SSH="${SOLVIONYX_REPO_SSH:-solviony}"
APP="/var/www/vhosts/solviony.com/cloud.solviony.com"
TARGET="$APP/app/Http/Controllers/UploadController.php"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

bold() { printf '\033[1m==> %s\033[0m\n' "$*"; }
ok()   { printf '    \033[32m%s\033[0m\n' "$*"; }
die()  { printf '    \033[31mFAILED: %s\033[0m\n' "$*" >&2; exit 1; }

bold "0. Preflight"
ssh -o BatchMode=yes "$SSH" "test -f $TARGET" || die "$TARGET not found"
ok "UploadController found"

if ssh -o BatchMode=yes "$SSH" "grep -q 'replaces_file_id' $TARGET"; then
    ok "already applied -- nothing to do"; exit 0
fi

bold "1. Back up"
STAMP="$(date +%Y%m%d-%H%M%S)"
ssh -o BatchMode=yes "$SSH" "cp -a $TARGET $TARGET.bak-$STAMP" || die "backup failed"
ok "UploadController.php.bak-$STAMP"

bold "2. Patch"
ssh -o BatchMode=yes "$SSH" "cat > /tmp/solvionyx-versions-patch.py" < "$HERE/patch.py" \
  || die "could not upload the patch"
OUT=$(ssh -o BatchMode=yes "$SSH" "python3 /tmp/solvionyx-versions-patch.py $TARGET" 2>&1)
case "$OUT" in
  *ALREADY_APPLIED*) ok "already applied"; exit 0 ;;
  *patched*)         ok "controller patched" ;;
  *) ssh -o BatchMode=yes "$SSH" "cp -a $TARGET.bak-$STAMP $TARGET"
     die "patch refused: $OUT (backup restored)" ;;
esac

bold "3. Syntax check"
ssh -o BatchMode=yes "$SSH" "php -l $TARGET" >/dev/null 2>&1 \
  || { ssh -o BatchMode=yes "$SSH" "cp -a $TARGET.bak-$STAMP $TARGET"
       die "php -l rejected the result; backup restored"; }
ok "php -l clean"

bold "4. Clear caches"
ssh -o BatchMode=yes "$SSH" "cd $APP && php artisan route:clear && php artisan config:clear && php artisan optimize:clear" >/dev/null 2>&1
ok "caches cleared"

bold "5. Verify the routes still resolve"
ssh -o BatchMode=yes "$SSH" "cd $APP && php artisan route:list --path=api/v1/uploads 2>/dev/null | grep -c uploads" \
  | grep -qE '^[1-9]' || die "the upload routes disappeared -- RESTORE $TARGET.bak-$STAMP"
ok "upload routes intact"

bold "Done"
ok "finalize now accepts replaces_file_id"
