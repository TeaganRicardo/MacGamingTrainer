import Foundation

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
        guard let target = manifest["targetApplication"] as? SaveObject,
              let name = target["processName"] as? String,
              let identifier = target["bundleIdentifier"] as? String,
              let appID = manifest["steamAppId"] as? String else { throw BackendTargetError.invalidManifest }
        let probe = try probe ?? BackendTargetProbe(targetApplication: target)
        func select(_ executable: URL?) -> Self {
            let install = SteamBundleInstall.resolve(home: home, appID: appID, directory: name,
                appName: name + ".app", executableName: name, bundleID: identifier, selectedExecutable: executable)
            // The resolver returns a conventional path even when no complete bundle exists.
            guard install.matches(executableName: name, bundleID: identifier) else {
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
