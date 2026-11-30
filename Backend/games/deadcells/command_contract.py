"""Commands for Dead Cells live controls, save editing and Workshop export."""

from .live_fields import REPLY_SECONDS

COMMAND_TIMEOUTS = {
    "status": 6.0,
    "live_launch": 15.0,
    "live_state": 6.0,
    "live_set": 6.0,
    "live_spawn": 6.0,
    "save_editor_inventory": 10.0,
    "save_editor_open": 15.0,
    "save_editor_stage": 10.0,
    "save_editor_cancel": 6.0,
    "save_editor_apply": 30.0,
    "save_editor_close": 6.0,
    "workshop_catalog": 15.0,
    "workshop_export": 25.0,
}


def command_metadata():
    return tuple(
        {
            "name": name,
            "timeoutSeconds": timeout,
            "requiresTrustedTarget": False,
            "supportsOfflineIntent": False,
        }
        for name, timeout in COMMAND_TIMEOUTS.items()
    )


def command_budget_audit():
    return tuple(
        {
            "name": name,
            "timeoutSeconds": timeout,
            "worstCaseInnerSeconds": REPLY_SECONDS if name in {"live_state", "live_set", "live_spawn"} else 0.0,
        }
        for name, timeout in COMMAND_TIMEOUTS.items()
    )
