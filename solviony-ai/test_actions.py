"""Tests for Solvy's action layer. No network, no real launches.

The security-relevant cases are the point: a model that names a file:// URL,
a folder outside home, or an action that does not exist must be refused, not
accommodated.
"""

import os
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import actions  # noqa: E402


class TestParse(unittest.TestCase):
    def test_plain_conversation_is_not_an_action(self):
        self.assertIsNone(actions.parse_action("Sure, here's how you do that."))
        self.assertIsNone(actions.parse_action(""))

    def test_a_bare_directive_parses(self):
        self.assertEqual(
            actions.parse_action('{"solvy_action": "open_url", "args": {"url": "https://a.com"}}'),
            ("open_url", {"url": "https://a.com"}))

    def test_a_fenced_directive_still_parses(self):
        """Models wrap JSON in ``` fences unprompted; that must not break it."""
        text = 'Sure.\n```json\n{"solvy_action": "lock_screen", "args": {}}\n```'
        self.assertEqual(actions.parse_action(text), ("lock_screen", {}))

    def test_an_unknown_action_name_is_ignored_not_guessed(self):
        self.assertIsNone(actions.parse_action('{"solvy_action": "rm_rf", "args": {}}'))

    def test_malformed_json_is_ignored(self):
        self.assertIsNone(actions.parse_action('{"solvy_action": "open_url", '))


class TestUrlSafety(unittest.TestCase):
    def test_a_bare_domain_becomes_https(self):
        with patch.object(actions, "_run") as run:
            msg = actions.open_url("solviony.com")
        self.assertEqual(run.call_args[0][0], ["xdg-open", "https://solviony.com"])
        self.assertIn("solviony.com", msg)

    def test_file_urls_are_refused(self):
        """Otherwise "open this link" becomes "read any file on disk"."""
        with patch.object(actions, "_run") as run:
            with self.assertRaises(actions.ActionError):
                actions.open_url("file:///etc/shadow")
        run.assert_not_called()

    def test_javascript_and_data_urls_are_refused(self):
        for bad in ("javascript:alert(1)", "data:text/html,<script>"):
            with patch.object(actions, "_run") as run:
                with self.assertRaises(actions.ActionError):
                    actions.open_url(bad)
            run.assert_not_called()


class TestFolderConfinement(unittest.TestCase):
    def test_paths_outside_home_are_refused(self):
        for bad in ("/etc", "/", "/root", "~/../../etc"):
            with patch.object(actions, "_run") as run:
                with self.assertRaises(actions.ActionError):
                    actions.open_folder(bad)
            run.assert_not_called()

    def test_a_real_folder_inside_home_is_opened(self):
        with patch.object(actions, "_run") as run:
            actions.open_folder(os.path.expanduser("~"))
        self.assertEqual(run.call_args[0][0][0], "xdg-open")


class TestVolume(unittest.TestCase):
    def test_out_of_range_is_clamped_not_refused(self):
        with patch.object(actions, "shutil") as sh, patch.object(actions, "_run") as run:
            sh.which.side_effect = lambda n: "/usr/bin/wpctl" if n == "wpctl" else None
            self.assertIn("100%", actions.set_volume(500))
            self.assertIn("0%", actions.set_volume(-20))
        self.assertTrue(run.called)

    def test_nonsense_is_refused(self):
        with self.assertRaises(actions.ActionError):
            actions.set_volume("loud")


class TestExecute(unittest.TestCase):
    def test_execute_never_raises(self):
        """The message goes straight into the chat window."""
        with patch.dict(actions._HANDLERS,
                        {"open_url": lambda **k: (_ for _ in ()).throw(RuntimeError("boom"))}):
            ok, msg = actions.execute("open_url", {})
        self.assertFalse(ok)
        self.assertIn("couldn't", msg)

    def test_unknown_action_is_reported_not_run(self):
        ok, msg = actions.execute("definitely_not_real", {})
        self.assertFalse(ok)

    def test_every_advertised_name_has_a_handler(self):
        """A name the prompt advertises but the table lacks is a silent
        refusal, which is a confusing way to discover a typo."""
        self.assertEqual(set(actions.ACTION_NAMES), set(actions._HANDLERS))


if __name__ == "__main__":
    unittest.main(verbosity=2)
