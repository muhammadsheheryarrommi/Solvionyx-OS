{{--
  Device grant, step 2: approve or deny a device that presented a valid code.

  Passport's DeviceAuthorizationController has already resolved the code,
  attached the signed-in user to it, and put the device code in the session --
  so neither button needs to carry the code. Approve POSTs and deny sends
  DELETE to the same URL, both of which read it back from the session.

  Bound by Passport::deviceAuthorizationView() in AppServiceProvider::boot().
  Like its sibling user-code view, that binding did not exist before
  2026-09-15 and this half of the flow returned HTTP 500.
--}}
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Authorize device — Solviony ID</title>
<style>
*{box-sizing:border-box;margin:0;padding:0}
body{font-family:-apple-system,sans-serif;background:#0A0C14;color:#F0F2F8;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:20px}
.card{background:#111420;border:1px solid rgba(255,255,255,.07);border-radius:20px;padding:40px;max-width:420px;width:100%}
.logo{width:56px;height:56px;background:#1B74A8;border-radius:14px;display:flex;align-items:center;justify-content:center;margin:0 auto 20px}
h1{font-size:22px;font-weight:700;text-align:center;margin-bottom:8px}
.sub{font-size:14px;color:rgba(240,242,248,.5);text-align:center;margin-bottom:28px;line-height:1.5}
.app{color:#3E90BD;font-weight:600}
.who{background:#161A28;border-radius:12px;padding:14px 16px;margin-bottom:16px;font-size:14px;color:rgba(240,242,248,.7);text-align:center}
.scopes{background:#161A28;border-radius:12px;padding:16px;margin-bottom:24px}
.si{display:flex;align-items:center;gap:10px;padding:8px 0;font-size:14px;color:rgba(240,242,248,.7);border-bottom:1px solid rgba(255,255,255,.06)}
.si:last-child{border:none}
.dot{width:7px;height:7px;background:#3E90BD;border-radius:50%;flex-shrink:0}
.actions{display:flex;gap:12px}
.btn{width:100%;padding:14px;border-radius:12px;border:none;font-size:15px;font-weight:600;cursor:pointer}
.approve{background:#3E90BD;color:#fff}
.deny{background:rgba(255,255,255,.07);color:rgba(240,242,248,.6)}
.note{text-align:center;margin-top:18px;font-size:12px;color:rgba(240,242,248,.3)}
</style>
<!-- Google tag (gtag.js) -->
<script async src="https://www.googletagmanager.com/gtag/js?id=G-4QK5MJW4P1"></script>
<script>
  window.dataLayer = window.dataLayer || [];
  function gtag(){dataLayer.push(arguments);}
  gtag('js', new Date());

  gtag('config', 'G-4QK5MJW4P1');
</script>
</head>
<body>
<div class="card">
<div class="logo"><svg viewBox="0 0 24 24" width="28" height="28" fill="white"><path d="M15 10l4.553-2.277A1 1 0 0121 8.723v6.554a1 1 0 01-1.447.894L15 14v-4zM3 8a2 2 0 012-2h8a2 2 0 012 2v8a2 2 0 01-2 2H5a2 2 0 01-2-2V8z"/></svg></div>
<h1>Authorize this device</h1>
<p class="sub"><span class="app">{{ $client->name }}</span> is asking to sign in to your Solviony account.</p>

<div class="who">Signing in as <strong>{{ $user->email ?? $user->name }}</strong></div>

@if(count($scopes) > 0)
<div class="scopes">@foreach($scopes as $scope)<div class="si"><div class="dot"></div><span>{{ $scope->description ?? $scope->id }}</span></div>@endforeach</div>
@endif

{{--
  auth_token IS REQUIRED and its absence is not a soft failure.

  Passport's RetrievesDeviceCodeFromSession::getDeviceCodeFromSession() does:

      if ($request->isNotFilled('auth_token') ||
          $request->session()->pull('authToken') !== $request->input('auth_token'))
          throw InvalidAuthTokenException::different();

  so a form without it gets HTTP 403 "The provided auth token for the request
  is different from the session auth token" -- which is what a phone saw after
  scanning the QR code. @csrf is a different token for a different purpose and
  does not satisfy this check.

  It also PULLS authToken from the session, so the value is single-use: a
  second submit of the same page fails by design, which is the replay
  protection working rather than a bug.
--}}
<div class="actions">
<form method="post" action="{{ route('passport.device.authorizations.deny') }}" style="flex:1">
@csrf
@method('DELETE')
<input type="hidden" name="auth_token" value="{{ $authToken }}">
<button type="submit" class="btn deny">Deny</button>
</form>
<form method="post" action="{{ route('passport.device.authorizations.approve') }}" style="flex:1">
@csrf
<input type="hidden" name="auth_token" value="{{ $authToken }}">
<button type="submit" class="btn approve">Authorize</button>
</form>
</div>

<p class="note">Only authorize devices you are holding right now.</p>
</div>
</body>
</html>
