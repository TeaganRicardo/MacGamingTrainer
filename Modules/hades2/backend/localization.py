"""Installed Hades II localization lookup.

Only text/resource discovery belongs here; trainer preparation and save restore
do not depend on localization.
"""

from contextlib import contextmanager
from contextvars import ContextVar
import re
from pathlib import Path
import threading

from .config import GAME_APP

_DEFAULT_GAME_APP = GAME_APP
_CACHE_LOCK = threading.RLock()
_OFFICIAL_TEXT_CACHE = {}
_OFFICIAL_DESCRIPTION_CACHE = {}
_RESOLVED_GAME_APP = None
_PREWARMED_GAMES = set()
_SIGNATURE_SCOPE = ContextVar("hades2_localization_signature_scope", default=None)


@contextmanager
def signature_scope():
    """Deduplicate repeated SJSON/Lua stat signature checks within one localization pass."""
    current = _SIGNATURE_SCOPE.get()
    if current is not None:
        yield current
        return
    token = _SIGNATURE_SCOPE.set({})
    try:
        yield _SIGNATURE_SCOPE.get()
    finally:
        _SIGNATURE_SCOPE.reset(token)


def invalidate_display_names():
    """A new resident/source generation must resolve installed text afresh."""
    global _RESOLVED_GAME_APP
    with _CACHE_LOCK:
        _RESOLVED_GAME_APP = None
        _OFFICIAL_TEXT_CACHE.clear()
        _OFFICIAL_DESCRIPTION_CACHE.clear()
        _PREWARMED_GAMES.clear()


def _resolve_game_app(game_path=None):
    global _RESOLVED_GAME_APP
    if game_path is not None:
        return Path(game_path)
    if GAME_APP != _DEFAULT_GAME_APP:
        return Path(GAME_APP)
    with _CACHE_LOCK:
        # Some tests clear _OFFICIAL_TEXT_CACHE directly without calling invalidate_display_names().
        if not _OFFICIAL_TEXT_CACHE:
            _RESOLVED_GAME_APP = None
        if _RESOLVED_GAME_APP is not None:
            if _RESOLVED_GAME_APP.exists():
                return _RESOLVED_GAME_APP
            invalidate_display_names()
    from .preparation import resolve_paths

    # Unpinned live lookups prefer the active game bundle. Offline Save Editor
    # callers resolve their install without a process probe and pass it explicitly.
    game = resolve_paths()[0]
    with _CACHE_LOCK:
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
    previous = None
    while previous != value:
        previous = value
        value = _BRACE_MARKUP.sub('', value)
    value = _MARKUP_TOKEN.sub('', value)
    value = value.replace('{', '').replace('}', '')
    value = re.sub(r'\s{2,}', ' ', value)
    value = re.sub(r'\s+([,，。.!！?？:：;；])', r'\1', value)
    value = re.sub(r'\s*·\s*', ' · ', value)
    return value.strip(' \t\r\n·')


# The approved text families describe game content. Dialogue/Codex prose and
# patch notes are not substitute effect descriptions, even on an ID collision.
_DESCRIPTION_FILES = ('HelpText', 'TraitText', 'ScreenText', 'MiscText')
_DESCRIPTION_TOKEN = re.compile(r'\{([^{}]*)\}')
_DESCRIPTION_ICONS = {
    'Currency': 'Money',
    'Health': 'Health',
    'HealthUp': 'HealthUp',
    'Mana': 'Mana',
    'ManaUp': 'ManaUp',
    'ManaCrystal': 'Grasp',
    'Armor': 'Armor',
}
_LITERAL_ICONS = {
    'Omega': 'Ω',
    'Omega_NoTooltip': 'Ω',
    'Slash': '/',
    'DivLong': '\n',
    'DivShort': '\n',
}


