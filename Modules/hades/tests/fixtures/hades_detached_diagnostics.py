"""Fixed no-owner Hades Host replies from the historical read-only comparison."""

from copy import deepcopy
from datetime import datetime
from functools import cached_property
import gzip
import json
from pathlib import Path
import subprocess


class DetachedDiagnostics:
    def __init__(self, root, host, backend_version, supported_build):
        self.root = root
        self.host = host
        self.backend_version = backend_version
        self.supported_build = supported_build
        with gzip.open(Path(__file__).with_name("hades_detached_diagnostics_receipts.json.gz"),
                       "rt", encoding="utf-8") as fixture:
            self.batches = json.load(fixture)["batches"]

    @cached_property
    def uuid_mismatch(self):
        # The staged installation is an unlaunched copy of our fixture Host.
        # Its Intel slice is absent on arm64 and has a fresh UUID on Intel.
        slices = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", self.host], text=True)
        uuid = next((line.split()[1].upper() for line in slices.splitlines() if "(x86_64)" in line), "?")
        return f"uuid {uuid} != {self.supported_build['uuid'].upper()}"

    def expand(self, val):
        if isinstance(val, dict):
            return {key: self.expand(item) for key, item in val.items()}
        if isinstance(val, list):
            return [self.expand(item) for item in val]
        if val == "$BACKEND_VERSION":
            return self.backend_version
        if val == "$SUPPORTED_BUILD":
            return self.supported_build
        if val == "$UUID_MISMATCH":
            return self.uuid_mismatch
        return val.replace("$FIXTURE", str(self.root)) if isinstance(val, str) else val

    def check(self, index, observed):
        for (request, reply), row in zip(observed, self.batches[str(index)], strict=True):
            assert request == row["request"], (index, request, row["request"])
            expected = self.expand(row["reply"])
            actual = deepcopy(reply)
            if "diagnostics" in expected.get("result", {}):
                report = actual["result"]["diagnostics"]
                assert datetime.fromisoformat(report.pop("generatedAt").replace("Z", "+00:00")).tzinfo is not None
                backend = next(item for item in report["checks"] if item["id"] == "backend")
                assert backend["detail"].startswith("Swift · "), backend
                backend["detail"] = "$SWIFT_RUNTIME"
            assert actual == expected, (index, request, [key for key in sorted(actual.keys() | expected.keys())
                                                         if actual.get(key) != expected.get(key)])
