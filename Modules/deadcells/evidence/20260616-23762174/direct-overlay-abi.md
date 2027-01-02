# Dead Cells Direct Route C: Slim HashLink 1.10 Overlay & C ↔ HL Globals ABI (#1721)

Pinned build: Steam `23762174` (content `20260616`), `hlboot.dat` SHA-256 `3d0b4b5b0b297e42e312887fe4f3e781a1f459a84a543e839850a6511ecdd84e`.
C ABI header: [`Modules/deadcells/native/DirectOverlayABI.h`](../../native/DirectOverlayABI.h).
Generator: `Modules/deadcells/tools/build_live_boot.py` (`build_direct_overlay` / `--direct-hl` / `--direct-manifest`).
Offline JIT validator: `Modules/deadcells/tools/validate_direct_overlay_jit.py` + `Modules/deadcells/tools/hl110_jit_smoke.c`.

## 1. Type-safe `infiniteGold` (free shop purchases)

The legacy launch-time overlay mutated `SHOP_RECEIPT_CAPTURE` (enum `10506`) and `SHOP_BUY_SIGNATURE` (type `10508`), which is incompatible with in-process HashLink 1.10 hot patching because `c2->types` must alias `m1->code->types`.

`Modules/deadcells/tools/free_shop_purchases.py` now keeps every HashLink type layout and function signature byte-for-byte unchanged by carrying the accepted-quote ruling in a helper-owned appended global `waivedShopBooth` of stock type `7761` (`en.inter.ShopBooth`, GC-rooted via `hl_add_root`):

- `en.inter.ShopBooth.onActivate` (`fn 18788`): skips `JSLt money < cost` (op 22) when `infiniteGold` is enabled; on the accepted-quote path (op 23), stores `this` into `waivedShopBooth` when enabled and `null` otherwise (preserving accepted-quote ruling across modal open/toggle).
- `en.inter.ShopBooth.buy` (`fn 18789`): before ops 5–17 (`Hero.removeMoney` `fn 1977` and floating `-cost` text `fn 819`), checks `waivedShopBooth != null && waivedShopBooth == this`; on match, clears `waivedShopBooth = null` and jumps to op 18 (`JFalse fx`), keeping FX mode and booth teardown intact.
- `SHOP_PICKUP_RECEIPT` (`fn 24538`): before `Ret` (op 6), clears `waivedShopBooth = null` if it matches `capture.booth`, releasing the GC root immediately when an equipment-choice modal cancels (`ok == false`).

## 2. Slim Direct overlay invariants

`build_direct_overlay(source)` applies all 60 patched functions (`Boot.update` `fn 6130` plus all 59 R-class behavior hooks), stubs all 37,388 unchanged functions (`nregs = 0`, `nops = 0`, empty debug/assigns), and enforces:

- Exact parity with stock `hlboot.dat`: `version` (`4`), `flags` (`1`), `nfloats` (`1939`), `ntypes` (`25079`), `nnatives` (`503`), `nfunctions` (`37448`), `nconstants` (`16574`), `entrypoint` (`37937`), stock `types` / `natives` / `constants` byte spans, stock global types (`0..20404`), and every function's order, `findex`, and signature type index.
- Only `ints` (`+4`), `strings` (`+19`), and `globals` (`+92`, of which `38` are pointer-typed GC roots requiring `hl_add_root`) grow.
- `Boot.update` (`fn 6130`) contains zero disk file I/O calls (`FileSystem.exists` `6411`, `File.getBytes` `8336`, `File.saveContent` `34723`) and zero `SESSION_PLACEHOLDER` paths, while keeping all 31 M-class actions (including native `Hero.addMoney`/`removeMoney` `1976`/`1977` for immediate HUD parity), 2 F-class pumps (`keep_hero_healed`, `maintain_invisibility`), and the original 82 base receipt fields, with lock and owner trailers.

## 3. C ↔ HL globals-block bridge contract (for #1722)

The first 8 appended globals (`index = stock_nglobals + offset`, `20405..20412`) form the fixed mailbox ABI (`DC_DIRECT_OVERLAY_ABI_VERSION = 1`):

