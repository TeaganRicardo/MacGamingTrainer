"""JSONL worker; one request at a time, no network or arbitrary-code endpoint."""

import copy
import logging
import math
import subprocess
import time
from pathlib import Path
from typing import Any, Optional

from core.adapter import AdapterError, GameAdapter, GameAdapterContext
from core.reply_target import ScopedReply, reply_target
from core.process_time_warp import ProcessTimeWarpError, time_warp_helper_path
from core.runtime_recovery import ProcessLifetime
from core.save_resolution import SaveProviderContext
from core.structured_save_edit import SaveEditorWorkspaceRegistry
from core.target_probe import AmbiguousTargetError, BoundedCommandTimeoutError, locate_target

from . import localization, preparation
from .command_contract import Hades2CommandContract
from .desired_reconciliation import Hades2DesiredStateReconciler
from .error_presentation import Hades2PresentationError, Hades2RuntimeError, Hades2ValueError
from .operation_budgets import PROCESS_QUERY_TIMEOUT_SECONDS
from .vital_state import normalize_vital_locks, observed_vital_lock, observed_vital_values
from .config import DISPLAY_NAME, GAME_EXECUTABLE_NAME, MODULE_MANIFEST
from .persistence import PersistenceError, migrate_legacy_root_data_dir
from .preferences import Hades2PreferenceStore
from .profile_service import Hades2ProfileService
from .reply_projection import ACTION_RESULT_FIELDS, Hades2ReplyProjection
from .recovery import Hades2RecoveryJournal, process_identity
from .resident_session import (
    Hades2ResidentSession,
    ResidentConnectionError,
    ResidentGenerationInvalidated,
    ResidentSessionError,
)
from .runtime_error_presentation import feature_error_presentation
from .schema import (
    MULTIPLIERS,
    TOGGLES,
    default_boon_rarity,
    desired_feature_defaults,
    disconnected_capabilities,
    normalize_gathering_probabilities,
    validate_gathering_desired,
    normalize_chaos_gate_probability,
    validate_chaos_gate_probability,
)

TransportError = AdapterError


def clear_active(state, preserve_desired=False):
    """Clear verified runtime state; optionally retain the user's desired feature profile."""
    if not preserve_desired:
        defaults = desired_feature_defaults()
        state.update({key: defaults[key] for key in TOGGLES})
        state['desiredFeatures'] = {key: defaults[key] for key in TOGGLES}
        state['gameSpeed'] = defaults['gameSpeed']
        state['gatheringProbabilities'] = {}
        state['chaosGateProbability'] = None
    state['gatheringTargets'] = {}
    state['gardenScopeToken'] = None
    state['facilityReason'] = None
    state['worldActions'] = {'exits': []}
    state.update(
        moneyLocked=False,
        rerollsLocked=False,
        healthLocked=False,
        manaLocked=False,
        armorLocked=False,
        biomeTime=None,
        biomeTimeLocked=False,
        scene='unknown',
    )
    stats = state.get('stats')
    if isinstance(stats, dict):
        for item in stats.values():
            if isinstance(item, dict):
                item['locked'] = False
                item['target'] = None
    state['activeFeatures'] = {key: False for key in TOGGLES}
    state['activeFeatures']['damageMultiplier'] = False
    state['activeFeatures']['gameSpeed'] = False
    state['dormantFeatures'] = {}
    state['capabilities'] = disconnected_capabilities()
    for resource in state.get('resources', []):
        resource['locked'] = False
    for element in state.get('elements', []):
        if isinstance(element, dict):
            element['locked'] = False


def mark_disconnected(state):
    """Lose transport verification without pretending the Lua session was cleared."""
    state.update(connected=False, scene='unknown', catalogGeneration=None)
    state['gatheringTargets'] = {}
    state['gardenScopeToken'] = None
    state['facilityReason'] = None
    state['activeFeatures'] = {key: False for key in TOGGLES}
    state['activeFeatures']['damageMultiplier'] = False
    state['activeFeatures']['gameSpeed'] = False
    state['dormantFeatures'] = {}
    state['featureErrors'] = {}
    state['featureErrorPresentations'] = {}
    state['capabilities'] = disconnected_capabilities()


def log_world_action_target_diagnostics(command, payload):
    """#720 incident diagnostics for resident WorldActions exit target catalogs.

    Status and exit commands log every exit that carries targetDiagnostics;
    any other command logs them only when one exit's catalog is empty.
    """
    world_actions = payload.get('worldActions')
    if not isinstance(world_actions, dict):
        return
    exits = world_actions.get('exits')
    observed = []
    if isinstance(exits, list):
        for row in exits:
            if not isinstance(row, dict):
                continue
            diagnostic = row.get('targetDiagnostics')
            if not isinstance(diagnostic, dict):
                continue
            observed.append(
                {
                    'ordinal': row.get('ordinal'),
                    'room': row.get('roomName'),
                    'targetCount': diagnostic.get('targetCount'),
                    'reason': diagnostic.get('reason'),
                    'reward': diagnostic.get('reward'),
                    'routes': diagnostic.get('routes'),
                }
            )
    if observed and (
        command in ('status', 'apply_world_exit', 'cancel_world_exit')
        or any(row.get('targetCount') == 0 for row in observed)
    ):
        logging.info('WorldActions target catalog diagnostics command=%s exits=%s', command, observed)


_PREPERSISTED_RUNTIME_COMMANDS = frozenset(
    (
        'set_feature',
        'set_boon_rarity',
        'set_gathering_probabilities',
        'set_chaos_gate_probability',
    )
)


