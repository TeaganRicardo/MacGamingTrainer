# Measure workbench timing

Run [the local probe](../../tests/measure_workbench.py) from the checkout on a Mac with Xcode selected. Set `first_pack` and `second_pack` to different [built pack directories](game-pack-workbench.md#try-a-pack). Keep the same order, Mac, toolchain and background load for comparisons.

```sh
python3 tests/measure_workbench.py --language both --samples 3 "$first_pack" "$second_pack" > workbench.json
```

The probe builds optimized Core once. Each sample runs in a new process with a temporary home, an invisible window that cannot intercept clicks or take focus, an offline target and no Worker entry point. It reads the supplied manifests and resources, checks file hashes and verifies Worker and dynamic library signatures in place. It never launches a game or opens a save. One pack suffices for resizing and navigation.

## Read the JSON

- `prepare` separates pack verification and context creation from page timings. The digest identifies the validated manifest re-encoded with sorted keys. Input changes between samples stop the run.
- `initial` attaches the first page to the window. `cold` visits each additional page once. `warm` returns to each page in order and records whether its native viewport survived. Cold refers to this process's first visit. Disk caches can be warm.
- The idle sample immediately after selection includes any remaining work from that switch. Each page then resizes from 1160 × 860 points to 1300 × 920 and back. The probe requests the last and first sections through the sidebar navigation path when both exist.
- `sync_ms` covers the immediate action. The probe then runs the main loop for another 600 ms. `main_cpu_ms` covers the thread's CPU time across that observation. A 2 ms timer samples scheduling gaps, including the action and final interval. `main_p95_ms` and `main_max_ms` describe one event. `worst_gap_p95_ms` uses the nearest rank across repeated event maxima, so small runs often report the maximum.
- `selected` tracks navigation state. Check `scroll_ms_y` for actual clip-view changes as elapsed milliseconds and vertical position in points. A short page can select a destination without moving. The scroll gap needs two distinct position samples.

Treat timings as observations for the issue or PR. Timer callbacks and native position changes cannot establish display frame rate or perceived smoothness. The local watchdog bounds a hung process. Split very large pack sets across runs and keep the same groups for each comparison.
