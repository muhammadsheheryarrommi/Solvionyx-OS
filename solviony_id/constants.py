"""All values here are verified against docs/integration-guide.md -- none of
this is guessed. CLIENT_ID is a public identifier, safe to ship in every
install; there is no client_secret constant anywhere in this package on
purpose (see the package __init__ docstring)."""

SERVER = "https://solviony.com"
CLOUD_SERVER = "https://cloud.solviony.com"

# The PUBLIC device-authorization client. Public is not a detail -- it is the
# whole reason the device grant is usable here: a distributed OS cannot hold a
# client_secret, because every install ships the same one and it is extractable
# from a file on disk in seconds.
#
# The previous client (a240a20e-...) was registered as CONFIDENTIAL. Its grant
# types were right and it was not revoked; it simply had a secret, so the very
# first poll came back
#     400 invalid_request -- hint: "Check the `client_secret` parameter"
# and sign-in died two seconds after showing the code. Replaced 2026-09-15 with
# a client created as `passport:client --device --public`; the old one is left
# in place and untouched.
CLIENT_ID = "a2c02e4d-277f-4e8d-af57-9f2e53a56ae2"

DEVICE_CODE_URL = f"{SERVER}/oauth/device/code"
TOKEN_URL = f"{SERVER}/oauth/token"
USER_URL = f"{SERVER}/api/user"

CLOUD_DEVICE_TOKEN_URL = f"{CLOUD_SERVER}/api/auth/device-token"
CLOUD_SYNC_REGISTER_URL = f"{CLOUD_SERVER}/api/sync/register"

# Solvy's first-party model endpoint. Called with the Sanctum bearer token
# that CLOUD_DEVICE_TOKEN_URL returns, so the OS never holds a model-provider
# key of its own -- shipping one in the image would put the same extractable
# credential on every install.
#
# NOT YET LIVE. Cloud currently exposes auth and sync only. Solvy treats a 404
# here as "this provider is unavailable" and falls through to a user-supplied
# OpenAI or Gemini key, so nothing breaks before the endpoint exists.
CLOUD_AI_CHAT_URL = f"{CLOUD_SERVER}/api/ai/chat"

DEVICE_GRANT_TYPE = "urn:ietf:params:oauth:grant-type:device_code"
REFRESH_GRANT_TYPE = "refresh_token"

PLATFORM = "solvionyx_os"

# Refresh a token this many seconds before it actually expires, so the
# background agent (see agent.py) never lets a UI-facing call hit an
# already-expired token.
REFRESH_MARGIN_SECONDS = 3600
