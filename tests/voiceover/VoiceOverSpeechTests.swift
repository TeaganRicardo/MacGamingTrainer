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
        for _ in 0..<60 {
            if let match = observe(try speech.moveForward()) { return match }
        }
        XCTFail("VoiceOver never spoke the expected item; observed: \(heard)")
        throw SpeechFailure.missingUtterance
    }
}

private enum SpeechFailure: Error { case missingUtterance }
