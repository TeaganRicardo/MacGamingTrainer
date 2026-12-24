import Foundation

enum Hades2PanelsRunner {
    @MainActor
    static func run(_ raw: [String]) throws {
        guard raw.count >= 2 else {
            fputs("expected subcommand\n", stderr)
            exit(2)
        }
        let args = [raw[0]] + Array(raw.dropFirst(2))
        switch raw[1] {
        case "chaos-gate":
            try ChaosGateJourney.run(args)
        case "force-enable-rerolls":
            try ForceEnableRerollsJourney.run(args)
        case "gathering":
            try GatheringJourney.run(args)
        default:
            fputs("unknown subcommand: \(raw[1])\n", stderr)
            exit(2)
        }
    }
}
