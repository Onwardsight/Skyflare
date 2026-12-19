<!-- Skyflare — Control, reimagined. -->
<p align="center">
  <img src="docs/assets/poster-wide.jpg" width="100%" alt="Skyflare — Control, reimagined. 横版宣传海报">
</p>

<p align="center">
  <a href="https://github.com/Onwardsight/Skyflare/actions/workflows/ci.yml"><img src="https://github.com/Onwardsight/Skyflare/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-456419?style=flat-square&amp;labelColor=1B2F14" alt="License: GPL-3.0-only"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-456419?style=flat-square&amp;labelColor=1B2F14" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-5-456419?style=flat-square&amp;labelColor=1B2F14" alt="Swift 5">
  <img src="https://img.shields.io/badge/status-1.0%20alpha-456419?style=flat-square&amp;labelColor=1B2F14" alt="1.0 alpha">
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
  <a href="#快速开始">快速开始</a> ·
  <a href="#安全与隐私">安全与隐私</a> ·
  <a href="#开发与验证">开发与验证</a> ·
  <a href="#海报">海报</a> ·
  <a href="#参与贡献">参与贡献</a>
</p>

> [!WARNING]
> **1.0 Alpha —— 请先读再装。** Skyflare 没有沙盒，能读取辅助功能树并注入系统级键鼠事件；模型端点会收到任务目标和窗口上下文（开启 vision 时含窗口截图）。请只在可分享的窗口使用云端模式，不要用于无人值守、交易、凭据或敏感文档。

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

## 快速开始

### 环境

- macOS 14.0 或更新版本（当前在 macOS 27.3 / Xcode 27.3 / Swift 6.4.4 上验证）
- Xcode；工程使用本机 ad-hoc 签名，不需要开发者账号

```sh
git clone https://github.com/Onwardsight/Skyflare.git
cd Skyflare
open Skyflare.xcodeproj
```

1. 在 Xcode 工具栏选择 **Skyflare → My Mac**，按 `⌘R` 运行。
2. 在「系统权限与体检」中按需授权，然后到「API 与模型」填写端点、模型与 API Key，点击「保存密钥」并打开「允许所有任务使用云端/本地模型决策」。
3. 用 `⌃Space` 显示或隐藏悬浮条，`⌘↩` 执行任务，`⇧⌘Esc` 或 Esc×2 急停。

| 权限 | 用途 |
| --- | --- |
| 辅助功能 | 读取窗口控件并执行点击、输入；只打开应用或标记屏幕时不需要 |
| 屏幕录制 | 按需截图、本地 OCR，以及可选的窗口截图上传 |
| 输入监控 | Esc×2 急停；未授权时仍可使用 `⇧⌘Esc` 与停止按钮 |
| 麦克风与语音识别 | 点击悬浮条麦克风后才请求，用于语音听写 |

> [!NOTE]
> **重新构建后如果权限失效**：ad-hoc 签名的 CDHash 每次构建都会变化，系统可能要求重新授权。需要稳定的权限时，请改用固定签名证书并安装到固定位置（如 `/Applications`）。
>
> **从旧版 Skydive Lite 升级**：bundle ID 与钥匙串服务已改为 `com.onwardsight.skyflare`，旧配置与密钥不会自动迁移，需要重新填写一次。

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
> 这是一个 1.0 alpha 项目，不是生产级产品。不要用它处理交易、凭据、敏感文档，或让它无人值守地运行。

## 开发与验证

```sh
# 离线检查：不访问网络、不操作真实应用，当前 102 项全部通过
swiftc Core/*.swift Tests/Checks.swift -o /tmp/skyflare-check && /tmp/skyflare-check
```

CI 在每次 push / PR 时运行离线检查与未签名 Debug 构建。需要终端辅助功能权限的实机探针位于 `Probe/`，会真实操作 Safari，详见源码。

| 目录 | 内容 |
| --- | --- |
| `App/` | SwiftUI / AppKit 界面、悬浮条、覆盖层、设置与 About |
| `Core/` | 任务循环、模型网关、感知、动作、安全、语音与体检 |
| `Tests/` / `Probe/` | 离线检查与实机集成探针 |
| `docs/assets/` | README 使用的海报与图标（由原始设计稿等比缩放） |
| [Architecture.md](Architecture.md) | 当前架构、模块地图与信任边界 |

<details>
<summary><b>1.0 Alpha 已知缺口</b></summary>

- 本地 TTS（`LocalSpeechOutput`）尚未接入，语音输入只写入悬浮条文本框。
- `FrameGate`、`Extensions.swift` 中的 BargeIn / LiveVision / Coordination / LongTermMemory / Workflow / DesktopClient 协议与 `SafetyEngine.evaluate` 尚未接入主流程。
- 物理输入抢占让权逻辑（`InputArbiter.interruptOnUserInput`）在产品路径中关闭；当前生效的是 Esc×2、`⇧⌘Esc` 与停止按钮。
- 1.0-alpha 尚未完成真实云端账号的系统性验收。

</details>

## 海报

<p align="center">
  <img src="docs/assets/icon.png" width="72" alt="Skyflare 应用图标">
</p>

<p align="center">
  <img src="docs/assets/poster-main.jpg" width="76%" alt="Skyflare — Control, reimagined. 主视觉海报">
</p>

<p align="center">
  <img src="docs/assets/poster-vertical.jpg" width="32%" alt="Skyflare — Control, reimagined. 竖版海报">
</p>

## 参与贡献

欢迎 issue 与 PR。改动前请先开 issue 对齐范围；涉及模型、动作、安全边界或权限的变更，请在 PR 中说明威胁模型与验证方式，并运行离线检查。不要提交真实 API Key、个人窗口截图或本地构建产物。

## 许可证

以 **GNU General Public License v3.0 only（GPL-3.0-only）** 开源，详见 [LICENSE](LICENSE)。Copyright © 2026 OnwardSight.

Skyflare 是独立开源项目，与 OpenAI、Apple 无任何关联。架构与交互设计参考了 Freefall、Open Skydive、Ghost OS，其 MIT 许可与版权声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

<p align="center">
  <sub>Control, reimagined. · © 2026 OnwardSight · GPL-3.0-only</sub>
</p>
