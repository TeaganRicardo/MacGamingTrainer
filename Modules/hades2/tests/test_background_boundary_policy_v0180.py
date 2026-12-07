"""Retired Hades II feature-state polling state stays absent."""
from pathlib import Path

root = Path(__file__).resolve().parents[3]
model = (root / "Modules/hades2/frontend/Hades2Model.swift").read_text()

# Request-count behavior is exercised by the frontend journey tests. This
# focused compatibility check only protects against resurrecting retired state.
for retired in ("featureStateTimer", "updateFeatureStatePolling", "同步功能状态"):
    assert retired not in model

print("background_boundary_policy_v0180_ok")
