#!/usr/bin/env python3
import argparse
import json
import os
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parent
ROOT = TOOLS_DIR.parent
BACKEND = ROOT / 'Backend'
sys.path.insert(0, str(TOOLS_DIR))
sys.path.insert(0, str(BACKEND))

from build_inputs import runtime_source_files
from build_module_native import process_time_warp_architectures
from headless_worker import WorkerSession
from manifest_contract import ManifestError
from module_inventory import ModuleInventoryError
from package_app import MANIFEST_CONTRACT_RUNTIME, MANIFEST_CONTRACT_SOURCE, verify_python_runtime_metadata
from product_support import load_selection
from startup_bytecode import verify_startup_bytecode

HOST_RESOURCE_ROOTS = {
    'ACTIVE_GAME_ID', 'GAME_MODULES.json', 'Assets.car', 'AppIcon.icns',
    'Backend', 'Python', 'Modules', 'en.lproj', 'zh-CN.lproj',
}

PYTHON_RUNTIME_PATH = re.compile(
    r'(?:^|/)(?:libpython[^/]*|python(?:[23]\d*(?:\.\d+)*)?(?:\.framework|\.zip)?)(?=/|$)', re.I,
)
PYTHON_FILE_SUFFIXES = {'.py', '.pyc', '.pyo', '.pyw', '.pyz', '.pyzw'}
LLDB_RUNTIME_PATH = re.compile(
    r'(?:^|/)(?:liblldb[\w.+-]*\.(?:dylib|a|so(?:\.\d+)*|dll)'
    r'|(?:lldb|lldbrpc|debuggerlldbservice)\.framework'
    r'|_lldb(?:\.cpython-[a-z0-9]+-darwin|\.abi3)?\.so'
    r'|lldb(?:\.py[co]?|-(?:argdumper|dap|mcp|mi|rpc-server|server|vscode))?'
    r'|debugserver)(?=/|$)', re.I,
)
MACHO_THIN = frozenset(bytes.fromhex(magic) for magic in ('feedface', 'cefaedfe', 'feedfacf', 'cffaedfe'))
MACHO_FAT = {
    bytes.fromhex(magic): (byte_order, arch_size) for magic, byte_order, arch_size in (
        ('cafebabe', 'big', 20), ('bebafeca', 'little', 20),
        ('cafebabf', 'big', 32), ('bfbafeca', 'little', 32),
    )
}
OTOOL_LINK = re.compile(
    r'\t(.+) \(compatibility version \d+(?:\.\d+)*, current version \d+(?:\.\d+)*(?:, [^()]*)?\)',
)


def expected_app_path(game_id, dist_dir, *, swift_worker=None, require_python_free=False, require_lldb_free=False):
    manifest = load_selection(game_id, swift_worker=swift_worker)
    if require_python_free and manifest.python_ids:
        consumers = ', '.join(manifest.python_ids)
        raise ValueError(f'{game_id} still requires Python for: {consumers}')
    if require_lldb_free:
        consumers = ', '.join(module.id for module in manifest.modules if module.requirements.lldb_python)
        if consumers:
            raise ValueError(f'{game_id} still requires LLDB for: {consumers}')
    return Path(dist_dir).resolve() / f'{manifest.app.display_name}.app', manifest


def verify_python_runtime(resources, manifest):
    source_path = ROOT / 'Tools/python_runtime.json'
    runtime_root = resources / 'Python'
    metadata_path = runtime_root / 'runtime.json'
    if runtime_root.is_symlink() or not metadata_path.is_file() or metadata_path.is_symlink():
        raise ValueError(f'Python runtime metadata is missing or unsafe: {metadata_path}')
    source = json.loads(source_path.read_text(encoding='utf-8'))
    packaged = json.loads(metadata_path.read_text(encoding='utf-8'))
    architectures = list(manifest.architectures)
    try:
        verify_python_runtime_metadata(source, packaged, expected_architectures=architectures)
    except ValueError as error:
        raise ValueError(f'Python runtime metadata differs from pinned build input: {metadata_path}: {error}') from error
    for arch in architectures:
        executable = runtime_root / arch / 'bin/python3'
        if not executable.is_file():
            raise ValueError(f'Python runtime interpreter is missing or unsafe: {executable}')
        try:
            executable.resolve().relative_to(runtime_root.resolve())
        except ValueError as error:
            raise ValueError(f'Python runtime interpreter escapes package: {executable}') from error
        if executable.stat().st_mode & 0o111 == 0:
            raise ValueError(f'Python runtime interpreter is not executable: {executable}')
    return source['version']



