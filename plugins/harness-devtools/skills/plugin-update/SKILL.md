---
name: plugin-update
description: 更新 Plugin 到最新版本（marketplace.json 同步 + marketplace update + plugin update + 安裝檢查）。當修改了任何 plugin 原始碼後需要同步、或用戶提到「更新 plugin」、「同步 plugin」、「plugin 沒生效」、「reload plugins」時使用。
argument-hint: [plugin-name]
allowed-tools:
  - Bash(git:*)
  - Bash(claude:*)
  - Bash(ls:*)
  - Bash(cat:*)
  - Bash(python3:*)
  - Bash(gh release view:*)
  - Read
  - Edit
  - Grep
  - Glob
  - AskUserQuestion
---

# Plugin Update — 同步與更新流程

修改 plugin 原始碼後，確保變更生效的完整流程。

## 為什麼需要這個？

Plugin 修改後有 6 個環節容易漏掉：
1. 忘了更新 `marketplace.json` 中的版本號（新 plugin 忘了加 entry）
2. 忘了 commit/push 到 git remote
3. 忘了同步 marketplace cache（`claude plugin marketplace update`）
4. 忘了 update 已安裝的 plugin（`claude plugin update`）
5. 忘了重啟 Claude Code 使快取生效
6. **忘了同步 `README.md`**（版本 bump 但 README 仍在舊版、沒提新工具 / 新 skill，使用者看文件以為功能沒做完）

此 skill 自動檢查並執行所有步驟。

---

## Step 0: Bootstrap Stage Task List（強制）

**動任何事之前**先用 `TaskCreate` 建 stage-level todo list，每完成一步立即 `TaskUpdate → completed`。**靜默完成 = 違規**。

```
TaskCreate(name="detect_marketplace", description="Phase 0: 找到 plugin 所屬的 marketplace repo（Step 0.1 寫 context 檔）。invocation 沒帶 plugin 名時，detect_changes（Phase 1 Step 1 推斷）提前到這一項之前，選定名稱後再回來")
TaskCreate(name="sync_intent_gate", description="Phase 0.3 (v1.17.0+, #19 對所有 plugin 執行, #22 binary metadata 經 plugin-binary-meta.sh): pre-flight intent check — 信號 = latest release 比 pin 新（Case E，先問 bump）∨ marketplace drift（含 entry 缺 version / 缺 entry）∨ 30 天內 shell 變更 ∨ plugin 目錄 / marketplace.json 未提交改動 ∨ 未推送 commit 動到它們 ∨ binary 信號（純 shell plugin 的 binary 信號為空）；判定順序 E → C → B → A；全部落空 → abort early (no-op short-circuit)；binary unknown / unreleased → Case B 問")
TaskCreate(name="git_state_gate", description="Phase 0.5 (v1.16.0+ #60, #19): preview git status / unpushed commits / divergence；clean start（樹乾淨、0 既有未推送）直接通過（Phase 2 的 commit 由 Phase 2 自己 push）；只有樹上既有未提交 / 未推送 / 分歧時才 AskUserQuestion（abort default）；idd-all unattended → Case B–E auto-abort、Case A 通過")
TaskCreate(name="detect_changes", description="Phase 1: 確認 plugin + 最近 commits（git status 已由 Phase 0.5 gate）")
TaskCreate(name="check_external_deps", description="Phase 1.5: 偵測 MCP/CLI 依賴，不同步時 AskUserQuestion")
TaskCreate(name="sync_marketplace_json", description="Phase 2: 比對 plugin.json 和 marketplace.json 版本，commit+push")
TaskCreate(name="check_readme_freshness", description="Phase 2.5: 檢查 README 是否跟上版本 / 新工具，過時時 AskUserQuestion")
TaskCreate(name="tag_release", description="Phase 2.7 (#42): Phase 2 有沒有推送都跑；harness-devtools.releaseTag 為 true（opt-in）、預設 branch 上、remote 上那個 branch 實際指向 HEAD 時呼叫 scripts/release-tag.sh --at-bump，在升版號的 commit 打 annotated tag 並推送（repo 本身是 plugin → v<ver>，否則 <plugin>-v<ver>）；版本來源不一致 / 讀不出 → 不打（unattended 印 AUDIT）；推送失敗印重跑指令；不移動既有 tag")
TaskCreate(name="marketplace_update", description="Phase 3: claude plugin marketplace update")
TaskCreate(name="plugin_install_or_update", description="Phase 4: claude plugin install/update @marketplace")
TaskCreate(name="verify_and_report", description="Phase 5: claude plugin list 驗證 + Step 1.5 binary-backed 驗證（installed sidecar == pin；無 sidecar → UNVERIFIED，不當完成，#22）+ 提醒重啟 + 最終 report")
```

**若 Phase 1.5 使用者選「順便更新」**，補加一筆：
```
TaskCreate(name="invoke_dependency_skill", description="Phase 1.5 auto-sync: 呼叫 /harness-devtools:mcp-deploy 或 /harness-devtools:cli-upgrade")
```

**為什麼強制**：plugin-update 有 5 個常被漏掉的環節（marketplace.json 沒更新、沒 push、cache 沒 sync、plugin 沒 update、沒重啟），task list 讓每一步都有可見證據。

---

## Phase 0: 偵測 Marketplace

先確定 plugin 所在的 marketplace repo。

### 已知的 marketplace

**路徑一律由 `scripts/resolve-marketplace.sh` 解析——不要在這裡或任何 skill 裡寫死。**

新增 marketplace 時只改 `resolve-marketplace.sh` 一處；`scripts/test-resolve-marketplace.sh`
會斷言每個列出的名稱都解析得到。要看機器上有哪些 marketplace：`list_marketplaces`（或
`claude plugin marketplace list`）；要 pin 一個已知名稱：`resolve_marketplace_root <name>`——
但那只給 root，plugin 目錄仍要經 `resolve_plugin_dir`，見下方前導。

### Step 0.1: Marketplace Resolution Gate（v2.2.0+ #16）

**這道 gate 必須在 Phase 0.3 之前，因為 0.3 與 0.5 兩道 gate 都預設它已經成立。**

`find_plugin_marketplace` 找不到時 `return 1` 且**不輸出任何東西**。先前這裡直接
`IFS="|" read <<< "$(find_plugin_marketplace ...)"`，於是 `MP_NAME` / `MP_ROOT` 靜默
變成空字串，而後面每一個 phase 都建立在那兩個空字串上：

| Phase | 用法 | 空值時 |
|---|---|---|
| 0.3 | `$PLUGIN_DIR`（三元組第三欄，每個 block 重新解析）| 空 → 偵測全部落空 → `IS_BINARY_BACKED=false`，binary gate 整個失效 |
| 0.5 | `cd "$MP_ROOT"` | `cd ""` 是 no-op → **git state gate 跑在使用者當下所在的 repo 上** |
| 2 | 讀寫 `$MP_ROOT/.claude-plugin/marketplace.json` | 讀不到 |

**0.5 那條最危險**：使用者剛改完 plugin 原始碼、就在那個 repo 裡跑 `/plugin-update`
是最自然的動作，而那個 repo 通常真的有未推送的 commit——於是 gate 會 preview 錯誤
repo 的狀態並問「要 push 嗎」，而那個問句看起來完全合理。

**整段是一個 fence**：解析與 gate 在同一個 shell 裡，gate 讀得到它要檢查的變數。

```bash
# 代入前先肉眼核對只含 [A-Za-z0-9._-]（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
PLUGIN_NAME='<plugin-name>'
# 可選：使用者指定、或 Phase 1 Step 1 印出的 marketplace 名。有值 → 只在那個 marketplace 的 checkout
# 裡解析（Phase 1 看到的是哪份，Step 0.1 就用哪份，不再全域重選）；空 → 全域反查。
# 這個值是使用者自己的引數（或使用者剛在 Phase 1 選定的），同樣先肉眼核對 [A-Za-z0-9._-]。
MP_NAME='<marketplace-name-or-empty>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
clean() { printf '%s' "$1" | LC_ALL=C tr -d '[:cntrl:]\\' | LC_ALL=C cut -c1-200; }   # 也去反斜線：zsh 的 echo 會展開 \n \t
case "$MP_NAME" in '<marketplace-name-or-empty>') MP_NAME="" ;; esac   # 未代入的佔位視同空
case "$PLUGIN_NAME" in
    ''|'<plugin-name>')
        echo "✗ Phase 0.1: 沒有 plugin 名稱。invocation 沒帶引數時，先跑 Phase 1 Step 1 推斷" >&2
        echo "  （只掃一個 marketplace），選定名稱後帶著它（與該 marketplace 名）重跑 Step 0.1。" >&2
        exit 1 ;;
    .*|-*|*[!A-Za-z0-9._-]*)
        echo "✗ Phase 0.1: plugin 名稱 '$(clean "$PLUGIN_NAME")' 不合法。" >&2
        echo "  名稱會進路徑與 argv，只接受 [A-Za-z0-9._-] 且不以 . 或 - 開頭。這不是 marketplace 的問題。" >&2
        exit 1 ;;
esac
# marketplace 名與 plugin 名同一條規則（_valid_name）：[A-Za-z0-9._-]，不以 . 或 - 開頭
case "$MP_NAME" in .*|-*|*[!A-Za-z0-9._-]*) echo "✗ Phase 0.1: marketplace 名稱不合法（只接受 [A-Za-z0-9._-]，不以 . 或 - 開頭）" >&2; exit 1 ;; esac
WANT_MP="$MP_NAME"   # 指定的範圍另存：下面的 read 會覆寫 MP_NAME，abort 訊息要知道本次有沒有指定

# 持有者列舉（#18）：plugin_holders 走索引（有 WANT_MP 就只走該名稱的列），每列 resolve_plugin_dir，
# 解析到**同一個實體目錄**的列只算一個持有者——巢狀同名 marketplace（父 manifest 的 source 指進子
# checkout、子 checkout 自己也宣告）父子兩列指向同一個目錄，那不是歧義、沒有「副本」可清。
# 真正不同的目錄才是不同持有者（同一 marketplace 的兩份 clone）：以 cwd 消歧；cwd 不在其中任何
# 一份就 abort 並列出全部，不 first-wins 靜默選一份——有指定 MP_NAME 才嚴、沒指定就放行是反的。
HOLDERS=$(plugin_holders "$PLUGIN_NAME" "$WANT_MP") || HOLDERS=""
RESOLVED=""
case "$(printf '%s\n' "$HOLDERS" | grep -c .)" in
    0) ;;
    1) RESOLVED="$HOLDERS" ;;
    *)
        HERE=$(pwd -P); BEST=""
        while IFS='|' read -r hmp hroot hdir; do
            [ -n "$hroot" ] || continue
            rp=$(cd "$hroot" 2>/dev/null && pwd -P) || continue
            # 取**最內層**（最長）的包含 root，同 Phase 1 Step 1：巢狀 checkout 時外層也包含 cwd，
            # 索引順序是 find 的目錄順序，不能靠「第一個命中」（#18 R7）
            case "$HERE" in "$rp"|"$rp"/*) [ ${#rp} -gt ${#BEST} ] && { BEST="$rp"; RESOLVED="$hmp|$hroot|$hdir"; } ;; esac
        done <<EOF
$HOLDERS
EOF
        if [ -n "$RESOLVED" ]; then
            SEL_ROOT=${RESOLVED#*|}; SEL_ROOT=${SEL_ROOT%%|*}
            echo "ℹ Phase 0.1: '$PLUGIN_NAME' 有多份實體不同的 checkout 持有；用包含目前目錄的那份（最內層）：$(clean "$SEL_ROOT")"
        else
            echo "✗ Phase 0.1: '$PLUGIN_NAME' 在多份實體不同的 checkout 裡都解析得到，而目前目錄不在其中任何一份：" >&2
            printf '%s\n' "$HOLDERS" | while IFS='|' read -r hmp hroot hdir; do echo "    $(clean "$hmp")  $(clean "$hroot")" >&2; done
            # 兩種分佈、兩種處方（本機 7 例中 6 例是跨 marketplace 各自上架，不是副本，#18 R7）：
            if [ "$(printf '%s\n' "$HOLDERS" | cut -d'|' -f1 | sort -u | grep -c .)" -gt 1 ]; then
                echo "  這些是**不同 marketplace** 各自上架的同名 plugin（都是現役，不是副本，別刪）。" >&2
                echo "  把要更新的那個 marketplace 名代入本 fence 的 MP_NAME 重跑（只在該 marketplace 裡解析）；" >&2
                echo "  或 cd 進要更新的那份 checkout 再跑 Step 0.1（本 fence 以 cwd 消歧）。" >&2
            else
                echo "  這是**同一個 marketplace 的多份 clone**。cd 進要更新的那份 checkout 再跑 Step 0.1（本 fence 以 cwd 消歧）；" >&2
                echo "  確定是過時副本的才清掉。" >&2
            fi
            exit 1
        fi ;;
esac
IFS="|" read -r MP_NAME MP_ROOT PLUGIN_DIR <<< "$RESOLVED"

if [ -z "$MP_ROOT" ] || [ ! -d "$MP_ROOT" ]; then
    if [ -n "$WANT_MP" ]; then
        echo "✗ Phase 0.1: plugin '$PLUGIN_NAME' 不在 marketplace '$WANT_MP' 的任何 checkout 裡（本次限定在該 marketplace 解析）。" >&2
    else
        # 只說「範圍內找到的都沒有」（#95）：marketplace 可能已註冊、只是在搜尋範圍外（#91 的情況）
        echo "✗ Phase 0.1: 搜尋範圍內找到的 marketplace 都沒有列出 plugin '$PLUGIN_NAME'（範圍外的 marketplace 即使已註冊也看不到，見下方）。" >&2
    fi
    echo "  已搜尋：$(list_marketplaces | while IFS= read -r m; do printf '%s ' "$(clean "$m")"; done)" >&2
    # 搜尋範圍要說出來（#91）：marketplace 放在更深的地方時，上面那份清單看起來就像「沒上架」。
    # 範圍改了（_marketplace_manifests 的 -maxdepth、第 4 層的 prune、略過的目錄名）這幾行要一起改。
    # 根目錄用 printf '%s\n' 印、保留反斜線（#95）：反斜線是路徑的一部分，clean 會把它去掉而印錯路徑；
    # echo 在 zsh 會解讀反斜線（\c 截斷整行），所以這一行不用 echo。
    printf '%s\n' "  搜尋範圍：$(printf '%s' "$MARKETPLACE_SEARCH_ROOT" | LC_ALL=C tr -d '[:cntrl:]' | LC_ALL=C cut -c1-200) 本身與底下一到三層的 repo。" >&2
    echo "    找的是 <repo>/.claude-plugin/marketplace.json，<repo> 是根目錄本身或它底下一到三層的任何目錄（目錄名不拘（下列四種除外），例如 <根>/a/b/repo）；" >&2
    echo "    算到檔案本身是 find 的深度 5（scripts/resolve-marketplace.sh 的 _marketplace_manifests）。名為 .git、node_modules、.build、.venv 的目錄不進去。" >&2
    echo "    只搜到這一層，是為了不讓 find 對整棵樹多走一層。" >&2
    echo "  marketplace 在範圍外時，把 MARKETPLACE_SEARCH_ROOT 設成那份 checkout 本身（含 .claude-plugin 的目錄）再跑 Step 0.1；" >&2
    echo "  設成更上層的目錄也可以，但那份 checkout 必須在它底下三層以內，否則 manifest 仍然超過深度 5。" >&2
    # 之後每個 block 的 load_plugin_ctx 都以「當下的」MARKETPLACE_SEARCH_ROOT 重建索引再驗（marketplace_index），
    # 只在 Step 0.1 設一次，下一個 block 就會以預設值重驗而失敗
    echo "  之後每個 block 開頭的 load_plugin_ctx 都會以當時的 MARKETPLACE_SEARCH_ROOT（沒設時是 \$HOME/Developer）重新索引、驗證，所以同一個值必須在之後每個 block 都設著，例如在啟動 Claude Code 的環境裡就設好。" >&2
    echo "" >&2
    echo "  plugin-update 只同步**已上架**的 plugin。你要的可能是：" >&2
    echo "    · plugin 檔案已存在（例如在它自己的原始碼 repo 裡）但還沒上架" >&2
    echo "      → /harness-devtools:plugin-deploy $PLUGIN_NAME" >&2
    echo "    · plugin 還不存在" >&2
    echo "      → /harness-devtools:plugin-create" >&2
    echo "" >&2
    echo "  若它是 binary-backed（MCP server / CLI），plugin-deploy 的 Step 2.5 會在" >&2
    echo "  release 沒有 binary asset 時 BLOCK，所以更前面要先在 binary 的原始碼 repo 跑：" >&2
    echo "    → /harness-devtools:mcp-deploy   （或 CLI 專案用 /harness-devtools:cli-deploy）" >&2
    echo "" >&2
    # 沒命中的幾種樣子要分開講（#18）：manifest 根本沒這個 entry（上面的建議才對）、
    # entry 在但 source 不可用（rc 2：修 manifest）、此機器沒有可用 python3（rc 3：
    # 只有 plugins/<name> 佈局能偵測）、manifest 讀不動（rc 4：修 JSON）、source 是
    # 合法但非本地的寫法（rc 5：git-subdir 物件 / URL——manifest 沒壞，plugin-update
    # 只處理本地佈局）。後四種都不是「沒上架」，上面兩個建議對它們都是錯的方向。
    # 走一次 marketplace_index（name<TAB>root，與 find_plugin_marketplace 同一份遍歷，
    # 被 shadow 的 checkout 也在），不逐名重建索引。印出的每個值都是第三方檔案內容：
    # 去控制字元、截斷。
    while IFS="$(printf '\t')" read -r mp root; do
        [ -n "$root" ] || continue
        resolve_plugin_dir "$root" "$PLUGIN_NAME" >/dev/null 2>&1; rc=$?
        [ "$rc" -eq 1 ] && continue
        src=$(plugin_source_of "$root" "$PLUGIN_NAME" 2>/dev/null)
        mp=$(clean "$mp"); root=$(clean "$root")
        case "$rc" in
            0) if [ -n "$WANT_MP" ] && [ "$mp" != "$WANT_MP" ]; then
                   echo "  ℹ '$mp' ($root) 解析得到——它屬於 marketplace '$mp'，不是你指定的 '$WANT_MP'。指定錯了就改 MP_NAME；要用這份就代入 '$mp'。" >&2
               else
                   echo "  ℹ '$mp' ($root) 其實解析得到，但持有者列舉沒回它——root 路徑含 | 分隔符（被跳過），或索引在兩次走訪之間變了；直接檢查該 root。" >&2
               fi ;;
            2) printf '  ⚠ %s (%s) 的 manifest 列了 %s，但 source（untrusted，已截斷；printf 不展開反斜線）= [%s]\n' "'$mp'" "$root" "'$PLUGIN_NAME'" "$src" >&2
               echo "    不可用：source 本身有問題（空、非字串、絕對、..、引號、|、控制字元、目錄不存在、symlink 逃出 root）→ 修該 manifest；" >&2
               echo "    或目標目錄不是這個 plugin（沒有 plugin manifest（.claude-plugin/plugin.json 或 plugin.json）、JSON 壞掉、或其 name 不等於 '$PLUGIN_NAME'）→ 修那個目錄的 plugin.json。" >&2
               echo "    這是確定的錯誤，不會退回探 plugins/${PLUGIN_NAME}。" >&2 ;;
            3) echo "  ⚠ '$mp' ($root)：此機器沒有可用的 python3，讀不了 manifest；只有 plugins/$PLUGIN_NAME 這種佈局偵測得到，而它不存在。" >&2 ;;
            4) echo "  ⚠ '$mp' ($root) 的 marketplace.json 讀不動（權限 / JSON 解析失敗 / 形狀不對），且 plugins/$PLUGIN_NAME 未物化。" >&2
               echo "    這不是「沒上架」——先修 JSON（常見：多餘逗號）。" >&2 ;;
            5) printf '  ℹ %s (%s) 列了 %s，source（untrusted，已截斷；printf 不展開反斜線）= [%s]\n' "'$mp'" "$root" "'$PLUGIN_NAME'" "$src" >&2
               echo "    是合法但非本地的寫法（git-subdir 物件 / URL），且 plugins/$PLUGIN_NAME 未物化。" >&2
               echo "    manifest 沒壞；plugin-update 只處理本地佈局。要更新它，先把 subtree 物化到 plugins/${PLUGIN_NAME}。" >&2 ;;
            *) echo "  ⚠ '$mp' ($root)：resolve_plugin_dir 回了未預期的 rc ${rc}。" >&2 ;;
        esac
    done <<EOF
$(marketplace_index)
EOF
    exit 1
fi

if [ -z "$PLUGIN_DIR" ] || [ ! -d "$PLUGIN_DIR" ]; then
    # plugin_holders 命中就一定帶第三欄；走到這裡代表 resolver 契約被改了
    # （例如有人把它退回兩欄），不是 marketplace 的問題。一樣 abort——見下段。
    echo "✗ Phase 0.1: plugin_holders 回了 '$(printf '%s' "$RESOLVED" | LC_ALL=C tr -d '[:cntrl:]' | cut -c1-200)'，第三欄不是目錄。" >&2
    echo "  resolve-marketplace.sh 的契約是 name|root|plugin_dir（#18）；請對它跑" >&2
    echo "  scripts/test-resolve-marketplace.sh。" >&2
    exit 1
fi

# plugin-update 同步的就是 plugin.json 的 version：目錄沒有 manifest（materialized git-subdir
# subtree，如 akashic-mcp——靠目錄名 + plugin 形狀被承認）就沒有版本可讀、可比、可 bump。
# 在這裡擋，不要等 Phase 2 讀到空字串（讀不到 ≠ 已同步，#18）。manifest 位置由 resolver 的
# 同一套查法給（.claude-plugin/plugin.json 或 plugin.json），後面每個 fence 用 ${PLUGIN_MANIFEST}。
PLUGIN_MANIFEST=$(plugin_manifest_path "$PLUGIN_DIR") || {
    echo "✗ Phase 0.1: $(clean "$PLUGIN_DIR") 沒有 plugin manifest（.claude-plugin/plugin.json 或 plugin.json）。" >&2
    echo "  它靠目錄名與 plugin 形狀被承認（materialized subtree），沒有 version 可同步——plugin-update 對它無事可做；" >&2
    echo "  要讓它可更新，先在該目錄補 .claude-plugin/plugin.json（name + version）。" >&2
    exit 1
}
# 把驗證過的三元組寫進 context 檔（私有 state 目錄、mktemp+mv、純資料）：之後每個 block 只載回
# 並重驗，agent 不代入任何第三方值。marketplace 名稱含非法字元（來自第三方 manifest）在這裡就擋掉。
CTX=$(plugin_ctx_path "$PLUGIN_NAME")
write_plugin_ctx "$CTX" "$MP_NAME" "$MP_ROOT" "$PLUGIN_DIR" "$PLUGIN_NAME" || {
    rc=$?
    echo "✗ Phase 0.1: 無法寫 context（rc ${rc}）：marketplace 名稱 '$(clean "$MP_NAME")' 不在 [A-Za-z0-9._-]（untrusted manifest，不採用）、root / plugin 目錄含引號、控制字元、|，或 state 目錄不可寫。" >&2
    exit 1
}
echo "→ Step 0.1 OK: marketplace=$(clean "$MP_NAME") root=$(clean "$MP_ROOT") plugin_dir=$(clean "$PLUGIN_DIR") manifest=$(clean "$PLUGIN_MANIFEST") context=$CTX"
```

**`PLUGIN_DIR` 也 gate，理由和 `MP_ROOT` 一樣（#18）**：在 #18 之前這個 skill 有 17 處自己
把路徑組成 `$MP_ROOT/plugins/$PLUGIN_NAME`。對 `source: "./plugin"` 的單一 plugin
marketplace（che-keychain、che-apple-mail-mcp、che-ical-mcp）那個目錄不存在，而後面每一個
「檔案在不在」的偵測都把不存在讀成「沒有」——`IS_BINARY_BACKED=false`、`binary_version`
空、README 六信號全跳過——和 `MP_ROOT` 為空時一模一樣，只是這次 `MP_ROOT` 是對的。
路徑現在只有一個來源：manifest 的 `plugins[].source`，由 `resolve_plugin_dir` 解析。

**這是 abort，不是 warn。** 繼續下去的每一條路徑都是對錯的目標動手，而其中一條會
主動邀請使用者 push 一個不相干的 repo。

**同名 plugin 被多份實體不同的 checkout 持有時**（本機目前有 7 個：bestocr、parallel-ai-agents、
che-creative-suite、che-dropbox-ignore、che-pixel-mcp、che-svg-mcp 各在兩個 marketplace 上架；
che-apple-mail-mcp 有兩份 clone），`/plugin-update <name>` 不再靜默取索引第一份：站在要更新的
checkout 裡跑、或帶 marketplace 名（Step 0.1 的 `MP_NAME`），否則 Step 0.1 會列出全部持有者並 abort。

