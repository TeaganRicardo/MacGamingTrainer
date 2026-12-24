
import Foundation

func projection(_ catalog: DeadCellsLiveCatalog) throws -> Data {
    let witness = DeadCellsLiveCatalog.WardrobeWitness(generation: 42, outfitID: "Prisoner", headID: "BaseFlame")
    let noHead = DeadCellsLiveCatalog.WardrobeWitness(generation: 43, outfitID: "GuillainThief", headID: "BaseFlame")
    let otherHead = DeadCellsLiveCatalog.WardrobeWitness(generation: 44, outfitID: "Prisoner", headID: "FreeFlame")
    struct Projection: Encodable {
        let levels: [String: DeadCellsLiveCatalog.Level]
        let items: [String: DeadCellsLiveCatalog.Choice]
        let affixes: [String: DeadCellsLiveCatalog.Choice]
        let equipment: [DeadCellsLiveCatalog.Equipment]
        let mutations: [DeadCellsLiveCatalog.Mutation]
        let blueprintChoices: [DeadCellsLiveCatalog.Choice]
        let exits: [DeadCellsLiveCatalog.Choice]
        let paidExits: [DeadCellsLiveCatalog.Choice]
        let wardrobe: DeadCellsLiveCatalog.WardrobeSelection?
        let heads: DeadCellsLiveCatalog.WardrobeSelection?
        let paidHeads: DeadCellsLiveCatalog.WardrobeSelection?
        let otherWardrobe: DeadCellsLiveCatalog.WardrobeSelection?
        let noHead: DeadCellsLiveCatalog.WardrobeSelection?
        let noWitness: DeadCellsLiveCatalog.WardrobeSelection?
        let unknownLevel: [DeadCellsLiveCatalog.Choice]
        let ranged: [String]
        let legendary: [String]
    }
    return try JSONEncoder().encode(Projection(
        levels: catalog.levels, items: catalog.items, affixes: catalog.affixes, equipment: catalog.equipment,
        mutations: catalog.mutations, blueprintChoices: catalog.discoverableBlueprints,
        exits: catalog.exitChoices(from: "Hub", ownedDLC: []), paidExits: catalog.exitChoices(from: "Hub", ownedDLC: ["Paid"]),
        wardrobe: catalog.wardrobeChoices(witness: witness, ownedDLC: [], head: false),
        heads: catalog.wardrobeChoices(witness: witness, ownedDLC: [], head: true),
        paidHeads: catalog.wardrobeChoices(witness: witness, ownedDLC: ["Paid"], head: true),
        otherWardrobe: catalog.wardrobeChoices(witness: otherHead, ownedDLC: [], head: false),
        noHead: catalog.wardrobeChoices(witness: noHead, ownedDLC: [], head: true),
        noWitness: catalog.wardrobeChoices(witness: nil, ownedDLC: [], head: false),
        unknownLevel: catalog.exitChoices(from: "Unknown", ownedDLC: []),
        ranged: catalog.rangedWeapons.sorted(), legendary: catalog.legendaryCandidates.sorted()
    ))
}
