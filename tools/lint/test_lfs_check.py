"""Tests for lfs_check.py, run by check_all.sh through unittest discover."""

import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import lfs_check as lc

OID = "4d7a214614ab2935c943f9e0ff69d22eadbb8f32b1258daaa5e2ca24d17e2393"
POINTER = f"version https://git-lfs.github.com/spec/v1\noid sha256:{OID}\nsize 12345\n".encode()
GITLINK_COMMIT = "1" * 40
ATTRIBUTES = "*.png filter=lfs diff=lfs merge=lfs -text\n"
# Keeps the user's and the machine's git config out of the tests.
ISOLATED_GIT = {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}


class LfsCheckTest(unittest.TestCase):
    def setUp(self) -> None:
        env = mock.patch.dict(os.environ, ISOLATED_GIT)
        env.start()
        self.addCleanup(env.stop)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.repo = Path(self.tmp.name)
        lc.git(self.repo, ["init", "-q"])
        self.stage(".gitattributes", ATTRIBUTES.encode())

    def stage(self, path: str, content: bytes) -> None:
        """Writes content straight into the index, bypassing any filter."""
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)
        blob = lc.git(self.repo, ["hash-object", "-w", "--no-filters", "--stdin"], content).decode().strip()
        lc.git(self.repo, ["update-index", "--add", "--cacheinfo", f"100644,{blob},{path}"])

    def test_pointer_passes(self) -> None:
        self.stage("art/a.png", POINTER)
        self.assertEqual(lc.violations(self.repo), [])

    def test_raw_binary_fails(self) -> None:
        self.stage("art/a.png", b"\x89PNG raw")
        self.assertEqual(lc.violations(self.repo), ["art/a.png"])

    def test_raw_file_committed_before_tracking_fails(self) -> None:
        lc.git(self.repo, ["rm", "-q", "--cached", ".gitattributes"])
        self.stage("art/old.png", b"\x89PNG old")
        self.stage(".gitattributes", ATTRIBUTES.encode())
        self.assertEqual(lc.violations(self.repo), ["art/old.png"])

    def test_untracked_pattern_is_ignored(self) -> None:
        self.stage("tables/a.bin", b"\x00\x01")
        self.assertEqual(lc.violations(self.repo), [])

    def test_path_with_spaces_is_read(self) -> None:
        self.stage("art/my file.png", b"\x89PNG raw")
        self.assertEqual(lc.violations(self.repo), ["art/my file.png"])

    def test_submodule_is_skipped(self) -> None:
        lc.git(self.repo, ["update-index", "--add", "--cacheinfo", f"160000,{GITLINK_COMMIT},vendor/lib.png"])
        self.assertEqual(lc.violations(self.repo), [])

    def test_pointer_with_extension_line_passes(self) -> None:
        self.assertTrue(lc.is_pointer(POINTER.replace(b"oid", b"ext-0-foo sha256:" + OID.encode() + b"\noid", 1)))

    def test_first_line_alone_is_not_a_pointer(self) -> None:
        self.assertFalse(lc.is_pointer(b"version https://git-lfs.github.com/spec/v1\nnot a pointer\n"))

    def test_oversized_pointer_is_rejected(self) -> None:
        padding = b"x-pad " + b"a" * lc.POINTER_MAX_BYTES + b"\n"
        self.assertFalse(lc.is_pointer(POINTER + padding))


if __name__ == "__main__":
    unittest.main()
