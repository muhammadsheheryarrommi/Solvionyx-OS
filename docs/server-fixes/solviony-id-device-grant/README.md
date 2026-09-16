# `/oauth/device` returns HTTP 500 — diagnosis and fix

**Status: APPLIED to solviony.com on 2026-09-15.** `/oauth/device` went from
HTTP 500 to HTTP 200, and the full device flow was re-verified afterwards:

```
POST /oauth/device/code            -> 200, real device_code + user_code
GET  /oauth/device?user_code=...   -> 302 /oauth/device/authorize?user_code=...
GET  /oauth/device/authorize?...   -> 302 /login        (auth middleware)
GET  /login                        -> 200
POST /oauth/token (device grant)   -> authorization_pending
```

That chain terminates on a real sign-in page, which is what a phone scanning
the QR code needs. The one step that still needs a human is approving a code
while signed in — it cannot be tested without credentials.

Backup left on the server:
`app/Providers/AppServiceProvider.php.bak-20260915-153558`

## One thing to know if you re-run this elsewhere

The script connects as **root**, so everything it creates is `root:root` while
the rest of a Plesk application is owned by the vhost user
(`solviony.com_xxxxxxxx:psacln`). PHP-FPM still *reads* 644/755 files fine, so
the site works and the mismatch is invisible — until a deploy, `git pull`,
composer run or Plesk file manager running as the vhost user cannot overwrite
a root-owned `AppServiceProvider.php`.

It happened on the first run here and was corrected. `apply.sh` now reads the
owner off an existing application file and restores it as step 4, so it does
not recur.

## What is broken

Scanning the QR code Solvionyx OS displays, or visiting
`https://solviony.com/oauth/device` by hand, returns a Laravel "Server Error"
page. Confirmed 2026-09-15 with and without a `?user_code=` parameter, and
with a phone `User-Agent`:

```
$ curl -o /dev/null -w '%{http_code}\n' -L 'https://solviony.com/oauth/device'
500
```

The machine half of the device grant is **fine**. `POST /oauth/device/code`
returns a correct `200` with `device_code`, `user_code`,
`verification_uri_complete` and `interval`. It is only the page a human has to
visit that fails — so sign-in on the OS gets as far as showing a code and then
waits forever, because nobody can ever approve it.

## Why

`storage/logs/laravel.log`:

```
production.ERROR: Target [Laravel\Passport\Contracts\DeviceUserCodeViewResponse]
is not instantiable.
```

Passport 13 binds the device-grant view responses only when the application
asks for them:

```php
// vendor/laravel/passport/src/Passport.php
public static function deviceUserCodeView(Closure|string $view): void
{
    app()->singleton(DeviceUserCodeViewResponse::class, fn () => new SimpleViewResponse($view));
}
```

`app/Providers/AppServiceProvider.php` calls `Passport::authorizationView(...)`
and nothing else. `DeviceUserCodeViewResponse` and
`DeviceAuthorizationViewResponse` therefore have no concrete binding, and
`DeviceUserCodeController`'s constructor injection cannot resolve — every
request 500s before any of our code runs.

`ApprovedDeviceAuthorizationResponse` and `DeniedDeviceAuthorizationResponse`
*are* bound by `PassportServiceProvider` itself, so only the two **view**
responses are missing.

## The fix

Two view bindings and two Blade templates. Nothing else changes; no Passport
configuration, no client, no route, no migration.

### 1. `app/Providers/AppServiceProvider.php`

In `boot()`, beside the existing `Passport::authorizationView(...)`:

```php
Passport::deviceUserCodeView(function ($parameters) {
    return view("oauth.device.user-code", $parameters);
});

Passport::deviceAuthorizationView(function ($parameters) {
    return view("oauth.device.authorize", $parameters);
});
```

### 2. The two templates

Copy the files beside this README to:

```
resources/views/oauth/device/user-code.blade.php
resources/views/oauth/device/authorize.blade.php
```

They match the styling of the existing `resources/views/oauth/authorize.blade.php`.

### 3. Apply

```bash
cd /var/www/vhosts/solviony.com/httpdocs
cp -a app/Providers/AppServiceProvider.php app/Providers/AppServiceProvider.php.bak-device
mkdir -p resources/views/oauth/device
# ... edit boot(), copy the two templates ...
php artisan config:clear && php artisan view:clear && php artisan route:clear
```

### 4. Verify

```bash
curl -o /dev/null -w '%{http_code}\n' -L 'https://solviony.com/oauth/device'   # expect 200
```

Then sign in from Solvionyx OS: the code should be accepted and the OS should
stop polling and report success.

## What the templates assume

Read from Passport's own controllers, not guessed:

| Controller | Passes | Template does |
|---|---|---|
| `DeviceUserCodeController` | `request` | GET form to `passport.device.authorizations.authorize` with `user_code` |
| `DeviceAuthorizationController` | `client`, `user`, `scopes`, `request`, `authToken` | POST to `...approve`, DELETE to `...deny` |

The device code lives in the session by the time approve/deny run
(`RetrievesDeviceCodeFromSession`), so neither button carries it. After
approving, Passport redirects to `passport.device` with
`session('status') === 'authorization-approved'`, which the user-code template
renders as a success state.

`/oauth/device/authorize` sits behind `auth` middleware, so an unauthenticated
visitor is sent to log in and returned — standard, and intentional.
