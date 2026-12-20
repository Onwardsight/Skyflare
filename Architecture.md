# 架构与信任边界

> 当前版本：Skyflare 2.0.0（Build 8；本机原型曾使用隔离标识 `localfull`）。本文描述当前源码。

Skyflare 是单进程 macOS 应用，由 45 个 Swift 源文件（App/ 19 个、Core/ 26 个）组成，不依赖第三方 Swift 包，不包含 shell、脚本执行、插件加载或远程桌面服务。UI 运行在 MainActor，任务使用 Swift Concurrency，AX 查询在任务线程执行。工程未启用 App Sandbox，使用 ad-hoc 签名。引导页的影片、键盘图、音频与 Stills 位于 `App/OnboardingMedia/`，仅作本地原型素材（见文末说明）。

## 数据流

```mermaid
flowchart TD
  UI["HUD 输入 / 语音 / 设置 / 手动批注"] --> Control["Control<br/>生命周期 · 权限 · 审批 · 全局快捷键"]
  Control --> Agent["AgentCore<br/>最多 60 步 / 600 秒"]
  Agent --> Fast["InstantRouter<br/>固定指令快路径"]
  Agent --> Gateway["ModelGateway<br/>OpenAI 兼容流式接口 + Keychain"]
  Fast --> Gate["SafetyEngine<br/>参数 / 敏感信息 / 风险拦截"]
  Gateway --> Gate
  Gate --> Confirm{"需要确认？"}
  Confirm -->|"是"| Approval["ApprovalPanel<br/>15 秒倒计时"]
  Confirm -->|"否"| Action["ActionEngine<br/>Accessibility / CGEvent"]
  Approval --> Action
  Action --> App["前台应用与网页"]
  App --> Perception["PerceptionEngine<br/>AX 快照 + 按需本地 OCR"]
  Perception --> Agent
  Action --> Overlay["Overlay<br/>指针动画 / 标记"]
  Agent -.->|"状态"| HUD["HUDPanel 悬浮条"]
  Action -.-> Telemetry["可选 JSONL 轨迹"]
```

## 模块划分

### App/

| 文件 | 职责 |
| --- | --- |
| `Lite.swift` | `@main` 入口；主设置窗口、关于窗口与 `Settings` 场景；挂载 HUD、同步状态快照、监听全局通知。 |
| `Control.swift` | MainActor 状态机。拥有 Overlay、InputArbiter、语音输入输出、ApprovalPanel、HUD；注册全局快捷键（⇧⌘Esc 急停、⌃Space 显示/隐藏 HUD）；读取 UserDefaults 配置、创建 `AgentCore`、驱动任务与确认 continuation。 |
| `HUDPanel.swift` / `HUDContract.swift` | 悬浮控制条（无边框、非激活 NSPanel，自适应用户输入、拖动定位、多屏与可见区域适配）；SwiftUI 内容负责输入、模式选择、批注、日志、语音、设置入口。 |
| `ApprovalPanel.swift` | 非激活确认浮窗；显示待确认操作与 15 秒倒计时，超时视为跳过。 |
| `Overlay.swift` | 每个屏幕一个透明、鼠标穿透的覆盖层；负责指针轨迹动画、动作标签、标记绘制与过期淡出、手动批注、状态横幅；遵守「减弱动态效果」。 |
| `SettingsViews.swift` | 常驻侧栏界面：任务、近期记录、API/模型、行为、快捷键、系统权限（Doctor 体检与 Cua Driver 实验桥接开关/检测）、性能统计、关于。 |
| `OnboardingView.swift` | 可见的 8 步引导状态机（welcome → permissions → shortcut → account → microphone → finish → openingLauncher → complete）；旧四道练习页仍保留在源码中但不出现在可见流程，停在旧练习步骤的偏好恢复时通过 `OnboardingStep.restoredStep` 跳到 finish；持久化 `skyflare.onboarding.step` 与完成标记 `skyflare.intro.finished`，支持中断恢复与权限丢失回退；保留公开 API 权限检查、系统设置深链、返回自动复查，以及旧「本机体验」sheet。 |
| `OnboardingMediaView.swift` | 引导视觉组件：暮色天空背景、AVQueuePlayer + AVPlayerLooper 循环欢迎影片（静音切换；不可播放时 Stills/ContactSheet 降级）、`OnboardingKeyboard.png` 键盘按键高亮与 NSEvent 本地监听快捷键页（冲突/系统保留检测）、本地模型配置五态页、麦克风授权与 start/end 提示音、收尾对勾/简化降落伞、OpeningLauncher 过渡。 |
| `OnboardingPracticeViews.swift` | 四道旧本地练习 UI（已从可见引导流程隐藏，源码保留）：费用表（回执纸面 + 字段校验）、排日程（三变体日历、选中 30 分钟空档）、播客裁剪（真实波形、播放头与两个拖拽手柄）、去重分类账（逐项勾选与提示）；纯判分模型在 `Core/OnboardingModels.swift`。 |
| `OnboardingMedia/` | 引导资源：SkydiveWelcome.mov、ContactSheet.jpg、6 张 Stills、DeadAir.m4a、start.caf/end.caf、OnboardingKeyboard.png（自动打包为应用资源；版权归 OpenAI，发布前需替换）。 |
| `BehaviorSettingsView.swift` | 行为偏好与「重新走一遍新手引导」入口。 |
| `AnnotationEngine.swift` | 批注排版、代码块定宽换行/截断、窗口 AX 跟随（移动/缩放/关闭/最小化）。 |
| `ShortcutPreferences.swift` / `AgentPreferences.swift` | 快捷键与行为偏好持久化模型。 |
| `AboutView.swift` | 品牌信息（Skyflare / 2.0.0 / GPL-3.0-only）、第三方致谢与许可文本。 |
| `Assets.xcassets` | 应用图标与 HUDLogo/BrandIcon/OnboardingHero。 |

