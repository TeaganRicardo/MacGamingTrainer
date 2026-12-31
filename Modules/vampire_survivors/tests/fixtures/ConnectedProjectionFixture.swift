import Foundation

// Minimal shims matching WorkerAdapter / VampireSurvivorsSession types so we can
// test the exact production VampireSurvivorsSettings.project + VampireSurvivorsCatalog
// logic against Core's TrainerPackModel decoding invariants on both macOS and Linux.
struct WorkerFailure: Error {
    let code: String
    let presentation: String
    let presentationArguments: [String]
    init(_ code: String, _ presentation: String, arguments: [String] = []) {
        self.code = code
        self.presentation = presentation
        self.presentationArguments = arguments
    }
    static func invalid(_ message: String) -> Self { .init("invalid_request", message) }
}

struct VampireSurvivorsNativeStatus: Decodable {
    let command: String
    let runtimeReady: Bool
    let isOnline: Bool?
    let isPaused: Bool?
    let speedAvailable: Bool?
    let speed: Double?
    let toggles: [String: Bool]?
    let multipliers: [String: Int]?
    var consistent: Bool { command == "status" }
}

struct VampireSurvivorsNativeReceipt: Decodable {
    let command: String
    let confirmed: Bool
    let status: VampireSurvivorsNativeStatus?
}

struct VampireSurvivorsMutation {
    struct Receipt {
        let status: VampireSurvivorsNativeStatus
        let proof: [String: Any]
    }
    let method: String
    let packet: Data
    let proofContext: Data
    let definiteRefusals: [Int32: WorkerFailure]
    let admits: (VampireSurvivorsNativeStatus) -> Bool
    let decode: (Data) -> Receipt?
    let persistentSpeedTarget: Int?
}

@main
enum ConnectedProjectionFixture {
    static func assertCoreDecodeInvariants(_ state: WorkbenchState, label: String) throws {
        let data = try JSONEncoder().encode(state)
        let raw = try TrainerJSON.object(with: data)
        let decoded = try TrainerJSON.decode(WorkbenchState.self, exact: raw)
        for (id, control) in decoded.controls {
            if let readback = control.readback, let value = readback.value {
                guard readback.kind == .configured && value.number != nil else {
                    fputs("FAIL [\(label)]: invalid reported coefficient for \(id) (kind=\(readback.kind), value=\(value))\n", stderr)
                    exit(1)
                }
            }
        }
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            fputs("usage: connected_projection <game_catalog.json>\n", stderr)
            exit(2)
        }
        let catalogURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let catalog = try JSONDecoder().decode(VampireSurvivorsCatalog.self, from: Data(contentsOf: catalogURL))

        // 1. Connected at stock 1.0x matching desired 1.0x -> kind=.coefficient, value=nil.
        var settings = VampireSurvivorsSettings()
        let stockStatus = VampireSurvivorsNativeStatus(
            command: "status", runtimeReady: true, isOnline: false, isPaused: false,
            speedAvailable: true, speed: 1.0,
            toggles: ["bestTreasure": false, "quickTreasureAnim": false],
            multipliers: ["damageMultiplier": 100, "xpMultiplier": 100, "coinMultiplier": 100,
                          "enemySpeedMultiplier": 100, "stageTimerSpeed": 100]
        )
        var state = WorkbenchState(connected: true, controls: [:])
        settings.project(&state, status: stockStatus, writable: true)
        try assertCoreDecodeInvariants(state, label: "connected-stock-speed")
        guard state.controls["gameSpeed"]?.readback?.kind == .coefficient,
              state.controls["gameSpeed"]?.readback?.value == nil else {
            fputs("FAIL: expected .coefficient with nil readback.value for matched stock speed\n", stderr)
            exit(1)
        }

        // 2. Connected with desired 1.5x while live is still 1.0x -> kind=.configured, value=1.0.
        settings = settings.applying(.init(key: .speedPoints, points: 150))
        settings = settings.applying(.init(key: .damageMultiplierPoints, points: 250))
        settings = settings.applying(.init(key: .bestTreasure, points: 1))
        var pendingState = WorkbenchState(connected: true, controls: [:])
        settings.project(&pendingState, status: stockStatus, writable: true)
        try assertCoreDecodeInvariants(pendingState, label: "connected-pending-speed")
        guard pendingState.controls["gameSpeed"]?.readback?.kind == .configured,
              pendingState.controls["gameSpeed"]?.readback?.value?.number == 1.0 else {
            fputs("FAIL: expected .configured with live value 1.0 while speed catches up\n", stderr)
            exit(1)
        }

        // 3. Connected with desired 1.5x matching live 1.5x -> kind=.coefficient, value=nil.
        let fastStatus = VampireSurvivorsNativeStatus(
            command: "status", runtimeReady: true, isOnline: false, isPaused: false,
            speedAvailable: true, speed: 1.5,
            toggles: ["bestTreasure": true],
            multipliers: ["damageMultiplier": 250, "xpMultiplier": 100, "coinMultiplier": 100,
                          "enemySpeedMultiplier": 100, "stageTimerSpeed": 0]
        )
        var fastState = WorkbenchState(connected: true, controls: [:])
        settings.project(&fastState, status: fastStatus, writable: true)
        try assertCoreDecodeInvariants(fastState, label: "connected-fast-speed")
        guard fastState.controls["gameSpeed"]?.readback?.kind == .coefficient,
              fastState.controls["gameSpeed"]?.readback?.value == nil,
              fastState.controls["bestTreasure"]?.active == true else {
            fputs("FAIL: expected matched 1.5x coefficient + active bestTreasure\n", stderr)
            exit(1)
        }

        // 4. Connected while paused (speedAvailable == false) -> kind=.unavailable, value=nil.
        let pausedStatus = VampireSurvivorsNativeStatus(
            command: "status", runtimeReady: true, isOnline: false, isPaused: true,
            speedAvailable: false, speed: nil, toggles: [:], multipliers: [:]
        )
        var pausedState = WorkbenchState(connected: true, controls: [:])
        settings.project(&pausedState, status: pausedStatus, writable: true)
        try assertCoreDecodeInvariants(pausedState, label: "connected-paused")
        guard pausedState.controls["gameSpeed"]?.readback?.kind == .unavailable,
              pausedState.controls["gameSpeed"]?.readback?.value == nil else {
            fputs("FAIL: expected .unavailable with nil readback.value while paused\n", stderr)
            exit(1)
        }

        // 5. Pickup & event choices: flat sections only (no submenus), real official zh-CN names.
        for pid in VampireSurvivorsCatalog.curatedPickupIDs {
            let choice = catalog.pickupChoice(pid)
            guard choice.menu == nil, choice.section != nil,
                  let zh = choice.names?["zh-CN"], !zh.isEmpty, zh != pid else {
                fputs("FAIL: invalid pickupChoice for \(pid)\n", stderr)
                exit(1)
            }
        }
        for eid in VampireSurvivorsCatalog.curatedEventIDs {
            let choice = catalog.eventChoice(eid)
            guard let zh = choice.names?["zh-CN"], !zh.isEmpty, zh != eid else {
                fputs("FAIL: invalid eventChoice for \(eid)\n", stderr)
                exit(1)
            }
        }

        print("vampire_survivors_connected_projection_ok")
    }
}
