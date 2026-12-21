#if canImport(MGTOwnedMailbox)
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
#endif
