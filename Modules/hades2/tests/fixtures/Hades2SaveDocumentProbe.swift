import Foundation

func saveDocument() throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    for name in names.sorted() {
        let file = dir.appendingPathComponent(name)
        let raw = try Data(contentsOf: file)
        do {
            var doc = try Hades2SaveDocument(raw)
            precondition(!name.hasPrefix("reject-"), name)
            let original = try doc.encoded()
            precondition(raw == original, name)
            if name.hasPrefix("physical-") {
                let range = doc.header.scalarRanges["timestamp"]!
                let stamped = try doc.encoded(headerEdits: [range: Data(repeating: 0xff, count: 8)])
                precondition(raw[8..<12] == stamped[8..<12] && raw[20...] == stamped[20...])
                let reopened = try Hades2SaveDocument(stamped)
                precondition(reopened.header.timestamp == UInt64.max)
                for key in ["Echo", 1] as [Any] {
                    do {
                        try doc.setScalar(.boolean(false), path: [key], createParent: false)
                        fatalError("Accepted ambiguous key")
                    } catch Hades2SaveDocument.Lookup.ambiguous {}
                }
                let afterRefusals = try doc.encoded()
                precondition(afterRefusals == raw)
                try doc.setNumber(1.25, path: ["GameState", "GameplayTime"])
                try doc.encoded().write(to: file.appendingPathExtension("edited"))
            } else if name.hasPrefix("named-") {
                // Header-only reads and full documents must expose the same fields.
                let version: UInt16 = name == "named-17" ? 17 : 18
                for header in [try Hades2SaveHeader(raw), doc.header] {
                    precondition(header.version == version && header.flags == 3, name)
                    precondition(header.timestamp == 0x0102030405060708 && header.location == "Crossroads", name)
                    precondition(header.completedRuns == 42 && header.metaPoints == 314, name)
                    precondition(header.shrinePoints == 9 && header.grasp == 30, name)
                    precondition(header.cosmetics == (version == 18 ? 17 : nil), name)
                    precondition(header.cosmeticsSlot.count == (version == 18 ? 4 : 0), name)
                    precondition(header.easyMode == 0 && header.hardMode == 1, name)
                    precondition(header.notable == ["GameState", "CurrentRun"], name)
                    precondition(header.mapName == "Hub_Main" && header.nextMapName == "F_Opening01", name)
                }
                print("\(name): checked golden SGB1 fields and exact round trip")
            } else if name == "ordered-edit" {
                try doc.setNumber(999.0, path: ["GameState", "MetaPoints"])
                try doc.encoded().write(to: file.appendingPathExtension("edited"))
            } else if name == "partition-edit" {
                try doc.setScalar(nil, path: [1], createParent: false)
                try doc.encoded().write(to: file.appendingPathExtension("array-edited"))
                try doc.setScalar(nil, path: ["named"], createParent: false)
                try doc.encoded().write(to: file.appendingPathExtension("hash-edited"))
            } else if name.hasPrefix("edit-") {
                try doc.setNumber(1.25, path: ["GameState", "GameplayTime"])
                try doc.setNumber(53, path: ["GameState", "TotalRequiredEnemyKills"])
                try doc.encoded().write(to: file.appendingPathExtension("edited"))
            }
        } catch {
            if !name.hasPrefix("reject-") {
                FileHandle.standardError.write(Data("Unexpected rejection of Save case \(name)\n".utf8))
                throw error
            }
        }
    }
}
