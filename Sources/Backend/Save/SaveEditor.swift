import Foundation

/// Only structured rows explicitly declared as relative scales use this display contract.
func relativePercentSaveRow(_ row: SaveObject, basis: String, encoded: NSNumber) -> SaveObject {
    var result = row
    let locale = Locale(identifier: "en_US_POSIX")
    // Use the shortest round-trip spelling of the stored factor, not a rounded UI value.
    guard let legacy = Decimal(string: String(encoded.doubleValue), locale: locale), !legacy.isNaN else { return row }
    var percent = legacy * 100
    guard !percent.isNaN else { return row }
    result["displayValue"] = NSDecimalString(&percent, locale) + "%"
    result["relativePercentBasis"] = basis
    return result
}

enum SaveEditorRefusal {
    case unknownDetail, unsupportedEdit, emptyDraft

    var failure: SaveFailure {
        switch self {
        case .unknownDetail: .value("Unknown entry.")
        case .unsupportedEdit: .editor("Unsupported edit.")
        case .emptyDraft: .editor("No changes to apply.")
        }
    }
}

/// One admitted search and page. A module that projects its own contract rows
/// uses the same bounds and the same owner-complete pages as a flat codec.
struct SaveEditorQuery {
    let domain: String?
    let text: String
    private let domains: [SaveObject]
    private let offset, limit: Int

    init(_ params: SaveObject, domains: [SaveObject]) throws {
        let domain = params["domain"] as? String
        let allowed = ["workspaceId", "baselineGeneration", "domain", "language", "query", "offset", "limit"]
        guard Set(params.keys).isSubset(of: allowed),
              params["domain"] == nil || params["domain"] is NSNull || domains.contains(where: { $0["id"] as? String == domain }),
              let text = (params["query"] ?? "") as? String, text.unicodeScalars.count <= 256,
              let offset = BackendFiles.integer(params["offset"] ?? 0), offset >= 0,
              let limit = BackendFiles.integer(params["limit"] ?? 40), (1...200).contains(limit) else {
            throw SaveFailure.editor("Invalid search or page.")
        }
        self.domain = domain
        self.text = text
        self.domains = domains
        self.offset = offset
        self.limit = limit
    }

    /// Rows of one owner always share a page, so a page can hold more than `limit` rows.
    func page(_ rows: [SaveObject], project: (SaveObject) -> SaveObject = { $0 }) -> SaveObject {
        var owners = [Data](), groups = [Data: [SaveObject]]()
        for row in rows {
            let owner = Data((row["ownerId"] as? String ?? "").utf8)
            if groups[owner] == nil { owners.append(owner) }
            groups[owner, default: []].append(row)
        }
        var start = offset, count = 0, selected = [SaveObject]()
        for owner in owners {
            let group = groups[owner]!
            if count + group.count > offset, selected.count < limit {
                if selected.isEmpty { start = count }
                selected += group
            }
            count += group.count
        }
        return ["domain": domain as Any? ?? NSNull(), "domains": domains, "rows": selected.map(project), "total": count,
                "offset": start, "limit": selected.count, "nextOffset": start + selected.count]
    }
}

/// The module owns eligibility, the byte codec, row meanings and their warnings.
/// Core owns document lifetimes, target selection, draft review and durable writes.
protocol SaveEditorCodec {
    associatedtype Document
    var batchPlanner: SaveBatchPlanner<Document>? { get }
    var defaultTarget: Bool { get }
    /// False only for codecs that also serve unversioned, direct editor clients.
    var requiresVersionedOpen: Bool { get }
    /// Editor writes have their own eligibility, independent of backup/restore.
    /// A caller may further restrict this permission but cannot widen it.
    var permitsRunningEdits: Bool { get }
    /// An in-place edit may address records by their position in the
    /// selected file. Such codecs must not rebind a draft to newer bytes.
    var pinsTargetContents: Bool { get }
    func failure(_ refusal: SaveEditorRefusal) -> SaveFailure
    func selected(for source: SaveKey, snapshotID: String?) throws -> Self
    func acceptsTarget(_ key: SaveKey) -> Bool
    func sources(_ files: [SaveFile]) throws -> [SaveObject]
    func targets(_ files: [SaveFile]) throws -> [SaveObject]
    func defaultSource(_ files: [SaveFile]) throws -> SaveKey?
    func sourceSelectionFailure(_ key: SaveKey?, file: SaveFile?, in spec: SaveManagement) -> SaveFailure?
    func validateRecoveryTarget(_ bytes: Data) throws
    func inventoryAnnotations(
        sourceFiles: [SaveFile], readableKeys: Set<SaveKey>, liveFiles: [SaveFile], snapshotID: String?, spec: SaveManagement
    ) -> SaveObject
    func decode(_ bytes: Data) throws -> Document
    func encode(_ document: Document) throws -> Data
    func domains(_ document: Document, language: String) throws -> [SaveObject]
    func rows(_ document: Document, language: String) throws -> [SaveObject]
    func stagedRows(_ document: Document, entryIDs: [String], generation: String, language: String) throws -> [SaveObject]
    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws
    func validate(_ draft: Document) throws
    func receiptChanges(_ edits: [SaveEdit], in installed: Document, language: String)
        -> [[String: String]]
}

