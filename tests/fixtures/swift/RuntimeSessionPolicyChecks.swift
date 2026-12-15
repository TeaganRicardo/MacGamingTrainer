import Foundation

// Compile with Sources/Backend/State/RuntimeSessionPolicy.swift only.
@main
enum RuntimeSessionPolicyChecks {
    enum Lifetime { case a, b }
    typealias Policy = RuntimeSessionPolicy<Lifetime>

    static func main() {
        currentReadinessIsNecessary()
        uncertaintySurvivesReselection()
        restoredFenceCanOnlyStrengthen()
    }

    static func currentReadinessIsNecessary() {
        let policy = Policy()
        check(policy.state(for: nil, sessionReady: true) == .detached)
        check(!policy.permitsWrite(to: .a, current: nil, sessionReady: true))
        check(policy.state(for: .a, sessionReady: false) == .waiting(.a))
        check(!policy.permitsWrite(to: .a, current: .a, sessionReady: false))
        check(policy.state(for: .a, sessionReady: true) == .ready(.a))
        check(policy.permitsWrite(to: .a, current: .a, sessionReady: true))
        check(!policy.permitsWrite(to: .b, current: .a, sessionReady: true))

        // A refusal is not proof the session owner has completed its request.
        check(policy.record(.provenRefusal, for: .a) == .withdrawIfOwned)
        check(!policy.permitsWrite(to: .a, current: .a, sessionReady: false))
        check(policy.state(for: .a, sessionReady: true) == .ready(.a))
    }

    static func uncertaintySurvivesReselection() {
        let policy = Policy()
        let blocked = Policy.State.fenced(.a, .outcomeUnknown)
        check(policy.state(for: .a, sessionReady: true) == .ready(.a))
        check(policy.record(.fenced(.outcomeUnknown), for: .a) == .preserve)
        check(!policy.permitsWrite(to: .a, current: .a, sessionReady: true))
        check(policy.state(for: nil, sessionReady: false) == .detached)
        check(policy.state(for: .a, sessionReady: false) == blocked)
        check(policy.state(for: .a, sessionReady: true) == blocked)
        check(policy.state(for: .b, sessionReady: false) == .waiting(.b))
        check(policy.state(for: .b, sessionReady: true) == .ready(.b))

        // A late refusal or weaker reason cannot retire A's older uncertainty.
        check(policy.record(.provenRefusal, for: .a) == .preserve)
        check(policy.record(.fenced(.restartRequired), for: .a) == .preserve)
        check(policy.permitsWrite(to: .b, current: .b, sessionReady: true))
        check(policy.state(for: .a, sessionReady: true) == blocked)
        check(policy.record(.fenced(.outcomeUnknown), for: .b) == .preserve)
        check(policy.state(for: .a, sessionReady: true) == blocked)
    }

    static func restoredFenceCanOnlyStrengthen() {
        let policy = Policy()
        check(policy.record(.fenced(.restartRequired), for: .a) == .preserve)
        check(policy.state(for: .a, sessionReady: true) == .fenced(.a, .restartRequired))
        check(!policy.permitsWrite(to: .a, current: .a, sessionReady: true))
        check(policy.record(.fenced(.outcomeUnknown), for: .a) == .preserve)
        check(policy.state(for: .a, sessionReady: true) == .fenced(.a, .outcomeUnknown))
    }

    static func check(_ condition: Bool, line: UInt = #line) {
        if !condition {
            print("RuntimeSessionPolicy check failed at line \(line)")
            exit(1)
        }
    }
}
