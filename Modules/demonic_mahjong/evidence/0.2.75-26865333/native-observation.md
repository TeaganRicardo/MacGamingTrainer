# Exact native observation proof (Steam Mac 26865333)

Evidence is from the installed v0.2.75 arm64 slice of GameAssembly.dylib,
SHA-256 `a0167f9bc0f6f8ee2e5534b1de3e7bb2b06551ae592cc2490629b5d04350f76e`,
UUID `C76358F1-2D73-3D47-B37A-3599E8933062`; metadata version 39.
No original binary, metadata or save data is included here.

The metadata image table places `MaJiang.dll` at type indices 0–5626,
`mscorlib.dll` at 5627, and `UnityEngine.CoreModule.dll` at 7374.
`GlobalDataCenter` (314) derives MonoBehaviour → Behaviour → Component →
UnityEngine.Object; `GameManager` (4708) has the same chain via
SaintsField.SaintsMonoBehaviour. `CurrencyData` (412), `AccountGameData` (413),
`GameSaver` (4710) and `Saver` (4738) directly derive System.Object, not
System.ValueType. Runtime class/field matching must still confirm the exact
identities before use.

The native status route reads the singleton backing fields, not game-defined
property getters. The exact loaded ARM64 IL2CPP exports and their ordinary
non-literal reference-field path were inspected:

- `il2cpp_class_is_inited` at 0x6ba294 reads the class metadata bit (byte
  offset 0x135, bit 8). This is **not** a claim that the managed static
  constructor has run.
- `il2cpp_field_static_get_value` at 0x6babac enters 0x9da9d4. The ordinary,
  non-literal static-field path calls 0x9df1f8 to ensure class metadata is
  initialized. That routine checks the same bit and returns directly when
  set. It is distinct from `il2cpp_runtime_class_init`, which dispatches to
  0x9da658 and is not called along this field-read path.
- After metadata is ready, the ordinary static read takes the class static
  field storage and its field offset. The concrete reference-class type
  (IL2CPP_TYPE_CLASS = 0x12) selects jump-table branch 0x9da2a8, which reads
  the stored reference and writes it into the caller's output location.
  No game-defined managed constructor or getter is invoked. These addresses
  are evidence only, not module runtime constants.

The adapter requires initialized class metadata, static/reference field type
and actual Unity liveness/identity before reporting a current manager. A
null backing field is an observation of current storage, not a claim about
future scene readiness; exceptions or failed type/liveness checks are
unknown, not proof of absence. Capture the save slot again even if currency
data is unavailable; same-query reference checks are not cross-command
mutation authority.

## Real-game status witness (2026-12-29)

The first assembled signed Pack, helper UUID
`FE412E6E-7748-3AD2-8B58-30E6C952DABB`, SHA-256
`b03117169677548542bc8b2824787faefedf36146ed053da8f6794d538070d8e`,
connected to the actual installed arm64 game. The signed Worker cold connect,
status and disconnect succeeded. A separate diagnostic read used the same
helper ABI, authenticated rendezvous peer PID and helper/game image UUID
pair, installed a fresh private lease, submitted only `status`, checked its
exact terminal success, acknowledged and closed it. Subsequent authenticated
ping was ready, untainted, with no pending retained receipt.

Two real contexts were observed in that game process: the title UI and an
owner-confirmed active ordinary match. Both returned runtimeReady=true,
GameManager present, same manager instance, Saver present in the same slot,
and successful exact Int32 reads for all five CurrencyData fields. Actual
account values are not included. GlobalDataCenter was explicitly absent in
both contexts: its static singleton must not be treated as a proven match
owner. The SceneHelper-specific match and physical-inventory read paths are
separate from this already-tested helper and need their own real observations.
No gameplay value was written in these two witnesses.
