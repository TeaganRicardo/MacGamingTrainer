import json
import sys
from pathlib import Path
from typing import Any, Callable, Optional

from core.diagnostics import DiagnosticReportBuilder
from core.reply_target import ScopedReply, reply_target
from core.target_probe import bounded_run

from . import localization, preparation, schema
from .config import DISPLAY_NAME
from .operation_budgets import LLDB_DISCOVERY_TIMEOUT_SECONDS, LLDB_PYTHON_TIMEOUT_SECONDS
from .schema import STAT_RULES

probe_worker_lldb: Optional[Callable[..., Any]]
try:
    from debugger.lldb_python import probe_worker_lldb as _probe_worker_lldb

    probe_worker_lldb = _probe_worker_lldb
except ModuleNotFoundError:
    probe_worker_lldb = None

_FEATURE_LABEL_KEYS = {
    'invincibility': 'hades2.feature.invincibility',
    'infiniteHealth': 'hades2.feature.infiniteHealth',
    'infiniteMana': 'hades2.feature.infiniteMana',
    'infiniteMoney': 'hades2.feature.infiniteMoney',
    'infiniteRerolls': 'hades2.feature.infiniteRerolls',
    'damageMultiplier': 'hades2.feature.damageMultiplier',
    'instantCastCooldown': 'hades2.feature.instantCastCooldown',
    'hexAlwaysReady': 'hades2.feature.hexAlwaysReady',
    'infiniteAmmo': 'hades2.feature.infiniteAmmo',
    'autoMiniGames': 'hades2.feature.autoMiniGames',
    'boonRarityEnabled': 'hades2.feature.boonRarity',
    'forceEnableRerolls': 'hades2.feature.forceEnableRerolls',
    'moneyMultiplierEnabled': 'hades2.feature.moneyMultiplier',
    'resourceMultiplierEnabled': 'hades2.feature.resourceMultiplier',
    'gameSpeed': 'hades2.gameSpeed.title',
}

_STAT_LABEL_KEYS = {
    'dodge': 'hades2.stat.dodge',
    'crit': 'hades2.stat.crit',
    'chargeSpeed': 'hades2.stat.chargeSpeed',
    'moveSpeed': 'hades2.stat.moveSpeed',
    'sprintSpeed': 'hades2.stat.sprintSpeed',
    'dashSpeed': 'hades2.stat.dashSpeed',
    'attackSpeed': 'hades2.stat.attackSpeed',
    'castRadius': 'hades2.stat.castRadius',
    'castDuration': 'hades2.stat.castDuration',
    'attackRange': 'hades2.stat.attackRange',
    'specialRange': 'hades2.stat.specialRange',
    'dashInterval': 'hades2.stat.dashInterval',
    'manaCost': 'hades2.stat.manaCost',
    'enemyProjectileSpeed': 'hades2.stat.enemyProjectileSpeed',
    'manaRegen': 'hades2.stat.manaRegen',
    'enemyDamage': 'hades2.stat.enemyDamage',
    'enemyHealth': 'hades2.stat.enemyHealth',
}


def _feature_label_key(key):
    return _FEATURE_LABEL_KEYS.get(key, key)


