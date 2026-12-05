"""Profile selection follows acknowledged inventories without losing name drafts."""
from base64 import b64decode
from pathlib import Path
import json
import shutil
import subprocess
import sys
import tempfile
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))
from games.hades.profiles import HadesProfileStore
from games.hades.schema import DEFAULT_PREFERENCES, PREFERENCE_SCHEMA_VERSION
from games.hades2.preferences import Hades2PreferenceStore
from games.hades2.profile_service import Hades2ProfileService, PROFILE_SCHEMA_VERSION

SOURCE = ROOT / "Sources/Core/UI/Components/TrainerProfileSelection.swift"
swiftc = shutil.which("swiftc")
if not swiftc:
    raise SystemExit("swiftc required")

with tempfile.TemporaryDirectory(prefix="mgt-profile-selection-") as directory:
    folder = Path(directory)
    # Use both real stores to supply the Swift inventory. Existing files keep
    # their original name bytes, schema and payload throughout list/selection.
    stores = {
        "hades": HadesProfileStore(folder / "hades"),
        "hades2": Hades2ProfileService(folder / "hades2"),
    }
    names = ["Caf\u00e9", "Cafe\u0301"]
    fixtures = []
    originals = {}
    for game, store in stores.items():
        defaults = DEFAULT_PREFERENCES if game == "hades" else Hades2PreferenceStore.defaults()
        for index, name in enumerate(names):
            store.save(name, {**defaults, "invincibility": bool(index)})
        originals[game] = {name: store.path(name).read_bytes() for name in names}
        rows = store.list()
        assert {row["name"] for row in rows} == set(names)
        assert len({row["id"] for row in rows}) == 2
        assert all(row["id"] == store.path(row["name"]).stem for row in rows)
        assert type(store)(store.root).list() == rows, "identity changed after reopening the store"
        assert {name: store.path(name).read_bytes() for name in names} == originals[game]
        assert all("id" not in json.loads(data) for data in originals[game].values())
        fixtures.append({"game": game, "profiles": rows})
    fixture_path = folder / "profiles.json"
    fixture_path.write_text(json.dumps(fixtures), encoding="utf-8")
    selections_path = folder / "selections.json"
    main = folder / "main.swift"
    main.write_text(r'''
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

// Completion and inventory publications may arrive in either order.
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
// Swift's canonical equality must never be a row identity or delete target.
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

        // A successful save selects only its own spelling, even when the
        // equivalent display name already exists in an earlier inventory.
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
''', encoding="utf-8")
    binary = folder / "selection"
    # Portable: the Linux lane has no SwiftUI/AppKit, so this compiles only these
    # Foundation-level files.
    compile_swift_test(
        modules=[SwiftModule(SWIFT_CORE_MODULE, [SOURCE, ROOT / "Sources/Core/UI/Components/TrainerSheetLifetime.swift"])],
        harness_sources=[main], output=binary, flags=(), swiftc=swiftc, cwd=ROOT,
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
            payload = loaded if game == "hades" else loaded["desired"]
            assert payload["invincibility"] is bool(names.index(name))
            assert selection["id"] == store.path(name).stem
        # Execute the exact command name emitted by Swift. Only its identity
        # disappears; the equivalent remaining name and file are preserved.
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
        version = (PREFERENCE_SCHEMA_VERSION if game == "hades" else PROFILE_SCHEMA_VERSION) + 1
        original = ('{\r\n  "schemaVersion": ' + str(version)
                    + ', "name": "Original", "future": {"precise": 4.1234567890123456789, "name":"Nested"}\r\n}\r\n').encode()
        source = store.path("Original")
        source.write_bytes(original)
        row, = store.list()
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

# Both modules bind the same workflow. Contents, transport and shortcut
# compatibility remain at the game boundary; Core never decodes a profile.
for path, start, end in (
    ("Modules/hades/frontend/HadesManagement.swift", "struct HadesProfileManagerView", "struct HadesDiagnosticsView"),
    ("Modules/hades2/frontend/Views/Hades2ManagementViews.swift", "struct Hades2ProfileManagerView", "struct Hades2DiagnosticsView"),
):
    source = (ROOT / path).read_text()
    adapter = source[source.index(start):source.index(end)]
    assert "TrainerProfileManagerView(" in adapter
    assert "Picker(" not in adapter and "TrainerSheetScaffold(" not in adapter
    for command in ("model.listProfiles", "model.saveProfile", "model.loadProfile", "model.deleteProfile"):
        assert command in adapter
    assert "ManagementError(model, localization: localization)" in adapter

hades2 = (ROOT / "Modules/hades2/frontend/Views/Hades2ManagementViews.swift").read_text()
assert "model.profileShortcutWarning.map" in hades2
assert ".onDisappear { model.clearProfileShortcutWarning() }" in hades2
print("profile_manager_module_adapters_ok")
