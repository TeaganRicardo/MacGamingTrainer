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
        if reply.status == MGT_RDV_OK && reply.value == 0 {
            guard (0...10).contains(reply.number) else {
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
        switch reply.value {
        case 1: return failure("time_warp_abi_mismatch", "host.timeWarp.error.abiMismatchVersion", ["2", value])
        case 2 where reply.number == -3:
            return failure("time_warp_unsupported", "host.timeWarp.error.unsupportedImports")
        case 2: return failure("time_warp_install_failed", "host.timeWarp.error.installFailed", [value])
        case 3: return failure("restart_required", "host.timeWarp.error.installStateUnknown")
        case 4: return failure("time_warp_unsupported", "host.timeWarp.error.noClockBindings")
        case 5: return failure("time_warp_set_failed", "host.timeWarp.error.setFailed", [value])
        case 6: return failure("time_warp_helper_missing", "host.timeWarp.error.helperMissing", ["libMGTTimeWarp.dylib"])
        case 7: return failure("time_warp_load_failed", "host.timeWarp.error.loadFailed", [reply.diagnostic])
        case 8: return failure("time_warp_load_failed", "host.timeWarp.error.loadedSymbolsMissing")
        default: return failure("incompatible", "hades2.error.commandConnectionUnavailable")
        }
    }
}
