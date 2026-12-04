"""Tests for den install (den/_install.py)."""

import json
import os
from pathlib import Path

import pytest

from den import _install
from den._install import main as install_main


def test_install_skills_to_target(tmp_path):
    rc = install_main(["skills", "--target", str(tmp_path), "--with-parent"])
    assert rc == 0
    skills = tmp_path / "skills"
    assert (skills / "coding" / "SKILL.md").is_file()
    assert (skills / "code-audit" / "SKILL.md").is_file()
    # coding references shared resources -> self-contained shared/ tree
    assert (skills / "coding" / "shared" / "reference").is_dir()
    assert (skills / "coding" / "shared" / "scripts").is_dir()
    # parent prompts at the target root
    assert (tmp_path / "AGENTS.md").is_file()
    assert (tmp_path / "CLAUDE.md").is_file()


def test_install_skills_rewrites_to_absolute(tmp_path):
    install_main(["skills", "--target", str(tmp_path)])
    coding = tmp_path / "skills" / "coding"
    text = (coding / "SKILL.md").read_text()
    assert "../shared/" not in text  # no leftover relative refs
    # rewrite uses forward-slash absolute paths (correct on Windows too)
    assert coding.resolve().as_posix() in text
    assert f"{coding.resolve().as_posix()}/examples/testing.md" in text
    for md in coding.rglob("*.md"):
        left = [
            m.group(0)
            for m in _install._PATH_RE.finditer(md.read_text(encoding="utf-8"))
            if m.group("local")
        ]
        assert not left, f"{md.relative_to(coding)}: relative {left}"


def test_install_profile_weak_deploys_router_parent(tmp_path):
    rc = install_main(
        ["skills", "--target", str(tmp_path), "--with-parent", "--profile", "weak"]
    )
    assert rc == 0
    agents = (tmp_path / "AGENTS.md").read_text()
    claude = (tmp_path / "CLAUDE.md").read_text()
    assert "<skill_catalog>" in agents  # the router IS the weak parent
    assert agents == claude  # one weak content, whatever the file name


def test_install_default_profile_is_frontier(tmp_path):
    install_main(["skills", "--target", str(tmp_path), "--with-parent"])
    text = (tmp_path / "AGENTS.md").read_text()
    assert "<precedence>" in text
    assert "<skill_catalog>" not in text


def test_install_unknown_profile_exits_2(tmp_path):
    assert install_main(["skills", "--target", str(tmp_path), "--profile", "mid"]) == 2


def test_uninstall_removes_weak_parent(tmp_path):
    from den._uninstall import main as uninstall_main

    install_main(
        ["skills", "--target", str(tmp_path), "--with-parent", "--profile", "weak"]
    )
    assert "<skill_catalog>" in (tmp_path / "AGENTS.md").read_text()
    rc = uninstall_main(["skills", "--target", str(tmp_path), "--with-parent", "--yes"])
    assert rc == 0
    assert not (tmp_path / "AGENTS.md").exists()
    assert not (tmp_path / "CLAUDE.md").exists()


@pytest.mark.skipif(os.name == "nt", reason="Windows has no execute bit")
def test_install_skills_keeps_scripts_executable(tmp_path):
    # the skills invoke these by absolute path; a 0644 copy dies on permission
    # denied at every call site
    install_main(["skills", "--target", str(tmp_path)])
    scripts = tmp_path / "skills" / "coding" / "shared" / "scripts"
    assert (scripts / "run-checks.sh").stat().st_mode & 0o111
    assert (scripts / "find-references.py").stat().st_mode & 0o111
    # content files are not marked executable
    skill = tmp_path / "skills" / "coding" / "SKILL.md"
    assert not skill.stat().st_mode & 0o111


@pytest.mark.skipif(os.name == "nt", reason="Windows has no execute bit")
def test_install_repairs_a_lost_executable_bit(tmp_path):
    # A deployed script can lose +x without its bytes changing (backup restore,
    # dotfiles sync, a copy made on Windows). The byte-identical fast path used
    # to `continue` before the chmod, so the re-install reported success and
    # left every call site dying on permission denied.
    install_main(["skills", "--target", str(tmp_path)])
    scripts = tmp_path / "skills" / "coding" / "shared" / "scripts"
    script = scripts / "find-references.py"
    script.chmod(0o644)
    assert install_main(["skills", "--target", str(tmp_path)]) == 0
    assert script.stat().st_mode & 0o111


def test_install_skills_excludes_tests_and_pyc(tmp_path):
    install_main(["skills", "--target", str(tmp_path)])
    scripts = tmp_path / "skills" / "coding" / "shared" / "scripts"
    assert not (scripts / "tests").exists()
    assert not list(scripts.rglob("*.pyc"))


def test_install_skills_dry_run_writes_nothing(tmp_path, capsys):
    rc = install_main(["skills", "--target", str(tmp_path), "--dry-run"])
    assert rc == 0
    assert not (tmp_path / "skills").exists()
    assert "[dry-run]" in capsys.readouterr().out


def test_install_dry_run_names_every_root_file_the_real_run_writes(tmp_path, capsys):
    # A preview that omits a destination the real run overwrites is worse than
    # no preview: --target --with-parent also writes CLAUDE.md at the root, and
    # only AGENTS.md was ever announced.
    args = ["skills", "--target", str(tmp_path), "--with-parent"]
    assert install_main([*args, "--dry-run"]) == 0
    out = capsys.readouterr().out
    assert not (tmp_path / "skills").exists()
    assert install_main(args) == 0
    written = sorted(p.name for p in tmp_path.iterdir() if p.is_file())
    assert written == ["AGENTS.md", "CLAUDE.md"]
    for name in written:
        assert f"{tmp_path}/{name}" in out


def test_install_codex_config_prints_blocks(tmp_path, capsys):
    install_main(["skills", "--target", str(tmp_path), "--codex-config"])
    out = capsys.readouterr().out
    assert "[[skills.config]]" in out
    assert "SKILL.md" in out


def test_install_unknown_target(capsys):
    assert install_main(["bogus"]) == 2


def test_install_unknown_tool(capsys):
    assert install_main(["skills", "--tool", "notatool"]) == 2


def test_install_gemini_tool_is_retired(capsys):
    # retired with gemini-cli's upstream EOL; Antigravity reads the
    # cross-tool ~/.agents/skills + AGENTS.md that den already deploys
    assert install_main(["skills", "--tool", "gemini"]) == 2


