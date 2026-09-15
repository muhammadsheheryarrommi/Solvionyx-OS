#!/usr/bin/env python3
"""
Solvionyx AI Background Service
Minimal AI assistant service with OpenAI/Gemini support

Milestone 3, Task 2 changes from the original:
  - conversation history (there was none)
  - gpt-3.5-turbo -> gpt-4o-mini, max_tokens 150 -> 1024
  - network-readiness check no longer pings a third-party domain (google.com)
  - the assistant now knows it's running on Solvionyx OS
  - OpenAI -> Gemini fallback was already correct on inspection (query_openai
    catches every exception and returns None, and process_query() already
    falls through to Gemini on that None regardless of why it failed, not
    just when the key is absent) -- left as-is, not "fixed" for its own sake

Milestone 3, Task 1: runs as a dedicated system user now (see
solvionyx-ai.service and the useradd call in builder_v6_ultra.sh), so this
no longer writes its own log file -- a non-root user can't write to
/var/log by default, and StandardOutput=journal/StandardError=journal
(already set in the unit) makes a second, separately-permissioned log file
redundant anyway.
"""

import os
import sys
import json
import time
import logging
from collections import deque
import socket
import socketserver
from http.server import HTTPServer, BaseHTTPRequestHandler
from urllib.request import Request, urlopen
from urllib.error import URLError, HTTPError

logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s - %(levelname)s - %(message)s',
    handlers=[logging.StreamHandler()],
)
logger = logging.getLogger(__name__)

OPENAI_API_KEY = os.getenv('OPENAI_API_KEY', '')
GEMINI_API_KEY = os.getenv('GEMINI_API_KEY', '')

# Solviony Cloud's chat endpoint, shared with the rest of the Solviony ID
# client so there is one definition of where Cloud lives. Imported rather than
# duplicated; the literal is only a fallback for running this file outside the
# installed tree (a dev checkout, the unit tests).
try:
    sys.path.insert(0, "/usr/lib/solvionyx")
    from solviony_id.constants import CLOUD_AI_CHAT_URL as SOLVIONY_AI_URL
except Exception:
    SOLVIONY_AI_URL = "https://cloud.solviony.com/api/ai/chat"

OPENAI_MODEL = "gpt-4o-mini"
MAX_TOKENS = 1024

# A model call is slow but not unbounded. Without this the socket blocks on a
# hung provider and the tray sits there spinning with nothing to report.
REQUEST_TIMEOUT = 45


def _runtime_dir():
    """Mirrors solvy_endpoint.runtime_dir(); duplicated deliberately so the
    service has no import dependency on its own clients."""
    d = os.environ.get("XDG_RUNTIME_DIR")
    if d and os.path.isdir(d):
        return d
    fallback = f"/run/user/{os.getuid()}"
    if os.path.isdir(fallback):
        return fallback
    return "/tmp"

# Turns, not messages -- one turn is a user message plus the assistant's
# reply. Bounds both the token cost of every subsequent call and how much
# a single process holds in memory; unrelated to the *service* restarting
# (Restart=always in the unit), which naturally forgets history anyway --
# there is deliberately no persistence layer for this yet.
MAX_HISTORY_TURNS = 10

SYSTEM_PROMPT = (
    "You are Solvy, the built-in AI assistant for Solvionyx OS, a Debian-based "
    "Linux distribution made by Solviony Inc. You run locally as a background "
    "service on the user's own machine. Be concise and helpful. If asked what "
    "OS you're running on, say Solvionyx OS, not a generic answer."
)

# Solviony's own domain, not a third party -- this is a privacy-branded OS,
# and "is the network up" doesn't need to leak a request to Google to answer.
NETWORK_CHECK_URL = "https://solviony.com"


