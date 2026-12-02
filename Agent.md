# Native Aerials — Agent Guide

本文件为在 `native-aerials` 仓库中开展开发、排错与兼容性改造的 AI Agent / 开发者提供项目全貌、工程约束、命令规范与关键不变量说明。

---

## 1. 项目概览

- **项目目标**：将 macOS 中同一地点的多时段视频航拍壁纸（如 Tahoe / Golden Gate 的 Morning/Sunset、Day、Evening、Night 四段 4K `.mov` 视频）合并为跟随太阳位置自动切换的动态视频壁纸。
- **产品形态**：单个 macOS App Bundle（`Native Aerials.app`），同时承担 GUI 应用与 CLI 工具职责：
  - 入口 [`Native Aerials/App/NativeAerialsApp.swift`](Native%20Aerials/App/NativeAerialsApp.swift) 的 `@main enum Launcher` 先通过 `CommandLineTool.handles(arguments)` 判断是否为命令行调用（`enable` / `disable` / `sync` / `select` / `status` / `upgrade` / `--agent` / `--reload-agent` / `--version` / `--help`），否则启动 SwiftUI `NativeAerialsApp`。
- **当前版本定位（重要）**：
  - 上游原始设计与原生合并原理面向 **macOS 27 / Xcode 27**。
  - 当前仓库已完成 **Xcode 26.6 / macOS 26.0 工程适配** 并落地了 **双引擎兼容架构（方案 B）**：
    - 在 **macOS 27+**（`SystemInfo.missingHook == nil`）：自动走 `.nativeCatalog` 模式（修改自定义 `entries.json` 并设置 `com.apple.wallpaper.aerial` 偏好，由系统原生合并）。
    - 在 **macOS 26**（`SystemInfo.missingHook != nil`）：自动走 `.scheduledSwitch` 模式（读取 `/System/Library/PrivateFrameworks/WallpaperAerialAssets.framework/Versions/A/Resources/entries.json`，基于 NOAA 太阳高度角与 `/usr/share/zoneinfo/zone.tab` 时区坐标，通过 `schedule.json` + LaunchAgent `StartInterval = 300` 自动切换 `Store/Index.plist` 中的单视频 `assetID`）。
  - 详见完整评估与架构文档：[docs/macos26-compatibility-assessment.md](docs/macos26-compatibility-assessment.md)。

---

## 2. 仓库结构与模块职责

```text
native-aerials/
├── Native Aerials.xcodeproj/          # Xcode 工程（objectVersion = 77，synchronized folders）
│   ├── project.pbxproj
│   └── xcshareddata/xcschemes/Native Aerials.xcscheme
├── Native Aerials/                    # 主应用源码（65 个 Swift 文件 + AppIcon.icon）
│   ├── App/                           # 应用入口、AppDelegate、AppModel、CLI、搬移提示、单实例
│   ├── Catalog/                       # 航拍集合表、目录解析/打补丁/差异校验、偏好与 Index.plist 读写
│   ├── Downloads/                     # 监听系统 unified log 追踪壁纸下载与选中变化
│   ├── Engine/                        # 引擎串行队列、Installer 核心流程、太阳调度双引擎、锁与回滚
│   ├── Helper/                        # LaunchAgent 后台守护、独立重签 Helper、FSEvents 文件监听
│   ├── System/                        # 路径与 dry-run 沙盒映射、运行模式探测、系统信息与日志
│   ├── Window/                        # SwiftUI 主面板、四切片合并动画、标题栏控件、设置引导气泡
│   └── AppIcon.icon/                  # Liquid Glass 分层图标资产（由 scripts/icon-*.swift 生成）
├── Tests/                             # Swift Testing 测试套件（35 个文件，134 个 @Test 函数 / 150 个用例）
│   ├── Support/                       # Sandbox 沙盒（支持 native / scheduled 双模式）、Fixtures 等
│   ├── Engine/                        # 核心纯逻辑单元测试（12 个文件，含 SolarScheduleTests）
│   ├── Scenarios/                     # 启动已编译 .app 的端到端 --dry-run 测试（12 个文件，含 ScheduledModeTests）
│   └── Window/                        # 基于 WindowHarness 的 AppModel/PanelState 状态流测试（5 个文件）
├── scripts/                           # 可复现发布/校验脚本与图标生成脚本
├── docs/                              # 演示素材与技术评估文档
├── Agent.md                           # 本文件
├── README.md
└── REPRODUCIBILITY.md
```

