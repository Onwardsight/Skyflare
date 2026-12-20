// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

/// First-launch flow. The 12 steps are persisted so a quit resumes on the same page; the
/// main window and HUD only appear after Accessibility and the real ScreenCaptureKit check
/// both pass and the closing "Opening Skyflare" transition finishes.
struct OnboardingView: View {
  @ObservedObject var c: Control

  private var axOK: Bool { c.ax }
  private var screenOK: Bool { c.screenCaptureStatus.ok }
  private var allOK: Bool { axOK && screenOK }

  @AppStorage("skyflare.intro.finished") private var finished = false
  @Environment(\.accessibilityReduceMotion) var still
  @State private var step: OnboardingStep = .welcome
  @State private var restored = false
  @State private var preview = false
  @State private var exerciseDone = false

  private var showsFooter: Bool {
    restored && step != .welcome && step != .finish && step != .openingLauncher && step != .complete
  }
  private var showsHeader: Bool {
    restored && step != .welcome && step != .finish && step != .openingLauncher && step != .complete
  }

  var body: some View {
    ZStack {
      OnboardingSky()
      if !restored {
        ProgressView().controlSize(.large).tint(.white)
      } else {
        page
      }
    }
    .frame(width: 900, height: 680)
    .environment(\.colorScheme, .dark)
    .animation(still ? nil : SkyMotion.fade, value: step)
    .onAppear { restoreIfNeeded() }
    .onChange(of: c.permissionsChecked) { _, _ in restoreIfNeeded() }
    .onChange(of: c.permissionsReady) { _, ready in
      if !ready && step.requiresPermissions { transition(to: .permissions) }
    }
    .onChange(of: step) { _, newValue in
      exerciseDone = false
      UserDefaults.standard.set(newValue.rawValue, forKey: OnboardingStep.storageKey)
    }
    .task(id: step) { await finishTransitionIfNeeded() }
    .sheet(isPresented: $preview) { IntroPreview() }
    .coordinateSpace(name: "onboarding")
    .onPreferenceChange(PermissionAnchorKey.self) { anchors in
      PermissionGuideWindow.shared.updateAnchors(anchors)
    }
  }

