"""Dead Cells launch-owned live commands, profiles, Save Editor and Workshop."""

import json
import math
from pathlib import Path

from core.adapter import AdapterError, GameAdapter
from core.diagnostics import DiagnosticReportBuilder
from core.persistence import ProfileStore, utc_iso_timestamp
from core.reply_target import ScopedReply, observation_target

from .editor import make_settings_editor

from .cheats import DEAD_CELLS_CHEAT_CATALOG
from .runtime.fields import CELL_DROP_MULTIPLIER_MAX, DROP_CHANCES, PREFERENCE_FLAGS, PREFERENCE_MULTIPLIERS
from .runtime.session import LiveTargetChanged, LiveValueMismatch

_PROFILE_SCHEMA_VERSION = 1
GAME_SPEED_MIN = 0.25
GAME_SPEED_MAX = 3.0
DESIRED_FIELDS = {
    'infiniteHealth': 'lifeLock',
    **dict(zip(PREFERENCE_MULTIPLIERS, PREFERENCE_MULTIPLIERS)),
    'cellsMultiplier': 'cellsMultiplier',
    **{name: name for name in DROP_CHANCES},
    **{name: name for name in PREFERENCE_FLAGS if name != 'lifeLock'},
}
DESIRED_DEFAULTS = dict.fromkeys(DESIRED_FIELDS, False) | {
    **dict.fromkeys(PREFERENCE_MULTIPLIERS, 1.0),
    'cellsMultiplier': 1,
    **dict.fromkeys(DROP_CHANCES, -1),
}


def _invalid_value():
    return AdapterError('invalid_value', 'deadcells.error.invalidValue')


def desired_value(feature, value):
    """Return the stored form of one desired setting, or raise for a bad value."""
    if feature in DROP_CHANCES:
        if type(value) is not int or not -1 <= value <= 100:
            raise _invalid_value()
        return value
    if feature == 'cellsMultiplier':
        if type(value) is not int or not 1 <= value <= CELL_DROP_MULTIPLIER_MAX:
            raise AdapterError('invalid_value', 'deadcells.error.cellsMultiplierRange')
        return value
    if feature in PREFERENCE_MULTIPLIERS:
        if type(value) not in (int, float) or not math.isfinite(value):
            raise _invalid_value()
        if not GAME_SPEED_MIN <= value <= GAME_SPEED_MAX:
            raise AdapterError('invalid_value', f'deadcells.error.{feature}Range')
        return round(float(value), 2)
    if feature in DESIRED_FIELDS and type(value) is bool:
        return value
    raise _invalid_value()


def _normalize_profile_features(payload, _version):
    if (
        not isinstance(payload, dict)
        or not {'infiniteHealth', 'gameSpeed'} <= payload.keys() <= DESIRED_DEFAULTS.keys()
    ):
        raise ValueError('Profile features do not match the Dead Cells settings')
    features = {**DESIRED_DEFAULTS, **payload}
    # Older profiles could store speeds the native runtime never accepted.
    speed = features['gameSpeed']
    if type(speed) in (int, float) and math.isfinite(speed) and 0 <= speed <= 10:
        features['gameSpeed'] = min(GAME_SPEED_MAX, max(GAME_SPEED_MIN, speed))
    try:
        return {feature: desired_value(feature, value) for feature, value in features.items()}
    except AdapterError as error:
        raise ValueError('Profile feature value is invalid') from error


def _read_failed(_reason=None, error=None):
    diagnostic = str(error) if error is not None else None
    return AdapterError('profile_read_failed', 'deadcells.error.profileReadFailed', diagnostic=diagnostic)


def _profile_not_found(_name):
    return AdapterError('profile_not_found', 'deadcells.error.profileNotFound')