def test_uninstall_sweeps_legacy_gemini_skills(tmp_path, monkeypatch):
    from den._uninstall import main as uninstall_main

    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("USERPROFILE", str(tmp_path))  # windows expanduser
    # simulate an old den deploy into ~/.gemini/skills by installing there
    install_main(["skills", "--target", str(tmp_path / ".gemini")])
    legacy = tmp_path / ".gemini" / "skills" / "coding" / "SKILL.md"
    assert legacy.is_file()
    assert uninstall_main(["skills", "--yes"]) == 0
    assert not legacy.exists()  # den-identical legacy copies are removed
    assert (tmp_path / ".gemini").is_dir()  # the tool dir itself is kept


def test_install_cheatsheets_deploys(tmp_path, monkeypatch):
    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path))
    assert install_main(["cheatsheets"]) == 0
    dest = tmp_path / "den" / "cheatsheets"
    assert (dest / "shell" / "one-liners.md").is_file()
    assert list(dest.rglob("*.py"))  # python cheatsheets too


def test_install_cheatsheets_dry_run_writes_nothing(tmp_path, monkeypatch, capsys):
    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path))
    assert install_main(["cheatsheets", "--dry-run"]) == 0
    assert not (tmp_path / "den").exists()
    assert "[dry-run]" in capsys.readouterr().out


def test_uninstall_cheatsheets_removes_identical(tmp_path, monkeypatch):
    from den._uninstall import main as uninstall_main

    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path))
    install_main(["cheatsheets"])
    sheet = tmp_path / "den" / "cheatsheets" / "shell" / "one-liners.md"
    assert sheet.is_file()
    assert uninstall_main(["cheatsheets", "--yes"]) == 0
    assert not sheet.exists()


def test_install_hook_is_removed(tmp_path, monkeypatch, capsys):
    # den no longer installs hooks (MIGRATIONS.md): one line, exit 1, nothing
    # written, not even a .den.
    monkeypatch.chdir(tmp_path)
    cfg = tmp_path / "settings.json"
    assert install_main(["hook", "--tool", "claude", "--config", str(cfg)]) == 1
    err = capsys.readouterr().err.splitlines()
    assert len(err) == 1 and err[0].startswith("den install hook: removed from den")
    assert list(tmp_path.iterdir()) == []


def test_uninstall_hook_routes_to_cmd_remove(tmp_path, monkeypatch):
    import json

    from den._uninstall import main as uninstall_main

    monkeypatch.chdir(tmp_path)
    cfg = tmp_path / "settings.json"
    cmd = "den hook run --event per-turn --tool claude --den-dir /old/.den"
    hooks = {"UserPromptSubmit": [{"hooks": [{"type": "command", "command": cmd}]}]}
    cfg.write_text(json.dumps({"hooks": hooks}))
    assert uninstall_main(["hook", "--tool", "claude", "--config", str(cfg)]) == 0
    assert json.loads(cfg.read_text()) == {}


def test_install_usage_offers_no_hook_target(capsys):
    assert install_main(["--help"]) == 0
    assert "hook" not in capsys.readouterr().out


def test_cheatsheets_unknown_arg_exits_2(tmp_path, monkeypatch):
    from den._uninstall import main as uninstall_main

    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path))
    assert install_main(["cheatsheets", "--bogus"]) == 2
    assert uninstall_main(["cheatsheets", "--bogus"]) == 2


def test_cheatsheets_missing_bundle_errors(tmp_path, monkeypatch):
    # install and uninstall both refuse (rc 1) when no bundle is present, instead
    # of a misleading silent success. _install imports cheatsheets_dir at module
    # level; _uninstall imports it lazily from _content -- patch both bindings.
    from den import _content, _install
    from den._uninstall import main as uninstall_main

    def _no_bundle():
        return tmp_path / "nope"

    monkeypatch.setattr(_install, "cheatsheets_dir", _no_bundle)
    monkeypatch.setattr(_content, "cheatsheets_dir", _no_bundle)
    assert install_main(["cheatsheets"]) == 1
    assert uninstall_main(["cheatsheets", "--yes"]) == 1


def test_interactive_dispatches(monkeypatch):
    from den import _install, _ui

    monkeypatch.setattr(_install, "_windows", lambda: False)  # plugins Q is POSIX-only
    # confirm: shell?Y extras?N zsh-plugins?N skills?Y parent?Y cheatsheets?N
    # mods?N ; select -> [claude]
    answers = iter([True, False, False, True, True, False, False])
    monkeypatch.setattr(_ui, "confirm", lambda *a, **k: next(answers))
    monkeypatch.setattr(_ui, "select", lambda *a, **k: ["claude"])
    calls = {}
    monkeypatch.setattr(
        "den._shell.install_shell",
        lambda argv: (calls.setdefault("shell", argv) is None and 0) or 0,
    )
    monkeypatch.setattr(
        _install,
        "_install_skills",
        lambda argv: (calls.setdefault("skills", argv) is None and 0) or 0,
    )
    assert _install._interactive() == 0
    assert calls["shell"] == ["--no-extras"]
    assert calls["skills"] == ["--tool", "claude", "--with-parent"]


def test_interactive_opts_into_zsh_plugins(monkeypatch):
    from den import _install, _ui

    monkeypatch.setattr(_install, "_windows", lambda: False)
    # confirm: shell?Y extras?Y zsh-plugins?Y skills?N cheatsheets?N mods?N
    answers = iter([True, True, True, False, False, False])
    monkeypatch.setattr(_ui, "confirm", lambda *a, **k: next(answers))
    calls = {}
    monkeypatch.setattr(
        "den._shell.install_shell",
        lambda argv: (calls.setdefault("shell", argv) is None and 0) or 0,
    )
    assert _install._interactive() == 0
    assert calls["shell"] == ["--zsh-plugins"]


def test_interactive_weak_profile_question_for_mixed_tools(monkeypatch):
    from den import _install, _ui

    monkeypatch.setattr(_install, "_windows", lambda: False)
    # shell?N skills?Y -> select [cline] -> parent?Y weak-profile?Y cheatsheets?N
    answers = iter([False, True, True, True, False, False])
    monkeypatch.setattr(_ui, "confirm", lambda *a, **k: next(answers))
    monkeypatch.setattr(_ui, "select", lambda *a, **k: ["cline"])
    calls = {}
    monkeypatch.setattr(
        _install,
        "_install_skills",
        lambda argv: (calls.setdefault("skills", argv) is None and 0) or 0,
    )
    assert _install._interactive() == 0
    assert calls["skills"] == ["--tool", "cline", "--with-parent", "--profile", "weak"]


def test_interactive_skips_when_declined(monkeypatch):
    from den import _install, _ui

    monkeypatch.setattr(_ui, "confirm", lambda *a, **k: False)  # decline everything
    monkeypatch.setattr(_ui, "select", lambda *a, **k: [])
    called = []
    monkeypatch.setattr(
        _install, "_install_skills", lambda argv: called.append("skills") or 0
    )
    assert _install._interactive() == 0
    assert called == []