### 核心模块速查

| 目录 | 关键文件 | 核心职责 |
| --- | --- | --- |
| `App/` | `NativeAerialsApp.swift`, `AppModel.swift`, `AppModel+Actions.swift`, `AppModel+Downloads.swift`, `CommandLineTool.swift`, `AppMover.swift`, `SingleInstance.swift` | 双模式入口、GUI 状态编排（`@Observable`）、CLI 参数解析、仅允许 `/Applications` 或 `~/Applications` 启用的引导、单实例防多开 |
| `Catalog/` | `AerialSets.swift`, `AerialCatalog.swift`, `CatalogPatcher.swift`, `CatalogDelta.swift`, `JSONTree.swift`, `AerialPreferences.swift`, `WallpaperStore.swift`, `WallpaperIndex.swift`, `AerialSelection.swift` | 航拍集合静态表、Apple `entries.json` 校验与最小化 solar 补丁、`com.apple.wallpaper.aerial` 读写、`Store/Index.plist` 读写与清理 |
| `Engine/` | `Engine.swift`, `Installer.swift`, `Installer+Enable.swift`, `Installer+Disable.swift`, `Installer+Sync.swift`, `Installer+Select.swift`, `Installer+Remove.swift`, `Installer+Schedule.swift`, `SolarSchedule.swift`, `WallpaperSnapshot.swift`, `WallpaperProcesses.swift`, `Checkpoint.swift`, `EngineLock.swift`, `InstallState.swift`, `AutomaticRecord.swift` | 独立串行队列、原生目录补丁与 macOS 26 太阳调度双引擎、`zone.tab` 坐标解析与 NOAA 太阳高度计算、跨进程 `flock` 锁、失败回滚快照、`killall` 重启壁纸服务并校验回写 |
| `Helper/` | `AgentJob.swift`, `AgentHelper.swift`, `Installer+Agent.swift`, `Installer+AgentRun.swift`, `LaunchControl.swift`, `AppLocator.swift`, `SystemWatcher.swift` | 将主二进制复制并 ad-hoc 重签至 `~/Library/Application Support/Native Aerials/`、管理 `~/Library/LaunchAgents/dev.hloth.native-aerials.agent.plist`、监听文件变化（`FSEventStream`）、App 被移走或删除时自动还原系统 |
| `Downloads/` | `DownloadMonitor.swift`, `DownloadLogParser.swift`, `DownloadTracker.swift`, `DownloadActivity.swift` | 启动 `/usr/bin/log stream --style ndjson` 监控壁纸下载进度与选中变更，通过临时标记文件在下载期间阻止 `Installer` 重启壁纸进程 |
| `System/` | `Locations.swift`, `SystemInfo.swift`, `Log.swift` | 所有真实路径与 `--dry-run` 沙盒路径的唯一收口、系统版本/Hook/Spaces/自动时区探测、`os.Logger` |
| `Window/` | `AerialsPanel.swift`, `SetRowView.swift`, `TileParts.swift`, `DynamicSlice.swift`, `PanelState.swift`, `PanelState+Footnote.swift`, `ThumbnailStore.swift`, `SettingsHint.swift`, `WindowChrome.swift` | 4 列缩略图与斜切合并动画、`@concurrent` 异步缩略图解码、System Settings 浮动提示气泡 |

---

## 3. 关键工程配置与 Swift 并发约定

1. **Xcode 工程同步模式**：
   - 使用 `PBXFileSystemSynchronizedRootGroup`（`objectVersion = 77`），`Native Aerials/` 和 `Tests/` 下新增/删除 `.swift` 文件会自动同步，无需手改 `project.pbxproj`。
   - `Native Aerials Tests` 直接编译 `Native Aerials/` 源码（在 `PBXFileSystemSynchronizedBuildFileExceptionSet` 中仅排除 `App/NativeAerialsApp.swift` 和 `AppIcon.icon`），同时通过 `PBXTargetDependency` 依赖 `Native Aerials` target，供 `Scenarios` 集成测试直接拉起同目录下的 `Native Aerials.app`。