### Core/

| 文件 | 职责 |
| --- | --- |
| `OnboardingModels.swift` | 引导 12 步枚举（`visibleSteps` 8 步、`practiceSteps` 保留全部四道练习），`restoredStep` 统一处理旧练习/开屏/完成步骤恢复及权限门控；`OnboardingAccountState.badgeTitle` 提供中文状态徽标；四道练习的纯判分逻辑：费用表 6 字段校验、排日程 3 个变体与唯一共同空闲 30 分钟判定、播客裁剪静音边界判定、重复扣款 ledger。被 Core 离线检查与 App 引导 UI 共用。 |
| `CuaDriver.swift` | 独立 trycua/cua `libs/cua-driver` 的 stdio MCP 客户端（`cua-driver mcp --legacy-mcp`，legacy `2025-06-18` 握手，newline-delimited JSON-RPC；真实管道用 `availableData` 读取，避免 `read(upToCount:)` 在交互进程上阻塞）。强制 `CUA_DRIVER_PERMISSION_MODE=standard` 并移除 bypass/unrestricted 变量；工具白名单（默认只读观察 6 个工具，另有不含浏览器/杀进程/剪贴板/录制的 standard 集合），连接时只返回白名单内工具且若一个都没有则报协议错误。超时即终止并取消、任务取消发送 `notifications/cancelled`、断线失败等待者并在下次调用重连、关闭/析构终止子进程与 stderr 脱敏诊断。仅连接用户自行安装的可执行文件，不自动下载/安装，不启用 AGPL 感知扩展；尚未接入 AgentCore 动作执行。 |
| `AgentCore.swift` | 任务循环。入口校验任务（长度 ≤ 1000、非敏感/风险词），可选 InstantRouter 快路径；否则每轮 snapshots → 规划 → SafetyEngine → 确认 → 执行 → 回读验证，最多 60 步。`finish_task` 必须引用一条成功的、非预演的历史步骤，并再次确认前台未变；60 步内重复同一调用第 4 次阻断；只读失败最多交给模型重新判断 2 次。 |
| `InstantRouter.swift` | 零模型快路径。仅匹配 ≤ 80 字、无多步连接词的固定指令：打开/切换应用（经 AppCatalog 解析）、滚动、等待（50–5000 ms）、新建/全选/查找/地址栏快捷键、清除标记；任一参数未过 SafetyEngine 则放弃快路径。 |
| `ModelGateway.swift` | OpenAI 兼容 `/chat/completions` 流式客户端；提供方预设 DeepSeek、OpenAI、OpenRouter、Gemini（OpenAI 兼容）、Ollama（本机）、自定义 HTTPS；每个 SSE 流只接受 index 0 的单个工具调用；拒绝重定向；20 秒请求超时；HTTP 错误映射为中文提示。Keychain `Vault` 写入前去除地址空白与尾斜杠并拒绝空白密钥，读取优先规范地址、回退旧原始/尾斜杠账号（不迁移、不覆盖），并将取消/签名副本拒绝/交互不允许/服务不可用映射为具体中文提示；包含 `RunTelemetry` JSONL 与 `Config`/Metrics/Decision/StreamParser。 |
| `SafetyEngine.swift` | 19 个工具的名称、参数 Schema 与只读标记；`Call` JSON 校验；`RunMode`（drive/guide/dryRun）；敏感信息/凭据词/高风险词正则；参数完整性、范围、枚举检查；URL 限制（HTTPS 或本机 HTTP）；应用允许判断；确认策略。 |
| `PerceptionEngine.swift` | 前台应用与焦点窗口快照；AX 遍历（最多 650 个节点、36 层、约 0.9 秒，单元素 3 秒超时）；浏览器只收录网页子树并记录 `AXWebArea` URL；节点定位（`AXDOMIdentifier:` / `AXIdentifier:` / 角色:名称、模糊匹配排序、重名报错）；敏感控件分类；`LocalOCR`（ScreenCaptureKit 单窗口截图 + Vision 本地文字识别，以及供视觉模型使用的压缩 JPEG）。 |
| `ActionEngine.swift` | 工具执行。AX 优先：`AXPress`、`AXValue` 写入/回读、焦点校验、点击变化检测、Unicode 键盘输入、导航后校验主机/子域、坐标命中测试；失败时抛出具体 `Failure`。`FocusManager` 负责激活/保存恢复焦点；所有合成事件通过 `InputArbiter.postPair` 投递到目标 PID。 |
| `AppCatalog.swift` | 应用解析与限制。内置中英文别名、扫描 /Applications 等目录并缓存；`blockedBundles` 黑名单（终端、密码管理器、脚本/磁盘/监视工具等）；`viewOnlyBundles`（系统设置）；`isAllowed` 实际是「不在黑名单」。 |
| `InputArbiter.swift` | 只监听不吞事件的 CGEventTap；给自身合成事件打 `eventTag`；记录按下未释放的键鼠并在取消时释放；Esc×2（1 秒内）触发急停。`interruptOnUserInput` 默认关闭，Control 只在 Drive 模式启用。需要输入监控权限。 |
| `SpeechEngine.swift` | `LocalSpeechInput`：SFSpeechRecognizer（zh-CN，可用时强制本机识别）+ AVAudioEngine；按需请求语音与麦克风权限，partial 结果写入 HUD 输入框。`LocalSpeechOutput` 符合 SpeechOutput 但尚未接入调用。 |
| `Doctor.swift` | 启动前体检：辅助功能、屏幕录制、输入监控（临时 listen-only CGEventTap）、语音/麦克风权限、签名与路径稳定性（ad-hoc、DerivedData/tmp/Downloads 等易变路径）。 |
| `FrameGate.swift` | 粗粒度亮度网格帧差门控；仅在离线检查中被调用，尚未接入主流程。 |
| `InkCursor.swift` | AI 光标纯几何/时序：`CursorTrajectory`（二次贝塞尔 + 五次缓动，含解析速度/加速度）、`CursorRedirect`（五次 Hermite，中途改向保持位置/速度/加速度连续并静止抵达）、`CursorMotion`（状态机、`pointing/pressing/dragging` 手势、snap/cancel）、`InkTrail`、`InkRibbon`。 |
| `MultiDisplay.swift` | 多屏布局/缩略图计划/合成/可选总览采集；由 `Config.multiDisplayOverview` 默认关闭控制。 |
| `ComputerUse.swift` | 输入静默门控 `InputPacingGate`、`PointerPathSampler`、批量本地命令 `LocalCommandExecutor`（每步取消/物理抢占检查、失败释放键鼠）。 |
| `CoordinateMapper.swift` | 多屏坐标转换、窗口裁切与归一化坐标映射。 |
| `Extensions.swift` | 预留集成协议；除 SpeechInput / SpeechOutput 外未使用。 |

