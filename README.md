<!-- Skyflare — Control, reimagined. -->
<p align="center">
  <img src="docs/assets/poster-wide.jpg" width="100%" alt="Skyflare — Control, reimagined. 横版宣传海报">
</p>

<p align="center">
  <a href="https://github.com/Onwardsight/Skyflare/actions/workflows/ci.yml"><img src="https://github.com/Onwardsight/Skyflare/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-456419?style=flat-square&amp;labelColor=1B2F14" alt="License: GPL-3.0-only"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-456419?style=flat-square&amp;labelColor=1B2F14" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-5-456419?style=flat-square&amp;labelColor=1B2F14" alt="Swift 5">
  <img src="https://img.shields.io/badge/status-2.0.0-456419?style=flat-square&amp;labelColor=1B2F14" alt="2.0.0">
</p>

<h3 align="center">把目标说清楚，剩下的交给它。</h3>

<p align="center">
  Skyflare 是面向 macOS 的开源桌面控制 Agent。<br>
  用一句话，或一段语音，说出你要做什么——它读懂当前窗口，调用你自己选择的模型，<br>
  在安全闸门与你的确认之后操作界面，并把每一步画在屏幕上。
</p>

<p align="center">
  <a href="#为什么是-skyflare">为什么是 Skyflare</a> ·
  <a href="#工作原理">工作原理</a> ·
  <a href="#完整操作指南">完整操作指南</a> ·
  <a href="#安全与隐私">安全与隐私</a> ·
  <a href="#开发与验证">开发与验证</a> ·
  <a href="#参与贡献">参与贡献</a>
</p>