def _lua52_executable():
    override = os.environ.get('MGT_LUA52')
    candidates = [Path(override).expanduser()] if override else []
    if not override:
        found = shutil.which('lua5.2')
        if found:
            candidates.append(Path(found))
        candidates.extend((
            Path('/opt/homebrew/opt/lua@5.2/bin/lua5.2'),
            Path('/usr/local/opt/lua@5.2/bin/lua5.2'),
            Path('/usr/local/bin/lua5.2'),
            Path('/usr/bin/lua5.2'),
        ))
    for candidate in candidates:
        if not candidate.is_file() or not os.access(candidate, os.X_OK):
            continue
        try:
            version = subprocess.run(
                [str(candidate), '-e', 'io.write(_VERSION)'],
                check=True, capture_output=True, text=True,
            ).stdout.strip()
        except (OSError, subprocess.CalledProcessError):
            continue
        if version == 'Lua 5.2':
            return str(candidate)
    if override:
        raise ValueError(f'MGT_LUA52 must point to an executable Lua 5.2 interpreter: {override}')
    raise ValueError('Lua 5.2 is required to verify shipped resident runtime syntax; install it or set MGT_LUA52.')


def _verify_lua_syntax(path):
    interpreter = _lua52_executable()
    command = 'local f,e=loadfile(arg[1]); if not f then error(e) end'
    try:
        subprocess.run(
            [interpreter, '-', str(path)], input=command,
            check=True, capture_output=True, text=True,
        )
    except (OSError, subprocess.CalledProcessError) as error:
        detail = (getattr(error, 'stderr', None) or getattr(error, 'stdout', None) or str(error)).strip()
        raise ValueError(f'Shipped runtime Lua failed Lua 5.2 syntax verification: {path}\n{detail}') from error


def _verify_native_library_architectures(path, architectures):
    expected = tuple(architectures)
    if not expected:
        raise ValueError(f'Native library has no declared target architectures: {path}')
    for architecture in expected:
        try:
            subprocess.run(
                ['xcrun', 'lipo', str(path), '-verify_arch', architecture],
                check=True, capture_output=True, text=True,
            )
        except (OSError, subprocess.CalledProcessError) as error:
            detail = (getattr(error, 'stderr', None) or getattr(error, 'stdout', None) or str(error)).strip()
            raise ValueError(
                f'Native library failed target-slice verification for {architecture}: {path}\n{detail}'
            ) from error


def _packaged_backend(module, module_dir):
    """The App keeps the backend package where the source module keeps it."""
    return module_dir / Path(module.backend_source_directory).relative_to(module.module_directory)


def _verify_module_files(module, module_dir, caches):
    packaged_backend = _packaged_backend(module, module_dir)
    package = packaged_backend.relative_to(module_dir).as_posix()
    expected = {'module.json', *(f'{package}/{relative}' for relative in module.backend_files)}
    expected.update(f'native/{library.filename}' for library in module.native_libraries)
    expected.update(resource.destination for resource in module.app_resources)
    expected.update(cache.relative_to(module_dir).as_posix() for cache in caches if cache.is_relative_to(module_dir))
    actual = set()
    for item in module_dir.rglob('*'):
        if item.is_symlink():
            raise ValueError(f'Unexpected packaged module path: {item}')
        if item.is_file():
            actual.add(item.relative_to(module_dir).as_posix())
            if stat.S_IMODE(item.stat().st_mode) != 0o644:
                raise ValueError(f'{module.id}: packaged module file mode must be 0644: {item}')
    if actual != expected:
        raise ValueError(
            f'{module.id}: packaged module files differ from the runtime plan '
            f'(missing: {sorted(expected - actual)}, extra: {sorted(actual - expected)})'
        )

    source_root = ROOT / module.backend_source_directory
    if source_root.is_symlink() or not source_root.is_dir():
        raise ValueError(f'{module.id}: backend source directory is missing or unsafe: {source_root}')
    for relative in module.backend_files:
        relative_path = Path(relative)
        source = source_root / relative_path
        packaged = packaged_backend / relative_path
        if (
            source.is_symlink()
            or not source.is_file()
            or packaged.is_symlink()
            or not packaged.is_file()
            or source.read_bytes() != packaged.read_bytes()
        ):
            raise ValueError(f'{module.id}: packaged backend file differs from source: {packaged}')

    source_directories = {Path('.')}
    for relative in module.backend_files:
        source_directories.update(Path(relative).parents)
    for relative in source_directories:
        source = source_root if relative == Path('.') else source_root / relative
        packaged = packaged_backend if relative == Path('.') else packaged_backend / relative
        if source.is_symlink() or not source.is_dir() or packaged.is_symlink() or not packaged.is_dir():
            raise ValueError(f'{module.id}: packaged backend directory is missing or unsafe: {packaged}')
        if stat.S_IMODE(source.stat().st_mode) != stat.S_IMODE(packaged.stat().st_mode):
            raise ValueError(f'{module.id}: packaged backend directory mode differs from source: {packaged}')