class Hades2Adapter(GameAdapter):
    def __init__(
        self,
        transport=None,
        context=None,
        resident_session=None,
        time_warp_controller=None,
        game_path=None,
        identity=process_identity,
    ):
        if context is None:
            context = GameAdapterContext.from_manifest(MODULE_MANIFEST)
        super().__init__(context)
        self.recovery = Hades2RecoveryJournal(self.context.data_dir / 'runtime-recovery.json', identity=identity)
        self._runtime_image_refusal: ProcessLifetime | None = None
        self._observation_failed = False
        if resident_session is None:
            if transport is None:
                from .transport_client import Hades2LuaTransport

                transport = Hades2LuaTransport()
            self.runtime = Hades2ResidentSession(transport, recovery=self.recovery)
        else:
            if transport is not None:
                raise ValueError('resident_session and transport are mutually exclusive.')
            self.runtime = resident_session
        if time_warp_controller is None:
            if transport is None:
                raise ValueError('time_warp_controller is required with an injected resident_session.')
            helper_path = time_warp_helper_path()
            time_warp_controller = transport.create_time_warp_controller(helper_path, [GAME_EXECUTABLE_NAME])
        self.time_warp = time_warp_controller
        self.desired_reconciler = Hades2DesiredStateReconciler(self.runtime)
        self._explicit_game_path = Path(game_path) if game_path is not None else None
        self._game_path = self._explicit_game_path
        self._time_warp_speed = None
        self._time_warp_pid = None
        self._time_warp_error = None
        self._last_status_boundary_duration = 0.0
        self._last_status_json_duration = 0.0
        self._last_status_localize_duration = 0.0
        desired_defaults = desired_feature_defaults()
        self.state = {
            'connected': False,
            'pid': None,
            'version': '1.' + preparation.VERSION,
            'status': 'disconnected',
            'scene': 'unknown',
            **desired_defaults,
            'resources': [],
            'stats': {},
            'statSupport': {},
            'elements': [],
            'boonRarity': default_boon_rarity(),
            'worldActions': {'exits': []},
            'gatheringProbabilities': {},
            'gatheringTargets': {},
            'gardenScopeToken': None,
            'facilityReason': None,
            'desiredFeatures': {key: desired_defaults[key] for key in TOGGLES},
            'activeFeatures': {**{key: False for key in TOGGLES}, 'damageMultiplier': False, 'gameSpeed': False},
            'dormantFeatures': {},
            'featureErrorPresentations': {},
            'capabilities': disconnected_capabilities(),
        }
        self._sync_recovery()
        migration_failures = migrate_legacy_root_data_dir(self.context.data_dir)
        self._legacy_desired_state_migration_failed = any(
            failure.startswith('desired-state.json:') for failure in migration_failures
        )
        self._startup_warnings = ['hades2.warning.dataMigrationFailed'] if migration_failures else []
        if self._startup_warnings:
            self.state['warnings'] = list(self._startup_warnings)
        self.preference_store = Hades2PreferenceStore(self.context.data_dir / 'desired-state.json')
        self._load_preferences()
        self.profile_service = Hades2ProfileService(self.context.data_dir / 'profiles')
        self.command_contract = Hades2CommandContract(self)
        self.reply_projection = Hades2ReplyProjection()
        self.save_workspaces = self._create_save_workspaces()
        self._retire_target_observations()

    def _load_preferences(self):
        self.preferences, self.preference_initialized = self.preference_store.load()
        self.preference_write_blocked = (
            self.preference_store.write_blocked_error is not None or self._legacy_desired_state_migration_failed
        )
        # A persisted desired profile is intentionally treated as pending on a
        # fresh backend process. If the resident Lua module already matches it,
        # replay is a no-op; if Hades itself restarted, the same profile is
        # automatically restored on the first ready connection.
        self._preference_runtime_dirty = self.preference_initialized and not self.preference_write_blocked
        self._preference_persistence_dirty = False

    def reload_preferences(self):
        # A secondary Host may have started this worker before the previous
        # owner last saved or reset its preferences. Read them before attach.
        self._load_preferences()
        self._overlay_preferences()
        return dict(self.state)

    def _create_save_workspaces(self) -> SaveEditorWorkspaceRegistry:
        # The codecs belong to editor requests, not the normal backend startup.
        def inventory(service, snapshot_id):
            from .save_workspace import Hades2SaveWorkspace

            return Hades2SaveWorkspace.inventory(service, snapshot_id)

        def open_workspace(service, **kwargs):
            from .save_workspace import Hades2SaveWorkspace

            return Hades2SaveWorkspace.open(service, game_path=self._workspace_game_path(), **kwargs)

        def stale_baseline_error():
            from .save_advanced import AdvancedMutationError

            return AdvancedMutationError(
                "Save Editor document baseline is stale; refresh before editing.", conflict=True
            )

        return SaveEditorWorkspaceRegistry(
            lambda: self.save_service,
            inventory=inventory,
            open_workspace=open_workspace,
            unavailable_error=lambda: Hades2ValueError(
                "hades2.saveEditor.error.unavailable",
                "Save Editor save management is unavailable.",
            ),
            not_open_error=lambda _identifier: Hades2ValueError(
                "hades2.saveEditor.error.notOpen",
                "Save Editor workspace is not open.",
            ),
            stale_baseline_error=stale_baseline_error,
        )

    @staticmethod
    def _default_preferences():
        return Hades2PreferenceStore.defaults()

    def _recovery_observation(self, lifetime=None):
        try:
            return self.recovery.describe() if lifetime is None else self.recovery.describe(lifetime)
        except AdapterError as error:
            return {'outcome': 'unavailable', 'presentation': error.presentation}

    def _sync_recovery(self):
        pending = self._recovery_observation()
        if pending is None:
            # Full status snapshots retain sparse-field semantics in the UI.
            # Explicit null retires a recovery notice from an earlier snapshot.
            self.state['recovery'] = None
        else:
            self.state['recovery'] = pending
            self.state['status'] = 'restart_required'

    def _verified_runtime_ready(self, observed):
        capabilities = observed.get('capabilities') if isinstance(observed, dict) else None
        if (
            self.runtime.allows_process_time_warp()
            or isinstance(capabilities, dict)
            and capabilities.get('setFeature') is True
        ):
            self.recovery.runtime_ready()
            self._sync_recovery()

    def _normalize_preferences(self, raw):
        return Hades2PreferenceStore.normalize(raw)

    @property
    def preference_dirty(self):
        return self._preference_runtime_dirty or self._preference_persistence_dirty

    @preference_dirty.setter
    def preference_dirty(self, value):
        # Existing callers/tests use this as the runtime-reconciliation flag.
        # Durable-write pending is owned separately and cannot be cleared here.
        self._preference_runtime_dirty = bool(value)

    def _require_preference_writes_available(self):
        if self._legacy_desired_state_migration_failed:
            raise PersistenceError(
                'The legacy Hades II desired-state file could not be migrated. '
                'Edits are read-only until the original file can be moved safely and the backend is restarted.'
            )

    def _persist_preferences_candidate(self, preferences):
        self._require_preference_writes_available()
        # Candidate writes happen before adopting new in-memory desired state.
        # A successful full-document write also resolves any older persistence
        # pending state carried by the current desired snapshot.
        self.preference_store.save(preferences)
        self._preference_persistence_dirty = False

    def _save_preferences(self):
        self._require_preference_writes_available()
        try:
            self.preference_store.save(self.preferences)
        except PersistenceError:
            self._preference_persistence_dirty = True
            raise
        self._preference_persistence_dirty = False

    def list_profiles(self):
        return self.profile_service.list()

    def save_profile(self, name, shortcuts=None):
        # Profiles snapshot canonical durable desired state. Runtime/public
        # projection may lag while reconciliation is pending and must never
        # overwrite that intent merely because the user saves a Profile.
        return self.profile_service.save(name, self.preferences, shortcuts)

    def delete_profile(self, name):
        return self.profile_service.delete(name)

    def load_profile(self, name):
        profile = self.profile_service.load(name)
        preferences = self._normalize_preferences(profile['desired'])
        self._persist_preferences_candidate(preferences)
        self.preferences = preferences
        self.preference_initialized = True
        self.preference_dirty = True
        try:
            try:
                observed_state = (
                    copy.deepcopy(self.observe_runtime())
                    if self.runtime.has_attachment and self.state.get('connected')
                    else None
                )
            finally:
                # Keep reconciliation's observation separate from the new
                # desired projection, including when the live read fails.
                self._overlay_preferences()
            if self.runtime.has_attachment and isinstance(observed_state, dict):
                self._replay_preferences(observed_state, force_full=True)
        except Exception as error:
            # The Profile is stored. Its shortcuts go out with the failure;
            # the live effect stays pending and is never retried here.
            error.durable_state = {'shortcuts': profile['shortcuts']}
            raise
        result = dict(self.state)
        result.update(loadedProfile=profile['name'], shortcuts=profile['shortcuts'], profiles=self.list_profiles())
        return result

    def _overlay_preferences(self):
        defaults = desired_feature_defaults()
        desired = {key: bool(self.preferences.get(key, defaults[key])) for key in TOGGLES}
        self.state['desiredFeatures'] = desired
        for key, value in desired.items():
            self.state[key] = value
        for key in MULTIPLIERS:
            self.state[key] = self.preferences.get(key, defaults[key])
        self.state['boonRarity'] = dict(self.preferences.get('boonRarity', {}))
        self.state['gatheringProbabilities'] = dict(self.preferences.get('gatheringProbabilities', {}))
        self.state['chaosGateProbability'] = self.preferences.get('chaosGateProbability')
        # Durable intent is a separate projection. Only a resident observation
        # may supply live amounts, targets, or active lock flags.
        self.state['desiredLocks'] = {
            'stats': copy.deepcopy(self.preferences.get('statLocks', {})),
            'vitals': copy.deepcopy(self.preferences.get('vitalLocks', {})),
            'resources': copy.deepcopy(self.preferences.get('resourceLocks', {})),
            'elements': copy.deepcopy(self.preferences.get('elementLocks', {})),
            'rerolls': self.preferences.get('rerollsLock'),
            'biomeTime': self.preferences.get('biomeTimerFrozen') is True,
        }
        self._project_time_warp()

    def _project_time_warp(self):
        active = self.state.get('activeFeatures')
        active = dict(active) if isinstance(active, dict) else {}
        active['gameSpeed'] = self._time_warp_speed is not None and abs(self._time_warp_speed - 1.0) > 1e-6
        self.state['activeFeatures'] = active
        support = self.state.get('featureSupport')
        support = dict(support) if isinstance(support, dict) else {}
        support['gameSpeed'] = True
        self.state['featureSupport'] = support
        # Resident feature errors arrive as raw runtime text, kept for
        # diagnostics; the frontend shows the registry presentation for each.
        # A Core-owned Time Warp failure already carries its Host presentation,
        # so no localized copy is embedded in module state.
        errors = self.state.get('featureErrors')
        errors = dict(errors) if isinstance(errors, dict) else {}
        errors.pop('gameSpeed', None)
        self.state['featureErrors'] = errors
        presentations = {
            feature: feature_error_presentation(message)
            for feature, message in errors.items()
            if isinstance(message, str) and message
        }
        if self._time_warp_error:
            presentations['gameSpeed'] = dict(self._time_warp_error)
        self.state['featureErrorPresentations'] = presentations
        diagnostics = self.state.get('runtimeDiagnostics')
        if isinstance(diagnostics, dict):
            diagnostics = dict(diagnostics)
            diagnostics['gameSpeedMethod'] = 'processTimeWarp'
            diagnostics['gameSpeedAppliedValue'] = self._time_warp_speed
            self.state['runtimeDiagnostics'] = diagnostics

    def _call_time_warp(self, method, operation):
        # Queries also enter the driver's stop/resume session. Every native
        # boundary needs the same durable ownership and outcome handling.
        pending = None
        returned = False
        try:
            pending = self.recovery.begin(self.runtime.pid, method)
            actual = operation()
            returned = True
            self.recovery.require_current(pending, self.runtime.pid)
            self.recovery.confirm(pending, {'actionOutcome': 'completed', 'gameSpeed': float(actual)})
            self.recovery.complete(pending)
        except AdapterError as caught:
            error = caught
            if pending is not None:
                try:
                    self.recovery.require_current(pending, self.runtime.pid)
                except AdapterError as stale_or_storage_error:
                    error = stale_or_storage_error
            if (
                pending is not None
                and not returned
                and error.code not in ('outcome_unknown', 'restart_required', 'restore_failed', 'recovery_failed')
                and not getattr(self.runtime, 'transport_tainted', False)
            ):
                try:
                    self.recovery.complete(pending)
                except AdapterError as storage_error:
                    error = storage_error
            self._project_runtime_error(error, project_desired=False)
            self._time_warp_error = {
                'presentation': error.presentation,
                'arguments': list(getattr(error, 'arguments', ()) or ()),
            }
            self._project_time_warp()
            raise error
        return float(actual)

    def _apply_game_speed(self, value):
        operation = (
            self.time_warp.reset if abs(float(value) - 1.0) < 1e-9 else lambda: self.time_warp.set_speed(float(value))
        )
        self._time_warp_speed = self._call_time_warp('time_warp.set_speed', operation)
        self._time_warp_pid = self.runtime.pid
        self._time_warp_error = None
        self._project_time_warp()
        return self._time_warp_speed

    def _invalidate_game_speed_observation(self):
        self._time_warp_speed = None
        self._time_warp_pid = None
        self._time_warp_error = None
        self.preference_dirty = True
        self._project_time_warp()

    def _mark_disconnected(self):
        self._invalidate_game_speed_observation()
        mark_disconnected(self.state)

    def _project_detached_runtime(self):
        self.state.update(connected=False, status='disconnected')
        self._mark_disconnected()
        self._overlay_preferences()

    def _attach_runtime(self, pid, recover_lost_attach=False):
        refusal = self._runtime_image_refusal
        if refusal is not None and refusal.pid == pid:
            try:
                observed_lifetime = ProcessLifetime(pid, self.recovery.identity_provider(pid))
            except BoundedCommandTimeoutError:
                observed_lifetime = None
            if observed_lifetime is not None and observed_lifetime.replaces(refusal):
                self._runtime_image_refusal = None
            else:
                self.state['runtimeImageRequired'] = True
                raise Hades2PresentationError(
                    'incompatible',
                    'hades2.error.unsupportedBuild',
                    (DISPLAY_NAME,),
                    diagnostic='The current Hades II process was already rejected for this runtime image.',
                )
        try:
            self.recovery.bind(pid)
            if recover_lost_attach:
                # Only a deliberate Connect can discard an unacknowledged,
                # mutation-free initial sidecar attach. Automatic retries never do.
                self.runtime.attach(pid, recover_lost_attach=True)
            else:
                self.runtime.attach(pid)
        except Exception as error:
            if self.runtime.pid is None:
                self._project_detached_runtime()
            if (
                getattr(error, 'presentation', None) == 'hades2.error.unsupportedBuild'
                and self.recovery.lifetime is not None
            ):
                self._runtime_image_refusal = ProcessLifetime(*self.recovery.lifetime)
                self.state['runtimeImageRequired'] = True
            self._sync_recovery()
            raise
        self._runtime_image_refusal = None
        self.state['runtimeImageRequired'] = False

    def _detach_runtime(self):
        detached = False
        try:
            self.runtime.detach()
            detached = True
        finally:
            # Release can complete before OS resume reports a failure. All
            # attachment cleanup callers share this authoritative projection;
            # failures before release retain the attachment for recovery.
            if detached or self.runtime.pid is None:
                self._project_detached_runtime()

    def _observe_game_speed(self):
        if not self.runtime.allows_process_time_warp():
            return
        pid = self.runtime.pid
        if self._time_warp_pid == pid and self._time_warp_speed is not None:
            return
        try:
            actual = self._call_time_warp('time_warp.current_speed', self.time_warp.current_speed)
            if pid is None or self.runtime.pid != pid:
                raise ProcessTimeWarpError(
                    'disconnected',
                    'host.timeWarp.error.disconnected',
                    diagnostic='Time Warp observation lost its verified target PID.',
                )
        except AdapterError as error:
            self.preference_dirty = True
            self._time_warp_error = {
                'presentation': error.presentation,
                'arguments': list(getattr(error, 'arguments', ()) or ()),
            }
            self._project_time_warp()
            raise
        self._time_warp_speed = float(actual)
        self._time_warp_pid = pid
        self._time_warp_error = None
        target = float(self.preferences.get('gameSpeed', 1.0))
        if abs(self._time_warp_speed - target) > 1e-6:
            self.preference_dirty = True
        self._project_time_warp()

    def _reset_preferences(self):
        preferences = self._default_preferences()
        # Durable desired intent is the primary owner. Persist the reset before
        # changing in-memory state or crossing the Lua boundary so an exit-time
        # cleanup that later returns waiting cannot resurrect enabled features
        # on the next trainer launch.
        self._persist_preferences_candidate(preferences)
        self.preferences = preferences
        # The reset is durable, not yet observed: the resident may still hold
        # every feature and lock if the teardown never runs (for example a
        # waiting boon menu). Only a confirmed replay clears reconciliation.
        self.preference_initialized = True
        self.preference_dirty = True
        self._overlay_preferences()

    def reset_desired(self):
        self._reset_preferences()
        # This command is deliberately transport-free.  If the debugger died
        # behind the host's back, report the connection loss rather than trying
        # to reattach during application termination.
        if self.state.get('connected') and not self.runtime.alive():
            self._mark_disconnected()
        self._overlay_preferences()
        return dict(self.state)

    def _adopt_runtime_preferences(self, decoded):
        if not isinstance(decoded, dict):
            return
        desired = decoded.get('desiredFeatures') if isinstance(decoded.get('desiredFeatures'), dict) else {}
        for key in TOGGLES:
            if key in desired:
                self.preferences[key] = bool(desired[key])
        for key in MULTIPLIERS:
            if key == 'gameSpeed':
                continue
            value = decoded.get(key)
            if type(value) in (int, float) and not isinstance(value, bool) and math.isfinite(value):
                self.preferences[key] = float(value)
        rarity = decoded.get('boonRarity')
        if isinstance(rarity, dict):
            self.preferences['boonRarity'] = self._normalize_preferences({'boonRarity': rarity})['boonRarity']
        gathering = decoded.get('gatheringProbabilities')
        if isinstance(gathering, dict):
            self.preferences['gatheringProbabilities'] = normalize_gathering_probabilities(gathering)
        if 'chaosGateProbability' in decoded:
            self.preferences['chaosGateProbability'] = normalize_chaos_gate_probability(decoded['chaosGateProbability'])
        locks = {}
        for key, item in (decoded.get('stats') or {}).items() if isinstance(decoded.get('stats'), dict) else []:
            if isinstance(item, dict) and item.get('locked') and type(item.get('target')) in (int, float):
                locks[key] = item['target']
        self.preferences['statLocks'] = locks
        # First attachment may find an already resident runtime whose
        # native owners are temporarily unbound. For nullable metrics, adopt
        # the resident's confirmed lock targets, not the live observations.
        resident_locks = decoded.get('residentDesiredLocks')
        resident_locks = resident_locks if isinstance(resident_locks, dict) else {}
        vital = resident_locks.get('vitalLocks')
        if not isinstance(vital, dict):
            vital = {}
            for key in ('health', 'mana', 'armor'):
                row = observed_vital_lock(key, decoded)
                if row is not None:
                    vital[key] = row
        self.preferences['vitalLocks'] = normalize_vital_locks(vital)
        self.preferences['resourceLocks'] = {
            str(item['id']): item.get('count', 0)
            for item in decoded.get('resources', [])
            if isinstance(item, dict) and item.get('locked') and isinstance(item.get('id'), str)
        }
        resources = resident_locks.get('resourceLocks')
        if isinstance(resources, dict):
            if 'Money' in resources:
                self.preferences['resourceLocks']['Money'] = resources['Money']
            else:
                self.preferences['resourceLocks'].pop('Money', None)
        elif decoded.get('moneyLocked'):
            self.preferences['resourceLocks']['Money'] = decoded.get('money', 0)
        self.preferences['rerollsLock'] = resident_locks.get(
            'rerollsLock',
            decoded.get('rerolls') if decoded.get('rerollsLocked') else None,
        )
        self.preferences['biomeTimerFrozen'] = decoded.get('biomeTimeLocked') is True
        self.preferences['elementLocks'] = {
            str(item['id']): item.get('count', 0)
            for item in decoded.get('elements', [])
            if isinstance(item, dict) and item.get('locked') and isinstance(item.get('id'), str)
        }

    def _adopt_lua_preferences(self, decoded):
        self._adopt_runtime_preferences(decoded)
        self.preference_initialized = True
        self.preference_dirty = False
        self._save_preferences()

    def _capture_command_preferences(self, command, params, decoded):
        """Capture only durable state owned by one successful runtime command."""
        if not isinstance(decoded, dict):
            return False
        params = params if isinstance(params, dict) else {}

        if command == 'set_stat':
            stat = params.get('stat')
            locked = params.get('locked')
            if not isinstance(stat, str):
                return False
            locks = dict(self.preferences.get('statLocks', {}))
            if 'locked' not in params or (locked is True and 'value' not in params):
                resident_locks = decoded.get('residentDesiredLocks', {})
                observed = resident_locks.get('statLocks', {}) if isinstance(resident_locks, dict) else {}
                target = observed.get(stat) if isinstance(observed, dict) else None
                if type(target) not in (int, float):
                    return False
                locks[stat] = target
            elif locked is True:
                target = params.get('value')
                if type(target) not in (int, float):
                    return False
                locks[stat] = target
            elif locked is False:
                locks.pop(stat, None)
            else:
                return False
            self.preferences['statLocks'] = locks
            return True

        if command in ('set_vital', 'lock_vital'):
            vital = params.get('vital')
            if vital not in ('health', 'mana', 'armor'):
                return False
            locks = dict(self.preferences.get('vitalLocks', {}))
            if command == 'set_vital' and vital not in locks:
                return False
            if command == 'lock_vital' and type(params.get('locked')) is not bool:
                return False
            if command == 'lock_vital' and not params['locked']:
                locks.pop(vital, None)
            else:
                row = observed_vital_lock(vital, decoded)
                if row is None and command == 'set_vital' and decoded.get(vital + 'Locked') is False:
                    # A pending lock still owns durable intent. Only the edited
                    # value is acknowledged while its native lock is inactive;
                    # unrelated pending targets must not be replaced by defaults.
                    actual = observed_vital_values(vital, decoded)
                    field = params.get('field')
                    if actual is not None and field in actual:
                        pending = dict(locks[vital])
                        pending[field] = actual[field]
                        row = normalize_vital_locks({vital: pending}).get(vital)
                if row is None:
                    return False
                locks[vital] = row
            self.preferences['vitalLocks'] = locks
            return True

        if command == 'set_resource':
            resource = params.get('resource')
            amount = params.get('amount')
            locks = dict(self.preferences.get('resourceLocks', {}))
            if resource not in locks or type(amount) is not int:
                return False
            locks[resource] = amount
            self.preferences['resourceLocks'] = locks
            return True

        if command == 'lock_resource':
            resource = params.get('resource')
            locked = params.get('locked')
            if not isinstance(resource, str) or not resource or type(locked) is not bool:
                return False
            locks = dict(self.preferences.get('resourceLocks', {}))
            if not locked:
                locks.pop(resource, None)
            elif resource == 'Money':
                amount = decoded.get('money')
                if type(amount) is not int:
                    return False
                locks[resource] = amount
            else:
                row = next(
                    (
                        item
                        for item in decoded.get('resources', [])
                        if isinstance(item, dict) and item.get('id') == resource
                    ),
                    None,
                )
                if not isinstance(row, dict) or type(row.get('count')) is not int:
                    return False
                locks[resource] = row['count']
            self.preferences['resourceLocks'] = locks
            return True

        if command == 'lock_biome_time':
            locked = params.get('locked')
            if type(locked) is not bool or decoded.get('biomeTimeLocked') is not locked:
                return False
            self.preferences['biomeTimerFrozen'] = locked
            return True

        if command == 'set_rerolls':
            amount = params.get('amount')
            if self.preferences.get('rerollsLock') is None or type(amount) is not int:
                return False
            self.preferences['rerollsLock'] = amount
            return True

        if command == 'lock_rerolls':
            locked = params.get('locked')
            if type(locked) is not bool:
                return False
            if not locked:
                self.preferences['rerollsLock'] = None
            else:
                amount = decoded.get('rerolls')
                if type(amount) is not int:
                    return False
                self.preferences['rerollsLock'] = amount
            return True

        if command == 'set_element':
            element = params.get('element')
            amount = params.get('amount')
            locks = dict(self.preferences.get('elementLocks', {}))
            if element not in locks or type(amount) is not int:
                return False
            locks[element] = amount
            self.preferences['elementLocks'] = locks
            return True

        if command == 'lock_element':
            element = params.get('element')
            locked = params.get('locked')
            if not isinstance(element, str) or not element or type(locked) is not bool:
                return False
            locks = dict(self.preferences.get('elementLocks', {}))
            if not locked:
                locks.pop(element, None)
            else:
                row = next(
                    (
                        item
                        for item in decoded.get('elements', [])
                        if isinstance(item, dict) and item.get('id') == element
                    ),
                    None,
                )
                if not isinstance(row, dict) or type(row.get('count')) is not int:
                    return False
                locks[element] = row['count']
            self.preferences['elementLocks'] = locks
            return True

        return False

    def set_desired(self, feature, value):
        if feature in MULTIPLIERS:
            value = float(value)
        preferences = dict(self.preferences)
        preferences[feature] = value
        if feature == 'infiniteMoney' and value is True:
            locks = dict(preferences.get('resourceLocks', {}))
            locks.pop('Money', None)
            preferences['resourceLocks'] = locks
        if feature == 'infiniteRerolls' and value is True:
            preferences['rerollsLock'] = None
        self._persist_preferences_candidate(preferences)
        self.preferences = preferences
        self.preference_initialized = True
        was_dirty = self.preference_dirty
        self._overlay_preferences()
        if feature == 'gameSpeed':
            self.preference_dirty = True
            if self.runtime.has_attachment and self.runtime.allows_process_time_warp():
                try:
                    self._apply_game_speed(value)
                    self.preference_dirty = was_dirty
                    self.state.pop('preferenceApplyError', None)
                except TransportError as error:
                    logging.warning('Desired gameSpeed stored pending reconnect: %s', error)
                    self.state['preferenceApplyError'] = str(error)
                    self._overlay_preferences()
            return dict(self.state)
        self.preference_dirty = True
        # Lua-owned desired state remains editable while detached and replays
        # when the required resident owner becomes available.
        if self.runtime.has_attachment and self.state.get('capabilities', {}).get('setFeature'):
            try:
                result = self.execute('set_feature', {'feature': feature, 'value': value})
                self.preference_dirty = was_dirty
                return result
            except ResidentConnectionError:
                # Desired intent was saved and the action receipt is known;
                # its terminal connection recovery still needs a visible reply.
                raise
            except TransportError as error:
                logging.warning('Desired feature %s stored pending reconnect: %s', feature, error)
                self.state['preferenceApplyError'] = str(error)
                self._overlay_preferences()
        return dict(self.state)

    def set_boon_rarity_desired(self, config):
        normalized = self._normalize_preferences({'boonRarity': config})['boonRarity']
        preferences = dict(self.preferences)
        preferences['boonRarity'] = normalized
        self._persist_preferences_candidate(preferences)
        self.preferences = preferences
        self.preference_initialized = True
        was_dirty = self.preference_dirty
        self.preference_dirty = True
        self._overlay_preferences()
        if self.runtime.has_attachment and (self.state.get('capabilities') or {}).get('setFeature') is True:
            result = self.execute('set_boon_rarity', dict(normalized))
            self.preference_dirty = was_dirty
            return result
        return dict(self.state)

    def set_gathering_desired(self, family, probability):
        validate_gathering_desired(family, probability)
        probabilities = dict(self.preferences.get('gatheringProbabilities', {}))
        if probability is None:
            probabilities.pop(family, None)
        else:
            probabilities[family] = float(probability)
        preferences = dict(self.preferences, gatheringProbabilities=probabilities)
        self._persist_preferences_candidate(preferences)
        self.preferences = preferences
        self.preference_initialized = True
        was_dirty = self.preference_dirty
        self.preference_dirty = True
        self._overlay_preferences()
        if self.runtime.has_attachment and (self.state.get('capabilities') or {}).get('setFeature') is True:
            result = self.execute('set_gathering_probabilities', {'probabilities': probabilities})
            self.preference_dirty = was_dirty
            return result
        return dict(self.state)

    def set_chaos_gate_desired(self, probability):
        validate_chaos_gate_probability(probability)
        probability = normalize_chaos_gate_probability(probability)
        preferences = dict(self.preferences, chaosGateProbability=probability)
        self._persist_preferences_candidate(preferences)
        self.preferences = preferences
        self.preference_initialized = True
        was_dirty = self.preference_dirty
        self.preference_dirty = True
        self._overlay_preferences()
        if self.runtime.has_attachment and (self.state.get('capabilities') or {}).get('setFeature') is True:
            result = self.execute('set_chaos_gate_probability', {'probability': probability})
            self.preference_dirty = was_dirty
            return result
        return dict(self.state)

    def _replay_preferences(self, observed_state, force_full=False):
        if not self.runtime.has_attachment:
            return dict(self.state)
        if not isinstance(observed_state, dict):
            raise TypeError('reconciliation requires a runtime observation.')
        self.recovery.guard(self.runtime.pid, 'replay_preferences')
        if self._preference_persistence_dirty:
            # Current in-memory desired is authoritative. Retry its failed
            # durable write before crossing another runtime mutation boundary.
            self._save_preferences()

        speed_target = float(self.preferences.get('gameSpeed', desired_feature_defaults()['gameSpeed']))
        self._observe_game_speed()
        speed_confirmed = self._time_warp_speed is not None and abs(self._time_warp_speed - speed_target) <= 1e-6
        if self.runtime.allows_process_time_warp() and (force_full or not speed_confirmed):
            try:
                self._apply_game_speed(speed_target)
            except TransportError as error:
                # No clock bindings is a confirmed refusal of this feature, not
                # a failure of the resident session. _call_time_warp has already
                # checked the target lifetime and projected the localized error.
                if error.code != 'time_warp_unsupported' or self.runtime.transport_tainted:
                    raise
                self.recovery.guard(self.runtime.pid, 'replay_preferences')
                speed_confirmed = False
            else:
                speed_confirmed = abs(self._time_warp_speed - speed_target) <= 1e-6

        observed = observed_state
        # The Hades reconciler selects executable actions by each resident
        # owner. Presentation status/scene are observations, never permission.
        capabilities = observed.get('capabilities')
        if not (isinstance(capabilities, dict) and capabilities.get('setFeature') is True):
            self._overlay_preferences()
            return dict(self.state)
        try:
            outcome = self.desired_reconciler.reconcile(
                self.preferences,
                observed,
                force_full=force_full,
            )
            if outcome.reply is not None:
                self._merge_resident_reply(outcome.reply)
                if outcome.reply.connection_error is not None:
                    raise outcome.reply.connection_error
                if outcome.reply.outcome_unknown:
                    raise TransportError(
                        'outcome_unknown',
                        'hades2.error.outcomeUnknownGeneric',
                        diagnostic='游戏调用结果不明，未自动重试；请检查游戏并重启。',
                    )
        except ResidentGenerationInvalidated as invalidated:
            self._mark_runtime_generation_invalidated()
            raise invalidated.original
        except TransportError as error:
            self._project_runtime_error(error, project_desired=True)
            raise

        mismatches = list(outcome.mismatches)
        if outcome.normalized_vital_locks:
            locks = dict(self.preferences.get('vitalLocks', {}))
            locks.update(outcome.normalized_vital_locks)
            self.preferences = dict(self.preferences, vitalLocks=locks)
            self._save_preferences()
        if not speed_confirmed:
            mismatches.append('feature:gameSpeed')
        if not mismatches:
            self.preference_dirty = False
            self.state.pop('preferenceApplyError', None)
        else:
            self.preference_dirty = True
            logging.warning(
                'ReplayPreferences pending mismatches=%s',
                ','.join(dict.fromkeys(mismatches)),
            )
        self._overlay_preferences()
        return dict(self.state)

    def _retire_target_observations(self):
        # A waiting connection can publish this cache before the new resident
        # has supplied any observations. Clear the old process's values
        # explicitly so both full snapshots and sparse replies retire them.
        self.state.update(
            dict.fromkeys(
                (
                    "health",
                    "maxHealth",
                    "mana",
                    "maxMana",
                    "availableMana",
                    "totalMaxMana",
                    "armor",
                    "spellCharge",
                    "spellChargeCost",
                    "biomeTime",
                    "money",
                    "rerolls",
                    "runCount",
                    "currentRunTraitsReason",
                    "chaosGateTarget",
                    "lastAction",
                    "runtimeDiagnostics",
                    "healthLock",
                    "manaLock",
                    "armorLock",
                )
            )
        )
        self.state.update(
            currentRunTraits=[],
            facilityOptions=[],
            facilityChoices=[],
            facilityReason=None,
            stats={},
            statSupport={},
            statAvailable={},
            featureSupport={},
            featureErrors={},
            featureErrorPresentations={},
            healthLocked=False,
            manaLocked=False,
            armorLocked=False,
            moneyLocked=False,
            rerollsLocked=False,
            biomeTimeLocked=False,
        )
        for key in (*ACTION_RESULT_FIELDS, "residentDesiredLocks", "runtimeOutcomeUnknown", "error"):
            self.state.pop(key, None)
        # Row identity and names are catalog data. A count is absent until the
        # new process reports it. Durable lock targets remain in desiredLocks.
        for key in ("resources", "elements"):
            self.state[key] = [dict(row, count=None, locked=False) for row in self.state[key]]
        self._overlay_preferences()

    @staticmethod
    def _locate_target():
        try:
            return locate_target(MODULE_MANIFEST, timeout=PROCESS_QUERY_TIMEOUT_SECONDS)
        except AmbiguousTargetError as error:
            raise Hades2RuntimeError(
                'hades2.error.multipleProcesses',
                f'检测到多个 {DISPLAY_NAME} 进程，请保留一个。',
                (DISPLAY_NAME,),
            ) from error
        except BoundedCommandTimeoutError as error:
            program = error.argv[0] if error.argv else 'subprocess'
            raise Hades2RuntimeError(
                'hades2.error.timeout',
                str(error),
                (program, f'{error.budget:g}'),
            ) from error
        except (OSError, subprocess.CalledProcessError) as error:
            if isinstance(error, subprocess.CalledProcessError):
                code = str(error.returncode)
                raw = error.stderr if error.stderr is not None else error.stdout
                text = raw.decode('utf-8', errors='replace') if isinstance(raw, bytes) else (raw or '')
                detail = text.strip() or f'exit {error.returncode}'
            else:
                code = str(getattr(error, 'errno', None) or 'error')
                detail = str(error).strip() or type(error).__name__
            raise Hades2RuntimeError(
                'hades2.error.processQueryFailed',
                f'查询 {DISPLAY_NAME} 进程失败（{code}）：{detail}',
                (DISPLAY_NAME, code, detail),
            ) from error

    def observe_status(self):
        """Read process presence, cached observations and recovery without a resident call."""
        located = self._locate_target()
        pid = located.pid if located is not None else None
        identity = None
        if pid is not None:
            try:
                identity = self.recovery.identity_provider(pid)
            except BoundedCommandTimeoutError:
                pass
        lifetime = ProcessLifetime(pid, identity) if pid is not None else None
        cached_lifetime = self.recovery.lifetime
        if (
            lifetime is not None
            and cached_lifetime is not None
            and lifetime.same(ProcessLifetime(*cached_lifetime))
            and pid == self.state.get('pid')
        ):
            state = {
                key: value for key, value in self.state.items() if key not in (*ACTION_RESULT_FIELDS, 'lastAction')
            }
        else:
            state = {
                'pid': pid,
                'connected': False,
                'scene': 'unknown',
                'status': 'not_running' if pid is None else 'disconnected',
                'capabilities': disconnected_capabilities(),
                'hasCurrentRuntimeObservations': False,
            }
        pending = self._recovery_observation(lifetime)
        if pending is not None and pending.get('pid', pid) == pid:
            state['recovery'] = {key: value for key, value in pending.items() if key != 'receipt'}
            state['status'] = 'restart_required'
        else:
            state['recovery'] = None
        refusal = self._runtime_image_refusal
        state['runtimeImageRequired'] = (
            refusal is not None and lifetime is not None and pid == refusal.pid and not lifetime.replaces(refusal)
        )
        return state

    def scan(self, *, schedule_prewarm=False):
        located = self._locate_target()
        pid = located.pid if located is not None else None
        running_bundle = located.bundle_path if located is not None else None
        try:
            install_bundle = (
                running_bundle if running_bundle is not None else preparation.resolve_paths(query_running=False)[0]
            )
            identity = preparation.compatibility(strict=False, game_path=install_bundle)
            previous_game_path = self._game_path
            game_dir = identity.get('game')
            if isinstance(game_dir, str) and game_dir:
                self._game_path = Path(game_dir)
            elif running_bundle is not None:
                self._game_path = running_bundle
            if self._game_path is not None:
                if previous_game_path is not None and self._game_path != previous_game_path:
                    localization.invalidate_display_names()
                set_game_path = getattr(self.runtime, 'set_game_path', None)
                if callable(set_game_path):
                    set_game_path(self._game_path)
            version = str(identity['version'])
            self.state.update(
                version=version if version.startswith('1.') else '1.' + version,
                warnings=list(dict.fromkeys([*self._startup_warnings, *identity.get('warnings', [])])),
                warningArguments=dict(identity.get('warningArguments', {})),
                steamBuild=identity['steam_build'],
            )
        except Exception as error:
            self.state['status'] = (
                'not_installed' if getattr(error, 'code', None) == 'not_installed' else 'incompatible'
            )
            raise

        previous_pid = self.state.get('pid')
        attached_pid = self.runtime.pid or getattr(self.runtime, 'pending_resume_pid', None)
        cleanup_pending = getattr(self.runtime, 'cleanup_pending', False)
        attachment_lost = (
            not cleanup_pending
            and self.runtime.pid is not None
            and (pid != self.runtime.pid or not self.runtime.alive())
        )
        if cleanup_pending or attachment_lost:
            same_process = pid is not None and attached_pid is not None and pid == attached_pid
            if attachment_lost or not same_process:
                clear_active(self.state, preserve_desired=True)
            self._detach_runtime()
        elif previous_pid is not None and pid != previous_pid:
            clear_active(self.state, preserve_desired=True)
            self.state['connected'] = False
        observed_pid = previous_pid or attached_pid
        if attachment_lost or (observed_pid is not None and pid != observed_pid):
            # A failed detach still owns the old PID and never reaches here.
            # A confirmed dead attachment also retires its values when the OS
            # has already reused the numeric PID for a replacement.
            self._retire_target_observations()
        self.state['pid'] = pid
        refusal = self._runtime_image_refusal
        if refusal is not None:
            if pid is not None and pid != refusal.pid:
                self._runtime_image_refusal = None
            elif pid == refusal.pid:
                try:
                    observed_lifetime = ProcessLifetime(pid, self.recovery.identity_provider(pid))
                except BoundedCommandTimeoutError:
                    pass
                else:
                    if observed_lifetime.replaces(refusal):
                        self._runtime_image_refusal = None
        self.state['runtimeImageRequired'] = (
            self._runtime_image_refusal is not None and pid == self._runtime_image_refusal.pid
        )
        if attachment_lost or pid != previous_pid:
            self.runtime.invalidate_generation()
            self._invalidate_game_speed_observation()
        if not pid:
            self.state['status'] = 'not_running'
        elif not self.state['connected']:
            self.state['status'] = 'disconnected'
        if not self.state['connected']:
            self.state['scene'] = 'unknown'
            self.state['capabilities'] = disconnected_capabilities()
        self._sync_recovery()
        if schedule_prewarm and not self.state['connected'] and self.state['status'] != 'restart_required':
            prewarm = getattr(self.runtime, 'prewarm', None)
            if prewarm is not None:
                prewarm(pid, located.executable_path if located is not None else None)
        return dict(self.state)

    def connect(self, probe_runtime=True, recover_lost_attach=False):
        self._last_status_boundary_duration = 0.0
        self._last_status_json_duration = 0.0
        self._last_status_localize_duration = 0.0
        started = time.monotonic()
        profile = {}
        attach_profile = {}
        outcome = 'ok'
        try:
            phase = time.monotonic()
            self.scan()
            profile['scan'] = time.monotonic() - phase
            if not self.state['pid']:
                raise TransportError(
                    'not_running',
                    'hades2.error.gameNotRunning',
                    arguments=(DISPLAY_NAME,),
                    diagnostic=f'请先启动 {DISPLAY_NAME} 并进入存档。',
                )
            # A reconnect invalidates the prior native helper observation.
            # Resident-session attach separately owns Lua generation/bootstrap.
            self._invalidate_game_speed_observation()
            phase = time.monotonic()
            try:
                self._attach_runtime(self.state['pid'], recover_lost_attach=recover_lost_attach)
            finally:
                profile['attachTotal'] = time.monotonic() - phase
                attach_profile = self.runtime.last_attach_profile
            self.state.update(connected=True, catalogGeneration=None)
            if not probe_runtime:
                outcome = 'deferred'
                clear_active(self.state, preserve_desired=True)
                self.state.update(connected=True, pid=self.runtime.pid, status='waiting', scene='loading')
                self._overlay_preferences()
                return dict(self.state)
            phase = time.monotonic()
            try:
                result = self.execute('status', {})
            except TransportError as e:
                message = str(e)
                bootstrap_waiting = e.code == 'lua_error' and any(
                    marker in message
                    for marker in (
                        'Unsupported game runtime: missing table SessionState',
                        'Unsupported game runtime: missing table GameState',
                        'Unsupported game runtime: missing UpdateTimers',
                    )
                )
                if e.code == 'waiting' or bootstrap_waiting:
                    outcome = 'waiting'
                    self.state['status'] = 'waiting'
                    if bootstrap_waiting:
                        self.state['scene'] = 'loading'
                    result = dict(self.state)
                else:
                    outcome = e.code
                    self._detach_runtime()
                    raise
            profile['firstStatusTotal'] = time.monotonic() - phase
            return result
        except Exception as exc:
            outcome = getattr(exc, 'code', type(exc).__name__)
            raise
        finally:
            profile['total'] = time.monotonic() - started
            logging.info(
                'ConnectProfile outcome=%s total=%.0fms scan=%.0fms attachTotal=%.0fms '
                'createTarget=%.0fms attachProcess=%.0fms identity=%.0fms symbols=%.0fms resume=%.0fms '
                'firstStatusTotal=%.0fms firstLuaBoundary=%.0fms jsonDecode=%.0fms catalogLocalization=%.0fms',
                outcome,
                profile['total'] * 1000,
                profile.get('scan', 0.0) * 1000,
                profile.get('attachTotal', 0.0) * 1000,
                attach_profile.get('createTarget', 0.0) * 1000,
                attach_profile.get('attachProcess', 0.0) * 1000,
                attach_profile.get('identity', 0.0) * 1000,
                attach_profile.get('symbols', 0.0) * 1000,
                attach_profile.get('resume', 0.0) * 1000,
                profile.get('firstStatusTotal', 0.0) * 1000,
                self._last_status_boundary_duration * 1000,
                self._last_status_json_duration * 1000,
                self._last_status_localize_duration * 1000,
            )

    def catalog(self, generation):
        if not self.state.get('connected') or self.runtime.transport_tainted:
            return {}
        snapshot = self.runtime.catalog(generation)
        return dict(snapshot, pid=self.runtime.pid) if snapshot is not None else {}

    def _mark_runtime_generation_invalidated(self):
        self.state['catalogGeneration'] = None
        self._invalidate_game_speed_observation()
        self.preference_dirty = True
        clear_active(self.state, preserve_desired=True)
        self.state.update(connected=True, pid=self.runtime.pid, status='waiting', scene='loading')
        self._overlay_preferences()

    def _invalidate_runtime_generation(self):
        self.runtime.invalidate_generation()
        self._mark_runtime_generation_invalidated()

    def runtime_reset(self):
        if not self.runtime.alive() or not self.state.get('connected'):
            return dict(self.state)
        self._invalidate_runtime_generation()
        logging.info('Lua runtime generation invalidated from run-log lifecycle signal')
        return dict(self.state)

    def observe_runtime(self):
        """Refresh runtime observation without Host adoption/replay/persistence.

        Resident status may still run synchronize() maintenance. The returned
        state intentionally excludes durable desired-state projection.
        """
        return self._execute_runtime(
            'status',
            {},
            host_observation_only=True,
        )

    def execute(self, command, params):
        return self._execute_runtime(
            command,
            params,
            host_observation_only=False,
        )

    def _merge_resident_reply(self, reply):
        # Resident replies are full observations with explicit nulls for absent
        # runtime values. Only expensive catalogs may be omitted. Profile/Save
        # command patches bypass this seam and retain Swift's absence semantics.
        decoded = dict(reply.payload) if isinstance(reply.payload, dict) else {}
        for key in ACTION_RESULT_FIELDS:
            self.state.pop(key, None)
        if reply.observation_error is not None:
            # Keep the previous observation and publish only the confirmed action fields.
            self.state.update({key: decoded[key] for key in (*ACTION_RESULT_FIELDS, 'lastAction') if key in decoded})
            return decoded
        prior_warnings = self.state.get('warnings') if isinstance(self.state.get('warnings'), list) else []
        catalog_warnings = decoded.get('warnings') if isinstance(decoded.get('warnings'), list) else []
        if prior_warnings or catalog_warnings:
            decoded['warnings'] = list(dict.fromkeys([*prior_warnings, *catalog_warnings]))
            prior_arguments = self.state.get('warningArguments')
            catalog_arguments = decoded.get('warningArguments')
            decoded['warningArguments'] = {
                **(prior_arguments if isinstance(prior_arguments, dict) else {}),
                **(catalog_arguments if isinstance(catalog_arguments, dict) else {}),
            }
        capabilities = decoded.get('capabilities')
        if not isinstance(capabilities, dict):
            capabilities = {}
        # A connected resident is authoritative about its own capabilities.
        # Never inject disconnected=False defaults into an attached runtime:
        # those synthetic negatives make an omitted/older fixture look as if
        # the native owner explicitly refused replay.
        capabilities = dict(capabilities)
        capabilities['hotBackup'] = True
        capabilities['hotRestore'] = False
        decoded['capabilities'] = capabilities
        self.state.update(
            decoded, connected=True, pid=self.runtime.pid, catalogGeneration=self.runtime.catalog_generation
        )
        self.state.pop('error', None)
        return decoded

    def _project_runtime_error(self, error, project_desired):
        if isinstance(error, ResidentConnectionError):
            self._mark_disconnected()
            self.state['status'] = 'restart_required'
        elif error.code == 'waiting':
            self.state['status'] = 'waiting'
        elif error.code == 'disconnected':
            self.state.update(status='disconnected')
            self._mark_disconnected()
        elif error.code in ('restart_required', 'outcome_unknown', 'restore_failed', 'recovery_failed'):
            self.state['status'] = 'restart_required'
        self._sync_recovery()
        if project_desired:
            self._overlay_preferences()

    def _execute_runtime(
        self,
        command,
        params,
        host_observation_only=False,
    ):
        # Host projection/persistence remains Adapter-owned. The resident session
        # owns the debugger/Lua transaction, generation, bootstrap, handoff and trust.
        if host_observation_only and command != 'status':
            raise Hades2ValueError('hades2.error.runtimeObservationOnly', 'runtime observation 仅允许 status。')
        project_desired = not host_observation_only
        try:
            if self.runtime.pid is not None:
                self.recovery.guard(self.runtime.pid, command)
        except AdapterError as error:
            self._project_runtime_error(error, project_desired)
            raise
        connection_error = getattr(self.runtime, 'connection_error', None)
        if connection_error is not None:
            self._project_runtime_error(connection_error, project_desired)
            raise connection_error
        teardown = not host_observation_only and command in ('disable_all', 'cleanup')
        teardown_persistence_error = None
        if teardown:
            try:
                self._reset_preferences()
            except PersistenceError as error:
                teardown_persistence_error = error
                logging.warning('Durable teardown reset failed; continuing runtime cleanup: %s', error)
        runtime_params = dict(params or {})
        if teardown:
            runtime_alive = self.runtime.alive()
            if command == 'disable_all' and 'attachedPid' in runtime_params:
                # Quit owns the existing debugger attachment. Losing it after
                # reset_desired must never trigger discovery and a new attach.
                attached_pid = runtime_params.pop('attachedPid')
                if type(attached_pid) is not int or self.runtime.pid != attached_pid or not runtime_alive:
                    raise AdapterError('disconnected', 'hades2.error.notConnected')
            if not runtime_alive:
                # An explicit Disable All can clear resident hooks after a
                # manual detach. The normal attach path verifies the target.
                self.scan()
                if not self.state.get('pid'):
                    clear_active(self.state)
                    self.state.update(connected=False, status='not_running')
                    if teardown_persistence_error is not None:
                        raise teardown_persistence_error
                    return dict(self.state)
                self._attach_runtime(self.state['pid'])
                self.state['connected'] = True
        teardown_speed_error = None
        if teardown:
            try:
                self._apply_game_speed(1.0)
            except TransportError as error:
                teardown_speed_error = error
                logging.warning('Time Warp teardown failed; continuing Lua cleanup: %s', error)
        reply = None
        try:
            if command == 'status':
                self._last_status_boundary_duration = 0.0
                self._last_status_json_duration = 0.0
                self._last_status_localize_duration = 0.0
            try:
                if command == 'status':
                    if host_observation_only:
                        reply = self.runtime.observe_status(runtime_params)
                    else:
                        reply = self.runtime.status(runtime_params)
                else:
                    reply = self.runtime.mutate(command, runtime_params)
            except ResidentGenerationInvalidated as invalidated:
                self._mark_runtime_generation_invalidated()
                raise invalidated.original
            if reply.generation_reset:
                # The session has already re-bootstraped the new generation.
                # Adapter only projects that lifecycle evidence into desired/observed state.
                self._mark_runtime_generation_invalidated()
            raw_decoded = reply.payload if isinstance(reply.payload, dict) else {}
            if command == 'status':
                self._last_status_boundary_duration = reply.metrics.boundary_duration
                self._last_status_json_duration = reply.metrics.json_duration
                self._last_status_localize_duration = reply.metrics.localize_duration
            asynchronous_unknown = reply.outcome_unknown
            decoded = self._merge_resident_reply(reply)
            log_world_action_target_diagnostics(command, raw_decoded)
            if (
                not asynchronous_unknown
                and reply.observation_error is None
                and not host_observation_only
                and not self.preference_initialized
                and not self.preference_write_blocked
            ):
                self._adopt_lua_preferences(raw_decoded)
            # Runtime observation skips durable Hades desired-state projection,
            # but Core-owned Process Time Warp remains observable Host state.
            if host_observation_only:
                self._project_time_warp()
            # Session trust is already tainted before this evidence reaches Adapter.
            if asynchronous_unknown:
                raise TransportError(
                    'outcome_unknown',
                    'hades2.error.outcomeUnknownGeneric',
                    diagnostic='游戏调用结果不明，未自动重试；请检查游戏并重启。',
                )
            if (
                not host_observation_only
                and command != 'status'
                and command not in _PREPERSISTED_RUNTIME_COMMANDS
                and (
                    reply.observation_error is None
                    or raw_decoded.get('applied') is True
                    and raw_decoded.get('duplicate') is False
                )
            ):
                if teardown_persistence_error is None and self._capture_command_preferences(
                    command, runtime_params, raw_decoded
                ):
                    self._save_preferences()
            if reply.connection_error is not None:
                raise reply.connection_error
            if reply.observation_error is not None:
                raise ResidentSessionError(
                    'action_observation_failed',
                    'hades2.error.actionObservationFailed',
                    reply.metrics,
                    diagnostic=reply.observation_error,
                )
            if command == 'status':
                self._verified_runtime_ready(decoded)
            self._observe_game_speed()
            if not host_observation_only and command == 'status' and self.preference_dirty:
                # Reconcile from this resident observation, not from the
                # public state overlaid with optimistic durable preferences.
                # Otherwise a still-dormant lock can look confirmed and skip
                # its native lock_* command when the owner becomes available.
                return self._replay_preferences(copy.deepcopy(decoded))
            if project_desired:
                self._overlay_preferences()
            self._sync_recovery()
            if teardown_speed_error is not None:
                raise teardown_speed_error
            if teardown_persistence_error is not None:
                raise teardown_persistence_error
            reward_context = f" reward={runtime_params.get('reward')}" if command == 'spawn_reward' else ''
            logging.info(
                'Lua %s%s %.0fms scene=%s desired=%s active=%s featureErrors=%s diagnostics=%s',
                command,
                reward_context,
                reply.metrics.boundary_duration * 1000,
                self.state.get('scene'),
                self.state.get('desiredFeatures'),
                self.state.get('activeFeatures'),
                self.state.get('featureErrors'),
                self.state.get('runtimeDiagnostics'),
            )
            return dict(self.state)
        except TransportError as e:
            if command == 'status' and isinstance(e, ResidentSessionError):
                self._last_status_boundary_duration = e.metrics.boundary_duration
                self._last_status_json_duration = e.metrics.json_duration
                self._last_status_localize_duration = e.metrics.localize_duration
            self._project_runtime_error(e, project_desired)
            raise
        except PersistenceError as error:
            connection_error = getattr(reply, 'connection_error', None)
            if connection_error is None:
                raise
            # The confirmed edit stays in memory with persistence pending. A
            # secondary disk failure must not hide the terminal game recovery
            # requirement or leave controls enabled after an accepted receipt.
            logging.warning('Known resident result has pending persistence after ACK loss: %s', error)
            self._project_runtime_error(connection_error, project_desired)
            raise connection_error from error

    def disconnect(self):
        # Manual disconnect is a debugger detach only. The trainer Lua module
        # stays resident in the same game process, so desired features/locks
        # continue running and can be inspected again after reconnect.
        if (
            getattr(self.runtime, 'pid', None) is not None
            or self.runtime.alive()
            or getattr(self.runtime, 'cleanup_pending', False)
            or getattr(self.runtime, 'pending_resume_pid', None) is not None
        ):
            self._detach_runtime()
        else:
            self._project_detached_runtime()
        return dict(self.state)

    def _workspace_game_path(self) -> Path:
        if self._explicit_game_path is not None:
            return self._explicit_game_path
        if self._game_path is not None and self._game_path.exists():
            return self._game_path
        game, _exe, _steam = preparation.resolve_paths(query_running=False)
        return game

    def _require_save_workspace(self, identifier):
        return self.save_workspaces.require(identifier)

    def validate_save_workspace(self, identifier):
        return self.save_workspaces.require(identifier)

    def save_editor_inventory(self, params):
        return self.save_workspaces.inventory(params)

    def open_save_editor(self, params=None):
        return self.save_workspaces.open(params)

    def close_save_editor(self, params):
        return self.save_workspaces.close(params)

    def set_save_editor_target(self, params):
        return self.save_workspaces.target(params, require_baseline="baselineGeneration" in params)

    def query_save_editor(self, params):
        query = {key: value for key, value in params.items() if key != "workspaceId"}
        return self._require_save_workspace(params["workspaceId"]).query(**query)

    def detail_save_editor(self, params):
        return self._require_save_workspace(params["workspaceId"]).investigate(params["entryId"], params["language"])

    def stage_save_editor(self, params):
        return self._require_save_workspace(params["workspaceId"]).stage(
            params["entryId"],
            params["operation"],
            params.get("value"),
            language=params["language"],
        )

    def unstage_save_editor(self, params):
        return self._require_save_workspace(params["workspaceId"]).unstage(
            params["entryId"], language=params["language"]
        )

    def review_save_editor(self, params):
        return self._require_save_workspace(params["workspaceId"]).review(language=params["language"])

    def cancel_save_editor(self, params):
        return self._require_save_workspace(params["workspaceId"]).cancel(language=params["language"])

    def apply_save_editor(self, params):
        return self._require_save_workspace(params["workspaceId"]).apply(
            params["draftEntryIds"], allow_running=params["allowRunning"]
        )

    def state_for_error(self) -> Optional[dict[str, Any]]:
        if self._observation_failed:
            self._observation_failed = False
            # A failed read-only probe cannot certify the live snapshot or
            # publish a receipt left over from a previous operation.
            return None
        return ScopedReply(self.state, reply_target(self.state, fallback="observation"))

    def install_path(self) -> Path:
        resolved = getattr(self, '_game_path', None)
        if isinstance(resolved, Path) and resolved.exists():
            return resolved
        game, _exe, _steam = preparation.resolve_paths()
        self._game_path = game
        return game

    def save_provider_context(self) -> SaveProviderContext:
        return SaveProviderContext(self.context.module_dir, game_path=self.install_path())

    def reply_replayed(self):
        self.reply_projection.invalidate()

    def dispatch(self, command, params, request_id):
        self._observation_failed = False
        try:
            reply = self.command_contract.dispatch(command, params, request_id)
        except Exception:
            self._observation_failed = command == 'observe_status'
            # Core may publish the complete error state. A later success must
            # reconstruct the Host rather than diff against an older reply.
            self.reply_projection.invalidate()
            raise
        return self.reply_projection.publish(reply, self.command_contract.reply_kind(command))

    def close(self):
        self.save_workspaces.clear()
        try:
            self.disconnect()
        except Exception:
            logging.exception('Graceful %s cleanup failed; attempting debugger detach.', DISPLAY_NAME)
        finally:
            self.runtime.close()
