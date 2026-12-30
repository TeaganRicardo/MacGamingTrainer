
import Foundation
#if canImport(Glibc)
import Glibc
#endif

func hex(_ data: Data) -> String {
    data.map { byte -> String in
        let digits = String(byte, radix: 16)
        return digits.count == 1 ? "0" + digits : digits
    }.joined()
}

func emit(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    fflush(stdout)
}

func makeWrite(_ field: String, _ value: String) -> DeadCellsLiveWrite? {
    guard let definition = DeadCellsLiveFields.fields.first(where: { $0.id == field }) else { return nil }
    let raw: Any?
    switch definition.kind {
    case .integer: raw = Int(value)
    case .number: raw = Double(value)
    case .boolean: raw = value == "true" ? true : value == "false" ? false : nil
    }
    return DeadCellsLiveWrite(field, raw: raw)
}

while let line = readLine() {
    let words = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
    switch words[0] {
    case "constants":
        let kinds: [DeadCellsLiveValue.Kind: String] = [.integer: "integer", .number: "number", .boolean: "boolean"]
        emit([
            "tokenCount": DeadCellsLiveReceipt.tokenCount, "fieldCount": DeadCellsLiveReceipt.fieldCount,
            "trailingCount": DeadCellsLiveReceipt.trailingCount,
            "observed": DeadCellsLiveReceipt.observedFields.map { [$0.name, $0.index, kinds[$0.kind]!] as [Any] },
            "toggleIndices": DeadCellsLiveReceipt.toggleFieldIndices,
            "profileGeneration": DeadCellsLiveReceipt.profileGenerationField,
            "outcome": DeadCellsLiveReceipt.outcomeToken, "level": DeadCellsLiveReceipt.levelToken,
            "scene": DeadCellsLiveReceipt.sceneToken, "revealed": DeadCellsLiveReceipt.mapRevealedToken,
            "status": Int(DeadCellsLivePacket.status),
            "operations": DeadCellsLiveFields.editableOperations.mapValues { Int($0) },
            "decimalScale": DeadCellsLiveWrite.decimalScale,
        ] as [String: Any])
    case "fields":
        emit([
            "fields": DeadCellsLiveFields.fields.map { field -> [Any] in
                [field.id, field.category, field.kind.rawValue,
                 field.minimum.map { $0.json } ?? NSNull(), field.maximum.map { $0.json } ?? NSNull()]
            },
            "equipmentSlots": DeadCellsLiveFields.equipmentSlots,
            "permanentRunes": DeadCellsLiveFields.permanentRunes,
            "runeStatusKeys": DeadCellsLiveFields.runeStatusKeys,
            "preferenceFlags": DeadCellsLiveFields.preferenceFlags,
            "preferenceMultipliers": DeadCellsLiveFields.preferenceMultipliers,
            "lootChances": DeadCellsLiveFields.lootChances,
            "dropChances": DeadCellsLiveFields.dropChances,
            "discoverableGearBlueprints": DeadCellsLiveFields.discoverableGearBlueprints,
            "discoverableOutfitBlueprints": DeadCellsLiveFields.discoverableOutfitBlueprints,
        ] as [String: Any])
    case "write":
        if let write = makeWrite(words[1], words[2]) {
            emit(["field": write.field, "operation": Int(write.operation), "argument": Int(write.argument)])
        } else {
            emit(["field": NSNull()])
        }
    case "confirms":
        let parts = words[3].split(separator: " ", maxSplits: 1).map(String.init)
        guard let write = makeWrite(words[1], words[2]),
              let receipt = DeadCellsLiveReceipt(parts[1], sequence: UInt64(parts[0])!) else {
            emit(["confirmed": NSNull()])
            continue
        }
        emit(["confirmed": write.confirmed(by: receipt)])
    case "encode":
        let numbers = words[1...].joined(separator: " ").split(separator: " ").map { Int64($0)! }
        let packet = DeadCellsLivePacket.encode(sequence: UInt64(numbers[0]), operation: Int32(numbers[1]),
                                                value: Int32(numbers[2]), run: Int32(numbers[3]))
        if let packet { emit(["packet": hex(packet)]) } else { emit(["packet": NSNull()]) }
    case "decode":
        let receipt = DeadCellsLiveReceipt(words[3], sequence: UInt64(words[1])!)
        if let receipt {
            emit([
                "live": receipt.live(pid: Int32(words[2])!),
                "outcome": receipt.outcome,
                "tokenCount": receipt.rawTokens.count,
                "invincible": receipt.fieldToken("invincible") ?? NSNull(),
                "infiniteGold": receipt.fieldToken("infiniteGold") ?? NSNull(),
            ] as [String: Any])
        } else {
            emit(["live": NSNull()])
        }
    case "refusal":
        if let refusal = DeadCellsLiveRefusal(rawValue: Int32(words[1])!) {
            emit(["code": refusal.failure.code, "presentation": refusal.failure.presentation])
        } else {
            emit(["code": NSNull()])
        }
    default:
        fatalError("unknown probe command \(words[0])")
    }
}
