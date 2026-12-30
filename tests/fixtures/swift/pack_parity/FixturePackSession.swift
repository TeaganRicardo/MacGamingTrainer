// Test-only constructors share a compilation unit with the private session
// initializer. They retain the verified Pack configuration.
extension TrainerBackendSession {
    static func fixturePack(pack: TrainerGamePack, ownedWorker: URL) -> TrainerBackendSession {
        TrainerBackendSession(
            client: BackendClient(process: BackendProcess(executableURL: ownedWorker)),
            packagedWorker: (pack.location.moduleID, pack.location.workerExecutableURL, pack.location.manifestURL),
            standaloneContract: (pack.identity.descriptor, pack.commands, pack.identity.recoversLostOutcomes),
            acquireTargetOwnership: { try TrainerTargetOwnership.acquire(for: pack.identity.descriptor) }
        )
    }

    func mountedFixtureSession(process: BackendProcess, ownershipDirectory: URL) -> TrainerBackendSession {
        guard let packagedWorker, let standaloneContract else {
            preconditionFailure("The peer must represent a verified standalone pack")
        }
        let target = standaloneContract.descriptor
        return TrainerBackendSession(
            client: BackendClient(process: process), packagedWorker: packagedWorker,
            standaloneContract: standaloneContract, acquireTargetOwnership: {
                try TrainerTargetOwnership.acquire(directory: ownershipDirectory,
                    processName: target.targetProcessName, bundleIdentifier: target.targetBundleIdentifier,
                    executablePathSuffix: target.targetExecutablePathSuffix)
            })
    }
}
