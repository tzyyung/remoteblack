# RemoteBlack — 精確還原顯示設定 + Crash 復原

- 日期:2026-05-27
- 狀態:設計待 review
- 範圍:`DisplayController` 的黑屏/還原機制重構,加可選 DDC 模式與 crash 持久化

## 1. 問題

目前黑屏時,外接螢幕同時被 **DDC**(改螢幕硬體亮度→0)與 **gamma**(壓黑)處理。還原時:

- 亮度只從 **DisplayServices(內建面板)**讀回,且只取第一台、存單一全域值;使用者若無內建面板(本案例:2 台外接),`savedNormalizedBrightness` 從未被更新 → 還原時 DDC 一律寫死 **0.5(50%)**。
- gamma 還原不是貼回原表,而是呼叫 `CGDisplayRestoreColorSyncSettings()` 重設成校準 profile(`savedGamma` 雖有拍快照但從未被 replay)。

結果:**每次黑屏都把外接螢幕硬體亮度改掉、還原又還錯**,使用者得反覆手動重設。經實機量測,使用者 2 台皆外接、gamma 目前為線性,故「跑掉」的主因是 DDC 亮度,不是顏色。

## 2. 目標 / 非目標

**目標**
- 還原後顯示設定 = 黑屏前原樣(亮度、gamma),使用者**永遠不必手動重設**。
- crash / 被強制結束(黑屏中)後,下次啟動能精確還原。
- 預設模式對「設定不被改動」提供**絕對保證**。

**非目標(YAGNI)**
- 不做中間調光,只處理「全黑 ↔ 還原」。
- 不做 DDC↔CGDirectDisplayID 精確配對(DDC 亮度用逐 service round-trip)。
- 不做 DDC 亮度的快取/週期輪詢(先每次黑屏背景讀)。

## 3. 核心原則

**預設模式對外接螢幕只動 gamma(host 端覆蓋),完全不碰 DDC 硬體亮度。** 既然不去動 DDC,外接螢幕的亮度設定就不可能錯——不是「還原寫得準」,而是「根本沒改」。內建面板走 DisplayServices(讀寫快又準,可精確 capture+restore,無 DDC 的不可靠問題)。DDC 真‧關背光保留為可選模式。

遠端可視性不受影響:螢幕擷取讀的是 gamma 之前的 framebuffer,所以 gamma=0 時本機全黑、遠端仍看到原畫面(既有設計,維持不變)。

## 4. 兩種黑屏模式(選單切換,預設 = Gamma)

選單新增勾選項 **「真‧關背光 (DDC)」**,狀態存 UserDefaults,預設關。

### 模式 A — Gamma-only(預設)
- **blank**:外接螢幕套 gamma=0;內建面板走 DisplayServices(亮度 0,真‧關背光,讀寫快又準)。**不寫 DDC。**
- **restore**:gamma 逐台貼回快照表;內建寫回快照亮度。
- 外接螢幕硬體亮度(DDC)從頭到尾不碰 → 還原必定 100% 正確。

### 模式 B — DDC 關背光(可選)
- **blank**:先套 gamma=0(瞬間黑、同時當 DDC 失敗的安全網)→ 背景對每個 DDC service **先讀回目前亮度(快照)再寫 0**(讀必在寫 0 前,故一定握有原值)。內建面板同模式 A 走 DisplayServices。
- **restore**:gamma 貼回 + 每個 service 寫回快照亮度 + 內建寫回亮度。
- 取捨(已知並接受):DDC 讀取慢(實測 ~6s,放背景不卡畫面);少數螢幕/轉接線回報亮度不準,還原可能有小誤差。

## 5. 存設定(記憶體 + 磁碟持久化)

黑屏前對「將被改動的東西」逐螢幕快照,**同時寫一份到磁碟**:

- 每台 display 的完整 gamma 表(`CGGetDisplayTransferByTable`,1024 點 ×RGB)。
- 模式 B:每個 DDC service 的 normalized 亮度。
- 內建面板的 DisplayServices 亮度。
- 一個 `blanked = true` 旗標 + 當時的模式。

持久化位置:`~/Library/Application Support/RemoteBlack/blank-state.plist`(Codable 結構,`PropertyListEncoder`)。檔案存在 ⇔ 「上次處於黑屏中」。

