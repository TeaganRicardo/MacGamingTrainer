import Foundation
import CoreFoundation
import TrainerCore

/// Decode Worker replies before the observable document updates its state.
@MainActor
enum Hades2SaveEditorWire {
    struct Summary {
        let profile: String
        let relativePath: String
        let workspaceID: String
        let baselineGeneration: String
        let sourceRootID: String
        let sourceRelativePath: String
        let sourceSHA256: String
        let targetID: String
        let targetIdentity: [String: String]?
        let hasWriteTarget: Bool
        let availableDomains: [Hades2SaveEditorDomain]
        let coverage: [Hades2SaveEditorCoverage]
        let recoveryUnresolved: Bool
        let recoveryPath: String?
    }

    struct Review {
        let actions: [Hades2SaveEditorAction]
        let effectCount: Int
        let physicalChangeCount: Int
    }

    static func decodeApplyReceipt(
        _ result: [String: Any],
        source: String,
        target: String
    ) -> Hades2SaveEditorApplyReceipt? {
        guard result["applied"] as? Bool == true,
              let verified = result["verified"] as? NSNumber,
              CFGetTypeID(verified) == CFBooleanGetTypeID(), verified.boolValue,
              let hot = result["hot"] as? Bool,
              let runtimeReloaded = result["runtimeReloaded"] as? Bool,
              let previousSnapshotID = result["previousSnapshotId"] as? String,
              !previousSnapshotID.isEmpty,
              let installedSHA256 = result["installedSHA256"] as? String,
              TrainerSaveRecoveryPlan.isDigest(installedSHA256),
              let fileCount = Self.intValue(result["fileCount"]),
              fileCount > 0,
              let relativePath = result["relativePath"] as? String,
              !relativePath.isEmpty,
              relativePath == target.split(separator: "/", maxSplits: 1).last.map(String.init)
        else { return nil }
        return Hades2SaveEditorApplyReceipt(
            source: source,
            target: target,
            hot: hot,
            runtimeReloaded: runtimeReloaded,
            previousSnapshotID: previousSnapshotID,
            installedSHA256: installedSHA256,
            fileCount: fileCount,
            maintenanceWarning: result["maintenanceWarning"] as? String,
            namingWarning: result["namingWarning"] as? String
        )
    }

    static func decodeSummary(_ result: [String: Any], snapshotID: String?) -> Summary? {
        guard let profile = result["profile"] as? String,
              let relativePath = result["relativePath"] as? String,
              let rawDomains = result["domains"] as? [String],
              let identifier = result["workspaceId"] as? String, !identifier.isEmpty,
              let baseline = result["baselineGeneration"] as? String, !baseline.isEmpty,
              let source = result["source"] as? [String: String],
              let sourceRoot = source["rootId"], let sourcePath = source["relativePath"],
              source["kind"] == (snapshotID == nil ? "currentFile" : "managedBackup"),
              source["snapshotId"] == snapshotID,
              let sourceSHA256 = result["sourceSHA256"] as? String,
              sourceSHA256.count == 64,
              sourceSHA256.allSatisfy({ "0123456789abcdef".contains($0) })
        else { return nil }
        let targetID: String
        let targetSelected: Bool
        if let target = result["target"] as? [String: String],
           let root = target["rootId"], let path = target["relativePath"] {
            targetID = root + "/" + path
            targetSelected = true
        } else if result["target"] is NSNull {
            targetID = ""
            targetSelected = false
        } else { return nil }

        var decodedCoverage: [Hades2SaveEditorCoverage] = []
        if let rawCoverage = result["coverage"] as? [[String: Any]] {
            for row in rawCoverage {
                guard let id = row["id"] as? String,
                      let discoverability = row["discoverability"] as? String,
                      let understanding = row["understanding"] as? String,
                      let write = row["write"] as? String,
                      let reasonCode = row["reasonCode"] as? String
                else { return nil }
                decodedCoverage.append(
                    Hades2SaveEditorCoverage(
                        id: id,
                        discoverability: discoverability,
                        understanding: understanding,
                        write: write,
                        reasonCode: reasonCode
                    )
                )
            }
        }
        return Summary(
            profile: profile, relativePath: relativePath, workspaceID: identifier, baselineGeneration: baseline,
            sourceRootID: sourceRoot, sourceRelativePath: sourcePath, sourceSHA256: sourceSHA256,
            targetID: targetID, targetIdentity: result["target"] as? [String: String], hasWriteTarget: targetSelected,
            availableDomains: rawDomains.compactMap(Hades2SaveEditorDomain.init(rawValue:)),
            coverage: decodedCoverage,
            recoveryUnresolved: result["recoveryUnresolved"] as? Bool ?? false,
            recoveryPath: result["recoveryPath"] as? String ?? (result["recoveryPaths"] as? [String])?.first
        )
    }

