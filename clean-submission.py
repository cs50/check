import shutil
import sys
from pathlib import Path

GENERATED_NAMES = {"node_modules", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache"}
VENV_NAMES = {"venv", ".venv"}
LINK_NAMES = GENERATED_NAMES | VENV_NAMES
VENV_CONFIG = "pyvenv.cfg"
VENV_ACTIVATION = (("bin", "activate"), ("Scripts", "activate.bat"))


def has_activation_script(path):
    for scripts_dir, activation in VENV_ACTIVATION:
        scripts = path / scripts_dir
        if scripts.is_dir(follow_symlinks=False) and (scripts / activation).is_file(follow_symlinks=False):
            return True
    return False


def is_venv(path):
    if (path / VENV_CONFIG).is_file(follow_symlinks=False):
        return True
    return path.name in VENV_NAMES and has_activation_script(path)


def prune(submission):
    # Path.walk lists symlinks as files and does not descend into them.
    for parent, dirs, files in submission.walk():
        for name in dirs.copy():
            path = parent / name
            if name == ".git":
                dirs.remove(name)
            elif name in GENERATED_NAMES or is_venv(path):
                dirs.remove(name)
                shutil.rmtree(path)

        for name in LINK_NAMES.intersection(files):
            path = parent / name
            if path.is_symlink():
                path.unlink()


if __name__ == "__main__":
    prune(Path(sys.argv[1]))