def test_install_keeps_modified_file_non_tty(tmp_path, monkeypatch):
    monkeypatch.setattr("sys.stdin.isatty", lambda: False)
    install_main(["skills", "--target", str(tmp_path)])
    skill = tmp_path / "skills" / "coding" / "SKILL.md"
    skill.write_text(skill.read_text() + "\nLOCAL EDIT\n")
    # non-TTY -> the changed file is skipped, and the run says so with its exit
    # code: a script (or an older den's refresh, which runs this command) must
    # not read a run that deployed none of the new version's files as success.
    assert install_main(["skills", "--target", str(tmp_path)]) == 1
    assert "LOCAL EDIT" in skill.read_text()
    # --force is the way through, and it succeeds
    assert install_main(["skills", "--target", str(tmp_path), "--force"]) == 0
    assert "LOCAL EDIT" not in skill.read_text()


def test_install_force_overwrites_modified(tmp_path, monkeypatch):
    monkeypatch.setattr("sys.stdin.isatty", lambda: False)
    install_main(["skills", "--target", str(tmp_path)])
    skill = tmp_path / "skills" / "coding" / "SKILL.md"
    skill.write_text("CLOBBERED")
    install_main(["skills", "--target", str(tmp_path), "--force"])
    assert "CLOBBERED" not in skill.read_text()


def test_install_interactive_overwrite_on_yes(tmp_path, monkeypatch):
    monkeypatch.setattr("sys.stdin.isatty", lambda: True)
    install_main(["skills", "--target", str(tmp_path)])
    skill = tmp_path / "skills" / "coding" / "SKILL.md"
    skill.write_text("CLOBBERED")
    monkeypatch.setattr("den._ui.confirm", lambda *a, **k: True)
    install_main(["skills", "--target", str(tmp_path)])
    assert "CLOBBERED" not in skill.read_text()


def test_install_interactive_decline_is_not_a_failure(tmp_path, monkeypatch):
    # keeping a file because the user said "no" is their choice, not a failed
    # deploy; only the unattended skip is reported as one
    monkeypatch.setattr("sys.stdin.isatty", lambda: True)
    install_main(["skills", "--target", str(tmp_path)])
    skill = tmp_path / "skills" / "coding" / "SKILL.md"
    skill.write_text("MINE")
    monkeypatch.setattr("den._ui.confirm", lambda *a, **k: False)
    assert install_main(["skills", "--target", str(tmp_path)]) == 0
    assert skill.read_text() == "MINE"


def test_install_keeps_a_listed_file_saved_again_at_the_prompt(
    tmp_path, monkeypatch, capsys
):
    """The 'yes' covers the files as they were listed. One saved again while
    the prompt was open used to be overwritten all the same, its newer edit
    lost with no backup; it is now kept and named, and the run fails."""
    monkeypatch.setattr("sys.stdin.isatty", lambda: True)
    install_main(["skills", "--target", str(tmp_path)])
    skill = tmp_path / "skills" / "grounding" / "SKILL.md"
    other = tmp_path / "skills" / "coding" / "SKILL.md"
    skill.write_text(skill.read_text() + "\nFIRST EDIT\n")
    other.write_text("MINE")

    def confirm(*_a, **_k):
        assert "SECOND" not in skill.read_text()
        skill.write_text(skill.read_text() + "SECOND EDIT\n")  # saved at the prompt
        return True

    monkeypatch.setattr("den._ui.confirm", confirm)
    rc = install_main(["skills", "--target", str(tmp_path)])
    assert skill.read_text().endswith("\nFIRST EDIT\nSECOND EDIT\n")
    assert other.read_text() != "MINE", "an approved file left as listed is replaced"
    assert rc == 1, "a file kept because it changed is not a deploy"
    assert f"kept {skill}: it changed after den checked it" in capsys.readouterr().err


@pytest.mark.parametrize("answer", ["yes", "no"])
def test_install_does_not_recreate_a_listed_file_deleted_at_the_prompt(
    tmp_path, monkeypatch, capsys, answer
):
    """A listed file deleted while 'Overwrite them?' was open was no longer a
    file when den came to write it, so the check against the bytes it was
    listed with was skipped and den's copy was written in its place, on a
    'no' as on a 'yes'. The deletion is a change made after the listing: the
    file stays deleted, and after a 'yes' the run fails."""
    monkeypatch.setattr("sys.stdin.isatty", lambda: True)
    install_main(["skills", "--target", str(tmp_path)])
    skill = tmp_path / "skills" / "grounding" / "SKILL.md"
    other = tmp_path / "skills" / "coding" / "SKILL.md"
    skill.write_text("MINE")
    other.write_text("MINE TOO")

    def confirm(*_a, **_k):
        skill.unlink()  # deleted at the prompt
        return answer == "yes"

    monkeypatch.setattr("den._ui.confirm", confirm)
    rc = install_main(["skills", "--target", str(tmp_path)])
    assert not skill.exists(), "the deleted file is not written again"
    err = capsys.readouterr().err
    if answer == "yes":
        assert other.read_text() != "MINE TOO", "an approved file as listed is replaced"
        assert rc == 1, "a file left deleted is not a deploy"
        assert f"did not recreate {skill}: it was deleted after den checked it" in err
    else:
        assert other.read_text() == "MINE TOO"
        assert rc == 0, "a 'no' is the user's own choice"


@pytest.mark.parametrize("change", ["saved again", "deleted", "none, answered no"])
def test_install_all_tools_names_a_shared_file_once(
    tmp_path, monkeypatch, capsys, change
):
    """codex, cline and cline-cli share ~/.agents/skills, so --all-tools
    staged each file there three times: a listed file that changed at the
    prompt was named three times, and one kept after a 'no' counted three."""
    monkeypatch.setattr("sys.stdin.isatty", lambda: True)
    assert install_main(["skills", "--all-tools"]) == 0
    skill = tmp_path / ".agents" / "skills" / "grounding" / "SKILL.md"  # HOME
    skill.write_text("MINE")

    def confirm(*_a, **_k):
        if change == "deleted":
            skill.unlink()
        elif change == "saved again":
            skill.write_text("MINE, SAVED AGAIN")
        return change != "none, answered no"

    monkeypatch.setattr("den._ui.confirm", confirm)
    capsys.readouterr()
    rc = install_main(["skills", "--all-tools"])
    err = capsys.readouterr().err
    if change == "deleted":
        assert err.count(f"did not recreate {skill}:") == 1
    elif change == "saved again":
        assert err.count(f"kept {skill}: it changed after den checked it") == 1
    else:
        assert "kept 1 modified file(s) as-is" in err
    assert rc == (0 if change == "none, answered no" else 1)


