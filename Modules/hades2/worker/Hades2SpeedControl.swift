import Foundation
import MGTMailboxClient

/// TimeWarpControl.h: one native Double followed by the selected helper's UUID.
enum Hades2SpeedControl: UInt32 {
    case current = 1, set, reset

    func request(_ speed: Double, helper: UUID) -> MailboxControl {
        let payload = withUnsafeBytes(of: speed) { Data($0) } + withUnsafeBytes(of: helper.uuid) { Data($0) }
        return MailboxControl(rawValue, payload: payload)
    }

    func classify(_ reply: MailboxReply, expected: Double) -> MailboxControlVerdict {
        if reply.status == MGT_RDV_OK && reply.value == UInt32(MGT_TW_RESULT_OK) {
            guard mgt_time_warp_valid_coefficient(reply.number) else {
                let detail = "Time Warp readback: requested \(expected), received \(reply.number)"
                if self != .current { return .failed(.unknown(detail)) }
                return .failed(.refusal(WorkerFailure("time_warp_verify_failed", "host.timeWarp.error.verifyFailed",
                    diagnostic: detail, arguments: ["0–10", String(reply.number)])))
            }
            // The native call finished and reports an authoritative finite
            // coefficient. A different number is a known adjusted effect,
            // not lost transport. The projection compares actual to desired.
            return .accepted
        }
        func failure(_ code: String, _ key: String, _ arguments: [String] = []) -> MailboxControlVerdict {
            .failed(.refusal(WorkerFailure(code, key, diagnostic: reply.diagnostic, arguments: arguments)))
        }
        if reply.status == MGT_RDV_WAITING { return failure("waiting", "hades2.error.commandNotExecuted") }
        let value = String(format: "%g", reply.number)
        switch Int(reply.value) {
        case MGT_TW_RESULT_ABI_MISMATCH: return failure("time_warp_abi_mismatch", "host.timeWarp.error.abiMismatchVersion", [String(MGT_TIME_WARP_ABI), value])
        case MGT_TW_RESULT_INSTALL_ERR where reply.number == -3:
            return failure("time_warp_unsupported", "host.timeWarp.error.unsupportedImports")
        case MGT_TW_RESULT_INSTALL_ERR: return failure("time_warp_install_failed", "host.timeWarp.error.installFailed", [value])
        case MGT_TW_RESULT_STATE_UNKNOWN: return failure("restart_required", "host.timeWarp.error.installStateUnknown")
        case MGT_TW_RESULT_NO_CLOCK_BINDINGS: return failure("time_warp_unsupported", "host.timeWarp.error.noClockBindings")
        case MGT_TW_RESULT_SET_FAILED: return failure("time_warp_set_failed", "host.timeWarp.error.setFailed", [value])
        case MGT_TW_RESULT_HELPER_MISSING: return failure("time_warp_helper_missing", "host.timeWarp.error.helperMissing", ["libMGTTimeWarp.dylib"])
        case MGT_TW_RESULT_LOAD_FAILED: return failure("time_warp_load_failed", "host.timeWarp.error.loadFailed", [reply.diagnostic])
        case MGT_TW_RESULT_LOADED_SYMBOLS_MISSING: return failure("time_warp_load_failed", "host.timeWarp.error.loadedSymbolsMissing")
        default: return failure("incompatible", "hades2.error.commandConnectionUnavailable")
        }
    }
}
