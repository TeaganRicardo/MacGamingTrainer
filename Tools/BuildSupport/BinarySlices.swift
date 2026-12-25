import Foundation

enum BinarySlices {
    static func assemble(_ destination: URL, _ slices: [URL]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if slices.count == 1 { try BuildIO.run(["/bin/cp", slices[0].path, destination.path]) }
        else { try BuildIO.run(["xcrun", "lipo", "-create"] + slices.map(\.path) + ["-output", destination.path]) }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
    }
}
