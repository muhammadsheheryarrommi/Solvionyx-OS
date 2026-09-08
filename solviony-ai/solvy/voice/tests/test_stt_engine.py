#!/usr/bin/env python3
"""Tests for stt_engine.py. The local (vosk) path needs the real model
directory and real vosk package -- run inside the voice-agent venv or the
Lima build VM. Point VOSK_MODEL_PATH at a real extracted
vosk-model-small-en-us-0.15 directory before running (not bundled in this
repo -- see builder_v6_ultra.sh's download step).
"""
from __future__ import annotations

import os
import sys
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import stt_engine


class TestCloudSttEnabled(unittest.TestCase):
    def test_disabled_by_default(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertFalse(stt_engine.cloud_stt_enabled())

    def test_enabled_only_on_exact_string_1(self):
        with patch.dict(os.environ, {"SOLVY_CLOUD_STT": "1"}):
            self.assertTrue(stt_engine.cloud_stt_enabled())
        with patch.dict(os.environ, {"SOLVY_CLOUD_STT": "true"}):
            # Intentionally strict -- only "1" opts in, so a typo'd value
            # in /etc/solvionyx/voice.env fails closed (local), not open
            # (cloud), matching this OS's own privacy-first default.
            self.assertFalse(stt_engine.cloud_stt_enabled())


class TestSTTEngineInit(unittest.TestCase):
    def test_missing_model_path_raises_file_not_found(self):
        with self.assertRaises(FileNotFoundError):
            stt_engine.STTEngine(model_path="/nonexistent/path/to/model")


class TestTranscribeCloud(unittest.TestCase):
    """recognize_google() itself is mocked here -- this only tests that
    transcribe_cloud() builds a valid AudioFile from raw PCM and handles
    the documented exception types the way the old always-on implementation
    did, not that Google's API is reachable."""

    def _pcm_silence(self, seconds=1.0):
        return b"\x00\x00" * int(stt_engine.SAMPLE_RATE * seconds)

    def test_returns_empty_string_on_unknown_value_error(self):
        import speech_recognition as sr
        with patch.object(sr.Recognizer, "recognize_google", side_effect=sr.UnknownValueError()):
            result = stt_engine.transcribe_cloud(self._pcm_silence())
        self.assertEqual(result, "")

    def test_returns_empty_string_on_request_error(self):
        import speech_recognition as sr
        with patch.object(sr.Recognizer, "recognize_google", side_effect=sr.RequestError("no network")):
            result = stt_engine.transcribe_cloud(self._pcm_silence())
        self.assertEqual(result, "")

    def test_returns_recognized_text_on_success(self):
        with patch("speech_recognition.Recognizer.recognize_google", return_value="hello there"):
            result = stt_engine.transcribe_cloud(self._pcm_silence())
        self.assertEqual(result, "hello there")


if __name__ == "__main__":
    unittest.main(verbosity=2)
