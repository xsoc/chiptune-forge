#!/usr/bin/env python3
"""Fails when a file that .gitattributes sends to Git LFS is not an LFS pointer.

Reads the git index, so it checks what is staged and committed. Standard
library only.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LFS_FILTER = "lfs"
GITLINK_MODE = "160000"
# git-lfs writes pointers under 1024 bytes, and readers reject larger ones.
POINTER_MAX_BYTES = 1024
POINTER_RE = re.compile(
    rb"version https://git-lfs\.github\.com/spec/v1\n"
    rb"(?:[a-z0-9.-]+ [^\n]*\n)*?"
    rb"oid sha256:[0-9a-f]{64}\n"
    rb"size [0-9]+\n"
    rb"(?:[a-z0-9.-]+ [^\n]*\n)*\Z"
)
# git check-attr -z prints each answer as three fields: path, attribute, value.
CHECK_ATTR_FIELDS = 3


def git(repo: Path, args: list[str], stdin: bytes = b"") -> bytes:
    return subprocess.run(
        ["git", "-C", str(repo), *args], input=stdin, capture_output=True, check=True
    ).stdout


def index_blobs(repo: Path) -> dict[str, list[str]]:
    """Path to the blob shas in the index (more than one during a conflict).

    Submodules (gitlinks) are left out: they point at commits, not blobs.
    """
    blobs: dict[str, list[str]] = {}
    for record in git(repo, ["ls-files", "-s", "-z"]).split(b"\0"):
        if not record:
            continue
        meta, path = record.decode().split("\t", 1)
        mode, blob = meta.split()[:2]
        if mode != GITLINK_MODE:
            blobs.setdefault(path, []).append(blob)
    return blobs


def lfs_paths(repo: Path, paths: list[str]) -> list[str]:
    """The paths whose filter attribute is lfs."""
    if not paths:
        return []
    out = git(repo, ["check-attr", "-z", "--stdin", "filter"], "\0".join(paths).encode())
    fields = out.decode().split("\0")
    answers = len(fields) // CHECK_ATTR_FIELDS
    return [
        fields[i * CHECK_ATTR_FIELDS]
        for i in range(answers)
        if fields[i * CHECK_ATTR_FIELDS + 2] == LFS_FILTER
    ]


def is_pointer(content: bytes) -> bool:
    return len(content) < POINTER_MAX_BYTES and POINTER_RE.match(content) is not None


def violations(repo: Path) -> list[str]:
    blobs = index_blobs(repo)
    return sorted(
        path
        for path in lfs_paths(repo, sorted(blobs))
        if not all(is_pointer(git(repo, ["cat-file", "blob", blob])) for blob in blobs[path])
    )


def main() -> int:
    bad = violations(ROOT)
    if not bad:
        print("lfs check: every LFS-tracked file is a pointer")
        return 0
    print("lfs check: these files must be committed through Git LFS:")
    for path in bad:
        print(f"  {path}")
    print("Install git-lfs (git lfs install), then: git add --renormalize <path>")
    return 1


if __name__ == "__main__":
    sys.exit(main())
