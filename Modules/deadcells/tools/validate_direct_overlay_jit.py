#!/usr/bin/env python3
"""Offline HashLink 1.10 (bcbaadd) hl_code_read + hl_jit_function smoke validator.

Compiles ``hl110_jit_smoke.c`` against upstream HashLink 1.10
(``bcbaaddc7433341b1e4813e2c6b8d913db2a02b1``) with stubbed natives, builds the
slim Direct overlay from a supplied ``hlboot.dat`` (or takes an existing ``.hl``
and patch list), and proves every modified function parses, matches stock table
parity, and compiles via ``hl_jit_function`` + ``hl_jit_code`` with zero
``hl_fatal``.

``--hotpatch`` additionally builds ``hl110_hotpatch_fixture.c``, which links the
same upstream sources together with production ``CommandMailbox.c`` and drives
the real hot-patch install/revert/reapply path after prototypes are populated
(``rt->compareFun`` code pointer, non-NULL ``call_jit_c2hl`` and an
unprototyped class).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
from pathlib import Path
from typing import Any

TOOLS_DIR = Path(__file__).resolve().parent
REPO_ROOT = TOOLS_DIR.parents[2]
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from build_live_boot import build_direct_overlay  # noqa: E402

HASHLINK_110_COMMIT = "bcbaaddc7433341b1e4813e2c6b8d913db2a02b1"
HASHLINK_110_URL = f"https://github.com/HaxeFoundation/hashlink/archive/{HASHLINK_110_COMMIT}.tar.gz"
HASHLINK_110_SHA256 = "9e5d5de393406df7c540a5f21b96f1a2761f5fdb907b1f1604c07472ab02bd03"

HASHLINK_110_SOURCES = (
    "include/pcre/pcre_chartables.c",
    "include/pcre/pcre_compile.c",
    "include/pcre/pcre_dfa_exec.c",
    "include/pcre/pcre_exec.c",
    "include/pcre/pcre_fullinfo.c",
    "include/pcre/pcre_globals.c",
    "include/pcre/pcre_newline.c",
    "include/pcre/pcre_string_utils.c",
    "include/pcre/pcre_tables.c",
    "include/pcre/pcre_xclass.c",
    "include/pcre/pcre16_ord2utf16.c",
    "include/pcre/pcre16_valid_utf16.c",
    "include/pcre/pcre_ucd.c",
    "src/alloc.c",
    "src/std/array.c",
    "src/std/buffer.c",
    "src/std/bytes.c",
    "src/std/cast.c",
    "src/std/date.c",
    "src/std/error.c",
    "src/std/debug.c",
    "src/std/file.c",
    "src/std/fun.c",
    "src/std/maps.c",
    "src/std/math.c",
    "src/std/obj.c",
    "src/std/random.c",
    "src/std/regexp.c",
    "src/std/socket.c",
    "src/std/string.c",
    "src/std/sys.c",
    "src/std/types.c",
    "src/std/ucs2.c",
    "src/std/thread.c",
    "src/std/process.c",
    "src/std/track.c",
    "src/code.c",
    "src/module.c",
    "src/jit.c",
    "src/debugger.c",
)


def resolve_hashlink_110_source(cache_dir: Path, *, allow_download: bool = True) -> Path:
    env_src = os.environ.get("MGT_HASHLINK110_SRC")
    if env_src:
        path = Path(env_src)
        if not (path / "src" / "jit.c").is_file():
            raise FileNotFoundError(f"MGT_HASHLINK110_SRC does not contain HashLink 1.10 sources: {path}")
        return path

    extracted = cache_dir / f"hashlink-{HASHLINK_110_COMMIT[:12]}"
    if (extracted / "src" / "jit.c").is_file():
        return extracted
    if not allow_download:
        raise FileNotFoundError(
            f"HashLink 1.10 sources not found in {extracted} and MGT_HASHLINK110_SRC is unset."
        )

    cache_dir.mkdir(parents=True, exist_ok=True)
    archive = cache_dir / f"hashlink-{HASHLINK_110_COMMIT[:12]}.tar.gz"
    with urllib.request.urlopen(HASHLINK_110_URL, timeout=30) as response, archive.open("wb") as handle:
        shutil.copyfileobj(response, handle)
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    if digest != HASHLINK_110_SHA256:
        archive.unlink(missing_ok=True)
        raise ValueError(f"HashLink 1.10 tarball SHA-256 mismatch: {digest} != {HASHLINK_110_SHA256}")

    staging = cache_dir / f".extract-{os.getpid()}"
    if staging.exists():
        shutil.rmtree(staging)
    staging.mkdir(parents=True)
    with tarfile.open(archive, "r:gz") as tar:
        tar.extractall(staging)
    archive.unlink(missing_ok=True)
    roots = [entry for entry in staging.iterdir() if entry.is_dir()]
    if len(roots) != 1 or not (roots[0] / "src" / "jit.c").is_file():
        shutil.rmtree(staging, ignore_errors=True)
        raise ValueError("Unexpected HashLink 1.10 archive layout.")
    if extracted.exists():
        shutil.rmtree(extracted)
    roots[0].rename(extracted)
    shutil.rmtree(staging, ignore_errors=True)
    return extracted


def build_smoke_binary(hl_src: Path, output: Path) -> Path:
    smoke_c = TOOLS_DIR / "hl110_jit_smoke.c"
    output.parent.mkdir(parents=True, exist_ok=True)
    system = platform.system()
    compiler = os.environ.get("CC", "cc")
    cmd = [
        compiler,
        "-O2",
        "-std=c11",
        "-msse2",
        "-mfpmath=sse",
        "-DLIBHL_EXPORTS",
        f"-I{hl_src / 'src'}",
        f"-I{hl_src / 'include' / 'pcre'}",
    ]
    if system == "Darwin":
        cmd.extend(["-arch", "x86_64"])
    else:
        cmd.extend(["-m64", "-fPIC", "-pthread"])
    cmd.extend(str(hl_src / rel) for rel in HASHLINK_110_SOURCES)
    cmd.append(str(smoke_c))
    cmd.extend(["-lpthread", "-lm", "-ldl", "-o", str(output)])
    subprocess.run(cmd, check=True)
    return output


def build_hotpatch_fixture(hl_src: Path, output: Path, *, synthetic: bool = False,
                           boot_findex: int = 2) -> Path:
    """Build the real HashLink 1.10 + production CommandMailbox.c fixture."""
    fixture_c = TOOLS_DIR / "hl110_hotpatch_fixture.c"
    output.parent.mkdir(parents=True, exist_ok=True)
    system = platform.system()
    compiler = os.environ.get("CC", "cc")
    cmd = [
        compiler,
        "-O1",
        "-std=c11",
        "-msse2",
        "-mfpmath=sse",
        "-DLIBHL_EXPORTS",
        f"-I{hl_src / 'src'}",
        f"-I{hl_src / 'include' / 'pcre'}",
        "-I", str(TOOLS_DIR.parent / "native"),
        "-I", str(REPO_ROOT / "Native" / "CommandMailbox"),
    ]
    if synthetic:
        cmd.extend([
            "-DMGT_HOTPATCH_SYNTHETIC=1",
            "-DDC_SKIP_PINNED_STOCK_COUNTS=1",
            f"-DDC_EXPECTED_BOOT_UPDATE_FINDEX={boot_findex}",
        ])
    if system == "Darwin":
        cmd.extend(["-arch", "x86_64"])
    else:
        cmd.extend(["-m64", "-fPIC", "-pthread"])
    cmd.extend(str(hl_src / rel) for rel in HASHLINK_110_SOURCES)
    cmd.append(str(fixture_c))
    cmd.extend(["-lpthread", "-lm", "-ldl", "-o", str(output)])
    subprocess.run(cmd, check=True)
    return output


def ensure_hotpatch_fixture(hl_src: Path, cache: Path, *, synthetic: bool = False,
                            boot_findex: int = 2) -> Path:
    binary = cache / ("hl110_hotpatch_fixture_synthetic" if synthetic else "hl110_hotpatch_fixture")
    deps = [
        TOOLS_DIR / "hl110_hotpatch_fixture.c",
        TOOLS_DIR.parent / "native" / "CommandMailbox.c",
        TOOLS_DIR.parent / "native" / "HashLinkABI.h",
        TOOLS_DIR.parent / "native" / "DirectOverlayABI.h",
        TOOLS_DIR.parent / "native" / "SupportedRuntimeImages.h",
        TOOLS_DIR.parent / "native" / "SupportedBuildIdentity.h",
        REPO_ROOT / "Native" / "CommandMailbox" / "MailboxConsumer.h",
        REPO_ROOT / "Native" / "CommandMailbox" / "MailboxExports.h",
        REPO_ROOT / "Native" / "CommandMailbox" / "MailboxProtocol.h",
        REPO_ROOT / "Native" / "CommandMailbox" / "MailboxRendezvousProtocol.h",
    ]
    newest = max(path.stat().st_mtime for path in deps)
    if not binary.is_file() or binary.stat().st_mtime < newest:
        build_hotpatch_fixture(hl_src, binary, synthetic=synthetic, boot_findex=boot_findex)
    return binary


def run_hotpatch_fixture(
    binary: Path,
    stock_path: Path,
    overlay_path: Path,
    patched_count: int,
    root_count: int,
    *,
    bad_overlay: Path | None = None,
) -> dict[str, Any]:
    cmd: list[str] = []
    if platform.system() == "Darwin" and platform.machine() == "arm64":
        cmd.extend(["/usr/bin/arch", "-x86_64"])
    cmd.extend([str(binary), str(stock_path), str(overlay_path), str(patched_count), str(root_count)])
    env = dict(os.environ)
    if bad_overlay is not None:
        env["MGT_HOTPATCH_BAD_OVERLAY"] = str(bad_overlay)
    completed = subprocess.run(cmd, capture_output=True, text=True, env=env)
    if completed.returncode != 0:
        raise RuntimeError(
            f"hl110_hotpatch_fixture failed (exit {completed.returncode}):\n"
            f"stdout: {completed.stdout}\nstderr: {completed.stderr}"
        )
    result = json.loads(completed.stdout.strip().splitlines()[-1])
    if not result.get("ok") or result.get("patchedCount") != patched_count:
        raise RuntimeError(f"Unexpected hl110_hotpatch_fixture output: {result!r}")
    if result.get("roots") != root_count:
        raise RuntimeError(f"Unexpected GC root count from hl110_hotpatch_fixture: {result!r}")
    if platform.system() == "Darwin" and not result.get("realTrampolines"):
        raise RuntimeError(f"Hot-patch fixture did not exercise the real jit.c trampolines: {result!r}")
    if bad_overlay is not None and not result.get("badOverlayRefused"):
        raise RuntimeError(f"Hot-patch fixture did not refuse the malformed overlay: {result!r}")
    return result


def run_smoke_binary(
    binary: Path,
    overlay_path: Path,
    patched_findexes: list[int],
    stock_path: Path | None = None,
) -> dict[str, Any]:
    cmd: list[str] = []
    if platform.system() == "Darwin" and platform.machine() == "arm64":
        cmd.extend(["/usr/bin/arch", "-x86_64"])
    cmd.extend([str(binary), str(overlay_path), ",".join(str(fi) for fi in patched_findexes)])
    if stock_path is not None:
        cmd.append(str(stock_path))
    completed = subprocess.run(cmd, capture_output=True, text=True)
    if completed.returncode != 0:
        raise RuntimeError(
            f"hl110_jit_smoke failed (exit {completed.returncode}):\n"
            f"stdout: {completed.stdout}\nstderr: {completed.stderr}"
        )
    result = json.loads(completed.stdout.strip().splitlines()[-1])
    if not result.get("ok") or result.get("compiledCount") != len(patched_findexes):
        raise RuntimeError(f"Unexpected hl110_jit_smoke output: {result!r}")
    return result


def validate_hlboot(hlboot_path: Path, *, cache_dir: Path | None = None, allow_download: bool = True) -> dict[str, Any]:
    cache = cache_dir or (Path(tempfile.gettempdir()) / "mgt-hl110-cache")
    hl_src = resolve_hashlink_110_source(cache, allow_download=allow_download)
    binary = cache / "hl110_jit_smoke"
    smoke_c = TOOLS_DIR / "hl110_jit_smoke.c"
    if not binary.is_file() or binary.stat().st_mtime < smoke_c.stat().st_mtime:
        build_smoke_binary(hl_src, binary)

    built = build_direct_overlay(hlboot_path.read_bytes())
    with tempfile.TemporaryDirectory(prefix="mgt-dc-direct-jit-") as tmp:
        overlay_path = Path(tmp) / "deadcells_direct_slim.hl"
        overlay_path.write_bytes(built.slim_bytes)
        jit_result = run_smoke_binary(
            binary, overlay_path, built.metadata["patchedFindexes"], stock_path=hlboot_path
        )
    return {
        "overlay": {
            "sourceSHA256": built.metadata["sourceSHA256"],
            "overlaySHA256": built.metadata["overlaySHA256"],
            "sourceSize": built.metadata["sourceSize"],
            "overlaySize": built.metadata["overlaySize"],
            "patchedCount": built.metadata["patchedCount"],
            "stubbedCount": built.metadata["stubbedCount"],
            "appendedCounts": built.metadata["appendedCounts"],
        },
        "jit": jit_result,
    }


def validate_hotpatch(hlboot_path: Path, *, cache_dir: Path | None = None, allow_download: bool = True) -> dict[str, Any]:
    cache = cache_dir or (Path(tempfile.gettempdir()) / "mgt-hl110-cache")
    hl_src = resolve_hashlink_110_source(cache, allow_download=allow_download)
    binary = ensure_hotpatch_fixture(hl_src, cache)
    built = build_direct_overlay(hlboot_path.read_bytes())
    with tempfile.TemporaryDirectory(prefix="mgt-dc-direct-hotpatch-") as tmp:
        overlay_path = Path(tmp) / "deadcells_direct_slim.hl"
        overlay_path.write_bytes(built.slim_bytes)
        hotpatch_result = run_hotpatch_fixture(
            binary,
            hlboot_path,
            overlay_path,
            built.metadata["patchedCount"],
            built.metadata["appendedCounts"]["gcRootGlobals"],
        )
    return {
        "overlay": {
            "sourceSHA256": built.metadata["sourceSHA256"],
            "overlaySHA256": built.metadata["overlaySHA256"],
            "patchedCount": built.metadata["patchedCount"],
            "gcRootGlobals": built.metadata["appendedCounts"]["gcRootGlobals"],
        },
        "hotpatch": hotpatch_result,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Validate Dead Cells slim Direct overlay with HashLink 1.10 JIT.")
    parser.add_argument("hlboot", type=Path, help="Path to pinned Dead Cells hlboot.dat (build 23762174).")
    parser.add_argument("--cache-dir", type=Path, default=None, help="Cache directory for HashLink 1.10 build.")
    parser.add_argument("--no-download", action="store_true", help="Fail instead of downloading HashLink 1.10.")
    parser.add_argument("--hotpatch", action="store_true", help="Also run the real-HL hot-patch fixture.")
    args = parser.parse_args()
    summary = validate_hlboot(args.hlboot, cache_dir=args.cache_dir, allow_download=not args.no_download)
    if args.hotpatch:
        summary["hotpatch"] = validate_hotpatch(
            args.hlboot, cache_dir=args.cache_dir, allow_download=not args.no_download
        )["hotpatch"]
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