  @ViewBuilder private var page: some View {
    if step == .welcome {
      OnboardingWelcomePage(
        begin: { transition(to: .permissions) },
        preview: { preview = true }
      )
      .padding(.horizontal, 30).padding(.vertical, 18)
      .transition(.opacity)
    } else if step == .openingLauncher {
      OpeningLauncherPage().transition(.opacity)
    } else if step == .complete {
      VStack(spacing: 16) {
        Image("HUDLogo").resizable().scaledToFit().frame(width: 96, height: 96)
        Text("Skyflare 已准备就绪").font(.system(size: 30, weight: .semibold, design: .rounded))
        Text("请授权辅助功能和屏幕录制以打开主窗口。")
          .foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
        Button("检查权限") { transition(to: .permissions) }
          .buttonStyle(OnboardingButtonStyle(prominent: true))
      }
      .padding(30)
    } else if step == .finish {
      OnboardingFinishPage(c: c, open: { transition(to: .openingLauncher) })
        .padding(.horizontal, 30).padding(.vertical, 22)
        .transition(.opacity)
    } else {
      VStack(spacing: 0) {
        if showsHeader { header }
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.horizontal, 26)
          .padding(.bottom, 6)
        if showsFooter { footer }
      }
      .transition(.opacity)
    }
  }

  private var header: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(headerTitle)
        .font(.system(size: 23, weight: .semibold, design: .rounded))
        .foregroundStyle(.white)
      Spacer()
      Text("\(step.index + 1) / \(OnboardingStep.visibleSteps.count)")
        .font(.system(size: 12, weight: .medium, design: .monospaced))
        .foregroundStyle(.white.opacity(0.6))
    }
    .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 10)
  }

  private var headerTitle: String {
    switch step {
    case .permissions: return "在 macOS 上使用 Skyflare"
    case .shortcut: return "设置快捷键"
    case .account: return "连接模型"
    case .microphone: return "语音"
    case .expenseForm, .scheduleMeeting, .podcastTrim, .removeDuplicates:
      let number = (OnboardingStep.practiceSteps.firstIndex(of: step) ?? 0) + 1
      return "练习 \(number) / \(OnboardingStep.practiceSteps.count)"
    default: return ""
    }
  }

  @ViewBuilder private var content: some View {
    switch step {
    case .permissions:
      permissionsPage
    case .shortcut:
      KeyboardShortcutPage(c: c)
        .padding(18)
        .frame(maxWidth: 800)
        .modifier(OnboardingGlassPanel())
    case .account:
      OnboardingAccountPage(c: c)
        .padding(16)
        .modifier(OnboardingGlassPanel())
    case .microphone:
      OnboardingMicrophonePage(continueWithoutVoice: { continueForward() })
        .padding(22)
        .frame(maxWidth: 640)
        .modifier(OnboardingGlassPanel())
    case .expenseForm:
      ExpenseFormPracticeView(done: $exerciseDone).padding(16).modifier(OnboardingGlassPanel())
    case .scheduleMeeting:
      ScheduleMeetingPracticeView(done: $exerciseDone).padding(16).modifier(OnboardingGlassPanel())
    case .podcastTrim:
      PodcastTrimPracticeView(done: $exerciseDone).padding(16).modifier(OnboardingGlassPanel())
    case .removeDuplicates:
      RemoveDuplicatesPracticeView(done: $exerciseDone).padding(16).modifier(OnboardingGlassPanel())
    default:
      EmptyView()
    }
  }

  private var footer: some View {
    HStack(spacing: 12) {
      Button("上一步") { goBack() }
        .buttonStyle(OnboardingButtonStyle(prominent: false))
      if step == .microphone {
        Text("开启语音，或暂时跳过。")
          .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
      }
      if step == .permissions && !c.permissionsReady {
        Text(c.permissionsChecking ? "正在检查权限…" : "继续前需要开启两项权限。")
          .font(.system(size: 12)).foregroundStyle(.white.opacity(0.62))
      }
      Spacer()
      Button("继续") { continueForward() }
        .buttonStyle(OnboardingButtonStyle(prominent: true))
        .disabled(continueDisabled)
        .keyboardShortcut(.defaultAction)
    }
    .padding(.horizontal, 28).padding(.vertical, 16)
  }

  private var continueDisabled: Bool {
    if step == .permissions { return !c.permissionsReady }
    if OnboardingStep.practiceSteps.contains(step) { return !exerciseDone }
    return false
  }

  // MARK: Navigation & persistence

  private func restoreIfNeeded() {
    guard !restored else { return }
    guard c.permissionsChecked else { return }
    restored = true
    let target = OnboardingStep.restoredStep(
      savedRaw: UserDefaults.standard.string(forKey: OnboardingStep.storageKey),
      permissionsReady: c.permissionsReady, finished: finished)
    transition(to: target)
  }

  private func transition(to target: OnboardingStep) {
    if target.requiresPermissions && !c.permissionsReady {
      step = .permissions
    } else {
      step = target
    }
  }

  private func continueForward() {
    if step == .permissions && !c.permissionsReady { return }
    if OnboardingStep.practiceSteps.contains(step) && !exerciseDone { return }
    if step == .finish {
      transition(to: .openingLauncher)
      return
    }
    if let next = step.next { transition(to: next) }
  }

  private func goBack() {
    guard let previous = step.previous else { return }
    if previous.requiresPermissions && !c.permissionsReady { return }
    transition(to: previous)
  }

  private func finishTransitionIfNeeded() async {
    guard step == .openingLauncher else { return }
    let delay: UInt64 = still ? 250_000_000 : 900_000_000
    do { try await Task.sleep(nanoseconds: delay) } catch { return }
    if Task.isCancelled { return }
    guard step == .openingLauncher else { return }
    if c.permissionsReady {
      UserDefaults.standard.set(OnboardingStep.complete.rawValue, forKey: OnboardingStep.storageKey)
      step = .complete
      finished = true
    } else {
      step = .permissions
    }
  }

  // MARK: Permissions

  private var permissionsPage: some View {
    VStack(spacing: 12) {
      Text("请在系统设置中开启两项权限。")
        .font(.system(size: 15))
        .foregroundStyle(.white.opacity(0.75))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
      permissions
        .frame(maxWidth: 760)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .modifier(OnboardingGlassPanel())
    }
    .onAppear { c.guidingPermissions = true }
    .onDisappear {
      c.guidingPermissions = false
      PermissionGuideWindow.shared.update(control: c, visible: false)
    }
  }

  private var permissions: some View {
    Form {
      Section {
        permissionRow(.accessibility, ok: axOK) {
          PermissionGuideWindow.shared.update(control: c, visible: true)
          PermissionCenter.requestAccessibilityPrompt()
          openPrivacyPane("Accessibility")
        }
        permissionRow(.screenCapture, ok: screenOK) {
          PermissionGuideWindow.shared.update(control: c, visible: true)
          _ = PermissionCenter.requestScreenRecording()
          openPrivacyPane("ScreenCapture")
        }
      } header: {
        Text("权限")
      } footer: {
        VStack(alignment: .leading, spacing: 4) {
          Text("辅助功能：允许 Skyflare 按你的要求点击和输入。")
          Text("屏幕录制：允许 Skyflare 在执行任务时查看屏幕。")
        }
        .font(.caption)
        .foregroundStyle(.white.opacity(0.62))
        .fixedSize(horizontal: false, vertical: true)
      }
      Section {
        HStack(spacing: 10) {
          Button {
            c.refreshPermissions(explicit: true)
          } label: {
            Label(c.permissionsChecking ? "正在检查…" : "重新检查权限", systemImage: "arrow.clockwise")
          }
          .buttonStyle(OnboardingButtonStyle(prominent: true))
          .disabled(c.permissionsChecking)
          if c.permissionsChecking {
            ProgressView().controlSize(.small)
          } else if allOK {
            Text("权限已就绪").font(.callout).foregroundStyle(Color(red: 0.6, green: 0.95, blue: 0.72))
          }
        }
      } footer: {
        Text("更改系统设置后返回 Skyflare，权限将自动重新检查。")
          .font(.caption)
          .foregroundStyle(.white.opacity(0.55))
          .fixedSize(horizontal: false, vertical: true)
      }
      Section {
        DisclosureGroup("权限与签名详情") {
          VStack(alignment: .leading, spacing: 6) {
            Text("当前副本：\(Bundle.main.bundlePath)")
              .textSelection(.enabled)
            Text("签名：\(c.doctorReport.codeSignSummary) · \(Bundle.main.bundleIdentifier ?? "未知")")
              .foregroundStyle(.secondary).textSelection(.enabled)
            if !c.doctorReport.otherCopies.isEmpty {
              Text("其他同名副本：").foregroundStyle(.secondary)
              ForEach(c.doctorReport.otherCopies, id: \.self) { path in
                Text(path).font(.system(.caption, design: .monospaced))
                  .foregroundStyle(.secondary).textSelection(.enabled)
              }
            }
            Text(
              "如果开关已开启但仍提示缺少权限，请确认系统设置中的应用路径与上方一致。必要时使用“+”添加此副本，授权后重新启动。"
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if c.doctorReport.isAdHocSigned {
              Text("此副本使用临时签名，重新构建后可能需要再次授权。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
          }
          .font(.caption)
          .padding(.top, 4)
        }
        .font(.callout)
      }
    }
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
  }

  private func permissionRow(
    _ kind: PermissionKind, ok: Bool, action: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 10) {
      if let icon = OnboardingMedia.image(kind == .accessibility ? "Accessibility" : "Screenshot") {
        Image(nsImage: icon).resizable().scaledToFit().frame(width: 32, height: 32)
          .accessibilityHidden(true)
      } else {
        Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
          .foregroundStyle(ok ? Color.green : Color.orange)
      }
      VStack(alignment: .leading, spacing: 1) {
        Text(kind.shortTitle)
        Text(kind == .accessibility ? "允许 Skyflare 按你的要求点击和输入。" : "允许 Skyflare 在执行任务时查看屏幕。")
          .font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      if ok {
        Text("已授权").foregroundStyle(.green).font(.callout)
      } else {
        Button("打开系统设置", action: action)
          .background(
            GeometryReader { geo in
              Color.clear.preference(
                key: PermissionAnchorKey.self,
                value: [kind: geo.frame(in: .named("onboarding"))])
            }
          )
        Text("未授权").foregroundStyle(.orange).font(.callout)
      }
    }
    .padding(.vertical, 4)
  }
}

private struct OnboardingGlassPanel: ViewModifier {
  func body(content: Content) -> some View {
    content.background {
      RoundedRectangle(cornerRadius: 26, style: .continuous)
        .fill(.white.opacity(0.075))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 26, style: .continuous)
            .strokeBorder(
              LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom),
              lineWidth: 0.8))
    }
  }
}