| Relative Offset | Global Index | Name | HL Type (Kind) | C Type | GC Root | Writer |
| --- | --- | --- | --- | --- | --- | --- |
| `+0` | `20405` | `requestSequence` | `3` (`HI32`) | `int32_t` | No | C (`CommandMailbox.c`) |
| `+1` | `20406` | `requestBytes` | `14` (`HBYTES`) | `const uint8_t *` | Yes | C (`CommandMailbox.c`) |
| `+2` | `20407` | `requestLength` | `3` (`HI32`) | `int32_t` | No | C (`CommandMailbox.c`) |
| `+3` | `20408` | `startedSequence` | `3` (`HI32`) | `int32_t` | No | HL (`Boot.update`) |
| `+4` | `20409` | `responseSequence` | `3` (`HI32`) | `int32_t` | No | HL (`Boot.update`) |
| `+5` | `20410` | `responseStatus` | `3` (`HI32`) | `int32_t` | No | HL (`Boot.update`) |
| `+6` | `20411` | `responseText` | `13` (`String`, `HOBJ`) | `hl_string *` | Yes | HL (`Boot.update`) |
| `+7` | `20412` | `frameCount` | `3` (`HI32`) | `int32_t` | No | HL (`Boot.update`) |

`responseStatus` codes: `0` = `DC_RESP_NONE`, `1` = `DC_RESP_READY` (84-token UTF-8 receipt in `responseText`, tokens separated by ASCII Unit Separator `0x1f` so dynamic tokens may contain spaces or non-ASCII text), `2` = `DC_RESP_WAITING` (outside active run; zero mutations), `3` = `DC_RESP_MALFORMED` (`requestBytes == NULL` or `requestLength < 20`; zero mutations).

