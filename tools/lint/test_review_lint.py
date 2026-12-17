"""Tests for review_lint.py. Run: python3 -m unittest discover -s tools/lint"""

import io
import sys
import tempfile
import unittest
from collections import Counter
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import review_lint as rl  # noqa: E402

REAL_COLLECT = rl.collect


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

    def test_allowed_values_pass_in_any_spelling(self):
        self.assertEqual(rules("func f() -> int:\n\treturn 0x00 + 0b1 + 1_0 * 0\n"), [(2, "magic-number")])

    def test_tests_are_exempt(self):
        self.assertEqual(rules("func t() -> void:\n\tassert(f() == 440)\n", "tests/test_a.gd"), [])

    def test_inner_class_methods_are_bodies(self):
        src = "class Inner:\n\tvar x := 5\n\tfunc f() -> int:\n\t\treturn 7\n"
        self.assertEqual(rules(src), [(4, "magic-number")])


class CommentTest(unittest.TestCase):
    def test_explanatory_comments_pass_anywhere(self):
        src = "## Doc.\nextends Node\n# Section\nfunc f() -> void:\n\t# why the loop starts at one\n\tpass # end\n"
        self.assertEqual(rules(src), [])

    def test_workaround_without_link_fails_in_body_and_header(self):
        src = "## Works around the mixer clipping.\nfunc f() -> void:\n\t# workaround for the export\n\tpass\n"
        self.assertEqual(rules(src), [(1, "workaround-link"), (3, "workaround-link")])

    def test_each_workaround_word_needs_a_link(self):
        for words in ("work around", "work-around", "works round", "upstream bug", "Godot bug",
                      "temporary fix", "temporarily", "for now", "until Godot is fixed"):
            with self.subTest(words=words):
                self.assertEqual(rules(f"# {words} in the importer\nextends Node\n"), [(1, "workaround-link")])
        self.assertEqual(rules("# limitation of the importer\nextends Node\n"), [(1, "limitation-link")])

    def test_workaround_with_upstream_bug_url_passes(self):
        src = "# Works around https://github.com/godotengine/godot/issues/1 in the importer.\nextends Node\n"
        self.assertEqual(rules(src), [])

    def test_workaround_for_this_repos_own_issue_fails(self):
        src = ("# Workaround (#12): the importer drops loops.\n"
               "# Works around https://github.com/xsoc/chiptune-forge/issues/7 for now.\nextends Node\n")
        self.assertEqual(rules(src), [(1, "workaround-link"), (2, "workaround-link")])

    def test_limitation_with_issue_or_upstream_url_passes(self):
        src = ("# Limitation (#12): one loop point.\n# Limitation, issue #7.\n"
               "# Limitation of Godot: https://github.com/godotengine/godot/issues/1\nextends Node\n")
        self.assertEqual(rules(src), [])

    def test_channel_numbers_and_other_urls_are_not_links(self):
        src = "# Limitation on pulse #2 clicking.\n# Limitation, see https://example.com/notes\nextends Node\n"
        self.assertEqual(rules(src), [(1, "limitation-link"), (2, "limitation-link")])

    def test_hash_of_the_comment_itself_is_not_a_link(self):
        self.assertEqual(rules("#12 limitation\nextends Node\n"), [(1, "limitation-link")])

    def test_ordinary_dsp_words_pass(self):
        src = "# Temporary buffer for the mix.\n# The upstream oscillator feeds this filter.\n# The SID's ADSR bug.\nextends Node\n"
        self.assertEqual(rules(src), [])

    def test_hack_fails_even_with_a_link(self):
        src = "func f() -> void:\n\t# hacky fix, see (#12)\n\t# HACK(#3): skip\n\t# kludge\n\t# bodge\n\tpass\n"
        self.assertEqual(rules(src), [(2, "hack"), (3, "hack"), (4, "hack"), (5, "hack")])

    def test_words_containing_hack_pass(self):
        self.assertEqual(rules("# hackers and shackles\nextends Node\n"), [])

    def test_flag_with_issue_or_roadmap_passes_and_without_fails(self):
        src = ("func f() -> void:\n\t# TODO(#12): split\n\t# TODO(roadmap: MIDI export): wire up\n"
               "\t# TODO(roadmap): anything\n\t# FIXME later\n\tpass\n")
        self.assertEqual(rules(src), [(4, "flag-issue"), (5, "flag-issue")])

    def test_lowercase_flag_without_issue_fails(self):
        self.assertEqual(rules("# todo: later\nextends Node\n"), [(1, "flag-issue")])

    def test_commented_out_code_fails(self):
        src = ("func f() -> void:\n\t# var gain := level * 3\n\t# apu.write(0x40, 0)\n\t# return\n"
               "\t# if muted:\n\tpass\n")
        self.assertEqual(rules(src), [(2, "commented-code"), (3, "commented-code"), (4, "commented-code"), (5, "commented-code")])

    def test_prose_and_doc_comment_examples_are_not_code(self):
        src = ("## Example: var song := forge.make(seed)\nfunc f() -> void:\n\t# return early when muted\n"
               "\t# for each channel, mix the voices\n\tpass\n")
        self.assertEqual(rules(src), [])

    def test_regions_pass(self):
        self.assertEqual(rules("func f() -> void:\n\t#region Setup\n\tpass\n\t#endregion\n"), [])

    def test_hash_inside_string_is_not_a_comment(self):
        self.assertEqual(rules('func f() -> String:\n\treturn "#fff workaround"\n'), [])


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


