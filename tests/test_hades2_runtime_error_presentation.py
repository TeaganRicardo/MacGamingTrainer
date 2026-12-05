MGT_TEST_OWNER = "hades2"

import io
import json
import logging
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import AdapterError, GameAdapter, GameAdapterContext
from core.protocol import JsonlRequestRouter
from games.hades2.command_contract import Hades2CommandContract
from games.hades2.lldb_worker import Hades2LLDBWorker, serve_requests
from games.hades2.resident_session import Hades2ResidentSession
from games.hades2.runtime_error_presentation import present_runtime_error
from games.hades2.transport_client import _LLDBWorkerClient


class RuntimeErrorHarnessAdapter(GameAdapter):
    def __init__(self):
        super().__init__(GameAdapterContext(
            game_id="hades2",
            display_name="Hades II",
            module_protocol_version=5,
            module_dir=ROOT / "Modules/hades2/backend",
            public_metadata={},
        ))
        self.state = {"connected": True, "scene": "run"}
        self.command_contract = Hades2CommandContract(self)

    def dispatch(self, command, params, request_id):
        return self.command_contract.dispatch(command, params, request_id)

    def set_desired(self, feature, value):
        raise AdapterError(
            "lua_error",
            '[string "MacGamingTrainer"]:2999: Feature unavailable: synthetic runtime failure',
        )

    def execute(self, command, params):
        messages = {
            "open_sell_traits": '[string "MacGamingTrainer"]:3086: Cannot open boon sell screen while another screen is active',
            "open_special_choice": '[string "MacGamingTrainer"]:3131: Cannot open special blessing choice while another screen is active',
        }
        raise AdapterError("lua_error", messages[command])

    def close(self):
        pass


temporary_root = tempfile.TemporaryDirectory(prefix="mgt-hades2-runtime-error-presentation-")
adapter = RuntimeErrorHarnessAdapter()
router = JsonlRequestRouter(adapter, save_data_root=Path(temporary_root.name))

# Player-facing copy is a language-neutral key; the Lua source text stays on the
# diagnostic, so the operator trace is unchanged and the wire is not localized.
cases = (
    (
        {"id": "sell-screen-active", "command": "open_sell_traits", "params": {}},
        "hades2.error.sellScreenBusy",
        '[string "MacGamingTrainer"]:3086: Cannot open boon sell screen while another screen is active',
    ),
    (
        {"id": "special-screen-active", "command": "open_special_choice", "params": {"source": "Artemis"}},
        "hades2.error.choiceScreenBusy",
        '[string "MacGamingTrainer"]:3131: Cannot open special blessing choice while another screen is active',
    ),
    (
        {"id": "generic-lua-error", "command": "set_desired", "params": {"feature": "invincibility", "value": True}},
        "hades2.error.runtimeActionFailed",
        '[string "MacGamingTrainer"]:2999: Feature unavailable: synthetic runtime failure',
    ),
)

logging.disable(logging.CRITICAL)
try:
    for request, expected, diagnostic in cases:
        reply = router.handle(request)
        assert reply["ok"] is False, request["id"]
        assert reply["error"] == {
            "code": "lua_error",
            "presentation": expected,
            "diagnostic": diagnostic,
        }, reply["error"]
        assert "message" not in reply["error"]
        # Lua source locations and English runtime text must never reach the UI.
        assert "[string " not in reply["error"]["presentation"]
        assert "Cannot open" not in reply["error"]["presentation"]
        assert not any("一" <= character <= "鿿" for character in reply["error"]["presentation"])
finally:
    logging.disable(logging.NOTSET)
    router.close()
    temporary_root.cleanup()

# The stop observation must survive both subprocess and presentation boundaries.
diagnostic = json.dumps({
    "phase": "boundary.initial_stop", "expectedStates": [5], "lastObservedState": 6,
}, separators=(",", ":"))


class ObservedTransport:
    pid = 4242
    tainted = False
    last_duration = 3.034
    last_expression_duration = 0.0
    last_attach_profile = {}

    def execute(self, source):
        raise AdapterError("process_timeout", "hades2.error.processTimeout", diagnostic=diagnostic)


worker = Hades2LLDBWorker(transport=ObservedTransport())
output = io.StringIO()
requests = [
    {"id": "hello", "method": "hello", "params": {}},
    {"id": "status", "method": "transport.execute", "params": {"source": "return '{}'"}},
]
serve_requests(io.StringIO("".join(json.dumps(row) + "\n" for row in requests)), output, worker)
responses = [json.loads(line) for line in output.getvalue().splitlines()]
assert responses[1]["error"]["diagnostic"] == diagnostic


class ReplayedSidecar:
    started = True
    terminal = False

    def request(self, *args, **kwargs):
        return responses.pop(0)


client = _LLDBWorkerClient(sidecar=ReplayedSidecar())
facade = SimpleNamespace(
    execute=lambda source: client.call("transport.execute", {"source": source})[0],
    last_duration=3.034, last_expression_duration=0.0,
)
session = Hades2ResidentSession(facade, bootstrap="")
try:
    session._cross("status", "return '{}'", replay=False, read_only=False,
                   expression_timeout_seconds=None)
except AdapterError as error:
    assert error.diagnostic == diagnostic
    presented = present_runtime_error("connect", error)
else:
    raise AssertionError("Fixture stop timeout was not propagated")

router = JsonlRequestRouter.__new__(JsonlRequestRouter)
router.adapter = SimpleNamespace(game_id="hades2", module_protocol_version=15)
reply = router.error_reply("status", presented.code, presented.presentation,
                          diagnostic=presented.diagnostic, arguments=presented.arguments)
assert reply["error"] == {
    "code": "process_timeout", "presentation": "hades2.error.processTimeout", "diagnostic": diagnostic,
}, reply["error"]
assert not worker.transport.tainted and not client.terminal

# Python-raised lua_error values carrying an explicit presentation key must pass
# through present_runtime_error intact without falling back to runtimeActionFailed.
typed_lua_error = AdapterError(
    "lua_error",
    "hades2.error.traitTrayCloseTimeout",
    diagnostic="游戏内祝福菜单未能及时关闭，修改尚未执行。",
)
assert present_runtime_error("set_desired", typed_lua_error) is typed_lua_error

print("hades2_runtime_error_presentation_ok")
