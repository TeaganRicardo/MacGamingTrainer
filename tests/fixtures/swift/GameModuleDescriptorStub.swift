import Foundation

package struct GameModuleDescriptor: Identifiable, Hashable, Sendable {
    package let id: String
    package let displayName: String
    package let targetProcessName: String
    package let targetBundleIdentifier: String
    let targetExecutablePathSuffix: String
    package let expectedHostProtocolVersion: Int
    package let expectedModuleProtocolVersion: Int
    let swiftWorker: Bool
    let supportsSaveManagement: Bool

    package init(
        id: String,
        displayName: String = "",
        targetProcessName: String = "",
        targetBundleIdentifier: String = "",
        targetExecutablePathSuffix: String = "",
        expectedHostProtocolVersion: Int,
        expectedModuleProtocolVersion: Int,
        swiftWorker: Bool = false,
        supportsSaveManagement: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.targetProcessName = targetProcessName
        self.targetBundleIdentifier = targetBundleIdentifier
        self.targetExecutablePathSuffix = targetExecutablePathSuffix
        self.expectedHostProtocolVersion = expectedHostProtocolVersion
        self.expectedModuleProtocolVersion = expectedModuleProtocolVersion
        self.swiftWorker = swiftWorker
        self.supportsSaveManagement = supportsSaveManagement
    }
}
