import Foundation

/// The first connection to a running Hades: Core's Rosetta bootstrap with the
/// verified build's executable, update boundary and packaged mailbox library.
enum HadesDirect {
    static let mode = DirectBootstrapBridge.mode
    private static let bridge = DirectBootstrapBridge()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try bridge.handoff(request, target: target)
    }

    static func serve() -> Int32 { RosettaDirectBootstrap.serve(plan: plan) }

    private struct Symbols: Decodable {
        struct Symbol: Decodable { let rva: UInt64, prefix: String? }
        let symbols: [String: Symbol]
    }
    private struct Manifest: Decodable {
        struct Build: Decodable { let uuid: UUID }
        let supportedBuild: Build
    }
    private struct Unsupported: Error {}

    /// Immediately after `subq $0x58, %rsp` in HadesApp::Update, where the stack
    /// frame is established and past the prologue the mailbox hook verifies.
    private static let updateSymbol = "_ZN3sgg8HadesApp6UpdateEf", boundaryOffset: UInt64 = 0x11

    private static func plan() throws -> RosettaDirectPlan {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let build = try JSONDecoder().decode(Manifest.self, from: BackendFiles.moduleManifestData(at: WorkerConfiguration.manifestURL))
        let table = try JSONDecoder().decode(
            Symbols.self, from: Data(contentsOf: module.appendingPathComponent("backend/symbols.json")))
        guard let update = table.symbols[updateSymbol] else { throw Unsupported() }
        return RosettaDirectPlan(
            identities: [RosettaDirectPlan.Identity(image: .main, uuid: build.supportedBuild.uuid)],
            code: table.symbols.values.compactMap { symbol in
                symbol.prefix.map { RosettaDirectPlan.Code(rva: symbol.rva, hex: $0) }
            },
            boundary: .executable(rva: update.rva + boundaryOffset),
            thread: .named("MainThread"),
            helper: module.appendingPathComponent("native/libMGTHadesCommandMailbox.dylib"),
            bootstrap: "MGTCommandMailboxBootstrap",
            arguments: [.image(.main), .socketPath, .output, .capacity])
    }
}
