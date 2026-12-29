# Development docs

| Read | When you |
| --- | --- |
| [AGENTS.md](../../AGENTS.md) | Start any work here. It owns the guarantees, permissions, versions and merging |
| [Game module standard](game-module-standard.md) | Build or change a game pack, its Worker or shared Backend code |
| [Declared workbench](game-pack-workbench.md) | Write a `workbench.json` or the state a Worker reports |
| [UI specification](hard-ui-specification.md) | Decide what a player sees, or change Core's views |
| [Save support in a Worker](swift-save-worker.md) | Add or change backups, restores or a Save Editor |
| [Worker loop](worker-loop.md) | Build a Worker and send it commands without the App |
| [Supported build update](supported-game-build-update.md) | Follow a game update |
| [CI verification](ci-occupancy.md) | Select checks, trace product dependencies or compare runner time |
| [Release checklist](release-checklist.md) | Prepare a release |
| [Backup retention](../reference/core/automatic-backup-retention.md), [management sheets](../reference/core/management-workflows.md) | Change these parts of Core |

## What belongs here

Guidance that someone needs to change today's code and that the code cannot give them. Everything else has another home:

| Text | Goes to |
| --- | --- |
| Progress, measurements, audits, acceptance results, migration plans | The issue or pull request |
| Facts about one game or one of its builds | `Modules/<id>/evidence/` |
| Colors, sizes, limits, key codes, field lists | The code. Link the file, without line numbers |

## Keeping it short

- **One owner for each rule.** The table above says which. Other docs link to it.
- **Let the code refuse a mistake where it can.** Once a type, the validator or a test does, delete the sentence.
- **A new rule names its reason:** an owner decision, or a defect that happened. "Must" and "never" are for owner decisions, lost data, crashes and platform behavior. Write anything else as the usual way and why, so that a better way stays open.
- **Change the text in the pull request that changes the behavior.** If text and code disagree, find out which is right and fix the wrong one then.
- **Delete what is finished or no longer true.** Git and the issues keep it. No archive files and no "superseded" notes. Correcting or removing outdated text needs no approval; changing an owner decision does.
- **Add a file only when no existing one fits.** A new process or governance doc is the owner's decision, as [AGENTS.md](../../AGENTS.md#what-agents-can-do) says.
