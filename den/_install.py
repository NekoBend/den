"""den install - deploy skills (and parent prompts) into agent tool dirs.

Installs each skill as a SELF-CONTAINED unit: the skill's files go to
<target>/skills/<name>/, and the shared
resources it references (shared/reference/*.md, followed from file to file, and,
if any script is used, the whole shared/scripts/ set) are copied under
<target>/skills/<name>/shared/. Every shared/... reference, and every
skill-local examples/<file>.md or reference/<file>.md path (written from the
skill root, never with ../), is rewritten to an ABSOLUTE path under that skill;
other skill-local paths (a script, a .json file) stay as written. A reference
that names nothing the skill ships, or text that looks like a skill-local .md
path but that the rewrite cannot take, fails the install before anything is
written.

  den install skills [--tool TOOL]... [--all-tools] [--target DIR]...
                     [--with-parent] [--no-den-cli] [--profile weak|frontier]
                     [--dry-run] [--codex-config]

The parent prompt comes in two profiles: frontier (the default; invariants
for models that follow instructions natively and auto-fire skills) and weak
(the skill router, maximal scaffolding). The profile picks WHICH parent
content is deployed; the file name each tool reads stays the tool's own.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
from contextlib import suppress
from pathlib import Path
from typing import Protocol

from . import _ui
from ._content import (
    cheatsheets_dir,
    dist_dir,
    mod_files,
    mods_dir,
    shared_dir,
    skills_dir,
)
from ._exe import find_tool
from ._fsafe import _NOFOLLOW, _refuse_symlink, _write_guarded

# tool -> (skills_dir, parent_dir, parent_file). The cline (VS Code extension)
# parent_dir is dynamic -- see _tool_paths/_cline_rules_dir; the value here is
# only the fallback shape.
_TOOLS: dict[str, tuple[str, str, str]] = {
    "claude": ("~/.claude/skills", "~/.claude", "CLAUDE.md"),
    "codex": ("~/.agents/skills", "~/.codex", "AGENTS.md"),
    "cline": ("~/.agents/skills", "~/Documents/Cline/Rules", "AGENTS.md"),
    "cline-cli": ("~/.agents/skills", "~/.agents", "AGENTS.md"),
    "copilot": ("~/.copilot/skills", "~/.copilot", "copilot-instructions.md"),
    # gemini: RETIRED (2026-07). gemini-cli hit upstream EOL for individual
    # accounts; its successor Antigravity reads ~/.agents/skills + AGENTS.md,
    # which den already deploys for codex/cline. den uninstall sweeps the
    # legacy ~/.gemini/skills copies (see _uninstall._stage_skills).
}


def _windows() -> bool:
    # Indirection so tests can flip platform without touching os.name globally
    # (pathlib reads os.name at instantiation to pick WindowsPath/PosixPath).
    return os.name == "nt"


def _cline_rules_dir() -> Path:
    """The cline VS Code EXTENSION's global always-on rules dir,
    <Documents>/Cline/Rules. The extension does NOT read ~/.agents/AGENTS.md
    (its AGENTS.md support resolves against the workspace cwd only, see
    getLocalAgentsRules in cline's source), so the parent prompt must go where
    getGlobalClineRules reads. Resolve Documents the same way cline's own
    getDocumentsPath does, so den lands exactly where the extension looks:
    Windows asks PowerShell for MyDocuments (OneDrive-redirect aware), Linux
    asks xdg-user-dir, anything else uses ~/Documents. The cline CLI does not
    read this dir (it reads ~/.agents/AGENTS.md), so cline + cline-cli
    together never double-deliver. Every helper runs by absolute path and
    never from the working directory (den._exe)."""
    if _windows():
        for name in ("pwsh", "powershell"):
            exe = find_tool(name, "den")
            if exe is None:
                continue
            try:
                out = subprocess.run(
                    [
                        exe,
                        "-NoProfile",
                        "-Command",
                        "[Environment]::GetFolderPath('MyDocuments')",
                    ],
                    capture_output=True,
                    text=True,
                    timeout=20,
                )
            except (OSError, subprocess.SubprocessError):
                continue
            lines = [ln.strip() for ln in out.stdout.splitlines() if ln.strip()]
            if out.returncode == 0 and lines:
                return Path(lines[-1]) / "Cline" / "Rules"
        return Path.home() / "Documents" / "Cline" / "Rules"
    xdg = find_tool("xdg-user-dir", "den") if sys.platform == "linux" else None
    if xdg is not None:
        try:
            out = subprocess.run(
                [xdg, "DOCUMENTS"],
                capture_output=True,
                text=True,
                timeout=5,
            )
            if out.returncode == 0 and out.stdout.strip():
                return Path(out.stdout.strip()) / "Cline" / "Rules"
        except (OSError, subprocess.SubprocessError):
            pass
    return Path.home() / "Documents" / "Cline" / "Rules"


def _tool_paths(tool: str) -> tuple[Path, Path, str]:
    """Resolve a tool's (skills_target, parent_dir, parent_file) to real paths.
    Single source for install AND uninstall, so removal always mirrors what
    install wrote."""
    sk, pd, pf = _TOOLS[tool]
    parent = _cline_rules_dir() if tool == "cline" else Path(pd).expanduser()
    return Path(sk).expanduser(), parent, pf


# Tools whose model varies per session (local/weak models are plausible), so
# the interactive flow asks which parent profile to deploy. claude/codex
# only run frontier-class models and are not asked.
_MIXED_MODEL_TOOLS = {"cline", "cline-cli", "copilot"}


def _parent_source(parent_file: str, profile: str) -> Path:
    """The dist file a parent deploy copies for this profile. The weak profile
    has ONE parent content (the skill router); parent_file only names the file
    the tool reads, never the content."""
    if profile == "weak":
        return dist_dir() / "weak" / "AGENTS.md"
    return dist_dir() / ("CLAUDE.md" if parent_file == "CLAUDE.md" else "AGENTS.md")


_REF_RE = re.compile(r"shared/reference/([A-Za-z0-9_-]+)\.md")
# Every path a skill's text points at, in one pattern so a path the rewrite
# inserts is never scanned again: a shared/ prefix (`kind`), or a skill-local
# file written from the skill root (`local`). The boundaries are ASCII on
# purpose: \w and \b count Japanese as word characters, so 'reference/x.mdを読む'
# would not match with them, and 'docs/reference/api.md' must not match at all.
_PATH_RE = re.compile(
    r"(?:\.\./)*shared/(?P<kind>reference|scripts)/"
    r"|(?<![A-Za-z0-9_/.-])(?:\./)?"
    r"(?P<local>(?:examples|reference)/(?:[A-Za-z0-9_-]+/)*"
    r"(?:[A-Za-z0-9_-]+|<[A-Za-z][A-Za-z_-]*>)\.md)"
    # a sentence-ending period may follow, not '.bak', '-old' or '/more'
    r"(?![A-Za-z0-9_/-]|\.[A-Za-z0-9])"
)
# What follows shared/<kind>/: a placeholder or a plain name. Neither takes in
# a '<' behind the name, so 'shared/reference/a.md</code>' names a.md.
_SHARED_NAME_RE = re.compile(r"<[A-Za-z][A-Za-z_-]*>[A-Za-z0-9_.-]*|[A-Za-z0-9_./-]*")
# Text that looks like a skill-local path but is not a `local` match above (a
# dotted or non-ASCII name, '.MD', a placeholder with a digit or in a directory):
# a path ending in .md, or one with a <placeholder> directory.
_LOOSE_LOCAL_RE = re.compile(
    r"""(?<![A-Za-z0-9_/.-])(?:\./)?(?:examples|reference)/
    (?:[^\s"'`()\[\]{}]*?\.[Mm][Dd](?![A-Za-z0-9_/-]|\.[A-Za-z0-9])
    |[^\s"'`()\[\]{}]*?<[^\s"'`()\[\]{}/<>]+>[^\s"'`()\[\]{}/<>]*/
    [^\s"'`()\[\]{}<>]*)""",
    re.VERBOSE,
)
_FLAT_MD_RE = re.compile(r"[A-Za-z0-9_-]+\.md")
_PLACEHOLDER_MD_RE = re.compile(r"<[A-Za-z][A-Za-z_-]*>\.md")
_UP_LOCAL_RE = re.compile(r"(?:\.\./)+(?:examples|reference)/")
_EXCLUDE = {"__pycache__", ".pytest_cache", "tests"}


def _ignore(_dir: str, names: list[str]) -> list[str]:
    return [n for n in names if n in _EXCLUDE or n.endswith(".pyc")]


def _skill_names() -> list[str]:
    root = skills_dir()
    return sorted(d.name for d in root.iterdir() if (d / "SKILL.md").is_file())


class _Stager(Protocol):
    """The staging surface _install_skill needs. Both _Writer (install) and
    _uninstall._Remover satisfy it structurally, so skill staging drives either."""

    def stage(self, dest: Path, content: bytes) -> None: ...


def _chmod_no_follow(path: Path, mode: int) -> None:
    """chmod, but never through a symlink.

    chmod FOLLOWS a link, so a symlinked destination would hand its outside
    target the mode -- and every caller reaches here on the byte-identical
    repair path, where den deployed nothing at all. A 0o600 file elsewhere must
    not become world-executable because den decided nothing needed doing. The
    link is the user's own arrangement; den leaves it and its target alone.

    One helper, shared by the staged writes and _shell.py's ~/.local/bin repair,
    so the rule cannot drift between the two.
    """
    if path.is_symlink():
        return
    path.chmod(mode)


def _confined(roots: list[Path], dest: Path) -> tuple[Path, Path] | None:
    """(resolved root, dest under it) when `dest` lies in one of `roots`, the
    --target workspaces _Writer.confine and _uninstall._Remover.confine take.

    The root is resolved first: a symlink in the root's OWN path is the
    user's choice of where the workspace lives, only links below it are
    the workspace's. One helper for install and uninstall, so the rule
    cannot drift between the two."""
    for root in roots:
        try:
            rel = dest.relative_to(root)
        except ValueError:
            continue
        real = root.resolve()
        return real, real / rel
    return None


_ERR = "den install"


class _Writer:
    """Collect (dest, content) writes, then commit them. New and byte-identical
    files are written silently; files that already exist and DIFFER are listed
    and, unless --force, the user is asked once before overwriting (default no,
    so local edits are kept). Non-interactive: differing files are skipped.
    --force copies each differing file to <file>.den.bak (or the first free
    .den.bak.N) before replacing it.

    With `owned` (`den upgrade --refresh`, see _install_refresh) nothing is
    asked: a differing file in `owned` -- one the den that ran before the
    upgrade proved it had written and nobody has edited since -- is replaced,
    and every other differing file is kept and listed (or, with --force, backed
    up and replaced). `owned` maps each such path to the SHA-256 it held then,
    and a file is den's only while it still holds those bytes, checked again
    right before it is written: an edit made while `uv tool upgrade` ran is the
    user's, not den's. A file in `absent` -- one the den before the upgrade
    deploys but found missing (deleted, or never deployed because an earlier
    update was skipped) -- is not created and is listed (--force creates it);
    a missing file the refresh stages that is not in `absent` is new in this
    version and is created. A file in `owned` that is gone by the time it is
    written was deleted while uv ran, and is treated the same way.

    Only what was listed and approved (or is still den's) is ever replaced
    without --force, and a listed file only while it holds the bytes it was
    listed with: a file that changes between the listing and its write (an
    edit saved while the prompt was open) is kept, and one deleted in that
    time is not created again.

    A root passed to confine() is a workspace den does not control (--target,
    typically a cloned repo), so a symlink anywhere below it - CLAUDE.md ->
    ~/.bashrc, a dangling one included - is refused and reported instead of
    written through, and the write itself does not follow a link (O_NOFOLLOW).
    The default tool dirs are not confined: a ~/.claude symlinked into a
    dotfiles repo is the user's own arrangement and keeps working."""

    def __init__(
        self,
        *,
        force: bool,
        owned: dict[Path, str] | None = None,
        absent: set[Path] | None = None,
        forceable: bool = True,
    ) -> None:
        self.force = force
        self.owned = owned
        self.absent = absent or set()
        # False for what --force never replaces (a parent prompt): the lists
        # then do not offer it
        self.forceable = forceable
        self._items: list[tuple[Path, bytes]] = []
        self._roots: list[Path] = []

    def stage(self, dest: Path, content: bytes) -> None:
        self._items.append((dest, content))

    def confine(self, root: Path) -> None:
        """Refuse every staged path below `root` that reaches a symlink."""
        self._roots.append(root)

    @staticmethod
    def _ensure_mode(dest: Path) -> None:
        """The skills tell the model to run these by absolute path, so the
        deployed copy has to keep the source's executable bit; a plain
        write_bytes lands 0644 and every invocation dies on permission denied.
        Only scripts are marked; content files stay 0644.

        Applied to byte-identical files too, so a deployed script that lost +x
        (a backup restore, a dotfiles sync, a copy made on Windows, a write by
        a den old enough to predate this rule) is repaired by a re-install
        instead of staying broken forever -- the same repair _shell.py makes
        for ~/.local/bin.

        Never through a symlink -- see _chmod_no_follow."""
        if dest.suffix in {".sh", ".py"} and "/scripts/" in dest.as_posix():
            _chmod_no_follow(dest, 0o755)

    def _owns(self, dest: Path, data: bytes) -> bool:
        """Whether `data`, what `dest` holds now, is what the den before the
        upgrade proved it wrote there (see the class docstring)."""
        digest = None if self.owned is None else self.owned.get(dest)
        return digest is not None and hashlib.sha256(data).hexdigest() == digest

    def _deleted(self, dest: Path) -> bool:
        """Whether `dest` is missing although the den before the upgrade
        deploys it (see the class docstring)."""
        known = dest in self.absent or (self.owned is not None and dest in self.owned)
        return known and not os.path.lexists(dest)

    def _ask(self, changed: list[Path]) -> tuple[bool, bool]:
        """(overwrite, silently_skipped) for the files that exist and differ."""
        if not changed or self.force:
            return True, False
        if self.owned is not None:
            # A refresh asks nothing: what it may replace was decided before the
            # upgrade. The rest is the user's (or a version whose update was
            # skipped), kept and listed.
            hint = (
                "--force backs each up to <file>.den.bak and replaces it"
                if self.forceable
                else "never replaced, not even with --force"
            )
            _ui.say(
                f"Left alone (edited, or not as den last deployed them; {hint}):",
                style="yellow",
            )
            for d in changed:
                _ui.say(f"  {d}", style="yellow")
            return False, False
        _ui.say(
            "These files exist and differ from the bundled version:", style="yellow"
        )
        for d in changed:
            _ui.say(f"  {d}", style="yellow")
        if sys.stdin.isatty():
            return _ui.confirm("Overwrite them?", default=False), False
        print("  skipped (re-run with --force to overwrite)", file=sys.stderr)
        return False, True

    @staticmethod
    def _backup(
        dest: Path, guard: tuple[Path, Path] | None, prefix: str = _ERR
    ) -> Path | None:
        """Copy `dest` beside itself before --force replaces it; the copy's
        path, or None (one line on stderr, starting with `prefix`, the command
        that was run) when no backup could be made, and the caller then leaves
        `dest` alone, since replacing what could not be kept is the loss the
        backup exists to prevent.

        The copy is <dest>.den.bak, or the first free one of .den.bak.1, .2,
        ...: an earlier backup holding something else (the edit an earlier
        --force saved) is never replaced, and one holding these very bytes is
        reused, unless it is a hard link to `dest`: that is `dest` under
        another name, which the write that follows changes too, so it holds
        no copy at all. Nor is it reused unless its owner, group and extended
        attributes are the file's (an older den's copy took its directory's
        group and default ACL): a copy someone else may read is passed over
        like one holding something else. A copy that is reused loses whatever
        permission bits it allows beyond the file's.

        A new copy gets what decides who may read the file
        (_shell._match_access): its owner and group and, on Linux, its
        extended attributes, ACL included, without the ones it would take from
        its directory (a setgid directory's group, a default ACL), while it is
        still 0600; then the file's permission bits minus execute, so a
        private file's copy stays private and a backed-up ~/.local/bin helper
        is not left executable on PATH. When it cannot take them (only root
        gives a file to another user, or to a group it is not in), or its
        write fails, no copy is left. A symlink (or anything not a regular
        file) at a backup name refuses the backup instead of writing through
        it."""
        # Imported here: _shell imports this module.
        from ._shell import _match_access, _xattrs

        # Under a confined root, `guard` holds the resolved path commit()
        # already checked for symlinked components; the copy is its sibling.
        real = guard[1] if guard is not None else dest
        try:
            data = dest.read_bytes()
            st = dest.stat()
            mode = stat.S_IMODE(st.st_mode) & 0o666
            want = _xattrs(dest)
            n = 0
            while True:
                bak = real.with_name(real.name + ".den.bak" + (f".{n}" if n else ""))
                if bak.is_symlink() or (bak.exists() and not bak.is_file()):
                    what = "a symlink" if bak.is_symlink() else "not a regular file"
                    print(
                        f"{prefix}: not replacing {dest}: {bak} is {what}",
                        file=sys.stderr,
                    )
                    return None
                if not bak.exists():
                    break
                held = bak.stat()
                if (
                    not os.path.samestat(held, st)
                    and (held.st_uid, held.st_gid) == (st.st_uid, st.st_gid)
                    and _xattrs(bak) == want
                    and bak.read_bytes() == data
                ):
                    # It allows no more than the file: an older den made its
                    # copies with the umask's mode, world-readable.
                    if stat.S_IMODE(held.st_mode) & ~mode:
                        _chmod_no_follow(bak, stat.S_IMODE(held.st_mode) & mode)
                    return bak
                n += 1
            flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | _NOFOLLOW
            fd = os.open(bak, flags, 0o600)
            try:
                with os.fdopen(fd, "wb") as fh:
                    fh.write(data)
                    fh.flush()
                    # Through the open file where it can be (no fchmod on
                    # Windows before 3.13), not the name, which could be a
                    # link by now.
                    copy = fh.fileno() if hasattr(os, "fchmod") else bak
                    _match_access(copy, dest, st, mode, doing="copying it")
            except BaseException:
                with suppress(OSError):
                    bak.unlink()
                raise
        except OSError as exc:
            print(
                f"{prefix}: not replacing {dest}: cannot back it up: {exc}",
                file=sys.stderr,
            )
            return None
        return bak

    def commit(self) -> int:  # ruff: ignore[too-many-branches]  # one per outcome
        """Write the staged files. Returns the number of files that were NOT
        deployed without the user choosing so: differing files kept by the
        non-interactive skip plus destinations refused under a confined root,
        so a scripted caller can exit non-zero instead of reporting a deploy
        that never happened, and a file kept because it changed after it was
        checked; an interactive "no" is the user's own choice and counts 0, as
        does a file a refresh leaves alone (not den's to replace). A file
        staged more than once with the same content (codex, cline and
        cline-cli share ~/.agents/skills) is handled, named and counted once."""
        refused = 0
        items: list[tuple[Path, bytes, tuple[Path, Path] | None]] = []
        for dest, content in dict.fromkeys(self._items):  # each pair once
            guard = _confined(self._roots, dest)
            if guard is not None and _refuse_symlink(*guard, "write", _ERR):
                refused += 1
                continue
            items.append((dest, content, guard))
        listed = self._changed(items)
        overwrite, silently_skipped = self._ask(list(listed))
        approved = set(listed) if overwrite else set()
        kept = late = 0
        backed_up: list[tuple[Path, Path]] = []
        missing: list[Path] = []
        for dest, content, guard in items:
            if self._deleted(dest) and not self.force:
                missing.append(dest)
                continue
            if dest.is_file():
                # Read again: what decides the write is what the file holds
                # now, not what it held when the list above was made.
                data = dest.read_bytes()
                if data == content:
                    self._ensure_mode(dest)
                    continue
                if not self._owns(dest, data):
                    # Not what the user was shown: missing from the list, or
                    # approved but saved again since it was listed.
                    if not self.force and (
                        dest not in listed
                        or (
                            dest in approved
                            and hashlib.sha256(data).hexdigest() != listed[dest]
                        )
                    ):
                        late += self._late(dest)
                        continue
                    if not self.force and dest not in approved:
                        kept += 1
                        continue
                    if self.force:
                        bak = self._backup(dest, guard)
                        if bak is None:
                            refused += 1
                            continue
                        backed_up.append((dest, bak))
            elif dest in listed and not self.force:
                # Listed, then deleted (or replaced by something that is not
                # a file) before it was written: the answer covered the file
                # as it was listed, so the path stays as the user left it.
                if dest in approved:
                    late += self._late(dest)
                else:
                    kept += 1
                continue
            if guard is None:
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(content)
            elif not _write_guarded(*guard, content, _ERR):
                refused += 1
                continue
            self._ensure_mode(dest)
        self._report(backed_up, missing, kept, refused)
        late = late if self.owned is None else 0  # a refresh keeps it on purpose
        return refused + (kept if silently_skipped else 0) + late

    @staticmethod
    def _late(dest: Path) -> int:
        """1, after one line on stderr: `dest` changed after den listed and
        checked it (saved again, deleted, or replaced), so it was left as
        the user left it."""
        if os.path.lexists(dest):
            print(f"  kept {dest}: it changed after den checked it", file=sys.stderr)
        else:
            print(
                f"  did not recreate {dest}: it was deleted after den checked it",
                file=sys.stderr,
            )
        return 1

    def _changed(
        self, items: list[tuple[Path, bytes, tuple[Path, Path] | None]]
    ) -> dict[Path, str]:
        """The staged files that exist, differ, and are not den's: the list
        _ask shows, each with the SHA-256 of the bytes it was listed with
        (commit replaces an approved file only while it still holds them)."""
        changed: dict[Path, str] = {}
        for dest, content, _guard in items:
            data = dest.read_bytes() if dest.is_file() else None
            if data is not None and data != content and not self._owns(dest, data):
                changed[dest] = hashlib.sha256(data).hexdigest()
        return changed

    def _report(
        self,
        backed_up: list[tuple[Path, Path]],
        missing: list[Path],
        kept: int,
        refused: int,
    ) -> None:
        """commit's closing lines."""
        for d, bak in backed_up:
            print(f"  backed up {d} -> {bak.name}", file=sys.stderr)
        if missing:
            hint = "; --force creates them" if self.forceable else ""
            _ui.say(
                "Not created again (deleted since den deployed them, or never"
                f" deployed{hint}):",
                style="yellow",
            )
            for d in missing:
                _ui.say(f"  {d}", style="yellow")
        if kept:
            print(f"  kept {kept} modified file(s) as-is", file=sys.stderr)
        if refused:
            print(
                f"  refused {refused} path(s) listed above; nothing was written there",
                file=sys.stderr,
            )


def _rewrite(text: str, root: str) -> str:
    """`text` with every shared/ prefix turned into `root` + 'shared/<kind>/'
    and every skill-local path into `root` + the path. `root` is the skill's
    absolute directory with a trailing '/', or '' for a copy whose paths stay
    relative to the skill (its local paths are then left as written)."""

    def one(m: re.Match[str]) -> str:
        if m.group("kind"):
            return f"{root}shared/{m.group('kind')}/"
        return f"{root}{m.group('local')}" if root else m.group(0)

    return _PATH_RE.sub(one, text)


def _shared_closure(texts: list[str], ref_dir: Path) -> tuple[list[str], bool]:
    """(the shared/reference names `texts` reach, whether any text names
    shared/scripts/). A shared file that names another one brings it along,
    so the names are followed from file to file; a placeholder
    (shared/reference/<language>.md) reaches every file in `ref_dir`.
    ValueError when a reached name has no file there."""
    names: set[str] = set()
    need_scripts = False
    pending = list(texts)
    while pending:
        text = pending.pop()
        need_scripts = need_scripts or "shared/scripts/" in text
        found = set(_REF_RE.findall(text))
        if "shared/reference/<" in text:
            found.update(md.stem for md in ref_dir.glob("*.md"))
        for ref in sorted(found - names):  # a name already seen ends a cycle
            path = ref_dir / f"{ref}.md"
            if not path.is_file():
                msg = f"shared/reference/{ref}.md does not exist"
                raise ValueError(msg)
            names.add(ref)
            pending.append(path.read_text(encoding="utf-8", errors="ignore"))
    return sorted(names), need_scripts


def _broken_refs(work: Path) -> list[str]:
    """Each path in the .md files of skill copy `work` that names nothing the
    copy holds, as '<file>: <path>'. A shared/reference name must be one flat
    file, and a skill-local path must be written from the skill root. Text
    that looks like a skill-local .md path but that _PATH_RE does not take
    is reported too: it would ship relative and unchecked."""
    broken: list[str] = []
    for md in sorted(work.rglob("*.md")):
        try:
            text = md.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        rel = md.relative_to(work).as_posix()
        local_spans: set[tuple[int, int]] = set()
        for m in _PATH_RE.finditer(text):
            kind, local = m.group("kind"), m.group("local")
            if local:
                local_spans.add(m.span())
            if kind:
                after = _SHARED_NAME_RE.match(text, m.end())
                name = after.group(0).rstrip(".") if after else ""
                ref = f"shared/{kind}/{name}"
                if name.startswith("<"):
                    # a placeholder (_shared_closure bundled every file), only
                    # in the one form a file can fill: shared/reference/<x>.md
                    ok = (
                        kind == "reference"
                        and bool(_PLACEHOLDER_MD_RE.fullmatch(name))
                        and not text.startswith("/", m.end() + len(name))
                    )
                elif kind == "reference":
                    ok = bool(_FLAT_MD_RE.fullmatch(name)) and (work / ref).is_file()
                else:
                    ok = not name or (work / ref).exists()
            else:
                ref = local
                if "<" in local:
                    ok = (work / local.rpartition("/")[0]).is_dir()
                else:
                    ok = (work / local).is_file()
            if not ok:
                broken.append(f"{rel}: {ref}")
        broken.extend(
            f"{rel}: {m.group(0)} - not a recognized skill-local path"
            " (use [A-Za-z0-9_-] names and .md)"
            for m in _LOOSE_LOCAL_RE.finditer(text)
            # Overlapping a real match means the loose match only ran into it
            # (Japanese prose puts no space before the next path).
            if not any(s < m.end() and m.start() < e for s, e in local_spans)
        )
        broken.extend(
            f"{rel}: {m.group(0)} - write skill-local paths from the skill root"
            for m in _UP_LOCAL_RE.finditer(text)
        )
    return broken


def _materialize(name: str, work: Path, root: str, *, no_den_cli: bool = False) -> int:
    """Copy skill `name` to `work` as a self-contained unit: the
    shared/reference files it names, and the ones those files name in turn,
    are copied inside it, plus all of shared/scripts/ when any script is
    named. Every shared/ prefix is then rewritten to `root` + 'shared/<kind>/'
    and every skill-local examples/ or reference/ path to `root` + the path,
    where `root` is the skill's absolute directory with a trailing '/', or ''
    to keep the paths relative to the skill. With no_den_cli the substitution
    table (agents/src/no-den-cli.toml) is applied to SKILL.md and to the
    bundled shared/ files it names before any path is rewritten, removing
    every mention of den's own CLI and cheatsheets. A file the table edits
    keeps its line endings, and one it leaves unchanged is not rewritten, so
    it stays byte-identical to the den-aware copy. The references are
    followed through the shared files' text before the table edits it, so a
    shared file named only in a passage the table strips still ships.
    ValueError when a path names nothing the copy ships. Returns the number
    of rewritten .md files."""
    shutil.copytree(skills_dir() / name, work, ignore=_ignore)
    if no_den_cli:
        from ._portable import edit_in_place

        edit_in_place(work / "SKILL.md", name)

    # What the copied skill references, before shared/ is added to it.
    texts = [
        p.read_text(encoding="utf-8", errors="ignore")
        for p in sorted(work.rglob("*"))
        if p.is_file()
    ]
    ref_dir = shared_dir() / "reference"
    try:
        refs, need_scripts = _shared_closure(texts, ref_dir)
    except ValueError as exc:
        raise ValueError(f"{name}: {exc}") from exc
    ref_dest = work / "shared" / "reference"
    if refs:
        ref_dest.mkdir(parents=True, exist_ok=True)
    for ref in refs:
        shutil.copy2(ref_dir / f"{ref}.md", ref_dest / f"{ref}.md")
    if need_scripts:
        shutil.copytree(
            shared_dir() / "scripts", work / "shared" / "scripts", ignore=_ignore
        )
    if no_den_cli:  # before the rewrite below, so anchors match the source text
        from ._portable import strip_shared

        strip_shared(work)

    broken = _broken_refs(work)  # what ships, before any path is rewritten
    if broken:
        lines = "\n".join(f"  {b}" for b in broken)
        msg = f"{name}: references that name nothing the skill ships:\n{lines}"
        raise ValueError(msg)

    # Bytes in, bytes out: write_text would turn every LF into CRLF on Windows.
    rewritten = 0
    for md in work.rglob("*.md"):
        orig = md.read_bytes()
        try:
            text = orig.decode("utf-8")
        except UnicodeDecodeError:
            continue  # not a text .md (binary asset); leave it untouched
        new = _rewrite(text, root).encode("utf-8")
        if new != orig:
            md.write_bytes(new)
            rewritten += 1
    return rewritten


def _install_skill(
    name: str, skills_target: Path, writer: _Stager, *, no_den_cli: bool = False
) -> str:
    """Build the self-contained skill in a temp dir (rewriting its shared/ and
    skill-local paths to its FINAL absolute location), then stage every file
    for the writer. A ValueError from _materialize leaves this skill unstaged."""
    final = skills_target / name
    abs_final = final.resolve().as_posix()
    with tempfile.TemporaryDirectory() as td:
        work = Path(td) / name
        rewritten = _materialize(name, work, f"{abs_final}/", no_den_cli=no_den_cli)
        for f in sorted(work.rglob("*")):
            if f.is_file():
                writer.stage(final / f.relative_to(work), f.read_bytes())
    return f"  {name} (rewrote {rewritten} md files)"


def _deploy(
    skills_target: Path,
    parent_dir: Path | None,
    parent_file: str | None,
    writer: _Writer,
    *,
    with_parent: bool,
    dry_run: bool,
    profile: str = "frontier",
    no_den_cli: bool = False,
) -> None:
    names = _skill_names()
    if dry_run:
        print(f"[dry-run] skills -> {skills_target}/<name>/")
        print(f"[dry-run]   skills: {' '.join(names)}")
        if with_parent and parent_dir is not None:
            print(f"[dry-run]   parent ({profile}) -> {parent_dir}/{parent_file}")
        return

    print(f"installing skills -> {skills_target}")
    for name in names:
        print(_install_skill(name, skills_target, writer, no_den_cli=no_den_cli))

    if with_parent and parent_dir is not None and parent_file is not None:
        src = _parent_source(parent_file, profile)
        if src.is_file():
            writer.stage(parent_dir / parent_file, src.read_bytes())
            print(f"  parent ({profile}) -> {parent_dir}/{parent_file}")
        else:
            print(f"  warning: {src} not found", file=sys.stderr)


# --- den upgrade --refresh: replace only what the previous version wrote --- #
#
# The den running `den upgrade` still has the OLD bundled content, so before
# `uv tool upgrade` it compares every deployed file in each tool dir with that
# content and writes down what matched, with the SHA-256 of each matched file:
# the plan below (den/_upgrade.py builds it). The new den then reads it via `den
# install skills|shell --refresh-plan FILE` and replaces only those files, and
# each only while it still holds those bytes. The plan is a temporary file for that one
# hand-over, not a record of what den deployed: README's "no manifest" design
# stands. Its shape is an interface between two den versions, so a later den
# must keep accepting version 1.

_PLAN_VERSION = 1
_PARENT_FILES = frozenset(pf for _sk, _pd, pf in _TOOLS.values())
_SHA256_RE = re.compile(r"[0-9a-f]{64}")


def load_refresh_plan(path: str) -> dict:
    """The refresh plan at `path`, checked for shape. ValueError says what is
    wrong (OSError when it cannot be read)."""
    plan = json.loads(Path(path).read_text(encoding="utf-8"))
    if not isinstance(plan, dict) or plan.get("den_refresh_plan") != _PLAN_VERSION:
        raise ValueError(f"not a version {_PLAN_VERSION} den refresh plan")

    def absolute(value: object) -> str:
        if not isinstance(value, str) or not Path(value).is_absolute():
            raise ValueError(f"not an absolute path: {value!r}")
        return value

    def strings(value: object) -> list[str]:
        if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
            raise ValueError(f"not a list of strings: {value!r}")
        return [v for v in value if isinstance(v, str)]

    owned = plan.get("owned")
    if not isinstance(owned, dict):
        raise ValueError(f"owned must map paths to SHA-256 digests: {owned!r}")
    for p, digest in owned.items():
        absolute(p)
        if not isinstance(digest, str) or not _SHA256_RE.fullmatch(digest):
            raise ValueError(f"not a SHA-256 digest: {digest!r}")
    strings(plan.get("known_skills"))
    skills = plan.get("skills")
    parents = plan.get("parents")
    if not isinstance(skills, list) or not isinstance(parents, list):
        raise ValueError("skills and parents must be lists")
    for entry in skills:
        if not isinstance(entry, dict) or not isinstance(entry.get("no_den_cli"), bool):
            raise ValueError(f"bad skills entry: {entry!r}")
        absolute(entry.get("target"))
        strings(entry.get("names"))
    for entry in parents:
        if (
            not isinstance(entry, dict)
            or entry.get("file") not in _PARENT_FILES
            or entry.get("profile") not in {"frontier", "weak"}
        ):
            raise ValueError(f"bad parent entry: {entry!r}")
        absolute(entry.get("path"))
    for p in strings(plan.get("absent")):
        absolute(p)
    for key in ("shell", "shell_extras", "shell_bin"):
        if not isinstance(plan.get(key), bool):
            raise ValueError(f"{key} must be true or false")
    return plan


def refresh_writer(plan: dict, *, force: bool, forceable: bool = True) -> _Writer:
    """A _Writer for the plan: it replaces the files the plan proves are den's
    and does not create again the ones it found missing (see _Writer)."""
    return _Writer(
        force=force,
        owned={Path(p): digest for p, digest in plan["owned"].items()},
        absent={Path(p) for p in plan["absent"]},
        forceable=forceable,
    )


def read_refresh_plan(path: str, prefix: str) -> dict | None:
    """load_refresh_plan, or None after one line on stderr."""
    try:
        return load_refresh_plan(path)
    except (OSError, ValueError) as exc:
        print(f"{prefix}: cannot use the refresh plan {path}: {exc}", file=sys.stderr)
        return None


def _install_refresh(plan_path: str, *, force: bool, dry_run: bool) -> int:
    """`den install skills --refresh-plan FILE`: redeploy the skills into each
    tool dir the plan names (the skill dirs present there, plus skills this
    version added) and each parent prompt in its recorded profile. A differing
    file is replaced only when the plan lists it as den's own unedited copy;
    any other one is kept and listed, or with --force backed up and replaced.
    A file of a present skill that the plan found missing stays missing and is
    listed (--force creates it); a file new in this version is created.
    A parent the old den did not recognize is not in the plan at all, so a
    hand-written CLAUDE.md is never touched, not even with --force, and one
    edited after the plan was made is kept and listed, --force or not."""
    plan = read_refresh_plan(plan_path, "den install skills")
    if plan is None:
        return 2
    names = _skill_names()
    known = set(plan["known_skills"])
    writer = refresh_writer(plan, force=force)
    parents = refresh_writer(plan, force=False, forceable=False)  # never by --force
    for entry in plan["skills"]:
        target = Path(entry["target"])
        present = set(entry["names"])
        wanted = [n for n in names if n in present or n not in known]
        if dry_run:
            print(f"[dry-run] refresh skills -> {target}/: {' '.join(wanted)}")
            continue
        print(f"refreshing skills -> {target}")
        for name in wanted:
            print(_install_skill(name, target, writer, no_den_cli=entry["no_den_cli"]))
    for entry in plan["parents"]:
        src = _parent_source(entry["file"], entry["profile"])
        if dry_run:
            print(f"[dry-run] refresh parent ({entry['profile']}) -> {entry['path']}")
        elif src.is_file():
            parents.stage(Path(entry["path"]), src.read_bytes())
            print(f"  parent ({entry['profile']}) -> {entry['path']}")
        else:
            print(f"  warning: {src} not found", file=sys.stderr)
    if dry_run:
        return 0
    refused = writer.commit()
    refused += parents.commit()
    return 0 if not refused else 1


def _codex_config(skills_target: Path) -> None:
    print("\n# --- paste into ~/.codex/config.toml ---")
    for name in _skill_names():
        print("[[skills.config]]")
        print(f'path = "{(skills_target / name).as_posix()}/SKILL.md"')
        print("enabled = true\n")


def _parse(  # ruff: ignore[too-many-branches]  # one branch per flag
    argv: list[str],
) -> tuple[list[str], list[str], bool, bool, bool, bool, str, bool] | None:
    tools: list[str] = []
    targets: list[str] = []
    with_parent = dry_run = codex_config = force = no_den_cli = False
    profile = "frontier"
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--tool" and i + 1 < len(argv):
            if argv[i + 1] not in _TOOLS:
                print(f"den install: unknown tool '{argv[i + 1]}'", file=sys.stderr)
                return None
            tools.append(argv[i + 1])
            i += 2
        elif a == "--all-tools":
            tools = list(_TOOLS)
            i += 1
        elif a == "--target" and i + 1 < len(argv):
            targets.append(argv[i + 1])
            i += 2
        elif a == "--profile" and i + 1 < len(argv):
            if argv[i + 1] not in {"weak", "frontier"}:
                print(
                    f"den install: unknown profile '{argv[i + 1]}' (weak or frontier)",
                    file=sys.stderr,
                )
                return None
            profile = argv[i + 1]
            i += 2
        elif a == "--with-parent":
            with_parent = True
            i += 1
        elif a == "--no-den-cli":
            no_den_cli = True
            i += 1
        elif a == "--dry-run":
            dry_run = True
            i += 1
        elif a == "--codex-config":
            codex_config = True
            i += 1
        elif a == "--force":
            force = True
            i += 1
        else:
            print(f"den install skills: unexpected arg '{a}'", file=sys.stderr)
            return None
    return (
        tools,
        targets,
        with_parent,
        dry_run,
        codex_config,
        force,
        profile,
        no_den_cli,
    )


def _refresh_plan_arg(
    argv: list[str], prefix: str
) -> tuple[str | None, list[str]] | None:
    """(the --refresh-plan FILE, the other args), or None (one line on stderr)
    when the flag has no value."""
    if "--refresh-plan" not in argv:
        return None, argv
    i = argv.index("--refresh-plan")
    if i + 1 >= len(argv):
        print(f"{prefix}: --refresh-plan needs a file", file=sys.stderr)
        return None
    return argv[i + 1], argv[:i] + argv[i + 2 :]


def _install_skills_cmd(argv: list[str]) -> int:
    """`den install skills`, and the skills step of the interactive
    `den install`: the refresh hand-over, or an ordinary install. Both build
    and stage every skill before the first write, so a ValueError from
    _materialize (a reference that names nothing a skill ships) ends the run
    with one message and exit 2, nothing written."""
    split = _refresh_plan_arg(argv, "den install skills")
    if split is None:
        return 2
    plan_path, argv = split
    extra = [a for a in argv if a not in {"--force", "--dry-run"}]
    if plan_path is not None and extra:
        print(
            "den install skills: --refresh-plan takes only --force and"
            f" --dry-run, not {' '.join(extra)}",
            file=sys.stderr,
        )
        return 2
    try:
        if plan_path is None:
            return _install_skills(argv)
        return _install_refresh(
            plan_path, force="--force" in argv, dry_run="--dry-run" in argv
        )
    except ValueError as exc:
        print(f"den install skills: {exc} (nothing was written)", file=sys.stderr)
        return 2


def _install_skills(argv: list[str]) -> int:  # ruff: ignore[too-many-locals]  # per-target staging
    parsed = _parse(argv)
    if parsed is None:
        return 2
    tools, targets, with_parent, dry_run, codex_config, force, profile, no_den_cli = (
        parsed
    )
    writer = _Writer(force=force)

    processed: list[Path] = []
    for tool in tools:
        skt, parent_dir, pf = _tool_paths(tool)
        _deploy(
            skt,
            parent_dir,
            pf,
            writer,
            with_parent=with_parent,
            dry_run=dry_run,
            profile=profile,
            no_den_cli=no_den_cli,
        )
        processed.append(skt)

    for t in targets:
        # absolute (not resolved): the staged paths must sit under the root
        # confine() compares them with, and the rewritten references resolve
        # on their own (_install_skill)
        root = Path(t).expanduser().absolute()
        writer.confine(root)
        _deploy(
            root / "skills",
            root,
            "AGENTS.md",
            writer,
            with_parent=with_parent,
            dry_run=dry_run,
            profile=profile,
            no_den_cli=no_den_cli,
        )
        if with_parent:
            # custom targets get both AGENTS.md and CLAUDE.md at the root, so
            # the dry-run has to name CLAUDE.md too -- a preview that omits a
            # destination the real run overwrites is worse than no preview.
            claude = _parent_source("CLAUDE.md", profile)
            if not claude.is_file():
                print(f"  warning: {claude} not found", file=sys.stderr)
            elif dry_run:
                print(f"[dry-run]   parent ({profile}) -> {root}/CLAUDE.md")
            else:
                writer.stage(root / "CLAUDE.md", claude.read_bytes())
        processed.append(root / "skills")

    if not tools and not targets:
        sk, pd, pf = _TOOLS["claude"]
        _deploy(
            Path(sk).expanduser(),
            Path(pd).expanduser(),
            pf,
            writer,
            with_parent=with_parent,
            dry_run=dry_run,
            profile=profile,
            no_den_cli=no_den_cli,
        )
        agents = Path("~/.agents/skills").expanduser()
        _deploy(
            agents,
            Path("~/.agents").expanduser(),
            "AGENTS.md",
            writer,
            with_parent=with_parent,
            dry_run=dry_run,
            profile=profile,
            no_den_cli=no_den_cli,
        )
        processed.append(agents)

    skipped = writer.commit() if not dry_run else 0

    if codex_config:
        target = processed[0] if processed else Path("~/.agents/skills").expanduser()
        if not dry_run:
            target.mkdir(parents=True, exist_ok=True)
        _codex_config(target)

    if not dry_run and not with_parent and processed:
        print(
            "\nNote: skills defer to a parent prompt (<identity>, <moves>, "
            "<language_policy>, <work_discipline>) and carry only a short "
            "fallback of their own. Re-run with --with-parent to install it "
            "into each tool's location."
        )
    # A non-interactive run that kept differing files deployed nothing for them.
    # Say so with the exit code: a script (or the refresh of a den that predates
    # --refresh-plan) would otherwise read "success" from a run that left the
    # old version in place. A plan-driven refresh keeps files on purpose and
    # exits 0 (_install_refresh).
    return 1 if skipped else 0


def _interactive() -> int:
    """`den install` with no target: ask per component, like the old installer."""
    _ui.say("den install -- interactive setup", style="bold cyan")
    rc = 0
    if _ui.confirm(
        "Install the shell environment (bash/zsh + PowerShell, starship)?", default=True
    ):
        from ._shell import install_shell

        extras = _ui.confirm(
            "  Include optional helpers (python/ffmpeg/parallel)?", default=True
        )
        shell_flags = [] if extras else ["--no-extras"]
        # zsh plugins are POSIX-only; do not ask a question that no-ops.
        if not _windows() and _ui.confirm(
            "  Clone the pinned zsh plugins (autosuggestions + highlighting)?",
            default=False,
        ):
            shell_flags.append("--zsh-plugins")
        rc |= install_shell(shell_flags)

    if _ui.confirm("Install the LLM agent skills?", default=False):
        chosen = _ui.select(
            "Which tools do you use? (space to toggle, enter to confirm)",
            [(tool, tool == "claude") for tool in _TOOLS],
        )
        flags: list[str] = []
        for tool in chosen:
            flags += ["--tool", tool]
        if flags and _ui.confirm(
            "Install the parent prompt (AGENTS.md/CLAUDE.md) too?", default=True
        ):
            flags.append("--with-parent")
        # Only tools that plausibly run weak/local models get the question;
        # the answer applies to this whole install (split runs to mix).
        if (
            flags
            and any(t in _MIXED_MODEL_TOOLS for t in chosen)
            and _ui.confirm(
                "  Deploy the weak-model parent (the skill router) instead of"
                " the frontier parent?",
                default=False,
            )
        ):
            flags += ["--profile", "weak"]
        if flags:
            rc |= _install_skills_cmd(flags)

    if _ui.confirm("Install the offline cheatsheets?", default=False):
        rc |= _install_cheatsheets([])

    # Opt-in: a mod reshapes Claude Code's own screen. Copying it changes
    # nothing until the person runs the commands it prints.
    if _ui.confirm(
        "Install den's Claude Code mods (den-view: labels, DECIDE pane, frames)?",
        default=False,
    ):
        rc |= _install_mods([])

    return rc


def _cheatsheets_target() -> Path:
    base = os.environ.get("XDG_DATA_HOME")
    root = Path(base) if base else Path.home() / ".local" / "share"
    return root / "den" / "cheatsheets"


def _install_cheatsheets(argv: list[str]) -> int:
    """Deploy the bundled cheatsheets to the XDG data dir. Browsing is the shell
    `cheat` function's job (den install shell); this only stages the files."""
    dry_run = force = False
    for a in argv:
        if a == "--dry-run":
            dry_run = True
        elif a == "--force":
            force = True
        else:
            print(f"den install cheatsheets: unexpected arg '{a}'", file=sys.stderr)
            return 2

    src = cheatsheets_dir()
    if not src.is_dir():
        print("den install cheatsheets: no cheatsheets are bundled", file=sys.stderr)
        return 1
    dest_root = _cheatsheets_target()
    files = [
        p
        for p in sorted(src.rglob("*"))
        if p.is_file() and "__pycache__" not in p.parts and p.suffix != ".pyc"
    ]
    if dry_run:
        print(f"[dry-run] cheatsheets -> {dest_root}/ ({len(files)} files)")
        return 0
    writer = _Writer(force=force)
    for f in files:
        writer.stage(dest_root / f.relative_to(src), f.read_bytes())
    print(f"installing cheatsheets -> {dest_root}")
    return 1 if writer.commit() else 0


def _mods_target() -> Path:
    """Return where `den install mods` puts den's Claude Code mods."""
    base = os.environ.get("XDG_DATA_HOME")
    root = Path(base) if base else Path.home() / ".local" / "share"
    return root / "den" / "claude-mods"


def _marketplace(root: Path) -> tuple[str, list[str]] | None:
    """Return the marketplace's name and its plugins' names, read from
    root/.claude-plugin/marketplace.json, or None when it is missing or
    holds no such names."""
    try:
        data = json.loads(
            (root / ".claude-plugin" / "marketplace.json").read_text("utf-8")
        )
    except (OSError, ValueError):
        return None
    name = data.get("name") if isinstance(data, dict) else None
    plugins = data.get("plugins") if isinstance(data, dict) else None
    if not isinstance(name, str) or not isinstance(plugins, list):
        return None
    names = [
        p["name"]
        for p in plugins
        if isinstance(p, dict) and isinstance(p.get("name"), str)
    ]
    return (name, names) if names else None


def _quoted(path: Path) -> str:
    """Return a path as one literal argument for the person's shell.

    On POSIX, shlex.quote: nothing in it is expanded (backslashes, braces,
    globs, $, quotes). On Windows the commands are for PowerShell, den's
    shell there: a path with anything beyond letters, digits and
    _-.:\\/ goes in single quotes, PowerShell's literal string, each ' doubled.
    """
    text = str(path)
    if not _windows():
        return shlex.quote(text)
    if re.fullmatch(r"[A-Za-z0-9_\-.:\\/]+", text):
        return text
    return "'" + text.replace("'", "''") + "'"


def _mods_commands(dest: Path, market: str, plugins: list[str]) -> list[str]:
    """Return the commands that register the deployed folder with Claude Code
    and turn each mod on. den runs neither: they change Claude Code's own
    settings (extraKnownMarketplaces, enabledPlugins), which stay the
    person's to change."""
    return [f"claude plugin marketplace add {_quoted(dest)}"] + [
        f"claude plugin install {name}@{market}" for name in plugins
    ]


def _install_mods(argv: list[str]) -> int:
    """Deploy den's Claude Code mods to the data dir as a folder marketplace,
    then print the commands that turn them on. Claude Code reads a folder
    marketplace's plugins from the folder itself and fetches nothing, so a
    later `den install mods` reaches a session through /reload-plugins."""
    dry_run = force = False
    for a in argv:
        if a == "--dry-run":
            dry_run = True
        elif a == "--force":
            force = True
        else:
            print(f"den install mods: unexpected arg '{a}'", file=sys.stderr)
            return 2

    src = mods_dir()
    listed = _marketplace(src)
    files = mod_files()
    if listed is None or not files:
        print("den install mods: no Claude Code mods are bundled", file=sys.stderr)
        return 1
    market, plugins = listed
    dest_root = _mods_target()
    if dry_run:
        print(
            f"[dry-run] claude-mods -> {dest_root}/"
            f" ({len(files)} files: {', '.join(plugins)})"
        )
        return 0
    writer = _Writer(force=force)
    for f in files:
        writer.stage(dest_root / f.relative_to(src), f.read_bytes())
    print(f"installing Claude Code mods -> {dest_root}")
    skipped = writer.commit()
    shell = " in PowerShell" if _windows() else ""
    print(
        f"\nTo turn them on in Claude Code, run once{shell} (den changes no"
        " Claude Code setting itself):"
    )
    for line in _mods_commands(dest_root, market, plugins):
        print(f"  {line}")
    print(
        "After a later 'den install mods', run /reload-plugins in a session to"
        " load the new version."
    )
    return 1 if skipped else 0


def _usage() -> None:
    print(
        "usage: den install [<target>] [args]\n"
        "\n"
        "With no target (in a terminal), den install asks per component.\n"
        "\n"
        "Targets:\n"
        "  skills [--tool T]... [--all-tools] [--target DIR]...\n"
        "         [--with-parent] [--no-den-cli] [--profile weak|frontier]\n"
        "         [--dry-run] [--codex-config] [--force]\n"
        "  shell  [--dry-run] [--no-extras] [--force]\n"
        "         [--coreutils|--no-coreutils] [--bin|--no-bin] [--zsh-plugins]\n"
        "  cheatsheets [--dry-run] [--force]                  "
        " bundled sheets -> data dir\n"
        "  mods   [--dry-run] [--force]                        "
        " Claude Code mods -> data dir\n"
        "\n"
        "Existing files that differ are kept unless you confirm (or pass --force,\n"
        "which first copies each one it overwrites to <file>.den.bak, or to\n"
        "<file>.den.bak.N when an earlier backup holds something else).\n"
        "\n"
        f"Tools: {', '.join(_TOOLS)}.\n"
        "skills with no --tool/--target deploys to ~/.claude and ~/.agents.\n"
        "--profile frontier (default) deploys the frontier parent; weak deploys\n"
        "the skill router (for weak/local models; typically with --target)."
    )


def main(argv: list[str] | None = None) -> int:  # ruff: ignore[too-many-return-statements]  # target dispatch
    args = argv if argv is not None else sys.argv[1:]
    if args and args[0] in {"-h", "--help", "help"}:
        _usage()
        return 0
    if not args:
        if sys.stdin.isatty():
            return _interactive()
        _usage()
        return 0
    target, rest = args[0], args[1:]
    # Leaf-level help: `den install skills --help` etc. should print usage, not
    # error.
    if target in {"skills", "shell", "cheatsheets", "mods"} and any(
        a in {"-h", "--help", "help"} for a in rest
    ):
        _usage()
        return 0
    if target == "skills":
        return _install_skills_cmd(rest)
    if target == "shell":
        from ._shell import install_shell

        return install_shell(rest)
    if target == "hook":
        from ._hook import removed

        return removed(
            "den install hook", "'den uninstall hook' removes what it installed"
        )
    if target == "cheatsheets":
        return _install_cheatsheets(rest)
    if target == "mods":
        return _install_mods(rest)
    print(
        f"den install: unknown target '{target}'"
        " (try: skills, shell, cheatsheets, mods)",
        file=sys.stderr,
    )
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
