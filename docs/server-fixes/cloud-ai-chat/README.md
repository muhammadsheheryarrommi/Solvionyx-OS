# `cloud.solviony.com/api/ai/chat` — LIVE

**Working end to end as of 2026-09-15.** The exact request Solvy sends:

```
POST /api/ai/chat   Authorization: Bearer <Sanctum token>
{"messages":[{"role":"user","content":"...what operating system are you running on?"}],
 "max_tokens":80,"platform":"solvionyx_os"}

200 (1.85s)
{"response":"I'm running on Solvionyx OS, a Debian-based Linux distribution by
 Solviony Inc.","model":"claude-sonnet-5","provider":"anthropic"}
```

Configuration on the server:

```env
AI_PROVIDER=anthropic
AI_MODEL=claude-sonnet-5
AI_WORKSPACE_ID=wrkspc_017voiTm8MhNAEPoVFQrqGHC     # the "Solviony" workspace
AI_API_KEY=<set>
```

The history below is kept because both problems it describes were real and
neither was obvious from the outside.

**Status: deployed 2026-09-15.** The route, controller and config are live on
`cloud.solviony.com`. `php artisan route:list --path=api/ai` shows:

```
POST  api/ai/chat  Api\AiChatController@chat
```

Unauthenticated it returns `401 {"message":"Unauthenticated."}` in 0.43s,
where it previously returned 404.

Two things remain, and neither is code.

---

## 1. Sanctum's token table does not exist — this breaks all of Cloud, not just AI

Found while testing the new endpoint with a deliberately invalid bearer token.
It returned 500 rather than 401, and so did the pre-existing `/api/user`, which
ruled out the new code. The log says:

```
SQLSTATE[42S02]: Base table or view not found: 1146
Table 'solviony_cloud.personal_access_tokens' doesn't exist
```

`Schema::hasTable('personal_access_tokens')` → **MISSING**. The Sanctum
migration was never published into `database/migrations`, and
`migrate:status` lists nothing pending because the package's own migration is
not being loaded.

**This is much bigger than the AI endpoint.** Every route behind
`auth:sanctum` depends on that table — Drive, Files, Folders, Mail, Sync,
Notifications, and `/api/user`. So does `POST /api/auth/device-token`, whose
`$user->createToken(...)` writes to it. That is the endpoint Solvionyx OS
calls to exchange a Solviony ID token for a Cloud token, which means **no
Solvionyx machine has ever successfully talked to Cloud**, and could not have.

### Fix

Already dry-run against production — it creates exactly one table and touches
nothing else:

```
2019_12_14_000001_create_personal_access_tokens_table
  ⇂ create table `personal_access_tokens` (...)
  ⇂ add index personal_access_tokens_tokenable_type_tokenable_id_index
  ⇂ add unique personal_access_tokens_token_unique
  ⇂ add index personal_access_tokens_expires_at_index
```

Run it:

```bash
ssh solviony "cd /var/www/vhosts/solviony.com/cloud.solviony.com && \
  php artisan migrate --path=vendor/laravel/sanctum/database/migrations --force"
```

`--path` is not optional. A bare `php artisan migrate` would run every pending
migration in the application, which is a different and much larger decision
than creating one missing table.

Verify:

```bash
ssh solviony "cd /var/www/vhosts/solviony.com/cloud.solviony.com && \
  php artisan tinker --execute='echo Schema::hasTable(\"personal_access_tokens\") ? \"EXISTS\" : \"MISSING\";'"

curl -sS -o /dev/null -w '%{http_code}\n' -X POST https://cloud.solviony.com/api/ai/chat \
  -H 'Accept: application/json' -H 'Content-Type: application/json' \
  -H 'Authorization: Bearer not-a-real-token' \
  -d '{"messages":[{"role":"user","content":"hi"}]}'
```

That last one should go from **500 to 401**. A 401 for a bad token is the
correct answer; 500 means the table still is not there.

---

## 2. A model-provider key — the one thing only you can supply

