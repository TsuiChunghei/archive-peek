# TrashPeek

[English](README.md) | [简体中文](README.zh-CN.md) | **繁體中文**

一款 macOS 垃圾桶管理器，能顯示 macOS 自己拒絕顯示的檔案內容。

瀏覽、預覽、還原、永久刪除垃圾桶裡的任何內容——完全不經過 Finder 的快速查看（Quick Look）。

**下載：** 從[發布頁面](https://github.com/TsuiChunghei/archive-peek/releases/latest)取得最新的 `.dmg`（或 `.zip`）——打開磁碟映像檔，把 `TrashPeek` 拖進 `Applications`（應用程式）資料夾。

## 系統需求

- **macOS 12 或更新版本**（Monterey）。
- **完全磁碟取用權限**——唯一的硬性需求，見下文。
- 應用程式使用自簽的本地憑證簽署，而非 Apple Developer ID，因此 Gatekeeper 會將其視為身分不明的開發者：右鍵點擊應用程式 → **打開** → **打開**，或執行
  `xattr -dr com.apple.quarantine /Applications/TrashPeek.app`。

## TrashPeek 為什麼存在

在 **macOS 27.3** 上，Finder 拒絕對垃圾桶中的項目使用快速查看（提示 `Preview not permitted`），儘管對同一個檔案執行 `qlmanage -p` 是正常的，檔案權限也沒有問題。折騰 SIP、TCC 或 `com.apple.macl` 既解決不了問題，也不值得冒險。

TrashPeek 繞開了這個問題：它自己讀取 `~/.Trash`（以及每個卷宗的 `.Trashes/<uid>`），用系統框架級的讀取器繪製預覽，因此系統快速查看通道壞掉也不會拖垮這個功能。

## 目錄結構

```text
archive-peek/
├── TrashPeek/                    # 垃圾桶管理器應用程式（SwiftUI，非沙箱）
├── Shared/ArchiveCore/           # 壓縮檔解析，純 SwiftPM 套件
├── Shared/TrashCore/             # 垃圾桶掃描、放回中繼資料、檔案操作
├── Scripts/generate-project.sh   # 從 project.yml 重新產生 .xcodeproj
├── project.yml                   # XcodeGen 設定——改這裡，不要改 .xcodeproj
└── README.md
```

`ArchivePeek.xcodeproj` 是**產生的產物**。請修改 `project.yml` 並執行 `Scripts/generate-project.sh`；直接編輯專案檔意味著下次重新產生時變更會遺失。

Bundle ID 是 `com.archivepeek.TrashPeek`——如果你有自己的網域，可以在 `project.yml` 裡改。

---

## 運作原理

### 唯一的硬性需求：完全磁碟取用權限

macOS 用 TCC 保護垃圾桶。在本機實測：

```
stat ~/.Trash/.DS_Store   → 正常
ls   ~/.Trash             → Operation not permitted
```

任何沙箱設定都改變不了這一點——**任何**非系統程式要列出垃圾桶內容都需要完全磁碟取用權限。因此 TrashPeek 刻意**不做沙箱化**（完全沒有 entitlements 檔案）。授權一次即可：

**系統設定 → 隱私權與安全性 → 完全磁碟取用 → 啟用 TrashPeek**，然後結束並重新打開應用程式。在授權之前，應用程式會顯示一個專門解釋此事的頁面，而不是一個空清單。

> 簽署：TrashPeek 使用**穩定的本地憑證**簽署，而非 ad-hoc 簽署。ad-hoc 簽署的指定要求（designated requirement）就是 `cdhash H"..."` 本身，所以每次重新建置都會產生全新身分，macOS 會丟棄已授予的完全磁碟取用權限。使用憑證後，指定要求變成
> `identifier "com.archivepeek.TrashPeek" and certificate root = H"..."`，可以在重新建置後保留。用 `Scripts/setup-signing-cert.sh` 建立一次憑證，之後授權就能一直有效。

### 功能一覽

- **列表就是主內容**：列表佔據視窗的標題列和工具列，預覽是旁邊的輔助面板。刻意**不用** `NavigationSplitView` 側邊欄——側邊欄會把標題和工具列一併帶走，列表反而像個附屬品，空預覽面板卻頂著視窗的名字。
- **位置**：主目錄垃圾桶，加上每個已掛載卷宗的 `.Trashes/<uid>`。沒有側邊欄——多個垃圾桶資料夾是工具列裡的一個選單，且只在不只一個時才出現，因為大多數機器只有一個垃圾桶資料夾，一個永遠只能顯示「主目錄垃圾桶」的按鈕是噪音。
- **垃圾桶按其真實的資料夾結構呈現**：垃圾桶資料夾的頂層，其中每個資料夾都可**就地展開**——名稱欄的展開三角揭示內部內容，逐層縮排，不限深度。這是垃圾桶資料夾在磁碟上實際的結構（被丟棄的資料夾保留其內部目錄樹），**不是**按「放回」記錄重建的層級：macOS 把刪除的檔案平鋪放進垃圾桶根目錄，另行記錄它來自哪裡。規則在 `TrashCore` 的 `TrashTree` 中實作並有單元測試，所有檢視都使用這棵樹——不存在一個平鋪的全部檔案列表。
- **工具列下方的篩選列**：顯示哪一*類*檔案是篩選條件，不是位置，所以它有自己的獨立一行。每個類別都帶圖示*和*名稱，因為僅憑圖示分不清 PDF 頁面和文字頁面。**目錄**就是整個垃圾桶的真實樹狀結構；選擇某個類別只是收窄這棵樹*內部*列出的內容——資料夾保留（它們是檔案的組織方式），其他類別的檔案隱去。
- **沒有平鋪的全部列表**：樹是列表唯一的形態，所以「垃圾桶裡的所有圖片」是在這些圖片所在的資料夾裡回答的，而不是一條沒有層級的長列表。只裝檔案的資料夾仍然是可以展開的資料夾——那些檔案正是展開它的意義。每一層資料夾都排在前面，如同檔案瀏覽器的慣例；資料夾內部的內容在展開該資料夾時才讀取，而不是一開始就遍歷整個垃圾桶。規則在 `TrashCore` 的 `TrashTree` 中實作並有單元測試。
- **按資料夾或按類別，二選一**：這是查看垃圾桶的兩種方式。選資料夾就顯示那個資料夾；選類別就顯示*每個*垃圾桶資料夾中的該類檔案。選擇資料夾會離開按類別的檢視。
- **應用程式打開即是結構檢視**：垃圾桶自己的資料夾，按磁碟上的樣子呈現，裡面的資料夾一鍵可達。圖像檢視和分欄檢視在工具列裡，但視窗打開時不是它們——打開的是結構檢視，因為這才是垃圾桶瀏覽器的本職。因此檢視模式不會在多次啟動之間記憶。
- **不依賴快速查看的預覽**：
  | 類別 | 讀取器 |
  |---|---|
  | 圖片 | ImageIO，降取樣（6000 萬畫素的照片絕不會按原尺寸點陣化） |
  | PDF | PDFKit |
  | 影片 / 音訊 | AVKit |
  | 文字 | UTF-8 開頭部分，上限 512 KB |
  | 壓縮檔 | `ArchiveCore`（zip / tar / gz / bz2 / xz / 7z） |
  | 資料夾 | 子項列表加實測大小 |
  | 應用程式 | bundle 自己的圖示加 `Info.plist`（識別碼、版本） |
  | 其他一切 | `QLPreviewView`——唯一用到快速查看的地方 |
- **還原**：macOS 記錄了原始路徑時一鍵還原，否則彈出資料夾選擇器。**絕不**覆蓋已存在的檔案——檔名會做去重（`photo.jpg` → `photo 2.jpg`）。
- **刪除**：單選或多選，一律經過明確說明「刪除不可恢復」的確認對話框。刻意沒有「清空垃圾桶」：每次刪除都始於明確的選取範圍，任何誤點都不可能清空整個垃圾桶資料夾。
- 搜尋，以及上文所述的類型篩選。排序像 Finder 的列表檢視：固定在列表上方的可點擊欄位標題（名稱 / 副檔名 / 大小 / 製作日期 / 修改日期 / 刪除日期 / 原始位置）——點擊排序，再點反轉。每個日期欄各自排序；製作和修改與刪除一樣預設最新在前。副檔名按後綴字母排序，相同後綴聚在一起，而不是籠統歸入某個大類。圖像檢視中同樣的選擇在右鍵「排序方式」選單裡。
- **欄寬與可見性**：每一欄都可以拖動右緣分隔線調整寬度，就像 Finder 的列表檢視——空間來自右側的欄，最後一欄伸展佔據視窗邊緣的剩餘空間。右鍵點擊欄位標題打開選單選擇顯示哪些欄（工具列「欄位」裡是同一份清單），「重置欄位」恢復預設。欄寬和可見欄集合在多次啟動之間記憶。規則在 `TrashCore` 的 `ColumnLayout` 中實作並有單元測試；視窗變窄時按比例壓縮各欄，窄視窗也不會把最後一欄截掉。
- **並非所有欄位都預設勾選**：名稱、副檔名、大小、修改日期、刪除日期預設顯示，製作日期和原始位置預設不勾選——製作日期是 macOS 經常給不出的那一欄，原始位置則已在詳情面板寫明。兩者在欄位標題選單裡一鍵可開。
- **核取方塊，如同 Windows 檔案總管的「項目核取方塊」**：每行圖示前有一個核取方塊。游標停留（或選取）該行時才現身，未觸碰的列表看起來和以前一模一樣；勾選即把該行加入選取範圍，**不會清掉已勾選的行**——這是普通點擊做不到的。Shift 點擊核取方塊會勾上從上次勾選處起的整段。欄位標題的核取方塊勾上畫面內所有行或全部清空；顯示橫槓表示「部分勾選」。勾選*就是*選取範圍——預覽面板、刪除、Command 點擊讀的都是同一個集合——所以圖像檢視和分欄檢視第一欄帶同樣的核取方塊。規則在 `TrashCore` 的 `CheckedSelection` 中實作並有單元測試。工具列的**核取方塊**按鈕可關掉這一欄，且會記憶。
- **行密度**：工具列**密度**選單下的**緊湊 / 標準 / 寬鬆**決定行的鬆緊——列表中的圖示大小、每行上下的留白和文字大小，以及圖像檢視的縮圖大小和間距。選擇在多次啟動之間記憶。
- **原始位置**：「它來自哪裡」這一欄，如同 Windows 的資源回收筒。macOS 只為經 Finder 丟棄的項目記錄它（垃圾桶資料夾 `.DS_Store` 裡的放回記錄）；用 `rm` 或其他工具刪除的一律顯示 `—`。詳情面板會解釋屬於哪種情況，「在 Finder 中顯示」按鈕會在記錄的資料夾仍存在時打開它。
- 頂層圖示按顏色區分：資料夾藍色，主要媒體類別固定顏色，其餘每個後綴由後綴本身衍生一個穩定顏色。資料夾內部的行不顯示圖示——縮排和展開箭頭承載層級，避免左緣一列圖示讓樹看起來是平的。資料夾在副檔名欄沒有條目。
- **應用程式不是資料夾**：名為 `*.app` 且帶有 bundle 的目錄是獨立類別。它在副檔名欄保留 `app` 後綴，顯示 bundle 自己的圖示（從 `Contents/Resources` 讀取，而非系統圖示快取），詳情面板讀取其 `Info.plist`——識別碼、版本、最低系統。恰好叫 `Backup.app` 的普通資料夾仍然是資料夾：光有後綴說明不了什麼，bundle 必須真的在。
- **多選瀑布流**：選取多個項目時，詳情面板換成錯落排布的小預覽卡片流，一批照片可以一眼看全。圖片卡片佔 3 軌，文件卡片佔 4 軌（約 1.35 倍寬，因為文字/PDF 需要更多空間）；每張卡片落在最低的軌道段上，直幅照片會產生真實的錯落感。卡片使用低成本的背景快照（ImageIO 縮圖、PDF 首頁、文字開頭、壓縮檔/資料夾名稱），而不是每張卡片各配一個重型預覽引擎；點擊卡片打開完整的單項預覽。上限 24 張。

### 原始路徑從哪裡來

macOS 沒有公開的「放回」API。原始位置只存在於垃圾桶資料夾的 `.DS_Store` 裡，每個項目對應兩條未公開文件的 B-tree 記錄：`ptbN`（原始名稱）和 `ptbL`（原始目錄，以 APFS firmlink 形式 `System/Volumes/Data/…` 儲存）。`TrashCore` 直接解析該容器——帶邊界檢查、防環、永不拋出例外——並把 firmlink 前綴正規化回可見路徑。

許多項目本來就沒有記錄（`rm` 和非 Finder 的刪除從不寫入），所以缺失原始路徑是正常現象，不是錯誤。

已用本機真實的 Finder 寫入的 `.DS_Store` 驗證：從一個 55 KB 的多節點儲存中解碼出 160 條記錄，包含一條真實的放回條目。

### 建置與安裝

```bash
# 從 project.yml 重新產生 Xcode 專案（需要 XcodeGen）
Scripts/generate-project.sh

# 打開 ArchivePeek.xcodeproj，選 TrashPeek scheme，⌘R
xcodebuild -project ArchivePeek.xcodeproj -scheme TrashPeek \
  -configuration Release -derivedDataPath ./.build-trash-release build

cp -R .build-trash-release/Build/Products/Release/TrashPeek.app /Applications/
open /Applications/TrashPeek.app
```

### 核心套件（`Shared/TrashCore`）

獨立的 SwiftPM 套件，附帶驗證用命令列工具：

```bash
cd Shared/TrashCore
swift build && swift test
.build/debug/trashpeek list ~/some/folder      # 把任意資料夾當垃圾桶掃描
.build/debug/trashpeek dsstore ~/.Trash/.DS_Store --all
.build/debug/trashpeek classify ~/file.bin
.build/debug/trashpeek probe                   # 本程序能否讀取真實垃圾桶？
```

`list`、`dsstore`、`classify`、`measure` 和 `probe` 都是唯讀的。

### 已知限制

- 完全磁碟取用授權現在能在重新建置後保留（憑證簽署，見上文）——但每台機器仍需授權一次，且從鑰匙圈中刪除憑證會使授權再次失效。
- 還原到原始位置會**建立缺少的父資料夾**；如果不想要這個行為，請改為還原到選定的資料夾。
- 刪除日期取 `addedToDirectoryDate`——macOS 不儲存明確的刪除時間戳記，這是最接近的公開值。
- `.DS_Store` 和 `.localized` 被視為 Finder 的記帳檔案：列表隱藏它們，資料夾大小和檔案數不計入，只含這些檔案的資料夾按空資料夾處理（沒有展開三角）。
- 7Z 可列出（`SevenZipContainer`）。RAR 會被識別為壓縮檔，但 `ArchiveCore` 如實報告不支援，而不是假裝能列——SWCompression 不帶 RAR 讀取器。

---

## 壓縮檔核心（`Shared/ArchiveCore`）

為 TrashPeek 預覽垃圾桶中的壓縮檔提供支援。（倉庫裡曾有第二個應用程式——基於同一核心的 Finder 快速查看延伸功能，位於 `ArchivePeek/` 和 `ArchivePeekExtension/`；現已從倉庫移除。）

獨立的 SwiftPM 套件，只需 Command Line Tools 即可建置：

```bash
cd Shared/ArchiveCore
swift build && swift test
.build/debug/apeek ~/Downloads/some.zip
.build/debug/apeek --limit 200 --flat big-archive.tar.gz
.build/debug/apeek cat some.zip notes.txt          # 從壓縮檔讀出一個檔案
.build/debug/apeek cat --raw some.zip inner.zip > inner.zip
```

- **格式**：ZIP、TAR、GZIP、BZIP2、XZ，以及 `.tar.gz` / `.tar.bz2` / `.tar.xz`。7Z 和 RAR 會被識別並如實報告為不支援，而不是當作損毀。
- **兩級探測**：先讀魔數（512 位元組），副檔名只作後備。`.gz` 先解壓縮再重新嗅探，以區分 TAR 和單檔。
- **巢狀壓縮檔**：包中之包按位元組識別而非檔名，因此可以逐層打開——ZIP 裡的 ZIP 顯示自己的清單，*其中*的檔案也能繼續打開。
- **列表只讀中繼資料**：呈現壓縮檔內容不解壓任何東西。檔案用記憶體映射，不讀進記憶體。
- **一次一個成員**：包內檔案只在被選取時才解包，且只解那一個——ZIP 逐條目解壓（為此解析中央目錄），TAR 直接從 512 位元組標頭讀取。在 2 GB 的壓縮檔裡打開一個小文字檔，開銷是那個文字檔的大小，而不是壓縮檔的大小。7Z 是固實壓縮，只能整體解碼，因此一次性讀取，超過 256 MB 拒絕。
- **資源保護**（`InspectOptions`）：5,000 條目 / 2 GB 壓縮檔 / 512 MB 解壓總量 / 64 MB 單成員。越界產生型別化錯誤，而不是程序被終止。
- **型別化失敗**，對應各預覽狀態：`.inaccessible`、`.unsupportedFormat`、`.unknownFormat`、`.tooLarge`、`.corrupt`、`.encrypted`。
- **AppleDouble 過濾**：macOS 的 `tar` 會塞入 `._foo` 伴隨檔案；預設隱藏並報告數量。

已用 `zip`、`tar`、`gzip`、`bzip2` 產生的真實檔案驗證：ZIP 和 TAR.GZ / TAR.BZ2 的樹正確，裸 `.gz` 顯示單條目，截斷包、加密包、非壓縮檔和遺失檔案都有清晰的提示。

## 環境說明

- 需要 **macOS 12+**。門檻曾是 14，因為 SWCompression 4.9 把自身門檻抬到了 macOS 14；相依套件現固定在 `4.0.0..<4.9.0`（解析到 4.8.7，其自身門檻為 macOS 10.13），應用程式編寫時避開了 13/14 獨有 API——用 `ObservableObject` 而非 `@Observable`，手繪空狀態而非 `ContentUnavailableView`，`VStack` 而非 `Grid`。基於 Xcode 27 建置。
- 在 macOS 12 上列表行保留系統自帶的分隔線（`listRowSeparator` 需要 macOS 13+）。
- SWCompression 是純 Swift、無 C 相依——選它而非 `libarchive`，後者的標頭檔在當前 macOS SDK 中不保證存在。
- `swift test` 在 Xcode 下執行兩套測試；需要 Xcode 的 XCTest / swift-testing 巨集外掛，Command Line Tools 不帶。
- 部署目標、Bundle ID 和簽署都在 `project.yml` 中。