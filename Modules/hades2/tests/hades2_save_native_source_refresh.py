"""Prove that typeahead reuses installed-source bytes and each deliberate Detail rereads them."""
from hashlib import sha256
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_setup import stage
from fixtures.hades2_save import save_bytes
from headless_worker import WorkerSession


def exercise(worker):
    scene = "NemesisRefreshScene01"
    with TemporaryDirectory(prefix="mgt-hades2-native-refresh-") as temporary:
        base = Path(temporary).resolve()
        stage(base, "editor", Path(__file__).resolve().parents[1])
        game = base / "native-game/Contents/Resources/Content"
        scripts = game / "Scripts"
        scripts.mkdir()
        reset = scripts / "StoryResetData.lua"
        reset_bytes = b'StoryResetData = { TextLines = { "NemesisRefreshScene01" } }\n'
        reset.write_bytes(reset_bytes)
        npc = scripts / "NPCData_Nemesis.lua"
        npc.write_text('NemesisRefreshScene01 = {\n { Cue = "/VO/Nemesis_Refresh01", Text = "Authored fallback" },\n}\n')
        def row(line):
            return ('{ Texts = [\n { Id = "Nemesis_Refresh01" DisplayName = "' + line +
                    '" Speaker = "Nemesis" Event = "NemesisRefreshScene01" }\n] }\n')
        files = {}
        for language, line in (("en", "first source line"), ("zh-CN", "第一条源文本")):
            folder = game / "Game/Text" / language
            folder.mkdir()
            files[language] = folder / ("_NPCData_Nemesis." + language + ".sjson")
            files[language].write_text(row(line))
        manifest = base / "module.json"
        resources = json.loads(manifest.read_bytes())["appResources"]
        decl = base / next(r["destination"] for r in resources if r["source"] == "@supportedBuild/installed_source_hashes.json")
        def declaration(digest):
            decl.write_text(json.dumps({"owners": {"storyReset": {"files": {"StoryResetData.lua": digest}}}}))

        reset_hash = sha256(reset_bytes).hexdigest()
        declaration(reset_hash)
        source = base / "saves/Profile1.sav"
        original = save_bytes([{"GameState": {"TextLinesRecord": {scene: True}}, "CurrentRun": {}}])
        source.write_bytes(original)
        other = base / "saves/Profile2.sav"
        other_original = save_bytes([{"GameState": {"TextLinesRecord": {scene: False}}, "CurrentRun": {}}])
        other.write_bytes(other_original)
        trace = base / "installed-source-reads.txt"
        trace.touch()
        def reads():
            return [Path(line).resolve() for line in trace.read_text().splitlines()]
        expected = {reset, npc, *files.values()}
        with WorkerSession([worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest) as session:
            def send(verb, **params):
                reply = session.send({"id": str(len(session.steps)), "command": "save_editor_" + verb, "params": own | params})
                assert reply["ok"], (verb, reply)
                return reply["result"]
            def query(term):
                return send("query", domain="investigate", search=term, language="en", offset=0, limit=20)
            own = {}
            opened = send("open", source={"rootId": "main", "relativePath": source.name})
            own = {k: opened[k] for k in ("workspaceId", "baselineGeneration")}
            before = len(reads())
            first = query("Nemesis")
            assert first["total"] >= 1 and first["sourceStatus"] == "available"
            assert set(reads()[before:]) == expected
            assert first["sourceProvenance"]["storyResetSHA256"] == reset_hash
            cold = len(reads())
            for term in ("Nemesis", "first", "RefreshScene"):
                page = query(term)
                assert page["total"] >= 1 and page["sourceIdentity"] == first["sourceIdentity"]
            assert len(reads()) == cold, f"unchanged typeahead read {len(reads()) - cold} source files"

            # Reuse the parsed sources, not another workspace's playback observation.
            first_owner, own = own, {}
            opened = send("open", source={"rootId": "main", "relativePath": other.name})
            own = {k: opened[k] for k in ("workspaceId", "baselineGeneration")}
            second = query(scene)
            assert second["sourceIdentity"] == first["sourceIdentity"]
            observed = next(r for r in first["items"] if r["rawId"] == scene)
            separate = next(r for r in second["items"] if r["rawId"] == scene)
            assert (observed["status"], separate["status"]) == ("recorded", "notRecorded") and len(reads()) == cold
            send("close")
            own = first_owner

            english = files["en"]
            english.write_text(row("updated native evidence"))
            changed = query("updated native evidence")
            assert changed["total"] == 1 and changed["sourceIdentity"] != first["sourceIdentity"]
            assert set(reads()[cold:]) == expected
            # Same size and mtime do not conceal an atomic replacement.
            stamp = english.stat()
            replacement = english.with_suffix(".new")
            replacement.write_text(row("revised native evidence"))
            assert replacement.stat().st_size == stamp.st_size
            os.utime(replacement, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            replacement.replace(english)
            changed_again = query("revised native evidence")
            assert changed_again["total"] == 1 and changed_again["sourceIdentity"] != changed["sourceIdentity"]

            extra = english.parent / "Extra.en.sjson"
            extra.write_text('{ Texts = [{ Id = "Extra" DisplayName = "A separate scene" }] }')
            added = query("Nemesis")
            assert added["sourceIdentity"] != changed_again["sourceIdentity"]
            extra.unlink()
            assert query("Nemesis")["sourceIdentity"] == changed_again["sourceIdentity"]

            # Even an in-place edit with the original size and mtime changes ctime.
            stamp = english.stat()
            english.write_text(row("altered native evidence"))
            os.utime(english, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            current = english.stat()
            assert (current.st_ino, current.st_size, current.st_mtime_ns) == (
                stamp.st_ino, stamp.st_size, stamp.st_mtime_ns)
            assert current.st_ctime_ns != stamp.st_ctime_ns
            altered = query("altered native evidence")
            assert altered["total"] == 1 and altered["sourceIdentity"] != changed_again["sourceIdentity"]

            for _ in range(2):
                before = len(reads())
                detail = send("detail", entryId="investigate:" + scene, language="en")
                assert detail["lines"][0]["en"] == ["altered native evidence"]
                assert detail["sourceIdentity"] == altered["sourceIdentity"]
                assert set(reads()[before:]) == expected, "Detail reused typeahead instead of reading the original files"

            def unavailable(status, digest):
                before = len(reads())
                page = query("altered native evidence")
                assert page["sourceStatus"] == status and page["total"] == 0
                assert page["sourceProvenance"]["storyResetSHA256"] == digest
                assert len(reads()) > before
                # The identity describes captured files, not the separate declaration.
                assert (page["sourceIdentity"] == altered["sourceIdentity"]) is (digest == reset_hash)
                detail = send("detail", entryId="investigate:" + scene, language="en")
                assert detail["sourceStatus"] == status and detail["lines"] == []
                assert detail["canStage"] is False and detail["stageID"] == ""

            # These are independent of the localization stamp case. Neither a
            # changed declaration nor bad/missing installed bytes can inherit trust.
            declaration("0" * 64)
            unavailable("mismatch", reset_hash)
            declaration(reset_hash)
            tampered = reset_bytes.replace(b"Refresh", b"ReFRESH")
            assert tampered != reset_bytes and len(tampered) == len(reset_bytes)
            source_stamp = reset.stat()
            reset.write_bytes(tampered)
            os.utime(reset, ns=(source_stamp.st_atime_ns, source_stamp.st_mtime_ns))
            unavailable("mismatch", sha256(tampered).hexdigest())
            reset.unlink()
            unavailable("missing", None)
            reset.write_bytes(reset_bytes)
            restored = query("altered native evidence")
            assert restored["sourceStatus"] == "available" and restored["total"] == 1
            assert restored["sourceIdentity"] == altered["sourceIdentity"]
            assert source.read_bytes() == original and other.read_bytes() == other_original
        print("hades2_swift_native_source_refresh_exact_bytes_and_fresh_details_ok", flush=True)
