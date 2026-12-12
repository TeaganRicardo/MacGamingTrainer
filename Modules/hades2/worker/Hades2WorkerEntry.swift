import Foundation

// No live attachment until the native lifecycle owner is available.
// The replay build supplies a recorded reader instead of this initializer.
extension Hades2Worker {
    convenience init(dataDirectory: URL) throws {
        // Until an installation is selected, snapshot labels use the stored map.
        let provider = Hades2SaveProvider { _, _ in nil }
        let saves = try WorkerSave(dataDirectory: dataDirectory, codec: Hades2SaveCodec(), provider: provider)
        self.init(reader: nil, saves: saves)
    }
}
