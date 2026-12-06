"""Hosted macOS outer watchdog budgets for Hades II view and model flow journeys."""

JOURNEY_BUDGETS: dict[str, float] = {
    # Hades II native journeys (Modules/hades2/tests/test_hades2_view_state_flow.py & test_hades2_model_flow.py).
    # Shares exerciseVisualHierarchy and exerciseRoomPickerAlignment with Hades I.
    # The hosted runner slowed after Dec 3 morning: de30032b, which passed then,
    # failed the same way when re-run on Dec 4. A budget below is 1.5x the
    # slowest pass in 13 hosted foreground runs from Dec 3-4 (two of them with
    # every budget at 300s), rounded up to 5s; the Dec 3 morning time follows.
    "hades2.hierarchy": 40.0,  # slowest 25.5s (14.2s)
    "hades2.slider": 30.0,  # slowest 18.0s (7.6s)
    "hades2.disclosure": 105.0,  # slowest 69.0s (32.0s); 2 runs expired at 60s
    "hades2.search": 20.0,
    "hades2.state_flow": 55.0,  # slowest 36.6s (22.0s); 5 runs expired at 30s
    "hades2.world_exit": 50.0,  # slowest 30.4s (19.1s); 1 run expired at 30s
    "hades2.live_trait_flow": 30.0,
}
