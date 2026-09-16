"""Tests for the Solviony Cloud client. No network: every response is a
fixture shaped like the real one observed on 2026-09-15.

Run: python3 test_client.py
"""

import json
import os
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.dirname(
    os.path.abspath(__file__)))))

from solviony_cloud.client import (  # noqa: E402
    CloudClient, CloudError, NotSignedIn, Entry,
)


def _file(uuid, name, size=10, folder_id=None):
    return {"uuid": uuid, "id": 1, "name": name, "size_bytes": size,
            "mime_type": "image/png", "folder_id": folder_id,
            "updated_at": "2026-09-15T00:00:00Z", "is_starred": False}


def _folder(fid, name, count=0):
    return {"uuid": f"u-{fid}", "id": fid, "name": name, "item_count": count,
            "size_bytes": 0, "parent_id": None,
            "updated_at": "2026-09-15T00:00:00Z", "is_starred": False}


def _page(files, next_url=None):
    """A Laravel paginator, which is what `files` actually is."""
    return {"current_page": 1, "data": files, "next_page_url": next_url,
            "per_page": 60, "total": len(files), "last_page": 1}


class _Client(CloudClient):
    """CloudClient with _request replaced by a scripted queue."""

    def __init__(self, responses):
        super().__init__(token_provider=lambda: "sanctum-token")
        self.responses = list(responses)
        self.calls = []

    def _request(self, method, path, *, params=None, body=None,
                 raw_response=False):
        self.calls.append((method, path, params, body))
        return self.responses.pop(0)


class TestListing(unittest.TestCase):
    def test_files_are_read_from_the_paginator_not_as_a_list(self):
        """`files` is a paginator object. Treating it as a list yields its
        own keys (current_page, data, ...) as if they were files, which
        presents as a drive full of nonsense or an empty one."""
        client = _Client([{
            "folders": [_folder(2, "Photos", 1)],
            "files": _page([_file("f1", "a.png")]),
            "breadcrumbs": [], "workspace": {"name": "Personal"},
        }])
        entries = client.list_folder()["entries"]
        self.assertEqual([e.name for e in entries], ["Photos", "a.png"])

    def test_follows_next_page_url_and_does_not_duplicate_folders(self):
        """Folders are not paginated. Re-reading them on every page is an
        easy way to show each folder N times."""
        client = _Client([
            {"folders": [_folder(2, "Photos")],
             "files": _page([_file("f1", "a.png")], next_url="?page=2"),
             "breadcrumbs": [], "workspace": {}},
            {"folders": [_folder(2, "Photos")],
             "files": _page([_file("f2", "b.png")]),
             "breadcrumbs": [], "workspace": {}},
        ])
        entries = client.list_folder()["entries"]
        self.assertEqual([e.name for e in entries], ["Photos", "a.png", "b.png"])
        self.assertEqual(sum(1 for e in entries if e.is_dir), 1)

    def test_navigation_passes_the_integer_id_not_the_uuid(self):
        """The server does Folder::find($folderId) -- a primary-key lookup.
        A uuid there silently returns the root listing instead of failing."""
        client = _Client([{"folders": [], "files": _page([]),
                           "breadcrumbs": [], "workspace": {}}])
        client.list_folder(folder_id=7)
        _, path, params, _ = client.calls[0]
        self.assertEqual(path, "/drive/listing")
        self.assertEqual(params["folder_id"], 7)

    def test_a_plain_list_of_files_is_tolerated(self):
        client = _Client([{"folders": [], "files": [_file("f1", "a.png")],
                           "breadcrumbs": [], "workspace": {}}])
        self.assertEqual(len(client.list_folder()["entries"]), 1)

    def test_runaway_pagination_raises_instead_of_hanging(self):
        forever = [{"folders": [], "files": _page([_file("f", "x")], "?page=9"),
                    "breadcrumbs": [], "workspace": {}} for _ in range(500)]
        with self.assertRaises(CloudError):
            _Client(forever).list_folder()


class TestOperationsUseTheUuid(unittest.TestCase):
    def test_rename_move_trash_are_routed_by_uuid(self):
        entry = Entry(uuid="abc-123", id=9, name="a.png", is_dir=False, size=1,
                      modified=None, mime=None, starred=False, raw={})
        client = _Client([{}, {}, {}])
        client.rename(entry, "b.png")
        client.move(entry, 4)
        client.trash(entry)
        self.assertEqual([c[1] for c in client.calls],
                         ["/files/abc-123/rename", "/files/abc-123/move",
                          "/files/abc-123"])

    def test_folders_and_files_use_different_move_keys(self):
        folder = Entry(uuid="u-2", id=2, name="Photos", is_dir=True, size=0,
                       modified=None, mime=None, starred=False, raw={})
        client = _Client([{}])
        client.move(folder, 5)
        self.assertEqual(client.calls[0][3], {"parent_id": 5})


class TestAuthErrors(unittest.TestCase):
    def test_no_token_raises_not_signed_in(self):
        client = CloudClient(token_provider=lambda: None)
        with self.assertRaises(NotSignedIn):
            client.list_folder()

    def test_a_broken_token_provider_is_not_signed_in_not_a_crash(self):
        def boom():
            raise RuntimeError("keyring is locked")
        with self.assertRaises(NotSignedIn):
            CloudClient(token_provider=boom).list_folder()

    def test_401_is_not_signed_in_so_the_ui_says_sign_in_not_retry(self):
        import urllib.error
        import io
        err = urllib.error.HTTPError("u", 401, "Unauthorized", {},
                                     io.BytesIO(b'{"message":"Unauthenticated."}'))
        with patch("urllib.request.urlopen", side_effect=err):
            with self.assertRaises(NotSignedIn):
                CloudClient(token_provider=lambda: "t").list_folder()

    def test_500_is_a_plain_cloud_error(self):
        import urllib.error
        import io
        err = urllib.error.HTTPError("u", 500, "Server Error", {},
                                     io.BytesIO(b"boom"))
        with patch("urllib.request.urlopen", side_effect=err):
            client = CloudClient(token_provider=lambda: "t")
            with self.assertRaises(CloudError) as ctx:
                client.list_folder()
            self.assertNotIsInstance(ctx.exception, NotSignedIn)


class TestEntry(unittest.TestCase):
    def test_sizes_render_for_humans(self):
        f = Entry("u", 1, "a", False, 1536, None, None, False, {})
        self.assertEqual(f.display_size, "1.5 KB")
        d = Entry("u", 1, "Photos", True, 0, None, None, False, {"item_count": 1})
        self.assertEqual(d.display_size, "1 item")
        d2 = Entry("u", 1, "Photos", True, 0, None, None, False, {"item_count": 3})
        self.assertEqual(d2.display_size, "3 items")


if __name__ == "__main__":
    unittest.main(verbosity=2)
