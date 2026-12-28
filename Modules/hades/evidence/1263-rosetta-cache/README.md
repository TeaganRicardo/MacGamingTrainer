# Hades I fast Rosetta attach (#1263)

> **Historical record:** This describes the retired Python/LLDB build at [the recorded checkout](https://github.com/TeaganRicardo/MacGamingTrainer/tree/01d781bf589d1fc9a7b8df81bb32231f38a47cf1), not the current Direct Swift Worker. The provisioning commands below refer to that checkout; the LLDB toolchain and sidecar are no longer part of the product build.

Any build that includes a module with `lldbPython` bundles the local Apple Silicon debugger when installed. Hades I and Hades II both select it in the standard Connect button; the Hades II measurements are in [its evidence](../../../hades2/evidence/1238-bundled-lldb/README.md). No launcher, environment variable, or checkout path is used at runtime. The build reports whether it bundled LLDB 23.1.7 or used Xcode LLDB. The existing `MGT_HADES_LLDB_PYTHON` override remains available for debugger development.

The debugger uses the normal LLDB attach API with Apple's installed Rosetta debugserver. The local cache patch indexes only a matching cache UUID; the attach-latency patch tries the known libdispatch symbol in its owning image before ordinary symbol resolution. The Hades I bundled worker also disables debugger script discovery. The transport, image loader, and game bootstrap are unchanged.

## Provision once on Apple Silicon

The original local build targeted the owner's Mac. For a new build, target the product minimum instead. Use the upstream LLVM source archive and check its SHA-256 against the [release](https://github.com/llvm/llvm-project/releases/tag/llvmorg-23.1.7) and [native input lock](native_lldb_sources.json). Prepare arm64 dependency prefixes under `$DEPS` named `llvm` (23.1.7), `lldb` (upstream license), `zstd` (1.6.0), `z3` (5.5.0), and `xz` (5.8.5). Use a compatible Python 3.15, CMake, Ninja, and SWIG 4.5.1 with its library path available. `$MGT_REPO`, `$LLVM_SOURCE`, and `$LLDB_BUILD` are absolute paths to the checkout, extracted source root, and a separate build directory.

Before building **any** dependency, open a dedicated Apple Silicon shell with CMake 3.21 or later. Set the following for this shell only:

```bash
export CMAKE_TOOLCHAIN_FILE="$MGT_REPO/Tools/lldb_deployment.cmake"
MACOSX_DEPLOYMENT_TARGET=$(python3.15 -c 'import json, sys; print(json.load(open(sys.argv[1]))["minimumMacOS"])' "$MGT_REPO/app.json")
export MACOSX_DEPLOYMENT_TARGET
```

Use empty build trees and prefixes. Rebuild xz, zstd, z3 and LLVM/Clang from source into `$DEPS`, then build LLDB. Build the shared LLVM and Clang libraries in the same prefix as their matching headers and CMake packages.

Keep both exports during **configure and build**, including the separate [Python-disabled pilot](https://github.com/TeaganRicardo/MacGamingTrainer/blob/710c02096414504efe896ee9bfeff207de6e3801/docs/reference/core/lldb-worker-feasibility.md). A parent `-D` setting alone does not reach independent CMake projects configured at build time. The [toolchain environment variable](https://cmake.org/cmake/help/latest/envvar/CMAKE_TOOLCHAIN_FILE.html) applies to fresh CMake trees without their own toolchain; the deployment environment also covers compiler invocations that honor it. Neither export retargets prebuilt libraries. A cached or explicitly selected toolchain can take precedence, and a build that drops the environment needs its own explicit configuration.

```bash
patchdir="$MGT_REPO/Modules/hades/evidence/1263-rosetta-cache"
patches=("$patchdir/llvm-23.1.7-rosetta-cache.patch" "$patchdir/llvm-23.1.7-attach-latency.patch")
(cd "$LLVM_SOURCE" && git apply --check "${patches[@]}" && git apply "${patches[@]}")

cmake -G Ninja -S "$LLVM_SOURCE/lldb" -B "$LLDB_BUILD" \
  -DCMAKE_BUILD_TYPE=Release \
  -DLLVM_DIR="$DEPS/llvm/lib/cmake/llvm" -DClang_DIR="$DEPS/llvm/lib/cmake/clang" \
  -DCMAKE_PREFIX_PATH="$DEPS/zstd;$DEPS/z3;$DEPS/xz" \
  -DLLVM_LINK_LLVM_DYLIB=ON -DCLANG_LINK_CLANG_DYLIB=ON \
  -DPython3_EXECUTABLE="$(command -v python3.15)" -DLLDB_PYTHON_EXE_RELATIVE_PATH=bin/python \
  -DLLDB_ENABLE_PYTHON=ON -DLLDB_ENABLE_PYTHON_LIMITED_API=ON \
  -DLLDB_ENABLE_DYNAMIC_SCRIPTINTERPRETERS=ON -DLLDB_ENABLE_BOUNDS_SAFETY_RUNTIME=OFF \
  -DLLDB_INCLUDE_TESTS=OFF -DLLDB_ENABLE_LIBEDIT=OFF -DLLDB_ENABLE_CURSES=OFF -DLLDB_ENABLE_LUA=OFF
cmake --build "$LLDB_BUILD" --target lldb lldb-python-scripts lldbPluginScriptInterpreterPython lldb-argdumper
```

Before preparation, check each linked library selected by `Tools/bundled_lldb_runtime.py` (`LIBRARIES`) with `xcrun vtool -arch arm64 -show-build "$image"`. Check the **minos** field against `app.json`, not the linked SDK. A higher minimum requires rebuilding that dependency and its consumers. For the [opt-in native candidate](https://github.com/TeaganRicardo/MacGamingTrainer/blob/710c02096414504efe896ee9bfeff207de6e3801/docs/reference/core/lldb-worker-feasibility.md#retain-one-checked-pilot-for-comparison-1486), verify all four source archives and set the Xcode compiler paths **before configuring any prefix**. Ordinary Python staging does not select that candidate.

Clear the dependency overrides before staging the regular App:

```bash
unset CMAKE_TOOLCHAIN_FILE MACOSX_DEPLOYMENT_TARGET
cd "$MGT_REPO"
python3.15 Tools/bundled_lldb_runtime.py prepare "$LLDB_BUILD" "$DEPS"
./build.sh --all
```

The preparation command installs only relocatable libraries, bindings, and notices in `~/Library/Application Support/MacGamingTrainer/Toolchains/lldb-23.1.7-arm64`. An earlier install named `hades-lldb-23.1.7-arm64` in the same folder can be renamed to that name instead of rebuilt. Later builds reuse that directory. They import and construct the debugger with the staged App's Python before publication. They sign the copied runtime along with the App. No LLVM build or network lookup is added to ordinary CI. To rebuild the toolchain, move the installed directory out of the way and rerun preparation.

## Timing

Measure fresh-process debugger attach and Connect-to-ready separately. The combined experimental App in [#1263](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1263) reported 0.811–0.833 s attach and 1.418–1.715 s to ready; it also tried changes to image loading and bootstrap that are not part of this default.
