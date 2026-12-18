"""Static check for authored Swift diagnostics, separate from UI/content localization."""

import re

# Swift literals (including multiline and extended delimiters) and comments.
# A fixed-only subtree is checked even when a message reaches a sink via a name.
_TOKENS = re.compile(
    r'//[^\n]*|/\*[\s\S]*?\*/|'
    r'(?P<hash>#+)(?P<quote>"""|")(?P<raw>[\s\S]*?)(?P=quote)(?P=hash)|'
    r'"""(?P<multiline>[\s\S]*?)"""|"(?P<string>(?:\\.|[^"\\\n])*)"'
)
_CJK = re.compile(r"[\u3400-\u9fff\uf900-\ufaff\U00020000-\U000323af\u3000-\u303f\uff01-\uff60]")
_SINK = re.compile(
    r"\b(?:onLog|backendLog|logClientFailure|reportProtocolError|protocolViolation|log|appendLog|"
    r"NSLog|os_log|fputs|standardError\.write)\??\s*\(\s*|\bdiagnostic\s*:\s*"
)


def _contains_cjk(value: str, hashes: str) -> bool:
    escape = re.escape("\\" + hashes)
    # Consume escaped backslashes first so a literal \u sequence is not decoded.
    value = re.sub(escape + r"(?:\\|u\{([0-9a-fA-F]{1,8})\})",
                   lambda m: chr(int(m[1], 16)) if m[1] and int(m[1], 16) <= 0x10ffff else "",
                   value)
    return _CJK.search(value) is not None


def _expression_end(code: str, begin: int, *, call: bool) -> int:
    depth = 0
    for index in range(begin, len(code)):
        char = code[index]
        if char in "([{":
            depth += 1
        elif char in ")]}":
            if depth == 0:
                return index
            depth -= 1
        elif char == "," and depth == 0 and not call:
            return index
    return len(code)


def chinese_diagnostics(source: str, *, fixed_only: bool = False) -> list[int]:
    """Return source lines of authored CJK literals.

    Direct call/argument coverage in mixed UI/worker files is deliberately
    separate from the fixed-only scope; dynamic user data is not an input to
    this check. This is a lexical guard, not whole-program dataflow analysis.
    """
    masked = list(source)
    candidates = []
    for token in _TOKENS.finditer(source):
        if token[0].startswith(("//", "/*")):
            pass
        else:
            value = next(token[key] for key in ("raw", "multiline", "string") if token[key] is not None)
            if _contains_cjk(value, token["hash"] or ""):
                candidates.append(token.start())
        masked[token.start():token.end()] = ["\n" if char == "\n" else " " for char in token[0]]
    if not candidates:
        return []
    code = "".join(masked)
    spans = []
    for sink in _SINK.finditer(code):
        # The whitespace match can run over a blanked first literal.
        begin = sink.start() + len(sink[0].rstrip())
        spans.append((begin, _expression_end(code, begin, call=code[begin - 1] == "(")))
    return [source.count("\n", 0, pos) + 1 for pos in candidates
            if fixed_only or any(begin <= pos < end for begin, end in spans)]
