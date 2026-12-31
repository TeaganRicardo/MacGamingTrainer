import Foundation

/// One verified settings restore uses one durable Mailbox journal request.
/// The aggregate carries exact ordinary feature packet bytes and recovery
/// contexts; the final native status is the common readback for each receipt.
enum DemonicMahjongRestorePreferences {
    private struct Entry: Codable {
        let delta: DemonicMahjongSettings.Delta
        let method: String
        let packet: Data
        let proofContext: Data

        init(_ delta: DemonicMahjongSettings.Delta, _ mutation: DemonicMahjongMutation) {
            self.delta = delta; method = mutation.method; packet = mutation.packet; proofContext = mutation.proofContext
        }

        func recover() throws -> DemonicMahjongMutation? {
            let recovered: DemonicMahjongMutation?
            switch method {
            case "set_game_speed": recovered = DemonicMahjongSpeed.Request.recoveryExpectation(proofContext)
            case "set_match_guard": recovered = try DemonicMahjongGuards.recover(method:method,proofContext:proofContext)
            case "set_match_count_guard": recovered = try DemonicMahjongCountGuards.recover(method:method,proofContext:proofContext)
            case "keep_offerings", "free_meta", "gold_guard", "altar_guard":
                recovered = try DemonicMahjongScopedToggle.Request.recoveryExpectation(method:method,context:proofContext)
            case "set_score_effect": recovered = try DemonicMahjongScoreEffects.recover(method:method,proofContext:proofContext)
            case "gold_multiplier": recovered = try DemonicMahjongGoldMultiplier.Request.recoveryExpectation(proofContext)
            default: return nil
            }
            guard let recovered, recovered.method == method, recovered.packet == packet,
                  delta.key.valid(delta.points), allowedPacket() else { return nil }
            return recovered
        }

        /// The aggregate cannot recover or replay a fixed score target,
        /// challenge, one-shot, physical edit or unrelated command.
        func allowedPacket() -> Bool {
            let parts = String(decoding:packet,as:UTF8.self).split(separator:":",omittingEmptySubsequences:false)
            guard !parts.isEmpty, !parts.contains(where: { $0.contains("\n") || $0.contains("\r") }),
                  let target = parts.last.flatMap({Int($0)}), target == delta.points else { return false }
            if let vital = delta.key.vital {
                return method == "set_match_guard" && parts.count == 4 && parts[0] == "match_guard" && parts[2] == vital.rawValue
            }
            if let countGuard = delta.key.countGuard {
                return method == "set_match_count_guard" && parts.count == 4 && parts[0] == "match_count_guard" && parts[2] == countGuard.rawValue
            }
            if let scoped = delta.key.scoped {
                return method == scoped.rawValue && parts.count == 3 && parts[0] == scoped.rawValue
            }
            if let score = delta.key.score {
                return method == "set_score_effect" && parts.count == 4 && parts[0] == "score_effect" && parts[2] == score.rawValue
            }
            if delta.key == .coinMultiplierPoints {
                return method == "gold_multiplier" && parts.count == 3 && parts[0] == "gold_multiplier"
            }
            return delta.key == .speedPoints && method == "set_game_speed" && parts.count == 2 && parts[0] == "speed"
        }
    }

    private struct Context: Codable {
        let entries: [Entry]
        let acceptedSettings: BackendFields?
    }

    static func mutation(plan: [(DemonicMahjongSettings.Delta,DemonicMahjongMutation)],
                         acceptedSettings: DemonicMahjongSettings? = nil) throws -> DemonicMahjongMutation? {
        guard !plan.isEmpty else { return nil }
        return try make(Context(entries:plan.map { Entry($0.0,$0.1) },acceptedSettings:acceptedSettings?.fields))
    }

    /// An explicit profile load stores this full accepted snapshot, whereas
    /// an ordinary reconnect aggregate only applies already accepted intent.
    /// Read it only once the exact retained aggregate receipt has settled.
    static func recoveredSettings(context: Data) -> DemonicMahjongSettings? {
        guard let decoded = try? JSONDecoder().decode(Context.self,from:context),
              let fields = decoded.acceptedSettings else { return nil }
        return try? DemonicMahjongSettings(fields:fields)
    }

    static func recoveryExpectation(_ context: Data) -> DemonicMahjongMutation? {
        guard let decoded = try? JSONDecoder().decode(Context.self,from:context) else { return nil }
        return try? make(decoded)
    }

    private static func make(_ context: Context) throws -> DemonicMahjongMutation? {
        let entries = context.entries
        if let fields = context.acceptedSettings {
            let settings = try DemonicMahjongSettings(fields:fields)
            guard entries.allSatisfy({ settings.value($0.delta.key) == $0.delta.points }) else { return nil }
        }
        guard !entries.isEmpty, entries.count <= DemonicMahjongSettings.Key.allCases.count,
              Set(entries.map(\.delta.key)).count == entries.count else { return nil }
        let actions = try entries.compactMap { try $0.recover() }
        guard actions.count == entries.count else { return nil }
        let sources = entries.map { String(decoding:$0.packet,as:UTF8.self) }
        let packet = Data(("restore_preferences:\n"+sources.joined(separator:"\n")).utf8)
        return .init(method:"restore_preferences",packet:packet,proofContext:try JSONEncoder().encode(context),
            definiteRefusals:[-20:WorkerFailure("stale_action","demonicMahjong.issue.matchUnavailable")],
            admits:{ status in actions.allSatisfy { $0.admits(status) } },
            decode:{ data in
                guard let decoded = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                      decoded["command"] as? String == "restore_preferences",
                      let rawStatus = decoded["status"] as? [String:Any],
                      let statusData = try? JSONSerialization.data(withJSONObject:rawStatus),
                      let status = try? JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:statusData),
                      status.consistent,
                      let results = decoded["entries"] as? [[String:Any]], results.count == sources.count else { return nil }
                var proved: [[String:Any]] = []
                for (index,result) in results.enumerated() {
                    guard result["source"] as? String == sources[index], let outcome = result["outcome"] as? String else { return nil }
                    switch outcome {
                    case "not_started":
                        guard result["receipt"] == nil || result["receipt"] is NSNull else { return nil }
                        proved.append(["source":sources[index],"outcome":outcome])
                    case "confirmed":
                        guard var receipt = result["receipt"] as? [String:Any] else { return nil }
                        receipt["status"] = rawStatus
                        guard let bytes = try? JSONSerialization.data(withJSONObject:receipt),
                              let exact = actions[index].decode(bytes) else { return nil }
                        proved.append(["source":sources[index],"outcome":outcome,"proof":exact.proof])
                    default: return nil // A terminal unconfirmed sub-write is never accepted as success.
                    }
                }
                return .init(status:status,proof:["command":"restore_preferences","entries":proved])
            },persistentSpeedTarget:entries.first { $0.delta.key == .speedPoints }?.delta.points,packetTimeout:8)
    }
}
