# den command reference

Every command den's shell environment adds, grouped by task, with where each one
is available. This is a map of the surface; for the how and why (the wrapper
dispatch model, toggles, install flags) see [`shell/README.md`](shell/README.md)
and, for the `den` CLI, [`den/README.md`](den/README.md).

## How to read this

- **bash/zsh** = the POSIX shell config (`shell/posix/*.sh`), **pwsh** = the
  PowerShell port (`shell/pwsh/*.ps1`), **cmd** = the Windows Command Prompt /
  Clink port (`shell/cmd/`).
- `✓` provided, `—` not provided, `native` the OS already ships it (den does not
  add its own). cmd is a deliberately thinner subset; a `—` in the cmd column is
  usually intentional, not an oversight.
- These are shell-sourced commands (aliases/functions/wrappers). In **bash/zsh**
  they are all interactive-only. In **pwsh** the wrappers, aliases, coreutils,
  completion and `cd` load only in an interactive session; the other helpers
  (functions, python, ffmpeg, parallel, snippet, cheat, proxy, hwinfo) load whenever
  the profile is sourced. Many commands also load only when their tool is present
  (uv, ffmpeg, zoxide, fzf, lsd/bat/fd/rg). The one exception is the standalone
  `fixids` executable (below), which lives on `PATH` and runs from any context.
- In **pwsh**, a command den defines in place of one the session already had when
  den loaded (`ls`, `cat`, `cd`, `rm`, `cp`, `mv`, `mkdir`, `gc`, `gcm`, `gl`, `gps`,
  `gu`, `python`, `pip`, `uv`, ...) is den's only when typed at the prompt of
  an interactive session, or in a line that a typed `again`, `snippet run` or
  `snippet pick` replays. Anywhere else (a script or a module run from the session,
  a function, a script block such as `ForEach-Object`'s, a `pwsh -File` or
  `-Command` run) the name runs what it ran before den loaded, with the same
  arguments and pipeline input: a script's `gps` is `Get-Process`, and on Windows
  its `ls` is `Get-ChildItem` and its `rm` is `Remove-Item`. "Had" means an alias
  or a function, or a program in a folder of the `PATH` den loaded with (den's own
  cmd shims aside), looked up the first time a script calls the name: a den command
  that shares its name with such a program counts as taking it over (on a Linux
  with Perl's `ptar`, a script's `ptar` is that one). A command den adds that names
  nothing else (`archive`, `extract`, `proxy`, `snippet`, `mkcd`, `dg`, `pcp`, the
  `ll`/`la`/`lt` and w-suffix wrappers, and on Windows `head`, `tail`, `wc`,
  `touch`, `which`, ...) works in scripts too, including a script that runs
  `Set-StrictMode -Version Latest` (strict mode then applies inside den's functions
  too, and they are written for it). A profile can also set strict mode before it
  loads den. `Get-Command` still reports den's version of a name, and a script that
  runs the object it returns (`& (Get-Command gps)`) runs den's version.
- In **bash/zsh**, den's `cd` and the wrappers that replace a native command
  (`ls`, `cat`, `grep`, `find`) do den's part only when typed at the prompt
  (`eval` and `$(...)` typed there count, and so do a line a typed `again`
  replays and a snippet a typed `snippet run` or `snippet pick` runs). Run by a
  function, your own included, or by a sourced file such as `~/.bashrc`, `cd`
  is `builtin cd` and each of those wrappers runs its native command, which is
  what such code was written for. A function of yours that relied on one of
  them (`grep` running `rg`, say) now gets the native tool: call `rg` / `fd` /
  `bat` / `lsd` by name there, or the `*w` names (`grepw`, `findw`, `catw`,
  `lsw`), which always run the modern tool. den's own names (`la`, `ll`, `lla`,
  `lt`, `llt`, `ripgrep`) replace nothing and run `lsd` / `rg` anywhere. `cd`
  with an option (`-P`, `-L`, ...) is always `builtin cd`, since zoxide would
  read the option as a keyword to search for.
- In **cmd**, they are Clink aliases (doskey macros) for the shims in
  `%LOCALAPPDATA%\clink\bin`, which den does not put on `PATH`. Clink expands an
  alias only where a command starts on a line typed at its prompt: at the start
  of the line, or after `|` or `&` (Clink's `doskey.enhanced`, on by default),
  not after `if`, `for ... do`, `start` or `cmd /c`. So a batch file, `cmd /c`,
  any other program and starship's own probes get Windows' commands (the real
  `python`, `pip` and `uv`), and den's own commands (`mkcd`, `dg`, `back`,
  `touch`, `head`, ...) do not exist there either. That is one difference from
  pwsh, where a script can call them.
- Modern-tool wrappers obey the `_DEN_WRAPPERS` toggle (`toggle-wrapper`) and the
  uv redirects obey `_DEN_UV_OVERRIDE` (`toggle-uv`). The `toggle-*` commands are
  pure flips on bash/zsh/pwsh (arguments are ignored); the cmd shims also accept
  `on` / `off`. Each also has a short name that does exactly what the long name
  does, in every shell: `tgl-wr` (`toggle-wrapper`), `tgl-hw` (`toggle-hwinfo`),
  `tgl-uv` (`toggle-uv`).

## Navigation and directories

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `cd <dir>` | zoxide smart-jump when wrappers are ON, typed at the prompt and given no option (bash/zsh `-P`, pwsh `-Path` / `-LiteralPath` ...), else plain cd | ✓ | ✓ | `z` |
| `cdi` | interactive zoxide jump (fzf picker) | ✓ | ✓ | `zi` |
| `zd` / `zdi` | always jump via zoxide, ignoring the wrapper toggle | ✓ | ✓ | ✓ |
| `up [N]` | go up N directories (default 1) | ✓ | ✓ | ✓ |
| `..` | go up one level | ✓ | ✓ | ✓ |
| `.1`-`.9` | go up 1..9 levels (on pwsh use `up N`: PowerShell reads `.1` as the number 0.1) | ✓ | — | ✓ |
| `mkcd <dir>` | `mkdir -p` then cd into it | ✓ | ✓ | ✓ |
| `cdf` | fuzzy-find a subdirectory (fd + fzf) and cd into it | ✓ | ✓ | — |
| `back [N]` | go N entries back in the directory history (default 1) | ✓ | ✓ | ✓ |
| `fwd [N]` | go N entries forward again, undoing `back` (default 1) | ✓ | ✓ | ✓ |
| `back -l` / `back -i` | list the history / pick an entry with fzf and go there | ✓ | ✓ | `-l` |
| `y` | launch the yazi file manager, cd to its exit directory | ✓ | ✓ | — |
| `c` | clear the screen | ✓ | ✓ | ✓ |

