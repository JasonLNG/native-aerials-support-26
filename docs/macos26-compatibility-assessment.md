# Native Aerials — macOS 26 整体排查与兼容性评估文档

- **评估日期**：2026-11-26
- **评估目标**：全量排查 `native-aerials` 项目在 **macOS 26** 与本地 **Xcode 26** 下的构建、测试、API 与系统运行时兼容性，定位所有不兼容点并给出可落地的 macOS 26 兼容改造方案。
- **实测验证环境**：
  - **操作系统**：macOS `26.7.3`（Build `25G342`，Darwin `25.6.0`，架构 `x86_64`）
  - **开发工具**：Xcode `26.6`（Build `17F113`），macOS SDK `26.5`（`macosx26.5`），Swift `6.3.3`
  - **系统壁纸组件版本**：`WallpaperMac-245.6`（`WallpaperAerialsExtension.appex`、`WallpaperAgent.app`、`WallpaperAerialAssets.framework`）

---

## 1. 评估结论总览

| 评估维度 | 当前状态 | 结论摘要 |
| --- | --- | --- |
| **Xcode 工程打开与编译构建** | ✅ **已兼容（已落地验证）** | 已将 `project.pbxproj` 与 scheme 调整为 `objectVersion = 77`、`MACOSX_DEPLOYMENT_TARGET = 26.0`、移除 `validationLevel = 1`；本地 Xcode 26.6 零警告零报错编译 Debug / Release 及 `x86_64 + arm64` 通用包 |
| **Swift / SwiftUI / AppKit / 系统框架 API** | ✅ **完全兼容** | 全量 65 个 Swift 源文件及 `AppIcon.icon`（Liquid Glass）均无 macOS 27 专属编译期 API 依赖 |
| **自动化测试套件** | ✅ **150/150 全绿（0 跳过）** | 覆盖全部 140 项原生模式测试 + 1 项 macOS 26 真实系统目录校验 + 9 项新增太阳算法与 macOS 26 调度场景测试（含 GUI `WindowHarness` 流测试），零警告通过 |
| **核心业务：原生合并视频航拍跟随太阳自动切换** | ❌ **macOS 26 系统底层不支持** | 经本机实测二进制证实，macOS 26（`WallpaperMac-245.6`）的 `WallpaperAerialsExtension` **完全不包含** `AerialManifestLocalPathOverride`、`AerialManifestForceLocal`、`combineVariants` 和 `variant.solar` 机制，无法复用 macOS 27 的“打补丁 `entries.json`”原生方案 |
| **macOS 26 兼容方案落地状态** | ✅ **方案 B 已实施并通过验证** | 已落地“**双引擎策略**：macOS 27+ 走原生目录补丁（`.nativeCatalog`）+ macOS 26 走 NOAA 太阳高度计算与 LaunchAgent 定时切换 `Index.plist` 单视频（`.scheduledSwitch`）”，并在本机 macOS 26.7.3 上完成只读 `status` 与端到端 `--dry-run` 验证 |

---

## 2. 全项目逐层排查矩阵

以下排查覆盖全仓 63 个应用源码文件、33 个测试文件、4 个脚本、Xcode 工程配置以及本机 macOS 26.7.3 系统组件。

