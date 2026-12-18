import Foundation

func saveDocument() throws {
    let documents = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("documents")
    var statuses = [String]()
    for file in try FileManager.default.contentsOfDirectory(atPath: documents.path).sorted() {
        let path = documents.appendingPathComponent(file).path
        let input = try Data(contentsOf: URL(fileURLWithPath: path))
        do {
            var document = try HadesSaveDocument(decoding: input)
            let raw = try document.encoded()
            precondition(raw == input)
            document.header.completedRuns += 1
            try document.encoded().write(to: URL(fileURLWithPath: path + ".header"))
            document.values.append(.string(Data([0xff, 0x81, 0x00])))
            let edited = try document.encoded()
            let reread = try HadesSaveDocument(decoding: edited)
            let roundtrip = try reread.encoded()
            precondition(roundtrip == edited)
            try edited.write(to: URL(fileURLWithPath: path + ".edited"))
            statuses.append("ok")
        } catch let failure as SaveFailure {
            statuses.append(failure.code + " " + failure.presentation)
        }
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: statuses))
}
