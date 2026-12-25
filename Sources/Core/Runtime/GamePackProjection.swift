import Foundation

extension GamePackManifest {
    package var hostProtocolRangeValue: BackendHostProtocolRange {
        BackendHostProtocolRange(minimum: hostProtocolRange.minimum, maximum: hostProtocolRange.maximum)
    }

    package func makeDescriptor(
        coreHostRange: BackendHostProtocolRange = BackendHostProtocolRange(
            minimum: MGTModuleManifestContract.minimumHostProtocolVersion,
            maximum: MGTModuleManifestContract.hostProtocolVersion
        )
    ) throws -> GameModuleDescriptor {
        let packRange = hostProtocolRangeValue
        guard coreHostRange.negotiated(with: packRange) != nil else {
            throw GamePackValidationError.incompatibleHostProtocol(
                pack: hostProtocolRange,
                core: .init(minimum: coreHostRange.minimum, maximum: coreHostRange.maximum)
            )
        }
        let intersection = BackendHostProtocolRange(
            minimum: max(coreHostRange.minimum, packRange.minimum),
            maximum: min(coreHostRange.maximum, packRange.maximum)
        )
        return GameModuleDescriptor(
            id: id,
            displayName: displayName,
            targetProcessName: targetApplication.processName,
            targetBundleIdentifier: targetApplication.bundleIdentifier,
            targetExecutablePathSuffix: targetApplication.executablePathSuffix ?? "",
            expectedHostProtocolRange: intersection,
            expectedModuleProtocolVersion: moduleProtocolVersion,
            swiftWorker: true,
            supportsSaveManagement: saveManagement != nil
        )
    }

    package func makeCommandAdmissionTable(includeSharedDefaults: Bool = false) throws -> TrainerCommandAdmissionTable {
        try TrainerCommandAdmissionTable(packCommands: commands, includeSharedDefaults: includeSharedDefaults)
    }
}
