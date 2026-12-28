import Foundation

/// A thin module adapter for the existing shared ARM64 mailbox bootstrap.
/// Admission, executable provenance and recovery remain with Transport;
/// the shared SDK owns the bootstrap and its live target checks.
enum LiesOfPDirect {
    static let mode = DirectBootstrapBridge.mode
    #if canImport(Darwin) && arch(arm64)
    private static let bridge = DirectBootstrapBridge()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try bridge.handoff(request, target: target)
    }

    static func serve() -> Int32 {
        Arm64MachBootstrap.serve(plan: plan)
    }


    /// The native entry uses the existing MGTArm64BootstrapHeader v1 layout.
    private enum ArgsLayout {
        static let socketPath = Arm64BootstrapHeader.byteCount
        static let output: UInt64 = 304
        static let outputCapacity = 4096
        static let size = 4400
    }

    private static func plan() throws -> Arm64MachPlan {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let helper = module.appendingPathComponent("native/libMGTLiesOfP.dylib")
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