2. **默认 Actor 隔离（极易踩坑）**：
   - `SWIFT_VERSION = 5.0`
   - `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
   - `SWIFT_APPROACHABLE_CONCURRENCY = YES`
   - `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES`
   - **规则**：所有未标注隔离域的类型默认归属 `@MainActor`。新增非 UI 类型（`Catalog/`、`Engine/`、`Helper/`、`Downloads/`、`System/`、测试结构体等）必须显式标记 `nonisolated`；需要切出主线程的异步方法使用 `@concurrent`（参考 `ThumbnailDecoder.decode`）；调用其他模块成员时必须显式 `import`。
3. **部署与签名配置**：
   - `MACOSX_DEPLOYMENT_TARGET = 26.0`（支持 macOS 26+ 与本地 Xcode 26.6）。
   - `ENABLE_HARDENED_RUNTIME = YES`、`ENABLE_APP_SANDBOX = NO`、`ENABLE_DEBUG_DYLIB = NO`、`GENERATE_INFOPLIST_FILE = YES`。
   - `CODE_SIGN_STYLE = Automatic` 且未硬编码 `DEVELOPMENT_TEAM`，本地默认走 ad-hoc（`CODE_SIGN_IDENTITY = -`），无需开发者账号即可直接编译运行与测试。
   - **禁止**用新版 Xcode 将 `objectVersion` 升级回 `110` 或引入 `validationLevel`，否则会破坏本地 Xcode 26 打开能力。

---

## 4. 常用开发、构建与测试命令

### 本地构建与完整测试（安全，不修改真实系统配置）

```sh
# 检查 Xcode 工程与 scheme 解析
xcodebuild -project "Native Aerials.xcodeproj" -list

# 运行全部单元测试、场景测试与窗口状态测试（全部运行在 /tmp 沙盒 dry-run 中）
xcodebuild -project "Native Aerials.xcodeproj" -scheme "Native Aerials" \
  -destination platform=macOS \
  -derivedDataPath /tmp/native-aerials-build \
  test

# 仅构建 Debug 或 Release（本机架构）
xcodebuild -project "Native Aerials.xcodeproj" -scheme "Native Aerials" \
  -configuration Debug -destination platform=macOS \
  -derivedDataPath /tmp/native-aerials-build build

# 构建通用架构（x86_64 + arm64）Release
xcodebuild -project "Native Aerials.xcodeproj" -scheme "Native Aerials" \
  -configuration Release -destination generic/platform=macOS \
  -derivedDataPath /tmp/native-aerials-build build