extension SaveEditorCodec {
    var batchPlanner: SaveBatchPlanner<Document>? { nil }
    var defaultTarget: Bool { false }
    // Preserve the existing SDK behavior for already shipped codecs.
    var requiresVersionedOpen: Bool { false }
    var permitsRunningEdits: Bool { true }
    var pinsTargetContents: Bool { false }
    func failure(_ refusal: SaveEditorRefusal) -> SaveFailure { refusal.failure }
    func sourceSelectionFailure(_ key: SaveKey?, file: SaveFile?, in spec: SaveManagement) -> SaveFailure? { nil }
    func selected(for source: SaveKey, snapshotID: String?) throws -> Self { self }
    func acceptsTarget(_ key: SaveKey) -> Bool { true }
    func validateRecoveryTarget(_ bytes: Data) throws { throw SaveFailure.editor("Slot recovery is not supported.") }
    func targets(_ files: [SaveFile]) throws -> [SaveObject] { try sources(files) }
    func inventoryAnnotations(
        sourceFiles: [SaveFile], readableKeys: Set<SaveKey>, liveFiles: [SaveFile], snapshotID: String?, spec: SaveManagement
    ) -> SaveObject { [:] }
    // Flat codecs already enumerate all rows. Hierarchical codecs can resolve
    // just the requested physical IDs against this document's generation.
    func stagedRows(_ document: Document, entryIDs: [String], generation: String, language: String) throws -> [SaveObject] {
        try rows(document, language: language)
    }
    func validate(_ draft: Document) throws {}
    func receiptChanges(_ edits: [SaveEdit], in installed: Document, language: String)
        -> [[String: String]] { [] }
}

extension SaveFailure {
    static func editor(_ reason: String) -> Self {
        Self("invalid_request", "host.backend.error.invalidRequest", reason)
    }
    static func value(_ reason: String) -> Self {
        Self("invalid_request", "host.saveEditor.invalidValue", reason)
    }
}

private extension SaveKey {
    init?(row: SaveObject) {
        guard let id = row["rootId"] as? String, let path = row["relativePath"] as? String else { return nil }
        self.init(rootID: id, relativePath: path)
    }

    init(selection: Any?) throws {
        guard let row = selection as? SaveObject, row.count == 2, let key = SaveKey(row: row), key.isValid else {
            throw SaveFailure.editor("Select a single physical save.")
        }
        self = key
    }
}

private struct SaveTarget {
    let key: SaveKey
    let path: String
    var digest: String
}

private struct SaveSlotRecovery {
    let id = saveNonce()
    let source: SaveKey
    let snapshotID: String?
    let sourceHash: String
    let target: SaveTarget

    var receipt: SaveObject {
        var sourceIdentity = source.identity
        sourceIdentity["kind"] = snapshotID == nil ? "currentFile" : "managedBackup"
        sourceIdentity["snapshotId"] = snapshotID
        return ["source": sourceIdentity, "sourceSHA256": sourceHash,
                "target": target.key.identity, "targetSHA256": target.digest]
    }
}

// Module entry IDs address physical records. Canonically equivalent Unicode
// strings can name two different records, even in the same document.
private func matchesEntry(_ row: SaveObject, _ id: String) -> Bool {
    (row["id"] as? String)?.utf8.elementsEqual(id.utf8) == true
}

// A structural codec resolves every occurrence against one baseline. The
// same immutable edit object binds its result to the original slot, even if
// that record vanishes or moves; only Core constructs the review envelope.
final class SaveEdit {
    let id: String
    let operation: String
    let value: Any?

    fileprivate init(id: String, operation: String, value: Any?) {
        self.id = id
        self.operation = operation
        self.value = value
    }
}

struct SaveEditEffect {
    let id, name, before, after: String
}

struct SaveEditResult {
    let edit: SaveEdit
    let after: String?  // nil withdraws this intent
    var effects: [SaveEditEffect]
}

typealias SaveBatchInput = (edit: SaveEdit, row: SaveObject)
struct SaveBatchPlanner<Document> {
    // Core isolates by round-trip unless the planner supplies its own independent snapshot.
    var snapshot: ((Document) -> Document)? = nil
    let prepare: (Document, [SaveBatchInput], _ generation: String, _ language: String,
                  _ stagedSet: String?) throws -> (Document, [SaveEditResult])
}