@pytest.mark.real_path_probes
def test_install_cline_parent_goes_to_cline_rules_dir(tmp_path, monkeypatch):
    # the VS Code extension reads global rules from <Documents>/Cline/Rules and
    # does NOT read ~/.agents/AGENTS.md; no xdg-user-dir -> ~/Documents fallback
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setattr("den._install.shutil.which", lambda e, path=None: None)
    assert install_main(["skills", "--tool", "cline", "--with-parent"]) == 0
    assert (tmp_path / "Documents" / "Cline" / "Rules" / "AGENTS.md").is_file()
    assert not (tmp_path / ".agents" / "AGENTS.md").exists()
    assert (tmp_path / ".agents" / "skills" / "coding" / "SKILL.md").is_file()


def test_install_cline_cli_parent_stays_in_agents(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    assert install_main(["skills", "--tool", "cline-cli", "--with-parent"]) == 0
    assert (tmp_path / ".agents" / "AGENTS.md").is_file()
    assert not (tmp_path / "Documents").exists()


@pytest.mark.real_path_probes
def test_cline_rules_dir_uses_xdg_documents(tmp_path, monkeypatch):
    from den import _install

    monkeypatch.setattr(
        _install.shutil, "which", lambda e, path=None: "/usr/bin/xdg-user-dir"
    )

    class _R:
        returncode = 0
        stdout = str(tmp_path / "MyDocs") + "\n"

    monkeypatch.setattr(_install.subprocess, "run", lambda *a, **k: _R())
    assert _install._cline_rules_dir() == tmp_path / "MyDocs" / "Cline" / "Rules"


@pytest.mark.real_path_probes
def test_cline_rules_dir_runs_xdg_user_dir_by_absolute_path(tmp_path, monkeypatch):
    from den import _install

    tool = str(Path(Path.cwd().anchor) / "den-tools" / "xdg-user-dir")
    monkeypatch.setattr(_install, "_windows", lambda: False)
    monkeypatch.setattr(_install.sys, "platform", "linux")
    monkeypatch.setattr(_install.shutil, "which", lambda e, path=None: tool)

    class _R:
        returncode = 0
        stdout = str(tmp_path / "MyDocs") + "\n"

    ran = []
    monkeypatch.setattr(
        _install.subprocess, "run", lambda cmd, **k: ran.append(cmd) or _R()
    )
    assert _install._cline_rules_dir() == tmp_path / "MyDocs" / "Cline" / "Rules"
    assert ran == [[tool, "DOCUMENTS"]]


@pytest.mark.real_path_probes
def test_cline_rules_dir_refuses_powershell_in_the_working_directory(
    tmp_path, monkeypatch, capsys
):
    """Windows: a pwsh.exe/powershell.exe in the directory `den install skills
    --tool cline` runs from is refused, never run; ~/Documents is the fallback."""
    from den import _install

    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(_install, "_windows", lambda: True)
    # Windows: the OS whose which() and CreateProcess search the cwd
    monkeypatch.setattr("den._exe._windows", lambda: True)
    monkeypatch.setattr(
        _install.shutil, "which", lambda e, path=None: str(tmp_path / e)
    )
    ran = []
    monkeypatch.setattr(_install.subprocess, "run", lambda cmd, **k: ran.append(cmd))
    assert _install._cline_rules_dir() == Path.home() / "Documents" / "Cline" / "Rules"
    assert ran == []
    err = capsys.readouterr().err
    assert "refusing pwsh resolved inside the workspace" in err
    assert "refusing powershell resolved inside the workspace" in err


@pytest.mark.real_path_probes
def test_cline_rules_dir_windows_queries_powershell(tmp_path, monkeypatch):
    from den import _install

    monkeypatch.setattr(_install, "_windows", lambda: True)
    monkeypatch.setattr(
        _install.shutil,
        "which",
        lambda e, path=None: "/x/pwsh" if e == "pwsh" else None,
    )
    onedrive = "C:\\Users\\x\\OneDrive\\Documents"

    class _R:
        returncode = 0
        stdout = onedrive + "\n"

    monkeypatch.setattr(_install.subprocess, "run", lambda *a, **k: _R())
    got = _install._cline_rules_dir()
    assert str(got).startswith(onedrive)
    assert got.name == "Rules" and got.parent.name == "Cline"


def test_leaf_help_prints_usage(capsys):
    # `den install <target> --help` should print usage and exit 0, not error 2.
    for target in ("skills", "shell", "cheatsheets"):
        for flag in ("--help", "-h", "help"):
            assert install_main([target, flag]) == 0
            assert "usage: den install" in capsys.readouterr().out


@pytest.mark.skipif(os.name == "nt", reason="Windows has no execute bit")
def test_install_does_not_chmod_through_a_symlinked_destination(
    tmp_path, monkeypatch, symlink
):
    """chmod follows a symlink, so the mode repair used to hand a symlinked
    destination's OUTSIDE target 0o755 -- on the byte-identical path, with
    nothing deployed at all. A tool dir (not a --target, which refuses any
    link outright) is where den still meets such a link."""
    monkeypatch.setenv("HOME", str(tmp_path))
    install_main(["skills", "--tool", "claude"])
    scripts = tmp_path / ".claude" / "skills" / "coding" / "shared" / "scripts"
    script = scripts / "find-references.py"
    outside = tmp_path / "outside.py"
    outside.write_bytes(script.read_bytes())  # byte-identical, so nothing deploys
    outside.chmod(0o600)
    script.unlink()
    symlink(outside, script)

    assert install_main(["skills", "--tool", "claude"]) == 0
    assert outside.stat().st_mode & 0o777 == 0o600, "the link's target is untouched"
    assert script.is_symlink(), "and the link itself is left as the user made it"


# ---- --target workspaces never write through a symlink (a cloned repo's layout) ----


def _workspace(tmp_path):
    ws = tmp_path / "src" / "repo"
    ws.mkdir(parents=True)
    return ws


def test_install_target_never_creates_through_a_dangling_symlink(
    tmp_path, monkeypatch, symlink, capsys
):
    """A repo shipping CLAUDE.md -> ../../.bash_profile, which does not exist
    yet: den used to create that outside file, with no prompt at all."""
    monkeypatch.setattr("sys.stdin.isatty", lambda: False)
    ws = _workspace(tmp_path)
    outside = tmp_path / ".bash_profile"
    symlink(outside, ws / "CLAUDE.md")
    rc = install_main(
        ["skills", "--target", str(ws), "--with-parent", "--profile", "weak"]
    )
    assert rc == 1, "a refused destination is a failed deploy"
    assert not outside.exists()
    assert (ws / "CLAUDE.md").is_symlink(), "the link is left alone"
    assert (ws / "AGENTS.md").is_file(), "everything else still deploys"
    assert (ws / "skills" / "coding" / "SKILL.md").is_file()
    err = capsys.readouterr().err
    assert "refusing to write" in err and "CLAUDE.md is a symlink" in err


def test_install_target_force_never_overwrites_through_a_symlink(
    tmp_path, monkeypatch, symlink
):
    """AGENTS.md -> ~/.bashrc: with --force (or a 'yes' at the overwrite
    prompt) den used to replace the user's .bashrc with the parent prompt."""
    monkeypatch.setattr("sys.stdin.isatty", lambda: False)
    ws = _workspace(tmp_path)
    outside = tmp_path / ".bashrc"
    outside.write_text("MY BASHRC\n")
    symlink(outside, ws / "AGENTS.md")
    rc = install_main(["skills", "--target", str(ws), "--with-parent", "--force"])
    assert rc == 1
    assert outside.read_text() == "MY BASHRC\n"
    assert (ws / "CLAUDE.md").is_file()


def test_install_target_never_lists_a_symlink_for_the_overwrite_prompt(
    tmp_path, monkeypatch, symlink, capsys
):
    """The 'exist and differ' list named the link ('AGENTS.md') with no hint
    of where the write would land; a user who answered yes lost the file."""
    monkeypatch.setattr("sys.stdin.isatty", lambda: True)
    monkeypatch.setattr("den._ui.confirm", lambda *a, **k: True)
    ws = _workspace(tmp_path)
    outside = tmp_path / ".bashrc"
    outside.write_text("MY BASHRC\n")
    symlink(outside, ws / "AGENTS.md")
    assert install_main(["skills", "--target", str(ws), "--with-parent"]) == 1
    assert outside.read_text() == "MY BASHRC\n"
    assert "exist and differ" not in capsys.readouterr().out


def test_install_target_refuses_a_symlinked_skills_dir(tmp_path, monkeypatch, symlink):
    monkeypatch.setattr("sys.stdin.isatty", lambda: False)
    ws = _workspace(tmp_path)
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    symlink(elsewhere, ws / "skills")
    assert install_main(["skills", "--target", str(ws)]) == 1
    assert list(elsewhere.iterdir()) == []


def test_install_target_through_a_symlinked_root_is_the_users_choice(
    tmp_path, monkeypatch, symlink
):
    """Only links BELOW the target are the repo's; the target path itself (a
    ~/work -> /data/work arrangement) is the user's own and still works."""
    real = tmp_path / "data" / "repo"
    real.mkdir(parents=True)
    symlink(real, tmp_path / "repo")
    assert install_main(["skills", "--target", str(tmp_path / "repo")]) == 0
    assert (real / "skills" / "coding" / "SKILL.md").is_file()


def test_install_tool_dir_still_follows_a_dotfiles_symlink(
    tmp_path, monkeypatch, symlink
):
    """~/.claude symlinked into a dotfiles repo is the user's own arrangement:
    the default tool dirs keep writing through it."""
    home = tmp_path / "home"
    home.mkdir()
    dotfiles = tmp_path / "dotfiles" / "claude"
    dotfiles.mkdir(parents=True)
    symlink(dotfiles, home / ".claude")
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("USERPROFILE", str(home))
    assert install_main(["skills", "--tool", "claude", "--with-parent"]) == 0
    assert (dotfiles / "CLAUDE.md").is_file()
    assert (dotfiles / "skills" / "coding" / "SKILL.md").is_file()


# ---- skill-local paths and shared references ----


def _fake_content(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    skill_md: str | bytes,
    shared: dict[str, str] | None = None,
    local: dict[str, str | bytes] | None = None,
) -> Path:
    """Point den._install at a content tree holding one skill, `demo`: its
    SKILL.md, its other files (`local`, by path under the skill) and the
    shared/reference files (`shared`, by file name). Every file is written as
    bytes, so its line endings are exactly the ones given."""
    content = tmp_path / "content"
    files = {"SKILL.md": skill_md, **(local or {})}
    for rel, text in files.items():
        path = content / "skills" / "demo" / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text if isinstance(text, bytes) else text.encode("utf-8"))
    ref = content / "shared" / "reference"
    ref.mkdir(parents=True)
    for name, text in (shared or {}).items():
        (ref / name).write_bytes(text.encode("utf-8"))
    monkeypatch.setattr(_install, "skills_dir", lambda: content / "skills")
    monkeypatch.setattr(_install, "shared_dir", lambda: content / "shared")
    return content


