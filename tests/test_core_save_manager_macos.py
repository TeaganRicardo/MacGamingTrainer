# mgt-test: macos
"""Consolidated macOS behavior suites for Core Save Manager lifecycle, path validation, batch delete, rename completion, and retention controls."""


from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from reference_retention_worker import prepare_retention_worker
import os
from pathlib import Path
import shutil
import subprocess
import sys
from mounted_core_save_build import build_mounted_core_save_fixture
import tempfile
import textwrap

ROOT = Path(__file__).resolve().parents[1]
PYTHON = shutil.which("python3")
CLANG = shutil.which("clang")
if not PYTHON or not CLANG:
    raise SystemExit("python3/clang required for Save Manager behavior tests")

LIFECYCLE_WORKER = r'''
import argparse, json, pathlib, sys, time
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
policy={'maxCount':20,'maxBytes':268435456,'policyValid':True,'overBudget':False,'warning':''}
protected=False
apply_staged_calls=0
failed_replacement=False
interruption_cleared=False
rollback_claim=False
backups=['a','b','restore-source','queued-restore','failed-replacement','rollback-retry',
         'rollback-with-path','rollback-blank-path']
for raw in sys.stdin:
    req=json.loads(raw)
    if req["command"] == "hello":
        print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": 5, "gameID": args.game, "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": args.game}}}), flush=True)
        continue
    command=req.get('command','')
    params=req.get('params',{})
    if args.game == 'receipt-owner':
        evidence=pathlib.Path(__file__).parent/'receipt-owner'
        evidence.mkdir(exist_ok=True)
        with (evidence/'commands').open('a', encoding='utf-8') as log:
            log.write(command+'\n')
        read_attempt=evidence/'read-attempt'
        if command == 'core.save.list' and not read_attempt.exists():
            read_attempt.write_text('dispatched', encoding='utf-8')
            sys.exit(7)
        if command == 'core.save.list' and (evidence/'malformed-list').exists():
            (evidence/'malformed-list').unlink()
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':True,
                'result':{'snapshots':'unreadable'},
            }), flush=True)
            continue
        if command == 'core.save.delete':
            (evidence/params['snapshotId']).write_text('delete committed', encoding='utf-8')
            if params['snapshotId'] in ('malformed-delete-a', 'wrong-operation-a'):
                operation = ({'id': 'malformed-delete-b', 'deleted': True}
                             if params['snapshotId'] == 'malformed-delete-a'
                             else {'id': 'wrong-operation-a', 'deleted': False})
                print(json.dumps({
                    'type':'result','id':req['id'],'protocolVersion':6,
                    'moduleProtocolVersion':5,'gameID':args.game,'ok':True,
                    'result':{'snapshots':[], 'operation':operation},
                }), flush=True)
                continue
        if command == 'core.save.backup':
            name=params['name']
            (evidence/name).write_text('backup bytes committed', encoding='utf-8')
            if name == 'lost-backup':
                sys.exit(7)
            if name == 'unconfirmed-backup':
                print(json.dumps({
                    'type':'result','id':req['id'],'protocolVersion':6,
                    'moduleProtocolVersion':5,'gameID':args.game,'ok':True,
                }), flush=True)
                continue
            if name == 'unknown-backup':
                print(json.dumps({
                    'type':'result','id':req['id'],'protocolVersion':6,
                    'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                    'error':{'code':'outcome_unknown','presentation':'host.backend.error.outcomeUnknown'},
                }), flush=True)
                continue
        result={'snapshots':[{'id':p.name,'name':p.name,'valid':True}
                             for p in evidence.glob('*-backup')], 'pendingRestore':None,
                'operation':{'applied':False}}
        # These backups exist before each synthetic malformed deletion receipt.
        for kind in ('malformed-delete', 'wrong-operation'):
            for suffix in ('-a', '-b'):
                backup = kind + suffix
                if not (evidence/backup).exists():
                    result['snapshots'].append({'id':backup, 'name':backup, 'valid':True})
        if command == 'core.save.backup':
            result['operation']={'id': name, 'name': name.strip(), 'valid':True}
        print(json.dumps({
            'type':'result','id':req['id'],'protocolVersion':6,
            'moduleProtocolVersion':5,'gameID':args.game,'ok':True,'result':result,
        }), flush=True)
        continue
    recovery=pathlib.Path.home()/'Library/Application Support/MacGamingTrainer/test/transactions/.rollback-fixture'
    result={'snapshots': [], 'pendingRestore': {'indeterminate': True, 'indeterminateCount': 1},
            'pendingRestoreSnapshotIds': ['restore-source'], 'recoveryPaths': [str(recovery)]}
    if interruption_cleared:
        result['pendingRestore']={'snapshotId': 'restore-source', 'preserveCurrent': True}
    if command == 'core.save.set_retention':
        policy.update(params)
    if command == 'core.save.protect':
        assert params['snapshotId'] == 'auto-fixture'
        protected=params['protected']
    if command == 'core.save.delete':
        backups.remove(params['snapshotId'])
    result['retention']=dict(policy)
    result['storageUsage']={'snapshotCount':1 + len(backups),'snapshotBytes':4321,'automaticCount':0 if protected else 1,
                            'automaticBytes':0 if protected else 4321,'protectedCount':1 if protected else 0,
                            'protectedBytes':4321 if protected else 0,'recoveryCount':1,'recoveryBytes':55}
    result['snapshots']=[{'id':'auto-fixture','name':'Automatic','origin':'automaticPreEdit','protected':protected,
                          'retentionEligible':True,'storageBytes':4321,'valid':True}]
    result['snapshots'].extend({'id': key, 'name': key, 'valid': True} for key in backups)
    if command == 'core.save.list':
        time.sleep(0.10)
        if failed_replacement:
            result['pendingRestore']=None
            failed_replacement=False
        elif rollback_claim:
            result['pendingRestore']={'indeterminate': True, 'indeterminateCount': 1}
            rollback_claim=False
    elif command == 'core.save.backup':
        if params.get('name') == 'receipt-only':
            result={'operation': {'id': 'committed-backup', 'name': 'receipt-only', 'valid':True}, 'stateRefreshFailed': True}
        elif params.get('name') == 'provider-invalid':
            result['namingWarning']='provider_invalid'
    elif command == 'core.save.cancel_staged':
        assert params == {'observationId': 'a' * 32}
        interruption_cleared=True
        result.update(operation={'cancelled':True, **params}, pendingRestore=None, pendingRestoreSnapshotIds=[])
    elif command == 'core.save.delete':
        snapshot_id=params.get('snapshotId')
        time.sleep(0.45 if snapshot_id == 'b' else 0.05)
        result['operation']={'deleted': True, 'id': snapshot_id}
    elif command == 'core.save.apply_staged':
        if params == {'snapshotId': 'rollback-retry', 'observationId': 'b' * 32}:
            rollback_claim=True
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{'code':'rollback_failed','presentation':'host.save.error.restoreFailed'},
            }), flush=True)
            continue
        if params:
            assert params == {'snapshotId': 'queued-restore', 'observationId': 'b' * 32}
            result['operation']={'applied': True, **params, 'restore': {'restored': True, 'hot': True, 'snapshotId': 'queued-restore'}}
            result['pendingRestore']=None
        else:
            apply_staged_calls += 1
            result['operation']={'applied': apply_staged_calls >= 2}
            if apply_staged_calls >= 2:
                result['operation'].update(snapshotId='restore-source', restore={'restored':True, 'snapshotId':'restore-source'})
    elif command == 'core.save.restore':
        snapshot_id=params.get('snapshotId')
        if snapshot_id == 'failed-replacement':
            failed_replacement=True
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{'code':'restore_failed','presentation':'host.save.error.restoreFailed'},
            }), flush=True)
            continue
        if snapshot_id == 'rollback-with-path':
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{
                    'code':'rollback_failed',
                    'presentation':'host.save.error.rollbackFailed',
                    'arguments':[str(recovery)],
                    'recoveryPath': str(recovery),
                },
            }), flush=True)
            continue
        if snapshot_id == 'rollback-blank-path':
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{
                    'code':'rollback_failed',
                    'presentation':'host.save.error.restoreFailed',
                },
            }), flush=True)
            continue
        assert params.get('preserveCurrent') is True
        if snapshot_id in ('queued-restore', 'rollback-retry'):
            result['operation']={'staged': True, 'snapshotId':snapshot_id}
            result['pendingRestore']={'snapshotId': snapshot_id, 'preserveCurrent': True, 'canRetryWhileRunning': True}
        else:
            assert snapshot_id == 'auto-fixture'
            result['operation']={'restored': True, 'hot': True, 'snapshotId':snapshot_id}
    elif command == 'core.save.open_folder':
        if params.get('snapshotId') == 'error':
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{'code':'save_unsafe','presentation':'host.save.error.unsafe'},
                'state':{'folder':str(pathlib.Path(__file__).parent)},
            }), flush=True)
            continue
        if params.get('snapshotId') == 'presentation-pass-through':
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{
                    'code':'save_busy',
                    'presentation':'host.save.error.fromPython',
                    'arguments':['arg-from-python'],
                },
            }), flush=True)
            continue
        result['folder']=str(pathlib.Path(__file__).parent)
    operations = {
        'core.save.backup': {'id': 'auto-fixture', 'name': params.get('name', 'Automatic').strip(), 'valid':True},
        'core.save.set_retention': dict(policy),
        'core.save.protect': {'id': 'auto-fixture', 'protected': protected},
        'core.save.cancel_staged': {'cancelled': True},
    }
    if command in operations:
        result.setdefault('operation', operations[command])
    if result.get('pendingRestore'):
        result['pendingRestore']['observationId'] = ('a' if result['pendingRestore'].get('indeterminate') else 'b') * 32
    print(json.dumps({
        'type':'result','id':req['id'],'protocolVersion':6,
        'moduleProtocolVersion':5,'gameID':args.game,'ok':True,'result':result,
    }), flush=True)
'''

