<div align="center">

# 🐾 AI Pet Usage

**輕量的 macOS 選單列 AI 使用量監看器 —— 限額、token、花費與歷史。**

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)
![SwiftUI + AppKit](https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-6E4AFF)
![Local-first](https://img.shields.io/badge/privacy-local--first-2EA043)
[![License: AGPL-3.0-only](https://img.shields.io/badge/license-AGPL--3.0--only-blue)](LICENSE)
![status](https://img.shields.io/badge/status-ACTIVE-7aa2ff)

選單列一眼看到限額 —— 不必開儀表板,也不必下指令。

[English](README.md) · **繁體中文**

</div>

**已實作並執行中。** 一個以 SwiftUI/AppKit 打造、從零寫起的選單列 app。此 repo 收錄可運作的 app(SwiftPM,[`Sources/`](Sources)),外加最關鍵的文件:究竟讀取了哪些本機檔案、為何要讀([`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md)),以及專案的走向([`ROADMAP.md`](ROADMAP.md))。

## ✨ 亮點

- 🍎 **原生 macOS** —— SwiftUI + AppKit 選單列 app。
- 📊 **四個頁面,而非一張擁擠的儀表板** —— Today(各工具的用量與限額)、Projects、Models,以及含使用熱區圖與連續紀錄的 Trends。
- 🔌 **Provider 轉接器** —— Codex 與 Claude Code(含官方 5h/週限額);Grok Code 預設啟用(token 用量 + 方案等級;本 app 尚未接入 Grok 的官方限額);**OpenCode**(預設關 —— Settings → Providers;從其本機 SQLite 以唯讀 + 執行期欄位白名單讀取,提供各專案/模型的 token 用量與 opencode 回報成本);Antigravity 在研究閘後。
- 💳 **OpenRouter credits(opt-in,預設關)** —— 用 opencode 搭配 OpenRouter 預付 credit?開啟 Settings → Providers → OpenRouter credits,即可在選單列下拉面板看到剩餘額度(含 bar 與資料年齡)。只讀 opencode 存的 key、只連 openrouter.ai、不落地任何資料 —— 細節見 [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md)。
- 🧮 **本機帳本 + 額度引擎** —— 配額、重置視窗、token 消耗率,以及來自定價註冊表(每筆皆註明來源與日期)的各模型花費。
- 📄 **離線 HTML 報表匯出** —— 一份可離線閱讀的本機快照,涵蓋 Today、Limits、Projects、定價假設與資料品質註記。
- 🖥️ **macOS 桌面小工具** —— 小、中、大三種尺寸,顯示各供應商的 5 小時與週限額。週數值超過 30 分鐘未更新時(Claude、Antigravity、Cursor)會以淡色顯示,VoiceOver 會讀出資料時間(「as of 10h ago」),與選單列一致。簽署與安裝說明見 [`docs/macOS_WIDGET.md`](docs/macOS_WIDGET.md)。
- 🪶 **輕量** —— 使用歷史存在磁碟上的 `ledger.jsonl`,且只讀有變動的 log,因此記憶體用量不會隨歷史增加:啟動後約 20 MB,連續執行數天後低於 40 MB。
- 👀 **即時更新與排程匯出** —— FSEvents 檔案監看讓資料保持新鮮;報表匯出可依排程執行。
- 🎨 **外觀** —— Settings → General:System / Light / Dark、字型樣式(System、Rounded、Serif、Monospaced)與文字大小、儀表板文字顏色(System、High contrast,或自訂主/次文字顏色),以及選單列徽章選項 —— 標籤樣式(短代碼、短名稱或全名)、文字顏色(跟隨選單列、淺色、深色或自訂),並可為各供應商自訂徽章標籤。
- ⌨️ **無頭 `aipet` CLI** —— 從終端機取得狀態與報表。

## 📦 安裝(beta)

> [!WARNING]
> **已知安裝問題 —— v0.1.0-beta.3**
>
> 在一台受測的 macOS 26.5 機器上,透過 Homebrew 安裝的 Beta.3 app 在首次啟動時遭 Gatekeeper 拒絕,並被 macOS **移到垃圾桶**。該 app 是*被移動,而非被刪除*,**若仍留在垃圾桶中,或許仍可還原**。本建置為 ad-hoc 簽章、**未經公證**,不應被視為 Developer ID 簽章、已公證的 macOS 發佈。
>
> - 這是**該受測機器上已確認的事件**,並非「所有 macOS 安裝都會失敗」的宣稱。
> - 此事件**不足以**證明 Apple 將此 app 判定為惡意軟體。
> - 已發佈的 Git tag 與 ZIP 產物**並未變更**。
> - Developer ID 簽章與公證**已規劃於未來版本**;不承諾任何發佈版本號或日期。
>
> 下方一般性的 **Open Anyway**(強制打開)指引未必能解決此特定問題。若 macOS 把 app 移到垃圾桶,請勿把停用 macOS 安全防護、或移除 quarantine 屬性當成例行的變通步驟。

**Homebrew(Apple Silicon)** —— 推薦:

```bash
brew install --cask S-E-C-C/tap/ai-pet-usage
```

一併處理安裝、`brew upgrade` 與 `brew uninstall`。**或**到 [Releases](https://github.com/S-E-C-C/ai-pet-usage/releases) 取得最新的 `AI-Pet-Usage-…-arm64.zip`,把 app 拖進 Applications。

**從舊版 `alpha-v*` 升級?**

- 舊版的 app 內更新看不到 Beta 版本線。
- Homebrew 使用者:執行 `brew upgrade --cask ai-pet-usage`(或 `brew reinstall --cask ai-pet-usage`)。
- zip 使用者:請下載最新版本。

已退役的版本列在 [`docs/release/LEGACY-ALPHA-HISTORY.md`](docs/release/LEGACY-ALPHA-HISTORY.md)。

從原始碼建置(約一分鐘;Intel Mac 必須這樣做):

```bash
git clone https://github.com/S-E-C-C/ai-pet-usage.git
cd ai-pet-usage
Scripts/build-app.sh
open "dist/AI Pet Usage.app"
```

- **需求**:macOS 14+。Homebrew cask 與預先建置的 zip 為 Apple Silicon;從原始碼建置需 Xcode Command Line Tools（`xcode-select --install`）。
- **首次啟動**:beta 為 ad-hoc 簽章、**未經公證**,macOS 首次會封鎖(在受測的 macOS 26.5 上,這次封鎖改為把 app 移到垃圾桶 —— 見上方的已知安裝問題警告)。先嘗試打開 app,再到 **系統設定 → 隱私權與安全性** 選 **「強制打開」/「仍要打開」**(依 macOS 版本而定;僅在你信任此版本時)。Homebrew **不會**移除這一次性核准 —— 只有 Developer ID 公證能(已在規劃中)。
- app 常駐於選單列;想讓它一直開著,可在 Settings 啟用 **launch at login**。可**檢查 GitHub 更新**(opt-in —— Settings → General → *Automatically check for updates*;僅版本檢查,不送任何使用資料),或從選單列隨時手動檢查。
- Developer ID 簽章/公證的下載已在規劃中(見 [`ROADMAP.md`](ROADMAP.md))。

### Claude Code 限額

不需設定。啟用 Claude Code provider 且已安裝 `claude` CLI 時,app 最多每 5 分鐘在隱藏的終端機執行一次 `claude /usage`,顯示其 5 小時、每週與各模型百分比。沒有可用的讀數時不顯示百分比,絕不從 token 數猜測。若曾安裝舊版的 statusline hook(`claude-statusline-hook.sh`),請在 `~/.claude/settings.json` 把 `statusLine` 改回你自己的指令,或移除它:此版不再附帶也不讀取它。

## 🚀 建置與執行

```bash
Scripts/swiftpm.sh build                 # 建置全部
Scripts/swiftpm.sh run usagecore-tests   # 執行測試套件
Scripts/build-app.sh                     # 產出 dist/AI Pet Usage.app
open "dist/AI Pet Usage.app"

.build/debug/aipet status                # 無頭狀態(CLI)
.build/debug/aipet report --out r.html   # 無頭 HTML 匯出
```

> [!IMPORTANT]
> 一律透過 `Scripts/swiftpm.sh` 建置,而非裸用 `swift build`。

<details>
<summary>為何需要這層包裝(開發機的 CommandLineTools 怪癖)</summary>

這台機器的 CommandLineTools 安裝有兩個版本不一致的缺陷(過期的 `PackageDescription.private.swiftinterface` 與重複的 `SwiftBridging` modulemap),包裝指令碼在每次呼叫時繞過它們、且不觸動系統檔案。重裝 CLT(`sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install`)後,這些繞法會自動停用。此外 CLT 缺少 XCTest,因此測試以 `usagecore-tests` 執行檔搭配一個相容 XCTest 的迷你 harness 執行。

</details>

## 🗂️ Repo 結構

| 路徑 | 內容 |
| --- | --- |
| [`Sources/UsageCore`](Sources/UsageCore) | Provider 轉接器、帳本、額度引擎、定價、HTML 報表 —— 不相依 UI,因此解析邏輯日後可供 CLI 或 Tauri 版重用。各模型定價位於 [`model-prices.json`](Sources/UsageCore/Resources/model-prices.json)(每筆註明來源與日期;見 [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md))。 |
| [`Sources/AIPetUsage`](Sources/AIPetUsage) | macOS app:選單列、各頁面、設定。 |
| [`Sources/aipet`](Sources/aipet) | 供驗證與腳本化的無頭 CLI。 |
| [`Sources/usagecore-tests`](Sources/usagecore-tests) | 帶合成 fixture 的測試套件。 |
| [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md) | 究竟讀取哪些本機檔案,以及為何。 |

## 🛡️ 隱私 —— 預設本機優先

- ✅ 只讀取已知的本機使用量檔案,或使用者設定的路徑。
- 🚫 不上傳使用量資料。app 本身只有四種可選的網路檢查,皆不送任何使用資料:GitHub 更新檢查(自動檢查預設關閉;也可隨時手動檢查 —— Settings → General),以及 OpenRouter credits、Grok quota 與 Cursor 方案用量檢查(opt-in、預設關閉 —— Settings → Providers)。另外,啟用 Codex(預設啟用)且已安裝 Codex CLI 時,app 會啟動 Codex CLI 的本機 `codex app-server` 輔助程式來讀取你的 Codex 額度;啟用 Claude Code(預設啟用)且其額度讀數過舊時,app 會在隱藏的終端機執行 `claude /usage`(會啟動一個簡短的 Claude Code session,並觸發你的 hooks 與你設定的 statusline 指令);只有在你開啟時,才會執行 `colab usage` 與 `agy -p /usage`。完整的逐項邊界見 `docs/DATA_BOUNDARY.md`。
- 🚫 不需要帳號憑證 —— 沒有 app 帳號、不用登入。(可選的 OpenRouter、Grok 與 Cursor 檢查只是重用 CLI 或 IDE 已存的憑證 —— Cursor 也可用你自行維護的 bearer 檔或 `CURSOR_ACCESS_TOKEN` 環境變數 —— 僅作為請求標頭;app 本身沒有登入。)
- 💬 app 啟動時 macOS 可能會詢問通知權限(通知預設開啟);可在 Settings → General 關閉通知。
- 🧩 Provider 轉接器保持隔離,資料來源變動不影響 app 其他部分。

## ⚙️ 併行模型(app + CLI)

app 與 `aipet` CLI 共用 `~/Library/Application Support/AIPetUsage/`。這在設計上是安全的:

- CLI 的 `status`/`report` **預設唯讀** —— 直接呈現磁碟上既有的帳本與額度狀態(加 `--refresh` 才重新掃描 provider 記錄)。不加 `--refresh` 時,只有索引不存在或與帳本不一致才會寫入,而且只建立索引;絕不會寫入 `ledger.jsonl`。沒有寫入權限時仍會顯示已儲存的數字。
- 每個寫入階段(app 刷新、CLI `--refresh`)都會取得一把獨占的跨行程檔案鎖(`refresh.lock`,以 flock 實作)。無法在 60 秒內取得鎖的行程會略過寫入,在資料品質註記回報「refresh skipped」,並提供快取資料。
- 使用量事件存在 `ledger.jsonl`。`usage-index.sqlite` 是供查詢的副本,隨時可以刪除;刪除後會從 `ledger.jsonl` 再建立,並從頭把 log 讀一次。事件 ID 以內容為準恆定,同一份 log 讀兩次也不會重複計數。

## 🧭 產品方向

一個 **本機優先的 AI 使用量監看器**,對象包含 Codex、Claude Code、Antigravity、Grok Code、Cursor 與 OpenCode:不必開儀表板或下指令就能看到限額、重置時間、token 消耗與花費。

此產品刻意避開擁擠的單頁儀表板:使用量分拆為多個頁面(Today、Projects、Models、Trends),而 HTML 報表匯出屬於產品範圍,作為同一份資料可離線閱讀的本機快照。

### 平台與技術棧

macOS 優先;Windows 與 Linux 規劃為 macOS MVP 穩定後的下一個平台步驟。

- **SwiftUI + AppKit** 負責視窗、選單列、通知與登入時啟動。
- **獨立的 usage core** 搭配 provider 轉接器,讓解析邏輯日後可供 Tauri 或 CLI 版重用。
- **本機 JSON 或 SQLite 儲存** 保存設定與使用歷史。

Provider 優先序:**v1 核心** —— Codex 與 Claude Code · **已出貨、資料有限** —— Grok Code(預設啟用;token 用量 + 方案等級;本 app 尚未接入 Grok 官方限額)· **研究中** —— Antigravity(若出現可靠的本機資料來源)· **v2** —— OpenCode。

## 📚 文件

| 文件 | 內容 |
| --- | --- |
| [`ROADMAP.md`](ROADMAP.md) | 從產品定義到發佈的分階段交付計畫。 |
| [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md) | 各 provider 轉接器讀取的確切本機檔案,以及額度計算政策。 |
| [`docs/HTML_REPORT_EXPORT_SPEC.md`](docs/HTML_REPORT_EXPORT_SPEC.md) | 本機靜態 HTML 報表匯出的需求。 |

## ⚖️ 授權

Copyright (C) 2026 F-e-u-e-r

本專案採用 [GNU AGPL-3.0-only](LICENSE) 授權。所有程式碼皆為本 repo 原創,並適用同一授權。

此 app 讀取第三方工具(Claude Code、Codex 與 Grok CLI 的 session 記錄與狀態檔)產生的本機資料檔。讀取它們不改變其各自的所有權或條款,且本專案從不轉散佈其內容 —— 一切都留在你的機器上(見 [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md))。
