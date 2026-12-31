# Development contracts

Start with [AGENTS.md](../../AGENTS.md) for ownership, guarantees and merging. Then choose by task:

| Change | Read |
| --- | --- |
| Game pack, Worker, shared runtime | [Module standard](game-module-standard.md); [new-game checklist](game-module-standard.md#13-new-module-end-to-end-checklist) |
| Declared page, command or reported state | [Workbench reference](game-pack-workbench.md) |
| Player-facing layout, wording, interaction | [UI specification](hard-ui-specification.md) |
| Page switches, resizing and scrolling | [Measure workbench timing](workbench-timing.md) |
| Save codec or editor | [Save Worker](swift-save-worker.md); [backup retention](../reference/core/automatic-backup-retention.md) |
| Shared management sheets | [Management workflows](../reference/core/management-workflows.md) |
| Standalone Worker or updated game build | [Worker loop](worker-loop.md) · [Supported-build update](supported-game-build-update.md) |
| Test selection, runner cost or release | [CI verification](ci-occupancy.md) · [Release checklist](release-checklist.md) |

Give each rule one home. Document decisions the code cannot explain; link to code for defaults and field lists. Keep game evidence in `Modules/<id>/evidence/` and progress, measurements and plans in issues or PRs. Change the owning document with the behavior. Delete obsolete or repeated text rather than appending corrections.
