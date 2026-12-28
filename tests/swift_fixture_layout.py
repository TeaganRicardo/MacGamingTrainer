"""Source selection and entry-point construction shared by Swift fixture builders."""
from __future__ import annotations

from dataclasses import dataclass
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import textwrap
from typing import Mapping, Sequence

from swift_test_toolchain import resolve_swiftc

ROOT = Path(__file__).resolve().parents[1]
_TOOLS = ROOT / "Tools"
if str(_TOOLS) not in sys.path:
    sys.path.insert(0, str(_TOOLS))
from swift_module_layout import SWIFT_CORE_MODULE, SWIFT_PACKAGE_NAME  # noqa: E402

def fixture_driver(swiftc: str | None) -> tuple[Path, dict[str, str], str]:
    env = dict(os.environ)
    compiler = resolve_swiftc(swiftc)
    # Keep the same installation even when the driver was selected explicitly.
    swift = Path(compiler).absolute().with_name("swift")
    if not swift.is_file():
        raise FileNotFoundError(f"No swift package driver beside {compiler}")
    sdk = ""
    if sys.platform == "darwin":
        sdk = env.get("SDKROOT", "")
        if not sdk or sdk.startswith("/Library/Developer/CommandLineTools/"):
            sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        env["SDKROOT"] = sdk
    return swift, env, sdk


class SwiftCompilerError(RuntimeError):
    """Raised when the Swift toolchain is unavailable or compilation fails."""


@dataclass(frozen=True)
class SwiftModule:
    """A library module a harness imports: its files and the modules it imports."""

    name: str
    sources: tuple[Path, ...]
    dependencies: tuple[str, ...] = ()
    private: bool = False

    def __post_init__(self) -> None:
        object.__setattr__(self, "sources", tuple(Path(path) for path in self.sources))
        object.__setattr__(self, "dependencies", tuple(self.dependencies))


def _layout_compiler(swift: Path, env: Mapping[str, str]) -> Path:
    override = env.get("SWIFT_EXEC")
    if override:
        compiler = shutil.which(override, path=env.get("PATH"))
        if not compiler:
            raise SwiftCompilerError(f"SWIFT_EXEC is not executable: {override}")
        return Path(compiler).absolute()
    compiler = swift.with_name("swiftc")
    if sys.platform == "darwin" and compiler == Path("/usr/bin/swiftc"):
        compiler = Path(subprocess.check_output(["xcrun", "--find", "swiftc"], text=True, env=env).strip())
    return compiler


def _layout_sources() -> list[Path]:
    support = ROOT / "Tools/BuildSupport"
    return [
        *sorted((ROOT / "Tools/BindingGenerator").glob("*.swift")),
        *(support / name for name in ("BuildManifest.swift", "Manifest.swift", "ModuleManifestContract.swift", "MetadataJSON.swift", "SupportedBuild.swift")),
    ]


def _layout_source_snapshot() -> tuple[tuple[Path, bytes], ...]:
    return tuple((path.relative_to(ROOT), path.read_bytes()) for path in _layout_sources())


def _layout_source_key(sources: Sequence[tuple[Path, bytes]]) -> str:
    digest = hashlib.sha256()
    for path, source in sources:
        digest.update(path.as_posix().encode() + b"\0")
        digest.update(hashlib.sha256(source).digest())
    return digest.hexdigest()


