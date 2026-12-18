## REMOVED Requirements

### Requirement: The else of a non-empty test is read only in one closed template

**Reason**: Verify round 3 showed the template still let writes and conditions through that the reader cannot see (line tails, an outer test on another file, groups, quoted or spliced write targets, later guarded writes, `grep -o`, an empty then branch).
**Migration**: Replaced by "The che-apple-mail-mcp block is read only verbatim".

## ADDED Requirements

### Requirement: The che-apple-mail-mcp block is read only verbatim

The pin reader SHALL read a fallback written in the `else` of `if [[ -n "$DESIRED_VERSION" ]]` only when the wrapper contains, exactly once, this block of ten code lines (each compared with whitespace runs collapsed to one space; continuation lines joined): `DESIRED_VERSION=""`, `HAS_BINARY_VERSION=false`, `if [[ -f "$PLUGIN_JSON" ]]; then`, the `grep -oE '"binary_version":[[:space:]]*"[^"]+"' "$PLUGIN_JSON" 2>/dev/null | head -1 | cut -d'"' -f4 || true` read, `if [[ -n "$DESIRED_VERSION" ]]; then`, `HAS_BINARY_VERSION=true`, `else`, the same read of `"version"`, `fi`, `fi`; and all of these hold: the block is at top level; the code line before it does not continue into it or open a block (`&&`, `||`, `|`, `{`, `(`, `;`, `then`, `do`, `else`, `in` at its end); no line before it opens a group or subshell the reader does not track; outside the block the name `DESIRED_VERSION` appears only as `$DESIRED_VERSION` or `${DESIRED_VERSION…}`; the wrapper has no `eval`, no `source`, no `.` command and no nameref (`-n` on `declare`, `typeset`, `local` or `export`); every `printf -v` and `read` target is a plain name; and every assignment to `PLUGIN_JSON` ends in `/.claude-plugin/plugin.json`. The pin SHALL then be the manifest's non-empty `binary_version`, otherwise its non-empty `version`. Any other `else` of a non-empty test SHALL stay rc 4.

#### Scenario: the che-apple-mail-mcp wrapper's pin is read

- **WHEN** the wrapper holds the block verbatim, alone, at top level, with no other write to the pin
- **THEN** `plugin_binary_pin` returns rc 0 with `binary_version` when it is non-empty, otherwise with `version`

##### Example: the che-apple-mail-mcp wrapper shape

| Wrapper and manifest | Printed pin | rc |
| -------------------- | ----------- | -- |
| the block; `binary_version` 5.0.0, `version` 6.1.0 | `5.0.0\|binary_version` | 0 |
| the block; no `binary_version`, `version` 6.1.0 | `6.1.0\|version` | 0 |
| the block; `binary_version` "", `version` 6.1.0 | `6.1.0\|version` | 0 |
| the block, plus `printf -v char`, `read -r MARKER_PIN …` and `unset OTHER_VAR` elsewhere; `version` 6.1.0 | `6.1.0\|version` | 0 |

#### Scenario: anything else is not read

- **WHEN** the `else` of a non-empty test differs from the block, or the block stands in a context that can change what it does
- **THEN** `plugin_binary_pin` returns rc 4

##### Example: shapes that stay rc 4

| Wrapper shape | rc |
| ------------- | -- |
| `[ -n "$VAR" ]`, `[[ -n "${VAR}" ]]`, `[[ -n $VAR ]]`, unquoted `[ -n $VAR ]` or `"$VAR}"` instead of the block's test | 4 |
| a write in the `then` branch, a second write in the `else`, `else if` on one line, `; elif` in the then branch, a prefixed assignment, a nested block | 4 |
| a line tail on the first read (`&`, a trailing `\|\|`), `grep -o` instead of `grep -oE`, an empty then branch | 4 |
| the block under another `if [[ -f "$X" ]]`, the guard testing another file, `false &&` or `false && {` before it | 4 |
| `printf "-v" DESIRED_VERSION`, `printf -v DESIRED_"VERSION"`, `DESIRED_VERSION[0]=`, `DESIRED_VERSION+=`, a guarded `DESIRED_VERSION=` after the block, `read -r "DESIRED_""VERSION"` | 4 |
| `true && . "$X"`, `declare -n`, the block twice | 4 |