| # | 排查维度 | 涉及文件与位置 | macOS 27 原设计假设 | macOS 26.7.3 实测现状 | 兼容状态 | 优先级 |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | Xcode 工程与构建目标 | `Native Aerials.xcodeproj/project.pbxproj`<br>`Native Aerials.xcodeproj/xcshareddata/xcschemes/Native Aerials.xcscheme` | `objectVersion = 110`、`validationLevel = 1`、`MACOSX_DEPLOYMENT_TARGET = 27.0`、`LastUpgradeCheck = 2700` | Xcode 26.6 拒绝打开 `objectVersion = 110`，macOS 26 拒绝启动 `minos 27.0` 产物 | ✅ **已修复**（已改为 `77` / `26.0` / `2660` 并实测通过） | 已解决 |
| 2 | Swift / SwiftUI / AppKit / Icon API | `Native Aerials/App/*`<br>`Native Aerials/Window/*`<br>`Native Aerials/AppIcon.icon` | 使用 `@Observable`、`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`、`@concurrent`、`.sharedBackgroundVisibility`、`.windowBackgroundDragBehavior`、`SMAppService`、`.icon` | 全部属于 macOS 14–26 / Swift 6.2+ 已支持能力，在 `macosx26.5` SDK 下零警告编译通过 | ✅ 完全兼容 | 无 |
| 3 | **系统扩展太阳合并 Hook** | `System/SystemInfo.swift:15-21`<br>`Catalog/AerialPreferences.swift:4-6`<br>`Catalog/CatalogPatcher.swift:48,68` | `WallpaperAerialsExtension` 读取 `AerialManifestLocalPathOverride` 与 `AerialManifestForceLocal`，解析 `combineVariants: true` 与 `variant.solar.{altitude,azimuth}` | **4 个 Hook 字符串在 macOS 26 `WallpaperAerialsExtension` 与 `WallpaperAgent` 中全部缺失**；偏好仅存在 `AerialManifestURLOverride`，`AerialAsset` / `AerialAssetSubcategory` 无 `combineVariants` 与 `solar` 字段 | ❌ **核心阻断**（原生方案不可行） | **P0** |
| 4 | **内置目录 `entries.json` 与内置缩略图路径** | `System/Locations.swift:45-47,74-75,149-151`<br>`Engine/Installer.swift:76-82`<br>`Tests/Support/CatalogFixture.swift:7` | 内置目录及缩略图位于 `/System/Library/ExtensionKit/Extensions/WallpaperAerialsExtension.appex/Contents/Resources/` | 该目录仅有 `.lproj` 与 `.loctable`，**不存在 `entries.json` 和 `.png`**；macOS 26 实际路径为 `/System/Library/PrivateFrameworks/WallpaperAerialAssets.framework/Versions/A/Resources/entries.json`（含 152 项资产及对应 `.png` 缩略图） | ❌ **阻断启动检测**（`preflight()` 直接报错） | **P0** |
| 5 | **默认航拍资产、集合列表与下载目录校验** | `Catalog/AerialSets.swift:84-106`<br>`Engine/Installer.swift:103-106`<br>`System/Locations.swift:80,140-142`<br>`Window/PanelState.swift:49`<br>`Engine/Installer+Remove.swift:31,38`<br>`Engine/WallpaperSnapshot.swift:69` | 默认航拍为 Golden Gate Sunset（`4207734D-...`），默认视频 `/System/Library/Wallpapers/.default/Golden Gate.mov`；`downloadedCatalogInUse()` 要求下载的 `entries.json` 包含 Golden Gate ID；集合表含 Golden Gate + Tahoe | macOS 26 实测：<br>1. `entries.json` **仅有 Tahoe**（4 段视频 `TA_L_002`/`TA_L_001`/`TA_D_001`/`TA_D_002`，`preferredOrder` 为 `1/14/20/37`，满足 `morning < evening`），**无 Golden Gate**<br>2. 默认航拍为 **Tahoe Day**（`4C108785-A7BA-422E-9C79-B0129F1D5550`）<br>3. `/System/Library/Wallpapers/.default/` 只有 `DefaultAerial.heic` / `.jpg`，**无 `.mov`**<br>4. 因不含 Golden Gate，macOS 26 已下载目录（156 项）被 `downloadedCatalogInUse()` 恒定过滤为 `nil` | ❌ **逻辑不匹配**（Tahoe 被判 `unexpected-layout`，默认删除保护与 fallback 指向不存在的 Golden Gate） | **P1** |
| 6 | **视频缓存目录与缩略图缓存** | `System/Locations.swift:66,79,92,136-147` | `~/Library/Application Support/com.apple.wallpaper/aerials/{videos,thumbnails,manifest}/` | 本机实测路径与命名规则（`<assetID>.mov`、`<assetID>.png`）**完全一致**（已验证 Tahoe 4 个 `.mov` 与 `.png` 均在同路径） | ✅ 完全兼容 | 无 |
| 7 | **`Store/Index.plist` 读写与单视频切换** | `Catalog/WallpaperIndex.swift`<br>`Catalog/WallpaperStore.swift`<br>`Engine/Installer+Select.swift` | 顶层键 `AllSpacesAndDisplays` / `SystemDefault` / `Displays` / `Spaces`；`Provider = com.apple.wallpaper.choice.aerials`；`Configuration` 为 binary plist `{"assetID": "..."}`；`Shuffle = "$null"` | 实测本机 `Index.plist` 结构、字段名、二进制 plist 编码**完全一致**；`EncodedOptionValues.values` 在 macOS 26 中为空字典（无 `aerialVariant`，但现有逻辑安全兼容）。**单视频切换可直接工作**；但不能写入 `subcategoryID` | ✅ 单视频兼容<br>❌ 合并 ID 不可写入 | **P1**（需禁止写入合并 ID） |
| 8 | **壁纸进程名与重启机制** | `Engine/WallpaperProcesses.swift:23-58` | `WallpaperAgent`、`WallpaperAerialsExtension` | 实测本机运行进程名完全一致（`WallpaperAgent` 与 `WallpaperAerialsExtension`），`pgrep` / `killall` 机制有效 | ✅ 完全兼容 | 无 |
| 9 | **下载日志与选中态实时监控** | `Downloads/DownloadMonitor.swift:4`<br>`Downloads/DownloadLogParser.swift:31-111` | `log stream` 过滤 `WallpaperAerialsExtension` 的 `category == "download" OR category == "aerial-assets"`，匹配 `Completing download of: assetID(...)` | 实测 macOS 26 `WallpaperAerialsExtension` 中**无 `aerial-assets` 分类**（实际为 `assets`），且**无 `Completing download of: assetID(` 前缀**（实际为 `Completing download of: %s ... failed with error`）；其余下载进度、取消、完成、`Selected aerial ids did change:` 前缀均存在 | ⚠️ **部分失效**（下载开始/完成/失败/选中监听可能漏事件） | **P1** |
| 10 | **Spaces、时区、系统设置跳转、LaunchAgent** | `System/SystemInfo.swift:73-103`<br>`System/Locations.swift:48-49`<br>`Helper/*` | 读取 `com.apple.spaces`、`com.apple.timezone.auto.plist`；跳转 `com.apple.Wallpaper-Settings.extension` / `com.apple.Date-Time-Settings.extension`；`SMAppService` + `launchctl` + `FSEvents` | 实测全部扩展 Bundle ID、plist 路径与结构、LaunchAgent 与 FSEvents 在 macOS 26.7.3 上均存在且格式一致 | ✅ 完全兼容 | 无 |
| 11 | **测试套件系统目录用例** | `Tests/Engine/CatalogPatcherTests.swift:71-88` | 读取 `CatalogFixture.systemCatalog` 校验真实系统目录包含 `AerialSet.all` 且符合 schema | 当前在 macOS 26 上自动 skipped；若改指 macOS 26 路径，会因系统目录缺少 Golden Gate 导致第 76 行断言失败 | ⚠️ 需按系统目录实际包含集合做条件过滤 | **P2** |
| 12 | **可复现构建与验签脚本** | `scripts/release.sh:5-6`<br>`scripts/verify.sh:34` | `release.sh` 硬编码 `xcode_build=27A266a`、`team_id=L3W5ZXTBAF` 且要求 Git 仓库；`verify.sh` 写死 `-a arm64` | 在本地 Xcode `17F113` / 非 Git 目录 / Intel `x86_64` Mac 上无法直接运行 | ⚠️ 仅影响发布流水线，不影响 Xcode 本地开发 | **P2** |

