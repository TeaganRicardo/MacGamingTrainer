import Foundation
import XCTest

final class DaveOfflineSaveTests: XCTestCase {
    func testSyntheticSnapshotLabelsAndRestore() throws {
        struct Manifest: Decodable { let saveManagement: SaveManagement }
        let module = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_MODULE"]),
                         isDirectory: true)
        // The launcher owns TMPDIR so it can still remove this fixture if it
        // has to kill XCTest before the test's defer runs.
        let scratch = ProcessInfo.processInfo.environment["TMPDIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.temporaryDirectory
        let directory = scratch.appendingPathComponent("dave-snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let home = directory.appendingPathComponent("home", isDirectory: true)
        let spec = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf:
            module.appendingPathComponent("module.json"))).saveManagement
        var running = false
        let service = try CoreSaveService(gameID: "dave_the_diver", spec: spec,
            dataDirectory: home.appendingPathComponent("trainer"), home: home,
            provider: DaveTheDiverSaves(), running: { running })

        func shown(_ snapshot: SaveSnapshot) throws -> TrainerSaveSnapshot {
            try XCTUnwrap(TrainerSaveSnapshot(wire: snapshot.row.mapValues(TrainerCore.BackendValue.init)))
        }
        func seed(_ relative: String, _ byte: UInt8) throws -> URL {
            let url = home.appendingPathComponent("Library/Application Support/" + relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([byte]).write(to: url)
            return url
        }
        let local = "com.nexon.dave/SteamSData/"
        let cache = "Steam/userdata/90001/1868140/remote/"
        let file = "GameSave_00_GD.sav"
        let steam = try seed(cache + file, 1)
        // The original provider used Core's default timestamp and no localized metadata.
        let legacy = try CoreSaveService(gameID: "dave_the_diver", spec: spec,
            dataDirectory: home.appendingPathComponent("trainer"), home: home, running: { false })
        let old = try legacy.backup()
        let original = try shown(service.snapshot(old.id))
        let minuteTimestamp = #/\A[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\z/#
        XCTAssertTrue(original.valid && !original.automaticName && original.displayDetails(for: "en").isEmpty)
        XCTAssertNotNil(original.name.wholeMatch(of: minuteTimestamp))
        XCTAssertTrue(original.displayName(for: "zh-CN") == original.name)
        let first = try shown(service.backup())
        XCTAssertNotNil(first.displayName(for: "en").wholeMatch(of: #/\A[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2} · Steam cache\z/#))
        XCTAssertNotNil(first.displayName(for: "zh-CN").wholeMatch(of: #/\A[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2} · Steam 缓存\z/#))
        XCTAssertTrue(first.displayDetails(for: "en") == ["Steam cache · 1 file · 1 account folder"])
        let main = try seed(local + "90001/" + file, 2)
        _ = try seed(local + "90001/GameSave_00_GD_o.sav", 3)
        _ = try seed(local + "90002/" + file, 4)
        let ignored = try seed(local + "90002/GameSave_00_GD.sav.bak", 5)
        let backup = try service.backup()
        let view = try shown(service.snapshot(backup.id))
        XCTAssertTrue(view.fileCount == 4 && view.automaticName)
        XCTAssertTrue(view.displayName(for: "en").hasSuffix(" · Local saves + Steam cache"))
        XCTAssertTrue(view.displayDetails(for: "zh-CN") == ["本地存档 · 3 个文件 · 2 个账号目录", "Steam 缓存 · 1 个文件 · 1 个账号目录"])
        for language in ["en", "zh-CN"] {
            let text = ([view.displayName(for: language)] + view.displayDetails(for: language)).joined()
            XCTAssertTrue(!text.contains("90001") && !text.contains("90002") && !text.contains(file))
        }
        let custom = try shown(service.backup(name: "Before dive"))
        XCTAssertTrue(custom.displayName(for: "zh-CN") == "Before dive")
        XCTAssertTrue(custom.displayDetails(for: "en").first == "Local saves · 3 files · 2 account folders")
        try FileManager.default.removeItem(at: steam)
        try Data([6]).write(to: main)
        try Data([7]).write(to: ignored)
        running = true
        do { _ = try service.restore(backup.id, preserve: true); XCTFail("unexpected restore") }
        catch let error as SaveFailure { XCTAssertTrue(error.code == "staged_unavailable") }
        running = false
        let result = try service.restore(backup.id, preserve: true)
        let previous = try service.snapshot(result["previousSnapshotId"] as! String)
        let checkpoint = try shown(previous)
        XCTAssertTrue(checkpoint.displayName(for: "en").hasSuffix(" · Local saves"))
        XCTAssertTrue(checkpoint.displayDetails(for: "zh-CN").count == 1)
        let bytes = try [steam, main, ignored].map { try Data(contentsOf: $0) }
        XCTAssertTrue(bytes == [Data([1]), Data([2]), Data([7])])
        let reread = try shown(service.snapshot(backup.id))
        XCTAssertTrue(reread.displayDetails(for: "zh-CN") == view.displayDetails(for: "zh-CN"))
        print("dave_offline_snapshot_xctest_ok")
    }
}