def _verify_shipped_runtime(module, module_dir):
    lua_scripts = getattr(getattr(module, 'requirements', None), 'lua_scripts', ())
    resources = {resource.destination: resource.source for resource in getattr(module, 'app_resources', ())}
    for relative in lua_scripts:
        packaged = _packaged_backend(module, module_dir) / relative
        resource_source = resources.get(packaged.relative_to(module_dir).as_posix())
        source = ROOT / resource_source if resource_source is not None else ROOT / module.backend_source_directory / relative
        if (source.is_symlink() or not source.is_file() or packaged.is_symlink()
                or not packaged.is_file() or packaged.read_bytes() != source.read_bytes()):
            raise ValueError(f'Packaged resident Lua is missing, unsafe, or differs from source: {packaged}')
        _verify_lua_syntax(packaged)


def version_components(version):
    return tuple(map(int, (version.split('.') + ['0', '0'])[:3]))


def macos_build_version(executable, architecture):
    """Read the deployment target and SDK from one linked Mach-O slice."""
    metadata = subprocess.run(
        ['xcrun', 'vtool', '-arch', architecture, '-show-build', str(executable)],
        check=True, capture_output=True, text=True,
    ).stdout
    version = re.search(
        r'(?m)^\s*cmd LC_BUILD_VERSION\s*\n\s*cmdsize \d+\s*\n\s*platform MACOS\s*\n'
        r'\s*minos ([\d.]+)\s*\n\s*sdk ([\d.]+)\s*$',
        metadata,
    )
    if version is None:
        raise ValueError(f'Missing macOS build version in {executable} ({architecture})')
    return version.groups()


def _verify_executable_build_version(executable, manifest, linked_sdk, label='Main executable'):
    """Check the Mach-O the user gets, not the compiler's requested SDK."""
    expected_minimum = manifest.minimum_macos
    for architecture in manifest.architectures:
        minimum, sdk = macos_build_version(executable, architecture)
        if version_components(minimum) != version_components(expected_minimum):
            raise ValueError(f'{label} ({architecture}) minimum macOS is {minimum}; expected {expected_minimum}')
        if version_components(sdk) != version_components(linked_sdk):
            raise ValueError(f'{label} ({architecture}) linked SDK is {sdk}; expected {linked_sdk}')
        print(f'{label} ({architecture}): minimum macOS {minimum}, linked SDK {sdk}')


def _verify_worker_signature(worker, manifest, module):
    result = subprocess.run(['codesign', '--verify', '--strict', '--all-architectures', str(worker)],
                            capture_output=True, text=True)
    if result.returncode:
        raise ValueError(f'Swift worker failed signature verification: {worker}\n{result.stderr.strip()}')
    identifier = f'Identifier={manifest.app.bundle_identifier}.{worker.name}'
    relative = module.requirements.entitlements
    expected = plistlib.loads((ROOT / relative).read_bytes()) if relative else {}
    for arch in manifest.architectures:
        details = subprocess.run(
            ['codesign', '--display', '--verbose=2', '--architecture', arch, '--entitlements', '-', '--xml', str(worker)],
            capture_output=True, check=True,
        )
        if identifier.encode() not in details.stderr.splitlines():
            raise ValueError(f'Swift worker signing identity mismatch ({arch}): {worker}')
        actual = plistlib.loads(details.stdout) if details.stdout.strip() else {}
        if actual != expected:
            raise ValueError(f'Swift worker entitlements mismatch ({arch}): {worker}')