private final class SaveDocument<Codec: SaveEditorCodec> {
    let codec: Codec
    let contract: Int?
    let id = saveNonce()
    var generation = saveNonce()
    let source: [String: String]
    let liveSource: SaveKey?  // nil when reading a managed backup
    var sourceHash: String
    var original: Codec.Document
    var destination: SaveTarget?
    var recovery = [String]()
    var edits = [SaveEdit]()
    var protected: Bool { !edits.isEmpty || !recovery.isEmpty }

    init(codec: Codec, contract: Int?, source: SaveKey, snapshotID: String?, raw: Data) throws {
        self.codec = codec
        self.contract = contract
        var metadata = source.identity
        metadata["kind"] = snapshotID == nil ? "currentFile" : "managedBackup"
        metadata["snapshotId"] = snapshotID
        self.source = metadata
        liveSource = snapshotID == nil ? source : nil
        sourceHash = saveHash(raw)
        original = try codec.decode(raw)
    }

    var identity: SaveObject {
        ["workspaceId": id, "baselineGeneration": generation, "source": source, "sourceSHA256": sourceHash,
         "target": destination?.key.identity as Any? ?? NSNull()]
    }
}

final class CoreSaveEditor<Codec: SaveEditorCodec> {
    private typealias Document = SaveDocument<Codec>
    private let service: CoreSaveService
    private let codec: Codec
    // MRU at the end; at most eight documents, never evict an unsaved draft.
    private var documents = [Document]()
    private var pendingRecovery: SaveSlotRecovery?

    init(service: CoreSaveService, codec: Codec) {
        self.service = service
        self.codec = codec
    }

    func close() {
        documents.removeAll()
        pendingRecovery = nil
    }

    /// Direct codec probes may omit the wire contract. A numbered request must
    /// select the supported Core contract before any file is read.
    private func contract(requested: Any?) throws -> Int? {
        if requested == nil && !codec.requiresVersionedOpen { return nil }
        guard BackendFiles.integer(requested) == TrainerSaveEditorContract.version else {
            throw SaveFailure("save_editor_contract_unsupported", "host.saveEditor.unsupportedContract",
                              "This Worker does not answer the requested Save Editor contract.")
        }
        return TrainerSaveEditorContract.version
    }

    /// Omitting an optional source may select the codec's default. An explicit
    /// null is not that request, and retargeting must not change the source.
    static func admitsSelection(_ command: String, _ params: SaveObject) -> Bool {
        !["source", "target", "snapshotId"].contains(where: { params[$0] is NSNull })
            && !(command == "save_editor_target" && (params["source"] != nil || params["snapshotId"] != nil))
    }

    /// A projection may inspect only the workspace that negotiated this shape.
    /// The same gate runs again at dispatch, before any edit or retarget.
    func versionedParameters(_ command: String, _ params: SaveObject,
                             invalidSelection: SaveFailure = .editor("Ambiguous file selection.")) throws -> SaveObject? {
        // Inventory and slot recovery are independent operations, not edits to a workspace.
        guard command.hasPrefix("save_editor_"),
              !["save_editor_inventory", "save_editor_preview_recovery", "save_editor_confirm_recovery"].contains(command) else { return nil }
        if command == "save_editor_open" {
            guard params["contract"] != nil else { return nil }
            guard Self.admitsSelection(command, params) else { throw invalidSelection }
            _ = try contract(requested: params["contract"])
            return params
        }
        guard let id = params["workspaceId"] as? String,
              let doc = documents.first(where: { $0.id == id }), doc.contract != nil else { return nil }
        guard Self.admitsSelection(command, params) else { throw invalidSelection }
        return try workspaceParameters(command, params, doc)
    }

    private func workspaceParameters(_ command: String, _ params: SaveObject, _ doc: Document) throws -> SaveObject {
        switch command {
        case "save_editor_query", "save_editor_detail", "save_editor_review":
            var input = params
            if doc.contract != nil { input["baselineGeneration"] = doc.generation }
            return input
        case "save_editor_close": return params
        default:
            guard let baseline = params["baselineGeneration"] as? String,
                  baseline.utf8.elementsEqual(doc.generation.utf8) else {
                throw SaveFailure("stale_baseline", "host.saveEditor.staleBaseline", "Stale baseline.")
            }
            return params
        }
    }

    private func targetFile(_ key: SaveKey, codec: Codec) throws -> SaveFile {
        let files = try service.resolve()
        guard codec.acceptsTarget(key), let file = files.first(where: { $0.key == key }),
              try codec.targets(files).contains(where: { SaveKey(row: $0) == key }) else {
            throw SaveFailure.editor("Missing or unsupported save target.")
        }
        return file
    }

