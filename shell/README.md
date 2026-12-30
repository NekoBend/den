# shell

The interactive shell environment: one POSIX-first configuration for bash and
zsh, a PowerShell port, and a set of Windows CMD shims. It adds modern-tool
wrappers (with graceful fallback), navigation and file helpers, a Python/uv
workflow, parallel file operations, and CPU/GPU info in the starship prompt.

## Install

Deployed by the `den` CLI (see `../den/README.md`):

```
den install shell             # bash/zsh -> ~/.config/shell, PowerShell -> profile dir,
                              # starship, and (on Windows) cmd/Clink shims; wires rc files
den install shell --dry-run   # preview
den install shell --no-extras # skip the optional helper modules
```

It copies the config into `~/.config/shell/` (POSIX) or the `$PROFILE` dir
(PowerShell) and adds a source line to your `~/.bashrc` / `~/.zshrc`.
A file that already has that line on a line of its own is left as it is.
So is a file that has it inside a longer line (`[[ $- == *i* ]] && <line>`):
den takes that as its setup and adds no second line, so it is not loaded twice.
If you comment the line out, `den upgrade --refresh` leaves it that way,
and `den install shell` adds den's line again below it.
den reads the rc file as its shell would to tell these apart (quotes, `$#`,
`\#`, backslash continuations, PowerShell's `<# ... #>`), but not every
construct: den's line right after a string that spans lines, inside a
heredoc, after a zsh glob qualifier such as `(#i)` on the same line, or
split with a PowerShell backtick may be read wrongly. Keep den's line on a
line of its own (commented out or not) and den reads it right.

### Startup files

`den install shell` edits these files without a question:

| File | When | What it does |
| --- | --- | --- |
| `~/.bashrc` | bash is on `PATH`, or the file exists | adds the line that loads den |
| `~/.zshrc` | zsh is on `PATH`, or the file exists | adds the line that loads den |
| `Microsoft.PowerShell_profile.ps1` | on Windows always, elsewhere when `pwsh` is on `PATH` | adds the line that loads den |
| that file, and `profile.ps1` beside it | on Windows, or when `pwsh` is on `PATH`; and it holds the block of Microsoft coreutils | takes the block out, after a backup (see [the wrapper system](#the-wrapper-system)). `--dry-run` does not show this |

To add its line, den creates the file when it is missing. The PowerShell files are in

- `$XDG_CONFIG_HOME/powershell`, or `~/.config/powershell` without that variable, on
  Linux and macOS;
- the profile directory that `pwsh` names, else the one Windows PowerShell names,
  else `~/Documents/PowerShell`, on Windows.

zsh reads `$ZDOTDIR/.zshrc` instead of `~/.zshrc` when `ZDOTDIR` is set. den does
not look at `ZDOTDIR`: copy its line into that file yourself, and take it out again
when you uninstall.

### zsh plugins

`init.zsh` uses zsh's own `compinit` plus two standalone plugins instead of a
framework like oh-my-zsh (the framework's theme is overridden by starship and
its git aliases duplicate `aliases.sh`, so it was dead weight):

- [`zsh-autosuggestions`](https://github.com/zsh-users/zsh-autosuggestions) --
  the fish-style grey suggestion as you type.
- [`zsh-syntax-highlighting`](https://github.com/zsh-users/zsh-syntax-highlighting)
  -- colors the command line as you type (sourced last, as it requires).

`den install shell --zsh-plugins` clones them into `~/.config/zsh/plugins/`,
pinned to reviewed release commits (`_ZSH_PLUGINS` in `den/_shell.py`, which
Renovate keeps current by pull request): each clone fetches the release tag and
checks out the pinned commit only after comparing the two, so a moved tag leaves
nothing behind. Without the flag nothing is fetched -- code sourced at shell
startup is opt-in.

Run it again after a pin changes: a clone den made moves to the new commit,
which is checked against the pin before it is checked out, so a moved tag leaves
the clone where it was. A clone that is on a branch, has local changes, another
origin or git settings of its own, a link and any other directory are yours and
stay as they are, with a line that says so. `den upgrade --refresh` offers the
same move for the clones that are there, with a link to the upstream changes,
and moves one only if you say yes; without a terminal it moves none.
`init.zsh` guards each source, so a missing plugin just turns that feature off.

### zsh completion

`init.zsh` runs `compinit` once per shell, and not at all when completion is
already set up (`compdef` exists) by the time it loads: your `~/.zshrc` ran it
first, or Ubuntu's `/etc/zsh/zshrc` did, which runs a full `compinit` unless
`skip_global_compinit` is set. A second one would only cost time and undo the
`compdef` calls made before it, such as those of a tool's completion script
above den's line (`source <(kubectl completion zsh)`, say).

While `~/.zcompdump` is less than a day old, den's `compinit -C` loads it as
it is, with no look for completion functions added since, once `compaudit`
has found nothing wrong in `fpath` (about 4 ms). A missing or older dump gets
the full `compinit -i`, which finds them (an apt package, a new tool) and
rewrites the dump when they changed; the dump is then dated today, so the
shells of the next day take `-C` again. `reload` deletes the dump, so the new
shell picks new completion functions up at once.

Completion functions others may have written are skipped, as `compaudit`
judges it: those in an `fpath` directory others may write to (group- or
world-writable, or owned by a user other than you and root), in one that
holds a completion file or a function's digest someone else owns, and in one
below a directory others may write to or whose digest (`<dir>.zwc`, which
zsh reads in place of the directory) someone else owns. When `_compdir`
names a collection with a `Base`, the subdirectories `compaudit` adds from
it are judged the same way. Anyone who can write there could put a function
that runs as you at your next Tab. den takes such directories out of `fpath`
and runs `compinit -i`, which asks nothing, so `zsh -i -c` with no terminal
to answer still gets completion and a dump. `-C` would skip the audit and
keep them in `fpath`, so while one is there every shell runs the full
`compinit -i`, about 11 ms more per start than the audit and `-C`.
`compaudit` lists what it flags; once that is yours or root's and not
writable by group or others, its functions are used again. A relative
`fpath` entry (`zfunc`, not `~/zfunc`) is looked up in whatever directory
you are in when a Tab first needs a function from it, so den cannot make it
safe and does not support it. The audit cannot cover itself: `compaudit` is
loaded from `fpath` before it runs, as in plain zsh, so a directory others may
write to ahead of zsh's own in `fpath` can still replace it.

## The wrapper system

Commands like `ls`, `cat`, `grep`, `find` dispatch through tiers, in order:

1. **modern** tool if installed (`lsd`, `bat`, `rg`, `fd`),
2. else **microsoft/coreutils** on Windows when installed (one multi-call binary
   that provides the Unix commands),
3. else the **native** command (`ls`/`cat`/`grep`/`find`, including the GNU tools
   from Git for Windows when present). The exception is names whose Windows
   System32 namesake behaves differently: those skip the native lookup on Windows
   so it never resolves to the DOS command. Of the wrapped commands that is only
   `find`; the skip list (`find`, `sort`, `more`) reserves the other two for any
   future wrapper with the same collision,
4. else a **PowerShell fallback** (Windows, when none of the above is present).

| Command | modern | native | notes |
|---------|--------|--------|-------|
| `ls` `la` `ll` `lla` | `lsd` | `ls` | listing |
| `lt` `llt` | `lsd --tree` | - | tree view |
| `cat` | `bat` | `cat` | |
| `grep` | `rg` | `grep` | |
| `find` | `fd` | `find` | |

On Windows the pwsh side also routes the no-modern-tool commands through
microsoft/coreutils when it is installed: `head`, `tail`, `wc`, `touch`,
`split`, `df`, `env`, and the destructive `cp`, `mv`, `rm`, `mkdir`, `rmdir`
(each falls back to the PowerShell builtin when coreutils is absent, with the
same arguments and piped input, so `Get-ChildItem *.log | rm` works as with the
stock alias). Install it with `den install shell
--coreutils` (or answer yes when `den install shell` asks; it is admin/all-user
only). microsoft/coreutils also inlines a `PSConsoleHostReadLine` rewriter into
your PowerShell profile that retargets typed `ls`/`cat`/... to coreutils before
the wrappers run, which would defeat the modern-first order; `den install shell`
removes that block (keeping the binary to drive through the tier above), so
re-run `den install shell` after updating coreutils if the block comes back.
Each removal first copies the profile to `<profile>.den.bak`, or to the first
free `.den.bak.N` when an earlier backup holds something else, with the
profile's owner, group and permissions minus execute (and, on Linux, its
ACL); when no copy can be made, the block stays
and the run exits non-zero. The edited profile then replaces the old one in
one step, as `den uninstall shell` replaces it, so a write that fails part-way
leaves the profile as it was; a profile with a second hard link is left as it
is, block included, and the run exits non-zero. The
wrappers resolve the binary at its fixed install path
`%ProgramFiles%\coreutils\coreutils.exe` (the installer does not add it to PATH);
point them elsewhere with `_DEN_COREUTILS=<path>`, or disable the tier with
`_DEN_COREUTILS=0`. The tier is Windows + pwsh 7 only (Windows PowerShell 5.1
skips it); on Linux/macOS these commands keep their native / PowerShell-builtin
behavior, and den does not define `head`, `tail`, `wc`, `touch`, `split`, `df`,
`env` or `which` there at all.

On PowerShell, a den command that took over a name the session already had
(`ls`, `cat`, `grep`, `cd`, `rm`, `gc`, `python`, ...) is den's only when typed
at the prompt. A script, a module, a function or a script block run from the
session gets what the name meant before den loaded, with the same arguments and
pipeline input: on Windows a script's `ls dist | Remove-Item` gets
`Get-ChildItem`'s objects, and its `rm -Recurse` is `Remove-Item`'s. Names den
adds, such as `ll`, `la`, `lt` and the w-suffix wrappers, work in scripts too
(COMMANDS.md, "How to read this").

Piped input reaches the tool a wrapper picks as it arrives. At the end of a line
typed at the prompt the tool writes to the console itself, as when it runs bare:
`Get-Content -Wait log | grep x` prints each match as rg finds it, in rg's
colors. Further down a line, PowerShell passes on what the tool printed as it
does for any program, when the next object goes in and at the end. With nothing
piped in, the tool's stdin stays the console's. On PowerShell 7.3 and later, a
line that stops early (`| Select-Object -First 1`, or a host's stop) also ends
the tool; Windows PowerShell 5.1 and pwsh 7.0 to 7.2 have no clean block, so
there a line that a host stops while the tool waits for input can leave the tool
running until PowerShell exits.

Because the modern tools take different flags and produce different output than
the native commands, a command written for the native tool can misbehave when a
wrapper substitutes the modern one. To make that visible, a dim notice prints on
**every** wrapped call that runs the modern tool:

```
[den] ls -> lsd  (native: command ls, off: tgl-wr)
```

`native:` is the native command for a one-off call (it keeps the wrapper's own
fallback flags, e.g. `command ls -A` for `la`, minus presentation-only ones such
as `--color=auto`, and is left out when
the wrapper has no native equivalent); `off:` turns the wrappers off for the
session (`tgl-wr` is short for `toggle-wrapper`). PowerShell prints only the
second hint: `[den] ls -> lsd  (off: tgl-wr)`.

One difference is easy to miss when you are vetting code you did not write: `rg`
and `fd` honor a repository's own `.gitignore`, `.ignore`, `.rgignore` and
`.fdignore` files and skip hidden paths, so anything an untrusted checkout lists
there is silently absent from your `grep` and `find` results. Reach for
`command grep` / `command find` (or `export _DEN_WRAPPERS=0`) when auditing such
a tree, or pass the tools' own overrides, `rg --no-ignore --hidden` and
`fd --no-ignore --hidden`.

A file name can also reach a modern tool as an option. A glob such as `*` puts
the names it matches among the arguments, and `rg`, `fd` and `bat` read a word
that starts with `-` as an option, some of which run a program (`rg --pre` and
`--hostname-bin`, `fd -x` and `-X`, `bat --pager` with `--paging=always`): in a
checkout with a file named `--pre=sh`, a typed `grep needle *` ran `sh` on every
file `rg` searched. So typed `cat`, `grep` and `find` run nothing when an
argument starts with `-` and names a file (a symlink that points nowhere
included); they say which one (bash/zsh: status 2; pwsh: a terminating
error). Write such a file as `./--pre=sh`
(a glob as `./*`), or use the native command (`command grep`).
PowerShell on Linux and macOS expands a wildcard typed without quotes for a
native command itself, after the wrapper has seen it (`./*` to bare names),
so the pwsh wrappers look the names up as pwsh will; there write the wildcard
with a full path (`$PWD/*`), or turn the wrappers off. On Windows, cmd and
PowerShell pass `*` on as it is, and `bat` expands it itself, one word at a
time: `cat ???* *` beside files named `--`, `--pager=cmd` and
`--paging=always` could give it the pager options from the first word and a
`--` from the second. So `cat` there expands each wildcard first (cmd with
its own `for`, PowerShell as it does on Linux and macOS), runs nothing when a
match starts with `-` (cmd: write the wildcard as `.\*`; PowerShell:
`$PWD/*`), and hands `bat` the names in a form its own expansion leaves
alone: cmd puts each in quotes, PowerShell gives the full path of a name
that holds `[` or `]`. cmd doubles the backslashes a word ends in (`dir\`),
which `bat` would otherwise read as escaping the closing quote. cmd splits a
word at `=`, `,` and `;`, as it does for its own commands, so such a name
goes in quotes there. `cat` also hands `bat` a last `--paging=never` after
the names, which wins over any `--paging` before it, and refuses a `--`,
after which `bat` would read that word as a file name. PowerShell's `cat`
does both on every system; it drops a bare `--` typed to `cat`, but a quoted
`'--'`, or a second `--`, reaches it. `cat` there expands file names only:
`bat` would expand an option or an option's value too, and expanding one as a
name would make it a file. So it runs nothing
when a word that starts with `-` holds a wildcard character
(`--file-name=*.py`), or when the value of an option that takes it from the
next word does (`-l '*'`, `--map-syntax '*.h:C++'`; the options `bat --help`
lists with a value); run `bat` (PowerShell: or `catw`) by name for those. The
wildcard characters are `*` and `?` in cmd, whose `for` takes `[` and `]` as
they are and whose quotes keep `bat` from expanding them, and `* ? [ ]` in
PowerShell. cmd splits an unquoted `--file-name=*.py` into `--file-name` and
`*.py`, so there the rule for values covers it.
`rg` and `fd` expand no wildcards themselves, so cmd's `grep`
and `findw` hand them `*` unexpanded. The `w`-suffix forms and `ripgrep` run
the tool as typing its name does, without this check.

On Linux and macOS, PowerShell expands each argument of a program that holds
`*`, `?`, `[` or `]` against the files there, and a leading `~` to your home
folder, unless the code that calls the program writes it in quotes; on Windows
PowerShell 7.6 expands the `~` only. A function that hands its arguments on to a
program therefore had every one of them expanded, a quoted one too: `grep
'foo*' notes.txt` beside `foo1` and `foo2` searched for `foo1`. den's
PowerShell wrappers, the git and docker shortcuts, `uv`, `pip`, `python`,
`vv`, the ffmpeg helpers and `y` now hand on a word you quoted, or a value
from a variable, as it is, and expand only a word typed without quotes, as
typing the program's name does (`grep needle *`, `ls ~/src`). `-c:v` reaches
the program as one word, as in bash and zsh (PowerShell splits it into `-c:`
and `v`). A call den cannot read back (one with two splats, or from a host
that does not give the command line) hands every word on as it is.

Ways to get the native command:

- **One-off (POSIX):** prefix `command`, e.g. `command ls -la --color=never`.
  This bypasses the wrapper for that single call.
- **This session:** run `toggle-wrapper` or its short name `tgl-wr` (flips
  `_DEN_WRAPPERS`), or `export _DEN_WRAPPERS=0` (PowerShell:
  `$env:_DEN_WRAPPERS = '0'`).
- **Silence the notice** (without changing behavior): `_DEN_WRAPPER_LOG=0`.

The `w`-suffix forms (`catw`, `findw`, `grepw`, `lsw`) always use the modern
tool, ignoring the toggle, and print no notice. cmd has only `findw`, and no
`find` wrapper: typed `find` there stays Windows' `find.exe`, which reads piped
text (`netstat -ano | find "8080"`) where `fd` reads none. PowerShell's `find`
on Windows hands a call with input piped in to `find.exe` too, wrappers on or
off, and puts the text to look for in the double quotes `find.exe` needs
(PowerShell drops the ones you type); a call without piped input runs `fd`.

On bash/zsh a wrapper that replaces a native command (`ls`, `cat`, `grep`,
`find`) runs the modern tool only when typed at the prompt (`eval` and `$(...)`
typed there, a line a typed `again` replays, and a snippet a typed `snippet
run` or `snippet pick` runs count as typed). Run by a function, your own
included, or by a sourced file, it runs the native command that code was
written for, and den's `cd` is `builtin cd` there too. A function that relied
on such a wrapper now gets the native tool; call the modern tool by name or
through its `w`-suffix form. den's own names (`la`, `ll`, `lla`, `lt`, `llt`,
`ripgrep`) replace nothing and stay modern anywhere. The check is bash's
`FUNCNAME` / zsh's `funcstack` call stack (`_den_typed` in `_helpers.sh`).

On PowerShell, piping objects into a wrapper that resolves to a modern tool,
microsoft/coreutils, or a native exe (e.g. `Get-ChildItem | wc -l`) sends the
formatted text representation of those objects, not the objects themselves, so
counts and matches reflect the rendered output. Use file arguments, or the
native PowerShell cmdlets, when you need object-accurate results.

## Command reference

### Navigation
| Command | What it does |
|---------|--------------|
| `cd` | zoxide jump when wrappers are ON, `builtin cd` when OFF; zoxide only for a `cd` typed at the prompt with no option, in every shell (an option such as bash's `-P` or pwsh's `-Path` / `-LiteralPath` goes to plain cd) |
| `cdi` | zoxide interactive pick |
| `zd` / `zdi` | always zoxide (ignore the toggle); cmd also has `z` / `zi`, each on a line of its own |
| `back [N]` / `fwd [N]` | go N entries back / forward in this session's directory history, browser-style (default 1) |
| `back -l` / `back -i` | list the history / pick an entry with fzf (no `-i` on cmd); see COMMANDS.md |
| `up [N]`, `.1`..`.9` | go up N directories (`..` = up 1; no `.1`..`.9` on pwsh, which reads `.1` as the number 0.1) |
| `mkcd DIR` | `mkdir -p` then `cd` |
| `cdf` | fuzzy-find a subdirectory and cd into it (needs `fd` + `fzf`) |
| `c` | clear the screen |

### Files
| Command | What it does |
|---------|--------------|
| `dg [ALGO] FILE...` | hash files; ALGO is md5/sha256/sha512 or 5/256/512, default sha256 (several: hash and name per line) |
| `dg [ALGO] FILE HASH` | check FILE against an expected hash (the algo follows the hash's length) |
| `dg -e [ALGO] A B` | do A and B have the same content? |
| `dg -c SUMSFILE...` | verify checksum files, GNU or BSD lines, like `sha256sum -c` |
| `digest ...` | the older name of `dg`, same forms |
| `mkfile SIZE PATH` | create a dummy file (e.g. `mkfile 10M test.bin`), or resize an existing file and keep its content up to that size, in every shell |
| `extract ARCHIVE...` / `xt` | auto-detect and extract each archive; a failure is reported and the rest still run (exit 1 if any failed). Formats: tar.gz/tgz, tar.bz2/tbz2, tar.xz/txz, tar.zst/tzst, tar, zip, 7z, rar; single file: gz, bz2, xz, zst |
| `archive OUT FILES...` / `pk` | create an archive (format from `OUT` extension); every argument after `OUT` is a source, never an option. Formats: tar.gz/tgz, tar.bz2/tbz2, tar.xz/txz, tar.zst/tzst, tar, zip, 7z; single file: gz, bz2, xz, zst (one source) |
| `y` | yazi file manager (returns you to the dir you exit in) |
| `again [N]` / `sagain` | re-run the Nth previous command (`sagain` = with sudo); on PowerShell a variable or function the line makes is not kept unless it is global (see Command snippets, below) |

### Python / uv
| Command | What it does |
|---------|--------------|
| `py` `python` `python3` | `uv run python` (uses the active venv's version), `--version` / `-V` too; in a project (a `pyproject.toml`, `.venv`, `pyvenv.cfg`, `uv.toml`, or `.python-version` / `.python-versions` that names a path or something in the current directory, here or above, or where `UV_WORKING_DIR`, `UV_WORKING_DIRECTORY` or `UV_PROJECT` points uv run, which uv run would build or run code from), a python directly |
| `pip` `pip3` | an active venv's own pip, else `uv pip` into it, reading your own uv.toml alone (`uv --config-file <it> pip`, or `uv --no-config pip` without one), not a clone's, which pip never reads; nothing with no venv active (`va` one, or type `uv pip`) |
| `uv` | injects `--python` for `uv run` when a venv is active; `uv run` itself is not guarded (it builds and runs the project, as uv does) |
| `va [DIR]` | activate a venv (default `.venv`) |
| `vd` | deactivate |
| `vv` / `vva` | `uv venv` (create / create + activate: `vva [name] [uv venv options]`, the name first, default `.venv`, activates the venv uv made, a new one only and none for `--help` or `--version`, and fails where it activates none, on pwsh with a terminating error); in a project (here, or where `--directory`, `--project` or their variables point uv), as for `python`, `uv --no-config venv`, with `--config-file <your uv.toml>` when you have one |
| `toggle-uv` / `tgl-uv` | flip the uv override (`_DEN_UV_OVERRIDE`) |

On pwsh `vd` requires a `deactivate` function; an executable on PATH cannot
restore this shell's environment. If the venv was activated outside this
session (for example by a parent shell), leave it in the shell that activated
it, or manually clear `$env:VIRTUAL_ENV` and remove the venv's `Scripts`
(Windows) or `bin` (Linux/macOS) entry from `$env:PATH`. Starting another shell
from this one inherits the active venv too.

On pwsh every refusal by `va`, `vd`, `vv`, `vva`, `pip` / `pip3` and `python` /
`python3` / `py` fails with a terminating error: `$?` is false and
`$LASTEXITCODE` is 1 (uv's own code when `vva`'s `uv venv` failed).
Neither the part after `&&` nor the part after `||` runs; use `try` / `catch`
to continue. Successful `va` restores the previous `$LASTEXITCODE`, or 0
when it was unset; successful `vva` keeps uv's 0 rather than its internal
git check's code. If deactivation or activation throws, `va` and `vva` leave
`$LASTEXITCODE` 1. Internal git check and Python lookup refusals also set 1.
`vv` returns uv's exit code like a native command: a failed `uv venv` leaves
`$?` true and does not stop the line.
If the new activation script does not parse, the call terminates with code 1
and `_DEN_VENV_PYTHON` cleared. The previous venv has already been deactivated
if it supplied `deactivate`; it is not restored, and the new venv is not activated.

Redirecting an expected refusal's error output does not catch it. To inspect
the session after a refused activation, catch the error around that call:

```powershell
try { va ./env } catch { Write-Warning $_.Exception.Message }
$env:VIRTUAL_ENV
```

### Parallel file ops
| Command | What it does |
|---------|--------------|
| `pcp` `pmv` | parallel copy / move (last arg is the destination) |
| `prm` | parallel remove (interactive confirm by default) |
| `ptar` | parallel compress (`pigz`/`pbzip2`/`pxz` when available) |
| `pxargs` | `xargs` with parallel jobs (POSIX shells only) |

Backed by GNU `parallel` when present, otherwise `xargs -P`. `pcp`/`pmv`/`prm`/
`ptar` exist in bash/zsh and PowerShell (cmd has no parallel file ops); `pxargs`
is bash/zsh only.

### System / editor
| Command | What it does |
|---------|--------------|
| `path` | print PATH entries one per line |
| `ports` | listening TCP ports with the owning process |
| `code` | `code-insiders`, falling back to `code` |
| `gu` | gitui (terminal git UI) |
| `g`, `ga`, `gc`, `gco`, ... | git aliases (see `posix/aliases.sh`) |

PowerShell additionally provides `df`, `env`, `head`, `tail`, `wc`, `which`,
`touch`, `split` as functions (these are native on Unix). Media helpers live in
`posix/ffmpeg.sh` / `pwsh/ffmpeg.ps1` (e.g. `strip-audio`); see those files.

### History files are not scripts
A shell history file is a list of commands, and every shell runs it as a
script: `bash ~/.bash_history`, typed for `cat`, replays every command in it,
`rm` included, and so does `bash < ~/.bash_history`. zsh's extended format
(`: <epoch>:0;<command>`) runs too, since `:` is the null command, and the
file's mode does not matter. So den's `bash`, `zsh`, `sh` and `dash` (bash/zsh,
`posix/functions.sh`) and pwsh's `bash`, `zsh` and `sh` (Linux and macOS,
`pwsh/functions.ps1`) run nothing for a history file, and say so:

```
bash: /home/me/.bash_history is a shell history file; running it would replay every command in it. Did you mean cat?
bash: to run it anyway: command bash /home/me/.bash_history
```

- **What is refused**: the shell's script (its first argument that is not an
  option or an option's value: `-o`/`+o`, bash's `-O`/`+O`, `--rcfile`,
  `--init-file` and zsh's `--emulate` take one; on pwsh, read after pwsh has
  expanded the wildcards, so that of `bash run-*` only the first match is the
  script, and the others are its arguments), when it is a file that is:
  - the same file, also through a symlink or a hard link, as `$HISTFILE`,
    `~/.bash_history`, `~/.zsh_history`, `~/.zhistory`, `~/.histfile` or
    PSReadLine's `ConsoleHost_history.txt` (in `powershell/PSReadLine` under
    `$XDG_DATA_HOME`, else `~/.local/share`; on pwsh also its
    `HistorySavePath`);
  - or named `.<something>_history` (`.python_history`, `.node_repl_history`,
    `.psql_history`, ...), or `<host>_history.txt` in a `PSReadLine`
    directory.

  And on bash/zsh, when the shell has no script or its options leave stdin
  mode on (`-s`, bash's `+s`, zsh's `--shinstdin`, `--stdin` or
  `-o shinstdin`, and sh/dash's `-o stdin`), its
  standard input (`bash < ~/.bash_history`), when that is the same file as one
  in the first list. Standard input is recognized only that way, not by its name,
  which no shell builtin can read: `bash < project/.python_history` runs.
  `+s` cancels `-s` in zsh and dash; in bash, `+s` enables stdin mode
  just as `-s` does. For `sh`, which may be bash or dash, den checks both
  the first operand as a script and standard input after `+s`, refusing if
  either is a history file. PowerShell checks the operand because it cannot
  inspect standard input. Zsh's named disabling forms and sh/dash's
  `+o stdin` work too. The last setting before the first operand wins.
- **What runs as before**: any other script (one named `history.sh` too),
  `bash -c '...'` (the commands come from the string, even
  `bash -c 'cat ~/.bash_history'`), a script whose own standard input is a
  history file (`bash dedupe.sh < ~/.bash_history`), and a syntax check:
  `bash -n ~/.bash_history`, or no-exec turned on another way (`-o noexec`,
  zsh's `+o exec` or `--no-exec`) and not off again before the script
  (`+n`, `+o noexec`, zsh's `-o exec`), reads the commands and runs none. The
  wrapper runs the real program (`command bash`) with the same arguments. On
  bash/zsh the check uses shell builtins only (`[ -ef ]`), no subshell and no
  other program; pwsh asks `/bin/sh`'s `[ -ef ]` once when the script is a
  file. On pwsh, a program that exits non-zero leaves `$?` false, as when it
  is typed by its path (`bash -c 'exit 3' || ...` runs the right side), and
  `$LASTEXITCODE` its exit code.
- **The refusal**: the message above on stderr (the path as the shell
  passed it, `~` expanded), status 2, nothing run. On pwsh it is a
  terminating error, with `$LASTEXITCODE` 2, and the line to run it anyway
  names the program's full path, which pwsh runs without den's function:
  `/usr/bin/bash ~/.bash_history`.
- **To run it anyway**: the line den prints, `command bash <file>` (with your
  other arguments, and `< <file>` for standard input); on pwsh the program's
  full path.
- **Your aliases**: an alias named `bash`, `zsh`, `sh` or `dash`, set before
  den loads or after, stays, and the shell expands it before it runs the
  function. One that calls the name again (`alias bash='bash --norc'`) still
  ends in den's function, which then checks the alias's options too; one that
  names the program's path or `command` (`alias sh='command sh'`,
  `alias dash=/usr/bin/dash`) goes around the check for that name.
- **Not covered**: a pipe (`cat ~/.bash_history | sh`: a pipe is any input,
  and pwsh has no `<`, so there only the script is checked); standard input
  known only by its name (above); a shell named by its path (`/bin/bash`), or
  started by `exec`, `sudo`, `env`, `xargs` or any other program; a shell
  where den is not loaded (a script, `bash --norc`); on pwsh, a call from a
  script or a function (den's version is the one typed at the prompt, as for
  its other commands there); and Windows, whose `bash` is WSL's or Git's,
  reading paths of its own. cmd has no such command.
- **No toggle**: the check changes nothing for any other file, and
  `command bash` is the way past it for one call. To drop it for good, put
  `unset -f bash zsh sh dash` after den's line in `~/.bashrc` / `~/.zshrc`.

### Proxy profiles
| Command | What it does |
|---------|--------------|
| `proxy add <name> <url> [no_proxy]` | register / overwrite a named profile |
| `proxy rm <name>` | remove a profile |
| `proxy ls` | list profiles (`*` marks the one active in this shell) |
| `proxy on <name>` | export `http(s)_proxy` / `all_proxy` / `no_proxy` (lower + upper case) from the profile |
| `proxy off` | unset those env vars |
| `proxy` / `proxy status` | show the active profile and current values |

Profiles are stored in `$XDG_CONFIG_HOME/den/proxy.conf`. `on` / `off` only set
or clear environment variables in the **current shell** (no global tool config
such as `~/.gitconfig` is touched), so the active profile is tracked per-shell
in `_DEN_PROXY_ACTIVE` and never disagrees with another shell. `proxy` is in
bash/zsh and PowerShell, and a machine's pwsh and bash share the profile store.
`localhost,127.0.0.1,::1` are always excluded; a profile's own `no_proxy`
entries (comma-separated, e.g. `.corp.example.com,10.0.0.0/8`) are added on top.
The one exception is `no_proxy = *`, which stays standalone (bypass everything).

A url may carry a password (`http://user:password@host:port`). `add`, `on`,
`ls` and `status` print it as `user:***@host:port`; `proxy.conf` and the
exported variables keep the real value. On Linux and macOS `proxy.conf` is
`0600` and `$XDG_CONFIG_HOME/den` `0700`, whatever the umask: each write sets
them, so a store an older den left readable is tightened too. A `proxy.conf`
that is a symlink stays one: `add` and `rm` write through it in both shells.

The line that typed such a url (`proxy add corp http://al:S3cr3t@p.corp:8080`)
stays out of the shell's history file; a `proxy add` line without a password
is saved as usual. den finds the line by its text, with the quotes left out:
the word `proxy` (not part of a name or a path such as `~/proxy`, `myproxy` or
`$wc.Proxy`; on pwsh in upper or lower case), blanks, the word `add`, and
after it a `:` before the last `@` once each `://` is taken out. So on zsh and
pwsh a line that only looks like one (`echo proxy add c http://al:pw@p`) is
left out too, and in every shell `proxy add` behind an alias is not seen.
`proxy` changes no history setting, so the ones in effect still apply:
`HISTIGNORE` / `HISTCONTROL` (init.bash keeps a value set before it and adds to
it; see Load flow and caches, below), `HISTORY_IGNORE` (init.zsh sets it as it loads, so a
value set before it is replaced) and a `zshaddhistory` of your own, and an
`AddToHistoryHandler` set before init.ps1 (den's handler chains to it, and a
line it leaves out stays out).

- **bash**: `proxy add` takes the line out of the history list (`history -d`)
  before bash writes `$HISTFILE` (at exit, or from a `history -a` in
  `PROMPT_COMMAND`). In a subshell (a pipe, `$(...)`) it cannot: it prints the
  `history -d N` that takes the line out of the list, and a history file
  written after each command (`history -a` in `PROMPT_COMMAND`) has the line
  by then, so take it out of that file by hand. A setup that writes the
  history before a command runs (`history -a` in `PS0` or a DEBUG trap) has
  written the line already, and with `shopt -u cmdhist` a `proxy add` inside a
  command of several lines is not found (each line is an entry of its own, and
  the last one is not it).
- **zsh**: a `zshaddhistory` hook (added with `add-zsh-hook`, next to yours)
  does not save the line; it can still be recalled until the next line runs.
  The hook answers 1, not 2 (memory only), because `fc -W`, which `reload`
  runs, and `fc -A` write a line kept in memory only to the file.
- **pwsh**: init.ps1's history handler keeps the line in PSReadLine's memory
  only (`MemoryOnly`, PSReadLine 2.2+), so it can be recalled in this session;
  PSReadLine 2.0 (Windows PowerShell 5.1's) has no such answer, and there the
  line is not kept at all.

### Command snippets
Save favorite commands by name and run them later, instead of `history | grep`.

| Command | What it does |
|---------|--------------|
| `snippet save <name> '<command>'` | save a command exactly as typed (or pipe it via stdin, first line only); alias `snip` |
| `snippet save <name> <word...>` | save the words, each quoted again if it needs it, and print the saved line |
| `snippet ls` | list saved snippets |
| `snippet show <name>` | print a snippet's command (no run) |
| `snippet run <name>` | run a snippet |
| `snippet rm <name>` | delete a snippet |
| `snippet pick` / `snippet` | fzf-select a snippet and run it |

Snippets are stored in `$XDG_CONFIG_HOME/den/snippets` (`name<TAB>command`; the
name is `[A-Za-z0-9_-]`, the command may contain anything on one line). `run` and
`pick` echo the command, then `eval` it in the **current shell** (you saved it,
so it is trusted), which lets it `cd`, set vars, and use the current environment.
PowerShell runs it with `Invoke-Expression` inside a function, as `again` runs
the line it re-runs: it can `cd`, set `$env:` variables and read the session's
variables, but a variable, function or alias it makes (`$x = 1`,
`function f {...}`, `Set-Alias`), itself or through a script it dot-sources
(`. ./env.ps1`), is gone when it ends. Make one global to keep it in the
session: `$global:x = 1`, `function global:f {...}`, `Set-Alias -Scope Global`.
`pick` needs `fzf`; without it, use `snippet run <name>`. `snippet` is in
bash/zsh and PowerShell, and a machine's pwsh and bash share the snippet store.

`save` takes the command in one of these forms:
- **One argument** (`snippet save cnt 'grep -c ">" seqs.fa | tee n.txt'`) or
  **stdin** (`echo 'make -j8 test' | snippet save t`): stored exactly as given.
  A snippet is one line: from stdin `save` reads only the first line and drops
  the rest, and it refuses one argument that holds a newline. This is the form
  for pipes, redirections, `;` and `&&`.
- **Several words** (`snippet save clean rm "My File.txt"`): the shell has
  already taken the quotes off each word, so `save` puts single quotes back
  around each word that holds a blank or a character the shell would read
  (`$ ; | & > < ' " * ? ~`, ...) and prints the line it saved
  (`snippet: saved 'clean' -> rm 'My File.txt'`); `run` then sees the same
  words. bash/zsh write a `'` inside as `'\''`, pwsh as `''`. pwsh hands
  `snippet` values, not text: a first word that needs quotes is saved as
  `& '<path>'`, so it still runs as a command; a quoted word that starts like
  a number (`'007'`, `'1kb'`) or with a dash (`'-Verbose'`, `'--'`) stays a
  string, while a parameter typed bare (`-Recurse`) is saved bare (pwsh takes
  a bare `--` itself, so it never reaches `save`: quote it); `$true`,
  `$false`, a `{ ... }` block and a list `a,b` come back as they were; any
  other value (a hashtable, say) is saved as its text. A `$var` or `$(...)`
  you did not quote was expanded by the shell before `snippet` ran, so the
  saved line holds its value from that moment, and one you quoted is saved as
  literal text. bash/zsh do the same with a glob (`*.txt`) or `~` you did not
  quote, against the files there at that moment (a glob that matches nothing
  reaches `save` as is in bash, and is saved quoted). pwsh leaves globs and
  `~` to the command it runs, so they reach `save` as typed and are saved
  quoted like the other characters above: on pwsh `snippet save l ls *.txt`
  saves `ls '*.txt'`, which looks for a file named `*.txt` when it runs. To
  have any of these expanded each time the snippet runs, use the one-argument
  form (`snippet save h 'echo $HOME'`, `snippet save l 'ls *.txt'`).

The store is shared, but a snippet is saved in the syntax of the shell that
saved it, so one saved in bash/zsh may not run in pwsh, or the other way round.
On Linux and macOS the store is `0600` in a `0700` `$XDG_CONFIG_HOME/den`, like
`proxy.conf` (a saved command may hold a token). A store that is a symlink, into
a dotfiles repo say, stays one: `save` and `rm` write through it in both shells.

### Cheatsheets
Browse den's bundled cheatsheets offline. Deploy them first with
`den install cheatsheets`.

| Command | What it does |
|---------|--------------|
| `cheat` | fzf-pick a cheatsheet and render it (needs `fzf`) |
| `cheat ls` | list available cheatsheets |
| `cheat <name>` | render the cheatsheet whose path matches `<name>` (fzf-picks when several match) |

Cheatsheets live under `$XDG_DATA_HOME/den/cheatsheets` (default
`~/.local/share/den/cheatsheets`), rendered with `bat` when available, else
`cat`. The `<sheet>.den.bak` (and `.den.bak.N`) copies `den install
cheatsheets --force` keeps of sheets it replaced are not listed; any other
name is. bash/zsh and PowerShell.

## Hardware info in the prompt

The starship prompt shows your CPU and GPU. `hwinfo.sh` detects them once and
exports `STARSHIP_CPU_*` / `STARSHIP_GPU_*`.

- Detection is cached **machine-locally and per-boot**: POSIX writes
  `$XDG_RUNTIME_DIR/den-hwinfo.<machine-id>.sh` (mode 600); PowerShell
  caches under LocalAppData keyed by `$COMPUTERNAME`. This keeps a shared or
  synced `$HOME` from showing one machine's hardware on another.
- A detection that recognizes no CPU or GPU name (Windows on ARM, say) is
  cached too, so it does not run again at every start: the POSIX cache then
  holds only its `_DEN_HWINFO_CACHED=1` end line, the PowerShell one the
  comment line cmd writes for the same case. A shell that inherits
  `STARSHIP_*` values reads no cache at all.
- `toggle-hwinfo` (short: `tgl-hw`) shows/hides the info in the prompt.
- `refresh-hwinfo` clears the cache, and unsets this shell's
  `STARSHIP_CPU_*` / `STARSHIP_GPU_*` values and the ones `toggle-hwinfo`
  saved, so the next shell re-detects, a `reload` or a child shell included
  (either would inherit the old values). The prompt shows no CPU or GPU until
  then.

## Tab completion (pwsh)

`completion.ps1` brings bash-like Tab completion to PowerShell (pwsh only; an
extra, installed with `den install shell`):

- **Tab shows a menu** (`Set-PSReadLineKeyHandler -Key Tab MenuComplete`), like
  the zsh menu-select on Linux, for everything PowerShell completes natively
  (cmdlets, parameters, paths, module argument completers).
- **Per-tool completers** for `docker`, `gh`, `uv`, `rustup`: each tool's
  generated PowerShell completion script (the subcommand varies per tool) is
  cached under LocalAppData (via the shared `Initialize-Cache`, validated by
  `Test-CacheSafe`) and sourced, so `docker run <Tab>` etc. complete. Each is
  skipped when the tool is absent. `uv`'s (about 750 KB) and `rustup`'s are
  sourced at the first Tab after the command, not at startup.
- **git** branch/remote completion comes from `posh-git`, but only when it is
  already installed (it is a heavy module, so it is never force-installed or
  imported when absent).

Add a tool by dropping one
`$_c = Initialize-Cache '<tool>' @('completion', 'powershell') 'completion'; if ($_c) { . $_c }`
line in `completion.ps1` (adjust the subcommand: `gh` uses `completion -s`, `uv`
uses `generate-shell-completion`, `rustup` uses `completions`). The dot-source
must stay at the file's top level (global scope), not inside a function, or some
completers (docker's) silently fail. A script sourced this way costs startup
time in every session, a very large one (e.g. `kubectl`, `helm`) measurably.
One that only registers a self-contained `Register-ArgumentCompleter -Native`
script block (clap's, as `uv`'s and `rustup`'s) can wait for the first Tab
instead: `if ($_c) { _DenLazyCompleter '<tool>' $_c }`. Cobra's (`docker`'s,
`gh`'s) cannot: their completer calls helper functions the script defines,
which need the global scope.

## Layout

```
shell/
  posix/       core config for bash/zsh (sh-compatible)
    _helpers.sh   wrapper generator (_wrap), PATH, cache init, toggle-wrapper/tgl-wr
    wrappers.sh   the ls/cat/grep/find wrapper definitions
    functions.sh  file/navigation/history utilities
    aliases.sh    navigation / git / docker aliases
    python.sh     uv + venv workflow
    parallel.sh   pcp/pmv/prm/ptar
    ffmpeg.sh     media helpers
    hwinfo.sh     CPU/GPU detection for the prompt
    bin/          standalone POSIX executables (fixids: fast, filtered,
                  parallel chown -- a faster fixuid; self-documented, -h)
  pwsh/        PowerShell port (init.ps1 entry; coreutils.ps1 reimplements UNIX tools)
  cmd/         Windows CMD command shims (cmd/bin/*.cmd, typed through the Clink
               aliases starship.lua defines; never on PATH) + starship.lua
  bash/init.bash   entry point sourced from ~/.bashrc
  zsh/init.zsh     entry point sourced from ~/.zshrc
  starship/starship.toml   prompt configuration
```

`shell/posix/bin/` holds standalone executables (not sourced config).
`den install shell` offers to copy them to `~/.local/bin` (already on PATH via
`_init_path`): pass `--bin` to install without asking, `--no-bin` to skip, or
answer the y/N prompt on an interactive POSIX run (default no). They need GNU
coreutils/findutils and are never installed on Windows. `den uninstall shell`
removes them (keeping any you modified, and never deleting `~/.local/bin`
itself).

## Load flow and caches

`~/.bashrc` -> `init.bash` -> `_helpers.sh` -> `_init_path` -> `_source_all`
(wrappers, functions, aliases, hwinfo, python, ffmpeg, parallel) -> cached init
of zoxide and starship. zsh and PowerShell mirror this.

- History: init.bash sets `HISTSIZE` / `HISTFILESIZE` to 8192, replacing
  values set before it, and turns on `histappend`. Without a `HISTCONTROL` it
  sets `ignoreboth`. It keeps a `HISTCONTROL` set before it (above den's line
  in `~/.bashrc`, or in the environment) and adds `ignorespace` when neither
  `ignorespace` nor `ignoreboth` is in it, for example on Fedora and RHEL,
  where `/etc/profile` exports `ignoredups` (`ignoredups` becomes
  `ignoredups:ignorespace`, and an empty value becomes `ignorespace`), so a
  line typed with a leading space stays out of the history. To have such
  lines saved, set `HISTCONTROL` after den's line in `~/.bashrc`. To
  `HISTIGNORE` it adds the patterns that keep `again` / `sagain` lines out of
  the history, after yours, each once however often it loads. init.zsh sets
  `HISTFILE`, `HISTSIZE` / `SAVEHIST` (8192) and `HISTORY_IGNORE` (the
  `again` / `sagain` pattern) as it loads, replacing values set before it,
  and turns on `HIST_IGNORE_SPACE`, so a line typed with a leading space
  stays out of the history there too. zsh keeps such a line until the next
  one runs, so it can be recalled and edited until then, and then drops it;
  it does not write it at exit either. To drop it at once, type a space and
  press Enter. To have such lines saved, `unsetopt HIST_IGNORE_SPACE` after
  den's line in `~/.zshrc`.
- `~/.cache/shell/` holds the zoxide/starship init caches. Each one's first
  line is a key, the binary's path and the arguments it was made with; a cache
  is made again when that line differs (the tool moved: starship's full init
  runs starship by the path it had; or init.bash/init.zsh changed the
  arguments) or the binary is newer than the cache. A run that fails or prints
  nothing is not cached. They are sourced only if they are a regular file owned
  by you (symlink and owner guarded).
- PowerShell keeps its caches (zoxide's init, starship's full init, the
  completion scripts) under LocalAppData's `shell-cache`, keyed the same way:
  the tool's file (the one a symlink leads to), its length and modification
  time, and the arguments; for a scoop shim, which stays the same file when
  the tool upgrades, also the program its `.shim` file names. Each PowerShell
  edition keeps its own, `<tool>-<suffix>.Core.ps1` (pwsh 7) and
  `<tool>-<suffix>.Desktop.ps1` (Windows PowerShell 5.1), both UTF-8 with a
  BOM. It finds each tool by walking `$env:PATH` itself (`_DenFindApp`), not
  through `Get-Command`, whose lookups took tens of milliseconds of every
  start.
- `reload` clears the caches and restarts the shell, which rebuilds them.
  bash/zsh `exec` a new shell. pwsh cannot, so it starts the same pwsh with
  the same launch arguments (less `-WorkingDirectory`: it stays in the current
  directory), waits for it, and exits with its exit code; each reload nests one
  more pwsh process, up to 8 in a row (see `COMMANDS.md`).

## Toggles and environment

| Variable | Effect |
|----------|--------|
| `_DEN_WRAPPERS=0` | use native commands instead of modern tools |
| `_DEN_WRAPPER_LOG=0` | silence the wrapper notice (printed on every wrapped call that runs the modern tool) |
| `_DEN_COREUTILS=<path>` | use a specific microsoft/coreutils binary, e.g. `C:\Program Files\coreutils\coreutils.exe` (Windows) |
| `_DEN_COREUTILS=0` | disable the microsoft/coreutils tier (Windows) |
| `_DEN_UV_OVERRIDE` | uv python/pip override state (via `toggle-uv` / `tgl-uv`); a shell started with `0` loads no override |
| `_DEN_HWINFO_HIDDEN` | hardware info hidden in the prompt (via `toggle-hwinfo` / `tgl-hw`); a shell started with `1` keeps it hidden |
