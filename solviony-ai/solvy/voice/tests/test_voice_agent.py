#!/usr/bin/env python3
"""Tests for voice_agent.py's pure logic: talking to ai_service.py's
/query endpoint and the never-crash notification wrapper. Does not
exercise VoiceAgent itself (needs a real mic via pyaudio) -- that part was
verified by hand (see CLAUDE.md's Milestone 3 section). Run inside the
voice-agent venv or the Lima build VM.
"""
from __future__ import annotations

import json
import sys
import unittest
import urllib.error
from pathlib import Path
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import voice_agent


def _ok_response(body: dict):
    resp = MagicMock()
    resp.read.return_value = json.dumps(body).encode()
    resp.__enter__.return_value = resp
    resp.__exit__.return_value = False
    return resp


class TestQueryAiService(unittest.TestCase):
    def test_success_returns_response_text(self):
        with patch("urllib.request.urlopen", return_value=_ok_response(
            {"status": "success", "provider": "openai", "response": "hi there"}
        )):
            result = voice_agent._query_ai_service("hello")
        self.assertEqual(result, "hi there")

    def test_provider_error_returns_readable_message(self):
        with patch("urllib.request.urlopen", return_value=_ok_response(
            {"status": "error", "message": "All providers failed"}
        )):
            result = voice_agent._query_ai_service("hello")
        self.assertIn("All providers failed", result)

    def test_network_failure_returns_readable_message_not_an_exception(self):
        with patch("urllib.request.urlopen", side_effect=urllib.error.URLError("no route")):
            result = voice_agent._query_ai_service("hello")
        self.assertIn("isn't reachable", result)


class TestNotifyBestEffort(unittest.TestCase):
    def test_notify_never_raises_even_if_gi_import_fails(self):
        with patch.dict(sys.modules, {"gi": None}):
            # Should log a warning and return, not raise -- a --user unit
            # can start before a notification daemon exists (same
            # reasoning as solvionyx-update-agent.py).
            voice_agent._notify("title", "body")


if __name__ == "__main__":
    unittest.main(verbosity=2)
