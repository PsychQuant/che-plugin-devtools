# one-release-for-binary-and-plugin Specification

## Purpose

A binary and the plugin that ships it reach users together, under one number, and never one without the other.

## Requirements

### Requirement: One program releases a binary and its plugin under one number

`one-release.sh` SHALL read `.harness-release.json` at the top of a repository, which names the repository of the releases, the plugin, every place that states the version, the commands that test, build and notarize, and the files of the release. `plan` SHALL list what changed since the last release and propose a number above every number in use, which includes the version of a plugin in another repository when it is on this computer; when it cannot be read there, `plan` SHALL say so. `prepare` SHALL write that number in every place or in none, make a release commit that is on no branch, test and build, compare the signature of each program with the last release, and SHALL send nothing away. It SHALL move no branch at any time, so that no branch has a number without a release that somebody could push. What was tested SHALL be what the release commit has, and the commands SHALL get that commit as `RELEASE_COMMIT`. `prepare` and `publish` SHALL NOT run at the same time in one repository. At its end, whether the release is ready or not, the files SHALL be as before. When they could not be put back, and when commits that origin does not have change the version, it SHALL say that this number must not be pushed. `publish` SHALL notarize, push the tag, make the release as a draft, download its files and compare them with the built ones, publish it, and push the branch last, so that no plugin that users can get names a release that is not there. When a step of `publish` fails, running it again SHALL continue without repeating what is done. It SHALL refuse when origin moved after `prepare`, before anything is public. `publish` SHALL work from the prepared commit, whatever the checkout has. When the tag is out already, it SHALL first finish the release and then ask for a merge with that commit, unless the branch on origin names the same or a higher number. It SHALL refuse a draft that has files it did not build.

#### Scenario: A release is made

- **WHEN** `prepare` and then `publish` run
- **THEN** the release is public with its files before the branch names it

##### Example: only a skill changed

- **GIVEN** a repository at 1.2.0 whose only change since is a skill
- **WHEN** `prepare` and `publish --version 1.2.1` run
- **THEN** release v1.2.1 has a new binary, and the program and the plugin are both 1.2.1

##### Example: numbers that differ today

- **GIVEN** a plugin at 1.4.0 and a program at 1.2.0
- **WHEN** `plan` runs
- **THEN** the next number is 1.4.1

##### Example: a test finds a mistake

- **GIVEN** a repository at 1.2.0 whose test fails
- **WHEN** `prepare` runs
- **THEN** the files are as before, and after the correction is pushed `prepare` makes 1.2.1

##### Example: a step of publish fails

- **GIVEN** a prepared release whose draft cannot be published
- **WHEN** `publish` runs, and runs again after GitHub answers
- **THEN** the branch on origin stays at the last version until the second run, and notarize runs once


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
### Requirement: A repository can check its numbers

`one-release.sh check` SHALL pass only when every place has the same number, the entry of the plugin in the marketplace of the same repository included, the wrapper of the plugin downloads that number and a file of the release from the repository that is named, and its release is public with every file. It SHALL refuse (exit 3) otherwise, and SHALL answer unknown (exit 1) when GitHub does not answer. It SHALL need no access beyond reading, so that a repository can run it in CI.

#### Scenario: CI checks a commit

- **WHEN** a commit names a number whose release is not public
- **THEN** the check fails and names the number

##### Example: the numbers in the repository

- **GIVEN** a plugin at 1.3.0 and a program at 1.2.0
- **WHEN** `check` runs
- **THEN** the exit is 3 and both places are named with their numbers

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