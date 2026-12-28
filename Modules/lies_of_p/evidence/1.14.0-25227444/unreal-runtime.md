# UE4 macOS runtime

The inspected image is the arm64 Steam executable selected by [module.json](../../module.json). The observations below come from its local Mach-O symbols, Objective-C metadata and ARM64 instructions. This is static evidence. The separate fixture uses no game code. Entry into this runtime is separately qualified by the [Direct runtime and debug-signature contract](../direct-runtime.md); a launch-time preloaded resident, a successful cold bootstrap, and actual engine-thread game effects are distinct evidence.

## Reproducing the binding

Run `python3 tools/symbols.py "$EXECUTABLE"` in this directory. For **static binding reproduction**, it checks the historical original stock digest, architecture and UUID before comparing generated addresses. This reproduction tool is not a live attachment gate: the Direct contract admits compatible externally signed/modified supported targets using build/arch/live UUID, canonical owner/debug eligibility and exact helper identity, without requiring the original full SHA or an MGT preparation receipt. [UnrealSymbols.json](../../native/UnrealSymbols.json) names the engine entry points. [SupportedSymbols.h](../../native/SupportedSymbols.h) holds their offsets from the executable header. For an individual function, use `xcrun nm` and `xcrun llvm-objdump -d --start-address=... --stop-address=...` on that same file. Offsets below are relative to function entry, independent of the process slide.

## Dispatch and lifetime

- `RunGameThread` creates and starts a separate Cocoa thread. `FEngineLoop::PreInitPreStartupScreen` at +0x4fc stores the result of `pthread_mach_thread_np(pthread_self())` in `GGameThreadId`, then marks it initialized. `FMacPlatformApplicationMisc::PumpMessages` at +0x34 checks the same pair. Cocoa's main thread alone is insufficient to establish game-thread ownership.
- `GuardedMain` at +0x32c calls `FEngineLoop::Tick`. At +0x334 it sends `ProcessAsyncTasks` to `FAppleAsyncTask` and branches back to the exit check. The method takes one task from the front of its synchronized queue and checks completion outside the queue lock.
- `+[FAppleAsyncTask CreateTaskWithBlock:]` has method encoding `v24@0:8@?16`. It creates a queued task, sets the callback, then calls `FinishedTask`. The setter uses `objc_setProperty_atomic_copy`. The instance releases the block when deallocated. `CheckForCompletion` calls the block with only the block object and tests bit zero of the result. True releases the task. False requeues it.
- [UnrealRuntime.h](../../native/Unreal/UnrealRuntime.h) therefore sends a copied `bool (^)(void)` that consumes one delivery. The caller owns coalescing, expiry and lease checks. A task queued before a load can arrive after the player changes. No game object should cross this boundary. Queue submission provides no evidence that a command ran.

## Local player and speed

1. `UEngine::GetWorldFromContextObject` at +0x3c reads a pointer from `GWorld`. Check the current game thread, running and exit flags, garbage collection and engine availability before using the current world. Require `UWorld::IsGameWorld` and `HasBegunPlay`. A menu may have a world without an eligible player.
2. `FWeakObjectPtr::operator=(UObject const*)` writes two 32-bit fields, allocating an object serial through the engine as needed. `FWeakObjectPtr::Get()` checks index, serial and invalid-object flags. Compare the resolved pointer with the original before using the identity. A recycled address with a changed serial must invalidate the old binding.
3. `UGameplayStatics::GetPlayerCharacter(world, 0)` uses the world's controller iterator, resolves a weak controller and checks the pawn's ACharacter ancestry. Verify local control with `APawn::IsLocallyControlled`. `GetObjectClass` and `UKismetMathLibrary::ClassIsChildOf` then check the game-supplied player class, allowing Blueprint subclasses. On this ABI the two class arguments occupy x0 and x1. The engine layer has no game-specific class name.
4. `UGameplayStatics::GetGlobalTimeDilation` reads persistent world settings without checking the settings pointer. Validate `GetWorldSettings(false, true)` first. The setter delegates to the world's virtual method. `AWorldSettings::SetTimeDilation` clamps to world-specific bounds. Always call the getter again. The returned value is world dilation. Wall-clock frame rate, menu speed and individual actors can behave differently.

## Verification boundary

`python3 tests/test_lies_of_p_unreal.py` compiles a temporary Objective-C stand-in. It checks delayed block ownership after the submission frame returns, execution on a distinct thread, completion, stale and dying objects, rejected classes, missing settings and clamped readback. It cannot establish real queue latency, scene transitions, cutscene behavior or in-game effects. Recheck the dispatcher, calling conventions, object lifetime representation and engine symbols for the next game or image before reusing this adapter.
