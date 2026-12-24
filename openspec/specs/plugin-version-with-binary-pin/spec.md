# plugin-version-with-binary-pin Specification

## Purpose

TBD - created by archiving change 'idd-107-108-release-identity-and-plugin-version'. Update Purpose after archive.

## Requirements

### Requirement: The plugin version rises with the binary pin

When the binary pin of a plugin changes, the plugin's own version SHALL rise in the same change: to the new pin when it was equal to the old one, and by at least a patch step otherwise. `plugin-update` SHALL NOT offer to raise the pin alone. Before every push of a plugin, `plugin-update` and `plugin-deploy` SHALL run `plugin-release-check.sh publish`, which compares with the published state and refuses (exit 3) a changed pin whose version did not rise, or whose release is missing or lacks the declared file. What cannot be decided SHALL be `unknown` (exit 1) and SHALL NOT be pushed. When the pin itself cannot be read, the files that hold it SHALL be compared instead.

#### Scenario: A changed pin is about to be pushed

- **WHEN** the pin differs from the published plugin
- **THEN** it goes out only with a higher plugin version and an existing release

##### Example: pin and version

| Published pin and version | New pin and version | Exit |
| ------------------------- | ------------------- | ---- |
| 2.0.0 and 1.4.0 | 2.0.0 and 1.5.0 | 0 |
| 2.0.0 and 1.4.0 | 2.1.0 and 1.4.0 | 3 |
| 2.0.0 and 1.4.0 | 2.1.0 and 1.4.1 | 0 |
| 2.0.0 and 1.4.0 | 2.1.0 and 1.3.0 | 3 |
| 2.0.0 and 1.4.0 | 9.9.9 (no such release) and 1.4.1 | 3 |

##### Example: the next version

- **GIVEN** a plugin at 0.13.25 with pin 0.13.0, and one at 6.1.0 with pin 6.1.0
- **WHEN** their pins go to 0.14.0 and 6.2.0
- **THEN** the versions become 0.13.26 and 6.2.0

---
### Requirement: Deploying a binary updates the plugins that ship it

After the release, `mcp-deploy` and `cli-deploy` SHALL list the plugins on the computer that download from the repository and SHALL run `plugin-update` for each, without asking whether to. A plugin whose repository cannot be read SHALL be named, not left out in silence.

#### Scenario: A release has been published

- **WHEN** a plugin on this computer downloads from the repository
- **THEN** its update is part of the deployment

##### Example: one plugin ships the binary

- **GIVEN** a marketplace with a plugin that downloads from `o/tool` and one without a binary
- **WHEN** the plugins that ship `o/tool` are listed
- **THEN** one line names the first plugin, its marketplace and its folder
