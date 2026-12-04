"""Tests for den/_content.py (bundled-vs-checkout content resolution)."""

from den import _content


def test_content_root_prefers_bundled_data(monkeypatch, tmp_path):
    # A wheel install has den/_data/ next to _content.py -> that is the root.
    data = tmp_path / "_data"
    data.mkdir()
    monkeypatch.setattr(_content, "__file__", str(tmp_path / "_content.py"))
    assert _content.content_root() == data


def test_content_root_falls_back_to_repo_root(monkeypatch, tmp_path):
    # A source checkout has no den/_data/, so the repo root (the package's parent)
    # is used instead.
    pkg = tmp_path / "den"
    pkg.mkdir()
    monkeypatch.setattr(_content, "__file__", str(pkg / "_content.py"))
    assert _content.content_root() == tmp_path


def test_content_dirs_are_under_the_root(monkeypatch, tmp_path):
    monkeypatch.setattr(_content, "content_root", lambda: tmp_path)
    assert _content.cheatsheets_dir() == tmp_path / "cheatsheets"
    assert _content.skills_dir() == tmp_path / "agents" / "src" / "skills"
    assert _content.shared_dir() == tmp_path / "agents" / "src" / "shared"
    assert _content.dist_dir() == tmp_path / "agents" / "dist" / "parents"
    assert _content.shell_dir() == tmp_path / "shell"
    assert _content.mods_dir() == tmp_path / "claude-mods"


def test_mod_files_leave_tests_caches_and_engine_types_behind(monkeypatch, tmp_path):
    monkeypatch.setattr(_content, "content_root", lambda: tmp_path)
    root = tmp_path / "claude-mods"
    keep = [
        ".claude-plugin/marketplace.json",
        "m/.claude-plugin/plugin.json",
        "m/hooks/register.tsx",
        "m/types/index.d.ts",
    ]
    drop = [
        "m/tests/a.test.tsx",
        "m/.claude-plugin/types/claude-code/index.d.ts",
        "m/node_modules/x/index.js",
        "m/__pycache__/x.pyc",
    ]
    for rel in keep + drop:
        (root / rel).parent.mkdir(parents=True, exist_ok=True)
        (root / rel).write_text("x")
    got = sorted(p.relative_to(root).as_posix() for p in _content.mod_files())
    assert got == sorted(keep)


def test_mod_files_is_empty_without_the_folder(monkeypatch, tmp_path):
    monkeypatch.setattr(_content, "content_root", lambda: tmp_path)
    assert _content.mod_files() == []
