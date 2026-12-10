import json
import logging
import plistlib
from collections import OrderedDict
from pathlib import Path

from core.operation_profile import operation, phase
from core.adapter import GameAdapter
from core.errors import PresentableError
from core.reply_target import ScopedReply, reply_target
from core.save_resolution import load_save_provider
from core.save_restore import SaveBusyError as SaveBusyError
from core.save_service import CoreSaveService
from core.target_probe import target_process_running as _target_process_running

# Host protocol covers only the JSONL envelope and request semantics. Each game
# module has its own independent protocol/schema version exposed alongside it.
HOST_PROTOCOL_VERSION = 6


def _product_version():
    """Read the app-level SemVer without introducing a second version source.

    Source-tree execution finds the repository Info.plist. A packaged backend
    finds Contents/Info.plist. Detached test fixtures may have neither; in that
    case 0.0.0 is an explicit non-release sentinel, not a product version.
    """
    source = Path(__file__).resolve()
    for parent_index in (2, 3):
        candidate = source.parents[parent_index] / 'Info.plist'
        if not candidate.is_file():
            continue
        try:
            with candidate.open('rb') as stream:
                value = plistlib.load(stream).get('CFBundleShortVersionString')
        except (OSError, ValueError, plistlib.InvalidFileException):
            continue
        if isinstance(value, str):
            parts = value.split('.')
            if len(parts) == 3 and all(part.isdigit() for part in parts):
                return value
    return '0.0.0'


APP_BACKEND_VERSION = _product_version()


_CORE_SAVE_PREFIX = 'core.save.'


def _durable_state(error):
    """Return the durable fields an operation committed before it failed.

    A module sets `durable_state` on the failure, for example a loaded
    Profile's shortcuts, so the Host keeps that selection while the live
    effect stays pending. Presentation wrappers raised `from` it keep it.
    Reading removes the mark: a module may raise the same error object on
    later requests, and their replies must not carry this one's fields.
    """
    seen = set()
    while error is not None and id(error) not in seen:
        seen.add(id(error))
        durable = error.__dict__.pop('durable_state', None)
        if isinstance(durable, dict) and durable:
            return durable
        error = error.__cause__
    return None


