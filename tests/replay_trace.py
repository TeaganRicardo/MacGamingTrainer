"""Compare ordered observations at the boundary, not a recorded Host response."""

import json
import os
from pathlib import Path
import tempfile
import time


class Replay:
    def __init__(self, name, initial):
        self.name = name
        self.initial = initial
        self.steps = []
        self.elapsed = 0.0

    def check(self, request_id, tick, perform, expected):
        started = time.perf_counter()
        try:
            observed = perform()
        except Exception as error:
            raise AssertionError(f"{self.name} at {tick} ms, request {request_id}: {error}") from error
        self.elapsed += time.perf_counter() - started
        # Python treats False, 0 and 0.0 as equal. They are distinct on the wire.
        if json.dumps(observed, sort_keys=True) != json.dumps(expected, sort_keys=True):
            raise AssertionError(
                f"{self.name} at {tick} ms, request {request_id}: expected {expected!r}, got {observed!r}"
            )
        self.steps.append(dict(id=request_id, tickMs=tick, observed=observed))

    def report(self):
        return dict(ok=True, scenario=self.name, initial=self.initial, steps=self.steps, warmMs=self.elapsed * 1000)


def run_isolated(scenario):
    # Also safe when the fixture file is invoked directly instead of via the CLI.
    with tempfile.TemporaryDirectory(prefix="mgt-synthetic-") as directory:
        os.environ.update(HOME=directory, CFFIXED_USER_HOME=directory, TMPDIR=directory)
        try:
            report = scenario(Path(directory))
        except AssertionError as error:
            report = dict(ok=False, failure=str(error))
        print(json.dumps(report, sort_keys=True))
