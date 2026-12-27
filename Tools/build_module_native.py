"""Build native libraries for isolated macOS fixtures; production uses BuildSupport."""
import shutil
import subprocess
from pathlib import Path

from macho_uuid import MH_DYLIB, macho_slice_uuid

# Core native headers every module library may include, such as the command
# mailbox protocol shared by producer and game-side consumer.
ROOT = Path(__file__).resolve().parents[1]
CORE_NATIVE_INCLUDE = ROOT / 'Native' / 'CommandMailbox'

PROCESS_TIME_WARP_LIBRARY = {
    'source': 'ProcessTimeWarp.c',
    'extraSources': ['vendor/fishhook/fishhook.c'],
    'includeDirectories': ['vendor/fishhook'],
    'frameworks': ['QuartzCore'],
    'filename': 'libMGTTimeWarp.dylib',
    'license': {
        'source': 'vendor/fishhook/LICENSE',
        'destination': 'LICENSE.fishhook',
    },
}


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
    module, staging = Path(module), Path(staging)
    target_dir = Path(output_dir) if output_dir is not None else (module / 'native')
    libraries = manifest.get('nativeLibraries', [])
    native_includes = [f'-I{CORE_NATIVE_INCLUDE}']
    if libraries and manifest.get('buildRequirements', {}).get('processTimeWarp', False):
        if process_time_warp_helper is None:
            raise ValueError('Build the packaged Process Time Warp helper before its native consumers.')
        architecture = manifest['supportedBuild']['architecture']
        uuid_hex = macho_slice_uuid(
            process_time_warp_helper, architecture=architecture, require_filetype=MH_DYLIB, dashed=False,
        )
        uuid_bytes = ', '.join(f'0x{byte:02x}' for byte in bytes.fromhex(uuid_hex))
        generated = staging / f'{module.name}-native-include'
        generated.mkdir(parents=True, exist_ok=True)
        (generated / 'ProcessTimeWarpIdentity.h').write_text(
            f'#define MGT_PROCESS_TIME_WARP_UUID_BYTES {uuid_bytes}\n', encoding='ascii',
        )
        native_includes.append(f'-I{generated}')
    for library in libraries:
        sources = [module / library['source'], *(module / item for item in library.get('extraSources', ()))]
        for src in sources:
            if not src.is_file():
                raise FileNotFoundError(f'Missing native source: {src}')
        license_spec = library.get('license')
        if license_spec is not None and not (module / license_spec['source']).is_file():
            raise FileNotFoundError(f"Missing native license: {module / license_spec['source']}")
        include_args = [f'-I{module / item}' for item in library.get('includeDirectories', ())]
        include_args.extend(native_includes)
        framework_args = [arg for fw in library.get('frameworks', ()) for arg in ('-framework', fw)]
        destination = target_dir / library['filename']
        destination.parent.mkdir(parents=True, exist_ok=True)
        binaries = []
        for architecture in library.get('architectures') or architectures:
            binary = staging / f"{module.name}-{library['filename']}.{architecture}"
            subprocess.run([
                clang, '-dynamiclib', '-install_name', f"@rpath/{library['filename']}",
                '-isysroot', sdk, '-arch', architecture,
                f'-mmacosx-version-min={minimum_macos}', '-std=c11', '-Wall', '-Wextra',
                '-Os', '-fvisibility=hidden', *include_args, *map(str, sources),
                *framework_args, '-o', str(binary),
            ], check=True)
            binaries.append(binary)
        if len(binaries) == 1:
            shutil.copy2(binaries[0], destination)
        else:
            subprocess.run(['xcrun', 'lipo', '-create', *map(str, binaries), '-output', str(destination)], check=True)
        if license_spec is not None:
            shutil.copy2(module / license_spec['source'], target_dir / license_spec['destination'])
        if defer_signing:
            print(destination)
        else:
            subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', str(destination)], check=True)
            subprocess.run(['codesign', '--verify', '--strict', str(destination)], check=True)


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
    build_libraries(
        {'nativeLibraries': [PROCESS_TIME_WARP_LIBRARY]},
        time_warp_root,
        staging,
        clang=clang,
        sdk=sdk,
        architectures=architectures,
        minimum_macos=minimum_macos,
        output_dir=output_dir,
        defer_signing=defer_signing,
    )
    return True
