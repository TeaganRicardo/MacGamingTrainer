import Foundation

/// Cold first connection to a running ARM64 DAVE THE DIVER process via Core's
/// `Arm64MachBootstrap`. Loads the packaged mailbox dylib and starts the Unity
/// main-queue consumer without patching game code or modifying `globalgamemanagers`.
enum DaveDirectBootstrap {
    static let mode = "--bootstrap-mailbox"
    #if canImport(Darwin) && arch(arm64)
    private static let child = MailboxBootstrapChild()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try child.handoff(request, target: target, mode: mode)
    }

    static func serve() -> Int32 {
        Arm64MachBootstrap.serve(plan: plan)
    }

    private struct Manifest: Decodable {
        struct Build: Decodable { let uuid: UUID }
        let supportedBuild: Build
    }

    /// Layout of `MGTDirectBootstrapArgs` in `Modules/dave_the_diver/native/CommandMailbox.c`.
    private enum ArgsLayout {
        static let version: UInt32 = 1
        static let done: UInt64 = 4
        static let status: UInt64 = 8
        static let imageBase = 16
        static let deadlineNS = 24
        static let mailboxUUID = 32
        static let socketPath = 48
        static let output: UInt64 = 304
        static let outputCapacity = 4096
        static let size = 4400
    }

    private static func plan() throws -> Arm64MachPlan {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let helper = module.appendingPathComponent("native/libMGTCommandMailbox.dylib")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: WorkerConfiguration.manifestURL))
        return Arm64MachPlan(
            executableUUID: manifest.supportedBuild.uuid,
            code: [],
            helper: helper,
            entrySymbol: "MGTCommandMailboxDirectEntry",
            completion: .init(
                doneOffset: ArgsLayout.done,
                statusOffset: ArgsLayout.status,
                outputOffset: ArgsLayout.output,
                outputCapacity: ArgsLayout.outputCapacity
            ),
            notReadyStatus: -4,
            makeArguments: { context in
                var data = Data(count: ArgsLayout.size)
                data.put(ArgsLayout.version, at: 0)
                data.put(context.imageBase, at: ArgsLayout.imageBase)
                data.put(context.deadlineNanoseconds, at: ArgsLayout.deadlineNS)
                data.put(context.helperUUID.uuid, at: ArgsLayout.mailboxUUID)
                data.put(context.socketPath, at: ArgsLayout.socketPath)
                return data
            }
        )
    }
    #else
    static func serve() -> Int32 { 64 }
    #endif
}

#if canImport(Darwin) && arch(arm64)
private extension Data {
    mutating func put<Value>(_ value: Value, at offset: Int) {
        Swift.withUnsafeBytes(of: value) { replaceSubrange(offset..<(offset + $0.count), with: $0) }
    }

    mutating func put(_ text: String, at offset: Int) {
        replaceSubrange(offset..<(offset + text.utf8.count), with: Data(text.utf8))
    }
}
#endif
