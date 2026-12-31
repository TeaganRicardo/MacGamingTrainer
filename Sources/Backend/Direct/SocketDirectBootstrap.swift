import Foundation

/// The first connection to a running arm64 game whose mailbox library needs only
/// the socket path. `Arm64MachBootstrap` loads the packaged library and calls its
/// entry with `MGTSocketBootstrapArgs` from Native/CommandMailbox/Arm64BootstrapArgs.h.
struct SocketDirectBootstrap {
    /// The library's file name in the pack's native folder.
    let library: String
    private let bridge = DirectBootstrapBridge()

    init(library: String) { self.library = library }

    var helper: URL {
        WorkerConfiguration.manifestURL.deletingLastPathComponent().appendingPathComponent("native/" + library)
    }

    func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try bridge.handoff(request, target: target)
    }

    /// The exit status of a worker started in helper `mode`.
    func serve(_ mode: String) -> Int32 {
        #if canImport(Darwin) && arch(arm64)
        if mode == DirectBootstrapBridge.mode { return Arm64MachBootstrap.serve(plan: plan) }
        #endif
        return 64
    }

    #if canImport(Darwin) && arch(arm64)
    private enum Layout {
        static let socketPath = Arm64BootstrapHeader.byteCount
        static let output: UInt64 = 304, outputCapacity = 4096
        static let size = 4400
    }

    private func plan() throws -> Arm64MachPlan {
        Arm64MachPlan(
            executableUUID: try BackendFiles.supportedBuildUUID(at: WorkerConfiguration.manifestURL),
            code: [],
            helper: helper,
            entrySymbol: "MGTCommandMailboxDirectEntry",
            completion: .init(doneOffset: Arm64BootstrapHeader.doneOffset, statusOffset: Arm64BootstrapHeader.statusOffset,
                              outputOffset: Layout.output, outputCapacity: Layout.outputCapacity),
            makeArguments: { context in
                var data = Arm64BootstrapHeader.arguments(size: Layout.size, imageBase: context.imageBase,
                    deadlineNanoseconds: context.deadlineNanoseconds, helperUUID: context.helperUUID)
                data.mgtPut(context.socketPath, at: Layout.socketPath)
                return data
            }
        )
    }
    #endif
}