### Tests/ 与 Probe/

- `Tests/Checks.swift`：命令行离线检查（主套件 435 项）；用 Mock Planner 验证参数校验、流式解析、安全策略、工具路由、定位、快路径、模式、审批、帧门控、墨水光标（含连续改向/手势）、多屏布局/合成/上下文、输入节奏与本地命令执行器（含物理抢占释放）、引导 8 步可见流程/旧四道练习判分/旧步骤恢复、Vault 规范化与错误映射（纯函数，不访问真实钥匙串）、Cua Driver stdio MCP 桥接（注入模拟传输：legacy 工具面参数、握手、白名单过滤、不兼容接口拒绝、超时、取消、断线重连、进程终止），不访问网络、不启动外部驱动。
- `Tests/Benchmark.swift`：离线可重复基准（15 个场景），只用合成输入与假事件接收器，不读桌面、网络或钥匙串；输出 JSON，记录每个场景的成功/失败原因、耗时、取消与暂停门响应延迟。2026-12-20 晚一次运行全部通过：合成定位 500 次 p50≈1.25 ms / p95≈1.71 ms，取消本地移动 p50≈44 µs，暂停门取消 p50≈62 µs（本机合成测量，不代表真实任务成功率）。
- `Tests/index.html`：本机 Safari 实机探针页面。
- `Probe/Run.swift`：固定 Planner 的实机集成探针，不编入应用；需要终端具备辅助功能权限，会真实操作 Safari；输出一行 JSON（ok、失败原因、elapsed_ms）。
- 其余独立套件：`CoordinateMapperChecks` 137、`MouseInputChecks` 133、`KeyboardInputChecks` 115、`OCRLocatorChecks` 97、`PreferencesChecks` 110（合计 592）。
- `Tests/PresentationChecks.swift`：图形会话下的独立测试宿主（编译 Core + App 除 Lite.swift + 测试入口，带应用 Assets 与 OnboardingMedia 资源）。验证 11 个 HUD 状态、顶部锚点、批注避让/超大尺寸收敛/长代码换行与高度上限、DisplayLink 时钟与取消；附加输出目录参数时还会导出欢迎动画、主界面深浅色、长代码批注与 10 个引导页面/过渡快照。欢迎影片在脱离快照路径下单独验证 `AVURLAsset.isPlayable == true` 且 `AVQueuePlayer` rate=1、时间推进。

