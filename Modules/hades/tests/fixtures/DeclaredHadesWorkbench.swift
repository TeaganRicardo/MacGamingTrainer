import Foundation
import XCTest

func declaredWorkbench() throws -> GamePackWorkbench {
    let module = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_HADES_PACK_FIXTURE_ROOT"]))
    let commands = try JSONSerialization.jsonObject(with: Data(contentsOf: module.appendingPathComponent("commands.json"))) as! [[String: Any]]
    let localization = try JSONSerialization.jsonObject(with: Data(contentsOf: module.appendingPathComponent("presentation/Localization/hades.en.json"))) as! [String: Any]
    let texts = localization["entries"] as! [String: String]
    return try GamePackWorkbench.validated(Data(contentsOf: module.appendingPathComponent("workbench.json")),
        commands: Set(commands.map { $0["name"] as! String }), prefix: "hades.", texts: Set(texts.keys))
}
