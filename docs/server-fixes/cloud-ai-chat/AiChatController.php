<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Http;
use Illuminate\Support\Facades\Log;
use Illuminate\Validation\ValidationException;

/**
 * POST /api/ai/chat -- the model endpoint Solvy calls.
 *
 * THE CONTRACT, TAKEN FROM THE CLIENT
 * -----------------------------------
 * Not invented here. solviony-ai/ai_service.py's query_solviony() sends:
 *
 *     POST /api/ai/chat
 *     Authorization: Bearer <Solviony ID Sanctum token>
 *     { "messages": [ {"role": "...", "content": "..."} ],
 *       "max_tokens": 1024,
 *       "platform": "solvionyx_os" }
 *
 * and accepts EITHER {"response": "<text>"} or an OpenAI-shaped
 * {"choices":[{"message":{"content": "..."}}]}. This returns the former,
 * because it is unambiguous, and adds "model"/"provider" for support work.
 *
 * Anything other than a usable 200 makes Solvy fall through to a
 * user-supplied OpenAI or Gemini key, so every failure path below is a
 * normal, safe outcome rather than an outage.
 *
 * WHAT THIS DELIBERATELY DOES NOT DO
 * ----------------------------------
 * It does not log message content. A conversation with an OS assistant
 * contains file paths, error messages and whatever the person was working
 * on; putting that in laravel.log creates a privacy problem that no feature
 * here needs. Only counts, models and failure codes are logged.
 *
 * It does not execute anything the model returns. The reply is text handed
 * back to the client, which only ever displays or speaks it.
 */
class AiChatController extends Controller
{
    public function chat(Request $request): JsonResponse
    {
        $cfg = config('ai');

        // No credential means this is not set up yet, which is the state the
        // server ships in. 503 rather than 500: it is a configuration gap,
        // not a fault, and Solvy already treats it as "provider unavailable".
        // Configured means AT LEAST ONE tier has a key. Checking only the
        // first would refuse every request whenever the preferred vendor's
        // key was cleared, even with two working fallbacks behind it.
        $configured = collect($cfg['chain'] ?? [])
            ->contains(fn ($t) => filled($t['api_key'] ?? null));
        if (! $configured) {
            return response()->json([
                'error' => 'not_configured',
                'message' => 'Solviony Cloud AI is not configured on this server yet.',
            ], 503);
        }

        try {
            $data = $request->validate([
                'messages' => 'required|array|min:1|max:'.(int) $cfg['max_messages'],
                'messages.*.role' => 'required|string|in:system,user,assistant',
                'messages.*.content' => 'required|string',
                'max_tokens' => 'sometimes|integer|min:1',
                'platform' => 'sometimes|string|max:64',
            ]);
        } catch (ValidationException $e) {
            return response()->json([
                'error' => 'invalid_request',
                'message' => 'The request was not a valid chat request.',
                'errors' => $e->errors(),
            ], 422);
        }

        // Size is checked in characters, not messages: forty short messages
        // and one enormous one cost very different amounts, and only the
        // second is worth refusing.
        $chars = array_sum(array_map(
            static fn (array $m): int => mb_strlen($m['content']),
            $data['messages']
        ));
        if ($chars > (int) $cfg['max_chars']) {
            return response()->json([
                'error' => 'too_large',
                'message' => 'That conversation is too long. Start a new one.',
            ], 413);
        }

        $messages = $data['messages'];
        $hasSystem = collect($messages)->contains(fn ($m) => $m['role'] === 'system');
        if (! $hasSystem && filled($cfg['system_prompt'])) {
            array_unshift($messages, [
                'role' => 'system',
                'content' => $cfg['system_prompt'],
            ]);
        }

        // The client asks for a size; this caps it. min() rather than trusting
        // the request, so a modified client cannot ask for an expensive
        // completion.
        $maxTokens = min(
            (int) ($data['max_tokens'] ?? $cfg['max_tokens']),
            (int) $cfg['max_tokens']
        );

        $userId = $request->user()?->getAuthIdentifier();

        // WALK THE CHAIN. Each tier is tried in order and the first usable
        // answer wins. A tier with no key is skipped rather than attempted,
        // so an unconfigured fallback costs nothing.
        //
        // Deliberately reached only AFTER validation: a 422 or 413 is
        // rejected before any provider is called, so a malformed request
        // never spends three completions proving it is malformed.
        $result = null;
        $usedProvider = null;
        $firstProvider = null;
        $attempts = [];

        foreach ($cfg['chain'] ?? [] as $tier) {
            if (blank($tier['api_key'] ?? null)) {
                continue;
            }
            $name = $tier['provider'] ?: 'openai';
            $firstProvider ??= $name;
            $attempts[] = $name;

            $result = $this->tryProvider($name, [
                'api_key' => $tier['api_key'],
                'model' => $tier['model'] ?? null,
                'base_url' => $tier['base_url'] ?? null,
                'workspace_id' => $tier['workspace_id'] ?? null,
                'timeout' => $cfg['timeout'],
            ], $messages, $maxTokens, $userId);

            if ($result !== null) {
                $usedProvider = $name;
                break;
            }
        }

        if ($result === null) {
            Log::warning('ai.chat every provider failed', [
                'tried' => $attempts, 'user_id' => $userId,
            ]);

            return response()->json([
                'error' => 'upstream_unavailable',
                'message' => 'Solvy could not reach the model service. Please try again.',
            ], 502);
        }

        if ($usedProvider !== $firstProvider) {
            Log::info('ai.chat answered by a fallback', [
                'preferred' => $firstProvider, 'used' => $usedProvider,
                'tried' => $attempts, 'user_id' => $userId,
            ]);
        }

        return response()->json([
            'response' => $result['text'],
            'model' => $result['model'],
            'provider' => $usedProvider,
            'fellback' => $usedProvider !== $firstProvider,
        ]);
    }

