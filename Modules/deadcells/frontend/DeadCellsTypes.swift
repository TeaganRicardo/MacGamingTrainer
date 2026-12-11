import Foundation

/// Game Speed bounds. The backend checks the same range in `adapter.py`.
enum DeadCellsGameSpeed {
    static let range = 0.0...10.0
    static let defaultValue = 1.0
    static let step = 0.1

    /// Speeds are kept to one decimal place, as the slider and field show them.
    static func normalized(_ value: Double) -> Double {
        (value / step).rounded() * step
    }

    static func text(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}

enum DeadCellsRequest {
    case status
    case setInfiniteHealth(Bool)
    case setGameSpeed(Double)
    case disableAll
    case listProfiles
    case saveProfile(name: String, shortcuts: [String: Any])
    case loadProfile(name: String)
    case deleteProfile(name: String)
    case diagnostics
    case exportWorkshop(source: URL, destination: URL, health: Double)

    var command: DeadCellsCommand {
        switch self {
        case .status: .status
        case .setInfiniteHealth, .setGameSpeed: .setDesired
        case .disableAll: .disableAll
        case .listProfiles: .listProfiles
        case .saveProfile: .saveProfile
        case .loadProfile: .loadProfile
        case .deleteProfile: .deleteProfile
        case .diagnostics: .diagnostics
        case .exportWorkshop: .exportWorkshop
        }
    }

    var params: [String: Any] {
        switch self {
        case .setInfiniteHealth(let value):
            return ["feature": DeadCellsCheats.infiniteHealth.id, "value": value]
        case .setGameSpeed(let value):
            return ["feature": DeadCellsCheats.gameSpeed.id, "value": value]
        case .saveProfile(let name, let shortcuts):
            return ["name": name, "shortcuts": shortcuts]
        case .loadProfile(let name), .deleteProfile(let name):
            return ["name": name]
        case .exportWorkshop(let source, let destination, let health):
            return ["source": source.path, "destination": destination.path, "health": health]
        case .status, .disableAll, .listProfiles, .diagnostics:
            return [:]
        }
    }
}