    private func target(_ key: SaveKey, for doc: Document) throws -> (SaveTarget, [String]) {
        let file = try targetFile(key, codec: doc.codec)
        let selection = try SaveTarget(key: key, path: file.physicalPath, digest: file.digest())
        // A managed backup is an explicit independent source. For a live
        // in-place edit, even the first target choice can follow a rotation.
        if doc.codec.pinsTargetContents, key == doc.liveSource, selection.digest != doc.sourceHash {
            throw SaveFailure("stale_baseline", "host.saveEditor.staleBaseline", "The open source changed.")
        }
        return try (selection, service.unresolved(for: [key]).map(\.savePhysicalPath))
    }

    private func requireSource(_ key: SaveKey, snapshotID: String?, files: [SaveFile], explicit: Bool) throws {
        guard try !codec.sources(files).contains(where: { SaveKey(row: $0) == key }) else { return }
        // A codec may filter damaged files out of source inventory but
        // still explain why a requested member cannot be opened.
        let file = files.first { $0.key == key }
        if file != nil || (snapshotID == nil && explicit),
           let failure = codec.sourceSelectionFailure(key, file: file, in: service.spec) { throw failure }
        throw SaveFailure.editor("Missing or unsupported source.")
    }

    private func previewRecovery(_ params: SaveObject, snapshotID: String?) throws -> SaveObject {
        pendingRecovery = nil
        guard Set(params.keys).isSubset(of: ["source", "snapshotId", "target", "language"]) else {
            throw SaveFailure.editor("Unexpected recovery preview parameters.")
        }
        let source = try SaveKey(selection: params["source"])
        let targetKey = try SaveKey(selection: params["target"])
        guard snapshotID != nil || source != targetKey else {
            throw SaveFailure.editor("Choose a different source and target.")
        }
        let files = try service.sourceFiles(snapshotID: snapshotID)
        try requireSource(source, snapshotID: snapshotID, files: files.filter { $0.key == source }, explicit: true)
        let selected = try codec.selected(for: source, snapshotID: snapshotID)
        let sourceBytes = try service.read(source, snapshotID: snapshotID)
        try selected.validate(selected.decode(sourceBytes))
        let file = try targetFile(targetKey, codec: selected)
        let targetBytes = try file.data()
        try selected.validateRecoveryTarget(targetBytes)
        let plan = SaveSlotRecovery(source: source, snapshotID: snapshotID, sourceHash: saveHash(sourceBytes),
                                    target: SaveTarget(key: targetKey, path: file.physicalPath, digest: saveHash(targetBytes)))
        pendingRecovery = plan
        var receipt = plan.receipt
        receipt["confirmationId"] = plan.id
        return receipt
    }

    private func confirmRecovery(_ params: SaveObject) throws -> SaveObject {
        guard Set(params.keys).isSubset(of: ["confirmationId", "language"]),
              let id = params["confirmationId"] as? String, let plan = pendingRecovery, id == plan.id else {
            throw SaveFailure("recovery_confirmation_required", "host.save.error.recoveryConfirmationRequired",
                              "Preview this recovery before confirming it.")
        }
        // Consume before I/O. A lost response or failed transaction cannot be replayed.
        pendingRecovery = nil
        let bytes = try service.read(plan.source, snapshotID: plan.snapshotID)
        guard saveHash(bytes) == plan.sourceHash else {
            throw SaveFailure("save_source_changed", "host.save.error.recoverySourceChanged",
                              "The recovery source changed. Preview the recovery again.")
        }
        let selected = try codec.selected(for: plan.source, snapshotID: plan.snapshotID)
        let file = try service.live(plan.target.key)
        var result: SaveObject
        do {
            result = try service.recoverSlot(plan.target.key, bytes: bytes, expectedPath: plan.target.path,
                                             expectedSHA256: plan.target.digest) {
                let installed = try file.data()
                guard installed == bytes else { throw SaveFailure.restore("Recovery did not survive readback.") }
                try selected.validate(selected.decode(installed))
            }
        } catch let failure as SaveFailure where failure.code == "save_target_changed" {
            throw SaveFailure(failure.code, "host.save.error.recoveryTargetChanged", failure.description)
        }
        result.merge(plan.receipt) { _, current in current }
        result["recovered"] = true
        result["verified"] = true
        result["installedSHA256"] = plan.sourceHash
        return result
    }

