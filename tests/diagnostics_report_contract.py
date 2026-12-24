"""Independent assertions for the canonical diagnostic receipt of any module."""

from datetime import datetime


def assert_diagnostic_report(reply):
    assert reply["ok"], reply
    payload = reply["result"]
    report = payload["diagnostics"]
    assert report["schemaVersion"] == 1, report
    assert "checks" not in payload and "state" not in payload, payload
    for key in ("gameID", "protocolVersion", "moduleProtocolVersion"):
        assert report[key] == reply[key], (key, report, reply)
    assert isinstance(report["backendVersion"], str) and report["backendVersion"], report
    assert datetime.fromisoformat(report["generatedAt"].replace("Z", "+00:00")).tzinfo is not None, report
    assert report["supportedBuild"] is None or isinstance(report["supportedBuild"], dict), report
    assert isinstance(report["state"], dict), report
    checks = report["checks"]
    assert len({row["id"] for row in checks}) == report["total"] == len(checks), report
    assert report["passed"] == sum(row["ok"] is True for row in checks), report
    assert all(isinstance(row["ok"], bool) and isinstance(row["name"], str)
               and isinstance(row["detail"], str) for row in checks), checks
    return report
