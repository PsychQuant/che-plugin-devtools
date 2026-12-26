# idle-processor-use Specification

## Purpose

A program that nobody uses does not use the processor, and one that does is found before it is released.

## Requirements

### Requirement: An idle program is measured by its processor time

`check-cpu.swift` SHALL measure the processor time that a program and its descendants use while nobody asks the program for anything, and compare it with a limit in percent of one core. The limit SHALL be 0.01 for an MCP server, because every open session starts a copy of it, and 0.1 for any other program. It SHALL count descendants that ended during the measurement. For an MCP server it SHALL first complete `initialize` and `tools/list`. It SHALL end with 0 within the limit, 1 over it, and 2 when nothing was measured, with the reason; 2 is never a pass. After the measurement no process that it started SHALL still run.

#### Scenario: A server is measured

- **WHEN** `check-cpu.swift --mcp` is run with a server
- **THEN** the exit status says whether an idle copy stays within the limit

##### Example: servers and answers

| Server after `tools/list` | Exit |
| ------------------------- | ---- |
| waits for its input | 0 |
| asks its input again and again | 1 |
| works for 20 ms once a second | 1 |
| starts another program twice a second, and waits for it | 1 |
| ends | 2 |

##### Example: a server that needs a key

- **GIVEN** a server that prints `no key was given` and ends before it answers
- **WHEN** it is measured
- **THEN** the exit status is 2 and the text of the server is shown


<!-- @trace
source: idd-119-idle-cpu
updated: 2026-12-27
code:
  - plugins/harness-devtools/docs/idle-cpu.md
  - plugins/harness-devtools/skills/cli-new-app/SKILL.md
  - plugins/harness-devtools/skills/mcp-check-cpu/SKILL.md
  - plugins/harness-devtools/CLAUDE.md
  - plugins/harness-devtools/skills/cli-deploy/SKILL.md
  - plugins/harness-devtools/skills/mcp-deploy/SKILL.md
  - plugins/harness-devtools/skills/mcp-new-app/SKILL.md
  - README.md
  - plugins/harness-devtools/skills/mcp-test/SKILL.md
  - plugins/harness-devtools/scripts/one-release.sh
  - plugins/harness-devtools/skills/app-deploy/SKILL.md
  - plugins/harness-devtools/skills/mcp-update/SKILL.md
  - plugins/harness-devtools/skills/app-check-cpu/SKILL.md
  - plugins/harness-devtools/rules/mcp-binary-distribution.md
  - plugins/harness-devtools/docs/design-principles.md
  - plugins/harness-devtools/scripts/check-cpu.swift
  - plugins/harness-devtools/CHANGELOG.md
  - plugins/harness-devtools/README.md
  - plugins/harness-devtools/scripts/test-mcp-new-app-template.sh
  - plugins/harness-devtools/scripts/test-one-release.sh
  - plugins/harness-devtools/scripts/test-check-cpu.sh
  - plugins/harness-devtools/skills/cli-check-cpu/SKILL.md
-->

---
### Requirement: A release does not go out with a program that is not quiet

`mcp-deploy`, `cli-deploy` and `app-deploy` SHALL measure the program that will be released, for a command line tool each mode that keeps running, and SHALL stop when it is over the limit or was not measured. A user who has seen the number MAY decide to release anyway; the skill SHALL NOT decide that. `one-release.sh prepare` SHALL measure every program that `idle` in `.harness-release.json` names, SHALL refuse a release that is over the limit, and SHALL end with 1 when one was not measured. Without `idle` it SHALL say that nothing was measured.

#### Scenario: A release is prepared

- **WHEN** `one-release.sh prepare` has built the files
- **THEN** a program over the limit ends the preparation, and the branch and the files are as before

##### Example: a busy server

- **GIVEN** `"idle": [{"asset": "ToolMCP", "as": "mcp"}]` and a ToolMCP that loops after `tools/list`
- **WHEN** `prepare` runs
- **THEN** the exit status is 3 and nothing is prepared

<!-- @trace
source: idd-119-idle-cpu
updated: 2026-12-27
code:
  - plugins/harness-devtools/docs/idle-cpu.md
  - plugins/harness-devtools/skills/cli-new-app/SKILL.md
  - plugins/harness-devtools/skills/mcp-check-cpu/SKILL.md
  - plugins/harness-devtools/CLAUDE.md
  - plugins/harness-devtools/skills/cli-deploy/SKILL.md
  - plugins/harness-devtools/skills/mcp-deploy/SKILL.md
  - plugins/harness-devtools/skills/mcp-new-app/SKILL.md
  - README.md
  - plugins/harness-devtools/skills/mcp-test/SKILL.md
  - plugins/harness-devtools/scripts/one-release.sh
  - plugins/harness-devtools/skills/app-deploy/SKILL.md
  - plugins/harness-devtools/skills/mcp-update/SKILL.md
  - plugins/harness-devtools/skills/app-check-cpu/SKILL.md
  - plugins/harness-devtools/rules/mcp-binary-distribution.md
  - plugins/harness-devtools/docs/design-principles.md
  - plugins/harness-devtools/scripts/check-cpu.swift
  - plugins/harness-devtools/CHANGELOG.md
  - plugins/harness-devtools/README.md
  - plugins/harness-devtools/scripts/test-mcp-new-app-template.sh
  - plugins/harness-devtools/scripts/test-one-release.sh
  - plugins/harness-devtools/scripts/test-check-cpu.sh
  - plugins/harness-devtools/skills/cli-check-cpu/SKILL.md
-->