def _render_official_description(raw, names, language, garden_seed_grow_times=None):
    # Keyword terms can carry semantic glyphs that the compact title lexer
    # intentionally strips. Preserve Omega here rather than calling it Moves.
    def keyword(identifier):
        return names.get(identifier)

    garden_seed_grow_times = garden_seed_grow_times or {}
    unavailable = False

    def substitute(match):
        nonlocal unavailable
        token = match.group(1)
        if token.startswith('#') or token in {'RU', 'CF'}:
            return ''
        if token.startswith('$Keywords.'):
            identifier = token[len('$Keywords.') :].split(':', 1)[0]
            name = keyword(identifier)
            if name:
                return name
        if token.startswith('$ResourceData.') and token.endswith('.Name'):
            identifier = token[len('$ResourceData.') : -len('.Name')]
            name = names.get(identifier)
            if name:
                return name
        if token.startswith('$GardenData.Seeds.') and token.endswith('.GrowTimeMax'):
            identifier = token[len('$GardenData.Seeds.') : -len('.GrowTimeMax')]
            value = garden_seed_grow_times.get(identifier)
            if value is not None:
                return str(int(value)) if float(value).is_integer() else str(value)
        if token.startswith('!Icons.'):
            icon = token[len('!Icons.') :].removesuffix('_NoTooltip')
            if icon in _LITERAL_ICONS:
                return _LITERAL_ICONS[icon]
            # GrowTimeMax is measured in native TimeTicks, not seconds. Preserve
            # the clock symbol instead of inventing a human time unit.
            if icon == 'Clock':
                return '◷'
            name = names.get(_DESCRIPTION_ICONS.get(icon, icon))
            if name:
                # Avoid spelling an icon's label twice when the native text
                # immediately repeats it as a word or ResourceData name.
                tail = match.string[match.end() :].lstrip()
                while tail.startswith('{#') and '}' in tail:
                    tail = tail[tail.index('}') + 1 :].lstrip()
                resource_name = re.match(r'\{\$ResourceData\.([A-Za-z0-9_]+)\.Name\}', tail)
                if resource_name and names.get(resource_name.group(1)) == name:
                    return ''
                if tail.startswith(name):
                    next_character = tail[len(name) : len(name) + 1]
                    if not next_character or not next_character.isalnum():
                        return ''
                return ' ' + name + ' '
        # Values depend on native tooltip context (rarity, level, run state).
        # Never evaluate game expressions or borrow a value from another row.
        unavailable = True
        implicit_percent = token.endswith(':P') and match.string[match.end() : match.end() + 1] != '%'
        return '…%' if implicit_percent else '…'

    rendered = raw
    while (updated := _DESCRIPTION_TOKEN.sub(substitute, rendered)) != rendered:
        rendered = updated
    rendered = rendered.replace('\r\n', '\n').replace('\r', '\n')
    lines = [re.sub(r'[ \t]+', ' ', line).strip() for line in rendered.split('\n')]
    text = re.sub(r'\n{3,}', '\n\n', '\n'.join(lines)).strip()
    text = re.sub(r' +([,，。.!！?？:：;；])', r'\1', text)
    if language == 'zh-CN':
        # Native Chinese records sometimes retain spaces around icon/resource
        # tokens. Once both sides resolve to CJK text, keep Chinese typography
        # compact instead of exposing an artificial gap between characters.
        text = re.sub(r'(?<=[\u3400-\u9fff])[ \t]+(?=[\u3400-\u9fff])', '', text)
    if language == 'en':
        text = re.sub(r'(…%?)(?=[A-Za-z])', r'\1 ', text)
    if not any(character.isalnum() for character in text):
        return None
    if '{' in text or '}' in text:
        # Malformed source: do not leak a partial template as official text.
        return None
    return {'text': text, 'unavailableValues': unavailable}


def _garden_data_paths(game):
    return (
        game / 'Contents/Resources/Content/Scripts/GardenData.lua',
        game / 'Contents/Resources/Scripts/GardenData.lua',
    )


def _load_garden_seed_grow_times(paths):
    path = next((candidate for candidate in paths if candidate.is_file()), None)
    if path is None:
        return {}
    try:
        source = path.read_text(encoding='utf-8-sig', errors='replace')
    except OSError:
        return {}
    seeds = re.search(r'(?m)^\tSeeds\s*=\s*\{([\s\S]*?)^\t\}', source)
    if not seeds:
        return {}
    result = {}
    entries = re.finditer(
        r'(?m)^\t\t([A-Za-z0-9_]+)\s*=\s*\{([\s\S]*?)(?=^\t\t[A-Za-z0-9_]+\s*=\s*\{|\Z)',
        seeds.group(1),
    )
    for entry in entries:
        growth = re.search(r'(?m)^\t\t\tGrowTimeMax\s*=\s*(\d+(?:\.\d+)?)\s*,?', entry.group(2))
        if growth:
            value = float(growth.group(1))
            if value >= 0 and value.is_integer():
                result[entry.group(1)] = int(value)
    return result


def _source_signature(paths):
    scope = _SIGNATURE_SCOPE.get()
    if scope is not None and paths in scope:
        return scope[paths]
    signature = []
    for path in paths:
        try:
            stat = path.stat()
            signature.append((stat.st_dev, stat.st_ino, stat.st_mtime_ns, stat.st_size))
        except OSError:
            signature.append(None)
    result = tuple(signature)
    if scope is not None:
        scope[paths] = result
    return result


class _DescriptionIndex:
    def __init__(self, descriptions, inherited_from, names, raw_names, language, source_paths, garden_seed_grow_times):
        self.source_paths = source_paths
        self.source_signature = _source_signature(source_paths)
        self.descriptions = descriptions
        self.inherited_from = inherited_from
        self.names = {
            **names,
            **{
                identifier: _clean_display_name(re.sub(r'\{!Icons\.Omega(?:_NoTooltip)?\}', 'Ω', value))
                for identifier, value in raw_names.items()
                if '{!Icons.Omega' in value
            },
        }
        self.language = language
        self.garden_seed_grow_times = garden_seed_grow_times
        self.rendered = {}

    def get(self, identifier):
        if identifier in self.rendered:
            return self.rendered[identifier]
        current = identifier
        seen = set()
        description = None
        while current and current not in seen:
            seen.add(current)
            if current in self.descriptions:
                description = _render_official_description(
                    self.descriptions[current], self.names, self.language, self.garden_seed_grow_times
                )
                if description is not None:
                    description['textId'] = current
                break
            current = self.inherited_from.get(current)
        self.rendered[identifier] = description
        return description


