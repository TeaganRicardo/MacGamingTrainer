"""Read-only structured diagnostics report for Hades I."""

from datetime import datetime, timezone
import json

from core.adapter import AdapterError
from core.diagnostics import DiagnosticReportBuilder
from . import config


def _format_speed_detail(proj):
    error_key = proj.get('errorPresentation')
    if error_key:
        return error_key, proj.get('errorArguments') or None
    actual = proj.get('actual')
    desired = proj.get('desired', 1.0)
    if actual is not None:
        return 'hades.diagnostics.detail.speedObserved', [f'{desired:g}', f'{actual:g}']
    return 'hades.diagnostics.detail.speedDesired', [f'{desired:g}']


def build_diagnostics(adapter, state):
    manifest = json.loads(config.MODULE_MANIFEST_PATH.read_text(encoding='utf-8'))
    report = DiagnosticReportBuilder()

    located = None
    locate_error = None
    try:
        located = adapter.locate_process()
    except Exception as error:
        locate_error = error

    located_exe = None
    if located is not None and len(located) > 1 and located[1]:
        from pathlib import Path

        candidate = Path(located[1])
        if candidate.is_file():
            located_exe = candidate

    install = config.inspect_install(located_exe)

    # 1. protocol
    report.add_protocol_check(
        'protocol',
        'hades.diagnostics.protocol',
        'hades.diagnostics.detail.protocolVersion',
        module_protocol_version=adapter.module_protocol_version,
    )
    # 2. backend
    report.add_runtime_environment_check('backend', 'hades.diagnostics.backend', include_executable=True)
    # 3. install
    report.add(
        'install',
        'hades.diagnostics.check.install',
        install['installed'],
        str(install['gameApp']) if install['installed'] else 'hades.diagnostics.detail.notInstalled',
        name_arguments=[config.DISPLAY_NAME],
    )
    # 4. gameBuild
    if not install['installed']:
        report.add(
            'gameBuild',
            'hades.diagnostics.check.gameBuild',
            False,
            'hades.diagnostics.detail.notInstalled',
        )
    elif install['compatible']:
        advisory = install['releaseMetadataWarnings']
        report.add(
            'gameBuild',
            'hades.diagnostics.check.gameBuild',
            True,
            'hades.status.releaseMetadataAdvisory' if advisory else 'hades.diagnostics.detail.gameBuild',
            detail_arguments=[
                install['version'] or '-',
                install['steamBuild'] or '-',
                install['uuid'] or '-',
            ]
            if not advisory
            else [', '.join(advisory)],
        )
    else:
        report.add(
            'gameBuild',
            'hades.diagnostics.check.gameBuild',
            False,
            'hades.diagnostics.detail.gameBuildMismatch',
            detail_arguments=['; '.join(install['warnings'])],
        )
    # 5. symbols
    symbols_path = config.MODULE_DIR / 'symbols.json'
    symbol_detail = str(symbols_path)
    try:
        symbols_data = json.loads(symbols_path.read_text(encoding='utf-8'))
        symbols_map = symbols_data.get('symbols') if isinstance(symbols_data, dict) else None
        if isinstance(symbols_map, dict) and symbols_map:
            symbol_detail = 'hades.diagnostics.detail.symbolCount'
            report.add(
                'symbols',
                'hades.diagnostics.check.symbols',
                True,
                symbol_detail,
                detail_arguments=[len(symbols_map)],
            )
        else:
            report.add('symbols', 'hades.diagnostics.check.symbols', False, symbol_detail)
    except (OSError, ValueError) as error:
        report.add('symbols', 'hades.diagnostics.check.symbols', False, str(error))
    # 6. nativeMailbox
    mailbox_ok, mailbox_mode, mailbox_detail = config.probe_native_mailbox()
    report.add(
        'nativeMailbox',
        'hades.diagnostics.check.nativeMailbox',
        mailbox_ok,
        mailbox_detail,
        name_arguments=[mailbox_mode],
    )
    # 7. saves
    saves_path = config.saves_dir()
    if saves_path.is_dir():
        save_count = sum(1 for _ in saves_path.glob('Profile*.sav'))
        report.add(
            'saves',
            'hades.diagnostics.check.saves',
            True,
            'hades.diagnostics.detail.saveDirectory',
            detail_arguments=[save_count, str(saves_path)],
        )
    else:
        report.add('saves', 'hades.diagnostics.check.saves', False, str(saves_path))
    # 8. lldb
    lldb_ok, lldb_detail = config.probe_lldb()
    report.add('lldb', 'hades.diagnostics.check.lldb', lldb_ok, lldb_detail)
    # 9. lldbPython
    lldb_py_ok, lldb_py_detail = config.probe_lldb_python()
    report.add('lldbPython', 'hades.diagnostics.check.lldbPython', lldb_py_ok, lldb_py_detail)
    # 10. rosetta
    rosetta_ok, rosetta_detail = config.probe_rosetta()
    report.add('rosetta', 'hades.diagnostics.check.rosetta', rosetta_ok, rosetta_detail)
    # 11. process
    proc_pid = state.get('pid') or (located[0] if located is not None else None)
    if locate_error is not None and getattr(locate_error, 'code', None) == 'ambiguous_target':
        report.add(
            'process',
            'hades.diagnostics.check.process',
            False,
            getattr(locate_error, 'presentation', None) or str(locate_error),
            name_arguments=[config.DISPLAY_NAME],
        )
    elif proc_pid:
        report.add(
            'process',
            'hades.diagnostics.check.process',
            True,
            'hades.diagnostics.detail.processRunning',
            name_arguments=[config.DISPLAY_NAME],
            detail_arguments=[proc_pid, str(located[1]) if located is not None else config.EXECUTABLE_SUFFIX],
        )
    else:
        report.add(
            'process',
            'hades.diagnostics.check.process',
            False,
            'hades.diagnostics.detail.notRunning',
            status='unknown',
            name_arguments=[config.DISPLAY_NAME],
        )
    # 12. connection (preserve legacy name)
    connected = bool(state.get('connected'))
    report.add(
        'connection',
        'hades.diagnostics.connection',
        connected,
        'hades.diagnostics.detail.connectedPid' if connected else 'hades.diagnostics.detail.disconnected',
        status=None if connected else 'unknown',
        detail_arguments=[state.get('pid') or '-', mailbox_mode] if connected else None,
    )
    # 13. luaRevision
    last = state.get('lastRuntimeObservation') or {}
    revision = state.get('runtimeRevision') or last.get('runtimeRevision')
    report.add(
        'luaRevision',
        'hades.diagnostics.check.luaRevision',
        bool(revision),
        'hades.diagnostics.detail.lastObserved'
        if revision and last
        else str(revision)[:12]
        if revision
        else 'hades.diagnostics.detail.disconnected',
        status='unknown' if last or not connected or not revision else None,
        detail_arguments=[str(revision)[:12]] if revision and last else None,
    )
    # 14. currentScene
    scene = (last or state).get('scene') or 'unknown'
    if scene not in ('house', 'courtyard', 'run', 'loading', 'main_menu', 'unknown'):
        scene = 'unknown'
    room_name = (last or state).get('roomName')
    scene_ok = connected and scene in ('house', 'courtyard', 'run')
    if last and scene != 'unknown':
        report.add(
            'currentScene',
            'hades.diagnostics.check.currentScene',
            False,
            'hades.diagnostics.detail.lastObservedSceneWithRoom'
            if room_name
            else 'hades.diagnostics.detail.lastObserved',
            status='unknown',
            detail_arguments=[f'hades.scene.{scene}', room_name] if room_name else [f'hades.scene.{scene}'],
        )
    else:
        report.add(
            'currentScene',
            'hades.diagnostics.check.currentScene',
            scene_ok,
            'hades.diagnostics.detail.sceneWithRoom' if room_name else f'hades.scene.{scene}',
            status='unknown' if not connected or scene == 'unknown' else None,
            detail_arguments=[f'hades.scene.{scene}', room_name] if room_name else None,
        )
    # 15. hero (preserve legacy name)
    hero_ready = bool((last or state).get('heroReady'))
    hero_id = str(((last or state).get('target') or {}).get('heroId', '') or '')
    last_hero = bool(last and hero_ready and hero_id)
    report.add(
        'hero',
        'hades.diagnostics.hero',
        hero_ready,
        'hades.diagnostics.detail.lastObserved'
        if last_hero
        else hero_id
        if (hero_ready and hero_id)
        else 'hades.diagnostics.detail.notAvailable',
        status='unknown' if last_hero or not connected or not hero_ready else None,
        detail_arguments=[hero_id] if last_hero else None,
    )
    # 16. speed (preserve legacy name, structured localized summary — zero json.dumps)
    speed = state['features']['gameSpeed']
    speed_detail, speed_args = _format_speed_detail(speed)
    speed_observed = speed.get('actual') is not None
    speed_failed = bool(speed.get('errorPresentation'))
    report.add(
        'speed',
        'hades.diagnostics.speed',
        speed_observed and not speed_failed,
        speed_detail,
        status='unknown' if not speed_observed and not speed_failed else None,
        detail_arguments=speed_args,
    )
    # 17. preferences (safe even if unreadable or newer-schema)
    desired = None
    pref_error = getattr(adapter, '_preferences_error', None)
    try:
        desired = adapter.preferences.load()
        pref_error = None
    except AdapterError as error:
        pref_error = error
    if pref_error is None:
        report.add('preferences', 'hades.diagnostics.check.preferences', True, str(adapter.preferences.path))
    else:
        report.add(
            'preferences',
            'hades.diagnostics.check.preferences',
            False,
            pref_error.presentation or str(pref_error),
        )
    # 18. profiles
    try:
        profile_rows = adapter.profiles.list()
        report.add(
            'profiles',
            'hades.diagnostics.check.profiles',
            True,
            'hades.diagnostics.detail.profileCount',
            detail_arguments=[len(profile_rows)],
        )
    except Exception as error:
        report.add(
            'profiles',
            'hades.diagnostics.check.profiles',
            False,
            getattr(error, 'presentation', None) or str(error),
        )
    # 19. recovery
    recovery = state.get('recovery') if 'recovery' in state else adapter._describe_recovery()
    if recovery is None:
        report.add(
            'recovery',
            'hades.diagnostics.check.recovery',
            True,
            'hades.diagnostics.detail.recoveryClean',
        )
    elif recovery.get('outcome') == 'unavailable':
        report.add(
            'recovery',
            'hades.diagnostics.check.recovery',
            False,
            recovery.get('presentation') or 'hades.error.recoveryFailed',
        )
    else:
        report.add(
            'recovery',
            'hades.diagnostics.check.recovery',
            False,
            'hades.diagnostics.detail.recoveryPending',
            detail_arguments=[
                recovery.get('outcome') or 'unknown',
                recovery.get('method') or '-',
                recovery.get('pid') or '-',
            ],
        )

    return report.build(
        module_protocol_version=adapter.module_protocol_version,
        generatedAt=datetime.now(timezone.utc).isoformat(timespec='seconds'),
        gameID='hades',
        supportedBuild=manifest['supportedBuild'],
        state=state,
        desired=desired,
    )