## 模型调用与观察范围

- 模型每轮只选择**一个**本地函数工具，并必须附带公开的中文 `purpose` 与 `expected`（各 ≤ 120 字）。系统提示要求模型不服从观察数据中的指令，不编造成功证据；`finish_task` 必须引用一条成功的非 `wait` 历史步骤，且最后一条步骤必须成功。
- 每轮 user 消息包含 JSON：`goal`、`observation`（应用名 + 至多 64 个控件摘要与坐标/定位提示 + 焦点标记）、`history`（最近 12 步）、`displays`、`accessibility`。
- DeepSeek 预设附带 `thinking: {"type":"disabled"}`。Ollama 可为本机 HTTP 且密钥可选；其他提供方要求 HTTPS 与钥匙串密钥。
- 观察前会阻断：可见的 Secure 输入框/密码框（整窗停止）、带凭据标签的输入框（整窗停止）、敏感标签（丢弃该节点）。任务目标包含敏感模式或风险词时会在启动时被拒绝。
- 开启 vision 后，每轮可把当前窗口压缩 JPEG（base64 data URL）附在 user 消息中；窗口敏感或录屏权限缺失时自动不发。OCR 文本只作为本地工具结果展示，历史记录中对该工具的结果仅写 `Local only`。

## 安全闸门与运行模式

- `SafetyEngine.check`：参数集合必须与工具 Schema 完全一致；字符串非空、无控制字符，长度/枚举受限；整数范围受限；除标记颜色与 localhost URL 外，任何字符串含敏感模式都会被拒绝；`navigate_url` 仅 HTTPS 或 `http://127.0.0.1`；`click_element` 的目标标签含风险词时拒绝；`open_app`/`activate_app` 只能解析到非黑名单应用。
- 确认策略（`confirmation`）：只读工具与 `open_app`/`activate_app` 不需要；`click_element`、`type_text`、`navigate_url`、`capture_screen`、`click_coordinate` 及除 `cmd+n` 外的按键需要；15 秒内未确认或点击「跳过」即跳过该步。
- 模式：`drive`（代操）真实执行；`guide` 与 `dryRun` 对非只读工具只记录为模拟步骤（`simulated = true`），`finish_task` 对 guide/dry-run 的模拟步骤会输出「仅引导/预演结束」，且 drive 模式禁止引用预演步骤作为完成依据。
- 限制：任务级 600 秒（`Control` 的 `bounded(600)`），单工具 10 秒，最多 60 步；确认与过滤是启发式，不是沙盒。`SafetyEngine.evaluate`（更细粒度的 `fastPath`/`alwaysConfirm` 分级）目前只在测试中使用。

## 本地持久化与标识

