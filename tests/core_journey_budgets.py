"""Hosted macOS outer watchdog budgets for shared Core and multi-game journeys."""

JOURNEY_BUDGETS: dict[str, float] = {
    "native.trainer_log_session_lifecycle": 30.0,
    "native.backend_stderr_liveness": 20.0,
    "native.host_target_ownership": 20.0,
    "native.core_host_lifecycle": 45.0,
    "native.trainer_text_field_lifecycle": 20.0,
    "native.changeable_game_set": 45.0,
    "native.core_save_batch_delete": 20.0,
    "native.core_save_rename_completion": 20.0,
    "native.core_save_manager_lifecycle_u01_u02.1": 20.0,
    "native.core_save_manager_lifecycle_u01_u02.2": 20.0,
    "native.core_save_retention_controls": 45.0,
    "native.core_generic_save_editor": 45.0,
    "native.reference_module_save_editor": 30.0,
    "native.trainer_tool_windows": 20.0,
    "native.reference_swift_worker": 30.0,
    "native.reference_swift_worker_controls": 10.0,
    "reference_fixture.suffix_identity": 30.0,
    "native.reference_fixture_session_integration": 45.0,
    "multi_game.context_state": 90.0,
}
