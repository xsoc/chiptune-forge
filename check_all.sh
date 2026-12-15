#!/usr/bin/env bash
# Runs every check a pull request must pass (rubric rule 16): the review
# lint, its own tests, the Git LFS check, and the Godot test suite. CI runs this same script.
#
#   ./check_all.sh             everything
#   ./check_all.sh --lint      lint only (no Godot needed)
#   GODOT=/path/to/godot ./check_all.sh
#
# The lint baseline may not grow compared with LINT_BASE (default
# origin/main, when that ref exists; set LINT_BASE= to skip). CI sets
# REVIEW_LINT_ALLOW_BASELINE_GROWTH=1 only on a pull request labelled
# baseline-growth.
#
# Godot runs headless with the dummy audio driver, so it never opens a
# window, takes focus or makes a sound.
set -euo pipefail
cd "$(dirname "$0")"

GODOT="${GODOT:-godot}"

echo "== Review lint tests"
python3 -m unittest discover -s tools/lint -p 'test_*.py'

echo "== Review lint"
python3 tools/lint/review_lint.py

echo "== Git LFS"
python3 tools/lint/lfs_check.py

LINT_BASE="${LINT_BASE-origin/main}"
if [[ -n "$LINT_BASE" ]] && git rev-parse --verify -q "$LINT_BASE" > /dev/null; then
	echo "== Lint baseline growth against $LINT_BASE"
	python3 tools/lint/review_lint.py --check-growth "$LINT_BASE"
else
	echo "== Lint baseline growth: skipped (no base ref '${LINT_BASE}')"
fi

if [[ "${1:-}" == "--lint" ]]; then
	exit 0
fi

echo "== Godot import"
"$GODOT" --headless --audio-driver Dummy --path . --import < /dev/null

echo "== Godot tests"
log="$(mktemp)"
trap 'rm -f "$log"' EXIT
set +e
"$GODOT" --headless --audio-driver Dummy --path . -s tests/run_tests.gd < /dev/null 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
set -e
if grep -q "SCRIPT ERROR" "$log"; then
	echo "Script errors during the test run"
	exit 1
fi
exit "$status"
