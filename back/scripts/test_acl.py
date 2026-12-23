"""python3 -m unittest scripts/test_acl.py (из каталога back)."""

import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import acl


class AclTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name) / "acl"
        for name, value in (("DIRECTORY", self.directory),):
            patch = mock.patch.object(acl, name, value)
            patch.start()
            self.addCleanup(patch.stop)

    def rules(self):
        return (self.directory / "rules.conf").read_text()

    def run_acl(self, *arguments, reload=False):
        with mock.patch.object(acl, "reload_gateway", return_value=reload), mock.patch("builtins.print"):
            acl.main(list(arguments))

    def test_init_is_open_and_keeps_lists(self):
        self.run_acl("init")
        self.assertIn('"$acl_denied:0:$acl_allowed"', self.rules())
        self.run_acl("deny", "203.0.113.7")
        self.run_acl("init")
        self.assertIn("203.0.113.7/32 1;", self.rules())

    def test_network_is_normalized_and_removed(self):
        self.run_acl("deny", "198.51.100.9/24")
        self.run_acl("deny", "198.51.100.0/24")
        self.assertEqual(self.rules().count("198.51.100.0/24 1;"), 1)
        self.run_acl("remove", "deny", "198.51.100.0/24")
        self.assertNotIn("198.51.100.0", self.rules())

    def test_allow_only_requires_addresses(self):
        with self.assertRaises(acl.AclError):
            self.run_acl("mode", "allow-only")
        self.run_acl("allow", "192.0.2.10")
        self.run_acl("mode", "allow-only")
        self.assertIn('"$acl_denied:1:$acl_allowed"', self.rules())
        with self.assertRaises(acl.AclError):
            self.run_acl("remove", "allow", "192.0.2.10")

    def test_invalid_input_changes_nothing(self):
        self.run_acl("init")
        before = self.rules()
        for arguments in (
            ("deny", "127.0.0.1"),
            ("deny", "0.0.0.0/0"),
            ("deny", "1.2.3.4; return 200"),
            ("allow", "example.com"),
            ("mode", "off"),
            ("remove", "deny", "192.0.2.1"),
            ("unknown",),
        ):
            with self.subTest(arguments), self.assertRaises(acl.AclError):
                self.run_acl(*arguments)
        self.assertEqual(self.rules(), before)

    def test_rejected_rules_are_rolled_back(self):
        self.run_acl("init")
        with mock.patch.object(acl, "reload_gateway", side_effect=acl.AclError("nginx -t")):
            with self.assertRaises(acl.AclError):
                acl.main(["deny", "203.0.113.7"])
        self.assertEqual(json.loads((self.directory / "lists.json").read_text())["deny"], [])
        self.assertNotIn("203.0.113.7", self.rules())


if __name__ == "__main__":
    unittest.main()
