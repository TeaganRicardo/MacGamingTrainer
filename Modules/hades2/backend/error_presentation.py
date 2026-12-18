"""Hades II player-facing error identity.

A user-facing failure must be readable in every supported language, but the
backend does not know the Host language. So a Hades-owned failure carries a
stable presentation *key* on the wire; the shipped bilingual tables
(`Modules/hades2/frontend/Presentation/Localization/hades2.<lang>.json`) own the wording and
the Host resolves the key when it renders the message.

Python raise sites construct `Hades2PresentationError`, `Hades2ValueError`,
`Hades2RuntimeError`, or `SaveBatchValidationError` directly with their `key`,
`arguments`, and `diagnostic`. `REGISTRY` owns resident-Lua runtime text
resolution only, where errors arrive from inside the game as strings.
"""

from dataclasses import dataclass, field
import json
from pathlib import Path
import re
from typing import Sequence

from core.adapter import AdapterError
from core.errors import PresentableError


@dataclass(frozen=True)
class Hades2PresentationKey:
    """A language-neutral player-facing message identity.

    `key` resolves in every shipped language. `arguments` fill its `{n}`
    placeholders and are runtime values, not copy: a game display name, a
    process name, or a raw tool error.
    """

    key: str
    arguments: Sequence[str] = field(default_factory=tuple)

    def render(self, template: str) -> str:
        """Fill this key's template with its arguments."""
        result = template
        for index, argument in enumerate(self.arguments):
            result = result.replace('{%d}' % index, argument)
        return result


class Hades2PresentationError(AdapterError):
    """A Hades failure whose player-facing value is a presentation key.

    `presentation` is the key and `diagnostic` keeps the readable text.
    `arguments` fills the key's `{n}` placeholders and travels alongside the
    key in the Core-owned `error.arguments` envelope field, so the Host can
    render the module's own sentence in the player's language.
    """

    def __init__(self, code, key, arguments=(), *, diagnostic=None):
        # Routed through the Core constructor so every AdapterError exposes one
        # shape for `arguments`; assigning it here produced a second one.
        super().__init__(code, key, diagnostic=diagnostic, arguments=arguments)


class Hades2ValueError(PresentableError, ValueError):
    """Validation failure carrying a Hades-owned presentation key."""

    def __init__(self, key: str, diagnostic: str, arguments=(), *, code: str = 'invalid_request'):
        super().__init__(code, key, diagnostic=diagnostic, arguments=arguments, message=diagnostic)


class Hades2RuntimeError(PresentableError, RuntimeError):
    """System/preparation failure carrying a Hades-owned presentation key."""

    def __init__(self, key: str, diagnostic: str, arguments=(), *, code: str = 'invalid_request'):
        super().__init__(code, key, diagnostic=diagnostic, arguments=arguments, message=diagnostic)


class SaveBatchValidationError(Hades2ValueError):
    """Staged Save Editor batch rejection with category and optional action IDs."""

    def __init__(self, key: str, diagnostic: str, category: str, action_ids=()):
        super().__init__(key, diagnostic)
        self.batch_category = category
        self.action_ids = tuple(sorted(set(action_ids)))


# The active Swift generator reads the same ordered rules without importing this adapter.
_registry = json.loads((Path(__file__).resolve().parents[1] / "data/runtime_error_registry.json").read_text(encoding="utf-8"))
REGISTRY = _registry["rules"]
RUNTIME_FALLBACK_KEY = _registry["fallbackKey"]


def check_registry(registry=None) -> list:
    """Return structural problems in the resident-Lua runtime registry, if any."""
    registry = REGISTRY if registry is None else registry
    problems = []
    seen_literals = {}
    for index, rule in enumerate(registry):
        shape = rule.get('match')
        if shape not in ('literal', 'prefix', 'regex'):
            problems.append(f'rule {index} has unsupported match shape {shape!r}')
        elif shape == 'literal':
            message = rule['message']
            if message in seen_literals:
                problems.append(
                    f'rule {index} repeats the literal {message!r} from rule '
                    f'{seen_literals[message]}; the first is unreachable'
                )
            seen_literals[message] = index
        elif shape == 'prefix':
            if not rule['prefix']:
                problems.append(f'rule {index} has an empty prefix, which matches everything')
        elif shape == 'regex':
            try:
                re.compile(rule['pattern'])
            except re.error as exc:
                problems.append(f'rule {index} has an invalid pattern: {exc}')
        if not rule.get('key'):
            problems.append(f'rule {index} has no key')
        runtime = rule.get('runtime')
        if not isinstance(runtime, dict):
            problems.append(f'rule {index} must declare runtime provenance')
        else:
            commands = runtime.get('commands')
            if commands != '*' and not (
                isinstance(commands, (list, tuple))
                and commands
                and all(isinstance(command, str) and command for command in commands)
            ):
                problems.append(f'rule {index} has invalid runtime commands')
            producer = runtime.get('producer')
            if (
                not isinstance(producer, dict)
                or producer.get('kind') not in ('command', 'helper')
                or not producer.get('name')
            ):
                problems.append(f'rule {index} has invalid runtime producer')
            if shape == 'regex' and not runtime.get('sample'):
                problems.append(f'rule {index} runtime regex has no concrete sample')
    return problems


def _unreachable(registry) -> list:
    """Rules shadowed by an earlier rule, reported with the rule that shadows."""
    shadowed = []
    for index, rule in enumerate(registry):
        if rule['match'] != 'prefix':
            continue
        for earlier in registry[:index]:
            if earlier['match'] == 'prefix' and rule['prefix'].startswith(earlier['prefix']):
                shadowed.append((index, earlier['prefix']))
                break
    return shadowed


def _runtime_scope_matches(rule, command):
    runtime = rule.get('runtime')
    if not isinstance(runtime, dict):
        return False
    commands = runtime.get('commands')
    return commands == '*' or (isinstance(commands, (list, tuple)) and command in commands)


def runtime_presentation_for(command, message):
    """Resolve one resident-runtime failure from the declarative runtime registry."""
    if not isinstance(message, str) or not message:
        return RUNTIME_FALLBACK_KEY, ()
    for rule in REGISTRY:
        if not _runtime_scope_matches(rule, command):
            continue
        shape = rule['match']
        if shape == 'literal':
            if message == rule['message']:
                return rule['key'], ()
            continue
        if shape == 'prefix':
            prefix = rule['prefix'].rstrip()
            if not message.startswith(prefix):
                continue
            remainder = message[len(prefix) :].strip()
            arguments = (remainder,) if rule.get('argument') == 'remainder' else ()
            return rule['key'], arguments
        if shape == 'regex':
            match = re.match(rule['pattern'], message)
            if match is None:
                continue
            arguments = tuple(group or '' for group in match.groups())
            if rule.get('argument') == 'absent':
                arguments = ()
            return rule['key'], arguments
    return RUNTIME_FALLBACK_KEY, ()
