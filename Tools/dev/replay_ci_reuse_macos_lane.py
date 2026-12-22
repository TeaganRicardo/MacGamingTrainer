"""Rehearse admission against an existing run, without running or suppressing tests."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_reuse_macos_lane as pilot


def replay(gh, rid):
    h = pilot.history
    run = gh.data(f"actions/runs/{rid}")
    jobs = pilot.listing(gh, f"actions/runs/{rid}/attempts/1/jobs?per_page=100", "jobs")
    j = pilot.select([j for j in jobs if j["name"] == pilot.JOB], "no unique target")
    raw = gh.log(j["id"])
    lines = h.body(raw)
    first = next(i for i, line in enumerate(lines) if line.startswith("==> "))
    lines = lines[:first]  # No main test result or current-job receipt is used.
    _, commit = h.checkout_receipt(lines)
    tree, actual, parent = pilot.command(["git", "rev-parse", "HEAD^{tree}", "HEAD", "HEAD^"]).splitlines()
    pilot.require(commit == actual, "replay requires the checked-out main commit")
    pos = pilot.select([i for i, s in enumerate(lines) if s == f"Image: {pilot.IMAGE}"], "no unique hosted image")
    image = lines[pos+1].removeprefix("Version: ")
    toolchain = json.loads(pilot.receipts.one_env(lines, "MGT_SWIFT_TEST_JOB_TOOLCHAIN"))["identity"]
    mode = pilot.receipts.one_env(lines, "MGT_CI_FULL")
    pilot.require(mode == "0", "main was not a scoped run")
    os.environ["MGT_CI_FULL"] = mode
    matrix = json.loads(pilot.command([sys.executable, "Tools/ci_scope.py", "--base", parent, "--macos-plan"]))["macos_jobs"]
    scopes = h.declared_lane_scopes(raw)
    pilot.require(scopes == list(pilot.SCOPES) and pilot.receipts.one_env(lines, "LANE_SHARD") == "1/1",
                  "different main scope or shard")
    python = pilot.select([m[1] for s in lines if (m := re.fullmatch(r"Python ([0-9.]+): /.+", s))],
                          "no unique Python version")
    runner = {"platform":"macos", "environment":"github-hosted", "arch":"ARM64",
              "image_os":f"macos{pilot.LABEL.rsplit('-', 1)[1]}", "image_version":image,
              "lang":pilot.receipts.one_env(lines, "LANG"), "locale":pilot.receipts.one_env(lines, "LC_ALL"),
              "language":pilot.receipts.one_env(lines, "LANGUAGE"), "python":python,
              "sdk":toolchain["sdk_version"], "sdk_build":pilot.receipts.one_env(lines, "MGT_RECEIPT_SDK_BUILD"),
              "swift":toolchain["swiftc_version"], "xcode":pilot.image_xcode(gh, image, toolchain), "test_full":False}
    lua = [line.removeprefix(pilot.LUA_MARKER) for line in lines if line.startswith(pilot.LUA_MARKER)]
    now = pilot.Lane(run["repository"]["id"],rid,j["id"],commit,parent,tree,matrix,pilot.discover(),
                     runner,toolchain,pilot.foundation_witness(lines),lua[0] if len(lua)==1 else None)
    return pilot.admit(gh, now, replay=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("main_run",type=int)
    p.add_argument("--cache",type=Path,required=True)
    p.add_argument("--offline",action="store_true")
    opt = p.parse_args()
    print(json.dumps({"mode":"replay only; no tests skipped",
                      "candidate":replay(pilot.GitHub(opt.cache,opt.offline),opt.main_run)},indent=2))
