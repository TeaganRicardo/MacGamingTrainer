"""Hades I sidecar extension for game-wide sgg::App::TimeScale control."""

import sys

from core.adapter import AdapterError
from core.sidecar import serve_jsonl_requests
from .lldb_worker import HadesLLDBWorker, close_worker, error_payload
from .simulation_time_warp import HadesSimulationTimeWarp


class HadesTimeWarpWorker(HadesLLDBWorker):
    def __init__(self, transport=None, time_warp_factory=None):
        super().__init__(transport)
        self.time_warp = (time_warp_factory or HadesSimulationTimeWarp)(self.transport)

    def dispatch(self, method, params):
        if not isinstance(params, dict):
            raise ValueError('Hades worker params must be an object')
        if method == 'bootstrap_mailbox':
            pid = params.get('pid')
            executable = params.get('executable')
            if type(pid) is not int or pid <= 0 or not isinstance(executable, str) or not executable:
                raise ValueError(f'{method} requires a target pid and executable path')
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
                speed = self.time_warp.reset() if reset else self.time_warp.set_speed(value)
                receipt = getattr(self.transport, 'pending_speed_sequence', None)
                if receipt is not None:
                    # Core-style acknowledgment occurs only after the caller
                    # has durably recorded this exact native receipt.
                    self._pending_ack_id = f'native-speed-{receipt}'
                    self._pending_ack_method = method
            return {'connected': True, 'pid': self.transport.pid, 'gameSpeed': speed}
        if method == 'disconnect':
            observed_speed = None
            if (
                self.transport.alive()
                and not getattr(self.transport, 'cleanup_pending', False)
                and not getattr(self.transport, 'vm_interrupted', False)
            ):
                # An uncertain reset still leaves the attachment available
                # for same-process recovery. Only a proven unexecuted reset
                # can return without an observation and continue detach.
                reset = getattr(self.time_warp, 'reset_for_disconnect', None)
                if reset is None:
                    observed_speed = self.time_warp.reset()
                else:
                    observed_speed = reset(params.get('processIdentity'))
            return dict(super().dispatch(method, params), gameSpeed=observed_speed)
        return super().dispatch(method, params)

    def close(self):
        # The JSONL server also exits on EOF and protocol failure, without
        # receiving an explicit "disconnect" method. Release an active speed
        # lease before the debugger is detached on those ordinary exit paths.
        # Even after a non-VM outcome_unknown, release the idempotent native
        # clock lease before detach. This is verified stopped-process cleanup,
        # not replay of the uncertain Lua/one-shot mutation. An interrupted VM
        # instead follows transport.close()'s existing forced-termination path.
        if (
            self.transport.alive()
            and not getattr(self.transport, 'cleanup_pending', False)
            and not getattr(self.transport, 'vm_interrupted', False)
        ):
            try:
                if getattr(self.transport, 'tainted', False):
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
    try:
        worker = HadesTimeWarpWorker()
    except AdapterError as error:
        # Initialization cannot attach. A structured refusal keeps the caller
        # from treating EOF during the first request as an unknown outcome.
        def refuse_request(_method, _params, failure=error):
            raise failure

        serve_jsonl_requests(sys.stdin, sys.stdout, refuse_request, error_payload=error_payload)
        return 0

    try:
        serve_jsonl_requests(sys.stdin, sys.stdout, worker.dispatch, error_payload=error_payload, state=worker.state)
    finally:
        close_worker(worker)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