---

## 3. 核心问题深度技术分析（为什么原生方案无法直接在 macOS 26 生效）

### 3.1 `Native Aerials` 在 macOS 27 上的工作原理

原项目非常精巧：它自身**不负责定时切壁纸**，而是利用 macOS 27 的 `WallpaperAerialsExtension` 新增能力：
1. 复制系统 `entries.json` 到 `~/Library/Application Support/com.apple.wallpaper/aerials/custom/entries.json`。
2. 仅给指定子分类写入 `combineVariants = true`，给 4 段视频写入 `variant.solar = {altitude, azimuth}`。
3. 在 `com.apple.wallpaper.aerial` 偏好中设置 `AerialManifestLocalPathOverride` 与 `AerialManifestForceLocal = true`。
4. 重启 `WallpaperAgent` 和 `WallpaperAerialsExtension` 后，系统自己把 4 段视频聚合成 1 个带 `Automatic` 选项的动态航拍壁纸，并由系统根据太阳位置无缝切换。

### 3.2 macOS 26.7.3 二进制与文件实证

对本机 macOS 26.7.3（`WallpaperMac-245.6`）执行只读检查后的确凿证据：

1. **偏好与目录 Schema 差异**：
   - `WallpaperAerialsExtension` 与 `WallpaperAgent` 静态链接了 `WallpaperAerialsCore`，其中 `AerialAssetSettings` 仅支持 `AerialManifestURLOverride`（远程清单 URL 覆写），**没有** `AerialManifestLocalPathOverride` 和 `AerialManifestForceLocal`。
   - `AerialAsset` 与 `AerialAssetSubcategory` 的解码键中**没有** `combineVariants`、`variant`、`solar`。
   - 系统虽有 `WallpaperDynamicExtension.appex` 中的 `SolarTrigger`（`apple_desktop:solar`），但该扩展仅服务于静态 HEIC 动态桌面，与视频航拍扩展（`WallpaperAerialsExtension`）完全独立。
