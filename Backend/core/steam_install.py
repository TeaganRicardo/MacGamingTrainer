"""Shared Steam KeyValues (VDF/ACF) parsing, bundle resolution, and URL launch helpers."""

from __future__ import annotations

from pathlib import Path
import plistlib
from typing import Any, Callable, Optional
from xml.parsers.expat import ExpatError

from core.target_probe import bounded_run

_VDF_ESCAPES = {"n": "\n", "t": "\t", "r": "\r"}


def _tokenize_vdf(text: str) -> list[str]:
    tokens: list[str] = []
    index = 0
    length = len(text)
    while index < length:
        ch = text[index]
        if ch.isspace():
            index += 1
        elif ch == "/" and index + 1 < length and text[index + 1] == "/":
            newline = text.find("\n", index + 2)
            index = length if newline < 0 else newline + 1
        elif ch in ("{", "}"):
            tokens.append(ch)
            index += 1
        elif ch == '"':
            index += 1
            chars: list[str] = []
            while index < length:
                current = text[index]
                if current == "\\" and index + 1 < length:
                    nxt = text[index + 1]
                    chars.append(_VDF_ESCAPES.get(nxt, nxt))
                    index += 2
                    continue
                if current == '"':
                    index += 1
                    break
                chars.append(current)
                index += 1
            tokens.append("".join(chars))
        else:
            start = index
            while index < length and not text[index].isspace() and text[index] not in ("{", "}", '"'):
                index += 1
            tokens.append(text[start:index])
    return tokens


def _parse_vdf_mapping(tokens: list[str], index: int = 0) -> tuple[dict[str, Any], int]:
    result: dict[str, Any] = {}
    length = len(tokens)
    while index < length:
        token = tokens[index]
        if token == "}":
            return result, index + 1
        if token == "{":
            index += 1
            continue
        key = token
        index += 1
        if index >= length:
            break
        if tokens[index] == "{":
            child, index = _parse_vdf_mapping(tokens, index + 1)
            result[key.lower()] = child
        elif tokens[index] == "}":
            break
        else:
            result[key.lower()] = tokens[index]
            index += 1
    return result, index


def parse_vdf(text: str) -> dict[str, Any]:
    """Parse Valve KeyValues (`.vdf` / `.acf`) text into case-folded mappings."""
    mapping, _ = _parse_vdf_mapping(_tokenize_vdf(text))
    return mapping


def steamapps_candidates(lib_root: Path) -> tuple[Path, ...]:
    """Return standard casing variants for a Steam library's `steamapps` folder."""
    return (lib_root / "steamapps", lib_root / "SteamApps")


def steam_library_entries(home: Path, steam_app_id: Optional[str] = None) -> list[tuple[Path, set[str]]]:
    """Return configured Steam library roots paired with declared app IDs."""
    default_root = home / "Library/Application Support/Steam"
    candidates: list[tuple[Path, set[str]]] = []
    for vdf_path in (default_root / "steamapps/libraryfolders.vdf", default_root / "config/libraryfolders.vdf"):
        if not vdf_path.is_file():
            continue
        try:
            parsed = parse_vdf(vdf_path.read_text(encoding="utf-8", errors="replace"))
        except OSError:
            continue
        section = parsed.get("libraryfolders") if isinstance(parsed.get("libraryfolders"), dict) else parsed
        if not isinstance(section, dict):
            continue
        for key, value in section.items():
            if isinstance(value, str) and value.strip() and key.isdigit():
                candidates.append((Path(value.strip()), set()))
            elif isinstance(value, dict):
                raw_path = value.get("path")
                if isinstance(raw_path, str) and raw_path.strip():
                    apps = value.get("apps")
                    app_ids = set(apps) if isinstance(apps, dict) else set()
                    candidates.append((Path(raw_path.strip()), app_ids))
        if candidates:
            break

    prioritized = [item for item in candidates if steam_app_id and steam_app_id in item[1]]
    others = [item for item in candidates if not steam_app_id or steam_app_id not in item[1]]
    ordered: list[tuple[Path, set[str]]] = []
    seen: set[Path] = set()
    for lib_root, apps in [*prioritized, *others, (default_root, set())]:
        if lib_root not in seen:
            seen.add(lib_root)
            ordered.append((lib_root, apps))
    return ordered


def read_acf(manifest_path: Path) -> dict[str, Any]:
    """Read the lowercase `AppState` dictionary from a Steam `.acf` manifest."""
    if not manifest_path.is_file():
        return {}
    try:
        parsed = parse_vdf(manifest_path.read_text(encoding="utf-8", errors="replace"))
    except OSError:
        return {}
    app_state = parsed.get("appstate")
    return app_state if isinstance(app_state, dict) else parsed


def acf_install_dir(manifest_path: Path) -> Optional[str]:
    """Return the trimmed `installdir` string from an `.acf` manifest, if present."""
    app_state = read_acf(manifest_path)
    install_dir = app_state.get("installdir")
    if isinstance(install_dir, str) and install_dir.strip():
        return install_dir.strip()
    return None