def build_diagnostics(adapter):
    from .transport_client import debugger_worker_configuration

    report = DiagnosticReportBuilder()
    add = report.add

    state = {}
    last_known_state = adapter.state if isinstance(getattr(adapter, 'state', None), dict) else {}
    runtime_observation_available = False
    try:
        if adapter.runtime.alive():
            refreshed = adapter.observe_runtime()
            if not isinstance(refreshed, dict):
                raise RuntimeError('status refresh returned no runtime state')
            state = refreshed
            runtime_observation_available = True
            add(
                'runtimeRefresh',
                'hades2.diagnostics.check.runtimeRefresh',
                True,
                'hades2.diagnostics.detail.liveRuntime',
            )
        else:
            add(
                'runtimeRefresh',
                'hades2.diagnostics.check.runtimeRefresh',
                False,
                'hades2.diagnostics.detail.residentDisconnected',
                status='unknown',
            )
    except Exception as error:
        add('runtimeRefresh', 'hades2.diagnostics.check.runtimeRefresh', False, str(error))

    report.add_protocol_check(
        'protocolVersion',
        'hades2.diagnostics.check.protocolVersion',
        'hades2.diagnostics.detail.protocolVersion',
        module_protocol_version=adapter.module_protocol_version,
    )
    add('backendProcess', 'hades2.diagnostics.check.backendProcess', True, sys.executable)
    report.add_runtime_environment_check('python', 'hades2.diagnostics.check.python', include_executable=False)

    game_dir = (
        adapter.install_path() if callable(getattr(adapter, 'install_path', None)) else preparation.resolve_paths()[0]
    )
    identity = None
    identity_error = None
    try:
        identity = preparation.compatibility(strict=False, game_path=game_dir)
    except Exception as error:
        identity_error = error
    add(
        'install',
        'hades2.diagnostics.check.install',
        game_dir.exists(),
        game_dir,
        name_arguments=[DISPLAY_NAME],
    )
    symbols = Path(__file__).parents[1] / 'runtime/symbols.json'
    add('symbols', 'hades2.diagnostics.check.symbols', symbols.is_file(), symbols)
    report.add_save_directory_check('hades2.diagnostics.check.saves', adapter.context.save_management)
    if identity is not None:
        compatible = identity.get('compatible') is True
        if compatible:
            detail = f"{identity.get('version')} · Steam {identity.get('steam_build')}"
            arguments = None
        else:
            detail = 'hades2.error.unverifiedBuildWarning'
            arguments = [identity.get(key) or '—' for key in ('version', 'steam_build', 'uuid')]
        add(
            'gameBuild',
            'hades2.diagnostics.check.gameBuild',
            compatible,
            detail,
            status='passed' if compatible else 'warning',
            detail_arguments=arguments,
        )
    else:
        add(
            'gameBuild',
            'hades2.diagnostics.check.gameBuild',
            False,
            getattr(identity_error, 'presentation', None) or identity_error,
            status='warning',
            detail_arguments=getattr(identity_error, 'arguments', None),
        )
    try:
        names = localization.official_display_names({'WeaponUpgrade'}, 'zh-CN', game_path=game_dir)
        resolved = names.get('WeaponUpgrade')
        add(
            'officialText',
            'hades2.diagnostics.check.officialText',
            bool(resolved),
            resolved or 'hades2.diagnostics.detail.missingWeaponUpgrade',
            status='passed' if resolved else 'warning',
        )
    except Exception as error:
        add('officialText', 'hades2.diagnostics.check.officialText', False, error, status='warning')
    try:
        result = bounded_run(['/usr/bin/xcrun', '--find', 'lldb'], LLDB_DISCOVERY_TIMEOUT_SECONDS, text=True)
        add(
            'lldb',
            'hades2.diagnostics.check.lldb',
            result.returncode == 0,
            result.stdout.strip() or result.stderr.strip(),
        )
    except Exception as error:
        add('lldb', 'hades2.diagnostics.check.lldb', False, error)
    interpreter, backend, environment = debugger_worker_configuration()
    if probe_worker_lldb is None:
        worker_ok, worker_detail = False, 'hades2.diagnostics.detail.unavailable'
    else:
        worker_ok, worker_detail = probe_worker_lldb(
            interpreter,
            backend,
            environment,
            ('debugger.lldb_python', 'import_sidecar_lldb'),
            LLDB_PYTHON_TIMEOUT_SECONDS,
        )
    add('lldbPython', 'hades2.diagnostics.check.lldbPython', worker_ok, worker_detail)

    unavailable = 'hades2.diagnostics.detail.unavailable'
    connected = runtime_observation_available and state.get('connected') is True
    pid = state.get('pid') if connected else None
    last_pid = last_known_state.get('pid')
    add(
        'process',
        'hades2.diagnostics.check.process',
        bool(pid),
        pid if pid else ('hades2.diagnostics.detail.unavailableLastPid' if last_pid else unavailable),
        status='passed' if pid else 'unknown',
        name_arguments=[DISPLAY_NAME],
        detail_arguments=[last_pid] if last_pid and not pid else None,
    )
    add(
        'luaConnection',
        'hades2.diagnostics.check.luaConnection',
        connected,
        state.get('status', unavailable) if connected else unavailable,
        status='passed' if connected else 'unknown',
    )

    diag = (
        state.get('runtimeDiagnostics', {}) if connected and isinstance(state.get('runtimeDiagnostics'), dict) else {}
    )
    scene = state.get('scene') if connected else None
    for key, value in (
        ('luaRevision', diag.get('revision')),
        ('heroObjectId', diag.get('heroObjectId')),
        ('runCount', state.get('runCount') if connected else None),
        ('currentScene', scene if scene != 'unknown' else None),
    ):
        observed = value is not None
        add(
            key,
            f'hades2.diagnostics.check.{key}',
            observed,
            value if observed else unavailable,
            status='passed' if observed else 'unknown',
        )

    fs = state.get('featureSupport', {}) if connected and isinstance(state.get('featureSupport'), dict) else {}
    ss = state.get('statSupport', {}) if connected and isinstance(state.get('statSupport'), dict) else {}

    def add_support(domain, key, value, label):
        status = 'passed' if value is True else 'warning' if value is False else 'unknown'
        detail = (
            {
                'passed': 'hades2.diagnostics.detail.supported',
                'warning': 'hades2.diagnostics.detail.unsupported',
                'unknown': unavailable,
            }
        )[status]
        add(
            f'{domain}.{key}',
            f'hades2.diagnostics.check.{domain}',
            value is True,
            detail,
            status=status,
            name_arguments=[label],
        )

    # schema.TOGGLES owns durable boolean cheat toggles; damageMultiplier and
    # Core-owned gameSpeed have separate multiplier contracts but are projected
    # into the same runtime-support report.
    diagnostic_features = list(schema.TOGGLES)
    for key in ('damageMultiplier', 'gameSpeed'):
        if key not in diagnostic_features:
            diagnostic_features.append(key)
    for key in diagnostic_features:
        add_support('featureSupport', key, fs.get(key), _feature_label_key(key))
    for key in (k for k in STAT_RULES if k != 'grasp'):
        add_support('statSupport', key, ss.get(key), _STAT_LABEL_KEYS.get(key, key))
    for key, feature in (('castRuntime', 'instantCastCooldown'), ('hexRuntime', 'hexAlwaysReady')):
        observed = diag.get(key)
        supported = fs.get(feature)
        if supported is False:
            add(
                key, f'hades2.diagnostics.check.{key}', False, 'hades2.diagnostics.detail.unsupported', status='warning'
            )
        elif supported is True and isinstance(observed, dict) and observed:
            add(key, f'hades2.diagnostics.check.{key}', True, json.dumps(observed, ensure_ascii=False, default=str))
        else:
            add(key, f'hades2.diagnostics.check.{key}', False, unavailable, status='unknown')
    report_payload = report.build(
        module_protocol_version=adapter.module_protocol_version,
        state=dict(state),
    )
    return ScopedReply(report_payload, reply_target(state, fallback="observation"))