2. **目录与资产差异**：
   - 本机内置目录位于 `/System/Library/PrivateFrameworks/WallpaperAerialAssets.framework/Versions/A/Resources/entries.json`（152 项），下载目录位于 `~/Library/Application Support/com.apple.wallpaper/aerials/manifest/entries.json`（156 项，多出 4 个 Mac 静态色动态项）。
   - 两个目录中都没有 `combineVariants`、`solar`、`variant` 字段，也没有 macOS 27 新增的 Golden Gate 集合。
   - **唯一可组成 4 时段太阳序列的集合是 Tahoe**（`0DC99DD8-3386-4D1E-8878-C43E97EB710A`）：
     - Morning：`B2FC91ED-6891-4DEB-85A1-268B2B4160B6`（`TA_L_001`，`preferredOrder = 14`）
     - Day：`4C108785-A7BA-422E-9C79-B0129F1D5550`（`TA_L_002`，`preferredOrder = 1`，macOS 26 默认航拍）
     - Evening：`52ACB9B8-75FC-4516-BC60-4550CFF3B661`（`TA_D_001`，`preferredOrder = 20`）
     - Night：`CF6347E2-4F81-4410-8892-4830991B6C5A`（`TA_D_002`，`preferredOrder = 37`）
   - 实测当前执行 `Native Aerials status` 的输出直接印证了上述所有问题：
     - `availability: unsupported: This Mac has no aerial wallpaper catalog.`
     - `Golden Gate` 与 `Tahoe` 的 `readiness` 均退化为 `unexpected-layout`，即使本机 4 段 Tahoe 视频已经全部下载在盘上且正在播放 `Tahoe Evening`。

---

## 4. macOS 26 兼容改造方案对比

### 方案对比总表

