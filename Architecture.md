# 架构与信任边界

> 当前版本：Skyflare 1.0-alpha（曾用名 Skydive Lite）。本文描述当前源码。

Skyflare 是单进程 macOS 应用，由 20 个 Swift 源文件（App/ 与 Core/）组成，不依赖第三方包，不包含 shell、脚本执行、插件加载或远程桌面服务。UI 运行在 MainActor，任务使用 Swift Concurrency，AX 查询在任务线程执行。工程未启用 App Sandbox，使用 ad-hoc 签名。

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
| `SettingsViews.swift` | API/模型（提供方预设、Base URL、模型、钥匙串密钥）、系统权限与 Doctor 体检、性能统计、关于。 |
| `AboutView.swift` | 品牌信息（Skyflare / V1.0 alpha / GPL-3.0-only）、第三方致谢与许可文本。 |
| `Assets.xcassets` | 应用图标。 |

### Core/

| 文件 | 职责 |
| --- | --- |
| `AgentCore.swift` | 任务循环。入口校验任务（长度 ≤ 1000、非敏感/风险词），可选 InstantRouter 快路径；否则每轮 snapshots → 规划 → SafetyEngine → 确认 → 执行 → 回读验证，最多 60 步。`finish_task` 必须引用一条成功的、非预演的历史步骤，并再次确认前台未变；60 步内重复同一调用第 4 次阻断；只读失败最多交给模型重新判断 2 次。 |
| `InstantRouter.swift` | 零模型快路径。仅匹配 ≤ 80 字、无多步连接词的固定指令：打开/切换应用（经 AppCatalog 解析）、滚动、等待（50–5000 ms）、新建/全选/查找/地址栏快捷键、清除标记；任一参数未过 SafetyEngine 则放弃快路径。 |
| `ModelGateway.swift` | OpenAI 兼容 `/chat/completions` 流式客户端；提供方预设 DeepSeek、OpenAI、OpenRouter、Gemini（OpenAI 兼容）、Ollama（本机）、自定义 HTTPS；每个 SSE 流只接受 index 0 的单个工具调用；拒绝重定向；20 秒请求超时；HTTP 错误映射为中文提示。包含 Keychain `Vault`、`RunTelemetry` JSONL 与 `Config`/Metrics/Decision/StreamParser。 |
| `SafetyEngine.swift` | 19 个工具的名称、参数 Schema 与只读标记；`Call` JSON 校验；`RunMode`（drive/guide/dryRun）；敏感信息/凭据词/高风险词正则；参数完整性、范围、枚举检查；URL 限制（HTTPS 或本机 HTTP）；应用允许判断；确认策略。 |
| `PerceptionEngine.swift` | 前台应用与焦点窗口快照；AX 遍历（最多 650 个节点、36 层、约 0.9 秒，单元素 3 秒超时）；浏览器只收录网页子树并记录 `AXWebArea` URL；节点定位（`AXDOMIdentifier:` / `AXIdentifier:` / 角色:名称、模糊匹配排序、重名报错）；敏感控件分类；`LocalOCR`（ScreenCaptureKit 单窗口截图 + Vision 本地文字识别，以及供视觉模型使用的压缩 JPEG）。 |
| `ActionEngine.swift` | 工具执行。AX 优先：`AXPress`、`AXValue` 写入/回读、焦点校验、点击变化检测、Unicode 键盘输入、导航后校验主机/子域、坐标命中测试；失败时抛出具体 `Failure`。`FocusManager` 负责激活/保存恢复焦点；所有合成事件通过 `InputArbiter.postPair` 投递到目标 PID。 |
| `AppCatalog.swift` | 应用解析与限制。内置中英文别名、扫描 /Applications 等目录并缓存；`blockedBundles` 黑名单（终端、密码管理器、脚本/磁盘/监视工具等）；`viewOnlyBundles`（系统设置）；`isAllowed` 实际是「不在黑名单」。 |
| `InputArbiter.swift` | 只监听不吞事件的 CGEventTap；给自身合成事件打 `eventTag`；记录按下未释放的键鼠并在取消时释放；Esc×2（1 秒内）触发急停。`interruptOnUserInput` 默认关闭，Control 也将其固定为关闭。需要输入监控权限。 |
| `SpeechEngine.swift` | `LocalSpeechInput`：SFSpeechRecognizer（zh-CN，可用时强制本机识别）+ AVAudioEngine；按需请求语音与麦克风权限，partial 结果写入 HUD 输入框。`LocalSpeechOutput` 符合 SpeechOutput 但尚未接入调用。 |
| `Doctor.swift` | 启动前体检：辅助功能、屏幕录制、输入监控（临时 listen-only CGEventTap）、语音/麦克风权限、签名与路径稳定性（ad-hoc、DerivedData/tmp/Downloads 等易变路径）。 |
| `FrameGate.swift` | 粗粒度亮度网格帧差门控；仅在离线检查中被调用，尚未接入主流程。 |
| `Extensions.swift` | 预留集成协议；除 SpeechInput / SpeechOutput 外未使用。 |

### Tests/ 与 Probe/

- `Tests/Checks.swift`：命令行离线检查（102 项通过）；用 Mock Planner 验证参数校验、流式解析、安全策略、工具路由、定位、快路径、模式、审批、帧门控等，不访问网络。
- `Tests/index.html`：本机 Safari 实机探针页面。
- `Probe/Run.swift`：固定 Planner 的实机集成探针，不编入应用；需要终端具备辅助功能权限，会真实操作 Safari。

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

- Bundle ID：`com.onwardsight.skyflare`；产品名 `Skyflare`；版本 `1.0-alpha`（Build 6）。
- API Key：Keychain 通用密码，服务 `com.onwardsight.skyflare`，账号为 Base URL。旧 Skydive Lite 的配置与密钥不迁移。
- 偏好：UserDefaults 键 `endpoint`、`model`、`enabled`、`provider`、`telemetry`、`vision`。
- 运行轨迹：`~/Library/Application Support/Skyflare/runs/<uuid>.jsonl`（目录 0700、文件 0600）。
- 应用未启用沙盒，未签名分发的应用每次重编会改变 CDHash，可能使系统权限失效。

## 构建配置与已知缺口

- `Skyflare.xcodeproj`：App/ 与 Core/ 使用文件系统同步分组；Tests/、Probe/ 不在 target 中。`MACOSX_DEPLOYMENT_TARGET = 14.0`、`SWIFT_VERSION = 5.0`、`ENABLE_APP_SANDBOX = NO`、生成的 Info.plist 已配置麦克风与语音识别用途说明。
- 尚未接入：`FrameGate`、本地 TTS、`Extensions.swift` 中的 BargeIn/LiveVision/Coordination/LongTermMemory/Workflow/DesktopClient、`SafetyEngine.evaluate`；`AgentCore.expectedWindow` 只赋值不读取；`InputArbiter.interruptOnUserInput` 生产路径固定为 false。
