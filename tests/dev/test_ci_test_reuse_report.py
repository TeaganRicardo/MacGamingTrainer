"""Manual controls for the historical test receipt report; no Actions requests."""

from copy import deepcopy
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools"))
from ci_test_reuse_report import Pair, evaluate, ledger

BASE, HEAD, MERGE, MAIN, TREE = (c * 40 for c in "abcde")
EARLY, LATE, END = ("2026-12-21T05:00:00Z", "2026-12-21T06:00:00Z", "2026-12-21T06:03:00Z")
MERGED = "2026-12-21T05:55:00Z"
PR, PR_RUN, MAIN_RUN = 5, 10, 11
PRODUCER, CONSUMER = 102, 112
PAIR = Pair("mac", PR, PR_RUN, MAIN_RUN)
PR_RUN_PATH = f"actions/runs/{PR_RUN}"
MAIN_RUN_PATH = f"actions/runs/{MAIN_RUN}"
PR_JOBS = PR_RUN_PATH + "/attempts/1/jobs?per_page=100"
MAIN_JOBS = MAIN_RUN_PATH + "/attempts/1/jobs?per_page=100"
GREEN = {"status": "completed", "conclusion": "success"}


def run(run_id, event, head, started):
    return dict(
        GREEN,
        id=run_id,
        event=event,
        head_sha=head,
        head_branch="main" if event == "push" else "feature",
        repository={"id": 7},
        head_repository={"id": 7},
        pull_requests=[],
        created_at=started,
        run_attempt=1,
        workflow_id=31,
        path=".github/workflows/build2-macos.yml",
    )


def job(job_id, run_id, name, steps, end):
    return dict(
        GREEN,
        id=job_id,
        run_id=run_id,
        name=name,
        runner_group_name="GitHub Actions",
        runner_id=900 + job_id,
        runner_name=f"GitHub Actions {900 + job_id}",
        labels=["xcode-27"],
        started_at=LATE if run_id == MAIN_RUN else "2026-12-21T04:57:00Z",
        completed_at=end,
        steps=[dict(GREEN, name=step) for step in steps],
    )


def job_response(id, base_job, end):
    jobs = [
        job(base_job, id, "scope", [], end),
        job(base_job + 1, id, "build", ["Require every macOS job"], end),
        job(base_job + 2, id, "tests (core)", ["Run macOS tests (core)"], end),
        job(base_job + 3, id, "app", ["Build signed App"], end),
    ]
    return {"total_count": len(jobs), "jobs": jobs}


def logs(checkout, elapsed):
    rows = [
        "Image: xcode-27-arm64",
        "Version: 1",
        '  LANE_SCOPES: ["core"]',
        *(
            [f"[command]/usr/bin/git checkout --progress --force refs/remotes/pull/{PR}/merge"]
            if checkout == MERGE
            else []
        ),
        "[command]/usr/bin/git log -1 --format=%H",
        checkout,
        "  MGT_CI_FULL: 0",
        "  LANG: en_US.UTF-8",
        "  LC_ALL: en_US.UTF-8",
        "  LANGUAGE: en",
        "  LANE_SHARD: 1/1",
        "  MGT_MACOS_RUNNER_LABEL: xcode-27",
        "  MGT_SWIFT_TEST_JOB_TOOLCHAIN: " + json.dumps({"identity": {"sdk_version": "27.2", "arch": "arm64"}}),
        "==> tests/test_first.py",
        "PASS: tests/test_first.py (2s)",
        "==> tests/test_second.py",
        "macos_fixture_watchdog_start journey=core.example profile=xcode-27 budget=20s",
        f"macos_fixture_watchdog_done journey=core.example profile=xcode-27 budget=20s elapsed={elapsed}s returncode=0",
        "PASS: tests/test_second.py (3s)",
        "macOS checks (core, shard 1/1): executed 2 of 2 scheduled (2 passed, 0 failed; scope total 2).",
    ]
    return "".join(f"{LATE} {line}\n" for line in rows)


class Evidence:
    def __init__(self):
        self.metadata = {
            f"pulls/{PR}": {
                "number": PR,
                "merged": True,
                "merged_at": MERGED,
                "head": {"sha": HEAD, "repo": {"id": 7}},
                "base": {"ref": "main", "repo": {"id": 7}},
                "merge_commit_sha": MAIN,
            },
            PR_RUN_PATH: run(PR_RUN, "pull_request", HEAD, EARLY),
            MAIN_RUN_PATH: run(MAIN_RUN, "push", MAIN, LATE),
            PR_JOBS: job_response(PR_RUN, 100, EARLY),
            MAIN_JOBS: job_response(MAIN_RUN, 110, END),
            f"git/commits/{MERGE}": {"sha": MERGE, "tree": {"sha": TREE}, "parents": [{"sha": BASE}, {"sha": HEAD}]},
            f"git/commits/{MAIN}": {"sha": MAIN, "tree": {"sha": TREE}, "parents": [{"sha": BASE}]},
        }
        self.logs = {
            100: logs(MERGE, "1.0"),
            110: logs(MAIN, "2.0"),
            PRODUCER: logs(MERGE, "1.0"),
            CONSUMER: logs(MAIN, "2.0"),
        }

    def data(self, path):
        return deepcopy(self.metadata[path])

    def log(self, id):
        return self.logs[id]


