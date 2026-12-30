@testable import TrainerCore

import Darwin
import Foundation
import TrainerCore

private func fail(_ message: String) -> Never {
    fputs(message, stderr)
    fputc(10, stderr)
    exit(1)
}

private func expect(_ accepted: Bool, _ message: String) {
    if !accepted { fail(message) }
}

enum PathValidationJourney {
    @MainActor
    static func run(_ args: [String]) throws {
        if args.count != 3 { fail("expected fixture root + outside directory") }
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        let outside = URL(fileURLWithPath: args[2], isDirectory: true)
        let manager = FileManager.default
        let insideDirectory = root.appendingPathComponent("inside", isDirectory: true)
        let insideFile = insideDirectory.appendingPathComponent("save.dat")
        try manager.createDirectory(at: insideDirectory, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: insideFile)
        let escapedDirectory = root.appendingPathComponent("escape", isDirectory: true)
        try manager.createDirectory(at: outside.appendingPathComponent("secret"), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: escapedDirectory, withDestinationURL: outside)
        let similarRoot = root.deletingLastPathComponent().appendingPathComponent("trainer-data-extra")
        try manager.createDirectory(at: similarRoot, withIntermediateDirectories: true)
        let specialFile = insideDirectory.appendingPathComponent("save #1.dat")
        try Data("fixture".utf8).write(to: specialFile)
        // Preserve candidate spellings while comparing resolved validator results.
        let canonicalDirectoryPath = insideDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalFilePath = insideFile.resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalSpecialFilePath = specialFile.resolvingSymlinksInPath().standardizedFileURL.path

        expect(
            TrainerSavePathValidator.validatedLocalURL(for: insideDirectory.path, under: root)?.path == canonicalDirectoryPath,
            "root-contained local directory should be accepted"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: insideFile.path, under: root)?.path == canonicalFilePath,
            "root-contained local file should be accepted"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: specialFile.path, under: root)?.path == canonicalSpecialFilePath,
            "scheme-less paths containing spaces and # should be accepted"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: insideDirectory.absoluteString, under: root) != nil,
            "local file URL should be accepted"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: outside.path, under: root) == nil,
            "absolute path outside trainer data root must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: similarRoot.path, under: root) == nil,
            "sibling with matching root prefix must not pass containment"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: root.appendingPathComponent("../outside").path, under: root) == nil,
            "lexical traversal outside trainer data root must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: escapedDirectory.appendingPathComponent("secret").path, under: root) == nil,
            "symlink escape from trainer data root must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: "https://example.invalid/save", under: root) == nil,
            "non-file URL scheme must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: "file://remote.invalid/" + insideFile.path, under: root) == nil,
            "remote file URL must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: "relative/save", under: root) == nil,
            "relative paths must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: root.appendingPathComponent("missing").path, under: root) == nil,
            "nonexistent paths must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedDirectoryURL(for: insideFile.path, under: root) == nil,
            "regular file must not pass directory-only reveal validation"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: "FILE://" + insideDirectory.path, under: root) != nil,
            "uppercase FILE scheme should be accepted"
        )
        let fifoURL = insideDirectory.appendingPathComponent("pipe")
        expect(mkfifo(fifoURL.path, 0o600) == 0, "fixture could not create FIFO")
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: fifoURL.path, under: root) == nil,
            "non-regular FIFO must be rejected"
        )
        print("core_save_manager_path_validation_u02_ok")
    }

}
