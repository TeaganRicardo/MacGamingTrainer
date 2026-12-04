"""The reference module's command mailbox runs end to end in a stand-in target.

A test-only target process loads the reference consumer, verifies its own image
against a generated SupportedBuildIdentity.h, installs the Core mailbox on its
main thread and pumps it, while the reference Python client publishes requests.
No game is launched and no debugger attaches.
"""
from contextlib import ExitStack
from pathlib import Path
import platform
import select
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace

MGT_PLATFORM = "macos"

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "Tools"))

from build_module_native import build_libraries  # noqa: E402
from core.adapter import AdapterError  # noqa: E402
from core.command_mailbox import INSTALL_SUCCESS  # noqa: E402
from core.macho import macho_slice_uuid  # noqa: E402
from supported_build import native_header  # noqa: E402

FIXTURE = ROOT / "ContractFixtures/reference_module"
TARGET_SOURCE = ROOT / "tests/fixtures/reference_fixture/mailbox_target.c"
LIBRARY = "libMGTReferenceFixtureCommandMailbox.dylib"


def xcrun(*arguments):
    return subprocess.check_output(["/usr/bin/xcrun", *arguments], text=True).strip()


def build_library(module, staging, output, uuid, architecture):
    include = staging / f"include-{output.name}"
    include.mkdir()
    build = {"uuid": uuid, "architecture": architecture, "buildVersion": "fixture"}
    (include / "SupportedBuildIdentity.h").write_text(native_header(build, game_name="Reference Fixture Target"))
    manifest = {"nativeLibraries": [{
        "source": "native/CommandMailbox.c", "filename": LIBRARY, "includeDirectories": [str(include)],
    }]}
    build_libraries(manifest, module, staging, clang=xcrun("-f", "clang"), sdk=xcrun("--show-sdk-path"),
                    architectures=[architecture], minimum_macos="14.0", output_dir=output)
    return output / LIBRARY


class Target:
    def __init__(self, executable, library):
        self.process = subprocess.Popen([str(executable), str(library)], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, text=True, bufsize=1)
        try:
            assert self.line() == "ready"
        except BaseException:
            self.stop()
            raise

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.stop()

    def alive(self):
        return self.process.poll() is None

    def line(self, timeout=10.0):
        ready, _, _ = select.select([self.process.stdout], [], [], timeout)
        assert ready, "target did not answer"
        return self.process.stdout.readline().rstrip("\n")

    def send(self, command):
        self.write_line(command)
        return self.line()

    def write_line(self, command):
        self.process.stdin.write(command + "\n")
        self.process.stdin.flush()

    def install(self, mailbox):
        reply = self.send(f"install {mailbox.generation_hi} {mailbox.generation_lo} {mailbox.path}")
        _, status, *diagnostic = reply.split(" ", 2) + [""]
        return int(status), diagnostic[0]

    def stop(self):
        try:
            if not self.process.stdin.closed:
                try:
                    self.process.stdin.close()
                except BrokenPipeError:
                    pass
            try:
                self.process.wait(2)
            except subprocess.TimeoutExpired:
                self.process.terminate()
                try:
                    self.process.wait(2)
                except subprocess.TimeoutExpired:
                    self.process.kill()
                    self.process.wait(2)
        finally:
            self.process.stdout.close()


def expect_error(code, call):
    try:
        call()
    except AdapterError as error:
        assert error.code == code, (code, error.code, error.diagnostic)
        return error
    raise AssertionError(f"expected {code}")