def _verify_no_python_payload(app):
    # A signed bundle can still have nested resources outside the backend inventory.
    for path in app.rglob('*'):
        relative = path.relative_to(app)
        if relative.suffix.lower() in PYTHON_FILE_SUFFIXES or PYTHON_RUNTIME_PATH.search(relative.as_posix()):
            raise ValueError(f'Unexpected Python payload in Swift-only App: {relative}')


def _verify_no_lldb_payload(app):
    for path in app.rglob('*'):
        relative = path.relative_to(app)
        if LLDB_RUNTIME_PATH.search(relative.as_posix()):
            raise ValueError(f'Unexpected LLDB payload in App: {relative}')


def _macho_shape(binary):
    with binary.open('rb') as stream:
        prefix = stream.read(8)
        magic = prefix[:4]
        if magic in MACHO_THIN:
            return False, 1
        if magic in MACHO_FAT:
            byte_order, arch_size = MACHO_FAT[magic]
            count = int.from_bytes(prefix[4:], byte_order)
            if len(prefix) != 8 or not 0 < count <= (os.fstat(stream.fileno()).st_size - 8) // arch_size:
                raise ValueError(f'Invalid Mach-O architecture table: {binary}')
            return True, count
    return None


def _verify_runtime_linkage(binary, *, shape, forbidden_linkage):
    # Inspect every slice in the submitted Mach-O, not the builder's libraries or PATH.
    result = subprocess.run(
        ['xcrun', 'otool', '-arch', 'all', '-L', str(binary)],
        check=True, capture_output=True, text=True,
    )
    fat, count = shape
    arch_header = re.compile(re.escape(str(binary)) + r' \(architecture ([\w.+-]+)\):')
    architectures = set()
    if result.stderr.strip():
        raise ValueError(f'Cannot inspect Mach-O linkage: {binary}: {result.stderr.strip()}')
    for line in result.stdout.splitlines():
        if fat:
            header = arch_header.fullmatch(line)
            architecture = header[1] if header else None
        else:
            architecture = 'thin' if line == f'{binary}:' else None
        if architecture is not None and architecture not in architectures:
            architectures.add(architecture)
            continue
        dependency = OTOOL_LINK.fullmatch(line)
        if not architectures or not dependency:
            raise ValueError(f'Unexpected Mach-O linkage output: {binary}: {line}')
        library = dependency[1]
        for name, pattern in forbidden_linkage:
            if pattern.search(library):
                raise ValueError(f'Unexpected {name} linkage in App: {binary}: {library}')
    if len(architectures) != count:
        raise ValueError(f'Incomplete Mach-O linkage output: {binary}: expected {count} architecture sections')


def _verify_app_linkage(app, expected_images, forbidden_linkage):
    def fail_walk(error):
        raise error

    remaining = set(expected_images)
    for directory, subdirectories, filenames in os.walk(app, followlinks=False, onerror=fail_walk):
        subdirectories.sort()
        for filename in sorted(filenames):
            binary = Path(directory) / filename
            if not stat.S_ISREG(binary.lstat().st_mode):
                continue
            shape = _macho_shape(binary)
            if shape is not None:
                _verify_runtime_linkage(binary, shape=shape, forbidden_linkage=forbidden_linkage)
                remaining.discard(binary)
    if remaining:
        raise ValueError(f'Expected regular Mach-O file(s): {sorted(map(str, remaining))}')


def _verify_swift_workers(contents, manifest, linked_sdk):
    helpers = contents / 'Helpers'
    if helpers.is_symlink() or (helpers.exists() and not helpers.is_dir()):
        raise ValueError(f'Unsafe packaged helper directory: {helpers}')
    actual = set(helpers.iterdir()) if helpers.is_dir() else set()
    expected = {helpers / f'{module.id}-worker': module for module in manifest.modules
                if module.id in manifest.swift_ids}
    if actual != expected.keys():
        raise ValueError(f'Packaged Swift workers differ from selection '
                         f'(missing: {sorted(expected.keys() - actual)}, extra: {sorted(actual - expected.keys())})')
    for worker, module in expected.items():
        if worker.is_symlink() or not worker.is_file() or not os.access(worker, os.X_OK):
            raise ValueError(f'Expected an executable Swift worker: {worker}')
        _verify_native_library_architectures(worker, manifest.architectures)
        _verify_worker_signature(worker, manifest, module)
        if linked_sdk is not None:
            _verify_executable_build_version(worker, manifest, linked_sdk, worker.name)
    return tuple(expected)


