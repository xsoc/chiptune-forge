#!/usr/bin/env python3
"""Fails when a file that .gitattributes sends to Git LFS is not an LFS pointer.

Reads the git index, so it checks what is staged and committed. Files listed
in lfs_pre_existing.txt may stay out of LFS while their content is unchanged.
Standard library only.
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PRE_EXISTING = Path(__file__).resolve().with_name("lfs_pre_existing.txt")
POINTER_PREFIX = b"version https://git-lfs.github.com/spec/v1\n"
LFS_FILTER = "lfs"


def git(repo: Path, args: list[str], stdin: bytes = b"") -> bytes:
    return subprocess.run(
        ["git", "-C", str(repo), *args], input=stdin, capture_output=True, check=True
    ).stdout


def index_blobs(repo: Path) -> dict[str, str]:
    """Path to blob sha for every file in the index."""
    blobs: dict[str, str] = {}
    for record in git(repo, ["ls-files", "-s", "-z"]).split(b"\0"):
        if not record:
            continue
        meta, path = record.decode().split("\t", 1)
        blobs[path] = meta.split()[1]
    return blobs


def lfs_paths(repo: Path, paths: list[str]) -> list[str]:
    """The paths whose filter attribute is lfs."""
    if not paths:
        return []
    out = git(repo, ["check-attr", "-z", "--stdin", "filter"], "\0".join(paths).encode())
    fields = out.decode().split("\0")
    # -z output is path, attribute, value triples.
    return [fields[i] for i in range(0, len(fields) - 2, 3) if fields[i + 2] == LFS_FILTER]


def is_pointer(repo: Path, blob: str) -> bool:
    return git(repo, ["cat-file", "blob", blob]).startswith(POINTER_PREFIX)


def read_pre_existing(text: str) -> set[tuple[str, str]]:
    """(blob, path) pairs from lfs_pre_existing.txt; # lines are notes."""
    pairs: set[tuple[str, str]] = set()
    for line in text.splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            blob, path = line.split(" ", 1)
            pairs.add((blob, path))
    return pairs


def violations(repo: Path, allowed: set[tuple[str, str]]) -> list[str]:
    blobs = index_blobs(repo)
    return sorted(
        path
        for path in lfs_paths(repo, sorted(blobs))
        if (blobs[path], path) not in allowed and not is_pointer(repo, blobs[path])
    )


def main() -> int:
    bad = violations(ROOT, read_pre_existing(PRE_EXISTING.read_text()))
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
