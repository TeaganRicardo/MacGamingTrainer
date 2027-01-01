# mgt-test: macos
"""Generic Save Editor refusal, recovery and stale replies without a legacy worker.

These are Host/UI checks, not a replacement for the codec and on-disk round trips
in the real declared-pack lifecycle and portable Save Worker tests. The scripted
peer never writes a save.
"""

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

from macos_fixture_policy import FixtureWorker, launch_fixture
from mounted_core_save_build import build_mounted_core_save_fixture

ROOT = Path(__file__).resolve().parents[1]

PEER = r'''
import json
from pathlib import Path
import sys
import time

slots = [{"rootId": "main", "relativePath": f"Slot{n}.json"} for n in (1, 2)]
target = slots[0]
workspace, baseline = "editor", "original"
original, draft = 12, None
attempts = 0
translated_reviews = 0
recovery_attempts = 0
recovery_previews = 0
backups = ["auto-old", "manual"]
recovery_reads = 0
damaged = {"rootId": "main", "relativePath": "Damaged.json"}
browsing = Path(__file__).stem == "browse"
browse_attempts = {}
if browsing:
    workspace, baseline = "éditeur", "révision"


def review():
    actions = [] if draft is None else [
        {"id": "amount", "name": "Amount", "before": str(original), "after": str(draft),
         "operation": "set", "valueType": "integer", "value": draft, "effects": []},
    ]
    effect_spelling = Path(__file__).with_name("effect-spelling")
    if actions and effect_spelling.exists():
        identity = "caf\u00e9" if effect_spelling.read_text() == "original" else "cafe\u0301"
        actions[0]["effects"] = [{"id": identity, "name": "Effect", "before": "1", "after": "2"}]
    return {"baselineGeneration": baseline, "actions": actions,
            "count": len(actions), "effectCount": sum(len(action["effects"]) for action in actions)}


def browse_page(params):
    domain, offset, limit = params["domain"], params["offset"], params["limit"]
    folder = params.get("navigation", "root")
    wrong = Path(__file__).with_name("wrong-query")
    field = wrong.read_text() if wrong.exists() else ""
    if field in ("group", "repeat"):
        assert offset == 12
        if field == "group":
            offset, limit = 11, limit + 1
        else:
            offset = 0
    total = 0 if params["query"] == "empty" else 30
    rows = []
    for index in range(offset, min(offset + limit, total)):
        name = f"{domain}.{folder}.{params['query']}.{index}"
        row = {"id": name, "name": name, "englishName": name, "baselineGeneration": baseline,
               "domain": domain, "owner": "", "ownerId": "entry:" + name, "group": "", "groupId": "",
               "editable": False, "valueType": "string", "displayValue": "Sample", "operations": [], "choices": []}
        if params["query"] == "scalar" and index < 3:
            # Interleave two owners. Their identifiers (and the two entries
            # from the first owner) compare equal as Swift Strings only.
            owner = "cafe\u0301" if index == 1 else "café"
            entry = ["résumé", "middle", "re\u0301sume\u0301"][index]
            labels = ["数量", "余量", "总计"] if params["language"] == "zh-CN" else ["Amount", "Remaining", "Total"]
            row.update(id=entry, name=labels[index], ownerId=owner, editable=True, valueType="integer",
                       value=42 + index, displayValue=str(42 + index), operations=["set"])
        if params["query"] == "choice" and index == 0:
            choices = [{"value": name.lower(), "name": name, "descriptions": {"en": f"About {name}", "zh-CN": name}}
                       for name in ("Alpha", "Beta")]
            owner = "cafe\u0301" if Path(__file__).with_name("choice-owner").exists() else "caf\u00e9"
            row.update(id="rarity", name="Rarity", ownerId=owner, editable=True, value="beta", displayValue="Beta", operations=["set"],
                       choices=choices[::-1] if Path(__file__).with_name("reordered").exists() else choices)
        if params["query"] == "choice" and index == 1:
            # The same length, and equal as Swift Strings.
            first, second = "a\u0323\u0302", "a\u0302\u0323"
            row.update(id="accent", name="Accent", editable=True, value=second, displayValue=second, operations=["set"],
                       choices=[{"value": first, "name": "Dot first"}, {"value": second, "name": "Dot second"}])
        if domain == "advanced":
            row["navigation"] = f"folder-{index}"
            if index == 0 and not params["query"]:
                row.update(editable=True, valueType="integer", value=42, displayValue="42", operations=["set"],
                           rowAction={"title": "Sample row action", "operation": "set", "value": 43})
            if index == 1:
                row["hasDetail"] = True
        rows.append(row)
    page = {"domain": domain if total else None, "workspaceId": workspace, "baselineGeneration": baseline,
            "rows": rows, "offset": offset, "limit": limit, "total": total}
    if domain == "advanced":
        page["breadcrumbs"] = [{"title": "Root", "navigation": "root"}]
        if folder != "root":
            page["breadcrumbs"].append({"title": folder, "navigation": folder})
    if field in ("shrink", "gap"):
        page.update(total=3 if field == "shrink" else total, limit=0, rows=[], nextOffset=offset)
    elif field and field not in ("group", "repeat"):
        import unicodedata
        if field == "nextOffset":
            page["nextOffset"] = offset  # Next would open this same page forever.
        elif field == "offset":
            page["offset"] = offset + 1  # Skips the requested row.
        elif field == "total":
            page["total"] = len(rows) - 1
        elif field == "domains":
            page["domains"] = [{"id": "another", "title": "Other"}]
        else:
            target = rows[0] if field.startswith("row.") else page
            key = field.removeprefix("row.")
            replacement = unicodedata.normalize("NFD", target[key])
            assert replacement != target[key]
            target[key] = replacement
        rows[0]["name"] = "Unverified"
    return page


for line in sys.stdin:
    request = json.loads(line)
    if request["command"] == "hello":
        print(json.dumps({"type": "result", "id": request["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": 1, "gameID": "offline", "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": "offline"}}}), flush=True)
        continue
    command = request["command"]
    params = request.get("params", {})
    if browsing and command not in {"save_editor_inventory", "save_editor_open", "save_editor_query",
                                    "save_editor_review", "save_editor_target", "save_editor_stage", "save_editor_close"}:
        raise ValueError(command)
    with Path(__file__).with_name("commands.jsonl").open("a") as log:
        log.write(line)
    reply = {"type": "result", "id": request["id"], "gameID": "offline",
             "protocolVersion": 6, "moduleProtocolVersion": 1, "ok": True}
    if command == "core.save.list":
        result = {"snapshots": [{"id": key, "name": key, "valid": True} for key in backups],
                  "pendingRestore": None, "pendingRestoreSnapshotIds": []}
        if recovery_attempts == 1:
            gate = Path(__file__).with_name("hold-manager-read")
            recovery_reads += 1
            if recovery_reads == 2:
                result["snapshots"] = "incomplete"
            elif recovery_reads == 1:
                until = time.monotonic() + 6
                while gate.exists() and time.monotonic() < until:
                    time.sleep(0.005)
                assert not gate.exists()
    elif command == "save_editor_inventory":
        result = {"sources": slots, "targets": slots, "defaultSource": slots[0],
                  "recoveryTargets": [damaged], "sourceIssues": [dict(damaged, presentation="host.saveEditor.invalidResponse")]}
        if Path(__file__).with_name("unicode-inventory").exists():
            result["sources"] = slots + [{"rootId": "main", "relativePath": "café.json"}]
            result["recoveryTargets"].append({"rootId": "main", "relativePath": "cassé.json"})
        spelling = Path(__file__).with_name("file-spelling")
        if spelling.exists():
            label = spelling.read_text()
            filename = "caf\u00e9.json" if label == "Original" else "cafe\u0301.json"
            files = slots + [{"rootId": "main", "relativePath": filename, "label": label}]
            result.update(sources=files, targets=files)
        if Path(__file__).with_name("omit-default").exists():
            del result["defaultSource"]
        if params.get("snapshotId") == "source-backup":
            result["defaultSource"] = None
        if Path(__file__).with_name("repaired").exists():
            result.update(recoveryTargets=[], sourceIssues=[])
        fault = Path(__file__).with_name("bad-inventory")
        if fault.exists():
            if fault.read_text() == "malformed":
                result["recoveryTargets"] = "unavailable"
            else:
                reply.update(ok=False, error={"code": "save_busy", "presentation": "host.save.error.busy"})
    elif command in ("save_editor_open", "save_editor_target"):
        gate = Path(__file__).with_name("hold-target")
        if command == "save_editor_target":
            until = time.monotonic() + 6
            while gate.exists() and time.monotonic() < until:
                time.sleep(0.005)
            assert not gate.exists()
        previous_target = target
        target = params["target"]
        source = params.get("source", slots[0])
        if command == "save_editor_open" and Path(__file__).with_name("wrong-open").exists():
            source = slots[0]  # the Host actually asked for Slot2
        result = {"workspaceId": workspace, "baselineGeneration": baseline,
                  "source": dict(source, kind="currentFile"), "sourceSHA256": "a" * 64, "target": target,
                  "domains": [{"id": "general", "title": "General"}], "review": review()}
        if browsing:
            result["domains"] = [{"id": "advanced", "title": "Advanced"}, {"id": "discovery", "title": "Discovery"},
                                 {"id": "café", "title": "Café"}]
        forged = Path(__file__).with_name("wrong-retarget")
        if command == "save_editor_target" and forged.exists():
            which = forged.read_text()
            if which == "workspace": result["workspaceId"] = "another-editor"
            elif which == "target": result["target"] = slots[0]
            elif which == "source": result["source"] = dict(slots[1], kind="currentFile")
            elif which == "review": result["review"]["baselineGeneration"] = "another-baseline"
            elif which == "unknown":
                reply.update(ok=False, error={"code": "outcome_unknown", "outcomeUnknown": True,
                                              "presentation": "host.save.error.incomplete"})
            elif which == "definite":
                target = previous_target
                reply.update(ok=False, error={"code": "save_target_changed",
                                              "presentation": "host.saveEditor.targetChanged"})
    elif command == "save_editor_query" and browsing:
        result = browse_page(params)
        key = params["domain"], params["query"]
        attempt = browse_attempts[key] = browse_attempts.get(key, 0) + 1
        if key == ("advanced", "") and attempt == 1:
            del result["baselineGeneration"]  # Initial load returned an unusable page.
        if (key == ("advanced", "trial") and attempt == 1 or
                key == ("discovery", "sample") and attempt in (1, 3)):  # Search, domain switch and refresh.
            reply.update(ok=False, error={"code": "save_query_failed", "presentation": "host.saveEditor.invalidResponse"})
    elif command == "save_editor_query":
        # The pre-Apply refresh must not replace the current page after Apply invalidates it.
        name = "Obsolete" if params["query"] == "old" else "Amount"
        row = {"id": "amount", "baselineGeneration": baseline, "domain": "general",
               "name": name, "englishName": name, "group": "Group", "groupId": "group",
               "owner": "Owner", "ownerId": "owner", "valueType": "integer", "value": original,
               "displayValue": str(original), "editable": True, "operations": ["set"], "choices": []}
        note = dict(row, id="evidence", name="Evidence", englishName="Evidence", valueType="string",
                    value="Read-only", displayValue="Read-only", editable=False, operations=[], hasDetail=True)
        payload = dict(row, id="payload", name="Payload", englishName="Payload", valueType="json",
                       value={"level": 3}, displayValue='{"level":3}')
        spelling = Path(__file__).with_name("row-spelling")
        if spelling.exists():
            for item in (row, note, payload):
                item.update(ownerId="caf\u00e9", groupId="caf\u00e9")
            if spelling.read_text() == "owner":
                payload["ownerId"] = "cafe\u0301"
            elif spelling.read_text() == "group":
                payload["groupId"] = "cafe\u0301"
        if Path(__file__).with_name("unicode-inventory").exists():
            row["rowAction"] = {"title": "Set amount", "operation": "set", "value": 46 if params["query"] else 45}
        result = {"baselineGeneration": baseline, "rows": [row, note, payload], "total": 3,
                  "offset": 0, "limit": params["limit"]}
    elif command == "save_editor_detail":
        result = {"row": {"evidence": note, "payload": payload}[params["entryId"]]}
    elif command == "save_editor_stage" and browsing:
        result = review()
    elif command == "save_editor_stage":
        assert params["entryId"] == "amount" and params["operation"] == "set"
        draft = params["value"]
        result = review()
    elif command in ("save_editor_unstage", "save_editor_cancel"):
        assert draft is not None and params["workspaceId"] == workspace and params["baselineGeneration"] == baseline
        if command == "save_editor_unstage":
            assert params["entryId"] == "amount"
        draft = None
        result = review()
    elif command == "save_editor_review":
        result = review()
        if not browsing and params["language"] == "zh-CN":
            translated_reviews += 1
            if translated_reviews == 1:
                gate = Path(__file__).with_name("hold-review")
                until = time.monotonic() + 6
                while gate.exists() and time.monotonic() < until:
                    time.sleep(0.01)
                assert not gate.exists()
                result["baselineGeneration"] = "wrong"
            elif translated_reviews == 2:
                result["actions"] = []  # Count still promises one reviewed edit.
            elif translated_reviews == 3:
                result["actions"] *= 2
                result["count"] = 2  # Duplicated entry identity.
            elif translated_reviews == 4:
                result["effectCount"] = 1  # No corresponding effect.
            else:
                result["actions"][0]["name"] = "数量"
    elif command == "save_editor_apply":
        assert params["expectedTarget"] == target, params
        attempts += 1
        if attempts == 1:
            reply.update(ok=False, error={"code": "save_target_changed",
                                          "presentation": "host.saveEditor.targetChanged"})
        elif attempts == 2:
            path = "/fixture/recovery/Slot2"
            reply.update(ok=False, error={"code": "rollback_failed", "recoveryPath": path,
                                          "presentation": "host.save.error.rollbackFailed", "arguments": [path]})
        else:
            # Successful editing creates a checkpoint and can retire an older automatic backup.
            backups = ["auto-edit", "manual"]
            original, draft, baseline = draft, None, "verified"
            result = {"workspaceId": params["workspaceId"], "baselineGeneration": baseline, "applied": True, "verified": True,
                      "installedSHA256": "b" * 64, "target": target, "previousSnapshotId": "auto-edit"}
    elif command == "save_editor_preview_recovery":
        selection = dict(slots[0], kind="currentFile")
        if "snapshotId" in params:
            assert params["snapshotId"] == "source-backup"
            selection.update(kind="managedBackup", snapshotId=params["snapshotId"])
        assert set(params) - {"snapshotId"} == {"source", "target", "language"}
        assert params["source"] == slots[0] and params["target"] == damaged
        recovery_previews += 1
        # Reuse an opaque value across two previews of the same files.
        result = {"confirmationId": f"recovery-{max(2, recovery_previews)}",
                  "source": selection, "target": damaged,
                  "sourceSHA256": "a" * 64, "targetSHA256": "b" * 64}
    elif command == "save_editor_confirm_recovery":
        assert set(params) == {"confirmationId", "language"}
        assert params["confirmationId"] == f"recovery-{recovery_previews}"
        recovery_attempts += 1
        if recovery_attempts == 1:
            backups.insert(0, "pre-recovery")
            Path(__file__).with_name("repaired").touch()
        result = {"recovered": True, "verified": 1 if recovery_attempts == 3 else True,
                  "source": dict(slots[0], kind="currentFile"),
                  "target": damaged, "sourceSHA256": "a" * 64, "targetSHA256": "b" * 64,
                  "installedSHA256": "a" * 64 if recovery_attempts != 2 else "c" * 64,
                  "previousSnapshotId": "pre-recovery"}
    elif command in ("hello", "save_editor_close"):
        result = {}
    else:
        raise ValueError(command)
    if reply["ok"]:
        reply["result"] = result
    print(json.dumps(reply), flush=True)
'''

