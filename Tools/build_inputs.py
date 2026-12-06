"""Enumerate implicit build inputs from the index, or an explicit source export."""

from pathlib import Path
import subprocess


def source_tree_entries(root: Path, directory: Path) -> list[Path]:
    root = Path(root).resolve()
    directory = Path(directory).resolve()
    relative = directory.relative_to(root)
    if not (root / ".git").exists():
        return sorted(directory.rglob("*"))
    # Use the working-tree contents of indexed paths, not the contents of HEAD.
    # Untracked and ignored files are never implicitly included in a Git build.
    try:
        result = subprocess.check_output(
            ["git", "-C", str(root), "--literal-pathspecs", "ls-files", "-z", "--", relative.as_posix()]
        )
    except (OSError, subprocess.CalledProcessError) as error:
        raise ValueError(f"Cannot enumerate tracked build inputs under {directory}") from error
    return sorted({root / path.decode("utf-8") for path in result.split(b"\0") if path})


def runtime_source_files(root: Path, directory: Path) -> list[Path]:
    files = []
    for entry in source_tree_entries(root, directory):
        relative = entry.relative_to(directory.resolve())
        if "__pycache__" in relative.parts or entry.name == ".DS_Store" or entry.suffix in {".pyc", ".pyo"}:
            continue
        if entry.is_symlink() or entry.resolve() != entry:
            raise ValueError(f"Runtime path must not use a symlink: {relative}")
        if entry.is_dir():
            continue
        if not entry.is_file():
            raise ValueError(f"Missing runtime input: {entry}")
        files.append(entry)
    return files