| 方案 | 定位 | macOS 26 能否实现“随太阳自动切换航拍” | 系统侵入性 | 预计改动量 | 推荐度 |
| --- | --- | --- | --- | --- | --- |
| **方案 A：基础兼容（目录适配 + 明确降级）** | 修复 macOS 26 目录探测、Tahoe 展示、单视频切换、下载监控与提示，关闭原生合并开关并提示需要 macOS 27 | ❌ 否（仅支持浏览、单视频切换与删缓存） | 极低 | 小（~0.5 天，约 6–8 个文件） | 适合仅需“不报错运行 + 完整支持 macOS 27” |
| **方案 B：双引擎兼容架构（推荐）** | **macOS 27+ 走原生目录补丁；macOS 26 走“太阳高度计算 + LaunchAgent 定时切换 `Index.plist` 单视频”** | ✅ **是**（Tahoe 4 时段按日出日落/太阳高度自动切换） | 低（纯用户态，复用现有 `Index.plist` 与 `LaunchAgent`） | 中（~2–4 天，新增太阳调度子模块） | ⭐⭐⭐ **强烈推荐**（真正达成 macOS 26 核心体验） |
| **方案 C：劫持 `AerialManifestURLOverride` / 静态 HEIC / 注入扩展** | 试图强行复刻 macOS 27 系统合并 | ❌ 不可行或违反安全边界 | 极高（需关闭 SIP 或退化为静态图） | 高且不可维护 | ❌ 不推荐 |

---

### 方案 A 详细设计（基础兼容层，也是方案 B 的前置基础）

1. **目录与缩略图路径双版本探测**（`Locations.swift`）：
   - 新增 `static let legacyAerialAssetsResources = URL(filePath: "/System/Library/PrivateFrameworks/WallpaperAerialAssets.framework/Versions/A/Resources", directoryHint: .isDirectory)`。
   - `bundledCatalog` 按优先级探测：`extensionResources/entries.json`（macOS 27+）→ `legacyAerialAssetsResources/entries.json`（macOS 26）。
   - `thumbnail(forID:)` 同步把 `legacyAerialAssetsResources` 加入回退搜索列表。
2. **默认航拍与下载目录有效性适配**（`AerialSets.swift`、`Installer.swift`、`Locations.swift`）：
   - 不再把 Golden Gate 写死为所有 macOS 版本的唯一 `systemDefaultAssetID`：
     - macOS 27+（存在 `/System/Library/Wallpapers/.default/Golden Gate.mov` 或内置目录含 Golden Gate）→ Golden Gate Sunset。
     - macOS 26（内置目录含 Tahoe 且无 Golden Gate）→ Tahoe Day（`4C108785-...`），且仅在 `defaultVideo` 实际存在时才视为内置免下载。
   - `Installer.downloadedCatalogInUse()` 改为校验下载目录是否包含当前系统内置目录的默认资产（或至少与内置目录 `version` 兼容且非旧系统残留），使 macOS 26 的已下载目录能正常加载。
3. **Hook 缺失状态显式化**（`Installer.swift`、`WallpaperSnapshot.swift`、`PanelState+Footnote.swift`）：
   - 在没有方案 B 的前提下，若 `SystemInfo.missingHook != nil`，`WallpaperSnapshot.availability` 应明确返回 `.unsupported("Native automatic aerial combining requires macOS 27 or later.")`（而不是仅在日志里 `warnOnce` 却允许用户盲目打开开关）。
4. **日志监控兼容 macOS 26**（`DownloadMonitor.swift`、`DownloadLogParser.swift`）：
   - `DownloadMonitor.predicate` 将 `category == "aerial-assets"` 扩展为 `(category == "download" OR category == "aerial-assets" OR category == "assets")`。
   - `DownloadLogParser` 兼容 macOS 26 的失败日志格式 `Completing download of: ... failed with error`（放宽是否带 `assetID(` 包裹）。
5. **测试兼容**（`Tests/Engine/CatalogPatcherTests.swift`、`Tests/Support/CatalogFixture.swift`）：
   - `CatalogFixture.systemCatalog` 复用 `Locations` 的真实内置目录探测逻辑；`systemCatalogMatchesTheFixtureSchema()` 仅对系统目录 `mentions(set)` 的集合做 layout 断言，从而让该测试在 macOS 26 上也能真实执行并通过（141/141 全绿）。

---

### 方案 B 详细设计（推荐：macOS 26 太阳调度兼容引擎）

在完成方案 A 的基础探测层后，引入一层轻量的策略抽象（例如 `enum AerialMode { case nativeCatalogPatch, case scheduledIndexSwitching }`，基于 `SystemInfo.missingHook == nil` 自动判定，而非脆弱的版本号硬判断）：

