#if os(Linux)
import Foundation
import MGTLinuxWorker

/// Linux development uses the system digest provider, not a second implementation.
/// Never publish a checksum if the provider fails.
private final class EVPDigest {
    private let context: OpaquePointer
    private let length: Int
    private let name: String

    init(_ algorithm: OpaquePointer?, length: Int, name: String) {
        guard let context = EVP_MD_CTX_new(), EVP_DigestInit_ex(context, algorithm, nil) == 1 else {
            fatalError("Could not initialize \(name)")
        }
        self.context = context
        self.length = length
        self.name = name
    }

    deinit { EVP_MD_CTX_free(context) }

    func update(_ bytes: UnsafeRawBufferPointer) {
        guard bytes.isEmpty || EVP_DigestUpdate(context, bytes.baseAddress, bytes.count) == 1 else {
            fatalError("Could not update \(name)")
        }
    }

    func finalize() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        var size: UInt32 = 0
        guard EVP_DigestFinal_ex(context, &bytes, &size) == 1, size == length else {
            fatalError("Could not finalize \(name)")
        }
        return bytes
    }
}

final class SHA256 {
    typealias Digest = [UInt8]
    private let digest = EVPDigest(EVP_sha256(), length: 32, name: "SHA-256")

    func update(bufferPointer: UnsafeRawBufferPointer) { digest.update(bufferPointer) }
    func finalize() -> Digest { digest.finalize() }

    static func hash(data: Data) -> Digest {
        let digest = SHA256()
        data.withUnsafeBytes { digest.update(bufferPointer: $0) }
        return digest.finalize()
    }
}

enum Insecure {
    /// The legacy save container checksum deliberately uses SHA-1.
    struct SHA1 {
        typealias Digest = [UInt8]
        private let digest = EVPDigest(EVP_sha1(), length: 20, name: "SHA-1")

        mutating func update(data: Data) { data.withUnsafeBytes { digest.update($0) } }
        func finalize() -> Digest { digest.finalize() }
    }
}
#endif
