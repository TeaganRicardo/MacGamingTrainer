"""Dead Cells backend.

The module cannot connect to the game yet (its model is offline-only), so the
backend never reports a game value. It keeps the player's desired settings
(Infinite Health and Game Speed) for its lifetime, saves them in profiles and
runs the diagnostics.
"""

import json
import math
from pathlib import Path

from core.adapter import AdapterError, GameAdapter
from core.diagnostics import DiagnosticReportBuilder
from core.persistence import ProfileStore, utc_iso_timestamp
from core.reply_target import ScopedReply

from .cheats import DEAD_CELLS_CHEAT_CATALOG

_PROFILE_SCHEMA_VERSION = 1
GAME_SPEED_MIN = 0.0
GAME_SPEED_MAX = 10.0
DESIRED_DEFAULTS = {'infiniteHealth': False, 'gameSpeed': 1.0}


def _invalid_value():
    return AdapterError('invalid_value', 'deadcells.error.invalidValue')


def desired_value(feature, value):
    """Return the stored form of one desired setting, or raise for a bad value."""
    if feature == 'infiniteHealth':
        if type(value) is not bool:
            raise _invalid_value()
        return value
    if feature == 'gameSpeed':
        if type(value) not in (int, float) or not math.isfinite(value):
            raise _invalid_value()
        if not GAME_SPEED_MIN <= value <= GAME_SPEED_MAX:
            raise AdapterError('invalid_value', 'deadcells.error.gameSpeedRange')
        return float(value)
    raise _invalid_value()


def _normalize_profile_features(payload, _version):
    if not isinstance(payload, dict) or set(payload) != set(DESIRED_DEFAULTS):
        raise ValueError('Profile features must name exactly the desired settings')
    try:
        return {feature: desired_value(feature, payload[feature]) for feature in DESIRED_DEFAULTS}
    except AdapterError as error:
        raise ValueError('Profile feature value is invalid') from error


def _read_failed(_reason=None, error=None):
    diagnostic = str(error) if error is not None else None
    return AdapterError('profile_read_failed', 'deadcells.error.profileReadFailed', diagnostic=diagnostic)


def _profile_not_found(_name):
    return AdapterError('profile_not_found', 'deadcells.error.profileNotFound')


class DeadCellsAdapter(GameAdapter):
    def __init__(self, context):
        super().__init__(context)
        self.desired = dict(DESIRED_DEFAULTS)
        self.profiles = ProfileStore(
            context.data_dir / 'profiles',
            schema_version=_PROFILE_SCHEMA_VERSION,
            compatibility_floor=1,
            payload_key='features',
            normalize_payload=_normalize_profile_features,
            prepare_save_payload=lambda payload: _normalize_profile_features(payload, _PROFILE_SCHEMA_VERSION),
            game_id=context.game_id,
            slug_length=None,
            serialize=lambda document: json.dumps(document, ensure_ascii=False, allow_nan=False),
            timestamp=utc_iso_timestamp,
            quarantine_corrupt=False,
            create_root_dir=False,
            include_shortcuts_in_list=True,
            invalid_name_error=lambda *_args: AdapterError('profile_invalid', 'deadcells.error.profileInvalid'),
            corrupt_error=_read_failed,
            not_found_error=_profile_not_found,
            delete_not_found_error=_profile_not_found,
            newer_schema_error=lambda *_args: AdapterError(
                'profile_unsupported_schema', 'deadcells.error.profileNewerFormat'
            ),
            older_schema_error=lambda _found, _supported: _read_failed('older_schema'),
            invalid_payload_input_error=lambda _reason: _invalid_value(),
            list_error=lambda error: _read_failed('list_failed', error),
            write_error=lambda error: AdapterError(
                'profile_write_failed', 'deadcells.error.profileWriteFailed', diagnostic=str(error)
            ),
        )

    def _state_payload(self, **extra):
        return ScopedReply({'connected': False, 'desired': dict(self.desired), **extra}, {'kind': 'observation'})

    def dispatch(self, command, params, request_id):
        if command == 'status':
            return self._state_payload()
        if command == 'set_desired':
            feature = params.get('feature')
            if feature not in DESIRED_DEFAULTS:
                raise _invalid_value()
            self.desired[feature] = desired_value(feature, params.get('value'))
            return self._state_payload()
        if command == 'disable_all':
            self.desired = dict(DESIRED_DEFAULTS)
            return self._state_payload()
        if command == 'list_profiles':
            return {'profiles': self.profiles.list()}
        if command == 'save_profile':
            return {'profiles': self.profiles.save(params.get('name'), dict(self.desired), params.get('shortcuts'))}
        if command == 'load_profile':
            record = self.profiles.load(params.get('name'))
            self.desired = dict(record['features'])
            shortcuts = record['shortcuts']
            if isinstance(shortcuts, dict):
                # Saved profiles may name a shortcut by an alias the catalog has since renamed.
                shortcuts = DEAD_CELLS_CHEAT_CATALOG.migrate_shortcut_payload(shortcuts)
            return self._state_payload(shortcuts=shortcuts, profiles=self.profiles.list())
        if command == 'delete_profile':
            _name, profiles = self.profiles.delete(params.get('name'))
            return {'profiles': profiles}
        if command == 'export_workshop':
            return self._export_workshop(params)
        if command == 'diagnostics':
            report = DiagnosticReportBuilder()
            report.add(
                'backend_session', 'deadcells.diagnostics.session.name', True, 'deadcells.diagnostics.session.detail'
            )
            report.add(
                'game_connection',
                'deadcells.diagnostics.connection.name',
                False,
                'deadcells.status.connectionUnavailable',
                status='warning',
            )
            report.add(
                'profile_store',
                'deadcells.diagnostics.profileStore.name',
                True,
                'deadcells.diagnostics.profileStore.detail',
                detail_arguments=[str(len(self.profiles.list()))],
            )
            return self._state_payload(diagnostics=report.build(include_counts=False, state=self._state_payload()))
        raise AdapterError('invalid_command', 'deadcells.error.invalidCommand')

    @staticmethod
    def _export_workshop(params):
        from .workshop import WorkshopError, export

        source, destination, health = (params.get(key) for key in ('source', 'destination', 'health'))
        if not isinstance(source, str) or not isinstance(destination, str) or type(health) not in (int, float):
            raise _invalid_value()
        try:
            return export(Path(source), Path(destination), {'health': health})
        except (WorkshopError, OSError) as error:
            raise AdapterError(
                'workshop_export_failed', 'deadcells.workshop.exportFailed', diagnostic=str(error)
            ) from error

    def close(self):
        """Nothing to release: the backend holds no game or file handle."""
