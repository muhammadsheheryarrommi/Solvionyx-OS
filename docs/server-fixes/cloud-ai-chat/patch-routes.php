<?php
/**
 * Add POST /api/ai/chat to Cloud's routes/api.php.
 *
 * Run ON THE SERVER:  php patch-routes.php /path/to/routes/api.php
 *
 * A file rather than `php -r '...'` over ssh: that form passes through bash,
 * ssh and php quoting, where one mis-escaped character silently changes the
 * anchor being searched for, which then "is not found" and reads like the
 * file was already patched.
 *
 * Idempotent. Writes to a temp file, lints it, and only then renames over the
 * original -- so a patch that would not parse leaves routes/api.php untouched
 * rather than taking the whole API down.
 */
declare(strict_types=1);

$path = $argv[1] ?? '';
if ($path === '' || !is_file($path)) {
    fwrite(STDERR, "usage: php patch-routes.php /path/to/routes/api.php\n");
    exit(2);
}

$src = file_get_contents($path);
if ($src === false) {
    fwrite(STDERR, "could not read $path\n");
    exit(2);
}

if (str_contains($src, 'ai/chat')) {
    echo "    route already present — leaving the file alone\n";
    exit(0);
}

$anchor = <<<'ANCHOR'
    Route::prefix('sync')->controller(SyncController::class)->group(function () {
        Route::post('delta', 'delta');
        Route::post('register', 'registerDevice');
    });
ANCHOR;

if (!str_contains($src, $anchor)) {
    fwrite(STDERR, "    FATAL: could not find the sync route group to anchor against.\n");
    fwrite(STDERR, "    Nothing was written. Add this inside the auth:sanctum group by hand:\n\n");
    fwrite(STDERR, "        Route::post('ai/chat', [\\App\\Http\\Controllers\\Api\\AiChatController::class, 'chat'])\n");
    fwrite(STDERR, "            ->middleware('throttle:20,1');\n\n");
    exit(1);
}

$addition = $anchor . "\n\n" . <<<'ADDITION'
    // Solvy, the assistant built into Solvionyx OS, sends conversations here.
    //
    // Inside auth:sanctum on purpose: the request carries the signed-in
    // person's Solviony ID token, which is what makes it possible for the OS
    // to hold no model-provider key of its own. An image ships identically to
    // every machine, so a key embedded in it would be the same extractable
    // credential everywhere, with an unbounded bill attached.
    //
    // throttle:20,1 is per authenticated user (Laravel keys the limiter by
    // user id when a request is authenticated), so it is abuse control on a
    // real account rather than anonymous rate limiting.
    Route::post('ai/chat', [\App\Http\Controllers\Api\AiChatController::class, 'chat'])
        ->middleware('throttle:20,1');
ADDITION;

$out = str_replace($anchor, $addition, $src);

$tmp = $path . '.patch-tmp';
if (file_put_contents($tmp, $out) === false) {
    fwrite(STDERR, "could not write $tmp\n");
    exit(2);
}
exec('php -l ' . escapeshellarg($tmp), $lintOut, $lintRc);
if ($lintRc !== 0) {
    unlink($tmp);
    fwrite(STDERR, "    FATAL: patched routes file does not parse; original untouched\n");
    fwrite(STDERR, implode("\n", $lintOut) . "\n");
    exit(1);
}
rename($tmp, $path);
echo "    added POST /api/ai/chat\n";
exit(0);