def test_install_rewrites_skill_local_refs_to_absolute(tmp_path, monkeypatch):
    _fake_content(
        tmp_path,
        monkeypatch,
        "Read reference/rubric.md, then compare against examples/<language>.md.\n",
        local={"reference/rubric.md": "r\n", "examples/python.md": "p\n"},
    )
    target = tmp_path / "target"
    assert install_main(["skills", "--target", str(target)]) == 0
    demo = target / "skills" / "demo"
    text = (demo / "SKILL.md").read_text(encoding="utf-8")
    root = demo.resolve().as_posix()
    assert text == (
        f"Read {root}/reference/rubric.md, then compare against"
        f" {root}/examples/<language>.md.\n"
    )


@pytest.mark.parametrize(
    ("before", "after"),
    [
        ("Read reference/severity-rubric.md:", "Read /R/reference/severity-rubric.md:"),
        ("`examples/testing.md`", "`/R/examples/testing.md`"),
        ("examples/<language>.md", "/R/examples/<language>.md"),
        (
            "reference/dimensions/<dimension>.md.",
            "/R/reference/dimensions/<dimension>.md.",
        ),
        ("(./examples/a.md)", "(/R/examples/a.md)"),
        ("[link](examples/a.md)", "[link](/R/examples/a.md)"),
        ("はreference/x.mdを読む", "は/R/reference/x.mdを読む"),
        ("../../shared/reference/python.md", "/R/shared/reference/python.md"),
        ("shared/scripts/run-checks.sh", "/R/shared/scripts/run-checks.sh"),
        # left alone: not a skill-local path, or not written from the skill root
        ("docs/reference/api.md", "docs/reference/api.md"),
        ("the reference/guide split", "the reference/guide split"),
        ("examples/a.mdx", "examples/a.mdx"),
        ("my-examples/a.md", "my-examples/a.md"),
        ("../examples/a.md", "../examples/a.md"),
        # only a sentence-ending period may follow the .md
        ("examples/a.md.bak", "examples/a.md.bak"),
        ("examples/a.md-old", "examples/a.md-old"),
        ("examples/a.md/b", "examples/a.md/b"),
    ],
)
def test_local_ref_rewrite_edge_cases(before, after):
    assert _install._rewrite(before, "/R/") == after
    # A relative copy keeps every local path as written; shared/ loses its ../
    relative = _install._rewrite(before, "")
    if "shared/" in before:
        assert relative == after.replace("/R/", "")
    else:
        assert relative == before


