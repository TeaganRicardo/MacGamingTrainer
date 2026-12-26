// Compiled only in the mounted acceptance executable, alongside the session
// initializer. Replace the transport, not the verified pack configuration.
extension TrainerBackendSession {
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
