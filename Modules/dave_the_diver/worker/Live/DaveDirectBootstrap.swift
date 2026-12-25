import Foundation

/// Cold first connection to a running ARM64 DAVE THE DIVER process via Core's
/// `Arm64MachBootstrap`. Loads the packaged mailbox dylib and starts the Unity
/// main-queue consumer without patching game code or modifying `globalgamemanagers`.
enum DaveDirectBootstrap {
    static let mode = DirectBootstrapBridge.mode
    #if canImport(Darwin) && arch(arm64)
    private static let bridge = DirectBootstrapBridge()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try bridge.handoff(request, target: target)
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
        let manifest = try JSONDecoder().decode(Manifest.self, from: BackendFiles.moduleManifestData(at: WorkerConfiguration.manifestURL))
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
                data.mgtPut(ArgsLayout.version, at: 0)
                data.mgtPut(context.imageBase, at: ArgsLayout.imageBase)
                data.mgtPut(context.deadlineNanoseconds, at: ArgsLayout.deadlineNS)
                data.mgtPut(context.helperUUID.uuid, at: ArgsLayout.mailboxUUID)
                data.mgtPut(context.socketPath, at: ArgsLayout.socketPath)
                return data
            }
        )
    }
    #else
    static func serve() -> Int32 { 64 }
    #endif
}