**每個 bash block 自己載回 context（#18）**：agent 是分次呼叫 Bash 工具執行這份 SKILL.md
的，shell 變數不跨呼叫存活。Step 0.1 設好的 `MP_ROOT` / `PLUGIN_DIR` 到 Phase 0.3 那個
shell 已經不存在——空的 `$PLUGIN_DIR/.mcp.json` 測的是 `/.mcp.json`，答案是「沒有」，而
「沒有」正是本 issue 要消滅的那種靜默失敗。所以 Step 0.1 把驗證過的三元組寫進 context 檔
（`write_plugin_ctx`），之後**每一個**用到 `$MP_ROOT` / `$PLUGIN_DIR` 的 block 都以同一段
前導開頭：`load_plugin_ctx` 載回並**重驗**（名稱合法、`MP_ROOT` 仍是該 marketplace 的
候選、`resolve_plugin_dir` 仍給同一個目錄），然後 `cd "$MP_ROOT"`。這樣 (a) 同名多
checkout 時 Step 0.1 gate 過的那份 root 才是後面 `git push` 的那份——靠名稱重選會走另一套
tie-break；(b) root / plugin 目錄不經 agent 代入；唯一會被 agent 貼回的第三方值是 marketplace
名——它在 resolver 的**索引層**就過了 `[A-Za-z0-9._-]`（不合法的 marketplace 整個不列入，
`list_marketplaces` / `marketplace_index` / `plugin_holders` 印不出它），Phase 1 印出、代入
Step 0.1 時再以 shell `case` 二次守門；(c) 每個含 git 的 fence 都在 marketplace repo 內跑——Phase 0.5 Step 3 的 commit / push
也有專用 fence，agent 不在對話裡現組 git 指令。這不是「重組路徑」：路徑
仍然只從 manifest 來，只是每個 shell 各驗一次。**表格儲存格與散文裡的 `<PLUGIN_DIR>` 是
敘述，不是可執行的指令；可執行的形式只在帶前導的 fence 裡。**

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
```

> **為什麼 Phase 2 Step 3「新 Plugin 需加入 entry」不涵蓋這個情形**：那一步處理的是
> 「plugin 檔案**已經在** marketplace repo 的 `plugins/` 底下，但 `marketplace.json`
> 還沒有它的 entry」。首次上架缺的是**把 plugin 放進 marketplace repo** 這一步，而
> 那是 `plugin-deploy` 的工作。兩者字面上都像「新 plugin」，但缺的東西不同。

---

## Phase 0.3: Sync Intent Gate（v1.17.0+, no-op short-circuit）

> **為什麼這 phase 在 Phase 0.5 之前**：Phase 0.5 鎖的是 git state 的「敢不敢 push」決定。**0.3 鎖的是更上游的問題：你跑 plugin-update 到底是想 sync 什麼？** 如果這個問題的答案是「沒有」，跑下去純粹是 no-op + 浪費 user 時間 + 風險誤 push 別人的 unrelated commits（在 marketplace monorepo 場景特別容易發生）。
>
> **歷史脈絡**：早期 plugin-update 預設「跑了就是有東西要 sync」，binary-backed plugin 沒改 shell + binary 沒新 release 時走完整個 flow 卻什麼都沒同步是常見坑。今天 (v1.17.0 #66) 的 root cause 是 user 從 binary repo 跑 plugin-update 但 binary 沒 release、shell 沒改 — 純運氣靠 Phase 0.5 抓到 unrelated unpushed commits 才 abort。0.3 把這個運氣升格成顯式 gate。
>
> **Relationship to Phase 0.5**：0.3 處理「該不該動」，0.5 處理「怎麼安全 push」。0.3 abort → 不進 0.5；0.3 pass → 0.5 接手。

### Step 1: 偵測 binary-backed plugin

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1

# 四個結構信號收斂在 scripts/plugin-binary-meta.sh（#22），這裡只消費：
#   .mcp.json ∨ bin/ 下**任何一般檔案**含 release URL ∨ hooks/ 下任何一般檔案含同一 URL pattern（不限 *.sh）∨ manifest 有 binary pin
# 判準是 URL 形狀（`gh release download` / `api.github.com/repos/…/releases` / `github.com/…/releases/(download|tags|latest)`，
# 與 idd-close 的 has_binary_wrapper 同一條），不是檔名後綴（che-keychain 的 wrapper 叫 bin/che-keychain）、也不是變數名
# （REPO= 與 GITHUB_REPO= 都不是判準）。不掃 skills/ 散文——harness-devtools 自己的 SKILL.md 就會命中（#18 R4）。
# helper 不用 glob（find 列檔），zsh nomatch 不會中止 fence（#18 R7）；不用 `ls | xargs grep | head` 那種退出碼恆 0 的 pipeline（#18 R5）。
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-binary-meta.sh" && command -v plugin_binary_pin >/dev/null 2>&1 || { echo "✗ 載不到 scripts/plugin-binary-meta.sh（plugin cache 不完整或檔案壞掉）— binary 判定無法進行；不得當成「非 binary-backed」" >&2; exit 1; }
BINARY_HITS=$(plugin_is_binary_backed "$PLUGIN_DIR" "$PLUGIN_MANIFEST"); case $? in 0) IS_BINARY_BACKED=true ;; 4) IS_BINARY_BACKED=unknown ;; *) IS_BINARY_BACKED=false ;; esac
echo "→ Phase 0.3 Step 1: IS_BINARY_BACKED=${IS_BINARY_BACKED}${BINARY_HITS:+ ($BINARY_HITS)}"
# 判不出（.mcp.json 不是合法 JSON / manifest 讀不動）不是「沒有」：Step 2 會 abort，不讓它變成非 binary-backed 的 Case A（#22 verify R8）
[ "$IS_BINARY_BACKED" != unknown ] || echo "  ⚠ 有探測點答不出來（${BINARY_HITS}）— 先修好那個檔案；這不是「非 binary-backed」"
[ "$IS_BINARY_BACKED" != false ] || echo "  （四個信號皆未命中：.mcp.json / bin/* 含 release URL / hooks/* 含 release URL / manifest 有 binary_version 或 binaryVersion。不等於一定沒有 binary——但已沒有其他結構信號可查；wrapper 不放在 bin/ 或 hooks/ 的佈局本 skill 不認）"
```

**非 binary-backed plugin（純 skill / rule / agent）也照跑 Step 2**（#19）：它們的 binary 信號為空（`BINARY_UNRELEASED` 空 → 不進 Case B），但 `MP_DRIFT`、`SHELL_RECENT_TOUCHES`、`SHELL_DIRTY` 這三個信號跟 binary 無關、只算在 Step 2 裡——跳過 Step 2 等於純 shell plugin 在 Phase 2 之前沒有任何地方判定「marketplace.json 落後了沒」，也沒有 no-op 早退。#19 之前這裡寫「跳過 Phase 0.3，直接走 Phase 0.5」，理由是「沒改 → Phase 0.5 自然 abort」；但 0.5 看的是**此刻**有沒有待推送，跟「30 天內改過、已 push、marketplace 還沒鏡像」是正交的（那正是 Case C 該接住的情境），而 2026-08-31 che-apple-mail-mcp 3.0.0 的誤攔就是兩道 gate 判準正交的結果。

### Step 2: 收集 sync 候選變更（所有 plugin；binary 部分只對 binary-backed 有值）

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1

# 路徑一律走 sys.argv，不內嵌進 python 原始碼：$PLUGIN_DIR 來自 manifest（第三方檔案），
# 內嵌成 open('$PLUGIN_DIR/...') 時路徑裡一個 ' 就是任意程式碼執行（#18 R1 security）。
# (a) 從 plugin.json 取 binary_version + shell version
# manifest 路徑來自 load_plugin_ctx 的 ${PLUGIN_MANIFEST}（.claude-plugin/plugin.json 或根目錄 plugin.json，
# 與 resolver 承認目錄時用的同一套查法）——不要自己組 .claude-plugin/plugin.json（#18 R6：safari-browser
# 等根目錄佈局 resolver 認、消費端讀不到）。
[ -n "$PLUGIN_MANIFEST" ] || { echo "✗ Phase 0.3: $PLUGIN_DIR 沒有 plugin manifest — 沒有 version 可同步（Step 0.1 應已擋下）" >&2; exit 1; }
SHELL_VERSION=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$PLUGIN_MANIFEST" 2>/dev/null)
# 讀不到 ≠ 已同步：空版本號不能拿去比對
[ -n "$SHELL_VERSION" ] || { echo "✗ Phase 0.3: 讀不到 $PLUGIN_MANIFEST 的 version — 無法判定 sync intent" >&2; exit 1; }
case "$SHELL_VERSION" in *[!0-9A-Za-z.+-]*) echo "✗ Phase 0.3: $PLUGIN_MANIFEST 的 version 含非法字元（只接受 [0-9A-Za-z.+-]）— 第三方值不進決定行" >&2; exit 1 ;; esac
# binary pin 與結構信號一律經 scripts/plugin-binary-meta.sh（#22）。**pin 是 wrapper 自己決定的**，逐 wrapper 從三種來源（封閉列舉）讀：
# (1) wrapper 檔內字面 DESIRED_VERSION="x.y.z"（agent-cacher / che-latex-mcp / che-telegram-mcp）；(2) wrapper 用 grep 讀 plugin.json 的
# 哪個 key（binary_version / binaryVersion / version，依它自己寫的優先序；che-keychain 讀 binaryVersion 再 version、che-apple-notes-mcp 只讀 version）；
# (3) 都沒有 → no-pin。**沒有** manifest 層的全域回退——R1 不回退、R2 回退 version 都錯，因為兩者都用 manifest 猜 wrapper 在做什麼（#22 verify R2）。
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-binary-meta.sh" && command -v plugin_binary_pin >/dev/null 2>&1 || { echo "✗ 載不到 scripts/plugin-binary-meta.sh（plugin cache 不完整或檔案壞掉）— binary 判定無法進行；不得當成「非 binary-backed」" >&2; exit 1; }
# Step 1 的判定不跨 fence：同一個 helper 重算（值不靠上一個 shell）；判不出（rc 4）→ abort，不當成非 binary-backed（#22 verify R8）
BINARY_HITS=$(plugin_is_binary_backed "$PLUGIN_DIR" "$PLUGIN_MANIFEST"); case $? in 0) IS_BINARY_BACKED=true ;; 4) echo "✗ Phase 0.3: binary-backed 判不出（${BINARY_HITS}：.mcp.json 不是合法 JSON 或 manifest 讀不動）— 先修好再重跑；不得當成非 binary-backed" >&2; exit 1 ;; *) IS_BINARY_BACKED=false ;; esac
BINARY_VERSION=""; BINARY_PIN_SRC=""; PBP_RC=""
if [ "$IS_BINARY_BACKED" = true ]; then
    PBP=$(plugin_binary_pin "$PLUGIN_DIR" "$PLUGIN_MANIFEST"); PBP_RC=$?
    BINARY_VERSION=${PBP%%|*}; BINARY_PIN_SRC=${PBP#*|}
    # pinsrc 可能是逗號串：che-telegram-mcp 兩支 wrapper 各自字面 pin 同一版本 → `wrapper:a.sh,wrapper:b.sh`（bump 要兩支都改，#22 verify R3）
    case "$PBP_RC" in
      2) echo "⚠ $PLUGIN_DIR 的 wrapper 各自 pin 不同版本（$(plugin_binary_wrappers "$PLUGIN_DIR" "$PLUGIN_MANIFEST" | grep -v '|none$' | cut -d'|' -f2,6,7 | tr '\n' ' ')）— 不是單一 pin，視為 unknown"; BINARY_VERSION=""; BINARY_PIN_SRC=conflict ;;
      4) case "$BINARY_PIN_SRC" in
           *,*) echo "⚠ $PLUGIN_DIR 的 wrapper 各自的 pin 來源 ${BINARY_PIN_SRC} 中有讀不出的（字面被動態覆寫 / 移動 ref / manifest key 缺值）— plugin 的 pin unknown（不是 no-pin；不印任何一支的值）" ;;
           wrapper:*) echo "⚠ $PLUGIN_DIR 的 ${BINARY_PIN_SRC#wrapper:} 對 DESIRED_VERSION 的賦值鏈裡有本 skill 讀不出的一環（引數 / 動態運算 / 有條件的覆寫，或不是 x.y.z 的字面如 latest、v1.2.3）— pin 讀不到（不是 no-pin：wrapper 有 pin 的概念，只是本 skill 讀不出值；要讓 Case E / Phase 5 可用，把 pin 寫成字面或讀 plugin.json 的 key）" ;;
           *) echo "⚠ $PLUGIN_DIR 的 wrapper 讀 plugin.json 的 ${BINARY_PIN_SRC}，但 $PLUGIN_MANIFEST 沒有可用的值（key 缺 / 值非法 / 讀不到）— pin unknown（不是 no-pin：key 已被 wrapper 點名，該做的是在 manifest 給它一個 x.y.z）" ;;
         esac; BINARY_VERSION=""; BINARY_PIN_SRC="unreadable:${BINARY_PIN_SRC}" ;;
    esac
fi

# (b) 比對 marketplace.json — 落後嗎？「entry 不存在」（rc 1，Phase 2 Step 3 要新增整個 entry）與「entry 缺 version」
# （rc 0 印空，Phase 2 Step 2 補一個欄位）是兩件事，各印各的理由；兩者都算落後（MP_DRIFT=yes），不是「'' != x 剛好」
# 那種巧合（#22 第 4 點）。manifest 讀不動就 abort——它是 Step 0.1 剛讀過的檔，讀不動是真的壞了。
MP_VERSION=$(marketplace_entry_version "$MP_ROOT" "$PLUGIN_NAME"); MEV_RC=$?
case "$MEV_RC" in
  0) [ -n "$MP_VERSION" ] || echo "ℹ marketplace.json 的 '$PLUGIN_NAME' entry has no version — 視為落後，Phase 2 Step 2 會補上" ;;
  1) echo "ℹ marketplace.json 沒有 '$PLUGIN_NAME' 的 entry — 視為落後，Phase 2 Step 3 會新增" ;;
  3) echo "⚠ marketplace.json 的 '$PLUGIN_NAME' entry 的 version 含非法字元 — 視為落後"; MP_VERSION="" ;;
  *) echo "✗ Phase 0.3: 讀不動 $MP_ROOT/.claude-plugin/marketplace.json（rc ${MEV_RC}）— 無法判定 sync intent" >&2; exit 1 ;;
esac
MP_DRIFT=$([ "$MP_VERSION" != "$SHELL_VERSION" ] && echo yes || echo no)

# (c) Shell 檔案最近 N 個 commits 是否觸到此 plugin？
# pathspec 用絕對 ${PLUGIN_DIR}（git 接受 worktree 內的絕對路徑；同檔 Phase 2.5 亦然），並帶
# --literal-pathspecs（目錄名含 * ? [ 時不得當 glob）。不要相對化：${PLUGIN_DIR#$MP_ROOT/} 把
# MP_ROOT 當 glob、對 repo 即 plugin 的佈局會變空字串。root-sourced plugin（source "."）的
# pathspec 是整個 repo：對它這個信號等於「repo 30 天內有沒有 commit」，是佈局語意，不是誤報。
# git 答不出來（不是 work tree、HEAD 未生、git 缺席）不能變成「30 天內沒改」再變成 Case A 的「事實」：
# 先探一次，探不到就 abort（Phase 0.3 在 0.5 之前，這裡是第一個碰 git 的地方）
git rev-parse --is-inside-work-tree >/dev/null 2>&1 && git rev-parse -q --verify HEAD >/dev/null 2>&1 \
  || { echo "✗ Phase 0.3: $MP_ROOT 不是可用的 git work tree（或沒有任何 commit）— 無法判定 sync intent。plugin-update 的 Phase 0.5 / 2 / 5 都要 push，純本地目錄型 marketplace 不在它的服務範圍" >&2; exit 1; }
SHELL_RECENT_TOUCHES=$(git --literal-pathspecs log --since="30 days ago" --name-only --pretty=format: \
    -- "$PLUGIN_DIR/" 2>/dev/null \
    | grep -v '^$' | sort -u | head -10)
# (c') 工作目錄裡**未提交**的改動：git log 看不到它們，而「改完就跑 /plugin-update」正是本 skill 的主要情境——
# 沉睡 30 天的 plugin 改完未 commit，沒有這個信號會被 Case A 用一句假的「30 天內沒改」擋掉（#19 R1）
SHELL_DIRTY=$(git --literal-pathspecs status --porcelain -- "$PLUGIN_DIR" .claude-plugin/marketplace.json 2>/dev/null)   # 含 marketplace.json 自己的未提交鏡像（#19 R2）
DIRTY_N=$(printf '%s' "$SHELL_DIRTY" | grep -c .)
# (c'') 已 commit、尚未推送、且動到本 plugin 或 marketplace.json 的 commit：30 天窗口看不到超過 30 天的，
# 而 #19 之前純 shell plugin 靠 Phase 0.5 Case B 接住這個狀態——0.3 對所有 plugin 執行後不能先一步 exit 0（#19 R2）。
# @{u} 答不出來（沒有 upstream / detached HEAD）跟上面的 work-tree 探測同一條規則：abort，不得靜默當 0（#19 R3）
UPSTREAM=$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) \
  || { echo "✗ Phase 0.3: 目前 branch 沒有 upstream tracking（或 detached HEAD）— 未推送的變更無法判定。先 git branch --set-upstream-to=<remote>/<branch>（或 push -u）再重跑" >&2; exit 1; }
SHELL_UNPUSHED=$(git --literal-pathspecs log --oneline "$UPSTREAM..HEAD" -- "$PLUGIN_DIR" .claude-plugin/marketplace.json 2>/dev/null) \
  || { echo "✗ Phase 0.3: 算不出 $UPSTREAM..HEAD" >&2; exit 1; }
UNPUSHED_N=$(printf '%s' "$SHELL_UNPUSHED" | grep -c .)
REPO_UNPUSHED=$(git rev-list --count "$UPSTREAM..HEAD" 2>/dev/null) || { echo "✗ Phase 0.3: 算不出 $UPSTREAM..HEAD" >&2; exit 1; }

# (d) BINARY repo: main 是否有 unreleased commits（信號移植自 #66 Phase 1.5 強化）
# owner/repo 由 plugin_binary_repo 從**會下載 release 的** wrapper 檔抽：有 bin/ wrapper 時只看 bin/——hooks/ 的 check script 指向舊 fork
# 不能決定 Case E 追哪個 remote 的 tag（#22 verify R3）；hook-only 佈局才看 hooks/。逐個 release 下載點讀 repo 位置的值（issue 第 2 點
# 「從 URL 抽、不靠變數名」——字面 o/r，或每次賦值都是字面 o/r 的變數），跨檔合併；rc 2 / 4 時 (d) 不找 clone、(e) 印 unknown、bump 拒絕。
# detect_binary_repo 定義在本 fence 內（函式也不跨 Bash 呼叫存活）：在三個常見路徑找 local clone；找不到 → 空（best-effort）。
BINARY_REPO=$(plugin_binary_repo "$PLUGIN_DIR"); PBR_RC=$?
# repo 逐個 release 下載點讀（字面 o/r，或檔內每次賦值都是字面 o/r 的變數；其餘記為未知）：rc 0 恰一個已知 repo /
# rc 1 沒有下載點 / rc 2 多個 repo，或已知 repo 旁還有未知的下載點 / rc 4 只有未知的下載點。文件與 issues 連結不是下載點；
# 有 bin/ wrapper 時 hook 不被諮詢（che-things-mcp 那種 hook 指舊 fork 不是衝突）。rc 2 / 4 都不比對 release-ahead（見 (e)）
case "$PBR_RC" in
  2) echo "⚠ $PLUGIN_DIR 的下載點指向多個 repo，或有下載點的 repo 判不出（$(plugin_binary_wrappers "$PLUGIN_DIR" | cut -d'|' -f2,5 | tr '\n' ' ')；repo 欄空 = 該檔不只一個或判不出）— 不歸屬到單一 repo；請統一" ;;
  4) echo "⚠ $PLUGIN_DIR 的 release 下載點 repo 判不出（變數被動態賦值、\$OWNER/\$NAME 這類組合、或非字面的值）— 不是「沒有 repo」" ;;
esac
detect_binary_repo() {
    local repo="$1" base c
    [ -n "$repo" ] || return 1
    base=${repo##*/}
    case "$base" in .|..|.*|-*) return 1 ;; esac            # 檔案內容組出的路徑段，不接受 . / .. / 隱藏 / 選項形
    for c in "$HOME/Developer/$base" "$HOME/Developer/che-mcps/$base" "$HOME/code/$base"; do
        [ -d "$c/.git" ] && { printf '%s\n' "$c"; return 0; }
    done
    return 1
}
# 四態：數字 = 比對過；unknown = 沒 clone / 沒 tag / 沒 main、**或 binary-backed 但 plugin.json 沒宣告版本**
# （查不到不是 0，#18 R4/R5）；空 = 非 binary-backed
# unknown 分五個子態（封閉列舉），Step 4 Case B 的問句與建議不同：no-wrapper（bin/ 與 hooks/ 沒有任何檔案會下載 release——manifest 的
# pin 沒有消費者，wrapper 不在這兩個目錄的佈局本 skill 不認）/ no-pin（會下載的 wrapper 不讀任何版本，該做的是給它一個 pin，不是 release）/
# pin-unreadable（wrapper 點名了 manifest key，值缺或非法）/ pin-conflict（多支 wrapper pin 不同版本）/ no-clone（有 pin 但本機沒有 clone / tag / main 可核對）。
BINARY_UNRELEASED=""; BINARY_UNKNOWN_WHY=""; BINARY_REPO_PATH=""
if [ "$IS_BINARY_BACKED" = true ] && [ -z "$BINARY_VERSION" ]; then
    BINARY_UNRELEASED=unknown
    case "$BINARY_PIN_SRC" in
      conflict)     BINARY_UNKNOWN_WHY=pin-conflict ;;      # ⚠ 已在 (a) 印出
      unreadable:*) BINARY_UNKNOWN_WHY=pin-unreadable ;;    # ⚠ 已在 (a) 印出
      *) case " ${BINARY_HITS} " in
           *" bin:"*|*" hook:"*) BINARY_UNKNOWN_WHY=no-pin
             echo "⚠ plugin 是 binary-backed（${BINARY_HITS}）但會下載 release 的 wrapper（bin/；沒有 bin/ 時是 hooks/）沒有 pin（無 DESIRED_VERSION 字面、也不讀 plugin.json 的 binary_version / binaryVersion / version）— binary 的 release 狀態與 release-ahead 都無法核對；給 wrapper 一個 pin 是手動步驟（Case B no-pin 會問）" ;;
           *) BINARY_UNKNOWN_WHY=no-wrapper
             echo "⚠ plugin 是 binary-backed（${BINARY_HITS}）但 bin/ 與 hooks/ 沒有任何檔案會下載 release — manifest 的 pin 沒有消費者，release-ahead 無法歸屬到任何 wrapper（wrapper 不放在 bin/ 或 hooks/ 的佈局本 skill 不認；Case B no-wrapper 會問）" ;;
         esac ;;
    esac
fi
if [ -n "$BINARY_VERSION" ]; then
    BINARY_UNRELEASED=unknown; BINARY_UNKNOWN_WHY=no-clone
    # 下載點不能歸屬到單一已知 repo（rc 2 / 4）時，印出來的第一個 repo 不是「那個」repo——不拿它去找 clone 比 unreleased commits（#22 verify R11）
    BINARY_REPO_PATH=""; [ "$PBR_RC" = 0 ] && { BINARY_REPO_PATH=$(detect_binary_repo "$BINARY_REPO") || BINARY_REPO_PATH=""; }
    if [ -d "$BINARY_REPO_PATH" ] && git -C "$BINARY_REPO_PATH" rev-parse -q --verify "refs/tags/v$BINARY_VERSION" >/dev/null 2>&1 \
       && git -C "$BINARY_REPO_PATH" rev-parse -q --verify main >/dev/null 2>&1; then
        BINARY_UNRELEASED=$(git -C "$BINARY_REPO_PATH" log "v$BINARY_VERSION..main" --oneline 2>/dev/null | wc -l | tr -d ' ')
        BINARY_UNKNOWN_WHY=""
    fi
fi

# (e) Release ahead of pin（#22 第 3 點）：latest release tag 比 pin 新 → **正向** sync 信號（Case E：先問要不要 bump pin）。
# 這是 common-release-flow「release 完自動跑 plugin-update」鏈唯一需要的動作；此前沒有任何 phase 看這個方向
# （Phase 1.5 Signal 2 只看反方向：main 超前 release）。走 gh（帶認證、失敗回 rc）；取不到 → unknown：印一行、不阻擋、
# 不進 Case E——「查不到」不是「已是最新」。測試用 PBM_GH 注入 stub，不打網路。
RELEASE_LATEST=""; RELEASE_AHEAD=""
if [ "$IS_BINARY_BACKED" = true ] && [ -n "$BINARY_VERSION" ] && { [ "$PBR_RC" = 2 ] || [ "$PBR_RC" = 4 ]; }; then
    # wrapper 指向多個 repo：latest 只能來自其中一個，bump 卻會改每支 wrapper 的 pin → 不比對、不進 Case E（bump fence 也拒絕；#22 verify R4）
    RELEASE_AHEAD=unknown; echo "ℹ $PLUGIN_DIR 的下載點不能歸屬到單一已知 repo（rc ${PBR_RC}）— release-ahead 未核對；要 bump 請手動逐 wrapper 改"
elif [ "$IS_BINARY_BACKED" = true ] && [ -n "$BINARY_VERSION" ] && [ -n "$BINARY_REPO" ]; then
    RELEASE_LATEST=$(latest_release_version "$BINARY_REPO") || RELEASE_LATEST=""
    if [ -z "$RELEASE_LATEST" ]; then
        RELEASE_AHEAD=unknown; echo "ℹ 取不到 ${BINARY_REPO} 的 latest release（gh 未登入 / 網路 / 沒有 release）— release-ahead 信號未核對（不是「已是最新」）"
    else
        version_gt "$RELEASE_LATEST" "$BINARY_VERSION"; VG_RC=$?
        case "$VG_RC" in
          0) RELEASE_AHEAD=$RELEASE_LATEST ;;
          1) RELEASE_AHEAD=no ;;
          *) RELEASE_AHEAD=unknown; echo "ℹ latest release '${RELEASE_LATEST}' 與 pin '${BINARY_VERSION}' 不是 x.y.z 形，無法比較 — release-ahead 信號未核對" ;;
        esac
    fi
elif [ "$IS_BINARY_BACKED" = true ] && [ -n "$BINARY_VERSION" ]; then
    RELEASE_AHEAD=unknown; echo "ℹ $PLUGIN_DIR 沒有可讀出 repo 的 release 下載點 — release-ahead 信號未核對"
fi

# ── Step 3 + Step 4 的判定在同一個 shell 完成（值不跨 fence）；印出 Case 與數字，
#    Step 4 只依這一行派發。Case A 的 abort 也在這裡。順序 E → C → B → A：pin 落後 release 時先問 bump，
#    否則 Case C 會帶著舊 pin 把 shell 同步出去（che-keychain 0.3.0 的實況，#22）。
#    unattended（IDD_ALL_UNATTENDED=1）下**不 bump**，不論 pin 來源：印 AUDIT（pin 落後 release、需要人處理），照 shell 信號的 case 走。
#    R2–R11 有過無人值守的自動 bump + commit + push（Case E-auto）；pin 是從 wrapper 的 shell 程式碼靜態讀出來的，而每一輪驗證都能
#    舉出一種讀錯的寫法——讀錯的後果是自動推出錯誤的 commit。#22 verify R11 後由使用者決定拿掉：讀錯的後果改為「向人提出錯誤建議」。──
if [ "$MP_DRIFT" = "yes" ] || [ -n "$SHELL_RECENT_TOUCHES" ] || [ -n "$SHELL_DIRTY" ] || [ -n "$SHELL_UNPUSHED" ]; then SHELL_CASE=C
elif [ "$BINARY_UNRELEASED" = unknown ]; then SHELL_CASE=B          # 查不到 → 交給使用者，不當 0
elif [ "${BINARY_UNRELEASED:-0}" -gt 0 ] 2>/dev/null; then SHELL_CASE=B
else SHELL_CASE=A; fi
SYNC_CASE=$SHELL_CASE
if [ -n "$RELEASE_AHEAD" ] && [ "$RELEASE_AHEAD" != no ] && [ "$RELEASE_AHEAD" != unknown ]; then
    if [ "${IDD_ALL_UNATTENDED:-}" = 1 ]; then
        echo "AUDIT: Phase 0.3 pin v${BINARY_VERSION} (${BINARY_PIN_SRC}) behind latest release v${RELEASE_AHEAD} of ${BINARY_REPO} — not bumped under unattended (a pin bump needs a human: run plugin-update attended and choose Case E); continuing as Case ${SHELL_CASE}"
    else SYNC_CASE=E; fi
