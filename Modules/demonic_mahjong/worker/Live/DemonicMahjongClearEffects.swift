import Foundation

/// Native clear releases process speed and every save-bound persistent guard.
enum DemonicMahjongClearEffects {
    private static let packet = Data("clear_effects".utf8)

    // Clearing actual effects on Disconnect must not erase the desired speed;
    // Disable All and Quit explicitly do. Preserve that distinction in recovery.
    private struct Intent: Codable { let resetSpeedPreference: Bool }

    private struct NativeReceipt: Decodable {
        let command, owner: String
        let requested: Int
        let actual: Int?
        let status: DemonicMahjongNativeStatus?
    }

    static func mutation(resetSpeedPreference: Bool) throws -> DemonicMahjongMutation {
        let intent = Intent(resetSpeedPreference: resetSpeedPreference)
        return makeMutation(intent: intent, context: try JSONEncoder().encode(intent))
    }

    private static func makeMutation(intent: Intent, context: Data) -> DemonicMahjongMutation {
        .init(method: "clear_effects", packet: packet, proofContext: context, definiteRefusals: [:],
            admits: { $0.runtimeReady },
            decode: { data in
                guard let reply = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                      reply.command == "clear_effects", reply.owner == "process",
                      reply.requested == 1, reply.actual == 1,
                      let status = reply.status, status.consistent, status.runtimeReady,
                      status.healthGuardEnabled == false, status.soulGuardEnabled == false,
                      status.healthGuard != true, status.soulGuard != true,
                      status.drawGuardEnabled == false, status.winGuardEnabled == false,
                      status.drawGuard != true, status.winGuard != true,
                      status.keepOfferingEnabled == false, status.keepOffering != true,
                      status.freeMetaEnabled == false, status.freeMeta != true,
                      status.goldGuardEnabled == false, status.goldGuard != true,
                      status.goldMultiplierPoints == 100, status.goldMultiplierActive != true,
                      status.nextDraw?.consistent == true, status.nextDraw?.state == "idle",
                      status.nextDraw?.target == 0,
                      status.eventChoice?.consistent == true, status.eventChoice?.state == "idle",
                      status.eventChoice?.target == -1,
                      status.altarGuardEnabled == false, status.altarGuard != true,
                      status.shopStockPending == nil, status.shopStockPendingOwner == nil, status.shopStockActual == nil,
                      status.shopStockPendingTerm == nil, status.shopStockActualTerm == nil, status.shopStockResult == "none",
                      status.oneHealthEnabled == false, status.oneHealth != true,
                      status.finalScorePoints == 100, status.finalScoreActive != true,
                      status.opponentScoreGuardEnabled == false, status.opponentScoreGuard != true,
                      status.baseScoreTarget == nil, status.fanCountTarget == nil,
                      status.baseScoreActive != true, status.fanCountActive != true,
                      status.ordinaryScorePoints == 100, status.independentScorePoints == 100,
                      status.ordinaryScoreActive != true, status.independentScoreActive != true,
                      status.speed == 1 || (status.speed == nil && status.speedAvailable == false) else { return nil }
                return .init(status: status, proof: [
                    "command": "clear_effects", "owner": "process", "requested": 1, "actual": 1
                ])
            }, persistentSpeedTarget: intent.resetSpeedPreference ? 100 : nil)
    }

    static func recoveryExpectation(_ proofContext: Data) -> DemonicMahjongMutation? {
        guard let intent = try? JSONDecoder().decode(Intent.self, from: proofContext) else { return nil }
        return makeMutation(intent: intent, context: proofContext)
    }
}
