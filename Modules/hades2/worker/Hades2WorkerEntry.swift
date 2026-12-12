import Foundation

// No live attachment until the native lifecycle owner is available.
// The replay build supplies a recorded reader instead of this initializer.
extension Hades2Worker {
    convenience init(dataDirectory: URL) throws {
        self.init(reader: nil)
    }
}