struct PermissionAnchorKey: PreferenceKey {
  static var defaultValue: [PermissionKind: CGRect] = [:]
  static func reduce(value: inout [PermissionKind: CGRect], nextValue: () -> [PermissionKind: CGRect]) {
    value.merge(nextValue()) { _, new in new }
  }
}

@MainActor func openPrivacyPane(_ id: String) {
  let kind: PermissionKind = id == "ScreenCapture" ? .screenCapture : .accessibility
  PermissionGuideWindow.shared.noteOpened(kind)
  if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + id) {
    NSWorkspace.shared.open(url)
  }
}

/// This rehearsal never constructs an AgentCore, synthesizes input or reads the desktop.
private struct IntroPreview: View {
  @Environment(\.dismiss) var dismiss
  @State private var step = 4
  var body: some View {
    VStack {
      Picker("本机体验", selection: $step) {
        Text("指令").tag(4)
        Text("标注").tag(5)
        Text("接管").tag(6)
      }.pickerStyle(.segmented).labelsHidden().frame(width: 260)
      PracticeView(step: step).id(step)
      Button("结束体验") { dismiss() }.keyboardShortcut(.cancelAction)
    }.padding(24).frame(width: 720, height: 510)
  }
}

private struct PracticeView: View {
  let step: Int
  @StateObject private var demo = HUDViewModel()
  @State private var job: Task<Void, Never>?
  @State private var mark = false
  @State private var result = ""
  @Environment(\.accessibilityReduceMotion) var still
  var body: some View {
    VStack(spacing: 18) {
      Spacer()
      Text(step == 4 ? "发送示例指令，观察悬浮栏" : step == 5 ? "这个按钮有什么作用？" : "开始后，移入或点击虚线框来接管")
        .font(SkyMotion.reading(18).weight(.medium))
      Text("本机模拟 · 不访问桌面，不调用模型").font(.callout).foregroundStyle(.secondary)
      if step == 5 {
        Button { mark.toggle() } label: { Label("保存副本", systemImage: "doc.on.doc") }
        if mark {
          Image(systemName: "arrow.up").foregroundStyle(.secondary)
          AnnotationText(value: "保留**原文件**，把修改保存到新的副本。", accent: SkyMotion.lime)
            .frame(width: 300).transition(.opacity)
        }
      } else {
        if step == 6 {
          Button("开始练习") { start() }.disabled(demo.running)
        }
        HUDContent(model: demo, resize: { _ in }, rehearsal: true)
          .frame(height: demo.logsExpanded ? 254 : 128)
          .overlay {
            if step == 6 {
              Button { if demo.running { stop("已接管，操作已停止") } } label: {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                  .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                  .contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityLabel("接管练习区")
                .onHover { inside in if inside && demo.running { stop("已接管，操作已停止") } }
            }
          }
          .padding(.horizontal, 20)
        Text(result).foregroundStyle(.secondary)
      }
      Spacer()
    }.frame(maxWidth: .infinity).animation(still ? nil : SkyMotion.fade, value: mark)
      .onAppear {
        demo.input = "打开 Safari"
        demo.onRun = { _, _ in start() }
        demo.onStop = { stop("已停止") }
        demo.onTogglePause = { demo.paused.toggle() }
        demo.onAddRequirement = { _ in result = "已收到追加要求（模拟）"; return true }
      }.onDisappear {
        job?.cancel()
        demo.onRun = { _, _ in }; demo.onStop = {}; demo.onTogglePause = {}; demo.onAddRequirement = { _ in false }
      }
  }
  private func start() {
    job?.cancel()
    result = ""
    demo.running = true
    demo.paused = false
    job = Task { @MainActor in
      do {
        for (phase, title) in [(ComposerPhase.observing, "正在观察屏幕"), (.thinking, "正在思考"), (.executing, "正在打开 Safari")] {
          demo.status = title
          demo.phase = phase
          demo.logs = [title]
          for _ in 0..<(step == 6 ? 32 : 12) {
            try await Task.sleep(for: .milliseconds(100))
            while demo.paused { try await Task.sleep(for: .milliseconds(100)) }
          }
        }
        stop("演示完成，未打开真实应用")
      } catch {}
    }
  }
  private func stop(_ title: String) {
    job?.cancel()
    demo.adding = false
    demo.logsExpanded = false
    demo.running = false
    demo.paused = false
    demo.status = "就绪"
    demo.phase = .idle
    result = title
  }
}
