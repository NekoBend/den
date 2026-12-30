# den

[![CI](https://github.com/NekoBend/den/actions/workflows/ci.yml/badge.svg)](https://github.com/NekoBend/den/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-yellow.svg)](LICENSE)

My shell setup and my skills for coding agents, installed by one command.

```sh
uv tool install git+https://github.com/NekoBend/den.git
den install            # asks what you want: shell, skills, cheatsheets, mods
```

- **One tool:** den carries the files it installs, so you need no clone.
- **Careful:** unless you use `--force`, it does not overwrite a file that differs
  from its own without asking.
- **Several shells:** bash, zsh and PowerShell, and a smaller set for Windows cmd.

**Status: personal project.** There are no releases: you install the newest state
of `main`.

## Installation

With [uv](https://docs.astral.sh/uv/) (git is needed too):

```sh
uv tool install git+https://github.com/NekoBend/den.git
```

From a checkout: `uv tool install .`

## What it can do

| You want to | Use | More |
| --- | --- | --- |
| choose step by step | `den install` | [den](den/README.md#commands) |
| set up your shell | `den install shell` | [shell](shell/README.md) |
| give coding agents den's nine skills | `den install skills --tool claude` | [agents](agents/README.md#install) |
| read quick references offline | `den install cheatsheets`, then `cheat` in den's shell | [cheatsheets](shell/README.md#cheatsheets) |
| copy den's mod for Claude Code | `den install mods` | [mods](den/README.md#commands) |
| check a Python file with ruff and ty | `den verify file.py` | [verify](den/README.md#den-verify) |
| update den, its skills and its shell files | `den upgrade --refresh` | [upgrade](den/README.md#den-upgrade) |
| remove what it installed | `den uninstall` | [uninstall](den/README.md#commands) |
| build my dev container | `docker build` | [docker](docker/README.md) |

## Examples

See what would change, without changing it:

```sh
den install shell --dry-run
```

Skills for every tool den knows, with the general instructions
(`AGENTS.md` or `CLAUDE.md`):

```sh
den install skills --all-tools --with-parent
```

Skills for Codex, and the block for its `config.toml`:

```sh
den install skills --target ~/.codex --codex-config
```

## Good to know

- **The shell setup takes over some commands you type**, such as `ls`, `cat`,
  `grep`, `cd` and `python`. See [where they apply](COMMANDS.md) and
  [how to switch some off](shell/README.md#toggles-and-environment).
- **`den upgrade` alone leaves the installed files as they are.** `--refresh`
  renews the skills and shell files. For cheatsheets, mods and a `--target`
  directory, run that `den install` again ([upgrade](den/README.md#den-upgrade)).
- **`den uninstall` keeps a file that differs from den's version**, and shows its
  plan before it deletes ([uninstall](den/README.md#commands)).
- **Files that only an older den installed stay behind.**
  [MIGRATIONS.md](MIGRATIONS.md) lists them with the way to clear each.
- **A mod does nothing until you turn it on.** `den install mods` prints the
  commands for that.
- **Hooks, the workspace memory and `den board` are gone**
  ([what they left behind](MIGRATIONS.md)).

## Requirements

- Python 3.12 or later, and uv.
- CI tests den on Ubuntu and Windows, not on macOS.

## Documentation

| Page | About |
| --- | --- |
| [COMMANDS.md](COMMANDS.md) | every command den adds, and in which shell |
| [den/README.md](den/README.md) | the `den` command line |
| [shell/README.md](shell/README.md) | the shell setup |
| [agents/README.md](agents/README.md) | the skills, also [without den](agents/README.md#using-the-skills-without-den) |
| [docker/README.md](docker/README.md) | the dev container image |
| [MIGRATIONS.md](MIGRATIONS.md) | what past changes left in your directories |
| [MEASUREMENTS.md](MEASUREMENTS.md) | what was measured about the prompts, and what followed |
| [docs/development.md](docs/development.md) | the repository, its CI and its history |

## Questions

[GitHub issues](https://github.com/NekoBend/den/issues)

## Development

```sh
python3 -m pytest tests/den tests/agents
ruff check agents den tests hatch_build.py
```

All checks, and the shell tests in Docker: [docs/development.md](docs/development.md#tests).

## License

MIT. See [LICENSE](LICENSE).
