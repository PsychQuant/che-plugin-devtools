## MODIFIED Requirements

### Requirement: The plugin version rises with the binary pin

A plugin and the binary that it ships SHALL always have the same version. When either one changes, both SHALL take one new number; when only the plugin changes, the binary SHALL be released again under that number. `plugin-update` SHALL set the pin and the plugin version to the number of the release, SHALL NOT offer to raise the pin alone, and SHALL refuse a release that is not above the plugin version, naming the number the binary has to be released as. Before every push of a plugin, `plugin-update` and `plugin-deploy` SHALL run `plugin-release-check.sh publish`, which compares the commit that will be pushed, not the working tree, with the published state. It SHALL refuse (exit 3) a changed pin or version when the two are not the same, when the version did not rise, or when the release of that number is missing or lacks the declared file. A wrapper that falls back to the last release SHALL NOT make up for a missing one. A plugin whose published numbers differ and do not change MAY be pushed, and that the next release gives both one number SHALL be said. What cannot be decided SHALL be `unknown` (exit 1) and SHALL NOT be pushed. A release SHALL count as checked only when the repository of the wrapper is known, from the wrapper or from `--repo`. When the pin itself cannot be read, the files of the plugin other than its texts SHALL be compared instead, and a raised version SHALL be answered `unchecked` (exit 4), which is not pushed until somebody looked at the release and passed `--release-checked`.

#### Scenario: A changed number is about to be pushed

- **WHEN** the pin or the version differs from the published plugin
- **THEN** it goes out only when both are the same higher number and its release exists

##### Example: pin and version

| Published pin and version | New pin and version | Exit |
| ------------------------- | ------------------- | ---- |
| 2.0.0 and 1.4.0 | 2.0.0 and 1.4.0 | 0 |
| 2.0.0 and 1.4.0 | 2.1.0 and 1.4.0 | 3 |
| 2.0.0 and 1.4.0 | 2.1.0 and 1.4.1 | 3 |
| 2.0.0 and 1.4.0 | 2.1.0 and 2.1.0 | 0 |
| 2.0.0 and 1.4.0 | 2.0.0 and 2.0.1 | 3 |
| 2.0.0 and 1.4.0 | 9.9.9 and 9.9.9 (no such release) | 3 |

##### Example: the raised version is not committed

- **GIVEN** a commit with pin 2.1.0 and version 1.4.0, and version 2.1.0 only in the working tree
- **WHEN** the plugin is checked before the push
- **THEN** the exit is 3

##### Example: the repository of the wrapper cannot be read

- **GIVEN** a raised pin and version, and a wrapper with `REPO="${TOOL_REPO:-o/tool}"`
- **WHEN** the plugin is checked without `--repo`
- **THEN** the exit is 1

##### Example: the next version

- **GIVEN** a plugin at 0.13.25 and a release 0.14.0 of its binary, and a plugin at 1.14.0 and a release 0.17.0
- **WHEN** the version of each plugin is asked for
- **THEN** the first becomes 0.14.0, and the second is refused with 1.14.1 as the lowest number for the binary
