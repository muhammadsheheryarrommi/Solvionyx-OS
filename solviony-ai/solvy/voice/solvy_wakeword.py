"""Wake-word detection for the phrases people were actually told to say:
"Hey Solvy" and "Solvy".

WHY NOT openWakeWord. It detects only the phrases it ships pretrained models
for -- alexa, hey_jarvis, hey_mycroft, timer, weather. There is no "Hey
Solvy" model and there cannot be one without running openWakeWord's synthetic
training pipeline. So the shipped assistant listened for "Hey Jarvis" while
every surface in the product said "Hey Solvy". That is not a tuning problem,
it is the wrong phrase.

WHAT THIS DOES INSTEAD. vosk is already installed for speech-to-text, with a
model already on disk, and it accepts a RESTRICTED GRAMMAR: a fixed list of
phrases it is allowed to output. Constrained to the wake phrases plus
vosk's "[unk]" catch-all, it is small, fast, fully local, and recognises the
real phrase. The same component now does both jobs instead of carrying a
second neural model to recognise a word nobody says.

Grammar mode is a real vosk feature (KaldiRecognizer's third argument), not a
trick: the decoder is built over just these words, so it cannot emit anything
else and short utterances resolve quickly.

Kept deliberately compatible with the old engine's interface -- SAMPLE_RATE,
FRAME_SAMPLES, is_wake_frame(), reset() -- so voice_agent.py's loop did not
have to be rewritten around it.
"""

from __future__ import annotations

import json
import logging
import os

logger = logging.getLogger(__name__)

SAMPLE_RATE = 16000

# vosk is happy with any chunk size; 1280 samples (80 ms) is kept from the
# openWakeWord contract so the agent's capture loop is unchanged.
FRAME_SAMPLES = 1280

DEFAULT_WAKE_PHRASE_DISPLAY_NAME = "Hey Solvy"

# Both phrasings the product promises. "solvy" alone is included because
# people drop the "hey" constantly, and a wake word that only works in its
# formal form feels broken.
WAKE_PHRASES = ("hey solvy", "solvy")

# Said quickly, "solvy" lands on the acoustic model as any of these. The
# vocabulary is tiny and closed, so accepting near misses costs a rare false
# wake -- and a false wake is a notification the user ignores, while a missed
# wake is a feature that "does not work".
WAKE_VARIANTS = (
    "hey solvy", "solvy",
    "hey sol vi", "sol vi", "solvie", "hey solvie",
    "salvi", "hey salvi", "solvay", "hey solvay",
)

MODEL_DIR = os.environ.get(
    "SOLVY_VOSK_MODEL",
    "/usr/share/solvionyx/voice-models/vosk-model-small-en-us-0.15")


class WakeWordUnavailable(Exception):
    """No model, or vosk missing. The agent reports this and exits rather
    than pretending to listen."""


class SolvyWakeWord:
    def __init__(self, model_dir: str = MODEL_DIR, phrases=WAKE_VARIANTS):
        try:
            import vosk
        except ImportError as exc:
            raise WakeWordUnavailable(f"vosk is not installed: {exc}") from exc

        if not os.path.isdir(model_dir):
            raise WakeWordUnavailable(f"no speech model at {model_dir}")

        vosk.SetLogLevel(-1)          # the decoder is chatty on stderr
        self._model = vosk.Model(model_dir)

        # The grammar. "[unk]" is vosk's own out-of-vocabulary token and MUST
        # be present: without it the decoder is forced to emit one of the wake
        # phrases for ANY audio, so every cough becomes a wake.
        grammar = json.dumps(list(phrases) + ["[unk]"])
        self._recognizer = vosk.KaldiRecognizer(self._model, SAMPLE_RATE, grammar)
        self._recognizer.SetWords(False)
        self._phrases = tuple(phrases)

    def _hit(self, text: str) -> bool:
        text = (text or "").strip().lower()
        if not text:
            return False
        return any(p in text for p in self._phrases)

    def is_wake_frame(self, frame) -> bool:
        """frame: int16 mono samples at SAMPLE_RATE (numpy array or bytes).

        Checks the partial result as well as the final one: waiting for
        AcceptWaveform to close an utterance adds most of a second of silence
        before the assistant reacts, which reads as unresponsive.
        """
        data = frame.tobytes() if hasattr(frame, "tobytes") else bytes(frame)

        if self._recognizer.AcceptWaveform(data):
            result = json.loads(self._recognizer.Result() or "{}")
            if self._hit(result.get("text", "")):
                self.reset()
                return True
            return False

        partial = json.loads(self._recognizer.PartialResult() or "{}")
        if self._hit(partial.get("partial", "")):
            self.reset()
            return True
        return False

    def reset(self) -> None:
        """Drop decoder state so the phrase that just woke us is not still
        sitting in the buffer to wake us again on the next frame."""
        try:
            self._recognizer.Reset()
        except Exception:  # noqa: BLE001 -- older vosk builds lack Reset()
            import vosk
            grammar = json.dumps(list(self._phrases) + ["[unk]"])
            self._recognizer = vosk.KaldiRecognizer(self._model, SAMPLE_RATE, grammar)
            self._recognizer.SetWords(False)
