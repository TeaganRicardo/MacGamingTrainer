# Dead Cells Direct: first installed-game test

A hand-run test path for the first Direct attach to the installed game. It is
not a product route. The App keeps the launch-time overlay for Dead Cells and
declares no Dead Cells Swift worker, so this test uses a worker built from the
checkout. **Not yet run against the game.** Record what it did below the line
at the end.

The test runs the same `DeadCellsDirectRoute` the worker will use:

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
  records it, and every later attempt reports `restart_required` until Dead
  Cells is restarted. Quit and restart the game. Do not delete the file.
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
   consumer refuses that bytecode.
4. For the gold step, be in a run, not in a menu or on a loading screen.
5. Build the App and the worker from the same commit.

## Build

From the checkout, on this branch or after it is merged:

```sh
./build.sh deadcells
```

Use the App path that `build.sh` prints. The Dead Cells diagnostic App is
normally `dist/Mac Gaming Trainer - Dead Cells.app`. A product build
(`./build.sh`, `dist/Mac Gaming Trainer.app`) holds the same module directory.

```sh
APP="$PWD/dist/Mac Gaming Trainer - Dead Cells.app"
MODULE="$APP/Contents/Resources/Modules/deadcells/module.json"
ls -l "$MODULE" "$(dirname "$MODULE")/native/libMGTDeadCellsCommandMailbox.dylib"
mkdir -p "$HOME/mgt-direct-test"
WORKER="$HOME/mgt-direct-test/deadcells-worker"
python3 Tools/build_swift_worker.py deadcells --output "$WORKER"
```

The worker finds the consumer library beside the manifest you pass it, in
`native/`. It uses the same data directory as the App's worker, so the
recovery journal is shared.

## Run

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

Not run yet. Record the date, macOS version, the game's executable SHA-256,
the commit, and each command's output and exit status here.
