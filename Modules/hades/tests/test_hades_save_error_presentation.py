"""Resolve real Hades I Swift Save decoding errors in the Host's two locales."""

MGT_PLATFORM = "macos"

import json
from pathlib import Path
import shutil
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
LOCALIZATION = MODULE / "frontend/Presentation/Localization"
LANGUAGES = ("en", "zh-CN")
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(MODULE / "tests/fixtures")]
from build_inputs import source_tree_entries
from hades_save import build_save, container, lua
from macos_fixture_policy import launch_fixture
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

HARNESS = r'''
import Foundation

@MainActor
@main struct SaveErrorPresentation {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func bytes(_ file: String) throws -> Data {
            try Data(contentsOf: directory.appendingPathComponent(file))
        }

        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        let registered = localization.registerModulePresentation(prefix: "hades.") {
            HadesPresentation.text($0, language: $2, arguments: $1)
        }
        precondition(registered, "Hades presentation resolver did not register")
        _ = try HadesSaveDocument(decoding: bytes("valid"))

        // Deliberately pin case-specific messages rather than deriving the
        // expected strings from the same catalogs used by the resolver.
        let cases = [
            ("checksum", "checksumMismatch",
             "This Hades save file failed checksum verification.", "此 Hades 存档文件的校验和不匹配。"),
            ("version", "unsupportedVersion",
             "This Hades save version is unsupported; version 16 is required.", "此 Hades 存档版本不受支持，仅支持版本 16。"),
            ("format", "invalidFormat",
             "This save file does not match the supported Hades format.", "此存档文件不符合受支持的 Hades 格式。"),
        ]
        for (file, expectedKey, english, chinese) in cases {
            let input = try bytes(file)
            do {
                _ = try HadesSaveDocument(decoding: input)
                fatalError("\(file): accepted invalid save")
            } catch let failure as SaveFailure {
                let key = "hades.saveEditor.error." + expectedKey
                precondition(failure.code == "save_editor_invalid" && failure.presentation == key,
                             "\(file): unexpected error \(failure.code) / \(failure.presentation)")
                let token = TrainerTextToken(key: failure.presentation)
                for (language, expected) in [(TrainerPresentationLanguage.en, english), (.zhCN, chinese)] {
                    localization.language = language
                    let message = localization.string(token)
                    precondition(message == expected,
                                 "\(file) / \(language.rawValue): got \(message), expected \(expected)")
                }
            }
        }
    }
}
'''


def check_catalogs():
    prefix = "hades.saveEditor.error"
    keys = {}
    for language in LANGUAGES:
        path = LOCALIZATION / f"hades.{language}.json"
        entries = json.loads(path.read_text(encoding="utf-8"))["entries"]
        assert prefix not in entries, f"{language}: generic raw-error wrapper returned"
        keys[language] = {key for key in entries if key.startswith(prefix + ".")}
        for key in keys[language]:
            assert entries[key].strip() and entries[key] != key, (language, key)
    assert keys["en"] == keys["zh-CN"], keys["en"] ^ keys["zh-CN"]


if __name__ == "__main__":
    check_catalogs()
    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-error-") as folder:
        directory = Path(folder)
        valid = build_save(state={})
        (directory / "valid").write_bytes(valid)
        (directory / "checksum").write_bytes(valid[:4] + bytes([valid[4] ^ 1]) + valid[5:])
        (directory / "version").write_bytes(container(b"\x01" + lua({}), version=17))
        (directory / "format").write_bytes(b"BAD!" + valid[4:])
        harness, binary = directory / "main.swift", directory / "save-error-presentation"
        harness.write_text(HARNESS, encoding="utf-8")
        # Build the source directly: the product layout loader still imports Backend/core.
        core = [path for path in source_tree_entries(ROOT, ROOT / "Sources/Core") if path.suffix == ".swift"]
        compile_swift_test(
            modules=[SwiftModule(SWIFT_CORE_MODULE, core)],
            harness_sources=[
                ROOT / "Sources/Backend/Save/SaveFiles.swift",
                MODULE / "worker/HadesSaveDocument.swift",
                MODULE / "frontend/HadesPresentation.swift",
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                harness,
            ],
            output=binary,
        )
        resources = directory / "Modules/hades"
        resources.mkdir(parents=True)
        for language in LANGUAGES:
            filename = f"hades.{language}.json"
            shutil.copy2(LOCALIZATION / filename, resources / filename)
        launch_fixture([binary, directory], journey="hades.save_error_presentation", provisional=True, check=True)
    print("hades_save_error_presentation_ok (checksum, version, format; en and zh-CN)")
