---
name: app-testflight
description: iOS／macOS App 上傳 App Store Connect 供 TestFlight 測試：檢查版本與組建編號、建立 archive、匯出、上傳，等到 Apple 處理完成。使用者說「發 TestFlight」「上傳新的測試版」「TestFlight 準備好了嗎」「build 處理完了沒」時使用。Mac App 要讓人直接下載用 app-deploy；還沒有專案用 app-create；邀請測試者、測試群組與送審不在範圍。
---

# 發布到 TestFlight

結果是組建在 App Store Connect **處理完成、可以測試**，不只是上傳指令成功。

| 請求 | 做到哪裡 |
|---|---|
| 「可以發 TestFlight 了嗎」 | 步驟 1、2，回報結果，不上傳 |
| 「上傳 TestFlight」 | 全部 |
| 「處理完了沒」 | 步驟 1 的第 1、3 項，再做步驟 6。組建編號用使用者說的；沒說就用專案目前的 |

**上傳無法撤回，用過的組建編號不能再用。** 使用者這次的要求點名了上傳才上傳；沒有點名時，在步驟 5 之前列出 App、版本、組建編號與平台，問一次。

macOS 走同樣的步驟，但**還沒有用這個 skill 成功上傳過 macOS App**。使用者要上傳 macOS 版時，先說明這一點並等他回覆；即使他已經點名上傳也一樣。

## 共用程式

以下用 `app_tools` 代表這個指令。函式與變數都不會留到下一次 Bash 呼叫，每次都要重新定義（`CATALOG`、`APP`、`WORK`，以及使用者在對話裡給的 `ASC_*` 也是）。`WORK` 建立後記下實際路徑，之後直接寫那個路徑：

```bash
app_tools() {
  xcrun swift run -c release --package-path "${CLAUDE_PLUGIN_ROOT}/app-tools" \
    --scratch-path "$HOME/Library/Caches/harness-devtools/app-tools" app-tools "$@"
}
CATALOG="${CLAUDE_PLUGIN_ROOT}/templates/app/question-catalog.json"
APP=(--project-dir <根目錄> --scheme <scheme> --platform ios)     # 或 macos
```

第一次執行要編譯約一分鐘。結束碼 4 是專案設定或決定檔有問題，照訊息處理，不要重寫檔案。以下指令都在 App 根目錄執行。

## API 金鑰

只用 App Store Connect 的**團隊** API 金鑰，不用帳號密碼。工具從環境變數讀取：

| 變數 | 內容 |
|---|---|
| `ASC_KEY_ID` | 金鑰編號 |
| `ASC_ISSUER_ID` | 發行者編號 |
| `ASC_KEY_PATH` | `.p8` 的位置；沒有設定時用 `~/.appstoreconnect/private_keys/AuthKey_<金鑰編號>.p8` |

沒有設定時，請使用者告訴你前兩個值，或自己到 App Store Connect 的「使用者與存取權限」→「整合」建立。不要翻找別的專案的金鑰，不要顯示或複製 `.p8` 的內容。

## 1. 確認可以上傳

1. 用 `app_tools decisions find --from "$PWD"` 找 App 根目錄。結束碼 1 代表找不到 App，停下；3 代表有兩個以上，請使用者選。
2. 專案有 `project.yml` 時先執行 `xcodegen generate`，版本才會是最新的。git 因此出現差異時，列出差異並停下來，請使用者確認後再繼續。
3. 用 `app_tools project-info --project-dir <根目錄>` 確認平台與 scheme。
4. 核對產品決定：

   ```bash
   app_tools decisions check  --catalog "$CATALOG" --project-dir <根目錄> --platforms <平台>
   app_tools decisions verify --catalog "$CATALOG" --project-dir <根目錄> --platforms <平台>
   ```

   - 有 `undecided` 的題目：照 `question` 與 `guidance` 一次問完，再用 `decisions set` 寫入使用者的答案與原因；沒說原因時寫「使用者決定，未說明原因」。
   - `distribution` 沒有 `testflight`：停下，說出記錄的原因，問要不要改決定。
   - `verify` 結束碼 5：停下，指出不一致的地方。

## 2. 檢查版本與設定

