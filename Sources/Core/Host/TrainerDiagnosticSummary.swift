import Foundation

/// A diagnostic presentation can carry typed arguments without altering the
/// raw evidence fields that support exports and older readers.
package struct BackendDiagnosticPresentation: Codable, Equatable {
    package struct Argument: Codable, Equatable {
        package let kind: String
        package let text: String?
        package let number: Double?
        package init(kind: String, text: String? = nil, number: Double? = nil) {
            self.kind = kind
            self.text = text
            self.number = number
        }
    }
    package let key: String
    package let arguments: [Argument]
    package init(key: String, arguments: [Argument]) {
        self.key = key
        self.arguments = arguments
    }
}

package struct BackendDiagnosticCheck: Codable {
    package let id: String
    package let name: String
    package let nameArguments: [String]?
    package let ok: Bool
    package let detail: String
    package let detailArguments: [String]?
    package let status: String?
    package var namePresentation: BackendDiagnosticPresentation? = nil
    package var detailPresentation: BackendDiagnosticPresentation? = nil
}

extension BackendDiagnosticCheck {
    package init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try fields.decode(String.self, forKey: .name)
        nameArguments = try fields.decodeIfPresent([String].self, forKey: .nameArguments)
        ok = try fields.decode(Bool.self, forKey: .ok)
        detail = try fields.decode(String.self, forKey: .detail)
        detailArguments = try fields.decodeIfPresent([String].self, forKey: .detailArguments)
        status = try fields.decodeIfPresent(String.self, forKey: .status)
        // Presentation is additive and advisory. An old or newer Worker
        // with an unrecognized presentation must not erase raw check evidence.
        namePresentation = try? fields.decode(BackendDiagnosticPresentation.self, forKey: .namePresentation)
        detailPresentation = try? fields.decode(BackendDiagnosticPresentation.self, forKey: .detailPresentation)
    }
}

/// Display-only part of an existing diagnostics result. The rest of the
/// report belongs to the module and stays opaque, including exported fields.
package struct BackendDiagnosticSummary: Codable {
    package let checks: [BackendDiagnosticCheck]

    private enum Key: String, CodingKey { case checks, diagnostics }
    package init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        // Match the export path. Only the result can be an envelope.
        // A matching key inside the report belongs to the Pack.
        let report = fields.contains(.diagnostics)
            ? try fields.nestedContainer(keyedBy: Key.self, forKey: .diagnostics) : fields
        checks = try report.decode([BackendDiagnosticCheck].self, forKey: .checks)
    }
    package func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(checks, forKey: .checks)
    }
}
