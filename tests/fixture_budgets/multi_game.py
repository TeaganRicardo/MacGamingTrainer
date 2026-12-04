"""Hosted macOS outer watchdog budgets for multi-game and reference-fixture journeys."""

JOURNEY_BUDGETS: dict[str, float] = {
    "reference_fixture.suffix_identity": 30.0,
    "native.reference_fixture_session_integration": 45.0,
    "multi_game_navigation.startup": 30.0,
    # 1.5x the slowest of 6 hosted foreground passes from Dec 3-4, 42.3s (32.0s
    # on Dec 3 morning), after the runner slowed; one run expired at 45s.
    "multi_game_navigation.journey": 65.0,
    "multi_game.context_state": 90.0,
    "multi_game.context_navigation": 90.0,
    "multi_game.cross_module_geometry": 60.0,
}