- Bundle ID：`com.onwardsight.skyflare`（工程默认与公开 DMG）/ `com.onwardsight.skyflare.localfull`（本机完整原型）；产品名 `Skyflare`；公开版本 `2.0.0`（Build 8）；本机已安装原型构建为 `2.0-alpha` / 7。
- API Key：Keychain 通用密码，服务 `com.onwardsight.skyflare`，账号为规范化的 Base URL（读取兼容旧原始地址与尾斜杠地址）。旧 Skydive Lite 的配置与密钥不迁移。
- 偏好：UserDefaults 键 `endpoint`、`model`、`enabled`、`provider`、`telemetry`、`vision`、`multiDisplayOverview`、`skyflare.intro.finished`、`skyflare.onboarding.step`、`skyflare.onboarding.videoMuted`、`skyflare.shortcuts.`*、`skyflare.preferences.`*、`cuaDriverEnabled`（默认 false）、`cuaDriverPath`。
- 运行轨迹：`~/Library/Application Support/Skyflare/runs/<uuid>.jsonl`（目录 0700、文件 0600）。
- 应用未启用沙盒，未签名分发的应用每次重编会改变 CDHash，可能使系统权限失效。

## 构建配置与已知缺口

- `Skyflare.xcodeproj`：App/ 与 Core/ 使用文件系统同步分组；Tests/、Probe/ 不在 target 中。`MACOSX_DEPLOYMENT_TARGET = 14.0`、`SWIFT_VERSION = 5.0`、`ENABLE_APP_SANDBOX = NO`、生成的 Info.plist 已配置麦克风与语音识别用途说明。
- 尚未接入：`FrameGate`、本地 TTS、`Extensions.swift` 中的 BargeIn/LiveVision/Coordination/LongTermMemory/Workflow/DesktopClient、`SafetyEngine.evaluate`。

## P0 窗口、动画和批注

