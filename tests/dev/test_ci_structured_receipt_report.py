"""Manual synthetic controls for independent v1 receipt corroboration."""

from copy import deepcopy
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import sys
from time import monotonic
import unittest
from zipfile import ZIP_DEFLATED, ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools"))
from ci_structured_receipt_report import (
    LIMIT,
    PAYLOAD,
    REPO,
    matchup,
    normalize_receipt,
    normalize_watchdog_lines,
    read_download,
    unpack,
    watchdog,
)
from ci_test_reuse_report import NotEquivalent

CANDIDATE, TREE, BASE, HEAD = ("a" * 40, "b" * 40, "c" * 40, "d" * 40)
REF, PR, RUN, JOB = "refs/pull/7/merge", 7, 13, 17
MAIN, MAIN_RUN, MAIN_JOB = "e" * 40, 14, 27
WORKFLOW = ".github/workflows/build2-macos.yml"
STAMP = "2026-12-21T12:00:00Z"
PATH = "tests/test_sample.py"
MATRIX = [{"name": "core", "scopes": ["core"], "shard": "1/1"}]
RUN_DATA = {"id": RUN, "repository": {"id": 5}, "run_attempt": 1, "event": "pull_request"}
JOB_DATA = {"id": JOB, "name": "tests (core)"}
CHECKOUT = {"sha": CANDIDATE, "tree": {"sha": TREE}, "parents": [{"sha": BASE}, {"sha": HEAD}]}
IDENTITY = {
    "arch": "arm64",
    "sdk_version": "27.2",
    "developer_dir": "/Applications/Xcode_27.2.app/Contents/Developer",
    "swiftc_version": "Swift 6.4.2",
}
START = {"phase": "start", "journey": "native.sample", "profile": "xcode-27", "budget": "90s", "provisional": True}
DONE = dict(START, phase="done", elapsed="1.0s", returncode=0, native_completion="sample_ok")


def artifact(payload, member=PAYLOAD):
    buf = BytesIO()
    with ZipFile(buf, "w", compression=ZIP_DEFLATED) as z:
        z.writestr(member, payload)
    raw = buf.getvalue()
    return raw, {"size_in_bytes": len(raw), "expired": False, "digest": f"sha256:{sha256(raw).hexdigest()}"}


class Sources:
    def source(self, commit, path):
        assert commit in (CANDIDATE, MAIN) and path == PATH
        return 'MGT_NATIVE_NUMERIC_COVERAGE = ("native.sample", "sample_ok")\n'


def receipt():
    return {
        "schema": 1,
        "github": {
            "ref": REF,
            "repository": REPO,
            "repository_id": "5",
            "event": "pull_request",
            "workflow_path": WORKFLOW,
            "workflow_ref": f"{REPO}/{WORKFLOW}@{REF}",
            "workflow_sha": CANDIDATE,
            "job": "tests",
            "run_id": str(RUN),
            "run_attempt": "1",
            "check_run_id": str(JOB),
        },
        "runner": {
            "platform": "macos",
            "environment": "github-hosted",
            "arch": "ARM64",
            "image_os": "macos27",
            "image_version": "1",
            "lang": "en_US.UTF-8",
            "locale": "en_US.UTF-8",
            "language": "en",
            "python": "3.15.0",
            "swift": IDENTITY["swiftc_version"],
            "test_full": False,
            "sdk": "27.2",
            "sdk_build": "26B118",
            "xcode": "Xcode 27.2\nBuild version 27B52",
        },
        "plan": {"base": BASE, "full": False, "matrix": deepcopy(MATRIX), "selected": deepcopy(MATRIX[0])},
        "scopes": [
            {
                "platform": "macos",
                "scope": "core",
                "shard": "1/1",
                "plan": [PATH],
                "checkout": {
                    "commit": CANDIDATE,
                    "tree": TREE,
                    "tracked_clean_before": True,
                    "tracked_clean_after": True,
                },
                "native_requirements": {PATH: {"journey": "native.sample", "completion": "sample_ok"}},
                "observe": [
                    {"test": PATH, "started": True, "result": "pass", "watchdog": [deepcopy(START), deepcopy(DONE)]}
                ],
            }
        ],
    }


