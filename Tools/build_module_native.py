"""Exercise the product's native packaging tool on isolated macOS fixtures."""
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def _build_native(manifest, module, staging, *, clang, sdk, architectures, minimum_macos,
                  output_dir, defer_signing, extra):
    # Preserve fixture-specific declarations while sharing source inventory,
    # architecture selection, install names, signing and output staging.
    with tempfile.TemporaryDirectory(prefix="mgt-native-declarations-") as temporary:
        declaration = Path(temporary) / "module.json"
        declaration.write_text(json.dumps(manifest), encoding="utf-8")
        command = ["bash", ROOT / "Tools/BuildSupport/run.sh", "build-native", declaration,
                   Path(module).resolve(), Path(staging).resolve(), "--clang", clang, "--sdk", sdk,
                   "--minimum-macos", minimum_macos, "--architectures", *architectures, *extra]
        if output_dir is not None:
            command.extend(["--output-dir", Path(output_dir).resolve()])
        if defer_signing:
            command.append("--defer-signing")
        subprocess.run(command, cwd=ROOT, check=True)


def build_libraries(
    manifest,
    module,
    staging,
    *,
    clang,
    sdk,
    architectures,
    minimum_macos,
    output_dir=None,
    defer_signing=False,
    process_time_warp_helper=None,
):
    if not manifest.get("nativeLibraries"):
        return
    extra = []
    if process_time_warp_helper is not None:
        extra = ["--process-time-warp-helper", Path(process_time_warp_helper).resolve()]
    _build_native(manifest, module, staging, clang=clang, sdk=sdk, architectures=architectures,
                  minimum_macos=minimum_macos, output_dir=output_dir, defer_signing=defer_signing, extra=extra)


def process_time_warp_architectures(manifest):
    architectures = []
    for module in manifest.get('modules', [manifest]):
        if not module.get('buildRequirements', {}).get('processTimeWarp', False):
            continue
        architecture = module.get('supportedBuild', {}).get('architecture')
        if architecture not in ('arm64', 'x86_64'):
            raise ValueError('Process Time Warp requires a supported target architecture.')
        if architecture not in architectures:
            architectures.append(architecture)
    return architectures


def build_process_time_warp(
    manifest,
    time_warp_root,
    staging,
    *,
    output_dir,
    clang,
    sdk,
    minimum_macos,
    defer_signing=False,
):
    if not manifest.get('buildRequirements', {}).get('processTimeWarp', False):
        return False
    architectures = process_time_warp_architectures(manifest)
    if not architectures:
        raise ValueError('Process Time Warp has no selected target architecture.')
    _build_native(manifest, time_warp_root, staging, clang=clang, sdk=sdk, architectures=architectures,
                  minimum_macos=minimum_macos, output_dir=output_dir, defer_signing=defer_signing,
                  extra=["--process-time-warp"])
    return True
