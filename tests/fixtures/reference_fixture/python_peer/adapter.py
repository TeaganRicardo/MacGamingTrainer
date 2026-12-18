import json
from core.adapter import AdapterError, GameAdapter
from core.diagnostics import DiagnosticReportBuilder
from core.persistence import ProfileStore, utc_iso_timestamp
from core.reply_target import ScopedReply
from core.save_editor import CatalogSaveWorkspace

from .cheats import GOLD, GOLD_BOUNDS, REFERENCE_FIXTURE_CHEAT_CATALOG, SAMPLE_FEATURE
from .save_editor import SAVE_EDITOR_SPEC

_PROFILE_SCHEMA_VERSION = 1


def _invalid_name(*_args):
    return AdapterError('profile_invalid', 'referenceFixture.error.profileInvalid')


def _newer_format(*_args):
    return AdapterError('profile_unsupported_schema', 'referenceFixture.error.profileNewerFormat')


def _read_failed(_reason=None, error=None):
    diagnostic = str(error) if error is not None else None
    return AdapterError('profile_read_failed', 'referenceFixture.error.profileReadFailed', diagnostic=diagnostic)


def _write_failed(error):
    return AdapterError('profile_write_failed', 'referenceFixture.error.profileWriteFailed', diagnostic=str(error))


def _normalize_profile_features(payload, _version):
    if not isinstance(payload, dict):
        raise ValueError('Profile payload must be an object')
    enabled = payload.get('enabled', SAMPLE_FEATURE.default_value)
    if type(enabled) is not bool:
        raise ValueError('Profile enabled flag must be a boolean')
    return {'enabled': enabled}


class ReferenceFixtureAdapter(GameAdapter):
    def __init__(self, context):
        super().__init__(context)
        self.connected = False
        self.gold = GOLD.default_value
        self.enabled = SAMPLE_FEATURE.default_value
        self.save_workspaces = CatalogSaveWorkspace.registry(lambda: self.save_service, SAVE_EDITOR_SPEC)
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
            invalid_name_error=_invalid_name,
            corrupt_error=_read_failed,
            not_found_error=lambda _name: AdapterError('profile_not_found', 'referenceFixture.error.profileNotFound'),
            delete_not_found_error=lambda _name: AdapterError(
                'profile_not_found', 'referenceFixture.error.profileNotFound'
            ),
            newer_schema_error=_newer_format,
            older_schema_error=lambda _found, _supported: _read_failed('older_schema'),
            invalid_payload_input_error=lambda _reason: AdapterError(
                'invalid_value', 'referenceFixture.error.invalidValue'
            ),
            list_error=lambda error: _read_failed('list_failed', error),
            write_error=_write_failed,
        )

    def _state_payload(self, **extra):
        state = {'connected': self.connected, 'enabled': self.enabled, **extra}
        if self.connected:
            state['gold'] = self.gold
        return ScopedReply(state, {'kind': 'observation'})

    def dispatch(self, command, params, request_id):
        if command.startswith('save_editor_'):
            return self.dispatch_save_editor(command, params)
        if command == 'status':
            return self._state_payload()
        if command == 'connect':
            self.connected = True
            return self._state_payload()
        if command == 'disconnect':
            self.connected = False
            return self._state_payload()
        if command == GOLD.action.command:
            if not self.connected:
                raise AdapterError('not_connected', 'referenceFixture.error.notConnected')
            value = params.get(GOLD.action.value_param)
            if type(value) is not int or not GOLD_BOUNDS[0] <= value <= GOLD_BOUNDS[1]:
                raise AdapterError(
                    'invalid_value', 'referenceFixture.error.goldRange', arguments=list(map(str, GOLD_BOUNDS))
                )
            self.gold = value
            return self._state_payload()
        if command == SAMPLE_FEATURE.action.command:
            self.enabled = bool(params.get(SAMPLE_FEATURE.action.value_param, SAMPLE_FEATURE.default_value))
            return self._state_payload()
        if command == 'disable_all':
            self.enabled = False
            return self._state_payload()
        if command == 'list_profiles':
            return {'profiles': self.profiles.list()}
        if command == 'save_profile':
            profiles = self.profiles.save(
                params.get('name'),
                {'enabled': self.enabled},
                params.get('shortcuts'),
            )
            return {'profiles': profiles}
        if command == 'load_profile':
            record = self.profiles.load(params.get('name'))
            self.enabled = bool(record['features'].get('enabled', SAMPLE_FEATURE.default_value))
            shortcuts = record['shortcuts']
            if isinstance(shortcuts, dict):
                # Saved profiles may name a shortcut by an alias the catalog has since renamed.
                shortcuts = REFERENCE_FIXTURE_CHEAT_CATALOG.migrate_shortcut_payload(shortcuts)
            return self._state_payload(shortcuts=shortcuts, profiles=self.profiles.list())
        if command == 'delete_profile':
            _name, profiles = self.profiles.delete(params.get('name'))
            return {'profiles': profiles}
        if command == 'diagnostics':
            saved_count = len(self.profiles.list())
            report = DiagnosticReportBuilder()
            report.add(
                'backend_session',
                'referenceFixture.diagnostics.session.name',
                True,
                'referenceFixture.diagnostics.session.detail',
                detail_arguments=[self.context.display_name],
            )
            report.add(
                'profile_store',
                'referenceFixture.diagnostics.profileStore.name',
                True,
                'referenceFixture.diagnostics.profileStore.detail',
                detail_arguments=[str(saved_count)],
            )
            return self._state_payload(diagnostics=report.build(include_counts=False, state=self._state_payload()))
        if command == 'fail':
            # Exercises the host envelope end to end: a stable presentation
            # key, its arguments, and technical detail that stays diagnostic.
            raise AdapterError(
                'reference_failure',
                'referenceFixture.error.failed',
                diagnostic='reference fixture diagnostic detail',
                arguments=['Fixture Game', '42'],
            )
        raise ValueError('unknown reference-fixture command')

    def close(self):
        if self.save_workspaces is not None:
            self.save_workspaces.clear()
        self.connected = False
