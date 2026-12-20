// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

enum MainSection: String, CaseIterable, Identifiable {
  case console, history, models, behavior, permissions, stats, about

  var id: String { rawValue }

  var title: String {
    switch self {
    case .console: return "任务"
    case .history: return "近期任务"
    case .models: return "API 与模型"
    case .behavior: return "行为与快捷键"
    case .permissions: return "系统权限"
    case .stats: return "性能统计"
    case .about: return "关于"
    }
  }

  var icon: String {
    switch self {
    case .console: return "command"
    case .history: return "clock.arrow.circlepath"
    case .models: return "network"
    case .behavior: return "slider.horizontal.3"
    case .permissions: return "hand.raised"
    case .stats: return "chart.bar"
    case .about: return "info.circle"
    }
  }
}

struct SettingsViews: View {
  @ObservedObject var c: Control
  @State private var section: MainSection?
  @State private var behaviorTab: Int
  @State private var showProLog = false

  init(c: Control, section: MainSection = .console, behaviorTab: Int = 0) {
    self._c = ObservedObject(wrappedValue: c)
    self._section = State(initialValue: section)
    self._behaviorTab = State(initialValue: behaviorTab)
  }

  private var active: MainSection { section ?? .console }

  @Environment(\.accessibilityReduceMotion) private var still
  @Environment(\.colorScheme) private var scheme
  @Namespace private var selection
  var body: some View {
    HStack(spacing: 0) {
      sidebar.frame(width: 211)
        .background { WindowBackdrop().ignoresSafeArea() }
      Rectangle().fill(.primary.opacity(0.09)).frame(width: 1).ignoresSafeArea()
      VStack(spacing: 0) {
        HStack(spacing: 10) {
          Text(active.title).font(SkyMotion.reading(15).weight(.semibold))
          Spacer()
          if c.running && active != .console {
            Text(c.paused ? "已暂停" : c.status).lineLimit(1).foregroundStyle(.secondary)
            Button("停止", role: .destructive) { c.stop() }
          }
          Button { c.hud?.toggle() } label: {
            HStack(spacing: 7) {
              Image(systemName: "capsule")
              Text("悬浮栏")
              Text(c.shortcuts.shortcut(for: .activate).displayString)
                .foregroundStyle(.secondary).font(.caption)
            }.padding(.horizontal, 3)
          }.help("显示或隐藏悬浮栏").disabled(c.hud == nil)
        }.padding(.horizontal, 26).frame(height: 50)
        detail.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .background(Color(nsColor: .windowBackgroundColor))
    }
    .frame(minWidth: 860, idealWidth: 960, minHeight: 600, idealHeight: 660)
    .sheet(isPresented: $showProLog) { ProLogView(c: c) }
    .onChange(of: c.followUpTask?.id) { _, id in if id != nil { section = .console } }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Image("BrandIcon").resizable().scaledToFit().frame(width: 32, height: 32)
          .accessibilityHidden(true)
        Text("Skyflare").font(.custom("GoogleSansText-Medium", size: 20))
      }.padding(.leading, 8).padding(.top, 10).padding(.bottom, 24)
      navigation(.console)
      navigation(.history)
      Text("设置").font(SkyMotion.reading(12)).foregroundStyle(.secondary)
        .padding(.leading, 13).padding(.top, 25).padding(.bottom, 5)
      navigation(.models)
      navigation(.behavior)
      navigation(.permissions)
      navigation(.stats)
      Spacer()
      Button { showProLog = true } label: {
        Label("运行日志", systemImage: "terminal").frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, 13).frame(height: 36).contentShape(Rectangle())
      }.buttonStyle(.plain).foregroundStyle(.secondary).help("专业模式")
      navigation(.about)
    }.font(SkyMotion.reading(14)).padding(.horizontal, 13).padding(.vertical, 15)
  }

  private func navigation(_ item: MainSection) -> some View {
    let selected = active == item
    return Button {
      withAnimation(still ? nil : SkyMotion.settle) { section = item }
    } label: {
      HStack(spacing: 11) {
        Image(systemName: item.icon).font(.system(size: 15, weight: .medium)).frame(width: 18)
        Text(item.title)
        Spacer()
        if item == .history && !c.recentTasks.isEmpty {
          Text("\(c.recentTasks.count)").font(.caption).foregroundStyle(.secondary)
        }
        if item == .about { Text("2.0").font(.caption).foregroundStyle(.secondary) }
      }
      .padding(.horizontal, 13).frame(height: 39).contentShape(Rectangle())
      .fontWeight(selected ? .semibold : .regular)
      .foregroundStyle(selected && scheme == .light ? Color(red: 0.18, green: 0.25, blue: 0.03) : .primary)
      .background {
        if selected {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: SkyMotion.lime).opacity(scheme == .dark ? 0.19 : 0.48))
            .matchedGeometryEffect(id: "selection", in: selection)
        }
      }
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
  }

  @ViewBuilder private var detail: some View {
    switch active {
    case .console, .history: ConsoleSection(c: c, history: active == .history)
    case .models: ModelsSection(c: c)
    case .behavior: behaviorSection
    case .permissions: PermissionsSection(c: c)
    case .stats: StatsSection(c: c)
    case .about: AboutView()
    }
  }

  private var behaviorSection: some View {
    VStack(spacing: 0) {
      Picker("设置分类", selection: $behaviorTab) {
        Text("行为偏好").tag(0)
        Text("快捷键").tag(1)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .padding(.horizontal, 18)
      .padding(.top, 12)
      .padding(.bottom, 4)
      if behaviorTab == 0 {
        BehaviorSettingsView(preferences: c.preferences)
      } else {
        ShortcutSettingsView(preferences: c.shortcuts)
      }
    }
  }
}

