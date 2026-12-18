"""Expected shipped operator text for errors shared with the legacy Python oracle."""

_AUTHORED_DIAGNOSTICS = {
    ("disconnected", "hades2.error.notConnected", "请先连接游戏。"): "The game is not connected.",
    (
        "outcome_unknown", "hades2.error.outcomeUnknownGeneric",
        "游戏调用结果不明，未自动重试；请检查游戏并重启。",
    ): "The game operation outcome is unknown and was not retried.",
}


def expected_swift_reply(legacy):
    """Change only exact first-party Python templates, never captured details or machine fields."""
    error = legacy.get("error")
    if error is None or not isinstance(error.get("diagnostic"), str):
        return legacy
    key = error.get("code"), error.get("presentation"), error["diagnostic"]
    diagnostic = _AUTHORED_DIAGNOSTICS.get(key)
    if diagnostic is None:
        return legacy
    return {**legacy, "error": {**error, "diagnostic": diagnostic}}
