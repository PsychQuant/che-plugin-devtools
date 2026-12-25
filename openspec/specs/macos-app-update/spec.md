# macos-app-update Specification

## Purpose

讓 macOS App 在使用者授權的範圍內完成原位更新，保留原有設定，並以可重現的下載和安裝測試判斷更新是否成功。

## Requirements

### Requirement: 辨識工作範圍

app-update SHALL 區分撰寫安裝程式與更新本機的請求，沿用已取得的授權。app-update SHALL NOT 送公證或公開發布；使用者要求發布時，SHALL 說明改用 app-deploy。

#### Scenario: 只要求開發

- **WHEN** 使用者只要求加入自動取代舊版的能力
- **THEN** 可在暫存目錄驗證，實際安裝仍需有對應的授權

#### Scenario: 要求公開發布

- **WHEN** 使用者要求把新版發布給別人下載
- **THEN** app-update 說明由 app-deploy 處理，不送公證，也不建立發行版本

---
### Requirement: 原位更新與復原

技能 SHALL 要求辨識安裝位置、版本與簽章，先備妥新版，待新版成功啟動後才清除舊版。

#### Scenario: 有可更新的舊版

- **WHEN** 個人或共用應用程式資料夾有唯一可辨識的舊版
- **THEN** 沿用舊版位置與設定，正常結束舊版，再由原位置啟動新版

#### Scenario: 同名衝突或無法啟動

- **WHEN** 遇到身分不符、位置不明、降版或新版未能啟動
- **THEN** 停止覆寫，已交換的版本須回復或保留可取回的備份

---
