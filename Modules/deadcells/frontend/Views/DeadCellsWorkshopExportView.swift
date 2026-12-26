import TrainerCore

extension GamePackWorkbench.Management.FileTransform {
    static let deadCellsWorkshop = Self(
        labels: "deadcells.workshop.", icon: "workshop", catalog: "workshop_catalog", export: "export_workshop",
        categories: [
            .init(id: "combat", title: "deadcells.category.combat", icon: "burst"),
            .init(id: "movement", title: "deadcells.category.movement", icon: "shoe"),
            .init(id: "resources", title: "deadcells.category.resources", icon: "box"),
            .init(id: "equipment", title: "deadcells.category.equipment", icon: "armor"),
            .init(id: "world", title: "deadcells.category.world", icon: "map"),
        ], ruleIcons: [
            "health": DeadCellsWorkbench.health.icon.rawValue,
            "weaponDamage": DeadCellsCheats.damageMultiplier.icon.rawValue,
            "criticalDamage": TrainerSemanticIcon.sharpStar.rawValue,
            "weaponAnimation": TrainerSemanticIcon.slashes.rawValue,
            "attackRecovery": TrainerSemanticIcon.refresh.rawValue,
            "skillCooldown": TrainerSemanticIcon.timer.rawValue,
            "enemyLife": TrainerSemanticIcon.enemyHeart.rawValue,
            "enemyAttack": TrainerSemanticIcon.enemyBurst.rawValue,
            "enemyAttackCooldown": TrainerSemanticIcon.hourglass.rawValue,
            "enemySpeed": TrainerSemanticIcon.dash.rawValue,
            "rally": TrainerSemanticIcon.medicalShield.rawValue,
            "hitProtection": TrainerSemanticIcon.shield.rawValue,
            "flaskHealing": DeadCellsWorkbench.flasks.icon.rawValue,
            "runSpeed": TrainerSemanticIcon.wingedShoe.rawValue,
            "rollCooldown": TrainerSemanticIcon.dash.rawValue,
            "jumpStrength": TrainerSemanticIcon.jump.rawValue,
            "gravity": TrainerSemanticIcon.dropCrystal.rawValue,
            "gold": DeadCellsWorkbench.gold.icon.rawValue,
            "cells": DeadCellsWorkbench.cells.icon.rawValue,
            "shopPrices": TrainerSemanticIcon.coinStacks.rawValue,
            "blueprintPrices": DeadCellsWorkbench.unlockBlueprint.icon.rawValue,
            "blueprintDrops": DeadCellsCheats.blueprintDropChance.icon.rawValue,
            "startingLootLevel": DeadCellsWorkbench.gearLevel.icon.rawValue,
            "ammo": DeadCellsWorkbench.ammo.icon.rawValue,
            "ammoRecovery": TrainerSemanticIcon.refresh.rawValue,
            "normalScrolls": TrainerSemanticIcon.scroll.rawValue,
            "dualScrolls": TrainerSemanticIcon.addScroll.rawValue,
            "mobDensity": TrainerSemanticIcon.people.rawValue,
            "eliteRoomChance": TrainerSemanticIcon.crown.rawValue,
            "timedDoors": TrainerSemanticIcon.timer.rawValue,
            "trapFrequency": TrainerSemanticIcon.claws.rawValue,
            "runeGates": TrainerSemanticIcon.tablet.rawValue,
            "bossGates": TrainerSemanticIcon.diamondCell.rawValue,
            "openFountains": TrainerSemanticIcon.pool.rawValue,
            "openDifficultyExits": TrainerSemanticIcon.exit.rawValue,
            "removeCarriedMalaise": DeadCellsCheats.clearMalaise.icon.rawValue
        ]
    )
}