fi
echo "→ Phase 0.3 sync intent: Case $SYNC_CASE — marketplace=${MP_VERSION:-<missing>} plugin.json=$SHELL_VERSION drift=$MP_DRIFT recent_touches=$(printf '%s' "$SHELL_RECENT_TOUCHES" | grep -c .) dirty=$DIRTY_N unpushed_here=$UNPUSHED_N repo_unpushed=$REPO_UNPUSHED upstream=$UPSTREAM binary=${BINARY_VERSION:-none}${BINARY_PIN_SRC:+ pinsrc=$BINARY_PIN_SRC} unreleased=${BINARY_UNRELEASED:-n/a}${BINARY_UNKNOWN_WHY:+ why=$BINARY_UNKNOWN_WHY} binary_repo=${BINARY_REPO_PATH:-none} repo=${BINARY_REPO:-none} latest=${RELEASE_LATEST:-n/a} release_ahead=${RELEASE_AHEAD:-n/a}"
case "$SYNC_CASE" in
  E)
    echo "→ Phase 0.3: latest release v${RELEASE_AHEAD} of ${BINARY_REPO} is newer than the pin v${BINARY_VERSION} (source: ${BINARY_PIN_SRC}; plugin version: ${SHELL_VERSION}; shell_case=${SHELL_CASE}) — Step 4 Case E asks whether to bump the pin；「proceed without bumping」→ 照 Case ${SHELL_CASE} 走"
    exit 0 ;;
  A)
    echo "✗ Phase 0.3: Nothing to sync."
    echo "  - marketplace.json @ ${MP_VERSION:-<missing>} matches plugin.json @ $SHELL_VERSION"
    echo "  - no plugin file changes in last 30 days; no uncommitted changes under the plugin dir / marketplace.json; no unpushed commit touching them"
    if [ -n "$BINARY_VERSION" ]; then echo "  - binary v$BINARY_VERSION: 0 unreleased commits on main（本機 clone 與 tag 皆核對過）"
    else echo "  - not binary-backed（無 .mcp.json / bin 或 hooks 的 release URL / binary pin；無 binary 可核對）"; fi
    [ "$RELEASE_AHEAD" = no ] && echo "  - latest release v${RELEASE_LATEST} of ${BINARY_REPO} is not newer than the pin (${BINARY_PIN_SRC})"
    [ "$RELEASE_AHEAD" = unknown ] && echo "  - release-ahead check could not run（見上方 ℹ）— pin 是否落後 latest release 未核對"
    case "$RELEASE_AHEAD" in ''|no|unknown) ;; *) echo "  - latest release v${RELEASE_AHEAD} of ${BINARY_REPO} is NEWER than the pin v${BINARY_VERSION} (${BINARY_PIN_SRC}) — not bumped under unattended（見上方 AUDIT；attended 會是 Case E）" ;; esac
    echo ""
    # MP_DRIFT 比的是本機的兩個 JSON，跟 remote 無關：repo 還有未推送 commit 時，刷 cache 抓到的仍是舊版（#19 R2）
    if [ "$REPO_UNPUSHED" = 0 ]; then
        echo "  If you intended to force a marketplace cache refresh anyway (repo has 0 unpushed commits vs $UPSTREAM),"
        echo "  bypass plugin-update and run: claude plugin marketplace update $MP_NAME"
    else
        echo "  Note: this repo has $REPO_UNPUSHED unpushed commit(s) vs $UPSTREAM that do not touch this plugin or marketplace.json —"
        echo "  this run stops here, so Phase 0.5 Step 5's cross-plugin warning will NOT run for them; push them first if a cache refresh is what you want."
    fi
    remove_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")"   # 本次 invocation 到此結束
    exit 0 ;;
  C)
    echo "→ Phase 0.3: sync intent confirmed"
    [ "$MP_DRIFT" = "yes" ] && echo "  - marketplace.json drift: ${MP_VERSION:-<missing>} → $SHELL_VERSION"
    [ -n "$SHELL_RECENT_TOUCHES" ] && echo "  - recent shell changes: $(printf '%s\n' "$SHELL_RECENT_TOUCHES" | grep -c .) files"
    [ -n "$SHELL_DIRTY" ] && echo "  - uncommitted changes under the plugin dir / marketplace.json: $DIRTY_N status entries（attended 時 Phase 0.5 會問要不要 commit，unattended 則 auto-abort）"
    [ -n "$SHELL_UNPUSHED" ] && echo "  - unpushed commits touching this plugin / marketplace.json: ${UNPUSHED_N}（Phase 0.5 會依優先序表分類——B / D / E——後問要不要 push；unattended 則 auto-abort）"
    case "$BINARY_UNKNOWN_WHY" in
      no-wrapper)     echo "  - binary-backed by declaration only — no file under bin/ or hooks/ downloads a release; release status not checked" ;;
      no-pin)         echo "  - binary-backed but the downloading wrapper has no pin — release status not checked（給 wrapper 一個 pin 後重跑才會有 Case E 的 release-ahead 檢查）" ;;
      pin-unreadable) echo "  - binary-backed but the pin source (${BINARY_PIN_SRC#unreadable:}) has no readable value — release status not checked（見上方 ⚠）" ;;
      pin-conflict)   echo "  - wrappers pin different versions — release status not checked（見上方 ⚠）" ;;
      no-clone)       echo "  - binary v$BINARY_VERSION: unreleased-commit check could not run（no local clone / tag / main）— see Phase 1.5" ;;
    esac
    [ "$RELEASE_AHEAD" = unknown ] && echo "  - release-ahead check could not run（見上方 ℹ）— pin 是否落後 latest release 未核對"
    [ "${BINARY_UNRELEASED:-0}" -gt 0 ] 2>/dev/null && echo "  - binary main has $BINARY_UNRELEASED unreleased commits (see Phase 1.5 for warn detail)"
    exit 0 ;;
  B)
    case "$BINARY_UNKNOWN_WHY" in
      no-wrapper)     echo "→ Phase 0.3: binary-backed by declaration only (no file under bin/ or hooks/ downloads a release) — release status cannot be checked; shell unchanged, marketplace in sync — Step 4 Case B (unknown / no-wrapper) asks" ;;
      no-pin)         echo "→ Phase 0.3: binary-backed but the downloading wrapper has no pin — release status cannot be checked; shell unchanged, marketplace in sync — Step 4 Case B (unknown / no-pin) asks" ;;
      pin-unreadable) echo "→ Phase 0.3: the pin source (${BINARY_PIN_SRC#unreadable:}) has no readable value（見上方 ⚠）— release status cannot be checked; shell unchanged, marketplace in sync — Step 4 Case B (unknown / pin-unreadable) asks" ;;
      pin-conflict)   echo "→ Phase 0.3: wrappers pin different versions — release status cannot be checked; shell unchanged, marketplace in sync — Step 4 Case B (unknown / pin-conflict) asks" ;;
      no-clone)       echo "→ Phase 0.3: binary v$BINARY_VERSION could not be checked (no local clone / tag / main${BINARY_REPO_PATH:+; clone found at $BINARY_REPO_PATH}); shell unchanged, marketplace in sync — Step 4 Case B (unknown / no-clone) asks" ;;
      *)              echo "→ Phase 0.3: binary main has $BINARY_UNRELEASED unreleased commits since v$BINARY_VERSION; shell unchanged, marketplace in sync — Step 4 Case B asks" ;;
    esac
    exit 0 ;;
esac
```

> **`detect_binary_repo` heuristic**：吃 Step 2 由 `plugin_binary_repo` 抽出的 owner/repo（每個 release 下載點 repo 位置上的字面，或檔內每次賦值都是字面 o/r 的變數，e.g. `PsychQuant/che-apple-mail-mcp`），然後在常見路徑下找 local clone：`$HOME/Developer/<repo>` / `$HOME/Developer/che-mcps/<repo>` / `$HOME/code/<repo>`。找不到就跳過 binary-repo-drift 信號（不 fail-stop — 信號是 best-effort）。

### Step 3: Sync intent 判斷

把 Step 2 收集到的信號濃縮成「真的有東西要 sync 嗎？」的 boolean：

| 信號命中 | sync intent | 解讀 |
|---------|------------|------|
| marketplace.json 版本落後 plugin.json (`MP_DRIFT=yes`) | YES | shell 已 bump 但 marketplace 沒同步 — 經典 plugin-update use case |
| 30 天內有 plugin 檔案 commits（`SHELL_RECENT_TOUCHES` 非空）| YES | shell 真的有改動 |
| plugin 目錄或 marketplace.json 有未提交改動（`SHELL_DIRTY` 非空）| YES | 改完還沒 commit——本 skill 的主要情境；attended 時 Phase 0.5 Case C/D 會問怎麼 commit |
| 有未推送 commit 動到 plugin 目錄或 marketplace.json（`SHELL_UNPUSHED` 非空）| YES | 上次 push 失敗 / 手動 commit 未推；Phase 0.5 依優先序表分類（clean → B、dirty → D、分歧 → E）後問要不要 push |
| Binary repo `main` 超前 last release ≥ 1 commits | MAYBE | 提示「binary 有 unreleased commits — 是不是該先 mcp-deploy / release？」|
| latest release tag 比 manifest 的 binary pin 新（`RELEASE_AHEAD=<x.y.z>`，#22）| **YES（Case E，先問）** | release 剛發、pin 還是舊的——common-release-flow 的自動鏈就是為這一步存在；先問 bump，bump 後回 Step 2 重跑（落到 Case C）|
| 全部都沒命中 | **NO** | nothing to sync — short-circuit abort |

### Step 4: AskUserQuestion 5-case dispatch（順序 E → C → B → A；D 是 unattended 的覆蓋規則）

#### Case A: Nothing to sync → abort

當 (a) `MP_DRIFT=no` AND (b) `SHELL_RECENT_TOUCHES` 為空 AND (b') `SHELL_DIRTY` 為空（plugin 目錄與 marketplace.json 無未提交改動）AND (b'') `SHELL_UNPUSHED` 為空（無未推送 commit 動到它們）AND (c) `BINARY_UNRELEASED` 是**核對過的** 0 或空（純 shell plugin；查不到算 unknown，走 Case B）AND (d) `RELEASE_AHEAD` 不是版本號（`no` / `unknown` / 空；是版本號就是 Case E）：

訊息與 `exit 0` 由 Step 2 的 fence 在同一個 shell 印出（值不跨 fence）；agent 看到
`Case A` 那行就停止。

#### Case B: Binary 狀態是唯一信號 → AskUserQuestion

當 (a) `MP_DRIFT=no` AND (b) `SHELL_RECENT_TOUCHES` 為空 AND (b') `SHELL_DIRTY` 為空 AND (b'') `SHELL_UNPUSHED` 為空 AND (c) `BINARY_UNRELEASED` 是 `>= 1` **或 `unknown`**（查不到不是 0，#18）。四個 shell 信號任一命中都是 Case C，不是 Case B。
Step 2 那行 `unreleased=… why=…` 決定用哪個問句模板——三個子態的正確處置不同，套錯模板就是給錯處方：

**B-count**（`unreleased=<N>`，N ≥ 1）：

```
question: "Binary repo `main` 累積 <Step 2 印出的 unreleased> 個未 release 的 commits (last release: v<Step 2 印出的 binary>)。Shell 沒改、marketplace.json 已同步。怎麼處理？"
options:
  - "abort, release binary first (default, recommended)"
    description: "exit; 到 <Step 2 印出的 binary_repo> 跑 /harness-devtools:mcp-deploy（CLI 用 cli-deploy），號碼要大過 plugin 的 version; 完成後重跑 plugin-update（Phase 0.3 Case E 會拿新 release 跟 pin 比並提議 bump——pin 在 wrapper 字面或 wrapper 讀的 manifest key）"
  - "proceed anyway (force shell sync only)"
    description: "略過 binary release 提醒，繼續走 Phase 0.5+ 同步 shell（binary 仍是舊版）— 只適合純 documentation / shell-side bug fix 的情境"
  - "abort"
    description: "exit; 不動 anything"
```

**B-unknown / no-pin**（`unreleased=unknown why=no-pin`：會下載 release 的 wrapper **不讀任何版本**——檔內沒有字面 `DESIRED_VERSION`、也沒點名 plugin.json 的 key（下載 latest）。pin 由 wrapper 決定（R3 起沒有 manifest 層回退），所以「在 plugin.json 補 key」對這種 wrapper 是 no-op；該做的是**給 wrapper 一個 pin**——這是手動步驟，Case E 的 bump fence 只改既有的 pin）：

```
question: "<plugin> 是 binary-backed，但它的 wrapper 不讀任何版本（沒有 DESIRED_VERSION 字面、也不讀 plugin.json 的 key），無法核對 binary 是否已 release。Shell 沒改、marketplace.json 已同步。怎麼處理？"
options:
  - "proceed anyway (shell sync only)"
    description: "繼續 Phase 0.5+ 同步 shell；binary 狀態未核對（不是「已核對沒問題」）"
  - "abort, give the wrapper a pin first (recommended)"
    description: "exit; 讓 wrapper 讀一個 pin：在 wrapper 檔內寫字面 DESIRED_VERSION=\"x.y.z\"，或讓它 grep plugin.json 的 binary_version / binaryVersion（並在 manifest 放對應的值）——只改 manifest 而 wrapper 不讀，下次仍是 no-pin。之後 Phase 0.3 (e) 才會拿 pin 跟 latest release 比"
  - "abort"
    description: "exit; 不動 anything"
```

**B-unknown / no-wrapper**（`why=no-wrapper`：manifest 宣告了 pin 或 `.mcp.json` 非空，但 bin/ 與 hooks/ 沒有任何檔案會下載 release）：用 no-pin 模板，問句改成 Step 2 那行 ⚠ 的內容；recommended 選項改成「abort, put the downloader under bin/ (or hooks/) first」——這不是「補 pin」，pin 已經在；是佈局本 skill 認不出。

**B-unknown / pin-unreadable / pin-conflict**（`why=pin-unreadable`：wrapper 點名了 plugin.json 的某個 key 但 manifest 沒有可用的 x.y.z 值，或 wrapper 對 `DESIRED_VERSION` 的最後一次賦值不是字面（CLI 引數 / 動態運算，如 omlx 的 `DESIRED_VERSION="${2:-}"`）；`why=pin-conflict`：多支 wrapper pin 不同版本）：用同一個模板，問句改成 Step 2 那行 ⚠ 的內容；recommended 選項改成「abort, fix the manifest key first」／「abort, unify the wrappers' pins first」——這兩種都不是「補 pin」，是修既有的 pin。

**B-unknown / no-clone**（`unreleased=unknown why=no-clone`：有 pin（wrapper 字面或 wrapper 讀的 manifest key），但本機沒有 clone / tag / `main` 可比對）：

```
question: "plugin.json pin 了 binary v<Step 2 印出的 binary>，但本機找不到可核對的 clone / tag / main（binary_repo=<Step 2 印出的 binary_repo>），無法確認 main 是否有未 release 的 commits。Shell 沒改、marketplace.json 已同步。怎麼處理？"
options:
  - "proceed anyway (shell sync only)"
    description: "繼續 Phase 0.5+ 同步 shell；binary 狀態未核對"
  - "abort, fetch tags / clone first (recommended)"
    description: "exit; 在 binary repo 跑 git fetch --tags（或先 clone 到 ~/Developer/<repo>），再重跑 plugin-update"
  - "abort"
    description: "exit; 不動 anything"
```

三個模板的任何 abort 選項 → exit 0，並先 `remove_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")"`（帶前導的一行 fence，同 Phase 0.5 Step 3）——留著的 context 會讓下一次執行從中途接上。只有 `proceed` 保留 context（Phase 0.5 之後每個 fence 都要載它）。
選 `proceed anyway` → 繼續 Phase 0.5。

#### Case E: Latest release 比 pin 新 → AskUserQuestion bump（#22）

當 Step 2 那行印 `release_ahead=<x.y.z>`（不是 `no` / `unknown` / `n/a`）且 attended。**E 先於 C**：release 剛 push、pin 還是舊版時，四個 shell 信號多半也命中（release 前通常改過 shell），落到 Case C 會把舊 pin 連同 shell 一起同步出去——che-keychain 0.3.0 就是這樣：`binaryVersion` 停在 0.2.0、latest tag 已是 v0.3.0、沒有任何 phase 說「pin 落後」（#22 第 3 點）。

pin 的**來源**（Step 2 決定行的 `pinsrc=`；多支 wrapper 時是逗號串，**每個來源都要改**——che-telegram-mcp 兩支 wrapper 各有自己的 `DESIRED_VERSION`，只改一支會留下 helper 自己稱為 conflict 的狀態，#22 verify R3）決定 bump 改哪裡、以及選項怎麼標——三種來源封閉列舉，不得類推：

| `pinsrc` 含 | bump 改的是 | bump 選項的標籤 | plugin 的 `version` |
|---|---|---|---|
| `binary_version` / `binaryVersion` | `<PLUGIN_MANIFEST>` 該 key 那一行 | 「pin 與 plugin version 都改成 vX」 | 改成同一個號碼（見下） |
| `wrapper:<file>`（可多個） | 每支 wrapper 的 `DESIRED_VERSION="…"` 那一行（bin/；hook-only 佈局是 hooks/） | 「wrapper 的 DESIRED_VERSION（N 支都改）與 plugin version 都改成 vX」 | 改成同一個號碼（見下） |
| `version` | `<PLUGIN_MANIFEST>` 的 `"version"` 那一行 | 「**這會改 plugin 的 version** 到 vX（此 plugin 的 wrapper 讀 version 當 binary pin）」 | 就是 pin 本身——Phase 2 會鏡像、Phase 4 會裝 |

**plugin 與它的 binary 一律同號（#108）。** Claude Code 依 plugin 自己的 version 決定要不要換掉已安裝的 plugin；只改 pin 時 version 不變，已安裝的 plugin 不會更新，使用者拿不到新的 binary。所以 pin 與 version 一起改成新 release 的號碼，沒有「只改 pin」這個選項。只改了 plugin（例如 skill）時也一樣：binary 用新號碼重新建置、發布一次，再把兩個號碼都改過去。

以前兩個號碼不同的 plugin，下一次發版改成比兩邊都大的同一個號碼（例：plugin 1.14.0、binary 0.17.0 → 都是 1.15.0）。`scripts/plugin-release-check.sh next` 負責判斷：新 release 的號碼沒有大過**已發布的** plugin version 時，bump fence 會拒絕，並說出 binary 要用哪個號碼重新發布。

wrapper 指向**多個 repo** 時不進 Case E（Step 2 印 `release_ahead=unknown`）、bump fence 也拒絕——latest 只來自一個 repo，卻會改每支 wrapper 的 pin。

**bump 一律是 `(default)`**：兩個號碼本來就要相同，三種來源改完的結果都一樣（#108 取代了 #22 verify R3 依來源分預設的做法）。

```
question: "<repo> 的 latest release 是 v<release_ahead>，但 pin 還是 v<binary>（來源 <pinsrc>）；plugin version 目前是 <plugin version>。要 bump 嗎？"
options:
  - "<依上表的標籤>"                                    ← 加 (default)
    description: "逐檔單行字面替換、不重排；寫入前先查 v<release_ahead> 的 release 真的有 wrapper 要抓的 asset（沒有就拒絕——bump 到漏傳 asset 的 release 正是 Phase 5 要抓的失敗）；bump 後回 Step 2 重跑（會落到 Case C，Phase 0.5 問怎麼 commit）"
  - "proceed without bumping（pin 維持 v<binary>，本次只同步 shell）"
    description: "刻意留在舊版（新版有 regression）時用；照 Step 2 那行印出的 shell_case 走；release-ahead 會記進 Phase 5 report，不會靜默"
  - "abort"
    description: "exit; 不動 anything（先 remove_plugin_ctx）"