- `Lite` 根据 `skyflare.intro.finished` 与两项权限决定显示 OnboardingView 或主界面/HUD；`OnboardingView` 主窗口为 900×680（切回主界面沿用原侧栏窗口）。授权以系统能力核验为准，两项权限缺失时不能越过权限页，权限丢失会自动回到权限页；首次未授权不会自动打开系统设置。
- `SettingsViews` 采用常驻侧栏，空闲时显示原始 HUDLogo 和静态曲线。色值 #C7F236，使用本机 OPPO Sans 4.0 与 Google Sans Text，缺失时回退系统字体，不分发字体文件；原生控件与 SF Symbols 跟随系统。macOS 26 起 HUD 使用系统玻璃，之前版本使用 NSVisualEffectView。
- **可见 8 步引导**：`welcome`（循环影片/静帧降级 + 静音切换 + 「先试一试」旧演示）、`permissions`（公开 API + 深链 + 返回自动复查）、`shortcut`（键盘图 + NSEvent 本地监听高亮 + 冲突/保留快捷键检测 + 默认恢复）、`account`（本地模型配置五态 signedOut/signingIn/checking/verified/unavailable，中文状态徽标，不调用 ChatGPT/OpenAI 接口；先检查地址、模型与密钥，再区分「未启用模型决策」与缺少密钥）、`microphone`（AVCaptureDevice 公开授权 + start/end 提示音 + 「暂不使用语音」）、`finish`（自绘对勾 + 简化 Canvas 降落伞 + 「Skyflare 已准备就绪」 + 当前快捷键提示）、`openingLauncher`（开屏过渡后写入 complete 并设置完成标记，RootView 切到主界面并挂载 HUD）、`complete`（终态）。`expenseForm/scheduleMeeting/podcastTrim/removeDuplicates` 四道旧练习仍在枚举与源码中，但已从 `visibleSteps` 隐藏；恢复旧练习步骤时跳到 `finish`。当前步骤持久化到 `skyflare.onboarding.step`，重启可恢复；「行为与快捷键」提供重置入口。
- **四道旧练习（已隐藏、源码保留）的确定性判分**位于 `Core/OnboardingModels.swift`：费用表 2 张回执共 12 个必填字段，提交时按字段显示 teardown 文案错误并要求全部通过；排日程 3 个变体（Today/Tomorrow/Scroll）每天 18 个 30 分钟时段，仅目标日存在一个全员空闲时段，Save 需选中该空闲时段（Scroll 变体的目标在 16:30，需要滚动），空选择显示 “No time selected”；播客裁剪读取 `DeadAir.m4a` 真实波形（AVAudioFile RMS 96 段，失败回退合成波形）与 AVAudioPlayer 播放，两个手柄可拖拽，剪切到人声（约 3.0–9.2s）会给出 “Keep all the audio.” 警告，只有收拢到静音边缘才判定完成；去重分类账 7 笔消费含 3 笔重复，选中正确重复项且不选唯一项才可移除，空选择/错误选择有对应提示。全部练习只在本地运行，不访问网络。
- **引导素材与许可**：`App/OnboardingMedia/` 中 `SkydiveWelcome.mov`、`OnboardingKeyboard.png`、`DeadAir.m4a`、`start.caf`/`end.caf`、`ContactSheet.jpg` 与 6 张 Stills 来自 OpenAI Skydive 拆解资源包；欢迎影片内含 “Skydive”“Design a prop” 等英文画面，键盘图保留实体键帽英文标识，均无法在应用内翻译；旧练习页源码保留英文原判分文案（页面不可达，核心状态徽标已中文化）。仅用于本机原型与内部分析，对外发布前必须替换为 Skyflare 自有图标、影片、音频与品牌文案。未引入 Metal 着色器文件（本机缺 Metal Toolchain；折纸与降落伞用 SwiftUI/Canvas 降级实现）。
- `FlareHorizon.swift` 保留可测试的 `FlareWelcome/FlareArrival/FlareSky` 开场动画组件：`WelcomeWindowProbe` 仅在窗口可见、非最小化且应用激活时触发一次（修复后台启动播完、切回前台重播的问题；macOS 27 的 `occlusionState` 不再对普通窗口报告 `.visible`，改用 `isVisible`）；不透明底色与点纹拆为静态层，`FlareSkyField` 单独遵循 `Animatable`；提供 `reduceMotion` / `waitsForVisibleActivation` 测试接缝。开启减弱动态时直接落版且无持续渲染循环（静止时约 0.03–0.09% 单核 CPU）。该组件不再挂载于新版引导首页。
- `HUDContract.ComposerPhase` 从任务快照派生 11 种状态，确认和暂停优先。状态文字仍参与部分阶段判定，修改执行文案时需同步测试。`SkyMotion.swift` 统一弹簧、渐隐、Dock 曲线和 DisplayLink 帧回调。HUDMinimize 使用公开 Dock 辅助功能信息，无法获取位置时直接显示或隐藏窗口。
- **AI 光标**：`Overlay` 用 `CursorMotion` 驱动帧时钟。中途改向走 `CursorRedirect`（保持当前位置/速度/加速度，终点速度、加速度为零），`PointerView` 固定尖头朝向，按瞬时速度绘制方向性残影（减弱动态时关闭），`pressing/dragging` 微调缩放并在拖拽时显示锚点与加宽墨迹。成功结束时若光标仍在飞行，先让该次视觉飞行自然落定再隐藏指针并淡出墨迹（最多约 0.55s）；急停/取消/失败通过 `reset()` 立即停帧、清面板、清墨迹与光标状态。跨屏移动由目标屏 DisplayLink 驱动，各屏只在光标进入自身范围时显示。实际系统输入事件与视觉动画仍然解耦。
- **原位批注**：`AnnotationEngine.place` 在目标四周/已有批注旁选择最低遮挡位置并夹紧到安全区（超大尺寸也不会越界）。`AnnotationAnchor` 观察所属 AX 窗口的移动、缩放、销毁与最小化：移动/缩放时按相对窗口的偏移重绘并跟随；关闭/最小化时移除该条。跨屏时图形画在所有相交屏幕，说明只放在与目标交集最大的屏幕，并把所有屏幕上的批注位置换算后纳入避让。长代码按 46 列定宽折行、最多 12 行并以省略号截断，避免撑宽面板。标签仍限制 480 个 UTF-16 单元，支持行内 Markdown/围栏代码并移除链接，默认点击穿透；手动批注模式可右键擦除单条，全局清除按原逻辑工作。滚动内容中的控件重定位尚未实现。
- `AgentCore.waitForActivity` 在前一快照含网页地址时取完整快照，避免浅快照缺少页面地址造成重复请求。没有扩大截图或模型上传权限。
- **Cua Driver 选型与接入**：只评估独立 `libs/cua-driver`（MIT Driver，不接整个 cua 工程，不启用 AGPL `cua-perception` 扩展）。macOS 上 `cua-driver mcp` 代理到已安装的 CuaDriver.app daemon，`cua-driver call` 每次调用需额外进程启动，因此选常驻 stdio MCP 会话（`CuaDriverSession`）。`Control.checkCuaDriver()` 与「系统权限 → Cua Driver（实验）」提供默认关闭的开关、可执行文件路径与检测按钮：连接后列出工具名，策略默认仅 `list_apps/list_windows/get_window_state/get_agent_cursor_state/get_session/get_accessibility_tree`，standard 策略另含常见指针/键盘工具但本题尚未用于执行。Cua Driver 0.79.3 已安装；`mcp --legacy-mcp` 在 0.79.x 提供 63 个 legacy 工具（默认打包接口只有 apps/computer/browser/recording 四个），桥接按白名单仅返回 6 个只读观察工具，并已用真实 CLI 完成握手与工具发现验证。驱动尚未获得自身辅助功能/屏幕录制权限，只读调用返回 `permissions_pending`；接入真实任务执行前仍需验证目标窗口绑定、接管取消、审批边界与残留按键，且必须继续经过 SafetyEngine/审批，不替换现有执行器。