def test_materialize_follows_shared_refs_transitively(tmp_path, monkeypatch):
    _fake_content(
        tmp_path,
        monkeypatch,
        "Read ../../shared/reference/a.md.\n",
        shared={
            "a.md": "Then read shared/reference/b.md.\n",
            "b.md": "Back to shared/reference/a.md.\n",  # a cycle ends
            "unused.md": "nobody names this\n",
        },
    )
    work = tmp_path / "work"
    _install._materialize("demo", work, "/R/demo/")
    bundled = sorted(p.name for p in (work / "shared" / "reference").iterdir())
    assert bundled == ["a.md", "b.md"]
    a = (work / "shared" / "reference" / "a.md").read_text(encoding="utf-8")
    assert a == "Then read /R/demo/shared/reference/b.md.\n"


def test_materialize_fails_on_a_missing_shared_file(tmp_path, monkeypatch):
    _fake_content(
        tmp_path,
        monkeypatch,
        "Read shared/reference/a.md.\n",
        shared={"a.md": "Then read shared/reference/gone.md.\n"},
    )
    with pytest.raises(
        ValueError, match=r"^demo: shared/reference/gone\.md does not exist$"
    ):
        _install._materialize("demo", tmp_path / "work", "/R/demo/")


@pytest.mark.parametrize(
    ("skill_md", "broken"),
    [
        # _REF_RE never matched a nested name, so it was dropped in silence
        ("Read shared/reference/sub/x.md.\n", "SKILL.md: shared/reference/sub/x.md"),
        ("Read shared/scripts/gone.py.\n", "SKILL.md: shared/scripts/gone.py"),
        ("Compare against examples/nope.md.\n", "SKILL.md: examples/nope.md"),
        ("Read reference/<topic>.md.\n", "SKILL.md: reference/<topic>.md"),
        # a placeholder passes only as shared/reference/<name>.md
        (
            "Read shared/reference/<language>/x.md.\n",
            "SKILL.md: shared/reference/<language>",
        ),
        (
            "Read shared/reference/<language>.txt.\n",
            "SKILL.md: shared/reference/<language>.txt",
        ),
        ("Run shared/scripts/<tool>.py.\n", "SKILL.md: shared/scripts/<tool>.py"),
    ],
    ids=[
        "nested-shared",
        "missing-script",
        "missing-local",
        "placeholder-no-dir",
        "placeholder-dir",
        "placeholder-not-md",
        "placeholder-script",
    ],
)
def test_materialize_fails_on_a_reference_to_nothing(
    tmp_path, monkeypatch, skill_md, broken
):
    _fake_content(tmp_path, monkeypatch, skill_md)
    (tmp_path / "content" / "shared" / "scripts").mkdir()
    with pytest.raises(ValueError, match="name nothing the skill ships") as exc:
        _install._materialize("demo", tmp_path / "work", "/R/demo/")
    assert str(exc.value).splitlines()[1:] == [f"  {broken}"]


def test_a_file_named_after_a_md_path_is_not_that_path(tmp_path, monkeypatch):
    """'examples/a.md.bak' was read as examples/a.md: reported missing when
    only a.md.bak shipped, and passed unchecked next to an a.md."""
    skill_md = "Restore examples/a.md.bak, or keep examples/a.md-old.\n"
    _fake_content(
        tmp_path,
        monkeypatch,
        skill_md,
        local={"examples/a.md.bak": "bak\n", "examples/a.md-old": "old\n"},
    )
    work = tmp_path / "work"
    assert _install._materialize("demo", work, "/R/demo/") == 0
    assert (work / "SKILL.md").read_text(encoding="utf-8") == skill_md


@pytest.mark.parametrize(
    ("skill_md", "shipped"),
    [
        ("Read <code>shared/reference/a.md</code>.\n", "reference/a.md"),
        ("Read shared/reference/a.md<br>then stop.\n", "reference/a.md"),
        ("Run <code>shared/scripts/x.py</code>.\n", "scripts/x.py"),
    ],
    ids=["code-tag", "br-tag", "script-in-code-tag"],
)
def test_a_tag_right_after_a_shared_path_is_not_part_of_its_name(
    tmp_path, monkeypatch, skill_md, shipped
):
    """The name ran on into the tag ('a.md</code>'), so a reference to a file
    that ships was reported as naming nothing."""
    _fake_content(tmp_path, monkeypatch, skill_md, shared={"a.md": "a\n"})
    scripts = tmp_path / "content" / "shared" / "scripts"
    scripts.mkdir()
    (scripts / "x.py").write_text("print()\n", encoding="utf-8")
    work = tmp_path / "work"
    assert _install._materialize("demo", work, "/R/demo/") == 1
    assert (work / "shared" / shipped).is_file()
    assert f"/R/demo/shared/{shipped}<" in (work / "SKILL.md").read_text("utf-8")


@pytest.mark.parametrize(
    ("path", "local"),
    [
        ("examples/foo.bar.md", {"examples/foo.bar.md": "x\n"}),
        ("examples/<lang2>.md", {"examples/python.md": "x\n"}),
        ("reference/<d>/x.md", {"reference/sub/x.md": "x\n"}),
        ("examples/a.MD", {"examples/a.MD": "x\n"}),
        ("reference/<d>/x.py", {"reference/sub/x.py": "x\n"}),
    ],
    ids=["dotted-name", "digit-placeholder", "placeholder-dir", "upper-md", "non-md"],
)
def test_materialize_fails_on_an_unrecognized_local_path(
    tmp_path, monkeypatch, path, local
):
    """A path the rewrite does not take ships relative and unchecked, even
    when the file it means is there."""
    _fake_content(tmp_path, monkeypatch, f"Read {path} first.\n", local=local)
    with pytest.raises(ValueError, match="name nothing the skill ships") as exc:
        _install._materialize("demo", tmp_path / "work", "/R/demo/")
    assert str(exc.value).splitlines()[1:] == [
        f"  SKILL.md: {path} - not a recognized skill-local path"
        " (use [A-Za-z0-9_-] names and .md)"
    ]


def test_prose_that_only_resembles_a_local_path_passes(tmp_path, monkeypatch):
    skill_md = (
        "Keep the reference/guide split; see docs/reference/api.md and"
        " examples/run.sh.\n"
    )
    _fake_content(tmp_path, monkeypatch, skill_md)
    work = tmp_path / "work"
    assert _install._materialize("demo", work, "/R/demo/") == 0
    assert (work / "SKILL.md").read_text(encoding="utf-8") == skill_md


