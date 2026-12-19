import Foundation

@main
enum ConnectedState {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { fatalError("expected fixture directory and case") }
        switch CommandLine.arguments[2] {
        case "preferences": try ConnectedPreferences.main()
        case "locks": try ConnectedLocks.main()
        case "hero-values": try HeroValues.main()
        case "preference-versions": try PreferenceVersions.main()
        default: fatalError("unknown connected-state case")
        }
    }
}