BATCH_DELETE_WORKER = r'''
import argparse, json, sys, time
from pathlib import Path
def snapshot(name):
    return {"id": name, "name": name, "valid": True}
inventory = [snapshot(key) for key in "abcd"] + [
    snapshot("duplicate"), dict(snapshot("duplicate"), name="other"),
    dict(snapshot("future"), newerSchemaVersion="2"),
]
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
for raw in sys.stdin:
    req=json.loads(raw)
    if req["command"] == "hello":
        print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": 5, "gameID": args.game, "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": args.game}}}), flush=True)
        continue
    command=req.get('command','')
    params=req.get('params',{})
    fixture = Path(__file__).with_suffix(".result")
    if fixture.exists():
        if command != "core.save.list":
            with fixture.with_suffix(".attempts").open("a", encoding="utf-8") as log:
                print(command, params.get("snapshotId"), *([params["observationId"]] if "observationId" in params else []), file=log)
        result = json.loads(fixture.read_text(encoding="utf-8"))
        before_write = result.pop("beforeWrite", None)
        if command == "core.save.list" and before_write is not None:
            result["pendingRestore"] = before_write
        if result.pop("rejectObservation", False) and command != "core.save.list":
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{'code':'staged_changed','presentation':'host.save.error.stagedChanged'},
            }), flush=True)
            continue
    elif command == 'core.save.delete':
        snapshot_id=params.get('snapshotId')
        with Path(__file__).with_suffix(".deletions").open("a") as log:
            print(snapshot_id, file=log)
        if snapshot_id in ('a', 'b'):
            time.sleep(0.05 if snapshot_id == 'a' else 0.45)
        inventory = [row for row in inventory if row["id"] != snapshot_id]
        result = {"operation": {"deleted": True, "id": snapshot_id},
                  "snapshots": inventory, "pendingRestore": None}
        if snapshot_id == "c":
            result["pendingRestore"] = {"indeterminate": True, "indeterminateCount": 1}
            # A fresh listing after the interruption supplies a new batch.
            inventory = [snapshot(key) for key in ("e", "f", "g", "h", "h2", "i", "j")]
        elif snapshot_id == "e":
            # f changed, g disappeared, h became invalid and h2 now uses
            # a newer format. An unrelated z must not block the unchanged i.
            inventory = [dict(snapshot("f"), name="renamed"), dict(snapshot("h"), valid=False),
                         dict(snapshot("h2"), newerSchemaVersion="2"),
                         snapshot("i"), snapshot("j"), snapshot("z")]
            result["snapshots"] = inventory
        elif snapshot_id == "i":
            result = {"operation": result["operation"], "stateRefreshFailed": True}
            inventory = [snapshot("m"), snapshot("n")]
        elif snapshot_id == "m":
            result["snapshots"] = [snapshot("n"), snapshot("n")]
    else:
        result = {"snapshots": inventory, "pendingRestore": None}
        if command == 'core.save.apply_staged':
            result['operation']={'applied':False}
    print(json.dumps({
        'type':'result','id':req['id'],'protocolVersion':6,
        'moduleProtocolVersion':5,'gameID':args.game,'ok':True,'result':result,
    }), flush=True)
'''

