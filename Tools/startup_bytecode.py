"""Profile imports in the isolated adapter smoke; ship only their checked-hash caches."""

from pathlib import Path
import sys


def smoke(backend, requires_lldb, game_ids):
    sys.path.insert(0, str(backend))
    # Include the imports of the Host entrypoint without running its command loop.
    import core.server

    if requires_lldb:
        import debugger.lldb_time_warp as time_warp

        if Path(time_warp.__file__).resolve() != backend / "debugger/lldb_time_warp.py":
            raise ValueError("Debugger driver was not imported from the packaged backend.")
    for game_id in game_ids:
        adapter = core.server.create_adapter(game_id)
        try:
            metadata = adapter.metadata()
            if metadata.get("id") != game_id:
                raise ValueError(f"Backend adapter identity mismatch: {metadata!r}")
        finally:
            adapter.close()


def startup_sources(resources, architectures):
    # The build host runs the same pinned Python as every target slice. Map
    # its imports to staged sources, including slices the host cannot run.
    import os

    stdlib = Path(os.__file__).resolve().parent
    sources = set()
    for module in tuple(sys.modules.values()):
        spec = getattr(module, "__spec__", None)
        if not spec or not spec.has_location or not spec.origin.endswith(".py"):
            continue
        path = Path(spec.origin).resolve()
        if path.is_relative_to(stdlib):
            for arch in architectures:
                sources.add(Path("Python", arch, "lib", stdlib.name) / path.relative_to(stdlib))
        elif path.is_relative_to(resources):
            relative = path.relative_to(resources)
            # server.py runs as a script; games/ must contain only the resolver.
            if relative.as_posix() not in ("Backend/core/server.py", "Backend/games/__init__.py"):
                sources.add(relative)
    return sources


def compile_startup(resources, sources):
    import hashlib
    import json
    import py_compile

    inventory = {}
    for relative in sorted(sources):
        source = resources / relative
        cache = Path(py_compile.compile(
            str(source), dfile=relative.as_posix(), doraise=True,
            invalidation_mode=py_compile.PycInvalidationMode.CHECKED_HASH,
        ))
        cache.chmod(0o644)
        inventory[relative.as_posix()] = [
            hashlib.sha256(source.read_bytes()).hexdigest(),
            hashlib.sha256(cache.read_bytes()).hexdigest(),
        ]
    (resources / "Python/startup-bytecode.json").write_text(json.dumps(inventory, indent=2) + "\n")


def verify_startup_bytecode(resources, version, architectures, backend_sources):
    """Check the signed source/cache inventory without executing the delivered App."""
    import hashlib
    import json

    major, minor, _ = version.split(".")
    tag = f"cpython-{major}{minor}"
    stdlibs = tuple(Path("Python", arch, "lib", f"python{major}.{minor}") for arch in architectures)
    receipt = resources / "Python/startup-bytecode.json"
    if receipt.is_symlink() or not receipt.is_file():
        raise ValueError(f"Missing or unsafe startup bytecode inventory: {receipt}")
    inventory = json.loads(receipt.read_text())
    if not isinstance(inventory, dict) or not inventory:
        raise ValueError(f"Invalid startup bytecode inventory: {receipt}")

    expected = set()
    for name, hashes in inventory.items():
        relative = Path(name)
        if (relative.suffix != ".py" or ".." in relative.parts or relative.as_posix() != name
                or (relative not in backend_sources and not any(root in relative.parents for root in stdlibs))):
            raise ValueError(f"Unexpected startup source: {name}")
        source = resources / relative
        cache = source.parent / "__pycache__" / f"{source.stem}.{tag}.pyc"
        for path in (source, cache):
            if not path.is_file() or path.resolve() != path:
                raise ValueError(f"Missing or unsafe bytecode input: {path}")
        data = cache.read_bytes()
        if (data[4:8] != b"\x03\x00\x00\x00" or cache.stat().st_mode & 0o777 != 0o644
                or hashes != [hashlib.sha256(source.read_bytes()).hexdigest(), hashlib.sha256(data).hexdigest()]):
            raise ValueError(f"Stale or invalid startup bytecode: {cache}")
        expected.add(cache)
    # Account for directories too, including empty caches and non-bytecode
    # files left in a cache directory. Never allow a blanket __pycache__ skip.
    allowed = expected | {cache.parent for cache in expected}
    for item in resources.rglob("*"):
        if (item.name == "__pycache__" or item.parent.name == "__pycache__"
                or item.suffix in (".pyc", ".pyo")) and item not in allowed:
            raise ValueError(f"Unexpected bytecode path: {item}")
    return expected


if __name__ == "__main__":
    import json

    backend = Path(sys.argv[1]).resolve()
    smoke(backend, sys.argv[2] == "1", sys.argv[4:])
    if sys.argv[3] == "1":
        resources = backend.parent
        runtime = json.loads((resources / "Python/runtime.json").read_text())
        compile_startup(resources, startup_sources(resources, runtime["architectures"]))
