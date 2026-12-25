## MODIFIED Requirements

### Requirement: 辨識工作範圍

app-update SHALL 區分撰寫安裝程式與更新本機的請求，沿用已取得的授權。app-update SHALL NOT 送公證或公開發布；使用者要求發布時，SHALL 說明改用 app-deploy。

#### Scenario: 只要求開發

- **WHEN** 使用者只要求加入自動取代舊版的能力
- **THEN** 可在暫存目錄驗證，實際安裝仍需有對應的授權

#### Scenario: 要求公開發布

- **WHEN** 使用者要求把新版發布給別人下載
- **THEN** app-update 說明由 app-deploy 處理，不送公證，也不建立發行版本

## REMOVED Requirements

### Requirement: 驗證發行檔

**Reason**: Release verification belongs to publishing, which `app-direct-distribution` now covers.

**Migration**: Use `app-tools verify-zip`, specified by the requirement "Verify a download without opening it" in `app-direct-distribution`. It replaces the former shell script and keeps its checks.
