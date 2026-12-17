"""Scan passive Lua and SJSON table declarations without executing them."""

import re

ASSIGN = re.compile(r"(?m)^[ \t]*([A-Za-z_][A-Za-z_0-9]*)[ \t]*=[ \t]*(?:\r?\n[ \t]*)?(\{)")


def mask_source(text, *, lua):
    """Keep braces and identifiers, mask comments and literals at fixed offsets."""
    chars = list(text)
    i, end = 0, len(text)
    while i < end:
        start = i
        if text[i] in ('"', "'"):
            quote = text[i]
            i += 1
            while i < end:
                if text[i] == "\\":
                    i += 2
                elif text[i] == quote:
                    i += 1
                    break
                else:
                    i += 1
        elif lua and text.startswith('--', i):
            opening = re.match(r'--\[(=*)\[', text[i : i + 30])
            if opening:
                close = ']' + opening.group(1) + ']'
                found = text.find(close, i + len(opening.group()))
                i = end if found < 0 else found + len(close)
            else:
                found = text.find('\n', i)
                i = end if found < 0 else found
        elif not lua and text.startswith('//', i):
            found = text.find('\n', i)
            i = end if found < 0 else found
        elif not lua and text.startswith('/*', i):
            found = text.find('*/', i + 2)
            i = end if found < 0 else found + 2
        elif lua and text[i] == '[' and (opening := re.match(r'\[(=*)\[', text[i : i + 30])):
            close = ']' + opening.group(1) + ']'
            found = text.find(close, i + len(opening.group()))
            i = end if found < 0 else found + len(close)
        else:
            i += 1
            continue
        for j in range(start, min(i, end)):
            if chars[j] not in '\r\n':
                chars[j] = ' '
    return ''.join(chars)


def brace_pairs(masked, parents=None):
    stack, pairs = [], {}
    for i, character in enumerate(masked):
        if character == '{':
            if parents is not None:
                parents[i] = stack[-1] if stack else None
            stack.append(i)
        elif character == '}' and stack:
            pairs[stack.pop()] = i
    return pairs
