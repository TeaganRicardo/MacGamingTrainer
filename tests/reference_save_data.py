"""Independent raw Reference Save bytes and the expected single-field edit."""

ORIGINAL = b' { "formatVersion":1, "unknown" : { "gold":12, "raw":"\\u00e9", "n":1.20 }, "gold" : 12 }\n'
UPDATED = ORIGINAL.replace(b'"gold" : 12', b'"gold" : 46')