    private func open(_ params: SaveObject, snapshotID: String?, language: String) throws -> SaveObject {
        let contract = try contract(requested: params["contract"])
        let evict = documents.firstIndex { !$0.protected }
        guard documents.count < 8 || evict != nil else {
            throw SaveFailure("workspace_limit", "host.save.error.workspaceLimit", "All eight workspaces are pinned.")
        }
        let files = try service.sourceFiles(snapshotID: snapshotID)
        let key: SaveKey
        if let raw = params["source"], !(raw is NSNull) { key = try SaveKey(selection: raw) }
        else if let preferred = try codec.defaultSource(files) { key = preferred }
        else { throw codec.sourceSelectionFailure(nil, file: nil, in: service.spec) ?? .editor("Choose a source file.") }
        try requireSource(key, snapshotID: snapshotID, files: files, explicit: params["source"] is SaveObject)
        let raw = try service.read(key, snapshotID: snapshotID)
        // Bind only after validating membership. One editor still owns every
        // workspace even if different members use different native formats.
        let selected = try codec.selected(for: key, snapshotID: snapshotID)
        let doc = try Document(codec: selected, contract: contract, source: key, snapshotID: snapshotID, raw: raw)
        // The generic picker may carry a previous format's target on source
        // change. Explicit retargeting always goes through target(_:for:).
        let carried = try params["target"].flatMap { $0 is NSNull ? nil : try SaveKey(selection: $0) }
        if let carried, selected.acceptsTarget(carried) {
            (doc.destination, doc.recovery) = try target(carried, for: doc)
        } else if selected.defaultTarget, try selected.targets(service.resolve()).contains(where: { SaveKey(row: $0) == key }) {
            (doc.destination, doc.recovery) = try target(key, for: doc)
        }
        let answer = try summary(doc, language)
        if documents.count >= 8, let evict { documents.remove(at: evict) }
        documents.append(doc)
        return answer
    }

    private func summary(_ doc: Document, _ language: String) throws -> SaveObject {
        var summary = doc.identity
        summary["domains"] = try doc.codec.domains(doc.original, language: language)
        summary["review"] = try review(doc, language)
        if doc.codec.batchPlanner != nil { summary["retainsDrafts"] = true }
        summary["recoveryPath"] = doc.recovery.count == 1 ? doc.recovery[0] as Any : NSNull()
        summary["recoveryPaths"] = doc.recovery
        summary["recoveryUnresolved"] = !doc.recovery.isEmpty
        return summary
    }

    private func rows(_ doc: Document, _ language: String) throws -> [SaveObject] {
        try doc.codec.rows(doc.original, language: language).map { row in
            var answer = row
            answer["baselineGeneration"] = doc.generation
            return answer
        }
    }

    private func query(_ doc: Document, _ params: SaveObject, _ language: String) throws -> SaveObject {
        let query = try SaveEditorQuery(params, domains: doc.codec.domains(doc.original, language: language))
        let words = query.text.lowercased().split(whereSeparator: \.isWhitespace)
        var page = query.page(try rows(doc, language).filter { row in
            if let domain = query.domain, row["domain"] as? String != domain { return false }
            let text = ["id", "name", "englishName", "group", "owner", "displayValue"]
                .compactMap { row[$0] as? String }.joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        })
        page["workspaceId"] = doc.id
        page["baselineGeneration"] = doc.generation
        return page
    }

    private func candidate(_ doc: Document) throws -> (Codec.Document, Data) {
        // Decode a separate value: a codec may use a mutable reference type.
        var draft = try doc.codec.decode(doc.codec.encode(doc.original))
        for edit in doc.edits {
            try doc.codec.edit(&draft, entryID: edit.id, operation: edit.operation, value: edit.value)
        }
        return try normalized(draft, codec: doc.codec)
    }

    private func normalized(_ draft: Codec.Document, codec: Codec) throws -> (Codec.Document, Data) {
        let bytes = try codec.encode(draft)
        let normalized = try codec.decode(bytes)
        guard try codec.encode(normalized) == bytes else { throw SaveFailure.value("Unstable save encoding.") }
        return (normalized, bytes)
    }

    private func containsBackendValue(_ value: Any?) -> Bool {
        switch value {
        case is BackendValue: return true
        case let fields as [String: Any]: return fields.values.contains(where: containsBackendValue)
        case let items as [Any]: return items.contains(where: containsBackendValue)
        default: return false
        }
    }

