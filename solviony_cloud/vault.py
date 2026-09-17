"""End-to-end encryption for Solviony Cloud: the Vault.

WHAT THIS ACTUALLY PROMISES, AND WHAT IT DOES NOT.

Files placed in the Vault are encrypted ON THIS MACHINE, with a key derived
from a passphrase that is never sent anywhere. Solviony Cloud stores and
serves ciphertext it cannot read. That is what "end-to-end" means here, and
it is a real guarantee rather than a marketing one: the server has no copy of
the key and no way to derive it.

The consequences are real too, and pretending otherwise would be dishonest:

  - LOSE THE PASSPHRASE AND THE DATA IS GONE. There is no reset, because a
    reset is exactly the back door this exists to remove.
  - No server-side thumbnails, previews or search for Vault files. The server
    cannot generate a preview of something it cannot decrypt.
  - No sharing of Vault files yet. Sharing encrypted data means exchanging
    keys with the recipient, which is a design of its own.

Which is why the Vault is a FOLDER, not a mode: the rest of the Drive keeps
working normally, and the user decides what is worth the trade.

CRYPTOGRAPHY

Nothing here is hand-rolled. AES-256-GCM through python3-cryptography's
AESGCM, which is authenticated -- a modified or truncated file fails to
decrypt rather than returning wrong plaintext. Keys come from scrypt, which is
memory-hard and therefore expensive to attack with hardware the way a plain
hash is not.

The container is self-describing so a file can be decrypted years later by
code that was not written yet:

    magic   b"SOLVAULT1"     9 bytes, also used as AEAD associated data
    salt    16 bytes          per vault, not secret
    nonce   12 bytes          per FILE, never reused with the same key
    body    AES-256-GCM(name-length || name || contents)

The original filename is inside the encrypted body on purpose. A server that
can read "tax-return-2026.pdf" learns most of what the file was going to tell
it, so the Vault uploads opaque names and recovers the real one on decrypt.
"""

from __future__ import annotations

import base64
import json
import os
import secrets
import struct

MAGIC = b"SOLVAULT1"
SALT_BYTES = 16
NONCE_BYTES = 12
KEY_BYTES = 32

# scrypt cost. n=2**15 with r=8 needs ~32 MB per derivation -- slow enough to
# make guessing expensive, fast enough that unlocking is not annoying
# (measured at roughly a tenth of a second on the target machine). Raising n
# later is safe: the parameters travel with the vault metadata, so old vaults
# keep opening.
SCRYPT_N = 2 ** 15
SCRYPT_R = 8
SCRYPT_P = 1

VAULT_FOLDER_NAME = "Vault"
METADATA_NAME = ".solviony-vault.json"


class VaultError(Exception):
    """Anything that stops a vault operation. The message reaches the user."""


class WrongPassphrase(VaultError):
    """Decryption failed authentication -- almost always the passphrase.

    Distinct from VaultError because the answer is different: retype it,
    rather than report a bug.
    """


def _aesgcm(key: bytes):
    try:
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    except ImportError as exc:  # pragma: no cover
        raise VaultError(
            "python3-cryptography is not installed; the Vault cannot run") from exc
    return AESGCM(key)


def new_salt() -> bytes:
    return secrets.token_bytes(SALT_BYTES)


def derive_key(passphrase: str, salt: bytes,
               n: int = SCRYPT_N, r: int = SCRYPT_R, p: int = SCRYPT_P) -> bytes:
    """Passphrase -> 32-byte key. Deliberately slow."""
    if not passphrase:
        raise VaultError("a passphrase is required")
    try:
        from cryptography.hazmat.primitives.kdf.scrypt import Scrypt
    except ImportError as exc:  # pragma: no cover
        raise VaultError(
            "python3-cryptography is not installed; the Vault cannot run") from exc
    return Scrypt(salt=salt, length=KEY_BYTES, n=n, r=r, p=p).derive(
        passphrase.encode("utf-8"))


def encrypt(name: str, plaintext: bytes, key: bytes, salt: bytes) -> bytes:
    """One self-contained encrypted file."""
    if len(key) != KEY_BYTES:
        raise VaultError("bad key length")
    name_bytes = name.encode("utf-8")
    if len(name_bytes) > 65535:
        raise VaultError("that filename is too long to store")

    # A FRESH NONCE PER FILE. Reusing one with the same key breaks GCM
    # catastrophically -- not "weakens", breaks.
    nonce = secrets.token_bytes(NONCE_BYTES)
    body = struct.pack(">H", len(name_bytes)) + name_bytes + plaintext
    sealed = _aesgcm(key).encrypt(nonce, body, MAGIC)
    return MAGIC + salt + nonce + sealed


def decrypt(blob: bytes, key: bytes) -> tuple[str, bytes]:
    """(original name, contents). Raises WrongPassphrase on bad key or tamper."""
    header = len(MAGIC) + SALT_BYTES + NONCE_BYTES
    if len(blob) < header + 16 or not blob.startswith(MAGIC):
        raise VaultError("this file was not written by the Solviony Vault")

    nonce = blob[len(MAGIC) + SALT_BYTES:header]
    try:
        body = _aesgcm(key).decrypt(nonce, blob[header:], MAGIC)
    except Exception as exc:  # noqa: BLE001 -- InvalidTag and friends
        # AESGCM authenticates, so this is either the wrong key or a file
        # that has been altered. Both mean "do not trust this".
        raise WrongPassphrase(
            "could not decrypt -- wrong passphrase, or the file has been "
            "altered since it was encrypted") from exc

    (name_len,) = struct.unpack(">H", body[:2])
    name = body[2:2 + name_len].decode("utf-8", "replace")
    return name, body[2 + name_len:]


def salt_of(blob: bytes) -> bytes:
    """The salt a file was written with, so another device can derive the key
    from the passphrase alone."""
    if not blob.startswith(MAGIC):
        raise VaultError("this file was not written by the Solviony Vault")
    return blob[len(MAGIC):len(MAGIC) + SALT_BYTES]


def opaque_name(seed: str | None = None) -> str:
    """The name the SERVER sees. Reveals nothing about the contents."""
    return f"{secrets.token_hex(16)}.svault"


def metadata(salt: bytes) -> bytes:
    """The vault descriptor uploaded alongside the files.

    The salt is NOT secret -- it exists to make precomputation useless, not to
    stay hidden -- and it has to be recoverable or the vault can never be
    opened from a second device. The passphrase is what is secret, and it is
    not here.
    """
    return json.dumps({
        "format": "solviony-vault-1",
        "kdf": "scrypt",
        "n": SCRYPT_N, "r": SCRYPT_R, "p": SCRYPT_P,
        "salt": base64.b64encode(salt).decode(),
        "cipher": "AES-256-GCM",
    }, indent=2).encode()


def read_metadata(blob: bytes) -> dict:
    try:
        data = json.loads(blob.decode())
    except (ValueError, UnicodeDecodeError) as exc:
        raise VaultError("the vault descriptor is unreadable") from exc
    if data.get("format") != "solviony-vault-1":
        raise VaultError(f"unsupported vault format: {data.get('format')!r}")
    data["salt"] = base64.b64decode(data["salt"])
    return data