def _fixture_layout_program(swift: Path, env: Mapping[str, str], cache: Path | None = None) -> Path:
    """Compile the standalone layout tool once per content and compiler identity."""
    cache = cache or ROOT / ".build" / "fixture-layout-tool"
    compiler = _layout_compiler(swift, env)
    sdk = env.get("SDKROOT", "") if sys.platform == "darwin" else ""
    launch_env = env
    frontend_override = Path(env.get("SWIFT_DRIVER_SWIFT_FRONTEND_EXEC", ""))
    frontend = None
    if frontend_override.is_absolute():
        # Pin the selected target for both fingerprinting and driver execution.
        # An alias may be retargeted and restored while the compiler is running.
        frontend = frontend_override.resolve()
        launch_env = dict(env, SWIFT_DRIVER_SWIFT_FRONTEND_EXEC=str(frontend))

    def file_identity(path: Path) -> list[str | int]:
        physical = path.resolve()
        try:
            stat = physical.stat()
        except FileNotFoundError:
            return [str(physical), "missing"]
        return [str(physical), stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns]

    def toolchain_key() -> str:
        setup = [
            "fixture-layout-v3", str(compiler), file_identity(compiler),
            file_identity(compiler.resolve().with_name("swift-frontend")),
        ]
        if frontend is not None:
            setup.append(file_identity(frontend))
        toolchain = [setup, *[env.get(name, "") for name in (
            "DEVELOPER_DIR", "TOOLCHAINS", "SWIFT_EXEC", "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC",
            "MGT_SWIFT_TEST_JOB_TOOLCHAIN",
        )], sdk]
        if sdk:
            toolchain.append(file_identity(Path(sdk)))
        return hashlib.sha256(json.dumps(toolchain).encode()).hexdigest()[:24]

    identity = toolchain_key()
    sources = _layout_source_snapshot()
    source_key = _layout_source_key(sources)
    product = cache / "tools" / identity / source_key / "BindingGenerator"
    if product.is_file() and os.access(product, os.X_OK):
        return product

    product.parent.mkdir(parents=True, exist_ok=True)
    with (cache / ".build.lock").open("a") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX)
        if product.is_file() and os.access(product, os.X_OK):
            return product
        with tempfile.TemporaryDirectory(prefix="build-", dir=cache) as temporary:
            staged = Path(temporary) / product.name
            # Compile the exact bytes used in the key, even when the checkout changes
            # and changes back while the compiler is running.
            staged_sources: list[str] = []
            for relative, source in sources:
                path = Path(temporary) / "sources" / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(source)
                staged_sources.append(str(path))
            sdk_args = ["-sdk", sdk] if sdk else []
            compiled = subprocess.run(
                [str(compiler), *sdk_args, "-swift-version", "5", "-module-name", "BindingGenerator",
                 *staged_sources, "-o", str(staged)],
                env=launch_env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
            )
            if compiled.returncode:
                raise SwiftCompilerError(f"Could not build the fixture layout tool:\n{compiled.stdout}")
            if toolchain_key() != identity:
                raise SwiftCompilerError("Fixture layout compiler or SDK changed during compilation")
            staged.replace(product)
        return product


def _harness_layout_and_resources(
    games: Sequence[str],
    directory: Path,
    *,
    checkout: Path = ROOT,
    swiftc: str | None = None,
) -> tuple[tuple[SwiftModule, ...], list[dict[str, str]]]:
    swift, env, _ = fixture_driver(swiftc)
    binary = _fixture_layout_program(swift, env)
    result = subprocess.run(
        [str(binary), "--fixture-layout", str(Path(checkout).resolve()),
         str(directory), *games],
        env=env, capture_output=True, text=True,
    )
    if result.returncode:
        raise SwiftCompilerError(f"{checkout} could not derive its Swift layout:\n{result.stderr}")
    payload = json.loads(result.stdout)
    modules = tuple(
        SwiftModule(name, tuple(Path(path) for path in sources), tuple(dependencies))
        for name, dependencies, sources in payload["modules"]
    )
    return modules, list(payload.get("resources", []))


def harness_layout(games: Sequence[str], directory: Path, *, checkout: Path = ROOT) -> tuple[SwiftModule, ...]:
    """Derive TrainerCore, selected frontend sources, and their generated bindings."""
    modules, _resources = _harness_layout_and_resources(games, directory, checkout=checkout)
    return modules


def _patch_modules(
    library: Sequence[SwiftModule],
    patched: Mapping[Path, Path],
    instrumentation: Mapping[str, Sequence[Path]],
) -> tuple[SwiftModule, ...]:
    """Replace product files with patched copies and add instrumentation files.

    Every patched file and instrumented module must be part of the harness, so
    a moved file fails loudly instead of silently compiling the original.
    """
    replacements = {Path(original).resolve(): Path(copy) for original, copy in patched.items()}
    unused = set(replacements)
    result = []
    for module in library:
        sources = []
        private = module.private or bool(instrumentation.get(module.name))
        for path in module.sources:
            replacement = replacements.get(path.resolve())
            if replacement is not None:
                unused.discard(path.resolve())
                private = True
            sources.append(replacement or path)
        sources += [Path(path) for path in instrumentation.get(module.name, ())]
        result.append(SwiftModule(module.name, tuple(sources), module.dependencies, private=private))
    if unused:
        raise SwiftCompilerError(f"patched files are not compiled by this harness: {sorted(map(str, unused))}")
    unknown = set(instrumentation) - {module.name for module in library}
    if unknown:
        raise SwiftCompilerError(f"instrumented modules are not compiled by this harness: {sorted(unknown)}")
    return tuple(result)


def portable_linux_flags(root: Path = ROOT) -> tuple[str, ...]:
    """Header search path for MGTLinuxWorker on Linux; empty on macOS."""
    return ("-I", str(root / "Native/LinuxWorker")) if sys.platform == "linux" else ()


