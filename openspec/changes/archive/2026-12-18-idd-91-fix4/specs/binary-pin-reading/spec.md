## REMOVED Requirements

### Requirement: The che-apple-mail-mcp block is read only verbatim

**Reason**: The maintainer decided not to teach the pin reader more shell forms (issue #91, decision of 2026-12-18): four verify rounds each found a form it read wrongly.
**Migration**: The che-apple-mail-mcp wrapper changes to a form the reader already reads (PsychQuant/che-apple-mail-mcp#818). The reader returns rc 4 for the `else` of a non-empty test, as on main.
