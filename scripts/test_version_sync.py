"""Pin the ConfigManager version seed default to the shipped manifest.json.

The QML seed default is what the settings UI shows before the manifest
FileView loads; if a release bumps one but not the other the UI briefly
shows two different versions side by side. qmltestrunner does no file
I/O, so this drift check lives on the Python side.
"""

import json
import os
import re
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, os.pardir)


class TestVersionSeedDrift(unittest.TestCase):
    def test_seed_default_matches_manifest(self):
        with open(os.path.join(ROOT, "manifest.json"), encoding="utf-8") as f:
            manifest = json.load(f)
        with open(os.path.join(ROOT, "ConfigManager.qml"), encoding="utf-8") as f:
            qml = f.read()
        m = re.search(r'property string version:\s*"([^"]+)"', qml)
        self.assertIsNotNone(m, "ConfigManager.qml must seed a version string")
        self.assertEqual(
            m.group(1),
            manifest["version"],
            "ConfigManager seed version must equal manifest.json version",
        )


if __name__ == "__main__":
    unittest.main()
