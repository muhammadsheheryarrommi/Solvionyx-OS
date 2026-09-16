"""Audible and visual feedback, so "did it hear me?" is never a guess.

A wake word with no acknowledgement is indistinguishable from a wake word
that is not working -- which is precisely how this assistant felt while it
was silently listening for the wrong phrase. Every assistant people already
use answers the same way: a short rising tone the instant it wakes, a falling
one when it stops listening.

The tones are SYNTHESISED, not shipped as audio files. A generated sine pair
is a few lines of numpy, needs no asset in the package, cannot be the wrong
sample rate for the device, and cannot go missing. They are written once to
the user's runtime directory and replayed from there.

Playback is fire-and-forget through aplay: the chime must not delay the
microphone reopening, and a machine with no working audio sink must degrade
to silence rather than blocking the wake loop.
"""

from __future__ import annotations

import logging
import os
import shutil
import struct
import subprocess
import wave

logger = logging.getLogger(__name__)

SAMPLE_RATE = 16000

# Rising = "I'm listening", falling = "I've stopped". Two short notes rather
# than one, because a single beep reads as an error sound.
WAKE_TONES = ((660, 0.09), (880, 0.12))
DONE_TONES = ((880, 0.08), (587, 0.11))
BUSY_TONES = ((740, 0.06),)

_VOLUME = 0.22          # quiet enough to sit under speech, loud enough to hear


def _runtime_dir() -> str:
    base = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
    path = os.path.join(base, "solvy")
    os.makedirs(path, exist_ok=True)
    return path


def _render(tones, path: str) -> str:
    """Write a small WAV of the given (frequency, seconds) pairs."""
    import math

    frames = bytearray()
    for freq, seconds in tones:
        count = int(SAMPLE_RATE * seconds)
        for i in range(count):
            # A short linear fade at each end. Without it the abrupt start and
            # stop of a sine produces an audible click, which sounds like a
            # fault rather than a chime.
            fade = min(1.0, i / 240, (count - i) / 240)
            value = math.sin(2 * math.pi * freq * i / SAMPLE_RATE)
            frames += struct.pack("<h", int(value * fade * _VOLUME * 32767))

    with wave.open(path, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(SAMPLE_RATE)
        out.writeframes(bytes(frames))
    return path


def _ensure(name: str, tones) -> str | None:
    path = os.path.join(_runtime_dir(), f"{name}.wav")
    if os.path.exists(path) and os.path.getsize(path) > 44:
        return path
    try:
        return _render(tones, path)
    except OSError as exc:
        logger.debug("could not render %s chime: %s", name, exc)
        return None


def _play(path: str | None) -> None:
    if not path or not shutil.which("aplay"):
        return
    try:
        # Popen, not run: the wake loop must get back to the microphone
        # immediately. stdin is closed so aplay can never wait on it.
        subprocess.Popen(["aplay", "-q", path],
                         stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL,
                         start_new_session=True)
    except Exception as exc:  # noqa: BLE001 -- no sink, device busy: silence
        # is an acceptable outcome here, a crashed wake loop is not.
        logger.debug("chime playback failed: %s", exc)


def wake() -> None:
    """The user has been heard. Play this BEFORE anything slow."""
    _play(_ensure("wake", WAKE_TONES))


def done() -> None:
    """Listening has stopped."""
    _play(_ensure("done", DONE_TONES))


def busy() -> None:
    """Working on it -- used when a reply will take a noticeable moment."""
    _play(_ensure("busy", BUSY_TONES))