class GrowthTest(unittest.TestCase):
    A = ("a.gd", "comment", "# x")
    B = ("a.gd", "comment", "# y")

    def test_shrinking_or_equal_baseline_passes(self):
        ok, _ = rl.check_growth(Counter({self.A: 2, self.B: 1}), Counter({self.A: 1}), allowed=False)
        self.assertTrue(ok)

    def test_new_key_or_higher_count_fails_without_opt_in(self):
        for head in (Counter({self.A: 1, self.B: 1}), Counter({self.A: 2})):
            ok, lines = rl.check_growth(Counter({self.A: 1}), head, allowed=False)
            self.assertFalse(ok)
            self.assertIn("baseline-growth", lines[-1])

    def test_fix_elsewhere_does_not_pay_for_growth(self):
        ok, _ = rl.check_growth(Counter({self.A: 2}), Counter({self.A: 1, self.B: 1}), allowed=False)
        self.assertFalse(ok)

    def test_opt_in_allows_growth_and_says_so(self):
        ok, lines = rl.check_growth(Counter(), Counter({self.A: 1}), allowed=True)
        self.assertTrue(ok)
        self.assertIn("ALLOWED", lines[-1])

    def test_missing_base_file_counts_everything_as_growth(self):
        self.assertEqual(rl.growth(rl.parse_baseline(None), Counter({self.A: 3})), Counter({self.A: 3}))


class UpdateBaselineTest(unittest.TestCase):
    """Runs main() --update-baseline against a temporary baseline file."""

    OLD = "func f() -> void:\n\t# old workaround\n\tpass\n"
    NEW = "func f() -> void:\n\t# old workaround\n\t# new workaround\n\tvar sneaky := 3.14159\n"

    def run_main(self, src: str, *argv: str) -> int:
        with mock.patch.object(rl, "gd_files", return_value=["scripts/a.gd"]), \
                mock.patch.object(rl, "collect", side_effect=lambda paths: REAL_COLLECT(paths, {paths[0]: src})), \
                mock.patch("sys.stdout", new_callable=io.StringIO):
            return rl.main(list(argv))

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        patcher = mock.patch.object(rl, "BASELINE", Path(tmp.name) / "baseline.json")
        patcher.start()
        self.addCleanup(patcher.stop)
        self.assertEqual(self.run_main(self.OLD, "--update-baseline", "--accept-new", "scripts/a.gd:2"), 0)

    def test_update_never_adds_new_violations(self):
        self.assertEqual(self.run_main(self.NEW, "--update-baseline"), 1)
        self.assertEqual(sum(rl.load_baseline().values()), 1)
        self.assertEqual(self.run_main(self.NEW), 1)

    def test_accept_new_adds_only_the_named_spot(self):
        self.assertEqual(self.run_main(self.NEW, "--update-baseline", "--accept-new", "scripts/a.gd:3"), 1)
        self.assertEqual(set(k[2] for k in rl.load_baseline()), {"# old workaround", "# new workaround"})
        self.assertEqual(self.run_main(self.NEW), 1)

    def test_accept_new_rejects_a_spot_with_no_new_violation(self):
        with self.assertRaises(SystemExit):
            self.run_main(self.NEW, "--update-baseline", "--accept-new", "scripts/a.gd:1")

    def test_fixed_entries_are_dropped(self):
        self.assertEqual(self.run_main("func f() -> void:\n\tpass\n"), 1)
        self.assertEqual(self.run_main("func f() -> void:\n\tpass\n", "--update-baseline"), 0)
        self.assertEqual(rl.load_baseline(), Counter())


if __name__ == "__main__":
    unittest.main()