den initializes zoxide with `--no-cmd` in bash/zsh/pwsh, so bare `z` / `zi` do not
exist there: you jump through den's toggle-aware `cd` / `cdi` or the always-on
`zd` / `zdi`. zoxide has no cmd init, so on cmd den's `starship.lua` does that
work: it tells zoxide each directory you move to (`zoxide add`), and a line that
is just `z ...` / `zi ...` (or `zd ...` / `zdi ...`, the same) becomes a `cd /d` to
the directory `zoxide query` picks. As with zoxide's own `z`, `z` alone goes to
`%USERPROFILE%`, `z -` to the previous directory and `z <existing dir>` straight
there. This needs zoxide on `PATH` when cmd starts and Clink 1.2.16 or newer, and
works only on a line of its own (`z foo & dir` is left to cmd). The directory
reaches that line, and zoxide, through a variable (`cd /d "%_DEN_Z%"`), so a
`%NAME%` in a folder's name stays as it is instead of being expanded.

`back` / `fwd` work like a browser's back and forward buttons over this shell
session's directory history (kept in memory, never written to disk):

```
$ back -l
  3  ~/experiments/llm-test
  2  /tmp
  1  ~/projects/den
  *  ~/projects/den/shell
 +1  ~/projects/den/tests
```

- A move is recorded whatever made it: `cd`, `builtin cd` / `Set-Location`,
  `pushd` / `popd`, `mkcd`, `up`, `cdf`, `y`. zsh sees every change of
  directory; bash, PowerShell and cmd see where the shell is at each prompt, so
  two `builtin cd` / `Set-Location` on one command line count as one move (on
  bash den's `cd`, and on PowerShell den's navigation commands, record at once;
  see "How moves are seen" below). A new move after going back clears the
  forward entries; entering the same directory twice in a row is recorded once.
- `back N` moves the N-1 entries it passes over, and the directory it leaves, to
  the forward list, so `back 3` then `fwd 3` returns to the start. `back -i`
  turns the pick into the matching `back N` / `fwd N`. On pwsh the flags are
  `-List` / `-Interactive`, which `-l` / `-i` abbreviate.
- An N larger than the history says how many entries there are and stays put;
  a target that no longer exists is an error too, and that entry is dropped.
- The back list keeps 50 entries; on cmd, 25, because a cmd shim reads the whole
  list on one command line and cmd caps a line at 8191 characters.
- `cd -` is unchanged, and counts as an ordinary move.
- How moves are seen: zsh `chpwd`; bash `PROMPT_COMMAND` (den's `cd` records at
  once, other moves at the next prompt); PowerShell the prompt (den's navigation
  commands, `cd`, `cdi`, `zd`, `zdi`, `up`, `..`, `mkcd`, `cdf`, `y`,
  record at once when typed, not when a script or a function runs them, so a
  script counts only by where it ends up); cmd the Clink prompt filter in
  `starship.lua`, which keeps the lists in `_DEN_DIRBACK` / `_DEN_DIRFWD`
  (`_OLDPWD` is still set too) and tells zoxide about each move.
- On PowerShell the prompt recorder wraps the `prompt` function when den's line
  in `$PROFILE` runs, after the starship prompt den sets up there. The wrapper
  also runs zoxide's prompt hook, which starship's prompt setup drops; that is
  how zoxide learns the directories you visit. A prompt set up after that
  line (oh-my-posh, posh-git, your own `function prompt`) replaces the wrapper,
  and then only den's navigation commands and `back` / `fwd` themselves notice a
  move, and zoxide learns nothing: put any other prompt setup before den's line.

## Git shortcuts

Identical names across all three shells (posix/pwsh aliases and functions, cmd
doskey macros).

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `g` | `git` | ✓ | ✓ | ✓ |
| `ga` / `gaa` | `git add` / `git add --all` | ✓ | ✓ | ✓ |
| `gb` | `git branch` | ✓ | ✓ | ✓ |
| `gc` / `gcm` | `git commit` / `git commit -m` | ✓ | ✓ | ✓ |
| `gco` / `gsw` | `git checkout` / `git switch` | ✓ | ✓ | ✓ |
| `gd` / `gds` | `git diff` / `git diff --staged` | ✓ | ✓ | ✓ |
| `gf` | `git fetch --all --prune` | ✓ | ✓ | ✓ |
| `gl` | `git log --oneline --graph` | ✓ | ✓ | ✓ |
| `gpl` / `gps` | `git pull` / `git push` | ✓ | ✓ | ✓ |
| `gst` | `git status -sb` | ✓ | ✓ | ✓ |
| `gu` | launch the gitui terminal UI | ✓ | ✓ | ✓ |

On cmd, `gu` maps unconditionally to `gitui` (no "not installed" guard); posix/pwsh
fall back with a message.

## Docker shortcuts

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `d` | `docker` | ✓ | ✓ | ✓ |
| `dc` | `docker compose` | ✓ | ✓ | ✓ |
| `dcb` / `dcu` / `dcd` | compose `build` / `up` / `down` | ✓ | ✓ | ✓ |
| `dce` / `dcl` | compose `exec` / `logs` | ✓ | ✓ | ✓ |
| `di` / `dps` | `docker images` / `docker ps` | ✓ | ✓ | ✓ |
| `dri` / `drir` | `docker run -it` / `docker run -it --rm` | ✓ | ✓ | ✓ |

## Modern-tool wrappers (ls / cat / grep / find)

Each prefers a modern tool when installed and falls back to the native command;
all obey `_DEN_WRAPPERS` (flip with `toggle-wrapper` / `tgl-wr`). The `*w` names
always use the modern tool, bypassing the toggle. On bash/zsh `ls`, `cat`,
`grep` and `find` run the modern tool only when typed at the prompt; a function
or a sourced file gets the native command (see "How to read this"). den's own
names below (`la`, `ll`, `lla`, `lt`, `llt`) run it anywhere.

