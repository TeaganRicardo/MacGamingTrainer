import TrainerCore

extension ReferenceFixtureModel {
    var hostCurrentIssues: [TrainerCurrentIssue] {
        guard let sampleIssueArgument else { return [] }
        return [
            TrainerCurrentIssue(
                id: "referenceFixture.sampleIssue",
                text: TrainerTextToken(key: "referenceFixture.issue.sample", arguments: [sampleIssueArgument])
            ),
        ]
    }
}