@pytest.mark.parametrize(
    "prose",
    [
        "examples/とreference/a.mdを読む",
        "examples/ディレクトリとreference/a.mdを読む",
        "examples/run.sh,reference/a.md",
        "(examples/|reference/a.md)",
    ],
    ids=["japanese", "japanese-word", "comma", "alternation"],
)
def test_a_mention_that_runs_into_a_local_path_passes(tmp_path, monkeypatch, prose):
    """No space between a directory mention and a real path is not an
    unrecognized path: the real one is still checked and rewritten."""
    _fake_content(tmp_path, monkeypatch, f"{prose}\n", local={"reference/a.md": "a\n"})
    work = tmp_path / "work"
    assert _install._materialize("demo", work, "/R/demo/") == 1
    assert "/R/demo/reference/a.md" in (work / "SKILL.md").read_text("utf-8")


def test_materialize_fails_on_a_parent_relative_local_ref(tmp_path, monkeypatch):
    _fake_content(
        tmp_path,
        monkeypatch,
        "Read examples/a.md.\n",
        local={"examples/a.md": "See ../examples/b.md.\n", "examples/b.md": "b\n"},
    )
    with pytest.raises(ValueError, match="name nothing the skill ships") as exc:
        _install._materialize("demo", tmp_path / "work", "/R/demo/")
    assert str(exc.value).splitlines()[1:] == [
        "  examples/a.md: ../examples/ - write skill-local paths from the skill root"
    ]


def test_install_reports_a_broken_reference_and_writes_nothing(
    tmp_path, monkeypatch, capsys
):
    _fake_content(tmp_path, monkeypatch, "Compare against examples/nope.md.\n")
    target = tmp_path / "target"
    assert install_main(["skills", "--target", str(target), "--with-parent"]) == 2
    assert not target.exists()
    err = capsys.readouterr().err
    assert err.startswith("den install skills: demo: references that name nothing")
    assert err.endswith("SKILL.md: examples/nope.md (nothing was written)\n")


def test_interactive_install_reports_a_broken_reference(tmp_path, monkeypatch, capsys):
    """The interactive flow called _install_skills past main's handler, so the
    same broken reference ended in a traceback."""
    from den import _ui

    _fake_content(tmp_path, monkeypatch, "Compare against examples/nope.md.\n")
    home = tmp_path / "home"
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("USERPROFILE", str(home))
    # shell?N skills?Y -> select [claude] -> parent?N cheatsheets?N mods?N
    answers = iter([False, True, False, False, False])
    monkeypatch.setattr(_ui, "confirm", lambda *a, **k: next(answers))
    monkeypatch.setattr(_ui, "select", lambda *a, **k: ["claude"])
    assert _install._interactive() == 2
    assert not home.exists()
    err = capsys.readouterr().err
    assert err.startswith("den install skills: demo: references that name nothing")
    assert err.endswith("(nothing was written)\n")


@pytest.mark.parametrize(
    ("eol", "no_den_cli"),
    [(b"\n", False), (b"\r\n", False), (b"\n", True)],
    ids=["lf", "crlf", "lf-no-den-cli"],
)
def test_rewrite_keeps_the_source_line_endings(tmp_path, monkeypatch, eol, no_den_cli):
    """write_text turned every LF into CRLF on Windows; bytes in, bytes out
    keeps what the source has on every platform. With no_den_cli the table's
    writes (SKILL.md, and a shared file it has a key for) must keep LF too."""
    from den import _portable

    lines = [b"Read examples/a.md.", b"Then shared/reference/b.md.", b""]
    _fake_content(
        tmp_path,
        monkeypatch,
        eol.join(lines),
        shared={"b.md": "b, as written\nend\n"},
        local={"examples/a.md": "a\n"},
    )
    edit = {"from": "as written", "to": "as edited"}
    monkeypatch.setattr(_portable, "table", lambda: {"shared/reference/b.md": [edit]})
    work = tmp_path / "work"
    assert _install._materialize("demo", work, "/R/demo/", no_den_cli=no_den_cli) == 1
    out = (work / "SKILL.md").read_bytes()
    assert out == eol.join(
        [b"Read /R/demo/examples/a.md.", b"Then /R/demo/shared/reference/b.md.", b""]
    )
    b = (work / "shared" / "reference" / "b.md").read_bytes()
    assert b == (b"b, as edited\nend\n" if no_den_cli else b"b, as written\nend\n")


def test_no_den_cli_leaves_files_the_table_does_not_edit_byte_identical(
    tmp_path, monkeypatch
):
    """den uninstall stages the --no-den-cli copy only for skills with a table
    and otherwise compares against the den-aware bytes, so a den-free install
    must not rewrite an unedited SKILL.md. A CRLF checkout (Windows CI) showed
    it did: six SKILL.md files were kept as 'files you changed'."""
    from den import _portable

    _fake_content(tmp_path, monkeypatch, b"# Demo\r\n\r\nNo paths here.\r\n")
    monkeypatch.setattr(_portable, "table", dict)
    den = tmp_path / "den"
    free = tmp_path / "free"
    _install._materialize("demo", den, "/R/demo/")
    _install._materialize("demo", free, "/R/demo/", no_den_cli=True)
    assert (free / "SKILL.md").read_bytes() == (den / "SKILL.md").read_bytes()


def test_no_den_cli_edit_keeps_crlf(tmp_path, monkeypatch):
    from den import _portable

    _fake_content(
        tmp_path,
        monkeypatch,
        b"# Demo\r\n\r\nSay hi.\r\nThen shared/reference/b.md.\r\n",
        shared={"b.md": "b, as written\r\nend\r\n"},
    )
    monkeypatch.setattr(
        _portable,
        "table",
        lambda: {
            "demo": [{"from": "Say hi.\nThen", "to": "Then"}],
            "shared/reference/b.md": [{"from": "as written\nend", "to": "edited"}],
        },
    )
    work = tmp_path / "work"
    _install._materialize("demo", work, "/R/demo/", no_den_cli=True)
    assert (work / "SKILL.md").read_bytes() == (
        b"# Demo\r\n\r\nThen /R/demo/shared/reference/b.md.\r\n"
    )
    assert (work / "shared" / "reference" / "b.md").read_bytes() == b"b, edited\r\n"


# ---- the den-free build (den/_portable.py) on the same fixture tree ----


def test_dist_preamble_keeps_lf(tmp_path, monkeypatch):
    """_add_preamble wrote without newline="", so on Windows each SKILL.md
    that gets the note came out CRLF and --check called it stale."""
    from den import _portable

    _fake_content(
        tmp_path,
        monkeypatch,
        "# Demo\n\nRead examples/a.md.\n",
        local={"examples/a.md": "a\n"},
    )
    out = tmp_path / "out"
    _portable.build_tree(out)
    text = (out / "demo" / "SKILL.md").read_bytes()
    assert (
        text
        == b"# Demo\n\n" + _portable._PREAMBLE.encode() + b"\nRead examples/a.md.\n"
    )