1. **核心机制**：
   - 在 macOS 26 下，当用户打开主开关（`enable`）且 Tahoe 四段视频均已下载在盘上时：
     - **不写入** `com.apple.wallpaper.aerial` 偏好，**不生成**自定义 `entries.json`。
     - 在 `~/Library/Application Support/Native Aerials/schedule-state.json` 记录启用状态、已合并集合列表、以及用户当前选中的动态集合（如 `tahoe`）。
     - 根据当前太阳位置计算此时应显示的视频（`morning` / `day` / `evening` / `night`），复用现有 `WallpaperStore` + `WallpaperIndex.paint(.video(video.assetID))` + `WallpaperProcesses.restart` 立即切到对应视频。
2. **太阳时刻计算与触发调度**：
   - **纯算法太阳高度计算**（NOAA 太阳位置算法，约 60–80 行纯 Swift，无第三方依赖）：
     - 依据日期 + 经纬度计算当日 4 个切换边界时刻（参考现有 `SunRole.position` 的高度角阈值，约 `-6°/+10°` 或标准日出/正午前/日落/天文黄昏边界），并给出下一次切换时间点 `nextTransitionDate`。
   - **经纬度来源策略（隐私友好、渐进增强）**：
     - **默认零权限估算**：由系统当前时区 `TimeZone.current.secondsFromGMT()` 推导参考经度（`lon = offsetSeconds / 240.0`），配合典型纬度（或允许用户在偏好/CLI 指定城市经纬度），无需弹出定位权限即可直接运行。
     - **可选精确模式**：若用户授权定位，可通过 `CoreLocation` 获取粗略坐标并缓存（需同步在 `project.pbxproj` 打开 `ENABLE_RESOURCE_ACCESS_LOCATION = YES` 并在生成的 Info.plist 补充 `NSLocationUsageDescription`）。
   - **后台触发方式**：
     - 复用现有 `LaunchAgent`（`dev.hloth.native-aerials.agent.plist`）：
       - 保留原有 `WatchPaths`（监听 App、视频目录、清单目录）。
       - 在 macOS 26 调度模式下，额外写入当日/下一次边界对应的 `StartCalendarInterval`（或每 15 分钟 `StartInterval = 900` 轻量检查，仅在目标 `SunRole` 确实变化时才写 `Index.plist` 并重启 `WallpaperAgent`，其余时间进程毫秒级退出、零常驻内存）。
       - 当检测到当前系统桌面壁纸已不再属于该集合（说明用户在系统设置手动换了其他壁纸），自动停止覆盖用户选择，避免“抢壁纸”。
3. **UI 与 CLI 体验一致性**：
   - UI 层几乎无需大幅改动：Tahoe 四段视频齐全且开关打开时，同样展示合并后的动态切片瓦片，点击该瓦片即选中“Tahoe 跟随太阳自动切换”，立即切换到当前时段视频并刷新调度。
   - 仅需在 Footnote 或帮助文案中向 macOS 26 用户说明：macOS 26 使用后台定时切换实现随日照变化，系统设置中仍会显示为对应的单段视频，且切换时段时桌面会有短暂刷新。
4. **已知权衡与边界**：
   - **优点**：100% 用户态、不破坏 SIP、不依赖私有 XPC、失败可干净回滚、删除 App 时现有 `AgentHelper` 卸载机制可直接清理。
   - **局限**：
     1. 切换时段（每天 4 次）需要重启 `WallpaperAgent`，会产生约 0.5–1 秒的桌面重绘闪烁，无法像 macOS 27 原生扩展那样视频无缝淡入淡出。
     2. 系统设置 > 壁纸界面不会出现 Apple 原生的“自动”下拉菜单（仍显示当前实际播放的那一段 Tahoe 视频）。
     3. macOS 26 内置目录仅包含 Tahoe 一组完整四时段航拍（无 Golden Gate）。

---

## 5. 建议实施路线图

