import XCTest

final class VoiceOverSpeechTests: XCTestCase {
    @MainActor
    func testHostedSpeechService() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["VoiceOver fixture witness"].waitForExistence(timeout: 10))
        let speech = XCUIDevice.shared.voiceOverService
        let enabledHere = !speech.isEnabled
        if enabledHere { try speech.enable() }
        defer { if enabledHere { try? speech.disable() } }
        XCTAssertTrue(speech.isEnabled)
        // Do not use the accessibility tree as a substitute for speech.
        let utterance = try seek(speech) { $0.localizedCaseInsensitiveContains("fixture witness") }
        print("VOICEOVER_UTTERANCE smoke: \(utterance)")
    }

    @MainActor
    func testBilingualWorkbenchUtterances() throws {
        let work = URL(fileURLWithPath: FixturePaths.home)
        let app = XCUIApplication(url: work.appendingPathComponent("WorkbenchSpeech.app"))
        let speech = XCUIDevice.shared.voiceOverService
        let enabledHere = !speech.isEnabled
        if enabledHere { try speech.enable() }
        defer { if enabledHere { try? speech.disable() } }

        let cases = [
            ("hades", "Game Speed", "游戏速度", "800"),
            ("hades2", "Game Speed", "游戏速度", "0"),
            ("deadcells", "Game Speed", "游戏速度", "25"),
            ("dave", "Game Speed", "游戏速度", "112.5"),
            ("hades2-wide", "Damage Multiplier", "伤害倍率", "9999.99"),
            ("hades2-limit", "Damage Multiplier", "伤害倍率", "10000"),
        ]
        for (scenario, english, chinese, value) in cases {
            for (locale, label) in [("en", english), ("zh-CN", chinese)] {
                try XCTContext.runActivity(named: "\(scenario) · \(locale)") { activity in
                    app.launchArguments = [work.path, scenario, locale, FixturePaths.python]
                    app.launch()
                    defer { app.terminate() }
                    XCTAssertTrue(app.windows["Workbench Speech"].waitForExistence(timeout: 10))
                    app.activate()
                    let utterance = try seek(speech) { text in
                        let normalized = text.replacingOccurrences(of: ",", with: "")
                            .replacingOccurrences(of: "\u{202F}", with: "")
                            .replacingOccurrences(of: "\u{00A0}", with: "")
                        let pattern = "(?<![0-9.])" + NSRegularExpression.escapedPattern(for: value) + "(?![0-9.])"
                        return normalized.localizedCaseInsensitiveContains(label)
                            && normalized.range(of: pattern, options: .regularExpression) != nil
                            && (normalized.contains("%") || normalized.localizedCaseInsensitiveContains("percent")
                                || normalized.contains("百分比") || normalized.contains("百分之"))
                    }
                    let witness = XCTAttachment(string: utterance)
                    witness.name = "\(scenario)-\(locale)-VoiceOver"
                    witness.lifetime = .keepAlways
                    activity.add(witness)
                    print("VOICEOVER_UTTERANCE \(scenario) \(locale): \(utterance)")
                }
            }
        }
    }

    @MainActor
    private func seek(_ speech: XCUIVoiceOverService, matches: (String) -> Bool) throws -> String {
        var heard = [String]()
        func observe(_ output: XCUIVoiceOverService.Output) -> String? {
            let text = output.utterance
            heard.append(text)
            return matches(text) ? text : nil
        }
        if let first = try? speech.currentSpeech(), let match = observe(first) { return match }
        for _ in 0..<4 {
            if let entry = try? speech.moveIn(), let match = observe(entry) { return match }
        }
        let deadline = Date().addingTimeInterval(18)
        for _ in 0..<120 where Date() < deadline {
            if let next = try? speech.moveForward(), let match = observe(next) { return match }
        }
        XCTFail("VoiceOver never spoke the expected item; observed: \(heard)")
        throw SpeechFailure.missingUtterance
    }
}

private enum SpeechFailure: Error { case missingUtterance }
