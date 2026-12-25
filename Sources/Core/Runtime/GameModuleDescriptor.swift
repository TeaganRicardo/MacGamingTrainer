import Foundation

package struct GameModuleDescriptor: Identifiable, Hashable, Sendable {
    package let id: String
    package let displayName: String
    package let targetProcessName: String
    package let targetBundleIdentifier: String
    let targetExecutablePathSuffix: String
    package let expectedHostProtocolRange: BackendHostProtocolRange
    package let requiredModuleProtocolVersion: Int?
    let swiftWorker: Bool
    let supportsSaveManagement: Bool

    package var expectedHostProtocolVersion: Int { expectedHostProtocolRange.maximum }
    package var expectedModuleProtocolVersion: Int { requiredModuleProtocolVersion ?? 0 }

    package var protocolRequirement: BackendProtocolRequirement {
        BackendProtocolRequirement(
            gameID: id,
            hostProtocolRange: expectedHostProtocolRange,
            moduleProtocolVersion: requiredModuleProtocolVersion
        )
    }

    /// A negotiated module revision is explicit: pass nil only when the selected
    /// runtime is allowed to choose its own revision. Bundled generated bindings
    /// supply their full target identity, revision and Save capability.
    package init(
        id: String,
        displayName: String,
        targetProcessName: String,
        targetBundleIdentifier: String,
        targetExecutablePathSuffix: String = "",
        expectedHostProtocolRange: BackendHostProtocolRange,
        expectedModuleProtocolVersion: Int?,
        swiftWorker: Bool = false,
        supportsSaveManagement: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.targetProcessName = targetProcessName
        self.targetBundleIdentifier = targetBundleIdentifier
        self.targetExecutablePathSuffix = targetExecutablePathSuffix
        self.expectedHostProtocolRange = expectedHostProtocolRange
        self.requiredModuleProtocolVersion = expectedModuleProtocolVersion
        self.swiftWorker = swiftWorker
        self.supportsSaveManagement = supportsSaveManagement
    }

    package init(
        id: String,
        displayName: String,
        targetProcessName: String,
        targetBundleIdentifier: String,
        targetExecutablePathSuffix: String = "",
        expectedHostProtocolVersion: Int,
        expectedModuleProtocolVersion: Int?,
        swiftWorker: Bool = false,
        supportsSaveManagement: Bool
    ) {
        self.init(
            id: id,
            displayName: displayName,
            targetProcessName: targetProcessName,
            targetBundleIdentifier: targetBundleIdentifier,
            targetExecutablePathSuffix: targetExecutablePathSuffix,
            expectedHostProtocolRange: BackendHostProtocolRange(exact: expectedHostProtocolVersion),
            expectedModuleProtocolVersion: expectedModuleProtocolVersion,
            swiftWorker: swiftWorker,
            supportsSaveManagement: supportsSaveManagement
        )
    }
}