    static func decodeReview(_ result: [String: Any], baselineGeneration: String?) -> Review? {
        guard result["baselineGeneration"] as? String == baselineGeneration,
              let count = Self.intValue(result["count"]),
              let rows = result["changes"] as? [[String: Any]],
              let actionCount = Self.intValue(result["actionCount"]),
              let effectCount = Self.intValue(result["effectCount"]),
              let physicalChangeCount = Self.intValue(result["physicalChangeCount"]),
              let rawActions = result["actions"] as? [[String: Any]],
              count == rows.count,
              physicalChangeCount == rows.count,
              physicalChangeCount == actionCount + effectCount,
              actionCount == rawActions.count
        else { return nil }

        func decodeChange(_ row: [String: Any]) -> Hades2SaveEditorChange? {
            guard let entryID = row["id"] as? String,
                  let domain = row["domain"] as? String,
                  let rawID = row["rawId"] as? String,
                  let operation = row["operation"] as? String
            else { return nil }
            return Hades2SaveEditorChange(
                entryID: entryID,
                domain: domain,
                rawID: rawID,
                operation: operation,
                name: row["name"] as? String,
                before: Self.hashableScalar(row["before"]),
                after: Self.hashableScalar(row["after"]),
                beforeDisplay: row["beforeDisplay"] as? String,
                afterDisplay: row["afterDisplay"] as? String
            )
        }

        let changes = rows.compactMap(decodeChange)
        guard changes.count == rows.count else { return nil }

        var actions: [Hades2SaveEditorAction] = []
        var decodedEffectCount = 0
        for row in rawActions {
            guard let entryID = row["entryId"] as? String,
                  let identity = row["id"] as? String, identity == entryID,
                  let entityID = row["entityId"] as? String, !entityID.isEmpty,
                  let entityName = row["entityName"] as? String, !entityName.isEmpty,
                  let domain = row["domain"] as? String,
                  let rawID = row["rawId"] as? String,
                  let name = row["name"] as? String, !name.isEmpty,
                  let englishName = row["englishName"] as? String, !englishName.isEmpty,
                  let operation = row["operation"] as? String,
                  let valueType = row["valueType"] as? String,
                  let mutationKinds = row["mutationKinds"] as? [String],
                  let rawEffects = row["effects"] as? [[String: Any]]
            else { return nil }

            let constraints: Hades2SaveEditorConstraints?
            if let raw = row["constraints"] as? [String: Any], !raw.isEmpty {
                constraints = Hades2SaveEditorConstraints(
                    minimum: Self.doubleValue(raw["min"]),
                    maximum: Self.doubleValue(raw["max"]),
                    integer: raw["integer"] as? Bool ?? false
                )
            } else {
                constraints = nil
            }
            let effects = rawEffects.compactMap(decodeChange)
            guard effects.count == rawEffects.count else { return nil }
            decodedEffectCount += effects.count
            actions.append(Hades2SaveEditorAction(
                entryID: entryID,
                entityID: entityID,
                entityName: entityName,
                domain: domain,
                rawID: rawID,
                name: name,
                englishName: englishName,
                operation: operation,
                before: Self.hashableScalar(row["before"]),
                after: Self.hashableScalar(row["after"]),
                valueType: valueType,
                mutationKinds: mutationKinds,
                constraints: constraints,
                choices: row["choices"] as? [String] ?? [],
                choiceNames: row["choiceNames"] as? [String: String] ?? [:],
                effects: effects,
                choiceDescriptions: Self.decodeChoiceDescriptions(row),
                baselineGeneration: baselineGeneration!,
                typedBefore: row["typedBefore"].flatMap(Hades2SaveTypedValue.init),
                typedAfter: row["typedAfter"].flatMap(Hades2SaveTypedValue.init),
                beforePresent: row["beforePresent"] as? Bool ?? true,
                afterPresent: row["afterPresent"] as? Bool ?? true,
                hostName: row["hostName"] as? String,
                content: row["content"] as? [String] ?? []
            ))
        }
        guard decodedEffectCount == effectCount else { return nil }

        return Review(actions: actions, effectCount: effectCount, physicalChangeCount: physicalChangeCount)
    }

