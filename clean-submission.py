"""Prune generated directories from the disposable checkout before grading."""

import shutil
import sys
from pathlib import Path

GENERATED = {"node_modules", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache"}
VENV_NAMES = {"venv", ".venv"}


def is_venv(path):
    if (path / "pyvenv.cfg").is_file(follow_symlinks=False):
        return True

    # A partial upload may lack pyvenv.cfg. A directory name alone is not enough.
    return path.name in VENV_NAMES and any(
        scripts.is_dir(follow_symlinks=False) and (scripts / activation).is_file(follow_symlinks=False)
        for scripts, activation in ((path / "bin", "activate"), (path / "Scripts", "activate.bat"))
    )


def clean(submission):
    # Path.walk lists symlinks as files and does not descend into them.
    for parent, dirs, files in submission.walk():
        for name in dirs.copy():
            path = parent / name
            if name == ".git":
                dirs.remove(name)
            elif name in GENERATED or is_venv(path):
                dirs.remove(name)
                shutil.rmtree(path)

        # Don't let either grader follow a linked dependency tree.
        for name in (GENERATED | VENV_NAMES).intersection(files):
            path = parent / name
            if path.is_symlink():
                path.unlink()


if __name__ == "__main__":
    clean(Path(sys.argv[1]))