```

選 bump（第一項）→ 跑下面的 fence（代入 `NEW_PIN`），然後**回 Step 2 重跑**：此時 `SHELL_DIRTY` 非空 → Case C → Phase 0.5 Case C/D 會問怎麼 commit。attended 下不在這裡 commit——commit 是 Phase 0.5 的事；**若在 Phase 0.5 選 abort，這個 bump 仍在工作樹**（fence 印出的 `git checkout -- <files>` 可復原；Phase 0.5 的 abort 選項描述都帶一句「本次若走過 Case E bump，改動仍在工作樹」）。
選 `proceed without bumping` → 同 Case B 的 proceed：context 保留，照 Step 2 那行印出的 `shell_case=` 走（C → Phase 0.5；A → 印一句後 abort；B → 該子態的 Case B 模板），Phase 5 report 的 Phase 0.3 列寫 `E → not bumped`。

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-binary-meta.sh" && command -v plugin_binary_pin >/dev/null 2>&1 || { echo "✗ 載不到 scripts/plugin-binary-meta.sh（plugin cache 不完整或檔案壞掉）— binary 判定無法進行；不得當成「非 binary-backed」" >&2; exit 1; }
# 一個代入值：NEW_PIN 是 Step 2 印出的 release_ahead（來自 gh，仍過 allowlist）。plugin 的 version 由這個 fence 自己升（#108），不是選項。
# 這個 fence 只在 attended 下跑、只改檔不 commit——commit 是 Phase 0.5 的事（無人值守的自動 bump 已於 #22 verify R11 後拿掉）
NEW_PIN='<release_ahead-from-step-2>'
case "$NEW_PIN" in ''|'<release_ahead-from-step-2>'|.*|-*|*[!0-9A-Za-z.+-]*) echo "✗ NEW_PIN 未代入或不合法（只接受 [0-9A-Za-z.+-]）" >&2; exit 1 ;; esac
[ "${IDD_ALL_UNATTENDED:-}" != 1 ] || { echo "AUDIT: Phase 0.3 Case E bump fence refused under unattended — a pin bump needs a human" >&2; exit 75; }
[ -n "$PLUGIN_MANIFEST" ] || { echo "✗ Case E: $PLUGIN_DIR 沒有 plugin manifest" >&2; exit 1; }
clean() { printf '%s' "$1" | LC_ALL=C tr -d '[:cntrl:]\\' | LC_ALL=C cut -c1-80; }
# 拒絕的兩個出口：寫入前（沒有檔案被改）與寫入後（檔案**已經改了**，印出改了哪些與復原指令，#22 verify R6）
refuse() { echo "✗ Case E: $1" >&2; exit 1; }
refuse_after_write() { echo "✗ Case E: $1 — 已改的檔案：${REL}；復原：git checkout -- ${REL}" >&2; exit 1; }
# pin 來源由 helper 從 wrapper 讀（與 Step 2 同一個判定）；不一致 / 讀不到就不寫
PBP=$(plugin_binary_pin "$PLUGIN_DIR" "$PLUGIN_MANIFEST"); PBP_RC=$?
OLD_PIN=${PBP%%|*}; SRCS=${PBP#*|}
case "$PBP_RC" in 0) ;; 2) refuse "wrapper 各自 pin 不同版本 — 先手動統一再重跑 Step 2" ;; *) refuse "讀不到 pin（rc ${PBP_RC}, source ${SRCS}）— Case E 只在有 pin 時出現；回 Step 2 重跑" ;; esac
[ "$OLD_PIN" != "$NEW_PIN" ] || { echo "ℹ Case E: pin 已是 v${NEW_PIN}（${SRCS}）— 沒有要改的；回 Step 2 重跑"; exit 0; }
# NEW_PIN 是 agent 代入的值：只往前——回退到舊 release 是把修掉的漏洞裝回去，要 rollback 請手動改（#22 verify R6）
version_gt "$NEW_PIN" "$OLD_PIN"; VG_RC=$?
[ "$VG_RC" = 0 ] || { [ "$VG_RC" = 1 ] && refuse "NEW_PIN v${NEW_PIN} 不比目前 pin v${OLD_PIN} 新 — 不做 rollback（要回退請手動改 pin）"; refuse "NEW_PIN '${NEW_PIN}' 或目前 pin '${OLD_PIN}' 不是 x.y.z 形，無法確認不是 rollback"; }
CUR_VERSION=$(python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])).get("version"); print(v if isinstance(v,str) else "")' "$PLUGIN_MANIFEST" 2>/dev/null)
case "$CUR_VERSION" in *[!0-9A-Za-z.+-]*) refuse "$PLUGIN_MANIFEST 的 version 含非法字元 — 先手動修好" ;; esac
# 目標清單（path|key，每行一個）：逐 wrapper 列決定——會下載的列是 bin/（沒有 bin/ 時是 hooks/）；字面 pin → 那支 wrapper 檔的 DESIRED_VERSION；
# manifest key → manifest 該 key（同一 key 只算一次）。**每個有 pin 的列都要改**：兩支 wrapper 共用同一字面 pin 時改兩支（#22 verify R3）
ROWS=$(plugin_binary_wrappers "$PLUGIN_DIR" "$PLUGIN_MANIFEST") || ROWS=""
EFF=hooks; printf '%s\n' "$ROWS" | grep -q '^bin|' && EFF=bin
TARGETS=""; KEYS=""; SKIPPED=""; REPOS=""
while IFS='|' read -r wdir wfile _ _ wrepo pin src; do
    [ "$wdir" = "$EFF" ] || continue
    [ -n "$pin" ] || { SKIPPED="${SKIPPED:+$SKIPPED }${wfile}"; continue; }
    [ -z "$wrepo" ] || case "|$REPOS|" in *"|$wrepo|"*) ;; *) REPOS="${REPOS:+$REPOS|}$wrepo" ;; esac
    case "$src" in
      wrapper:*) case "$wfile" in ''|.*|-*|*[!A-Za-z0-9._-]*|'?') refuse "wrapper 檔名不合法（helper 印 ?）— 不寫" ;; esac
                 [ -f "$PLUGIN_DIR/$wdir/$wfile" ] || refuse "$PLUGIN_DIR/$wdir/$wfile 不存在"
                 TARGETS="${TARGETS}${PLUGIN_DIR}/${wdir}/${wfile}|DESIRED_VERSION
" ;;
      binary_version|binaryVersion|version)
                 case "$KEYS" in *"|$src|"*) ;; *) KEYS="${KEYS:-|}$src|"; TARGETS="${TARGETS}${PLUGIN_MANIFEST}|${src}
" ;; esac ;;
      *) refuse "未知的 pin 來源 '${src}'" ;;
    esac
done <<EOF
$ROWS
EOF
[ -n "$TARGETS" ] || refuse "沒有可改的目標（pin 來源 ${SRCS}）"
[ -z "$SKIPPED" ] || echo "ℹ Case E: ${SKIPPED} 本 skill 讀不出 pin（pinsrc=none：檔內沒有 DESIRED_VERSION 字面、也沒點名 plugin.json 的 key）— 未改；它實際下載什麼本 skill 不知道"
# 多 repo：NEW_PIN 只是其中一個 repo 的 tag，卻會寫進每支 wrapper → 拒絕（Step 2 對這種 plugin 本來就印 release_ahead=unknown；#22 verify R4）
case "$REPOS" in *"|"*) refuse "wrapper 指向多個 repo（${REPOS}）— v${NEW_PIN} 只屬於其中一個，不逐支自動改；手動逐 wrapper 處理" ;; esac
# 同一支 wrapper 裡就有兩個下載 repo（primary || fallback）時，列的 repo 欄是空的——plugin 層的判定才看得到（#22 verify R8）
plugin_binary_repo "$PLUGIN_DIR" >/dev/null; case $? in 2|4) refuse "下載點指向多個 repo 或 repo 判不出 — v${NEW_PIN} 不能歸屬到單一 repo，不自動改；手動逐 wrapper 處理" ;; esac
TOUCHES_VERSION=no; case "$KEYS" in *"|version|"*) TOUCHES_VERSION=yes ;; esac
KEYDESC=$(printf '%s' "$TARGETS" | sed 's/^.*|//' | awk '!seen[$0]++' | paste -sd+ -)
if [ "$TOUCHES_VERSION" = yes ]; then echo "⚠ 這個 plugin 的 wrapper 讀 version 當 binary pin：bump 會改 **published plugin version** ${CUR_VERSION} → ${NEW_PIN}（Phase 2 鏡像、Phase 4 安裝）"; fi
# pin 變了，plugin 的 version 一定跟著升（#108）：version 沒變時 Claude Code 不會換掉已安裝的 plugin，新的 pin 到不了使用者。
# version 就是 pin 時（TOUCHES_VERSION）上面的目標已經包含它；其他的改成與新 pin 同號；新 pin 沒有大過目前的 version 時拒絕，因為 version 不能往下
if [ "$TOUCHES_VERSION" = yes ]; then SET_VERSION=no; NEW_VERSION=$NEW_PIN
else
    SET_VERSION=yes
    NEW_VERSION=$(bash "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-release-check.sh" next --version "${CUR_VERSION:-none}" --new-pin "$NEW_PIN" --plugin-dir "$PLUGIN_DIR" 2>&1) \
      || refuse "plugin version '${CUR_VERSION}' 不能改成 v${NEW_PIN}：$(printf '%s\n' "$NEW_VERSION" | head -1)"
fi
# asset 預檢（#22 verify R3）：目標 release 得真的有每支 wrapper 要抓的 asset——bump 到漏傳 asset 的 release 正是 Phase 5 要抓的失敗，本 fence 不製造它。
# 宣告的 asset 名（RELEASE_ASSET= / ASSET_NAME= / BINARY_NAME=）才核對；沒宣告的說「未預檢」，不猜。missing 拒絕、unknown 放行並印出
# 狀態只升不降（missing > unknown > ok）：第一支缺 asset、第二支查不到，結論仍是「缺」——之前每列無條件覆寫，讓一個已知的缺被後一列蓋成 unknown（#22 verify R4 HIGH）
ASSET_STATE=ok
worsen() { case "$ASSET_STATE:$1" in missing:*) ;; *:missing) ASSET_STATE=missing ;; ok:unknown) ASSET_STATE=unknown ;; esac; }
while IFS='|' read -r wdir wfile asset _ repo pin src; do
    [ "$wdir" = "$EFF" ] && [ -n "$pin" ] || continue
    if [ -z "$asset" ] || [ -z "$repo" ]; then worsen unknown; echo "❓ Case E: ${wfile} 沒宣告 asset 名（RELEASE_ASSET= / ASSET_NAME= / 用於下載的 BINARY_NAME=）或抽不到 repo — v${NEW_PIN} 的 asset 未預檢"; continue; fi
    if ASSETS=$(release_assets "$repo" "$NEW_PIN"); then
        if printf '%s\n' "$ASSETS" | grep -qxF -- "$asset"; then echo "✅ Case E: ${asset} present in ${repo} release v${NEW_PIN}"
        elif printf '%s\n' "$ASSETS" | grep -qx '?'; then worsen unknown; echo "❓ Case E: ${repo} release v${NEW_PIN} has asset names that cannot be shown; ${asset} not matched — 未預檢"
        else worsen missing; echo "✗ Case E: ${asset} not in ${repo} release v${NEW_PIN} — bump 會讓 wrapper 抓不到 binary；先補傳 asset（mcp-deploy）再重跑" >&2; fi
    else worsen unknown; echo "❓ Case E: 取不到 ${repo} release v${NEW_PIN} 的 assets（gh 未登入 / 網路 / 沒有這個 release）— 未預檢"; fi
done <<EOF
$ROWS
EOF
[ "$ASSET_STATE" != missing ] || refuse "release v${NEW_PIN} 缺至少一支 wrapper 宣告的 asset（見上方 ✗）"
FILES=$(printf '%s' "$TARGETS" | sed 's/|[^|]*$//' | awk '!seen[$0]++'); [ "$SET_VERSION" = yes ] && FILES=$(printf '%s\n%s\n' "$FILES" "$PLUGIN_MANIFEST" | awk '!seen[$0]++')
REL=$(printf '%s\n' "$FILES" | sed "s|^$MP_ROOT/||" | tr '\n' ' ' | sed 's/ $//')
# 逐檔單行字面替換：只動 `"<key>": "<old>"`（manifest）或 `DESIRED_VERSION="<old>"`（wrapper）那一行；**先全部驗、每個目標恰一命中才一起寫**，
# 不 json.dump、不重排（#22 verify R2）。要一起升的 version 永遠在 manifest（wrapper 字面 pin 時就是第二個檔，#22 verify R3）
python3 -I - "$OLD_PIN" "$NEW_PIN" "$SET_VERSION" "$CUR_VERSION" "$PLUGIN_MANIFEST" "$TARGETS" "$NEW_VERSION" <<'PY'
import re, sys
import os
old, new, also, cur, manifest, targets, newver = sys.argv[1:8]
# one buffer per FILE: every key that lives in the same file is replaced in that buffer, and each file is written once —
# two plans for one manifest would each start from the original text and the second would undo the first (#22 verify R4)
bufs = {}; order = []
def buf(path):
    if path not in bufs:
        bufs[path] = open(path, encoding="utf-8").read(); order.append(path)
    return bufs[path]
for line in targets.splitlines():
    if not line:
        continue
    path, key = line.rsplit("|", 1)
    text = buf(path)
    if os.path.islink(path):
        sys.exit("refuse: %s is a symlink — replacing it would turn the link into a regular file; edit the target by hand" % path)
    if key == "DESIRED_VERSION":
        # the wrapper's literal pin, whatever the variable is called (DESIRED_VERSION, or VERSION= / PIN= at the release URL's
        # version position — #22 verify R11); exactly one `NAME="<old>"` line in the file, or nothing is written
        pat = re.compile(r'(^[ \t]*(?:(?:export|local)[ \t]+)?[A-Za-z_][A-Za-z0-9_]*=["\']?)' + re.escape(old) + r'(["\']?[ \t]*(?:[;#].*)?$)', re.M)
    else:
        pat = re.compile(r'("' + re.escape(key) + r'"[ \t]*:[ \t]*")' + re.escape(old) + r'(")')
    n = len(pat.findall(text))
    if n != 1:
        sys.exit("refuse: %d occurrence(s) of %s=%s in %s (need exactly 1) — nothing written" % (n, key, old, path))
    bufs[path] = pat.sub(lambda mo: mo.group(1) + new + mo.group(2), text, count=1)
if also == "yes":
    if os.path.islink(manifest):
        sys.exit("refuse: %s is a symlink — edit the target by hand" % manifest)
    text = buf(manifest)
    pv = re.compile(r'("version"[ \t]*:[ \t]*")' + re.escape(cur) + r'(")')
    if len(pv.findall(text)) != 1:
        sys.exit("refuse: version=%s not found exactly once in %s — nothing written" % (cur, manifest))
    bufs[manifest] = pv.sub(lambda mo: mo.group(1) + newver + mo.group(2), text, count=1)
# write each file via a temp file + atomic replace; if any step fails, say exactly which files ARE changed — never claim
# "nothing written" once the first file went through (#22 verify R5)
import os, stat, tempfile
# temp file: created O_EXCL with an unpredictable name IN the target's directory (a pre-placed `<path>.pbm-tmp` symlink cannot be
# followed), mode copied from the original before the atomic replace (a 0755 wrapper stays executable — the R6 writer dropped
# the bit, and git would have recorded a 100755→100644 mode change; #22 verify R6)
written = []; tmp = None
try:
    for path in order:
        mode = stat.S_IMODE(os.stat(path).st_mode)
        fd, tmp = tempfile.mkstemp(prefix=os.path.basename(path) + ".pbm-", dir=os.path.dirname(path) or ".")
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(bufs[path])
        os.chmod(tmp, mode)
        os.replace(tmp, path); tmp = None
        written.append(path)
except Exception as exc:
    pending = [p for p in order if p not in written]
    if tmp:
        try:
            os.unlink(tmp)
        except OSError:
            pass
    sys.stderr.write("write-failed: %s; written=%s pending=%s\n" % (exc, written, pending))
    sys.exit(2)
PY
PY_RC=$?
[ "$PY_RC" != 2 ] || refuse_after_write "寫入階段失敗（見上一行的 write-failed：written= 是已經改了的檔案）"
[ "$PY_RC" = 0 ] || refuse "替換被拒絕（見上一行）— 沒有任何檔案被改"
# 寫入後用 helper 重讀：rc 必須 0、值必須是 NEW_PIN——不把 rc 丟進 pipe（`| cut` 會吃掉退出碼，半改的樹會被報成成功，#22 verify R3）
NOWP=$(plugin_binary_pin "$PLUGIN_DIR" "$PLUGIN_MANIFEST"); NOW_RC=$?; NOW=${NOWP%%|*}
if [ "$NOW_RC" != 0 ] || [ "$NOW" != "$NEW_PIN" ]; then
    refuse_after_write "寫入後重讀 pin 得 '$(clean "$NOWP")'（rc ${NOW_RC}），不是 v${NEW_PIN} — 不 commit"
fi
echo "→ Phase 0.3 Case E: ${KEYDESC}: $(clean "$OLD_PIN") → $(clean "$NOW") in ${REL}; version: $(clean "${CUR_VERSION:-?}") → ${NEW_VERSION}"
printf '%s\n' "$FILES" | while IFS= read -r F; do [ -n "$F" ] && git --literal-pathspecs diff --stat -- "$F"; done
echo "→ 回 Phase 0.3 Step 2 重跑（會落到 Case C；Phase 0.5 會問怎麼 commit 這個改動）。要放棄：git checkout -- ${REL}"
```

選 `abort` → 同 Case B 的 abort：先 `remove_plugin_ctx`，exit 0。

**unattended（`IDD_ALL_UNATTENDED=1`）**：不 bump。Step 2 的 fence 印 `AUDIT: … not bumped under unattended`、照 shell 信號的 case（C / B / A）走；這個 bump fence 在 unattended 下直接拒絕（exit 75）。pin 落後 release 需要人在 attended 下跑 plugin-update、選 Case E。

> 歷史（#22 R2–R11）：曾有「Case E-auto」——unattended 下對專用 pin 來源自動改 pin、commit 並 push。pin 是從 wrapper 的 shell 程式碼靜態讀出的，十一輪驗證每輪都能舉出讀錯的寫法，讀錯的後果是自動推出錯誤的 commit；verify R11 後由使用者決定拿掉。

#### Case C: Sync intent confirmed → 通過 0.3，直接進 0.5

當 `MP_DRIFT=yes` OR `SHELL_RECENT_TOUCHES` 非空 OR `SHELL_DIRTY` 非空 OR `SHELL_UNPUSHED` 非空（與 Step 2 fence 的 `SYNC_CASE=C` 判定同一條）：正常 sync use case，print 簡短摘要後進入 Phase 0.5。

摘要由 Step 2 的 fence 印出（`→ Phase 0.3: sync intent confirmed` 與逐項數字）；agent 看到
`Case C` 那行就進 Phase 0.5。

#### Case D: idd-all unattended → auto-decide

當 plugin-update 在 `idd-all` orchestrator 下 invoke：
- Nothing to sync (Case A) → 同樣 abort（idd-all 在最終 report 標 "plugin-update skipped: no sync intent"）
- Binary 狀態是唯一信號 (Case B，含 unknown 的五個子態：no-wrapper / no-pin / pin-unreadable / pin-conflict / no-clone) → auto-abort（unattended 不該 force shell sync，也不該把「未核對」當「沒問題」）+ structured error，並 `remove_plugin_ctx`
- Latest release 比 pin 新 (Case E) → **不 bump**（不論 pin 來源），印 `AUDIT: … not bumped under unattended`，照 shell 信號的 case（C / B / A）繼續；pin 的 bump 需要人（#22 verify R11 後的決定）
- Sync intent confirmed (Case C) → 繼續 Phase 0.5（0.5 自己有 unattended handler）

設計同 Phase 0.5 Step 4：**需要人裁決的 case** 在 unattended mode 統一走 abort + audit trail；沒有裁決點的 case 通過（Phase 0.5 的 Case A clean start；E' pure behind 是 ff-only 後重測，重測落到哪個 case 就照那個 case）。

---

## Phase 0.5: Git State Preview & Confirmation Gate（v1.16.0+ #60）

> **為什麼這 phase 在 Phase 1 之前**:Phase 1+ 會 `git add` / `git commit` / `git push` / `claude plugin marketplace update`,在那之前,user 必須對樹上**既有**的變更（未提交 / 未推送 / 分歧，Case B–E）明確表態要不要一起推。clean start（Case A）沒有裁決點，直接通過（#19）——這代表在 clean start 下（含 unattended）**以下動作不經人工確認就會發生（封閉列舉，不得類推）**：(1) Phase 2 對 `.claude-plugin/marketplace.json` 的鏡像 commit + push——只在該檔的 entry 版本已等於 plugin.json 且相對 HEAD 有變更時，push 前列出視窗內混進的 commit 與其 plugin 歸屬；(2) Phase 3 `claude plugin marketplace update`（重拉 plugin index）；(3) Phase 4 `claude plugin update` / `install`（把 plugin 程式碼裝進本機；binary-backed plugin 的 wrapper 下次啟動會自動下載 release binary）；(4) Phase 2.7 推送版號 tag（#42）——opt-in：只在 git config `harness-devtools.releaseTag` 為 true（預設不打，使用者 2026-11-10 選定，https://github.com/PsychQuantAgent/che-plugin-devtools/issues/42#issuecomment-6754335966 ）、upstream 追蹤的是預設 branch、remote 上那個 branch 實際指向 HEAD（以 `ls-remote` 查）、plugin 目錄與 marketplace 是同一個 git repo、且七種版本來源全部一致時打，tag 打在升版號的那個 commit（不一致或讀不出 → 不打、unattended 印 `AUDIT:`），不移動、不覆寫既有 tag。還沒有版號 tag 的 plugin，第一次跑時會替**目前版本**補打在它當初升版號的 commit；更早的版本不補。attended 的 Case A 也不另外問，依據是使用者對 #42 的指示：「自動打，所以我才希望更新plugin，發版時應該要tag」（2026-11-09），以及 issue 的 Expected「不另外問要不要打」。Expected 還要求 tag 與推 branch 列在同一次確認裡，但 Case A 沒有推送確認可以併入；Case A 不問、以及第一次跑會補打目前版本，使用者在 2026-11-10 看過這兩項寫法後明確同意，原話記在 https://github.com/PsychQuantAgent/che-plugin-devtools/issues/42#issuecomment-6749112784 ；Case B–E 的 push 選項則把 tag 寫進同一次確認。#19 之前 unattended 在 Phase 0.5 一律 abort，(1)–(3) 從未在無人看管下執行過；現在它們是 common-release-flow 自動鏈刻意要的行為。(4) 由 #42 加入：使用者要求發版自動打 tag（上面那句指示），且同意 unattended 下來源一致就打（#42 Implementation Plan 核准時）；合併前使用者再決定改成 opt-in，開關沒開時 Phase 2.7 不打。binary pin 的 bump **不在**這個列舉裡：unattended 下從不自動 bump（#22）。其餘兩道互動閘在 unattended 下：**仍會 abort** 的只有 Phase 1.5 Step 4（binary 不同步）；Phase 2.5 Step 2（README stale）**不 abort**，自動「先略過」繼續 Phase 3，並印一行 `AUDIT:` 供 Phase 5 的最終 report 收錄。Phase 2.7 不是互動閘：它不問、不 abort，不打 tag 的情況在 unattended 下同樣印 `AUDIT:`。
>
> 既有 (pre-v1.16.0) 行為:Phase 1 Step 2 印出 `git status` 後接 narrative reminder text 「請先 commit + push」,但**沒實際 gate**,AI executor 可以印 reminder 後繼續。新 phase 把這個決定升格成 **AskUserQuestion** explicit dispatch,跟 skill 內既有 [Phase 1.5: External Binary Dependency Check](#phase-15-external-binary-dependency-check若有) + [Phase 2.5: README Freshness Check](#phase-25-readme-freshness-check) 同 pattern(用 section refs 而非 line numbers,避免後續 insert 後 stale)。
>
> **Relationship to IDD `pr_policy`**:`pr_policy` 控制 development-time PR-vs-direct-commit 決定(during `idd-implement`)。Phase 0.5 控制 release-time push-or-abort 決定(during `plugin-update`)。**Different lifecycle moments;Phase 0.5 不 consult / 不 override `pr_policy`**。

> **這道 gate 問的是什麼（#19）**：不是「有沒有東西要推」，而是「樹上**既有**、不屬於本次 sync 的東西要不要一起推」。Phase 2 若 marketplace.json 落後 plugin.json，會自己產生並 push 鏡像 commit（Phase 2 不 bump plugin.json——那是使用者或 release 流程做的），那個變更在 0.5 這個時間點**還不存在**——所以「樹乾淨、0 既有未推送」是最乾淨的起始狀態，不是「沒事可做」。#19 之前 Case A 對這個狀態 abort 並建議「bypass plugin-update 直接跑 marketplace update」，在 marketplace.json 還沒 bump 時那是錯的指引（2026-08-31 che-apple-mail-mcp 3.0.0：30 天內改過 ∧ 樹乾淨，0.3 Case C「繼續」與 0.5 Case A「exit 0」同時成立）。0.3 看歷史（該不該 sync）、0.5 看當下（既有的髒東西怎麼辦），兩者判準正交，各自只回答自己的問題。

### Step 1: Read-only Preview Block

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1

# Resolve upstream once + abort on missing/unusual configs (v1.16.0 fix #60-verify P1)
# - No upstream tracking → abort with structured error (don't silently proxy to origin/main)
# - Detached HEAD → abort
# - Incomplete rebase/merge → abort
if [ ! -e "$(git rev-parse --git-dir)/HEAD" ] || ! git symbolic-ref -q HEAD >/dev/null; then
    echo "✗ Detached HEAD or invalid HEAD; checkout a branch first." >&2
    exit 1
fi
GITDIR=$(git rev-parse --git-dir)
if [ -d "$GITDIR/rebase-merge" ] || [ -d "$GITDIR/rebase-apply" ] || [ -e "$GITDIR/MERGE_HEAD" ] || [ -e "$GITDIR/CHERRY_PICK_HEAD" ]; then
    echo "✗ Repo in incomplete rebase/merge/cherry-pick state; resolve before plugin-update." >&2
    exit 1
fi
UPSTREAM=$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || {
    echo "✗ No upstream tracking branch. Set with 'git branch --set-upstream-to=origin/<branch>' first." >&2
    exit 1
}
# UPSTREAM is now the canonical source for all comparisons (e.g. origin/main, upstream/feat-xyz)

echo "=== Git State Preview ==="
echo ""
echo "--- branch ---"
git branch --show-current
echo "(upstream: $UPSTREAM)"
echo ""
echo "--- working tree ---"
git status --short
echo "(empty = clean)"
echo ""
echo "--- unpushed commits (\"$UPSTREAM\"..HEAD) ---"
git log --oneline "$UPSTREAM"..HEAD
echo "(empty = none)"
echo ""
echo "--- divergence count (upstream <-> HEAD) ---"
git rev-list --left-right --count "$UPSTREAM"...HEAD
echo "(left = origin behind us; right = we ahead of origin; '0 0' = synced; '0 N' = ahead; 'M 0' = pure-behind; 'M N' = diverged)"
```

**Read-only by contract**:本 step **只 print + read**,不 mutate。Phase 1+ 才允許 `git add` / `git commit` / `git push`。

> **Why resolve `UPSTREAM` upfront**(v1.16.0 fix #60-verify P1):earlier draft used `origin/$(... | sed 's|^origin/||' || echo main)` chain which silently fell back to `origin/main` on no-upstream / fork remote workflow,defeating the L128 spec contract. New version aborts cleanly + uses single `$UPSTREAM` variable consistently.

### Step 2: State Detection (priority-ordered, v1.16.0 fix #60-verify P1)

從 preview output 判斷以下 case。**Detection 是 priority-ordered,先測 divergence,再測 dirty/clean × unpushed**:

| Priority | State | Detection signal |
|----------|-------|------------------|
| 1 (highest) | **Origin diverged** (Case E) | divergence `M N` with **M ≥ 1 AND N ≥ 1** — branches diverged, not just one-sided |
| 2 | **Pure behind** (Case E') | divergence `M 0` with **M ≥ 1 AND N = 0** — fast-forward case, short-circuit to fetch + ff merge (no need to AskUserQuestion;just `git pull --ff-only` then re-evaluate) |
| 3 | **Dirty + N unpushed** (Case D) | divergence `0 N` AND `git status --short` non-empty |
| 4 | **Dirty + 0 unpushed** (Case C) | divergence `0 0` AND `git status --short` non-empty |
| 5 | **Clean + N unpushed** (Case B) | divergence `0 N` AND `git status --short` empty |
| 6 (lowest) | **Clean start** (Case A) — 通過，不 dispatch | divergence `0 0` AND `git status --short` empty：沒有既有變更需要裁決；Phase 2 若 marketplace.json 有落差會自行 commit + push |

> **Why divergence wins** (priority 1-2 first):dirty + diverged 同時成立時,先處理 divergence(無法 push 在落後的 branch);user 可以 fetch + rebase 後再決定 dirty 怎麼處理。原 draft 把 dirty 跟 diverged 並列導致雙重匹配,新版用 priority order 消除歧義。
>
> **Pure-behind (Case E') 是新增 case** — origin 比 local 多 commits 但 local 無 unpushed,這是 `git pull --ff-only` 的乾淨情境;原 draft 漏列。

**Edge cases all → abort with structured error**(由 Step 1 preview block 的開頭 guard 處理):
- Detached HEAD → already aborted in Step 1
- No upstream tracking → already aborted in Step 1
- Incomplete rebase / merge / cherry-pick → already aborted in Step 1

### Step 3: AskUserQuestion Dispatch（Case B–E；Case A 通過、E\' ff-only 後重測）

任何一個選項導致 abort（exit 而不進 Phase 1）時，先 `remove_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")"`（帶前導的一行 fence）——留著的 context 會讓下一次執行從中途接上而跳過 Step 0.1 的 gate。**這條規則的範圍是 Phase 0.3 與 Phase 0.5 的 abort 選項、Phase 1.5 Step 4 的「中止」，以及 Phase 5 的正常收尾**（封閉列舉）；Phase 2 / 2.5 / 3 中途停住（例如 `claude plugin marketplace update` 失敗）不清，由載入端的 6 小時 TTL 兜底——那些點 agent 每次都會從 Step 0.1 重跑、Step 0.1 會覆寫。

依 detected state 跑對應的 AskUserQuestion（Case A 不問、Case E' 先 `git pull --ff-only` 再重測 Step 2）。**Default option = `abort` for any state with multiple sensible actions**;`push as-is` 只在 unambiguous clean+unpushed case 是 default。

**任何 push 選項在執行 push fence 之前，先跑 Step 5 的 cross-plugin 檢查**（push 之後 `$UPSTREAM..HEAD` 就是空集合，Step 5 會誤報「沒碰任何 plugin」，#18 R9）。Case A 路徑上唯一的 push 是 Phase 2 Step 4 自己的：它的 fence 在有混進來的 commit 時做同一段 `plugin_names_for_paths` 歸屬分析後才 push（#19 R2）。

**推送之後 Phase 2.7 會推版號 tag（#42；只在 git config `harness-devtools.releaseTag` 為 true 時，預設不打）**：tag 打在升版號的那個 commit（預設 branch 上）。下面 Case B–E 每個 push 選項的 description 都寫了這一點；開關開著時，同一次確認就涵蓋 tag，不另外問一次，開關沒開時確認裡不列 tag。Case A（clean start）本來就不問推送，tag 比照辦理，見本 phase 開頭封閉列舉的第 (4) 項。

**選項裡的 commit / push 動作一律用下面兩個 fence 執行，不在對話裡現組 `git push`**：Step 1 的
`cd "$MP_ROOT"` 到這個 Bash 呼叫已經失效，現組的 git 會跑在 session 的 cwd——那正是 Step 0.1
存在理由裡的那個災害（推了不相干的 repo）。兩個 fence 都帶前導，git 因此在 marketplace repo 內跑；
push 用 `git push`（Step 1 已確認 upstream 存在），不代入 branch 名。

```bash
# Case C「stage all + commit + push」/ Case D「amend」「commit dirty as new commit」的 commit 半段。
# COMMIT_MSG 是使用者在 AskUserQuestion 後給的訊息（自己的引數）；AMEND=yes 走 --amend --no-edit。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
# commit message 走 quoted heredoc → 檔案 → `git commit -F`：訊息裡的單引號是常態（don't、plugin's），
# 不能放進單引號常值；quoted delimiter 不展開任何東西，唯一的逃逸是一整行恰等於 MSGEOF（#18 R9）
AMEND='<yes-or-empty>'
case "$AMEND" in yes) : ;; *) AMEND="" ;; esac
MSGF=$(mktemp) || exit 1
cat > "$MSGF" <<'MSGEOF'
<commit-message-or-empty>
MSGEOF
git add -A -- "$MP_ROOT"   # pathspec 收斂到 marketplace root：巢狀在外層 repo 的 marketplace 不得把外層一起 stage
if [ -n "$AMEND" ]; then git commit --amend --no-edit
elif grep -qv '^<commit-message-or-empty>$' "$MSGF" && grep -q . "$MSGF"; then git commit -F "$MSGF"
else echo "✗ 需要 commit message" >&2; rm -f "$MSGF"; exit 1; fi
rm -f "$MSGF"
```

```bash
# 任一「push」選項的 push 半段（Case B「push N as-is」、Case C/D 的 push、Case E rebase/merge 之後）。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
# #108: a changed pin goes out only with a raised plugin version, and only to a release that exists
bash "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-release-check.sh" publish --plugin-dir "$PLUGIN_DIR" || { echo "✗ Phase 0.5: 沒有 push（原因在上一行 PUBLISH:）— 修好並 commit 後重跑本 fence（檢查看的是要推出去的 commit）；說讀不出 repository 時，確認 wrapper 從哪個 repo 下載，在上面那個指令加 --repo owner/repo；是 unchecked 時，先用 gh release view 確認 pin 指的 release 存在而且有那個檔，再加 --release-checked" >&2; exit 1; }
git push && echo "→ Phase 0.5: pushed $(git rev-parse --abbrev-ref HEAD) in $MP_ROOT"
```

#### Case A: Clean start — 通過

不需要 dispatch，也**不是 abort**（#19）：樹上沒有任何既有的、需要裁決的變更；本次要推的 sync commit 由 Phase 2 自己產生並 push。印一行就進 Phase 1（context 保留，後面每個 fence 都要載它）：

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
# 這行不是宣告，是量測：Case A 誤判的代價從「exit 0 不做事」變成「放行 → Phase 2 push」（#19 R2），
# 所以 fence 自己重驗，不符就退回 Step 2 重新分類（fail-safe）
# Case A 的定義是三條件：divergence `0 0`（behind 與 ahead 皆 0）∧ 樹乾淨——三條都驗，純 behind（E'）也要拒絕
DIV=$(git rev-list --left-right --count '@{u}...HEAD' 2>/dev/null) || { echo "✗ Phase 0.5 Case A: 沒有 upstream — Step 1 應已 abort" >&2; exit 75; }
BEHIND=${DIV%%[[:space:]]*}; AHEAD=${DIV##*[[:space:]]}
if [ -n "$(git status --porcelain)" ] || [ "$AHEAD" != 0 ] || [ "$BEHIND" != 0 ]; then
    echo "✗ Phase 0.5: 這不是 Case A — status entries: $(git status --porcelain | grep -c .), behind: ${BEHIND}, ahead: ${AHEAD}。回 Step 1 重跑 preview、依 Step 2 優先序表重新分類（behind>0 → E'；其餘 B–E 要問，unattended 則照 B–E abort）。" >&2
    exit 75
fi
echo "→ Phase 0.5: clean tree, divergence 0 0 (verified) — nothing to gate; Phase 2 will mirror marketplace.json (commit + push only if it changes)"
```

