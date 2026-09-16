#!/bin/bash
# Apply the Solviony ID device-grant fix to solviony.com.
#
#     bash docs/server-fixes/solviony-id-device-grant/apply.sh
#
# Run it from anywhere; it locates its own files. Needs an SSH config entry
# named `solviony` (override with SOLVIONY_SSH_HOST=...).
#
# WHAT IT FIXES
# -------------
# https://solviony.com/oauth/device returns HTTP 500 for everyone, so the QR
# code Solvionyx OS shows leads to an error page and a sign-in can never be
# approved. The MACHINE half of the device grant is fine -- POST
# /oauth/device/code returns a correct 200 -- which is exactly why the OS
# displays a code and then waits forever.
#
# Cause, from storage/logs/laravel.log:
#     Target [Laravel\Passport\Contracts\DeviceUserCodeViewResponse]
#     is not instantiable.
# Passport 13 binds those view responses only when the application calls
# Passport::deviceUserCodeView() / ::deviceAuthorizationView().
# AppServiceProvider::boot() calls Passport::authorizationView() and nothing
# else, so the container cannot resolve the dependency and Passport's own
# controller 500s before any application code runs.
#
# SAFETY
# ------
#   * Idempotent -- re-running detects the change and stops.
#   * Backs up AppServiceProvider.php with a timestamp before touching it.
#   * The patcher writes to a temp file, runs `php -l` on it, and only then
#     renames over the original. A patch that would not parse leaves the
#     original untouched.
#   * Additive only: no route, client, migration, Passport config or existing
#     view is modified.
#   * Prints a rollback command at the end.
set -euo pipefail