> [!CAUTION]
> **内置新手引导页面目前有已知问题，请不要按照应用内的引导页操作。** 首次启动如进入引导页，请忽略其中的权限步骤，按下方 [完整操作指南](#完整操作指南) 手动完成系统授权与模型配置，再回到应用点击「重新检查权限」继续。应用内引导页对 macOS 27.3 及以上的辅助功能权限和「录屏与屏幕捕捉」位置说明不准确。

> [!WARNING]
> **2.0.0 —— 请先读再装。** Skyflare 没有沙盒，能读取辅助功能树并注入系统级键鼠事件；模型端点会收到任务目标和窗口上下文（开启 vision 时含窗口截图）。请只在可分享的窗口使用云端模式，不要用于无人值守、交易、凭据或敏感文档。

> [!NOTE]
> **为什么没有 Apple 公证？** 开发者是一名初中生，目前没有能力购买 Apple 的付费开发者账号和公证证书，因此本应用使用 ad-hoc 签名、没有经过 Apple 公证。首次打开时 macOS 可能会拦截并提示“无法验证开发者”或“可能包含恶意软件”，这并不代表它是恶意软件。请只从本仓库的 [GitHub Releases](https://github.com/Onwardsight/Skyflare/releases) 下载，并用同目录的 `.dmg.sha256` 校验文件完整性；被拦截时的打开方法见下方[完整操作指南](#完整操作指南)。

## 为什么是 Skyflare

<table>
  <tr>
    <td width="33%" valign="top">
      <h3>说一句，就开干</h3>
      <p>悬浮输入条支持文字与语音听写。<code>⌃Space</code> 随时唤出，<code>⌘↩</code> 开始，<code>⇧⌘Esc</code> 急停。它在你正在使用的窗口上工作，不必切换上下文。</p>
    </td>
    <td width="33%" valign="top">
      <h3>每一步都看得见</h3>
      <p>指针沿曲线滑向目标并标注动作；椭圆、矩形、箭头、下划线、高亮与文字由它直接画在真实屏幕上。打开手动批注，你也能随时圈出来。</p>
    </td>
    <td width="33%" valign="top">
      <h3>快，不必等模型</h3>
      <p>打开或切换应用、滚动、等待、清除标记、常用快捷键等固定指令由本地 InstantRouter 直达，不产生模型请求（仍需先在设置中启用模型配置）；其余任务才交给模型逐步决策。</p>
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <h3>三种模式，先看再做</h3>
      <p><strong>Drive</strong> 代操、<strong>Guide</strong> 只读引导、<strong>Dry-run</strong> 预演。每个工具都有可读的目的与预期；有副作用的动作先征求你的确认，确认浮窗不会抢走焦点。</p>
    </td>
    <td width="33%" valign="top">
      <h3>安全写进每一步</h3>
      <p>可见密码框或凭据控件会阻断整窗，敏感标签被丢弃，含风险词的任务启动即拒绝；可操作应用采用黑名单（终端、密码管理器、脚本工具等不可操作）。API Key 只存系统钥匙串。</p>
    </td>
    <td width="33%" valign="top">
      <h3>你的模型，你的数据</h3>
      <p>DeepSeek、OpenAI、OpenRouter、Gemini、Ollama，或任意 OpenAI 兼容 HTTPS 端点。窗口截图默认不上传；本地 OCR 的识别结果不会离开电脑。</p>
    </td>
  </tr>
</table>

<p align="center"><sub>纯原生 SwiftUI + AppKit · 零第三方依赖 · 19 个本地工具 · 最多 60 步闭环</sub></p>

## 工作原理

| 步骤 | 发生什么 |
| --- | --- |
| **你** | 用文字或语音说出目标，Skyflare 读取当前前台窗口。 |
| **感知** | Accessibility 树快照 + 按需本地 OCR，得到窗口、控件与焦点状态。 |
| **决策** | 你配置的模型从 19 个本地工具中选择 1 个，并给出目的与预期结果。 |
| **闸门** | `SafetyEngine` 检查参数与敏感信息；有副作用的操作等待你确认。 |
| **执行 · 回读** | `ActionEngine` 用 AX 或合成键鼠执行，随后回读验证；新状态进入下一轮。 |

**看 → 想 → 拦 → 做 → 验。** 每一轮，Skyflare 重新读取前台窗口，把文本化状态交给你配置的模型；模型每轮只能从 19 个本地工具里选 1 个，并说明目的与预期。参数先经过 `SafetyEngine` 校验，按需由你确认，然后才由 `ActionEngine` 通过 Accessibility 或合成键鼠执行；执行后回读验证，再进入下一轮。只有引用了一条真实的成功步骤，`finish_task` 才算数。

任务最多 **60 步 / 600 秒**，单个工具 **10 秒**；重复到第 4 次的调用会被阻断。完整模块、敏感信息处理与已知限制见 [Architecture.md](Architecture.md)。

## 完整操作指南

> [!CAUTION]
> **再次提醒：内置新手引导页面目前有已知问题，请不要按照应用内的引导页操作。** 尤其是权限步骤：macOS 27.3 及以上的实际系统设置界面与引导页提示不一致。首次启动若停在引导页，请直接按下面步骤在系统设置中手动授权并配置模型；返回应用后点击「重新检查权限」或退出重开即可。

### 1. 安装（DMG）

1. 从 [GitHub Releases](https://github.com/Onwardsight/Skyflare/releases) 下载最新版 `Skyflare-*.dmg` 以及同名 `.dmg.sha256` 文件。
2. 可选校验：把 `.dmg.sha256` 与 DMG 放在同一目录，运行 `shasum -a 256 -c Skyflare-*.dmg.sha256`。
3. 打开 DMG，把 **Skyflare.app** 拖入 **Applications（应用程序）**，然后推出 DMG。
4. 本版本使用 ad-hoc 签名，未经 Apple 公证（开发者是初中生，暂无条件购买 Apple 付费公证证书，详见顶部说明）。首次打开若被系统拦截：前往「系统设置 → 隐私与安全性」，点击「仍要打开」；或右键 App →「打开」；也可在终端执行：`xattr -dr com.apple.quarantine /Applications/Skyflare.app`。
5. 请始终从 `/Applications/Skyflare.app` 启动，不要同时运行多个 Skyflare 副本或旧版备份，否则它们会共享偏好、钥匙串条目和全局快捷键。

### 2. 手动授予系统权限（macOS 27.3 及以上）

> 内置引导页会打开系统设置，但其中的说明与 macOS 27.3+ 的实际界面不一致，**请不要按引导页操作**，以本节为准。

1. 打开 **系统设置 → 隐私与安全性**。
2. **辅助功能**：
   - 点击/进入「辅助功能」。
   - **在 macOS 27.3 及以上版本，点击「辅助功能」后，要勾选其中的所有权限开关**（不要只开第一个，也不要漏掉任何子项）。
   - 如果列表中没有 Skyflare：点击「+」，选择 `/Applications/Skyflare.app` 添加。若同时看到旧副本或备份，请删除旧条目，只授权当前 `/Applications/Skyflare.app`。
3. **录屏与屏幕捕捉**：
   - 在「隐私与安全性」页面，**点击前面的「录屏与屏幕捕捉」**。
   - **注意：不是点击它下面的「系统录音」**。录屏权限与麦克风/系统录音权限是两个不同入口，点错不会获得录屏权限。
   - 找到 Skyflare 并打开开关；如果系统提示需要退出并重新打开应用，按提示操作。
4. **输入监控（可选）**：用于 `Esc×2` 急停与物理键鼠接管；不开启时仍可使用 `⇧⌘Esc` 和界面上的停止按钮。
5. **麦克风与语音识别（可选）**：只有点击麦克风按钮或使用语音快捷键时才需要。
6. 回到 Skyflare：
   - 若仍在权限页，点击「重新检查权限」，等两项权限都显示已授权后再点「继续」。
   - 若已进入主界面，在侧边栏「系统权限 → 重新检测」中确认辅助功能与屏幕录制均已授权。
   - 若系统设置里已打开但仍显示未授权：完全退出 Skyflare 后重新打开；仍不行就在系统设置中移除旧的 Skyflare 条目，再用「+」重新添加 `/Applications/Skyflare.app`。不要重置其他应用的权限。

| 权限 | 用途 |
| --- | --- |
| 辅助功能 | 进入真实任务前必需，用于定位控件、点击和输入；macOS 27.3+ 需勾选其中所有权限 |
| 录屏与屏幕捕捉 | 进入真实任务前必需，用于按需截图、本地 OCR；位置在前面的「录屏与屏幕捕捉」，不是「系统录音」 |
| 输入监控 | 可选；Esc×2 急停；未授权时仍可使用 `⇧⌘Esc` 与停止按钮 |
| 麦克风与语音识别 | 可选；点击悬浮条麦克风后才请求，用于语音听写 |

> [!NOTE]
> **重新构建后如果权限失效**：ad-hoc 签名的 CDHash 每次构建都会变化，系统可能要求重新授权。需要稳定的权限时，请改用固定签名证书并安装到固定位置（如 `/Applications`）。
>
> **从旧版 Skydive Lite 升级**：bundle ID 与钥匙串服务已改为 `com.onwardsight.skyflare`，旧配置与密钥不会自动迁移，需要重新填写一次。

### 3. 配置模型与 API 密钥

1. 引导页的其余页面可按提示点「继续」/「暂不使用语音」/「打开 Skyflare」进入主界面（但不要按其中的权限说明操作）；进入主界面后打开左侧「API 与模型」。
2. 选择「预设」（DeepSeek、OpenAI、OpenRouter、Gemini、Ollama 本机或自定义 HTTPS），确认「接口地址」与「模型」。
3. 在「API 密钥」中填入你的密钥，点击 **「保存并启用模型」**。
   - 新版会在密钥写入钥匙串成功后自动打开「允许所有任务使用云端/本地模型决策」，并提示“密钥已保存到钥匙串，并已启用模型决策”。
   - 如果之后修改了「接口地址」，模型决策会自动关闭；需要保存新接口对应的密钥并重新确认。
   - 如果发送任务时看到「模型决策尚未开启」或「未配置」：打开「决策与轨迹」中的「允许所有任务使用云端/本地模型决策」，或重新点击「保存并启用模型」。
4. 密钥只保存在 macOS 钥匙串（服务 `com.onwardsight.skyflare`，账号为规范化后的接口地址），不会写入项目文件或 README。若系统弹出钥匙串访问确认，请选择「始终允许」；如果提示签名副本或无权限，退出旧副本后在当前应用重新保存一次密钥。
5. 点击引导页的「检查配置」或直接发送任务测试；如失败，请根据界面给出的中文错误检查接口地址、模型名称、账户额度和网络。

### 4. 使用悬浮栏与主界面

- `⌃Space` 显示或隐藏悬浮栏，`⌘↩` 发送任务，`⇧⌘Esc` 急停；`Esc×2`（需输入监控）也可急停，悬浮栏内也有停止按钮。
- 主界面左侧依次为：任务、近期任务、运行日志，以及设置项（API 与模型、行为与快捷键、系统权限、性能统计、关于）。
- 输入任务后可切换模式：**执行**（真实操作）、**引导**（只读引导，由你手动操作）、**预演**（只规划不执行）。
- 有副作用的操作会弹出确认浮窗（15 秒倒计时，超时视为跳过）；运行时可以暂停、继续、追加要求或停止。任务完成后可在「近期任务」追问，仅保留当前进程最近 8 条摘要。
- 首次启动或升级后，建议先做一个小任务验证权限、模型与密钥是否都正常。

### 5. 常见问题

- **引导页让我点的开关和系统设置对不上**：以本指南第 2 节为准；辅助功能要勾选全部权限，录屏要点击前面的「录屏与屏幕捕捉」而不是下面的「系统录音」。
- **保存了 API 密钥但发送任务仍提示未配置**：确认「允许所有任务使用云端/本地模型决策」已打开，或重新点击「保存并启用模型」；更改接口地址后需要重新确认。
- **新版安装后权限失效**：ad-hoc 签名每次重建都会改变签名哈希，需要为新副本重新授权；不要删除其他应用的权限。
- **公开发布包与本地原型版的区别**：公开仓库和公开 DMG 不包含仅限本机体验的第三方 Skydive 影片、键盘图、音频、Stills 以及额外光标图标；缺失处会使用内置回退样式和 macOS 系统箭头。

## 安全与隐私

Skyflare 把界面状态发给你自己配置的模型端点（仅 HTTPS；Ollama 与本机服务允许 `127.0.0.1` / `localhost`），所以**模型能看到什么**应当由你决定：

<table>
  <tr>
    <th align="left">发送给模型（你配置的端点）</th>
    <th align="left">留在本机</th>
  </tr>
  <tr>
    <td valign="top">任务目标、前台应用名与窗口标题</td>
    <td valign="top">API Key（系统钥匙串，服务 <code>com.onwardsight.skyflare</code>）</td>
  </tr>
  <tr>
    <td valign="top">至多 64 个控件的角色、标签、位置、焦点与状态（凭据控件会阻断整窗）</td>
    <td valign="top">本地 OCR 文本、屏幕标记与手动批注</td>
  </tr>
  <tr>
    <td valign="top">显示器几何信息与最近 12 条工具结果</td>
    <td valign="top">可选的运行轨迹 JSONL（默认关闭，不含截图）</td>
  </tr>
  <tr>
    <td valign="top">开启「发送压缩窗口截图」且窗口非敏感时的 JPEG（默认关闭）</td>
    <td valign="top">截图数据不落盘</td>
  </tr>
</table>

- 没有 App Sandbox，也没有独立策略引擎；敏感词与风险词过滤是启发式规则，可能漏判，也可能误杀正常任务。
- 可操作应用是**黑名单**而不是白名单；除终端、密码管理器、脚本/磁盘工具等之外的应用默认可被操作。
- 系统已接收的键鼠事件无法可靠回滚；点击类工具会在观察到界面变化后停止，不确定的副作用不会被盲目重放。
- 第三方模型服务的数据处理策略由该服务决定。安全细节与漏洞报告方式见 [SECURITY.md](SECURITY.md)。

> [!CAUTION]
> 这是一个 2.0.0 项目，仍不是生产级产品，尚未完成真实云端账号的系统性验收。不要用它处理交易、凭据、敏感文档，或让它无人值守地运行。

## 开发与验证

### 从源码运行（开发）

- macOS 14.0 或更新版本（当前在 macOS 27.3 / Xcode 27.3 上验证）
- Xcode；工程默认使用 ad-hoc 签名，不需要开发者账号

~~~sh
git clone https://github.com/Onwardsight/Skyflare.git
cd Skyflare
open Skyflare.xcodeproj
~~~

在 Xcode 工具栏选择 **Skyflare → My Mac**，按 ⌘R 运行；或执行：

~~~sh
xcodebuild -project Skyflare.xcodeproj -target Skyflare -configuration Release build
~~~

### 离线检查与基准

~~~sh
# 离线检查：不访问网络、不操作真实应用（主套件 435 项）
swiftc Core/*.swift Tests/Checks.swift -o /tmp/skyflare-check && /tmp/skyflare-check
# 离线基准与规则检查：合成输入与假事件接收器，不读桌面、网络或钥匙串（15 个场景）
swiftc Core/*.swift Tests/Benchmark.swift -o /tmp/skyflare-bench && /tmp/skyflare-bench
~~~

CI 在每次 push / PR 时运行离线检查与未签名 Debug 构建。需要终端辅助功能权限的实机探针位于 `Probe/`，会真实操作 Safari（输出一行 JSON：`ok`、失败原因与耗时），详见源码。

| 目录 | 内容 |
| --- | --- |
| `App/` | SwiftUI / AppKit 界面、悬浮条、覆盖层、设置与 About |
| `Core/` | 任务循环、模型网关、感知、动作、安全、语音与体检 |
| `Tests/` / `Probe/` | 离线检查与实机集成探针 |
| `docs/assets/` | README 顶部的横版海报（由原始设计稿等比缩放） |
| [Architecture.md](Architecture.md) | 当前架构、模块地图与信任边界 |

<details>
<summary><b>2.0.0 已知缺口</b></summary>

- 本地 TTS（`LocalSpeechOutput`）尚未接入，语音输入只写入悬浮条文本框。
- `FrameGate`、`Extensions.swift` 中的 BargeIn / LiveVision / Coordination / LongTermMemory / Workflow / DesktopClient 协议与 `SafetyEngine.evaluate` 尚未接入主流程。
- Drive 模式已启用物理键鼠抢占让权（点击 Skyflare 自己的 HUD / 确认窗、快捷键、纯鼠标移动除外）；Guide 与 Dry-run 模式不启用；Esc×2、`⇧⌘Esc` 与停止按钮仍然生效。
- 2.0.0 尚未完成真实云端账号的系统性验收；目前也没有足够样本支持任何固定任务成功率，请以实际任务与模型结果为准。
- 聚焦现在使用普通回车，不再通过访达打开。共享宿主无 URL 的结果须稳定选中并匹配应用分类与内置别名，打开后检查前台应用标识和路径。尚未全面验证其他系统版本及第三方应用。
- 本机完整版位于 Releases/Skyflare-2.0-alpha-Local，使用隔离标识 com.onwardsight.skyflare.localfull，仅供内部原型体验。额外光标和图标仅装入本地包；缺少光标资源时使用 macOS 系统箭头。
- **内置引导页已知问题**：权限说明与 macOS 27.3+ 实际界面不一致，请勿按引导页授予权限，改用上方「完整操作指南」。公开发布包不包含 `App/OnboardingMedia/` 中来自 Skydive 拆解包的影片、键盘图、音频与 Stills（相关版权归 OpenAI 所有），缺失时使用内置回退样式；本机需要体验素材时自行放在该目录。
- Cua Driver 桥接为实验功能（默认关闭）：只连接用户自行安装的独立 `cua-driver` CLI（`mcp --legacy-mcp`、stdio MCP、强制 standard 模式、只读观察工具白名单），在「系统权限」中提供连接检测与工具发现，不接管真实任务执行；Skyflare 不会自动下载或安装驱动。已用 0.79.3 实测握手与工具筛选；Cua Driver 尚未获得自己的辅助功能/屏幕录制权限，只读调用目前返回 `permissions_pending`。

</details>

## 参与贡献

欢迎 issue 与 PR。改动前请先开 issue 对齐范围；涉及模型、动作、安全边界或权限的变更，请在 PR 中说明威胁模型与验证方式，并运行离线检查。不要提交真实 API Key、个人窗口截图或本地构建产物。

## 许可证

以 **GNU General Public License v3.0 only（GPL-3.0-only）** 开源，详见 [LICENSE](LICENSE)。Copyright © 2026 OnwardSight.

Skyflare 是独立开源项目，与 OpenAI、Apple 无任何关联。架构与交互设计参考了 Freefall、Open Skydive、Ghost OS，其 MIT 许可与版权声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

<p align="center">
  <sub>Control, reimagined. · © 2026 OnwardSight · GPL-3.0-only</sub>
</p>
