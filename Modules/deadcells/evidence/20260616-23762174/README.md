# Steam macOS supported build

The installed Steam app manifest, Mach-O identity and executable SHA were
compared against the previous Dead Cells build evidence. The positional
HashLink startup-file argument was checked against the installed executable:
the first non-option value supplies the initial asset; the normal boot asset is
used only when no value is supplied. The runtime leaves the installed files
unchanged. This is a launch-owned session, not attach to an existing process.

The matching stock startup asset and the data pack are installation inputs.
Tests use disposable fixtures. Report real game observations separately from
synthetic fixture and archive round-trip checks.
