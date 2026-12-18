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
            } else if name.hasPrefix("edit-") {
                try doc.setNumber(1.25, path: ["GameState", "GameplayTime"])
                try doc.setNumber(53, path: ["GameState", "TotalRequiredEnemyKills"])
                try doc.encoded().write(to: file.appendingPathExtension("edited"))
            }
        } catch {
            if !name.hasPrefix("reject-") { throw error }
        }
    }
}
