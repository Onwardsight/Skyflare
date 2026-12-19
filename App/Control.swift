// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Carbon
import SwiftUI

final class Emergency {
  var ref: EventHotKeyRef?
  var hudRef: EventHotKeyRef?
  init() {
    let target = GetApplicationEventTarget()
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = InstallEventHandler(
      target,
      { _, event, _ in
        var hkID = EventHotKeyID()
        GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &hkID)
        if hkID.id == 2 {
          NotificationCenter.default.post(name: .toggleHUD, object: nil)
        } else {
          NotificationCenter.default.post(name: .emergency, object: nil)
        }
        return noErr
      }, 1, &spec, nil, nil)
    if status == noErr {
      RegisterEventHotKey(
        UInt32(kVK_Escape), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x4c49_5445, id: 1),
        target, 0, &ref)
      RegisterEventHotKey(
        UInt32(kVK_Space), UInt32(controlKey), EventHotKeyID(signature: 0x4c49_5445, id: 2),
        target, 0, &hudRef)
    }
  }
}
extension Notification.Name {
  static let emergency = Notification.Name("EmergencyStop")
  static let toggleHUD = Notification.Name("ToggleHUD")
}
@MainActor final class Control: ObservableObject {
  @Published var input = ""
  @Published var status = "就绪"
  @Published var logs = [String]()
  @Published var metrics = Metrics()
  @Published var running = false
  @Published var ax = AXIsProcessTrusted()
  @Published var screen = CGPreflightScreenCaptureAccess()
  @Published var prompt: String?
  @Published var mode: RunMode = .drive
  @Published var instantRouting = true
  @Published var manualAnnotate = false {
    didSet { if oldValue != manualAnnotate { overlay.setManualAnnotate(manualAnnotate) } }
  }
  @Published var doctorReport = Doctor.check()
  @Published var provider: ProviderPreset = .deepseek
  @Published var telemetryEnabled = false
  @Published var listening = false
  @Published var interruptedByUser = false
  let overlay = Overlay()
  let arbiter = InputArbiter()
  let speechOut = LocalSpeechOutput()
  let speechIn = LocalSpeechInput()
  let approvalPanel = ApprovalPanel()
  var approval: CheckedContinuation<Bool, Never>?
  var job: Task<Void, Never>?
  private var grace: Task<Void, Never>?
  private(set) var hud: HUDPanel?
  var snapshot: HUDStateSnapshot {
    HUDStateSnapshot(
      input: input, status: status, running: running, listening: listening,
      manualAnnotate: manualAnnotate, mode: mode, logs: Array(logs.suffix(60)))
  }
  func mountHUD(settings: @escaping () -> Void) {
    guard hud == nil else { return }
    let panel = HUDPanel(actions: makeHUDActions(openSettings: settings)) { [weak self] in
      self?.input = $0
    }
    hud = panel
    panel.update(snapshot)
    panel.show()
  }
  func submitConfigured() {
    let prefs = UserDefaults.standard
    let preset = ProviderPreset(rawValue: prefs.string(forKey: "provider") ?? "") ?? .deepseek
    start(
      prefs.bool(forKey: "enabled")
        ? Config(
          base: prefs.string(forKey: "endpoint") ?? preset.defaultBase,
          model: prefs.string(forKey: "model") ?? preset.defaultModel, provider: preset,
          enableTelemetry: prefs.bool(forKey: "telemetry"),
          enableVision: prefs.bool(forKey: "vision")) : nil)
  }
  let emergency = Emergency()
  func permissions() {
    doctorReport = Doctor.check()
    ax = doctorReport.canOperateControls
    screen = doctorReport.canCaptureScreen
  }
  func stop() {
    manualAnnotate = false
    grace?.cancel()
    arbiter.stop()
    approvalPanel.dismiss()
    speechOut.stopImmediate()
    if listening {
      speechIn.stop()
      listening = false
    }
    overlay.reset()
    guard running else { return }
    job?.cancel()
    respond(false)
    status = "正在停止"
  }
  func respond(_ yes: Bool) {
    prompt = nil
    approvalPanel.dismiss()
    approval?.resume(returning: yes)
    approval = nil
  }
  func confirm(_ detail: String) async -> Bool {
    guard running, job?.isCancelled == false else { return false }
    status = "等待确认"
    let yes = await withCheckedContinuation { continuation in
      approval = continuation
      prompt = detail
      approvalPanel.present(detail: detail, timeoutSeconds: 15, anchorPanel: hud) { [weak self] ok in
        self?.respond(ok)
      }
    }
    guard yes, job?.isCancelled == false else { return false }
    status = "执行中"
    return true
  }
  private func installArbiter() {
    grace?.cancel()
    arbiter.interruptOnUserInput = false
    let installed = arbiter.start(
      onInterrupt: { [weak self] in
        guard let self, self.running, !self.interruptedByUser else { return }
        self.interruptedByUser = true
        self.speechOut.stopImmediate()
        self.logs.append("检测到物理键鼠介入，已停止并让权")
        self.job?.cancel()
        self.respond(false)
        self.status = "已让权"
      },
      onKillAll: { [weak self] in
        guard let self else { return }
        self.logs.append("收到 Esc×2 急停")
        self.stop()
      }
    )
    if !installed { logs.append("未能监听物理输入，紧急停止请使用 ⇧⌘Esc 或停止按钮") }
  }
  func toggleVoice() {
    if listening {
      speechIn.stop()
      listening = false
      return
    }
    speechOut.stopImmediate()
    listening = true
    speechIn.start(
      onPartial: { [weak self] text in
        Task { @MainActor in
          if self?.listening == true { self?.input = text }
        }
      },
      onFinish: { [weak self] in Task { @MainActor in self?.listening = false } },
      onError: { [weak self] message in
        Task { @MainActor in
          self?.listening = false
          self?.status = "语音不可用"
          self?.logs.append(message)
        }
      }
    )
  }
  func makeHUDActions(openSettings: @escaping () -> Void) -> HUDActions {
    HUDActions(
      submit: { [weak self] in self?.submitConfigured() },
      stop: { [weak self] in self?.stop() },
      setMode: { [weak self] in self?.mode = $0 },
      toggleManualAnnotate: { [weak self] in self?.manualAnnotate.toggle() },
      toggleVoice: { [weak self] in self?.toggleVoice() },
      clearMarks: { [weak self] in
        Task { @MainActor in try? await self?.overlay.show(.clear) }
      },
      openSettings: openSettings
    )
  }
  func start(_ config: Config?) {
    guard !running else { return }
    let goal = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !goal.isEmpty else { return }
    permissions()
    grace?.cancel()
    arbiter.stop()
    manualAnnotate = false
    if listening { toggleVoice() }
    interruptedByUser = false
    running = true
    logs = []
    status = "执行中"
    metrics = Metrics()
    guard let config else {
      running = false
      status = "未配置"
      logs = ["请在 API 配置启用 DeepSeek 并保存密钥。所有任务都需要模型决策。"]
      return
    }
    hud?.makeFirstResponder(nil)
    hud?.resignKey()
    overlay.begin()
    overlay.compactStatus = hud?.isVisible == true
    if mode == .drive {
      installArbiter()
    }
    logs = ["模式 · \(mode.rawValue) · 模型 · " + config.model]
    let telemetry = RunTelemetry(enabled: telemetryEnabled || config.enableTelemetry)
    let agent = AgentCore(
      planner: ModelGateway(config: config),
      log: { [weak self] text in
        DispatchQueue.main.async { self?.logs.append(text) }
      }, report: { [weak self] m in DispatchQueue.main.async { self?.metrics = m } },
      approve: { [weak self] detail in
        await withTaskCancellationHandler(
          operation: { await self?.confirm(detail) ?? false },
          onCancel: { Task { @MainActor in self?.respond(false) } })
      },
      visual: { [weak self] event in
        guard let self else { throw CancellationError() }
        if case .status(let title, _) = event {
          self.overlay.compactStatus = self.hud?.isVisible == true
          self.status = title
        }
        try await self.overlay.show(event)
      },
      mode: mode,
      instantRouting: instantRouting,
      telemetry: telemetry)
    job = Task {
      defer {
        if interruptedByUser && arbiter.isRunning {
          grace = Task { [arbiter] in
            do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
            arbiter.stop()
          }
        } else {
          arbiter.stop()
        }
        overlay.end(success: status == "已完成")
        running = false
        job = nil
        respond(false)
      }
      do {
        try Task.checkCancellation()
        try await bounded(600) { try await agent.run(goal) }
        try Task.checkCancellation()
        status = "已完成"
      } catch {
        status = interruptedByUser ? "已让权" : (Task.isCancelled ? "已停止" : "未完成")
        if !Task.isCancelled {
          logs.append((error as? Failure)?.localizedDescription ?? "系统或网络错误，请检查连接和权限")
        }
      }
    }
  }
}
