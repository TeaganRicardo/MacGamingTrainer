# Historical Reference Save checkpoints

These byte-for-byte fixtures were captured with the real legacy Python
`JsonlRequestRouter` and Reference adapter at the revision in
[`provenance.json`](provenance.json). Capture used two synthetic Slot1 inputs and direct file APIs, without a worker process, App or game.

- `python-pre-apply`: old Python edited Gold from 12 to 46. Repeating Apply
  under the same request ID returned exactly the same receipt and left one
  checkpoint; trying the old generation refused. The checkpoint holds Gold 12.
- `python-pre-restore`: the production Swift codec and Core editor edited the
  same synthetic input in a second disposable home. Old Python restored that
  Swift checkpoint byte for byte, leaving this old-Python checkpoint with Gold 46.

[The native archive tests](../../../SwiftPM/ReferenceSaveArchiveTests.swift) reads, restores and edits both frozen checkpoints through Swift. It does not rerun the capture or the old executable. [The Reference worker test](../../../test_reference_swift_worker.py) separately checks reopen and restore across fresh Swift workers through the real Host. This is not a current Python-to-Swift wire replay.