    /**
     * One attempt at one provider. Returns null on ANY failure so the caller
     * can decide whether to try another, instead of each provider inventing
     * its own error shape.
     *
     * @return array{text: string, model: string}|null
     */
    private function tryProvider(string $provider, array $cfg, array $messages,
                                 int $maxTokens, $userId): ?array
    {
        try {
            return match ($provider) {
                'anthropic' => $this->callAnthropic($cfg, $messages, $maxTokens),
                'gemini' => $this->callGemini($cfg, $messages, $maxTokens),
                default => $this->callOpenAiCompatible($cfg, $messages, $maxTokens),
            };
        } catch (\Throwable $e) {
            // Message content is never logged -- see the class docblock.
            Log::warning('ai.chat provider failure', [
                'provider' => $provider,
                'user_id' => $userId,
                'reason' => $e->getMessage(),
            ]);
            return null;
        }
    }

    /**
     * Google Gemini (generativelanguage.googleapis.com).
     *
     * Three things differ from the other two and all three are silent
     * failures if missed:
     *   - the assistant role is called "model", not "assistant";
     *   - the system prompt is a top-level systemInstruction, not a message;
     *   - the key goes in an x-goog-api-key header (rather than ?key= in the
     *     URL, which would put a live credential in every access log between
     *     here and Google).
     *
     * @return array{text: string, model: string}|null
     */
    private function callGemini(array $cfg, array $messages, int $maxTokens): ?array
    {
        $base = rtrim($cfg['base_url'] ?: 'https://generativelanguage.googleapis.com/v1beta', '/');
        $model = $cfg['model'] ?: 'gemini-3.6-flash';

        $system = collect($messages)->where('role', 'system')
            ->pluck('content')->implode("\n\n");

        $contents = collect($messages)
            ->reject(fn ($m) => $m['role'] === 'system')
            ->map(fn ($m) => [
                'role' => $m['role'] === 'assistant' ? 'model' : 'user',
                'parts' => [['text' => $m['content']]],
            ])->values()->all();

        $payload = [
            'contents' => $contents,
            'generationConfig' => ['maxOutputTokens' => $maxTokens],
        ];
        if ($system !== '') {
            $payload['systemInstruction'] = ['parts' => [['text' => $system]]];
        }

        $response = Http::withHeaders(['x-goog-api-key' => $cfg['api_key']])
            ->timeout((int) $cfg['timeout'])
            ->acceptJson()
            ->asJson()
            ->post("{$base}/models/{$model}:generateContent", $payload);

        $response->throw();

        // Concatenate the text parts and ignore anything else in the array --
        // Gemini 3 also returns a thoughtSignature part, which is not prose
        // and must not end up in the reply.
        $text = collect($response->json('candidates.0.content.parts') ?: [])
            ->pluck('text')
            ->filter(fn ($t) => is_string($t) && $t !== '')
            ->implode('');

        return $text !== '' ? ['text' => $text, 'model' => $model] : null;
    }

