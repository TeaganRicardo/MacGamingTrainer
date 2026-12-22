"""Hosted macOS outer watchdog budgets for Hades I native journeys."""

JOURNEY_BUDGETS: dict[str, float] = {
    "hades.worker_catalog": 30.0,
    "hades.save_provider": 30.0,
    "hades.interlock": 45.0,
    "hades.automatic_connect": 30.0,
    "hades.model_controls": 45.0,
    "hades.hero_readback": 30.0,
    "hades.model_workbench": 30.0,
    "hades.edit_transition": 30.0,
    "hades.selection_filter": 30.0,
    "hades.probability_generate": 30.0,
    "hades.speed_transition": 30.0,
    "hades.save_editor": 45.0,
    "hades.workbench_availability": 30.0,
    "hades.save_editor_frontend": 30.0,
    "hades.save_inventory_frontend": 30.0,
    "native.hades_run_log_watcher": 45.0,
}
