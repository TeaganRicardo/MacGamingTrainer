#if canImport(Darwin)
import Foundation

/// The first connection to a running Dead Cells: Core's Rosetta bootstrap
/// with the verified executable, the SDL frame boundary and the packaged
/// mailbox library.
enum DeadCellsDirect {
    static let mode = "--bootstrap-mailbox"
    static let helper = "native/libMGTDeadCellsCommandMailbox.dylib"
    private static let child = MailboxBootstrapChild()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try child.handoff(request, target: target, mode: mode)
    }

    static func serve() -> Int32 { RosettaDirectBootstrap.serve(plan: plan) }

    private struct Manifest: Decodable {
        struct Build: Decodable { let uuid: UUID }
        let supportedBuild: Build
    }

    /// The game has no update function of its own to stop in: HashLink runs
    /// its frame and presents it through sdl.hdll, which calls libSDL2's
    /// SDL_GL_SwapWindow once per frame on the main thread (#1314). Its entry
    /// is the one-time stop; the consumer then rebinds sdl.hdll's import of
    /// it for the per-frame pump. The main thread is the process's first:
    /// it carries no pthread name of its own.
    static let boundaryImage = "libSDL2-2.0.0.dylib", boundaryExport = "SDL_GL_SwapWindow"

    /// Only the executable's identity comes from module.json. The consumer
    /// checks libhl, sdl.hdll, libSDL2 and the loaded bytecode itself before
    /// it changes anything, and refuses (-1) when one differs.
    static func plan() throws -> RosettaDirectPlan {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let build = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: WorkerConfiguration.manifestURL))
        return RosettaDirectPlan(
            identities: [RosettaDirectPlan.Identity(image: .main, uuid: build.supportedBuild.uuid)],
            code: [],
            boundary: .export(boundaryExport, image: .file(boundaryImage), offset: 0),
            thread: .first,
            helper: module.appendingPathComponent(helper),
            bootstrap: "MGTCommandMailboxBootstrap",
            arguments: [.image(.main), .socketPath, .output, .capacity])
    }
}
#endif