    private func prepared(_ doc: Document, planner: SaveBatchPlanner<Codec.Document>, edits: [SaveEdit],
                          language: String, stagedSet: String? = nil) throws
        -> (candidate: Codec.Document, bytes: Data, review: SaveObject, retained: [SaveEdit]) {
        var retained = edits
        while true {
            let baseline = try planner.snapshot?(doc.original) ?? doc.codec.decode(doc.codec.encode(doc.original))
            let rows = try doc.codec.stagedRows(baseline, entryIDs: retained.map(\.id),
                                                generation: doc.generation, language: language)
            let inputs: [SaveBatchInput] = try retained.map { edit in
                guard let row = rows.first(where: { matchesEntry($0, edit.id) }),
                      (row["operations"] as? [String])?.contains(edit.operation) == true else {
                    throw SaveFailure.value("Unknown or read-only entry.")
                }
                return (edit, row)
            }
            let (proposal, results) = try planner.prepare(baseline, inputs, doc.generation, language, stagedSet)
            guard results.count == retained.count, zip(results, retained).allSatisfy({ $0.edit === $1 }) else {
                throw SaveFailure.value("Mismatched save edit results.")
            }
            // Removing an intent can change sibling effects or expose an invalid
            // dependency. Replan that strictly smaller set before accepting it.
            if results.contains(where: { $0.after == nil }) {
                retained = results.compactMap { $0.after == nil ? nil : $0.edit }
                continue
            }
            let (document, bytes) = try normalized(proposal, codec: doc.codec)
            try doc.codec.validate(document)
            let actions = try zip(inputs, results).map { input, result -> SaveObject in
                let (edit, row) = input
                var action = row.filter { ["name", "owner", "group", "operations", "hasChildren", "warning",
                                           "valueType", "choices"].contains($0.key) }
                action["id"] = edit.id
                action["operation"] = edit.operation
                action["before"] = row["displayValue"]
                action["after"] = result.after
                if containsBackendValue(edit.value) {
                    throw SaveFailure.value("Invalid save edit value.")
                }
                action["value"] = edit.value ?? NSNull()
                action["effects"] = result.effects.map {
                    ["id": $0.id, "name": $0.name, "before": $0.before, "after": $0.after]
                }
                return action
            }
            let review: SaveObject = ["baselineGeneration": doc.generation, "actions": actions,
                                      "count": actions.count, "effectCount": results.reduce(0) { $0 + $1.effects.count }]
            return (document, bytes, review, retained)
        }
    }

    private func review(_ doc: Document, _ language: String, stagedSet id: String? = nil) throws -> SaveObject {
        var output: SaveObject = ["baselineGeneration": doc.generation, "actions": [SaveObject](), "count": 0, "effectCount": 0]
        if doc.edits.isEmpty { return output }
        if let planner = doc.codec.batchPlanner {
            return try prepared(doc, planner: planner, edits: doc.edits, language: language).review
        }
        let (draft, _) = try candidate(doc)
        let ids = doc.edits.map(\.id)
        let before = try doc.codec.stagedRows(doc.original, entryIDs: ids, generation: doc.generation, language: language)
        let after = try doc.codec.stagedRows(draft, entryIDs: ids, generation: doc.generation, language: language)
        // Validate dependent edits together. A setter can also synchronize
        // other copies, so only the selected field determines a no-op.
        if let id, let oldRow = before.first(where: { matchesEntry($0, id) }),
           let newRow = after.first(where: { matchesEntry($0, id) }),
           (saveBool(oldRow["beforePresent"]) ?? true) == (saveBool(newRow["beforePresent"]) ?? true),
           let old = oldRow["value"] as? NSObject, let new = newRow["value"],
           saveBool(old) == saveBool(new), old.isEqual(new) {
            doc.edits.removeAll { $0.id.utf8.elementsEqual(id.utf8) }
            return try review(doc, language)
        }
        let actions = try doc.edits.map { edit -> SaveObject in
            guard let old = before.first(where: { matchesEntry($0, edit.id) }),
                  let new = after.first(where: { matchesEntry($0, edit.id) }) else {
                throw SaveFailure.value("A staged entry disappeared.")
            }
            // A typed editor may need the original input representation to reopen
            // a pending edit. Equality and Apply still use the decoded candidate.
            if saveBool(old["reviewUsesInput"]) == true, containsBackendValue(edit.value) {
                throw SaveFailure.value("Invalid save edit value.")
            }
            let reviewValue = saveBool(old["reviewUsesInput"]) == true ? edit.value : new["value"]
            return ["id": edit.id, "name": old["name"]!, "before": old["displayValue"]!, "after": new["displayValue"]!,
                    "operation": edit.operation, "valueType": old["valueType"]!, "value": reviewValue ?? NSNull(),
                    "effects": [SaveObject]()]
        }
        output["actions"] = actions
        output["count"] = actions.count
        do { try doc.codec.validate(draft) }
        catch let error as SaveFailure {
            output["validationError"] = ["presentation": error.presentation, "arguments": [String]()] as SaveObject
        }
        return output
    }

    // Detail and Apply must see the same normalized, validated document.
    // Planning never publishes a new edit set or rotates the pinned baseline.
    private func validatedCandidate(_ doc: Document, _ language: String) throws -> (Codec.Document, Data) {
        if let planner = doc.codec.batchPlanner {
            let plan = try prepared(doc, planner: planner, edits: doc.edits, language: language)
            guard plan.retained.count == doc.edits.count else { throw SaveFailure.value("Staged edits changed.") }
            return (plan.candidate, plan.bytes)
        }
        let result = try candidate(doc)
        try doc.codec.validate(result.0)
        return result
    }

