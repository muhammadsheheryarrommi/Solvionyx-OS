#!/usr/bin/env python3
"""Milestone 3, Task 3: always-on local wake-word + STT pipeline for Solvy.

Runs as a systemd --user unit (solvy-voice-agent.service) -- needs a real
PulseAudio/PipeWire session and microphone access, so it runs per logged-in
user exactly like solviony-id-agent and the update-agent, never as a system
service.

Pipeline, entirely local except the one explicit opt-in:
  1. Continuously read 80ms mic frames (openWakeWord's required chunk size).
  2. Run each frame through WakeWordEngine (openWakeWord, local ONNX model,
     no network calls -- see wakeword_engine.py's own docstring for the
     honest wake-phrase caveat).
  3. On detection: show a visible notification that the mic is live (the
     brief's own requirement -- applies whether STT ends up local or
     cloud, since the concern is "is the mic recording", not just "is this
     going to the cloud"), then record until VAD-detected silence or a
     hard timeout.
  4. Transcribe: local vosk by default. Only if SOLVY_CLOUD_STT=1 is set in
     /etc/solvionyx/voice.env does this fall through to Google's
     recognize_google() -- see stt_engine.py's module docstring.
  5. Send the transcribed text to ai_service.py's existing /query endpoint
     (a per-user Unix socket, see solvy_endpoint.py) -- reuses Milestone 3
     Task 2's LLM logic and
     conversation history verbatim rather than duplicating it here.
  6. Speak the reply via TTSEngine (pyttsx3, already existed).

Per Task 4's explicit rule (also true here, not just for text queries):
this process never executes LLM-generated shell commands. The only thing
done with the AI service's response text is display/speak it -- no
subprocess/os.system/eval call anywhere in this file touches response
content.
"""
from __future__ import annotations

import json
import logging
import os
import sys
import time
import urllib.error
import urllib.request

import numpy as np
import pyaudio

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from wakeword_engine import FRAME_SAMPLES, SAMPLE_RATE, WakeWordEngine, DEFAULT_WAKE_PHRASE_DISPLAY_NAME
from stt_engine import STTEngine, cloud_stt_enabled, transcribe_cloud
from tts_engine import TTSEngine

logging.basicConfig(level=logging.INFO, format="%(asctime)s - %(levelname)s - %(message)s")
logger = logging.getLogger(__name__)

# Solvy's local service moved from 127.0.0.1:8765 to a per-user Unix socket
# under $XDG_RUNTIME_DIR -- see solvy_endpoint.py. The voice agent is already
# a per-user unit, so it lands in the right session automatically.
sys.path.insert(0, "/opt/solvionyx-ai")
import solvy_endpoint

MAX_UTTERANCE_SECONDS = 12
SILENCE_TIMEOUT_SECONDS = 1.5
VAD_SPEECH_THRESHOLD = 0.5


def _notify(title: str, body: str, icon: str = "audio-input-microphone") -> None:
    """Best-effort -- a --user unit can start before a notification daemon
    is reachable (see solvionyx-update-agent.py's identical reasoning);
    never let this crash the pipeline."""
    try:
        import gi
        gi.require_version("Notify", "0.7")
        from gi.repository import Notify
        if not Notify.is_initted():
            Notify.init("Solvy Voice")
        Notify.Notification.new(title, body, icon).show()
    except Exception as exc:
        logger.warning(f"notification failed, continuing anyway: {exc}")


def _query_ai_service(prompt: str) -> str:
    try:
        result = solvy_endpoint.query(prompt)
        if result.get("status") == "success":
            return result.get("response", "")
        if result.get("reason") == "not_configured":
            # Spoken aloud, so keep it short and actionable.
            return ("Solvy isn't set up yet. Sign in with your Solviony ID "
                    "in the Welcome app to start using me.")
        return f"Sorry, I couldn't get an answer: {result.get('message', 'unknown error')}"
    except ConnectionError:
        return "Sorry, my AI service isn't running right now."
    except Exception as exc:
        return f"Sorry, something went wrong: {exc}"


class VoiceAgent:
    def __init__(self):
        self._audio = pyaudio.PyAudio()
        self._wakeword = WakeWordEngine()
        self._stt = STTEngine()
        self._tts = TTSEngine()
        self._use_cloud_stt = cloud_stt_enabled()
        if self._use_cloud_stt:
            logger.warning(
                "SOLVY_CLOUD_STT=1 -- speech after wake-word will be sent to "
                "Google for transcription. This is an explicit opt-in; unset "
                "it to keep all audio on-device."
            )

    def _open_stream(self):
        return self._audio.open(
            format=pyaudio.paInt16, channels=1, rate=SAMPLE_RATE,
            input=True, frames_per_buffer=FRAME_SAMPLES,
        )

    def _record_utterance(self, stream) -> bytes:
        from openwakeword.vad import VAD
        vad = VAD()
        chunks: list[bytes] = []
        start = time.monotonic()
        last_speech = start
        while True:
            now = time.monotonic()
            if now - start > MAX_UTTERANCE_SECONDS:
                break
            data = stream.read(FRAME_SAMPLES, exception_on_overflow=False)
            chunks.append(data)
            frame = np.frombuffer(data, dtype=np.int16)
            if vad.predict(frame) >= VAD_SPEECH_THRESHOLD:
                last_speech = now
            elif now - last_speech > SILENCE_TIMEOUT_SECONDS:
                break
        return b"".join(chunks)

    def _handle_wake(self, stream) -> None:
        _notify("Solvy", "Listening...")
        try:
            audio_bytes = self._record_utterance(stream)
        finally:
            # Always clear the "listening" state visibly, even if
            # recording raised -- an indicator that never turns off is
            # worse than no indicator.
            _notify("Solvy", "Done listening.")

        if self._use_cloud_stt:
            _notify("Solvy", "Sending to cloud speech recognition...", icon="network-transmit")
            text = transcribe_cloud(audio_bytes)
        else:
            text = self._stt.transcribe(audio_bytes)

        if not text.strip():
            logger.info("no speech recognized after wake")
            return

        logger.info(f"heard: {text!r}")
        reply = _query_ai_service(text)
        logger.info(f"reply: {reply!r}")
        self._tts.speak(reply)

    def run_forever(self) -> None:
        stream = self._open_stream()
        logger.info(
            f"Voice agent listening for wake phrase "
            f"({DEFAULT_WAKE_PHRASE_DISPLAY_NAME!r})..."
        )
        try:
            while True:
                data = stream.read(FRAME_SAMPLES, exception_on_overflow=False)
                frame = np.frombuffer(data, dtype=np.int16)
                if self._wakeword.is_wake_frame(frame):
                    self._wakeword.reset()
                    self._handle_wake(stream)
        finally:
            stream.stop_stream()
            stream.close()
            self._audio.terminate()


def main() -> int:
    agent = VoiceAgent()
    try:
        agent.run_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
