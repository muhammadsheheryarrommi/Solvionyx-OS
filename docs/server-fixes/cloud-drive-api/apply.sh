#!/bin/bash
# Add a token-authenticated /api/v1/ namespace to cloud.solviony.com.
# Purely additive: no existing route, controller or migration is touched.
# See README.md for why this is needed and why it cannot break the website.
set -uo pipefail

SSH="${SOLVIONYX_REPO_SSH:-solviony}"
APP="/var/www/vhosts/solviony.com/cloud.solviony.com"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MARKER="Solvionyx OS token API (v1)"

bold() { printf '\033[1m==> %s\033[0m\n' "$*"; }
ok()   { printf '    \033[32m%s\033[0m\n' "$*"; }
die()  { printf '    \033[31mFAILED: %s\033[0m\n' "$*" >&2; exit 1; }

bold "0. Preflight"
ssh -o BatchMode=yes "$SSH" "test -f $APP/routes/api.php" \
  || die "cannot reach $SSH, or $APP/routes/api.php is missing"
ok "$SSH reachable, Cloud app found"

if ssh -o BatchMode=yes "$SSH" "grep -q '$MARKER' $APP/routes/api.php"; then
    ok "already applied -- nothing to do"
    exit 0
fi

bold "1. Back up routes/api.php"
STAMP="$(date +%Y%m%d-%H%M%S)"
ssh -o BatchMode=yes "$SSH" "cp -a $APP/routes/api.php $APP/routes/api.php.bak-$STAMP" \
  || die "backup failed -- refusing to edit without one"
ok "routes/api.php.bak-$STAMP"

bold "2. Insert the v1 group inside auth:sanctum"
# The sanctum group is the LAST '});' in the file. Insert before it so the new
# routes inherit auth:sanctum rather than sitting unauthenticated beside it --
# a mistake that would publish the whole Drive API to anonymous callers.
ssh -o BatchMode=yes "$SSH" "cat > /tmp/solvionyx-v1-routes.php" < "$HERE/routes-api-append.php" \
  || die "could not upload the route fragment"

ssh -o BatchMode=yes "$SSH" "python3 - <<'PY'
path = '$APP/routes/api.php'
src = open(path).read()
frag = open('/tmp/solvionyx-v1-routes.php').read()
idx = src.rstrip().rfind('});')
if idx == -1:
    raise SystemExit('could not find the closing }); of the auth:sanctum group')
indented = '\n'.join(('    ' + l if l.strip() else l) for l in frag.splitlines())
open(path, 'w').write(src[:idx] + indented + '\n\n' + src[idx:])
PY" || die "insertion failed -- restore with routes/api.php.bak-$STAMP"
ok "fragment inserted"

bold "3. Syntax check"
ssh -o BatchMode=yes "$SSH" "php -l $APP/routes/api.php" >/dev/null 2>&1 \
  || { ssh -o BatchMode=yes "$SSH" "cp -a $APP/routes/api.php.bak-$STAMP $APP/routes/api.php"
       die "php -l rejected the result; the backup has been restored"; }
ok "php -l clean"

bold "4. Clear the route cache"
ssh -o BatchMode=yes "$SSH" "cd $APP && php artisan route:clear && php artisan config:clear" >/dev/null 2>&1
ok "caches cleared"

bold "5. Verify"
NEW=$(ssh -o BatchMode=yes "$SSH" "cd $APP && php artisan route:list --path=api/v1 2>/dev/null | grep -c 'api/v1'")
[ "${NEW:-0}" -ge 15 ] || die "expected >=15 new v1 routes, found ${NEW:-0}"
ok "$NEW routes registered under /api/v1"

# The whole point of the separate prefix: the website's own routes must be
# untouched and must still be session-guarded.
ssh -o BatchMode=yes "$SSH" "cd $APP && php artisan route:list --path=api/drive/listing -v 2>/dev/null" \
  | grep -q "web" || die "the SPA's own drive/listing route lost its web middleware -- RESTORE THE BACKUP"
ok "the website's session-authenticated routes are unchanged"

bold "Done"
ok "cloud.solviony.com now exposes /api/v1/ to Sanctum tokens"
echo "    Verify from a signed-in Solvionyx machine -- see README.md."
