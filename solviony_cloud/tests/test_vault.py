"""Tests for the Solviony Vault.

A round-trip test proves almost nothing about encryption. What matters is
what happens when things are WRONG: the wrong passphrase, a flipped bit, a
truncated file, a swapped nonce. AES-GCM is authenticated precisely so those
cases fail loudly instead of returning plausible-looking garbage, and these
tests hold it to that.
"""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.dirname(
    os.path.abspath(__file__)))))

from solviony_cloud import vault  # noqa: E402

# Test-only scrypt cost. The shipped parameters take ~0.1s per derivation,
# which would make this suite take minutes; the code path is identical.
FAST = dict(n=2 ** 12, r=8, p=1)


class TestRoundTrip(unittest.TestCase):
    def setUp(self):
        self.salt = vault.new_salt()
        self.key = vault.derive_key("correct horse battery staple", self.salt, **FAST)

    def test_contents_and_filename_survive(self):
        blob = vault.encrypt("tax-return-2026.pdf", b"secret contents", self.key, self.salt)
        name, data = vault.decrypt(blob, self.key)
        self.assertEqual(name, "tax-return-2026.pdf")
        self.assertEqual(data, b"secret contents")

    def test_the_ciphertext_reveals_neither_name_nor_contents(self):
        """A server that can read the filename learns most of what the file
        was going to tell it."""
        blob = vault.encrypt("tax-return-2026.pdf", b"secret contents", self.key, self.salt)
        self.assertNotIn(b"tax-return", blob)
        self.assertNotIn(b"secret contents", blob)

    def test_empty_and_large_files(self):
        for payload in (b"", b"x" * 2_000_000):
            blob = vault.encrypt("f.bin", payload, self.key, self.salt)
            self.assertEqual(vault.decrypt(blob, self.key)[1], payload)

    def test_unicode_filenames(self):
        blob = vault.encrypt("рахунок-2026.pdf", b"x", self.key, self.salt)
        self.assertEqual(vault.decrypt(blob, self.key)[0], "рахунок-2026.pdf")


class TestItFailsWhenItShould(unittest.TestCase):
    def setUp(self):
        self.salt = vault.new_salt()
        self.key = vault.derive_key("right", self.salt, **FAST)
        self.blob = vault.encrypt("a.txt", b"payload", self.key, self.salt)

    def test_wrong_passphrase_is_reported_as_such(self):
        wrong = vault.derive_key("wrong", self.salt, **FAST)
        with self.assertRaises(vault.WrongPassphrase):
            vault.decrypt(self.blob, wrong)

    def test_a_single_flipped_bit_in_the_ciphertext_is_caught(self):
        """AES-GCM authenticates. Tampering must fail, not decrypt to
        something subtly wrong."""
        for index in (len(vault.MAGIC) + 30, len(self.blob) - 5):
            broken = bytearray(self.blob)
            broken[index] ^= 0x01
            with self.assertRaises(vault.WrongPassphrase):
                vault.decrypt(bytes(broken), self.key)

    def test_truncation_is_caught(self):
        with self.assertRaises((vault.WrongPassphrase, vault.VaultError)):
            vault.decrypt(self.blob[:-1], self.key)

    def test_a_swapped_nonce_is_caught(self):
        other = vault.encrypt("b.txt", b"other", self.key, self.salt)
        head = len(vault.MAGIC) + vault.SALT_BYTES
        frankenstein = (self.blob[:head]
                        + other[head:head + vault.NONCE_BYTES]
                        + self.blob[head + vault.NONCE_BYTES:])
        with self.assertRaises(vault.WrongPassphrase):
            vault.decrypt(frankenstein, self.key)

    def test_a_foreign_file_is_rejected_clearly(self):
        with self.assertRaises(vault.VaultError):
            vault.decrypt(b"just some bytes that are not a vault file", self.key)


class TestKeysAndNonces(unittest.TestCase):
    def test_the_same_passphrase_with_a_different_salt_gives_a_different_key(self):
        a = vault.derive_key("same", vault.new_salt(), **FAST)
        b = vault.derive_key("same", vault.new_salt(), **FAST)
        self.assertNotEqual(a, b)

    def test_the_same_passphrase_and_salt_reproduce_the_key(self):
        """Required, or a second device could never open the vault."""
        salt = vault.new_salt()
        self.assertEqual(vault.derive_key("same", salt, **FAST),
                         vault.derive_key("same", salt, **FAST))

    def test_every_file_gets_a_fresh_nonce(self):
        """Reusing a nonce with the same key breaks GCM catastrophically --
        not weakens, breaks."""
        salt = vault.new_salt()
        key = vault.derive_key("p", salt, **FAST)
        head = len(vault.MAGIC) + vault.SALT_BYTES
        nonces = {vault.encrypt("f", b"same bytes", key, salt)[head:head + vault.NONCE_BYTES]
                  for _ in range(200)}
        self.assertEqual(len(nonces), 200)

    def test_identical_plaintext_encrypts_differently_every_time(self):
        salt = vault.new_salt()
        key = vault.derive_key("p", salt, **FAST)
        first = vault.encrypt("f", b"identical", key, salt)
        second = vault.encrypt("f", b"identical", key, salt)
        self.assertNotEqual(first, second)

    def test_an_empty_passphrase_is_refused(self):
        with self.assertRaises(vault.VaultError):
            vault.derive_key("", vault.new_salt(), **FAST)


class TestMetadata(unittest.TestCase):
    def test_the_salt_round_trips_so_another_device_can_open_the_vault(self):
        salt = vault.new_salt()
        parsed = vault.read_metadata(vault.metadata(salt))
        self.assertEqual(parsed["salt"], salt)
        self.assertEqual(parsed["cipher"], "AES-256-GCM")

    def test_the_metadata_contains_no_key_material(self):
        salt = vault.new_salt()
        key = vault.derive_key("p", salt, **FAST)
        blob = vault.metadata(salt)
        self.assertNotIn(key, blob)
        self.assertNotIn(b"passphrase", blob.lower())

    def test_opaque_names_leak_nothing_and_do_not_collide(self):
        names = {vault.opaque_name("tax-return.pdf") for _ in range(500)}
        self.assertEqual(len(names), 500)
        self.assertNotIn("tax", " ".join(names))

    def test_salt_of_recovers_the_salt_from_a_file(self):
        salt = vault.new_salt()
        key = vault.derive_key("p", salt, **FAST)
        blob = vault.encrypt("f", b"x", key, salt)
        self.assertEqual(vault.salt_of(blob), salt)


if __name__ == "__main__":
    unittest.main(verbosity=2)
