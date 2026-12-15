# Agent guide

## Read these first

The shared rules for every project live in
[xsoc/shared-standards](https://github.com/xsoc/shared-standards), pinned here
at **v1.0.0** (commit `7f6b87ed1ce9326c2ce234402c96b6168b55feda`). This
project is in the **godot** family, so it follows `common/` and `godot/`.
Don't copy rules into this repo; a rule change goes to the shared repo, and
this project picks it up by moving the pin in its own reviewed PR.

- [Development rules](https://github.com/xsoc/shared-standards/blob/v1.0.0/common/dev-rules.md)
- [Agent guidance](https://github.com/xsoc/shared-standards/blob/v1.0.0/common/agent-guidance.md)
- [Godot conventions](https://github.com/xsoc/shared-standards/blob/v1.0.0/godot/conventions.md)

Reviewers and the judge also read
[`common/rubric.md`](https://github.com/xsoc/shared-standards/blob/v1.0.0/common/rubric.md),
[`common/security-rubric.md`](https://github.com/xsoc/shared-standards/blob/v1.0.0/common/security-rubric.md)
and [`godot/security.md`](https://github.com/xsoc/shared-standards/blob/v1.0.0/godot/security.md).
Until this repo carries its pinned copy of the standards, the red-team
reviewer also scores against [docs/review-rubric.md](docs/review-rubric.md).

## This project

Chiptune Forge is a Godot 4 app that generates chiptune music and sound
effects and exports them for retro consoles. Project facts:

- [README.md](README.md): what it is, targets and screenshots.
- [CONTRIBUTING.md](CONTRIBUTING.md): project conventions, determinism, golden
  files and how to run the tests.
- [THIRD_PARTY.md](THIRD_PARTY.md): other people's code and assets.
- [docs/](docs/): file format, CLI, privacy and release notes.

Run every check a pull request must pass with `./check_all.sh`
(`./check_all.sh --lint` for lint only). Godot runs headless and muted.