class DeadCellsAdapter(GameAdapter):
    _wardrobe_owner = None

    def __init__(self, context):
        super().__init__(context)
        self.desired = dict(DESIRED_DEFAULTS)
        self.preferences_pending = False
        self._live_error_state = None
        self.game_directory = context.home / 'Library/Application Support/Steam/steamapps/common/Dead Cells'
        self._live = None
        self._live_catalog = {}
        self.save_workspaces = make_settings_editor(lambda: self.save_service)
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

    def _commit_desired(self, settings, **metadata):
        # These receipts describe only the worker's committed settings. A
        # detached observation would retire them when the monitor changes.
        self.desired = dict(settings)
        self.preferences_pending = True
        return ScopedReply({'desired': dict(self.desired), **metadata}, {'kind': 'independent'})

    def dispatch(self, command, params, request_id):
        self._live_error_state = None
        if command == 'status':
            return self._state_payload()
        if command == 'restore_desired':
            # Seed a replacement worker only. No target is acquired here.
            # live_launch stages non-default preferences for the first ready read.
            if self._live is not None or params.keys() != DESIRED_DEFAULTS.keys():
                raise _invalid_value()
            self.desired = {key: desired_value(key, value) for key, value in params.items()}
            return self._state_payload()
        if command == 'set_desired':
            feature = params.get('feature')
            if feature not in DESIRED_DEFAULTS:
                raise _invalid_value()
            value = desired_value(feature, params.get('value'))
            return self._commit_desired({**self.desired, feature: value})
        if command == 'disable_all':
            return self._commit_desired(DESIRED_DEFAULTS)
        if command == 'list_profiles':
            return {'profiles': self.profiles.list()}
        if command == 'save_profile':
            return {'profiles': self.profiles.save(params.get('name'), dict(self.desired), params.get('shortcuts'))}
        if command == 'load_profile':
            record = self.profiles.load(params.get('name'))
            shortcuts = record['shortcuts']
            if isinstance(shortcuts, dict):
                # Saved profiles may name a shortcut by an alias the catalog has since renamed.
                shortcuts = DEAD_CELLS_CHEAT_CATALOG.migrate_shortcut_payload(shortcuts)
            return self._commit_desired(record['features'], shortcuts=shortcuts, profiles=self.profiles.list())
        if command == 'delete_profile':
            _name, profiles = self.profiles.delete(params.get('name'))
            return {'profiles': profiles}
        if command.startswith('save_editor_'):
            try:
                return self.dispatch_save_editor(command, params)
            except ValueError as error:
                raise _invalid_value() from error
        if command.startswith('live_'):
            return self._live_command(command, params)
        if command == 'item_description_catalog' and not params:
            from .workshop.item_descriptions import read_item_descriptions

            archive = self.game_directory / 'res.pak'
            try:
                descriptions = read_item_descriptions(archive)
            except FileNotFoundError:
                descriptions = {}
            return ScopedReply({'itemDescriptions': descriptions}, {'kind': 'independent'})
        if command == 'workshop_catalog':
            return self._workshop_catalog(params)
        if command == 'export_workshop':
            return self._export_workshop(params)
        if command == 'diagnostics':
            report = DiagnosticReportBuilder()
            report.add(
                'backend_session', 'deadcells.diagnostics.session.name', True, 'deadcells.diagnostics.session.detail'
            )
            runtime = self._live
            owned = runtime is not None and runtime.process is not None and runtime.process.poll() is None
            ready = owned and runtime.run_id is not None and not runtime.uncertain
            detail = (
                'host.connected'
                if ready
                else 'host.backend.admission.targetRestartRequired'
                if owned and runtime.uncertain
                else 'deadcells.status.waiting'
                if owned
                else 'deadcells.status.connectionUnavailable'
            )
            report.add(
                'game_connection',
                'deadcells.diagnostics.connection.name',
                ready,
                detail,
                status='passed' if ready else 'warning',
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

    @property
    def live(self):
        if self._live is None:
            from .runtime import DeadCellsLiveSession

            self._live = DeadCellsLiveSession(self.context, self.game_directory)
        return self._live

    def _live_command(self, command, params):
        try:
            return self._dispatch_live(command, params)
        except (LiveTargetChanged, LiveValueMismatch) as error:
            self._live_error_state = self._live_payload(error.state)
            raise
        except ValueError as error:
            raise _invalid_value() from error
        except OSError as error:
            raise AdapterError('live_io_error', 'deadcells.live.ioError', diagnostic=str(error)) from error

    def state_for_error(self):
        state, self._live_error_state = self._live_error_state, None
        return state

    def _dispatch_live(self, command, params):
        if command == 'live_launch' and not params:
            from .workshop.live_catalog import read_live_catalog

            self._wardrobe_owner = None
            self._live_catalog = read_live_catalog(self.game_directory / 'res.pak')
            state = self.live.launch()
            self.preferences_pending = self.desired != DESIRED_DEFAULTS
        elif command == 'live_state' and (not params or params.keys() == {'readOnly'} and params['readOnly'] is True):
            state = self.live.state()
            if not params and not self.live.uncertain and self.preferences_pending and state['phase'] == 'ready':
                # A poll can report pending work, never perform it. The Host
                # must first accept this process observation and admit a write.
                state['preferencesPending'] = True
        elif command == 'live_apply_preferences' and params.keys() == {'pid', 'runId'}:
            self.live.require_observed_run(params['runId'])
            if type(params['pid']) is not int or params['pid'] != self.live.process.pid:
                raise AdapterError('stale_run', 'deadcells.live.staleRun')
            if not self.preferences_pending:
                raise _invalid_value()
            state = self.live.apply_preferences({field: self.desired[key] for key, field in DESIRED_FIELDS.items()})
            self.preferences_pending = False
        elif command == 'live_set' and params.keys() == {'field', 'value', 'runId', 'slot', 'token'}:
            if params['field'] != 'ammo' or params['slot'] not in ('weapon1', 'weapon2'):
                raise _invalid_value()
            state = self.live.set_ammunition(params['runId'], params['slot'], params['token'], params['value'])
        elif command == 'live_set' and params.keys() == {'field', 'value'}:
            if params['field'] == 'noMalaise':
                state = self.live.set_immune_malaise(params['value'])
            else:
                state = self.live.change(params['field'], params['value'])
            for key, field in DESIRED_FIELDS.items():
                if field == params['field']:
                    self.desired[key] = desired_value(
                        key, next(row['value'] for row in state['rows'] if row['id'] == field)
                    )
                    break
        elif command == 'live_disable' and (not params or params == {'resetDesired': True}):
            state = self.live.disable_effects()
            if params:
                self.desired = dict(DESIRED_DEFAULTS)
            self.preferences_pending = self.desired != DESIRED_DEFAULTS
        elif command == 'live_encounter':
            state = self._live_encounter(params)
        elif command == 'live_mutation':
            state = self._live_mutation(params)
        elif command == 'live_reset_mutations' and params.keys() == {'runId'}:
            self.live.require_observed_run(params['runId'])
            state = self.live.reset_mutations()
        elif command == 'live_grant_rune' and params.keys() == {'runId', 'profileGeneration', 'runeId'}:
            rune = params['runeId']
            if not isinstance(rune, str) or rune not in self._live_catalog.get('items', {}):
                raise _invalid_value()
            state = self.live.grant_rune(params['runId'], params['profileGeneration'], rune)
        elif command == 'live_blueprint_discovery':
            action = params.get('action')
            keys = {'runId', 'profileGeneration', 'action'} | ({'id'} if action == 'discover' else set())
            if action not in ('options', 'discover') or keys != params.keys():
                raise _invalid_value()
            identifier = params.get('id')
            if action == 'discover' and (
                not isinstance(identifier, str)
                or identifier not in self._live_catalog.get('discoverableBlueprints', {})
            ):
                raise _invalid_value()
            state = self.live.discover_blueprint(params['runId'], params['profileGeneration'], identifier)
        elif command == 'live_complete_collector' and params.keys() == {'runId', 'profileGeneration', 'menuID', 'id'}:
            identifier = params['id']
            if not isinstance(identifier, str) or identifier not in self._live_catalog.get('items', {}):
                raise _invalid_value()
            state = self.live.complete_collector_blueprint(
                params['runId'], params['profileGeneration'], params['menuID'], identifier
            )
        elif command == 'live_affix':
            state = self._live_affix(params)
        elif command in {'live_outfit', 'live_head'}:
            self._wardrobe_owner = None
            state = self._live_wardrobe(params, head=command == 'live_head')
        elif command == 'live_make_legendary' and params.keys() == {'runId', 'slot', 'token'}:
            observed = self.live.require_observed_run(params['runId'])
            slot, token = params['slot'], params['token']
            before = next((row for row in observed['loadout'] if row['slot'] == slot and row['token'] == token), None)
            if before is None or type(token) is not int:
                raise AdapterError('stale_item', 'deadcells.live.staleItem')
            if not self._legendary_candidate(before):
                raise AdapterError('blocked', 'deadcells.live.actionUnavailable')
            state = self.live.make_legendary(slot, token)
        elif command == 'live_reforge' and params.keys() == {'runId', 'slot', 'token'}:
            self.live.require_observed_run(params['runId'])
            state = self.live.reforge(params['slot'], params['token'])
        elif command == 'live_add_scroll' and params.keys() == {'runId'}:
            self.live.require_observed_run(params['runId'])
            state = self.live.add_scroll()
        elif command == 'live_refill_flasks' and params.keys() == {'runId'}:
            self.live.require_observed_run(params['runId'])
            state = self.live.refill_flasks()
        elif command in {'live_refresh_shop', 'live_restock_shop'} and params.keys() == {'runId', 'sceneId'}:
            observed = self.live.require_observed_run(params['runId'])
            scene_id = params['sceneId']
            if type(scene_id) is not int or observed['encounter']['sceneId'] != scene_id:
                raise AdapterError('stale_scene', 'deadcells.live.staleScene')
            state = (self.live.refresh_shop if command == 'live_refresh_shop' else self.live.restock_shop)(scene_id)
        elif command == 'live_gear_level' and params.keys() == {'runId', 'slot', 'token', 'level'}:
            self.live.require_observed_run(params['runId'])
            state = self.live.set_gear_level(params['slot'], params['token'], params['level'])
        elif command == 'live_gear_quality' and params.keys() == {'runId', 'slot', 'token', 'quality'}:
            self.live.require_observed_run(params['runId'])
            state = self.live.set_gear_quality(params['slot'], params['token'], params['quality'])
        elif command == 'live_spawn_equipment' and params.keys() == {'runId', 'sceneId', 'id', 'level', 'quality'}:
            observed = self.live.require_observed_run(params['runId'])
            scene_id, identifier = params['sceneId'], params['id']
            if type(scene_id) is not int or observed['encounter']['sceneId'] != scene_id:
                raise AdapterError('stale_scene', 'deadcells.live.staleScene')
            if not isinstance(identifier, str):
                raise _invalid_value()
            candidate = self._live_catalog.get('equipment', {}).get(identifier)
            if not candidate or (candidate['dlc'] and candidate['dlc'] not in observed['ownedDlc']):
                raise AdapterError('action_unavailable', 'deadcells.live.actionUnavailable')
            state = self.live.spawn_equipment(scene_id, identifier, params['level'], params['quality'])
        else:
            raise _invalid_value()
        reply = self._live_payload(state, independent=command == 'live_launch')
        if command == 'live_disable':
            # Detach clears both pickers even when the same process stays alive.
            self._wardrobe_owner = None
        return reply

    def _live_payload(self, state, *, independent=False):
        ready = state['phase'] == 'ready'
        if ready:
            state['exitChoices'] = self._exit_choices(state)
            known_mutations = self._live_catalog.get('mutations', {})
            state['mutationChoices'] = [item for item in known_mutations.values() if item['canAdd']]
            state['activeMutations'] = [known_mutations[key] for key in state['mutations'] if key in known_mutations]
            state['equipment'] = [self._decorate_equipment(item) for item in state['loadout']]
            compatible_ids = dict.fromkeys(
                identifier for item in state['equipment'] for identifier in item['compatibleAffixes']
            )
            state['compatibleAffixChoices'] = {choice['id']: choice for choice in self._affix_choices(compatible_ids)}
            if progression := state.get('permanentRunes'):
                item_choices = self._live_catalog.get('items', {})
                for rune in progression['grants']:
                    rune['choice'] = item_choices.get(rune['id'])
            if discovery := state.get('blueprintDiscovery'):
                choices = self._live_catalog.get('discoverableBlueprints', {})
                state['blueprintDiscovery'] = {
                    'choices': [choices[key] for key in discovery['choiceIDs'] if key in choices]
                }
            if selected := state.get('collectorSelection'):
                state['collectorSelection'] = {
                    **selected,
                    'choice': self._live_catalog.get('items', {}).get(selected['id']),
                }
            state['spawnChoices'] = [
                {k: item[k] for k in ('id', 'title', 'names', 'category')}
                for item in self._live_catalog.get('equipment', {}).values()
                if not item['dlc'] or item['dlc'] in state['ownedDlc']
            ]
            witness = state.get('wardrobeWitness')
            owner = (
                (state['pid'], state['runId'], state['permanentRunes']['profileGeneration'], witness, state['ownedDlc'])
                if witness
                else None
            )
            if owner and owner != self._wardrobe_owner:
                from .workshop.live_catalog import wardrobe_choices

                for key, head in (('outfitSelection', False), ('headSelection', True)):
                    if selection := wardrobe_choices(self._live_catalog, state, head=head):
                        state[key] = selection
            self._wardrobe_owner = owner
        else:
            self._wardrobe_owner = None
        connected = ready or state['phase'] == 'stale'
        if connected:
            target = observation_target(state['pid'])
        else:
            target = {'kind': 'independent' if independent else 'observation'}
        return ScopedReply({'live': state, 'connected': connected, 'desired': dict(self.desired)}, target)

    def _exit_choices(self, state):
        from .workshop.live_catalog import exit_choices

        return exit_choices(self._live_catalog.get('levels', {}), state['encounter']['levelId'], state['ownedDlc'])

    def _live_encounter(self, params):
        action, scene = params.get('action'), params.get('sceneId')
        keys = {'action', 'runId', 'sceneId'}
        if action == 'exit':
            keys.add('id')
        if action not in ('reveal', 'teleporters', 'exit') or keys != params.keys():
            raise _invalid_value()
        observed = self.live.require_observed_run(params['runId'])
        if type(scene) is not int or observed['encounter']['sceneId'] != scene:
            raise AdapterError('stale_scene', 'deadcells.live.staleScene')
        if action != 'exit':
            return self.live.encounter(action, scene)
        identifier = params['id']
        if identifier not in {row['id'] for row in self._exit_choices(observed)}:
            raise AdapterError('exit_unavailable', 'deadcells.live.exitUnavailable')
        return self.live.encounter(action, scene, identifier)

    def _live_mutation(self, params):
        if params.keys() != {'runId', 'action', 'id'} or not isinstance(params.get('id'), str):
            raise _invalid_value()
        action, identifier = params['action'], params['id']
        observed = self.live.require_observed_run(params['runId'])
        candidate = self._live_catalog.get('mutations', {}).get(identifier)
        if not candidate or not (
            action == 'add'
            and candidate['canAdd']
            and identifier not in observed['mutations']
            or action == 'remove'
            and identifier in observed['mutations']
        ):
            raise AdapterError('action_unavailable', 'deadcells.live.actionUnavailable')
        return self.live.mutation(action, identifier)

    def _affix_choices(self, ids):
        choices = self._live_catalog.get('affixes', {})
        return [choices[identifier] for identifier in ids if identifier in choices]

    def _live_wardrobe(self, params, *, head):
        from .workshop.live_catalog import wardrobe_choices

        if params.keys() != {'runId', 'generation', 'id'}:
            raise _invalid_value()
        observed = self.live.require_observed_run(params['runId'])
        identifier, generation = params['id'], params['generation']
        if not isinstance(identifier, str) or type(generation) is not int:
            raise _invalid_value()
        selection = wardrobe_choices(self._live_catalog, observed, head=head)
        if (
            not selection
            or selection['generation'] != generation
            or identifier == selection['currentID']
            or identifier not in {row['id'] for row in selection['choices']}
        ):
            if head:
                raise AdapterError('head_unavailable', 'deadcells.live.headUnavailable')
            raise AdapterError('outfit_unavailable', 'deadcells.live.outfitUnavailable')
        return self.live.wardrobe(identifier, generation, head=head)

    def _legendary_candidate(self, item):
        return (
            item['slot'] != 'amulet'
            and 'Legendary' not in item['affixes']
            and item['itemId'] in self._live_catalog.get('legendaryCandidates', ())
        )

    def _decorate_equipment(self, item):
        name = self._live_catalog.get('items', {}).get(item['itemId'])
        return {
            **item,
            'title': name['title'] if name else '',
            'names': name['names'] if name else {},
            'quality': item['affixes'].count('QualityUp'),
            'legendary': 'Legendary' in item['affixes'],
            'canMakeLegendary': self._legendary_candidate(item),
            'ranged': item['itemId'] in self._live_catalog.get('rangedWeapons', ()),
            'affixes': self._affix_choices(item['affixes']),
            'inactiveAffixes': self._affix_choices(item['inactiveAffixes']),
        }

    def _live_affix(self, params):
        action = params.get('action')
        if action not in ('add', 'remove') or params.keys() != {'runId', 'action', 'slot', 'token', 'id'}:
            raise _invalid_value()
        observed = self.live.require_observed_run(params['runId'])
        slot, token, identifier = params['slot'], params['token'], params.get('id')
        item = next((row for row in observed['loadout'] if row['slot'] == slot and row['token'] == token), None)
        if item is None or type(token) is not int:
            raise AdapterError('stale_item', 'deadcells.live.staleItem')
        choices = self._live_catalog.get('affixes', {})
        if action == 'add' and (identifier not in item['compatibleAffixes'] or identifier not in choices):
            raise AdapterError('affix_unavailable', 'deadcells.live.affixUnavailable')
        if action == 'remove' and (
            identifier not in item['affixes'] + item['inactiveAffixes']
            or not isinstance(identifier, str)
            or choices.get(identifier, {}).get('category') in (None, 'traits')
        ):
            raise AdapterError('affix_unavailable', 'deadcells.live.affixUnavailable')
        return self.live.affix(action, slot, token, identifier)

    @staticmethod
    def _workshop_catalog(params):
        from .workshop import WorkshopError, catalog

        source = params.get('source')
        if not isinstance(source, str):
            raise _invalid_value()
        try:
            return catalog(Path(source))
        except (WorkshopError, OSError) as error:
            raise AdapterError(
                'workshop_read_failed', 'deadcells.workshop.readFailed', diagnostic=str(error)
            ) from error

    @staticmethod
    def _export_workshop(params):
        from .workshop import WorkshopError, export

        source, destination, changes = (params.get(key) for key in ('source', 'destination', 'changes'))
        if not isinstance(source, str) or not isinstance(destination, str) or not isinstance(changes, dict):
            raise _invalid_value()
        try:
            return export(Path(source), Path(destination), changes)
        except (WorkshopError, OSError) as error:
            raise AdapterError(
                'workshop_export_failed', 'deadcells.workshop.exportFailed', diagnostic=str(error)
            ) from error

    def close(self):
        if self._live is not None:
            self._live.close()
            self._live = None