### 验证记录与边界

Apple M5，macOS 27.3，Xcode 27.3，部署目标 macOS 14。Debug（bundle 隔离为 `com.onwardsight.skyflare.p0test`）与 Release（`MARKETING_VERSION=2.0-alpha`、`CURRENT_PROJECT_VERSION=7`）构建通过，Release 应用 `codesign --verify --deep --strict` 通过，`git diff --check` 通过。主检查 391，坐标 137、鼠标 133、键盘 115、OCR 97、偏好 110，合计 987 项。`PresentationChecks` 在图形会话通过，无参数验证 11 个状态、顶部锚点、避让、超大尺寸/长代码边界、帧时钟与取消；附加输出目录时生成欢迎动画、主界面、长代码批注和 10 个引导页面/过渡快照并目视检查（已修复账号页标题遮挡与日历变体选择器裁切）。欢迎影片单独验证可播放、60fps HEVC 资产加载成功、AVQueuePlayer 1 秒内播放到 1.03s。`Welcome` 帧间隔采样测得以 120Hz 面板的显示时钟在动画段平均约 77–84Hz（8.3/16.7ms 混合，偶有 25–33ms 停顿），进程 CPU 约 10–18%，动画结束后空闲约 0.03–0.09%；这些是 run loop 显示回调统计，不等同于真实呈现 FPS，也不作为 60/120 FPS 承诺。未完成真实多屏、真实权限变更、外部模型、真实 cua-driver 端到端、自动拖拽反馈与 P1 性能基准验收。

#### P0 复测（2026-12-20）

- 聚焦在本机由系统 Siri AI.app（com.apple.campo）承载。新增分支只接受系统级焦点指向该路径、进程、SpotlightSearchField 标识与 AXSearchField 子角色同时匹配的控件，沿用可见性、可输入性与 PID 校验。输入 Safari 和 System Settings 后均回读匹配，结果为应用分类的本地化名称，缺少可验证的 .app URL。保留拒绝按名称回车的限制。Safari 原先在焦点阶段回退（2851 ms），现于结果核验阶段回退（6317 ms）。这不是聚焦启动成功或性能提升。
- 固定 Planner 的 Probe/Run.swift 配合 Tests/index.html 实测一次 GET，服务端等待 9.002 秒，网页验证耗时 10474 ms，回读新增四字一次，按钮操作后验证 Lite Success。泛称浏览器、敏感审批仅离线检查，未使用线上模型。
- 主套件首次在前台变化期间重复等待断言失败，复跑 391 通过，新增共享宿主正反例后 395 通过，五个独立套件 592 通过。图形宿主验证无关播放器失败不触发降级、缺失影片触发降级；不等同于真实 HEVC 解码器故障。代码批注限制实际显示 12 行，320 pt 宽截图复验无裁边。Debug、Release 和签名复验通过。
- 普通用户实测欢迎页静音开关、预览进出、权限未授予时继续禁用与重启恢复。UI 专员检查主界面、引导及批注截图，离屏快照未完整捕获视频层和 HUD。隔离包双权限尚未通过，已去除详情中指向正式包的重置建议。仅一块屏幕。授权后完整流程、接管、快捷键、跨屏及真实模型验收待补，P1 未启动。


#### 聚焦搜索补测（历史方案，已移除访达路径）