def _verify_swift_only_host_layout(app, executable):
    # Python is staged only in Resources/Python. A Swift-only selection has
    # no dependency directory or second executable beside the Host.
    contents = app / 'Contents'
    for directory, allowed in (
        (app, {'Contents'}),
        (contents, {'Info.plist', 'MacOS', 'Resources', 'Helpers', '_CodeSignature'}),
        (executable.parent, {executable.name}),
    ):
        if directory.is_symlink() or not directory.is_dir():
            raise ValueError(f'Unexpected Swift-only App directory: {directory}')
        extra = sorted(path.name for path in directory.iterdir() if path.name not in allowed)
        if extra:
            raise ValueError(f'Unexpected Swift-only App paths in {directory}: {extra}')


def _verify_python_backend(resources, manifest):
    if not manifest.python_ids:
        python = resources / 'Python'
        if python.exists() or python.is_symlink():
            raise ValueError(f'Unexpected Python payload in Swift-only App: {python}')
        # A shared native library still lives under Backend/core/native even
        # when no selected module ships a Python adapter.
        backend = resources / 'Backend'
        allowed = set()
        if any(module.requirements.process_time_warp for module in manifest.modules):
            allowed = {'core', 'core/native', 'core/native/libMGTTimeWarp.dylib', 'core/native/LICENSE.fishhook'}
        if backend.is_symlink() or (backend.exists() and (not allowed or not backend.is_dir())):
            raise ValueError(f'Unexpected Python payload in Swift-only App: {backend}')
        for path in backend.rglob('*'):
            if path.is_symlink() or path.relative_to(backend).as_posix() not in allowed:
                raise ValueError(f'Unexpected Python payload in Swift-only App: {path}')
        return set()
    contract = resources / MANIFEST_CONTRACT_RUNTIME
    if (contract.is_symlink() or not contract.is_file()
            or contract.read_bytes() != (ROOT / MANIFEST_CONTRACT_SOURCE).read_bytes()):
        raise ValueError(f'Packaged manifest contract is missing or differs from source: {contract}')
    version = verify_python_runtime(resources, manifest)
    layout = resources / 'Backend/MODULE_LAYOUT'
    if layout.is_symlink() or not layout.is_file() or layout.read_bytes() != b'packaged\n':
        raise ValueError(f'Invalid packaged module layout: {layout}')
    # This directory is only the manifest-driven namespace resolver. Reject
    # legacy packages even when no matching source module still exists.
    games = resources / 'Backend/games'
    if games.is_symlink() or not games.is_dir() or {entry.name for entry in games.iterdir()} != {'__init__.py'}:
        raise ValueError(f'Unexpected packaged game backend paths: {games}')
    resolver = games / '__init__.py'
    if (resolver.is_symlink() or not resolver.is_file()
            or resolver.read_bytes() != (ROOT / 'Backend/games/__init__.py').read_bytes()):
        raise ValueError(f'Packaged game backend resolver differs from source: {resolver}')
    backend_sources = {
        path.relative_to(ROOT.resolve()) for path in runtime_source_files(ROOT, ROOT / 'Backend/core')
        if path.suffix == '.py'
    }
    backend_sources.add(Path(MANIFEST_CONTRACT_RUNTIME))
    if any(module.requirements.lldb_python for module in manifest.modules):
        source = ROOT / 'Backend/debugger'
        packaged = resources / 'Backend/debugger'
        expected = {path.relative_to(source.resolve()): path for path in runtime_source_files(ROOT, source)
                    if path.suffix == '.py'}
        actual = {path.relative_to(packaged): path for path in packaged.rglob('*.py')}
        if packaged.is_symlink() or not expected or actual.keys() != expected.keys():
            raise ValueError(f'Packaged debugger backend is missing or differs from source: {packaged}')
        for relative, path in actual.items():
            if path.is_symlink() or path.read_bytes() != expected[relative].read_bytes():
                raise ValueError(f'Packaged debugger backend differs from source: {path}')
        backend_sources.update(Path("Backend/debugger") / relative for relative in expected)
    for module in manifest.modules:
        package = _packaged_backend(module, Path("Modules") / module.id)
        backend_sources.update(package / relative for relative in module.backend_files)
    return verify_startup_bytecode(resources, version, manifest.architectures, backend_sources)


