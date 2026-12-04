"""Hosted macOS outer watchdog budgets for shared Core UI primitive and layout journeys."""

JOURNEY_BUDGETS: dict[str, float] = {
    # The editing launch grew with the Hades II workbench: hosted passes rose
    # from 45.7s (Nov 7) to 53.6-58.0s, then three Dec 2 runs expired at 60s in
    # validation or command-families, projecting to roughly 77-113s. Locally the
    # same launch took 30.3s, 33.8s and 37.7s on 2120c406, 3e410e6f and d41137ca.
    # After the hosted runner slowed on Dec 3, the same launch passed in
    # 81.5-113.8s in 7 foreground runs (70.4s that morning) and one run expired
    # at 120s; the budget is 1.5x the slowest pass, rounded up to 5s.
    "runtime_text_edit.completion": 175.0,
    "native.trainer_text_field_appearance": 20.0,
    "native.trainer_search_field_appearance": 20.0,
    "native.disclosure_settle_classification": 120.0,
    "native.viewport_feedback": 45.0,
    "native.viewport_feedback_input": 30.0,
    "native.trainer_tool_windows": 20.0,
    "native.mapped_slider_interaction": 20.0,
}
