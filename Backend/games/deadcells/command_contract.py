"""Commands for Dead Cells live controls, save editing and Workshop export."""

from .live_fields import REPLY_SECONDS

COMMAND_TIMEOUTS = {
    "status": 6.0,
    "live_launch": 15.0,
    "live_state": 6.0,
    "live_set": 6.0,
    "live_spawn": 6.0,
    "live_mutation": 6.0,
    "live_affix": 6.0,
    "live_encounter": 6.0,
    "live_disable_effects": 6.0,
    "save_editor_inventory": 10.0,
    "save_editor_open": 15.0,
    "save_editor_stage": 10.0,
    "save_editor_target": 10.0,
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
            "requiresTrustedTarget": name in {
                "live_set", "live_spawn", "live_disable_effects", "live_mutation", "live_affix", "live_encounter",
            },
            "supportsOfflineIntent": False,
        }
        for name, timeout in COMMAND_TIMEOUTS.items()
    )


def command_budget_audit():
    return tuple(
        {
            "name": name,
            "timeoutSeconds": timeout,
            "worstCaseInnerSeconds": REPLY_SECONDS if name.startswith("live_") and name != "live_launch" else 0.0,
        }
        for name, timeout in COMMAND_TIMEOUTS.items()
    )