class ConversationHistory:
    """One shared history for the whole service. There is exactly one
    interactive user per machine in practice (CLI/GUI/tray/quick-dialog all
    talk to the same local service), so a single rolling history is the
    right level of complexity -- not a per-client session store this
    service has no way to identify clients for anyway."""

    def __init__(self, max_turns: int = MAX_HISTORY_TURNS):
        self._turns = deque(maxlen=max_turns)

    def add(self, prompt: str, reply: str) -> None:
        self._turns.append((prompt, reply))

    def as_openai_messages(self) -> list[dict]:
        messages = [{"role": "system", "content": SYSTEM_PROMPT}]
        for prompt, reply in self._turns:
            messages.append({"role": "user", "content": prompt})
            messages.append({"role": "assistant", "content": reply})
        return messages

    def as_gemini_contents(self) -> list[dict]:
        # Gemini has no separate "system" role in the contents array for
        # this API version -- prepended as the first user-authored turn
        # instead, which is Google's own documented workaround for models
        # that predate a dedicated system_instruction field.
        contents = [{"role": "user", "parts": [{"text": SYSTEM_PROMPT}]}]
        for prompt, reply in self._turns:
            contents.append({"role": "user", "parts": [{"text": prompt}]})
            contents.append({"role": "model", "parts": [{"text": reply}]})
        return contents


