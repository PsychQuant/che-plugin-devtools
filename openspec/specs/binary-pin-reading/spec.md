# binary-pin-reading Specification

## Purpose

Defines when the binary pin reader in `plugin-binary-meta.sh` reads a fallback written in the `else` of a non-empty test on the pin variable. It exists so the che-apple-mail-mcp wrapper's pin is read, while every shape the reader cannot follow stays unreadable (rc 4) instead of producing a wrong pin.

## Requirements

### Requirement: The else of a non-empty test is read only in one closed template

The pin reader SHALL read an assignment to the pin variable `VAR` inside the `else` of a non-empty test only when all of the following hold, and SHALL otherwise return rc 4: the test is `if [[ -n "$VAR" ]]; then` (operand exactly `$VAR` or `${VAR}`, quotes both or neither) or `if [ -n "$VAR" ]; then` (quoted), on one line; that line is the next code line after the previous write to `VAR` and sits under the same enclosing blocks; every line of the `then` branch is a plain literal assignment to a name other than `VAR`; the `else` stands alone on its line; the `else` branch is exactly one line `VAR=<value>` with nothing before or after the assignment, followed by `fi`; and the wrapper contains no write to `VAR` that the assignment scan cannot see (`VAR+=`, `printf -v VAR`, `read`, `unset`, `declare`, `typeset`, `readonly`, `local`, `export`, `mapfile` or `readarray` naming `VAR`) and no `eval`, `source` or `.` command. When it reads the template, the pin SHALL resolve as the wrapper does: the earlier value when non-empty, otherwise the guarded value.

#### Scenario: the che-apple-mail-mcp wrapper's pin is read

- **WHEN** a wrapper writes `DESIRED_VERSION=""`, reads `"binary_version"` from the plugin manifest into it, and in the template's `else` reads `"version"` into it
- **THEN** `plugin_binary_pin` returns rc 0 with the value of `binary_version` when that value is non-empty, and with the value of `version` and source `version` when `binary_version` is absent or empty

##### Example: the che-apple-mail-mcp wrapper shape

| Wrapper test and manifest | Printed pin | rc |
| ------------------------- | ----------- | -- |
| `[[ -n "$DESIRED_VERSION" ]]`; `binary_version` 5.0.0, `version` 6.1.0 | `5.0.0\|binary_version` | 0 |
| `[[ -n "$DESIRED_VERSION" ]]`; no `binary_version`, `version` 6.1.0 | `6.1.0\|version` | 0 |
| `[[ -n "$DESIRED_VERSION" ]]`; `binary_version` "", `version` 6.1.0 | `6.1.0\|version` | 0 |
| `[ -n "$DESIRED_VERSION" ]`; no `binary_version`, `version` 6.1.0 | `6.1.0\|version` | 0 |
| `[[ -n "${DESIRED_VERSION}" ]]`; `binary_version` 5.0.0 | `5.0.0\|binary_version` | 0 |
| `[[ -n $DESIRED_VERSION ]]`; no `binary_version`, `version` 6.1.0 | `6.1.0\|version` | 0 |

#### Scenario: shapes outside the template are not read

- **WHEN** the `else` of a non-empty test holds a write to the pin in any shape other than the template
- **THEN** `plugin_binary_pin` returns rc 4

##### Example: shapes that stay rc 4

| Wrapper shape | rc |
| ------------- | -- |
| unquoted `[ -n $DESIRED_VERSION ]` (true on an empty value) | 4 |
| `[[ -n "$DESIRED_VERSION}" ]]` (a literal `}` makes it always true) | 4 |
| a write in the `then` branch | 4 |
| a `-n` test on another variable | 4 |
| the only value inside the `else`, no earlier write | 4 |
| a second write in the `else` (`VAR=`, `VAR+=`, `printf -v VAR`) | 4 |
| `else if …; then` on one line, or `HAS=1; elif …` in the `then` branch | 4 |
| `false && [[ -z "$VAR" ]] && VAR=…` or `[ -n $VAR ] \|\| VAR=…` in the `else` | 4 |
| the whole `if … else … fi` under another `if [[ -f "$X" ]]` | 4 |
| the fallback inside `false && { … }` or another nested block | 4 |
| `if … elif … else` | 4 |
| `VAR+=…` anywhere else in the wrapper | 4 |
