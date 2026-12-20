// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Carbon
import Combine
import SwiftUI

/// Registers the emergency stop (⇧⌘Esc, fixed), HUD toggle, pause and resume hotkeys from
/// ShortcutPreferences. The reserved emergency shortcut is never assigned to another action.
final class Emergency {
  private var refs: [UInt32: EventHotKeyRef] = [:]
  private var installed = false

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
        switch hkID.id {
        case 1: NotificationCenter.default.post(name: .emergency, object: nil)
        case 2: NotificationCenter.default.post(name: .toggleHUD, object: nil)
        case 3: NotificationCenter.default.post(name: .pauseTask, object: nil)
        case 4: NotificationCenter.default.post(name: .resumeTask, object: nil)
        default: break
        }
        return noErr
      }, 1, &spec, nil, nil)
    installed = status == noErr
  }

  deinit {
    for ref in refs.values { UnregisterEventHotKey(ref) }
  }

  /// Re-registers every hotkey. Emergency stop stays fixed at ⇧⌘Esc.
  func update(shortcuts: ShortcutPreferences) {
    for ref in refs.values { UnregisterEventHotKey(ref) }
    refs = [:]
    guard installed else { return }
    register(id: 1, keyCode: UInt32(kVK_Escape), modifiers: UInt32(cmdKey | shiftKey))
    register(id: 2, combination: shortcuts.shortcut(for: .activate))
    register(id: 3, combination: shortcuts.shortcut(for: .pause))
    register(id: 4, combination: shortcuts.shortcut(for: .resume))
  }

  private func register(id: UInt32, combination: KeyCombination) {
    guard combination.isValid, combination != ShortcutPreferences.reservedEmergencyStop else {
      return
    }
    register(id: id, keyCode: combination.carbonKeyCode, modifiers: combination.carbonModifiers)
  }

  private func register(id: UInt32, keyCode: UInt32, modifiers: UInt32) {
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
      keyCode, modifiers, EventHotKeyID(signature: 0x4c49_5445, id: id), GetApplicationEventTarget(),
      0, &ref)
    if status == noErr, let ref { refs[id] = ref }
  }
}

extension Notification.Name {
  static let emergency = Notification.Name("EmergencyStop")
  static let toggleHUD = Notification.Name("ToggleHUD")
  static let pauseTask = Notification.Name("PauseTask")
  static let resumeTask = Notification.Name("ResumeTask")
}

struct OperationEntry: Identifiable, Equatable {
  let id = UUID()
  let time: Date
  let log: ConciseLogEntry
}

@MainActor final class Control: ObservableObject {
  @Published var input = ""
  @Published var status = "就绪"
  /// Raw technical log lines (HUD log view and the collapsible technical details).
  @Published var logs = [String]()
  /// Concise user-facing operation history for the main window.
  @Published var operationLog = [OperationEntry]()
  @Published var metrics = Metrics()
  @Published var running = false
  @Published var paused = false
  @Published var ax = AXIsProcessTrusted()
  @Published var screen = false
  @Published var screenCaptureStatus: ScreenCaptureStatus
  @Published var permissionsChecked = false
  @Published var permissionsChecking = false
  @Published var prompt: String?
  @Published var mode: RunMode = .drive
  @Published var instantRouting = true
  @Published var manualAnnotate = false {
    didSet { if oldValue != manualAnnotate { overlay.setManualAnnotate(manualAnnotate) } }
  }
  @Published var doctorReport: DoctorReport
  @Published var provider: ProviderPreset = .deepseek
  @Published var telemetryEnabled = false
  @Published var listening = false
  @Published var interruptedByUser = false
  /// Recent task summaries kept in memory for follow-up questions (never replayed).
  @Published var recentTasks: [RecentTask] = []
  /// When set, the console input is primed as a follow-up about this task.
  @Published var followUpTask: RecentTask?
  let preferences: AgentPreferences
  let shortcuts: ShortcutPreferences
  let overlay = Overlay()
  let arbiter = InputArbiter()
  let speechOut = LocalSpeechOutput()
  let speechIn = LocalSpeechInput()
  let approvalPanel = ApprovalPanel()
  let cuaDriver = CuaDriverSession(policy: .observation)
  @Published var cuaDriverStatus = ""
  @Published var cuaDriverTools: [String] = []
  @Published var cuaDriverChecking = false
  var approval: CheckedContinuation<Bool, Never>?
  var job: Task<Void, Never>?
  private var grace: Task<Void, Never>?
  @Published private(set) var hud: HUDPanel?
  private let pauseGate = PauseGate()
  private let requirements = RequirementBox()
  private let emergency = Emergency()
  private var shortcutCancellable: AnyCancellable?
  private var lastStatusDetail = ""
  private var currentGoal = ""
  private var permissionRound = 0

