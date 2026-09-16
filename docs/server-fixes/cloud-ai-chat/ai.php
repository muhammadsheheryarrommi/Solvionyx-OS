<?php
/*
|--------------------------------------------------------------------------
| Solviony Cloud AI
|--------------------------------------------------------------------------
|
| Configuration for POST /api/ai/chat -- the endpoint Solvy, the assistant
| built into Solvionyx OS, sends conversations to.
|
| WHY THE KEY LIVES HERE AND NOT IN THE OS
| ----------------------------------------
| Solvionyx OS ships identically on every install. A model-provider key
| embedded in the image would be the same extractable credential on every
| machine, with an unbounded bill attached -- the same class of mistake as a
| signing key in a public repository. So the OS holds no provider key at all.
| It authenticates as the signed-in person with their Solviony ID Sanctum
| token, and this server -- which can rotate a key, meter usage and cut off
| abuse -- holds the one credential.
|
| NOTHING WORKS UNTIL AI_API_KEY IS SET. That is deliberate and safe: with no
| key the endpoint returns 503 with a clear message, and Solvy treats any
| non-200 as "provider unavailable" and falls back to a user-supplied key.
|
*/

return [

    // 'openai' talks the OpenAI chat-completions shape, which is also what
    // Groq, Mistral, Together, OpenRouter and most self-hosted gateways
    // speak -- point base_url at any of them without touching code.
    // 'anthropic' talks the Messages API, which differs enough to need its
    // own branch in the controller.
    'provider' => env('AI_PROVIDER', 'openai'),

    'api_key' => env('AI_API_KEY'),

    'base_url' => env('AI_BASE_URL', null),

    'model' => env('AI_MODEL', null),

    // Anthropic only, and only for ORGANISATION-scoped keys.
    //
    // A key created at the organisation level rather than inside a workspace
    // is rejected with:
    //   "This API key is not scoped to a workspace, so this request must
    //    include the anthropic-workspace-id header"
    // Set this to that workspace's id and the header is sent. A key created
    // INSIDE a workspace carries its own scope and needs nothing here --
    // which is the simpler option if you are choosing now.
    'workspace_id' => env('AI_WORKSPACE_ID'),

    // THE PROVIDER CHAIN, TRIED IN ORDER.
    //
    // Solvy is built into an operating system. When it answers "the model
    // service is unavailable" the person reading that concludes the OS is
    // broken, not that a vendor had a bad minute -- so a failure moves to the
    // next provider instead of surfacing.
    //
    // Each tier is independent: its own vendor, key, model and endpoint. A
    // tier with an empty key is skipped, so the chain shortens safely rather
    // than erroring. Order is the order written here.
    //
    // 'anthropic' | 'gemini' | 'openai' (OpenAI-compatible, so Groq, Mistral,
    // Together, OpenRouter and self-hosted gateways all work via base_url).
    'chain' => [
        [
            'provider' => env('AI_PROVIDER', 'anthropic'),
            'api_key' => env('AI_API_KEY'),
            'model' => env('AI_MODEL'),
            'base_url' => env('AI_BASE_URL'),
            'workspace_id' => env('AI_WORKSPACE_ID'),
        ],
        [
            'provider' => env('AI_FALLBACK_PROVIDER', 'gemini'),
            'api_key' => env('AI_FALLBACK_API_KEY'),
            'model' => env('AI_FALLBACK_MODEL', 'gemini-3.6-flash'),
            'base_url' => env('AI_FALLBACK_BASE_URL'),
        ],
        [
            'provider' => env('AI_FALLBACK2_PROVIDER', 'openai'),
            'api_key' => env('AI_FALLBACK2_API_KEY'),
            'model' => env('AI_FALLBACK2_MODEL', 'gpt-4o-mini'),
            'base_url' => env('AI_FALLBACK2_BASE_URL'),
        ],
    ],

    // Ceiling, not a default. Solvy asks for a size in its request; this caps
    // whatever it asks for so one client cannot ask for an enormous and
    // expensive completion.
    'max_tokens' => (int) env('AI_MAX_TOKENS', 1024),

    // MUST STAY BELOW SOLVY'S OWN TIMEOUT (REQUEST_TIMEOUT = 45s in
    // solviony-ai/ai_service.py). If this is longer, Solvy gives up first and
    // the user sees a generic failure while this server is still waiting --
    // and the completion gets paid for and thrown away.
    'timeout' => (int) env('AI_TIMEOUT', 30),

    // Per-user requests per minute. A signed-in person holds a real account,
    // so this is abuse control rather than anonymous rate limiting.
    'rate_limit' => (int) env('AI_RATE_LIMIT', 20),

    // Bounds on what a client may send, checked before anything is forwarded
    // upstream. Without these, one request can run up a large bill.
    'max_messages' => (int) env('AI_MAX_MESSAGES', 40),
    'max_chars' => (int) env('AI_MAX_CHARS', 24000),

    // Prepended when the client sends no system message of its own, so a
    // reply knows what it is running on.
    'system_prompt' => env('AI_SYSTEM_PROMPT',
        'You are Solvy, the built-in assistant for Solvionyx OS, a Debian-based '
        .'Linux distribution made by Solviony Inc. Be concise and practical. If '
        .'asked what operating system you are running on, say Solvionyx OS.'),

];
