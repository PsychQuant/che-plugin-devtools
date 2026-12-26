# project-templates Specification

## Purpose

A new project starts with the releases of the day it is made.

## Requirements

### Requirement: A template states no version of a dependency

The skills that make a new project SHALL NOT state the version of a dependency or of its language in a template. They SHALL look it up when the project is made. For an MCP SDK they SHALL read the official README first, with livedocs or, without it, WebFetch, and take the name of the package and the way to write a server from there: a package that was renamed still has a latest version under its old name. When the README cannot be read, they SHALL stop and say so. A build that fails with the current release SHALL be fixed with the migration guide, not with an older release.

#### Scenario: A project is made

- **WHEN** `mcp-new-app` makes a project in Swift with the versions of that day
- **THEN** it builds, its test passes, it answers a call, and it is quiet while idle

##### Example: the package was renamed

- **GIVEN** `@modelcontextprotocol/sdk` with 1.32.3 as its latest version, and a README that installs `@modelcontextprotocol/server`
- **WHEN** a project in TypeScript is made
- **THEN** it depends on `@modelcontextprotocol/server`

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