    static func decodeEntry(_ row: [String: Any], baseline: String) -> Hades2SaveEditorEntry? {
        guard let id = row["id"] as? String,
              let domain = row["domain"] as? String,
              let rawID = row["rawId"] as? String,
              let displayName = row["name"] as? String,
              let englishName = row["englishName"] as? String,
              let valueType = row["valueType"] as? String,
              let editable = row["editable"] as? Bool,
              let mutationKinds = row["mutationKinds"] as? [String],
              let rawPath = row["path"] as? [Any]
        else { return nil }

        let path = rawPath.compactMap(Hades2SaveEditorPathComponent.init(_:))
        guard path.count == rawPath.count else { return nil }

        let constraints: Hades2SaveEditorConstraints?
        if let raw = row["constraints"] as? [String: Any] {
            constraints = Hades2SaveEditorConstraints(
                minimum: doubleValue(raw["min"]),
                maximum: doubleValue(raw["max"]),
                integer: raw["integer"] as? Bool ?? false
            )
        } else {
            constraints = nil
        }

        return Hades2SaveEditorEntry(
            id: id,
            domain: domain,
            rawID: rawID,
            path: path,
            displayName: displayName,
            englishName: englishName,
            value: hashableScalar(row["value"]),
            valueType: valueType,
            editable: editable,
            mutationKinds: mutationKinds,
            group: row["group"] as? String,
            entityID: row["entityId"] as? String,
            entityName: row["entityName"] as? String,
            choices: row["choices"] as? [String] ?? [],
            choiceNames: row["choiceNames"] as? [String: String] ?? [:],
            constraints: constraints,
            childCount: intValue(row["childCount"]),
            pathAmbiguous: row["pathAmbiguous"] as? Bool ?? false,
            investigationStatus: row["status"] as? String,
            investigationSnippet: row["snippet"] as? String,
            investigationSourceStatus: row["sourceStatus"] as? String,
            investigationReason: row["reason"] as? String,
            discoveryState: row["state"] as? String,
            discoveryReasonCode: (row["reasonCode"] as? String) ?? (row["blockReasonCode"] as? String),
            discoveryReason: (row["readOnlyReason"] as? String)
                ?? (row["blockReasonDiagnostic"] as? String)
                ?? (row["reason"] as? String),
            typedValue: row["typedValue"].flatMap(Hades2SaveTypedValue.init),
            warning: row["warning"] as? String,
            content: row["content"] as? [String] ?? [],
            hostID: row["hostId"] as? String,
            hostName: row["hostName"] as? String,
            baselineGeneration: baseline,
            choiceDescriptions: decodeChoiceDescriptions(row)
        )
    }

    private static func decodeChoiceDescriptions(_ row: [String: Any]) -> [String: [String: Hades2OfficialDescription]] {
        (row["choiceDescriptions"] as? [String: Any] ?? [:]).mapValues(Hades2OfficialDescription.decode)
    }

    private static func hashableScalar(_ value: Any?) -> AnyHashable? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String { return AnyHashable(text) }
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            return AnyHashable(number.boolValue)
        }
        let scalar = number.doubleValue
        if scalar == 0, scalar.sign == .minus { return AnyHashable(scalar) }
        if let integer = value as? Int { return AnyHashable(integer) }
        return scalar.isFinite ? AnyHashable(scalar) : nil
    }

    static func intValue(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        if let integer = value as? Int { return integer }
        let scalar = number.doubleValue
        guard scalar.isFinite, scalar.rounded() == scalar,
              scalar >= Double(Int.min), scalar < Double(Int.max) else { return nil }
        return Int(scalar)
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let scalar = number.doubleValue
        return scalar.isFinite ? scalar : nil
    }
}