```bash
app_tools testflight preflight "${APP[@]}"
```

| 結束碼 | 意思 | 做什麼 |
|---|---|---|
| 0 | 列出的項目都沒問題 | 繼續。App 圖示與內容由 Apple 上傳後檢查，這裡查不到 |
| 4 | 設定缺漏，訊息逐項列出 | 請使用者決定怎麼補。加密聲明是對 Apple 的申報，不要替他回答；開發團隊問他識別碼，寫進 `project.yml` 或專案設定 |
| 5 | 組建編號不夠大，訊息有下一個可用的編號 | 使用者同意後才改專案，再從步驟 1 開始 |
| 6 | 查不到 App Store Connect | 說明原因。不能當成編號沒問題 |

## 3. 測試

跑專案自己的測試。沒過就停下，不上傳。沒有測試時在回報裡寫明。

## 4. 建立並匯出

每次用新的資料夾，這樣不會拿到上次的檔案：

```bash
WORK=$(mktemp -d "${TMPDIR:-/tmp}/app-testflight.XXXXXX")
app_tools testflight export "${APP[@]}" --output-dir "$WORK/output"
```

要好幾分鐘，用背景執行。輸出檔案位置、SHA-256、版本與組建編號，都已和專案核對過。結束碼 5 時，完整紀錄在輸出資料夾的 `archive.log` 或 `export.log`。

專案已設定開發團隊、只缺描述檔或憑證時，可以加上 `--allow-provisioning-updates`。它會讓 Xcode 在使用者的開發者帳號建立描述檔與憑證，先問過再加。

## 5. 上傳

需要同意（見開頭）。上傳的就是步驟 4 的那個檔案：

```bash
app_tools testflight upload "${APP[@]}" --file <檔案> --sha256 <步驟 4 的值>
```

- 結束碼 0：Apple 已接受，到步驟 6。
- 結束碼 5：被拒絕，或檔案和匯出時不同。訊息有原因。
- 結束碼 6：**不知道有沒有送到，不要重傳。** 先執行步驟 6，加上 `--wait-minutes 10`。查到這個組建編號就照它的狀態繼續；結束碼 1（沒有這個組建）才問使用者要不要再傳一次。

## 6. 等 Apple 處理

```bash
app_tools testflight status "${APP[@]}" --build <組建編號>
```

每分鐘查一次，最多 30 分鐘，用背景執行；`--wait-minutes 0` 只查一次。它查的是專案目前的版本。

| 結束碼 | 意思 |
|---|---|
| 0 | 可以測試，完成 |
| 1 | App Store Connect 沒有這個組建 |
| 5 | 上傳或處理失敗，訊息有原因。修正後要用新的組建編號 |
| 6 | 查不到 App Store Connect，或 Apple 還沒收到完整的檔案。看訊息，問過使用者才再傳 |
| 7 | 還在處理。不是失敗，也不是成功，不要重傳；把同一個指令給使用者稍後查 |

## 回報

列出 App、版本、組建編號、平台、測試結果與處理狀態。只有步驟 6 的結束碼是 0 才能說「可以測試了」。

## 依據

指令用到的介面，2026-12-24 以 Xcode 27.3 核對過：

- 查詢組建：[List builds](https://developer.apple.com/documentation/appstoreconnectapi/get-v1-builds)，`processingState` 是 `PROCESSING`、`FAILED`、`INVALID` 或 `VALID`。
- 查詢還沒變成組建的上傳：[List all build uploads for an app](https://developer.apple.com/documentation/appstoreconnectapi/get-v1-apps-_id_-builduploads)。
- 短期憑證：[Generating tokens for API requests](https://developer.apple.com/documentation/appstoreconnectapi/generating-tokens-for-api-requests)，ES256，效期不超過 20 分鐘。
- 上傳：`xcrun altool --help` 的 `--upload-package`、`--api-key`、`--api-issuer`、`--p8-file-path`。它認證失敗時結束碼仍可能是 0，所以工具要看到明確的成功訊息才算接受。
- 匯出：`xcodebuild -help` 的 `method`（`app-store-connect`）、`destination`、`manageAppVersionAndBuildNumber`。
