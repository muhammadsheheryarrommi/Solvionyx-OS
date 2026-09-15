"""All values here are verified against docs/integration-guide.md -- none of
this is guessed. CLIENT_ID is a public identifier, safe to ship in every
install; there is no client_secret constant anywhere in this package on
purpose (see the package __init__ docstring)."""

SERVER = "https://solviony.com"
CLOUD_SERVER = "https://cloud.solviony.com"

CLIENT_ID = "a240a20e-0c62-4798-adb3-4ccdaf5b6d36"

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
