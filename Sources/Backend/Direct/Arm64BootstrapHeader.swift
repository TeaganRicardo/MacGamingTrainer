import Foundation

/// Byte prefix of Native/CommandMailbox/Arm64BootstrapArgs.h. Modules
/// supply the total buffer size and encode their own fields after this header.
enum Arm64BootstrapHeader {
    static let byteCount = 48
    static let doneOffset: UInt64 = 4
    static let statusOffset: UInt64 = 8

    static func arguments(size: Int, imageBase: UInt64, deadlineNanoseconds: UInt64, helperUUID: UUID) -> Data {
        var data = Data(count: size)
        data.mgtPut(UInt32(1), at: 0)
        data.mgtPut(imageBase, at: 16)
        data.mgtPut(deadlineNanoseconds, at: 24)
        data.mgtPut(helperUUID.uuid, at: 32)
        return data
    }
}

extension Data {
    mutating func mgtPut<Value>(_ value: Value, at offset: Int) {
        Swift.withUnsafeBytes(of: value) { bytes in
            precondition(offset >= 0 && offset <= count && count - offset >= bytes.count)
            replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
    }

    /// The terminating zero comes from the cleared buffer.
    mutating func mgtPut(_ text: String, at offset: Int) {
        let utf8 = Data(text.utf8)
        precondition(offset >= 0 && offset <= count && count - offset >= utf8.count)
        replaceSubrange(offset..<(offset + utf8.count), with: utf8)
    }
}