// MARK: - Console

private struct ConsoleSection: View {
  @ObservedObject var c: Control
  let history: Bool
  @FocusState private var inputFocused: Bool
  @State private var addition = ""
  @State private var showTechnical = false
  @State private var showActions = false
  @Environment(\.accessibilityReduceMotion) private var still
  @Environment(\.colorScheme) private var scheme
  private var empty: Bool { c.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var hasActivity: Bool { !c.logs.isEmpty || c.running || c.operationLog.last?.log.level == .warning }

  var body: some View {
    Group {
      if history {
        if c.recentTasks.isEmpty {
          ContentUnavailableView("还没有任务记录", systemImage: "clock.arrow.circlepath",
            description: Text("完成任务后，可以在这里查看结果或继续追问。"))
        } else {
          ScrollView {
            VStack(spacing: 14) {
              HStack { Spacer(); Button("清空记录") { c.clearRecentTasks() }.disabled(c.running) }
              ForEach(c.recentTasks.reversed()) { task in
                recentRow(task)
                Divider()
              }
            }.padding(28).frame(maxWidth: 740)
          }
        }
      } else {
        VStack(spacing: 0) {
          if !hasActivity {
            Spacer(minLength: 0)
            FlareHorizon()
            Text("想让我做什么？").font(SkyMotion.reading(27).weight(.semibold))
              .padding(.bottom, 27)
          }
          composer.padding(.horizontal, 42).frame(maxWidth: 730)
          if hasActivity {
            activity.padding(.top, 22).padding(.horizontal, 46).frame(maxWidth: 730)
          } else {
            Spacer(minLength: 0)
            HStack(spacing: 6) {
              Text("紧急停止")
              Text("⇧ ⌘ Esc").font(.system(size: 11, weight: .medium, design: .rounded))
            }.foregroundStyle(.secondary).font(.caption).padding(.bottom, 22)
          }
        }
        .animation(still ? nil : SkyMotion.fade, value: hasActivity)
        .onChange(of: c.followUpTask?.id, initial: true) { _, id in
          if id != nil { inputFocused = true }
        }
      }
    }.onChange(of: c.running) { _, running in if !running { addition = "" } }
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let task = c.followUpTask {
        HStack {
          Label(task.goal, systemImage: "arrowshape.turn.up.left").lineLimit(1)
          Spacer()
          Button("取消追问") { c.followUpTask = nil }.controlSize(.small)
        }.foregroundStyle(.secondary)
      }
      if c.running {
        HStack {
          if !c.paused { ProgressView().controlSize(.small) }
          Text(c.paused ? "已暂停" : c.status).lineLimit(2).font(.headline)
          Spacer()
          Button(c.paused ? "继续" : "暂停") { c.togglePause() }
          Button("停止", role: .destructive) { c.stop() }
        }
        HStack {
          TextField("追加要求…", text: $addition).onSubmit { submitAddition() }
          Button("追加") { submitAddition() }
            .disabled(addition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      } else {
        TextField(c.followUpTask == nil ? "描述任务，或问问屏幕上的内容…" : "继续追问…",
                  text: $c.input, axis: .vertical)
          .textFieldStyle(.plain).font(SkyMotion.reading(16)).focused($inputFocused)
          .lineLimit(2...6).padding(.horizontal, 4).padding(.top, 5)
          .onSubmit { if !empty && c.permissionsReady && !c.running { c.submitFromConsole() } }
        HStack(spacing: 12) {
          Picker("模式", selection: $c.mode) {
            Text("执行").tag(RunMode.drive)
            Text("引导").tag(RunMode.guide)
            Text("预演").tag(RunMode.dryRun)
          }.pickerStyle(.segmented).labelsHidden().frame(width: 174)
          Spacer()
          Button { c.toggleVoice() } label: {
            Image(systemName: c.listening ? "stop.circle" : "mic")
              .font(.system(size: 17)).foregroundStyle(c.listening ? Color.red : .secondary)
              .frame(width: 30, height: 32).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityLabel(c.listening ? "停止听写" : "语音输入")
          Button { c.submitFromConsole() } label: {
            Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
              .foregroundStyle(.black).frame(width: 34, height: 34)
              .background(Color(nsColor: SkyMotion.lime), in: Circle())
          }.buttonStyle(.plain).disabled(empty || !c.permissionsReady)
            .help("开始任务 ⌘↩").accessibilityLabel("开始任务").keyboardShortcut(.return, modifiers: .command)
        }
      }
    }
    .padding(16)
    .background {
      RoundedRectangle(cornerRadius: 23, style: .continuous)
        .fill(Color(nsColor: .textBackgroundColor).opacity(scheme == .dark ? 0.68 : 0.94))
        .shadow(color: .black.opacity(0.055), radius: 14, y: 6)
    }
    .overlay {
      RoundedRectangle(cornerRadius: 23, style: .continuous)
        .strokeBorder(inputFocused ? Color(nsColor: SkyMotion.lime) : .primary.opacity(0.12),
                      lineWidth: inputFocused ? 1.5 : 0.75).allowsHitTesting(false)
    }
  }

  private var activity: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if let latest = c.operationLog.last {
          operationRow(latest.log, time: latest.time).textSelection(.enabled)
        }
        if c.operationLog.count > 1 {
          DisclosureGroup("之前的操作", isExpanded: $showActions) {
            ForEach(c.operationLog.dropLast().suffix(30).reversed()) { item in
              operationRow(item.log, time: item.time)
            }
          }
        }
        DisclosureGroup("技术细节", isExpanded: $showTechnical) {
          VStack(alignment: .leading, spacing: 6) {
            Text("请求 \(c.metrics.requests) 次 · Token \(c.metrics.tokens) · 工具 \(c.metrics.toolMS) 毫秒 · 总耗时 \(c.metrics.totalMS) 毫秒")
            ForEach(Array(c.logs.enumerated()), id: \.offset) { _, line in
              Text(line).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        }.foregroundStyle(.secondary)
      }.padding(.bottom, 24)
    }
  }

  private func submitAddition() {
    let text = addition.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    if c.appendRequirement(text) { addition = "" }
  }

  private func operationRow(_ log: ConciseLogEntry, time: Date) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: icon(log.level))
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(color(log.level))
        .frame(width: 18, height: 18)
      VStack(alignment: .leading, spacing: 2) {
        Text(log.title).fixedSize(horizontal: false, vertical: true)
        if let detail = log.detail, !detail.isEmpty {
          Text(detail).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 8)
      Text(time, format: .dateTime.hour().minute())
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
    .padding(.vertical, 2)
  }

  private func recentRow(_ task: RecentTask) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: outcomeIcon(task.outcome))
        .foregroundStyle(outcomeColor(task.outcome))
        .frame(width: 18, height: 18)
      VStack(alignment: .leading, spacing: 2) {
        Text(task.goal).fontWeight(.medium).lineLimit(2)
        Text(task.summary).font(.callout).foregroundStyle(.secondary).lineLimit(3)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      VStack(alignment: .trailing, spacing: 4) {
        Text(task.finishedAt, format: .dateTime.hour().minute())
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        Button("追问") { c.beginFollowUp(task) }.disabled(c.running)
          .controlSize(.small)
          .help("针对这条任务的结果继续提问")
      }
    }
    .padding(.vertical, 2)
  }

  private func icon(_ level: ConciseLogEntry.Level) -> String {
    switch level {
    case .info: return "info.circle"
    case .action: return "arrow.turn.down.right"
    case .success: return "checkmark.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    case .failure: return "xmark.octagon.fill"
    case .answer: return "bubble.left.and.bubble.right.fill"
    }
  }

  private func color(_ level: ConciseLogEntry.Level) -> Color {
    switch level {
    case .info: return .secondary
    case .action: return .accentColor
    case .success: return .green
    case .warning: return .orange
    case .failure: return .red
    case .answer: return .accentColor
    }
  }

  private func outcomeIcon(_ outcome: TaskOutcome) -> String {
    switch outcome {
    case .completed: return "checkmark.circle.fill"
    case .answered: return "bubble.left.fill"
    case .stopped: return "stop.circle"
    case .failed: return "exclamationmark.triangle.fill"
    }
  }

  private func outcomeColor(_ outcome: TaskOutcome) -> Color {
    switch outcome {
    case .completed: return .green
    case .answered: return .accentColor
    case .stopped: return .secondary
    case .failed: return .orange
    }
  }
}

