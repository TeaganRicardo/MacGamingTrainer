"""Installed Hades II localization lookup.

Only text/resource discovery belongs here; trainer preparation and save restore
do not depend on localization.
"""

from dataclasses import dataclass
import hashlib
import re
from pathlib import Path

from .config import GAME_APP

_DEFAULT_GAME_APP = GAME_APP
_OFFICIAL_TEXT_CACHE = {}
_RESOLVED_GAME_APP = None


def invalidate_display_names():
    """Forget the selected installation and its text."""
    global _RESOLVED_GAME_APP
    _RESOLVED_GAME_APP = None
    _OFFICIAL_TEXT_CACHE.clear()


def revalidate_display_names():
    """A resident reset retires live data, but only requires rechecking installed text."""
    global _RESOLVED_GAME_APP
    _RESOLVED_GAME_APP = None
    for cached in _OFFICIAL_TEXT_CACHE.values():
        cached.needs_validation = True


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

    # Unpinned live lookups prefer the active game bundle. Offline Save Editor
    # callers resolve their install without a process probe and pass it explicitly.
    game = resolve_paths()[0]
    if game.exists():
        _RESOLVED_GAME_APP = game
    return game


def _sjson_unescape(value):
    if '\\' not in value:
        return value
    # Match the source once so an escaped backslash cannot start another escape.
    escapes = {'"': '"', 'n': '\n', 'r': '\r', 't': '\t', '\\': '\\'}
    return re.sub(r'\\(["nrt\\])', lambda match: escapes[match.group(1)], value)


_MARKUP_TOKEN = re.compile(r'\{#[A-Za-z0-9_]+\}|[（(]\s*#[A-Za-z0-9_]+\s*[)）]|(?<!\w)#[A-Za-z][A-Za-z0-9_]*(?!\w)')
_BRACE_MARKUP = re.compile(r'\{[^{}]*\}')
# Plain labels need trimming only. All internal space fixes start with
# whitespace before another space or punctuation.
_DISPLAY_FORMAT = re.compile(r'[{}#·]|\s\W')


def _clean_display_name(value):
    if not _DISPLAY_FORMAT.search(value):
        return value.strip(' \t\r\n·')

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


def _decode_source(raw):
    # Match Path.read_text's universal newlines before the display-name lexer.
    return raw.decode('utf-8-sig', errors='replace').replace('\r\n', '\n').replace('\r', '\n')


def _garden_seed_grow_times(source):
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
    signature = []
    for path in paths:
        try:
            stat = path.stat()
            signature.append((stat.st_dev, stat.st_ino, stat.st_mtime_ns, stat.st_ctime_ns, stat.st_size))
        except OSError:
            signature.append(None)
    return tuple(signature)


class _InstalledTextIndex:
    def __init__(self, descriptions, inherited_from, names, raw_names, language, garden_seed_grow_times):
        self.display_names = names
        self.descriptions = descriptions
        self.inherited_from = inherited_from
        self.keywords = {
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
                    self.descriptions[current], self.keywords, self.language, self.garden_seed_grow_times
                )
                if description is not None:
                    description['textId'] = current
                break
            current = self.inherited_from.get(current)
        self.rendered[identifier] = description
        return description


@dataclass
class _CachedText:
    index: _InstalledTextIndex
    content_signature: tuple
    watched: tuple
    watch_signature: tuple
    unreadable: tuple
    needs_validation: bool = False


def _source_bytes(path):
    try:
        return path.read_bytes()
    except OSError:
        return None


