#!/bin/bash
# Finish Solviony Cloud AI setup.
#
#     bash docs/server-fixes/cloud-ai-chat/finish-setup.sh
#
# Does the two things that could not be done from an agent session: runs the
# missing Sanctum migration (a production database write), then checks whether
# a model key has been pasted in and verifies the endpoint end to end.
#
# Safe to run repeatedly. Every step checks its own state first, so a second
# run reports status rather than repeating work.
set -uo pipefail

HOST="${SOLVIONY_SSH_HOST:-solviony}"
ROOT="${SOLVIONY_CLOUD_ROOT:-/var/www/vhosts/solviony.com/cloud.solviony.com}"

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
good() { printf '\033[32m%s\033[0m\n' "$*"; }
warn() { printf '\033[33m%s\033[0m\n' "$*"; }
bad()  { printf '\033[31m%s\033[0m\n' "$*"; }

ssh -o BatchMode=yes "$HOST" "test -f '$ROOT/artisan'" \
  || { bad "cannot reach $HOST, or $ROOT is not the Cloud app"; exit 1; }

# ---------------------------------------------------------------------------
say "1. Sanctum's personal_access_tokens table"
# ---------------------------------------------------------------------------
# Without this table EVERY auth:sanctum route on Cloud fails with a 500 --
# Drive, Files, Folders, Mail, Sync, Notifications, /api/user -- and so does
# POST /api/auth/device-token, whose createToken() writes to it. That is the
# endpoint Solvionyx OS calls to exchange a Solviony ID token for a Cloud
# token, so until this exists no Solvionyx machine can talk to Cloud at all.
HAS="$(ssh -o BatchMode=yes "$HOST" "cd '$ROOT' && php artisan tinker --execute='echo Illuminate\\Support\\Facades\\Schema::hasTable(\"personal_access_tokens\") ? \"EXISTS\" : \"MISSING\";' 2>/dev/null | tail -1" 2>/dev/null)"

case "$HAS" in
  *EXISTS*)
    good "    already present — nothing to do" ;;
  *)
    echo "    missing; creating it"
    # --path is NOT optional. A bare `php artisan migrate` would run every
    # pending migration in the application, which is a far larger decision
    # than creating one missing table.
    ssh -o BatchMode=yes "$HOST" "cd '$ROOT' && \
      php artisan migrate --path=vendor/laravel/sanctum/database/migrations --force" \
      2>&1 | sed 's/^/    /'
    HAS="$(ssh -o BatchMode=yes "$HOST" "cd '$ROOT' && php artisan tinker --execute='echo Illuminate\\Support\\Facades\\Schema::hasTable(\"personal_access_tokens\") ? \"EXISTS\" : \"MISSING\";' 2>/dev/null | tail -1" 2>/dev/null)"
    case "$HAS" in
      *EXISTS*) good "    created" ;;
      *) bad "    still missing — check the migration output above"; exit 1 ;;
    esac ;;
esac

# A bad token must now produce 401, not 500. This is the check that found the
# missing table in the first place, so it is the right one to confirm the fix.
CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 60 \
  -X POST 'https://cloud.solviony.com/api/ai/chat' \
  -H 'Accept: application/json' -H 'Content-Type: application/json' \
  -H 'Authorization: Bearer not-a-real-token' \
  -d '{"messages":[{"role":"user","content":"hi"}]}' 2>/dev/null)"
if [ "$CODE" = "401" ]; then
  good "    invalid token now returns 401 (was 500) — Sanctum is working"
else
  warn "    invalid token returns HTTP $CODE; expected 401"
fi

# ---------------------------------------------------------------------------
say "2. Model provider key"
# ---------------------------------------------------------------------------
KEYSTATE="$(ssh -o BatchMode=yes "$HOST" "cd '$ROOT' && php artisan tinker --execute='echo blank(config(\"ai.api_key\")) ? \"EMPTY\" : \"SET\";' 2>/dev/null | tail -1" 2>/dev/null)"
MODEL="$(ssh -o BatchMode=yes "$HOST" "cd '$ROOT' && php artisan tinker --execute='echo config(\"ai.provider\").\"/\".config(\"ai.model\");' 2>/dev/null | tail -1" 2>/dev/null)"
echo "    configured: $MODEL"

case "$KEYSTATE" in
  *SET*)
    good "    AI_API_KEY is set"
    ;;
  *)
    warn "    AI_API_KEY is empty — the endpoint will return 503 until it is set"
    cat <<EOF

    Create an Anthropic API key, then:

      ssh $HOST
      cd $ROOT
      nano .env            # paste it after AI_API_KEY=
      php artisan config:clear

    Set a hard monthly spend cap in the provider console at the same time.
    throttle:20,1 limits requests per user per minute and max_tokens caps each
    reply, but nothing here tracks spend per user or enforces a monthly
    ceiling — the provider-side cap is the only real backstop today.

    Then run this script again to verify.
EOF
    exit 0 ;;
esac

# ---------------------------------------------------------------------------
say "3. End-to-end check"
# ---------------------------------------------------------------------------
# Needs a real Sanctum token, which means a real signed-in account, so this
# runs from the server as an existing user rather than over HTTP.
ssh -o BatchMode=yes "$HOST" "cd '$ROOT' && php artisan tinker --execute='
\$u = \App\Models\User::first();
if (!\$u) { echo \"NO_USERS\"; exit; }
\$t = \$u->createToken(\"solvionyx-setup-check\")->plainTextToken;
echo \$t;
' 2>/dev/null | tail -1" > /tmp/.solvionyx-token 2>/dev/null

TOKEN="$(cat /tmp/.solvionyx-token 2>/dev/null)"
rm -f /tmp/.solvionyx-token

if [ -z "$TOKEN" ] || [ "$TOKEN" = "NO_USERS" ]; then
  warn "    could not mint a test token (no users, or tinker unavailable)"
  warn "    verify by signing in from Solvionyx OS and asking Solvy a question"
  exit 0
fi

echo "    asking the endpoint a real question..."
BODY="$(curl -sS --max-time 90 -X POST 'https://cloud.solviony.com/api/ai/chat' \
  -H 'Accept: application/json' -H 'Content-Type: application/json' \
  -H "Authorization: Bearer $TOKEN" \
  -d '{"messages":[{"role":"user","content":"In one short sentence, what operating system are you running on?"}],"max_tokens":64,"platform":"solvionyx_os"}' 2>/dev/null)"

printf '    %s\n' "$(printf '%s' "$BODY" | head -c 400)"

# Revoke the throwaway token rather than leaving a working credential behind.
ssh -o BatchMode=yes "$HOST" "cd '$ROOT' && php artisan tinker --execute='
\Laravel\Sanctum\PersonalAccessToken::where(\"name\",\"solvionyx-setup-check\")->delete();
echo \"revoked\";' 2>/dev/null | tail -1" | sed 's/^/    test token /'

case "$BODY" in
  *'"response"'*) good "
Solvy's cloud provider is live. Sign in on Solvionyx OS and ask it something." ;;
  *) bad "
The endpoint did not return a reply. Check:
  ssh $HOST \"tail -n 30 $ROOT/storage/logs/laravel.log\"" ;;
esac
