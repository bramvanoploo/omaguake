#!/usr/bin/env python3
"""
Gate: no bare `Color` identifier in plugin QML. Qt 6.12's QtQuick.Color
shadows the qs.Commons Color singleton, so every use must be `Commons.Color.`
(see docs/omarchy-shell.md theme tokens). Neither `qmllint` nor the shell
surfaces this error at build time, so it is pinned here.
"""

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent

# `Color` as a standalone identifier: not after a dot (Commons.Color is fine),
# not part of a longer word (backgroundColor is fine). Line comments stripped.
BARE = re.compile(r'(?<![.\w])Color\b')


class TestColorQualified(unittest.TestCase):
    def test_no_bare_color_identifier(self):
        offenders = []
        for path in sorted(ROOT.glob("*.qml")):
            for num, line in enumerate(path.read_text().splitlines(), 1):
                code = line.split("//", 1)[0]
                if BARE.search(code):
                    offenders.append(f"{path.name}:{num}: {line.strip()}")
        self.assertEqual(offenders, [], "bare Color.* is shadowed by QtQuick in Qt 6.12:\n" + "\n".join(offenders))


if __name__ == "__main__":
    unittest.main()