```

### 安全运行与 CLI 调试

- **只读诊断命令**（可直接执行，不修改系统）：
  ```sh
  "/tmp/native-aerials-build/Build/Products/Debug/Native Aerials.app/Contents/MacOS/Native Aerials" --version
  "/tmp/native-aerials-build/Build/Products/Debug/Native Aerials.app/Contents/MacOS/Native Aerials" status
  ```
- **写操作必须使用 `--dry-run` 沙盒**（切勿在开发机直接执行真实 `enable` / `disable` / `select` / `sync`）：
  ```sh
  "/tmp/native-aerials-build/Build/Products/Debug/Native Aerials.app/Contents/MacOS/Native Aerials" enable --dry-run /tmp/na-dry
  open --env NATIVE_AERIALS_DRY_RUN=/tmp/na-dry "/tmp/native-aerials-build/Build/Products/Debug/Native Aerials.app"
  ```
- **重新生成图标图层**（仅当修改图标几何/材质脚本时执行）：
  ```sh
  swift scripts/icon-panes.swift && swift scripts/icon-satin.swift
  ```

---

## 5. 代码修改守卫与核心不变量（Agent 必读）

1. **航拍集合单一真相源守卫**：
   - `Tests/Engine/AerialSetTableTests.swift` 中的 `noSetLiteralsOutsideTable()` 会扫描 `Native Aerials/` 下所有 `.swift` 文件。
   - **禁止**在 `AerialSets.swift` 以外的任何源文件中出现已知集合的 `slug`、`displayName`、`subcategoryID`、`assetID` 或 `shotID` 字面量；否则测试必定失败。
2. **目录补丁严格白名单守卫**：
   - `CatalogPatcher.patch` 序列化后会立即反解析并通过 `CatalogDelta.isExpected` 校验所有 JSON 叶子节点差异，仅允许新增 `combineVariants` 与 `variant.solar.{altitude,azimuth}`，任何额外改动都会被拒绝安装。
3. **测试覆写环境变量隔离守卫**：
   - `Locations.init` 中的 `NATIVE_AERIALS_MODE`、`NATIVE_AERIALS_NOW`、`NATIVE_AERIALS_COORDINATES`、`NATIVE_AERIALS_BUNDLED`、`NATIVE_AERIALS_MANIFEST`、`NATIVE_AERIALS_VIDEOS`、`NATIVE_AERIALS_DEFAULT_VIDEO`、`NATIVE_AERIALS_SPACES`、`NATIVE_AERIALS_APPLICATIONS` 仅在 `dryRun != nil` 时生效（由 `LocationsTests.honorsTestOverridesOnlyInDryRun()` 强制保护）。不要在真实模式下读取这些调试变量。
   - 在 `Sandbox` 中，默认 `mode: AerialMode = .nativeCatalog` 保持所有 macOS 27 测试行为稳定；macOS 26 测试传入 `mode: .scheduledSwitch`。真实运行的 `--dry-run`（未传 `NATIVE_AERIALS_MODE`）自动按本机 `SystemInfo.missingHook` 选择模式。
4. **写盘事务与下载保护**：
   - 所有对自定义目录、偏好、`Index.plist`、LaunchAgent 的写操作必须在 `installer.locked { ... }`（`EngineLock`）内执行。
   - 目录与 `Index.plist` 更新必须采用“写同目录临时文件 + `rename()` 原子替换”，并在 `Installer+Enable` 中通过 `Checkpoint` 保证失败回滚。
   - 存在进行中的视频下载（`DownloadActivity.inFlightIDs` 非空）时，**禁止**执行 `killall WallpaperAgent WallpaperAerialsExtension`，以免导致系统设置下载状态卡死。
5. **macOS 26 系统限制红线**：
   - **切勿**在 macOS 26（`.scheduledSwitch` 模式）中把 `subcategoryID` 写入用户的 `Store/Index.plist`，也不要修改 `com.apple.wallpaper.aerial` 偏好或写入 `custom/entries.json`。macOS 26 的 `WallpaperAerialsExtension`（`WallpaperMac-245.6`）不支持 `combineVariants` / `variant.solar` / `AerialManifestLocalPathOverride` / `AerialManifestForceLocal`，`.scheduledSwitch` 模式通过 `supportDirectory/schedule.json` 记录状态，并在 `Index.plist` 中始终只写入有效的单视频 `assetID`。
   - 当检测到用户在系统设置中手动更改了桌面壁纸（`currentDesktopID != state.activeVideoID`）时，`syncScheduled` 必须清除 `activeSetID` 尊重用户选择，不得覆盖用户新选的壁纸。
6. **发布脚本说明**：
   - `scripts/release.sh` 与 `scripts/verify.sh` 用于上游维护者的可复现签名发布，写死了 `xcode_build=27A266a`、`team_id=L3W5ZXTBAF`、Git 归档以及 `arm64` 单架构签名嫁接。在本地 macOS 26 / Intel 机器上请使用 `xcodebuild` 而非直接运行 `release.sh`。

---

## 6. 参考文档

- macOS 26 全量兼容性排查与改造评估：[docs/macos26-compatibility-assessment.md](docs/macos26-compatibility-assessment.md)
- 上游说明与命令行用法：[README.md](README.md)
- 可复现构建与签名说明：[REPRODUCIBILITY.md](REPRODUCIBILITY.md)