def verify_module_build(game_id, dist_dir, *, linked_sdk=None, swift_worker=None,
                        require_python_free=False, require_lldb_free=False):
    app, manifest = expected_app_path(
        game_id, dist_dir, swift_worker=swift_worker, require_python_free=require_python_free,
        require_lldb_free=require_lldb_free,
    )
    forbidden_linkage = tuple((name, pattern) for name, pattern, required in (
        ('Python', PYTHON_RUNTIME_PATH, require_python_free),
        ('LLDB', LLDB_RUNTIME_PATH, require_lldb_free),
    ) if required)
    if app.is_symlink() or not app.is_dir():
        raise ValueError(f'Expected built app is missing or not a real app directory: {app}')
    contents = app / 'Contents'
    resources = contents / 'Resources'
    info_path = contents / 'Info.plist'
    game_marker = resources / 'ACTIVE_GAME_ID'
    modules_dir = resources / 'Modules'
    if not info_path.is_file() or not game_marker.is_file():
        raise ValueError(f'Expected app is missing selected module/build metadata: {app}')
    with info_path.open('rb') as stream:
        info = plistlib.load(stream)
    for key, expected in {
        'CFBundleIdentifier': manifest.app.bundle_identifier,
        'CFBundleName': manifest.app.display_name,
        'CFBundleDisplayName': manifest.app.display_name,
        'CFBundleExecutable': manifest.app.executable,
    }.items():
        if info.get(key) != expected:
            raise ValueError(f'{key} mismatch in {info_path}')
    executable = contents / 'MacOS' / manifest.app.executable
    if not executable.is_file() or executable.is_symlink():
        raise ValueError(f'Expected packaged executable is missing or unsafe: {executable}')
    if not manifest.python_ids:
        _verify_swift_only_host_layout(app, executable)
    if require_python_free:
        _verify_no_python_payload(app)
    if require_lldb_free:
        _verify_no_lldb_payload(app)
    if linked_sdk is not None:
        _verify_executable_build_version(executable, manifest, linked_sdk)
    if game_marker.read_text(encoding='utf-8').strip() != manifest.selection_id:
        raise ValueError(f'Selected module marker mismatch in {game_marker}')
    if modules_dir.is_symlink() or not modules_dir.is_dir():
        raise ValueError(f'Packaged module root is missing or unsafe: {modules_dir}')
    expected_paths = {modules_dir / module.id / 'module.json' for module in manifest.modules}
    if set(modules_dir.glob('*/module.json')) != expected_paths:
        raise ValueError(f'Expected exactly the selected module manifests in {app}')
    for module in manifest.modules:
        packaged = modules_dir / module.id / 'module.json'
        if packaged.is_symlink() or packaged.read_bytes() != module.runtime.source_path.read_bytes():
            raise ValueError(f'Packaged module differs from source: {packaged}')
    marker = resources / 'GAME_MODULES.json'
    if manifest.product and (not marker.is_file() or json.loads(marker.read_text()) != list(manifest.ids)):
        raise ValueError(f'Packaged module set differs from product: {marker}')
    expected_images = [executable, *_verify_swift_workers(contents, manifest, linked_sdk)]
    caches = _verify_python_backend(resources, manifest)
    time_warp_native = resources / 'Backend/core/native'
    if any(module.requirements.process_time_warp for module in manifest.modules):
        helper = time_warp_native / 'libMGTTimeWarp.dylib'
        license_path = time_warp_native / 'LICENSE.fishhook'
        expected_license = ROOT / 'Native/ProcessTimeWarp/vendor/fishhook/LICENSE'
        if (
            time_warp_native.is_symlink()
            or not helper.is_file()
            or helper.is_symlink()
            or not license_path.is_file()
            or license_path.is_symlink()
            or license_path.read_bytes() != expected_license.read_bytes()
        ):
            raise ValueError(f'Packaged Process Time Warp helper is missing or unsafe: {time_warp_native}')
        expected_arches = process_time_warp_architectures(manifest.normalized())
        # cctools consumes the entire -verify_arch tail; LLVM consumes one arch.
        # A leading input and one required slice per call work with both parsers.
        for architecture in expected_arches:
            try:
                subprocess.run(['xcrun', 'lipo', str(helper), '-verify_arch', architecture],
                               check=True, capture_output=True, text=True)
            except subprocess.CalledProcessError as error:
                detail = (error.stderr or error.stdout or str(error)).strip()
                raise ValueError(
                    f'Process Time Warp helper failed target-slice verification for {architecture}: {helper}\n{detail}'
                ) from error
        expected_images.append(helper)
    elif any((time_warp_native / name).exists() or (time_warp_native / name).is_symlink()
             for name in ('libMGTTimeWarp.dylib', 'LICENSE.fishhook')):
        raise ValueError(f'Unrequested Process Time Warp artifacts were packaged: {time_warp_native}')
    for module in manifest.modules:
        module_dir = modules_dir / module.id
        _verify_shipped_runtime(module, module_dir)
        _verify_module_files(module, module_dir, caches)
        supported_architecture = module.raw.get('supportedBuild', {}).get('architecture')
        for library in module.native_libraries:
            native = module_dir / 'native' / library.filename
            if not native.is_file() or native.is_symlink():
                raise ValueError(f'Declared module native library is missing or unsafe: {native}')
            architectures = library.architectures or ((supported_architecture,) if supported_architecture else ())
            _verify_native_library_architectures(native, architectures)
            expected_images.append(native)
        for resource in module.app_resources:
            packaged = module_dir / resource.destination
            expected_source = ROOT / resource.source
            if not packaged.is_file() or packaged.is_symlink() or packaged.read_bytes() != expected_source.read_bytes():
                raise ValueError(f'Declared module app resource is missing or differs from source: {packaged}')
    actual_module_dirs = {entry.name for entry in modules_dir.iterdir()}
    if actual_module_dirs != {module.id for module in manifest.modules}:
        raise ValueError(f'Packaged module directories differ from selection: {sorted(actual_module_dirs)}')
    # Check the artifact itself, without loading unselected source manifests.
    # Any legacy flat resource root is an unexpected output.
    unexpected_roots = {entry.name for entry in resources.iterdir()} - HOST_RESOURCE_ROOTS
    if unexpected_roots:
        raise ValueError(f'Unexpected packaged resource roots: {sorted(unexpected_roots)}')
    if forbidden_linkage:
        _verify_app_linkage(app, expected_images, forbidden_linkage)
    return app


