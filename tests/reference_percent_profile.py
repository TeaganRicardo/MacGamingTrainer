"""Real synthetic Reference worker: percent edits keep their declared Profile units."""

from portable_worker_fixture import worker_exchange


def check_reference_percent_profile(worker, manifest, home):
    def run(*commands):
        return worker_exchange(
            worker,
            manifest,
            home,
            [dict(id=str(i), command=name, params=args) for i, (name, args) in enumerate(commands)],
        )

    before, scaled, chance, rejected, stable, saved = run(
        ("status", {}),
        ("set_sample_scale", {"value": 1.5}),
        ("set_sample_chance", {"value": 0}),
        ("set_sample_chance", {"value": 150}),
        ("status", {}),
        ("save_profile", {"name": "percent-fixture"}),
    )
    assert before["result"]["sampleOutput"] == 80
    assert scaled["result"]["sampleOutput"] == 120 and scaled["result"]["sampleScale"] == 1.5
    assert chance["result"]["sampleChance"] == 0 and rejected["error"]["code"] == "invalid_value"
    assert stable["result"]["sampleChance"] == 0 and saved["ok"]
    restart, loaded = run(("status", {}), ("load_profile", {"name": "percent-fixture"}))
    assert restart["result"]["sampleScale"] == 1 and restart["result"]["sampleChance"] == 25
    assert loaded["result"]["sampleOutput"] == 120 and loaded["result"]["sampleChance"] == 0
    assert not loaded["result"]["connected"]