class JsonlRequestRouter:
    def __init__(self, adapter: GameAdapter, save_data_root=None, target_running_probe=None):
        self.adapter = adapter
        self.cache = OrderedDict()
        context = adapter.context
        self.save_service = CoreSaveService(
            adapter.game_id,
            context.save_management,
            Path(save_data_root) if save_data_root is not None else context.data_dir.parent,
            target_running_probe
            or (
                lambda: _target_process_running(
                    context.process_name,
                    context.executable_path_suffix,
                    context.bundle_identifier,
                )
            ),
            provider_loader=lambda target: load_save_provider(target, context=adapter.save_provider_context()),
        )

        adapter.bind_save_service(self.save_service)

    def _envelope(self, request_id, ok):
        return {
            'id': request_id,
            'type': 'result',
            'ok': ok,
            'protocolVersion': HOST_PROTOCOL_VERSION,
            'gameID': self.adapter.game_id,
            'moduleProtocolVersion': self.adapter.module_protocol_version,
        }

    def error_reply(self, request_id, code, presentation, state=None, diagnostic=None, arguments=None):
        if not self._json_safe(request_id):
            request_id = None
        reply = self._envelope(request_id, False)
        error = {'code': code, 'presentation': presentation}
        if isinstance(diagnostic, str) and diagnostic:
            error['diagnostic'] = diagnostic
        # A module may need values to render its own sentence for this key. The
        # Host carries them opaquely; only the module that owns the wording
        # knows what they mean.
        if isinstance(arguments, (list, tuple)):
            values = [value for value in arguments if isinstance(value, (str, int, float, bool))]
            if values:
                error['arguments'] = [str(value) for value in values]
        reply['error'] = error
        if isinstance(state, dict):
            candidate = dict(state)
            if self._json_safe(candidate):
                reply['state'] = candidate
                reply['targetScope'] = reply_target(state)
        return reply

    def core_error_reply(self, request_id, code, diagnostic, state=None):
        if code in {'invalid_request', 'duplicate_conflict'}:
            presentation = 'host.backend.error.invalidRequest'
        elif code == 'protocol_error':
            presentation = 'host.backend.error.protocolError'
        elif code == 'outcome_unknown':
            presentation = 'host.backend.error.outcomeUnknown'
        else:
            presentation = 'host.backend.error.operationFailed'
        return self.error_reply(
            request_id,
            code,
            presentation,
            state,
            diagnostic=diagnostic,
        )

    @staticmethod
    def _json_safe(value):
        try:
            json.dumps(value, ensure_ascii=False, allow_nan=False).encode('utf-8')
            return True
        except (TypeError, ValueError, RecursionError):
            return False

    @staticmethod
    def _require_empty(params):
        if params:
            raise ValueError('该 Core 存档命令不接受参数。')

    @staticmethod
    def _snapshot_id(params):
        snapshot_id = params.get('snapshotId')
        if not isinstance(snapshot_id, str) or not snapshot_id:
            raise ValueError('snapshotId 无效。')
        return snapshot_id

    def _state_for_error(self):
        try:
            return self.adapter.state_for_error()
        except Exception:
            logging.exception('Error reply state could not be refreshed')
            return None

    def _with_state(self, result):
        try:
            result.update(self.save_service.list_state())
        except Exception:
            logging.exception('Save result is available but its observation could not be refreshed')
            result['stateRefreshFailed'] = True
        return result

    def _dispatch_core_save(self, command, params):
        if command == 'core.save.list':
            self._require_empty(params)
            return self.save_service.list_state()
        if command == 'core.save.backup':
            name = params.get('name')
            if name is not None and not isinstance(name, str):
                raise ValueError('name 无效。')
            return self._with_state({'operation': self.save_service.backup(display_name=name)})
        if command == 'core.save.rename':
            snapshot_id = self._snapshot_id(params)
            name = params.get('name')
            if not isinstance(name, str):
                raise ValueError('name 无效。')
            return self._with_state({'operation': self.save_service.rename(snapshot_id, name)})
        if command == 'core.save.set_retention':
            return self._with_state(
                {'operation': self.save_service.configure_retention(params.get('maxCount'), params.get('maxBytes'))}
            )
        if command == 'core.save.protect':
            return self._with_state(
                {'operation': self.save_service.protect(self._snapshot_id(params), params.get('protected'))}
            )
        if command == 'core.save.delete':
            return self._with_state({'operation': self.save_service.delete(self._snapshot_id(params))})
        if command == 'core.save.open_folder':
            snapshot_id = params.get('snapshotId')
            if snapshot_id is not None and (not isinstance(snapshot_id, str) or not snapshot_id):
                raise ValueError('snapshotId 无效。')
            return self._with_state({'folder': self.save_service.folder(snapshot_id)})
        if command == 'core.save.restore':
            snapshot_id = self._snapshot_id(params)
            preserve_current = params.get('preserveCurrent', True)
            if type(preserve_current) is not bool:
                raise ValueError('preserveCurrent 必须为布尔值。')
            return self._with_state(
                {'operation': self.save_service.restore(snapshot_id, preserve_current=preserve_current)}
            )
        if command == 'core.save.cancel_staged':
            self._require_empty(params)
            return self._with_state({'operation': self.save_service.cancel_staged()})
        if command == 'core.save.apply_staged':
            snapshot_id = self._snapshot_id(params) if params else None
            return self._with_state({'operation': self.save_service.apply_staged(expected_snapshot_id=snapshot_id)})
        raise ValueError('未知 Core 存档命令。')

    def handle(self, request):
        """Return an isolated JSON value to in-process consumers."""
        return json.loads(self.handle_encoded(request))

    @staticmethod
    def encode_reply(reply):
        with phase("backend.reply_serialize"):
            encoded = json.dumps(reply, ensure_ascii=False, allow_nan=False)
            # Cache only a reply that both inline stdout and file framing can
            # deliver. JSON serialization alone accepts unpaired surrogates.
            encoded.encode('utf-8')
            return encoded

    def handle_encoded(self, request):
        """Return the canonical JSONL reply shared by delivery and deduplication."""
        identity = request.get("id") if isinstance(request, dict) else None
        command = request.get("command", "") if isinstance(request, dict) else ""
        with operation(identity, command), phase("backend.routing"):
            return self._handle_encoded(request)

    def _handle_encoded(self, request):
        request_id = request.get('id') if isinstance(request, dict) else None
        if (
            not isinstance(request_id, str)
            or not request_id
            or len(request_id) > 128
            or not self._json_safe(request_id)
        ):
            return self.encode_reply(
                self.core_error_reply(
                    None,
                    'invalid_request',
                    'request id must be a UTF-8 string of 1 to 128 characters',
                )
            )
        try:
            with phase("backend.request_fingerprint"):
                fingerprint = json.dumps(request, sort_keys=True, ensure_ascii=False, allow_nan=False)
                fingerprint.encode('utf-8')
        except (TypeError, ValueError, RecursionError):
            return self.encode_reply(
                self.core_error_reply(
                    request_id,
                    'invalid_request',
                    'request contains a value that cannot be serialized as strict JSON',
                )
            )
        if request_id in self.cache:
            old, reply_json = self.cache[request_id]
            if old == fingerprint:
                self.adapter.reply_replayed()
                return reply_json
            return self.encode_reply(
                self.core_error_reply(
                    request_id,
                    'duplicate_conflict',
                    'request id was reused with different content',
                )
            )
        dispatch_started = False
        dispatch_returned = False
        try:
            command = request.get('command')
            params = request.get('params', {})
            if not isinstance(command, str) or not command or len(command) > 128:
                return self.encode_reply(
                    self.core_error_reply(
                        request_id,
                        'invalid_request',
                        'command must be a non-empty string of at most 128 characters',
                        self._state_for_error(),
                    )
                )
            if not isinstance(params, dict):
                return self.encode_reply(
                    self.core_error_reply(
                        request_id,
                        'invalid_request',
                        'params must be a JSON object',
                        self._state_for_error(),
                    )
                )
            if command == 'hello':
                result = {
                    'backendVersion': APP_BACKEND_VERSION,
                    'hostProtocolVersion': HOST_PROTOCOL_VERSION,
                    'game': self.adapter.metadata(),
                }
            elif command.startswith(_CORE_SAVE_PREFIX):
                dispatch_started = True
                result = self._dispatch_core_save(command, params)
                dispatch_returned = True
            else:
                dispatch_started = True
                with phase("backend.adapter_dispatch"):
                    result = self.adapter.dispatch(command, params, request_id)
                dispatch_returned = True
                if not isinstance(result, dict):
                    raise TypeError('Game adapter dispatch() must return a JSON object.')
            reply = self._envelope(request_id, True)
            reply['result'] = result
            reply['targetScope'] = reply_target(result)
            try:
                reply_json = self.encode_reply(reply)
            except (TypeError, ValueError, RecursionError) as error:
                raise TypeError('Backend returned a non-JSON-safe result.') from error
            logging.info('request %s %s success game=%s', request_id, command, self.adapter.game_id)
        except Exception as error:
            logging.exception('request %s failed game=%s', request_id, self.adapter.game_id)
            state = self._state_for_error()
            durable = _durable_state(error)
            if durable:
                target = reply_target(state or {})
                state = ScopedReply({**(state or {}), **durable}, target)
            if dispatch_returned:
                reply = self.core_error_reply(request_id, 'outcome_unknown', str(error), state)
                reply['error'].update(outcomeUnknown=True, terminal=True)
            elif isinstance(error, PresentableError):
                if error.presentation is None:
                    reply = self.core_error_reply(request_id, error.code, error.diagnostic or str(error), state)
                else:
                    reply = self.error_reply(
                        request_id,
                        error.code,
                        error.presentation,
                        state,
                        diagnostic=error.diagnostic,
                        arguments=error.arguments,
                    )
                if error.code == 'rollback_failed' and isinstance(error.recovery_path, str) and error.recovery_path:
                    reply['error']['recoveryPath'] = error.recovery_path
            else:
                raw_code = getattr(error, 'code', None)
                code = (
                    raw_code
                    if isinstance(raw_code, str) and raw_code
                    else ('invalid_request' if isinstance(error, ValueError) else 'operation_failed')
                )
                if isinstance(command, str) and command.startswith(_CORE_SAVE_PREFIX):
                    reply = self.error_reply(request_id, code, 'host.save.error.failed', state, diagnostic=str(error))
                else:
                    reply = self.core_error_reply(request_id, code, str(error), state)
            try:
                reply_json = self.encode_reply(reply)
            except (TypeError, ValueError, RecursionError):
                # A module exception may itself carry undeliverable text.
                # Preserve a terminal receipt once dispatch has started; a
                # transport-level invalid_request would permit unsafe replay.
                code = 'outcome_unknown' if dispatch_started else 'protocol_error'
                reply = self.core_error_reply(request_id, code, 'backend error could not be serialized as strict JSON')
                if dispatch_started:
                    reply['error'].update(outcomeUnknown=True, terminal=True)
                reply_json = self.encode_reply(reply)
        self.cache[request_id] = (fingerprint, reply_json)
        while len(self.cache) > 256:
            self.cache.popitem(last=False)
        return reply_json

    def close(self):
        self.adapter.close()
