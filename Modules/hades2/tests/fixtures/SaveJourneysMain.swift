import Foundation
import TrainerCore

@main
struct SaveJourneysMain {
    @MainActor
    static func session(descriptor: GameModuleDescriptor) throws -> TrainerBackendSession {
        let contents = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_SAVE_JOURNEY_CONTENTS"]!)
        let session = TrainerBackendSession(bundledFor: descriptor, contentsURL: contents)
        try session.start(descriptor: descriptor,
                          applyPayload: { _ in }, resetGameState: {}, log: { _ in })
        return session
    }

    @MainActor
    static func main() throws {
        guard let kind = ProcessInfo.processInfo.environment["MGT_SAVE_JOURNEY_KIND"] else {
            fputs("MGT_SAVE_JOURNEY_KIND is required\n", stderr)
            exit(2)
        }
        // The argument is the watchdog's owned launcher, not the raw Worker.
        let contents = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_SAVE_JOURNEY_CONTENTS"]!)
        try FileManager.default.createSymbolicLink(at: contents.appendingPathComponent("Helpers/hades2-worker"),
                                                  withDestinationURL: URL(fileURLWithPath: CommandLine.arguments[1]))
        switch kind {
        case "editor":
            try SaveEditorPlayerJourney.run()
        case "advanced":
            try SaveAdvancedPlayerJourney.run()
        case "record":
            try SaveRecordPlayerJourney.run()
        case "container":
            try SaveContainerPlayerJourney.run()
        case "core":
            try SaveCoreEditorJourney.run()
        default:
            fputs("Unknown MGT_SAVE_JOURNEY_KIND: \(kind)\n", stderr)
            exit(2)
        }
    }
}
