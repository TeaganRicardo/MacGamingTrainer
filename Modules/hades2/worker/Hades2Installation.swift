import Foundation

/// Both pinned Save selection and detached scan use the same Steam resolver.
struct Hades2InstallSource {
    let target: SaveObject
    let name: String
    let identifier: String
    private let appID: String
    private let home: URL

    init(home: URL, manifest: SaveObject) throws {
        guard let target = manifest["targetApplication"] as? SaveObject,
              let name = target["processName"] as? String,
              let identifier = target["bundleIdentifier"] as? String,
              let appID = manifest["steamAppId"] as? String else { throw BackendTargetError.invalidManifest }
        self.home = home
        self.target = target
        self.name = name
        self.identifier = identifier
        self.appID = appID
    }

    func resolve(bundle: URL? = nil, executable: URL? = nil, verifyUniqueness: Bool = false) -> SteamBundleInstall {
        SteamBundleInstall.resolve(home: home, appID: appID, directory: name,
            appName: name + ".app", executableName: name, bundleID: identifier,
            selectedBundle: bundle, selectedExecutable: executable, verifyUniqueness: verifyUniqueness)
    }
}

/// Pin one installation for the worker. Only the absence of a running target
/// permits Steam discovery. Text is presentation, never evidence for a write.
enum Hades2Installation {
    case selected(bundle: URL, text: Hades2InstalledText)
    case missing
    case unavailable(Error)

    var text: Hades2InstalledText? {
        if case let .selected(_, index) = self { return index }
        return nil
    }

    var provider: Hades2SaveProvider {
        Hades2SaveProvider { id, language in text?.locationName(id, language) }
    }

    init(home: URL, manifest: SaveObject, probe: BackendTargetProbe? = nil) throws {
        let source = try Hades2InstallSource(home: home, manifest: manifest)
        let probe = try probe ?? BackendTargetProbe(targetApplication: source.target)
        func select(_ executable: URL?) -> Self {
            let install = source.resolve(executable: executable)
            // The resolver returns a conventional path even when no complete bundle exists.
            guard install.matches(executableName: source.name, bundleID: source.identifier) else {
                if executable != nil { return .unavailable(BackendTargetError.replaced) }
                return FileManager.default.fileExists(atPath: install.bundle.path)
                    ? .unavailable(BackendTargetError.identityUnavailable) : .missing
            }
            let root = install.bundle.resolvingSymlinksInPath()
            return .selected(bundle: root, text: Hades2InstalledText(game: root))
        }
        do {
            // A visible candidate with no readable executable is not an absent game.
            guard try probe.isRunning() else { self = select(nil); return }
            var selection: Self = .unavailable(BackendTargetError.identityUnavailable)
            _ = try probe.locate { selection = select($0.executable.url) }
            self = selection
        } catch {
            self = .unavailable(error)
        }
    }
}
