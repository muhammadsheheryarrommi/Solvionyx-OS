#!/usr/bin/env python3
"""Tests for labs_client.py -- run directly with `python3 test_labs_client.py`
or any unittest/pytest runner. No real network calls; every HTTP call is
mocked at urllib.request.urlopen, matching solviony_id's test style exactly.
"""
from __future__ import annotations

import json
import sys
import unittest
import urllib.error
from pathlib import Path
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import labs_client


def _ok_response(body: dict):
    resp = MagicMock()
    resp.read.return_value = json.dumps(body).encode()
    resp.__enter__.return_value = resp
    resp.__exit__.return_value = False
    return resp


def _http_error(status: int, body: dict):
    err = urllib.error.HTTPError(url="http://x", code=status, msg="err", hdrs=None, fp=None)
    err.read = MagicMock(return_value=json.dumps(body).encode())
    return err


class TestGetEntitlements(unittest.TestCase):
    def test_parses_entitled_app_ids(self):
        with patch("urllib.request.urlopen", return_value=_ok_response({"entitled_app_ids": ["1", "3"]})):
            self.assertEqual(labs_client.get_entitlements("tok"), {"1", "3"})

    def test_falls_back_to_data_key(self):
        with patch("urllib.request.urlopen", return_value=_ok_response({"data": [2, 5]})):
            self.assertEqual(labs_client.get_entitlements("tok"), {"2", "5"})

    def test_401_raises_not_authenticated(self):
        with patch("urllib.request.urlopen", side_effect=_http_error(401, {"message": "Unauthenticated."})):
            with self.assertRaises(labs_client.NotAuthenticated):
                labs_client.get_entitlements("bad-tok")

    def test_network_failure_raises_network_error(self):
        with patch("urllib.request.urlopen", side_effect=urllib.error.URLError("no route")):
            with self.assertRaises(labs_client.NetworkError):
                labs_client.get_entitlements("tok")


class TestStartPurchase(unittest.TestCase):
    def test_returns_checkout_url(self):
        with patch("urllib.request.urlopen", return_value=_ok_response({"checkout_url": "https://checkout.stripe.com/x"})):
            url = labs_client.start_purchase("tok", "3")
        self.assertEqual(url, "https://checkout.stripe.com/x")

    def test_missing_url_raises(self):
        with patch("urllib.request.urlopen", return_value=_ok_response({})):
            with self.assertRaises(labs_client.LabsClientError):
                labs_client.start_purchase("tok", "3")

    def test_stripe_not_configured_failure_is_graceful_not_a_hang(self):
        """Per the brief: purchase is expected to fail end-to-end right now
        since live Stripe keys aren't configured. This just needs to raise
        a normal, catchable error -- not hang, not crash uncaught."""
        with patch("urllib.request.urlopen", side_effect=_http_error(500, {"message": "Stripe not configured"})):
            with self.assertRaises(labs_client.LabsClientError) as ctx:
                labs_client.start_purchase("tok", "3")
        self.assertIn("Stripe not configured", str(ctx.exception))


class TestGetDownloadUrl(unittest.TestCase):
    def test_returns_download_url(self):
        with patch("urllib.request.urlopen", return_value=_ok_response({"download_url": "https://cdn.solviony.com/x.deb?sig=1"})):
            url = labs_client.get_download_url("tok", "3")
        self.assertEqual(url, "https://cdn.solviony.com/x.deb?sig=1")


if __name__ == "__main__":
    unittest.main(verbosity=2)