There is no AI credential anywhere on Cloud (checked: no `OPENAI_*`,
`ANTHROPIC_*`, `GEMINI_*` or similar in `.env`, and `config/services.php` has
no entries). Until one is set the endpoint returns:

```json
503 {"error":"not_configured","message":"Solviony Cloud AI is not configured on this server yet."}
```

That is deliberate. Solvy treats any non-200 as "provider unavailable" and
falls back to a user-supplied key, so shipping this before the credential
exists breaks nothing.

**Already configured on the server, except the key.** `cloud.solviony.com/.env`
now carries:

```env
AI_PROVIDER=anthropic
AI_MODEL=claude-sonnet-5
AI_API_KEY=
```

Paste an Anthropic key into `AI_API_KEY` and run `php artisan config:clear`.

### Anthropic keys come in two scopes, and it matters

An **organisation-scoped** key (created at the org level) is rejected:

```json
400 {"type":"invalid_request_error","message":"This API key is not scoped to a
workspace, so this request must include the anthropic-workspace-id header with
the ID of the workspace to use."}
```

Two ways out, both supported:

1. **Create the key inside a workspace** — it carries its own scope and needs
   nothing else. Simplest.
2. **Keep the org-level key and name the workspace:**
   ```env
   AI_WORKSPACE_ID=wrkspc_...
   ```
   The controller sends `anthropic-workspace-id` only when this is set, so one
   code path serves both kinds of key.

To switch provider later, it is one line and a cache clear — the controller
has a branch for each API shape:

```env
AI_PROVIDER=openai
AI_MODEL=gpt-4o-mini
AI_API_KEY=sk-...
```

`AI_BASE_URL` points the OpenAI branch at anything speaking chat-completions
(Groq, Mistral, Together, OpenRouter, a self-hosted gateway), so you are not
locked to OpenAI by choosing `openai`.

**The key belongs here and not in the OS.** Solvionyx OS ships identically to
every machine, so a key embedded in the image is the same extractable
credential everywhere with an unbounded bill attached — the same class of
mistake as a signing key in a public repo. Cloud can rotate, meter and revoke;
an ISO cannot.

---

## What was built

| File | Purpose |
|---|---|
| `AiChatController.php` → `app/Http/Controllers/Api/` | The endpoint |
| `ai.php` → `config/` | Provider, model, limits, timeouts |
| `patch-routes.php` | Idempotent patcher that added the route |

### Contract, taken from the client rather than invented

`solviony-ai/ai_service.py`'s `query_solviony()` sends:

```
POST /api/ai/chat
Authorization: Bearer <Sanctum token>
{ "messages": [{"role": "...", "content": "..."}],
  "max_tokens": 1024, "platform": "solvionyx_os" }
```

and accepts either `{"response": "<text>"}` or an OpenAI-shaped
`{"choices":[{"message":{"content": ...}}]}`. The controller returns the
former plus `model` and `provider`.

### Decisions worth knowing

- **Message content is never logged.** A conversation with an OS assistant
  contains file paths, error output and whatever the person was working on.
  Only counts, models and failure codes reach `laravel.log`.
- **`AI_TIMEOUT` (30s) stays below Solvy's own 45s.** If the server waited
  longer, Solvy would give up first and the completion would be paid for and
  discarded.
- **`max_tokens` is capped, not defaulted.** The request asks; `min()` decides.
  A modified client cannot ask for an expensive completion.
- **Size is checked in characters, not message count.** Forty short messages
  and one enormous one cost very different amounts; only the second is worth
  refusing (`413`).
- **`throttle:20,1` is per authenticated user**, since every caller holds a
  real account — abuse control rather than anonymous rate limiting.
- **Nothing the model returns is executed.** It is text handed back to a
  client that only displays or speaks it.

### Rollback

```bash
ssh solviony "cd /var/www/vhosts/solviony.com/cloud.solviony.com && \
  cp -a routes/api.php.bak-20260915-171102 routes/api.php && \
  rm -f app/Http/Controllers/Api/AiChatController.php config/ai.php && \
  php artisan config:clear && php artisan route:clear"
```
