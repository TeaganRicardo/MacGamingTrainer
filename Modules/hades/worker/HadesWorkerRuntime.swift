import Foundation

/// Build-time dependencies only. Nothing in a Host request or the environment
/// can name a provider, an executable or a replacement route.
enum HadesWorkerRuntime {
    static func direct(_ target: BackendTarget, game: UUID) throws -> any HadesDirectMailbox {
        try HadesResidentMailbox(target, game: game, module: WorkerConfiguration.manifestURL.deletingLastPathComponent()) {
            try HadesDirect.handoff($0, target: target)
        }
    }

    static func launch(_ url: URL) throws {
        try WorkerSteamLaunch.open(url)
    }
}