On bash/zsh and pwsh, each time a wrapper that obeys the toggle runs the modern
tool, it prints one dim line (stderr on bash/zsh); the `*w` names print nothing:

```
[den] ls -> lsd  (native: command ls, off: tgl-wr)
```

`native:` is the command that runs the native tool for one call, with the
wrapper's own fallback flags except those that only change how the output
looks, such as `--color=auto` (bash/zsh only, left out when there is no native
equivalent); `off:` turns the wrappers off for the session.
pwsh prints `[den] ls -> lsd  (off: tgl-wr)`. `_DEN_WRAPPER_LOG=0` silences the
line without changing what runs; `_DEN_WRAPPERS=0` turns the wrappers off, as
`tgl-wr` does. cmd prints no line.

On cmd, a wrapper runs the modern tool whenever `PATH` has it and ends with
the tool's exit code; the native command runs only when the tool is missing or
the wrappers are off. A `grep` with no match therefore exits 1 instead of
running `findstr` too, and a `cat` or `ls` with one bad operand prints once.
cmd has no `find` wrapper: Clink expands an alias after a `|` too, and
`netstat -ano | find "8080"` needs Windows' `find.exe`, which reads the piped
text; `fd` ignores it, looks for file names instead and exits 0 when none
match. Typed `find` is always `find.exe`; `findw` runs `fd`, whatever the
toggle, and without `fd` says so and exits 1. PowerShell's `find` on Windows
hands a call with input piped in to `find.exe` too (the text to look for in
the double quotes `find.exe` needs), and runs `fd` otherwise.

On Linux and macOS PowerShell's wrappers hand a quoted word, or a value from a
variable, to the tool as it is, and expand only a word typed without quotes,
as typing the tool's name does (`grep 'foo*' notes.txt` searches for `foo*`;
see shell/README.md, "The wrapper system").

Typed `cat`, `grep` and `find` (bash/zsh, pwsh), and cmd's `cat`, run
nothing and say why (bash/zsh and cmd: status 2; pwsh: a terminating error)
when an argument starts with `-` and names a file: a glob such as `*` puts
such names among the arguments, and `bat`, `rg` and `fd` would read them as
options, some of which run a program (`rg --pre`, `fd -x`, `bat --pager`).
Write the file as `./name` (bash/zsh: the glob as `./*`; pwsh: a full path
such as `$PWD/*`; cmd: `.\*`), or use the native command. On Windows, where
`bat` would expand a wildcard itself, `cat` expands it first, hands `bat` the
names in a form its own expansion leaves alone, and ends `bat`'s arguments
with `--paging=never`, as PowerShell's `cat` does on every system. cmd's and
PowerShell's `cat` refuse a `--` (PowerShell's on every system), after which
`bat` would read that last word as a file name. On Windows `cat` expands file
names only, and runs nothing when an option, or the value of an option that
takes it from the next word, holds a wildcard character (`--file-name=*.py`,
`-l '*'`): run `bat` by name for those (see shell/README.md, "The wrapper
system").

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `ls` | `lsd` → native `ls` / `dir` | ✓ | ✓ | ✓ |
| `la` / `ll` / `lla` | all / long / long-all listings | ✓ | ✓ | ✓ |
| `lt` / `llt` | tree / long tree | ✓ | ✓ | ✓ |
| `cat` | `bat` → native `cat` / `type` | ✓ | ✓ | ✓ |
| `grep` | `rg` → native `grep` / `findstr` | ✓ | ✓ | ✓ |
| `find` | `fd` → native `find` | ✓ | ✓ | native (`find.exe`) |
| `ripgrep` | `rg` passthrough (no fallback) | ✓ | ✓ | — |
| `catw` / `findw` / `grepw` / `lsw` | always bat / fd / rg / lsd | ✓ | ✓ | `findw` only |
| `toggle-wrapper` / `tgl-wr` | flip the wrappers on/off (`_DEN_WRAPPERS`) | ✓ | ✓ | ✓ |

On Windows PowerShell 5.1, `lt` / `llt` need `lsd`: without it (or with the
wrappers off) they stop with an error that they require PowerShell 7+ (pwsh).

On Windows, `cp` / `mv` / `rm` / `mkdir` / `rmdir` gain Unix-flag behavior via
microsoft/coreutils when it is installed (pwsh only); otherwise they keep the stock
PowerShell cmdlet behavior.

## Unix coreutils (Windows fills a gap)

pwsh and cmd add these on Windows because Windows lacks them; bash/zsh, and pwsh on
Linux and macOS, keep the real tools. The cmd shims are positional-only (no GNU
flags, no pipe input). On pwsh, `df` ignores flags such as `-h`.

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `head` / `tail` | first / last N lines | native | ✓ | ✓ (positional) |
| `wc` | line / word / char counts | native | ✓ | ✓ (positional) |
| `which` | locate a command on PATH | native | ✓ | ✓ |
| `touch` | create each file, or update its timestamp | native | ✓ | ✓ |
| `df` | disk free space | native | ✓ | — |
| `env` | print env / run with VAR=val overrides | native | ✓ | — |
| `split` | split a file into chunks | native | ✓ | — |

cmd's `wc` reads the file once: lines are line feeds (blank lines count, a last
line without one does not, as in GNU `wc -l`), words runs of non-blanks, and
characters the text's length with its line ends. A file it cannot read
(missing, a folder, no access, or none named) is an error: it prints no counts
and exits 1. pwsh's `wc` reports each file it cannot read, as GNU `wc` does,
counts the others, and then fails with one more error, so `$?` is false and
`pwsh -Command` exits 1.