RENAME_WORKER = r'''
import argparse, json, sys
from pathlib import Path
listings = 0
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
for raw in sys.stdin:
    req=json.loads(raw)
    if req["command"] == "hello":
        print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": 5, "gameID": args.game, "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": args.game}}}), flush=True)
        continue
    command=req.get('command','')
    if command in ('core.save.rename', 'core.save.protect'):
        with Path(__file__).with_suffix('.writes').open('a') as log:
            print(command, file=log)
    if command == 'core.save.list':
        listings += 1
        name='old'
    elif command == 'core.save.rename':
        name=req.get('params',{}).get('name','')
    else:
        name='old'
    result={'snapshots':[{
        'id':'snap','name':name,'createdAt':'2026-09-20T15:00:00',
        'fileCount':1,'nameDetails':[],'hot':False,'path':'/tmp/snap',
        'valid':True,'error':'','origin':'automaticPreEdit','protected':True,'retentionEligible':True
    }],'pendingRestore':None}
    if listings == 2:
        result={'stateRefreshFailed':True}
    if command == 'core.save.protect':
        result['operation']={'id':'snap', 'protected':req['params']['protected']}
        if 'snapshots' in result:
            result['snapshots'][0]['protected']=req['params']['protected']
    elif command == 'core.save.rename':
        result['operation']={'id':'snap', 'name':name}
    elif command == 'core.save.apply_staged':
        result['operation']={'applied':False}
    print(json.dumps({
        'type':'result','id':req['id'],'protocolVersion':6,
        'moduleProtocolVersion':5,'gameID':args.game,'ok':True,'result':result,
    }), flush=True)
'''


