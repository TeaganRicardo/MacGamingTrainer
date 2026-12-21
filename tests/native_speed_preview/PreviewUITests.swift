import XCTest

final class PreviewUITests: XCTestCase {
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
        let app = XCUIApplication(url: work.appendingPathComponent("WorkbenchPreview.app"))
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
                    app.launchArguments = [work.path, scenario, locale, FixturePaths.python, startText, nonce]
                    app.launch()
                    defer { app.terminate() }
                    XCTAssertTrue(app.windows["Workbench Speed Preview"].waitForExistence(timeout: 10))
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
}