def log():
    lines = [
        "Image: xcode-27-arm64",
        "Version: 1",
        "  LANE_SCOPES: [\"core\"]",
        f"[command]/usr/bin/git checkout --progress --force refs/remotes/pull/{PR}/merge",
        "[command]/usr/bin/git log -1 --format=%H",
        CANDIDATE,
        "  MGT_CI_FULL: 0",
        "  LANG: en_US.UTF-8",
        "  LC_ALL: en_US.UTF-8",
        "  LANGUAGE: en",
        "  LANE_SHARD: 1/1",
        "  MGT_MACOS_RUNNER_LABEL: xcode-27",
        "Python 3.15.0: /tools/python3",
        f"  MGT_SWIFT_TEST_JOB_TOOLCHAIN: {json.dumps({'identity': IDENTITY})}",
        f"==> {PATH}",
        "macos_fixture_watchdog_start journey=native.sample profile=xcode-27 budget=90s provisional=true",
        "macos_fixture_watchdog_done journey=native.sample profile=xcode-27 budget=90s provisional=true elapsed=2.0s returncode=0 native_completion=sample_ok",
        f"PASS: {PATH} (2s)",
        "macOS checks (core, shard 1/1): executed 1 of 1 scheduled (1 passed, 0 failed; scope total 1).",
        "  MGT_RECEIPT_LANE_NAME: core",
        f"  MGT_RECEIPT_MATRIX: {json.dumps(MATRIX)}",
        f"  MGT_RECEIPT_PLAN_BASE: {BASE}",
        "  MGT_RECEIPT_PLAN_FULL: 0",
        f"  MGT_RECEIPT_CHECK_RUN_ID: {JOB}",
        "  MGT_RECEIPT_SDK_BUILD: 26B118",
    ]
    return "".join(f"{STAMP} {line}\n" for line in lines)


class APIs(Sources):
    """In-memory GitHub responses; only the two live audit examples use real artifacts."""

    def __init__(self, *, omit=False, extra=False, missing_lane=False):
        self.data_by_url, self.logs, self.archives = {}, {}, {}
        self.data_by_url[f"pulls/{PR}"] = {
            "number": PR,
            "merged": True,
            "merged_at": "2026-12-21T12:03:00Z",
            "head": {"sha": HEAD, "repo": {"id": 5}},
            "base": {"ref": "main", "repo": {"id": 5}},
            "merge_commit_sha": MAIN,
        }
        self.data_by_url[f"git/commits/{CANDIDATE}"] = CHECKOUT
        self.data_by_url[f"git/commits/{MAIN}"] = {"sha": MAIN, "tree": {"sha": TREE}, "parents": [{"sha": BASE}]}
        green = {"status": "completed", "conclusion": "success"}
        for live in (False, True):
            r, j = (MAIN_RUN, MAIN_JOB) if live else (RUN, JOB)
            begin = "2026-12-21T12:04:00Z" if live else STAMP
            end = "2026-12-21T12:07:00Z" if live else "2026-12-21T12:02:00Z"
            event, head = ("push", MAIN) if live else ("pull_request", HEAD)
            address = f"actions/runs/{r}"
            self.data_by_url[address] = dict(
                green,
                id=r,
                event=event,
                head_sha=head,
                head_branch="main" if live else "feature",
                repository={"id": 5, "full_name": REPO},
                head_repository={"id": 5},
                path=WORKFLOW,
                created_at=begin,
                run_attempt=1,
                workflow_id=31,
                pull_requests=[],
            )
            jobs = []
            for job_id, name, steps in (
                (j - 2, "scope", []),
                (j - 1, "build", ["Require every macOS job"]),
                (
                    j,
                    "tests (core)",
                    [
                        "Run macOS tests (core)",
                        "Assemble test evidence (report only)",
                        "Upload test evidence (report only)",
                    ],
                ),
            ):
                jobs.append(
                    dict(
                        green,
                        run_id=r,
                        id=job_id,
                        name=name,
                        started_at=begin,
                        completed_at=end,
                        runner_group_name="GitHub Actions",
                        runner_name="GitHub Actions 5",
                        runner_id=5,
                        labels=["xcode-27"],
                        steps=[dict(green, name=s) for s in steps],
                    )
                )
            self.data_by_url[address + "/attempts/1/jobs?per_page=100"] = {"total_count": len(jobs), "jobs": jobs}
            original = log()
            item = receipt()
            if live:
                original = original.replace(CANDIDATE, MAIN).replace(
                    f"MGT_RECEIPT_CHECK_RUN_ID: {JOB}", f"MGT_RECEIPT_CHECK_RUN_ID: {MAIN_JOB}"
                )
                item["github"].update(
                    event=event,
                    ref="refs/heads/main",
                    workflow_ref=f"{REPO}/{WORKFLOW}@refs/heads/main",
                    workflow_sha=MAIN,
                    run_id=str(r),
                    check_run_id=str(j),
                )
                item["scopes"][0]["checkout"]["commit"] = MAIN
                if extra:
                    item["scopes"][0]["observe"][0]["watchdog"].extend(
                        [dict(START, journey="native.other"), dict(DONE, journey="native.other")]
                    )
            if missing_lane:
                staged = item["plan"]["matrix"]
                staged.append({"name": "fixture_other_scope", "scopes": ["fixture_other_scope"], "shard": "1/1"})
                original = original.replace(
                    f"MGT_RECEIPT_MATRIX: {json.dumps(MATRIX)}", f"MGT_RECEIPT_MATRIX: {json.dumps(staged)}"
                )
            self.logs[j - 2] = self.logs[j] = original
            archive, metadata = artifact(json.dumps(item).encode())
            aid = 100 + j
            metadata.update(
                name=f"mgt-test-receipt-macos-{r}-1-{j}",
                id=aid,
                created_at=end,
                workflow_run={"id": r, "repository_id": 5, "head_repository_id": 5, "head_sha": head},
            )
            files = [] if live and omit else [metadata]
            self.data_by_url[address + "/artifacts?per_page=100"] = {"total_count": len(files), "artifacts": files}
            self.archives[aid] = archive

    def data(self, path):
        return deepcopy(self.data_by_url[path])

    def log(self, id):
        return self.logs[id]

    def archive(self, id):
        return self.archives[id]


