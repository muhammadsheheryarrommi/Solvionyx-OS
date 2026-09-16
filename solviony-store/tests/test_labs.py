"""Tests for the Solviony Labs client and store panel.

Fixtures are copied from REAL 200 responses captured on 2026-09-16, not
imagined. The previous version of labs_client.py was written against guessed
field names and two of them were wrong; these tests exist so that cannot
happen quietly again.
"""

import json
import os
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import labs_client  # noqa: E402
import labs_panel   # noqa: E402


# Verbatim from GET /api/labs/apps
REAL_APP = {
    "id": 3, "slug": "solviony-hub", "title": "Solviony Hub",
    "tagline": "See What’s Next.", "category": "Entertainment",
    "type": "desktop_app", "icon_url": None, "version": "1.0.0",
    "price_cents": 0, "visibility": "public", "download_count": 0,
}

def page(data, next_url=None):
    return {"current_page": 1, "data": data, "last_page": 1,
            "next_page_url": next_url, "total": len(data)}


class TestListApps(unittest.TestCase):
    def test_the_catalogue_is_a_paginator_not_a_list(self):
        """Reading it as a list yields the paginator's own keys as apps."""
        with patch.object(labs_client, "_request", return_value=page([REAL_APP])):
            apps = labs_client.list_apps("tok")
        self.assertEqual([a["slug"] for a in apps], ["solviony-hub"])

    def test_pages_are_followed(self):
        pages = [page([REAL_APP], "https://solviony.com/api/labs/apps?page=2"),
                 page([dict(REAL_APP, id=4, slug="second")])]
        with patch.object(labs_client, "_request", side_effect=pages):
            apps = labs_client.list_apps("tok")
        self.assertEqual([a["id"] for a in apps], [3, 4])

    def test_an_unpaginated_list_is_tolerated(self):
        with patch.object(labs_client, "_request", return_value=[REAL_APP]):
            self.assertEqual(len(labs_client.list_apps("tok")), 1)


class TestEntitlements(unittest.TestCase):
    def test_a_bare_array_is_the_real_shape(self):
        """The endpoint returns []. The old code called .get() on it, which
        raises AttributeError -- it could never have worked against the real
        server, only against the imagined one."""
        with patch.object(labs_client, "_request", return_value=[]):
            self.assertEqual(labs_client.get_entitlements("tok"), set())

    def test_an_array_of_ids(self):
        with patch.object(labs_client, "_request", return_value=[3, 7]):
            self.assertEqual(labs_client.get_entitlements("tok"), {"3", "7"})

    def test_an_array_of_objects(self):
        with patch.object(labs_client, "_request",
                          return_value=[{"app_id": 3}, {"id": 9}]):
            self.assertEqual(labs_client.get_entitlements("tok"), {"3", "9"})


class TestDownload(unittest.TestCase):
    REAL = {"download_url": "https://solvionyhub.com", "expires_in": None,
            "package_format": "deb", "version": "1.0.0"}

    def test_the_real_download_shape(self):
        with patch.object(labs_client, "_request", return_value=self.REAL):
            info = labs_client.get_download("tok", 3)
        self.assertEqual(info["url"], "https://solvionyhub.com")
        self.assertEqual(info["package_format"], "deb")


class TestUpdateCheck(unittest.TestCase):
    def test_the_query_parameter_is_installed_version(self):
        """The controller reads query('installed_version', '0.0.0'). Sending
        `version` meant it always compared against 0.0.0 and always answered
        has_update: true -- a permanent, un-clearable update badge on every
        installed Labs app, from an endpoint returning a plausible 200."""
        seen = {}

        def fake(method, url, token, body=None):
            seen["url"] = url
            return {"has_update": False, "latest_version": "1.0.0"}

        with patch.object(labs_client, "_request", side_effect=fake):
            labs_client.check_update("tok", 3, "1.0.0")
        self.assertIn("installed_version=1.0.0", seen["url"])
        self.assertNotIn("version=1.0.0&", seen["url"].replace("installed_version", "X"))


class TestCardMapping(unittest.TestCase):
    def test_labs_fields_are_translated_for_the_store_card(self):
        """Labs says title/tagline; the store's AppCard reads name/summary."""
        card = labs_panel.to_card(REAL_APP, owned=False)
        self.assertEqual(card["name"], "Solviony Hub")
        self.assertEqual(card["summary"], REAL_APP["tagline"])
        self.assertTrue(card["labs"])
        self.assertFalse(card["labs_paid"])
        self.assertTrue(card["labs_owned"], "a free app is always 'owned'")
        self.assertEqual(card["labs_price"], "Free")

    def test_a_paid_app_shows_its_price(self):
        card = labs_panel.to_card(dict(REAL_APP, price_cents=1499), owned=False)
        self.assertEqual(card["labs_price"], "$14.99")
        self.assertTrue(card["labs_paid"])
        self.assertFalse(card["labs_owned"])


class TestAcquireSafety(unittest.TestCase):
    def test_a_web_page_is_opened_not_installed(self):
        """The one published app reports package_format 'deb' and a
        download_url of https://solvionyhub.com -- a website. Handing that to
        dpkg would be the bug this check exists to prevent."""
        card = labs_panel.to_card(REAL_APP, owned=True)
        with patch.object(labs_panel, "_token", return_value="tok"), \
             patch.object(labs_client, "get_download", return_value={
                 "url": "https://solvionyhub.com", "package_format": "deb",
                 "version": "1.0.0", "expires_in": None}), \
             patch.object(labs_panel.subprocess, "run") as run:
            result = labs_panel.acquire(card)
        self.assertEqual(result["outcome"], "opened")
        run.assert_not_called()

    def test_not_signed_in_asks_for_sign_in(self):
        card = labs_panel.to_card(REAL_APP, owned=True)
        with patch.object(labs_panel, "_token", return_value=None):
            self.assertEqual(labs_panel.acquire(card)["outcome"], "signin")

    def test_a_non_http_link_is_refused(self):
        card = labs_panel.to_card(REAL_APP, owned=True)
        with patch.object(labs_panel, "_token", return_value="tok"), \
             patch.object(labs_client, "get_download", return_value={
                 "url": "file:///etc/shadow", "package_format": "deb",
                 "version": "1", "expires_in": None}), \
             patch.object(labs_panel.subprocess, "run") as run:
            result = labs_panel.acquire(card)
        self.assertEqual(result["outcome"], "error")
        run.assert_not_called()

    def test_a_paid_unowned_app_goes_to_checkout_not_download(self):
        card = labs_panel.to_card(dict(REAL_APP, price_cents=500), owned=False)
        with patch.object(labs_panel, "_token", return_value="tok"), \
             patch.object(labs_client, "start_purchase",
                          return_value="https://checkout.stripe.com/x") as buy, \
             patch.object(labs_client, "get_download") as dl:
            result = labs_panel.acquire(card)
        self.assertEqual(result["outcome"], "purchase")
        buy.assert_called_once()
        dl.assert_not_called()


if __name__ == "__main__":
    unittest.main(verbosity=2)
