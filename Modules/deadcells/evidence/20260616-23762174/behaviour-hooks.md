# Behaviour hooks for Direct: in-process hot patch (spike, 2026-12-15)

Agent spike on a Linux x86_64 cloud machine. Nothing ran on the owner's Mac or touched the
game. Sources are upstream HaxeFoundation/hashlink. Citations are `file:line` at **`bcbaadd`**
(tag 1.10, 2019-07-07) unless marked otherwise. Prototype: `Modules/deadcells/tools/hot_reload_spike/`.

## Matching HashLink version

The game's launcher export/local list (#1314, owner read) pins the source range:

| Symbol in the game | Upstream |
| --- | --- |
| `_hl_module_patch`, `_hl_jit_patch_method` | added `370ca96`/`a9be759`, 2019-02-10 |
| local `_hl_module_hash` | `static` from `370ca96`; removed by `a7a3175` (2019-11-11), which added `hl_code_hash_alloc` |
| import `_hl_setup_reload_check` | removed by `043fc84` (2025-11-01, `hl_setup` struct) |
| `_try_load_embedded_module` | not upstream (Motion Twin addition) |

Range: **`a9be759` … `bd7ec80` (2019-02-10 … 2019-10-23)**. Tag 1.10 lies inside it, and
1.10's `hl` built here exports the same names (`nm -D`), with `hl_module_hash`,
`hl_module_init_indexes/natives`, `check_reload`, `cur_modules`, `modules_count`,
`call_jit_c2hl`, `patch_jump` and `jit_wrapper_call` local. The macOS link uses
`-Wl,-export_dynamic` (Makefile:66), so every non-static function in `code.c`/`jit.c`/`module.c`
should be exported by the game too, including `hl_code_read`, `hl_code_hash_*`, `hl_jit_init`
and `hl_jit_free`. This still has to be confirmed with `nm -gU` on the real binary. **`hl_code_hash_alloc` does not exist in
this range.**

## Q1. `hl_module_patch` without `--hot-reload`

- `hl_module_init(m, hot_reload)` frees the JIT context unless `hot_reload`
  (`hl_jit_free(ctx, hot_reload)`, module.c:559). Only with `hot_reload` does it compute
  `functions_signs/hashes` and keep `m->jit_ctx` (module.c:560-562). `main` then calls
  `hl_code_free(ctx.code)` (main.c:216), which frees every function's `regs/ops` (`falloc`,
  code.c:338-342, 534-536). So a normally started game has `jit_ctx == NULL`,
  `functions_signs == NULL` and no function bodies to rehash.
- `hl_module_patch(m1, c)` (module.c:567-662): it calls `hl_module_alloc(c)`, `init_natives/indexes/hash(m2)`
  and `hl_jit_reset(m1->jit_ctx, m2)`. It matches functions by sign and name (O(n1·n2)) and JITs
  changed ones (`printf` per function). Then `hl_jit_code(ctx, m2, …, m1)` resolves calls to
  unchanged callees through `m2->functions_hashes` into `m1->functions_ptrs`
  (jit.c:4176-4186, 4213-4224). Each old entry is overwritten with
  `mov rax,&m1->functions_ptrs[i]; jmp [rax]` (`hl_jit_patch_method`, jit.c:4124-4149;
  module.c:654), followed by `hl_flush_proto` on all object types (module.c:659).
- **Measured on the stand-in:**
  - `stock-raw` (call it as is): **SIGSEGV** (NULL `jit_ctx`).
  - `stock` (helper first rebuilds the state): `hl_jit_alloc` + `hl_jit_init` are assigned to `m1->jit_ctx`.
    Signs come from `m1`'s surviving function records, and hashes from the original file reread with `hl_code_read`.
    `$Main.f has been modified`, then **`Uncaught exception: Null access`** in the new `f`.