    private func apply(_ doc: Document, _ params: SaveObject, _ language: String) throws -> SaveObject {
        guard let requested = saveBool(params["allowRunning"] ?? true) else { throw SaveFailure.editor("Invalid allowRunning.") }
        let allowRunning = doc.codec.permitsRunningEdits && requested
        // Current Hosts name the target they actually confirmed. A retarget
        // whose reply was lost must not redirect this workspace's next write.
        if let rawTarget = params["expectedTarget"] {
            let expected = try SaveKey(selection: rawTarget)
            guard let selected = doc.destination?.key,
                  selected.rootID.utf8.elementsEqual(expected.rootID.utf8),
                  selected.relativePath.utf8.elementsEqual(expected.relativePath.utf8) else {
                doc.destination = nil
                throw SaveFailure.changed("The confirmed save target changed.")
            }
        }
        let planner = doc.codec.batchPlanner
        guard let pending = (params["draftEntryIds"] ?? [String]()) as? [String], planner != nil || pending.isEmpty else {
            throw SaveFailure.value("Confirm pending drafts first.")
        }
        guard !doc.edits.isEmpty else { throw doc.codec.failure(.emptyDraft) }
        let (draft, bytes) = try validatedCandidate(doc, language)
        var continuous = [String]()
        // Only stable, unstaged semantic entries offered by the resulting
        // document can retain a text draft across generation rotation.
        if !pending.isEmpty {
            let rows = try doc.codec.stagedRows(draft, entryIDs: pending, generation: doc.generation, language: language)
            let staged = Set(doc.edits.map { Data($0.id.utf8) })
            continuous = pending.filter { id in
                !staged.contains(Data(id.utf8)) && rows.contains { matchesEntry($0, id) && saveBool($0["editable"]) == true }
            }
        }
        guard doc.recovery.isEmpty else {
            throw SaveFailure("rollback_failed", "host.save.error.rollbackFailed", "Unresolved save rollback.",
                              recoveryPath: doc.recovery.joined(separator: "\n"))
        }
        guard var destination = doc.destination else { throw SaveFailure.editor("Choose a destination.") }
        let hash = saveHash(bytes)
        let result: SaveObject
        do {
            let key = destination.key
            let file = try service.live(key)
            if hash == destination.digest {
                guard file.physicalPath == destination.path, try saveStat(file.url) != nil else {
                    throw SaveFailure.changed("Selected save moved.")
                }
                if try file.digest() == hash { throw SaveFailure.editor("No changes to apply.") }
            }
            let expectedHashes = doc.codec.pinsTargetContents ? [key: destination.digest] : [:]
            result = try service.replace([key: bytes], expectedPaths: [key: destination.path],
                                         expectedHashes: expectedHashes, allowRunning: allowRunning) {
                guard try doc.codec.encode(doc.codec.decode(file.data())) == bytes else {
                    throw SaveFailure.restore("Installed data did not round-trip.")
                }
            }
        } catch let error as SaveFailure {
            if error.code == "save_target_changed" { doc.destination = nil }
            if let recovery = error.recoveryPath { doc.recovery = [recovery] }
            throw error
        }
        let displayChanges = doc.codec.receiptChanges(doc.edits, in: draft, language: language)
        let count = doc.edits.count
        destination.digest = hash
        doc.destination = destination
        doc.original = draft
        doc.edits.removeAll()
        doc.generation = saveNonce()
        var output = result
        output.merge(doc.identity) { _, current in current }
        output["applied"] = true
        output["verified"] = true
        output["installedSHA256"] = hash
        output["runtimeReloaded"] = false
        output["relativePath"] = destination.key.relativePath
        output["changeCount"] = count
        if !displayChanges.isEmpty { output["displayChanges"] = displayChanges }
        if planner != nil { output["continuousDraftEntryIds"] = continuous }
        // The receipt names the bytes this edit started from. Later replies describe the source file as it left it.
        if destination.key == doc.liveSource { doc.sourceHash = hash }
        return output
    }

