# den

[![CI](https://github.com/NekoBend/den/actions/workflows/ci.yml/badge.svg)](https://github.com/NekoBend/den/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-yellow.svg)](LICENSE)

My shell setup and my skills for coding agents, installed by one command.

With [uv](https://docs.astral.sh/uv/) and git:

```sh
uv tool install git+https://github.com/NekoBend/den.git
den install
```

The second line asks what you want: the shell setup, skills, cheatsheets, mods.
Then open a new shell.

- **One tool:** den carries the files it installs, so you need no clone.
- **Careful:** it asks before it copies a file over one that differs, unless you use
  `--force`.
- **Several shells:** bash, zsh and PowerShell, and a smaller set for the Windows
  Command Prompt with Clink.

**Status: personal project.** There are no releases: you install the newest state
of `main`.

## Installation

- The first line above installs den itself. If your shell does not find `den`, run
  `uv tool update-shell` and open a new one.
- From a checkout, use `uv tool install .` instead.

## What it can do

| You want to | Use | More |
| --- | --- | --- |
| choose step by step | `den install` | [den](den/README.md#commands) |
| set up your shell | `den install shell` | [shell](shell/README.md) |
| give coding agents den's nine skills | `den install skills --tool claude` | [agents](agents/README.md#install) |
| read quick references offline | `den install cheatsheets`, then `cheat ls`, `cheat one-liners` (with the shell setup and its helpers, not in cmd) | [cheatsheets](shell/README.md#cheatsheets) |
| copy den's mod for Claude Code | `den install mods` | [mods](den/README.md#commands) |
| check a Python file with your ruff and ty | `den verify file.py` | [verify](den/README.md#den-verify) |
| update den, its skills and shell files | `den upgrade --refresh` | [upgrade](den/README.md#den-upgrade) |
| choose what to uninstall | `den uninstall` | [uninstall](den/README.md#commands) |
| build my dev container | Docker | [build command](docker/README.md#build) |

## Examples

See where the shell files would go, without writing them:

```sh
den install shell --dry-run
```

Skills for every tool den knows, with each tool's file for general instructions:

```sh
den install skills --all-tools --with-parent
```

Skills for Codex. It prints a block to paste into `~/.codex/config.toml`. To remove
them, take that block out and run `den uninstall skills --target ~/.codex`.

```sh
den install skills --target ~/.codex --codex-config
```

## Good to know

- **The shell setup takes over some commands you type**, such as `ls`, `cat`,
  `grep`, `cd` and `python`. See [where they apply](COMMANDS.md) and
  [how to switch some off](shell/README.md#toggles-and-environment).
- **It edits `~/.bashrc`, `~/.zshrc` and the PowerShell profile without a
  question:** it adds the line that loads den. (zsh reads another file when
  `ZDOTDIR` is set: copy the line there.) In a PowerShell profile it also takes out a block of Microsoft
  coreutils, after a backup ([why](shell/README.md#the-wrapper-system)).
- **To switch den off there, comment that line out.** If you delete it,
  `den upgrade --refresh` can put it back.
- **`den upgrade` alone updates only den itself.** With `--refresh` it also replaces
  the skills, instructions and shell files that still match the version you upgrade
  from ([more](den/README.md#den-upgrade)).
  For cheatsheets, mods and `--target` directories, run
  the same `den install` again.
- **`den uninstall` keeps an installed file that you changed.** From a startup file
  it removes only den's block ([more](den/README.md#commands)).
- **Some files of older versions stay behind**, such as those of the removed hooks,
  workspace memory and `den board`. [MIGRATIONS.md](MIGRATIONS.md) says how to clear
  them.
- **`den verify` skips a check when ruff or ty is missing**, and prints `SKIP`.
- **A mod does nothing until you turn it on.** `den install mods` prints the
  commands for that.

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

[docs/development.md](docs/development.md#tests) has the tests, what they need, and
the CI jobs.

## License

MIT. See [LICENSE](LICENSE).
