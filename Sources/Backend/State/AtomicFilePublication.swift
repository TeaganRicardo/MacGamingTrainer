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
}
