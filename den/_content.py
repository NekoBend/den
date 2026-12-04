"""Locate bundled content (skills, shared, dist, cheatsheets, Claude Code mods).

After a wheel install the content lives under den/_data/ (force-included at
build time). When running from a source checkout den/_data/ does not exist, so
fall back to the repo root, which has the same agents/ and cheatsheets/ layout.
"""

from __future__ import annotations

from pathlib import Path


def content_root() -> Path:
    bundled = Path(__file__).resolve().parent / "_data"
    if bundled.is_dir():
        return bundled
    return Path(__file__).resolve().parent.parent  # repo root (source checkout)


def cheatsheets_dir() -> Path:
    return content_root() / "cheatsheets"


def skills_dir() -> Path:
    return content_root() / "agents" / "src" / "skills"


def shared_dir() -> Path:
    return content_root() / "agents" / "src" / "shared"


def dist_dir() -> Path:
    return content_root() / "agents" / "dist" / "parents"


def shell_dir() -> Path:
    return content_root() / "shell"


def mods_dir() -> Path:
    """Return the folder of den's Claude Code mods: a folder marketplace."""
    return content_root() / "claude-mods"


# What a mod folder holds that is no mod: its tests, caches, and the types the
# engine writes into .claude-plugin/types/ once it has loaded the mod. The
# wheel skips the same (hatch_build.py), and a test holds the two together.
_MOD_SKIP_DIRS = frozenset({"__pycache__", ".pytest_cache", "tests", "node_modules"})


def is_mod_file(rel: Path) -> bool:
    """Return whether a path under mods_dir() belongs in a deployed mod.

    Args:
        rel: The path relative to mods_dir().
    """
    if rel.suffix == ".pyc" or any(part in _MOD_SKIP_DIRS for part in rel.parts):
        return False
    return rel.parts[1:3] != (".claude-plugin", "types")


def mod_files() -> list[Path]:
    """Return the deployable files under mods_dir(), sorted, as absolute paths."""
    root = mods_dir()
    if not root.is_dir():
        return []
    return [
        p
        for p in sorted(root.rglob("*"))
        if p.is_file() and is_mod_file(p.relative_to(root))
    ]
