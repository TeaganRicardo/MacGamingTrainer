#!/usr/bin/env python3
"""Prepare and stage the local bundled LLDB toolchain without modifying Xcode."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

RUNTIME_ID = 'lldb-23.1.7-arm64'
APP_DIR = 'BundledLLDB'
PYTHON_ABI = 'lib/python3.15/site-packages'
LIBRARIES = {
    'liblldb.23.1.dylib': ('build', 'lib/liblldb.23.1.7.dylib'),
    'liblldbPluginScriptInterpreterPython.23.1.dylib': (
        'build', 'lib/liblldbPluginScriptInterpreterPython.23.1.dylib',
    ),
    'libLLVM.23.1.dylib': ('dependencies', 'llvm/lib/libLLVM.23.1.dylib'),
    'libclang-cpp.23.1.dylib': ('dependencies', 'llvm/lib/libclang-cpp.23.1.dylib'),
    'liblzma.5.dylib': ('dependencies', 'xz/lib/liblzma.5.dylib'),
    'libz3.5.5.dylib': ('dependencies', 'z3/lib/libz3.5.5.dylib'),
    'libzstd.1.dylib': ('dependencies', 'zstd/lib/libzstd.1.dylib'),
}
LICENSES = {
    'llvm': ('LICENSE.TXT',),
    'lldb': ('LICENSE.TXT',),
    'xz': ('COPYING', 'COPYING.LGPLv2.1', 'COPYING.0BSD', 'COPYING.GPLv2', 'COPYING.GPLv3'),
    'zstd': ('LICENSE', 'COPYING'),
    'z3': ('LICENSE.txt',),
}


def default_runtime() -> Path:
    return Path.home() / 'Library/Application Support/MacGamingTrainer/Toolchains' / RUNTIME_ID


def relocated_library(source: Path, destination: Path) -> None:
    shutil.copy2(source, destination)
    names = subprocess.check_output(['otool', '-L', destination], text=True).splitlines()[2:]
    arguments = ['install_name_tool', '-id', '@rpath/' + destination.name]
    for row in names:
        dependency = row.strip().split(' (compatibility version', 1)[0]
        library = Path(dependency).name
        if library in LIBRARIES:
            arguments.extend(('-change', dependency, '@loader_path/' + library))
        elif not dependency.startswith(('/usr/lib/', '/System/Library/')):
            raise ValueError(f'Unexpected debugger dependency: {destination.name}: {dependency}')
    commands = subprocess.check_output(['otool', '-l', destination], text=True)
    for rpath in re.findall(r'\bcmd LC_RPATH\s+cmdsize \d+\s+path (.+) \(offset \d+\)', commands):
        if rpath.startswith('/'):
            arguments.extend(('-delete_rpath', rpath))
    subprocess.run([*arguments, destination], check=True)
    subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', destination], check=True)


def prepare(build: Path, dependencies: Path, destination: Path) -> None:
    """Assemble relocatable files from the source build and its pinned dependency prefixes."""
    if destination.exists():
        raise ValueError(f'Bundled debugger runtime already installed: {destination}')
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as directory:
        runtime = Path(directory) / destination.name
        (runtime / 'lib').mkdir(parents=True)
        (runtime / 'bin').mkdir()
        roots = {'build': build, 'dependencies': dependencies}
        for name, (root, relative) in LIBRARIES.items():
            relocated_library(roots[root] / relative, runtime / 'lib' / name)
        (runtime / 'lib/liblldbPluginScriptInterpreterPython.dylib').symlink_to(
            'liblldbPluginScriptInterpreterPython.23.1.dylib',
        )
        shutil.copy2(build / 'bin/lldb-argdumper', runtime / 'bin/lldb-argdumper')
        shutil.copytree(
            build / PYTHON_ABI / 'lldb', runtime / PYTHON_ABI / 'lldb',
            symlinks=True, ignore=shutil.ignore_patterns('__pycache__', '*.pyc'),
        )
        shutil.copytree(dependencies / 'llvm/lib/clang/23/include', runtime / 'lib/clang/23/include')
        for name, filenames in LICENSES.items():
            license_dir = runtime / 'licenses' / name
            license_dir.mkdir(parents=True)
            for filename in filenames:
                shutil.copy2(dependencies / name / filename, license_dir / filename)
        validate(runtime)
        runtime.rename(destination)


def validate(source: Path) -> None:
    required = [
        *(f'lib/{name}' for name in LIBRARIES),
        'bin/lldb-argdumper', f'{PYTHON_ABI}/lldb/__init__.py', f'{PYTHON_ABI}/lldb/native/_lldb.abi3.so',
        *(f'licenses/{name}/{filename}' for name, filenames in LICENSES.items() for filename in filenames),
    ]
    for relative in required:
        if not (source / relative).is_file():
            raise ValueError(f'Incomplete bundled debugger runtime: {source / relative}')
    root = source.resolve()
    for path in source.rglob('*'):
        if path.is_symlink() and (Path(os.readlink(path)).is_absolute() or not path.resolve().is_relative_to(root)):
            raise ValueError(f'Bundled debugger runtime symlink escapes its payload: {path}')


def stage(source: Path, python_root: Path) -> bool:
    if not source.exists():
        return False
    validate(source)
    shutil.copytree(source, python_root / APP_DIR, symlinks=True)
    return True


def probe(python_root: Path) -> None:
    packages = python_root / APP_DIR / PYTHON_ABI
    subprocess.run(
        [str(python_root / 'bin/python3'), '-I', '-B', '-c',
         'from pathlib import Path; import sys; sys.path.insert(0, sys.argv[1]); import lldb; '
         'assert Path(lldb.__file__).resolve().is_relative_to(Path(sys.argv[1])); '
         'assert lldb.SBDebugger.GetVersionString().startswith("lldb version 23.1.7"); '
         'lldb.SBDebugger.Initialize(); debugger = lldb.SBDebugger.Create(); '
         'assert debugger.IsValid(); lldb.SBDebugger.Destroy(debugger); lldb.SBDebugger.Terminate()',
         str(packages.resolve())],
        check=True,
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    p_prepare = sub.add_parser('prepare')
    p_prepare.add_argument('build', type=Path)
    p_prepare.add_argument('dependencies', type=Path)
    p_stage = sub.add_parser('stage')
    p_stage.add_argument('python_resources', type=Path)
    args = parser.parse_args()
    try:
        if args.command == 'prepare':
            prepare(args.build, args.dependencies, default_runtime())
            print(f'Installed bundled debugger build runtime: {default_runtime()}')
        elif (python_root := args.python_resources / 'arm64').is_dir():
            if stage(default_runtime(), python_root):
                if os.uname().machine == 'arm64':
                    probe(python_root)
                print('Debugger: bundled LLDB 23.1.7 (default)')
            else:
                print(f'Debugger: Xcode LLDB (no bundled build runtime at {default_runtime()})')
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))


if __name__ == '__main__':
    main()