  /// Both Accessibility and the real ScreenCaptureKit capability must pass before the main
  /// window or the HUD is shown.
  var permissionsReady: Bool { permissionsChecked && ax && screenCaptureStatus.ok }

  init(
    preferences: AgentPreferences = AgentPreferences(),
    shortcuts: ShortcutPreferences = ShortcutPreferences()
  ) {
    self.preferences = preferences
    self.shortcuts = shortcuts
    let initialScreen = ScreenCaptureStatus.unchecked(preflight: CGPreflightScreenCaptureAccess())
    self.screenCaptureStatus = initialScreen
    self.screen = initialScreen.ok
    self.ax = AXIsProcessTrusted()
    self.doctorReport = Doctor.check(screenCapture: initialScreen)
    overlay.preferences = preferences
    emergency.update(shortcuts: shortcuts)
    shortcutCancellable = shortcuts.$shortcuts
      .dropFirst()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self else { return }
        self.emergency.update(shortcuts: self.shortcuts)
      }
  }

  var snapshot: HUDStateSnapshot {
    HUDStateSnapshot(
      input: input, status: status, running: running, paused: paused, listening: listening,
      manualAnnotate: manualAnnotate, mode: mode, logs: Array(logs.suffix(60)), awaitingApproval: prompt != nil)
  }

  // MARK: - Permissions

  /// Immediate refresh of Accessibility + cached ScreenCaptureKit status.
  func permissions() {
    ax = AXIsProcessTrusted()
    doctorReport = Doctor.check(screenCapture: screenCaptureStatus)
    screen = screenCaptureStatus.ok
  }

  /// Unified re-check. Runs the real ScreenCaptureKit probe and refreshes Doctor, Control
  /// and the onboarding/settings UI. Called on launch, on returning to the foreground and
  /// from the manual "重新检测" buttons.
  var guidingPermissions = false
  func refreshPermissions(explicit: Bool = false) {
    ax = AXIsProcessTrusted()
    doctorReport = Doctor.check(screenCapture: screenCaptureStatus)
    PermissionGuideWindow.shared.update(control: self, visible: guidingPermissions && !(ax && screenCaptureStatus.ok))
    guard !permissionsChecking else { return }
    permissionsChecking = true
    permissionRound &+= 1
    let round = permissionRound
    Task { [weak self] in
      let status: ScreenCaptureStatus
      if explicit || CGPreflightScreenCaptureAccess() {
        status = await PermissionCenter.probeScreenCapture()
      } else {
        status = .unchecked(preflight: false)
      }
      guard let self, self.permissionRound == round else { return }
      self.screenCaptureStatus = status
      self.screen = status.ok
      self.ax = AXIsProcessTrusted()
      self.doctorReport = Doctor.check(screenCapture: status)
      self.permissionsChecking = false
      self.permissionsChecked = true
      if !(self.ax && status.ok) { self.hud?.hide() }
      PermissionGuideWindow.shared.update(control: self, visible: guidingPermissions && !(self.ax && status.ok))
    }
  }

  // MARK: - HUD

  func mountHUD(settings: @escaping () -> Void) {
    guard permissionsReady else { return }
    if let hud { hud.show(); return }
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
          enableVision: prefs.bool(forKey: "vision"),
          visionModel: prefs.string(forKey: "visionModel") ?? "",
          visionBase: prefs.string(forKey: "visionBase") ?? "",
          multiDisplayOverview: prefs.bool(forKey: "multiDisplayOverview")) : nil)
  }

  /// Console entry: submits a new task, or a follow-up question when primed from history.
  func submitFromConsole() {
    guard !running else { return }
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    var goal = text
    if let task = followUpTask {
      goal = "关于之前的任务「" + task.goal + "」的追问：" + text
      followUpTask = nil
    }
    input = goal
    submitConfigured()
    input = ""
  }

  // MARK: - Pause, resume and mid-task additions

  func pause() {
    guard running, !paused else { return }
    paused = true
    pauseGate.setPaused(true)
    status = "已暂停"
    appendConcise(.info, "已暂停任务", detail: "按继续或 \(shortcuts.shortcut(for: .resume).displayString) 恢复")
  }

  func resume() {
    guard running, paused else { return }
    paused = false
    pauseGate.setPaused(false)
    status = "执行中"
    appendConcise(.info, "继续执行任务")
  }

  func togglePause() {
    if paused { resume() } else { pause() }
  }

  /// Adds a requirement to the running task. The agent picks it up from the next decision.
  @discardableResult
  func appendRequirement(_ raw: String) -> Bool {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard running, !text.isEmpty, text.count <= 200, !SafetyEngine.privateText(text),
      !SafetyEngine.risky(text)
    else {
      if running { appendConcise(.warning, "追加要求被拒绝", detail: "要求为空、过长或包含敏感/高风险内容") }
      return false
    }
    requirements.append(text)
    appendLog("追加要求 · " + text)
    return true
  }

  // MARK: - Recent tasks

  func beginFollowUp(_ task: RecentTask) {
    followUpTask = task
    input = ""
  }

  func clearRecentTasks() {
    recentTasks = []
    followUpTask = nil
    appendConcise(.info, "已清空近期任务记录")
  }

  // MARK: - Operation log

  func appendConcise(_ level: ConciseLogEntry.Level, _ title: String, detail: String? = nil) {
    operationLog.append(
      OperationEntry(time: Date(), log: ConciseLogEntry(level: level, title: title, detail: detail)))
    if operationLog.count > 200 { operationLog.removeFirst(operationLog.count - 200) }
  }

  /// Persistent local log so an unexpected exit can still be diagnosed from 专业模式 or
  /// ~/Library/Logs/Skyflare/Skyflare.log. Nothing is uploaded.
  static let logFileURL: URL = {
    let dir = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Logs/Skyflare", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("Skyflare.log")
  }()

  private func persistLog(_ raw: String) {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss.SSS"
    let line = formatter.string(from: Date()) + " " + raw + "\n"
    guard let data = line.data(using: .utf8) else { return }
    let url = Self.logFileURL
    if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      let size = attrs[.size] as? Int, size > 2_000_000,
      let old = try? String(contentsOf: url, encoding: .utf8)
    {
      try? String(old.suffix(600_000)).write(to: url, atomically: true, encoding: .utf8)
    }
    if let handle = try? FileHandle(forWritingTo: url) {
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: data)
      try? handle.close()
    } else {
      try? data.write(to: url, options: .atomic)
    }
  }

  private func appendLog(_ raw: String) {
    logs.append(raw)
    if logs.count > 300 { logs.removeFirst(logs.count - 300) }
    persistLog(raw)
    if let entry = LogFormatter.concise(raw) {
      appendConcise(entry.level, entry.title, detail: entry.detail)
    }
  }

  // MARK: - Running a task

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
    paused = false
    pauseGate.reset()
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
    status = paused ? "已暂停" : "执行中"
    return true
  }

  /// Physical input that should not be treated as the user taking over: pointer movement
  /// (so the user can reach the HUD), modifier-only changes, registered shortcuts,
  /// interaction with our own windows and clicks inside our HUD/approval panels.
  private func ignoreForInterrupt(_ event: CGEvent) -> Bool {
    switch event.type {
    case .flagsChanged, .mouseMoved:
      return true
    case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp,
      .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel:
      let point = event.location
      return ownPanelFrames().contains { $0.contains(point) }
    case .keyDown, .keyUp:
      if NSApp.isActive || hud?.isKeyWindow == true || approvalPanel.isKeyWindow { return true }
      let code = Int64(event.getIntegerValueField(.keyboardEventKeycode))
      let flags = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
      for action in [ShortcutAction.activate, .pause, .resume] {
        let shortcut = shortcuts.shortcut(for: action)
        if Int64(shortcut.carbonKeyCode) == code, shortcut.modifiers.cgFlags == flags {
          return true
        }
      }
      return false
    default:
      return false
    }
  }

  private func ownPanelFrames() -> [CGRect] {
    let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
    return [hud, approvalPanel].compactMap { panel in
      guard let panel, panel.isVisible else { return nil }
      let frame = panel.frame
      return CGRect(
        x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }
  }

  private func installArbiter() {
    grace?.cancel()
    // In Drive mode a real key/click/scroll outside Skyflare's own panels takes the Mac
    // back immediately (Skydive-style physical takeover). Guide mode needs real user input
    // to advance, and Dry-run executes nothing, so both keep takeover disabled. Pointer
    // movement, shortcut keys, HUD/approval clicks and Skyflare's own windows are ignored
    // by ignoreForInterrupt so the user can still reach the stop controls.
    arbiter.interruptOnUserInput = (mode == .drive)
    arbiter.ignoreForInterrupt = { [weak self] event in
      self?.ignoreForInterrupt(event) ?? true
    }
    let installed = arbiter.start(
      onInterrupt: { [weak self] in
        guard let self, self.running, !self.interruptedByUser else { return }
        self.interruptedByUser = true
        self.speechOut.stopImmediate()
        self.appendLog("检测到物理键鼠介入，已停止并让权")
        self.job?.cancel()
        self.respond(false)
        self.status = "已让权"
      },
      onKillAll: { [weak self] in
        guard let self else { return }
        self.appendLog("收到 Esc×2 急停")
        self.stop()
      }
    )
    if !installed { appendLog("未能监听物理输入，紧急停止请使用 ⇧⌘Esc 或停止按钮") }
  }

  /// Connects to a user-installed standalone cua-driver (stdio MCP) with the observation-only
  /// policy and lists its tools. Skyflare never downloads or installs the driver itself.
  func checkCuaDriver() {
    guard !cuaDriverChecking else { return }
    let defaults = UserDefaults.standard
    guard defaults.bool(forKey: "cuaDriverEnabled") else {
      cuaDriverStatus = "未启用"
      cuaDriverTools = []
      return
    }
    let path = defaults.string(forKey: "cuaDriverPath") ?? ""
    cuaDriverChecking = true
    cuaDriverStatus = "正在连接 cua-driver…"
    Task { [weak self] in
      guard let self else { return }
      do {
        let tools = try await self.cuaDriver.connect(executablePath: path)
        self.cuaDriverTools = tools.map(\.name)
        self.cuaDriverStatus = "已连接 · \(tools.count) 个可用工具（仅只读观察）"
        self.cuaDriverChecking = false
        self.appendConcise(.info, "Cua Driver 已连接", detail: tools.prefix(5).map(\.name).joined(separator: ", "))
      } catch {
        let message = (error as? LocalizedError)?.errorDescription ?? "连接失败"
        self.cuaDriverTools = []
        self.cuaDriverStatus = "不可用：" + message
        self.cuaDriverChecking = false
      }
    }
  }

  func disconnectCuaDriver() {
    Task { await cuaDriver.close() }
    cuaDriverStatus = "未连接"
    cuaDriverTools = []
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
          self?.appendLog(message)
        }
      }
    )
  }

  func makeHUDActions(openSettings: @escaping () -> Void) -> HUDActions {
    HUDActions(
      submit: { [weak self] in self?.submitConfigured() },
      stop: { [weak self] in self?.stop() },
      togglePause: { [weak self] in self?.togglePause() },
      addRequirement: { [weak self] text in
        guard let self else { return false }
        let added = self.appendRequirement(text)
        if added {
          self.hud?.makeFirstResponder(nil)
          self.hud?.resignKey()
        }
        return added
      },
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
    guard permissionsReady else {
      status = "需要权限"
      appendConcise(.warning, "请先完成辅助功能与屏幕录制授权")
      return
    }
    grace?.cancel()
    arbiter.stop()
    pauseGate.reset()
    requirements.reset()
    manualAnnotate = false
    if listening { toggleVoice() }
    interruptedByUser = false
    running = true
    paused = false
    logs = []
    operationLog = []
    lastStatusDetail = ""
    currentGoal = goal
    followUpTask = nil
    status = "执行中"
    metrics = Metrics()
    appendConcise(.info, "任务开始", detail: String(goal.prefix(160)))
    guard let config else {
      running = false
      status = "未配置"
      appendLog("模型决策尚未开启：请在「API 与模型」中打开「允许所有任务使用云端/本地模型决策」，或重新点击「保存并启用模型」。所有任务都需要模型决策。")
      return
    }
    hud?.makeFirstResponder(nil)
    hud?.resignKey()
    GuideAnnotationPresenter.shared.clear()
    overlay.begin()
    overlay.compactStatus = hud?.isVisible == true
    // Guide mode also needs the input monitor to wait for real user actions and to keep
    // Esc×2 emergency stop working; interruption stays disabled.
    installArbiter()
    logs = ["模式 · \(mode.rawValue) · 模型 · " + config.model]
    let telemetry = RunTelemetry(enabled: telemetryEnabled || config.enableTelemetry)
    let gate = pauseGate
    let requirementBox = requirements
    let preferences = self.preferences
    let gateway = ModelGateway(config: config, recentTasks: recentTasks)
    let agent = AgentCore(
      planner: gateway,
      log: { [weak self] text in
        DispatchQueue.main.async { self?.appendLog(text) }
      }, report: { [weak self] m in DispatchQueue.main.async { self?.metrics = m } },
      approve: { [weak self] detail in
        await withTaskCancellationHandler(
          operation: { await self?.confirm(detail) ?? false },
          onCancel: { Task { @MainActor in self?.respond(false) } })
      },
      visual: { [weak self] event in
        guard let self else { throw CancellationError() }
        if case .guide(let cue) = event {
          // Guide mode annotations live on their own Skydive-style overlay, not on the
          // task canvas status/pointer layer.
          GuideAnnotationPresenter.shared.show(cue)
          return
        }
        if case .status(let title, let body) = event {
          self.overlay.compactStatus = self.hud?.isVisible == true
          self.status = title
          self.lastStatusDetail = body
        }
        try await self.overlay.show(event)
      },
      mode: mode,
      instantRouting: instantRouting,
      telemetry: telemetry,
      pauseGate: { try await gate.waitIfPaused() },
      additionalRequirements: { requirementBox.snapshot() },
      pace: preferences.operationSpeed.delayMultiplier)
    job = Task { [weak self] in
      guard let self else { return }
      var outcome = TaskOutcome.completed
      var summary = ""
      defer {
        self.pauseGate.reset()
        self.paused = false
        self.requirements.reset()
        if self.interruptedByUser && self.arbiter.isRunning {
          self.grace = Task { [arbiter = self.arbiter] in
            do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
            arbiter.stop()
          }
        } else {
          self.arbiter.stop()
        }
        GuideAnnotationPresenter.shared.clear()
        self.overlay.end(success: self.status == "已完成")
        self.running = false
        self.job = nil
        self.respond(false)
        if let task = TaskMemory.make(
          goal: self.currentGoal, outcome: outcome, summary: summary.isEmpty ? self.status : summary)
        {
          self.recentTasks = TaskMemory.appending(task, to: self.recentTasks)
        }
      }
      do {
        try Task.checkCancellation()
        try await bounded(600) { try await agent.run(goal) }
        try Task.checkCancellation()
        self.status = "已完成"
        outcome = .completed
        summary = self.lastStatusDetail.isEmpty ? "任务已完成" : self.lastStatusDetail
        if summary.hasPrefix("正在") || summary.hasPrefix("回答") { summary = "任务已完成" }
        self.appendConcise(.success, "任务完成", detail: summary)
      } catch {
        let interrupted = self.interruptedByUser
        let cancelled = Task.isCancelled
        self.status = interrupted ? "已让权" : (cancelled ? "已停止" : "未完成")
        if cancelled && !interrupted {
          outcome = .stopped
          summary = "任务已停止"
          self.appendConcise(.info, "任务已停止")
        } else if interrupted {
          outcome = .stopped
          summary = "检测到手动操作，已停止并让权"
        } else {
          outcome = .failed
          let detail = (error as? LocalizedError)?.errorDescription ?? "系统或网络错误，请检查连接和权限"
          summary = detail
          self.appendLog(detail)
        }
      }
    }
  }
}
