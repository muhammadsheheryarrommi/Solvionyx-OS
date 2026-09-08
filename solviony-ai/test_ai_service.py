#!/usr/bin/env python3
"""Tests for ai_service.py's Milestone 3, Task 2 changes: conversation
history, and that the OpenAI -> Gemini fallback genuinely triggers on a
failure, not just a missing key. Run with `python3 test_ai_service.py` or
any unittest/pytest runner. No real network calls -- urlopen is mocked.
"""
from __future__ import annotations

import json
import sys
import unittest
import urllib.error
from pathlib import Path
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import ai_service


def _ok_response(body: dict):
    resp = MagicMock()
    resp.read.return_value = json.dumps(body).encode()
    resp.__enter__.return_value = resp
    resp.__exit__.return_value = False
    return resp


class TestConversationHistory(unittest.TestCase):
    def test_openai_messages_start_with_system_prompt(self):
        history = ai_service.ConversationHistory()
        messages = history.as_openai_messages()
        self.assertEqual(messages[0]["role"], "system")
        self.assertIn("Solvionyx OS", messages[0]["content"])

    def test_turns_appear_in_order_as_user_then_assistant(self):
        history = ai_service.ConversationHistory()
        history.add("hello", "hi there")
        messages = history.as_openai_messages()
        self.assertEqual(messages[1], {"role": "user", "content": "hello"})
        self.assertEqual(messages[2], {"role": "assistant", "content": "hi there"})

    def test_history_is_bounded(self):
        history = ai_service.ConversationHistory(max_turns=2)
        history.add("one", "1")
        history.add("two", "2")
        history.add("three", "3")
        messages = history.as_openai_messages()
        # system + 2 turns * 2 messages = 5, not 7 -- "one" evicted
        self.assertEqual(len(messages), 5)
        self.assertNotIn({"role": "user", "content": "one"}, messages)
        self.assertIn({"role": "user", "content": "three"}, messages)

    def test_gemini_contents_use_model_role_not_assistant(self):
        history = ai_service.ConversationHistory()
        history.add("hello", "hi there")
        contents = history.as_gemini_contents()
        roles = [c["role"] for c in contents]
        self.assertIn("model", roles)
        self.assertNotIn("assistant", roles)


class TestFallback(unittest.TestCase):
    """The actual behavior under test: process_query() must try Gemini
    when OpenAI FAILS (not just when its key is absent)."""

    def setUp(self):
        ai_service.OPENAI_API_KEY = "sk-fake"
        ai_service.GEMINI_API_KEY = "gk-fake"

    def test_falls_back_to_gemini_on_openai_network_error(self):
        service = ai_service.AIService()

        def fake_urlopen(req, timeout=10):
            if "openai.com" in req.full_url:
                raise urllib.error.URLError("no route")
            return _ok_response({"candidates": [{"content": {"parts": [{"text": "hi from gemini"}]}}]})

        with patch("ai_service.urlopen", side_effect=fake_urlopen):
            result = service.process_query("hello")

        self.assertEqual(result["status"], "success")
        self.assertEqual(result["provider"], "gemini")

    def test_succeeds_on_openai_without_touching_gemini(self):
        service = ai_service.AIService()
        calls = []

        def fake_urlopen(req, timeout=10):
            calls.append(req.full_url)
            return _ok_response({"choices": [{"message": {"content": "hi from openai"}}]})

        with patch("ai_service.urlopen", side_effect=fake_urlopen):
            result = service.process_query("hello")

        self.assertEqual(result["provider"], "openai")
        self.assertTrue(all("gemini" not in c for c in calls))

    def test_successful_reply_is_recorded_in_history(self):
        service = ai_service.AIService()
        with patch("ai_service.urlopen",
                    return_value=_ok_response({"choices": [{"message": {"content": "hi"}}]})):
            service.process_query("hello")
        messages = service.history.as_openai_messages()
        self.assertIn({"role": "user", "content": "hello"}, messages)
        self.assertIn({"role": "assistant", "content": "hi"}, messages)

    def test_no_providers_configured_returns_error_without_any_call(self):
        ai_service.OPENAI_API_KEY = ""
        ai_service.GEMINI_API_KEY = ""
        service = ai_service.AIService()
        with patch("ai_service.urlopen", side_effect=AssertionError("must not call out")):
            result = service.process_query("hello")
        self.assertEqual(result["status"], "error")


class TestNetworkCheckIsNotThirdParty(unittest.TestCase):
    def test_network_check_url_is_solviony_not_google(self):
        self.assertIn("solviony.com", ai_service.NETWORK_CHECK_URL)
        self.assertNotIn("google.com", ai_service.NETWORK_CHECK_URL)


class TestModelAndTokenUpdates(unittest.TestCase):
    def test_model_is_not_the_old_gpt_3_5(self):
        self.assertNotEqual(ai_service.OPENAI_MODEL, "gpt-3.5-turbo")

    def test_max_tokens_raised_above_the_old_150(self):
        self.assertGreater(ai_service.MAX_TOKENS, 150)


if __name__ == "__main__":
    unittest.main(verbosity=2)
