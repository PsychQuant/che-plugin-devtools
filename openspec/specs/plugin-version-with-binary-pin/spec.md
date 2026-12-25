# plugin-version-with-binary-pin Specification

## Purpose

Every new binary reaches the people who installed its plugin.

## Requirements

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


<!-- @trace
source: idd-108-one-version-for-binary-and-plugin
updated: 2026-12-25
code:
  - plugins/harness-devtools/skills/mcp-deploy/SKILL.md
  - plugins/harness-devtools/skills/cli-deploy/SKILL.md
  - plugins/harness-devtools/scripts/plugin-release-check.sh
  - plugins/harness-devtools/skills/plugin-update/SKILL.md
  - plugins/harness-devtools/rules/mcp-binary-distribution.md
  - plugins/harness-devtools/scripts/test-plugin-release-check.sh
  - README.md
  - plugins/harness-devtools/scripts/one-release.sh
  - plugins/harness-devtools/scripts/test-one-release.sh
  - plugins/harness-devtools/scripts/test-plugin-update-fences.sh
  - plugins/harness-devtools/CHANGELOG.md
-->

---
### Requirement: Deploying a binary updates the plugins that ship it

After the release, `mcp-deploy` and `cli-deploy` SHALL list the plugins on the computer that download from the repository, each once for its marketplace, and SHALL run `plugin-update` for each, without asking whether to. A plugin whose download site cannot be read SHALL be listed when its files name the repository, and SHALL be named with exit 3 when they have only the name without the owner. A repository that moved to another owner or got another name SHALL be recognized through GitHub. Plugins whose files are not on the computer SHALL be judged by their source and name, and those that point elsewhere SHALL be mentioned. A marketplace of which only the installed copy is on the computer SHALL be read there, and that SHALL be said. "No plugin" SHALL be concluded only from exit 0.

#### Scenario: A release has been published

- **WHEN** a plugin on this computer downloads from the repository
- **THEN** its update is part of the deployment

##### Example: one plugin ships the binary

- **GIVEN** a marketplace with a plugin that downloads from `o/tool` and one without a binary
- **WHEN** the plugins that ship `o/tool` are listed
- **THEN** one line names the first plugin, its marketplace and its folder

##### Example: the download site cannot be read

- **GIVEN** a wrapper with `REPO="${TOOL_REPO:-o/tool}"`
- **WHEN** the plugins that ship `o/tool` are listed
- **THEN** the plugin is listed

##### Example: only an installed copy is here

- **GIVEN** a marketplace that is installed in Claude Code and has no source checkout on the computer
- **WHEN** the plugins that ship its binary are listed
- **THEN** the plugin is listed, with a note that its source was not found

##### Example: the repository has another owner now

- **GIVEN** a wrapper that downloads from `o/tool`, and GitHub answers `o/tool` for `old/tool`
- **WHEN** the plugins that ship `old/tool` are listed
- **THEN** the plugin is listed

##### Example: a plugin that is not in the marketplace's folder

- **GIVEN** a marketplace entry whose source is the GitHub repository `o/far-tool`
- **WHEN** the plugins that ship `o/far-tool` are listed
- **THEN** the entry is listed

##### Example: the plugin stands in a repository of its own

- **GIVEN** a marketplace whose plugin folder is a submodule, and a wrapper there that downloads from `o/kitrepo`
- **WHEN** the plugins that ship `o/kitrepo` are listed
- **THEN** the plugin is listed