> #19 之前這裡 `exit 0` 並建議「bypass plugin-update 直接跑 `claude plugin marketplace update`」——marketplace.json 還沒 bump 時，那條指令抓到的仍是舊版本。

#### Case B: Clean + N unpushed → AskUserQuestion

```
question: "$N unpushed commits on $BRANCH. Push them to origin and proceed with marketplace sync?"
options:
  - label: "push N as-is (default)"
    description: "push（用下方 push fence）→ continue to Phase 1+；推送後 Phase 2.7 會在升版號的 commit 推版號 tag（#42，harness-devtools.releaseTag 開啟時）"
  - label: "interactive rebase first"
    description: "abort plugin-update; run 'git rebase -i origin/$BRANCH' manually then re-run plugin-update"
  - label: "abort"
    description: "exit; nothing changed"
```

選 `push N as-is` → Phase 1+ continue。
選其他 → exit 0。

#### Case C: Dirty + 0 unpushed → AskUserQuestion

```
question: "Working tree has uncommitted changes, 0 unpushed commits. What to do?"
options:
  - label: "abort (default)"
    description: "exit; manually 'git add ...' + 'git commit -m ...' the changes you want to push, then re-run plugin-update（本次若走過 Phase 0.3 Case E bump，那個 pin 改動仍在工作樹）"
  - label: "stage all + commit + push"
    description: "git add -A then prompt for commit message → commit → push → continue；推送後 Phase 2.7 會在升版號的 commit 推版號 tag（#42，harness-devtools.releaseTag 開啟時）"
  - label: "manually stage subset + commit + push"
    description: "abort; run 'git add' interactively, then re-run plugin-update（本次若走過 Phase 0.3 Case E bump，那個 pin 改動仍在工作樹——不要就 git checkout -- <fence 印的檔案>）"
```

預設 `abort` — skill 不擅自決定要 commit 什麼。

#### Case D: Dirty + N unpushed → AskUserQuestion

```
question: "$N unpushed commits AND working tree has uncommitted changes. What to do?"
options:
  - label: "abort (default)"
    description: "ambiguous state; exit and let user choose: amend dirty into HEAD? new commit? push without dirty? Re-run after deciding.（本次若走過 Phase 0.3 Case E bump，那個 pin 改動仍在工作樹）"
  - label: "push N existing commits, leave dirty for later"
    description: "push（用下方 push fence）→ continue (dirty stays uncommitted)；推送後 Phase 2.7 會在升版號的 commit 推版號 tag（#42，harness-devtools.releaseTag 開啟時）"
  - label: "amend dirty into HEAD then push"
    description: "git add -A then git commit --amend --no-edit (dirty staged + merged into HEAD) → push → continue；推送後 Phase 2.7 會在升版號的 commit 推版號 tag（#42，harness-devtools.releaseTag 開啟時）"
  - label: "commit dirty as new commit then push N+1"
    description: "stage all + prompt for commit message → push → continue；推送後 Phase 2.7 會在升版號的 commit 推版號 tag（#42，harness-devtools.releaseTag 開啟時）"
```

預設 `abort` — 4 種 sensible 動作對應不同意圖,user 必須明確選。

#### Case E: Origin diverged → AskUserQuestion

```
question: "Origin is ahead by M commits AND HEAD has N unpushed (diverged). Resolve manually."
options:
  - label: "abort (default)"
    description: "exit; run 'git fetch + git rebase origin/$BRANCH' or 'git merge origin/$BRANCH' then re-run plugin-update"
  - label: "fetch + rebase + push"
    description: "sync fence（MODE=rebase：git fetch + git rebase @{u}，linear history）→ push fence → continue (may have conflicts)；推送後 Phase 2.7 會在升版號的 commit 推版號 tag（#42，harness-devtools.releaseTag 開啟時）"
  - label: "fetch + merge + push"
    description: "sync fence（MODE=merge：git fetch + git merge @{u}）→ push fence → continue (may have conflicts)；推送後 Phase 2.7 會在升版號的 commit 推版號 tag（#42，harness-devtools.releaseTag 開啟時）"
```

#### Case E': Pure behind → ff-only 後重測

沒有裁決點：`git pull --ff-only` 不會改寫任何本地 commit——但它會把 upstream 上任何人推的內容拉進本機工作樹，而重測落到 Case A 時同一次 unattended run 會接著跑 Phase 2.7、3、4：Phase 2.7（`harness-devtools.releaseTag` 開啟時）可能替拉進來的 commit 推版號 tag（升版號的那個 commit 可能是別人推的、使用者沒看過），Phase 3 / 4 把它裝進本機；這是 E' 在 unattended 下的實際範圍。成功後 fence 自己印出新的 divergence / status 當作新 preview，**回 Step 1 重跑 preview block、再依 Step 2 優先序表重新分類**——結果可能是 Case A（繼續）也可能是 C / D（髒樹，要問；unattended 則 abort）。**每次 invocation E' 最多走一次**：重測仍是 E'（代表 pull 與重測之間 upstream 又前進了）即 abort。ff-only 失敗（髒樹擋住、或其實有分歧）就 abort，**不重試**（attended / unattended 相同；unattended 沒有人喊停）：

```bash
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
if git pull --ff-only; then
    echo "→ Phase 0.5 Case E': fast-forwarded to upstream. New preview — divergence (behind ahead): $(git rev-list --left-right --count '@{u}...HEAD' 2>/dev/null | tr '\t' ' '); status entries: $(git status --porcelain | grep -c .)"
    echo "   回 Step 1 重跑 preview、依 Step 2 重新分類；重測仍是 E' 就 abort（每次 invocation 最多一次）"
else remove_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")"; echo "✗ Phase 0.5 Case E': ff-only 失敗（髒樹擋住或已分歧）— 手動處理後重跑 plugin-update" >&2; exit 75; fi
```

預設 `abort` — conflict resolution 是 user 的工作,不是 skill 的。fetch / rebase / merge 同樣不在對話裡現組
（在錯的 repo 上 rebase 比 push 更糟：改寫本地歷史、可能留下 conflict 中斷態）：

```bash
# Case E 的 sync 半段；MODE 是使用者在 AskUserQuestion 選的（rebase / merge），@{u} 是 Step 1 驗證過的 upstream
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
MODE='<rebase-or-merge>'
case "$MODE" in rebase|merge) : ;; *) echo "✗ MODE 須為 rebase 或 merge" >&2; exit 1 ;; esac
git fetch && git "$MODE" '@{u}' && echo "→ Phase 0.5: $MODE onto upstream done in $MP_ROOT — 接著跑 push fence"
```

### Step 4: idd-all Unattended Mode Handler

當 plugin-update 在 `idd-all` orchestrator 下被 invoke(env var or args detect,e.g. `IDD_ALL_UNATTENDED=1`):

1. 仍跑 Step 1 preview block(printed for audit)
2. **封閉列舉，不得類推**：**Case A（clean start）通過**（#19：沒有需要人裁決的東西；common-release-flow 的自動鏈正是在乾淨樹上跑的）；**Case E'（pure behind）** 與 attended 相同：`git pull --ff-only` 後重測 Step 2（ff-only 不會改寫任何本地 commit）；**Case B / C / D / E → Auto-abort**（先 `remove_plugin_ctx`）with structured error:
   ```
   ✗ plugin-update Phase 0.5 cannot prompt under unattended mode.
     Detected state: $STATE.
     User must run /plugin-update <name> manually after IDD chain completes.
   ```
3. Case B–E 的 abort 回非零退出碼(e.g. 75 = "abort by gate")so `idd-all` 在 final report 標 "plugin-update skipped under unattended mode"；Case A 的 fence 自驗通過 → **不**回這個狀態、context 保留、繼續 Phase 1；**Case A 的 fence 自驗失敗**（exit 75，context 保留）→ 回 Step 1 重跑 preview、重新分類，落到 B–E 就照 B–E abort（此時才 `remove_plugin_ctx`）；Case E' 的 ff-only 成功後**回 Step 1 重跑 preview、重測落到哪個 case 就照那個 case 的規則**（A → 繼續；B–E → abort；仍是 E' → abort，每次 invocation 最多一次），ff-only 失敗 → abort（exit 75，不重試）

設計同 `idd-diagnose` Step 3.4 F unattended-mode pattern:auto-default to safe path + audit trail entry。**Plan tier 的 EnterPlanMode + plugin-update 的 Phase 0.5 Case B–E 都是 user-attendance-required gates**,unattended mode 統一走 abort + audit；Case A 通過之後，後面兩道互動閘各自有 unattended 分支——Phase 1.5 Step 4（binary 不同步 → auto-abort）與 Phase 2.5 Step 2（README stale → 自動「先略過」並在 report 標註）。

### Step 5: Cross-plugin Commits Warning（v1.16.0 Tier A:warn-only)

當 Step 3 選擇 `push N as-is` / `push N+1`,**在執行 push fence 之前**檢查 unpushed commits 有沒有 touch 預期外的 plugin / 完全沒 touch target plugin（push 之後 `$UPSTREAM..HEAD` 為空，本 step 只能在 push 前跑）。target 就是本次引數 `PLUGIN_NAME`（前導代入）；沒帶名稱的 invocation 先走 Phase 1 Step 1 的推斷、拿到名稱後再回來跑本 step。

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
TARGET_PLUGIN="$PLUGIN_NAME"
# UPSTREAM 是 Step 1 那個 shell 的變數，這裡重算；空的 "$UPSTREAM"..HEAD 是 git 合法的空集合
# （rc 0、零輸出），會讓這道 gate 安靜地死掉（#18 R2）。
UPSTREAM=$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) \
  || { echo "✗ no upstream tracking branch — Step 1 should have aborted" >&2; exit 1; }

# 收集 unpushed commits touch 到的 plugin 名(去重)——經 manifest 對映，不猜 plugins/<x>/ 佈局
# （單一 plugin marketplace 的檔案在 plugin/ 底下；repo 即 plugin 的佈局擁有全部路徑，
# 所以 root-sourced plugin 對任何 commit 都算被 touch——那是佈局語意，case (a) 對它不成立。#18）
# plugin_names_for_paths 對解析不到的名稱只在 stderr 警告、不計入：那些是「未知」，不是「沒動到」——
# 收下 stderr 算出數量，有就升成本 gate 自己的警告並走 case (c)（#18 R9）
PNP_ERR=$(mktemp) || exit 1
TOUCHED=$(git -c core.quotePath=false -c diff.relative=false log --name-only --pretty=format: "$UPSTREAM"..HEAD \
  | plugin_names_for_paths "$MP_ROOT" 2>"$PNP_ERR")
TOUCHED_COUNT=$(echo -n "$TOUCHED" | grep -c . || true)
UNRESOLVED=$(grep -c 'did not resolve' "$PNP_ERR" || true); UNRESOLVED_NAMES=$(grep -o "'[^']*' did not resolve" "$PNP_ERR" | cut -d"'" -f2 | tr '\n' ' ')
rm -f "$PNP_ERR"

# Three cases:
#   (a) TOUCHED_COUNT = 0 — 無 plugin 被 touch (commits 只改 root files / 沒碰任何 manifest 宣告的 plugin 目錄) — 危險!
#   (b) TOUCHED_COUNT = 1 AND 該 plugin = $TARGET_PLUGIN — happy path,silent
#   (c) TOUCHED_COUNT ≥ 1 但 (a) (b) 都不成立 — 跨 plugin 或不對 target,warn

if [ "$TOUCHED_COUNT" = "0" ]; then
    # Empty-set case (v1.16.0 fix #60-verify P2 #5): commits 沒碰任何 plugin
    echo "⚠ Heads-up: unpushed commits touch NO plugin declared in marketplace.json."
    echo "   Commits in question:"
    git log --oneline "$UPSTREAM"..HEAD | sed 's/^/     /'
    echo "   Pushing will publish marketplace.json / docs / root-only changes."
    echo "   If you intended to update '$TARGET_PLUGIN' specifically, abort and re-check commits."
elif [ "$TOUCHED_COUNT" = "1" ] && [ "$TOUCHED" = "$TARGET_PLUGIN" ] && [ "${UNRESOLVED:-0}" = "0" ]; then
    : # Happy path — single-plugin commit matching target. No warning.
else
    # Cross-plugin or wrong target
    echo "⚠ Heads-up: unpushed commits touch plugin(s) other than (or in addition to) target '$TARGET_PLUGIN':"
    echo "$TOUCHED" | sed 's/^/   - /'
    echo "   Pushing will publish all of them via marketplace update."
    echo "   (warn-only; active scope guard 留給 follow-up issue #65 處理)"
fi
[ "${UNRESOLVED:-0}" = "0" ] || echo "⚠ Heads-up: $UNRESOLVED plugin name(s) touched by these commits could NOT be resolved（${UNRESOLVED_NAMES}）— 它們是「未知」，不是「沒動到」；push 會一併發佈它們的變更。修那些 entry 的 source 或 manifest 再判斷。"
echo "→ Phase 0.5 Step 5: $TOUCHED_COUNT plugin(s) touched by $(git rev-list --count "$UPSTREAM"..HEAD) unpushed commit(s)${TOUCHED:+: $(printf '%s' "$TOUCHED" | tr '\n' ' ')}; unresolved=${UNRESOLVED:-0}"
```

**Tier A scope = warn-only(3 cases:empty / happy / cross-plugin)**;**Tier C scope guard(active 拒絕 push,refuse + suggest interactive rebase)留給 follow-up issue #65 處理**。

### Step 6: Pass to Phase 1

通過 Phase 0.5 gate（clean start 直接通過，或 user 對既有變更做了裁決；需要裁決而 unattended 的已 abort）後,進 Phase 1 with 已驗證的 git state。

---

## Phase 1: 偵測變更

### Step 1: 確定 Plugin

如果用戶指定了 plugin 名稱，直接使用。否則從 git 推斷：

```bash
# 這一步還沒有 plugin 名（要推斷的就是它），所以不用前導。只掃**一個** marketplace：cwd 在某個
# marketplace checkout 裡就用它；否則列出 list_marketplaces 請使用者先選，不掃全機（35 個 root
# 各跑 git + 逐名解析要十幾秒，且輸出混雜，#18 R4）。marketplace 名是第三方值，印之前去控制字元。
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
clean() { printf '%s' "$1" | LC_ALL=C tr -d '[:cntrl:]\\' | LC_ALL=C cut -c1-200; }   # 也去反斜線：zsh 的 echo 會展開 \n \t
# 可選：使用者選定的 marketplace 名（空 → 由 cwd 推斷）。代入前核對 [A-Za-z0-9._-]。
MP_NAME='<marketplace-name-or-empty>'
case "$MP_NAME" in '<marketplace-name-or-empty>') MP_NAME="" ;; esac
# 同一條規則（_valid_name / Step 0.1）：[A-Za-z0-9._-]，不以 . 或 - 開頭
case "$MP_NAME" in .*|-*|*[!A-Za-z0-9._-]*) echo "✗ marketplace 名稱不合法（只接受 [A-Za-z0-9._-]，不以 . 或 - 開頭）" >&2; exit 1 ;; esac
HERE=$(pwd -P)
ROOT=""; MPN=""; BEST=""
if [ -n "$MP_NAME" ]; then
    # 指定名稱：走 marketplace_candidates（巢狀同名的子層是 subtree、外層勝——與 Step 0.1 同一規則，不靠索引順序）
    ROOT=$(marketplace_candidates "$MP_NAME" 2>/dev/null | head -1); MPN="$MP_NAME"
    [ "$(marketplace_candidates "$MP_NAME" 2>/dev/null | grep -c .)" -le 1 ] || echo "ℹ marketplace '$MP_NAME' 有多份實體不同的 checkout；這一步只推斷名稱，Step 0.1 會以 cwd 消歧、不在任何一份裡時要求你 cd。"
