"""Enter one fixture's retained worker group before executing its worker."""
import os
import sys
import time
from pathlib import Path


def main():
    owner_path, executable, *arguments = sys.argv[1:]
    directory = Path(owner_path)
    group_file = directory / "group"
    try:
        group = int(group_file.read_text(encoding="ascii"))
        os.setpgid(0, group)
        request = directory / (os.urandom(16).hex() + ".joined")
        request.touch(exist_ok=False)
        acknowledgement = request.with_suffix(".run")
        deadline = time.monotonic() + 2.0
        while not acknowledgement.exists():
            if not group_file.exists() or time.monotonic() >= deadline:
                raise RuntimeError("fixture owner closed before worker launch")
            time.sleep(0.01)
        acknowledgement.unlink()
    except (OSError, ValueError, RuntimeError) as error:
        raise SystemExit(f"fixture worker ownership unavailable: {error}") from None
    os.execv(executable, [executable, *arguments])


if __name__ == "__main__":
    main()
