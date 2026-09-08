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
SERVICE_PORT = int(os.getenv('SERVICE_PORT', '8765'))

OPENAI_MODEL = "gpt-4o-mini"
MAX_TOKENS = 1024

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
        if OPENAI_API_KEY:
            self.providers.append('openai')
        if GEMINI_API_KEY:
            self.providers.append('gemini')

        if not self.providers:
            logger.warning("No API keys configured. Service running in demo mode.")

        self.history = ConversationHistory()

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

    def process_query(self, prompt):
        """Process query with available provider. Already falls back on
        ANY failure (network, bad key, rate limit, malformed response --
        every path in query_openai() returns None on exception), not just
        on a missing key -- confirmed on inspection, not changed."""
        if not self.providers:
            return {"status": "error", "message": "No API keys configured"}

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

        return {"status": "error", "message": "All providers failed"}


class RequestHandler(BaseHTTPRequestHandler):
    """HTTP request handler for AI service"""

    ai_service = AIService()

    def log_message(self, format, *args):
        """Override to use logging"""
        logger.info(f"{self.address_string()} - {format % args}")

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
        else:
            self.send_response(404)
            self.end_headers()


def main():
    """Main service entry point"""
    logger.info("Starting Solvionyx AI Service...")
    logger.info(f"Service port: {SERVICE_PORT}")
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
        server = HTTPServer(('127.0.0.1', SERVICE_PORT), RequestHandler)
        logger.info(f"Service listening on http://127.0.0.1:{SERVICE_PORT}")
        logger.info("Service ready")
        server.serve_forever()
    except KeyboardInterrupt:
        logger.info("Service stopped by user")
    except Exception as e:
        logger.error(f"Service error: {e}")
        sys.exit(1)


if __name__ == '__main__':
    main()
