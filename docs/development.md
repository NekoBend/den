# Developing den

One repository with two separate parts: a portable skill system for LLM agents
(`agents/`), and the environment of a machine (everything else).

## Layout

| Directory | Contents |
| --- | --- |
| `agents/` | the skill system: `src/` holds nine hand-written skills and the resources they share, `dist/` the generated parent prompts and the copies of the skills without den (never edit those by hand). See [agents/README.md](../agents/README.md) |
| `den/` | the `den` command line, a uv tool. See [den/README.md](../den/README.md) |
| `shell/` | the shell sources: bash and zsh, a PowerShell port, cmd shims, starship. See [shell/README.md](../shell/README.md) |
| `cheatsheets/` | quick references: Python, regular expressions, shell one-liners |
| `claude-mods/` | mods for Claude Code (plugins that reshape its terminal), as a folder marketplace |
| `docker/` | the Ubuntu dev container image. See [docker/README.md](../docker/README.md) |
| `tests/` | `tests/den/` and `tests/agents/` with pytest, `tests/shell/` for bash, zsh and PowerShell |

## How den carries its files

- The wheel bundles the skills, their shared resources, the parent prompts, the
  shell sources, the cheatsheets and the mods. `den install` needs no checkout.
- `questionary` and `rich` are the only dependencies. They draw the interactive
  questions; without them den falls back to the standard library.
- One Python implementation serves every platform.
- den records nothing about what it installed. `den uninstall` compares files with
  its own version instead ([how](../den/README.md#commands)).

What `den install skills` and `den install shell` do in detail:
[agents/README.md](../agents/README.md#install) and
[shell/README.md](../shell/README.md#install).

## Tests

On Ubuntu, as CI does it. In an active virtual environment with Python 3.12 or
later and pip (`uv venv --seed` makes one), install what the tests and checks
need, with the versions that CI pins:

```sh
python -m pip install pytest pyyaml rich structlog questionary ruff==0.16.0 ty==0.0.55
```

You also need Bats, and GNU `timeout` for its suite. Some tests are skipped, or
fail, without ripgrep, `fd` (Ubuntu installs it as `fdfind`: link it), sd and zsh.
Then, from the root of the repository:

```sh
python -m pytest tests/den tests/agents
bats tests/agents/run-checks.bats
ruff check agents den tests hatch_build.py
ruff format --check agents den tests hatch_build.py
ty check den
```

These are the main checks; CI runs a few more (below). On Windows, CI sets
`PYTHONUTF8=1` and runs `python -m pytest tests/den`.

The shell tests run in Docker:

```sh
docker build -f tests/shell/Dockerfile -t den-shell-test .
docker run --rm den-shell-test
```

## CI

`.github/workflows/ci.yml` runs on `main` and on each pull request into it:

| Job | Checks |
| --- | --- |
| `agents` | ruff, the types of `den/` with ty, a lint of the generated parent prompts, bats |
| `tests` | pytest on Python 3.12 and 3.13 |
| `packaging` | builds the wheel and the sdist, checks that they are complete, installs without a checkout |
| `shell` | ShellCheck and PSScriptAnalyzer, errors only |
| `shell-tests` | the bash, zsh and PowerShell tests in Docker |
| `windows` | pytest, the start of the PowerShell setup, and the cmd shims, on `windows-latest` |

Two more workflows are about the dev container image:

- `docker-dev-image.yml` builds it when `docker/` or the workflow changes, or by
  hand, and checks it, for example the `HOME` and `PATH` that `root` and `dev` get.
- `docker-weekly.yml` builds it without a cache every Monday, scans it with Trivy,
  and opens an issue when that fails, or comments on the one that is open
  ([docker/README.md](../docker/README.md#weekly-build-and-scan)).

## History

- `agents/` is complete: its build, install and tests pass in CI.
- The shell setup, the cheatsheets and their tests came from an older dotfiles
  repository. They were reviewed for security and speed on the way.
- `den install` replaced separate installers for bash and PowerShell.
- The shell wrappers kept their design: a modern tool, else the native one, else a
  fallback ([the wrapper system](../shell/README.md#the-wrapper-system)).
- Removed since: per-turn hooks and the workspace memory
  ([section 9](../MIGRATIONS.md#9-den-memory-and-the-per-turn-hook-removed-2026-11)),
  and the report page `den board`
  ([section 10](../MIGRATIONS.md#10-den-board-removed-2026-11)).
