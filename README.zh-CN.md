# TrashPeek

[English](README.md) | **简体中文** | [繁體中文](README.zh-TW.md)

一款 macOS 废纸篓管理器，能展示 macOS 自己拒绝展示的文件内容。

浏览、预览、还原、永久删除废纸篓里的任何内容——完全不经过 Finder 的快速查看（Quick Look）。

**下载：** 从[发布页面](https://github.com/TsuiChunghei/archive-peek/releases/latest)获取最新的 `.dmg`（或 `.zip`）——打开磁盘镜像，把 `TrashPeek` 拖进 `Applications`（应用程序）文件夹。

## 系统要求

- **macOS 12 或更高版本**（Monterey）。
- **完全磁盘访问权限**——唯一的硬性要求，见下文。
- 应用使用自签名的本地证书签名，而非 Apple Developer ID，因此 Gatekeeper 会将其视为身份不明的开发者：右键点击应用 → **打开** → **打开**，或执行
  `xattr -dr com.apple.quarantine /Applications/TrashPeek.app`。

## TrashPeek 为什么存在

在 **macOS 27.3** 上，Finder 拒绝对废纸篓中的项目使用快速查看（提示 `Preview not permitted`），尽管对同一个文件执行 `qlmanage -p` 是正常的，文件权限也没有问题。折腾 SIP、TCC 或 `com.apple.macl` 既解决不了问题，也不值得冒险。

TrashPeek 绕开了这个问题：它自己读取 `~/.Trash`（以及每个宗卷的 `.Trashes/<uid>`），用系统框架级的读取器渲染预览，因此系统快速查看通道坏掉也不会拖垮这个功能。

## 目录结构

```text
archive-peek/
├── TrashPeek/                    # 废纸篓管理器应用（SwiftUI，非沙箱）
├── Shared/ArchiveCore/           # 压缩包解析，纯 SwiftPM 包
├── Shared/TrashCore/             # 废纸篓扫描、放回元数据、文件操作
├── Scripts/generate-project.sh   # 从 project.yml 重新生成 .xcodeproj
├── project.yml                   # XcodeGen 配置——改这里，不要改 .xcodeproj
└── README.md
```

`ArchivePeek.xcodeproj` 是**生成产物**。请修改 `project.yml` 并运行 `Scripts/generate-project.sh`；直接编辑工程文件意味着下次重新生成时改动会丢失。

Bundle ID 是 `com.archivepeek.TrashPeek`——如果你有自己的域名，可以在 `project.yml` 里改。

---

## 工作原理

### 唯一的硬性要求：完全磁盘访问权限

macOS 用 TCC 保护废纸篓。在本机实测：

```
stat ~/.Trash/.DS_Store   → 正常
ls   ~/.Trash             → Operation not permitted
```

任何沙箱设置都改变不了这一点——**任何**非系统程序要列出废纸篓内容都需要完全磁盘访问权限。因此 TrashPeek 刻意**不做沙箱化**（完全没有 entitlements 文件）。授权一次即可：

**系统设置 → 隐私与安全性 → 完全磁盘访问权限 → 启用 TrashPeek**，然后退出并重新打开应用。在授权之前，应用会显示一个专门解释此事的页面，而不是一个空列表。

> 签名：TrashPeek 使用**稳定的本地证书**签名，而非 ad-hoc 签名。ad-hoc 签名的指定要求（designated requirement）就是 `cdhash H"..."` 本身，所以每次重新构建都会产生全新身份，macOS 会丢弃已授予的完全磁盘访问权限。使用证书后，指定要求变成
> `identifier "com.archivepeek.TrashPeek" and certificate root = H"..."`，可以在重新构建后保留。用 `Scripts/setup-signing-cert.sh` 创建一次证书，之后授权就能一直有效。

### 功能一览

- **列表就是主内容**：列表占据窗口的标题栏和工具栏，预览是旁边的辅助面板。刻意**不用** `NavigationSplitView` 侧边栏——侧边栏会把标题和工具栏一并带走，列表反而像个附属品，空预览面板却顶着窗口的名字。
- **位置**：主目录废纸篓，加上每个已挂载宗卷的 `.Trashes/<uid>`。没有侧边栏——多个废纸篓文件夹是工具栏里的一个菜单，且只在不止一个时才出现，因为大多数机器只有一个废纸篓文件夹，一个永远只能显示"主目录废纸篓"的按钮是噪音。
- **废纸篓按其真实的文件夹结构展示**：废纸篓文件夹的顶层，其中每个文件夹都可**就地展开**——名称列的展开三角揭示内部内容，逐级缩进，不限深度。这是废纸篓文件夹在磁盘上实际的结构（被丢弃的文件夹保留其内部目录树），**不是**按"放回"记录重建的层级：macOS 把删除的文件平铺放进废纸篓根目录，另行记录它来自哪里。规则在 `TrashCore` 的 `TrashTree` 中实现并有单元测试，所有视图都使用这棵树——不存在一个平铺的全部文件列表。
- **工具栏下方的筛选条**：显示哪一*类*文件是筛选条件，不是位置，所以它有自己的独立一行。每个类别都带图标*和*名称，因为仅凭图标分不清 PDF 页面和文本页面。**目录**就是整个废纸篓的真实树形结构；选择某个类别只是收窄这棵树*内部*列出的内容——文件夹保留（它们是文件的组织方式），其他类别的文件隐去。
- **没有平铺的全部列表**：树是列表唯一的形态，所以"废纸篓里的所有图片"是在这些图片所在的文件夹里回答的，而不是一条没有层级的长列表。只装文件的文件夹仍然是可以展开的文件夹——那些文件正是展开它的意义。每一层文件夹都排在前面，如同文件浏览器的惯例；文件夹内部的内容在展开该文件夹时才读取，而不是一开始就遍历整个废纸篓。规则在 `TrashCore` 的 `TrashTree` 中实现并有单元测试。
- **按文件夹或按类别，二选一**：这是查看废纸篓的两种方式。选文件夹就显示那个文件夹；选类别就显示*每个*废纸篓文件夹中的该类文件。选择文件夹会离开按类别的视图。
- **应用打开即是结构视图**：废纸篓自己的文件夹，按磁盘上的样子呈现，里面的文件夹一键可达。图标视图和分栏视图在工具栏里，但窗口打开时不是它们——打开的是结构视图，因为这才是废纸篓浏览器的本职。因此视图模式不会在多次启动之间记忆。
- **不依赖快速查看的预览**：
  | 类别 | 读取器 |
  |---|---|
  | 图片 | ImageIO，降采样（6000 万像素的照片绝不会按原尺寸栅格化） |
  | PDF | PDFKit |
  | 视频 / 音频 | AVKit |
  | 文本 | UTF-8 开头部分，上限 512 KB |
  | 压缩包 | `ArchiveCore`（zip / tar / gz / bz2 / xz / 7z） |
  | 文件夹 | 子项列表加实测大小 |
  | 应用程序 | bundle 自己的图标加 `Info.plist`（标识符、版本） |
  | 其他一切 | `QLPreviewView`——唯一用到快速查看的地方 |
- **还原**：macOS 记录了原始路径时一键还原，否则弹出文件夹选择器。**绝不**覆盖已存在的文件——文件名会做去重（`photo.jpg` → `photo 2.jpg`）。
- **删除**：单选或多选，一律经过明确说明"删除不可恢复"的确认对话框。刻意没有"清倒废纸篓"：每次删除都始于明确的选区，任何误点都不可能清空整个废纸篓文件夹。
- 搜索，以及上文所述的类型筛选。排序像 Finder 的列表视图：固定在列表上方的可点击列头（名称 / 扩展名 / 大小 / 创建日期 / 修改日期 / 删除日期 / 原始位置）——点击排序，再点反转。每个日期列各自排序；创建和修改与删除一样默认最新在前。扩展名按后缀字母排序，相同后缀聚在一起，而不是笼统归入某个大类。图标视图中同样的选择在右键"排序方式"菜单里。
- **列宽与可见性**：每一列都可以拖动右缘分隔线调整宽度，就像 Finder 的列表视图——空间来自右侧的列，最后一列伸展占据窗口边缘的剩余空间。右键点击列头打开菜单选择显示哪些列（工具栏"列"里是同一份清单），"重置列"恢复默认。列宽和可见列集合在多次启动之间记忆。规则在 `TrashCore` 的 `ColumnLayout` 中实现并有单元测试；窗口变窄时按比例压缩各列，窄窗口也不会把最后一列截掉。
- **并非所有列都默认勾选**：名称、扩展名、大小、修改日期、删除日期默认显示，创建日期和原始位置默认不勾选——创建日期是 macOS 经常给不出的那一列，原始位置则已在详情面板写明。两者在列头菜单里一键可开。
- **复选框，如同 Windows 资源管理器的"项目复选框"**：每行图标前有一个复选框。悬停（或选中）该行时才现身，未触碰的列表看起来和以前一模一样；勾选即把该行加入选区，**不会清掉已勾选的行**——这是普通点击做不到的。Shift 点击复选框会勾上从上次勾选处起的整段。列头的复选框勾上屏内所有行或全部清空；显示横杠表示"部分勾选"。勾选*就是*选区——预览面板、删除、Command 点击读的都是同一个集合——所以图标视图和分栏视图第一列带同样的复选框。规则在 `TrashCore` 的 `CheckedSelection` 中实现并有单元测试。工具栏的**复选框**按钮可关掉这一列，且会记忆。
- **行密度**：工具栏**密度**菜单下的**紧凑 / 标准 / 宽松**决定行的松紧——列表中的图标大小、每行上下的留白和文字大小，以及图标视图的缩略图大小和间距。选择在多次启动之间记忆。
- **原始位置**："它来自哪里"这一列，如同 Windows 的回收站。macOS 只为经 Finder 丢弃的项目记录它（废纸篓文件夹 `.DS_Store` 里的放回记录）；用 `rm` 或其他工具删除的一律显示 `—`。详情面板会解释属于哪种情况，"在 Finder 中显示"按钮会在记录的文件夹仍存在时打开它。
- 顶层图标按颜色区分：文件夹蓝色，主要媒体类别固定颜色，其余每个后缀由后缀本身派生一个稳定颜色。文件夹内部的行不显示图标——缩进和展开箭头承载层级，避免左缘一列图标让树看起来是平的。文件夹在扩展名列没有条目。
- **应用程序不是文件夹**：名为 `*.app` 且带有 bundle 的目录是独立类别。它在扩展名列保留 `app` 后缀，显示 bundle 自己的图标（从 `Contents/Resources` 读取，而非系统图标缓存），详情面板读取其 `Info.plist`——标识符、版本、最低系统。恰好叫 `Backup.app` 的普通文件夹仍然是文件夹：光有后缀说明不了什么，bundle 必须真的在。
- **多选瀑布流**：选中多个项目时，详情面板换成错落排布的小预览卡片流，一批照片可以一眼看全。图片卡片占 3 轨，文档卡片占 4 轨（约 1.35 倍宽，因为文本/PDF 需要更多空间）；每张卡片落在最低的轨道段上，竖幅照片会产生真实的错落感。卡片使用低成本的后台快照（ImageIO 缩略图、PDF 首页、文本开头、压缩包/文件夹名称），而不是每张卡片各配一个重型预览引擎；点击卡片打开完整的单项预览。上限 24 张。

### 原始路径从哪里来

macOS 没有公开的"放回"API。原始位置只存在于废纸篓文件夹的 `.DS_Store` 里，每个项目对应两条未公开文档的 B-tree 记录：`ptbN`（原始名称）和 `ptbL`（原始目录，以 APFS firmlink 形式 `System/Volumes/Data/…` 存储）。`TrashCore` 直接解析该容器——带边界检查、防环、永不抛异常——并把 firmlink 前缀规范化回可见路径。

许多项目本来就没有记录（`rm` 和非 Finder 的删除从不写入），所以缺失原始路径是正常现象，不是错误。

已用本机真实的 Finder 写入的 `.DS_Store` 验证：从一个 55 KB 的多节点存储中解码出 160 条记录，包含一条真实的放回条目。

### 构建与安装

```bash
# 从 project.yml 重新生成 Xcode 工程（需要 XcodeGen）
Scripts/generate-project.sh

# 打开 ArchivePeek.xcodeproj，选 TrashPeek scheme，⌘R
xcodebuild -project ArchivePeek.xcodeproj -scheme TrashPeek \
  -configuration Release -derivedDataPath ./.build-trash-release build

cp -R .build-trash-release/Build/Products/Release/TrashPeek.app /Applications/
open /Applications/TrashPeek.app
```

### 核心包（`Shared/TrashCore`）

独立的 SwiftPM 包，附带验证用命令行工具：

```bash
cd Shared/TrashCore
swift build && swift test
.build/debug/trashpeek list ~/some/folder      # 把任意文件夹当废纸篓扫描
.build/debug/trashpeek dsstore ~/.Trash/.DS_Store --all
.build/debug/trashpeek classify ~/file.bin
.build/debug/trashpeek probe                   # 本进程能否读取真实废纸篓？
```

`list`、`dsstore`、`classify`、`measure` 和 `probe` 都是只读的。

### 已知限制

- 完全磁盘访问授权现在能在重新构建后保留（证书签名，见上文）——但每台机器仍需授权一次，且从钥匙串中删除证书会使授权再次失效。
- 还原到原始位置会**创建缺失的父文件夹**；如果不想要这个行为，请改为还原到选定的文件夹。
- 删除日期取 `addedToDirectoryDate`——macOS 不存储明确的删除时间戳，这是最接近的公开值。
- `.DS_Store` 和 `.localized` 被视为 Finder 的记账文件：列表隐藏它们，文件夹大小和文件数不计入，只含这些文件的文件夹按空文件夹处理（没有展开三角）。
- 7Z 可列出（`SevenZipContainer`）。RAR 会被识别为压缩包，但 `ArchiveCore` 如实报告不支持，而不是假装能列——SWCompression 不带 RAR 读取器。

---

## 压缩包核心（`Shared/ArchiveCore`）

为 TrashPeek 预览废纸篓中的压缩包提供支持。（仓库里曾有第二个应用——基于同一核心的 Finder 快速查看扩展，位于 `ArchivePeek/` 和 `ArchivePeekExtension/`；现已从仓库移除。）

独立的 SwiftPM 包，只需 Command Line Tools 即可构建：

```bash
cd Shared/ArchiveCore
swift build && swift test
.build/debug/apeek ~/Downloads/some.zip
.build/debug/apeek --limit 200 --flat big-archive.tar.gz
.build/debug/apeek cat some.zip notes.txt          # 从压缩包读出一个文件
.build/debug/apeek cat --raw some.zip inner.zip > inner.zip
```

- **格式**：ZIP、TAR、GZIP、BZIP2、XZ，以及 `.tar.gz` / `.tar.bz2` / `.tar.xz`。7Z 和 RAR 会被识别并如实报告为不支持，而不是当作损坏。
- **两级探测**：先读魔数（512 字节），扩展名只作后备。`.gz` 先解压再重新嗅探，以区分 TAR 和单文件。
- **嵌套压缩包**：包中之包按字节识别而非文件名，因此可以逐层打开——ZIP 里的 ZIP 显示自己的清单，*其中*的文件也能继续打开。
- **列表只读元数据**：展示压缩包内容不解压任何东西。文件用内存映射，不读进内存。
- **一次一个成员**：包内文件只在被选中时才解包，且只解那一个——ZIP 逐条目解压（为此解析中央目录），TAR 直接从 512 字节头读取。在 2 GB 的压缩包里打开一个小文本文件，开销是那个文本文件的大小，而不是压缩包的大小。7Z 是固实压缩，只能整体解码，因此一次性读取，超过 256 MB 拒绝。
- **资源保护**（`InspectOptions`）：5,000 条目 / 2 GB 压缩包 / 512 MB 解压总量 / 64 MB 单成员。越界产生类型化错误，而不是进程被杀。
- **类型化失败**，对应各预览状态：`.inaccessible`、`.unsupportedFormat`、`.unknownFormat`、`.tooLarge`、`.corrupt`、`.encrypted`。
- **AppleDouble 过滤**：macOS 的 `tar` 会塞入 `._foo` 伴随文件；默认隐藏并报告数量。

已用 `zip`、`tar`、`gzip`、`bzip2` 生成的真实文件验证：ZIP 和 TAR.GZ / TAR.BZ2 的树正确，裸 `.gz` 显示单条目，截断包、加密包、非压缩包和缺失文件都有清晰的提示。

## 环境说明

- 需要 **macOS 12+**。门槛曾是 14，因为 SWCompression 4.9 把自身门槛抬到了 macOS 14；依赖现固定在 `4.0.0..<4.9.0`（解析到 4.8.7，其自身门槛为 macOS 10.13），应用编写时避开了 13/14 独有 API——用 `ObservableObject` 而非 `@Observable`，手绘空状态而非 `ContentUnavailableView`，`VStack` 而非 `Grid`。基于 Xcode 27 构建。
- 在 macOS 12 上列表行保留系统自带的分隔线（`listRowSeparator` 需要 macOS 13+）。
- SWCompression 是纯 Swift、无 C 依赖——选它而非 `libarchive`，后者的头文件在当前 macOS SDK 中不保证存在。
- `swift test` 在 Xcode 下运行两套测试；需要 Xcode 的 XCTest / swift-testing 宏插件，Command Line Tools 不带。
- 部署目标、Bundle ID 和签名都在 `project.yml` 中。