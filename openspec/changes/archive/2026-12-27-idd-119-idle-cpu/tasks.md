## 1. 量測

- [x] 1.1 `check-cpu.swift` 滿足 An idle program is measured by its processor time；驗證：`test-check-cpu.sh`。
- [x] 1.2 `one-release.sh prepare` 滿足 A release does not go out with a program that is not quiet；驗證：`test-one-release.sh` 的 prepare 部分。

## 2. Skill

- [x] 2.1 建立、更新、測試、發布的 skill 執行量測，三個 `*-check-cpu` skill 單獨執行它；驗證：`check-skill-references.sh`。
- [x] 2.2 範本滿足 A template states no version of a dependency；驗證：`test-mcp-new-app-template.sh`，Python 與 TypeScript 以手動建立一次確認。
