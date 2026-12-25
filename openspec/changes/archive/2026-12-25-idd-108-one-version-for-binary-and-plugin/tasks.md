## 1. One version

- [x] 1.1 Change test-plugin-release-check.sh to "The plugin version rises with the binary pin" with one number, then plugin-release-check.sh; verified by running that file
- [x] 1.2 Set both numbers in Case E of plugin-update; verified by test-plugin-update-fences.sh

## 2. One release

- [x] 2.1 Cover "One program releases a binary and its plugin under one number" and "A repository can check its numbers" with test-one-release.sh, then write one-release.sh; verified by running that file
- [x] 2.2 Use it from mcp-deploy and cli-deploy, and describe the rule in mcp-binary-distribution.md; verified by check-skill-references.sh
