"""Tests for review_lint.py. Run: python3 -m unittest discover -s tools/lint"""

import sys
import unittest
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import review_lint as rl  # noqa: E402


def rules(src: str, path: str = "scripts/a.gd") -> list[tuple[int, str]]:
    return [(v.line, v.rule) for v in rl.collect([path], {path: src})]


class MagicNumberTest(unittest.TestCase):
    def test_number_in_function_body_is_flagged(self):
        self.assertEqual(rules("func f() -> int:\n\treturn 44100\n"), [(2, "magic-number")])

    def test_allowed_numbers_pass(self):
        self.assertEqual(rules("func f() -> float:\n\treturn 0 + 1 - 2 * 0.5 + 1.0 - 1\n"), [])

    def test_const_lines_and_class_level_declarations_pass(self):
        src = "const RATE := 44100\nvar gain := 0.8\n\nfunc f() -> int:\n\tconst N := 16\n\treturn N\n"
        self.assertEqual(rules(src), [])

    def test_default_argument_on_signature_passes(self):
        self.assertEqual(rules("func f(x := 16) -> int:\n\treturn x\n"), [])

    def test_numbers_in_strings_and_identifiers_pass(self):
        self.assertEqual(rules('func f() -> String:\n\tvar v3 := "track 12"\n\treturn v3\n'), [])

    def test_hex_and_multiline_literals_are_flagged(self):
        src = "func f() -> Array:\n\treturn [\n\t\t0x3F,\n\t]\n"
        self.assertEqual(rules(src), [(3, "magic-number")])

    def test_tests_are_exempt(self):
        self.assertEqual(rules("func t() -> void:\n\tassert(f() == 440)\n", "tests/test_a.gd"), [])

    def test_inner_class_methods_are_bodies(self):
        src = "class Inner:\n\tvar x := 5\n\tfunc f() -> int:\n\t\treturn 7\n"
        self.assertEqual(rules(src), [(4, "magic-number")])


class CommentTest(unittest.TestCase):
    def test_comment_inside_body_is_flagged(self):
        src = "func f() -> void:\n\t# this is why\n\tpass\n"
        self.assertEqual(rules(src), [(2, "comment")])

    def test_trailing_comment_inside_body_is_flagged(self):
        self.assertEqual(rules("func f() -> void:\n\tpass # because\n"), [(2, "comment")])

    def test_headers_outside_bodies_pass(self):
        src = "## Doc for the class.\nextends Node\n# Section\n\n## Doc.\nfunc f() -> void:\n\tpass\n"
        self.assertEqual(rules(src), [])

    def test_flag_with_issue_passes_and_without_fails(self):
        src = "func f() -> void:\n\t# TODO(#12): split\n\t# FIXME later\n\tpass\n"
        self.assertEqual(rules(src), [(3, "flag-issue")])

    def test_regions_pass(self):
        self.assertEqual(rules("func f() -> void:\n\t#region Setup\n\tpass\n\t#endregion\n"), [])

    def test_hash_inside_string_is_not_a_comment(self):
        self.assertEqual(rules('func f() -> String:\n\treturn "#fff"\n'), [])


class DuplicateTest(unittest.TestCase):
    BODY = "".join(f"\tvar v{i} := a + b * c - {i}\n" for i in range(rl.WINDOW))

    def test_repeated_block_across_files_is_flagged_once_per_copy(self):
        src = "const K := [0]\nfunc f(a, b, c) -> void:\n" + self.BODY
        found = rl.check_duplicates({
            "a.gd": rl.logical_lines(src)[0],
            "b.gd": rl.logical_lines(src.replace("func f", "func g"))[0],
        })
        self.assertEqual([(v.path, v.line) for v in found], [("a.gd", 3), ("b.gd", 3)])

    def test_overlapping_windows_merge_into_one_block(self):
        long_body = self.BODY + "\tvar extra := a\n"
        src = "func f(a, b, c) -> void:\n" + long_body + "\nfunc g(a, b, c) -> void:\n" + long_body
        found = rl.check_duplicates({"a.gd": rl.logical_lines(src)[0]})
        self.assertEqual(len(found), 2)
        self.assertIn(f"lines 2-{rl.WINDOW + 2}", found[0].message)

    def test_windows_do_not_span_functions(self):
        half = rl.WINDOW // 2
        a = "".join(f"\tvar a{i} := {i}\n" for i in range(half))
        b = "".join(f"\tvar b{i} := {i}\n" for i in range(rl.WINDOW - half))
        one = "func f() -> void:\n" + a + "func g() -> void:\n" + b
        two = "func h() -> void:\n" + a + "\tprint()\nfunc k() -> void:\n" + b
        found = rl.check_duplicates({"a.gd": rl.logical_lines(one)[0], "b.gd": rl.logical_lines(two)[0]})
        self.assertEqual(found, [])

    def test_short_repeats_pass(self):
        body = "".join(f"\tvar v{i} := {i}\n" for i in range(rl.WINDOW - 1))
        src = "func f() -> void:\n" + body + "func g() -> void:\n" + body
        self.assertEqual(rl.check_duplicates({"a.gd": rl.logical_lines(src)[0]}), [])


class BaselineTest(unittest.TestCase):
    def test_baseline_absorbs_known_and_reports_new_and_stale(self):
        v = rl.Violation("a.gd", 3, "comment", "# x", "")
        w = rl.Violation("a.gd", 9, "comment", "# y", "")
        baseline = Counter({("a.gd", "comment", "# x"): 1, ("a.gd", "comment", "# gone"): 1})
        new, stale = rl.compare([v, w], baseline)
        self.assertEqual(new, [w])
        self.assertEqual(stale, Counter({("a.gd", "comment", "# gone"): 1}))

    def test_baseline_ignores_line_moves_but_counts_copies(self):
        v = rl.Violation("a.gd", 3, "comment", "# x", "")
        moved = rl.Violation("a.gd", 30, "comment", "# x", "")
        new, stale = rl.compare([moved, v], Counter({("a.gd", "comment", "# x"): 1}))
        self.assertEqual(len(new), 1)
        self.assertFalse(stale)


if __name__ == "__main__":
    unittest.main()