class ReportTests(unittest.TestCase):
    def setUp(self):
        self.evidence = Evidence()

    def reject(self, reason):
        result = evaluate(PAIR, self.evidence)
        self.assertIs(result["equivalent_test_receipts"], False, result)
        self.assertIn(reason, result["reason"])

    def test_positive_unchanged_watchdog_semantics_and_no_app_credit(self):
        result = evaluate(PAIR, self.evidence)
        self.assertIs(result["equivalent_test_receipts"], True, result)
        self.assertEqual(result["main_test_runner_seconds"], 180)
        self.assertEqual(
            result["test_lanes"],
            [
                {
                    "name": "tests (core)",
                    "entries": 2,
                    "prior_job": PRODUCER,
                    "main_job": CONSUMER,
                    "main_runner_seconds": 180,
                    "watchdog_receipts": 1,
                }
            ],
        )
        accounting = ledger([result, result])
        self.assertEqual(accounting["potential_duplicated_main_test_runner_seconds"], {"mac": 180, "linux": 0})

    def test_different_candidate_tree(self):
        self.evidence.metadata[f"git/commits/{MAIN}"]["tree"]["sha"] = "f" * 40
        self.reject("trees differ")

    def test_different_base_with_same_tree(self):
        self.evidence.metadata[f"git/commits/{MAIN}"]["parents"][0]["sha"] = "f" * 40
        self.reject("different main base")

    def test_other_repository(self):
        self.evidence.metadata[PR_RUN_PATH]["head_repository"]["id"] = 8
        self.reject("untrusted repository")

    def test_changed_workflow_identity(self):
        self.evidence.metadata[PR_RUN_PATH]["workflow_id"] = 32
        self.reject("different workflow identity")

    def test_cancelled_or_pending_run(self):
        for status, conclusion in (("completed", "cancelled"), ("in_progress", None)):
            with self.subTest(status=status):
                self.evidence.metadata[PR_RUN_PATH].update(status=status, conclusion=conclusion)
                self.reject("non-green")

    def test_rerun(self):
        self.evidence.metadata[PR_RUN_PATH]["run_attempt"] = 2
        self.reject("retried workflow")

    def test_missing_required_check(self):
        self.evidence.metadata[PR_JOBS]["jobs"].pop(1)
        self.evidence.metadata[PR_JOBS]["total_count"] -= 1
        self.reject("missing or unsuccessful scope/gate")

    def test_skipped_lane(self):
        self.evidence.metadata[PR_JOBS]["jobs"][2]["conclusion"] = "skipped"
        self.reject("non-green test lane")

    def test_late_required_result(self):
        self.evidence.metadata[PR_JOBS]["jobs"][1]["completed_at"] = END
        self.reject("before the recorded PR merge")

    def test_open_pr_without_merge_time_is_rejected(self):
        self.evidence.metadata[f"pulls/{PR}"].update(merged=False, merged_at=None)
        self.reject("not a merged main PR")

    def test_null_gate_timestamp_is_rejected(self):
        self.evidence.metadata[PR_JOBS]["jobs"][1]["completed_at"] = None
        self.reject("missing prior gate completion timestamp")

    def test_pass_between_merge_and_main_workflow_does_not_count(self):
        after_merge = "2026-12-21T05:57:00Z"
        self.assertLess(MERGED, after_merge)
        self.assertLess(after_merge, LATE)
        self.evidence.metadata[PR_JOBS]["jobs"][1]["completed_at"] = after_merge
        self.reject("before the recorded PR merge")

    def test_equal_second_cannot_prove_pre_merge_completion(self):
        self.evidence.metadata[PR_JOBS]["jobs"][1]["completed_at"] = MERGED
        self.reject("before the recorded PR merge")

    def test_correct_api_pr_association_is_accepted(self):
        self.evidence.metadata[PR_RUN_PATH]["pull_requests"] = [{"number": PR}]
        self.assertIs(evaluate(PAIR, self.evidence)["equivalent_test_receipts"], True)

    def test_wrong_api_pr_association_with_same_head(self):
        self.evidence.metadata[PR_RUN_PATH]["pull_requests"] = [{"number": PR + 1}]
        self.reject("API associates the producer with a different PR")

    def test_mixed_api_pr_associations_are_ambiguous(self):
        self.evidence.metadata[PR_RUN_PATH]["pull_requests"] = [{"number": PR}, {"number": PR + 1}]
        self.reject("API associates the producer with a different PR")

    def test_wrong_scope_or_lane_pr_checkout_ref_with_empty_association(self):
        for job_id in (100, PRODUCER):
            with self.subTest(job_id=job_id):
                self.evidence.logs[job_id] = logs(MERGE, "2.0").replace(f"/pull/{PR}/", f"/pull/{PR + 1}/")
                self.reject("checkout merge ref does not identify the requested PR")
                self.evidence.logs[job_id] = logs(MERGE, "2.0")

    def test_null_runner_rejected_without_breaking_the_batch(self):
        success = evaluate(PAIR, self.evidence)
        self.evidence.metadata[PR_JOBS]["jobs"][2]["runner_name"] = None
        rejected = evaluate(PAIR, self.evidence)
        self.assertIs(rejected["equivalent_test_receipts"], False, rejected)
        self.assertIn("not a GitHub-hosted test lane", rejected["reason"])
        self.assertEqual(ledger([success, rejected])["rejected_pairs"], 1)

    def test_different_checkout_in_test_lane(self):
        self.evidence.logs[CONSUMER] = logs(HEAD, "2.0")
        self.reject("job checkout differs")

    def test_different_image(self):
        self.evidence.logs[CONSUMER] = logs(MAIN, "2.0").replace("Version: 1", "Version: 2")
        self.reject("actual image differs")

    def test_different_sdk(self):
        self.evidence.logs[CONSUMER] = logs(MAIN, "2.0").replace('"sdk_version": "27.2"', '"sdk_version": "27.3"')
        self.reject("actual toolchain differs")

    def test_different_full_suite_mode(self):
        self.evidence.logs[CONSUMER] = logs(MAIN, "2.0").replace("MGT_CI_FULL: 0", "MGT_CI_FULL: 1")
        self.reject("MGT_CI_FULL: 0 → 1")

    def test_entire_scope_missing_from_both_runs_is_rejected(self):
        for job_id in (PRODUCER, CONSUMER):
            self.evidence.logs[job_id] = self.evidence.logs[job_id].replace(
                'LANE_SCOPES: ["core"]', 'LANE_SCOPES: [\n  "core",\n  "fixture_other_scope"\n]'
            )
        self.reject("executed scopes differ from scheduled lane")

    def test_erased_scheduled_scope_declaration_is_rejected(self):
        self.evidence.logs[CONSUMER] = self.evidence.logs[CONSUMER].replace(
            'LANE_SCOPES: ["core"]', 'SOME_OTHER_SCOPE_FIELD: ["core"]'
        )
        self.reject("missing or conflicting scheduled lane scopes")

    def test_missing_pass_or_changed_plan(self):
        self.evidence.logs[CONSUMER] = logs(MAIN, "2.0").replace(f"{LATE} PASS: tests/test_second.py (3s)\n", "")
        self.reject("unmatched test execution")
        self.evidence.logs[CONSUMER] = logs(MAIN, "2.0").replace("tests/test_second.py", "tests/test_third.py")
        self.reject("actual plan differs")

    def test_different_watchdog_outcome(self):
        self.evidence.logs[CONSUMER] = logs(MAIN, "2.0").replace("returncode=0", "returncode=2")
        self.reject("actual watchdogs differs")

    def test_both_runs_missing_a_done_are_rejected(self):
        for job_id in (PRODUCER, CONSUMER):
            self.evidence.logs[job_id] = "".join(
                line
                for line in self.evidence.logs[job_id].splitlines(keepends=True)
                if "macos_fixture_watchdog_done" not in line
            )
        self.reject("watchdog start is missing a matching done")

    def test_both_runs_missing_all_mac_watchdog_evidence_are_rejected(self):
        for job_id in (PRODUCER, CONSUMER):
            self.evidence.logs[job_id] = "".join(
                line
                for line in self.evidence.logs[job_id].splitlines(keepends=True)
                if "macos_fixture_watchdog_" not in line
            )
        self.reject("no macOS native watchdog receipts")

    def test_done_only_for_another_wrapper_is_not_a_pair(self):
        self.evidence.logs[CONSUMER] = logs(MAIN, "2.0").replace("returncode=0", "returncode=0 wrapper_step=unmatched")
        self.reject("watchdog done has no matching prior start")

    def test_legitimate_matching_nonzero_exits_are_preserved(self):
        for job_id in (PRODUCER, CONSUMER):
            self.evidence.logs[job_id] = self.evidence.logs[job_id].replace("returncode=0", "returncode=73")
        result = evaluate(PAIR, self.evidence)
        self.assertIs(result["equivalent_test_receipts"], True, result)

    def test_incomplete_source_is_not_equivalent(self):
        self.evidence.logs.pop(CONSUMER)
        result = evaluate(PAIR, self.evidence)
        self.assertIsNone(result["equivalent_test_receipts"])
        self.assertEqual(ledger([result])["incomplete_pairs"], 1)


if __name__ == "__main__":
    unittest.main()
