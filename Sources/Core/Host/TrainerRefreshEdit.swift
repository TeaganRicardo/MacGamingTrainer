import Observation

/// One already-focused editor can finish during a status read. Hold its
/// validated value on that read, not in the worker queue or the observed model.
/// A later read must never retry a refused or unconfirmed write.
@MainActor
@Observable
package final class TrainerRefreshEdit<Value> {
    private var pending: (value: Value, generation: UInt64)?

    package init() {}

    package func hold(_ value: Value, generation: UInt64) {
        pending = (value, generation)
    }

    /// Controls that display pending intent may preview their own edit.
    /// Live readback-only fields continue to show the observed value.
    package func heldValue(generation: UInt64) -> Value? {
        pending?.generation == generation ? pending?.value : nil
    }

    /// Called from the read's reply callback, after its observation was applied.
    /// The module must still check its own readiness, field and command admission.
    package func finish(
        _ reply: BackendReply, generation: UInt64, services: TrainerModuleServices,
        commit: (Value, [String: Any]) -> Bool
    ) {
        guard let edit = pending else { return }
        pending = nil
        guard edit.generation == generation else { return }
        // Keep the backend's recovery instructions for an unknown outcome.
        guard reply.failure?.outcomeUnknown != true else { return }
        guard services.session.canCommitEdit(after: reply), let observation = reply.result,
              commit(edit.value, observation) else {
            services.feedback.present("host.input.refreshNotApplied", tone: .warning)
            return
        }
    }
}
