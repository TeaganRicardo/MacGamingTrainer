# Lies of P Save Editor: version-bound evidence

Scope: Steam macOS arm64, 1.14.0, build 25227444, Mach-O UUID
0F3CE7C1-0CBC-371B-99D6-28656270D8D7. This is a stock-build static
evidence pin for Save schema and game-rule data, not a demand for the installed
application to retain its original full-file executable SHA. Save archives must
independently match the supported GVAS format, class, version, selected account
and physical rotation member. A changed content/rule schema is not guessed.

The declared pack resources `save_rules.json` and `item_names.json` contain
only derived scalar rules and item/part labels; neither proprietary asset
archives nor player saves are stored here. Rule resource SHA-256
`2518e6574a4ca4d7fea7cbcea18451c13f1ed5b2f048a5b6e612ec52f0f5266c`.
Catalog resource SHA-256
`46a728a30e15417cb2a6dcbab9c99e5fa4a67e0380e53307c43a46a09d23626f`.
Their names must be declared exactly once by the selected manifest. Worker
mode does not accept an environment override; invalid/missing stock rules
disable all rule-based edits, invalid/missing names prevent identifying an
item/weapon for editing. Source-only synthetic fixtures supply an isolated
explicit resource root.

## Permanent progression

* Stock PCInfo typed level table has 701 ordered levels 10–710; cumulative
  Ergo is monotone. Native `CalcLevelExp` (0x10157ef18) calculates next-level
  cost as the difference of consecutive entries. The rule table also records
  four class bases and verified allowed final first-stat totals 1–100.
  The existence of level-table rows is not itself a character level cap.
* `ALPCCharacter::UIConfirmCharacterStat` at 0x101585854–0x101585878
  changes each invested amount and sums the deltas; 0x1015858e4–0x1015858ec
  adds the sum to PlayerLevel, then recalculates stats. On save
  `OnGameDataCharacterSync` 0x101575034–0x10157505c emits enum and invested
  value, and `ApplyCharacterSaveData` reloads them over the class base.
* Exactly six user-facing investments may change. Existing class, complete
  seven-stat typed list, hidden Tenacity investment zero, baseline PlayerLevel
  matching class base plus six investments, and existing next-level cost
  matching the table must all qualify. The proposed level and next-level cost
  are derived together and shown as collateral review effects. No arbitrary
  direct level assignment, no stat allocation heuristic, no Ergo spend/refund,
  and no hidden Tenacity edit. Unknown or inconsistent origins remain readable.
* Humanity thresholds are 0,120,243,371,500,630,762,895,1284,1420 for
  bands 1–10. Actual max 1800 is from CommonConstantInfo, not the
  final row's next threshold. Native `OnChangeHumanity` 0x101607c00–0x101607c6c
  derives the stored band and raw Humanity. The reflected ordinary constructor
  of FLCharacterSaveData writes HumanityLevel=1 and AcquisitionHumanity=0
  (0x10198df80); ULCharacterSaveGame ctor at 0x101502b48 corroborates this.
  Only these exact reflected IntProperty defaults may be inserted when missing;
  changing Humanity always derives its coherent band.

## Items and weapon parts

* ItemInfo stock table contains 846 unique codes, 106 stackable flags, of which
  89 have a base cap >1. Native `ULItem::GetMaxStackCount` at 0x101365944
  derives base cap from +0x138 and may add a dynamic buff. Static Save editing
  admits an existing named stack only at 1…actual base cap with explicit
  identity fields and valid current amount; it never guesses the dynamic buff,
  extends a stack above its verified base cap, or creates an item. Unknown,
  nonstackable, above-cap and conflicted records remain read-only.
* FLItemSaveData ordinary constructor 0x101990bec initializes both IDs -1,
  bIsWeapon=false, Count=1, ReinforceLevel=0 and SecondReinforceLevel=0.
  Count descriptor 0x105a11c00 is signed IntProperty at +0x2c; grades
  descriptors are signed IntProperties at +0x38/+0x3c. Omitted Count and
  grade defaults are considered only for actual verified existing item/weapon
  roles, with explicit identity fields; omitted or unassigned (-1) IDs never authorize edits. Neither zero nor duplicate IDs alone imply uniqueness: exact occurrence and selected bytes remain bound.
  The encoder may insert only the known Count and SecondReinforceLevel tags
  within the original record after qualifying these exact semantics.
* `ULWeaponItem::InitItem` 0x101372d04 reads FirstCodeName as handle and
  SecondCodeName as blade, and WriteToSaveData stores their reinforcement
  grades at +0x38/+0x3c respectively. 56 stock handles have no reinforcement
  table and remain read-only; 56 blade codes map to 35 max10 and 21 max5 via
  stock tables. `FLWeaponPart::AllocReinforceInfos` 0x10136b7f8 selects
  exact blade reinforcement table and next grade. Only the known original
  handle/blade pair with zero existing handle grade admits monotone blade
  upgrades; unknown assembled compatibility and downgrade remain unsupported.
* The exact catalog contains 767 same-key bilingual ItemInfo labels with
  both cultures' matching sourceHash and 16 exact original heroic names.
  All 89 editable stock stack codes have both labels. For an assembly without
  a proven whole-weapon name, both exact part labels can be shown separately;
  absent known names use a localized unknown ordinal, never native code names.

## Safety and acceptance

The selected stopped-only physical destination is bound to its reviewed file
digest. A same-path externally changed destination is refused before transaction
capture and rechecked against the actual captured baseline before publishing a
pre-edit backup. Hot-preferred modules' intentional pinned-source replacement
behavior is unchanged. Existing durable whole-group capture, apply
rollback, recovery and no replay govern transaction ownership.

Direct and actual-Worker tests use independently authored synthetic GVAS
archives, exact byte oracles, omitted default fields, stock table bounds,
bilingual searches (raw codes never visible), same-path stale destination
refusals and rollback. They preserve sibling/account/option and unrelated
fields. This is static and E3 synthetic contract evidence; a real explicitly
authorized stopped-game save write, exact restore and native game reload of
representative fields are still required for E4 qualification. No real user
save was written or game launched in this implementation lane.