// MARK: - Models / API

struct ModelsSection: View {
  @ObservedObject var c: Control
  @AppStorage("endpoint") var base = ProviderPreset.deepseek.defaultBase
  @AppStorage("model") var model = ProviderPreset.deepseek.defaultModel
  @AppStorage("enabled") var enabled = false
  @AppStorage("provider") var providerRaw = ProviderPreset.deepseek.rawValue
  @AppStorage("telemetry") var telemetry = false
  @AppStorage("vision") var sendVision = false
  @AppStorage("visionModel") var visionModel = ""
  @AppStorage("visionBase") var visionBase = ""
  @AppStorage("multiDisplayOverview") var multiDisplayOverview = false
  @State private var visionKey = ""
  @State private var visionFeedback = ""
  @State private var key = ""
  @State private var feedback = ""

  private var provider: Binding<ProviderPreset> {
    Binding(
      get: { ProviderPreset(rawValue: providerRaw) ?? .deepseek },
      set: { next in
        providerRaw = next.rawValue
        base = next.defaultBase
        model = next.defaultModel
        c.provider = next
      }
    )
  }

  var body: some View {
    Form {
      Section("模型提供方") {
        Picker("预设", selection: provider) {
          ForEach(ProviderPreset.allCases, id: \.self) { p in
            Text(p.rawValue).tag(p)
          }
        }
        TextField("接口地址", text: $base, prompt: Text("例如 https://api.deepseek.com"))
        TextField("模型", text: $model)
        SecureField("API 密钥", text: $key, prompt: Text("仅保存在钥匙串"))
        HStack {
          Button("保存并启用模型") {
            do {
              let selected = provider.wrappedValue
              _ = try Config(base: base, model: model, provider: selected).endpoint()
              try Vault.save(key, base: base)
              // Persist the exact UI configuration and turn on model decisions, so saving a
              // key never leaves the app in a "saved but disabled" state without explanation.
              // Write UserDefaults directly so @AppStorage's base onChange does not re-disable.
              UserDefaults.standard.set(base, forKey: "endpoint")
              UserDefaults.standard.set(model, forKey: "model")
              UserDefaults.standard.set(selected.rawValue, forKey: "provider")
              enabled = true
              key = ""
              feedback = "密钥已保存到钥匙串，并已启用模型决策"
            } catch { feedback = error.localizedDescription }
          }.disabled(key.isEmpty)
          if !feedback.isEmpty {
            Text(feedback).font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      Section("决策与轨迹") {
        Toggle("允许所有任务使用云端/本地模型决策", isOn: $enabled)
        Text("开启后任务才会调用模型；保存 API 密钥会自动开启。更改接口地址后会重新关闭，需要再次确认。")
          .font(.caption).foregroundStyle(.secondary)
        Toggle("向支持视觉的模型发送压缩窗口截图（需录屏权限）", isOn: $sendVision)
        if sendVision {
          TextField("视觉模型", text: $visionModel, prompt: Text("留空使用主模型"))
          TextField("视觉接口", text: $visionBase, prompt: Text("留空沿用主接口"))
            .onChange(of: visionBase) { _, _ in
              visionKey = ""
              visionFeedback = ""
            }
          if !visionBase.isEmpty && visionBase != base {
            SecureField("视觉 API 密钥", text: $visionKey, prompt: Text("独立保存到钥匙串"))
            HStack {
              Button("保存视觉密钥") {
                do {
                  let config = try Config(
                    base: base, model: model, enableVision: true, visionModel: visionModel,
                    visionBase: visionBase
                  ).locatorConfig()
                  _ = try config.endpoint()
                  try Vault.save(visionKey, base: config.base)
                  visionKey = ""
                  visionFeedback = "视觉密钥已保存"
                } catch { visionFeedback = error.localizedDescription }
              }.disabled(visionKey.isEmpty)
              Text(visionFeedback).font(.caption)
            }
          }
          Text("填写视觉模型后，仅在找不到点击目标时向该模型发送窗口截图。留空时每轮向主模型发送截图。")
            .font(.caption).foregroundStyle(.secondary)
          Toggle("向主模型附加多屏总览（大视图 + 缩略图，可能包含其他窗口）", isOn: $multiDisplayOverview)
          Text("仅当主模型接收截图（视觉模型留空）且连接了多台显示器时生效；失败时自动跳过。总览会捕获所有显示器上的可见窗口，不确定时请保持关闭。")
            .font(.caption).foregroundStyle(.secondary)
        }
        Toggle("记录运行轨迹（JSONL，不含截图）", isOn: $telemetry)
          .onChange(of: telemetry) { _, val in c.telemetryEnabled = val }
        Text("模型会收到任务、应用名、部分控件与近期操作。请勿在含敏感信息窗口启用。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .disabled(c.running)
    .onChange(of: base) { _, _ in
      enabled = false
      sendVision = false
      feedback = "接口地址已更改：请保存新接口的密钥，并重新开启模型决策"
      key = ""
    }
  }
}

// MARK: - Permissions

private struct PermissionsSection: View {
  @ObservedObject var c: Control
  @State private var cuaEnabled = false
  @State private var cuaPath = ""

  var body: some View {
    Form {
      Section("启动前体检") {
        ForEach(c.doctorReport.items) { item in
          HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
              .foregroundStyle(item.ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
              Text(item.title).fontWeight(.medium)
              Text(item.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
      }
      Section("操作") {
        HStack(spacing: 10) {
          Button {
            PermissionCenter.requestAccessibilityPrompt()
            openPrivacyPane("Accessibility")
          } label: {
            Label("打开辅助功能设置", systemImage: "arrow.up.forward.app")
          }
          Button {
            _ = PermissionCenter.requestScreenRecording()
            openPrivacyPane("ScreenCapture")
          } label: {
            Label("打开屏幕录制设置", systemImage: "arrow.up.forward.app")
          }
          Button {
            c.refreshPermissions(explicit: true)
          } label: {
            Label(c.permissionsChecking ? "正在检测…" : "重新检测", systemImage: "arrow.clockwise")
          }
          .disabled(c.permissionsChecking)
          if c.permissionsChecking { ProgressView().controlSize(.small) }
        }
      }
      Section("Cua Driver（实验）") {
        Toggle("启用独立 Cua Driver 桥接", isOn: Binding(
          get: { cuaEnabled },
          set: { value in
            cuaEnabled = value
            UserDefaults.standard.set(value, forKey: "cuaDriverEnabled")
            if value { c.checkCuaDriver() } else { c.disconnectCuaDriver() }
          }))
        TextField("cua-driver 可执行文件路径（留空自动查找）", text: Binding(
          get: { cuaPath },
          set: { value in
            cuaPath = value
            UserDefaults.standard.set(value, forKey: "cuaDriverPath")
          }))
        .textFieldStyle(.roundedBorder).font(.system(.caption, design: .monospaced))
        HStack(spacing: 10) {
          Button {
            c.checkCuaDriver()
          } label: {
            Label(c.cuaDriverChecking ? "正在连接…" : "检测驱动", systemImage: "cable.connector")
          }
          .disabled(c.cuaDriverChecking || !cuaEnabled)
          if c.cuaDriverChecking { ProgressView().controlSize(.small) }
          if !c.cuaDriverStatus.isEmpty {
            Text(c.cuaDriverStatus).font(.caption).foregroundStyle(.secondary).lineLimit(2)
          }
        }
        Text("只连接你自己安装的 libs/cua-driver 独立 CLI（cua-driver mcp --legacy-mcp，stdio，旧版工具面兼容）。不自动下载或安装；强制 standard 权限模式，不启用感知扩展，默认仅允许只读工具，目前不会接管真实任务执行。Cua Driver 需单独获得辅助功能与屏幕录制权限后才能返回桌面数据。")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if !c.doctorReport.otherCopies.isEmpty {
        Section("其他同名副本") {
          ForEach(c.doctorReport.otherCopies, id: \.self) { path in
            Text(path).font(.system(.caption, design: .monospaced))
              .foregroundStyle(.secondary).textSelection(.enabled)
          }
          Text("系统设置里可能同时出现多个 Skyflare，请确认授权的是当前副本：\(c.doctorReport.bundlePath)")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .formStyle(.grouped)
    .onAppear {
      let defaults = UserDefaults.standard
      cuaEnabled = defaults.bool(forKey: "cuaDriverEnabled")
      cuaPath = defaults.string(forKey: "cuaDriverPath") ?? ""
    }
  }
}

// MARK: - Stats

private struct StatsSection: View {
  @ObservedObject var c: Control

  var body: some View {
    Form {
      Section("最近一次任务") {
        if !c.running && c.logs.isEmpty {
          Text("尚未执行任务").foregroundStyle(.secondary)
        }
        LabeledContent("总耗时", value: c.metrics.totalMS > 0 ? "\(c.metrics.totalMS) 毫秒" : "—")
        LabeledContent("工具累计耗时", value: "\(c.metrics.toolMS) 毫秒")
      }
      Section("模型请求") {
        LabeledContent("请求次数", value: String(c.metrics.requests))
        LabeledContent("总 Token", value: String(c.metrics.tokens))
        LabeledContent("最近首 Token 延迟", value: c.metrics.firstMS.map { "\($0) 毫秒" } ?? "—")
        LabeledContent("最近完整响应", value: c.metrics.responseMS.map { "\($0) 毫秒" } ?? "—")
      }
    }
    .formStyle(.grouped)
    .monospacedDigit()
  }
}


/// Native behind-window vibrancy used as the backdrop under the Liquid Glass sidebar.
private struct WindowBackdrop: NSViewRepresentable {
  final class BackdropView: NSVisualEffectView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      window.isOpaque = false
      window.backgroundColor = .clear
      window.titlebarAppearsTransparent = true
      window.titleVisibility = .hidden
      window.isMovableByWindowBackground = false
    }
  }

  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = BackdropView()
    view.material = .underWindowBackground
    view.blendingMode = .behindWindow
    view.state = .active
    view.isEmphasized = false
    return view
  }

  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Pro mode log

private struct ProLogView: View {
  @ObservedObject var c: Control
  @Environment(\.dismiss) private var dismiss
  @State private var feedback = ""

  private var report: String {
    var lines: [String] = []
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    lines.append("Skyflare \(version) (\(build))")
    lines.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    lines.append("应用：\(Bundle.main.bundlePath)")
    lines.append("签名：\(c.doctorReport.codeSignSummary) · \(Bundle.main.bundleIdentifier ?? "—")")
    lines.append("状态：\(c.status)")
    lines.append("辅助功能：\(c.ax ? "已授权" : "未授权") · 屏幕录制：\(c.screenCaptureStatus.ok ? "已授权" : "未授权")")
    lines.append("屏幕录制检测：\(c.screenCaptureStatus.detail)")
    lines.append("指标：请求 \(c.metrics.requests) 次 · Token \(c.metrics.tokens) · 工具 \(c.metrics.toolMS) 毫秒 · 总耗时 \(c.metrics.totalMS) 毫秒")
    lines.append("")
    lines.append("=== 操作记录 ===")
    for entry in c.operationLog.suffix(40) {
      let detail = entry.log.detail.map { " — " + $0 } ?? ""
      lines.append("[\(entry.log.level.rawValue)] \(entry.log.title)\(detail)")
    }
    lines.append("")
    lines.append("=== 本次运行原始日志 ===")
    lines.append(contentsOf: c.logs)
    lines.append("")
    lines.append("=== 持久日志（最近 300 行，含之前的运行）===")
    if let content = try? String(contentsOf: Control.logFileURL, encoding: .utf8) {
      lines.append(contentsOf: content.split(separator: "\n").suffix(300).map(String.init))
    } else {
      lines.append("（暂无可读取的持久日志）")
    }
    return lines.joined(separator: "\n")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("专业模式 · 运行日志").font(.headline)
        Spacer()
        Button("关闭") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(14)
      Divider()
      ScrollView {
        Text(report)
          .font(.system(size: 11, design: .monospaced))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(14)
      }
      Divider()
      HStack(spacing: 10) {
        Button("复制日志") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(report, forType: .string)
          feedback = "已复制"
        }
        Button("保存日志…") { save() }
        Button("在访达中显示") {
          NSWorkspace.shared.activateFileViewerSelecting([Control.logFileURL])
        }
        if !feedback.isEmpty {
          Text(feedback).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
      }
      .padding(14)
    }
    .frame(width: 760, height: 560)
    .onAppear { feedback = "" }
  }

  private func save() {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Skyflare-日志-\(formatter.string(from: Date())).txt"
    panel.canCreateDirectories = true
    if panel.runModal() == .OK, let url = panel.url {
      do {
        try report.write(to: url, atomically: true, encoding: .utf8)
        feedback = "已保存"
      } catch {
        feedback = "保存失败：\(error.localizedDescription)"
      }
    }
  }
}