def is_complete_app_bundle(
    candidate: Path,
    *,
    executable_name: str,
    bundle_identifier: Optional[str] = None,
) -> bool:
    """Return True only when `candidate` is a real `.app` matching declared identity."""
    if candidate.is_symlink() or not candidate.is_dir():
        return False
    info_path = candidate / "Contents" / "Info.plist"
    executable = candidate / "Contents" / "MacOS" / executable_name
    if info_path.is_symlink() or executable.is_symlink() or not executable.is_file():
        return False
    if not info_path.is_file():
        return False
    try:
        with info_path.open("rb") as stream:
            info = plistlib.load(stream)
    except (OSError, ValueError, plistlib.InvalidFileException, ExpatError):
        return False
    if not isinstance(info, dict) or info.get("CFBundleExecutable") != executable_name:
        return False
    if bundle_identifier and info.get("CFBundleIdentifier") != bundle_identifier:
        return False
    return True


def steam_manifest_for_bundle(
    bundle_path: Path,
    *,
    steam_app_id: Optional[str],
    home: Path,
    default_app_dirname: Optional[str] = None,
    app_name: Optional[str] = None,
) -> Path:
    """Resolve the Steam `appmanifest_<id>.acf` matching `bundle_path`."""
    bundle = Path(bundle_path)
    if not steam_app_id:
        return home / "Library/Application Support/Steam/steamapps" / "appmanifest_unknown.acf"
    filename = f"appmanifest_{steam_app_id}.acf"
    for ancestor in bundle.parents:
        direct = ancestor / filename
        if direct.is_file():
            return direct
    if bundle.parent.name == "common":
        return bundle.parent.parent / filename
    if bundle.parent.parent.name == "common":
        return bundle.parent.parent.parent / filename
    if default_app_dirname and app_name:
        for lib_root, _ in steam_library_entries(home, steam_app_id):
            for steamapps in steamapps_candidates(lib_root):
                acf = steamapps / filename
                if acf.is_file():
                    install_dir = acf_install_dir(acf) or default_app_dirname
                    if (steamapps / "common" / install_dir / app_name).resolve() == bundle.resolve():
                        return acf
    return home / "Library/Application Support/Steam/steamapps" / filename


def resolve_steam_bundle_install(
    *,
    steam_app_id: Optional[str],
    app_dirname: str,
    app_name: str,
    executable_name: str,
    bundle_identifier: Optional[str] = None,
    located_bundle: Optional[Path] = None,
    located_executable: Optional[Path] = None,
    home: Optional[Path] = None,
) -> tuple[Path, Path, Path]:
    """Return `(app_bundle, executable, steam_manifest)` from live paths or Steam libraries."""
    effective_home = Path.home() if home is None else Path(home)
    if located_bundle is not None:
        bundle = Path(located_bundle)
        return (
            bundle,
            bundle / "Contents" / "MacOS" / executable_name,
            steam_manifest_for_bundle(
                bundle,
                steam_app_id=steam_app_id,
                home=effective_home,
                default_app_dirname=app_dirname,
                app_name=app_name,
            ),
        )
    if located_executable is not None:
        exe = Path(located_executable)
        if exe.parent.name == "MacOS" and exe.parent.parent.name == "Contents":
            bundle = exe.parent.parent.parent
            return (
                bundle,
                exe,
                steam_manifest_for_bundle(
                    bundle,
                    steam_app_id=steam_app_id,
                    home=effective_home,
                    default_app_dirname=app_dirname,
                    app_name=app_name,
                ),
            )

    filename = f"appmanifest_{steam_app_id}.acf" if steam_app_id else "appmanifest.acf"
    first_acf: Optional[tuple[Path, Path, Path]] = None
    for lib_root, _ in steam_library_entries(effective_home, steam_app_id):
        for steamapps in steamapps_candidates(lib_root):
            acf = steamapps / filename
            install_dir = acf_install_dir(acf) or app_dirname
            for candidate_dir in dict.fromkeys((install_dir, app_dirname)):
                candidate = steamapps / "common" / candidate_dir / app_name
                exe = candidate / "Contents" / "MacOS" / executable_name
                if is_complete_app_bundle(
                    candidate,
                    executable_name=executable_name,
                    bundle_identifier=bundle_identifier,
                ):
                    return candidate, exe, acf
            if first_acf is None and acf.is_file():
                candidate = steamapps / "common" / install_dir / app_name
                first_acf = (candidate, candidate / "Contents" / "MacOS" / executable_name, acf)
    if first_acf is not None:
        return first_acf

    default_steamapps = effective_home / "Library/Application Support/Steam/steamapps"
    default_app = default_steamapps / "common" / app_dirname / app_name
    return (
        default_app,
        default_app / "Contents" / "MacOS" / executable_name,
        default_steamapps / filename,
    )


def launch_steam_app(
    steam_launch_url: Optional[str],
    *,
    timeout_seconds: float,
    missing_message: str = "Module manifest is missing a valid steamAppId.",
    run: Optional[Callable[..., Any]] = None,
) -> None:
    """Launch a Steam app URL through `/usr/bin/open` under a bounded timeout."""
    if not steam_launch_url:
        raise RuntimeError(missing_message)
    runner = bounded_run if run is None else run
    runner(["/usr/bin/open", steam_launch_url], timeout_seconds, check=True)