## File utilities

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `dg [algo] <file...>` | file hash; algo is `md5` / `sha256` / `sha512` or `5` / `256` / `512`, default sha256; with several files, hash and name per line | ✓ | ✓ | ✓ |
| `dg [algo] <file> <hash>` | check a file against an expected hash: `OK` (exit 0) or `MISMATCH` with both hashes (exit 1). The algo follows the hash's length (32 / 64 / 128 hex digits); a `sha256:`-style prefix (a blank after it too, as in `SHA256: <hex>`), surrounding blanks and uppercase are accepted | ✓ | ✓ | ✓ |
| `dg -e [algo] <a> <b>` | do two files have the same content? `SAME` (exit 0) or `DIFFERENT` with both hashes (exit 1) | ✓ | ✓ | ✓ |
| `dg -c <sumsfile...>` | verify checksum files like `sha256sum -c`: GNU (`<hash>  <name>`, `<hash> *<name>`) and BSD (`SHA256 (<name>) = <hash>`) lines, the algo per line from its tag or length, names relative to the current directory; `<name>: OK` / `FAILED` / `MISSING` per entry, exit 0 only when every entry is OK | ✓ | ✓ | ✓ |
| `digest ...` | the older name of `dg`; every form works the same | ✓ | ✓ | ✓ |
| `mkfile <size> <path>` | create a dummy file of a given size, or resize an existing file and keep its content up to that size (in every shell, as `truncate -s` does); the size is digits with an optional `K`, `M`, `G` or `T` (powers of 1024), as in `10M`; any other size (`-1`, `10X`, `1KB`) is refused before the file is touched | ✓ | ✓ | — |
| `extract <archive...>` / `xt` | auto-detect each archive's type and extract it; exit 1 if any failed. Formats: tar.gz/tgz, tar.bz2/tbz2, tar.xz/txz, tar.zst/tzst, tar, zip, 7z, rar; single file: gz, bz2, xz, zst | ✓ | ✓ | — |
| `archive <out> <in>...` / `pk` | create an archive (format from the output name); every argument after `<out>` is a source, never an option. Formats: tar.gz/tgz, tar.bz2/tbz2, tar.xz/txz, tar.zst/tzst, tar, zip, 7z; single file: gz, bz2, xz, zst (one source) | ✓ | ✓ | — |
| `path` | print `$PATH`, one entry per line | ✓ | ✓ | native |
| `ports` | list listening TCP ports | ✓ | ✓ | — |

On cmd, `path` stays cmd's own command: it prints `PATH=...` on one line, and
with arguments sets `PATH` (`path C:\tools;%PATH%`). den defines no alias over
it, since the alias would take over the setting form too.

`extract` and `archive` pick the format from the extension without regard to
case (`PHOTOS.ZIP`, `DATA.TAR.GZ`). A single compressed file is still named by
its tool, though: `xz` and `zstd` refuse to decompress an upper-case `.XZ` or
`.ZST`, and `bzip2` writes `NAME.BZ2.out`. `archive` always writes a fresh
archive: over an existing `.zip` or `.7z` it replaces the file instead of
updating it, so files deleted from the sources do not linger, and a source that
is the output itself (a rerun of `pk all.7z *`, or on bash/zsh a hard link to
it under another name) is left out. On Windows, pwsh asks the folder whether a
source spelled like the output but for case is the output: a case-sensitive
folder (WSL makes them) can hold `BACKUP.ZIP` beside `backup.zip` as a file of
its own, which is then archived, and a folder pwsh cannot list makes it stop
and name both. The tar formats leave their own output out
too: GNU tar cannot tell that it is reading its own archive when it
compresses, so `archive all.tgz .` or `archive all.tgz *` run again in the
folder it archives used to store the previous archive inside the new one. Only
the sources as given are checked: a hard link to the output inside a source
folder (`sub/latest.zip` when archiving `.`) is still stored, since the
archivers cannot leave a file out by its inode. Every format exits non-zero
when its archiver fails or is not installed (tar included). A failed or
interrupted run keeps the existing output as it was, whatever the format. On
bash/zsh a Ctrl-C, TERM or HUP that comes before the new archive is in place
interrupts the run even when the archiver finishes all the same: the old
archive is put back, and the signal is then raised again so the caller stops. On
bash/zsh, and for the tar formats on pwsh, a directory that another program
makes at the output while the archiver runs fails the run instead of taking
in either archive (with BSD mv, which has no `-T`, one made in the instant
before the rename still can, and `archive` then says where the file went).
Should the existing output fail to go back in place as well (its folder
turned read-only meanwhile, or such a directory stands there), bash/zsh leave
it where it waited and say where
(`archive: previous 'out.zip' kept at ./.archive.XXXXXX/previous`), and so
does pwsh for the tar formats (`.archive.<random>/previous`) and for a `.7z`
(`out.7z.previous.<random>`, beside it). These staging folders are private
(`0700`) on Linux and macOS whatever the umask, as `mktemp -d` makes them on
bash/zsh, and pwsh stops before it moves anything into one that it did not just
make as a plain folder of its own.
On pwsh the `.zip` holds hidden files and folders (`.env`, `.git`) too, as
`zip -r` does, but it stores each source under its own name (a folder as
`name/`), where `zip -r` keeps the path as given (`alpha/config.txt`). Two
sources with one name, such as `alpha/config.txt` and `beta/config.txt` or two
folders called `src`, would then overwrite each other when extracted, so pwsh
refuses them before it writes anything and names both. It checks every name in
the zip, the files inside a folder too, and on Windows names that differ only
in case count as one (a case-sensitive folder, as WSL makes, can hold
`config.txt` and `CONFIG.TXT`). Only the same full path, compared exactly,
counts as one source: `p1/src`, `./p1/src` and its absolute path are stored
once, but another route to the same folder (through a symlinked parent, say)
is a second source, and is refused when the names clash. `zip -r` stores a
repeat of one spelling once but refuses a second spelling
(`cannot repeat names in zip file`).

On Windows PowerShell 5.1, `archive` stops with an error that a bare `.gz` /
`.bz2` / `.xz` output requires PowerShell 7+ (pwsh), before it writes anything.
So does a bare `.zst` whose output already exists when it or the source is a
symlink: 5.1 cannot tell whether the link names the other file.