| 阶段 | 内容 | 涉及文件 | 验收标准 |
| --- | --- | --- | --- |
| **Phase 0（已完成）** | Xcode 26 工程格式降级、`MACOSX_DEPLOYMENT_TARGET = 26.0`、本地编译与测试验证 | `project.pbxproj`、`Native Aerials.xcscheme` | 本地 Xcode 26.6 打开无报错，Debug/Release/通用包编译零警告 |
| **Phase 1（已完成）** | macOS 26 内置目录与缩略图回退、动态默认航拍 ID、`downloadedCatalogInUse` 修复、日志监控兼容 `assets` 分类、系统目录测试兼容 | `Locations.swift`、`AerialSets.swift`、`Installer.swift`、`DownloadMonitor.swift`、`DownloadLogParser.swift`、`CatalogFixture.swift`、`CatalogPatcherTests.swift`、`DownloadLogTests.swift` | macOS 26 上 `status` 正常识别 Tahoe 4 视频与缩略图，日志监控兼容 macOS 26 分类与错误格式，系统目录测试通过 |
| **Phase 2（已完成）** | 新增 NOAA 太阳时段计算器与 `/usr/share/zoneinfo/zone.tab` 坐标解析、macOS 26 调度切换引擎、`AgentJob` 支持 `StartInterval = 300`、`SystemWatcher` 监听 `schedule.json`、用户手动换壁纸检测与保护、新增单元测试与端到端场景测试 | `Engine/SolarSchedule.swift`、`Engine/Installer+Schedule.swift`、`Installer+Enable/Disable/Sync/Select/Remove`、`WallpaperSnapshot.swift`、`WallpaperSnapshot+Report.swift`、`AgentJob.swift`、`Installer+Agent.swift`、`SystemWatcher.swift`、`PanelState+Footnote.swift`、`Tests/Engine/SolarScheduleTests.swift`、`Tests/Scenarios/ScheduledModeTests.swift` | 全量 150/150 测试零警告通过；本机 macOS 26.7.3 `status` 正常报告 `mode: scheduled` 与 `Tahoe readiness=ready`；`--dry-run` 下完整走通 `enable` / `status` / `sync` / `disable` 与四时段切换 |
| **Phase 3（可选后续）** | 按需放开 `scripts/release.sh`（支持本地打包参数与非固定 `xcode_build`）和 `scripts/verify.sh`（支持 `x86_64` / universal），更新 `README.md` 系统要求说明 | `scripts/release.sh`、`scripts/verify.sh`、`README.md` | 本地可一键构建并打包支持 macOS 26 的通用 Release 包 |

---

## 6. 主要风险与缓解措施

1. **`WallpaperAgent` 回写竞争**：修改 `Store/Index.plist` 后 `WallpaperAgent` 偶发写回旧配置。
   - *缓解*：完整复用现有 `Installer.verifyChoices()` 的“等待 1 秒 + 校验 + 二次重试”机制。
2. **下载进行中被重启打断**：后台定时切换触发时若用户恰好在系统设置下载其他航拍视频，重启壁纸进程会卡住下载。
   - *缓解*：定时切换前严格检查 `DownloadActivity` 与 `isDownloadInFlight()`，若正在下载则延迟至下次触发。
3. **休眠唤醒与时区/跨午夜漂移**：Mac 睡眠期间错过某个时段切换点。
   - *缓解*：使用周期性轻量检查（如 `StartInterval = 900`）或在 App/Agent 每次运行时计算“当前时刻应处时段”并与当前实际壁纸比对，确保唤醒后短时间内自动追平。
4. **多桌面 / 多显示器行为**：`Index.plist` 可能同时存在 `AllSpacesAndDisplays` 与按 Space/Display 拆分的节点。
   - *缓解*：复用现有 `WallpaperIndex.paint()` 与 `SystemInfo.spaceIDs`，并在切回单视频或用户手动修改任意桌面时保持一致的检测语义。
5. **保持与上游代码及测试守卫兼容**：
   - *缓解*：任何新增集合/ID 仍集中在 `AerialSets.swift` 内定义，遵守 `AerialSetTableTests.noSetLiteralsOutsideTable()`；所有 macOS 26 调度路径保持与 macOS 27 原生路径清晰解耦，避免破坏既有 140 项沙盒测试。