class AIService:
    """Minimal AI service handler"""

    def __init__(self):
        self.providers = []
        # Signed in to Solviony ID is enough on its own -- no key required.
        if self._solviony_available():
            self.providers.append('solviony')
        if OPENAI_API_KEY:
            self.providers.append('openai')
        if GEMINI_API_KEY:
            self.providers.append('gemini')

        if not self.providers:
            logger.warning(
                "Solvy is not configured: not signed in to Solviony ID and no "
                "OpenAI or Gemini key present. Queries will return a setup prompt.")

        self.history = ConversationHistory()

    @staticmethod
    def _solviony_available():
        """Is there a usable Solviony ID token for this user?

        Checked per process rather than cached forever: the service is a
        per-user unit, so it restarts with the session, and a sign-in during
        the session is picked up by process_query()'s own re-check below.
        """
        try:
            from solviony_id.session import Session
            return bool(Session().token())
        except Exception:
            return False

    def refresh_providers(self):
        """Re-evaluate Solviony ID, so signing in mid-session starts working
        without the user having to restart anything."""
        signed_in = self._solviony_available()
        if signed_in and 'solviony' not in self.providers:
            self.providers.insert(0, 'solviony')
            logger.info("Solviony ID sign-in detected; using Solviony Cloud")
        elif not signed_in and 'solviony' in self.providers:
            self.providers.remove('solviony')
            logger.info("Solviony ID signed out; falling back to local keys")

    def query_openai(self, prompt):
        """Query OpenAI API"""
        try:
            messages = self.history.as_openai_messages()
            messages.append({"role": "user", "content": prompt})
            data = json.dumps({
                "model": OPENAI_MODEL,
                "messages": messages,
                "max_tokens": MAX_TOKENS,
            }).encode('utf-8')

            req = Request(
                'https://api.openai.com/v1/chat/completions',
                data=data,
                headers={
                    'Authorization': f'Bearer {OPENAI_API_KEY}',
                    'Content-Type': 'application/json'
                }
            )

            with urlopen(req, timeout=15) as response:
                result = json.loads(response.read().decode('utf-8'))
                return result['choices'][0]['message']['content']

        except (URLError, HTTPError) as e:
            logger.error(f"OpenAI API error: {e}")
            return None
        except Exception as e:
            logger.error(f"OpenAI unexpected error: {e}")
            return None

    def query_gemini(self, prompt):
        """Query Google Gemini API"""
        try:
            contents = self.history.as_gemini_contents()
            contents.append({"role": "user", "parts": [{"text": prompt}]})
            data = json.dumps({"contents": contents}).encode('utf-8')

            url = f'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key={GEMINI_API_KEY}'

            req = Request(
                url,
                data=data,
                headers={'Content-Type': 'application/json'}
            )

            with urlopen(req, timeout=30) as response:
                response_text = response.read().decode('utf-8')
                logger.info(f"Gemini raw response: {response_text[:200]}")
                result = json.loads(response_text)

                if 'candidates' in result and len(result['candidates']) > 0:
                    candidate = result['candidates'][0]
                    if 'content' in candidate and 'parts' in candidate['content']:
                        return candidate['content']['parts'][0]['text']

                logger.error(f"Unexpected Gemini response format: {result}")
                return None

        except HTTPError as e:
            error_body = e.read().decode('utf-8')
            logger.error(f"Gemini HTTP error {e.code}: {error_body}")
            return None
        except URLError as e:
            logger.error(f"Gemini network error: {e}")
            return None
        except Exception as e:
            logger.error(f"Gemini unexpected error: {e}")
            return None

    def query_solviony(self, prompt):
        """Ask Solviony Cloud, authenticated as the signed-in user.

        This is the default path. The OS deliberately holds no model-provider
        key of its own: one shipped in the image would be the same extractable
        credential on every install, with an unbounded bill attached. Instead
        the request carries the Sanctum token that solviony_id already obtains
        through the device flow and keeps in the user's keyring.

        The endpoint is not live yet -- Cloud exposes auth and sync only -- so
        anything other than a usable 200 returns None and process_query()
        falls through to a user-supplied key. That makes this safe to ship
        before the server side exists.
        """
        try:
            from solviony_id.session import Session
            token = Session().token()
        except Exception as e:
            logger.debug(f"Solviony ID unavailable: {e}")
            return None

        if not token:
            return None

        try:
            messages = self.history.as_openai_messages()
            messages.append({"role": "user", "content": prompt})
            payload = json.dumps({
                "messages": messages,
                "max_tokens": MAX_TOKENS,
                "platform": "solvionyx_os",
            }).encode()
            req = Request(
                SOLVIONY_AI_URL,
                data=payload,
                headers={
                    "Authorization": f"Bearer {token}",
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                },
                method="POST",
            )
            with urlopen(req, timeout=REQUEST_TIMEOUT) as r:
                body = json.loads(r.read().decode())
            # Accept either a bare string or an OpenAI-shaped reply, so the
            # exact response contract can still be settled server-side.
            if isinstance(body.get("response"), str):
                return body["response"]
            choices = body.get("choices") or []
            if choices:
                return choices[0].get("message", {}).get("content")
            logger.warning("Solviony Cloud returned no usable content")
            return None
        except HTTPError as e:
            if e.code == 404:
                logger.info("Solviony Cloud AI endpoint is not deployed yet")
            elif e.code in (401, 403):
                logger.warning("Solviony Cloud rejected the Solviony ID token")
            else:
                logger.warning(f"Solviony Cloud error: HTTP {e.code}")
            return None
        except Exception as e:
            logger.warning(f"Solviony Cloud unreachable: {e}")
            return None

    def process_query(self, prompt):
        """Process query with available provider. Already falls back on
        ANY failure (network, bad key, rate limit, malformed response --
        every path in query_openai() returns None on exception), not just
        on a missing key -- confirmed on inspection, not changed."""
        if not self.providers:
            return {
                "status": "error",
                "message": "Solvy is not set up yet. Sign in with Solviony ID, "
                           "or add your own API key in Settings.",
                "reason": "not_configured",
            }

        # Solviony Cloud first: it is the supported path, it needs no key from
        # the user, and it is the only one Solviony can meter or upgrade.
        if 'solviony' in self.providers:
            response = self.query_solviony(prompt)
            if response:
                self.history.add(prompt, response)
                return {"status": "success", "provider": "solviony", "response": response}

        if 'openai' in self.providers:
            response = self.query_openai(prompt)
            if response:
                self.history.add(prompt, response)
                return {"status": "success", "provider": "openai", "response": response}

        if 'gemini' in self.providers:
            response = self.query_gemini(prompt)
            if response:
                self.history.add(prompt, response)
                return {"status": "success", "provider": "gemini", "response": response}

        # Every provider declined. Say which situation this actually is --
        # "All providers failed" tells the user nothing they can act on, and
        # while the Cloud endpoint is still being built this is the path a
        # signed-in user hits every single time.
        if self.providers == ['solviony']:
            return {
                "status": "error",
                "reason": "cloud_unavailable",
                "message": "Solvy's cloud service could not be reached. "
                           "It may not be available in your region yet, or you "
                           "may be offline. You can add your own OpenAI or "
                           "Gemini key in Settings as an alternative.",
            }
        return {
            "status": "error",
            "reason": "all_failed",
            "message": "Solvy could not get an answer from any configured "
                       f"provider ({', '.join(self.providers)}). Check your "
                       "connection, then try again.",
        }


