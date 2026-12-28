import Foundation

// Only the meaning of native bytes belongs to this Pack. Subscription gates,
// exact lease ownership, delivery sequencing and revision fences are shared.
extension WorkerMailboxLifecycle {
    func installLiesOfPLease<Result>(for pid: Int32, current: @escaping () -> Bool,
                                    _ install: (@escaping @Sendable (UInt8) -> Void) throws -> Result) rethrows -> Result {
        try installLease(pid: pid, current: current) { lease in
            try install { [weak self] byte in
                switch byte {
                case 2: self?.receive(.runtimeReady, from: lease)
                case 3: self?.receive(.mainMenu, from: lease)
                default: break
                }
            }
        }
    }
}
