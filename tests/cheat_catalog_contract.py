"""Check a compiled module against its backend and the Host-visible workbench."""

import json


def catalog_rows_contract(rows: list[list[str]], prefix: str, search_prefix: str, auxiliary: list[str]) -> str:
    return f"""
@MainActor
func verifyCheatCatalog(searchIDs: [String]) {{
    let catalog = {prefix}Cheats.catalog
    precondition(catalog.validationErrors().isEmpty, "Invalid Swift catalog")
    let expected: [[String]] = {json.dumps(rows)}
    let actual: [[String]] = catalog.definitions.map {{
        [$0.id, $0.kind.rawValue, $0.action.command, $0.action.valueParam ?? "", $0.shortcutID ?? ""]
    }}
    precondition(actual == expected, "Backend and Swift catalog differ: \\(actual) vs \\(expected)")
    let registered = {prefix}ShortcutStore.orderedActions.map(\\.rawValue)
    let shortcuts = catalog.definitions.compactMap(\\.shortcutID) + {json.dumps(auxiliary)}
    precondition(registered.sorted() == shortcuts.sorted(), "Shortcut coverage: \\(registered) vs \\(shortcuts)")
    precondition(Set(searchIDs).count == searchIDs.count, "Duplicate workbench destination")
    for definition in catalog.definitions {{
        precondition(searchIDs.contains("{search_prefix}.search." + definition.id),
                     "Missing workbench destination: \\(definition.id)")
    }}
}}
"""
