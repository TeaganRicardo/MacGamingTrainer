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
                    let focusFile = work.appendingPathComponent("peers/\(scenario)/keyboard-focus-\(locale).txt")
                    try? FileManager.default.removeItem(at: focusFile)
                    app.launchArguments = [work.path, scenario, locale, FixturePaths.python, value]
                    app.launch()
                    defer { app.terminate() }
                    XCTAssertTrue(app.windows["Workbench Speech"].waitForExistence(timeout: 10))
                    app.activate()
                    let isEdit = scenario == "hades2-wide" || scenario == "hades2-limit"
                    let roles = isEdit ? ["text field", "edit tex", "文本栏", "文本框", "编辑文本"]
                                       : ["slide", "滑块", "滑桿"]
                    // The AppKit fixture establishes actual keyboard focus
                    // with makeFirstResponder, as our other native tests do.
                    // This witness is setup only and contains no spoken value.
                    let deadline = Date().addingTimeInterval(10)
                    var keyboardFocus = ""
                    repeat {
                        keyboardFocus = (try? String(contentsOf: focusFile, encoding: .utf8)) ?? ""
                        if !keyboardFocus.isEmpty { break }
                        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                    } while Date() < deadline
                    guard keyboardFocus.localizedCaseInsensitiveContains(label) else {
                        XCTFail("Native keyboard focus not established for \(label): \(keyboardFocus)")
                        return
                    }
                    app.typeKey(XCUIKeyboardKey.F4, modifierFlags: [.control, .option, .shift, .function])
                    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                    // VO–Fn–F3 describes the item at the cursor, including its
                    // current value. The preceding F4 chord only moves the cursor.
                    app.typeKey(XCUIKeyboardKey.F3, modifierFlags: [.control, .option, .function])
                    let utterance: String
                    do {
                        utterance = try focusedSpeech(speech, advanceFrom: isEdit ? nil : label) { text in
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

    @MainActor
    func testBilingualHostedSpeedPreviews() throws {
        struct Snapshot: Decodable {
            let text: String
            let accessibility: String
            let model: Double
            let writes: Int
        }
        struct Evidence: Decodable {
            let origin: Snapshot
            let away: Snapshot
            let returned: Snapshot
            let refreshed: Snapshot
            let refreshedStatus: Bool
        }

        let work = URL(fileURLWithPath: FixturePaths.home)
        let app = XCUIApplication(url: work.appendingPathComponent("WorkbenchSpeech.app"))
        for (scenario, startText, awayText, unchanged) in [
            ("hades-preview", "200", "100", 2.0), ("hades2-preview", "200", "100", 2.0),
            ("deadcells", "25", "50", 0.25),
        ] {
            for locale in ["en", "zh-CN"] {
                try XCTContext.runActivity(named: "Native preview: \(scenario) · \(locale)") { activity in
                    let folder = work.appendingPathComponent("peers/\(scenario)")
                    // The fixture app owns all writes to its isolated peer
                    // folder; XCTest reads only this launch's fresh witness.
                    let nonce = UUID().uuidString
                    let result = folder.appendingPathComponent("preview-result-\(nonce).json")
                    app.launchArguments = [work.path, scenario, locale, FixturePaths.python, startText, "preview", nonce]
                    app.launch()
                    defer { app.terminate() }
                    XCTAssertTrue(app.windows["Workbench Speech"].waitForExistence(timeout: 10))
                    app.activate()
                    let activationDeadline = Date().addingTimeInterval(5)
                    while app.state != .runningForeground && Date() < activationDeadline {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    }
                    XCTAssertEqual(app.state, .runningForeground)
                    let deadline = Date().addingTimeInterval(18)
                    var captured: Data?
                    repeat {
                        captured = try? Data(contentsOf: result)
                        if captured != nil { break }
                        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    } while Date() < deadline
                    let raw = try XCTUnwrap(captured, "the active fixture did not produce preview evidence")
                    let text = String(decoding: raw, as: UTF8.self)
                    let witness = XCTAttachment(string: text)
                    witness.name = "\(scenario)-\(locale)-native-preview"
                    witness.lifetime = .keepAlways
                    activity.add(witness)
                    print("HOSTED_SPEED_PREVIEW \(scenario) \(locale): \(text)")
                    let evidence = try XCTUnwrap(try? JSONDecoder().decode(Evidence.self, from: raw), text)
                    XCTAssertEqual(evidence.origin.text, startText)
                    XCTAssertEqual(evidence.origin.accessibility, startText + "%")
                    if scenario == "hades-preview" { XCTAssertEqual(evidence.origin.writes, 0) }
                    XCTAssertEqual(evidence.away.text, awayText)
                    XCTAssertEqual(evidence.away.accessibility, awayText + "%")
                    for stage in [evidence.returned, evidence.refreshed] {
                        XCTAssertEqual(stage.text, startText)
                        XCTAssertEqual(stage.accessibility, startText + "%")
                    }
                    for stage in [evidence.origin, evidence.away, evidence.returned, evidence.refreshed] {
                        XCTAssertEqual(stage.model, unchanged)
                        XCTAssertEqual(stage.writes, evidence.origin.writes, "preview or return wrote speed")
                    }
                    XCTAssertTrue(evidence.refreshedStatus)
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
    private func focusedSpeech(_ speech: XCUIVoiceOverService, advanceFrom anchor: String?,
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
            if let anchor, let last = heard.last, last.localizedCaseInsensitiveContains(anchor) { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        } while Date() < deadline
        if let anchor, let last = heard.last, last.localizedCaseInsensitiveContains(anchor) {
            var leftText = false
            // Each hosted speech move can take several seconds. Leave time
            // to cross the unit and shortcut labels before the native slider.
            let end = Date().addingTimeInterval(45)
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
