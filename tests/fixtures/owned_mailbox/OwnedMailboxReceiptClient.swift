import Foundation
import MGTOwnedMailbox

/// Read-only view of an application-owned native receipt table. It has no
/// callback for dispatch, acknowledgement or changes to recovery state.
/// The application retains the owner across client instances.
struct OwnedMailboxReceiptClient {
    let owner: OpaquePointer

    func query(_ key: OwnedMailboxReceiptKey, _ lifetime: ProcessLifetime) -> OwnedMailboxReceipt {
        guard let start = lifetime.nativeReceiptStartToken else { return .inFlightOrUnknown }
        let id = Array(key.requestID.utf8)
        let token = Array(start.utf8)
        var bytes = Data(count: Int(MGT_OWNED_RESULT_CAPACITY))
        let capacity = bytes.count
        let receipt = id.withUnsafeBytes { id in
            token.withUnsafeBytes { token in
                bytes.withUnsafeMutableBytes { output in
                    mgt_owned_mailbox_query(owner,
                        .init(pid: UInt32(lifetime.pid), start_token: token.baseAddress, start_token_length: token.count),
                        .init(generation_hi: key.generationHigh, generation_lo: key.generationLow,
                              sequence: key.sequence, request_id: id.baseAddress, request_id_length: id.count),
                        output.baseAddress, capacity)
                }
            }
        }
        guard receipt.length <= capacity else { return .inFlightOrUnknown }
        switch receipt.verdict {
        case MGT_OWNED_COMPLETED_OK where receipt.status == 0:
            return .completedOK(Data(bytes.prefix(receipt.length)))
        case MGT_OWNED_COMPLETED_ERROR where receipt.status != 0:
            return .completedError(status: receipt.status, detail: Data(bytes.prefix(receipt.length)))
        case MGT_OWNED_NOT_CLAIMED_PROVEN where receipt.status == 0 && receipt.length == 0:
            return .notClaimedProven
        default: return .inFlightOrUnknown
        }
    }
}

enum OwnedMailboxReceipt: Equatable {
    case completedOK(Data)
    case completedError(status: Int32, detail: Data)
    case notClaimedProven
    case inFlightOrUnknown
}

extension RuntimeRecoveryJournal {
    /// Observe only a matching pending row, without settling it or lifting the
    /// fence. A successful probe of an old/replaced reservation is not usable.
    /// Both snapshots use the journal’s atomic publication, and need no write
    /// or lock-file creation. The native query may be called after reconnect.
    func queryOwnedMailbox(
        _ lifetime: ProcessLifetime, requestID: String,
        query: (OwnedMailboxReceiptKey, ProcessLifetime) throws -> OwnedMailboxReceipt
    ) throws -> OwnedMailboxReceipt {
        guard codec.supportsOwnedMailbox, let observedToken = lifetime.nativeReceiptStartToken else {
            return .inFlightOrUnknown
        }

        func pending() throws -> RecoveryDocument.Entry? {
            guard let document = try read(), document.lifetime.pid == lifetime.pid,
                  let storedToken = document.lifetime.nativeReceiptStartToken,
                  storedToken.utf8.elementsEqual(observedToken.utf8) else { return nil }
            let matches = document.requests.filter { $0.requestID?.utf8.elementsEqual(requestID.utf8) == true }
            guard matches.count == 1, let entry = matches.first, entry.outcome == .unknown,
                  entry.receipt == nil, entry.ownedMailbox != nil else { return nil }
            return entry
        }

        guard let before = try pending(), let key = before.ownedMailbox else { return .inFlightOrUnknown }
        let observed = try query(key, lifetime)
        guard observed != .inFlightOrUnknown,
              let after = try pending(), after.id == before.id, after.ownedMailbox == key else {
            return .inFlightOrUnknown
        }
        return observed
    }
}
