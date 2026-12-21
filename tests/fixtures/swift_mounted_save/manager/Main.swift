@testable import TrainerCore
import AppKit
import Foundation

@main
struct SaveManagerBehaviorRunner {
    @MainActor
    static func main() throws {
        let raw = CommandLine.arguments
        guard raw.count >= 2 else {
            fputs("expected subcommand\n", stderr)
            exit(2)
        }
        let args = [raw[0]] + Array(raw.dropFirst(2))
        switch raw[1] {
        case "lifecycle":
            try LifecycleJourney.run(args)
        case "path-validation":
            try PathValidationJourney.run(args)
        case "batch-delete":
            try BatchDeleteJourney.run(args)
        case "rename":
            try RenameCompletionJourney.run(args)
        case "retention":
            try RetentionJourney.run(args)
        default:
            fputs("unknown subcommand: \(raw[1])\n", stderr)
            exit(2)
        }
    }
}
