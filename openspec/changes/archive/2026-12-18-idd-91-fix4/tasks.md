## 1. 收窄

- [x] 1.1 `plugins/harness-devtools/scripts/plugin-binary-meta.sh` 與 `plugins/harness-devtools/scripts/test-plugin-binary-meta.sh` 還原成 `main` 的內容，撤掉「The che-apple-mail-mcp block is read only verbatim」。驗證：兩個檔案與 `origin/main` 沒有差異；`test-plugin-binary-meta.sh` 照 main 的條數全部通過。
- [x] 1.2 `plugins/harness-devtools/CHANGELOG.md` 的 `[Unreleased]` 拿掉 pin reader 那一條，`README.md` 的測試條數改回實際值。驗證：內容檢查。
