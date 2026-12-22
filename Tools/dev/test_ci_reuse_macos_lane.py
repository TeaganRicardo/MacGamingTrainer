"""Local-only tests of admission and actual run/fallback selection."""
from __future__ import annotations

import contextlib
from copy import deepcopy
from dataclasses import replace
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_reuse_macos_lane as p

H, BASE, MAIN, TESTED, TREE = (x * 40 for x in "abcde")
REPO = 41
RUN, PR_RUN, JOB, PR_JOB, GATE, SCOPE, PR_SCOPE = range(50, 57)
LOCALE = 'Foundation locale: en_US; languages: ["en-US"]'


def green(**kwargs):
    return dict(status="completed", conclusion="success", **kwargs)


def job(id, name, run, steps, at="00:00:10"):
    return green(id=id, name=name, run_id=run, labels=[p.LABEL], runner_group_name="GitHub Actions",
                 runner_name="GitHub Actions 23", runner_id=8, started_at="2026-01-01T00:00:01Z",
                 completed_at=f"2026-01-01T{at}Z", html_url=f"https://github.com/{p.REPO}/actions/runs/{run}/job/{id}",
                 steps=[green(name=s) for s in steps])


class TestPilot(unittest.TestCase):
    def setUp(self):
        desired = dict(name=p.LANE, scopes=list(p.SCOPES), shard="1/1")
        matrix = [desired]
        tool = dict(developer_dir="/Applications/Xcode_27.2.app/Contents/Developer")
        runner = dict(platform="macos", environment="github-hosted", arch="ARM64", test_full=False,
                      image_version="20261216.0451.1", xcode="Xcode 27.2\nBuild version 27B52")
        entries = {s: [f"tests/test_{s}.py"] for s in p.SCOPES}
        self.lua = 'b' * 64
        self.late_lua = False
        self.outside_group = False
        self.witness_group = p.WITNESS_GROUP
        self.source_xcode = runner["xcode"]
        self.now = p.Lane(REPO, RUN, JOB, MAIN, BASE, TREE, matrix, entries, runner, tool, LOCALE, self.lua)
        self.source_job = job(PR_JOB, p.JOB, PR_RUN, [f"Run macOS tests ({p.LANE})",
            "Install Lua 5.2", p.WITNESS_STEP, "Assemble test evidence (report only)", "Upload test evidence (report only)"])
        next(s for s in self.source_job["steps"] if s["name"]==p.WITNESS_STEP).update(
            started_at="2026-01-01T00:00:07Z", completed_at="2026-01-01T00:00:09Z")
        self.gate = job(GATE,"build",PR_RUN,["Require every macOS job"],"00:00:12")
        def check(j):
            return green(id=j["id"], name=j["name"], check_suite={"id": 5}, head_sha=H,
                         app={"slug": "github-actions"}, details_url=j["html_url"], completed_at=j["completed_at"])
        def collection(key, rows):
            return {key: rows, "total_count": len(rows)}
        raw = dict(id=PR_RUN, event="pull_request", path=p.PATH, workflow_id=3, check_suite_id=5,
                   run_attempt=1, repository={"id":REPO},head_repository={"id":REPO}, head_sha=H,
                   pull_requests=[{"number":19}])
        target = job(JOB,p.JOB,RUN,[]); target["status"]="in_progress"
        art = dict(id=88, name=f"mgt-test-receipt-macos-{PR_RUN}-1-{PR_JOB}", digest="sha256:"+"a"*64,
                   created_at="2026-01-01T00:00:09Z",workflow_run=dict(id=PR_RUN,head_sha=H,
                   repository_id=REPO,head_repository_id=REPO))
        self.art = art
        self.pr = dict(number=19, merged=True, merge_commit_sha=MAIN, merged_at="2026-01-01T00:00:19Z",
                       base={"ref":"main","repo":{"id":REPO}}, head={"repo":{"id":REPO},"sha":H})
        self.main = dict(id=RUN, event="push", head_branch="main", path=p.PATH, workflow_id=3,
                         run_attempt=1,status="in_progress",repository={"id":REPO},
                         head_repository={"id":REPO},head_sha=MAIN,created_at="2026-01-01T00:00:20Z")
        self.pr_tree = dict(sha=TESTED,tree={"sha":TREE},parents=[{"sha":BASE},{"sha":H}])
        self.db = {
            f"actions/runs/{RUN}":self.main, "actions/workflows/build2-macos.yml":{"id":3,"path":p.PATH},
            f"actions/runs/{RUN}/attempts/1/jobs?per_page=100":collection("jobs",[job(SCOPE,"scope",RUN,[]),target]),
            f"git/commits/{MAIN}":dict(sha=MAIN,tree={"sha":TREE},parents=[{"sha":BASE}]),
            f"commits/{MAIN}/pulls?per_page=100":[{"number":19,"merge_commit_sha":MAIN}],
            "pulls/19":self.pr,
            f"actions/workflows/3/runs?head_sha={H}&event=pull_request&per_page=100":collection("workflow_runs",[green(**raw)]),
            f"actions/runs/{PR_RUN}/attempts/1/jobs?per_page=100":collection("jobs",[self.gate,
                 job(PR_SCOPE,"scope",PR_RUN,[]),self.source_job]),
            f"commits/{H}/check-runs?per_page=100":collection("check_runs",[check(self.gate),check(self.source_job)]),
            f"git/commits/{TESTED}":self.pr_tree,
            f"actions/runs/{PR_RUN}/artifacts?per_page=100":collection("artifacts",[art]),
        }
        self.proof = dict(plan={"full":False,"matrix":matrix,"selected":desired},runner=deepcopy(runner),
                          image=[p.IMAGE,runner["image_version"]],
                          scopes=[(s,[(entries[s][0],[])],{}) for s in entries],observed_test_count=3)
        self.tool = tool
        self.manifest = (f"- Image Version: {runner['image_version']}\n"
                         "| 27.2 | 27B52 | /Applications/Xcode_27.2.app | /Applications/Xcode_27.2.0.app |\n")
        def log(j):
            steps = []
            if j == PR_SCOPE:
                steps += ["[command]/usr/bin/git checkout --progress --force refs/remotes/pull/19/merge"]
            steps += ["[command]/usr/bin/git log -1 --format=%H", TESTED if j == PR_SCOPE else MAIN, LOCALE]
            markers = []
            if self.lua is not None and not self.late_lua:
                markers.append(p.LUA_MARKER + self.lua)
            if self.source_xcode is not None:
                markers.append(p.XCODE_MARKER + json.dumps(self.source_xcode))
            steps.append(self.witness_group)
            steps += (["##[group]Run result=0", *markers] if self.outside_group
                      else [*markers, "##[group]Run result=0"])
            steps.append("==> tests/test_probe.py")
            if self.lua is not None and self.late_lua:
                steps.append(p.LUA_MARKER + self.lua)
            return "".join(f"2026-01-01T00:00:08.0000000Z {line}\n" for line in steps)
        class Fake:
            def data(_,key): return self.db[key]
            def log(_,id): return log(id)
            def archive(_,id): return b"opaque bytes"
            def image_manifest(_,revision): return self.manifest
        self.gh = Fake()
        self.addCleanup(patch.stopall)
        patch.object(p.receipts,"artifact_envelope").start()
        self.unpack=patch.object(p.receipts,"unpack",return_value={"plan":{"base":BASE}}).start()
        patch.object(p.receipts,"normalize_receipt",side_effect=lambda *args: self.proof).start()
        patch.object(p.history,"parse_log",return_value={"toolchain":tool}).start()

    def declined(self, reason, now=None):
        with self.assertRaisesRegex(p.history.NotEquivalent, reason):
            p.admit(self.gh, now or self.now)

    def test_valid_admission_short_circuits_only_the_lane_command(self):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            self.assertEqual(p.run_lane(lambda:self.fail("fresh lane should not run"),
                                       lambda:p.admit(self.gh,self.now)),0)
        row=json.loads(buf.getvalue().split(" ",1)[1])
        self.assertEqual((row["execution"],row["source_job"],row["artifact"]),("reused",PR_JOB,88))
        self.assertNotIn("PASS:",buf.getvalue())

    def test_fork(self):
        self.pr["head"]["repo"]["id"]+=1
        self.declined("same-repository")

    def test_source_green_after_merge(self):
        self.pr["merged_at"]="2026-01-01T00:00:11Z"
        self.declined("not green before merge")

    def test_untrusted_check(self):
        self.db[f"commits/{H}/check-runs?per_page=100"]["check_runs"][0]["app"]["slug"]="other"
        self.declined("non-green GitHub")

    def test_missing_wrong_or_ambiguous_evidence(self):
        key=f"actions/runs/{PR_RUN}/artifacts?per_page=100"
        for arts in ([], [self.art,self.art], [{**self.art,"name":"foreign"}]):
            self.db[key]={"total_count":len(arts),"artifacts":arts}
            with self.subTest(arts=arts):
                self.declined("unique exact lane receipt")

    def test_archive_failure_runs_original_and_preserves_failure(self):
        self.unpack.side_effect=p.history.NotEquivalent("invalid digest")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(p.run_lane(lambda:73,lambda:p.admit(self.gh,self.now)),73)

    def test_different_candidate_tree(self):
        self.pr_tree["tree"]["sha"]="f"*40
        self.declined("different tree")

    def test_different_entries_or_scope_order(self):
        wrong=deepcopy(self.now.entries)
        wrong["core"].append("tests/test_missing.py")
        self.declined("discovered entry",replace(self.now,entries=wrong))
        self.declined("scope order",replace(self.now,entries=dict(reversed(list(wrong.items())))))

    def test_missing_image_source_or_build_mismatch(self):
        self.manifest=self.manifest.replace("27B52","27B99")
        self.declined("not independently corroborated")

    def test_toolchain_differs_even_with_same_release(self):
        self.proof["runner"]["swift"]="different swift"
        self.declined("toolchain or native locale")

    def test_non_push_or_retry(self):
        for event, attempt in (("workflow_dispatch",1),("pull_request",1),("push",2)):
            self.main.update(event=event,run_attempt=attempt)
            self.declined("first live main workflow")

    def test_completed_main_can_only_be_replayed(self):
        self.main["status"]="completed"
        self.declined("first live main workflow")
        self.assertEqual(p.admit(self.gh,self.now,replay=True)["execution"],"reused")

    def test_default_and_not_on_actions_run_the_real_fallback_command(self):
        env={**os.environ,"PYTHONDONTWRITEBYTECODE":"1"}
        env.pop(p.PILOT,None)
        env[p.READ_TOKEN] = "synthetic-pilot-secret"
        env["GH_TOKEN"] = "original-environment"
        script = (f"import os; assert {p.READ_TOKEN!r} not in os.environ; "
                  "assert os.environ['GH_TOKEN']=='original-environment'; raise SystemExit(23)")
        args=[sys.executable,str(Path(p.__file__)),"--",sys.executable,"-c",script]
        for mode in ("off","on"):
            if mode=="on":
                env[p.PILOT]="1"
            child=subprocess.run(args,env=env,capture_output=True,text=True)
            self.assertEqual(child.returncode,23)
            self.assertNotIn("MGT_MACOS_TEST_EXECUTION",child.stdout)


    def test_missing_or_different_lua_has_no_live_admission(self):
        self.declined("Lua identity", replace(self.now, lua="c"*64))
        self.late_lua = True
        self.declined("Lua identity")
        self.late_lua = False
        self.lua = None
        self.declined("Lua identity")
        decision = p.admit(self.gh, self.now, replay=True)
        self.assertEqual(decision["execution"],"fresh-required")
        self.assertEqual(p.run_lane(lambda:73, lambda:decision),73)

    def test_source_raw_xcode_and_own_step_must_both_agree(self):
        self.source_xcode = "Xcode 27.2\nBuild version wrong"
        self.declined("pre-test Xcode")
        self.source_xcode = self.now.runner["xcode"]
        step = next(s for s in self.source_job["steps"] if s["name"]==p.WITNESS_STEP)
        step["started_at"] = "2026-01-01T00:00:09Z"
        self.declined("came from a different step")

    def test_adjacent_step_same_timestamp_is_not_a_toolchain_witness(self):
        self.outside_group = True
        self.declined("pre-test Lua")

    def test_python_free_witness_group_accepts_only_its_own_records(self):
        self.witness_group = p.WITNESS_GROUPS[1]
        self.assertEqual(p.admit(self.gh, self.now)["execution"], "reused")
        self.outside_group = True
        self.declined("pre-test Lua")

    def test_older_runtime_does_not_spawn_a_verifier(self):
        with patch.dict(os.environ,{p.PILOT:"1"}), patch.object(p,"has_waitid",return_value=False):
            with patch.object(p.subprocess,"Popen") as launch, contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(p.run_lane(lambda:73),73)
                launch.assert_not_called()

    def test_toolchain_emitter_preserves_exact_wire_format_without_a_token(self):
        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout), patch.dict(os.environ,{"MGT_LUA52":"/synthetic/lua"}):
            with patch.object(p,"lua_fingerprint",return_value=self.lua):
                with patch.object(p,"command",return_value=self.source_xcode):
                    p.emit_toolchain()
        self.assertEqual(stdout.getvalue().splitlines(), [p.LUA_MARKER+self.lua,p.XCODE_MARKER+json.dumps(self.source_xcode)])

    def test_lua_fingerprint_binds_executable_library_and_headers(self):
        names=("lua","liblua.a","lua.h","lauxlib.h","lualib.h","luaconf.h")
        with tempfile.TemporaryDirectory() as temp, patch.object(p,"command",return_value="Lua 5.2.4"):
            root=Path(temp)
            for name in names:
                (root/name).write_text(name)
            expected=p.lua_fingerprint(root/"lua")
            for name in names:
                src=root/name
                src.write_text(name+" changed")
                self.assertNotEqual(p.lua_fingerprint(root/"lua"),expected)
                src.write_text(name)
            (root/"liblua.a").unlink()
            with self.assertRaises(FileNotFoundError):
                p.lua_fingerprint(root/"lua")

    @unittest.skipUnless(p.has_waitid(), "non-reaping waitid unavailable on this interpreter")
    def test_early_inner_read_failure_also_cancels_owned_descendant(self):
        real_popen = subprocess.Popen
        with tempfile.TemporaryDirectory() as folder:
            started = Path(folder)/"inner-started"
            left_alive = Path(folder)/"inner-late"
            worker = (f"from pathlib import Path; import time; Path({str(started)!r}).touch(); "
                      f"time.sleep(1.2); Path({str(left_alive)!r}).touch(); print('late')")
            launcher = f"import subprocess,sys; subprocess.Popen([sys.executable,'-c',{worker!r}])"
            wrapped = ("import ci_reuse_macos_lane as p, sys; from time import monotonic; "
                       f"p.bounded_read([sys.executable,'-c',{launcher!r}],1024,monotonic()+0.4)")
            def start_owned(_, **kw):
                return real_popen([sys.executable,"-c",wrapped],**kw)
            with patch.dict(os.environ,{p.PILOT:"1",p.READ_TOKEN:"pilot-read-only", "PYTHONPATH":str(Path(p.__file__).parent)}):
                with patch.object(p,"DEADLINE",2), patch.object(p.subprocess,"Popen",side_effect=start_owned):
                    out=io.StringIO()
                    with contextlib.redirect_stdout(out):
                        self.assertEqual(p.run_lane(lambda:73),73)
                    self.assertIn("did not produce accepted",out.getvalue())
            self.assertTrue(started.exists(),"download did not reach the negative control")
            time.sleep(1.25)
            self.assertFalse(left_alive.exists(),"owned download survived the early failure")

    @unittest.skipUnless(p.has_waitid(), "non-reaping waitid unavailable on this interpreter")
    def test_outer_timeout_kills_in_flight_owned_download(self):
        real_popen = subprocess.Popen
        with tempfile.TemporaryDirectory() as folder:
            started = Path(folder)/"started"
            left_alive = Path(folder)/"late"
            script = (f"from pathlib import Path; import time; Path({str(started)!r}).touch(); "
                      f"time.sleep(1.3); Path({str(left_alive)!r}).touch(); print('late')")
            wrapped = ("import ci_reuse_macos_lane as p, sys; from time import monotonic; "
                       f"p.bounded_read([sys.executable,'-c',{script!r}],1024,monotonic()+5)")
            def start_owned(_, **kw):
                self.assertEqual(kw["env"].get("GH_TOKEN"),"pilot-read-only")
                self.assertNotIn(p.READ_TOKEN,kw["env"])
                return real_popen([sys.executable,"-c",wrapped],**kw)
            with patch.dict(os.environ,{p.PILOT:"1",p.READ_TOKEN:"pilot-read-only", "PYTHONPATH":str(Path(p.__file__).parent)}):
                with patch.object(p,"DEADLINE",0.6), patch.object(p.subprocess,"Popen",side_effect=start_owned):
                    with contextlib.redirect_stdout(io.StringIO()):
                        self.assertEqual(p.run_lane(lambda:73),73)
            self.assertTrue(started.exists(),"download did not reach the negative control")
            time.sleep(1.35)
            self.assertFalse(left_alive.exists(),"owned download survived the outer deadline")


if __name__=="__main__":
    unittest.main()
