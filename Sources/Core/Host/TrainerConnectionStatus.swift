/// A Pack supplies its observed status as a localized token. Core owns
/// the fallback while waiting for an observation or a pending launch.
package enum TrainerConnectionStatus: Hashable {
    case connected, disconnected, loading
    case module(TrainerTextToken)

    package var title: TrainerTextToken {
        switch self {
        case .connected: .init(key: "host.connected")
        case .disconnected: .init(key: "host.disconnected")
        case .loading: .init(key: "host.status.loading")
        case .module(let text): text
        }
    }
}
