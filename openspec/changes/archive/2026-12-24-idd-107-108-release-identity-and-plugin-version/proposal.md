## Why

Two things made a new release reach users broken, or not at all. macOS keeps a permission with the signing identity of a program, and the deploy skills changed that identity without saying so (#107). Claude Code replaces an installed plugin only when the plugin's own version changes, and plugin-update offered to raise the binary pin alone (#108).

## What Changes

- A script compares the signing identity of a new binary with the last release and with the file installed before. The deploy skills run it and stop when the identity changed.
- Installing into `~/bin` keeps the signature of the build, or signs with the same identifier, and never replaces a lasting identity without saying so.
- The signing template passes one fixed identifier.
- plugin-update raises the plugin version with every new pin, and nothing is pushed when a pin changed and the version did not.
- mcp-deploy and cli-deploy update the plugins that ship the binary as a fixed step.

## Capabilities

### New Capabilities

- `release-signing-identity`: whether a new binary keeps the identity users granted permissions to
- `plugin-version-with-binary-pin`: the plugin version rises with the binary pin, after the release

### Modified Capabilities

(none)

## Impact

- Affected specs: release-signing-identity, plugin-version-with-binary-pin
- Affected code:
  - New: plugins/harness-devtools/scripts/signing-identity.sh, plugins/harness-devtools/scripts/plugin-release-check.sh, plugins/harness-devtools/scripts/test-signing-identity.sh, plugins/harness-devtools/scripts/test-plugin-release-check.sh
  - Modified: plugins/harness-devtools/skills/mcp-deploy/SKILL.md, plugins/harness-devtools/skills/cli-deploy/SKILL.md, plugins/harness-devtools/skills/mcp-sync/SKILL.md, plugins/harness-devtools/skills/mcp-debug/SKILL.md, plugins/harness-devtools/skills/mcp-sign-pipeline/SKILL.md, plugins/harness-devtools/skills/mcp-sign-pipeline/templates/sign-and-notarize.sh, plugins/harness-devtools/skills/plugin-deploy/SKILL.md, plugins/harness-devtools/skills/plugin-update/SKILL.md, plugins/harness-devtools/scripts/test-plugin-update-fences.sh
