
import Foundation

@MainActor
@main struct SaveErrorPresentation {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func bytes(_ file: String) throws -> Data {
            try Data(contentsOf: directory.appendingPathComponent(file))
        }

        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        let pack = try GamePackLocation.loadStandalonePack(at: directory.appendingPathComponent("Hades.pack"))
        let table = TrainerModuleStringTable(packLocation: pack)
        let registered = localization.registerModulePresentation(prefix: "hades.") {
            table.string($0, language: $2, arguments: $1)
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
