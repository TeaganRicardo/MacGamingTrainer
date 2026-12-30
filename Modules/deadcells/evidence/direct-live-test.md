# Dead Cells Direct: first installed-game test

The recovery outcomes below record the implementation and policy tested at the time. The later [availability and outcome contract](../../../docs/development/game-module-standard.md#6-target-identity-connection-modes-stale-replies--unknown-outcomes) supersedes the blanket restart rule for unresolved changes (#2285); an actual transport limitation may still require restart.

> **Current state.** Route C has shipped. The App runs Dead Cells through a
> Swift worker (`buildRequirements.swiftWorker` in `module.json`). The App
> starts the game through Steam and attaches to it (`.attachable`). On first
> use the worker attaches through Core's `RosettaDirectBootstrap` and loads
> the thin mailbox library built from `native/CommandMailbox.c`
> (`libMGTDeadCellsCommandMailbox.dylib`). The mailbox installs the slim
> HashLink 1.10 JIT overlay in the game process; the worker builds that overlay
> from the installed `hlboot.dat` and `data/direct_overlay_patch.json`.
> This shipped with the #1724 cutover (PR #1779; packaging evidence PR #1797),
> which retired the launch-time overlay. The legacy Python backend was deleted
> in #1728 (PR #1944). Route C as a whole is tracked in #1718; the module's open
> work is in #2080.
>
> The procedure below is a historical record of the 2026-12-16 #1719
> gate before the cutover. The current worker retains only the native
> `--direct-live-test=status` bootstrap-thread diagnostic and explicit
> `--direct-live-test=revert` overlay removal. The gold and toggle probes
> are retired: use the mounted Pack's actual numeric editor/toggles and
> confirm their readbacks; they now follow the same product owner and
> receipt rules. Historical command/output examples below are not current
> instructions. Ordinary Pack Disconnect does not physically revert the
> installed overlay.

A hand-run test path for the first Direct attach to the installed game. It is
not a product route. When it was written, the App kept the launch-time overlay
for Dead Cells and declared no Dead Cells Swift worker, so this test used a
worker built from the checkout. **Executed on 2026-12-16 for the #1719 Route C
go/no-go gate — PASS.** Full read-only binary inspection, live `#1708` attach
baseline, and Rosetta 2 JIT cache invalidation (`spike Q4`) evidence are
recorded under `## Results`.

The test runs `DeadCellsDirectRoute`, the route that the App's worker now
uses. As run on 2026-12-16:

- `--direct-live-test=status` finds the one running Dead Cells whose x86_64
  executable UUID matches `supportedBuild.uuid` in `module.json`. On first use
  it attaches through Rosetta's `debugserver`, stops the main thread once at
  the entry of libSDL2's `SDL_GL_SwapWindow`, loads the packaged
  `libMGTDeadCellsCommandMailbox.dylib` with `dlopen`, starts its mailbox and
  lets the game go. It then reads status through the mailbox. A later run
  reuses that mailbox and does not attach again.
- `--direct-live-test=gold:<N>` reads status first and writes nothing unless
  it is `ready`, meaning in a run. It then sets gold once in that run (the
  consumer reads it back) and reads status again.

Each step prints one JSON object on its own line. Nothing is retried.

## Risks

- The first attach pauses the game briefly, usually well under a second on a
  test process. It stops only once, at one frame boundary.
- The library cannot be unloaded. It stays loaded, inactive or active, until
  Dead Cells quits.
- An unknown outcome (a timeout, a lost reply, or a read-back that differs)
  fences that game process. The worker's recovery journal in
  `~/Library/Application Support/MacGamingTrainer/deadcells/direct-request.json`
  records it, and every later attempt reports `outcome_unknown` again, without
  sending anything, until Dead Cells is restarted. Quit and restart the game.
  Do not delete the file.
- macOS may ask you to allow debugging before the attach. Approve it within
  about a minute. Otherwise the test reports `attach_denied` and leaves the
  game running. In earlier Hades tests, an unanswered window also delayed
  later attaches.
- The gold change is real and lands in the save when the game saves. Use the
  `undo` command from the output to put the old value back.

## Prerequisites

1. Apple silicon with Rosetta. `/Library/Apple/usr/libexec/oah/debugserver`
   must exist.
2. The installed game is the supported build: Steam build `23762174`, content
   `20260616`. Check its executable against `module.json`:

   ```sh
   GAME="$HOME/Library/Application Support/Steam/steamapps/common/Dead Cells/deadcells"
   shasum -a 256 "$GAME"   # 438709fd5f8614507d0b6f9f6512b990e0c0f182ece280491fa04fe331448de3
   dwarfdump --uuid "$GAME"   # 69A2D36C-E89D-3670-865A-5BF8FB158DA9 (x86_64)
   ```

   The consumer also checks libhl, sdl.hdll, libSDL2 and the loaded bytecode.
   If any of them differs, it refuses and changes nothing (`incompatible`).
3. Quit the MacGamingTrainer App first. Start Dead Cells **from Steam**, not
   from the App: a game the App started runs the overlay boot asset, and the
   consumer refuses that bytecode. (True on 2026-12-16. The launch-time
   overlay is now retired, and the App starts Dead Cells through Steam.)
4. For the gold step, be in a run, not in a menu or on a loading screen.
5. Build the pack from the commit you want to test.

## Build

From the checkout:

```sh
mkdir -p "$HOME/mgt-direct-test"
PACK="$HOME/mgt-direct-test/deadcells.mgtpack"
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" build-pack --module-dir Modules/deadcells --output "$PACK"
"$tool" verify-pack "$PACK"
WORKER="$PACK/worker/deadcells-worker"
MODULE="$PACK/pack.json"
```

The worker finds the consumer library beside the manifest you pass it, in
`native/`. It uses the same data directory as the installed pack's worker, so
the recovery journal is shared.

## Historical run (before the Pack cutover)

Status (Dead Cells running, in a run or in a menu):

```sh
"$WORKER" "$MODULE" --direct-live-test=status
echo "exit $?"
```

Gold (in a run; replace 12345):

```sh
"$WORKER" "$MODULE" --direct-live-test=gold:12345
echo "exit $?"
```

Undo: run the `undo` argument from the `set_gold` or `result` line, for example
`"$WORKER" "$MODULE" --direct-live-test=gold:875`.

Do not interrupt the first step with Ctrl-C. Every step has a time limit. The
first attach waits at most 90 seconds, mostly for the approval window.

## Reading the output

Exit status: `0` passed. `1` is a definite failure: no game was found, the
game is not in a run for gold, a refusal, or a read-back that differs from the
request. `2` is an unknown outcome, or a game fenced by an earlier one: restart
Dead Cells before you try again. `64` is a malformed argument.

The `status` line on success:

```json
{"step":"status","ok":true,"phase":"ready","pid":4242,"runId":12,"gold":875,
 "rows":[{"id":"money","value":875,"editable":true},…],"encounter":{"sceneId":35,"levelId":"PrisonStart"},
 "elapsedMs":612,"boundaryThread":{…},"mainThread":true}
```

- `phase` is `ready` in a run, `waiting` outside one, and `stopped` (with
  `ok: false`) when no supported Dead Cells is running.
- On failure, `error` holds `code`, `presentation` and sometimes `diagnostic`.
  The `pid` is the game that was found. `incompatible` means the build differs.
  `runtime_not_ready` means no frame was drawn within 3 s, for example on a
  loading screen. `attach_denied` means approval was not given. All three leave
  the game running without a mailbox. `outcome_unknown` and `restart_required`
  are the fenced cases above.
- `gold` is the value the game reported. Plain fields read are `money`, `cells`,
  `debt`, `life`, `maxLife`, `curseCounter`, `gameTimeS`, `stopGameTime`, and
  `encounter.mapRevealed`.

Gold prints `status`, then `set_gold`, then `verify` and a final `result`:
`{"step":"result","ok":true,"requested":12345,"reported":12345,"goldBefore":875,"undo":"--direct-live-test=gold:875"}`.
Success means `ok: true` and `reported` equals `requested`. If the game spends
or gains gold between the write and the second read, `reported` can differ even
though the write was confirmed. The `set_gold` line's `gold` is the
consumer's own read-back.

### Which thread stopped (#1662)

`DeadCellsDirect` waits for `thread: .first`, the first thread that
`qfThreadInfo` lists, and assumes it is the main thread. The first `status`
line of a game process reports what the attach saw at `SDL_GL_SwapWindow`,
taken from the stop replies it already reads:

```json
"boundaryThread":{"choice":"first","firstListed":"5c3e1","listedCount":31,
  "chosen":{"thread":"5c3e1","name":"","queue":"com.apple.main-thread","queueSerial":"1"},
  "otherStops":0},
"mainThread":true
```

- `chosen` is the first listed thread, stopped at the boundary. `queue` and
  `queueSerial` appear only if `debugserver` reports the thread's dispatch
  queue. The main thread's queue is `com.apple.main-thread`, with serial 1.
- `mainThread` is `true` or `false` from that queue, and `null` when no queue
  was reported. With `null`, the evidence is weaker: `chosen` shows that the
  first listed thread was the one presenting frames, and `otherStops: 0` shows
  that no other thread reached the boundary while the attach waited.
- If another thread reached the boundary first, it is counted in `otherStops`
  and shown in `lastOther`. If the first listed thread never reaches it, the
  step fails with `runtime_not_ready` after 3 s, `chosen` is absent, and the
  game is released without a mailbox.
- `boundaryThread` is `null` when nothing attached. That happens when the
  mailbox was already in the game from an earlier run, or when the bootstrap
  gave no answer.

## Results

### Route C Go/No-Go Gate (#1719 / Parent #1718) · 2026-12-16 — **PASS (GO)**

- **Date:** 2026-12-16
- **Host:** Apple Silicon (`arm64`) running macOS `27.0.1` (`BuildVersion 26A434`), Rosetta 2 (`/Library/Apple/usr/libexec/oah/debugserver -> /usr/libexec/rosetta/debugserver`)
- **Commit:** `34a8ed01` (`origin/main`)
- **Supported binaries inspected:**
  - `deadcells` (Steam build `23762174`, content `20260616`):
    - SHA-256: `438709fd5f8614507d0b6f9f6512b990e0c0f182ece280491fa04fe331448de3`
    - UUID: `69A2D36C-E89D-3670-865A-5BF8FB158DA9` (`Mach-O 64-bit executable x86_64`)
    - Code signature: `code object is not signed at all`
  - `libhl.dylib`:
    - SHA-256: `c1502f7d3b406cd7373a7ad5346bff7829980547a5760e6fa5910807c74a5f32`
    - UUID: `22AE23EE-A159-3604-B8BF-81658A982047` (`Mach-O 64-bit dynamically linked shared library x86_64`)

---

#### Experiment 1.1 · Read-only binary & HashLink 1.10 ABI layout verification (no attach)

**Launcher exports (`nm -gU deadcells` and `dyld_info -exports deadcells` — all 8 required + bonus symbols present in `LC_DYLD_EXPORTS_TRIE`):**

| Symbol | Address (`deadcells`) | Present in `LC_DYLD_EXPORTS_TRIE` |
| --- | --- | --- |
| `_hl_code_read` | `0x100000720` | Yes |
| `_hl_module_alloc` | `0x10001b6b0` | Yes |
| `_hl_jit_alloc` | `0x1000061b0` | Yes |
| `_hl_jit_init` | `0x1000064a0` | Yes |
| `_hl_jit_function` | `0x1000077d0` | Yes |
| `_hl_jit_code` | `0x1000182d0` | Yes |
| `_hl_jit_patch_method` | `0x100018280` | Yes |
| `_hl_jit_free` | `0x100006410` | Yes |

Also exported: `_hl_code_free`, `_hl_code_hash_type`, `_hl_code_hash_native`, `_hl_code_hash_fun_sign`, `_hl_code_hash_fun`, `_hl_jit_reset`, `_hl_module_init`, `_hl_module_patch`, `_hl_module_free`, `_hl_module_debug`.

**Launcher local `LC_SYMTAB` symbols (`symoff=137968`, `nsyms=220`, `nlocalsym=71`):**

| Symbol | Address (`deadcells`, `__DATA.__bss`) | Present |
| --- | --- | --- |
| `_call_jit_c2hl` | `0x100020020` | Yes |
| `_call_jit_hl2c` | `0x100020028` | Yes |
| `_cur_modules` | `0x100020438` | Yes |
| `_modules_count` | `0x100020440` | Yes |

**`libhl.dylib` exports (`nm -gU libhl.dylib`):**
- `_hl_add_root` (`0x293d0`), `_hl_alloc_executable_memory` (`0x2abe0`), `_hl_flush_proto` (`0x36180`), `_hl_type_size` (`0x3d1b0`), plus `_hl_get_obj_rt`, `_hl_dyn_*`, `_hl_obj_*`, `_hl_setup_reload_check`.

**Struct layout verification against upstream HashLink 1.10 (`bcbaaddc7433341b1e4813e2c6b8d913db2a02b1`) and `Modules/deadcells/native/HashLinkABI.h`:**
Confirmed by `otool -tvV` disassembly of `_hl_module_alloc`, `_hl_module_init`, `_hl_module_init_indexes`, `_hl_module_patch`, `_hl_code_read`, `_hl_jit_code`, `_hl_jit_patch_method`, `_hl_alloc_executable_memory`, `_hl_get_obj_rt`, and `_hl_flush_proto` — **zero contradictions**:

| Struct | Shipped binary evidence (`otool -tvV`) | Upstream `bcbaadd` / `HashLinkABI.h` |
| --- | --- | --- |
| `hl_module` | `calloc(1, 0x70)`; `code` `+0x00`, `codesize` `+0x08`, `globals_indexes` `+0x10`, `globals_data` `+0x18`, `functions_ptrs` `+0x20`, `functions_indexes` `+0x28`, `functions_signs` `+0x30`, `functions_hashes` `+0x38`, `jit_code` `+0x40`, `jit_debug` `+0x48`, `jit_ctx` `+0x50`, `ctx` `+0x58` (`functions_ptrs` `+0x60`, `functions_types` `+0x68`) | Exact match (`sizeof == 0x70`) |
| `hl_code` | `hl_zalloc(0xb8)`; `ntypes` `+0x14` (20), `nglobals` `+0x18`, `nnatives` `+0x1c`, `nfunctions` `+0x20` (32), `types` `+0x80` (128), `globals` `+0x88`, `natives` `+0x90`, `functions` `+0x98`, `alloc` `+0xa8`, `falloc` `+0xb0` | Exact match (`sizeof == 0xb8`) |
| `hl_type` | stride `0x20` (`shlq $0x5`); `kind` `+0x00`, `obj` `+0x08` | Exact match (`sizeof == 0x20`) |
| `hl_type_obj` | `nfields` `+0x00`, `nproto` `+0x04`, `nbindings` `+0x08`, `super` `+0x18`, `proto` `+0x28`, `bindings` `+0x30`, `global_value` `+0x38`, `m` `+0x40`, `rt` `+0x48` | Exact match (`sizeof == 0x50`) |
| `hl_runtime_obj` | `hl_malloc(0x70)`; `t` `+0x00`, `nfields` `+0x08`, `nproto` `+0x0c`, `nbindings` `+0x18`, `hasPtr` `+0x1c`, `bindings` `+0x30` (stride `0x18`), `nlookup` `+0x60` (96) | Exact match (`sizeof == 0x70`, `lookup` `+0x68`) |
| `hl_function` | stride `0x40`; `findex` `+0x00`, `type` `+0x10`, `obj` `+0x30`, `field` `+0x38` | Exact match (`sizeof == 0x40`) |
| `hl_native` | stride `0x20`; `t` `+0x10`, `findex` `+0x18` | Exact match (`sizeof == 0x20`) |
| `_hl_jit_patch_method` | Writes 12-byte `48 b8 <imm64 &slot> ff 20` (`movabs rax, &slot; jmp [rax]`) | Exact match |
| `_hl_jit_code` | Branches on `cmpq $0x0, _call_jit_c2hl(%rip)` at `0x10001834d` | Confirms fresh-JIT-context reset/restore requirement |
| `_hl_alloc_executable_memory` | `mmap(NULL, size, PROT_READ\|PROT_WRITE\|PROT_EXEC (0x7), MAP_PRIVATE\|MAP_ANON (0x1002), -1, 0)` | Exact match (RWX pages, no `MAP_JIT`) |

---

#### Experiment 1.2 · Owner-authorized `#1708` live attach baseline (real Dead Cells)

Dead Cells (`v35 (2026-06-16 - 8b5231c - 31 - Steam)`, `pid=25276`) was launched independently from Steam. Built `./build.sh deadcells` and `deadcells-worker` from commit `34a8ed01`.

1. **Cold attach on title menu (`--direct-live-test=status`, exit `0`):**
   ```json
   {"boundaryThread":{"choice":"first","chosen":{"name":"","thread":"3354dd3"},"firstListed":"3354dd3","listedCount":19,"otherStops":0},"elapsedMs":38831,"mainThread":null,"ok":true,"phase":"waiting","pid":25276,"step":"status"}
   ```
   - `boundaryThread`: first listed thread `3354dd3` (19 threads listed) hit `SDL_GL_SwapWindow` with `otherStops: 0`. `mainThread` is `null` because Rosetta `debugserver` does not report dispatch-queue metadata.
   - `elapsedMs: 38831` includes waiting for interactive macOS Developer Tools debugging approval.
2. **Warm reuse on title menu (`--direct-live-test=status`, exit `0`):**
   ```json
   {"boundaryThread":null,"elapsedMs":71,"mainThread":null,"ok":true,"phase":"waiting","pid":25276,"step":"status"}
   ```
   - Reused the already-loaded mailbox without re-attaching (`boundaryThread: null`, `71 ms`).
3. **In-run status (`--direct-live-test=status`, exit `0`, Black Bridge `sceneId=502`):**
   ```json
   {"boundaryThread":null,"elapsedMs":34,"encounter":{"levelId":"Bridge","mapRevealed":false,"sceneId":502},"gold":17277,"mainThread":null,"ok":true,"phase":"ready","pid":25276,"rows":[{"editable":true,"id":"money","value":17277},{"editable":false,"id":"cells","value":1},{"editable":false,"id":"debt","value":0},{"editable":false,"id":"life","value":4572},{"editable":false,"id":"maxLife","value":4572},{"editable":false,"id":"curseCounter","value":0},{"editable":true,"id":"gameTimeS","value":0},{"editable":true,"id":"stopGameTime","value":true}],"runId":1,"step":"status"}
   ```
4. **In-run gold write (`--direct-live-test=gold:54321`, exit `0`):**
   ```json
   {"boundaryThread":null,"elapsedMs":26,"encounter":{"levelId":"Bridge","mapRevealed":false,"sceneId":502},"gold":17277,"mainThread":null,"ok":true,"phase":"ready","pid":25276,"rows":[{"editable":true,"id":"money","value":17277},{"editable":false,"id":"cells","value":1},{"editable":false,"id":"debt","value":0},{"editable":false,"id":"life","value":4572},{"editable":false,"id":"maxLife","value":4572},{"editable":false,"id":"curseCounter","value":0},{"editable":true,"id":"gameTimeS","value":0},{"editable":true,"id":"stopGameTime","value":true}],"runId":1,"step":"status"}
   {"elapsedMs":19,"encounter":{"levelId":"Bridge","mapRevealed":false,"sceneId":502},"gold":54321,"goldBefore":17277,"ok":true,"phase":"ready","pid":25276,"requested":54321,"rows":[{"editable":true,"id":"money","value":54321},{"editable":false,"id":"cells","value":1},{"editable":false,"id":"debt","value":0},{"editable":false,"id":"life","value":4572},{"editable":false,"id":"maxLife","value":4572},{"editable":false,"id":"curseCounter","value":0},{"editable":true,"id":"gameTimeS","value":0},{"editable":true,"id":"stopGameTime","value":true}],"runId":1,"step":"set_gold","undo":"--direct-live-test=gold:17277"}
   {"elapsedMs":13,"encounter":{"levelId":"Bridge","mapRevealed":false,"sceneId":502},"gold":54321,"ok":true,"phase":"ready","pid":25276,"requested":54321,"rows":[{"editable":true,"id":"money","value":54321},{"editable":false,"id":"cells","value":1},{"editable":false,"id":"debt","value":0},{"editable":false,"id":"life","value":4572},{"editable":false,"id":"maxLife","value":4572},{"editable":false,"id":"curseCounter","value":0},{"editable":true,"id":"gameTimeS","value":0},{"editable":true,"id":"stopGameTime","value":true}],"runId":1,"step":"verify"}
   {"goldBefore":17277,"ok":true,"reported":54321,"requested":54321,"step":"result","undo":"--direct-live-test=gold:17277"}
   ```
   - **HUD observation (settles `direct-inventory.md` §8 Q3):** Direct `hl_dyn_seti` write to `data.money` updated the field cleanly (`17277 → 54321`, read back as `54321` in `19 ms` / verified in `13 ms`), **but the in-game HUD gold counter lagged and continued displaying `17277`** even while the Dead Cells window was focused and actively rendering frames. This confirms that bare field writes do not trigger HUD updates and that native `Hero.addMoney`/`removeMoney` (fn 1976/1977) — already used by the HashLink overlay under Route C — is required for immediate HUD parity.
5. **Undo & disconnect stability (`--direct-live-test=gold:17277`, exit `0`):**
   ```json
   {"goldBefore":54321,"ok":true,"reported":17277,"requested":17277,"step":"result","undo":"--direct-live-test=gold:54321"}
   ```
   - Post-undo `status` confirmed `gold: 17277` (`29 ms`, exit `0`). Dead Cells (`pid=25276`) remained stable across 16+ minutes of continuous runtime and 11+ mailbox transactions with zero crashes or hangs.

---

#### Experiment 2 · Rosetta 2 JIT cache invalidation (`spike Q4`) & ±2 GiB near-address `mmap` probe (owned stand-in, no real game)

Built upstream HashLink 1.10 (`bcbaaddc7433341b1e4813e2c6b8d913db2a02b1`) as pure `x86_64` Mach-O (`hl` + `libhl.dylib`), compiled `Main.hx` with Haxe `4.3.6` (`-dce full -D hl-ver=1.10.0`), generated `v2.hl` with `make_overlay.py`, and ported `spike_helper.c` to a macOS `x86_64` dylib (`DYLD_INSERT_LIBRARIES` + `DYLD_INTERPOSE(my_gettimeofday, gettimeofday)` + Mach-O `LC_SYMTAB` lookup on `MH_EXECUTE` via `_dyld_get_image_header` / `_dyld_get_image_vmaddr_slide`). Every run confirmed `sysctl.proc_translated = 1` (Rosetta 2) and `pagesize = 4096`.

**12-byte entry-patch invalidation matrix (post-execution + 100,000-call hot-loop warmup + on-stack `Main.f` + `Main.main`):**

| Variant | Mechanism | Standard (`Main.f`, findex 29) | 100k hot-loop warmup (`Main.f`) | On-stack (`Main.f` 29 + `Main.main` 30) | Clean 12-byte revert | Patch time (excl. file read) |
| --- | --- | --- | --- | --- | --- | --- |
| **A** | Bare `hl_jit_patch_method` write on RWX JIT page | **PASS** (`f=1015…1025`) | **PASS** (`first=1015 last=11015` … `61025`) | **PASS** (`f=1015…1025`) | **PASS** (`f=16…26`) | `135–206 µs` (`277 µs` on-stack 2 fns) |
| **B** | Write + `sys_icache_invalidate(old, 12)` | **PASS** (`f=1015…1025`) | **PASS** (`first=1015 last=11015` … `61025`) | **PASS** (`f=1015…1025`) | **PASS** (`f=16…26`) | `134–197 µs` (`268 µs` on-stack 2 fns) |
| **C** | `mprotect(RW)` → write → `mprotect(RX)` + `sys_icache_invalidate(old, 12)` | **PASS** (`f=1015…1025`) | **PASS** (`first=1015 last=11015` … `61025`) | **PASS** (`f=1015…1025`) | **PASS** (`f=16…26`) | `133–215 µs` (`296 µs` on-stack 2 fns) |

- **Recommended production variant for `#1722`:** **Variant B** (`hl_jit_patch_method` + `sys_icache_invalidate(old, 12)`). All three variants invalidate Rosetta 2 translations cleanly even after 100,000 warm invocations and during on-stack patching/reversion; Variant B avoids temporarily removing `PROT_EXEC` from shared JIT pages (eliminating cross-thread execute-fault risk if another thread ever runs an unrelated function on the same page).

**±2 GiB near-address `mmap` probe reliability under macOS ASLR + Rosetta 2 (50 fresh launches):**
- Probe strategy: page-aligned `mmap(hint, map_size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)` (no `MAP_FIXED`) stepping symmetrically `±1/2/4/8 MiB`, then `±16 MiB` strides above `0x100000000`, verifying `delta ∈ [INT32_MIN, INT32_MAX - need]` and unmapping any out-of-range fallback.
- Result: **50/50 succeeded** across 50 unique ASLR `m1->globals_data` anchors (`attempts: min=1, max=1`; `|delta|`: `min=1,048,080 B` / `1.00 MiB`, `max=135,249,424 B` / `128.98 MiB`, well within `±2048 MiB`).

---

#### Gate Verdict

**PASS (GO for Route C):**
1. All required launcher exports, `libhl.dylib` exports, local `LC_SYMTAB` symbols, and HashLink 1.10 (`bcbaadd`) struct layouts match the shipped Dead Cells binary with zero contradictions.
2. Live `#1708` attach, warm mailbox reuse, gold write/verify/undo, and disconnect stability passed cleanly on the independently launched Steam game, and confirmed bare `data.money` writes lag the HUD (further favoring Route C's in-process HL overlay over thick-C field writes).
3. Rosetta 2 JIT cache invalidation (`spike Q4`) passed cleanly across Variants A, B, and C — including after 100k hot-loop warmup and simultaneous on-stack patching/reversion — and the ±2 GiB near-address `mmap` probe succeeded 50/50 on attempt 1 under macOS ASLR.

Phase 2 Route C (`#1721` → `#1722` → `#1723` → `#1724`) is unblocked; `Modules/deadcells/evidence/direct-inventory.md` §7 Steps 2–6 are superseded.

### Unified Signed App Real-Game Qualification (#1725) · 2026-12-17 — **PASS (Windowed / Game Mode Off)**

- **Date:** 2026-12-17
- **Host:** `Gaos-MacBook-Pro.local`, Apple Silicon (`arm64`), `macOS 27.0.1` (`BuildVersion 26A434`), `DevToolsSecurity -status`: `Developer mode is currently disabled` (build host with Xcode installed; separate clean runtime Mac without Xcode/CLT remains unverified).
- **Commit & Artifact Under Test:**
  - Commit: `d26893a5` (`main`, post-`#1724` Dead Cells Swift Direct cutover `#1779`)
  - Unified App: `Mac Gaming Trainer.app` (`hades2`, `hades`, `deadcells` — all Swift workers, verified Python-free via `Tools/verify_module_build.py all --probe-local-workers --require-python-free`)
  - Unified App ZIP SHA-256: `ea98a4096554a82a051d19bef21926ce385fc19c1c6ca312984c2c306ef682c6`
- **Target Process:** Dead Cells launched independently via Steam (`steam://rungameid/588650`), `pid=73619`, `x86_64` UUID `69A2D36C-E89D-3670-865A-5BF8FB158DA9`. Active run: `runId=1`, `levelId="Bridge"`, `sceneId=409`, `row_count=47`, initial `money=17277`, `cells=1`.

| Check | Result | Measured Timing / Details |
| --- | --- | --- |
| Packaged `deadcells-worker` `hello` | PASS | `17.97 ms` |
| Cold attach (`live_state`, Route C JIT + 60-fn patch) | PASS | `1820.16 ms` (`phase="ready"`, `47` rows) |
| Sustained `live_state` reads (`n=10`) | PASS | median `49.86 ms` (min `45.25 ms`, max `63.20 ms`) |
| Money write + restore (`17277 → 17400 → 17277`) | PASS | `50.23 ms` / `49.46 ms` |
| Cells write + restore (`1 → 6 → 1`) | PASS | `49.83 ms` / `52.27 ms` |
| R-flags (`invincible`, type-safe `infiniteGold`, `gameSpeed=1.25`) | PASS | `47.26 ms` / `48.32 ms` / `49.10 ms` |
| `live_disable(resetDesired=true)` | PASS | `49.66 ms` (all flags and speed cleanly reset to defaults) |
| Encounter action (`live_encounter` `reveal`, `runId=1`, `sceneId=409`) | PASS | `65.56 ms` (`mapRevealed=true`) |
| Connected `diagnostics` | PASS | `ok=true` |
| Save Editor inventory (read-only) | PASS | `71.83 ms` (`32` sources found) |
| Workshop catalog (`workshop_catalog` against Steam `res.pak`) | PASS | `2026.97 ms` (`ok=true`, `sourcePath` + `rules`) |
| Warm reconnect (new `deadcells-worker` process, no second attach) | PASS | `408.47 ms` (`money=17277`) |
| Clean quit (`SIGTERM` on `pid=73619`) | PASS | Exited cleanly |

- **Scope & Remaining Gaps:** Tested windowed with Game Mode Off on the owner's build Mac. Game Mode On, destructive Save Editor write/reload, Workshop export apply, and an independent clean runtime Mac without Xcode/CLT remain unverified.

### Cutover Verification & Packaging Closure (#1724) · 2026-12-17

- **Post-cutover commit audited:** `f0429348` (`f04293485e596482ea89b9b4266a3399b6228add`, `main` including PR `#1779` cutover `8b0866bd` / exact CI head `2dc63ddd` and `#1725` evidence PR `#1793`).
- **Host:** `arm64`, `macOS 27.0.1` (`BuildVersion 26A434`), `Xcode 27.3` (`Build version 27C47`).
- **Manifest & active product path:** `Modules/deadcells/module.json` declares `swiftWorker: true`, `debuggerEntitlement: true`, `entitlements: "backend/trainer-entitlements.plist"`, and `data/direct_overlay_patch.json`; `Modules/deadcells/frontend/DeadCellsModel.swift` selects `.attachable`, `DeadCellsDirectRoute.launch()` (`Modules/deadcells/worker/DeadCellsLiveSession.swift`) uses bounded Steam URL launch (`steam://rungameid/588650`), and static search across `Modules/deadcells/{frontend,worker,native,data}` confirmed zero active `.launchOwned`, `DeadCellsTrainer.hl`, `live_boot_patch.json`, or `25 ms` file-polling transport paths.

| Artifact | Verified ZIP Bytes | Verified ZIP SHA-256 | `verify_module_build.py --probe-local-workers --require-python-free` | Payload & All-Slice `otool -arch all -L` Audit | Codesign & Entitlements |
| --- | ---: | --- | --- | --- | --- |
| Standalone `deadcells` (`Mac Gaming Trainer - Dead Cells.app`) | `4,873,386` | `6c1d8153b3afe1b66e4e22db4c22233c4f72196888c0caf51067f303ee2aa0cd` | PASS (`deadcells-worker` extracted `hello` + shutdown) | PASS (`0` `.py`/`.pyc`; `3` Mach-O files, `0` Python/LLDB/Xcode links) | PASS (`codesign --verify --deep --strict`; `com.apple.security.cs.debugger` on App + `deadcells-worker`) |
| Unified `all` (`Mac Gaming Trainer.app`) | `10,719,280` | `4f0cb05b50029d3388d73fc590a26fc6971a884fa447c61f8a8bef447e953f5c` | PASS (`hades2`, `hades`, `deadcells` extracted `hello` + shutdown) | PASS (`0` `.py`/`.pyc`; `9` Mach-O files, `0` Python/LLDB/Xcode links) | PASS (`codesign --verify --deep --strict`; `com.apple.security.cs.debugger` on App + all `3` workers) |

- **Concurrent unified Swift worker smoke (freshly extracted `all` bundle):** Using `Tools/headless_worker.py` (`WorkerSession`) with a `threading.Barrier(3)` in one clean disposable `HOME`, `hades2-worker` (`protocolVersion=25`), `hades-worker` (`protocolVersion=10`), and `deadcells-worker` (`protocolVersion=3`) simultaneously completed `hello`, `diagnostics`, `list_profiles` (`[]`), and `save_editor_inventory` with `ok=true` and clean EOF exit (`0`).
- **Cross-references:**
  - Pre-cutover offline data compatibility & Python → Swift → Python rollback (31 requests single-module and 25 Swift + 9 Python requests unified three-module isolation): [offline-worker-rollback.md](offline-worker-rollback.md) and [offline-unified-rollback.md](offline-unified-rollback.md).
  - Post-cutover owner-run real-game qualification on the unified signed App (`d26893a5`): `#1725` section above (landed via PR `#1793`).
- **Not re-run / remaining scope:** Offline Python → Swift → Python rollback against the retired pre-cutover Python CI package was verified prior to cutover in `offline-worker-rollback.md` and `offline-unified-rollback.md` and was not re-executed against `f0429348`. An independent clean runtime Mac without Xcode/CLT, Game Mode On, destructive Save Editor write/reload, and live Workshop export apply remain unverified.

### Worker crash during a command, real game · 2026-12-23 — **PASS**

- **App:** unified App built from `304d2b66` (`main`, 0.5.1 build 10), started with `open`; the games were launched from its sidebar.
- **Host:** Apple Silicon, macOS 27.3 (`26C62`).
- **Method:** a script outside the trainer waited for the named command's recovery record, let the game finish the command, then killed that game's worker with `SIGKILL` before it read the result. To do so it paused the game for about 55 ms. It did not touch the game's data. What the game showed was read from screenshots. "Proven" means that the Host logged `Outcome recovery proved request …`, the recovery record was cleared and no command was sent again.

| Check | Result |
| --- | --- |
| Launch from the App; automatic connect before the main menu; values shown against the game | Pass |
| Worker killed during `live_add_scroll` (trainer in the background) | Pass. Proven within 1 s. One upgrade picker appeared and the stats went from 2/1/1 to 3/1/1. It reconnected and applied the settings again once the trainer came to the front. |
| Worker killed during `live_refill_flasks` (trainer in front) | Pass. Recovered, reconnected and applied the settings again in about 2 s. The run had no flask capacity, so the game probably refused the refill itself. |
| Worker killed during a setting change (`live_set`) | Pass, as designed: this outcome cannot be proven. The trainer reported it as unknown, did not show the setting as on, sent nothing again and kept Connect disabled until the game restarted. |
| Game restarted | The block lifted and the trainer reconnected. The one command sent afterwards got a definite `blocked` from the game, so no successful write after the restart was shown. |

Invincibility stayed on after recovery; its effect in play was not checked.

Not covered: a crash before the game finishes the command, and recoverable commands other than the two above.