with tempfile.TemporaryDirectory(prefix="mgt-save-editor-offline-") as directory:
    base = Path(directory).resolve()
    home = base / "home"
    home.mkdir()
    peer = base / "peer.py"
    peer.write_text(PEER)
    binary = build_mounted_core_save_fixture("MountedOfflineSaveEditor", base / "editor")
    owner = base / "ownership"
    owner.mkdir()
    owner_peer = owner / "peer.py"
    owner_peer.write_text(PEER)
    (owner / "unicode-inventory").touch()
    launch_fixture(
        [str(binary), FixtureWorker(sys.executable), str(owner_peer), "--ownership"],
        journey="native.core_save_editor_ownership", provisional=True, check=True, cwd=owner,
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(base)),
    )
    commands = [json.loads(line) for line in (owner / "commands.jsonl").read_text().splitlines()]
    assert [r["params"]["query"] for r in commands if r["command"] == "save_editor_query"] == ["", "old", "old", "old"]
    assert [r["command"] for r in commands if r["command"] in {
        "save_editor_target", "save_editor_stage", "save_editor_apply", "save_editor_close",
    }] == ["save_editor_target", "save_editor_target", "save_editor_stage"] + ["save_editor_target"] * 8 + ["save_editor_close"]
    previews = [r for r in commands if r["command"] == "save_editor_preview_recovery"]
    assert [r["params"].get("snapshotId") for r in previews] == [None, "source-backup", "source-backup"]
    assert not any(r["command"] == "save_editor_confirm_recovery" for r in commands)
    print("core_save_editor_ownership_macos_ok", flush=True)
    for locale in ("en", "zh-CN"):
        shutil.copytree(ROOT / f"Resources/Localization/{locale}.lproj", base / f"{locale}.lproj")
    browse = base / "browse"
    browse.mkdir()
    browse_peer = browse / "browse.py"
    browse_peer.write_text(PEER)
    launch_fixture(
        [str(binary), FixtureWorker(sys.executable), str(browse_peer), "--browse"],
        journey="native.core_save_editor_browsing", provisional=True, check=True, cwd=browse,
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(base)),
    )
    browsed = [json.loads(line) for line in (browse / "commands.jsonl").read_text().splitlines()]
    assert not {"save_editor_unstage", "save_editor_apply"}.intersection(r["command"] for r in browsed), browsed
    # The item that was picked, not what stands in its place after the choices were reordered.
    staged = [(r["params"]["entryId"], r["params"]["value"]) for r in browsed if r["command"] == "save_editor_stage"]
    assert staged == [("rarity", "alpha")], staged
    phase = base / "offline-phase.txt"
    launch_fixture(
        [str(binary), FixtureWorker(sys.executable), str(peer)],
        journey="native.core_save_editor_offline", provisional=True, check=True, cwd=base,
        phase_file=phase, diagnostics=(base / "commands.jsonl",),
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(base),
                 MGT_FIXTURE_PHASE_FILE=str(phase)),
    )
    commands = [json.loads(line) for line in (base / "commands.jsonl").read_text().splitlines()]
    # Only explicit choices and the unresolved-recovery reopen may load another file.
    reads = [r["params"]["source"]["relativePath"] for r in commands if r["command"] == "save_editor_open"]
    assert reads == ["Slot1.json", "Slot2.json", "Slot1.json", "Slot1.json", "caf\u00e9.json", "cafe\u0301.json",
                     "Slot1.json", "Slot1.json"], reads
    details = [r["params"]["entryId"] for r in commands if r["command"] == "save_editor_detail"]
    assert details == ["evidence", "payload", "payload", "payload", "payload"], details
    mutations = [(r["command"], r["params"]) for r in commands
                 if r["command"] in ("save_editor_stage", "save_editor_target", "save_editor_apply")]
    assert all(p["workspaceId"] == "editor" and p["baselineGeneration"] == "original" for _, p in mutations)
    # Two failed attempts and one explicit success, never a second write to the blocked target.
    assert [(name, p.get("value", p.get("target", {}).get("relativePath"))) for name, p in mutations] == [
        ("save_editor_stage", 41), ("save_editor_stage", 41), ("save_editor_stage", 41),
        ("save_editor_target", "cafe\u0301.json"), ("save_editor_target", "Slot1.json"),
        ("save_editor_stage", 46), ("save_editor_apply", None), ("save_editor_target", "Slot2.json"),
        ("save_editor_apply", None), ("save_editor_stage", 58), ("save_editor_target", "Slot1.json"),
        ("save_editor_apply", None),
    ]
    reviews = [r["params"]["language"] for r in commands if r["command"] == "save_editor_review"]
    assert reviews == ["en", "en"] + ["zh-CN"] * 5 + ["en"], reviews
    assert [p["language"] for name, p in mutations if name == "save_editor_apply"] == ["zh-CN", "en", "en"]
    disposals = [r for r in commands if r["command"] in {"save_editor_cancel", "save_editor_unstage"}]
    assert [(r["command"], r["params"]) for r in disposals] == [
        ("save_editor_cancel", {"workspaceId": "editor", "baselineGeneration": "original", "language": "en"}),
        ("save_editor_unstage", {"workspaceId": "editor", "baselineGeneration": "original", "language": "en", "entryId": "amount"}),
    ], disposals
    first_apply = next(i for i, r in enumerate(commands) if r["command"] == "save_editor_apply")
    pending = commands[first_apply - 1]
    assert pending["command"] == "save_editor_query" and pending["params"]["query"] == "old"
    assert [r["params"]["workspaceId"] for r in commands if r["command"] == "save_editor_close"] == ["editor", "editor"]
    recovery = [r for r in commands if r["command"].startswith("save_editor_") and r["command"].endswith("_recovery")]
    preview, confirm = "save_editor_preview_recovery", "save_editor_confirm_recovery"
    assert [r["command"] for r in recovery] == [preview, preview, preview, confirm, preview, confirm, preview, confirm]
    # Neither Change Selection nor Cancel can leave an actionable approval behind.
    assert [r["params"]["confirmationId"] for r in recovery if r["command"] == confirm] == [
        "recovery-3", "recovery-4", "recovery-5",
    ]
    # One sibling refresh on verification, then one writer refresh on Done.
    verified = next(i for i, r in enumerate(commands) if r["command"] == confirm)
    following = next(i for i, r in enumerate(commands) if i > verified and r["command"] == preview)
    assert [r["params"].get("snapshotId", "live") for r in commands[verified:following]
            if r["command"] == "save_editor_inventory"] == ["source-backup", "live"]
    # A visible Manager observes a successful edit and a recovery. Negative
    # replies and writes after closing it must not schedule extra listings.
    apply, listing = "save_editor_apply", "core.save.list"
    assert [r["command"] for r in commands if r["command"] in (apply, listing, confirm)] == [
        listing, apply, apply, apply, listing, listing, confirm, listing, listing, listing, confirm, confirm, listing,
    ]
    # Only the open Editors re-read on Manager acknowledgment, once each.
    manager = max(i for i, r in enumerate(commands) if r["command"] == listing)
    closed = max(i for i, r in enumerate(commands) if r["command"] == "save_editor_close")
    refreshes = [r["params"].get("snapshotId", "live") for r in commands[manager:closed]
                 if r["command"] == "save_editor_inventory"]
    assert sorted(refreshes) == ["live", "source-backup"], refreshes
    assert [(r["command"], r["params"].get("snapshotId")) for r in commands[closed + 1:]] == [
        ("save_editor_inventory", "source-backup"),
    ]
    assert not any(r["command"] == "core.save.restore" for r in commands)
    print("core_save_editor_offline_macos_ok")
