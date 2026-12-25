import CacheNative

struct BackendHostProtocolRange {
    let minimum: Int
    let maximum: Int
}

struct BackendProtocolExpectation {
    let gameID: String
    let hostProtocolVersion: Int
    let moduleProtocolVersion: Int
    let hostProtocolRange: BackendHostProtocolRange
}

@main enum CacheFixture {
    static func main() {
        #if DEBUG
        let configuration = "debug"
        #else
        let configuration = "release"
        #endif
        print(configuration, WorkerConfiguration.displayName, swiftValue, CACHE_NATIVE_VALUE)
    }
}
