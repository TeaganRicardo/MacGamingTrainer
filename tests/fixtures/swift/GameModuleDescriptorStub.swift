package struct GameModuleDescriptor {
    package let id: String
    package let expectedHostProtocolVersion: Int
    package let expectedModuleProtocolVersion: Int

    package init(id: String, expectedHostProtocolVersion: Int, expectedModuleProtocolVersion: Int) {
        self.id = id
        self.expectedHostProtocolVersion = expectedHostProtocolVersion
        self.expectedModuleProtocolVersion = expectedModuleProtocolVersion
    }
}
