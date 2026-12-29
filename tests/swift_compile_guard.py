"""Own a bounded compiler and its descendants for as long as its caller lives."""

import json
import os
import signal
import subprocess
import sys
import threading


def stop_if_abandoned(owner: int) -> None:
    # The caller holds the only peer, so even SIGKILL closes the channel.
    try:
        os.read(owner, 1)
    finally:
        os.killpg(os.getpid(), signal.SIGKILL)


if __name__ == "__main__":
    if os.getsid(0) != os.getpid():
        raise SystemExit("Expected a private compiler session")
    owner = int(sys.argv[1])
    threading.Thread(target=stop_if_abandoned, args=(owner,), daemon=True).start()
    try:
        status = subprocess.call(sys.argv[2:])
    except OSError as error:
        result = None, error.errno
    else:
        result = status, None
    os.write(owner, json.dumps(result).encode())