def write_archive(app, archive):
    """Write the App to the ZIP that users download."""
    subprocess.run(['ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', str(app), str(archive)], check=True)


def _probe_local_workers(app, selection, *, swift_only=False):
    """Run only hello, from a trusted local build, never from the source checkout."""
    resources = app / 'Contents/Resources'
    server = resources / 'Backend/core/server.py'
    for module in selection.modules:
        if swift_only and module.id not in selection.swift_ids:
            continue
        manifest = resources / 'Modules' / module.id / 'module.json'
        # The Swift worker has one executable. Its slices were checked
        # statically; hello exercises only the slice chosen by the local OS.
        architectures = (None,) if module.id in selection.swift_ids else selection.architectures
        for architecture in architectures:
            if architecture is None:
                argv = [app / 'Contents/Helpers' / f'{module.id}-worker', manifest, '--game', module.id]
                label = 'Swift, local slice'
            else:
                python = resources / 'Python' / architecture / 'bin/python3'
                argv = [python, '-I', '-B', '-u', server, '--game', module.id]
                label = architecture
            try:
                with tempfile.TemporaryDirectory(prefix='mgt-hello-') as home, WorkerSession(
                    argv, home=Path(home), manifest=manifest,
                ) as worker:
                    reply = worker.send({'id': 'hello', 'command': 'hello'})
                    result = reply.get('result', {})
                    game = result.get('game')
                    host = result.get('hostProtocolVersion')
                    if (not reply['ok'] or type(host) is not int or host != worker.identity['protocolVersion']
                            or game != module.runtime.public_metadata() or type(game['protocolVersion']) is not int):
                        raise ValueError('hello did not identify the selected module and protocol')
            except (OSError, RuntimeError, ValueError) as error:
                raise ValueError(f'{module.id} ({label}): extracted worker failed: {error}') from error
            print(f'{module.id} ({label}): extracted worker hello and shutdown verified')


