#!/usr/bin/env python3
"""Mechanical checks for the review rubric.

docs/review-rubric.md ("The lint") lists the checks, what each flags, and
how the baseline works. Standard library only, so it runs anywhere python3
does.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BASELINE = Path(__file__).resolve().with_name("baseline.json")
BASELINE_IN_REPO = "tools/lint/baseline.json"
GROWTH_OPT_IN_ENV = "REVIEW_LINT_ALLOW_BASELINE_GROWTH"
SHOWN_ENTRIES = 20

ALLOWED_NUMBERS = {0, 1, 2, 0.5}
MAGIC_EXEMPT_DIRS = ("tests/",)
WINDOW = 6
DIGEST_CHARS = 12
KEY_CHARS = 72
TRIVIAL_LINES = {"pass", "else:", "return", "break", "continue", ")", "]", "}", "),", "],", "},"}
FLAG_RE = re.compile(r"^#+\s*(TODO|FIXME|XXX|BUG)\b", re.IGNORECASE)
FLAG_ISSUE_RE = re.compile(r"\((#\d+|roadmap:\s*[^)\s][^)]*)\)|https?://", re.IGNORECASE)
LINK_RE = re.compile(
    r"\(#\d+\)|\b(issue|bug|PR)\s*#\d+\b|https?://\S*(issues?|bugs?|pull|show_bug|tickets?)\b",
    re.IGNORECASE,
)
HACK_RE = re.compile(r"\b(hacks?|hacky|hacked|kludges?|kludgy|bodges?|bodged|band-?aids?)\b", re.IGNORECASE)
UPSTREAM_LINK_RE = re.compile(
    r"https?://(?!(www\.)?github\.com/xsoc/chiptune-forge\b)\S*(issues?|bugs?|pull|show_bug|tickets?)\b",
    re.IGNORECASE,
)
WORKAROUND_RE = re.compile(
    r"\b(works?[- ]?arounds?|worked around|working around|works? round|worked round|"
    r"upstream (bugs?|issues?)|(godot|engine|library|driver|browser) bugs?|"
    r"temporary (fix|workaround|solution)|temporarily|for now|until .{0,40}\bfixed)\b",
    re.IGNORECASE,
)
LIMITATION_RE = re.compile(r"\blimitations?\b", re.IGNORECASE)
CODE_COMMENT_RE = re.compile(
    r"^(if|elif|for|while|match|func)\b.*:$|^(else|pass)\s*:?$|^(var|const)\s+\w+\s*(:|=)|"
    r":=|^return(\s+\S*[\W\d]\S*)?$|^[A-Za-z_][\w.]*\(.*\)$"
)
PRAGMA_RE = re.compile(r"^#\s*(region\b|endregion\b|!)")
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


def number_value(text: str) -> float:
    digits = text.replace("_", "")
    if digits[:2].lower() in ("0x", "0b"):
        return int(digits, 0)
    return float(digits)


def check_magic(path: str, lines: list[LogicalLine]) -> list[Violation]:
    if path.startswith(MAGIC_EXEMPT_DIRS):
        return []
    found = []
    for ll in lines:
        if not ll.in_func or ll.tokens[0].text == "const":
            continue
        for tok in ll.tokens:
            if tok.kind == "num" and number_value(tok.text) not in ALLOWED_NUMBERS:
                found.append(Violation(
                    path, tok.line, "magic-number", f"{tok.text} | {ll.text[:KEY_CHARS]}",
                    f"inline number {tok.text}: name it as a constant",
                ))
    return found


def comment_body(text: str) -> str:
    """The comment without its leading hashes, so `## #12` reads as a link and `#` itself does not."""
    return text.lstrip("#")


def is_commented_code(text: str) -> bool:
    """A plain `#` comment that reads as a GDScript statement. `##` doc comments may show code examples."""
    return not text.startswith("##") and bool(CODE_COMMENT_RE.search(comment_body(text).strip()))


def check_comments(path: str, comments: list[Token]) -> list[Violation]:
    found = []
    for tok in comments:
        text = tok.text
        body = comment_body(text)
        if PRAGMA_RE.match(text):
            continue
        if HACK_RE.search(body):
            found.append(Violation(path, tok.line, "hack", text,
                                   "comment describes a hack: fix the root cause instead"))
        elif FLAG_RE.match(text):
            if not FLAG_ISSUE_RE.search(body):
                found.append(Violation(path, tok.line, "flag-issue", text,
                                       "flag must cite an issue or a roadmap item: TODO(#123) or TODO(roadmap: item)"))
        elif WORKAROUND_RE.search(body):
            if not UPSTREAM_LINK_RE.search(body):
                found.append(Violation(path, tok.line, "workaround-link", text,
                                       "a workaround is only for a bug outside this repo: link the upstream bug's URL"))
        elif LIMITATION_RE.search(body) and not LINK_RE.search(body):
            found.append(Violation(path, tok.line, "limitation-link", text,
                                   "limitation must link its issue or upstream bug: (#123) or an issue URL"))
        elif is_commented_code(text):
            found.append(Violation(path, tok.line, "commented-code", text,
                                   "commented-out code: delete it, git keeps the history"))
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
        violations += check_comments(path, comments)
    violations += check_duplicates(parsed)
    return sorted(violations, key=lambda v: (v.path, v.line, v.rule, v.key))


def count(violations: list[Violation]) -> Counter:
    return Counter((v.path, v.rule, v.key) for v in violations)


def parse_baseline(text: str | None) -> Counter:
    if not text:
        return Counter()
    data = json.loads(text)
    return Counter({
        (path, rule, key): n
        for path, rules in data["entries"].items()
        for rule, keys in rules.items()
        for key, n in keys.items()
    })


def load_baseline() -> Counter:
    return parse_baseline(BASELINE.read_text(encoding="utf-8") if BASELINE.exists() else None)


def baseline_at(ref: str) -> str | None:
    """The baseline file as committed at a git ref, or None if it has none."""
    out = subprocess.run(["git", "show", f"{ref}:{BASELINE_IN_REPO}"], cwd=ROOT, capture_output=True, text=True)
    return out.stdout if out.returncode == 0 else None


def growth(base: Counter, head: Counter) -> Counter:
    """Entries the head baseline has beyond the base: new keys or higher counts."""
    return +(head - base)


def check_growth(base: Counter, head: Counter, allowed: bool) -> tuple[bool, list[str]]:
    grown = growth(base, head)
    if not grown:
        return True, [f"baseline growth: none ({sum(head.values())} entries, base had {sum(base.values())})"]
    lines = [f"{path}: {rule}: +{n}: {key}" for (path, rule, key), n in sorted(grown.items())[:SHOWN_ENTRIES]]
    if len(grown) > SHOWN_ENTRIES:
        lines.append(f"... and {len(grown) - SHOWN_ENTRIES} more keys")
    total = sum(grown.values())
    if allowed:
        return True, lines + [f"baseline growth: {total} entries added, ALLOWED by the baseline-growth opt-in"]
    return False, lines + [
        f"baseline growth: {total} entries added to {BASELINE_IN_REPO}. Fix the violations instead,",
        "or, if the review agrees they are acceptable, add the baseline-growth label to the pull request.",
    ]


def accepted(new: list[Violation], spots: list[str]) -> Counter:
    """The new violations at the named path:line spots, ready to add to the baseline."""
    wanted = set(spots)
    unknown = wanted - {f"{v.path}:{v.line}" for v in new}
    if unknown:
        raise SystemExit(f"no new violation at: {', '.join(sorted(unknown))}")
    return count([v for v in new if f"{v.path}:{v.line}" in wanted])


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
    parser.add_argument("--accept-new", nargs="+", metavar="PATH:LINE", default=[],
                        help="with --update-baseline, also add the new violations at these spots")
    parser.add_argument("--check-growth", metavar="REF",
                        help=f"fail if the baseline has entries the one at REF lacks, unless {GROWTH_OPT_IN_ENV}=1")
    parser.add_argument("--all", action="store_true", help="list every violation, baselined or not")
    args = parser.parse_args(argv)

    if args.check_growth:
        ok, lines = check_growth(parse_baseline(baseline_at(args.check_growth)), load_baseline(),
                                 os.environ.get(GROWTH_OPT_IN_ENV) == "1")
        print("\n".join(lines))
        return 0 if ok else 1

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
        kept = Counter({k: min(n, baseline[k]) for k, n in current.items()}) + accepted(new, args.accept_new)
        save_baseline(kept)
        added = sum(kept.values()) - sum(baseline.values()) + sum(stale.values())
        print(f"baseline: {sum(kept.values())} entries ({sum(stale.values())} dropped, {added} added)")
        return 0 if added == len(new) else 1

    for v in new:
        print(f"{v.path}:{v.line}: {v.rule}: {v.message}")
    for (path, rule, key), n in sorted(stale.items()):
        print(f"{path}: {rule}: baseline entry no longer matches, fixed or edited ({n}x): {key[:KEY_CHARS]}")
    if stale:
        print("If those were fixed, run tools/lint/review_lint.py --update-baseline to shrink the baseline.")
    if new or stale:
        print(f"review lint: {len(new)} new violations, {sum(stale.values())} stale baseline entries")
        return 1
    print(f"review lint: clean ({sum(baseline.values())} baselined violations left to fix)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
