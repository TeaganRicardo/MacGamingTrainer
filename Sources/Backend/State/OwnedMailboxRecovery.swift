import Foundation

/// The native owner binds an exact request byte sequence to a sequence in
/// one lease generation. A visually equal Unicode string is not evidence.
struct OwnedMailboxReceiptKey: Equatable {
    let generationHigh: UInt64
    let generationLow: UInt64
    let sequence: UInt64
    let requestID: String

    init?(generationHigh: UInt64, generationLow: UInt64, sequence: UInt64, requestID: String) {
        guard generationHigh != 0 || generationLow != 0, sequence != 0,
              (1...512).contains(requestID.utf8.count) else { return nil }
        self.generationHigh = generationHigh
        self.generationLow = generationLow
        self.sequence = sequence
        self.requestID = requestID
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generationHigh == rhs.generationHigh && lhs.generationLow == rhs.generationLow &&
            lhs.sequence == rhs.sequence && lhs.requestID.utf8.elementsEqual(rhs.requestID.utf8)
    }

    var storedGeneration: [String: String] {
        ["generationHigh": String(generationHigh), "generationLow": String(generationLow), "sequence": String(sequence)]
    }

    init?(storedGeneration: Any, requestID: String?) {
        guard let values = storedGeneration as? [String: String],
              Set(values.keys) == ["generationHigh", "generationLow", "sequence"],
              let high = Self.storedUInt64(values["generationHigh"]),
              let low = Self.storedUInt64(values["generationLow"]),
              let sequence = Self.storedUInt64(values["sequence"]), let requestID else { return nil }
        self.init(generationHigh: high, generationLow: low, sequence: sequence, requestID: requestID)
    }

    private static func storedUInt64(_ string: String?) -> UInt64? {
        guard let string, let number = UInt64(string), String(number) == string else { return nil }
        return number
    }
}

enum OwnedMailboxReceipt: Equatable {
    case completedOK(Data)
    case completedError(status: Int32, detail: Data)
    case notClaimedProven
    case inFlightOrUnknown
}
