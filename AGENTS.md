# Agent guide

## Read these first

The shared rules for every project live in
[xsoc/shared-standards](https://github.com/xsoc/shared-standards), pinned here
at **v1.0.0** (commit `7f6b87ed1ce9326c2ce234402c96b6168b55feda`). This
project is in the **godot** family, so it follows `common/` and `godot/`.
The shared repo is private, so these links need access to it; a pinned
read-only copy in `standards/` is coming in its own PR.

- [Development rules](https://github.com/xsoc/shared-standards/blob/v1.0.0/common/dev-rules.md)
- [Agent guidance](https://github.com/xsoc/shared-standards/blob/v1.0.0/common/agent-guidance.md)
- [Godot conventions](https://github.com/xsoc/shared-standards/blob/v1.0.0/godot/conventions.md)

Reviewers and the judge also read
[`common/rubric.md`](https://github.com/xsoc/shared-standards/blob/v1.0.0/common/rubric.md),
[`common/security-rubric.md`](https://github.com/xsoc/shared-standards/blob/v1.0.0/common/security-rubric.md)
and [`godot/security.md`](https://github.com/xsoc/shared-standards/blob/v1.0.0/godot/security.md).
Until this repo carries its pinned copy of the standards, the red-team
reviewer also scores against [docs/review-rubric.md](docs/review-rubric.md).
Where the two differ, the shared rubric wins.

## This project

Chiptune Forge is a Godot 4 app that generates chiptune music and sound
effects and exports them for retro consoles. Project facts:

- [README.md](README.md): what it is, targets and screenshots.
- [CONTRIBUTING.md](CONTRIBUTING.md): project conventions, determinism, golden
  files and how to run the tests.
- [THIRD_PARTY.md](THIRD_PARTY.md): other people's code and assets.
- [docs/](docs/): file format, CLI, privacy and release notes.

Files that many PRs touch, so expect merge conflicts: `project.godot`,
`export_presets.cfg`, `tools/lint/baseline.json` and
`.github/workflows/ci.yml`.

Run every check a pull request must pass with `./check_all.sh`
(`./check_all.sh --lint` for lint only). Godot runs headless and muted.
