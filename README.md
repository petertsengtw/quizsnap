# QuizSnap

用 iPhone 拍下題目，交給 Claude 解題，答案以通知的方式送到 Apple Watch。
適合自學時對答案：送出後鎖上 iPhone，抬手就能在手錶上看到結果。

## 功能

- **拍照或從相簿選擇**：相機一次一張；相簿可一次選最多 10 張，依點選順序送出。
- **依題型回答**
  - 選擇題（單選／多選）、是非題：只給答案，不解釋。
  - 計算題：逐行列出計算過程，最後一行給答案，不加文字說明。
- **鎖螢幕也能完成**：請求透過背景 `URLSession` 交給系統執行，App 被暫停或被系統終止都會繼續；完成時系統在背景喚醒 App 送出通知。
- **手錶分則顯示**：答案依「第 N 題」拆成多則短通知；單題太長再切成「第 N 題（1/2）」「第 N 題（2/2）」，在手錶上往下滑就能看完。
- **手錶 App**：若有安裝，會透過 WatchConnectivity 同步完整答案，可捲動閱讀。
- **歷史紀錄**：每次解題成功自動保存答案與題目縮圖（最多 100 筆）；可查看、重新傳送到手錶、滑動刪除或全部刪除。重新開啟 App 時主畫面不顯示上次答案，舊答案從右上角的歷史紀錄查看。
- **重新傳送到手錶**：不用重新送題目給 Claude；按下後 5 秒內鎖定 iPhone，通知就會轉到手錶。
- **API Key 存在 Keychain**：只存在這台裝置，不會進備份。

## 運作流程

```
拍照／選相簿
   ↓
ContentView：讀取照片並在背景縮小（長邊 ≤ 1568px）
   ↓
SolveService.submit
   ├─ ClaudeClient.makeRequest：JPEG + Base64，組 Messages API 請求
   ├─ 請求 body 寫入暫存檔
   └─ 背景 URLSession uploadTask（鎖螢幕、App 被暫停都會繼續）
   ↓
Claude 回覆 → 系統在背景喚醒 App（.backgroundTask(.urlSession)）
   ↓
SolveService.handleCompletion
   ├─ 429 / 5xx / 529 → 依 retry-after 重試（最多 2 次）
   └─ ClaudeClient.parseResponse：檢查 stop_reason、取出文字
   ↓
├─ AnswerNotifier.postAnswer：拆成多則通知（iPhone 鎖定時轉到手錶）
├─ PhoneSession.send：同步到手錶 App
└─ HistoryStore：答案與題目縮圖加入歷史紀錄
```

## 專案結構

| 檔案 | 說明 |
|---|---|
| `QuizSnap/QuizSnapApp.swift` | App 進入點、背景 session 喚醒處理；`AnswerNotifier` 負責拆分與發送通知 |
| `QuizSnap/ContentView.swift` | 主畫面：API Key、拍照／相簿、題目縮圖、答案與錯誤；`CameraPicker` |
| `QuizSnap/SolveService.swift` | 背景 `URLSession`：送出請求、重試、處理結果、背景喚醒 |
| `QuizSnap/HistoryStore.swift` | 歷史紀錄的保存與刪除（`history.json` + 題目縮圖） |
| `QuizSnap/HistoryView.swift` | 歷史紀錄列表與詳細頁 |
| `QuizSnap/ClaudeClient.swift` | 組 Claude API 請求（含 system prompt）、解析回應與錯誤 |
| `QuizSnap/APIKeyStore.swift` | API Key 的 Keychain 存取（並自動搬移舊版存在 UserDefaults 的 Key） |
| `QuizSnap/PhoneSession.swift` | iPhone 端 WatchConnectivity，把答案送到手錶 App |
| `QuizSnap Watch App/WatchSession.swift` | 手錶端接收答案（依時間去重複） |
| `QuizSnap Watch App/WatchContentView.swift` | 手錶 App 畫面：可捲動的完整答案 |

## 需求

- Xcode（iOS 27.2 SDK）
- iPhone：iOS 27.2 以上
- Apple Watch：
  - **通知**：只要手錶與 iPhone 配對即可，不需安裝手錶 App。
  - **手錶 App**：watchOS 27.2 以上（專案的 `WATCHOS_DEPLOYMENT_TARGET`）。