def _run_journey(argv: list[str], *, journey: str, home: Path, failures: list[str]) -> None:
    phase_file = home / "fixture-phase.txt"
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
               MGT_FIXTURE_PHASE_FILE=str(phase_file))
    try:
        proc = launch_fixture(
            argv,
            cwd=ROOT,
            env=env,
            text=True,
            capture_output=True,
            journey=journey,
            budgets=JOURNEY_BUDGETS,
            phase_file=phase_file,
        )
        if proc.returncode != 0:
            if proc.stdout:
                print(proc.stdout)
            if proc.stderr:
                print(proc.stderr, file=sys.stderr)
            raise RuntimeError(f"{journey} exited with status {proc.returncode}")
        print(proc.stdout.strip())
    except (Exception, SystemExit) as exc:
        print(f"FAILED {journey}: {exc}", file=sys.stderr, flush=True)
        failures.append(f"{journey}: {exc}")


with tempfile.TemporaryDirectory(prefix="mgt-save-manager-suite-") as build_dir:
    build_root = Path(build_dir)
    for language in ("en", "zh-CN"):
        localized = build_root / f"{language}.lproj"
        localized.mkdir()
        shutil.copy2(ROOT / f"Resources/Localization/{language}.lproj/Host.strings", localized / "Host.strings")

    binary = build_mounted_core_save_fixture("MountedSaveManager", build_root / "save_manager_fixture")

    failures: list[str] = []

    with tempfile.TemporaryDirectory(prefix="mgt-save-manager-behavior-") as td:
        base = Path(td)
        worker_path = base / "worker.py"
        target_source = base / "target.c"
        target_binary = base / "FixtureTarget" / "mgt_save_tgt"
        target_binary.parent.mkdir(parents=True)
        target_source.write_text(
            "#include <unistd.h>\nint main(void) { for (int i = 0; i < 30; ++i) sleep(1); return 0; }\n",
            encoding="utf-8",
        )
        subprocess.run([CLANG, str(target_source), "-o", str(target_binary)], check=True)
        target_suffix = f"{base.resolve().name}/FixtureTarget/mgt_save_tgt"
        worker_path.write_text(textwrap.dedent(LIFECYCLE_WORKER), encoding="utf-8")
        home = base / "effective-home"
        recovery = home / "Library/Application Support/MacGamingTrainer/test/transactions/.rollback-fixture"
        recovery.mkdir(parents=True)
        _run_journey(
            [str(binary), "lifecycle", FixtureWorker(PYTHON), str(worker_path), str(recovery), FixtureWorker(str(target_binary)), target_suffix],
            journey="native.core_save_manager_lifecycle_u01_u02.1",
            home=home,
            failures=failures,
        )

    with tempfile.TemporaryDirectory(prefix="mgt-save-path-validation-") as td:
        base = Path(td)
        root = base / "trainer-data"
        outside = base / "outside"
        home = base / "home"
        root.mkdir()
        outside.mkdir()
        home.mkdir()
        _run_journey(
            [str(binary), "path-validation", str(root), str(outside)],
            journey="native.core_save_manager_lifecycle_u01_u02.2",
            home=home,
            failures=failures,
        )

    with tempfile.TemporaryDirectory(prefix="mgt-save-batch-delete-") as td:
        base = Path(td)
        worker_path = base / "worker.py"
        home = base / "home"
        home.mkdir()
        worker_path.write_text(textwrap.dedent(BATCH_DELETE_WORKER), encoding="utf-8")
        _run_journey(
            [str(binary), "batch-delete", FixtureWorker(PYTHON), str(worker_path)],
            journey="native.core_save_batch_delete",
            home=home,
            failures=failures,
        )

    with tempfile.TemporaryDirectory(prefix="mgt-save-rename-completion-") as td:
        base = Path(td)
        worker_path = base / "worker.py"
        home = base / "home"
        home.mkdir()
        worker_path.write_text(textwrap.dedent(RENAME_WORKER), encoding="utf-8")
        _run_journey(
            [str(binary), "rename", FixtureWorker(PYTHON), str(worker_path)],
            journey="native.core_save_rename_completion",
            home=home,
            failures=failures,
        )

    with tempfile.TemporaryDirectory(prefix="mgt-retention-controls-") as td:
        base = Path(td)
        worker_path, manifest = prepare_retention_worker(base)
        home = base / "home"
        home.mkdir()
        _run_journey(
            [str(binary), "retention", FixtureWorker(str(worker_path)), str(manifest)],
            journey="native.core_save_retention_controls",
            home=home,
            failures=failures,
        )

    if failures:
        raise SystemExit(
            f"{len(failures)} core save manager journey(s) failed: " + "; ".join(failures)
        )