Handshake (both `SDL_GL_SwapWindow` and `Boot.update` run on the game's main thread):
1. C allocates the appended globals block within `±2 GiB` of `m1->globals_data` (zero-initialized) and registers every pointer-typed appended global (`kind >= HL_HBYTES`, 38 total) with `hl_add_root`.
2. To submit a Core mailbox packet (`REQUEST_HEADER <iiiii>` + optional payload), C writes `requestBytes` and `requestLength`, then increments and stores `requestSequence` (monotonic across trainer reconnects; `Boot.update` uses `requestSequence` for profile/equipment/wardrobe generation tokens so reconnects never collide).
3. On the next `Boot.update`, HL increments `frameCount`, runs F-class pumps if in a run, and exits immediately if `requestSequence <= startedSequence`.
4. For a pending request, HL either emits fast `DC_RESP_MALFORMED` / `DC_RESP_WAITING` (mutating zero game state) or commits at-most-once execution by setting `startedSequence = requestSequence` **before** executing any command, wrapping `(requestBytes, requestLength)` in a `haxe.io.Bytes` view without disk I/O, running the action/observation handlers, and publishing `responseText`, `responseStatus = DC_RESP_READY`, and `responseSequence = requestSequence` (last).
5. **Hard Rule 2 fencing:** if an uncaught HL exception aborts `Boot.update` after `startedSequence = requestSequence`, C observes `startedSequence == requestSequence && responseSequence < requestSequence` on the next `SDL_GL_SwapWindow` and fences `MGT_MAILBOX_UNKNOWN`; `Boot.update` will never replay `requestSequence`.

### Metric locks (#2279)

Operation 173 selects an editable field by its operation number. The 83rd token starts with `L,` and contains the eight targets in the order declared by `RUN_LOCKS` and `FACTOR_LOCKS`. Zero releases the lock. Other values encode the wire value plus one. Legacy receipts remain readable without confirming locks or a metric owner.

The 84th token is `O,<generation>`. The generation identifies the current Hero, GameData, inventory, profile, and run, compared at request handling using the existing bridge sequence. The ordinary value operations in `METRIC_OWNER_FIELDS` send this generation in the existing target word; the five run lock operations send it as an additional little-endian int32 payload (operation 173 still uses the field operation in the target word). A mismatched scope emits `stale_metric_owner` without a write. If a native setter replaces the owner before readback, the completed-but-unreadable path preserves uncertainty. No additional readiness poll or bridge global is introduced.

The three base tiers, curse and fragments belong to the current run and inventory. A change of owner, Disconnect or Disable All clears them. Multiplier targets and their enabled flags belong to profile schema 3. Earlier profiles arm non-neutral factors. Releasing a multiplier restores native behavior and retains its target. Explicitly pinned neutral factors use bits 21–23 of the preferences loot word.

### Progress, maximum health and area kills (#2493)

These values were look-only. Operations 5, 28–33 and 49 are the field numbers of `maxLife`, `bossStemCells`, the three forge tiers, `recyclingLevel`, `goldReservesLevel` and `activeBossCells`; they use the metric owner above, which includes the loaded profile. Operation 174 writes the area kills and uses the scene as its target, because an area can change within one owner.

| Value | What the game reads | What is written |
| --- | --- | --- |
| `bossStemCells` | `User.br_numGot` (222): `itemMeta.permanentItems` with the BossRune tag | `BossRune1`–`BossRune5`, in order, with `addPermanentItem` (5560) and `ArrayObj.remove` (61); refused below the stored difficulty |
| `activeBossCells` | `User.br_numActivated` (223): `User.bossRuneActivated`, unless Custom Mode or scoring replaces it | `User.br_setActivated` (219); refused when replaced, or above `br_numGot` |
| `forgeInvested*` | `f_getInvestedCells` (5578): `forgeInvestedCells[tier]`, limited to `f_getMaxCells` (5576) | `IntMap.set` (338) with that limit |
| `recyclingLevel` | `getRecycleCount` (5567): unlocked `Recycling1`, `Recycling2` | `unlockItem` (5547), `relockItem` (5548) |
| `goldReservesLevel` | `getMetaMoneyCount` (5565): unlocked `Money1`–`Money5` | the same two methods |
| `maxLife` | `Hero.maxLife` | `Hero.overrideMaxLife` (1957), then `setLifeAndRally` (1991) to redraw the bar |
| `areaKills` | `Level.get_totalMobCount` (2312) minus `get_mobsLeftCount` (2313), both of the root level | `Level.set_mobsLeftCount` (2314) with the total minus the target |

Profile writes set `Main.waitToSave`, like the rune and blueprint operations. `Hero.updateMaxLife` recalculates the maximum from the tiers for each new Hero, scroll and equipment change, so an edited maximum is not kept through them. Kills after an edit can take the remaining counter below zero.

Sources: the Save Editor codec edits the same `permanentItems`, `bossRuneActivated` and `forgeInvestedCells` fields. The method bodies were first taken from a public v35 decompilation, then read in the pinned macOS `hlboot.dat` on 2027-01-02: every function number in the table has the expected name and behavior there. The item IDs still come from the decompilation and the game's data. The generator refuses to build unless each newly used writing method has the expected name. The rebuilt overlay passed the offline HashLink 1.10 JIT and hot-patch tests against that file; no edit has been tried in a running game.

## 4. Offline HashLink 1.10 (`bcbaadd`) verification results

Verified offline against the local installed `hlboot.dat` (`3d0b4b5b…dd84e`) using upstream HashLink 1.10 (`bcbaaddc7433341b1e4813e2c6b8d913db2a02b1`, x86_64 under Rosetta 2):

- **Size reduction:** `17,724,464` bytes → `2,471,384` bytes (`13.9%` of stock; 9 byte-patch spans from stock `hlboot.dat`).
- **Slim overlay SHA-256:** `5ef3e6a739e6d2065e8c33d2e0f5161a564b0638aa3aaaffa5e5dfa822074081`.
- **`hl_code_read` + stock parity check:** PASS (`44.38 ms`, `stockVerified: true`, all 25,079 types, 20,405 stock globals, 37,448 function signatures, and 8 bridge globals verified).
- **`hl_jit_function` (all 60 modified functions) + `hl_jit_code` (stubbed natives):** PASS (`7.29 ms`, `802,816` bytes x86_64 machine code, **zero `hl_fatal`**).
- **Negative check:** mutating enum `10506` (`construct 0 nparams 2 → 3`) is rejected fail-closed by `hl110_jit_smoke`.