fi
while IFS="$(printf '\t')" read -r mp root; do
    [ -n "$root" ] && [ -z "$MP_NAME" ] || continue
    rp=$(cd "$root" 2>/dev/null && pwd -P) || continue
    # cwd 在哪份 checkout 裡：取**最內層**（最長）的包含 root——巢狀 marketplace 時外層也包含 cwd，
    # 取第一個命中會把站在內層的使用者判到外層（#18 R6）
    case "$HERE" in "$rp"|"$rp"/*) [ ${#rp} -gt ${#BEST} ] && { BEST="$rp"; ROOT="$root"; MPN="$mp"; } ;; esac
done <<EOF
$(marketplace_index)
EOF
if [ -z "$ROOT" ]; then
    echo "ℹ 當前目錄不在任何 marketplace checkout 裡（或指定的名稱不存在）。用 AskUserQuestion 讓使用者從下面選一個，"
    echo "  再把選到的名稱代入本 block 的 MP_NAME 重跑："
    list_marketplaces | while IFS= read -r m; do echo "  - $(clean "$m")"; done
    exit 0
fi
echo "→ marketplace: $(clean "$MPN") ($ROOT)"
# git 答不出來（HEAD 未生、少於 4 個 commit、shallow clone）不能變成「最近沒有 plugin 變更」：先探，
# 不足 3 個 commit 就從 root commit 起算，並把結果數印出來（#18 R8）
git -C "$ROOT" rev-parse -q --verify HEAD >/dev/null 2>&1 || { echo "ℹ $ROOT 沒有任何 commit — 無法推斷最近變更的 plugin；請直接給 plugin 名"; exit 0; }
BASE=HEAD~3
git -C "$ROOT" rev-parse -q --verify "$BASE" >/dev/null 2>&1 || BASE=$(git -C "$ROOT" rev-list --max-parents=0 HEAD | tail -1)
RECENT=$(git -c core.quotePath=false -c diff.relative=false -C "$ROOT" diff --name-only "$BASE" 2>/dev/null | plugin_names_for_paths "$ROOT")   # plugin_names_for_paths 以 toplevel 相對路徑對齊，diff.relative 不得改變輸出形狀
if [ -n "$RECENT" ]; then printf '%s\n' "$RECENT"; echo "→ 最近 $(git -C "$ROOT" rev-list --count "$BASE"..HEAD) 個 commit 觸到 $(printf '%s\n' "$RECENT" | grep -c .) 個 plugin（上列）"
else echo "ℹ 最近 $(git -C "$ROOT" rev-list --count "$BASE"..HEAD) 個 commit 沒有觸到任何 manifest 對映得到的 plugin（不是「沒有變更」：見 plugin_names_for_paths 的 stderr 警告）"; fi
```

列出這個 marketplace 最近變更的 plugin（經 manifest 對映，`./plugin`、entry-less `plugins/<name>` 與 repo-即-plugin 佈局都算得到；巢狀 marketplace 的路徑以 `git rev-parse --show-prefix` 對齊；`core.quotePath=false` 讓非 ASCII 檔名不被引號化），請用戶確認要更新哪一個；確認後以該 plugin 名**與上面印出的 marketplace 名**（代入 Step 0.1 的 `MP_NAME`；這個名稱在 resolver 索引層已過 `[A-Za-z0-9._-]`，代入時再核對一次）跑 Step 0.1——Step 0.1 只在那個 marketplace 的 checkout 裡解析、同名多份 checkout 以 cwd 消歧、並以 context 檔綁定，不會全域重選到另一份。

### Step 2: 檢查 Git 狀態

> **Skipped(v1.16.0+ #60)**:Git state preview + commit/push decision 已在 [**Phase 0.5: Git State Preview & Confirmation Gate**](#phase-05-git-state-preview--confirmation-gate-v1160-60) 處理。
>
> 走到 Phase 1 等於 Phase 0.5 已 gate 過：clean start 直接通過（#19），或 user 對既有的未提交 / 未推送 / 分歧做了裁決（abort 的話根本不會走到這裡）。
>
> Pre-v1.16.0 此 step 印 `git status` 後接 narrative reminder 「請先 commit + push」,**沒實際 gate**;新版升格成 Phase 0.5 的 explicit dispatch（#60 時是 5-case AskUserQuestion；#19 起 Case A 通過、E' ff-only 後重測、B–E 才問）。歷史脈絡見 #60。

---

## Phase 1.5: External Binary Dependency Check（若有）

Plugin 如果依賴外部 binary（MCP server、CLI 工具），plugin-update 只會同步 shell
（wrapper / skill / command），**不會** 自動更新 binary。這個 phase 偵測並提示。

### Step 1: 偵測依賴類型

| 訊號 | 類型 | 判斷方式 |
|------|------|---------|
| `.mcp.json` 宣告 plugin 內的 server | **MCP binary** | `mcpServers` 或扁平格式裡有 server 的 `command` 指向 plugin 內（`${CLAUDE_PLUGIN_ROOT}/…`、`./…`、`bin/…`）；`{}`、只有遠端 `url`、`npx` / `uvx` 不算 |
| `bin/` 下任何一般檔案含 release URL | **MCP binary**（wrapper）| `gh release download` / `api.github.com/repos/…/releases` / `github.com/…/releases/(download\|tags\|latest)`——URL 形狀，不是檔名後綴（`bin/che-keychain` 也算）、不是變數名（`REPO=` / `GITHUB_REPO=` 都不是判準）|
| `hooks/` 下任何一般檔案含同一 URL pattern（不限 `*.sh`） | **CLI tool**（hook-only 佈局：gifthub、macdoc） | 同上；hook 只委派給 wrapper、不自己 curl 的佈局由上一列接住；有 bin/ wrapper 的 plugin 其 hooks 是 check script |
| manifest 有 `binary_version` / `binaryVersion` | 由宣告 | 兩種拼法都讀；不回退 `version` |
| Skill / hook 引用 `~/bin/$BINARY` | — | 文件描述用；**不是**可執行判準——對 skills/ 散文 grep 會把 harness-devtools 自己判成 binary-backed（#18 R4）|

（`<PLUGIN_DIR>` 是敘述；四列判準與 owner/repo、binary 名的抽取都在 `scripts/plugin-binary-meta.sh`（#22），可執行的判斷在 Phase 0.3 Step 1 帶前導的 fence。）

### Step 2: MCP 情境 — 兩個信號（asset present + repo drift）

兩個獨立信號：

1. **Latest release 有沒有對應 asset** — 救「release 漏上傳 binary」這類 #13-style 失誤
2. **Binary repo main 是否超前 last release**（v1.17.0+ 新增信號）— 救「main 累積大量 [Unreleased] 改動但沒 cut release」這類盲點

兩個信號獨立、各自 warn。

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
[ -n "$PLUGIN_MANIFEST" ] || { echo "✗ Phase 1.5: $PLUGIN_DIR 沒有 plugin manifest（Step 0.1 應已擋下）" >&2; exit 1; }
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-binary-meta.sh" && command -v plugin_binary_pin >/dev/null 2>&1 || { echo "✗ 載不到 scripts/plugin-binary-meta.sh（plugin cache 不完整或檔案壞掉）— binary 判定無法進行；不得當成「非 binary-backed」" >&2; exit 1; }
# 不用 `for wrapper in "$PLUGIN_DIR"/bin/*-wrapper.sh`：zsh nomatch 會讓對不到的 glob 中止整個 fence（#18 R7）。
# **逐 wrapper**：plugin_binary_wrappers 對 bin/ 與 hooks/ 下每個真的會下載 release 的檔案各給一列 `dir|file|asset|install|repo|pin|pinsrc`（七欄；repo 欄空 = 抽不到或同檔多個 repo）
# （不限 *-wrapper.sh；che-telegram-mcp 有兩支 wrapper / 兩個 binary，只驗第一個卻印「checked: N」是 R1 的 HIGH）。
# 抽不到就每列各印一行（#17：沉默與「檢查過沒問題」不可區分）；名稱與 repo 都已過 allowlist。
# 本 step 是 MCP 情境：沒有 bin/ 的 hook-only 佈局（gifthub）由 Step 3 處理——這裡明說並停住，不用 hooks 抽到的名字去查 MCP asset。
# 只迭代 dir=bin 的列——hooks/ 的 wrapper 列屬於 Step 3（CLI）；bin/ 有其他輔助檔不影響（#22 verify R2）。
ALL_ROWS=$(plugin_binary_wrappers "$PLUGIN_DIR" "$PLUGIN_MANIFEST") || ALL_ROWS=""
WRAPPERS=$(printf '%s\n' "$ALL_ROWS" | grep '^bin|' || true)
HOOK_ROWS=$(printf '%s\n' "$ALL_ROWS" | grep -c '^hooks|' || true)
BIN_FILES=$(find "$PLUGIN_DIR/bin" -maxdepth 1 -type f 2>/dev/null | grep -c .)
if [ -z "$WRAPPERS" ]; then
    echo "→ Phase 1.5 Step 2: wrappers checked: 0 of 0 bin/ wrapper(s) (bin/ files: ${BIN_FILES}; hook wrappers: ${HOOK_ROWS} → Step 3) — 沒有會下載 release 的 bin/ wrapper（不是「檢查過沒問題」）"
    exit 0
fi
# plugin 層的 pin（各 wrapper 一致才有）給 Signal 2 用；Signal 1 逐列用該 wrapper 自己的 pin tag
PBP=$(plugin_binary_pin "$PLUGIN_DIR" "$PLUGIN_MANIFEST"); PBP_RC=$?; BINARY_VERSION=${PBP%%|*}; BINARY_PIN_SRC=${PBP#*|}
case "$PBP_RC" in
  1) echo "ℹ bin/ 的 wrapper 沒有可讀的 pin（無 DESIRED_VERSION 字面、也不讀 plugin.json 的版本欄位）— Signal 1 查 latest、Signal 2 沒有 pin 可比（不是「沒有 unreleased」）" ;;
  2) echo "⚠ wrapper 各自 pin 不同版本 — Signal 1 逐列用各自的 pin，Signal 2 略過"; BINARY_VERSION="" ;;
  4) echo "⚠ pin 來源 ${BINARY_PIN_SRC} 有讀不出的（認不出的寫法 / 移動 ref / manifest key 缺值）— pin 讀不出的列 Signal 1 印 ❓、不查 latest 代替；Signal 2 略過"; BINARY_VERSION="" ;;
esac
CHECKED=0; TOTAL=0; UNRES=""; UNCHK=""; REPOS_SEEN="|"
while IFS='|' read -r wdir wfile asset inst repo pin src; do
    [ "$wdir" = bin ] || continue
    TOTAL=$((TOTAL + 1))
    if [ -z "$asset" ] || [ -z "$repo" ]; then
        MISS=""; [ -z "$asset" ] && MISS="asset 名"; [ -z "$repo" ] && MISS="${MISS:+$MISS 與 }repo"
        echo "❓ ${wfile}: 判定不出 ${MISS}（asset 名只認宣告的 RELEASE_ASSET= / ASSET_NAME= / BINARY_NAME=，不從 install 名猜——猜錯會變成假的「asset 缺 → mcp-deploy」；repo 認每個 release 下載點 repo 位置上的字面 o/r，或每次賦值都是字面 o/r 的變數）— Signal 1 對它沒驗證任何東西"
        UNRES="${UNRES:+$UNRES }${wfile}"; continue
    fi
    # === Signal 1: asset present in the release this wrapper downloads? ===（有 pin 就查 pin 的 tag，沒 pin 才查 latest；走 gh，查不到說 UNKNOWN 不說「缺」）
    # 「checked」= release 真的查到了；gh 查不到的列進 unchecked，不算 checked（#22 verify R6）
    # pin 欄空有兩種意思：src=none（wrapper 下載 latest，查 latest 才對）與 src≠none（有 pin、但讀不出）——後者不能拿 latest 代替
    if [ -z "$pin" ] && [ "$src" != none ]; then UNRES="${UNRES:+$UNRES }${wfile}"; echo "❓ ${wfile}: pin 讀不出（${src}）— Signal 1 不查 latest 代替，未核對"; continue; fi
    TAGDESC="latest"; [ -n "$pin" ] && TAGDESC="v${pin} (${src})"
    if ASSETS=$(release_assets "$repo" "$pin"); then
        if printf '%s\n' "$ASSETS" | grep -qxF -- "$asset"; then CHECKED=$((CHECKED + 1)); echo "✅ ${wfile}: ${asset} present in ${repo} release ${TAGDESC}"
        elif printf '%s\n' "$ASSETS" | grep -qx '?'; then UNCHK="${UNCHK:+$UNCHK }${wfile}"; echo "❓ ${wfile}: ${repo} release ${TAGDESC} has asset names that cannot be shown; ${asset} not matched — Signal 1 未核對（不算 checked）"
        else
            CHECKED=$((CHECKED + 1))
            echo "⚠️  ${wfile}: ${asset} not in ${repo} release ${TAGDESC}"
            echo "   Plugin will install but wrapper auto-download will fail."
            if [ -n "$pin" ]; then echo "   → 補傳 asset 到既有的 release v${pin}（gh release upload），或 bump pin 到有 ${asset} 的 release；mcp-deploy 只會發**新** release，救不了這個 tag"
            else echo "   → cd <MCP-source-repo> && /harness-devtools:mcp-deploy"; fi
        fi
    else
        UNCHK="${UNCHK:+$UNCHK }${wfile}"; echo "❓ ${wfile}: 取不到 ${repo} release ${TAGDESC} 的 assets（gh 未登入 / 網路 / 沒有這個 release）— Signal 1 未核對（不是「asset 在」）"
    fi

    # === Signal 2: binary repo main has unreleased commits? (v1.17.0+) === 每個 repo 一次；沒有 plugin 層的 pin 就明說略過（不查 refs/tags/v）
    case "$REPOS_SEEN" in *"|$repo|"*) continue ;; esac; REPOS_SEEN="${REPOS_SEEN}${repo}|"
    [ -n "$BINARY_VERSION" ] || { echo "ℹ Signal 2 skipped for ${repo} — no plugin-level pin to compare（見上方）"; continue; }
    REPO_BASENAME=$(basename "$repo")
    BINARY_REPO_PATH=""
    for candidate in \
        "$HOME/Developer/$REPO_BASENAME" \
        "$HOME/Developer/che-mcps/$REPO_BASENAME" \
        "$HOME/code/$REPO_BASENAME"; do
        if [ -d "$candidate/.git" ]; then
            BINARY_REPO_PATH="$candidate"
            break
        fi
    done

    if [ -n "$BINARY_REPO_PATH" ] && [ -n "$BINARY_VERSION" ]; then
        # Verify the tag exists locally (might need `git fetch --tags` first if stale)
        if git -C "$BINARY_REPO_PATH" rev-parse "refs/tags/v$BINARY_VERSION" >/dev/null 2>&1; then
            UNRELEASED=$(git -C "$BINARY_REPO_PATH" log "v$BINARY_VERSION..main" --oneline 2>/dev/null | wc -l | tr -d ' ')
            if [ "$UNRELEASED" -gt 0 ] 2>/dev/null; then
                echo "⚠️  $REPO_BASENAME main has $UNRELEASED unreleased commits since v$BINARY_VERSION (pin source: ${BINARY_PIN_SRC})"
                echo "   Recent unreleased commits:"
                git -C "$BINARY_REPO_PATH" log "v$BINARY_VERSION..main" --oneline 2>/dev/null | head -5 | sed 's/^/      /'
                echo "   → release it from $BINARY_REPO_PATH with /harness-devtools:mcp-deploy (a CLI: cli-deploy), above the version of the plugin"
                echo "     then bump the pin (${BINARY_PIN_SRC}) + re-run plugin-update"
            fi
        else
            # Local tag missing — could mean: never fetched, or release made on remote-only.
            # Best-effort: skip rather than misreport.
            echo "ℹ️  $REPO_BASENAME local repo found but tag v$BINARY_VERSION missing — run 'git fetch --tags' to enable Signal 2"
        fi
    fi
done <<EOF
$WRAPPERS
EOF
HOOKDESC="hook wrappers: ${HOOK_ROWS} → Step 3"; [ "${HOOK_ROWS:-0}" -gt 0 ] 2>/dev/null && HOOKDESC="hook wrappers: ${HOOK_ROWS} — 有 bin/，視為 check script，其下載未核對"
echo "→ Phase 1.5 Step 2: wrappers checked: ${CHECKED} of ${TOTAL} bin/ wrapper(s) (bin/ files: ${BIN_FILES}; ${HOOKDESC})${UNRES:+; unresolved: $UNRES}${UNCHK:+; unchecked (gh): $UNCHK} pin=${BINARY_VERSION:-none}${BINARY_PIN_SRC:+ pinsrc=$BINARY_PIN_SRC}"
```

**何時 Signal 2 沉默**：
- bin/ 的 wrapper 沒有可讀的 pin（無 `DESIRED_VERSION` 字面、也不讀 plugin.json 的版本欄位）或各 wrapper 不一致（各印一行 ℹ / ⚠；pin 來源一律印出）
- 本機沒有 binary repo 的 clone（試過 `~/Developer/` / `~/Developer/che-mcps/` / `~/code/` 三個 fallback）
- Local clone 沒有對應的 `v$BINARY_VERSION` tag（建議使用者跑 `git fetch --tags`）

設計理由：Signal 2 是 best-effort warn — 對能取得的資訊提示，缺資料時 silent skip。**不 abort plugin-update**（這是 Phase 0.3 的工作）；Phase 1.5 維持「prompt then sync」的協助型行為。

### Step 3: CLI 情境 — 比對本機 binary 和 latest release 版本

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
# 與 Step 2 同一套紀律（#18 R8）：抽不到就報出來、抽到的值過 allowlist 才進 exec / URL、結尾印結論——
# 沉默與「本機 binary 已是最新」在 stdout 上不可區分。
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-binary-meta.sh" && command -v plugin_binary_pin >/dev/null 2>&1 || { echo "✗ 載不到 scripts/plugin-binary-meta.sh（plugin cache 不完整或檔案壞掉）— binary 判定無法進行；不得當成「非 binary-backed」" >&2; exit 1; }
# 守門不看檔名（session-start.sh 只是慣例，hooks/prefetch.sh 也算）：hooks/ 下任何會下載 release 的檔案就是 CLI 情境；
# repo / 名稱優先取 hook 列自己的欄位（本機檔名是 INSTALL 名，不是 asset 名——#22 verify R2）
ALL_ROWS=$(plugin_binary_wrappers "$PLUGIN_DIR" "$PLUGIN_MANIFEST") || ALL_ROWS=""
HOOK_ROWS=$(printf '%s\n' "$ALL_ROWS" | grep '^hooks|' || true)
[ -n "$HOOK_ROWS" ] || { echo "ℹ Phase 1.5 Step 3: $PLUGIN_DIR 的 hooks/ 沒有會下載 release 的檔案 — CLI 版本比對沒有可驗證的對象（不是「已同步」）"; exit 0; }
# 有 bin/ wrapper 的 plugin 是 MCP 情境（Step 2 已驗）：它的 hooks/check-*.sh 只是 health check，抽到的名字是 MCP server、抽到的
# repo 可能是舊 fork——不拿來執行 `version`（che-things-mcp / che-zotero-mcp 實例，#22 verify R2）。Step 3 只跑純 hook-only 佈局。
if printf '%s\n' "$ALL_ROWS" | grep -q '^bin|'; then
    echo "→ Phase 1.5 Step 3: skipped — $PLUGIN_DIR 有 bin/ wrapper（MCP 情境，Step 2 已驗）；hooks/ 的 $(printf '%s\n' "$HOOK_ROWS" | cut -d'|' -f2 | tr '\n' ' ')會下載 release 但本 skill 視為 check script：**其下載未核對**（這是判準，不是檢查過），不執行本機 binary"
    exit 0
fi
# 逐 hook 列（不只第一支、不只 session-start.sh）：repo 與本機名由 helper 抽（與 Step 2 同一份 allowlist）：認 `<任何>_REPO="owner/repo"` /
# `REPO="owner/repo"` 賦值（gifthub 是 GFH_REPO=）、字面 api.github.com/repos/owner/repo、github.com/owner/repo（不抓檔案裡第一個 a/b 形字串）；
# 本機名認 INSTALL_NAME= / BINARY_NAME= / $HOME/bin/<name>。抽的範圍是 hooks/ 下任何會下載 release 的檔。
# 有 pin 的 hook（macdoc：hook 讀 binary_version 再下載）本機該等於 **pin**——latest 比 pin 新是 Phase 0.3 Case E 的事；沒 pin（gifthub）才對 latest。
CHECKED=0; TOTAL=0
while IFS='|' read -r wdir wfile asset inst repo pin src; do
    [ "$wdir" = hooks ] || continue
    TOTAL=$((TOTAL + 1))
    [ -n "$repo" ] || { echo "❓ ${wfile}: 判定不出 repo（下載點 repo 位置不是字面 o/r，也不是每次賦值都是字面 o/r 的變數；或有多個）— CLI 版本比對沒驗證任何東西"; continue; }
    [ -n "$pin" ] || [ "$src" = none ] || { echo "❓ ${wfile}: pin 讀不出（${src}）— 不拿 latest 代替，CLI 版本比對沒驗證任何東西"; continue; }
    [ -n "$inst" ] || { echo "❓ ${wfile}: 判定不出 \$HOME/bin/<name>（也沒有 INSTALL_NAME= / BINARY_NAME=）— CLI 版本比對沒驗證任何東西"; continue; }
    # helper 已過 allowlist；exec 前再擋一次——這個名字接下來會被執行（#22 verify R3）
    case "$inst" in ''|.*|-*|*[!A-Za-z0-9._-]*) echo "❓ ${wfile}: 本機名含非法字元 — 不執行"; continue ;; esac
    BIN_DIR=$(plugin_bin_dir)
    [ -x "$BIN_DIR/$inst" ] || echo "ℹ $BIN_DIR/$inst 未安裝（或不可執行）— 本機版本無法取得"
    # 這是 plugin 檔案內容點名的 binary（它自己的 CLI）：從中性目錄執行，不讓它以 marketplace repo 為 cwd
    # 版本比對用**完整**版本字串（x.y.z 加可選的 -prerelease / +build）：截成 x.y.z 會把 1.2.3-rc1 與 1.2.3 判成相同，
    # 而 Phase 5 比的是完整字串——兩個 phase 會給出相反結論（#22 verify R9）
    LOCAL_VERSION=$(cd / && "$BIN_DIR/$inst" version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?' | head -1)
    # latest 走 gh（帶認證；與 Phase 0.3 (e) 同一函式，測試共用 PBM_GH stub）；helper 已去掉 tag 的 v 前綴
    LATEST_VERSION=$(latest_release_version "$repo" | grep -xE '[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?' | head -1)
    WANT="$LATEST_VERSION"; WANTDESC="latest"; [ -n "$pin" ] && { WANT=$(printf '%s\n' "$pin" | grep -xE '[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?' | head -1); WANTDESC="pin (${src})"; }
    if [ -z "$WANT" ]; then if [ -n "$pin" ]; then echo "❓ ${wfile} 的 pin '${pin}' 不是 x.y.z[-pre] 形 — ${inst} 無法比對"; else echo "❓ 取不到 $repo 的 latest release（網路 / 沒有 release / rate limit）— ${inst} 無法比對"; fi
    elif [ -z "$LOCAL_VERSION" ]; then echo "❓ 取不到本機 $inst 的版本（${WANTDESC} v${WANT}）— 無法比對"
    elif CHECKED=$((CHECKED + 1)) && [ "${LOCAL_VERSION%%+*}" != "${WANT%%+*}" ]; then   # +build 不區分版本（semver），-prerelease 區分
        echo "⚠️  $inst local v$LOCAL_VERSION, ${WANTDESC} v$WANT"
        if [ -n "$pin" ]; then echo "   → hook 下次 session-start 會抓 pin 的版本；要立刻驗證就執行 $(printf '%q' "$PLUGIN_DIR/hooks/$wfile")"; else echo "   → /harness-devtools:cli-upgrade $inst"; fi
    else
        EXTRA=""; [ -n "$pin" ] && [ -n "$LATEST_VERSION" ] && [ "$LATEST_VERSION" != "$pin" ] && EXTRA="; latest v${LATEST_VERSION} ≠ pin — Phase 0.3 Case E 管 bump"
        echo "✅ $inst local v$LOCAL_VERSION == ${WANTDESC} v${WANT}（${repo}）${EXTRA}"
    fi
done <<EOF
$HOOK_ROWS
EOF
echo "→ Phase 1.5 Step 3: hooks checked: ${CHECKED} of ${TOTAL} hook wrapper(s)（checked = 本機版本與 pin / latest 都取到並比對過；❓ 的列不算）"
```

### Step 4: 行為決策 — AskUserQuestion 主動同步

偵測到依賴且不同步時，**主動問使用者要不要一起更新**，不只是 warn。
plugin-update 是日常同步操作——連帶更新底層 binary 通常是想要的行為。

**AskUserQuestion 格式**：

```
question: "此 plugin 依賴 $BINARY（$BINARY_TYPE），目前本機/release 不同步。要順便更新 binary 嗎？"
options:
  - "順便更新" — 自動觸發底層 skill（MCP → mcp-deploy / CLI → cli-upgrade）
  - "只更新 plugin shell" — 略過 binary，只跑 marketplace.json sync + reload
  - "中止" — 停止 plugin-update，讓我手動處理（先 `remove_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")"`，同 Phase 0.5 Step 3）
```

**unattended（`IDD_ALL_UNATTENDED=1`）**：要不要順便更新 binary 是需要人裁決的（「順便更新」會觸發 mcp-deploy / cli-upgrade 這類有副作用的動作）→ 先 `remove_plugin_ctx`，auto-abort + structured error（同 Phase 0.5 Step 4 的格式，`Detected state: binary out of sync`，退出碼 75），印一行 `AUDIT: Phase 1.5 binary out of sync — aborted under unattended`，`idd-all` 在 final report 標 "plugin-update skipped under unattended mode: binary out of sync"。這條路徑在 #19 之前不可達（unattended 走不過 Phase 0.5），是 Case A 放行後才需要的分支。

**若使用者選「順便更新」**：

| 依賴類型 | 自動觸發 | 時機 |
|---------|---------|------|
| MCP binary | `/harness-devtools:mcp-deploy` | 在此 phase 內執行，完成後才繼續 Phase 2 |
| CLI tool | `/harness-devtools:cli-upgrade $BINARY` | 同上 |

**狀況表**：

| 狀況 | 動作 |
|------|------|
| 無依賴（純 skill / rule plugin） | 跳過此 phase |
| 有依賴且已同步 | 顯示 ✅，繼續 Phase 2 |
| 有依賴但不同步（attended） | **AskUserQuestion**：要順便更新 binary 嗎？ |
| 有依賴但不同步（unattended，`IDD_ALL_UNATTENDED=1`） | `remove_plugin_ctx` + auto-abort（exit 75、structured error）；不自行選項 |

**為什麼 plugin-update 是 prompt-then-sync 而 plugin-deploy 是 block**：

| Skill | 觸發頻率 | 行為 | 理由 |
|-------|---------|------|------|
| `plugin-deploy` Step 2.5 | 偶爾（發版時）| **BLOCK** | Release 沒 binary = 新使用者裝 plugin 就壞，不能放過 |
| `plugin-update` Phase 1.5 | 頻繁（日常同步）| **ASK + AUTO-SYNC** | 開發者通常想要一次更新完，但要尊重「只改 shell 不動 binary」的情境 |

### Step 5: 執行 auto-sync（若使用者選擇）

**MCP 情境**：

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
# BINARY_NAME 是 Step 2 那個 fence 印出的值（wrapper 的 BINARY_NAME=），由 agent 代入；代入前核對
# [A-Za-z0-9._-]。空值會讓下面的 grep -l "" 命中每一個 Package.swift、cd 進隨機 repo（#18 R5）。
BINARY_NAME='<binary-name-from-step-2>'
case "$BINARY_NAME" in ''|'<binary-name-from-step-2>'|.*|-*|*[!A-Za-z0-9._-]*) echo "✗ BINARY_NAME 未代入或不合法 — 先看 Step 2 的輸出" >&2; exit 1 ;; esac
# 找到 MCP source repo（通常在 ~/Developer/ 下）
MCP_SOURCE=$(find ~/Developer -maxdepth 3 -name "Package.swift" -exec grep -lF -- "$BINARY_NAME" {} \; | head -1 | xargs dirname 2>/dev/null)   # -F：不把 . 當萬用字元

if [ -n "$MCP_SOURCE" ]; then
    cd "$MCP_SOURCE"
    # 呼叫 mcp-deploy skill（建議用 Skill tool，不是 shell）
    echo "Invoking /harness-devtools:mcp-deploy in $MCP_SOURCE..."
    # Skill invocation: Skill(skill="mcp-tools:mcp-deploy")
else
    echo "MCP source repo not found. Please run /harness-devtools:mcp-deploy manually from the MCP repo."
fi
```

**CLI 情境**：

```bash
# cli-upgrade 已知如何找 repo（從 ~/bin/<binary> 偵測）。BINARY_NAME 同上：由 Step 3 的輸出代入、核對後才用。
BINARY_NAME='<binary-name-from-step-3>'
case "$BINARY_NAME" in ''|'<binary-name-from-step-3>'|.*|-*|*[!A-Za-z0-9._-]*) echo "✗ BINARY_NAME 未代入或不合法" >&2; exit 1 ;; esac
# Skill invocation: Skill(skill="cli-tools:cli-upgrade", args="$BINARY_NAME")
```

完成後回到 Phase 2 繼續 marketplace.json sync。

---

## Phase 2: 更新 marketplace.json（關鍵！）

`marketplace.json` 位於 `$MP_ROOT/.claude-plugin/marketplace.json`，是 marketplace 的 plugin index。
**如果這個檔案沒更新，`claude plugin marketplace update` 不會看到新版本。**

> **本 phase 的鏡像 commit 由本 phase 自己 commit + push**（Step 4 的 fence，只在 marketplace.json 真的有變更時；已同步就印一行跳過）；Phase 0.5 只 gate 樹上**既有**的變更，不預期這裡的 commit（#19）。

### Step 1: 列出 marketplace 中所有 plugin 版本

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
# entry 缺 version 不是 KeyError（#22 第 4 點：che-keychain 的 entry 原本就沒有 version）——印 (missing — will be set from plugin.json)，Step 2 補上
python3 -I -c '
import json, re, sys
d = json.load(open(sys.argv[1]))
for p in d.get("plugins") or []:
    if isinstance(p, dict):
        v = p.get("version")
        n = p.get("name")
        n = n if isinstance(n, str) and re.fullmatch(r"[A-Za-z0-9._-]+", n) else "?"
        if not (isinstance(v, str) and v):
            v = "(missing — will be set from plugin.json)"
        elif not re.fullmatch(r"[0-9A-Za-z.+-]+", v):
            v = "(not a version string)"
        print("  %s: %s" % (n, v))
' .claude-plugin/marketplace.json
```

### Step 2: 對比 plugin.json 的實際版本

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
[ -n "$PLUGIN_MANIFEST" ] || { echo "✗ $PLUGIN_DIR 沒有 plugin manifest — 沒有 version 可同步" >&2; exit 1; }
V=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$PLUGIN_MANIFEST" 2>/dev/null)
[ -n "$V" ] || { echo "✗ 讀不到 $PLUGIN_MANIFEST 的 version" >&2; exit 1; }
echo "plugin.json ($PLUGIN_MANIFEST): $V"
```

如果 marketplace.json 的版本落後 plugin.json，用 Edit 工具更新 marketplace.json。**entry 沒有 `version` 欄位時**（Phase 0.3 印過 `entry has no version`、Step 1 印 `(missing — will be set from plugin.json)`）：在該 entry 加一行 `"version": "<plugin.json 的 version>"`（放在 `"name"` 之後），不是改既有值——che-keychain 的 entry 原本就沒有這個欄位（#22 第 4 點）。Step 4 的 fence 會驗版本相等才 commit。

### Step 3: 新 Plugin 需加入 entry

如果是全新的 plugin（不在 marketplace.json 中），需要在 `plugins` 陣列加入新 entry：

```json
{
  "name": "{plugin_name}",
  "version": "1.0.0",
  "description": "{description}",
  "author": { "name": "Che Cheng" },
  "source": "./plugins/{plugin_name}",
  "category": "{category}"
}
```

`source` 寫 plugin 目錄相對於 marketplace root 的路徑。上面是 aggregator 佈局
（`plugins/` 底下一個目錄一個 plugin）；單一 plugin 的 marketplace——repo 本身就是
plugin，manifest 只有一個 entry——慣例是 `"source": "./plugin"`。**之後所有 phase 都從
這個欄位解析路徑**（`resolve_plugin_dir`，#18），所以它寫錯，Step 0.1 會 abort 並指名
這個 entry，不會靜默當成「沒有」。

category 常用值：`development`、`productivity`、`creative`

### Step 4: Commit + Push marketplace.json

marketplace.json 的變更也需要 commit + push，才能被 `marketplace update` 抓到。

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
[ -n "$PLUGIN_MANIFEST" ] || { echo "✗ $PLUGIN_DIR 沒有 plugin manifest — 沒有 version 可同步" >&2; exit 1; }
NEW_VERSION=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$PLUGIN_MANIFEST" 2>/dev/null)
[ -n "$NEW_VERSION" ] || { echo "✗ 讀不到 $PLUGIN_MANIFEST 的 version" >&2; exit 1; }
case "$NEW_VERSION" in *[!0-9A-Za-z.+-]*) echo "✗ plugin.json 的 version 含非法字元（只接受 [0-9A-Za-z.+-]）" >&2; exit 1 ;; esac
clean() { printf '%s' "$1" | LC_ALL=C tr -d '[:cntrl:]\\' | LC_ALL=C cut -c1-80; }
# 「已同步」要驗**版本**，不是驗「檔案沒被改過」：Step 2 / 3 的 Edit 是 agent 的手動步驟，漏做時檔案
# 也是乾淨的——印一句肯定的「已同步」就是 #19 要治的那類假訊息（#19 R2）。用 Phase 0.3 (b) 同一個 helper，
# 「entry 不存在」與「entry 缺 version」各給各的處方（#22）。
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-binary-meta.sh" && command -v marketplace_entry_version >/dev/null 2>&1 || { echo "✗ 載不到 scripts/plugin-binary-meta.sh（plugin cache 不完整或檔案壞掉）— marketplace entry 的版本讀取無法進行；不得當成「已同步」" >&2; exit 1; }
MP_NOW=$(marketplace_entry_version "$MP_ROOT" "$PLUGIN_NAME"); MEV_RC=$?
if [ "$MEV_RC" = 1 ]; then
    echo "✗ Phase 2: marketplace.json 沒有 '$PLUGIN_NAME' 的 entry — 回 Step 3 依範本新增整個 entry（name / version / description / author / source / category；source 是後續所有 phase 解析路徑的依據）後重跑本 fence。" >&2
    exit 1
elif [ "$MEV_RC" = 3 ]; then
    echo "✗ Phase 2: marketplace.json 的 '$PLUGIN_NAME' entry 的 version 含非法字元 — 改成 ${NEW_VERSION} 後重跑本 fence。" >&2
    exit 1
elif [ "$MEV_RC" != 0 ]; then
    echo "✗ Phase 2: 讀不動 .claude-plugin/marketplace.json（rc ${MEV_RC}）— 先修好檔案再重跑本 fence。" >&2
    exit 1
elif [ -z "$MP_NOW" ]; then
    echo "✗ Phase 2: marketplace.json 的 '$PLUGIN_NAME' entry 沒有 version — Step 2 的 Edit 沒落地。在 entry 加 \"version\": \"${NEW_VERSION}\" 後重跑本 fence。" >&2
    exit 1
elif [ "$MP_NOW" != "$NEW_VERSION" ]; then
    echo "✗ Phase 2: marketplace.json 的 '$PLUGIN_NAME' entry 是 v$(clean "$MP_NOW")，plugin.json 是 v${NEW_VERSION} — Step 2 的 Edit 沒落地。先把 entry 的 version 改成 ${NEW_VERSION} 再重跑本 fence。" >&2
    exit 1
fi
# 參考點是 upstream，不是 index：本 fence 自己 push 失敗後重跑、或 Phase 1.5 的 mcp-deploy 順手 commit 了鏡像，
# 都會留下「已在 HEAD、upstream 還沒有」的狀態——只比 index↔HEAD 會把它印成成功（#19 R3）
UPSTREAM=$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || { echo "✗ Phase 2: 沒有 upstream — Phase 0.5 Step 1 應已 abort" >&2; exit 1; }
git --literal-pathspecs add -- .claude-plugin/marketplace.json
if ! git --literal-pathspecs diff --cached --quiet -- .claude-plugin/marketplace.json; then
    git --literal-pathspecs commit -m "chore: update marketplace.json for $PLUGIN_NAME v$NEW_VERSION" -- .claude-plugin/marketplace.json \
      || { echo "✗ Phase 2: commit 失敗" >&2; exit 1; }
    echo "→ Phase 2: committed marketplace.json mirror (v${NEW_VERSION})"
fi
AHEAD=$(git rev-list --count "$UPSTREAM..HEAD" 2>/dev/null) || { echo "✗ Phase 2: 算不出 $UPSTREAM..HEAD" >&2; exit 1; }
if [ "$AHEAD" = 0 ]; then
    echo "→ Phase 2: marketplace.json v${NEW_VERSION} 已在 HEAD 且 $UPSTREAM 已包含 HEAD — 無需 push；繼續 Phase 3"
else
    # push 推的是整個 branch：Phase 0.5 量到 0 既有未推送是「當時」的事實，中間隔著 Phase 1 / 1.5
    # （mcp-deploy 可能 opt-in commit）。全部列出並做 Step 5 同款的 plugin 歸屬分析（解析不到的名稱算未知）。
    echo "→ Phase 2: $AHEAD commit(s) to push to ${UPSTREAM}："; git log --oneline "$UPSTREAM..HEAD" | sed 's/^/     /'
    PNP_ERR=$(mktemp) || exit 1
    TOUCHED=$(git -c core.quotePath=false -c diff.relative=false log --name-only --pretty=format: "$UPSTREAM..HEAD" | plugin_names_for_paths "$MP_ROOT" 2>"$PNP_ERR")
    UNRES=$(grep -c 'did not resolve' "$PNP_ERR" || true); rm -f "$PNP_ERR"
    echo "  plugins touched (manifest 對映): ${TOUCHED:-(none)}; unresolved names: ${UNRES:-0}$( [ "${UNRES:-0}" = 0 ] || printf ' — 未知，不是沒動到')" | tr '\n' ' '; echo
    # push 明寫 remote 與 refspec（從 @{u} 拆出），不靠 push.default / pushRemote：裸 `git push` 在 push.default=current
    # 或 matching 下會在本地 branch 名 ≠ upstream 名時開新分支或什麼都不推卻 rc 0；`origin HEAD` 同樣開新分支（#19 R2/R3）。
    # push 之後再驗 @{u} == HEAD 才印成功——成功訊息必須是量出來的，不是宣告的。
    REMOTE=${UPSTREAM%%/*}; RBRANCH=${UPSTREAM#*/}
    # #108: a changed pin goes out only with a raised plugin version, and only to a release that exists
    bash "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-release-check.sh" publish --plugin-dir "$PLUGIN_DIR" --base "$UPSTREAM" || { echo "✗ Phase 2: 沒有 push（原因在上一行 PUBLISH:）— 修好並 commit 後重跑本 fence（檢查看的是要推出去的 commit）；說讀不出 repository 時，確認 wrapper 從哪個 repo 下載，在上面那個指令加 --repo owner/repo；是 unchecked 時，先用 gh release view 確認 pin 指的 release 存在而且有那個檔，再加 --release-checked" >&2; exit 1; }
    git push "$REMOTE" "HEAD:refs/heads/$RBRANCH" || { echo "✗ Phase 2: push to $UPSTREAM failed（鏡像 commit 仍在本地 HEAD，重跑本 fence 會再推）" >&2; exit 1; }
    if [ "$(git rev-parse '@{u}' 2>/dev/null)" = "$(git rev-parse HEAD)" ]; then
        echo "→ Phase 2: marketplace.json mirrored to v${NEW_VERSION}, pushed — $UPSTREAM == HEAD (verified)"
    else
        echo "✗ Phase 2: push 回 0 但 $UPSTREAM 仍 != HEAD（remote-tracking ref 未更新）— 檢查 remote 設定後重跑" >&2; exit 1
    fi