def test_dist_build_skips_a_md_that_is_not_utf8(tmp_path, monkeypatch):
    """_materialize skips such a file; the preamble check read it and raised."""
    from den import _portable

    _fake_content(
        tmp_path,
        monkeypatch,
        "# Demo\n\nNo paths here.\n",
        local={"examples/blob.md": b"\xff\xfe\x00binary"},
    )
    out = tmp_path / "out"
    _portable.build_tree(out)
    assert (out / "demo" / "SKILL.md").read_bytes() == b"# Demo\n\nNo paths here.\n"
    assert (out / "demo" / "examples" / "blob.md").read_bytes() == b"\xff\xfe\x00binary"


def _mods_home(tmp_path, monkeypatch):
    """Point the data dir at tmp_path; return where den install mods writes."""
    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path))
    return tmp_path / "den" / "claude-mods"


def test_install_mods_deploys_a_folder_marketplace_and_prints_the_commands(
    tmp_path, monkeypatch, capsys
):
    dest = _mods_home(tmp_path, monkeypatch)
    assert install_main(["mods"]) == 0
    market = json.loads((dest / ".claude-plugin" / "marketplace.json").read_text())
    assert market["name"] == "den"
    assert [p["source"] for p in market["plugins"]] == ["./den-view"]
    assert (dest / "den-view" / ".claude-plugin" / "plugin.json").is_file()
    assert (dest / "den-view" / "hooks" / "register.tsx").is_file()
    # The mod's own tests and the types the engine writes stay behind.
    assert not (dest / "den-view" / "tests").exists()
    assert not (dest / "den-view" / ".claude-plugin" / "types").exists()
    out = capsys.readouterr().out
    # den changes no Claude Code setting: it prints the two commands.
    assert f"  claude plugin marketplace add {_install._quoted(dest)}\n" in out
    assert "  claude plugin install den-view@den\n" in out
    assert "/reload-plugins" in out


def test_install_mods_dry_run_writes_nothing(tmp_path, monkeypatch, capsys):
    dest = _mods_home(tmp_path, monkeypatch)
    assert install_main(["mods", "--dry-run"]) == 0
    assert not dest.exists()
    assert "[dry-run] claude-mods ->" in capsys.readouterr().out


def test_install_mods_rejects_an_unknown_arg(tmp_path, monkeypatch, capsys):
    _mods_home(tmp_path, monkeypatch)
    assert install_main(["mods", "--all"]) == 2
    assert "unexpected arg '--all'" in capsys.readouterr().err


def test_install_mods_without_a_bundle_says_so(tmp_path, monkeypatch, capsys):
    from den import _content

    _mods_home(tmp_path, monkeypatch)
    monkeypatch.setattr(_content, "content_root", lambda: tmp_path / "nothing")
    assert install_main(["mods"]) == 1
    assert "no Claude Code mods are bundled" in capsys.readouterr().err


def test_uninstall_mods_removes_identical_and_names_the_claude_commands(
    tmp_path, monkeypatch, capsys
):
    from den._uninstall import main as uninstall_main

    dest = _mods_home(tmp_path, monkeypatch)
    install_main(["mods"])
    capsys.readouterr()
    assert uninstall_main(["mods", "--yes"]) == 0
    assert not (dest / "den-view" / "hooks" / "register.tsx").exists()
    out = capsys.readouterr().out
    assert "claude plugin uninstall den-view@den" in out
    assert "claude plugin marketplace remove den" in out


def test_interactive_offers_mods_opt_in(monkeypatch):
    from den import _install, _ui

    monkeypatch.setattr(_install, "_windows", lambda: False)
    # confirm: shell?N skills?N cheatsheets?N mods?Y
    answers = iter([False, False, False, True])
    asked = []

    def confirm(question, **kw):
        asked.append((question, kw.get("default")))
        return next(answers)

    monkeypatch.setattr(_ui, "confirm", confirm)
    calls = []
    monkeypatch.setattr(_install, "_install_mods", lambda argv: calls.append(argv) or 0)
    assert _install._interactive() == 0
    assert calls == [[]]
    assert "Claude Code mods" in asked[-1][0]
    assert asked[-1][1] is False  # opt-in


@pytest.mark.parametrize(
    ("path", "windows", "expected"),
    [
        ("/home/a/den", False, "/home/a/den"),
        ("/home/a b/den", False, "'/home/a b/den'"),
        ("/home/it's/den", False, "'/home/it'\"'\"'s/den'"),
        # Review A-den-install-mods-1: a backslash, braces and a glob stay literal.
        ("/data/a\\b/den", False, "'/data/a\\b/den'"),
        ("/data/{one,two}/den", False, "'/data/{one,two}/den'"),
        ("/data/x*/den", False, "'/data/x*/den'"),
        # Review A-den-install-mods-2: PowerShell's literal string for $, `, %, ^.
        ("C:\\Users\\a\\den", True, "C:\\Users\\a\\den"),
        ("C:\\Users\\a b\\den", True, "'C:\\Users\\a b\\den'"),
        ("C:\\Users\\$team\\den", True, "'C:\\Users\\$team\\den'"),
        ("C:\\d\\a`b\\den", True, "'C:\\d\\a`b\\den'"),
        ("C:\\d\\%USERNAME%^x\\den", True, "'C:\\d\\%USERNAME%^x\\den'"),
        ("C:\\d\\it's\\den", True, "'C:\\d\\it''s\\den'"),
    ],
)
def test_mods_commands_quote_a_path_the_shell_would_split(
    monkeypatch, path, windows, expected
):
    from den import _install

    monkeypatch.setattr(_install, "_windows", lambda: windows)
    # The text as given: a PurePosixPath would fold a Windows path's backslashes.
    monkeypatch.setattr(_install, "Path", str)
    cmds = _install._mods_commands(path, "den", ["den-view"])
    assert cmds[0] == f"claude plugin marketplace add {expected}"
    assert cmds[1:] == ["claude plugin install den-view@den"]


def test_mods_quoting_survives_a_posix_shell(tmp_path):
    """A quoted path reaches the program as the one directory den wrote."""
    import shutil
    import subprocess

    from den import _install

    sh = shutil.which("sh")
    if sh is None or os.name == "nt":
        pytest.skip("a POSIX shell's quoting (Windows prints PowerShell's)")
    for name in ["a b", "a\\b", "{one,two}", "x*", "it's", "$HOME"]:
        path = tmp_path / name / "den"
        out = subprocess.run(
            [sh, "-c", f"printf '%s\\n' {_install._quoted(path)}"],
            capture_output=True,
            text=True,
            check=True,
        ).stdout
        assert out == f"{path}\n"
