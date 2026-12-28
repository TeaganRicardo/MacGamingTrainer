#if canImport(Darwin)
import CryptoKit
import Darwin
import Foundation

/// The first connection to a running Dead Cells: Core's Rosetta bootstrap
/// with the verified executable, the SDL frame boundary, the slim Direct
/// HashLink 1.10 overlay derived from the installed hlboot.dat, and the
/// packaged mailbox library.
enum DeadCellsDirect {
    static let mode = DirectBootstrapBridge.mode
    static let helper = "native/libMGTDeadCellsCommandMailbox.dylib"
    static let patchResource = "data/direct_overlay_patch.json"
    private static let bridge = DirectBootstrapBridge()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try bridge.handoff(request, target: target)
    }

    static func serve() -> Int32 {
        RosettaDirectBootstrap.serve { executablePath in
            try plan(executablePath: executablePath)
        }
    }

    private struct Manifest: Decodable {
        struct Build: Decodable { let uuid: UUID }
        let supportedBuild: Build
    }

    private struct OverlayPatch: Decodable {
        let abiVersion: Int
        let sourceSHA256: String
        let overlaySHA256: String
        let patches: [PatchSpan]

        struct PatchSpan: Decodable {
            let start: Int
            let end: Int
            let payload: Data

            init(from decoder: Decoder) throws {
                var container = try decoder.unkeyedContainer()
                start = try container.decode(Int.self)
                end = try container.decode(Int.self)
                let encoded = try container.decode(String.self)
                guard let decoded = Data(base64Encoded: encoded) else {
                    throw DecodingError.dataCorruptedError(
                        in: container, debugDescription: "Invalid base64 patch payload.")
                }
                payload = decoded
            }
        }
    }

    private enum OverlayError: Error {
        case unsupportedABI
        case shaMismatch
        case invalidRange
        case tempFileFailed
    }

    /// The game has no update function of its own to stop in: HashLink runs
    /// its frame and presents it through sdl.hdll, which calls libSDL2's
    /// SDL_GL_SwapWindow once per frame on the main thread (#1314). Its entry
    /// is the one-time stop; the consumer compiles and commits the slim Direct
    /// overlay and rebinds sdl.hdll's import of SDL_GL_SwapWindow.
    static let boundaryImage = "libSDL2-2.0.0.dylib", boundaryExport = "SDL_GL_SwapWindow"

    /// Assemble the slim Direct overlay from the player's installed hlboot.dat
    /// (verified by SHA-256) and write it to a private 0600 temporary file.
    /// Never bundles copyrighted game bytecode in the App.
    static func materializeOverlay(executablePath: String, patchURL: URL) throws -> URL {
        try writePrivateTempFile(verifiedOverlay(executablePath: executablePath, patchURL: patchURL))
    }

    /// Positive stopped-install proof uses the same exact source and assembled
    /// overlay checks as the actual Direct plan, with no temporary file.
    static func verifiedOverlay(executablePath: String, patchURL: URL) throws -> Data {
        let patch = try JSONDecoder().decode(OverlayPatch.self, from: Data(contentsOf: patchURL))
        guard patch.abiVersion == 1 else { throw OverlayError.unsupportedABI }
        let hlbootURL = TrainerTargetExecutable(executablePath).folder.appendingPathComponent("hlboot.dat")
        let source = try Data(contentsOf: hlbootURL)
        guard sha256Hex(source) == patch.sourceSHA256.lowercased() else {
            throw OverlayError.shaMismatch
        }
        var assembled = Data()
        assembled.reserveCapacity(source.count / 4)
        var cursor = 0
        for span in patch.patches {
            guard cursor <= span.start, span.start <= span.end, span.end <= source.count else {
                throw OverlayError.invalidRange
            }
            assembled.append(source[cursor..<span.start])
            assembled.append(span.payload)
            cursor = span.end
        }
        assembled.append(source[cursor...])
        guard sha256Hex(assembled) == patch.overlaySHA256.lowercased() else {
            throw OverlayError.shaMismatch
        }
        return assembled
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func writePrivateTempFile(_ data: Data) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let template = dir.appendingPathComponent("mgt-dc-overlay-XXXXXX").path
        var bytes = Array(template.utf8CString)
        let fd = bytes.withUnsafeMutableBufferPointer { buffer -> Int32 in
            mkstemp(buffer.baseAddress)
        }
        guard fd >= 0 else { throw OverlayError.tempFileFailed }
        let path = bytes.withUnsafeBufferPointer { buffer in
            String(cString: buffer.baseAddress!)
        }
        let url = URL(fileURLWithPath: path)
        var ok = false
        defer {
            Darwin.close(fd)
            if !ok { try? FileManager.default.removeItem(at: url) }
        }
        guard fchmod(fd, 0o600) == 0 else { throw OverlayError.tempFileFailed }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw OverlayError.tempFileFailed }
                written += n
            }
        }
        ok = true
        return url
    }

    /// Only the executable's identity comes from module.json. The consumer
    /// checks libhl, sdl.hdll, libSDL2, the loaded bytecode, and overlay
    /// parity itself before mutating anything, and refuses (-1) on mismatch.
    static func plan(executablePath: String) throws -> RosettaDirectPlan {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let build = try JSONDecoder().decode(Manifest.self, from: BackendFiles.moduleManifestData(at: WorkerConfiguration.manifestURL))
        let overlayURL = try materializeOverlay(
            executablePath: executablePath,
            patchURL: module.appendingPathComponent(patchResource))
        return RosettaDirectPlan(
            identities: [RosettaDirectPlan.Identity(image: .main, uuid: build.supportedBuild.uuid)],
            code: [],
            boundary: .export(boundaryExport, image: .file(boundaryImage), offset: 0),
            thread: .first,
            helper: module.appendingPathComponent(helper),
            bootstrap: "MGTCommandMailboxBootstrap",
            arguments: [.image(.main), .socketPath, .string(overlayURL.path), .output, .capacity],
            cleanup: { try? FileManager.default.removeItem(at: overlayURL) })
    }
}
#endif