- Anthropic API Key（`sk-ant-...`），可在 [Claude Console](https://platform.claude.com/) 建立。

## 安裝與執行

1. 用 Xcode 開啟 `QuizSnap.xcodeproj`。
2. 在 Signing & Capabilities 設定自己的開發團隊（Team）。
3. 把 iPhone 接到 Mac：
   - **傳輸線**（最穩）：iPhone 解鎖，若出現「要信任這部電腦嗎？」選信任。
   - **無線**：iPhone 必須與 Mac 在**同一個 Wi‑Fi**；用 4G／5G 行動網路時 Xcode 找不到手機。
   - 到 **Window → Devices and Simulators** 確認看得到 iPhone、沒有錯誤提示。
4. 上方執行目標選你的 iPhone，按 **▶**（⌘R）。
   成功時狀態列會顯示「Running QuizSnap on …」，iPhone 也會自動開啟 App。
   > 只看到「Build Succeeded」但手機沒開 App，代表只編譯、沒有安裝，請回到第 3 步檢查連線。
5. 第一次開啟時允許通知，並在畫面上方貼上 API Key。
6. 到 iPhone 的「Watch」App →「通知」，確認 QuizSnap 為「鏡像 iPhone」。

## 使用方式

1. 按「拍題目」或「從相簿選擇」。選好後會直接送出。
2. 鎖上 iPhone。
3. Claude 解完後，答案會以通知出現在 Apple Watch 上（iPhone 鎖定時通知才會轉到手錶）。
4. 解鎖 iPhone 打開 QuizSnap 可看到完整答案。

## 測試鎖螢幕後的行為

App 掛著 Xcode 除錯器時，系統**不會**暫停它，測不出真實情況。請：

1. 按 **▶** 安裝到 iPhone 後，按 **■**（⌘.）停止。
2. 從 iPhone 主畫面點 QuizSnap 圖示開啟。
3. 送出題目後立刻鎖螢幕，等通知出現。

> 在多工畫面把 App **往上滑掉**（強制關閉）時，iOS 會取消進行中的背景請求；鎖螢幕或切到其他 App 則沒有影響。

## 可調整的設定

| 設定 | 位置 | 預設 | 說明 |
|---|---|---|---|
| `model` | `ClaudeClient.swift` | `claude-opus-5-5` | 使用的模型 |
| `effort` | `ClaudeClient.swift` | `medium` | 思考深度：`low` 較快、`high` 較準 |
| `maxTokens` | `ClaudeClient.swift` | `16000` | 思考與答案共用的上限，太小會被截斷 |
| `systemPrompt` | `ClaudeClient.swift` | — | 回答格式規則（題型、題號行、「答案：」行） |
| `maxPhotoCount` | `ContentView.swift` | `10` | 相簿一次最多選幾張 |
| `maxBodyLength` | `QuizSnapApp.swift` | `120` | 每則通知內文的字數上限；手錶上仍被截斷就調小 |
| `timeoutIntervalForRequest` / `ForResource` | `SolveService.swift` | 300 秒 / 600 秒 | 背景請求的閒置逾時與總時限 |

### API 相關說明

- 請求帶有 `fallbacks: "default"` 與 `anthropic-beta: server-side-fallback-2026-07-01`：若 Opus 5.5 的安全機制誤擋，伺服器會自動改用備援模型重跑（依備援模型計價）。不需要可在 `ClaudeClient.makeRequest` 移除這兩項。
- 回應的 `stop_reason` 為 `refusal` 時顯示拒答錯誤；為 `max_tokens` 時保留已產生的部分並標註「（回答過長，已被截斷）」。

## 除錯

### 主控台 log

`SolveService` 與 `AnswerNotifier` 會寫入系統 log（不含 API Key）：

1. iPhone 接著 Mac，開啟 Mac 的「主控台」App，左側選 iPhone，按「開始」，搜尋 `QuizSnap`。
2. 正常流程會依序看到：

| log | 代表 |
|---|---|
| `submit: N image(s), body … bytes` | 請求已交給系統 |
| `task … started, attempt 0` | 背景傳輸開始 |
| `task … completed: status 200, …, app background` | Claude 已回覆，App 在背景被喚醒 |
| `posted N notification(s), authorization …` | 通知已送出 |
| `background wake: done` | 處理完成 |

停在哪一行，問題就在那一段。發通知失敗會記成 `notification add failed`。

Debug 版也會在 Xcode 主控台印出 Claude 的原始回應（`[ClaudeClient] raw response:`）。

### 常見問題

| 現象 | 可能原因 |
|---|---|
| Build Succeeded，但 iPhone 沒開 App、還是舊版 | Xcode 找不到 iPhone：改用傳輸線，或讓 iPhone 與 Mac 連同一個 Wi‑Fi |
| 手錶收不到通知，iPhone 有 | iPhone「Watch」App → 通知 → QuizSnap 未設為鏡像；或 iPhone 沒有鎖定 |
| 一直轉圈沒有結果 | 背景請求還在進行；看主控台 log 是否有 `completed` |
| `API 錯誤 401：API Key 無效` | API Key 錯誤或前後多了空白 |
| `Claude 沒有回傳文字（stop_reason=…）` | 括號內是實際收到的內容摘要，可據此判斷原因 |

## 隱私

- 照片會上傳到 Anthropic API 解題。
- API Key 存在 Keychain（`ThisDeviceOnly`），不會備份或同步到其他裝置。
- 歷史紀錄（答案與題目縮圖）只存在這台 iPhone 的 Application Support/History，可隨時刪除。
