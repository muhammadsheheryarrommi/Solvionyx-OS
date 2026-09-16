"""Speech output, and it is OPTIONAL BY CONSTRUCTION.

`import pyttsx3` at module scope took the entire voice agent down. pyttsx3
was not installed in the venv, so voice_agent.py failed at import, systemd
restarted it, and it failed again -- 385 times before anyone looked. The wake
word never had a chance to run, and the visible symptom was "saying 'Hey
Solvy' does nothing", which points at the microphone rather than at a missing
text-to-speech package.

A voice assistant that cannot SPEAK is degraded. One that cannot LISTEN is
broken. Speech is therefore best-effort: if pyttsx3 or its espeak backend is
missing, TTSEngine still constructs, speak() is a no-op, and available()
reports the truth so callers can fall back to a notification.
"""

from __future__ import annotations

import logging

logger = logging.getLogger(__name__)

try:
    import pyttsx3
    _IMPORT_ERROR: Exception | None = None
except Exception as exc:  # noqa: BLE001 -- pyttsx3 raises more than ImportError
    # when its backend is absent, and every one of them means the same thing.
    pyttsx3 = None
    _IMPORT_ERROR = exc


class TTSEngine:
    def __init__(self, rate: int = 175):
        self.engine = None
        if pyttsx3 is None:
            logger.warning("speech output unavailable: %s", _IMPORT_ERROR)
            return
        try:
            self.engine = pyttsx3.init()
            self.engine.setProperty("rate", rate)
        except Exception as exc:  # noqa: BLE001 -- espeak missing, no audio
            # sink, ALSA busy. Degrade, never crash the agent.
            logger.warning("speech output unavailable: %s", exc)
            self.engine = None

    def available(self) -> bool:
        return self.engine is not None

    def speak(self, text: str) -> bool:
        """True if it was actually spoken. Callers use the return value to
        decide whether the reply still needs to be shown some other way."""
        if self.engine is None:
            return False
        try:
            self.engine.say(text)
            self.engine.runAndWait()
            return True
        except Exception as exc:  # noqa: BLE001
            logger.warning("speech failed: %s", exc)
            return False
