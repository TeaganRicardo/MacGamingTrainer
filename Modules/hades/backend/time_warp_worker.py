"""Hades I sidecar extension for game-wide sgg::App::TimeScale control."""

import sys
import uuid

from core.adapter import AdapterError
from core.sidecar import serve_jsonl_requests
from .lldb_worker import HadesLLDBWorker, close_worker, error_payload
from .simulation_time_warp import HadesSimulationTimeWarp


class HadesTimeWarpWorker(HadesLLDBWorker):
    def __init__(self, transport=None, time_warp_factory=None):
        super().__init__(transport)
        self.time_warp = (time_warp_factory or HadesSimulationTimeWarp)(self.transport)
        self._speed_only = False
        self._pending_speed_receipt = None
        self._speed_cleanup_owned = False

    def dispatch(self, method, params):
        if not isinstance(params, dict):
            raise ValueError('Hades worker params must be an object')
        if self._speed_only and method == 'time_warp.acknowledge_speed':
            receipt = params.get('receipt')
            if self._pending_speed_receipt is None or receipt != self._pending_speed_receipt:
                raise AdapterError('restart_required', 'hades.error.commandResultConnectionLost')
            self._pending_speed_receipt = None
            self._speed_cleanup_owned = True
            return {'acknowledged': True}
        if self._pending_speed_receipt is not None:
            raise AdapterError('restart_required', 'hades.error.commandResultConnectionLost')
        if method in ('bootstrap_mailbox', 'attach_time_warp'):
            pid = params.get('pid')
            executable = params.get('executable')
            if type(pid) is not int or pid <= 0 or not isinstance(executable, str) or not executable:
                raise ValueError(f'{method} requires a target pid and executable path')
            if method == 'attach_time_warp':
                if self.transport.pid != pid:
                    if self._speed_cleanup_owned and self.transport.alive() and not self.transport.tainted:
                        self.time_warp.reset()
                    self._speed_cleanup_owned = False
                self.transport.attach(pid, executable, prepare_mailbox=False)
                self._speed_only = True
                return {'attached': True}
            path = params.get('socketPath')
            if not isinstance(path, str) or not path:
                raise ValueError('bootstrap_mailbox requires a rendezvous socket path')
            self.transport.bootstrap_mailbox(pid, executable, path)
            return {'bootstrapped': True}
        if method in ('time_warp.current_speed', 'time_warp.set_speed'):
            if self._has_pending_acknowledgement():
                raise AdapterError(
                    'restart_required',
                    'hades.error.restartRequired',
                    diagnostic='Previous mailbox receipt has not been acknowledged',
                )
            if getattr(self.transport, 'cleanup_pending', False):
                raise self.transport._quarantined_error()
            if not self.transport.alive():
                raise AdapterError('not_connected', 'hades.error.notConnected')
            if method == 'time_warp.current_speed':
                speed = self.time_warp.current_speed()
            else:
                value = params.get('value')
                reset = type(value) in (int, float) and value == 1
                if self._speed_only:
                    # The Backend may close the pipe before accepting this reply.
                    # Reserve the receipt before writing so EOF cannot replay it.
                    self._pending_speed_receipt = uuid.uuid4().hex
                try:
                    speed = self.time_warp.reset() if reset else self.time_warp.set_speed(value)
                except AdapterError as error:
                    if error.code != 'outcome_unknown' and not getattr(self.transport, 'tainted', False):
                        self._pending_speed_receipt = None
                    raise
            result = {'connected': True, 'pid': self.transport.pid, 'gameSpeed': speed}
            if self._pending_speed_receipt is not None:
                result['speedReceipt'] = self._pending_speed_receipt
            return result
        if (
            method == 'disconnect'
            and self.transport.alive()
            and not getattr(self.transport, 'cleanup_pending', False)
            and not getattr(self.transport, 'vm_interrupted', False)
        ):
            # Never detach after an uncertain native reset: the attachment is
            # the sole same-process recovery opportunity.
            self.time_warp.reset()
        return super().dispatch(method, params)

    def close(self):
        # The JSONL server also exits on EOF and protocol failure, without
        # receiving an explicit "disconnect" method. Release an active speed
        # lease before the debugger is detached on those ordinary exit paths.
        # Even after a non-VM outcome_unknown, release the idempotent native
        # clock lease before detach. This is verified stopped-process cleanup,
        # not replay of the uncertain Lua/one-shot mutation. An interrupted VM
        # instead follows transport.close()'s existing forced-termination path.
        # The speed-only worker has no Lua commands. Its taint or unacknowledged
        # receipt can concern the clock itself, so release without another write.
        tainted = getattr(self.transport, 'tainted', False)
        if (
            self.transport.alive()
            and not getattr(self.transport, 'cleanup_pending', False)
            and not getattr(self.transport, 'vm_interrupted', False)
            and not (
                self._speed_only
                and (not self._speed_cleanup_owned or tainted or self._pending_speed_receipt is not None)
            )
        ):
            try:
                if tainted:
                    self.time_warp.reset_for_close()
                else:
                    self.time_warp.reset()
            except Exception as error:
                if (
                    getattr(error, 'code', None) == 'not_connected'
                    or not self.transport.alive()
                    or (
                        getattr(error, 'code', None) != 'outcome_unknown'
                        and not getattr(self.transport, 'tainted', False)
                    )
                ):
                    self.transport.close()
                raise
        self.transport.close()


def main():
    worker = HadesTimeWarpWorker()
    try:
        serve_jsonl_requests(sys.stdin, sys.stdout, worker.dispatch, error_payload=error_payload, state=worker.state)
    finally:
        close_worker(worker)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