## 6. 還原流程

### 正常還原(session 結束 / 手動)
1. gamma:`CGSetDisplayTransferByTable` 把快照表逐台貼回。無快照才 fallback `CGDisplayRestoreColorSyncSettings()`。
2. 模式 B:逐 service 寫回快照亮度。
3. 內建:寫回 DisplayServices 亮度。
4. 刪除磁碟持久化檔(清 `blanked` 旗標)。

### Crash 還原(啟動時)
**啟動一律「先還原」**:
1. 讀磁碟持久化檔。若 `blanked = true`(代表黑屏中崩潰/被砍):依當時模式,把 gamma 表 / DDC 亮度 / 內建亮度精確貼回 → 刪檔。
2. 無檔 → 不動(保險可選做一次 `CGDisplayRestoreColorSyncSettings()` 當 fallback)。
3. 之後 `SessionMonitor` 首次 tick(~200ms–1.5s)若偵測到 session,才再自動黑屏。

> 註:即使啟動當下真的有 session,「先還原 → 偵測到再黑屏」仍安全,只會有極短暫的還原→重黑;這比「啟動卡在黑屏」安全得多。

### 穩定性論證
- gamma 殘留:啟動時靠持久化快照(或 fallback ColorSync reset)必定救回。
- 模式 A:硬體亮度從未被碰 → 不管怎麼崩,亮度不可能錯。
- 模式 B:亮度寫 0 前已先讀回並持久化 → 啟動可補寫回,不會卡在背光全關。

## 7. 邊界處理

- 啟動還原時,display ID 可能因重開機/重接而改變:gamma 表只對目前 active 且 ID 對得上的 display 貼回;對不上則該台 fallback ColorSync reset。DDC 用 service 順序 best-effort 寫回。
- `performRestore` 既有的 `targets.isEmpty` early-return 要確保仍會清持久化檔(避免旗標殘留)。
- 顯示器熱插拔:沿用既有 `CGDisplayRegisterReconfigurationCallback` 重新探測 targets。

## 8. 改動範圍

- **`DisplayController.swift`**(主要):
  - 加 `BlankMode`(`.gammaOnly` / `.ddcBacklightOff`),從 UserDefaults 讀。
  - blank:模式 A 不寫 DDC;模式 B 背景讀回 DDC 亮度再寫 0。
  - restore:gamma 改為 replay 快照;寫回 DDC / DisplayServices 亮度。
  - 新增磁碟持久化(save/load/clear)與啟動還原入口。
  - 移除「單一全域 `savedNormalizedBrightness`、只讀 DisplayServices 第一台」的舊邏輯,改逐螢幕/逐 service 快照。
- **`AppDelegate.swift`**:啟動流程把現有的 `CGDisplayRestoreColorSyncSettings()` 換成「呼叫 DisplayController 的啟動還原(優先 replay 持久化快照)」。
- **`MenuBarController.swift`**:加「真‧關背光 (DDC)」勾選項與接線(getter/setter closure)。
- `Arm64DDC.swift`:沿用既有 read/write,不需大改(已有 `getBrightness`)。

## 9. 測試策略

- **單元/邏輯**:快照→還原 round-trip(模擬 gamma 表存取);持久化檔 save/load/clear。
- **實機(沿用本次 debug 的方法)**:
  - 模式 A:量測黑屏前後 gamma 表 + 外接亮度,確認還原後與黑屏前逐點相同、且 DDC 亮度全程未被寫。
  - crash 模擬:黑屏中 `kill -9`,重啟確認啟動自動精確還原(gamma 表比對)。
  - 模式 B:確認黑屏前讀回的亮度 == 還原後亮度;crash 後啟動補寫回。
  - session 連/斷/重連:沿用 `/tmp/rblack.log` 觀察 transition 與 blank/restore source。

## 10. 風險

- 模式 B 的 DDC 讀值誤差(已知、使用者接受;預設 A 不受影響)。
- gamma 表持久化檔約 12KB×螢幕數;可接受。
- 啟動還原與「啟動即有 session」之間的短暫還原→重黑閃爍(可接受)。
