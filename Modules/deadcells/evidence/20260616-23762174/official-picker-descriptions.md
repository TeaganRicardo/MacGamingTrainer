# Official selector descriptions

The picker uses the installed `res.pak`, not a second copy of the game's
localization. For each CastleDB item ID it resolves the trimmed
`gameplayDesc` key in the requested language's `lang/main.*.mo`, then uses
`ambiantDesc` only if that language has no gameplay text. Names, text and
availability stay independent. The status and action replies do not include
this catalog, and hovering never talks to the backend. If the archive is missing
on first open, Refresh Status or a successful game launch retries the read. A
loaded catalog is kept for the App session.

On the supported Steam asset, the catalog has 522 item IDs (90,316 bytes
of compact UTF-8 JSON data). All 170 eligible equipment choices and all 56
addable mutation choices have both EN and zh-CN text. The 197 outfit/head
rows and 40 rune-group rows with names also have both languages; this does
not make hidden or unavailable choices selectable. Choices with neither
official field, or a missing active-language translation, have no tooltip.
Modifier labels already are the official effect text; there is no separate
modifier description. Exit names likewise have no item description.

Plain scalar substitutions come from the item's own `props` /
`commonProps`; status styles keep their words but not their color syntax.
The picker has no equipped level, rarity or mutation scaling context, so it
uses an ellipsis for decorated, scaled, or unresolved values instead of a
base value that can be mistaken for the result. In each locale, 45 eligible
equipment choices and 35 addable mutations contain at least one such value.
Text formatting keeps internal paragraphs and strips surrounding blank
lines. The archive check found no raw format tokens in either locale.
