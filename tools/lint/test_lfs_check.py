"""Tests for lfs_check.py. Run: python3 -m unittest discover -s tools/lint"""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import lfs_check as lc  # noqa: E402

POINTER = (
    b"version https://git-lfs.github.com/spec/v1\n"
    b"oid sha256:4d7a214614ab2935c943f9e0ff69d22eadbb8f32b1258daaa5e2ca24d17e2393\n"
    b"size 12345\n"
)
ATTRIBUTES = "*.png filter=lfs diff=lfs merge=lfs -text\n"


class LfsCheckTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self.tmp.name)
        lc.git(self.repo, ["init", "-q"])
        self.stage(".gitattributes", ATTRIBUTES.encode())

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def stage(self, path: str, content: bytes) -> str:
        """Writes content straight into the index, bypassing any filter."""
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)
        blob = lc.git(self.repo, ["hash-object", "-w", "--no-filters", "--stdin"], content).decode().strip()
        lc.git(self.repo, ["update-index", "--add", "--cacheinfo", f"100644,{blob},{path}"])
        return blob

    def test_pointer_passes(self) -> None:
        self.stage("art/a.png", POINTER)
        self.assertEqual(lc.violations(self.repo, set()), [])

    def test_raw_binary_fails(self) -> None:
        self.stage("art/a.png", b"\x89PNG raw")
        self.assertEqual(lc.violations(self.repo, set()), ["art/a.png"])

    def test_untracked_pattern_is_ignored(self) -> None:
        self.stage("tables/a.bin", b"\x00\x01")
        self.assertEqual(lc.violations(self.repo, set()), [])

    def test_unchanged_pre_existing_file_passes(self) -> None:
        blob = self.stage("art/old.png", b"\x89PNG old")
        self.assertEqual(lc.violations(self.repo, {(blob, "art/old.png")}), [])

    def test_changed_pre_existing_file_fails(self) -> None:
        old = lc.git(self.repo, ["hash-object", "--no-filters", "--stdin"], b"\x89PNG old").decode().strip()
        self.stage("art/old.png", b"\x89PNG new")
        self.assertEqual(lc.violations(self.repo, {(old, "art/old.png")}), ["art/old.png"])

    def test_pre_existing_blob_under_another_path_fails(self) -> None:
        blob = self.stage("art/copy.png", b"\x89PNG old")
        self.assertEqual(lc.violations(self.repo, {(blob, "art/old.png")}), ["art/copy.png"])

    def test_path_with_spaces_is_read(self) -> None:
        self.stage("art/my file.png", b"\x89PNG raw")
        self.assertEqual(lc.violations(self.repo, set()), ["art/my file.png"])

    def test_pre_existing_list_skips_notes_and_blanks(self) -> None:
        text = "# note\n\nabc art/a b.png\n"
        self.assertEqual(lc.read_pre_existing(text), {("abc", "art/a b.png")})


if __name__ == "__main__":
    unittest.main()