def portable_runtime_core_module(root: Path = ROOT) -> SwiftModule:
    """Shared Foundation-only TrainerCore module for portable runtime & command checks."""
    return SwiftModule(
        SWIFT_CORE_MODULE,
        (
            root / "Sources/Core/Input/TrainerPercentField.swift",
            root / "Sources/Core/Save/TrainerSaveRequest.swift",
            root / "Sources/Core/Runtime/TrainerJSON.swift",
            root / "Sources/Core/Runtime/BackendWire.swift",
            root / "Sources/Core/Runtime/BackendProcess.swift",
            root / "Sources/Core/Runtime/BackendClient.swift",
            root / "Sources/Core/Runtime/TrainerCommandAdmission.swift",
            root / "Sources/Core/Runtime/GamePackManifest.swift",
            root / "Sources/Core/Runtime/GamePackWorkbench.swift",
            root / "Sources/Core/UI/TrainerSemanticIcon.swift",
            root / "Sources/Core/UI/TrainerMetricTint.swift",
            root / "Sources/Core/Runtime/GamePackProjection.swift",
            root / "Sources/Core/Runtime/GamePackLocation.swift",
            root / "Sources/Core/Runtime/ModuleManifestContract.swift",
            root / "Sources/Core/Runtime/TrainerBackendSession.swift",
            root / "Sources/Core/Host/TrainerTargetOwnership.swift",
            root / "Sources/Core/Runtime/GameModuleDescriptor.swift",
        ),
    )


def portable_save_support_module(root: Path = ROOT) -> SwiftModule:
    """Shared Foundation-only Core/Backend Save and state module for portable Save checks."""
    return SwiftModule(
        "TrainerSaveSupport",
        (
            root / "Sources/Core/Input/TrainerJSONNumericInput.swift",
            root / "Sources/Core/Input/TrainerPercentField.swift",
            root / "Sources/Core/Runtime/BackendWire.swift",
            root / "Sources/Core/Runtime/TrainerJSON.swift",
            root / "Sources/Core/Save/TrainerSaveEditorValues.swift",
            root / "Sources/Core/Save/TrainerSaveRequest.swift",
            root / "Sources/Core/Save/TrainerSaveTypes.swift",
            root / "Sources/Backend/Save/SaveBackup.swift",
            root / "Sources/Backend/State/AtomicFilePublication.swift",
            root / "Sources/Backend/Save/SaveEditor.swift",
            root / "Sources/Backend/Save/SaveFiles.swift",
            root / "Sources/Backend/Save/SaveManagement.swift",
            root / "Sources/Backend/Save/SaveRecovery.swift",
            root / "Sources/Backend/Save/SaveRetention.swift",
            root / "Sources/Backend/Save/SaveSnapshots.swift",
            root / "Sources/Backend/Save/SaveTransaction.swift",
            root / "Sources/Backend/State/BackendFiles.swift",
            root / "Sources/Backend/State/LinuxSHA256.swift",
        ),
    )


def portable_worker_state_module(root: Path = ROOT) -> SwiftModule:
    """Shared Foundation-only Worker preference and state module for portable preference checks."""
    return SwiftModule(
        "TrainerWorkerState",
        (
            root / "Sources/Core/Runtime/BackendWire.swift",
            root / "Sources/Core/Runtime/TrainerJSON.swift",
            root / "Sources/Backend/State/BackendFiles.swift",
            root / "Sources/Backend/State/LinuxSHA256.swift",
            root / "Sources/Backend/State/OpaqueProfile.swift",
            root / "Sources/Backend/State/ProfileStore.swift",
            root / "Sources/Backend/State/VersionedDocumentStore.swift",
            root / "Sources/Backend/WorkerAdapter.swift",
        ),
    )


def generate_command_fixture(
    module_dir: Path,
    output_dir: Path,
    *,
    checkout: Path = ROOT,
    swiftc: str | None = None,
) -> Path:
    """Generate a module's SelectedCommand.swift fixture via the cached BindingGenerator tool."""
    swift, env, _ = fixture_driver(swiftc)
    binary = _fixture_layout_program(swift, env)
    output_dir.mkdir(parents=True, exist_ok=True)
    result = subprocess.run(
        [
            str(binary),
            str(Path(checkout).resolve()),
            str(output_dir),
            "--command-fixture",
            str(Path(module_dir).resolve()),
        ],
        env=env,
        capture_output=True,
        text=True,
    )
    if result.returncode:
        raise SwiftCompilerError(f"{module_dir} could not generate SelectedCommand.swift:\n{result.stderr}")
    return output_dir / "SelectedCommand.swift"


def main_actor_entrypoint(body: str) -> str:
    """Run synchronous Swift fixture statements from an explicit MainActor entry point."""
    return (
        "\n@main struct Main {\n"
        "    @MainActor static func main() throws {\n"
        + textwrap.indent(body.strip("\n"), "        ")
        + "\n    }\n}\n"
    )
