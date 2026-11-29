"""Installed Hades II localization lookup.

Only text/resource discovery belongs here; trainer preparation and save restore
do not depend on localization.
"""
import re
from pathlib import Path

from .config import GAME_APP

_DEFAULT_GAME_APP = GAME_APP
_OFFICIAL_TEXT_CACHE = {}
_RESOLVED_GAME_APP = None


def invalidate_display_names():
    """A new resident/source generation must resolve installed text afresh."""
    global _RESOLVED_GAME_APP
    _RESOLVED_GAME_APP = None
    _OFFICIAL_TEXT_CACHE.clear()


def _resolve_game_app(game_path=None):
    global _RESOLVED_GAME_APP
    if game_path is not None:
        return Path(game_path)
    if GAME_APP != _DEFAULT_GAME_APP:
        return Path(GAME_APP)
    # Some tests clear _OFFICIAL_TEXT_CACHE directly without calling invalidate_display_names().
    if not _OFFICIAL_TEXT_CACHE:
        _RESOLVED_GAME_APP = None
    if _RESOLVED_GAME_APP is not None:
        if _RESOLVED_GAME_APP.exists():
            return _RESOLVED_GAME_APP
        invalidate_display_names()
    from .preparation import resolve_paths
    game = resolve_paths()[0]
    if game.exists():
        _RESOLVED_GAME_APP = game
    return game

def _sjson_unescape(value):
    # Match the source once so an escaped backslash cannot start another escape.
    escapes = {'"': '"', 'n': '\n', 'r': '\r', 't': '\t', '\\': '\\'}
    return re.sub(r'\\(["nrt\\])', lambda match: escapes[match.group(1)], value)

_MARKUP_TOKEN = re.compile(r'\{#[A-Za-z0-9_]+\}|[（(]\s*#[A-Za-z0-9_]+\s*[)）]|(?<!\w)#[A-Za-z][A-Za-z0-9_]*(?!\w)')
_BRACE_MARKUP = re.compile(r'\{[^{}]*\}')

def _clean_display_name(value):
    # DisplayName strings are presentation labels, not dialogue templates.
    # Any brace-delimited control/format token is unrenderable in the trainer
    # and should never leak into picker labels (e.g. {#Emph}, {#Echo}).
    previous=None
    while previous!=value:
        previous=value
        value=_BRACE_MARKUP.sub('',value)
    value = _MARKUP_TOKEN.sub('', value)
    value = value.replace('{','').replace('}','')
    value = re.sub(r'\s{2,}', ' ', value)
    value = re.sub(r'\s+([,，。.!！?？:：;；])', r'\1', value)
    value = re.sub(r'\s*·\s*', ' · ', value)
    return value.strip(' \t\r\n·')

def _load_official_display_names(language, game_path=None):
    language = str(language)
    game = _resolve_game_app(game_path)
    cache_key = (str(game), language)
    cached = _OFFICIAL_TEXT_CACHE.get(cache_key)
    if cached is not None:
        return cached
    names = {}
    if not game.exists():
        return names
    roots = [
        game / 'Contents/Resources/Content/Game/Text',
        game / 'Contents/Resources/Game/Text',
        game / 'Contents/Resources/Content/Text',
    ]
    roots = [root for root in roots if root.exists()] or [game]
    candidates = set()
    try:
        for root in roots:
            for path in root.rglob('*.sjson'):
                if path.name.endswith(f'.{language}.sjson') or language in path.parts:
                    candidates.add(path)
        files = sorted(candidates)
    except OSError:
        files = []
    id_pattern = re.compile(r'\bId\s*=\s*"((?:\\.|[^"\\])*)"')
    display_pattern = re.compile(r'\bDisplayName\s*=\s*"((?:\\.|[^"\\])*)"')
    inherit_pattern = re.compile(r'\bInheritFrom\s*=\s*(?:\{\s*)?"((?:\\.|[^"\\])*)"')
    inherited_from = {}
    objectives = {}
    for path in files:
        try:
            text = path.read_text(encoding='utf-8-sig', errors='replace')
        except OSError:
            continue
        ids = list(id_pattern.finditer(text))
        for index, match in enumerate(ids):
            identifier = _sjson_unescape(match.group(1))
            end = ids[index + 1].start() if index + 1 < len(ids) else min(len(text), match.end() + 8192)
            display = display_pattern.search(text, match.end(), end)
            if display and identifier not in names:
                display_name = _sjson_unescape(display.group(1))
                names[identifier] = _clean_display_name(display_name)
                if identifier.startswith('Objective_'):
                    objectives[identifier] = display_name
            inherit = inherit_pattern.search(text, match.end(), end)
            if inherit and identifier not in inherited_from:
                inherited_from[identifier] = _sjson_unescape(inherit.group(1))

    # Hades text records use SJSON inheritance for presentation identity. Many
    # mounted runtime traits (notably Arcana, Well and persistent Keepsake
    # variants) intentionally omit their own DisplayName and inherit the exact
    # native title from a parent record. Resolve that chain here rather than
    # manufacturing Trainer names for game-owned terminology.
    resolving = set()
    def resolve(identifier):
        direct = names.get(identifier)
        if isinstance(direct, str) and direct:
            return direct
        parent = inherited_from.get(identifier)
        if not parent or identifier in resolving:
            return None
        resolving.add(identifier)
        resolved = resolve(parent)
        resolving.discard(identifier)
        if isinstance(resolved, str) and resolved:
            names[identifier] = resolved
            return resolved
        return None

    for identifier in inherited_from:
        resolve(identifier)

    for identifier, objective in objectives.items():
        # Tutorial labels precede their controller instructions. Preserve the
        # named action, keyword references and Omega identity in the editor.
        title = objective.split('{!Icons.ObjectiveSeparator}', 1)[0]
        title = re.sub(r'\{\$Keywords\.([A-Za-z0-9_]+)\}',
                       lambda match: names.get(match.group(1), ''), title)
        names[identifier] = _clean_display_name(title.replace('{!Icons.Omega}', 'Ω'))

    _OFFICIAL_TEXT_CACHE[cache_key] = names
    return names

def official_display_names(identifiers, language='zh-CN', game_path=None):
    mapping = _load_official_display_names(language, game_path=game_path)
    return {identifier: mapping[identifier] for identifier in identifiers if identifier in mapping}
