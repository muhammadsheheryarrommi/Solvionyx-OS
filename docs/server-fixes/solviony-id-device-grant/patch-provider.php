<?php
/**
 * Register Passport's two device-grant view responses in AppServiceProvider.
 *
 * Run ON THE SERVER:  php patch-provider.php /path/to/AppServiceProvider.php
 *
 * This is a separate file rather than a `php -r '...'` inside an ssh command
 * on purpose. That form has to survive three levels of quoting -- bash, ssh,
 * php -- and a single mis-escaped backslash silently produces a DIFFERENT
 * anchor string, which then "isn't found" and looks like the file has already
 * changed. A real file has no quoting layer at all.
 *
 * Idempotent: if the bindings are already there it exits 0 and changes
 * nothing. Exits non-zero only when it cannot find the anchor, in which case
 * nothing has been written and the two calls should be added by hand.
 */
declare(strict_types=1);

$path = $argv[1] ?? '';
if ($path === '' || !is_file($path)) {
    fwrite(STDERR, "usage: php patch-provider.php /path/to/AppServiceProvider.php\n");
    exit(2);
}

$src = file_get_contents($path);
if ($src === false) {
    fwrite(STDERR, "could not read $path\n");
    exit(2);
}

if (str_contains($src, 'deviceUserCodeView')) {
    echo "    already registered — leaving the file alone\n";
    exit(0);
}

$anchor = <<<'ANCHOR'
        Passport::authorizationView(function ($parameters) {
            return view("oauth.authorize", $parameters);
        });

ANCHOR;

if (!str_contains($src, $anchor)) {
    fwrite(STDERR, "    FATAL: could not find the Passport::authorizationView() anchor.\n");
    fwrite(STDERR, "    Nothing was written. Add these two calls inside boot() by hand:\n\n");
    fwrite(STDERR, "        Passport::deviceUserCodeView(fn (\$p) => view('oauth.device.user-code', \$p));\n");
    fwrite(STDERR, "        Passport::deviceAuthorizationView(fn (\$p) => view('oauth.device.authorize', \$p));\n\n");
    exit(1);
}

$addition = <<<'ADDITION'
        Passport::authorizationView(function ($parameters) {
            return view("oauth.authorize", $parameters);
        });

        // Passport 13 binds the device-grant view responses only when the
        // application names a view for them (see Passport::deviceUserCodeView
        // in vendor/laravel/passport/src/Passport.php). Without these two
        // calls, DeviceUserCodeViewResponse and DeviceAuthorizationViewResponse
        // have no concrete binding, constructor injection in Passport's own
        // DeviceUserCodeController cannot resolve, and every request to
        // /oauth/device returned HTTP 500 before any application code ran.
        //
        // The machine half of the device grant was never broken: POST
        // /oauth/device/code returned a correct 200 the whole time. Only the
        // page a human has to visit failed, so Solvionyx OS displayed a code
        // and QR that could never be approved.
        Passport::deviceUserCodeView(function ($parameters) {
            return view("oauth.device.user-code", $parameters);
        });

        Passport::deviceAuthorizationView(function ($parameters) {
            return view("oauth.device.authorize", $parameters);
        });

ADDITION;

$out = str_replace($anchor, $addition, $src);

// Never leave a half-written PHP file where the application boots from.
$tmp = $path . '.patch-tmp';
if (file_put_contents($tmp, $out) === false) {
    fwrite(STDERR, "could not write $tmp\n");
    exit(2);
}
exec('php -l ' . escapeshellarg($tmp), $lintOut, $lintRc);
if ($lintRc !== 0) {
    unlink($tmp);
    fwrite(STDERR, "    FATAL: patched file does not parse; original left untouched\n");
    fwrite(STDERR, implode("\n", $lintOut) . "\n");
    exit(1);
}
rename($tmp, $path);
echo "    registered deviceUserCodeView + deviceAuthorizationView\n";
exit(0);