- **Cause, and why the game's own `hl_module_patch` must not be used.** In this version the new module gets
  its **own zeroed globals** (`hl_module_alloc`, module.c:212). `OGetGlobal` bakes
  `m->globals_data + index` into the code (jit.c:2862-2866), so patched code sees null
  globals. The types are not aliased either (m2's `hl_type`/`obj` are separate), and new pointer globals
  are not GC roots. Upstream fixed this years later: 1.15's version shares `m1->globals_data`
  and aliases `t->obj`/`t->tenum`.
- **Fresh JIT context quirk.** `hl_jit_code` makes the context's null-access/assert
  trampolines absolute only while `call_jit_c2hl == NULL` (jit.c:4161-4171), that is, only on the
  first JIT of the process. A new context therefore needs local `call_jit_c2hl` reset to NULL
  around `hl_jit_code`, then restored. The helper resolves it from the symbol table, as the game would through
  `_call_jit_c2hl`.
- **What works:** compile only the changed functions, then redirect the old entries (prototype `own`).
  Exports used: `hl_code_read`, `hl_module_alloc`, `hl_jit_alloc`, `hl_jit_init`,
  `hl_jit_function`, `hl_jit_code`, `hl_jit_patch_method`. From libhl: `hl_type_size`,
  `hl_add_root`, `hl_flush_proto`. Locals: `cur_modules`, `call_jit_c2hl/hl2c`. Neither
  `hl_module_patch` nor the local static initialisers are needed.
- **What can change:**
  - *New globals:* supported when appended. Stock globals keep m1's slots; new ones go to a
    helper-owned block addressed through `globals_indexes`, so they must be within ±2 GB of
    `m1->globals_data` (checked). Pointer-typed ones need `hl_add_root`, and `HFUN` ones would
    need `null_function`. A constant (`hl_constant`) for a new global would need initialising (the
    overlay has none).
  - *New strings, ints or floats:* fine, because the new code uses c2's tables. c2 must never be freed. Its
    `falloc` (bodies) may be freed after JIT, as `main` does.
  - *Changed types:* **not supported live.** The overlay changes enum 10506 (closure capture
    layout) and function type 10508 (signature of `SHOP_BUY`). Objects allocated before the patch have
    the old layout, and unpatched callers use the old signature. The prototype rejects signature
    changes. `free_shop_purchases` needs a Direct-specific variant that keeps both types.
  - *New functions, natives or types:* not needed by the overlay, and rejected.

## Q2. `check_reload` and the reload hooks

`check_reload` (static, main.c:92-105) compares `pfiletime(ctx.file)` and calls
`hl_module_patch`, so it has the defect described in Q1. It is registered only with `--hot-reload`
(main.c:168, 212-214) through `hl_setup_reload_check` (sys.c:621-624). It runs only when HL code calls
`hl.Api.checkReload()` → `hl_sys_check_reload` (sys.c:626-628, 669). In a normal launch
`reload_fun` is NULL, and its file is fixed to the startup asset. It cannot be pointed at a temporary
file without a forged `main_context`, and even then it would run the broken patch.
**Not useful; call our own routine from our frame hook.** If `hlboot.dat`'s natives contain `std@sys_check_reload` and the game calls it each frame,
`hl_setup_reload_check(fn, param)` (libhl export) would be a free main-thread callback. That is an offline check of the natives table.

## Q3. Safety in the `SDL_GL_SwapWindow` hook

- **GC:** `win_swap_window` (libs/sdl/sdl.c:569-580) is not `hl_blocking`. A stop-the-world GC from
  another thread spins until every thread is blocking (alloc.c:304-312). So no collection overlaps
  the hook, but other HL threads stall while it runs; keep the hook short. The patch allocates only
  malloc/mmap memory, and roots are added before any new code runs.
- **Exceptions:** 1.10 traps are setjmp/longjmp. An HL exception thrown inside new code
  propagated normally to the caller's trap on the stand-in (`stock` run). The helper itself must never
  raise one. Invalid bytecode makes `hl_jit_function` call `hl_fatal` (abort), so validate the overlay offline first.
  New code is not in `cur_modules`, so stack traces omit its frames (cosmetic).
- **Functions on the stack:** frames keep executing old code, because only the first 12 bytes of the old entry
  change. Calls after the patch take the new body. Shown on the stand-in by patching `Main.main` while
  it was running: the loop kept going, then it was reverted. Every function starts 16-aligned and padded
  (`jit_nops`, jit.c:4101), so the 12-byte jump never spills into the next function. **Risk:** another HL
  thread executing inside those 12 bytes at the moment of the write. Patch only functions that run
  on the main thread.
- **Order:** the helper compiles everything first (nothing changes yet), then for each function sets the slot
  and writes the jump. Revert restores the saved bytes and the slot. Closures and vtables keep working
  through the entry jump, and `hl_flush_proto` updates static bindings.

## Q4. JIT memory on macOS and Rosetta

`hl_alloc_executable_memory` uses `mmap(PROT_READ|PROT_WRITE|PROT_EXEC, MAP_PRIVATE|MAP_ANONYMOUS)`
(alloc.c:1149-1166), with no `MAP_JIT` and no `mprotect`. The x86_64 game is unsigned and has no hardened runtime, so its pages
are RWX and an in-process write needs no permission change. The game already runs HL code that was
generated at startup under Rosetta. **Unverified:** that Rosetta drops its translation when bytes of an
*already executed* x86 page change, as `hl_jit_patch_method` does. Apple's public notes describe
in-process translation but not invalidation of modified code. HashLink hot reload under Rosetta is
not evidence either, because the game never uses it. This is the first thing to verify (below).

## Recommendation for Dead Cells

- **S, per-frame enforcement**, in the native frame hook through `hl_obj_get_field/set_field` by name
  (#1314). Use it for state controls: health, gold, cells, ammo and cooldown values. There is no code change, so this is the safest path.
- **R, in-process hot patch.** Reuse the overlay's function splices (damage, knockback, cooldown, air
  jump, drops, door conditions and similar) with the `own` sequence:
  - Ship a **slim overlay**: full tables, with unchanged bodies reduced to a stub, which keeps the read fast and the memory small.
  - Its guard globals are new globals in the helper-owned block, so a toggle is a plain store from the C hook.
  - `Boot.update`'s request handler is replaced by the mailbox and is not patched.
  - Exclude the two type changes and any signature change.
- **N, native entry hooks** (C detours on JIT entries): only where R cannot express a change. It needs hand-written HL
  calling convention and GC knowledge, so it is the riskiest.

Call sequence (R, at a frame boundary on the main thread):

1. `c2 = hl_code_read(slim overlay)`. Check that the function, native and type counts and the global
   types are unchanged, and that only globals are appended.
2. `m2 = hl_module_alloc(c2)`. Point `m2->globals_data` at `m1->globals_data`, with
   `globals_indexes` copied from m1 for the stock globals and pointing into the helper block for the new ones.
   Call `hl_add_root` for each new pointer global.
3. Alias the types: `c2->types[i] = m1->code->types[i]` for every unchanged type.
4. Set `functions_indexes/ctx.functions_types` for c2. Copy native pointers from m1. Set
   `m2->functions_hashes[i] = m1->functions_indexes[findex]` (maps unchanged callees to running code).
5. `ctx = hl_jit_alloc(); hl_jit_init(ctx, m2)`. Run `hl_jit_function(ctx, m2, f)` for each changed `f`, then
   `hl_jit_code(ctx, m2, …, m1)` with local `call_jit_c2hl` reset to NULL and restored afterwards.
6. For each `f`: save 12 bytes, set `m1->functions_ptrs[f] = new`, then
   `hl_jit_patch_method(old, &m1->functions_ptrs[f])`. Then `hl_flush_proto` on object types.
   Never free `code`, `c2` or `m2`.

## Still to verify on the Mac or the real game

1. `nm -gU deadcells` shows `hl_code_read`, `hl_jit_init`, `hl_jit_free`, `hl_code_hash_*`. Locals
   `_call_jit_c2hl` and `_cur_modules` are in LC_SYMTAB (resolved through `_dyld_get_image_vmaddr_slide`).
2. Struct layouts `hl_module`, `hl_code`, `hl_type`, `hl_function` match 1.10. Check them on the live process
   against the bytecode counts, as the #1314 probe did (`hl_code` type table at offset 128).
3. Rosetta invalidation of patched entries (Q4). The stand-in test covers it first.
4. The slim overlay compiles: run `hl_code_read` + `hl_jit_function` for every changed function on 1.10 Linux
   offline, with natives stubbed, to catch any `hl_fatal` before the game sees it.
5. Patch time under Rosetta (`hl_code_read` of the slim overlay plus about 30 functions). The stand-in took 46 µs
   excluding the file read. Also the ±2 GB distance between the globals block and `m1->globals_data`.
6. Which HL threads exist in the game (none should run the patched functions).

## Minimal first real-game experiment (needs the owner's go)

0. **Stand-in first (no game):** build HL 1.10 x86_64 on the Mac, run this prototype's `Main.hx`
   under Rosetta (`arch -x86_64`), with the helper as a dylib (`DYLD_INSERT_LIBRARIES`, Mach-O
   symbol lookup) and the trigger on `gettimeofday`. Pass: `f=1015…` after the patch and `f=16…` after the revert. This answers Q4.
1. **Real game, one reversible toggle, test save:**
   - The owner copies `save/`, turns Game Mode off, launches from Steam, and starts a normal run (no Daily).
   - **Toggle:** Hero damage taken ×0 via the `player_damage` splice only (one function plus its guard global).
     Health lock (S) is the fallback if the splice changes a signature.
2. **Single attach:** load the consumer at `SDL_GL_SwapWindow` (as in #1314), then detach. Patch at the next frame, with
   the guard global set to 0 (behaviour unchanged).
3. **What to observe:**
   - The game keeps rendering, with frame time logged around the patch.
   - `functions_ptrs[f]` reads back as the new address.
   - The guard set to 1 means no damage on one hit; the guard set to 0 means normal damage; the revert restores the 12 bytes.
   - No crash for about 2 minutes. Quit normally.
4. **Stop conditions:** any image or layout check fails, the overlay validation fails, or the main thread is not
   the caller. Then do not write. Never touch installed files: the overlay is a temporary file.
