import unittest
from unittest.mock import patch

from ci_scope import platforms, choose


class Scope(unittest.TestCase):
    def test_diff(self):
        for paths, expected in [
            ([b"windows/tests/a", b"scripts/publish.ps1", b"prototypes/a"], (True, False)),
            ([b"macos/src/TeXeed.Mac/x.swift"], (False, True)),
            ([b"windows/a", b"macos/a"], (True, True)),
            ([b"windows/a", b"prompts/common/x.md"], (True, True)),
            ([b"shared/core/Models.cs"], (True, True)),
            ([b".github/workflows/build.yml"], (True, True)),
            ([b"new-directory/a"], (True, True)),
            ([], (True, True)),
        ]:
            with self.subTest(paths=paths):
                self.assertEqual(platforms(paths), expected)

    @patch("ci_scope.subprocess.run")
    def test_tags(self, ancestry):
        for platform in ("macos", "windows"):
            self.assertEqual(choose("push", f"refs/tags/{platform}-v0.7.178", ""),
                             (platform == "windows", platform == "macos"))
        self.assertEqual(ancestry.call_count, 2)
        for ref in ("refs/heads/main", "refs/tags/feature/x", "refs/tags/windows-vbad"):
            with self.assertRaises(ValueError):
                choose("push", ref, "")
        self.assertEqual(choose("workflow_dispatch", "refs/tags/macos-v1.0.0", ""), (True, True))


if __name__ == "__main__":
    unittest.main()