`dg` treats its first operand as the algo only when it is one of those tokens,
and reads two operands as `<file> <hash>` only when the second is no existing
path and looks like a hash. `--` ends option and algo parsing, so `dg -- 256`
hashes a file named `256`. The compare and `-e` forms exit 2 when they cannot
check at all (a missing file, or an algo that disagrees with the hash's length);
`-c` skips blank and `#` lines and warns about malformed ones.

- **pwsh**: every failure is a terminating error, so `$?` is false and
  `pwsh -Command` exits 1; there is no separate exit 2. PowerShell removes a bare
  `--` before the function sees it, so write it quoted: `dg '--' 256`. It also
  binds any other unquoted word that starts with `-` as a parameter: `-d` / `-v`
  quietly become `-Debug` / `-Verbose`, `-i` / `-p` fail as ambiguous, and
  `-x.txt` splits at the dot into `-x` and `.txt`, so quote such a file name:
  `dg '-x.txt'`. `-e` and `-c` are switches and work anywhere on the line
  (`dg 256 a -e b`); bash/zsh and cmd take them only before the algo and the
  files. Hash mode keeps Get-FileHash's uppercase hex; the other forms print
  lowercase.
- **cmd**: hashes with System32's `certutil.exe`, never a `certutil` of the
  current directory, which cmd would otherwise run first. It reads a checksum
  file in the console code page, so run `chcp 65001` first when its names are
  UTF-8; one it cannot read fails the run, as on the other shells. Only `\\`
  is undone in a GNU-escaped name (a Windows name cannot hold a newline). An
  unknown `-x` is a file name here; bash/zsh refuse it as an unknown option.

## Python and uv

The `python` / `pip` family routes through `uv` (unless uv is absent or
`_DEN_UV_OVERRIDE=0`, which a reload or a child shell started after `toggle-uv`
keeps), except where uv would build or run code that came with a clone:

- `python` / `python3` / `py` run `uv run -- python` and print a line that says
  so. In a project, that is with a `pyproject.toml`, a `.venv`, a
  `pyvenv.cfg`, a `uv.toml` or a `.python-version` that names a path in the
  current directory or one above it, `uv run` builds the project (its build
  backend is the repository's own code; `python --version` did that too, and
  left a `.venv` and a `uv.lock` behind) or runs a python the clone ships: the
  python of a venv it committed (uv takes a directory that holds a
  `pyvenv.cfg` for a venv, whatever its name), one a `uv.toml`'s settings have
  uv install, or the program or venv a `.python-version` names. A
  `.python-version` names a path when a line of it, comment (`#`) and blank
  lines aside, holds `/` or `\`, or, trimmed of white space as uv trims it,
  names a file or directory in the current directory: uv looks such a name up
  there, not beside the file, and takes a directory for a venv and runs its
  python. One of version requests alone (`3.13`, `cpython@3.13`) is no
  marker, so a pyenv `~/.python-version` leaves home alone, unless the
  current directory holds something of the same name. bash, zsh and pwsh
  also count a line over 128 characters, or a 65th one, without looking
  further. cmd trims spaces and tabs only, not the rest of the white space uv
  trims (`U+00A0` and the like), and reads a name outside ASCII in the
  console code page, so it also counts a line that holds any character but
  ASCII letters and digits, spaces, tabs and `. @ + - _ < > = ! ~ , *`.
  A `.python-versions`, which uv reads the same way, counts on the same terms.
  There a python runs directly instead: the active venv's own, with no line,
  else, after a warning line, the system Python uv finds, else one uv
  installed (`uv python install`). Type `uv run python` to use the project.
  `--version` and `-V` take the same way as any other call: through `uv run`
  outside a project, so they name the python that `python x.py` runs, and the
  python run directly inside one. `UV_WORKING_DIR`, `UV_WORKING_DIRECTORY` and
  `UV_PROJECT` move where `uv run` reads: bash, zsh and pwsh look for those
  files there instead, as uv takes them (as for `vv`, below), and cmd, which
  cannot follow them, runs a python directly whenever one of them is set,
  after a line that names it.
- `pip` / `pip3` run only inside an active venv: the venv's own pip when it has
  one, else `uv pip`, which installs into that venv (a venv made by uv, `vv` /
  `vva`, has no pip). pip reads no `uv.toml` or `pyproject.toml`, and uv reads
  them in the current directory and above, where a clone's settings can have
  uv run a python the clone ships or install a package from the clone's own
  files. So den runs `uv --config-file <your uv.toml> pip`, which reads your
  own uv settings in their place, or, when you have no uv.toml,
  `uv --no-config pip`, which reads none; a line on stderr says which, and
  typed `uv pip` reads them all. With no venv active they run nothing and say
  so, since `uv pip` would pick the `.venv` in or above the current directory
  itself and run its python: activate one with `va`, which refuses a venv that
  came with the clone (cmd has no `va`: run the `Scripts\activate` of a venv
  you made), or type `uv pip` yourself.
- `vv` / `vva` run `uv venv`, but where `python` runs a python directly (the
  same files, here or above, or, as uv takes them, in or above the directory
  `--directory` or `--project` names, or `UV_WORKING_DIR`,
  `UV_WORKING_DIRECTORY` or `UV_PROJECT`)
  `uv --no-config venv`, with `--config-file <your uv.toml>` when you have
  one, after a line that says so: `uv venv` runs the
  program a `.python-version` names, and a `uv.toml`'s or `pyproject.toml`'s
  settings can have it run a python the clone ships, or install one from the
  clone's files and run it, `--python` given or not. `--no-config` skips those,
  and also a `.python-version` that only pins a version, your global one
  (`uv python pin --global`) too: pick a python with `--python`, or type
  `uv venv`.
- `vva` names the venv to `uv venv` itself, its first argument when that is
  not an option, else `.venv`, so the name goes first (`vva myenv --python
  3.13`; `vva --python 3.13` makes `.venv`), and activates the one uv made,
  in the directory `--directory`, `UV_WORKING_DIR` or `UV_WORKING_DIRECTORY`
  names. Where uv refuses, as it does a second name after an option or a venv
  that is already there, nothing is activated. `vva` activates only a venv
  that was not there before `uv venv` ran: where uv succeeds but makes none
  (`vva --help`), or keeps or remakes the one there (`--allow-existing`,
  `--clear`), `vva` activates nothing, says so, and fails; `va <path>`
  activates a venv that was there. Asked for help or a version (`-h`,
  `--help`, `-V`, `--version`), `vva` activates nothing whatever is at the
  venv's path after uv ran. Where `va` refuses the venv uv made (git still
  tracks its path, for one), `vva` fails too. On pwsh each of these
  failures, and a failed `uv venv`, is a terminating error with
  `$LASTEXITCODE` 1 (uv's own code when uv venv failed):
  `$?` is false, and the rest of the line does not run, a part after `||`
  neither; a script catches it with `try`.
- Your uv.toml is the one uv reads besides a project's: the one
  `UV_CONFIG_FILE` names, else, unless `UV_NO_CONFIG` is true, the user one
  (`~/.config/uv/uv.toml`, or `$XDG_CONFIG_HOME/uv/uv.toml`; on Windows
  `%APPDATA%\uv\uv.toml`), else, unless `UV_NO_SYSTEM_CONFIG` is true, the
  system one (`uv/uv.toml` in the first `$XDG_CONFIG_DIRS` directory that has
  one, `/etc/xdg` by default, else `/etc/uv/uv.toml`; on Windows
  `%SYSTEMDRIVE%\ProgramData\uv\uv.toml`). uv merges a user and a system
  uv.toml, and `--config-file` reads one: with both, the user one alone.

Inside a venv `va` activated on bash/zsh/pwsh, `python` / `python3` / `py` run
through `uv run --python <venv version>` outside a project. Inside a venv on cmd,
`python` and `python3` run the venv's `python.exe` (a Windows venv has no
`python3.exe`). cmd's python, python3, pip and uv shims find each program they
run on `PATH` (System32's `where.exe`) or by its full path, never in the current
directory: they read `PATH`'s absolute entries alone, since an empty or a
relative one (`.`, `..\bin`) is the current directory or a folder in it, and so
do cmd's `ls`, `cat`, `grep` and `findw`. Flip the redirects with `toggle-uv`.
On pwsh the redirects apply to commands typed at the prompt; a script gets the
`python`, `pip` and `uv` on `PATH` (see "How to read this"). `py`, which Linux
and macOS do not have, stays den's in scripts there.

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `python` / `python3` / `py` | `uv run -- python`, but in a project (a `pyproject.toml`, `.venv`, `pyvenv.cfg`, `uv.toml` or path-naming `.python-version` / `.python-versions` here or above) a python directly; else system python | ✓ | ✓ | ✓ (no `py`) |
| `pip` / `pip3` | in a venv its own pip, else `uv pip` with your own uv.toml alone (`--config-file`, or `--no-config` without one); with no venv active nothing (`va`, or type `uv pip`); else system pip | ✓ | ✓ | ✓ (no `pip3`) |
| `uv` | injects `--python` for `uv run` inside an active venv; `uv run` itself is not guarded: it builds and runs the project, as uv does | ✓ | ✓ | ✓ |
| `va [name]` | activate a venv (default `.venv`) | ✓ | ✓ | — |
| `vd` | deactivate the active venv | ✓ | ✓ | — |
| `vv [args]` | `uv venv` (create only) | ✓ | ✓ | — |
| `vva [name] [uv venv options]` | `uv venv <name>` (default `.venv`; the name first) then activate the venv it made, a new one only | ✓ | ✓ | — |
| `toggle-uv` / `tgl-uv` | flip the uv redirect (`_DEN_UV_OVERRIDE`) | ✓ | ✓ | ✓ |

The uv redirects load only when uv is installed.

On pwsh every refusal by `va`, `vd`, `vv`, `pip` / `pip3` and `python` / `python3` /
`py` fails with a terminating error, as `vva` does: `$?` is false,
`$LASTEXITCODE` is 1 (uv's own code when `vva`'s `uv venv` failed), and neither
the part after `&&` nor the part after `||` runs. Use `try` / `catch` to continue.
`vv` returns uv's exit code like a native command: a failed `uv venv` leaves
`$?` true and does not stop the line.
A successful `va` restores the previous `$LASTEXITCODE`, or sets it to 0 if
it was unset; a successful `vva` keeps uv's 0, including outside a git checkout.
If deactivation or activation throws, `va` and `vva` leave `$LASTEXITCODE` 1.
Failures of internal git checks or Python lookups also set 1.
If the new activation script does not parse, the call terminates with code 1
and `_DEN_VENV_PYTHON` cleared. The previous venv has already been deactivated
if it supplied `deactivate`; it is not restored, and the new venv is not activated.

On cmd, `uv` injects `--python` only when `_DEN_VENV_PYTHON` (the venv's version)
comes from a bash/zsh or pwsh session where `va` ran and that started this cmd:
cmd has no `va`, and a venv activated in cmd (`activate.bat`) leaves `uv run` as
typed. The arguments after `run` reach uv unchanged, quoted `&` `|` `<` `>` and
`=` `,` `;` `!` included.

`va` refuses these venvs and prints the command to source one yourself:
one whose `bin/` (`Scripts/`) or activate script git tracks, or is a symlink, one
whose `pyvenv.cfg` git tracks, one whose activate script is world-writable, one
in a repository git will not read (dubious ownership), and one that is itself a git
repository (a committed `HEAD`, `objects/` and `refs/`). That last check needs git
2.38 or later; older git reads such a repository and finds nothing tracked.
What git tracks is how `va` tells a venv that came with the tree, so it can tell
only in a git checkout: outside one, a venv that came in an archive or a shared
folder is sourced as it is, as `source` would source it. Activate only a venv you
made there. `va` runs git with `core.fsmonitor` off, so a `.git/config` that came
with such a tree starts no program, and without git's variables that pick a
repository or an index or stop its search for one (`GIT_DIR`, `GIT_WORK_TREE`,
`GIT_INDEX_FILE`, `GIT_CEILING_DIRECTORIES` and the like) that the shell holds:
whether the venv sits in a checkout is git's search up from the venv itself.

## Media (ffmpeg)

Loads only when ffmpeg is installed. pwsh has the same set; cmd has none.

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `tomp4` / `towebm` | convert to H.264/AAC mp4 / VP9/Opus webm; `<in> [out] [ffmpeg args]`, one input per call (an `out` without the target extension is refused; `OUT.MP4` counts as `.mp4`) | ✓ | ✓ | — |
| `tomp3` / `towav` / `toflac` | convert audio to mp3 / wav / flac; same argument shape and one-input rule as `tomp4` | ✓ | ✓ | — |
| `togif` | convert to GIF (2-pass palette) | ✓ | ✓ | — |
| `minfo <file...> [ffprobe args]` | media info via ffprobe, one report per file; the options from the first `-` word on go to every ffprobe call as given (`-of json`) | ✓ | ✓ | — |
| `mclip` | cut a video segment (stream copy by default); seeks in the input, so a late cut starts at once. Not named `clip`, which stays Windows' clipboard command | ✓ | ✓ | — |
| `strip-audio` | remove the audio track | ✓ | ✓ | — |
| `thumbnail` | extract a single frame as an image; seeks in the input, and ffmpeg args still yield one frame | ✓ | ✓ | — |

## Parallel operations

pwsh runs `pcp`/`pmv`/`prm` via PowerShell 7's `-Parallel`; bash/zsh use GNU
parallel when it is installed, else `xargs -P` (both paths pass every argument
through as one argv element, so a destination with spaces is safe). Each job
takes a batch of paths, not one path each, so a glob of many small files no
longer starts one `cp` (or one parallel item) per file. Each call still pays
the parallel tool's own startup, GNU parallel's most of all, so for a quick
copy of small files a plain `cp` stays faster. `pcp` and `pmv` overwrite an
existing destination file on both shells, read-only or not. Once confirmed,
`prm` removes hidden entries too on both shells. `pcp`, `pmv` and `prm` fail
when any path fails (on pwsh with a terminating error that counts the errors)
and when they refuse to start (a usage error, a destination that is not a
directory, a declined `prm`), so `pcp a b dest && prm --force a b` stops before
it removes anything. On pwsh every `ptar` refusal is a terminating error too.
`ptar` is threaded on bash/zsh (pigz/pbzip2/pxz when installed) but a plain `tar`
wrapper on pwsh; both accept `.tar`, `.tar.gz`/`.tgz`, `.tar.bz2`/`.tbz2`,
`.tar.xz`/`.txz`, and both fail when tar does (a source it cannot read). Every
form, threaded or not, writes the archive only once tar (and the compressor)
have succeeded, so a failed run leaves no truncated archive and an existing
output as it was. Every form also leaves an existing output out of the new
archive (on bash/zsh a hard link to it under another name too), so running
`ptar backup.tgz .` or `ptar all.tgz *` again does not store the previous
archive inside the new one.
On Windows a source spelled like the output but for case is left out only when
it is the output, as with `archive`.
Only the sources as given are checked: a hard link
to the output inside a source folder is still stored, as with `archive`. The
existing output waits in a staging directory beside it while tar runs; should
it fail to go back in place after a failed or interrupted run, `ptar` leaves
it there and says where, as `archive` does
(`ptar: previous 'backup.tgz' kept at ./.ptar.XXXXXX/previous`). On bash/zsh,
a signal that comes before the new archive is in place puts the old one back,
as with `archive`.
The staging directory is private on pwsh as on bash/zsh.
A directory that another program makes at the output while tar runs fails the
run instead of taking in either archive, with the same BSD mv exception as
`archive`.

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `pcp` / `pmv` | parallel copy / move (last arg = destination) | ✓ | ✓ | — |
| `prm` | parallel remove (y/N confirm; `-f`/`--force`/`-Force` to skip; flags only before the paths, `--` ends them) | ✓ | ✓ | — |
| `ptar` | compress an archive (`.tar` `.tar.gz` `.tgz` `.tar.bz2` `.tbz2` `.tar.xz` `.txz`); threaded (pigz/pbzip2/pxz) on bash/zsh, plain `tar` on pwsh | ✓ | ✓ | — |
| `pxargs` | `xargs -P nproc` | ✓ | — | — |

## Snippets, cheatsheets, proxy

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `snippet` / `snip` | save/ls/show/run/rm/pick named command snippets; `save <name> '<command>'` stores it as typed, `save <name> <word...>` quotes each word again where it needs it; on pwsh a snippet runs inside a function, so a `cd` and `$env:` changes stay, but a variable or function it makes stays only as `$global:x` or `function global:f` (see shell/README.md) | ✓ | ✓ | — |
| `cheat [name\|ls]` | browse den's bundled cheatsheets (fzf + bat) | ✓ | ✓ | — |
| `proxy <add\|rm\|ls\|on\|off\|status>` | named proxy profiles (session env vars); a password in a url prints as `user:***@host`, and the `proxy add` line that typed it stays out of the history file | ✓ | ✓ | — |

Cheatsheets are deployed by `den install cheatsheets`; snippets and proxy profiles
live in `$XDG_CONFIG_HOME/den`, which den keeps `0700` with both files `0600`
on Linux and macOS (a proxy url may hold a password, a snippet a token).
A `proxy add` line whose url holds a password is kept out of the shell's
history file: bash takes it out of the history list when it runs, zsh does not
save it (a `zshaddhistory` hook), and pwsh keeps it in PSReadLine's memory only;
see shell/README.md for what each shell can and cannot catch.

## Hardware / prompt

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `toggle-hwinfo` / `tgl-hw` | show/hide CPU/GPU info in the starship prompt | ✓ | ✓ | ✓ |
| `refresh-hwinfo` | clear the per-boot hardware cache and this shell's values, so the next shell re-detects | ✓ | ✓ | — |

On cmd the CPU/GPU names come from the cache file pwsh's hwinfo keeps,
`%LOCALAPPDATA%\shell-cache\hwinfo-cache.<COMPUTERNAME>.ps1`, which cmd reads as
text and never runs. Only without it does a new cmd window detect them (through
Windows PowerShell, the way pwsh's hwinfo does, so both shells show the same
names) and write the file for the next one, a "nothing recognized" result
included; without starship nothing is detected. cmd has no `refresh-hwinfo`:
pwsh's, or deleting that file, makes the next window detect again if it
inherits no `STARSHIP_*` value. A cmd that inherits one (started from a shell
that still has them, say) uses the inherited values as they are, without
reading the file or detecting. bash, zsh and pwsh cache a "nothing recognized"
result too (pwsh with the line cmd writes), so no shell detects again at each
start; their `refresh-hwinfo` makes the next shell try again, a `reload` or a
child shell included: it unsets the values in the shell it runs in too, so the
prompt shows no CPU or GPU until then.

## History, session, editor

| Command | Does | bash/zsh | pwsh | cmd |
|---|---|:---:|:---:|:---:|
| `again [N]` | re-run the Nth previous command after a confirm: Enter or `y` runs it, any other answer cancels, and so does Ctrl-D on bash/zsh | ✓ | ✓ | ✓ |
| `sagain [N]` | `again` with sudo | ✓ | ✓ | — |
| `reload` | clear den's shell caches and restart the shell to load the config (`exec` on bash/zsh; a new pwsh on pwsh, see below) | ✓ | ✓ | — |
| `code` | launch VS Code (prefers code-insiders) | ✓ | ✓ | ✓ |
| `open <path>` | open a file/dir with the default app (pwsh on macOS keeps the system `open`) | — | ✓ | — |

On cmd, `code` maps unconditionally to `code-insiders` (no fallback to stable
`code`); posix/pwsh fall back.

den's `bash`, `zsh`, `sh` and `dash` (bash/zsh), and pwsh's `bash`, `zsh` and
`sh` (Linux and macOS, typed at the prompt), run the real shell, but run
nothing when its script is a shell history file (`bash ~/.bash_history`, typed
for `cat`, would replay every command in it), or when the shell would read its
commands from standard input and that is one (`bash < ~/.bash_history`). For
`sh`, which may be bash or dash, den checks both the first operand as a script
and standard input after `+s`, refusing if either is a history file. PowerShell
checks the operand because it cannot inspect standard input. They print what
the file is and the line that runs it anyway, and return 2:
`command bash ~/.bash_history` (on pwsh, the program's full path:
`/usr/bin/bash ~/.bash_history`). A history file is `$HISTFILE`,
`~/.bash_history`, `~/.zsh_history`, `~/.zhistory`, `~/.histfile` or
PSReadLine's history, also through a symlink or a hard link, or any file named
`.<something>_history` (`.python_history`, ...); standard input counts only as
one of the first kind, since no builtin can read its name. `bash -c '...'`,
any other script (one named `history.sh` too), a script reading a history file
on its standard input (except for `sh` after `+s`), and a syntax check
(`bash -n ~/.bash_history`) run as before; on pwsh a non-zero exit leaves `$?`
false, and of a wildcard only the first match is the script. An alias of the
same name stays and is expanded first: `alias bash='bash --norc'` still reaches
den's function,
`alias sh='command sh'` goes around it. A pipe (`cat file | sh`), a shell
named by its path (`/bin/bash`) or started by `exec`, `sudo` or another
program, and cmd are not covered. See shell/README.md, History files are not
scripts.

On cmd, `again` reads Clink's history (cmd's own `doskey /history` stays empty
under Clink) and needs Clink 1.3.18 or newer. Type it on a line of its own:
after the confirm, the command becomes the next input line, so it runs as if
typed, aliases included.

On pwsh, `again` runs the line inside a function, as `snippet run` does: a `cd`
and `$env:` changes stay, but a variable or function the line makes does not,
so `$x = Get-Date` run again leaves `$x` as it was; `$global:x = Get-Date`
sets it (see shell/README.md, Command snippets).

On zsh, `reload` also deletes the completion dump (`~/.zcompdump`), so the new
shell's `compinit` takes in completion functions installed since; without it,
den's `compinit` does so once the dump is a day old (see shell/README.md).

On pwsh, `reload` cannot replace the running process, so it starts the same
pwsh with the arguments this session was launched with, in the current
directory and environment, waits for it, and exits with its exit code; leaving
the new shell closes the terminal. A `-WorkingDirectory` is left out, so the
new shell starts in the current directory too; the other arguments take effect
again, and a `-NoExit` launch runs its `-Command` or `-File` again there:
relative paths in them, and those given to `-File`, `-SettingsFile` or
`-ConfigurationFile`, are read from the current directory. In a VS Code
terminal that loads the shell integration again, and `reload` passes on
the values the first load took out of the environment (the nonce and the
accessibility mode). Each reload nests one more pwsh process, and variables set
in the session do not carry over (environment variables do). `reload` clears
the caches and prints a warning instead of restarting in a `-File` or
`-Command` run without `-NoExit`, a `-NonInteractive` launch, a non-console
host (the ISE), a nested prompt (the debugger), a shell that 8 reloads in a row
led to, or when the launch arguments hold `--%` or name a file (`-File`, a
script path, `-SettingsFile`, `-ConfigurationFile`) that the new pwsh would not
find from the current directory (it would exit at once, and the session with
it).

## Standalone helper

| Command | Does | Where |
|---|---|---|
| `fixids` | fast, filtered, parallel `chown` (a faster fixuid) | `shell/posix/bin/fixids`, deployed to `~/.local/bin` (bash script) |

## The `den` CLI

`den` is the installer/deployer. Full flags are in [`den/README.md`](den/README.md);
this is the shape.

| Command | Does |
|---|---|
| `den install [skills\|shell\|cheatsheets\|mods]` | deploy a component (no target on a TTY = interactive); `skills --profile weak\|frontier` picks the parent-prompt profile (frontier default); `mods` copies the Claude Code mods and prints the two `claude plugin` commands that turn them on |
| `den uninstall [skills\|shell\|hook\|cheatsheets\|mods]` | remove den-identical files for a component; `hook` takes the hooks an older den installed out of the current workspace |
| `den upgrade [--refresh] [--force]` | upgrade den via uv; `--refresh` redeploys, with the new binary, only the skills, parent prompts and shell files the old version deployed and nobody edited (`--force` also replaces edited skill and shell files, backing each up to `<file>.den.bak`; a parent prompt not exactly as den deployed it is never touched) (alias: `den update`) |
| `den install shell` | the command in this reference — deploys bash/zsh/pwsh/cmd config |
| `den hook run` | a no-op left for the hooks an older den installed (the rest of `den hook`, and `den memory`, were removed: [`MIGRATIONS.md`](MIGRATIONS.md), section 9) |
| `den verify <file.py>` | format/lint/typecheck one Python file, honoring the project's own ruff/ty config (runtime plumbing for skills) |
| `den --help` / `den --version` | top-level usage / version |

Run `den <command> --help` for a component's flags.
