"""Shared durable write fault-injection helpers for Core and module persistence tests."""

from __future__ import annotations

from contextlib import ExitStack, contextmanager
import errno
import json
import os
from pathlib import Path
import stat
from unittest.mock import patch

from core import persistence


@contextmanager
def fail_write_stage(stage: str, error: BaseException):
    """Fail actual filesystem seams while retaining the real temporary stream."""
    real_fdopen = os.fdopen
    descriptors: list[int] = []

    class Stream:
        def __init__(self, stream):
            self.stream = stream

        def __enter__(self):
            return self

        def __exit__(self, *arguments):
            return self.stream.__exit__(*arguments)

        def write(self, text):
            if stage == "write":
                self.stream.write(text[:1])
                raise error
            return self.stream.write(text)

        def flush(self):
            if stage == "flush":
                raise error
            return self.stream.flush()

        def fileno(self):
            return self.stream.fileno()

    def fdopen(descriptor, *arguments, **keywords):
        descriptors.append(descriptor)
        if stage == "open":
            raise error
        return Stream(real_fdopen(descriptor, *arguments, **keywords))

    with ExitStack() as patches:
        patches.enter_context(patch.object(persistence.os, "fdopen", side_effect=fdopen))
        if stage == "sync":
            patches.enter_context(patch.object(persistence.os, "fsync", side_effect=error))
        if stage == "replace":
            patches.enter_context(patch.object(persistence.os, "replace", side_effect=error))
        yield descriptors


def assert_closed(descriptors: list[int]) -> None:
    assert descriptors, "failure did not reach the temporary file"
    for descriptor in descriptors:
        try:
            os.fstat(descriptor)
        except OSError as error:
            assert error.errno == errno.EBADF
        else:
            raise AssertionError("temporary descriptor leaked")


def assert_store_durability(cases) -> None:
    for path, save, load, initial_value, updated_value, error_type, error_code in cases:
        save(initial_value)
        assert load() == initial_value
        assert stat.S_IMODE(path.stat().st_mode) == 0o600
        baseline = path.read_bytes()
        for stage in ("write", "flush", "sync", "replace"):
            failure = OSError("injected " + stage)
            with fail_write_stage(stage, failure) as descriptors:
                try:
                    save(updated_value)
                except error_type as error:
                    assert error.code == error_code
                    assert error.__cause__ is failure
                else:
                    raise AssertionError((path, stage, "write failure was swallowed"))
            assert_closed(descriptors)
            assert path.read_bytes() == baseline, (path, stage)
            assert load() == initial_value
            assert list(path.parent.glob(".*.tmp")) == []
        save(updated_value)
        assert load() == updated_value


def assert_store_inspection_safety(inspection_cases) -> None:
    real_read_text = Path.read_text
    real_fsync, real_replace = os.fsync, os.replace
    for path, save, value, read_type, read_code, read_presentation, newer_type, extra_futures in inspection_cases:
        save(value)
        baseline = path.read_bytes()
        future_document = {**json.loads(baseline), "schemaVersion": 99999, "sentinel": "preserve me"}
        future = json.dumps(future_document).encode("utf-8")
        for failure in (PermissionError("read denied"), OSError(errno.EIO, "temporary read failure")):
            for failing_read in (1, 2):
                before = future if failing_read == 1 else baseline
                path.write_bytes(before)
                reads: list[bool] = []

                def unreadable(selected, *arguments, **keywords):
                    if selected == path:
                        reads.append(True)
                        if len(reads) == failing_read:
                            raise failure
                    return real_read_text(selected, *arguments, **keywords)

                with patch.object(Path, "read_text", unreadable):
                    try:
                        save(value)
                    except read_type as error:
                        if read_code is not None:
                            assert error.code == read_code
                            assert error.presentation == read_presentation
                            assert error.__cause__ is failure
                        else:
                            assert error is failure
                    else:
                        raise AssertionError((path, "unreadable existing data was replaced"))
                assert len(reads) == failing_read
                assert path.read_bytes() == before
                assert not list(path.parent.glob(path.name + ".corrupt-*"))
                assert not list(path.parent.glob(".*.tmp"))

        future_versions = [future, *[f(baseline) for f in extra_futures]]
        for replacement in future_versions:
            path.write_bytes(baseline)
            swapped: list[bool] = []

            def replace_during_sync(descriptor):
                real_fsync(descriptor)
                if not swapped and stat.S_ISREG(os.fstat(descriptor).st_mode):
                    other = path.with_suffix(".incoming")
                    other.write_bytes(replacement)
                    real_replace(other, path)
                    swapped.append(True)

            with patch.object(persistence.os, "fsync", side_effect=replace_during_sync):
                try:
                    save(value)
                except newer_type as error:
                    if error.__class__.__name__ == "AdapterError":
                        assert error.code.endswith("_unsupported_schema"), error
                    elif hasattr(error, "found"):
                        assert error.found == 99999
                else:
                    raise AssertionError((path, "concurrent newer data was replaced"))
            assert swapped
            assert path.read_bytes() == replacement
            assert not list(path.parent.glob(".*.tmp"))

        for malformed in (b"{broken", b"\xff"):
            path.write_bytes(malformed)
            save(value)
            assert isinstance(json.loads(path.read_text()), dict)
        path.write_bytes(baseline)
