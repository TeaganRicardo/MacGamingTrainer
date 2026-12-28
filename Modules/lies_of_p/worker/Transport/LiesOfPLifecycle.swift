import Foundation

// Only the meaning of native bytes belongs to this Pack. Subscription gates,
// exact lease ownership, delivery sequencing and revision fences are shared.
extension WorkerMailboxLifecycle {
    func liesOfPListener(for pid: Int32, current: @escaping () -> Bool) -> @Sendable (UInt8) -> Void {
        let lease = beginLease(pid: pid, current: current)
        return { [weak self] byte in
            switch byte {
            case 2: self?.receive(.runtimeReady, from: lease)
            case 3: self?.receive(.mainMenu, from: lease)
            default: break
            }
        }
    }
}
