{{--
  Device grant, step 1: the page a person lands on after scanning the QR code
  Solvionyx OS shows, or after typing solviony.com/oauth/device by hand.

  Passport's DeviceUserCodeController renders this only when no ?user_code=
  query parameter is present -- with one it redirects straight to the
  authorization page. So this form exists for the type-it-in path, and for the
  two redirects Passport sends back here: an unknown code (errors->user_code)
  and the outcome of an approve/deny (session status).

  This view had no binding at all before 2026-09-15:
  AppServiceProvider::boot() called Passport::authorizationView() but never
  Passport::deviceUserCodeView(), so the container could not resolve
  Laravel\Passport\Contracts\DeviceUserCodeViewResponse and every visit to
  /oauth/device returned HTTP 500. The device grant's machine half worked the
  whole time; its human half had never once rendered.
--}}
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Connect a device — Solviony ID</title>
<style>
*{box-sizing:border-box;margin:0;padding:0}
body{font-family:-apple-system,sans-serif;background:#0A0C14;color:#F0F2F8;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:20px}
.card{background:#111420;border:1px solid rgba(255,255,255,.07);border-radius:20px;padding:40px;max-width:420px;width:100%}
.logo{width:56px;height:56px;background:#1B74A8;border-radius:14px;display:flex;align-items:center;justify-content:center;margin:0 auto 20px}
h1{font-size:22px;font-weight:700;text-align:center;margin-bottom:8px}
.sub{font-size:14px;color:rgba(240,242,248,.5);text-align:center;margin-bottom:28px;line-height:1.5}
label{display:block;font-size:13px;color:rgba(240,242,248,.6);margin-bottom:8px}
input[type=text]{width:100%;padding:16px;border-radius:12px;border:1px solid rgba(255,255,255,.12);background:#161A28;color:#F0F2F8;font-size:22px;font-weight:600;letter-spacing:.32em;text-align:center;text-transform:uppercase;font-family:ui-monospace,SFMono-Regular,Menlo,monospace}
input[type=text]:focus{outline:none;border-color:#3E90BD}
.btn{width:100%;margin-top:20px;padding:14px;border-radius:12px;border:none;font-size:15px;font-weight:600;cursor:pointer;background:#3E90BD;color:#fff}
.err{background:rgba(224,80,58,.12);border:1px solid rgba(224,80,58,.35);color:#FFB4A6;border-radius:12px;padding:12px 14px;font-size:14px;margin-bottom:20px}
.ok{background:rgba(63,201,122,.12);border:1px solid rgba(63,201,122,.35);color:#9BE8BE;border-radius:12px;padding:12px 14px;font-size:14px;margin-bottom:20px}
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

@if (session('status') === 'authorization-approved')
  <h1>Device connected</h1>
  <p class="sub">You can go back to your device now — it is signing in.</p>
  <div class="ok">This device is now signed in to your Solviony account.</div>
@elseif (session('status') === 'authorization-denied')
  <h1>Request denied</h1>
  <p class="sub">Nothing was shared with that device.</p>
  <div class="err">The device was not given access to your account.</div>
@else
  <h1>Connect a device</h1>
  <p class="sub">Enter the code shown on your device to link it to your Solviony account.</p>
@endif

{{--
  THE FORM IS NOT SHOWN AFTER AN OUTCOME, and that is a bug fix rather than
  tidiness.

  Passport redirects here after approve/deny, with the result in the session.
  The first version rendered the success message AND the form underneath it,
  so the page said "Device connected" and then immediately asked for a code.
  Typing it produced "Incorrect code" every time -- correctly, because
  getDeviceCodeEntityByUserCode() filters on `whereNull('user_id')` and the
  code had just been consumed by the approval that succeeded.

  So a working sign-in looked like a failing one, three times in a row, while
  the OS had already received its token.
--}}
@if (session('status'))
  <p class="note">You can close this page.</p>
@else
  @error('user_code')
    <div class="err">{{ $message }}</div>
  @enderror

  <form method="get" action="{{ route('passport.device.authorizations.authorize') }}">
    <label for="user_code">Device code</label>
    <input id="user_code" name="user_code" type="text" maxlength="9" autocomplete="off"
           autocapitalize="characters" spellcheck="false" required autofocus
           value="{{ old('user_code') }}" placeholder="XXXXXXXX">
    <button type="submit" class="btn">Continue</button>
  </form>

  <p class="note">Secured by Solviony ID · OAuth 2.0 Device Authorization Grant</p>
@endif
</div>
</body>
</html>
