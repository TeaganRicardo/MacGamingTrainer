"""Profile selection follows acknowledged Unicode identities without losing drafts."""

from base64 import b64decode
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))
from core.persistence import ProfileStore  # noqa: E402

SOURCE = ROOT / "Sources/Core/UI/Components/TrainerProfileSelection.swift"
swiftc = shutil.which("swiftc")
if not swiftc:
    raise SystemExit("swiftc required")


class _SchemaError(RuntimeError):
    pass


def make_store(folder: Path, game_id: str) -> ProfileStore:
    return ProfileStore(
        folder,
        schema_version=2,
        compatibility_floor=2,
        payload_key="settings",
        normalize_payload=lambda payload, _v: {"invincibility": bool(payload.get("invincibility", False))},
        prepare_save_payload=lambda payload: {"invincibility": bool(payload.get("invincibility", False))},
        game_id=game_id,
        newer_schema_error=lambda f, s: _SchemaError(f"{f}>{s}"),
    )


with tempfile.TemporaryDirectory(prefix="mgt-profile-selection-") as directory:
    folder = Path(directory)
    stores = {game: make_store(folder / game, game) for game in ("alpha", "beta")}
    names = ["Caf\u00e9", "Cafe\u0301"]
    fixtures = []
    originals = {}
    for game, store in stores.items():
        for index, name in enumerate(names):
            store.save(name, {"invincibility": bool(index)})
        originals[game] = {name: store.path(name).read_bytes() for name in names}
        rows = store.list()
        assert {row["name"] for row in rows} == set(names)
        assert len({row["id"] for row in rows}) == 2
        assert all(row["id"] == store.path(row["name"]).stem for row in rows)
        assert make_store(store.root, game).list() == rows, "identity changed after reopening the store"
        assert {name: store.path(name).read_bytes() for name in names} == originals[game]
        assert all("id" not in json.loads(data) for data in originals[game].values())
        fixtures.append({"game": game, "profiles": rows})
    fixture_path = folder / "profiles.json"
    fixture_path.write_text(json.dumps(fixtures), encoding="utf-8")
    selections_path = folder / "selections.json"
    main = folder / "main.swift"
    main.write_text(
        r'''
import Foundation

func inventory(_ names: [String]) -> [TrainerProfileEntry] {
    names.map { TrainerProfileEntry(id: "id-" + $0, name: $0, updatedAt: "") }
}

var lifetime = TrainerSheetLifetime()
let firstPresentation = lifetime.id
precondition(lifetime.accepts(firstPresentation))
lifetime.appear()
precondition(lifetime.id == firstPresentation, "incidental appearance reset an active sheet")
lifetime.invalidate()
precondition(!lifetime.accepts(firstPresentation), "a closing sheet admitted a captured control")
lifetime.appear()
precondition(lifetime.accepts(lifetime.id) && !lifetime.accepts(firstPresentation),
             "an old callback acquired a replacement presentation")

var state = TrainerProfileSelection()
state.reconcile([])
precondition(state.selectedID.isEmpty)
state.draftName = " \n "
precondition(state.beginSave() == nil)
state.reconcile(inventory(["First", "Second"]))
precondition(state.selectedID == "id-First")
state.selectedID = "id-Second"
state.draftName = " New profile "
let created = state.beginSave()!
precondition(created.name == "New profile" && state.beginSave() == nil)
state.reconcile(inventory(["First", "New profile", "Second"]))
precondition(state.selectedID == "id-Second", "inventory update alone selected an unacknowledged save")
state.completeSave(created, succeeded: true)
state.reconcile(inventory(["First", "New profile", "Second"]))
precondition(state.selectedID == "id-New profile", "successful creation did not select its stored row")
precondition(state.draftName == " New profile ", "refresh replaced the user's draft")

state.draftName = "Later inventory"
let later = state.beginSave()!
state.completeSave(later, succeeded: true)
state.reconcile(inventory(["First", "New profile", "Second"]))
precondition(state.selectedID == "id-New profile")
state.reconcile(inventory(["First", "Later inventory", "New profile", "Second"]))
precondition(state.selectedID == "id-Later inventory")

state.draftName = "Rejected"
let rejected = state.beginSave()!
state.completeSave(rejected, succeeded: false)
state.reconcile(inventory(["First", "Later inventory", "Second"]))
precondition(state.selectedID == "id-Later inventory" && state.savedNameToSelect == nil)
state.selectedID = "id-Second"
state.reconcile(inventory(["First", "Later inventory", "Rejected", "Second"]))
precondition(state.selectedID == "id-Second", "failed save redirected a later external refresh")
precondition(state.draftName == "Rejected", "failed save discarded the editable name")

state.draftName = "First"
let dismissed = state.beginSave()!
state.invalidateSave()
state.draftName = "Second"
let current = state.beginSave()!
state.completeSave(dismissed, succeeded: true)
precondition(state.pendingSave == current && state.savedNameToSelect == nil,
             "dismissed sheet completion took ownership of a later request")
state.completeSave(current, succeeded: true)
state.reconcile(inventory(["First", "Second"]))
precondition(state.selectedID == "id-Second")
state.reconcile(inventory(["First"]))
precondition(state.selectedID == "id-First", "deleted selection did not reconcile")
state.reconcile([])
precondition(state.selectedID.isEmpty, "empty inventory retained a load/delete target")
state.reconcile(inventory(["Restored"]))
precondition(state.selectedID == "id-Restored")
precondition(TrainerProfileEntry(id: "id-Restored", name: "Restored", updatedAt: "").title == "Restored")
precondition(TrainerProfileEntry(id: "id-Restored", name: "Restored", updatedAt: "Today").title == "Restored · Today")

// Save and Copy share the draft and must not target a plain-name sibling.
for name in ["\u{200b}Base", "Base\u{200b}"] {
    var selection = TrainerProfileSelection()
    selection.draftName = "\u{1c}\u{85}\(name)\u{3000}\u{1f}"
    let request = selection.beginSave()!
    precondition(request.name.utf8.elementsEqual(name.utf8))
    let copy = TrainerNewerProfileAction.copy.parameters(id: "source", name: request.name)
    precondition((copy["name"] as! String).utf8.elementsEqual(name.utf8))
    selection.completeSave(request, succeeded: true)
    selection.reconcile(inventory(["Base", name]))
    precondition(selection.selectedID == "id-" + name)
}

let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let fixtures = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
var selections: [[String: Any]] = []
for fixture in fixtures {
    let entries = (fixture["profiles"] as! [[String: Any]]).map {
        TrainerProfileEntry(id: $0["id"] as! String, name: $0["name"] as! String,
                            updatedAt: $0["updatedAt"] as! String)
    }
    precondition(entries.count == 2 && entries[0].name == entries[1].name,
                 "fixture does not contain canonically equivalent names")
    precondition(!entries[0].name.utf8.elementsEqual(entries[1].name.utf8) && entries[0].id != entries[1].id)
    var selectedNames: [[String: String]] = []
    for entry in entries {
        var unicode = TrainerProfileSelection()
        unicode.selectedID = entry.id
        unicode.reconcile(entries)
        precondition(entries.filter { $0.id == unicode.selectedID }.count == 1,
                     "two canonical-equivalent rows appeared selected")
        let selected = unicode.selectedEntry(in: entries)!
        precondition(selected.name.utf8.elementsEqual(entry.name.utf8), "selection changed the command name bytes")
        selectedNames.append(["id": selected.id, "name": selected.name])

        let other = entries.filter { $0.id != entry.id }
        unicode.selectedID = other[0].id
        unicode.draftName = entry.name
        let saved = unicode.beginSave()!
        unicode.completeSave(saved, succeeded: true)
        unicode.reconcile(other)
        precondition(unicode.savedNameToSelect != nil && unicode.selectedID == other[0].id,
                     "another spelling satisfied a pending save acknowledgement")
        unicode.reconcile(entries)
        precondition(unicode.savedNameToSelect == nil && unicode.selectedID == entry.id,
                     "save acknowledgement selected the canonical-equivalent row")
        unicode.reconcile(other)
        precondition(unicode.selectedID == other[0].id && unicode.selectedID != entry.id,
                     "deleting one spelling retained its stale selected identity")
    }
    selections.append(["game": fixture["game"]!, "selections": selectedNames])
}
try JSONSerialization.data(withJSONObject: selections).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
print("profile_selection_workflow_ok")
''',
        encoding="utf-8",
    )
    binary = folder / "selection"
    compile_swift_test(
        modules=[SwiftModule(SWIFT_CORE_MODULE, [
            SOURCE, ROOT / "Sources/Core/UI/Components/TrainerSheetLifetime.swift",
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift", ROOT / "Sources/Core/Runtime/BackendWire.swift",
        ])],
        harness_sources=[main],
        output=binary,
        flags=(),
        swiftc=swiftc,
        cwd=ROOT,
    )
    subprocess.run([str(binary), str(fixture_path), str(selections_path)], check=True)
    for fixture in json.loads(selections_path.read_text()):
        game = fixture["game"]
        store = stores[game]
        selections = fixture["selections"]
        assert {row["name"] for row in selections} == set(names)
        for selection in selections:
            name = selection["name"]
            loaded = store.load(name)
            assert loaded["settings"]["invincibility"] is bool(names.index(name))
            assert selection["id"] == store.path(name).stem
        removed, survivor = selections
        store.delete(removed["name"])
        remaining = store.list()
        assert len(remaining) == 1 and remaining[0]["id"] == survivor["id"]
        assert remaining[0]["name"] == survivor["name"]
        assert store.path(survivor["name"]).read_bytes() == originals[game][survivor["name"]]
        assert not store.path(removed["name"]).exists()
        store.delete(survivor["name"])
        assert store.list() == []
    for game, store in stores.items():
        version = store.schema_version + 1
        original = (
            '{\r\n  "schemaVersion": '
            + str(version)
            + ', "name": "Original", "future": {"precise": 4.1234567890123456789, "name":"Nested"}\r\n}\r\n'
        ).encode()
        source = store.path("Original")
        source.write_bytes(original)
        (row,) = store.list()
        assert row["newerSchemaVersion"] == str(version) and row["name"] == "Original"
        assert row["id"] == source.stem and source.read_bytes() == original
        assert b64decode(store.manage_newer("export", row["id"])["profileBytes"]) == original
        copied = store.manage_newer("copy", row["id"], "Other")["profiles"]
        assert source.read_bytes() == original
        copy = store.path("Other")
        assert copy.read_bytes() == original.replace(b'"Original"', b'"Other"')
        assert next(item for item in copied if item["name"] == "Other")["id"] == copy.stem
        try:
            store.manage_newer("copy", row["id"], "Other")
        except Exception:
            pass
        else:
            raise AssertionError("copy replaced an existing identity")
        for name in ("Original", "Other"):
            try:
                store.load(name)
            except Exception:
                pass
            else:
                raise AssertionError("a newer format was loaded for use")
        remaining = store.manage_newer("delete", row["id"])["profiles"]
        assert not source.exists() and len(remaining) == 1 and remaining[0]["id"] == copy.stem
    print("profile_store_unicode_identity_ok")
