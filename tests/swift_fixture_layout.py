"""Source selection and entry-point construction shared by Swift fixture builders."""
from __future__ import annotations

from dataclasses import dataclass
import json
from pathlib import Path
import shutil
import subprocess
import sys
import textwrap
from typing import Mapping, Sequence

ROOT = Path(__file__).resolve().parents[1]
_TOOLS = ROOT / "Tools"
if str(_TOOLS) not in sys.path:
    sys.path.insert(0, str(_TOOLS))
from swift_module_layout import SWIFT_CORE_MODULE, SWIFT_PACKAGE_NAME  # noqa: E402

# Runs with the checkout's own Tools, which read that checkout's manifests.
_LAYOUT_PROGRAM = """
import json, sys
from importlib import import_module
from pathlib import Path

layout_tool = Path(sys.argv[1])
sys.path.insert(0, str(layout_tool.parent))
product_support = import_module(layout_tool.stem)
game_ids = [game for game in sys.argv[2].split(',') if game]
modules = product_support.swift_library_modules(game_ids, sys.argv[3])
resources = product_support.swift_harness_resources(game_ids)
print(json.dumps({
    'modules': [[module['name'], module['dependencies'], [str(path) for path in sources]]
                for module, sources in modules],
    'resources': resources,
}))
"""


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


def _harness_layout_and_resources(
    games: Sequence[str],
    directory: Path,
    *,
    checkout: Path = ROOT,
) -> tuple[tuple[SwiftModule, ...], list[dict[str, str]]]:
    layout_tool = Path(checkout) / "Tools/product_support.py"
    result = subprocess.run(
        [sys.executable, "-I", "-c", _LAYOUT_PROGRAM, str(layout_tool), ",".join(games), str(directory)],
        capture_output=True, text=True,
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
    """TrainerCore and each game's frontend module, as the product compiles them.

    ``Tools/product_support.py`` of ``checkout`` derives the layout from that
    checkout's manifests and writes the generated sources under ``directory``.
    """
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


def resolve_swiftc(swiftc: str | None = None) -> str:
    """Return a working swiftc executable path or abort cleanly."""
    candidate = swiftc or shutil.which("swiftc")
    if not candidate:
        raise SystemExit("swiftc required")
    return candidate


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
            root / "Sources/Core/Runtime/TrainerBackendSession.swift",
            root / "Sources/Core/Host/TrainerTargetOwnership.swift",
            root / "tests/fixtures/swift/GameModuleDescriptorStub.swift",
        ),
    )


def main_actor_entrypoint(body: str) -> str:
    """Run synchronous Swift fixture statements from an explicit MainActor entry point."""
    return (
        "\n@main struct Main {\n"
        "    @MainActor static func main() throws {\n"
        + textwrap.indent(body.strip("\n"), "        ")
        + "\n    }\n}\n"
    )
