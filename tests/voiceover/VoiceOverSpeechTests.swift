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
            ("hades2-positive", "Game Speed", "游戏速度", "112.5"), // Same control and unchanged 0% hint.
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
                    let isEdit = scenario == "hades2-wide" || scenario == "hades2-limit"
                    let roles = isEdit ? ["text field", "edit tex", "文本栏", "文本框", "编辑文本"]
                                       : ["slide", "滑块", "滑桿"]
                    let control = app.textFields.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
                    XCTAssertTrue(control.waitForExistence(timeout: 10), "No native control: \(label)")
                    guard control.exists else { return }
                    let viewport = app.scrollViews.firstMatch
                    if viewport.exists {
                        for _ in 0..<4 {
                            let bounds = viewport.frame
                            let rect = control.frame
                            if bounds.contains(CGPoint(x: rect.midX, y: rect.midY)) { break }
                            let delta: CGFloat = rect.midY > bounds.midY ? -300 : 300
                            viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                                .scroll(byDeltaX: 0, deltaY: delta)
                        }
                    }
                    let visible = viewport.exists ? viewport.frame : app.windows["Workbench Speech"].frame
                    let rect = control.frame
                    guard visible.contains(CGPoint(x: rect.midX, y: rect.midY)) else {
                        XCTFail("Native control outside the viewport: \(rect), viewport: \(visible)")
                        return
                    }
                    // Keyboard focus starts at the actual editable field,
                    // without typing or changing it. VO-Shift-Fn-F4 moves
                    // VoiceOver to keyboard focus; the slider is adjacent.
                    control.click()
                    app.typeKey(XCUIKeyboardKey.F4, modifierFlags: [.control, .option, .shift, .function])
                    let utterance: String
                    do {
                        utterance = try focusedSpeech(speech, advance: !isEdit) { text in
                            let primary = Self.withoutHint(text)
                            return primary.localizedCaseInsensitiveContains(label)
                                && roles.contains { primary.localizedCaseInsensitiveContains($0) }
                        }
                    } catch {
                        XCTFail("No spoken value for \(scenario)/\(locale): \(error)")
                        return
                    }
                    let primary = Self.withoutHint(utterance)
                    XCTAssertTrue(primary.contains("%") || primary.localizedCaseInsensitiveContains("percent")
                                  || primary.contains("百分比") || primary.contains("百分之"), primary)
                    let spokenValue = Self.firstSpokenValue(primary)
                    XCTAssertEqual(spokenValue, Double(value), "Focused value: \(utterance)")
                    if scenario == "hades2-positive" {
                        XCTAssertNotEqual(spokenValue, 0, "The unchanged pause hint must not pass as the current value")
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

    func testHintCannotSupplyCurrentValue() {
        XCTAssertEqual(Self.firstSpokenValue(Self.withoutHint(
            "Game Speed, 112.5%, slider, Type 0–1000% (0% pauses); drag from 10–500%.")), 112.5)
        XCTAssertNil(Self.firstSpokenValue(Self.withoutHint(
            "Game Speed, slider, Type 0–1000% (0% pauses); drag from 10–500%.")))
        XCTAssertEqual(Self.firstSpokenValue(Self.withoutHint(
            "Game Speed, 100%, slider, Enter 25–300% in whole points.")), 100)
        XCTAssertEqual(Self.firstSpokenValue(Self.withoutHint(
            "伤害倍率，百分比，9,999.99，编辑文本。")), 9999.99)
    }

    private static func withoutHint(_ text: String) -> String {
        let starts = ["Type ", "Enter ", "Set game speed", "Drag from ", "Clear to ",
                      "Use the ", "You are currently on ", "输入", "可提前", "拖动", "清空"]
        let hints = starts.compactMap { text.range(of: $0, options: [.caseInsensitive])?.lowerBound }
        return String(text[..<(hints.min() ?? text.endIndex)])
    }

    private static func firstSpokenValue(_ text: String) -> Double? {
        let normalized = text.replacingOccurrences(of: "(?<=[0-9])[,\u{202F}\u{00A0}](?=[0-9]{3}(?![0-9]))",
                                                   with: "", options: .regularExpression)
        guard let range = normalized.range(of: "[0-9]+(?:[.][0-9]+)?", options: .regularExpression) else { return nil }
        return Double(normalized[range])
    }

    @MainActor
    private func focusedSpeech(_ speech: XCUIVoiceOverService, advance: Bool,
                               matches: (String) -> Bool) throws -> String {
        var heard = [String]()
        func observe(_ result: XCUIVoiceOverService.Output) -> String? {
            let phrase = result.utterance
            if heard.last != phrase { heard.append(phrase) }
            return matches(phrase) ? phrase : nil
        }
        let deadline = Date().addingTimeInterval(5)
        repeat {
            if let output = try? speech.currentSpeech(), let phrase = observe(output) { return phrase }
            if advance && !heard.isEmpty { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        } while Date() < deadline
        if advance {
            var leftText = false
            let end = Date().addingTimeInterval(20)
            for _ in 0..<18 where Date() < end {
                if !leftText, let utterance = heard.last, utterance.localizedCaseInsensitiveContains("in text") {
                    leftText = true
                    if let output = try? speech.moveOut(), let phrase = observe(output) { return phrase }
                }
                if let output = try? speech.moveForward(), let phrase = observe(output) { return phrase }
            }
        }
        throw SpeechFailure.unexpectedFocus(heard)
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

private enum SpeechFailure: Error {
    case missingUtterance
    case unexpectedFocus([String])
}
