"""Build the selected Worker product using SwiftPM's own build directory."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

from build_inputs import runtime_source_files


WORKER_SCRATCH_ENV = "MGT_SWIFTPM_WORKER_SCRATCH_DIR"


def input_digest(root: Path, files: list[Path]) -> str:
    digest = hashlib.sha256()
    for path in files:
        if path.is_file():
            digest.update(path.relative_to(root).as_posix().encode())
            digest.update(b"\0")
            digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def external_input_flags(root: Path, worker: Path) -> tuple[str, str]:
    # SwiftPM's native build does not independently discover changes to a
    # system-library header or a file read while evaluating a Package manifest.
    native = root / ("Native/CommandMailbox" if sys.platform == "darwin" else "Native/LinuxWorker")
    headers = [path for path in runtime_source_files(root, native) if path.suffix in {".h", ".modulemap"}]
    declarations = [root / "app.json", root / "Info.plist",
                    worker.parent / "module.json", worker.parent / "commands.json"]
    return (
        f"-DMGT_SWIFT_WORKER_NATIVE_INPUTS_{input_digest(root, headers)}",
        f"-DMGT_SWIFT_WORKER_DECLARED_INPUTS_{input_digest(root, declarations)}",
    )


def build_swiftpm_worker(
    root: Path, worker: Path, game_id: str, output: Path, *, optimize: bool = True,
    scratch: Path | None = None,
) -> None:
    root = root.resolve()
    manifest = root / "Package.swift"
    if not manifest.is_file():
        raise FileNotFoundError(f"Missing Worker package manifest: {manifest}")
    relative = worker if not worker.is_absolute() else worker.relative_to(root)
    directory = root / relative
    sources = {relative.as_posix(): [
        path.relative_to(directory).as_posix()
        for path in runtime_source_files(root, directory) if path.suffix == ".swift"
    ]}
    env = dict(os.environ, MGT_SWIFTPM_MODULES=game_id, MGT_SWIFTPM_SOURCES=json.dumps(sources))
    # An incoming App deployment override does not describe this stand-alone Worker.
    env.pop("MGT_SWIFTPM_MINIMUM_MACOS", None)
    if scratch is None:
        override = env.get(WORKER_SCRATCH_ENV)
        base = Path(override).resolve() if override else root / ".build" / "workers"
        scratch = base / game_id
    native_flag, declared_flag = external_input_flags(root, directory)
    compiler = shutil.which("swiftc")
    if not compiler:
        raise SystemExit("swiftc required")
    swift = Path(compiler).absolute().with_name("swift")
    command = [
        str(swift), "build", "--build-system", "native", "--package-path", str(root),
        "--scratch-path", str(scratch.resolve()), "--manifest-cache", "none",
        "--configuration", "release" if optimize else "debug", "--disable-index-store",
        "-Xcc", native_flag, "-Xswiftc", declared_flag,
    ]
    if sys.platform == "darwin":
        sdk = env.get("SDKROOT") or env.get("MGT_SWIFT_TEST_WORKER_SDK")
        if not sdk or sdk.startswith("/Library/Developer/CommandLineTools/"):
            sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        env["SDKROOT"] = sdk
        command += ["--sdk", sdk, "-Xswiftc", "-Xclang-linker", "-Xswiftc", f"-isysroot{sdk}"]

    product = f"{game_id}-worker"
    subprocess.run([*command, "--product", product], cwd=root, env=env, check=True)
    outputs = subprocess.check_output([*command, "--show-bin-path"], cwd=root, env=env, text=True)
    if external_input_flags(root, directory) != (native_flag, declared_flag):
        raise ValueError("Swift Worker native headers or declarations changed during compilation")
    # Do not replace a caller's previous binary before the Worker links.
    with TemporaryDirectory(dir=output.parent) as temporary:
        staged = Path(temporary) / product
        shutil.copyfile(Path(outputs.strip()) / product, staged)
        staged.chmod(0o755)
        os.replace(staged, output)