def _load_official_display_names(language, game):
    cache_key = (str(game), language)
    with _CACHE_LOCK:
        index = _OFFICIAL_DESCRIPTION_CACHE.get(cache_key)
        if index is not None and index.source_signature != _source_signature(index.source_paths):
            _OFFICIAL_DESCRIPTION_CACHE.pop(cache_key, None)
            _OFFICIAL_TEXT_CACHE.pop(cache_key, None)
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
    garden_data_paths = _garden_data_paths(game)
    source_paths = {game, *(root / language for root in roots), *garden_data_paths}
    garden_seed_grow_times = _load_garden_seed_grow_times(garden_data_paths)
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
    description_pattern = re.compile(r'\bDescription\s*=\s*"((?:\\.|[^"\\])*)"')
    inherited_from = {}
    descriptions = {}
    description_parents = {}
    objectives = {}
    raw_names = {}
    for path in files:
        try:
            text = path.read_text(encoding='utf-8-sig', errors='replace')
        except OSError:
            continue
        allow_descriptions = any(
            path.name in (f'{family}.{language}.sjson', f'{family}.sjson') for family in _DESCRIPTION_FILES
        )
        if allow_descriptions:
            source_paths.add(path)
        ids = list(id_pattern.finditer(text))
        for index, match in enumerate(ids):
            identifier = _sjson_unescape(match.group(1))
            end = ids[index + 1].start() if index + 1 < len(ids) else min(len(text), match.end() + 8192)
            display = display_pattern.search(text, match.end(), end)
            if display and identifier not in names:
                display_name = _sjson_unescape(display.group(1))
                raw_names[identifier] = display_name
                names[identifier] = _clean_display_name(display_name)
                if identifier.startswith('Objective_'):
                    objectives[identifier] = display_name
            if allow_descriptions and identifier not in descriptions:
                description = description_pattern.search(text, match.end(), end)
                if description:
                    descriptions[identifier] = _sjson_unescape(description.group(1))
            inherit = inherit_pattern.search(text, match.end(), end)
            if inherit:
                parent = _sjson_unescape(inherit.group(1))
                inherited_from.setdefault(identifier, parent)
                if allow_descriptions:
                    description_parents.setdefault(identifier, parent)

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
        title = re.sub(r'\{\$Keywords\.([A-Za-z0-9_]+)\}', lambda match: names.get(match.group(1), ''), title)
        names[identifier] = _clean_display_name(title.replace('{!Icons.Omega}', 'Ω'))

    if names or descriptions:
        description_index = _DescriptionIndex(
            descriptions,
            description_parents,
            names,
            raw_names,
            language,
            tuple(sorted(source_paths)),
            garden_seed_grow_times,
        )
        with _CACHE_LOCK:
            _OFFICIAL_TEXT_CACHE[cache_key] = names
            _OFFICIAL_DESCRIPTION_CACHE[cache_key] = description_index
    return names


def prewarm_async(game_path=None):
    """Parse game text tables in the background so first status localization is instant."""
    game = _resolve_game_app(game_path)
    key = str(game)
    with _CACHE_LOCK:
        if key in _PREWARMED_GAMES or not game.exists():
            return
        if (key, 'zh-CN') in _OFFICIAL_TEXT_CACHE and (key, 'en') in _OFFICIAL_TEXT_CACHE:
            _PREWARMED_GAMES.add(key)
            return
        _PREWARMED_GAMES.add(key)

    def _warm():
        try:
            _load_official_display_names('zh-CN', game)
            _load_official_display_names('en', game)
        except OSError:
            pass

    threading.Thread(target=_warm, name='mgt-h2-localization-prewarm', daemon=True).start()


def official_display_names(identifiers, language='zh-CN', game_path=None):
    mapping = _load_official_display_names(str(language), _resolve_game_app(game_path))
    return {identifier: mapping[identifier] for identifier in identifiers if identifier in mapping}


def official_descriptions(identifiers, language='zh-CN', game_path=None):
    language = str(language)
    game = _resolve_game_app(game_path)
    cache_key = (str(game), language)
    _load_official_display_names(language, game)
    with _CACHE_LOCK:
        index = _OFFICIAL_DESCRIPTION_CACHE.get(cache_key)
        text_present = cache_key in _OFFICIAL_TEXT_CACHE
    if index is None or not text_present:
        return {}
    return {identifier: value for identifier in identifiers if (value := index.get(identifier)) is not None}
