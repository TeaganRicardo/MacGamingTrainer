import Foundation

@main
struct SaveJourneysMain {
    @MainActor
    static func main() throws {
        guard let kind = ProcessInfo.processInfo.environment["MGT_SAVE_JOURNEY_KIND"] else {
            fputs("MGT_SAVE_JOURNEY_KIND is required\n", stderr)
            exit(2)
        }
        switch kind {
        case "core":
            try SaveCoreEditorJourney.run()
        default:
            fputs("Unknown MGT_SAVE_JOURNEY_KIND: \(kind)\n", stderr)
            exit(2)
        }
    }
}
