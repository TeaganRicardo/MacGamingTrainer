# Optional Rosetta shared-cache lookup for Hades I (#1263)

The default Hades I worker still uses Xcode LLDB and the 4 KiB memory cache setting from #1262. Hades II is unchanged. This is an opt-in source preview for the owner's current Mac, not a new required toolchain.

## What to build

[llvm-23.1.7-rosetta-cache.patch](llvm-23.1.7-rosetta-cache.patch) is the shared-cache portion of the local diagnostic against LLVM 23.1.7. When the standard local Rosetta debugger reports a cache UUID without a path, LLDB may look for the locally installed Rosetta cache and use it only after its existing cache indexer verifies that UUID. Remote targets and explicitly reported paths retain their ordinary handling. No alternate game loader, bootstrap modifications, runtime-library binaries, or special entitlement changes are included.

Apply the patch from the LLVM source root using git apply (first with --check) and build LLDB with its standard Python bindings; use the same Python executable/ABI configured for those bindings. Verify the source archive against the digest on the [LLVM release](https://github.com/llvm/llvm-project/releases/tag/llvmorg-23.1.7). Use your own trusted local build and install the LLDB module into that interpreter's normal site-packages. Verify that the interpreter can import lldb and create/destroy an SBDebugger before running the App. A binding import failure is reported as a debugger error; there is no silent change of toolchain in an already-started worker.

## Select the preview

Set MGT_HADES_LLDB_PYTHON to the absolute path of that local interpreter in the App's launch environment. Launch the App's executable from that environment. Leave it unset to use Xcode LLDB as usual. The selection is read once when a Hades I debugger worker is started, and does not affect Hades II or warm mailbox reconnect.

## Evidence boundaries

The combined diagnostic in [#1263](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1263) included additional symbol and expression changes and recorded successful 1.4–1.7 s live Connects. The numbers are not attributed to this cache-only PR. The current-Mac stock comparison was about 27.2 s to ready. First-reply crashes are tracked separately in #1267. Compare cache hit and cold attach to the 4 KiB baseline on the same host and keep Connect-to-ready separate from the debugger-only timing. Continue to treat a lost reply as unknown.
