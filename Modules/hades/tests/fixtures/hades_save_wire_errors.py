"""Preserve the Hades Save Editor's typed errors through the real Swift Host."""

from hades_save import build_save, container, lua, root_state


def check_wire_errors(saves, snapshots, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    source_file = saves / source["relativePath"]
    target_file = saves / target["relativePath"]
    target_file.write_bytes(build_save(101, "wire-errors-target"))
    before_target = target_file.read_bytes()
    original_state = root_state()
    original = build_save(state=original_state)
    errors = {}

    def opened(label):
        return request(label, "save_editor_open", source=source)

    def expect(label, reply):
        assert not reply["ok"], reply
        error = reply["error"]
        assert "arguments" not in error and error["diagnostic"], error
        errors[label] = (error["code"], error["presentation"])

    for label, bad in (
        ("bad-fmt", b"NOT_SGB1_FORMAT"),
        ("bad-sum", original[:4] + bytes([original[4] ^ 0xFF]) + original[5:]),
        ("bad-ver", container(b"\x01" + lua(original_state), version=15)),
    ):
        source_file.write_bytes(bad)
        (reply,) = run(opened(label))
        expect(label, reply)
        assert source_file.read_bytes() == bad and target_file.read_bytes() == before_target

    source_file.write_bytes(original)
    game_state = original_state["GameState"]
    game = 2 * list(original_state).index("GameState") + 1
    unknown = 2 * list(game_state).index("UnknownFutureField") + 1
    resources = 2 * list(game_state).index("Resources") + 1
    balance = 2 * list(game_state["Resources"]).index("MetaPoints") + 1

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$err-open", baselineGeneration="$err-open", **params)

    def physical(*path):
        return "p:$err-open:0/" + "/".join(map(str, path))

    def set_amount(label, entry, value, **params):
        return edit(label, "stage", entryId=entry, operation="set", value={"luaType": "number", "value": value}, **params)

    actual = {row["id"]: row for row in run(
        opened("err-open"),
        edit("apply-unselected", "apply"),
        request("missing-generation", "save_editor_stage", workspaceId="$err-open", entryId="resource:MetaPoints",
                operation="set", value={"luaType": "number", "value": 8}),
        edit("bad-query", "detail", entryId="unknown:missing"),
        edit("req-adv", "query", domain="resources", parentId=physical(game, unknown)),
        edit("bad-mut", "stage", entryId="resource:MetaPoints", operation="delete"),
        edit("sel-target", "target", target=target),
        edit("no-changes", "apply"),
        set_amount("stage-1", "resource:MetaPoints", 5),
        set_amount("overlap", physical(game, resources, balance), 6, advanced=True),
        edit("retained", "review"),
    )}

    expected = {
        "bad-fmt": "invalidFormat", "bad-sum": "checksumMismatch", "bad-ver": "unsupportedVersion",
        "bad-query": "invalidQuery", "req-adv": "requiresAdvanced", "bad-mut": "invalidMutation",
        "no-changes": "noChanges", "overlap": "overlappingActions",
    }
    for label in expected:
        if label in actual:
            expect(label, actual[label])

    for label in ("err-open", "sel-target", "stage-1", "retained"):
        assert actual[label]["ok"], actual[label]
    assert actual["err-open"]["result"]["target"] is None
    assert not actual["apply-unselected"]["ok"]
    missing_generation = actual["missing-generation"]
    assert not missing_generation["ok"], missing_generation
    stale = missing_generation["error"]
    assert (stale["code"], stale["presentation"]) == ("stale_baseline", "host.saveEditor.staleBaseline")
    assert "arguments" not in stale
    assert actual["apply-unselected"]["error"] == actual["no-changes"]["error"]
    assert actual["retained"]["result"] == actual["stage-1"]["result"]
    assert actual["retained"]["result"]["count"] == 1
    assert source_file.read_bytes() == original and target_file.read_bytes() == before_target
    assert not list(snapshots.glob("*/manifest.json"))
    assert errors == {label: ("save_editor_invalid", "hades.saveEditor.error." + key)
                      for label, key in expected.items()}, errors
    print("Hades Swift Save: eight typed Host refusals, diagnostics, retained draft and untouched bytes verified")
