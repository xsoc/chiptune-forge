#!/usr/bin/env python3
"""Mechanical checks for the review rubric (docs/review-rubric.md).

Rules checked here:
  magic-number    rule 10: numeric literals inside function bodies must be
                  named constants. 0, 1, 2 and 0.5 are allowed, and so is
                  any literal on a `const` line. Tests are exempt, since
                  their literals are expected values.
  comment         rule 11: inside function bodies only flag comments are
                  allowed. Comments outside function bodies are headers.
  flag-issue      rule 12: a TODO/FIXME/HACK/XXX/BUG flag must cite an issue,
                  e.g. "# TODO(#42): ..." or a URL.
  duplicate       rule 6: the same run of WINDOW non-trivial code lines must
                  not appear twice (whitespace and comments ignored).

Existing violations are listed in baseline.json, keyed by content rather
than line number, so moving code does not disturb them. A violation not in
the baseline fails the run. A baseline entry that no longer matches also
fails the run, so the baseline only ever shrinks: rerun with
--update-baseline to drop fixed entries. --accept-new also adds the current
violations; use it only when the review agrees they are acceptable.

Standard library only, so it runs anywhere python3 does.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BASELINE = Path(__file__).resolve().with_name("baseline.json")

ALLOWED_NUMBERS = {"0", "1", "2", "0.0", "1.0", "2.0", "0.5", "0.", "1.", "2."}
MAGIC_EXEMPT_DIRS = ("tests/",)
WINDOW = 6
DIGEST_CHARS = 12
KEY_CHARS = 72
TRIVIAL_LINES = {"pass", "else:", "return", "break", "continue", ")", "]", "}", "),", "],", "},"}
FLAG_RE = re.compile(r"^#+\s*(TODO|FIXME|HACK|XXX|BUG)\b")
FLAG_ISSUE_RE = re.compile(r"\(#\d+\)|https?://")
PRAGMA_RE = re.compile(r"^#\s*(region\b|endregion\b|gdlint:|!)")
NUMBER_RE = re.compile(
    r"0[xX][0-9a-fA-F_]+|0[bB][01_]+|"
    r"(?:\d[\d_]*\.?[\d_]*|\.\d[\d_]*)(?:[eE][+-]?\d+)?"
)
IDENT_RE = re.compile(r"[A-Za-z_]\w*")
STRING_PREFIXES = "rR&^"


@dataclass
class Token:
    kind: str  # "num", "str", "comment", "ident", "op"
    text: str
    line: int


@dataclass
class LogicalLine:
    first: int
    indent: int
    tokens: list[Token]
    text: str
    in_func: bool = False


@dataclass(frozen=True)
class Violation:
    path: str
    line: int
    rule: str
    key: str
    message: str


def tokenize(src: str) -> list[Token]:
    tokens: list[Token] = []
    i, line, n = 0, 1, len(src)
    while i < n:
        c = src[i]
        if c == "\n":
            tokens.append(Token("op", "\n", line))
            line += 1
            i += 1
        elif c in " \t\r":
            i += 1
        elif c == "\\" and src.startswith("\\\n", i):
            line += 1
            i += 2
        elif c == "#":
            end = src.find("\n", i)
            end = n if end < 0 else end
            tokens.append(Token("comment", src[i:end].rstrip(), line))
            i = end
        elif c in "\"'" or (c in STRING_PREFIXES and i + 1 < n and src[i + 1] in "\"'"):
            start, start_line = i, line
            if c in STRING_PREFIXES:
                i += 1
            quote = src[i]
            delim = quote * 3 if src.startswith(quote * 3, i) else quote
            i += len(delim)
            while i < n and not src.startswith(delim, i):
                if src[i] == "\\" and c not in "rR":
                    i += 1
                elif src[i] == "\n":
                    line += 1
                i += 1
            i += len(delim)
            tokens.append(Token("str", src[start:i], start_line))
        elif c.isdigit() or (c == "." and i + 1 < n and src[i + 1].isdigit()):
            m = NUMBER_RE.match(src, i)
            tokens.append(Token("num", m.group(0), line))
            i = m.end()
        elif c.isalpha() or c == "_":
            m = IDENT_RE.match(src, i)
            tokens.append(Token("ident", m.group(0), line))
            i = m.end()
        else:
            tokens.append(Token("op", c, line))
            i += 1
    return tokens


def logical_lines(src: str) -> tuple[list[LogicalLine], list[Token]]:
    """Joins physical lines inside brackets, and marks function bodies."""
    physical = src.split("\n")
    lines: list[LogicalLine] = []
    comments: list[Token] = []
    current: list[Token] = []
    depth = 0
    for tok in tokenize(src):
        if tok.kind == "comment":
            comments.append(tok)
            continue
        if tok.text == "\n":
            if depth == 0 and current:
                raw = physical[current[0].line - 1]
                indent = len(raw) - len(raw.lstrip("\t "))
                text = " ".join(t.text for t in current)
                lines.append(LogicalLine(current[0].line, indent, current, text))
                current = []
            continue
        if tok.text in "([{":
            depth += 1
        elif tok.text in ")]}":
            depth = max(depth - 1, 0)
        current.append(tok)
    if current:
        raw = physical[current[0].line - 1]
        indent = len(raw) - len(raw.lstrip("\t "))
        lines.append(LogicalLine(current[0].line, indent, current, " ".join(t.text for t in current)))
    stack: list[tuple[int, str]] = []
    for ll in lines:
        while stack and stack[-1][0] >= ll.indent:
            stack.pop()
        ll.in_func = any(kind == "func" for _, kind in stack)
        words = [t.text for t in ll.tokens[:2]]
        if "func" in words and ll.tokens[0].text in ("func", "static"):
            stack.append((ll.indent, "func"))
        elif words[0] == "class":
            stack.append((ll.indent, "class"))
    return lines, comments


def body_ranges(lines: list[LogicalLine]) -> list[tuple[int, int, int]]:
    """(first line, last line, function indent) of every function body, so a
    comment counts as inside when it sits there indented deeper than `func`."""
    ranges = []
    for k, ll in enumerate(lines):
        if ll.in_func or not k + 1 < len(lines) or not lines[k + 1].in_func:
            continue
        end = next((m.first - 1 for m in lines[k + 1:] if m.indent <= ll.indent), sys.maxsize)
        ranges.append((ll.tokens[-1].line + 1, end, ll.indent))
    return ranges


def check_magic(path: str, lines: list[LogicalLine]) -> list[Violation]:
    if path.startswith(MAGIC_EXEMPT_DIRS):
        return []
    found = []
    for ll in lines:
        if not ll.in_func or ll.tokens[0].text == "const":
            continue
        for tok in ll.tokens:
            if tok.kind == "num" and tok.text.replace("_", "") not in ALLOWED_NUMBERS:
                found.append(Violation(
                    path, tok.line, "magic-number", f"{tok.text} | {ll.text[:KEY_CHARS]}",
                    f"inline number {tok.text}: name it as a constant",
                ))
    return found


def check_comments(path: str, src: str, lines: list[LogicalLine], comments: list[Token]) -> list[Violation]:
    physical = src.split("\n")
    ranges = body_ranges(lines)
    found = []
    for tok in comments:
        text = tok.text
        if PRAGMA_RE.match(text):
            continue
        if FLAG_RE.match(text):
            if not FLAG_ISSUE_RE.search(text):
                found.append(Violation(path, tok.line, "flag-issue", text,
                                       "flag comment must cite an issue: TODO(#123)"))
            continue
        raw = physical[tok.line - 1]
        column = len(raw) - len(raw.lstrip("\t "))
        if any(a <= tok.line <= b and column > indent for a, b, indent in ranges):
            found.append(Violation(path, tok.line, "comment", text,
                                   "comment inside a function: make the code say it, or use a flag"))
    return found


def significant_body_lines(path: str, lines: list[LogicalLine]) -> list[tuple[int, str]]:
    """Body lines worth comparing. A line outside a body becomes a unique marker,
    so no window spans two functions."""
    out = []
    for ll in lines:
        if not ll.in_func:
            out.append((ll.first, f"\0{path}:{ll.first}"))
        elif ll.text not in TRIVIAL_LINES:
            out.append((ll.first, ll.text))
    return out


def digest(text: str) -> str:
    return hashlib.sha1(text.encode()).hexdigest()[:DIGEST_CHARS]


def check_duplicates(files: dict[str, list[LogicalLine]]) -> list[Violation]:
    """Finds repeated windows, then merges overlapping ones into one block each."""
    sig = {path: significant_body_lines(path, lines) for path, lines in files.items()}
    places: dict[str, list[tuple[str, int]]] = defaultdict(list)
    for path, body in sig.items():
        for i in range(len(body) - WINDOW + 1):
            places[digest("\n".join(t for _, t in body[i:i + WINDOW]))].append((path, i))
    repeated: dict[str, list[tuple[int, str, int]]] = defaultdict(list)
    for spots in places.values():
        if len(spots) > 1:
            for k, (path, i) in enumerate(spots):
                other_path, other_i = spots[1] if k == 0 else spots[0]
                repeated[path].append((i, other_path, sig[other_path][other_i][0]))
    found = []
    for path, hits in repeated.items():
        body = sig[path]
        hits.sort()
        run_start, run_end, other = hits[0][0], hits[0][0], hits[0][1:]
        for i, *rest in hits[1:] + [(len(body) + WINDOW, "", 0)]:
            if i <= run_end + 1:
                run_end = max(run_end, i)
                continue
            block = body[run_start:run_end + WINDOW]
            found.append(Violation(
                path, block[0][0], "duplicate", digest("\n".join(t for _, t in block)),
                f"lines {block[0][0]}-{block[-1][0]} repeat {other[0]}:{other[1]}: extract a shared function",
            ))
            run_start, run_end, other = i, i, tuple(rest)
    return found


def gd_files() -> list[str]:
    out = subprocess.run(["git", "ls-files", "*.gd"], cwd=ROOT, capture_output=True, text=True, check=True)
    return sorted(p for p in out.stdout.splitlines() if (ROOT / p).exists())


def collect(paths: list[str], sources: dict[str, str] | None = None) -> list[Violation]:
    violations: list[Violation] = []
    parsed: dict[str, list[LogicalLine]] = {}
    for path in paths:
        src = sources[path] if sources is not None else (ROOT / path).read_text(encoding="utf-8")
        lines, comments = logical_lines(src)
        parsed[path] = lines
        violations += check_magic(path, lines)
        violations += check_comments(path, src, lines, comments)
    violations += check_duplicates(parsed)
    return sorted(violations, key=lambda v: (v.path, v.line, v.rule, v.key))


def count(violations: list[Violation]) -> Counter:
    return Counter((v.path, v.rule, v.key) for v in violations)


def load_baseline() -> Counter:
    if not BASELINE.exists():
        return Counter()
    data = json.loads(BASELINE.read_text(encoding="utf-8"))
    return Counter({
        (path, rule, key): n
        for path, rules in data["entries"].items()
        for rule, keys in rules.items()
        for key, n in keys.items()
    })


def save_baseline(counts: Counter) -> None:
    entries: dict = {}
    for (path, rule, key), n in sorted(counts.items()):
        if n > 0:
            entries.setdefault(path, {}).setdefault(rule, {})[key] = n
    BASELINE.write_text(json.dumps({"version": 1, "entries": entries}, indent=1, ensure_ascii=False) + "\n",
                        encoding="utf-8")


def compare(violations: list[Violation], baseline: Counter) -> tuple[list[Violation], Counter]:
    """Returns violations beyond the baseline, and baseline entries no longer found."""
    budget = Counter(baseline)
    new = []
    for v in violations:
        k = (v.path, v.rule, v.key)
        if budget[k] > 0:
            budget[k] -= 1
        else:
            new.append(v)
    return new, +budget


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--update-baseline", action="store_true", help="drop fixed entries from the baseline")
    parser.add_argument("--accept-new", action="store_true", help="with --update-baseline, also add new violations")
    parser.add_argument("--all", action="store_true", help="list every violation, baselined or not")
    args = parser.parse_args(argv)

    violations = collect(gd_files())
    baseline = load_baseline()
    new, stale = compare(violations, baseline)

    if args.all:
        for v in violations:
            print(f"{v.path}:{v.line}: {v.rule}: {v.message}")
        print(f"{len(violations)} violations in total")
        return 0
    if args.update_baseline:
        current = count(violations)
        kept = current if args.accept_new else Counter({k: min(n, baseline[k]) for k, n in current.items()})
        save_baseline(kept)
        print(f"baseline: {sum(kept.values())} entries ({sum(stale.values())} dropped"
              f"{f', {len(new)} added' if args.accept_new else ''})")
        return 0 if args.accept_new or not new else 1

    for v in new:
        print(f"{v.path}:{v.line}: {v.rule}: {v.message}")
    for (path, rule, key), n in sorted(stale.items()):
        print(f"{path}: {rule}: baseline entry fixed ({n}x): {key[:80]}")
    if stale:
        print("Some baselined violations are gone. Run tools/lint/review_lint.py --update-baseline to shrink it.")
    if new or stale:
        print(f"review lint: {len(new)} new violations, {sum(stale.values())} stale baseline entries")
        return 1
    print(f"review lint: clean ({sum(baseline.values())} baselined violations left to fix)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
