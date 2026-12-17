/// The app-open acknowledgement can arrive before macOS observes the game.
enum DeadCellsLaunchRequest {
    case idle
    case sending
    case awaitingApplication

    var isSending: Bool { self == .sending }
    var isAwaitingApplication: Bool { self == .awaitingApplication }

    mutating func begin() -> Bool {
        guard self == .idle else { return false }
        self = .sending
        return true
    }

    mutating func finish(success: Bool, applicationPresent: Bool) {
        guard isSending else { return }
        self = success && !applicationPresent ? .awaitingApplication : .idle
    }

    mutating func stopWaiting() {
        if isAwaitingApplication { self = .idle }
    }

    mutating func requestInterrupted() {
        if isSending { self = .idle }
    }
}