def main():
    architecture = platform.machine()
    with ExitStack() as cleanup:
        base = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="mgt-reference-mailbox-")))
        module = base / "reference_fixture"
        shutil.copytree(FIXTURE / "backend", module)
        sys.path.insert(0, str(base))
        from reference_fixture.mailbox import ReferenceFixtureCommandMailbox, check_install

        executable = base / "target"
        subprocess.run([xcrun("-f", "clang"), "-isysroot", xcrun("--show-sdk-path"), "-arch", architecture,
                        "-std=c11", "-Wall", "-Wextra", "-Werror", "-o", str(executable), str(TARGET_SOURCE)],
                       check=True)
        target_uuid = macho_slice_uuid(executable, architecture=architecture)
        staging = base / "staging"
        staging.mkdir()
        library = build_library(module, staging, base / "supported", target_uuid, architecture)
        other = build_library(module, staging, base / "other", "00000000-0000-0000-0000-000000000001", architecture)

        # Hard rule 4: the consumer installs only into the exact image its identity names.
        wrong = cleanup.enter_context(Target(executable, other))
        mailbox = ReferenceFixtureCommandMailbox(other, wrong.process.pid, alive=wrong.alive)
        attachment = SimpleNamespace(tainted=False)
        error = expect_error("incompatible", lambda: check_install(*wrong.install(mailbox), mailbox, attachment))
        assert "Mailbox requires Reference Fixture Target" in error.diagnostic, error.diagnostic
        assert not attachment.tainted
        mailbox.close()
        wrong.stop()

        target = cleanup.enter_context(Target(executable, library))
        mailbox = ReferenceFixtureCommandMailbox(library, target.process.pid, alive=target.alive)
        assert target.install(mailbox) == (INSTALL_SUCCESS, "")
        mailbox.installed_in_target()
        assert mailbox.execute("hello") == "hello"
        mailbox.acknowledge()

        # A refusal proves the request never ran: the lease stays usable.
        expect_error("refused", lambda: mailbox.execute("refuse"))
        assert not mailbox.tainted
        assert mailbox.execute("again") == "again"
        mailbox.acknowledge()

        # A request the main thread never claimed is cancelled, not unknown.
        assert target.send("pause") == "paused"
        expect_error("waiting", lambda: mailbox.execute("late", timeout_seconds=0.3))
        assert not mailbox.tainted
        assert target.send("resume") == "resumed"
        assert mailbox.execute("resumed") == "resumed"
        mailbox.acknowledge()

        # A clean close lets a new producer take over the same target.
        mailbox.close()
        mailbox = ReferenceFixtureCommandMailbox(library, target.process.pid, alive=target.alive)
        assert target.install(mailbox) == (INSTALL_SUCCESS, "")
        mailbox.installed_in_target()
        assert mailbox.execute("reconnected") == "reconnected"
        mailbox.acknowledge()

        # Hard rule 2: a claimed request that outlives its deadline is unknown,
        # never retried, and blocks this target until it restarts.
        elapsed = 0.0
        claimed = False

        def wait_for_claim(_seconds):
            nonlocal elapsed, claimed
            assert target.line() == "claimed"
            claimed = True
            # Advance the producer's deadline only after the consumer has claimed
            # and parked the request. Slow scheduling cannot turn this into a cancel.
            elapsed = 1.0

        mailbox._clock = lambda: elapsed
        mailbox._wait = wait_for_claim
        try:
            expect_error("outcome_unknown", lambda: mailbox.execute("hold", timeout_seconds=0.3))
            assert claimed
        finally:
            if claimed:
                target.write_line("")
        assert mailbox.tainted
        expect_error("restart_required", lambda: mailbox.execute("hello"))
        replacement = ReferenceFixtureCommandMailbox(library, target.process.pid, alive=target.alive)
        expect_error("restart_required", lambda: check_install(*target.install(replacement), replacement, attachment))
        assert attachment.tainted and replacement.tainted
        replacement.close()
        target.stop()
        assert target.process.returncode == 0

        restarted = cleanup.enter_context(Target(executable, library))
        mailbox = ReferenceFixtureCommandMailbox(library, restarted.process.pid, alive=restarted.alive)
        assert restarted.install(mailbox) == (INSTALL_SUCCESS, "")
        mailbox.installed_in_target()
        assert mailbox.execute("restarted") == "restarted"
        mailbox.acknowledge()
        mailbox.close()
        restarted.stop()
    print("reference_module_mailbox_ok")


if __name__ == "__main__":
    main()
