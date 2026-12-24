
@MainActor
@main
struct HostPresentationEntrypoint {
    static func main() throws {
        if CommandLine.arguments.dropFirst() == ["--localization"] {
            LocalizationBehaviorTest.main()
        } else if CommandLine.arguments.dropFirst() == ["--held-hotkey"] {
            HostHotkeyHoldJourney.run()
        } else {
            try HostFeedbackDiagnosticsTest.main()
        }
    }
}
