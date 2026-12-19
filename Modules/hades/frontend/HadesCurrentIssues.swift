import Foundation
import TrainerCore

extension HadesTrainerModel {
    /// Current owner state only. Rejected input and stale-target refusals are
    /// one-shot feedback and never appear here; Core appends active backend errors.
    var hostCurrentIssues: [TrainerCurrentIssue] {
        var issues: [TrainerCurrentIssue] = []
        func append(_ id: String, _ text: TrainerTextToken?, title: TrainerTextToken? = nil) {
            guard let text, !text.key.isEmpty, !issues.contains(where: { $0.text == text }) else { return }
            issues.append(TrainerCurrentIssue(id: id, text: text, title: title))
        }
        append("catalog", boons.catalogIssue)
        append("observation", observationIssue)
        append("release-metadata", releaseMetadataAdvisory)
        if let speed = settings.observedFeature(.gameSpeed), let error = speed.errorPresentation {
            append("runtime.gameSpeed", TrainerTextToken(key: error, arguments: speed.errorArguments),
                   title: TrainerTextToken(key: HadesFeature.gameSpeed.key))
        }
        if let recoveryText {
            append("recovery", recoveryText)
        } else if status == "restart_required" {
            append("recovery", statusTitle)
        }
        return issues
    }
}
