## Why

The maintainer decided on 2026-12-25 that a binary (MCP server or CLI) and the plugin that ships it always have the same version. The first version of the check for #108 allowed two numbers, and let a plugin go out that named a release that did not exist when its wrapper falls back to the last one: that is how bestASR 0.16.0 gave its users an older binary without a word.

## What Changes

- plugin-release-check.sh refuses two different numbers, and a missing release also when the wrapper falls back.
- plugin-update sets the pin and the version to the number of the release.
- A new program makes a release from one number: it finds the changes, proposes the number, writes it everywhere, tests, builds, publishes the binary, and pushes the plugin last.
- The same program checks the numbers of a repository, for CI.
- mcp-deploy and cli-deploy use the program when a repository is set up for it, and ask for a number above both numbers otherwise.

## Capabilities

### New Capabilities

- `one-release-for-binary-and-plugin`: one program releases a binary and its plugin under one number

### Modified Capabilities

- `plugin-version-with-binary-pin`: the plugin and its binary have the same version

## Impact

- Affected specs: plugin-version-with-binary-pin, one-release-for-binary-and-plugin
- Affected code:
  - New: plugins/harness-devtools/scripts/one-release.sh, plugins/harness-devtools/scripts/test-one-release.sh
  - Modified: plugins/harness-devtools/scripts/plugin-release-check.sh, plugins/harness-devtools/scripts/test-plugin-release-check.sh, plugins/harness-devtools/scripts/test-plugin-update-fences.sh, plugins/harness-devtools/skills/plugin-update/SKILL.md, plugins/harness-devtools/skills/mcp-deploy/SKILL.md, plugins/harness-devtools/skills/cli-deploy/SKILL.md, plugins/harness-devtools/rules/mcp-binary-distribution.md
