"""Expected shipped operator text for errors shared with the legacy Python oracle."""

_AUTHORED_DIAGNOSTICS = {
    ("disconnected", "hades2.error.notConnected", "请先连接游戏。"): ("The game is not connected.", None),
    (
        "outcome_unknown", "hades2.error.outcomeUnknownGeneric",
        "游戏调用结果不明，未自动重试；请检查游戏并重启。",
    ): ("The game operation outcome is unknown and was not retried.", None),
    (
        "invalid_request", "hades2.error.multipleProcesses",
        "检测到多个 Hades II 进程，请保留一个。",
    ): ("More than one running instance of Hades II was found.", ["Hades II"]),
    (
        "invalid_request", "hades2.error.processQueryFailed",
        "查询 Hades II 进程失败（5）：[Errno 5] fixture",
    ): ("Could not query Hades II: NSPOSIXErrorDomain (code 5)", ["Hades II", "5", "[Errno 5] fixture"]),
}


def expected_swift_reply(legacy):
    """Change only exact first-party Python templates, never captured details or machine fields."""
    error = legacy.get("error")
    if error is None or not isinstance(error.get("diagnostic"), str):
        return legacy
    key = error.get("code"), error.get("presentation"), error["diagnostic"]
    witness = _AUTHORED_DIAGNOSTICS.get(key)
    if witness is None:
        return legacy
    diagnostic, arguments = witness
    if arguments is not None:
        assert error.get("arguments") == arguments, error
    return {**legacy, "error": {**error, "diagnostic": diagnostic}}
