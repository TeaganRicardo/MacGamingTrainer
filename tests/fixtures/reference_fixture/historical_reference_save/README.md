# Historical Reference Save checkpoints

These byte-for-byte fixtures were captured with the real legacy Python
`JsonlRequestRouter` and Reference adapter at the revision in
`provenance.json`. Only the two synthetic Slot1 inputs from
`tests/reference_save_vectors.py` were used. Capture used direct file APIs, no
worker process, App or game.

- `python-pre-apply`: old Python edited Gold from 12 to 46. Repeating Apply
  under the same request ID returned exactly the same receipt and left one
  checkpoint; trying the old generation refused. The checkpoint holds Gold 12.
- `python-pre-restore`: the production Swift codec and Core editor edited the
  same synthetic input in a second disposable home. Old Python restored that
  Swift checkpoint byte for byte, leaving this old-Python checkpoint with Gold 46.

The portable Swift probe now reads, restores and edits both historical inputs.
It does not rerun the old executable or claim to test wire replay. The separate
macOS Reference worker contract still performs real bidirectional handoffs; the
development-only copy of that comparison is no longer scheduled.
