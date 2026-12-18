#if os(Linux)
import Foundation
import MGTLinuxWorker

/// Linux development uses the system digest provider, not a second implementation
/// of SHA-256. Never publish a checksum if the provider fails.
final class SHA256 {
    typealias Digest = [UInt8]
    private let context: OpaquePointer

    init() {
        guard let context = EVP_MD_CTX_new(), EVP_DigestInit_ex(context, EVP_sha256(), nil) == 1 else {
            fatalError("Could not initialize SHA-256")
        }
        self.context = context
    }

    deinit { EVP_MD_CTX_free(context) }

    func update(bufferPointer: UnsafeRawBufferPointer) {
        guard EVP_DigestUpdate(context, bufferPointer.baseAddress, bufferPointer.count) == 1 else {
            fatalError("Could not update SHA-256")
        }
    }

    func finalize() -> Digest {
        var bytes = Digest(repeating: 0, count: 32)
        var size: UInt32 = 0
        guard EVP_DigestFinal_ex(context, &bytes, &size) == 1, size == bytes.count else {
            fatalError("Could not finalize SHA-256")
        }
        return bytes
    }

    static func hash(data: Data) -> Digest {
        let digest = SHA256()
        data.withUnsafeBytes { digest.update(bufferPointer: $0) }
        return digest.finalize()
    }
}

enum Insecure {
    /// Linux development uses OpenSSL EVP_sha1() for legacy save container checksums.
    struct SHA1 {
        typealias Digest = [UInt8]

        private final class Context {
            let raw: OpaquePointer

            init() {
                guard let context = EVP_MD_CTX_new(), EVP_DigestInit_ex(context, EVP_sha1(), nil) == 1 else {
                    fatalError("Could not initialize SHA-1")
                }
                raw = context
            }

            deinit { EVP_MD_CTX_free(raw) }
        }

        private let context = Context()

        mutating func update(data: Data) {
            data.withUnsafeBytes { buffer in
                guard buffer.isEmpty || EVP_DigestUpdate(context.raw, buffer.baseAddress, buffer.count) == 1 else {
                    fatalError("Could not update SHA-1")
                }
            }
        }

        func finalize() -> Digest {
            var bytes = Digest(repeating: 0, count: 20)
            var size: UInt32 = 0
            guard EVP_DigestFinal_ex(context.raw, &bytes, &size) == 1, size == bytes.count else {
                fatalError("Could not finalize SHA-1")
            }
            return bytes
        }
    }
}
#endif
