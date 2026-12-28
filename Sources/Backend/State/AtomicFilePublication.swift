#if canImport(Darwin)
import Darwin
#else
import Glibc
import MGTLinuxWorker
#endif
import Foundation

/// Filesystem publication only. The caller owns the file format, destination
/// policy and staged readback. No fallback can overwrite another publication.
package enum AtomicFilePublication {
    package static func move(_ fd: Int32, _ from: String, _ to: String, exchange: Bool = false) throws {
        #if canImport(Darwin)
        let result = renameatx_np(fd, from, fd, to, UInt32(exchange ? RENAME_SWAP : RENAME_EXCL))
        #else
        let result = mgt_renameat(fd, from, to, exchange ? 1 : 0)
        #endif
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Create an owned hidden directory, verify all staged output, then reveal
    /// its single sibling name atomically. A failure retires only this stage.
    package static func publishNewDirectory(in destination: URL, nameTemplate: String,
                                            prepare: (URL) throws -> Void) throws -> URL {
        guard !nameTemplate.hasPrefix("."), nameTemplate.hasSuffix("XXXXXX"),
              !nameTemplate.contains("/"), !nameTemplate.contains("\0") else {
            throw BackendStorageError.invalidPayload
        }
        var pattern = destination.appendingPathComponent("." + nameTemplate).path.utf8CString
        guard pattern.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress!) }) != nil else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let stage = URL(fileURLWithPath: String(decoding: pattern.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self))
        let folder = destination.appendingPathComponent(String(stage.lastPathComponent.dropFirst()))
        do {
            try prepare(stage)
            BackendFiles.syncDirectory(stage)
            try move(AT_FDCWD, stage.path, folder.path)
        } catch {
            // Refuse the export and surface a failed cleanup rather than
            // silently leaving uncommitted output.
            try FileManager.default.removeItem(at: stage)
            throw error
        }
        BackendFiles.syncDirectory(destination)
        return folder
    }
}
