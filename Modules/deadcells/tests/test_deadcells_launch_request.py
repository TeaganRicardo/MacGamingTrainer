"""Exercise the Dead Cells launch button gate without an App or backend."""

from pathlib import Path
import subprocess
import tempfile

MGT_PLATFORM = "both"
MODULE = Path(__file__).resolve().parents[1]

HARNESS = """
var request = DeadCellsLaunchRequest.idle
var requests = 0

func click(gamePresent: Bool = false) {
    if !gamePresent && request.begin() { requests += 1 }
}

click()
click() // In-flight duplicate.
precondition(requests == 1 && request.isSending)
request.finish(success: true, applicationPresent: false)
click() // Steam acknowledged the open, but the game is not visible yet.
precondition(requests == 1 && request.isAwaitingApplication)
request.requestInterrupted() // Replacing the backend doesn't undo a successful open.
click()
precondition(requests == 1)

request.stopWaiting() // Deadline expired without a game.
click()
request.finish(success: false, applicationPresent: false)
click() // A refused open can be retried immediately.
precondition(requests == 3 && request.isSending)
request.finish(success: true, applicationPresent: false)
request.observeApplication() // macOS notified that the game appeared.
click(gamePresent: true)
precondition(requests == 3 && !request.isAwaitingApplication)
click() // App closes; this is a new launch.
precondition(requests == 4 && request.isSending)
request.finish(success: true, applicationPresent: true)
precondition(!request.isAwaitingApplication)

click()
request.observeApplication() // The game appeared before Steam's acknowledgement.
request.observeApplication() // Repeated presence doesn't retire the in-flight request.
click() // The game is no longer visible, but the original send is still in flight.
precondition(requests == 5 && request.isSending)
request.finish(success: true, applicationPresent: false)
precondition(!request.isSending && !request.isAwaitingApplication)
click() // Already observed: no added timer delay before a genuine retry.
precondition(requests == 6 && request.isSending)
request.observeApplication()
request.requestInterrupted()
precondition(!request.isSending && !request.isAwaitingApplication)
request.finish(success: true, applicationPresent: false) // Retired completion before a new request.
precondition(!request.isAwaitingApplication)
"""


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-launch-gate-") as temporary:
        folder = Path(temporary)
        main, probe = folder / "main.swift", folder / "launch-gate"
        main.write_text(HARNESS)
        subprocess.run(["swiftc", MODULE / "frontend/DeadCellsLaunchRequest.swift", main, "-o", probe], check=True)
        subprocess.run([probe], check=True)
    print("Dead Cells: one launch across the acknowledgement gap; retries remain available")
