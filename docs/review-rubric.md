# Pull request review rubric

Every pull request is scored against this rubric twice: once by a red-team
reviewer, and once by a separate judge who rules on the reviewer's findings.
Both use the same list, so the author, the reviewer and the judge all know in
advance what passes.

## Scoring

- Each rule is **pass** or **fail**. A fail cites `file:line` and says what
  breaks the rule.
- Each finding is graded:
  - **blocker**: breaks a rule in a way that must be fixed before merging.
  - **should-fix**: a real problem worth fixing. It does not fail the pull
    request.
  - **nit**: taste or polish. Never triggers another review round.
- Only blockers fail a pull request. A pull request passes when the judge
  upholds no blockers and CI, including `./check_all.sh`, is green.

## Rules

### Correctness

1. It does what the issue asks: no more, no less.
2. It fixes the root cause. No workarounds, special cases or suppressed
   warnings. The one exception is a workaround for a bug outside this
   repository (Godot, a library or a platform), with a comment that links
   the open upstream bug (rule 11). Bugs in this repository's own code are
   always fixed at the root.
3. Edge cases and error paths are handled explicitly.
4. Every state machine matches its TLA+ model, and the model checks clean.
   This applies only where a state machine exists (see
   [State machines](#state-machines)). How it applies to a machine that has
   no model yet is pending the project owner's decision.

### Design

5. One job per class or scene. Signals go up, calls go down.
6. No duplicated logic. *(Linted: `duplicate`.)*
7. Public APIs match the technical design. A change to a contract is
   approved before the code is written.
8. New behaviour is added as data or new nodes, not as new branches in
   existing code.

### Code quality

9. Statically typed, with names that describe what things are.
10. No inline magic numbers. Tunables are named and live in one place.
    *(Linted: `magic-number`.)*
11. No comment justifies a hack, a fix that does not address the root
    cause, a dodgy fix or poor code. Fix the code instead. A comment that
    explains a workaround links the upstream bug it works around, which is
    outside this repository (rule 2). A comment that explains a limitation
    links its issue or upstream bug. The judge confirms that the issue or
    bug is real and still open. Other explanatory comments are fine.
    *(Linted: `hack`, `workaround-link`, `limitation-link`.)*
12. No dead code, debug leftovers, or TODOs that are not on the roadmap
    (the README's Roadmap section) or tied to an existing issue. The judge
    confirms that the roadmap item or issue exists and is still open.
    *(Linted: `flag-issue`, `commented-code`.)*
13. No needless allocations, and no per-frame work that could be
    event-driven.

### Tests

14. New behaviour has tests that fail without the change.
15. Tests are deterministic (seeded RNG, no timing races), headless and
    muted.
16. `./check_all.sh` passes, including on the maintainer's Mac.

### Process

17. One concern per pull request, small enough to review in one sitting.
18. Findings are graded blocker, should-fix or nit, as above.

## Review rounds

1. The author opens the pull request with CI green.
2. **Round 1:** the red-team reviewer scores every rule and lists findings
   with grades. The judge, working separately, upholds or rejects each
   finding and gives a verdict: PASS or FAIL.
3. **Round 2 onwards (delta review):** the reviewer and judge check only that
   the upheld findings from the previous round were fixed properly, and that
   the fixes broke no rule. They do not reopen the rest of the pull request.
4. **Escalation:** a pull request that fails two rounds goes to the project
   owner with a short summary of the disagreement, instead of another round.
5. Merge only on PASS with CI green.

A weekly audit outside the repo counts rounds per pull request, findings by
grade, escalations and findings the judge rejected, to measure how well
this process works.

## The lint

`tools/lint/review_lint.py` checks the mechanical rules. `./check_all.sh`
runs it, and so does CI. It uses only the Python standard library.

| Check | Rule | What it flags |
|---|---|---|
| `magic-number` | 10 | A number inside a function body, other than 0, 1, 2 or 0.5 in any spelling, that is not on a `const` line. Class-level declarations and default arguments are named, so they pass. The lint skips `tests/`, because most numbers there are expected values; reviewers still apply rule 10 by eye to tunables in tests, such as thresholds and block counts. |
| `hack` | 11 | Any comment that calls something a hack, kludge, bodge or band-aid (a `HACK` flag too), in any case, link or not. |
| `workaround-link` | 2, 11 | Any comment that mentions a workaround, an upstream, Godot, engine, library, driver or browser bug, a temporary fix, or something "for now", without a URL to an issue or bug tracker outside this repository. An issue in this repository (`#42`, or its URL) does not count, because rule 2 allows workarounds only for outside bugs. |
| `limitation-link` | 11 | Any comment that mentions a limitation without an issue link: `(#42)`, `issue #42`, or a URL to an issue or bug tracker. A bare `#2` is not a link, because comments number channels. |
| `flag-issue` | 12 | A `TODO`, `FIXME`, `XXX` or `BUG`, in any case, without an issue, such as `# TODO(#42): split this`, a URL, or a named roadmap item, such as `# TODO(roadmap: MIDI export)`. |
| `commented-code` | 12 | A plain `#` comment that reads as a GDScript statement: a `var` or `const` declaration, `:=`, a call, a bare `return`, or an `if`/`for`/`while`/`match`/`func` line ending in `:`. `##` doc comments may show code examples. |
| `duplicate` | 6 | The same run of 6 non-trivial lines in two function bodies, ignoring whitespace and comments. |

Code that was written before the rubric has its violations listed in
`tools/lint/baseline.json`, keyed by content rather than line number. The
lint fails on any violation not in the baseline. It also fails when a
baselined entry no longer matches (fixed, or edited): if it was fixed, run
`python3 tools/lint/review_lint.py --update-baseline` and commit the smaller
file. `--update-baseline` never adds anything. `--all` lists every
violation, baselined or not.

The baseline only shrinks. `check_all.sh` fails when `baseline.json` has
any entry, or any higher count, than the one on the base branch
(`origin/main` by default; CI uses the pull request's base). The one way
past this is visible: when the review agrees a new violation is
acceptable, the author adds just that one with
`--update-baseline --accept-new path/to/file.gd:LINE`, and the pull request
carries the `baseline-growth` label, which CI reads.

The lint only checks that a link is there. It cannot tell whether a
comment justifies poor code in other words, whether a linked issue is real
and open, or whether code repeats an idea in different words. Reviewers still check rules 6, 10, 11 and 12 by eye.

## State machines

These are the state machines rule 4 covers. None has a TLA+ model yet.

| State machine | Where | Notes |
|---|---|---|
| Adaptive state and pending transition | `addons/chipforge/runtime/chip_music_player.gd` (`_state`, `_pending_state`, `set_state`, `_run_transition`, `_dispatch`) | Transitions quantised to beat, bar or section. The most valuable model. |
| Console adaptive runtimes | `scripts/targets/console_adaptive.gd` and the C, Z80 and 6502 players it feeds | Must match the GDScript machine above. CI already compares traces frame by frame. |
| Envelope stages | `addons/chipforge/runtime/chip_voice.gd` (`Stage`), `scripts/targets/pc/opl.gd`, `scripts/targets/genesis/ym2612.gd`, `scripts/targets/c64/sid_chip.gd` | ADSR machines; the chip emulations follow the hardware. |
| Song sequencer playback | `addons/chipforge/runtime/chip_song_sequencer.gd` (`LOOPED`, `FINISHED`) | Loop and end handling. |
| Piano roll drag gestures | `scenes/components/piano_roll.gd` (`_Drag`) | UI gesture machine. |
| Held notes while recording | `scripts/editing/midi_recorder.gd` (`_held`, `note_on`, `note_off`, `finish`) | Each pitch is up or held; notes held across the loop end wrap. |