def verify_archive(game_id, archive, *, linked_sdk=None, probe_local_workers=False,
                   probe_local_swift_workers=False, swift_worker=None,
                   require_python_free=False, require_lldb_free=False):
    """Verify the App that a fresh extraction of the delivered ZIP yields."""
    with tempfile.TemporaryDirectory(prefix='mgt-delivered-') as extraction:
        subprocess.run(['ditto', '-x', '-k', str(archive), extraction], check=True)
        app = verify_module_build(game_id, extraction, linked_sdk=linked_sdk, swift_worker=swift_worker,
                                  require_python_free=require_python_free, require_lldb_free=require_lldb_free)
        signature = subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)],
                                   capture_output=True, text=True)
        if signature.returncode:
            raise ValueError(f'Delivered App failed strict signature verification: {archive}\n'
                             f'{signature.stderr.strip()}')
        if probe_local_workers or probe_local_swift_workers:
            selection = load_selection(game_id, swift_worker=swift_worker)
            _probe_local_workers(app, selection, swift_only=probe_local_swift_workers)


def _archive_destination_permissions(archive):
    try:
        mode = archive.lstat().st_mode
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(mode):
        raise ValueError(f'ZIP destination must be a regular file, not a symlink or special file: {archive}')
    return mode & 0o777


def main(argv=None):
    parser = argparse.ArgumentParser(description='Verify the exact module app output.')
    parser.add_argument('game_id')
    parser.add_argument('--swift-worker', metavar='ID', help='require a declared packaged Swift worker for ID')
    parser.add_argument('--require-python-free', action='store_true',
                        help='refuse Python selections, nested Python payloads and Python linkages in all bundled Mach-O files')
    parser.add_argument('--require-lldb-free', action='store_true',
                        help='refuse LLDB selections, nested LLDB payloads and LLDB linkages in all bundled Mach-O files')
    parser.add_argument('--dist-dir', type=Path, default=Path('dist'))
    parser.add_argument('--archive', type=Path,
                        help='verify a fresh ZIP extraction, including its strict code signature, '
                             'then write the verified ZIP to this path')
    probes = parser.add_mutually_exclusive_group()
    probes.add_argument('--probe-local-workers', action='store_true',
                        help='with --archive, run an offline hello using each extracted worker. '
                             'Only for your own trusted local builds; never use with downloaded Apps.')
    probes.add_argument('--probe-local-swift-workers', action='store_true',
                        help='with --archive, run an offline hello only for extracted Swift workers '
                             'on the local slice. Only for your own trusted local builds.')
    parser.add_argument('--linked-sdk', help='require this linked macOS SDK and the declared minimum OS in every slice')
    args = parser.parse_args(argv)
    if args.probe_local_workers and not args.archive:
        parser.error('--probe-local-workers requires --archive')
    if args.probe_local_swift_workers and not args.archive:
        parser.error('--probe-local-swift-workers requires --archive')
    if args.linked_sdk is not None and not re.fullmatch(r'[0-9]+(?:\.[0-9]+){1,2}', args.linked_sdk):
        parser.error('--linked-sdk must be a macOS SDK version, such as 27.2')
    try:
        if args.archive:
            app, _manifest = expected_app_path(args.game_id, args.dist_dir, swift_worker=args.swift_worker,
                                               require_python_free=args.require_python_free,
                                               require_lldb_free=args.require_lldb_free)
            # Keep the previous artifact intact until fresh-extraction verification
            # succeeds. Stage beside it so publishing is a same-filesystem rename.
            _archive_destination_permissions(args.archive)
            with tempfile.TemporaryDirectory(prefix='.mgt-archive-', dir=args.archive.parent) as staging:
                candidate = Path(staging) / args.archive.name
                write_archive(app, candidate)
                verify_archive(args.game_id, candidate, linked_sdk=args.linked_sdk,
                               probe_local_workers=args.probe_local_workers,
                               probe_local_swift_workers=args.probe_local_swift_workers, swift_worker=args.swift_worker,
                               require_python_free=args.require_python_free, require_lldb_free=args.require_lldb_free)
                permissions = _archive_destination_permissions(args.archive)
                if permissions is not None:
                    candidate.chmod(permissions)
                candidate.replace(args.archive)
            verified = args.archive
        else:
            verified = verify_module_build(args.game_id, args.dist_dir, linked_sdk=args.linked_sdk,
                                           swift_worker=args.swift_worker,
                                           require_python_free=args.require_python_free,
                                           require_lldb_free=args.require_lldb_free)
    except (ModuleInventoryError, ManifestError, OSError, ValueError, subprocess.CalledProcessError) as error:
        print(str(error), file=sys.stderr)
        return 2
    policies = [name for name, required in (('Python-free', args.require_python_free),
                                            ('LLDB-free', args.require_lldb_free)) if required]
    result = ' '.join(('verified', *policies))
    print(f'{args.game_id}: {result} {verified}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