HOST="${SOLVIONY_SSH_HOST:-solviony}"
ROOT="${SOLVIONY_APP_ROOT:-/var/www/vhosts/solviony.com/httpdocs}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# solviony.com is intermittently slow -- an error page has been measured at
# 10.6s and a /oauth/device/code insert at 28.8s. A 30s curl cap reports that
# as HTTP 000 and reads exactly like an outage, so the checks below allow 60.
STAMP="$(date +%Y%m%d-%H%M%S)"
PROVIDER="$ROOT/app/Providers/AppServiceProvider.php"

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
fail() { printf '\n\033[31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

for f in user-code.blade.php authorize.blade.php patch-provider.php; do
  [ -f "$HERE/$f" ] || fail "missing $HERE/$f"
done

say "0. Reachability and current state"
ssh -o BatchMode=yes "$HOST" "test -f '$PROVIDER'" \
  || fail "cannot reach $HOST, or $ROOT is not the application root"

BEFORE="$(curl -s -o /dev/null -w '%{http_code}' -L --max-time 60 \
          'https://solviony.com/oauth/device' || echo '000')"
echo "    /oauth/device currently returns HTTP $BEFORE"
if [ "$BEFORE" = "200" ]; then
  echo "    Already healthy — nothing to do."
  exit 0
fi

# WHOSE FILES ARE THESE?
#
# This script connects as root, so everything it creates lands as root:root
# while the rest of the application is owned by the vhost's system user
# (on Plesk, something like solviony.com_xxxxxxxx:psacln). PHP-FPM runs as that
# user and 644/755 is world-readable, so the site keeps working -- which is
# exactly why the mismatch is easy to ship and hard to notice.
#
# It bites later: a deploy, a `git pull`, a composer run or Plesk's own file
# manager, all running as the vhost user, cannot overwrite a root-owned
# AppServiceProvider.php. So take the owner from a file the application already
# has and put everything back to it at the end.
OWNER="$(ssh -o BatchMode=yes "$HOST" \
  "stat -c '%U:%G' '$ROOT/resources/views/oauth/authorize.blade.php'" 2>/dev/null || true)"
if [ -n "$OWNER" ]; then
  echo "    application files are owned by $OWNER — new files will match"
else
  echo "    WARNING: could not determine the application's file owner;"
  echo "             check ownership by hand afterwards"
fi

say "1. Back up AppServiceProvider.php"
ssh -o BatchMode=yes "$HOST" \
  "cp -a '$PROVIDER' '$PROVIDER.bak-$STAMP' && ls -la '$PROVIDER.bak-$STAMP'"

say "2. Upload the two Blade templates"
ssh -o BatchMode=yes "$HOST" "mkdir -p '$ROOT/resources/views/oauth/device'"
scp -q "$HERE/user-code.blade.php" "$HERE/authorize.blade.php" \
       "$HOST:$ROOT/resources/views/oauth/device/"
ssh -o BatchMode=yes "$HOST" "ls -la '$ROOT/resources/views/oauth/device/'"

say "3. Register the two view responses in AppServiceProvider::boot()"
# The patcher is uploaded and run as a FILE. Inlining it as `php -r '...'`
# inside an ssh command would put it through three quoting layers (bash, ssh,
# php) where one mis-escaped backslash silently builds a different anchor
# string, which then "is not found" and reads like the file already changed.
scp -q "$HERE/patch-provider.php" "$HOST:/tmp/solvionyx-patch-provider.php"
ssh -o BatchMode=yes "$HOST" \
  "php /tmp/solvionyx-patch-provider.php '$PROVIDER'; rc=\$?; rm -f /tmp/solvionyx-patch-provider.php; exit \$rc" \
  || fail "the patcher refused to change the file — nothing was written.
  Restore is not needed. See $HERE/README.md for the two lines to add by hand."

say "4. Restore ownership to match the rest of the application"
if [ -n "$OWNER" ]; then
  ssh -o BatchMode=yes "$HOST" \
    "chown '$OWNER' '$PROVIDER' && chown -R '$OWNER' '$ROOT/resources/views/oauth/device'"
  ssh -o BatchMode=yes "$HOST" \
    "stat -c '    %U:%G %a  %n' '$PROVIDER' '$ROOT/resources/views/oauth/device' \
       '$ROOT/resources/views/oauth/device/'*.blade.php"
else
  echo "    skipped — owner unknown"
fi

say "5. Clear the caches Laravel would otherwise keep serving from"
ssh -o BatchMode=yes "$HOST" "cd '$ROOT' && \
  php artisan config:clear && php artisan view:clear && php artisan route:clear"

say "6. Verify"
AFTER="$(curl -s -o /dev/null -w '%{http_code}' -L --max-time 60 \
         'https://solviony.com/oauth/device' || echo '000')"
echo "    /oauth/device now returns HTTP $AFTER  (was $BEFORE)"

# And end to end: ask for a real device code the way Solvionyx OS does, then
# fetch the URL its QR encodes.
CODE_JSON="$(curl -s --max-time 60 -X POST https://solviony.com/oauth/device/code \
  -H 'Accept: application/json' -H 'Content-Type: application/json' \
  -H 'User-Agent: Solvionyx-OS/1.0' \
  -d '{"client_id":"a2c02e4d-277f-4e8d-af57-9f2e53a56ae2","scope":""}' || true)"
USER_CODE="$(printf '%s' "$CODE_JSON" | sed -n 's/.*"user_code":"\([^"]*\)".*/\1/p')"
if [ -n "$USER_CODE" ]; then
  WITH="$(curl -s -o /dev/null -w '%{http_code}' -L --max-time 60 \
          "https://solviony.com/oauth/device?user_code=$USER_CODE" || echo '000')"
  echo "    the URL the QR encodes returns HTTP $WITH"
  echo "    (200 is right: an unauthenticated visitor lands on the sign-in page first)"
else
  echo "    could not obtain a device code to test with — check the API separately"
fi

if [ "$AFTER" = "200" ]; then
  printf '\n\033[32mDone. Scanning the QR code from Solvionyx OS should now work.\033[0m\n'
else
  printf '\n\033[31mStill not 200 — check the log:\033[0m\n'
  echo "  ssh $HOST \"tail -n 40 '$ROOT/storage/logs/laravel.log'\""
fi

printf '\nRollback if needed:\n'
printf '  ssh %s "cp -a %s.bak-%s %s && cd %s && php artisan config:clear && php artisan view:clear"\n' \
  "$HOST" "$PROVIDER" "$STAMP" "$PROVIDER" "$ROOT"
