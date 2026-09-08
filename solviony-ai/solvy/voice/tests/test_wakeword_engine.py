#!/usr/bin/env python3
"""Tests for wakeword_engine.py. Requires the real openwakeword/onnxruntime
packages (pip-installed into the voice-agent venv, not apt) -- run inside
that venv (/opt/solvionyx-ai/voice-venv/bin/python3) or the Lima build VM,
not on a bare macOS dev machine. Uses the real ONNX model and real
inference -- there is no meaningful way to mock a wake-word classifier and
still test anything real, so this hits the actual model with synthetic
(silence/noise) audio instead of live speech, matching how this was
verified by hand before being trusted (see CLAUDE.md's Milestone 3 section).
"""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import wakeword_engine


class TestWakeWordEngine(unittest.TestCase):
    def setUp(self):
        self.engine = wakeword_engine.WakeWordEngine()

    def test_unknown_model_name_raises(self):
        with self.assertRaises(ValueError):
            wakeword_engine.WakeWordEngine(model_name="not_a_real_model")

    def test_silence_does_not_trigger(self):
        silence = np.zeros(wakeword_engine.FRAME_SAMPLES, dtype=np.int16)
        self.assertFalse(self.engine.is_wake_frame(silence))

    def test_process_frame_returns_float_score(self):
        silence = np.zeros(wakeword_engine.FRAME_SAMPLES, dtype=np.int16)
        score = self.engine.process_frame(silence)
        self.assertIsInstance(score, float)
        self.assertGreaterEqual(score, 0.0)

    def test_reset_does_not_raise(self):
        self.engine.reset()

    def test_frame_samples_matches_openwakeword_contract(self):
        # 80ms at 16kHz -- if this ever drifts from what openWakeWord
        # actually requires, predict() itself will start raising, which is
        # a much less obvious failure than a wrong constant.
        self.assertEqual(wakeword_engine.FRAME_SAMPLES, 1280)
        self.assertEqual(wakeword_engine.SAMPLE_RATE, 16000)


if __name__ == "__main__":
    unittest.main(verbosity=2)
