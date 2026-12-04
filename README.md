# den

[![CI](https://github.com/NekoBend/den/actions/workflows/ci.yml/badge.svg)](https://github.com/NekoBend/den/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-yellow.svg)](LICENSE)

My personal environment and tooling hub. One repo, two clearly separated
worlds: a portable LLM skill system (`agents/`), and the machine environment
(everything else).

## Quickstart

`den` is the single command. Install it once (no clone needed), then it sets up
everything from content bundled in the package:

```
uv tool install git+https://github.com/NekoBend/den.git   # or: uv tool install . from a checkout
```

Then deploy what you want:

```
den install                        # interactive: asks shell? skills? which tools?
den install shell                  # shell env (bash/zsh + PowerShell, starship, cmd shims)
den install skills --all-tools     # LLM agent skills into every tool's dirs
den install skills --tool claude   # ...or just one tool
den install skills --target ~/.codex --codex-config   # print the Codex TOML block
den install cheatsheets            # deploy the offline cheatsheets to your data dir
den install mods                   # copy den's Claude Code mods (den-view); prints how to turn them on
```

See `agents/README.md` for the skill system, `den/README.md` for the full `den`
CLI, and `shell/README.md` for the shell environment. [`MEASUREMENTS.md`](MEASUREMENTS.md)
records what has been measured about the prompts and what was decided from it. [`COMMANDS.md`](COMMANDS.md)
is a one-page reference of every command den adds, with per-shell (bash/zsh, pwsh,
cmd) availability. [`MIGRATIONS.md`](MIGRATIONS.md) lists what past changes left
behind in your tool directories, and the command that clears each one, since a
stateless uninstall cannot reach files den no longer deploys.

## Layout

- `agents/`      LLM skill system: `src/` (9 hand-authored skills + shared resources) and `dist/` (generated parent prompts; never hand-edited). See `agents/README.md`.
- `den/`        the `den` CLI package: a `uv` tool that bundles the deployable content and installs it (`install`, `uninstall`, `upgrade`). Its only deps are `questionary` + `rich` for the interactive UI, with a stdlib fallback. See `den/README.md`.
- `shell/`       the interactive shell sources: bash/zsh, a PowerShell port, CMD shims, starship (deployed by `den install shell`). See `shell/README.md`.
- `cheatsheets/` quick references (Python, regex, shell one-liners).
- `claude-mods/` Claude Code mods (plugins that reshape Claude Code's own terminal), as a folder marketplace (deployed by `den install mods`).
- `docker/`      the Ubuntu dev container image. See `docker/README.md`.
- `tests/`       `tests/den/` pytest suite for the `den` CLI plus `tests/shell/` bash/zsh/pwsh functional tests (via `tests/shell/Dockerfile`).

## The den CLI

Installation is `den` itself: `uv tool install` bundles the content (skills,
shared resources, parent prompts, shell sources, cheatsheets) into the wheel, so
`den install ...` deploys with no source checkout on disk. One cross-platform
Python implementation replaces the old bash + PowerShell installers.

- `den install skills` deploys each skill as a self-contained unit (the skill
  plus only the shared resources it references, followed from file to file,
  with `shared/...` paths and skill-local `examples/<file>.md` and
  `reference/<file>.md` paths rewritten to absolute paths under the skill; a
  reference that names nothing the skill ships fails the install). `--tool`,
  `--all-tools`, `--target`, `--with-parent`, `--codex-config`, `--dry-run`,
  `--no-den-cli`.
- `den install shell` deploys the bash/zsh config to `~/.config/shell`, the
  PowerShell config to the profile dir, starship, and (on Windows) the cmd/Clink
  shims, then wires the relevant rc files idempotently.
- `den uninstall skills|shell` mirrors install: it removes a deployed file only
  when it is byte-identical to den's version (so your edits are kept), strips the
  rc-file block, and prunes emptied dirs. It is stateless (no manifest), lists
  the plan and asks before deleting (`--yes`, `--dry-run`).
- den no longer installs per-turn hooks or keeps a workspace memory. In a
  workspace an older den set up, `den hook run` stays as a no-op so the
  hooks there keep working, and `den uninstall hook` takes them out. See
  `MIGRATIONS.md`, section 9.
- den no longer serves a per-project report page (`den board`). See
  `MIGRATIONS.md`, section 10.

## CI

`.github/workflows/ci.yml` runs six jobs: `agents` (ruff, `ty` type-check, a
lint of the generated parent prompts, and bats), `tests` (pytest on Python
3.12 / 3.13), `packaging` (wheel + sdist build, completeness asserts,
sourceless install), `shell` (shellcheck + PSScriptAnalyzer, errors only),
`shell-tests` (the bash/zsh/pwsh functional tests in Docker), and `windows`
(pytest + a pwsh init smoke on a native windows-latest runner).
`.github/workflows/docker-dev-image.yml` builds the dev image
(`docker/ubuntu/Dockerfile`) when `docker/` or that workflow changes, or when
run by hand, and checks the `HOME` and `PATH` root and `dev` get in it.
`.github/workflows/docker-weekly.yml` builds it without cache every Monday,
scans it with Trivy, and opens an issue when that fails (`docker/README.md`,
"Weekly build and scan").

## Status

- `agents/` is complete and verified (build, install, and tests pass in CI).
- The environment (`shell/`, `cheatsheets/`, `tests/`) has been migrated out
  of the old dotfiles repo, security- and performance-reviewed, and wired into
  CI. The shell layer keeps its existing modern -> native -> fallback wrapper
  design. `docker/` holds the dev container image, which CI builds when
  `docker/` changes and once a week.
- The bash/PowerShell installers were retired; `den install` is the one
  cross-platform installer.