    func dispatch(_ command: String, params raw: SaveObject,
                  inspect: ((Codec, Codec.Document, String, Int) throws -> SaveObject)? = nil,
                  detail: ((Codec.Document, String, () throws -> Codec.Document) throws -> SaveObject)? = nil) throws -> SaveObject {
        let params = try versionedParameters(command, raw) ?? raw
        guard let language = (params["language"] ?? "en") as? String, ["en", "zh-CN"].contains(language) else {
            throw SaveFailure.editor("Invalid editor language.")
        }
        let snapshotID = params["snapshotId"] as? String
        if let raw = params["snapshotId"], !(raw is NSNull), snapshotID == nil {
            throw SaveFailure.editor("Invalid snapshot identity.")
        }
        if command == "save_editor_inventory" {
            let files = try service.sourceFiles(snapshotID: snapshotID)
            let sources = try codec.sources(files)
            let preferred = try codec.defaultSource(files)
            let readableKeys = Set(sources.compactMap { SaveKey(row: $0) })
            let available = preferred.map(readableKeys.contains) ?? false
            let liveFiles = try service.resolve()
            let annotations = codec.inventoryAnnotations(sourceFiles: files, readableKeys: readableKeys, liveFiles: liveFiles,
                                                        snapshotID: snapshotID, spec: service.spec)
            var inventory: SaveObject = ["sources": sources, "targets": try codec.targets(liveFiles),
                                         "defaultSource": available ? preferred?.identity as Any? ?? NSNull() : NSNull()]
            inventory.merge(annotations) { original, _ in original }
            return inventory
        }
        if command == "save_editor_preview_recovery" { return try previewRecovery(params, snapshotID: snapshotID) }
        if command == "save_editor_confirm_recovery" { return try confirmRecovery(params) }
        if command == "save_editor_open" { return try open(params, snapshotID: snapshotID, language: language) }
        guard let id = params["workspaceId"] as? String, let index = documents.firstIndex(where: { $0.id == id }) else {
            throw SaveFailure("invalid_request", "host.save.error.workspaceExpired", "Workspace is closed.")
        }
        let doc = documents[index]
        if command == "save_editor_close" { documents.remove(at: index); return ["closed": true] }
        if doc.contract == nil { _ = try workspaceParameters(command, params, doc) }
        documents.append(documents.remove(at: index))
        switch command {
        case "save_editor_target":
            let selected = try target(SaveKey(selection: params["target"]), for: doc)
            let previous = (doc.destination, doc.recovery)
            (doc.destination, doc.recovery) = selected
            do { return try summary(doc, language) }
            catch { (doc.destination, doc.recovery) = previous; throw error }
        case "save_editor_query":
            // Read the same captured baseline, never a draft or a fresh parse of the target.
            if let inspect { return try inspect(doc.codec, doc.original, doc.generation, doc.edits.count) }
            return try query(doc, params, language)
        case "save_editor_review": return try review(doc, language)
        case "save_editor_detail":
            if let detail {
                return try detail(doc.original, doc.generation) {
                    doc.edits.isEmpty ? doc.original : try self.validatedCandidate(doc, language).0
                }
            }
            if let inspect { return try inspect(doc.codec, doc.original, doc.generation, doc.edits.count) }
            guard let id = params["entryId"] as? String,
                  let row = try rows(doc, language).first(where: { matchesEntry($0, id) }) else {
                throw doc.codec.failure(.unknownDetail)
            }
            return ["row": row]
        case "save_editor_apply": return try apply(doc, params, language)
        case "save_editor_stage", "save_editor_unstage", "save_editor_cancel":
            let planner = doc.codec.batchPlanner
            var proposed = doc.edits
            var stagedSet: String?
            if command == "save_editor_cancel" { proposed.removeAll() }
            else {
                guard let id = params["entryId"] as? String, !id.isEmpty else { throw SaveFailure.value("Invalid entry.") }
                if command == "save_editor_unstage" { proposed.removeAll { $0.id.utf8.elementsEqual(id.utf8) } }
                else {
                    guard let operation = params["operation"] as? String,
                          operation == "set" || operation == "unset" || (operation == "append" && planner != nil) else {
                        throw doc.codec.failure(.unsupportedEdit)
                    }
                    if planner == nil {
                        let rows = try doc.codec.stagedRows(doc.original, entryIDs: [id], generation: doc.generation,
                                                            language: language)
                        guard let row = rows.first(where: { matchesEntry($0, id) }),
                              (row["operations"] as? [String])?.contains(operation) == true else {
                            throw SaveFailure.value("Unknown or read-only entry.")
                        }
                    }
                    let update = SaveEdit(id: id, operation: operation, value: params["value"])
                    if operation == "set" { stagedSet = id }
                    if let i = proposed.firstIndex(where: { $0.id.utf8.elementsEqual(id.utf8) }) { proposed[i] = update }
                    else { proposed.append(update) }
                }
            }
            if let planner, !proposed.isEmpty {
                let plan = try prepared(doc, planner: planner, edits: proposed, language: language, stagedSet: stagedSet)
                doc.edits = plan.retained
                return plan.review
            }
            let previous = doc.edits
            doc.edits = proposed
            do { return try review(doc, language, stagedSet: stagedSet) }
            catch { doc.edits = previous; throw error }
        default: throw SaveFailure("unknown_command", "host.backend.error.invalidRequest", "Unknown Save Editor command.")
        }
    }
}
