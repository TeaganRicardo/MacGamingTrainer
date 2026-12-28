# Shared management workflows

Core draws the management group, its sheets and the Trainer menu. A pack only declares which entries it offers and answers their commands; see [the management section of `workbench.json`](../../development/game-pack-workbench.md).

[`TrainerManagementCatalog`](../../../Sources/Core/UI/Components/TrainerManagementGroups.swift) builds the groups once for both the page and the menu, so add an action there and not in one of the two. The Host supplies the log actions and Save Management. The menu follows the selected game. Each action checks again that it is allowed when it runs, because the button or menu item may have been drawn before the state changed.

## Profiles

[`TrainerProfileManagerView`](../../../Sources/Core/UI/Components/TrainerProfileManagerView.swift) owns the sheet. The Worker stores the profile; the shortcuts saved with it belong to Core.

- The typed name and the selected profile are separate. A saved profile is selected only when its save succeeded and it appears in the refreshed list, in either order. A failed save leaves both unchanged.
- Closing the sheet does not cancel a command that is already running. Its late reply must not affect a sheet opened afterwards.
- Compare profile names by their UTF-8 bytes. Swift treats some different spellings as equal, but they are separate files.

## Diagnostics

The pack decides what to check and how. [`TrainerDiagnosticsView`](../../../Sources/Core/UI/Components/TrainerDiagnosticsView.swift) shows the result as passed, warning, failed or unknown, and counts the rows it displays. Report a check that could not be made as unknown, never as passed.
