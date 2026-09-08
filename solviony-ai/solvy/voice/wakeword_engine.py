"""Local, on-device wake-word detection via openWakeWord.

Milestone 3, Task 3 -- marked "not negotiable" in the brief. The previous
implementation called speech_recognition's recognize_google() on every
listen cycle, meaning an always-on "Hey Solvy" would have streamed live
microphone audio to Google continuously. This replaces it with
openWakeWord, which runs a small local ONNX model (via onnxruntime) with
zero network calls -- confirmed by direct inspection of openwakeword's
Model class source: it never imports anything network-capable, only numpy
and onnxruntime.

Wake phrase, stated honestly rather than papered over: openWakeWord ships
pretrained models for a fixed set of phrases (alexa, hey_jarvis,
hey_mycroft, timer, weather) -- there is no pretrained "Hey Solvy" model.
Training a genuine custom wake word requires openWakeWord's own
synthetic-data pipeline (thousands of TTS-generated training clips plus a
training run), which is a separate, much larger effort than this pass and
was not attempted. This ships with "hey_jarvis" as the real detected
phrase -- DEFAULT_WAKE_PHRASE_DISPLAY_NAME exists specifically so every UI
surface (tray tooltip, onboarding text, Control Center) shows the *actual*
phrase rather than claiming "Hey Solvy" works when the underlying model
was never trained on it.
"""
from __future__ import annotations

import logging
from pathlib import Path

import numpy as np
from openwakeword import models as _PRETRAINED_MODELS
from openwakeword.model import Model

logger = logging.getLogger(__name__)

DEFAULT_MODEL_NAME = "hey_jarvis"
DEFAULT_WAKE_PHRASE_DISPLAY_NAME = "Hey Jarvis"

DETECTION_THRESHOLD = 0.5

# openWakeWord's required chunk size: 80ms of mono 16-bit PCM at 16kHz.
# Feeding any other size raises inside the model's own feature extractor,
# so this is documented here as the hard contract callers (voice_agent.py)
# must feed frames at.
FRAME_SAMPLES = 1280
SAMPLE_RATE = 16000


class WakeWordEngine:
    def __init__(self, model_name: str = DEFAULT_MODEL_NAME, threshold: float = DETECTION_THRESHOLD):
        if model_name not in _PRETRAINED_MODELS:
            raise ValueError(
                f"{model_name!r} is not a pretrained openWakeWord model. "
                f"Available: {sorted(_PRETRAINED_MODELS)}"
            )
        model_path = _PRETRAINED_MODELS[model_name]["model_path"]
        self._model = Model(wakeword_model_paths=[model_path])
        # Model.predict()'s return dict is keyed by the model file's own
        # stem (verified directly: loading hey_jarvis_v0.1.onnx produces
        # {"hey_jarvis_v0.1": <score>}), not by the name passed in here.
        self._model_key = Path(model_path).stem
        self._threshold = threshold

    def process_frame(self, frame: np.ndarray) -> float:
        """frame must be exactly FRAME_SAMPLES int16 samples at
        SAMPLE_RATE, mono. Returns this frame's confidence score
        (0.0-1.0ish) for the configured wake word -- callers compare
        against DETECTION_THRESHOLD themselves (see is_wake_frame) so they
        can log/tune the raw score if needed."""
        scores = self._model.predict(frame)
        return scores.get(self._model_key, 0.0)

    def is_wake_frame(self, frame: np.ndarray) -> bool:
        return self.process_frame(frame) >= self._threshold

    def reset(self) -> None:
        """Clears the model's internal prediction buffer -- call after a
        successful detection so the next utterance doesn't immediately
        re-trigger on residual state."""
        self._model.reset()