class RequestHandler(BaseHTTPRequestHandler):
    """HTTP request handler for AI service"""

    ai_service = AIService()

    # BaseHTTPRequestHandler.address_string() returns client_address[0]. On
    # AF_UNIX the client address is the empty string, so that indexes out of
    # range -- and it is reached from log_request(), which send_response()
    # calls BEFORE writing the status line. The exception escaped mid-response
    # and the client saw a truncated reply it could not parse.
    def address_string(self):
        return "unix"

    def log_message(self, format, *args):
        """Override to use logging"""
        try:
            logger.info(f"{self.address_string()} - {format % args}")
        except Exception:
            # Logging must never be able to break a response.
            pass

    def do_GET(self):
        """Handle GET requests"""
        if self.path == '/health':
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            response = {
                "status": "running",
                "providers": self.ai_service.providers
            }
            self.wfile.write(json.dumps(response).encode())
        else:
            self.send_response(404)
            self.end_headers()

    def do_POST(self):
        """Handle POST requests"""
        if self.path == '/query':
            try:
                content_length = int(self.headers['Content-Length'])
                post_data = self.rfile.read(content_length)
                request_data = json.loads(post_data.decode('utf-8'))

                prompt = request_data.get('prompt', '')
                if not prompt:
                    self.send_response(400)
                    self.send_header('Content-Type', 'application/json')
                    self.end_headers()
                    self.wfile.write(json.dumps({"error": "No prompt provided"}).encode())
                    return

                # Picks up a sign-in that happened after the service
                # started, so the user does not have to restart anything.
                self.ai_service.refresh_providers()
                result = self.ai_service.process_query(prompt)

                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(json.dumps(result).encode())

            except Exception as e:
                logger.error(f"Request processing error: {e}")
                self.send_response(500)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(json.dumps({"error": str(e)}).encode())
        elif self.path == '/status':
            # What is Solvy actually able to do right now? The tray, the
            # launcher and the Welcome card all need this to show an honest
            # state instead of pretending to be ready.
            self.ai_service.refresh_providers()
            providers = self.ai_service.providers
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            self.wfile.write(json.dumps({
                "status": "running",
                "configured": bool(providers),
                "providers": providers,
                "primary": providers[0] if providers else None,
            }).encode())
        else:
            self.send_response(404)
            self.end_headers()


class UnixHTTPServer(HTTPServer):
    """HTTPServer over an AF_UNIX socket in $XDG_RUNTIME_DIR.

    Replaces the old 127.0.0.1:8765 bind. Two reasons, both forced by making
    this a per-user service:

      * a fixed TCP port collides the moment two users are logged in at once;
      * an unauthenticated localhost port let ANY local user query the service.
        That was merely untidy while it held one machine-wide API key. Once it
        authenticates as the signed-in user it would mean user B spending user
        A's quota and reading user A's conversation history.

    $XDG_RUNTIME_DIR is already 0700 and per-user, so the isolation comes from
    the kernel rather than from an access check we would have to write and keep
    correct. The socket is created 0600 on top of that.
    """

    address_family = socket.AF_UNIX

    def __init__(self, path, handler_cls):
        self._path = path
        # A socket file survives a crash; binding onto a stale one fails.
        if os.path.exists(path):
            try:
                os.unlink(path)
            except OSError:
                pass
        super().__init__(path, handler_cls)
        os.chmod(path, 0o600)

    def server_bind(self):
        # HTTPServer.server_bind() calls getfqdn() on the address, which makes
        # no sense for a filesystem path.
        socketserver.TCPServer.server_bind(self)
        self.server_name = "localhost"
        self.server_port = 0

    def server_close(self):
        super().server_close()
        try:
            os.unlink(self._path)
        except OSError:
            pass


def main():
    """Main service entry point"""
    logger.info("Starting Solvionyx AI Service...")
    sock_path = os.path.join(_runtime_dir(), "solvionyx-ai.sock")
    logger.info(f"Socket: {sock_path}")
    logger.info(f"Configured providers: {RequestHandler.ai_service.providers}")

    # Wait for network (max 30 seconds)
    for i in range(30):
        try:
            with urlopen(NETWORK_CHECK_URL, timeout=2):
                logger.info("Network available")
                break
        except Exception:
            if i == 0:
                logger.info("Waiting for network...")
            time.sleep(1)
    else:
        logger.warning("Network not available, continuing anyway")

    try:
        server = UnixHTTPServer(sock_path, RequestHandler)
        logger.info(f"Service listening on {sock_path}")
        logger.info("Service ready")
        server.serve_forever()
    except KeyboardInterrupt:
        logger.info("Service stopped by user")
    except Exception as e:
        logger.error(f"Service error: {e}")
        sys.exit(1)


if __name__ == '__main__':
    main()