    /**
     * OpenAI chat-completions shape. Also spoken by Groq, Mistral, Together,
     * OpenRouter and most self-hosted gateways, so AI_BASE_URL can point at
     * any of them without a code change.
     *
     * @return array{text: string, model: string}|null
     */
    private function callOpenAiCompatible(array $cfg, array $messages, int $maxTokens): ?array
    {
        $base = rtrim($cfg['base_url'] ?: 'https://api.openai.com/v1', '/');
        $model = $cfg['model'] ?: 'gpt-4o-mini';

        $response = Http::withToken($cfg['api_key'])
            ->timeout((int) $cfg['timeout'])
            ->acceptJson()
            ->asJson()
            ->post($base.'/chat/completions', [
                'model' => $model,
                'messages' => $messages,
                'max_tokens' => $maxTokens,
            ]);

        // throw() turns a 4xx/5xx from the provider into an exception the
        // caller already handles, so a provider outage and a network failure
        // take the same path instead of two.
        $response->throw();

        $text = $response->json('choices.0.message.content');

        return is_string($text) && $text !== ''
            ? ['text' => $text, 'model' => $response->json('model') ?: $model]
            : null;
    }

    /**
     * Anthropic Messages API. Different enough to need its own branch: the
     * system prompt is a TOP-LEVEL field rather than a message with
     * role=system, max_tokens is required, and the reply is a content array
     * of typed blocks rather than a single string.
     *
     * @return array{text: string, model: string}|null
     */
    private function callAnthropic(array $cfg, array $messages, int $maxTokens): ?array
    {
        $base = rtrim($cfg['base_url'] ?: 'https://api.anthropic.com/v1', '/');
        $model = $cfg['model'] ?: 'claude-sonnet-5';

        $system = collect($messages)
            ->where('role', 'system')
            ->pluck('content')
            ->implode("\n\n");

        $turns = collect($messages)
            ->reject(fn ($m) => $m['role'] === 'system')
            ->values()
            ->all();

        $payload = [
            'model' => $model,
            'max_tokens' => $maxTokens,
            'messages' => $turns,
        ];
        if ($system !== '') {
            $payload['system'] = $system;
        }

        $headers = [
            'x-api-key' => $cfg['api_key'],
            'anthropic-version' => '2023-06-01',
        ];

        // An organisation-scoped key must name a workspace; a workspace-scoped
        // key must not be given one. Sending the header only when configured
        // makes both kinds of key work without a second code path.
        if (filled($cfg['workspace_id'] ?? null)) {
            $headers['anthropic-workspace-id'] = $cfg['workspace_id'];
        }

        $response = Http::withHeaders($headers)
            ->timeout((int) $cfg['timeout'])
            ->acceptJson()
            ->asJson()
            ->post($base.'/messages', $payload);

        $response->throw();

        // Concatenate the text blocks and ignore any other block type, so a
        // reply that mixes in something unexpected still yields its prose
        // rather than nothing.
        $text = collect($response->json('content') ?: [])
            ->where('type', 'text')
            ->pluck('text')
            ->implode('');

        return $text !== ''
            ? ['text' => $text, 'model' => $response->json('model') ?: $model]
            : null;
    }
}
