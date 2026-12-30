import Foundation

/// Cold first connection to a running ARM64 Demonic Mahjong process via Core's
/// `Arm64MachBootstrap`. Loads the packaged mailbox dylib and starts the Unity
/// main-queue consumer without patching game code or modifying `globalgamemanagers`.
enum MahjongDirectBootstrap {
    static let mode = DirectBootstrapBridge.mode
    #if canImport(Darwin) && arch(arm64)
    private static let bridge = DirectBootstrapBridge()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try bridge.handoff(request, target: target)
    }

    static func serve() -> Int32 {
        Arm64MachBootstrap.serve(plan: plan)
    }


    /// Layout of `MGTDirectBootstrapArgs` in `Modules/demonic_mahjong/native/CommandMailbox.c`.
    private enum ArgsLayout {
        static let socketPath = Arm64BootstrapHeader.byteCount
        static let output: UInt64 = 304
        static let outputCapacity = 4096
        static let size = 4400
    }

    private static func plan() throws -> Arm64MachPlan {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let helper = module.appendingPathComponent("native/libMGTDemonicMahjong.dylib")
        let declaredUUID = try BackendFiles.supportedBuildUUID(at: WorkerConfiguration.manifestURL)
        return Arm64MachPlan(
            executableUUID: declaredUUID,
            code: [],
            helper: helper,
            entrySymbol: "MGTCommandMailboxDirectEntry",
            completion: .init(
                doneOffset: Arm64BootstrapHeader.doneOffset,
                statusOffset: Arm64BootstrapHeader.statusOffset,
                outputOffset: ArgsLayout.output,
                outputCapacity: ArgsLayout.outputCapacity
            ),
            notReadyStatus: -4,
            makeArguments: { context in
                var data = Arm64BootstrapHeader.arguments(size: ArgsLayout.size, imageBase: context.imageBase,
                    deadlineNanoseconds: context.deadlineNanoseconds, helperUUID: context.helperUUID)
                data.mgtPut(context.socketPath, at: ArgsLayout.socketPath)
                return data
            }
        )
    }
    #else
    static func serve() -> Int32 { 64 }
    #endif
}