fi
```

---

## Phase 2.5: README Freshness Check

版本 bump 後，`README.md` 常常被遺忘。這個 phase 在 marketplace sync 之前做最後一道檢查：**使用者看到的文件有沒有跟上程式碼**。

### 為什麼要做這步

`plugin.json` / `marketplace.json` 的版本升了，但 README 還寫著舊工具數量、舊 feature 列表——使用者從 marketplace 裝 plugin 看到的是 stale README，會以為新功能沒做完。這不是 hard failure（plugin 還是能跑），但是 silent UX failure（使用者困惑）。

### Step 1: Staleness 偵測

掃 `$PLUGIN_DIR/README.md`，**六個訊號任一命中 = 可疑 stale**。
新增的信號 4-6 是 v1.15.0 從跨 28 plugin 大規模 audit 中萃取的盲點 —
舊三信號漏掉「tool count drift / component inventory drift / multi-version
catch-up gap」這三類常見 staleness。

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
README="$PLUGIN_DIR/README.md"
# README 不存在是一個獨立的狀態（狀況表：跳過，plugin-deploy 才強制補），要明說；不能讓六個信號各自
# 對不存在的檔案給出「沒提到」或「沒問題」（#18 R7）
[ -f "$README" ] || { echo "ℹ Phase 2.5: $PLUGIN_DIR 沒有 README.md — 六信號跳過（這是「沒有 README」，不是「README 沒問題」）"; exit 0; }
STALE_README=false
# 信號 2 與 6 靠 git：git 答不出來（非 work tree / 沒 commit）時這兩個信號是「無法判定」，不是「通過」，
# 結論行要把它們算成 unknown 而不是併進「全過」（#18 R8）
GIT_OK=true
git rev-parse --is-inside-work-tree >/dev/null 2>&1 && git rev-parse -q --verify HEAD >/dev/null 2>&1 || GIT_OK=false
[ "$GIT_OK" = true ] || echo "ℹ Phase 2.5: $MP_ROOT 不是可用的 git work tree — 信號 2 / 6 無法判定"
# 每個信號在「沒有輸入可評估」時記一筆，結論行只宣稱真的跑過的那幾個（#18 R9）
SKIPPED=""
# 讀不到 version 就 abort：空的 NEW_VERSION 會讓下面信號 1 的 pattern 變成 `v\|`（空 alternation
# 匹配每一行）→ README 永遠「沒有 stale」——這正是 #18 要消滅的「偵測落空被讀成沒有」。
[ -n "$PLUGIN_MANIFEST" ] || { echo "✗ Phase 2.5: $PLUGIN_DIR 沒有 plugin manifest — README 六信號無法判定" >&2; exit 1; }
NEW_VERSION=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$PLUGIN_MANIFEST" 2>/dev/null)
[ -n "$NEW_VERSION" ] || { echo "✗ Phase 2.5: 讀不到 $PLUGIN_MANIFEST 的 version — README 六信號無法判定" >&2; exit 1; }

# README 是否有任何版本追蹤標記（給 Suppression A 用）
HAS_VERSION_SECTION=false
if grep -qE '## (Version|Changelog)|# Changelog|v[0-9]+\.[0-9]+' "$README" 2>/dev/null; then
    HAS_VERSION_SECTION=true
fi

# 信號 1: README 沒出現新版本字串
[ "$HAS_VERSION_SECTION" = "true" ] || SKIPPED="$SKIPPED 1(README 無版本標記)"
if [ "$HAS_VERSION_SECTION" = "true" ] && ! grep -q "v$NEW_VERSION\|$NEW_VERSION" "$README" 2>/dev/null; then
    echo "⚠️  signal-1: README has version markers but doesn't mention v$NEW_VERSION"
    STALE_README=true
fi

# 信號 2: README 最後一次修改早於 plugin.json / skills / hooks 最近修改
# 套用兩個 suppression 避免誤判：
#   A. README 完全沒有版本追蹤內容 → mtime drift 沒意義（純 skill plugin / glue plugin）
#   B. 所有「比 README 新的 commits」都是 wrapper-only / marketplace.json sync 等
#      不影響使用者可見 surface 的 plumbing 改動 → 不算 stale
README_MTIME=$(git --literal-pathspecs log -1 --format=%ct -- "$PLUGIN_DIR/README.md" 2>/dev/null)
CODE_MTIME=$(git --literal-pathspecs log -1 --format=%ct -- "$PLUGIN_MANIFEST" "$PLUGIN_DIR/skills" "$PLUGIN_DIR/hooks" "$PLUGIN_DIR/agents" "$PLUGIN_DIR/rules" "$PLUGIN_DIR/commands" 2>/dev/null)
{ [ "$GIT_OK" = true ] && [ -n "$README_MTIME" ] && [ -n "$CODE_MTIME" ] && [ "$HAS_VERSION_SECTION" = "true" ]; } || SKIPPED="$SKIPPED 2(無 git mtime 或無版本標記)"
if [ -n "$README_MTIME" ] && [ -n "$CODE_MTIME" ] && [ "$README_MTIME" -lt "$CODE_MTIME" ]; then
    if [ "$HAS_VERSION_SECTION" = "false" ]; then
        # Suppression A — 沒版本追蹤標記，mtime drift 沒意義
        :
    else
        # Suppression B — 過濾掉純 wrapper / marketplace 同步 commits
        # 找出 README mtime 之後、touch 此 plugin 的所有 commits
        SUBSTANTIVE_COMMITS=$(git --literal-pathspecs log --since="@$README_MTIME" --format='%s' \
            -- "$PLUGIN_DIR/" 2>/dev/null | \
            grep -vE '^(fix|chore|docs)\(.*\): (add version-aware auto-download|sync marketplace\.json|update repo URLs|bump.*version|wrapper)' | \
            grep -vE 'wrapper.sh\b|marketplace\.json sync|plugin\.json version' | \
            head -5)
        if [ -n "$SUBSTANTIVE_COMMITS" ]; then
            echo "⚠️  signal-2: README older than substantive code changes:"
            echo "$SUBSTANTIVE_COMMITS" | sed 's/^/      /'
            STALE_README=true
        fi
    fi
fi

# 信號 3: 若有 CHANGELOG.md，檢查最新 entry 是否已出現在 README
CHANGELOG="$PLUGIN_DIR/CHANGELOG.md"
[ -f "$CHANGELOG" ] || SKIPPED="$SKIPPED 3(無 CHANGELOG.md)"
if [ -f "$CHANGELOG" ]; then
    LATEST_CL_VERSION=$(grep -oE '^## \[?[0-9]+\.[0-9]+\.[0-9]+\]?' "$CHANGELOG" | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
    if [ -n "$LATEST_CL_VERSION" ] && ! grep -q "$LATEST_CL_VERSION" "$README" 2>/dev/null; then
        echo "⚠️  signal-3: CHANGELOG latest v$LATEST_CL_VERSION not in README"
        STALE_README=true
    fi
fi

# 信號 4: Component inventory drift（v1.15.0 新增；移植自 plugin-deploy）
# 實際 skills / agents / commands 是否都在 README 提到。
# 漏掉 = 使用者看 README 不知道有這個 skill。
#
# 篩選規則（v1.15.0）：只計算「真實組件」 —
#   skills/<name>/   必須含 SKILL.md（空目錄是實驗殘留，不算 skill）
#   agents/*.md      檔案必須存在
#   commands/*.md    檔案必須存在
# 迴圈一律 `while read` 吃 heredoc，不寫 `for x in $VAR`：Bash 工具是 zsh，未加引號的展開**不分詞**，
# 整串換行相連的名單會當成一個項目、grep 收到含換行的 pattern → 信號 4 / 6 永遠不觸發（#18 R8）
# 名稱來自檔案系統：不經 xargs（空白 / 引號會被重切）、只接受 [A-Za-z0-9._-]（其餘記為未評估）、
# 拼進 ERE 前把 . 跳脫（`a.b` 不得匹配 `axb`）（#18 R9）
ACTUAL_SKILLS=$(find "$PLUGIN_DIR/skills" -mindepth 2 -maxdepth 2 -name 'SKILL.md' 2>/dev/null | sed 's#/SKILL\.md$##; s#.*/##' | sort)
ACTUAL_AGENTS=$(find "$PLUGIN_DIR/agents" -mindepth 1 -maxdepth 1 -name '*.md' 2>/dev/null | sed 's#.*/##; s#\.md$##' | sort)
ACTUAL_COMMANDS=$(find "$PLUGIN_DIR/commands" -mindepth 1 -maxdepth 1 -name '*.md' 2>/dev/null | sed 's#.*/##; s#\.md$##' | sort)
name_ok() { case "$1" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac; }
re_esc() { printf '%s' "$1" | sed 's/[.]/\\./g'; }
MISSING_COMPONENTS=()
# 認可的引用格式（任一命中即視為「README 提到這個 component」）：
#   `name`              — backtick-quoted reference
#   /name               — bare slash command form
#   /plugin-name:name   — plugin-namespace form (typical in installed clients)
#   `plugin-name:name`  — backtick-quoted namespace form without the slash (how the skill list shows it, #82)
#   @name               — agent reference
#   - **name**          — markdown bold list entry
while IFS= read -r s; do [ -n "$s" ] || continue
    name_ok "$s" || { SKIPPED="$SKIPPED 4(skill 名含非法字元:$s)"; continue; }; s=$(re_esc "$s")
    grep -qE "\`$s\`|/${s}\b|/[a-z0-9_-]+:${s}\b|\`[a-z0-9_-]+:${s}\`|^- \*\*$s\*\*" "$README" 2>/dev/null || MISSING_COMPONENTS+=("skill:$s")
done <<EOF
$ACTUAL_SKILLS
EOF
while IFS= read -r a; do [ -n "$a" ] || continue
    name_ok "$a" || { SKIPPED="$SKIPPED 4(agent 名含非法字元:$a)"; continue; }; a=$(re_esc "$a")
    grep -qE "\`$a\`|@$a\b|/[a-z0-9_-]+:${a}\b|\`[a-z0-9_-]+:${a}\`|^- \*\*$a\*\*" "$README" 2>/dev/null || MISSING_COMPONENTS+=("agent:$a")
done <<EOF
$ACTUAL_AGENTS
EOF
while IFS= read -r c; do [ -n "$c" ] || continue
    name_ok "$c" || { SKIPPED="$SKIPPED 4(command 名含非法字元:$c)"; continue; }; c=$(re_esc "$c")
    grep -qE "/${c}\b|\`/${c}\`|/[a-z0-9_-]+:${c}\b|\`[a-z0-9_-]+:${c}\`" "$README" 2>/dev/null || MISSING_COMPONENTS+=("command:$c")
done <<EOF
$ACTUAL_COMMANDS
EOF
if [ ${#MISSING_COMPONENTS[@]} -gt 0 ]; then
    echo "⚠️  signal-4: README missing ${#MISSING_COMPONENTS[@]} components: ${MISSING_COMPONENTS[*]}"
    STALE_README=true
fi

# 信號 5: Tool count drift（v1.15.0 新增）
# README 多半會在標題寫「(N tools)」「N MCP Tools」「Tool 數量: N」。
# 把這個 N 抓出來跟 plugin.json description 中宣稱的 tool 數比對。
# README 落後最容易在這露餡（che-ical-mcp v0.8.2 → v1.7.2 README 寫 20 tools 實際 28）。
DESC=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("description", ""))' "$PLUGIN_MANIFEST" 2>/dev/null)
DESC_TOOLS=$(echo "$DESC" | grep -oE '[0-9]+ ?(?:個 )?(?:MCP )?(?:tools|工具)' | head -1 | grep -oE '^[0-9]+')
README_TOOLS=$(grep -oE 'Available Tools \([0-9]+\)|\([0-9]+ (?:MCP )?tools\)|\*\*[0-9]+ MCP Tools\*\*|[0-9]+ 個工具' "$README" 2>/dev/null | grep -oE '[0-9]+' | head -1)
{ [ -n "$DESC_TOOLS" ] && [ -n "$README_TOOLS" ]; } || SKIPPED="$SKIPPED 5(無 tool count 可比)"
if [ -n "$DESC_TOOLS" ] && [ -n "$README_TOOLS" ] && [ "$DESC_TOOLS" != "$README_TOOLS" ]; then
    echo "⚠️  signal-5: README tool count ($README_TOOLS) != plugin.json description ($DESC_TOOLS)"
    STALE_README=true
fi

# 信號 6: Version history multi-version gap（v1.15.0 新增）
# 如果 README 有 Version History 表格，掃「最近 90 天」的 git log 找出 bump commits，
# 確保表格涵蓋這段時間出貨的版本 — 不只是「latest 有沒有」（信號 1）而是「中間是否漏版本」。
# 範圍只看 90 天避免 major rewrite（plugin v1.x → v2.x README 改寫）誤觸發。
{ [ "$GIT_OK" = true ] && grep -q '## Version History\|### Changelog' "$README" 2>/dev/null; } || SKIPPED="$SKIPPED 6(無 Version History 或無 git)"
if grep -q '## Version History\|### Changelog' "$README" 2>/dev/null; then
    SHIPPED_VERSIONS=$(git --literal-pathspecs log --since="90 days ago" --format='%s' -- "$PLUGIN_DIR/" 2>/dev/null | \
        grep -oE 'v?[0-9]+\.[0-9]+\.[0-9]+' | sort -uV | tail -8)
    MISSING_VERSIONS=()
    while IFS= read -r v; do [ -n "$v" ] || continue
        v_clean=${v#v}
        grep -q "$v_clean\|v$v_clean" "$README" 2>/dev/null || MISSING_VERSIONS+=("$v_clean")
    done <<EOF
$SHIPPED_VERSIONS
EOF
    # 進一步限制：只計算「同 major 版本」的 missing（避免 major rewrite 誤判）
    CURRENT_MAJOR=$(echo "$NEW_VERSION" | cut -d. -f1)
    SAME_MAJOR_MISSING=()
    for v in "${MISSING_VERSIONS[@]}"; do
        v_major=$(echo "$v" | cut -d. -f1)
        [ "$v_major" = "$CURRENT_MAJOR" ] && SAME_MAJOR_MISSING+=("$v")
    done
    if [ ${#SAME_MAJOR_MISSING[@]} -gt 1 ]; then
        # 容忍漏 1 個（可能是 patch/internal），漏 2+ 個就明顯 stale
        echo "⚠️  signal-6: README Version History missing ${#SAME_MAJOR_MISSING[@]} same-major versions: ${SAME_MAJOR_MISSING[*]}"
        STALE_README=true
    fi
fi
# 結論要印出來：沒有任何 ⚠️ 與「fence 中途死掉」在 stdout 上一模一樣（#18 R7）；
# 「全過」只能說已評估的信號——靠 git 的兩個在非 git 目錄是 unknown（#18 R8）
if [ "$STALE_README" = true ]; then echo "→ Phase 2.5: README stale（見上方 signal-N）— Step 2 詢問是否更新"
elif [ -z "$SKIPPED" ]; then echo "✅ Phase 2.5: README fresh（六信號全過）— 繼續 Phase 3"
else echo "✅ Phase 2.5: README fresh（已評估的信號通過；未評估：${SKIPPED}）— 繼續 Phase 3"; fi   # ${…}：bash 會把緊接的全形括號吃進變數名
```

**設計理由速覽**：

| 信號 | 解決的 false negative | 觀察來源 |
|------|---------------------|---------|
| 1 (legacy) | README 整個版本記錄沒同步 | 原始版本 |
| 2 (legacy + suppressions) | mtime drift；現避免誤判 wrapper-only 改動 | 大規模 audit 發現 4/11 是 false positive |
| 3 (legacy) | CHANGELOG bump 但 README 沒同步 | 原始版本 |
| 4 (new) | 新增的 skill / agent / command 沒寫進 README | issue-driven-dev：5 個 skill 列表，實際 10 個 |
| 5 (new) | README 寫的工具數比實際少 | che-ical-mcp：寫 20 工具，實際 28 |
| 6 (new) | Version History 表格漏中間 N 個版本 | che-duckdb-mcp：v2.0 → v2.2.1 中間漏 4 版 |

### Step 2: 行為決策 — AskUserQuestion

偵測到 stale 時，**不要直接繼續**。用 AskUserQuestion 讓使用者決定：

```
question: "README.md 看起來沒跟上 v$NEW_VERSION（沒提到新版本 / 新工具 / 比程式碼舊）。要怎麼處理？"
options:
  - "更新 README" — 我會讀 CHANGELOG + recent commits 幫忙起草，你審閱後 commit
  - "已經沒問題" — README 其實是對的（純內部重構、不對外新增 surface），繼續 deploy
  - "先略過，稍後手動處理" — 繼續 deploy 但留一條 warning 在最終 report
```

| 選項 | 行為 |
|------|------|
| 更新 README | Read CHANGELOG.md + 在帶前導的 fence 內 `git --literal-pathspecs -C "$MP_ROOT" log --oneline -n 10 -- "$PLUGIN_DIR/"` → 提出 README diff → 使用者確認後 Edit，再用**下方的 fence** commit + push（不在對話裡現組 git） |
| 已經沒問題 | 繼續 Phase 3，不記 warning |
| 先略過 | 繼續 Phase 3，**Phase 5 最終 report 要顯眼標註** README 待補 |

**unattended（`IDD_ALL_UNATTENDED=1`）**：自動採「先略過」——不改任何檔案、不問，印一行 `AUDIT: Phase 2.5 README stale（signal-N）— skipped under unattended, 待手動處理`，Phase 5 Step 3 的最終 report 原樣收錄。這是唯一不需要人裁決也不會動到東西的選項；#19 之前 unattended 走不到這裡。

```bash
# 「更新 README」的 commit + push（帶前導，git 在 marketplace repo 內跑；COMMIT_MSG 是使用者確認過的訊息）
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
MSGF=$(mktemp) || exit 1
cat > "$MSGF" <<'MSGEOF'
<commit-message>
MSGEOF
grep -qv '^<commit-message>$' "$MSGF" && grep -q . "$MSGF" || { echo "✗ 需要 commit message" >&2; rm -f "$MSGF"; exit 1; }
git --literal-pathspecs add -- "$PLUGIN_DIR/README.md" && git commit -F "$MSGF" && git push \
  && echo "→ Phase 2.5: README committed and pushed in $MP_ROOT"
rm -f "$MSGF"
```

### 狀況表

| 狀況 | 動作 |
|------|------|
| README 不存在 | 跳過（plugin-deploy 才會強制補） |
| README 存在且 fresh（六個信號都通過）| 顯示 ✅，繼續 Phase 3 |
| README 存在但 stale（attended） | **AskUserQuestion**（三選項） |
| README 存在但 stale（unattended） | 自動「先略過」：不改檔、不問，final report 標註 README stale 待手動處理 |
| 只有 signal-2 命中且 Suppression A/B 啟動 | 視為 fresh（避免誤判 wrapper-only / no-version-section plugins） |

### 為什麼是 ASK 而不是 BLOCK

| Skill | 觸發頻率 | README 行為 | 理由 |
|-------|---------|-----------|------|
| `plugin-update` Phase 2.5 | 頻繁（日常同步）| **ASK** | 有時純修 typo / hook / internal refactor，不需要動 README |
| `plugin-deploy` Step 2 | 偶爾（發版時）| **列入 checklist 並 offer 修復** | 正式發布時使用者第一眼看 README，stale 就是差的第一印象 |

---

## Phase 2.7: 版號 tag（#42）

推送完成後打版號 tag 並推上去——opt-in，git config `harness-devtools.releaseTag` 為 true 才打，預設不打（#42 使用者決定，2026-11-10）。**Phase 2 有沒有推送都要跑**：release commit 常常在 Phase 0.5 就推出去了（Case B「push N as-is」），這時 Phase 2 走的是「無需 push」那一支——若 tag 只接在 Phase 2 的推送分支後面，正是這種最常見的發版不會被打 tag（#42 的起因）。放在 Phase 2.5 之後，是因為「更新 README」那個選項會再推一個 commit。

**tag 打在升版號的那個 commit，不是推送後的 HEAD**（#42 decision，verify 第 1 輪後由使用者決定）：helper 以 `--at-bump` 從 HEAD 往回找，取版本來源最後一次一起變成目前版本的 commit。所以沒升版號的 plugin-update 會得到 `exists`（tag 早已在那個 commit 上）；還沒有版號 tag 的舊 plugin，第一次跑時會補在它當初升版號的 commit 上，而不是當下的 HEAD。

tag 的實作只有一份：`scripts/release-tag.sh`（四個發版 skill 共用）。它從 commit 的內容讀版本（不讀工作樹），七種版本來源全部一致才打，同名 tag 指向別的 commit 時不移動。本 fence 只決定**能不能打**、tag 名稱的形式，以及怎麼回報：

