## 1. Signing identity

- [x] 1.1 Cover "The identity is compared the way macOS compares it" and "A local install keeps the identity or says it changed" with test-signing-identity.sh, then write signing-identity.sh; verified by running that file
- [x] 1.2 Cover "The signing template uses one fixed identifier" and run the comparison from mcp-deploy, cli-deploy, mcp-sync and mcp-debug; verified by the section "the skills and the template use it" of the same file

## 2. Plugin version

- [x] 2.1 Cover "The plugin version rises with the binary pin" and "Deploying a binary updates the plugins that ship it" with test-plugin-release-check.sh, then write plugin-release-check.sh; verified by running that file
- [x] 2.2 Raise the version in Case E of plugin-update and check before each push; verified by test-plugin-update-fences.sh
