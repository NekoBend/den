"""Bundle deployable content into the wheel, excluding tests and caches.

pyproject `force-include` cannot filter nested paths, so the deployable content
(skills, shared, dist, cheatsheets, shell, Claude Code mods) is mapped into
den/_data/ here, with __pycache__ / .pytest_cache / tests and *.pyc skipped.
Keeps test fixtures and caches out of the distribution.
"""

from pathlib import Path

from hatchling.builders.hooks.plugin.interface import BuildHookInterface

_BUNDLE = {
    "agents/src": "den/_data/agents/src",
    "agents/dist": "den/_data/agents/dist",
    "cheatsheets": "den/_data/cheatsheets",
    "shell": "den/_data/shell",
    "claude-mods": "den/_data/claude-mods",
}
_SKIP_DIRS = {"__pycache__", ".pytest_cache", "tests", "node_modules"}


class CustomBuildHook(BuildHookInterface):
    def initialize(self, version: str, build_data: dict) -> None:
        root = Path(self.root)
        force = build_data.setdefault("force_include", {})
        for src, dest in _BUNDLE.items():
            base = root / src
            if not base.is_dir():
                continue
            for path in base.rglob("*"):
                if not path.is_file() or path.suffix == ".pyc":
                    continue
                rel = path.relative_to(base)
                if any(part in _SKIP_DIRS for part in rel.parts):
                    continue
                if src == "claude-mods" and rel.parts[1:3] == (
                    ".claude-plugin",
                    "types",
                ):
                    # the types the engine writes into a loaded mod's folder;
                    # den._content.is_mod_file skips the same
                    continue
                if src == "agents/dist" and rel.parts[:1] == ("skills",):
                    # den-free copies serve non-den users; den builds them
                    # from src, so the wheel does not carry them twice.
                    continue
                force[str(path)] = f"{dest}/{rel.as_posix()}"
