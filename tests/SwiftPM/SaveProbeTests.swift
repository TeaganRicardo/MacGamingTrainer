import Foundation
import XCTest

final class SaveProbeTests: XCTestCase {
    func testSaveTransactionsAcrossIndependentProcesses() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        #if os(macOS)
        let binaries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        #else
        let binaries = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        #endif
        let probe = binaries.appendingPathComponent("SaveProbe")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: probe.path), probe.path)
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        command.arguments = ["python3", root.appendingPathComponent("tests/swift_backend_save_fixture.py").path, probe.path]
        let output = Pipe()
        command.standardOutput = output
        command.standardError = output
        try command.run()
        let transcript = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        command.waitUntilExit()
        print(transcript, terminator: "")
        XCTAssertEqual(command.terminationStatus, 0, transcript)
        XCTAssertTrue(transcript.contains("macos_fixture_watchdog_reporting_ok"), transcript)
        XCTAssertTrue(transcript.contains("save-transaction-ok"), transcript)
    }
}
