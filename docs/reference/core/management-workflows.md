# Shared management workflows

[TrainerManagementCatalog](../../../Sources/Core/UI/Components/TrainerManagementGroups.swift) supplies both the page and the selected game's Trainer menu. The Host adds log actions and Save Management; the pack [declares entries](../../development/game-pack-workbench.md) and answers commands. Recheck admission when invoked, not only when drawn.

**Profiles.** The [shared sheet](../../../Sources/Core/UI/Components/TrainerProfileManagerView.swift) keeps the typed name separate from the selected profile. Select a saved profile only after both a successful save and a refreshed list containing it, in either order; failure changes neither. Compare names by exact UTF-8 bytes. The Worker stores the profile with the settings and the shortcuts that Core passes; loading one replaces the current shortcuts until the App closes. Closing does not cancel an in-flight command; a late reply cannot update a reopened sheet.

**Diagnostics.** The Worker owns the checks; [Core](../../../Sources/Core/UI/Components/TrainerDiagnosticsView.swift) shows passed, warning, failed or unknown and counts displayed rows only. A check not performed is unknown.
