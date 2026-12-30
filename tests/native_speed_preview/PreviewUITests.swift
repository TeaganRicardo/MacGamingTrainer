import XCTest

final class PreviewUITests: XCTestCase {
    @MainActor
    func testBilingualHostedSpeedPreviews() throws {
        struct Snapshot: Decodable {
            let text: String

            let model: Double
            let worker: Double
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
                    // XCTest grants this launch a start signal through the
                    // app's native fixture-only button after foregrounding it.
                    let nonce = try XCTUnwrap(FixturePaths.nonces["\(scenario):\(locale)"])
                    let result = folder.appendingPathComponent("preview-result-\(nonce).json")
                    let home = folder.appendingPathComponent("home-\(nonce)")
                    let ledger = folder.appendingPathComponent("commands-\(nonce).jsonl")
                    guard FileManager.default.fileExists(atPath: home.path),
                          !FileManager.default.fileExists(atPath: result.path),
                          !FileManager.default.fileExists(atPath: ledger.path) else {
                        XCTFail("Prepare a fresh staged preview before testing")
                        return
                    }
                    app.launchEnvironment = [
                        "HOME": home.path, "CFFIXED_USER_HOME": home.path,
                        "MGT_PREVIEW_LEDGER": ledger.path,
                    ]
                    app.launchArguments = [work.path, scenario, locale, startText, nonce]
                    app.launch()
                    defer { app.terminate() }
                    // XCTest's first timed poll is about a second away even
                    // when launch already exposed the window and start button.
                    let window = app.windows["Workbench Speed Preview"]
                    guard window.exists || window.waitForExistence(timeout: 10) else {
                        XCTFail("XCTest did not find the preview window")
                        return
                    }
                    app.activate()
                    let activationDeadline = Date().addingTimeInterval(5)
                    while app.state != .runningForeground && Date() < activationDeadline {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    }
                    guard app.state == .runningForeground else {
                        XCTFail("XCTest did not foreground the preview app")
                        return
                    }
                    let start = app.buttons["fixture.preview.start"]
                    guard (start.exists && start.isHittable) ||
                        (start.waitForExistence(timeout: 5) && start.isHittable) else {
                        XCTFail("XCTest did not expose the foreground preview start control")
                        return
                    }
                    start.click()
                    // Allow the fixture to report its bounded readiness, drag
                    // and refresh failures as well as successful evidence.
                    let deadline = Date().addingTimeInterval(24)
                    var captured: Data?
                    repeat {
                        captured = try? Data(contentsOf: result)
                        if captured != nil { break }
                        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    } while Date() < deadline
                    guard let raw = captured else {
                        XCTFail("the active fixture did not produce preview evidence")
                        return
                    }
                    let text = String(decoding: raw, as: UTF8.self)
                    let witness = XCTAttachment(string: text)
                    witness.name = "\(scenario)-\(locale)-native-preview"
                    witness.lifetime = .keepAlways
                    activity.add(witness)
                    print("HOSTED_SPEED_PREVIEW \(scenario) \(locale): \(text)")
                    guard let evidence = try? JSONDecoder().decode(Evidence.self, from: raw) else {
                        XCTFail(text)
                        return
                    }
                    XCTAssertEqual(evidence.origin.text, startText)

                    if scenario == "hades-preview" { XCTAssertEqual(evidence.origin.writes, 0) }
                    XCTAssertEqual(evidence.away.text, awayText)

                    for stage in [evidence.returned, evidence.refreshed] {
                        XCTAssertEqual(stage.text, startText)

                    }
                    for stage in [evidence.origin, evidence.away, evidence.returned, evidence.refreshed] {
                        XCTAssertEqual(stage.model, unchanged)
                        XCTAssertEqual(stage.worker, unchanged)
                        XCTAssertEqual(stage.writes, evidence.origin.writes, "preview or return wrote speed")
                    }
                    XCTAssertTrue(evidence.refreshedStatus)
                }
            }
        }
    }
}
