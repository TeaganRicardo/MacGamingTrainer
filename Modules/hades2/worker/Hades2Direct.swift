import Darwin
import Foundation

/// The first connection to a running Hades II: Core's arm64 Mach bootstrap with
/// the verified build's executable, symbol prefixes, packaged mailbox library,
/// and native query library arguments.
enum Hades2Direct {
    static let mode = DirectBootstrapBridge.mode
    private static let bridge = DirectBootstrapBridge()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try bridge.handoff(request, target: target)
    }

    static func serve() -> Int32 { Arm64MachBootstrap.serve(plan: plan) }

    private struct Symbols: Decodable {
        struct Symbol: Decodable { let rva: UInt64, prefix: String? }
        let symbols: [String: Symbol]
    }

    /// Layout of `MGTDirectBootstrapArgs` in `Modules/hades2/native/CommandMailbox.c`.
    private enum ArgsLayout {
        static let queryUUID = Arm64BootstrapHeader.byteCount
        static let queryPath = 64, queryPathCapacity = 1024
        static let socketPath = 1088, output: UInt64 = 1344, outputCapacity = 4096
        static let size = 5440
    }

    private static func plan() throws -> Arm64MachPlan {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let helper = module.appendingPathComponent("native/libMGTCommandMailbox.dylib")
        let query = module.appendingPathComponent("native/libMGTNativeEffectQuery.dylib").resolvingSymlinksInPath()
        guard query.path.utf8.count < ArgsLayout.queryPathCapacity,
              let queryUUID = packagedImageUUID(at: query, cpu: CPU_TYPE_ARM64) else {
            throw DirectBootstrapRefusal.incompatible("Missing or unreadable Hades II native query helper")
        }
        let declaredUUID = try BackendFiles.supportedBuildUUID(at: WorkerConfiguration.manifestURL)
        let table = try JSONDecoder().decode(
            Symbols.self, from: Data(contentsOf: module.appendingPathComponent("backend/symbols.json")))
        return Arm64MachPlan(
            executableUUID: declaredUUID,
            code: table.symbols.compactMap { name, symbol in
                symbol.prefix.map { DirectBootstrapCodeCheck(rva: symbol.rva, hex: $0, label: name) }
            },
            helper: helper,
            entrySymbol: "MGTCommandMailboxDirectEntry",
            completion: .init(doneOffset: Arm64BootstrapHeader.doneOffset, statusOffset: Arm64BootstrapHeader.statusOffset,
                              outputOffset: ArgsLayout.output, outputCapacity: ArgsLayout.outputCapacity),
            makeArguments: { context in
                var data = Arm64BootstrapHeader.arguments(size: ArgsLayout.size, imageBase: context.imageBase,
                    deadlineNanoseconds: context.deadlineNanoseconds, helperUUID: context.helperUUID)
                data.mgtPut(queryUUID.uuid, at: ArgsLayout.queryUUID)
                data.mgtPut(query.path, at: ArgsLayout.queryPath)
                data.mgtPut(context.socketPath, at: ArgsLayout.socketPath)
                return data
            }
        )
    }
}