class Checks(unittest.TestCase):
    def check(self, item):
        return normalize_receipt(item, RUN_DATA, JOB_DATA, "macos", REF, CHECKOUT, log(), Sources(), PR)

    def no(self, item, reason):
        with self.assertRaisesRegex(NotEquivalent, reason):
            self.check(item)

    def test_two_correlated_attempts_match_without_counting_archive_time(self):
        result = matchup("macos", PR, RUN, MAIN_RUN, APIs())
        self.assertTrue(result["matched"])
        self.assertEqual(result["main_test_runner_seconds"], 180)

    def test_missing_second_run_artifact_and_different_structured_results_are_rejected(self):
        with self.assertRaisesRegex(NotEquivalent, "missing or duplicate named artifact"):
            matchup("macos", PR, RUN, MAIN_RUN, APIs(omit=True))
        with self.assertRaisesRegex(NotEquivalent, "structured test plans, toolchain, or per-test outcomes differ"):
            matchup("macos", PR, RUN, MAIN_RUN, APIs(extra=True))

    def test_same_missing_matrix_job_on_both_sides_does_not_match(self):
        with self.assertRaisesRegex(NotEquivalent, "do not exhaust a common scheduled matrix"):
            matchup("macos", PR, RUN, MAIN_RUN, APIs(missing_lane=True))

    def test_live_transport_read_is_bounded_then_terminates(self):
        command = [sys.executable, "-c", "import sys; sys.stdout.buffer.write(b'x' * 1_000_000)"]
        with self.assertRaisesRegex(NotEquivalent, "download exceeds"):
            read_download(command, limit=64)
        self.assertEqual(read_download([sys.executable, "-c", "print('ok')"], limit=16), b"ok\n")

    def test_download_bound_survives_inherited_pipe_and_close_before_exit(self):
        held = (
            "import subprocess,sys; "
            "subprocess.Popen([sys.executable,'-c','import time; time.sleep(5)']); print('ok',flush=True)"
        )
        closed = "import os,time; os.close(1); time.sleep(5)"
        for command in (held, closed):
            with self.subTest(command=command):
                start = monotonic()
                with self.assertRaisesRegex(NotEquivalent, "download timed out"):
                    read_download([sys.executable, "-c", command], limit=16, timeout=0.20)
                self.assertLess(monotonic() - start, 2)

    def test_api_known_oversize_refused_before_fetch(self):
        api = APIs()
        route = f"actions/runs/{RUN}/artifacts?per_page=100"
        bad = api.data_by_url[route]["artifacts"][0]
        bad["size_in_bytes"] = LIMIT * 2
        api.archives.pop(bad["id"])
        with self.assertRaisesRegex(NotEquivalent, "archive size"):
            matchup("macos", PR, RUN, MAIN_RUN, api)

    def test_service_digest_and_bounded_member(self):
        raw, metadata = artifact(b'{"schema":1}')
        self.assertEqual(unpack(raw, metadata), {"schema": 1})
        with self.assertRaisesRegex(NotEquivalent, "service digest"):
            unpack(raw, dict(metadata, digest="sha256:" + "0" * 64))
        with self.assertRaisesRegex(NotEquivalent, "expiry"):
            unpack(raw, dict(metadata, expired=True))
        with self.assertRaisesRegex(NotEquivalent, "archive member"):
            unpack(*artifact(b'{"schema":1}', "../mgt-test-receipt.json"))
        with self.assertRaisesRegex(NotEquivalent, "archive member"):
            unpack(*artifact(b" " * (LIMIT + 1)))
        with self.assertRaisesRegex(NotEquivalent, "duplicate JSON"):
            unpack(*artifact(b'{"schema":1,"schema":2}'))

    def test_corrupt_deflate_is_a_rejection_even_with_matching_digest(self):
        valid, metadata = artifact(b'{"schema":1}')
        damaged = bytearray(valid)
        # Set the first DEFLATE block type to the reserved value. The zip file
        # and service metadata can still be syntactically valid.
        damaged[30 + len(PAYLOAD)] = 7
        metadata["digest"] = f"sha256:{sha256(damaged).hexdigest()}"
        with self.assertRaisesRegex(NotEquivalent, "malformed compressed receipt"):
            unpack(bytes(damaged), metadata)

    def test_missing_outcomes_are_not_normalized_as_success(self):
        good = receipt()
        self.assertEqual(self.check(good)["watchdog_done"], 1)
        for key, value in (("started", False), ("result", "failure"), ("watchdog", [deepcopy(START)])):
            with self.subTest(key=key):
                bad = receipt()
                bad["scopes"][0]["observe"][0][key] = value
                self.no(bad, "missing|successful execution")

    def test_verbose_unittest_banner_keeps_scope_and_actual_start(self):
        raw = f"{STAMP} [fixture] test_codec (__main__.Fixture.test_codec) ... macos_fixture_watchdog_start journey=example"
        self.assertEqual(
            normalize_watchdog_lines(raw), f"{STAMP} [fixture] macos_fixture_watchdog_start journey=example"
        )

    def test_nonzero_exit_is_an_explicit_result_not_silently_discarded(self):
        self.assertEqual(watchdog([START, dict(DONE, returncode=73)], "")[0][3], "73")

    def test_other_job_or_checkouts_are_rejected(self):
        bad = receipt()
        bad["github"]["check_run_id"] = "18"
        self.no(bad, "GitHub identity")
        bad = receipt()
        bad["scopes"][0]["checkout"]["tree"] = BASE
        self.no(bad, "tracked cleanliness")
        bad = receipt()
        bad["scopes"][0]["checkout"]["tracked_clean_before"] = 1
        self.no(bad, "tracked cleanliness")

    def test_actual_plan_and_full_mode_are_required(self):
        bad = receipt()
        bad["plan"]["full"] = True
        self.no(bad, "planner fields")
        bad = receipt()
        bad["runner"]["test_full"] = True
        self.no(bad, "toolchain or mode")
        bad = receipt()
        bad["scopes"].clear()
        self.no(bad, "scope absent")

    def test_receipt_cannot_drop_checked_source_native_requirements(self):
        bad = receipt()
        bad["scopes"][0]["native_requirements"] = {}
        self.no(bad, "requirements differ")
        bad = receipt()
        bad["scopes"][0]["observe"][0]["watchdog"][1]["native_completion"] = "some_other_marker"
        self.no(bad, "native completion")

    def test_receipt_cannot_hide_a_logged_terminal(self):
        bad = receipt()
        rows = bad["scopes"][0]["observe"][0]["watchdog"]
        rows[0]["profile"] = rows[1]["profile"] = "moved_profile"
        self.no(bad, "missing a logged result")


if __name__ == "__main__":
    unittest.main()
