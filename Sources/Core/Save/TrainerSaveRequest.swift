/// The Save Editor shapes Core renders, one number for the Host and every
/// Worker. docs/development/swift-save-worker.md describes them. Raise it only
/// when one side built for the old shapes would misread the new ones.
enum TrainerSaveEditorContract {
    static let version = 1
    /// The value type of text only its Worker can read. Core shows and edits
    /// that text and returns it unparsed.
    static let typedText = "typedText"
}

/// The Save manager and worker service switch over the same set of operations.
/// The payload is encoded as the existing flat `params` object, not Swift's
/// synthesized associated-value enum representation.
enum TrainerSaveRequest: Equatable {
    case list
    case backup(name: String?)
    case rename(id: String, name: String)
    case retention(maxCount: Int, maxBytes: Int)
    case protect(id: String, protected: Bool)
    case delete(id: String)
    case deleteLeftover(name: String)
    case openFolder(id: String?)
    case restore(id: String, preserveCurrent: Bool)
    case cancelStaged
    case applyStaged(id: String?)

    enum Command: String, Codable {
        case list = "core.save.list", backup = "core.save.backup", rename = "core.save.rename"
        case retention = "core.save.set_retention", protect = "core.save.protect", delete = "core.save.delete"
        case deleteLeftover = "core.save.delete_leftover"
        case openFolder = "core.save.open_folder", restore = "core.save.restore"
        case cancelStaged = "core.save.cancel_staged", applyStaged = "core.save.apply_staged"
    }

    struct Parameters: Codable, Equatable {
        // The Host's synthesized encoder and the worker's token-aware decoder
        // use the same keys; decoding Int with JSONDecoder would also admit 1.0.
        enum CodingKeys: String, CodingKey {
            case snapshotId, name, maxCount, maxBytes, protected, preserveCurrent
        }

        var snapshotId: String?
        var name: String?
        var maxCount: Int?
        var maxBytes: Int?
        var protected: Bool?
        var preserveCurrent: Bool?
    }

    var wire: (command: Command, params: Parameters) {
        switch self {
        case .list: return (.list, .init())
        case let .backup(name): return (.backup, .init(name: name))
        case let .rename(id, name): return (.rename, .init(snapshotId: id, name: name))
        case let .retention(count, bytes): return (.retention, .init(maxCount: count, maxBytes: bytes))
        case let .protect(id, protected): return (.protect, .init(snapshotId: id, protected: protected))
        case let .delete(id): return (.delete, .init(snapshotId: id))
        case let .deleteLeftover(name): return (.deleteLeftover, .init(name: name))
        case let .openFolder(id): return (.openFolder, .init(snapshotId: id))
        case let .restore(id, preserve): return (.restore, .init(snapshotId: id, preserveCurrent: preserve))
        case .cancelStaged: return (.cancelStaged, .init())
        case let .applyStaged(id): return (.applyStaged, .init(snapshotId: id))
        }
    }
}
