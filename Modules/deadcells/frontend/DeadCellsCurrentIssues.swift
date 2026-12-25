import TrainerCore

extension DeadCellsModel {
    var hostCurrentIssues: [TrainerCurrentIssue] {
        var issues: [TrainerCurrentIssue] = []
        if let runtimeIssue {
            issues.append(.init(id: "deadcells.runtime", text: runtimeIssue, title: .init(key: "host.refreshStatus")))
        }
        return issues
    }
}
