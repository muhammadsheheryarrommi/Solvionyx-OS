"""Speech-to-text after wake-word trigger.

Milestone 3, Task 3: local STT (vosk) is the default and the only path
that runs unless the user explicitly opts in to cloud STT. Per the brief:
"This is a privacy-branded OS. Audio leaving the device by default is not
acceptable regardless of what is easier to implement."

The opt-in cloud path re-uses the exact recognize_google() call the old
implementation always used unconditionally -- the only change is that it is
now unreachable unless SOLVY_CLOUD_STT=1 is set in /etc/solvionyx/voice.env,
and voice_agent.py (the caller) is responsible for showing a visible
mic-is-live indicator whenever either path is actually recording, per the
brief's "with a visible indicator whenever the mic is live" requirement --
that indicator applies to local STT too, not just the cloud opt-in, since
the concern here is "is the mic live," not "is this going to the cloud."
"""
from __future__ import annotations

import io
import json
import logging
import os
import wave

import vosk

logger = logging.getLogger(__name__)

DEFAULT_MODEL_PATH = "/usr/share/solvionyx/voice-models/vosk-model-small-en-us-0.15"
SAMPLE_RATE = 16000

vosk.SetLogLevel(-1)  # vosk logs Kaldi internals to stderr by default at
                      # module-load volume; too noisy for this service's
                      # journal at its normal INFO level.


class STTEngine:
    def __init__(self, model_path: str = DEFAULT_MODEL_PATH):
        if not os.path.isdir(model_path):
            raise FileNotFoundError(
                f"vosk model not found at {model_path} -- see "
                "builder_v6_ultra.sh's voice-model install step"
            )
        self._model = vosk.Model(model_path)

    def transcribe(self, pcm_bytes: bytes) -> str:
        """pcm_bytes: raw 16-bit signed PCM, mono, at SAMPLE_RATE."""
        recognizer = vosk.KaldiRecognizer(self._model, SAMPLE_RATE)
        recognizer.AcceptWaveform(pcm_bytes)
        result = json.loads(recognizer.FinalResult())
        return result.get("text", "")


def cloud_stt_enabled() -> bool:
    return os.getenv("SOLVY_CLOUD_STT", "0") == "1"


def transcribe_cloud(pcm_bytes: bytes) -> str:
    """Opt-in only -- see module docstring. Never called unless
    cloud_stt_enabled() is True."""
    import speech_recognition as sr

    buf = io.BytesIO()
    with wave.open(buf, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(SAMPLE_RATE)
        wf.writeframes(pcm_bytes)
    buf.seek(0)

    recognizer = sr.Recognizer()
    with sr.AudioFile(buf) as source:
        audio = recognizer.record(source)
    try:
        return recognizer.recognize_google(audio)
    except sr.UnknownValueError:
        return ""
    except sr.RequestError as exc:
        logger.warning(f"cloud STT request failed: {exc}")
        return ""