def _installed_text(language, game):
    cache_key = (str(game), language)
    cached = _OFFICIAL_TEXT_CACHE.get(cache_key)
    # Keep the existing small per-lookup watch list. Enumerate and hash *all*
    # inputs only on first use, a resident boundary, or a changed watched path.
    if (
        cached is not None
        and not cached.needs_validation
        and cached.watch_signature == _source_signature(cached.watched)
        # Retry only failed inputs: a transient error may clear without a stat change.
        and all(_source_bytes(path) is None for path in cached.unreadable)
    ):
        return cached.index
    _OFFICIAL_TEXT_CACHE.pop(cache_key, None)
    if not game.exists():
        return None
    roots = [
        game / 'Contents/Resources/Content/Game/Text',
        game / 'Contents/Resources/Game/Text',
        game / 'Contents/Resources/Content/Text',
    ]
    garden_data_paths = _garden_data_paths(game)
    garden = next((path for path in garden_data_paths if path.is_file()), None)
    candidates = set()
    try:
        for root in [root for root in roots if root.exists()] or [game]:
            for path in root.rglob('*.sjson'):
                if path.name.endswith(f'.{language}.sjson') or language in path.parts:
                    candidates.add(path)
    except OSError:
        return None
    description_paths = {
        path
        for path in candidates
        if any(path.name in (f'{family}.{language}.sjson', f'{family}.sjson') for family in _DESCRIPTION_FILES)
    }
    watched = (game, *roots, *(root / language for root in roots), *garden_data_paths, *description_paths)
    quick_signature = _source_signature(watched)
    if garden is not None:
        candidates.add(garden)
    sources = {path: raw for path in sorted(candidates) if (raw := _source_bytes(path)) is not None}
    unreadable = tuple(candidates - sources.keys())
    # Fingerprint the exact bytes the parser will consume, including name-only
    # files used by inheritance, keywords and resource references in hover text.
    signature = tuple((path, hashlib.sha256(raw).digest()) for path, raw in sources.items())
    if cached is not None and cached.content_signature == signature:
        index = cached.index
    else:
        garden_data = _decode_source(sources.pop(garden, b''))
        index = _build_text_index(language, sources, description_paths, _garden_seed_grow_times(garden_data))
    if index.display_names or index.descriptions or unreadable:
        extra = tuple(path for path in unreadable if path not in watched)
        _OFFICIAL_TEXT_CACHE[cache_key] = _CachedText(
            index, signature, watched + extra, quick_signature + _source_signature(extra), unreadable
        )
    return index


def _sjson_field(name, prefix=''):
    # Start with the literal so re can skip directly to the next candidate.
    # Checking its left word boundary afterwards still rejects e.g. SourceId.
    # Consume quoted text in runs, stopping only at escapes and closing quotes.
    return re.compile(rf'{name}(?<!\w{name})\s*=\s*' + prefix + r'"([^"\\]*(?:\\.[^"\\]*)*)"')


_ID = _sjson_field('Id')
_DISPLAY_NAME = _sjson_field('DisplayName')
_INHERIT_FROM = _sjson_field('InheritFrom', r'(?:\{\s*)?')
_DESCRIPTION = _sjson_field('Description')


def _build_text_index(language, sources, description_paths, garden_seed_grow_times):
    names = {}
    inherited_from = {}
    descriptions = {}
    description_parents = {}
    objectives = {}
    raw_names = {}
    for path, raw in sources.items():
        text = _decode_source(raw)
        allow_descriptions = path in description_paths
        ids = list(_ID.finditer(text))
        for index, match in enumerate(ids):
            identifier = _sjson_unescape(match.group(1))
            end = ids[index + 1].start() if index + 1 < len(ids) else min(len(text), match.end() + 8192)
            display = _DISPLAY_NAME.search(text, match.end(), end)
            if display and identifier not in names:
                display_name = _sjson_unescape(display.group(1))
                raw_names[identifier] = display_name
                names[identifier] = _clean_display_name(display_name)
                if identifier.startswith('Objective_'):
                    objectives[identifier] = display_name
            if allow_descriptions and identifier not in descriptions:
                description = _DESCRIPTION.search(text, match.end(), end)
                if description:
                    descriptions[identifier] = _sjson_unescape(description.group(1))
            inherit = _INHERIT_FROM.search(text, match.end(), end)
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

    return _InstalledTextIndex(descriptions, description_parents, names, raw_names, language, garden_seed_grow_times)


def official_text(name_ids, description_ids, language='zh-CN', game_path=None):
    """Resolve names and descriptions from the same verified text index."""
    index = _installed_text(str(language), _resolve_game_app(game_path))
    if index is None:
        return {}, {}
    names = index.display_names
    selected_names = {identifier: names[identifier] for identifier in name_ids if identifier in names}
    selected_descriptions = {
        identifier: value.copy() for identifier in description_ids if (value := index.get(identifier)) is not None
    }
    return selected_names, selected_descriptions


def official_display_names(identifiers, language='zh-CN', game_path=None):
    names, _ = official_text(identifiers, (), language, game_path)
    return names


def official_descriptions(identifiers, language='zh-CN', game_path=None):
    _, descriptions = official_text((), identifiers, language, game_path)
    return descriptions