| helper 結果 | 本 fence 的處置 |
|---|---|
| `tagged` / `exists`（0） | 印出結果，繼續 Phase 3 |
| `not-bumped`（10） | 同名 tag 已在另一個 commit 上（例如以前手動打在別處）——印出、不移動，unattended 另印 `AUDIT:`；繼續 |
| `mismatch`（20）/ `unreadable`（21） | **不打 tag**；attended 印 ⚠ 與各來源的值，unattended 印 `AUDIT:`；繼續 Phase 3（branch 已推送，安裝不受影響） |
| `push-failed`（30） | 印出 helper 給的原因與重跑指令（push URL 指向別的 repo 時沒有重跑指令，要先改 remote 設定），unattended 另印 `AUDIT:`；繼續 Phase 3 |
| 其他（usage error、helper 不存在） | 印 ✗ 與原因，unattended 另印 `AUDIT:`；繼續 Phase 3 |

**能不能打**（封閉列舉，五項都要成立）：(0) git config `harness-devtools.releaseTag` 為 true——自動推 tag 是 opt-in，預設不打（使用者 2026-11-10 的決定，https://github.com/PsychQuantAgent/che-plugin-devtools/issues/42#issuecomment-6754335966 ；可設在 marketplace repo 或 `--global`，repo 的設定優先）；(1) 目前 branch 有指向 remote 的 upstream（必須是 `git remote` 列得出的 remote 名稱），且 remote 上那個 branch 實際指向 HEAD——先比本機的 `@{u}`，再以 `git ls-remote` 問 remote（`@{u}` 是本機的記錄，remote 被改寫、或有人推了新 commit 時會過期，#42 verify 第 7 輪）；(2) 目前 branch 追蹤的 upstream branch 是那個 remote 的預設 branch——看 upstream，不看本機 branch 名，feature branch 上不打；(3) plugin 目錄與 marketplace 是同一個 git repo——plugin 目錄若自己是另一個 repo（巢狀 clone、submodule），前兩項檢查的是 marketplace repo，helper 卻會在 plugin 目錄的 repo 打 tag 並推送（#42 verify 第 2 輪）；(4) helper 找得到 `scripts/release-tag.sh`。

**第一次跑會補打目前版本**：還沒有版號 tag 的 plugin，下一次 plugin-update 會在目前版本當初升版號的 commit 補一個 tag；更早的版本不補。升版號之後若還有改動 plugin 目錄的 commit，helper 會在 stderr 印出筆數——tag 標的是版本從哪個 commit 開始，不包含那些後來的改動（squash merge 時兩者是同一個 commit）。

**可能觸發 CI**：repo 若有 `on: push: tags` 的 workflow，自動推的 tag 會啟動它。

**repo 本身是 plugin、又用 mcp-deploy／cli-deploy 發 binary 時**，兩邊共用 `v<version>` 這個名稱：先打的那一個決定 tag 在哪個 commit。plugin-update 打在升版號的 commit、mcp-deploy 打在 release commit；兩者不同時，後跑的那一個會得到 rc 10（mcp-deploy 因此停下、不建 release）。

**tag 名稱只看佈局**（#42 decision）：plugin 目錄就是 git repo 的根目錄（repo 本身就是 plugin，例如 iss-compute-mcp）→ `v<version>`；marketplace 在大 repo 的子目錄裡時，即使 plugin source 是 `.` 也不算；其他一律 `<plugin>-v<version>`（例如 harness-devtools 在 che-plugin-devtools 裡是 `harness-devtools-v2.6.0`，binary repo 裡的 `./plugin` 佈局如 che-keychain 是 `che-keychain-v0.4.0`——`v<version>` 留給 binary 自己的 release）。不看 marketplace 列了幾個 plugin，所以 marketplace 多一個 plugin 時名稱不會改變。

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
UNATTENDED=""; [ "${IDD_ALL_UNATTENDED:-}" = 1 ] && UNATTENDED=1
audit() { [ -n "$UNATTENDED" ] && echo "AUDIT: Phase 2.7 $*"; }   # 用 $*：skill 載入時「錢號加數字」可能被換成呼叫引數（#39）
# (0) 自動推 tag 是 opt-in，最先檢查：git config harness-devtools.releaseTag 為 true 才打（#42 使用者決定，2026-11-10）
if [ "$(git config --type=bool --get harness-devtools.releaseTag 2>/dev/null)" != true ]; then
    echo "→ Phase 2.7: skipped — 沒有開啟自動推 tag（要開：git config harness-devtools.releaseTag true，加 --global 則所有 repo 都開）"; audit "skipped (release tags not enabled)"; exit 0
fi
HELPER="${CLAUDE_PLUGIN_ROOT:?}/scripts/release-tag.sh"
[ -f "$HELPER" ] || { echo "✗ Phase 2.7: 找不到 scripts/release-tag.sh（plugin cache 不完整）— 沒有打 tag"; audit "helper missing — no tag"; exit 0; }
# (1) upstream 指向 remote，且 HEAD 已推送
BRANCH=$(git branch --show-current)
REMOTE=$(git config "branch.$BRANCH.remote" 2>/dev/null)
case "$REMOTE" in ''|.) echo "→ Phase 2.7: skipped — ${BRANCH:-HEAD} 沒有指向 remote 的 upstream"; audit "skipped (no remote upstream)"; exit 0 ;; esac
git remote | grep -qxF -- "$REMOTE" || { echo "→ Phase 2.7: skipped — ${BRANCH} 的 upstream 不是這個 repo 設定過的 remote 名稱"; audit "skipped (upstream is not a configured remote)"; exit 0; }
if [ "$(git rev-parse '@{u}' 2>/dev/null)" != "$(git rev-parse HEAD)" ]; then
    echo "→ Phase 2.7: skipped — HEAD 還沒推到 upstream（只替已推送的 commit 打 tag）"; audit "skipped (HEAD not pushed)"; exit 0
fi
# (2) 只在 remote 的預設 branch 上打——比的是 upstream 追蹤的 branch，不是本機 branch 名
UPSTREAM_BRANCH=$(git config "branch.$BRANCH.merge" 2>/dev/null); UPSTREAM_BRANCH=${UPSTREAM_BRANCH#refs/heads/}
DEFAULT=$(git ls-remote --symref "$REMOTE" HEAD 2>/dev/null | awk '/^ref:/{sub("refs/heads/","",$(2)); print $(2)}')
if [ -z "$DEFAULT" ] || [ "$UPSTREAM_BRANCH" != "$DEFAULT" ]; then
    echo "→ Phase 2.7: skipped — ${BRANCH} 追蹤的是 $REMOTE 的 ${UPSTREAM_BRANCH:-?}，不是 $REMOTE 的預設 branch（${DEFAULT:-讀不到}）"; audit "skipped (not the default branch)"; exit 0   # ${…}：bash 會把緊接的全形括號吃進變數名
fi
# (2b) @{u} 是本機記錄的位置；remote 上那個 branch 實際指向哪裡要問 remote（#42 verify 第 7 輪）
LIVE=$(git ls-remote "$REMOTE" "refs/heads/$UPSTREAM_BRANCH" 2>/dev/null | awk -F'\t' -v r="refs/heads/$UPSTREAM_BRANCH" '$(2)==r{print $(1)}')
if [ -z "$LIVE" ] || [ "$LIVE" != "$(git rev-parse HEAD)" ]; then
    echo "→ Phase 2.7: skipped — $REMOTE 上的 ${UPSTREAM_BRANCH} 目前是 ${LIVE:-讀不到}，不是 HEAD（本機記錄的 upstream 可能過期，或有人推了新的 commit）；git pull 後重跑 plugin-update，--at-bump 仍會打在升版號的 commit"; audit "skipped (the remote branch is not at HEAD)"; exit 0
fi
# (3) plugin 目錄與 marketplace 是同一個 git repo
if [ "$(git -C "$PLUGIN_DIR" rev-parse --show-toplevel 2>/dev/null)" != "$(git rev-parse --show-toplevel)" ]; then
    echo "→ Phase 2.7: skipped — plugin 目錄是另一個 git repo，不是 marketplace repo 的一部分（上面的檢查不適用於它）"; audit "skipped (plugin dir is a separate git repo)"; exit 0
fi
# tag 名稱只看佈局：plugin 目錄就是 git repo 的根目錄 → v<version>；其他 → <plugin>-v<version>
# 比的是 git toplevel，不是 marketplace root：marketplace 可能在大 repo 的子目錄裡（#42 verify 第 3 輪）
if [ "$(cd "$PLUGIN_DIR" && pwd -P)" = "$(cd "$(git rev-parse --show-toplevel)" && pwd -P)" ]; then
    STYLE_ARGS=(--name-style v)
else
    STYLE_ARGS=(--name-style plugin --plugin "$PLUGIN_NAME")
fi
ERRF=$(mktemp) || exit 1
LINE=$(bash "$HELPER" --dir "$PLUGIN_DIR" --commit HEAD --at-bump --remote "$REMOTE" "${STYLE_ARGS[@]}" 2>"$ERRF"); RC=$?
[ -n "$LINE" ] && echo "$LINE"
sed 's/^/    /' "$ERRF"; rm -f "$ERRF"
case "$RC" in
  0)  echo "→ Phase 2.7: done — ${LINE#RELEASE_TAG: }" ;;
  10) echo "→ Phase 2.7: 同名 tag 已在另一個 commit 上（不是升版號的那個）— 不移動，沒有打 tag"
      audit "same-name tag already on another commit (rc 10) — not moved, no tag" ;;
  20|21) echo "⚠ Phase 2.7: 版本來源不一致、讀不出，或判斷不了升版號的 commit（見上方的原因）— 沒有打 tag；照原因處理後重跑 plugin-update 即可補打"
         audit "version sources disagree or unreadable (rc ${RC}) — no tag pushed under unattended" ;;
  30) echo "⚠ Phase 2.7: tag 沒推成（見上方的原因；push URL 指向別的 repo 時先改 remote 設定）— branch 已推送，繼續 Phase 3"
      audit "tag push failed (rc 30) — retry command in the report" ;;
  *)  echo "✗ Phase 2.7: release-tag.sh 回了 rc ${RC}（usage error 或 helper 壞掉）— 沒有打 tag"
      audit "release-tag.sh rc ${RC} — no tag" ;;
esac
exit 0
```

**不移動、不刪除 tag，也不用 `--force`。** tag 推錯時要不要刪 remote 上的 tag，由使用者決定。

---

## Phase 3: 同步 Marketplace Cache

### Step 1: 更新 marketplace cache

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
claude plugin marketplace update "$MP_NAME"
```

這會從 source（git remote 或本地目錄）重新拉取 plugin index。

### Step 2: 驗證

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
claude plugin list 2>&1 | grep -A3 -- "$PLUGIN_NAME"
```

---

## Phase 4: 更新已安裝的 Plugin

### 注意：必須加 `@marketplace_name` 後綴

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
# 已安裝 → 更新
claude plugin update "$PLUGIN_NAME@$MP_NAME"

# 未安裝 → 安裝
claude plugin install "$PLUGIN_NAME@$MP_NAME"
```

先檢查是否已安裝：
```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
claude plugin list 2>&1 | grep -- "$PLUGIN_NAME"
```

---

## Phase 5: 驗證與提醒

### Step 1: 確認最終狀態

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
# 唯一由 agent 代入的值是本次引數 PLUGIN_NAME：代入前先肉眼核對只含 [A-Za-z0-9._-]，
# 不符就停下來回報、不執行任何指令（單引號裡一個 ' 就能逃出字串；shell 層的檢查在代入之後）。
# 其餘（marketplace 名、root、plugin 目錄）一律從 Step 0.1 寫下的 context 檔載回並重驗
# ——那是純資料檔（逐行 parse，不 source），放在私有 state 目錄，第三方 manifest 的值
# 不經過 agent 的手，也不靠名稱重選 checkout。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
claude plugin list 2>&1 | grep -A5 -- "$PLUGIN_NAME"
```

檢查：
- Version 是否已更新到目標版本
- Status 是否 `✔ enabled`
- 是否有 `failed to load` 錯誤

### Step 1.5: binary-backed 驗證（#22 第 5 點）

`claude plugin list` 顯示新版只證明 **shell** 裝好了。binary-backed plugin 的 binary 由 wrapper 在下次啟動時依**它自己的 pin**下載，這一步逐 wrapper 列（bin/；hook-only 佈局如 macdoc 是 hooks/ 的下載器）對照它寫的 sidecar（`~/bin/.<install name>.version`，**每個 binary 一個**：che-telegram-mcp 有兩個；兩支 wrapper 裝同一個名字卻 pin 不同版本時兩列各自比對，不去重）與它的 pin——che-keychain 0.3.0 是手動跑 wrapper `--version` 才確認的。不主動執行 wrapper（那會在 marketplace repo 的 cwd 下載 binary）；沒有 sidecar、抽不到 install 名、沒有 pin 的 wrapper 都算**未驗證**，只要有一支未驗證就不印「all N」。純 shell plugin 印 `n/a`。

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
load_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")" "$PLUGIN_NAME" || exit 1
cd "$MP_ROOT" || exit 1
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-binary-meta.sh" && command -v plugin_binary_pin >/dev/null 2>&1 || { echo "✗ 載不到 scripts/plugin-binary-meta.sh（plugin cache 不完整或檔案壞掉）— binary 判定無法進行；不得當成「非 binary-backed」" >&2; exit 1; }
# 給使用者貼的驗證指令只用過 allowlist 的檔名（bin/ 裡的檔名是第三方內容；helper 對不合法檔名印 ?，這裡就印 <wrapper>）；hook-only 佈局沒有 bin/ 檔可執行
BINARY_HITS=$(plugin_is_binary_backed "$PLUGIN_DIR" "$PLUGIN_MANIFEST"); PIB_BB=$?
if [ "$PIB_BB" = 4 ]; then
    echo "❓ Phase 5 Step 1.5: UNKNOWN — binary-backed 判不出（${BINARY_HITS}）— 不是 n/a；binary 是否到位**未驗證**"
elif [ "$PIB_BB" = 0 ]; then
    ALL_ROWS=$(plugin_binary_wrappers "$PLUGIN_DIR" "$PLUGIN_MANIFEST") || ALL_ROWS=""
    EFF=hooks; printf '%s\n' "$ALL_ROWS" | grep -q '^bin|' && EFF=bin      # 會下載的列：bin/，沒有 bin/ 時是 hooks/（macdoc / gifthub）
    ROWS=$(printf '%s\n' "$ALL_ROWS" | grep "^${EFF}|" || true)
    if [ -z "$ROWS" ]; then
        echo "❓ Phase 5 Step 1.5: UNKNOWN — binary-backed (${BINARY_HITS}) but no bin/ or hooks/ file downloads a release — 沒有 wrapper 可對 sidecar"
    else
        [ "$EFF" = hooks ] && echo "ℹ hook-only 佈局：binary 由 hooks/ 的下載器安裝；對照它的 pin 與 sidecar（hook 不寫 sidecar 就是 UNVERIFIED，不是「已到位」）"
        HN=$(printf '%s\n' "$ALL_ROWS" | grep -c '^hooks|' || true); [ "$EFF" = bin ] && [ "${HN:-0}" -gt 0 ] 2>/dev/null && echo "ℹ hooks/ 另有 ${HN} 支會下載 release 的檔（有 bin/ → 視為 check script）— 不對 sidecar，其下載未核對"
        OK_N=0; N_ALL=0; BAD=""; PEND=""; MISSING=""; ODD=""; UNRES=""; NOPIN=""; CMD=""
        while IFS='|' read -r wdir wfile asset inst repo pin src; do
            [ "$wdir" = "$EFF" ] || continue
            N_ALL=$((N_ALL + 1))
            [ -n "$CMD" ] || { [ "$wfile" != '?' ] && { if [ "$EFF" = bin ]; then CMD="(cd / && $(printf '%q' "$PLUGIN_DIR/bin/$wfile") --version)"; else CMD="$(printf '%q' "$PLUGIN_DIR/hooks/$wfile")（hook-only 佈局：執行下載器）"; fi; }; }
            if [ -z "$inst" ]; then UNRES="${UNRES:+$UNRES }${wfile}"; echo "  ❓ ${wfile}: 抽不到 install 名（無 INSTALL_NAME= / BINARY_NAME= / \$HOME/bin/<name>）— 這支 wrapper 裝的 binary 無法對 sidecar"; continue; fi
            # sidecar 每個 install 名讀一次即可，但**每一列都要對自己的 pin**——同名 binary、不同 pin 的第二支不能被去重吃掉（#22 verify R3）
            INSTALLED=$(plugin_installed_binary_version "$PLUGIN_DIR" "$inst"); PIB_RC=$?
            if [ -z "$pin" ]; then NOPIN="${NOPIN:+$NOPIN }${inst}"; echo "  ❓ ${inst}: wrapper ${wfile} 沒有可讀的 pin（${src}）— installed ${INSTALLED:-?}，無 pin 可比"; continue; fi
            case "$PIB_RC" in
              0) if [ "$INSTALLED" = "$pin" ]; then OK_N=$((OK_N + 1)); echo "  ✅ ${inst}: installed v${INSTALLED} == pin v${pin} (${src})"
                 # pin 比已安裝新 = wrapper 還沒抓（Case E 剛 bump 完就是這個狀態）；其餘（已安裝比 pin 新 / 不可比）才是 MISMATCH——兩者都不是完成（#22 verify R4）
                 elif version_gt "$pin" "$INSTALLED"; then PEND="${PEND:+$PEND }${inst}=v${INSTALLED}<v${pin}"; echo "  ⏳ ${inst}: installed v${INSTALLED} < pin v${pin} (${src}; wrapper ${wfile}) — wrapper 下次啟動才會抓新版"
                 else BAD="${BAD:+$BAD }${inst}=v${INSTALLED}≠v${pin}"; echo "  ⚠️  ${inst}: installed v${INSTALLED} != pin v${pin} (${src}; wrapper ${wfile})"; fi ;;
              1) MISSING="${MISSING:+$MISSING }${inst}"; echo "  ❓ ${inst}: no sidecar $(plugin_bin_dir)/.${inst}.version — wrapper 還沒在本機寫過 sidecar（從未觸發，或它不寫這個檔）" ;;
              2) UNRES="${UNRES:+$UNRES }${wfile}"; echo "  ❓ ${wfile}: install 名 ${inst} 含非法字元（helper rc 2）— 無法對 sidecar" ;;
              *) ODD="${ODD:+$ODD }${inst}"; echo "  ❓ ${inst}: sidecar 內容不是版本號（rc ${PIB_RC}）" ;;
            esac
        done <<EOF
$ROWS
EOF
        CMD=${CMD:-<wrapper> --version}
        UNV="${MISSING:+; no sidecar: $MISSING}${UNRES:+; unresolved wrapper: $UNRES}${NOPIN:+; no pin: $NOPIN}${ODD:+; unreadable sidecar: $ODD}"
        TAIL="${PEND:+; PENDING-FETCH $PEND}${UNV}"
        if [ -n "$BAD" ]; then echo "⚠️  Phase 5 Step 1.5: MISMATCH ${BAD}${TAIL} — ${OK_N}/${N_ALL} verified；已安裝的不是 pin 指的版本（比 pin 新或不可比）；wrapper 下次啟動會抓它自己的 pin；要立刻驗證：${CMD}"
        elif [ -n "$PEND" ]; then echo "⏳ Phase 5 Step 1.5: PENDING-FETCH ${PEND}${UNV} — ${OK_N}/${N_ALL} verified；pin 比已安裝新，wrapper 下次啟動才會抓（剛 bump 過 pin 時這是預期；release 若漏傳 asset 會在那時失敗——asset 只有在 Phase 1.5 Signal 1 對這個 tag 查到時才算核對過：hook-only 佈局與 gh 查不到時沒有）；要立刻驗證：${CMD}"
        elif [ -n "$MISSING$ODD$UNRES$NOPIN" ]; then echo "❓ Phase 5 Step 1.5: UNVERIFIED — ${OK_N}/${N_ALL} verified${MISSING:+; no sidecar: $MISSING}${UNRES:+; unresolved wrapper: $UNRES}${NOPIN:+; no pin: $NOPIN}${ODD:+; unreadable sidecar: $ODD}；binary 是否到位**未驗證**；要驗證：${CMD}"
        else echo "✅ Phase 5 Step 1.5: installed == pin for all ${OK_N} wrapper$([ "$OK_N" = 1 ] || printf 's')（逐 wrapper 列；同名 binary 的兩支各算一列）"; fi
    fi
else
    echo "→ Phase 5 Step 1.5: n/a（not binary-backed）"
fi
```

PENDING-FETCH / MISMATCH / UNVERIFIED / UNKNOWN 都**不是完成**：報出來、寫進 Step 3 的 report，讓使用者決定要不要立刻觸發 wrapper。

### Step 1.9: 收尾（**每次 invocation 必跑**，不論 plugin 種類、不論上一步結果）

```bash
# ── 前導（每個 bash block 都以此開頭；Bash 工具的 shell 狀態不跨呼叫存活）──
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
# 本次 invocation 結束：清掉 context 檔，下一次執行必須重新走 Step 0.1 的 gate（留著會讓下一次從中途接上）
remove_plugin_ctx "$(plugin_ctx_path "$PLUGIN_NAME")"
echo "→ Phase 5 Step 1.9: context removed — this invocation is over"
```

### Step 2: 提醒重啟

> 更新完成。請重啟 Claude Code（退出再重新開啟）讓變更完全生效。
> 或者在下次啟動新對話時，新版 plugin 就會自動載入。

### Step 3: 最終 report（attended / unattended 皆印；unattended 時這是唯一的痕跡，#19）

把本次各 phase 印過的決定行彙整成固定格式，貼在回覆（unattended 下由 `idd-all` 收進 final report）：

```
plugin-update report — <PLUGIN_NAME> @ <marketplace> (<mode: attended|unattended>)
- Phase 0.3: Case <A|B|C|E→bump→C|E→not bumped→C> — drift=<yes|no> recent_touches=<n> dirty=<n> unpushed_here=<n> binary=<…> pinsrc=<…> release_ahead=<…>; <AUDIT: Phase 0.3 … （原樣，可能多行）| —>
- Phase 0.5: Case <A verified|B|C|D|E|E'→重測> — <push N as-is | commit+push | abort | clean start>
- Phase 1.5: <no wrapper | binary in sync | binary out of sync → mcp-deploy / cli-upgrade | AUDIT: skipped under unattended (binary out of sync)>
- Phase 2: <mirrored vX and pushed to <upstream> (verified) | already at HEAD and upstream | abort: Edit 沒落地>
- Phase 2.5: <README fresh | README updated | AUDIT: README stale（signal-N）待手動處理 | 使用者選「已經沒問題」>
- Phase 2.7: <tagged <name> at <sha> | exists <name> | not bumped — no tag | mismatch / unreadable — no tag | push-failed — retry: <command> | skipped (<reason>)>; <AUDIT: Phase 2.7 …（原樣）| —>
- Phase 3/4: marketplace update <ok|failed>; plugin update <ok|failed>; installed version <…>
- Phase 5: binary <n/a | installed == pin for all N | PENDING-FETCH <name>=vX<vY … | MISMATCH <name>=vX≠vY …; PENDING-FETCH …; no sidecar: … | UNVERIFIED — k/N verified; <no sidecar / unresolved wrapper / no pin: …> | UNKNOWN>（多 binary 時一行列全部狀態）
```

Phase 0.3 Step 2（pin 落後 release、unattended 下 not bumped）、Phase 1.5 Step 4、Phase 2.5 Step 2 與 Phase 2.7 在 unattended 下各印以 `AUDIT:` 開頭的固定文字，這一步把它們原樣收進來——不改寫、不省略。

---

## 批次更新

多個 plugin 需要更新時：

```bash
# 批次更新沒有單一 PLUGIN_NAME，所以不用前導；marketplace 名由使用者指定（自己的引數，同樣核對
# [A-Za-z0-9._-]），不是從 manifest 讀出來代入。
MP_NAME='<marketplace-name>'
case "$MP_NAME" in ''|'<marketplace-name>'|.*|-*|*[!A-Za-z0-9._-]*) echo "✗ marketplace 名稱未代入或不合法" >&2; exit 1 ;; esac
# 1. 同步 marketplace（只需一次）
claude plugin marketplace update "$MP_NAME"

# 2. 逐一更新（需加 @marketplace 後綴）
claude plugin update "plugin-a@$MP_NAME"
claude plugin update "plugin-b@$MP_NAME"
```

---

## 常見問題

### Plugin 更新後 skill 沒變？
Claude Code 有快取機制。需要重啟才能載入新版 skill 內容。

### `failed to load` 錯誤？
通常是 hooks.json 格式問題：
```bash
# 自足的診斷 block（流程結束後或全新 session 也能跑）：不依賴 context 檔，直接反查。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
case "$PLUGIN_NAME" in ''|.*|-*|*[!A-Za-z0-9._-]*) echo "✗ 名稱不合法" >&2; exit 1 ;; esac
IFS="|" read -r MP_NAME MP_ROOT PLUGIN_DIR <<< "$(find_plugin_marketplace "$PLUGIN_NAME")"
[ -d "${PLUGIN_DIR:-}" ] || { echo "✗ '$PLUGIN_NAME' 不在任何本機 marketplace（find_plugin_marketplace 無命中）" >&2; exit 1; }
echo "→ 檢查 ${MP_ROOT}（索引首命中；同名多份 checkout 時可能不是 Step 0.1 以 cwd 選到的那份——不確定就 cd 進目標 checkout 再跑）"
cd "$MP_ROOT" || exit 1
claude plugin validate "$PLUGIN_DIR"
```

### `marketplace update` 沒看到新版本？
1. 確認 `marketplace.json` 的版本號已更新
2. 確認已 push 到 remote：
```bash
# 自足的診斷 block（流程結束後或全新 session 也能跑）：不依賴 context 檔，直接反查。
PLUGIN_NAME='<plugin-name>'
source "${CLAUDE_PLUGIN_ROOT:?}/scripts/resolve-marketplace.sh"
case "$PLUGIN_NAME" in ''|.*|-*|*[!A-Za-z0-9._-]*) echo "✗ 名稱不合法" >&2; exit 1 ;; esac
IFS="|" read -r MP_NAME MP_ROOT PLUGIN_DIR <<< "$(find_plugin_marketplace "$PLUGIN_NAME")"
[ -d "${PLUGIN_DIR:-}" ] || { echo "✗ '$PLUGIN_NAME' 不在任何本機 marketplace（find_plugin_marketplace 無命中）" >&2; exit 1; }
echo "→ 檢查 ${MP_ROOT}（索引首命中；同名多份 checkout 時可能不是 Step 0.1 以 cwd 選到的那份——不確定就 cd 進目標 checkout 再跑）"
cd "$MP_ROOT" || exit 1
git log origin/main..HEAD --oneline
```

### `plugin update` 找不到 plugin？
需要加 `@marketplace_name` 後綴：
```bash
# 錯誤
claude plugin update my-plugin
# 正確
claude plugin update my-plugin@psychquant-claude-plugins
```