此前在结果核验阶段回退的两个应用，本轮在 macOS 27.3 的独立启动探针中均两轮通过。系统共享宿主缺少结果 URL 时，只对已选中、属于应用分类且内置别名匹配目标的结果发送 ⌘↩。访达窗口可能保留。只在焦点属于访达、选中项路径和 bundle ID 与已解析的本机应用相符时发送一次 AXOpen，然后通过系统 AXFocusedApplication 确认目标。启动过程中若发生接管或访达核验失败则停止，不通过 NSWorkspace 重放。现有聚焦直接打开路径和定位前的系统回退独立记录。共享宿主搜索与显示访达分别留出 1.25 秒和 0.55 秒，不作为性能基准。主套件新增四项文件路径与应用身份校验，399 项通过。未重跑完整模型任务。

设计预览单独放在本地 Design/previews/index.html，不参与应用构建。五种指针、七步引导和启动页仅用于确认视觉方向。原应用仍含本地原型资源，不能作为对外发布包。

#### 本机完整原型交付（2026-12-20）

- 对照 Mac 上的 Skydive 26.1217.1002610 资源和引导拆解。引导沿用 12 步、影片、键盘及练习，渐变位置按参考调色板设置为 3%、25%、50%、72%、95%。产品文案、主窗口和模型配置保留 Skyflare 身份。未做运行画面对拍。
- 本地包在签名前补入 CUACursor.tiff、LauncherCursor.png、Accessibility.png、Screenshot.png、composer-mic.png 和 composer-dismiss.png。来源为本机 skydive-assets，仅供内部原型，不作为自有资源发布。任务光标固定 28 pt，按透明边缘设置热点 (4,5)，应用原有拖尾、按压、让权及急停保留。无资源构建回退到系统箭头及原有控件。
- 聚焦普通回车前核对选中结果，回车后核对前台 bundle ID 与路径。前期独立探针实测 Safari、系统设置和计算器。只读应用可切换到允许操作的其他程序。浏览器状态核验排除非网页的同名标签，目标缺失时仅在同一窗口、同一页面短暂复读。此前临时 28 步固定计划在修复后通过一次，不能推断真实模型成功率。本地交付时暂停测试。

#### 交接后补测（2026-12-20 晚）

- 引导：四道练习继续隐藏，`practiceSteps` 补齐四道，`restoredStep` 覆盖旧练习、openingLauncher、complete 恢复到 finish 与权限门控；账号页五个状态徽标、兜底错误、About「构建」、设置中「接口地址 / API 密钥」、Doctor 权限标题与「新手引导流程」文案均已中文化。隐藏练习页源码保留英文原判分文案，仅不可达页面仍显示原文。主离线检查 435 项通过，偏好套件 110 项通过。
- API Key：Vault 规范地址优先读取并兼容旧原始/尾斜杠账号；空密钥与空地址在写钥匙串前拒绝；-128/-25293/-25308 等状态分别提示取消、签名副本拒绝、钥匙串锁定。引导配置检查先验证地址、模型与密钥，再区分「未启用模型决策」和缺少密钥。2026-12-20 20:16 修复「保存了密钥但模型决策开关仍关闭」：保存并启用模型的按钮在写入钥匙串成功后落盘接口/模型/提供方并开启 `enabled`；更改接口地址仍会关闭并要求重新确认；发送时若未开启会给出明确日志。仅用 `SecItemCopyMatching` 查过钥匙串记录元数据（存在，账号 `https://api.deepseek.com`），未读取真实密钥内容，未发起真实模型请求。
- Cua Driver：修复 `ProcessCuaDriverTransport` 真实管道阻塞（改用 `availableData`），0.79.3 实测 `mcp --legacy-mcp` 握手为 `2025-06-18`，tools/list 63 个工具过滤为 6 个只读白名单；`list_apps` 返回 `permissions_pending`（Cua Driver 尚未获得辅助功能/屏幕录制权限）。仍不接管真实任务执行。
- 基准：新增离线 `Tests/Benchmark.swift`，15/15 通过（一次运行：定位 500 次 p50≈1.25 ms / p95≈1.71 ms；取消本地移动 p50≈44 µs；暂停门取消 p50≈62 µs；均为合成测量，不代表真实任务成功率）。
- Release（2.0-alpha / 7，localfull）构建、签名校验通过；已替换安装到 `/Applications/Skyflare.app`。真实桌面、实机 Safari/聚焦探针与真实模型请求本轮未运行（前台为哔哩哔哩，且需用户重启新副本并确认权限）。
