import Foundation

/// The first connection to a running Hades II: Core's arm64 Mach bootstrap with
/// the verified build's executable, symbol prefixes, packaged mailbox library,
/// and native query library arguments.
enum Hades2Direct {
    static let mode = "--bootstrap-mailbox"
    private static let child = MailboxBootstrapChild()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try child.handoff(request, target: target, mode: mode)
    }

    static func serve() -> Int32 { Arm64MachBootstrap.serve(plan: plan) }

    private struct Symbols: Decodable {
        struct Symbol: Decodable { let rva: UInt64, prefix: String? }
        let symbols: [String: Symbol]
    }
    private struct Manifest: Decodable {
        struct Build: Decodable { let uuid: UUID }
        let supportedBuild: Build
    }

    /// Layout of `MGTDirectBootstrapArgs` in `Modules/hades2/native/CommandMailbox.c`.
    private enum ArgsLayout {
        static let version: UInt32 = 1
        static let done: UInt64 = 4, status: UInt64 = 8
        static let imageBase = 16, deadlineNS = 24, mailboxUUID = 32, queryUUID = 48
        static let queryPath = 64, queryPathCapacity = 1024
        static let socketPath = 1088, output: UInt64 = 1344, outputCapacity = 4096
        static let size = 5440
    }

    private static func plan() throws -> Arm64MachPlan {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let helper = module.appendingPathComponent("native/libMGTCommandMailbox.dylib")
        let query = module.appendingPathComponent("native/libMGTNativeEffectQuery.dylib").resolvingSymlinksInPath()
        guard query.path.utf8.count < ArgsLayout.queryPathCapacity,
              let queryUUID = Arm64MachBootstrap.packagedDylibUUID(at: query) else {
            throw DirectBootstrapRefusal.incompatible("Missing or unreadable Hades II native query helper")
        }
        let build = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: WorkerConfiguration.manifestURL))
        let table = try JSONDecoder().decode(
            Symbols.self, from: Data(contentsOf: module.appendingPathComponent("backend/symbols.json")))
        return Arm64MachPlan(
            executableUUID: build.supportedBuild.uuid,
            code: table.symbols.compactMap { name, symbol in
                symbol.prefix.map { DirectBootstrapCodeCheck(rva: symbol.rva, hex: $0, label: name) }
            },
            helper: helper,
            entrySymbol: "MGTCommandMailboxDirectEntry",
            completion: .init(doneOffset: ArgsLayout.done, statusOffset: ArgsLayout.status,
                              outputOffset: ArgsLayout.output, outputCapacity: ArgsLayout.outputCapacity),
            makeArguments: { context in
                var data = Data(count: ArgsLayout.size)
                data.put(ArgsLayout.version, at: 0)
                data.put(context.imageBase, at: ArgsLayout.imageBase)
                data.put(context.deadlineNanoseconds, at: ArgsLayout.deadlineNS)
                data.put(context.helperUUID.uuid, at: ArgsLayout.mailboxUUID)
                data.put(queryUUID.uuid, at: ArgsLayout.queryUUID)
                data.put(query.path, at: ArgsLayout.queryPath)
                data.put(context.socketPath, at: ArgsLayout.socketPath)
                return data
            }
        )
    }
}

private extension Data {
    mutating func put<Value>(_ value: Value, at offset: Int) {
        Swift.withUnsafeBytes(of: value) { replaceSubrange(offset..<(offset + $0.count), with: $0) }
    }

    /// The terminating zero comes from the cleared buffer.
    mutating func put(_ text: String, at offset: Int) {
        replaceSubrange(offset..<(offset + text.utf8.count), with: Data(text.utf8))
    }
}
