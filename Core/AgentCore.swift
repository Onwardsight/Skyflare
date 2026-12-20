// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

func bounded<T>(_ seconds: Int, _ body: @escaping () async throws -> T) async throws -> T {
  try await withThrowingTaskGroup(of: T.self) { g in
    g.addTask { try await body() }
    g.addTask {
      try await Task.sleep(for: .seconds(seconds))
      throw Failure("操作超时")
    }
    defer { g.cancelAll() }
    return try await g.next()!
  }
}

/// A Skydive-style on-screen annotation shown in Guide mode: a black callout card with an
/// optional cyan arrow pointing at the control the user should operate.
struct GuideCue: Equatable {
  var title: String
  var lines: [String]
  var target: CGPoint?
}

enum VisualEvent {
  case status(String, String)
  case pointer(CGPoint, Tool)
  case mark(Call, window: AXUIElement? = nil)
  case clear
  case guide(GuideCue)
}
struct AgentCore {
  let planner: Planner
  let log: (String) -> Void
  let report: (Metrics) -> Void
  let approve: (String) async -> Bool
  let visual: (VisualEvent) async throws -> Void
  let mode: RunMode
  let instantRouting: Bool
  let telemetry: RunTelemetry?
  /// Awaited between steps so the user can pause/resume without losing task state.
  let pauseGate: () async throws -> Void
  /// Requirements appended by the user while the task is running.
  let additionalRequirements: () -> [String]
  /// Operation speed multiplier from AgentPreferences (slow > 1, fast < 1).
  let pace: Double
  /// How long (seconds) the loop waits with no model requests when the screen is unchanged.
  let stallTimeout: TimeInterval
  let perception = PerceptionEngine()

  init(
    planner: Planner,
    log: @escaping (String) -> Void,
    report: @escaping (Metrics) -> Void,
    approve: @escaping (String) async -> Bool,
    visual: @escaping (VisualEvent) async throws -> Void,
    mode: RunMode = .drive,
    instantRouting: Bool = false,
    telemetry: RunTelemetry? = nil,
    pauseGate: @escaping () async throws -> Void = {},
    additionalRequirements: @escaping () -> [String] = { [] },
    pace: Double = 1.0,
    stallTimeout: TimeInterval = 90
  ) {
    self.planner = planner
    self.log = log
    self.report = report
    self.approve = approve
    self.visual = visual
    self.mode = mode
    self.instantRouting = instantRouting
    self.telemetry = telemetry
    self.pauseGate = pauseGate
    self.additionalRequirements = additionalRequirements
    self.pace = pace.isFinite && pace > 0 ? min(3, max(0.25, pace)) : 1.0
    self.stallTimeout = stallTimeout.isFinite && stallTimeout > 0 ? stallTimeout : 90
  }

  /// Current goal including mid-task requirements. Requirements are validated by the host
  /// before being added; old task memory is never merged into the goal.
  private func effectiveGoal(_ goal: String) -> String {
    let extra = additionalRequirements().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !extra.isEmpty else { return goal }
    return goal + "\n任务进行中用户追加的要求（必须一并满足）：\n"
      + extra.map { "- " + $0 }.joined(separator: "\n")
  }

  /// Bring the previously bound app/window back to the front instead of stopping the task.
  /// Returns false only when the target app has quit/been uninstalled or cannot be activated.
  func restoreExpected(pid: pid_t, window: AXUIElement?) async -> Bool {
    guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
    let appRef = AXUIElementCreateApplication(pid)
    for attempt in 0..<8 {
      if Task.isCancelled { return false }
      let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      var sameWindow = true
      if let window {
        if let raw = appRef.read("AXFocusedWindow"), CFGetTypeID(raw) == AXUIElementGetTypeID() {
          sameWindow = CFEqual(raw as! AXUIElement, window)
        } else {
          sameWindow = false
        }
      }
      if front && sameWindow { return true }
      if !front { _ = app.activate(options: []) }
      if let window, !sameWindow {
        AXUIElementPerformAction(window, "AXRaise" as CFString)
        AXUIElementSetAttributeValue(appRef, "AXFocusedWindow" as CFString, window)
      }
      try? await pause(150 * (attempt + 1))
    }
    return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
  }

  /// Builds the Guide mode annotation for the current planned action. The target point is
  /// in global Quartz (top-left origin) coordinates; nil shows a centered card without arrow.
  func guideCue(for call: Call, purpose: String, state: SceneState) -> GuideCue {
    let target = call["target"]
    switch call.tool {
    case .click_element, .find_element:
      if let node = (try? state.locate(target, button: call.tool == .click_element))
        ?? (try? state.locate(target, field: true)) ?? (try? state.locate(target)),
        let r = node.rect
      {
        return GuideCue(
          title: target.isEmpty ? purpose : target, lines: ["点击这里"],
          target: CGPoint(x: r.midX, y: r.midY))
      }
      return GuideCue(
        title: target.isEmpty ? "点击" : target,
        lines: [purpose.isEmpty ? "找到这个控件并点击" : purpose], target: nil)
    case .type_text:
      if let node = (try? state.locate(target, field: true)) ?? (try? state.locate(target)),
        let r = node.rect
      {
        let safe = SafetyEngine.redactSensitive(call["text"])
        let shown = safe.count > 28 ? String(safe.prefix(28)) + "…" : safe
        return GuideCue(
          title: target, lines: ["在这里输入：\(shown)"], target: CGPoint(x: r.midX, y: r.midY))
      }
      return GuideCue(title: target, lines: ["在这里输入文字"], target: nil)
    case .press_key:
      let point = state.nodes.first(where: { $0.focus })?.rect.map {
        CGPoint(x: $0.midX, y: $0.midY)
      }
      return GuideCue(title: call["key"], lines: ["按下这个快捷键"], target: point)
    case .scroll:
      let lines = Int(call["lines"]) ?? 0
      let point = state.window?.bounds.map { CGPoint(x: $0.midX, y: $0.midY) }
      return GuideCue(
        title: "滚动", lines: [lines >= 0 ? "向下滚动" : "向上滚动"], target: point)
    case .navigate_url:
      let field = try? state.locate("地址栏", field: true)
      let point = field?.rect.map { CGPoint(x: $0.midX, y: $0.midY) }
      return GuideCue(title: "打开网址", lines: [call["url"]], target: point)
    case .open_app, .activate_app:
      return GuideCue(title: "打开应用", lines: ["打开「\(call["app"])」"], target: nil)
    case .click_coordinate:
      let point = state.window?.bounds.flatMap { try? VisualTarget.resolve(call, in: $0) }
      return GuideCue(title: purpose.isEmpty ? "点击" : purpose, lines: ["点击这里"], target: point)
    case .move_mouse:
      let point = state.window?.bounds.flatMap { try? VisualTarget.resolve(call, in: $0) }
      return GuideCue(title: "移动鼠标", lines: ["移动到这里"], target: point)
    default:
      return GuideCue(
        title: call.tool.rawValue, lines: [purpose.isEmpty ? "手动完成这一步" : purpose],
        target: nil)
    }
  }

  /// Timestamp of the last physical key/mouse-down event, measured with system uptime.
  /// Works even when the input event tap is unavailable.
  private func lastPhysicalInputTime() -> TimeInterval {
    let source = CGEventSourceStateID.combinedSessionState
    let now = ProcessInfo.processInfo.systemUptime
    let ages = [
      CGEventSource.secondsSinceLastEventType(source, eventType: .keyDown),
      CGEventSource.secondsSinceLastEventType(source, eventType: .leftMouseDown),
      CGEventSource.secondsSinceLastEventType(source, eventType: .rightMouseDown),
      CGEventSource.secondsSinceLastEventType(source, eventType: .leftMouseDragged),
      CGEventSource.secondsSinceLastEventType(source, eventType: .scrollWheel),
    ]
    return now - (ages.min() ?? 10)
  }

  static func switchesAway(_ call: Call, from state: SceneState) -> Bool {
    guard call.tool == .open_app || call.tool == .activate_app,
      let id = AppCatalog.resolve(call["app"]) else { return false }
    return id != state.bundle && AppCatalog.isControllable(bundle: id)
  }

  static func stateSignature(_ s: SceneState) -> String {
    "\(s.pid)|\(s.bundle)|\(s.title)|\(s.page)|\(s.digest)"
  }

  /// Coarse signature that ignores transient accessibility digest churn. Used for waiting.
  static func stableSignature(_ s: SceneState) -> String {
    "\(s.pid)|\(s.bundle)|\(s.title)|\(s.page)"
  }

  /// Waits without calling the model until the UI changes, the user physically does something
  /// or the timeout expires. Used to avoid burning model requests while nothing progresses.
  func waitForActivity(before: SceneState, activity: Int, timeout: TimeInterval) async throws {
    let signature = Self.stableSignature(before)
    let deadline = tick() + timeout
    while tick() < deadline {
      try Task.checkCancellation()
      try await pauseGate()
      try await pause(250)
      // A shallow snapshot never populates AXWebArea URL. Compare like with like.
      let now = perception.snapshot(tree: !before.page.isEmpty)
      let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
      let inputChanged = InputArbiter.userActivityCount() != activity
        && (mode != .guide || frontPid == before.pid)
      if Self.stableSignature(now) != signature || inputChanged { return }
    }
    throw Failure("界面长时间没有变化，已停止以避免重复请求模型")
  }

  func run(_ goal: String) async throws {
    let begin = tick()
    var metrics = Metrics()
    defer {
      metrics.totalMS = Int((tick() - begin) * 1000)
      report(metrics)
    }
    guard !goal.isEmpty, goal.count <= 1000, !SafetyEngine.privateText(goal),
      !SafetyEngine.risky(goal)
    else { throw Failure("已拦截敏感指令或超长内容") }
    telemetry?.record("start", ["goal": SafetyEngine.redactSensitive(goal), "mode": mode.rawValue])
    let actions = ActionEngine(perception: perception)
    var records = [ResultRecord]()
    if instantRouting, let fastCalls = InstantRouter.match(goal), !fastCalls.isEmpty {
      for (idx, call) in fastCalls.enumerated() {
        try Task.checkCancellation()
        try await pauseGate()
        try SafetyEngine.check(call)
        log("快路径 · \(call.tool.rawValue)（零模型请求）")
        if mode == .dryRun && !call.tool.readOnly {
          log("预演模式 · 跳过实际执行 \(call.tool.rawValue)")
          telemetry?.record("instant_dry_run", ["step": idx + 1, "tool": call.tool.rawValue])
          try await visual(.status("预演完成（未执行真实操作）", "快路径已跳过 \(call.tool.rawValue)"))
          return
        }
        if mode == .guide && !call.tool.readOnly {
          log("仅引导模式 · 已阻止副作用操作 \(call.tool.rawValue)")
          telemetry?.record("instant_guide_blocked", ["step": idx + 1, "tool": call.tool.rawValue])
          let label = call["app"].isEmpty ? call.tool.rawValue : call["app"]
          try await visual(.guide(GuideCue(title: label, lines: ["请手动完成这一步"], target: nil)))
          try await visual(.status("引导结束（未执行真实操作）", "已标注 \(call.tool.rawValue)"))
          return
        }
        if call.tool == .clear_marks {
          let start = tick()
          try await visual(.clear)
          let ms = Int((tick() - start) * 1000)
          metrics.toolMS += ms
          report(metrics)
          log("✓ 标记已清除 · \(ms) ms")
          telemetry?.record("instant_ok", ["step": idx + 1, "tool": call.tool.rawValue, "ms": ms])
          continue
        }
        if ![Tool.open_app, .activate_app, .get_active_window, .wait, .mark_screen, .clear_marks]
          .contains(call.tool), !AXIsProcessTrusted()
        {
          throw Failure("当前应用未获辅助功能权限，请到系统权限授权此副本")
        }
        let now = perception.snapshot()
        guard !now.sensitive else {
          let detail = now.sensitiveReason.isEmpty ? "可能敏感的控件" : now.sensitiveReason
          throw Failure("窗口包含\(detail)，已停止快路径操作")
        }
        if SafetyEngine.confirmation(call, in: now) {
          let detail = call.args.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }.joined(
            separator: "\n")
          guard await approve("\(now.summary)\n快路径 · \(call.tool.rawValue)\n\(detail)\n请核对目标并确认执行。")
          else {
            log("未授权或等待超时，跳过快路径操作 \(call.tool.rawValue)")
            try await visual(.status("已跳过", "未授权或等待超时"))
            return
          }
        }
        try await visual(.status("正在" + goal, now.name))
        let start = tick()
        let msg = try await bounded(10) { try await actions.perform(call, now) }
        let after = perception.snapshot(tree: false)
        if [.open_app, .activate_app].contains(call.tool) {
          if after.bundle != Apps.id(call["app"]) {
            if let app = NSRunningApplication.runningApplications(
              withBundleIdentifier: Apps.id(call["app"]) ?? "").first
            {
              _ = app.activate(options: [])
              try? await pause(250)
            }
            let retried = perception.snapshot(tree: false)
            guard retried.bundle == Apps.id(call["app"]) else {
              throw Failure("应用未能切换到前台，任务停止")
            }
          }
        } else if !call.tool.readOnly && after.pid != now.pid {
          guard await restoreExpected(pid: now.pid, window: now.window) else {
            throw Failure("无法将目标应用切回前台，任务停止")
          }
        }
        let ms = Int((tick() - start) * 1000)
        metrics.toolMS += ms
        report(metrics)
        log("✓ \(msg) · \(ms) ms")
        telemetry?.record("instant_ok", ["step": idx + 1, "tool": call.tool.rawValue, "ms": ms])
      }
      try await visual(.status("快路径 · 已完成", "零模型请求直达完成"))
      return
    }
    var typedAddress: (field: AXUIElement, url: String)?
    var failures = 0
    var invalid = 0
    var expected: pid_t?
    var expectedWindow: AXUIElement?
    var attemptedCalls: [Call] = []
    var lastStateSignature: String?
    var requestsAtState = 0
    var lastUserActivity = InputArbiter.userActivityCount()
    for turn in 1...60 {
      try Task.checkCancellation()
      try await pauseGate()
      try await visual(.status("正在观察屏幕", "读取当前窗口"))
      var before = perception.snapshot()
      // In Guide mode the user is expected to switch apps and act; never drag them back to
      // the app that was frontmost when the task started. Just re-bind to the current app.
      if mode != .guide, let expected,
        expected != before.pid || (expectedWindow != nil && expectedWindow != before.window)
      {
        if await restoreExpected(pid: expected, window: expectedWindow) {
          before = perception.snapshot()
          log("前台已切回目标应用，继续任务")
          if expectedWindow != nil, before.window != expectedWindow { expectedWindow = before.window }
        } else if let app = NSRunningApplication(processIdentifier: expected), !app.isTerminated {
          throw Failure("无法将目标应用切回前台，任务停止")
        } else {
          throw Failure("目标应用已退出或被卸载，任务停止")
        }
      }
      let originalBounds = before.window?.bounds
      guard !before.sensitive else {
        let detail = before.sensitiveReason.isEmpty ? "可能敏感的控件" : before.sensitiveReason
        throw Failure("窗口包含\(detail)，未将其发送到云端")
      }
      expected = before.pid
      expectedWindow = before.window
      let stateSig = Self.stateSignature(before)
      let activity = InputArbiter.userActivityCount()
      if stateSig != lastStateSignature || activity != lastUserActivity {
        attemptedCalls.removeAll()
        requestsAtState = 0
        lastStateSignature = stateSig
        lastUserActivity = activity
      }
      if requestsAtState >= 5 {
        log("界面持续没有变化，暂停请求模型，等待界面变化")
        try await visual(.status("等待界面变化", "已暂停重复请求"))
        try await waitForActivity(before: before, activity: activity, timeout: stallTimeout)
        attemptedCalls.removeAll()
        requestsAtState = 0
        lastStateSignature = nil
        continue
      }
      requestsAtState += 1
      let title = "第 \(turn) 步 · \(planner.displayName)"
      log(title + " 正在决策")
      try await visual(.status("正在思考", before.name))
      let decision: Decision
      do {
        decision = try await planner.next(effectiveGoal(goal), before, records, &metrics)
      } catch {
        try Task.checkCancellation()
        if let failure = error as? Failure,
          ["未收到完整工具调用", "模型未提供操作目的或验收条件", "参数不完整或多余"].contains(failure.localizedDescription),
          invalid < 2
        {
          invalid += 1
          log("未执行 · " + failure.localizedDescription + "，请模型重新决策")
          continue
        }
        throw error
      }
      invalid = 0
      report(metrics)
      try Task.checkCancellation()
      var c = decision.call
      do {
        try SafetyEngine.check(c)
      } catch {
        try Task.checkCancellation()
        let reason = (error as? Failure)?.localizedDescription ?? "系统操作失败"
        if ["参数无效", "参数不完整或多余", "数值越界"].contains(reason), invalid < 2 {
          invalid += 1
          let detail = c.args.sorted { $0.key < $1.key }
            .map { "\($0.key)=\(SafetyEngine.redactSensitive($0.value.prefix(80).description))" }
            .joined(separator: " ")
          log("未执行 · \(c.tool.rawValue) \(reason)（\(detail)），请模型修正参数")
          try await visual(.status("正在重新判断", "\(reason)，请模型修正参数"))
          continue
        }
        throw error
      }
      // Never send an unapproved Return into a form. Resolve the verified address directly.
      if c.tool == .press_key, c["key"] == "return", let typedAddress,
        let field = before.nodes.first(where: { $0.focus && $0.ref == typedAddress.field }),
        SafetyEngine.addressBar(field, in: before), field.ref.str("AXValue") == typedAddress.url {
        c = Call(.navigate_url, ["url": typedAddress.url])
        try SafetyEngine.check(c)
      }
      typedAddress = nil
      log("目的 · " + decision.purpose + "\n预期 · " + decision.expected)
      try await visual(.status(decision.purpose, decision.expected))
      if c.tool == .report_blocked { throw Failure("模型报告阻碍 · " + c["problem"]) }
      if c.tool == .reply {
        let answer = c["text"].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw Failure("回答内容为空") }
        log("回答 · " + answer)
        try await visual(.status("回答", answer))
        return
      }
      if c.tool == .finish_task {
        guard let step = Int(c["step"]), records.indices.contains(step - 1), records[step - 1].ok,
          records[step - 1].tool != .wait, records.last?.ok == true
        else { throw Failure("完成依据未指向成功步骤") }
        if mode == .drive, let lastClick = records.lastIndex(where: { $0.tool == .click_coordinate && $0.ok }),
          step - 1 < lastClick {
          throw Failure("完成依据早于最后一次坐标点击，请核对实际结果")
        }
        if mode == .drive && records[step - 1].simulated {
          throw Failure("完成依据不能引用未执行的预演步骤")
        }
        if let fresh = try? refresh(before), fresh.title != before.title {
          log("窗口内容在最终检查时已变化，重新观察后继续")
          continue
        }
        if records[step - 1].simulated {
          let label = mode == .dryRun ? "预演结束（未执行真实操作）" : "引导结束（未执行真实操作）"
          log("\(label) · " + c["evidence"] + "（记录 \(step)）")
          try await visual(.status(label, c["evidence"]))
          return
        }
        log("\(planner.displayName) 判断完成 · " + c["evidence"] + "（记录 \(step)）")
        try await visual(.status("\(planner.displayName) · 已完成", c["evidence"]))
        return
      }
      if attemptedCalls.contains(c) {
        log("未执行 · 模型重复了同一操作且界面未变化，等待界面变化（不再请求模型）")
        try await visual(.status("等待界面变化", "重复操作已暂停执行"))
        try await waitForActivity(before: before, activity: activity, timeout: stallTimeout)
        attemptedCalls.removeAll()
        requestsAtState = 0
        lastStateSignature = nil
        continue
      }
      attemptedCalls.append(c)
      if mode == .dryRun && !c.tool.readOnly {
        log("预演模式 · 跳过执行 \(c.tool.rawValue)")
        records.append(ResultRecord(tool: c.tool, ok: true, message: "预演已跳过", ms: 0, simulated: true))
        continue
      }
      if mode == .guide && !c.tool.readOnly {
        let cue = guideCue(for: c, purpose: decision.purpose, state: before)
        log("指导模式 · 标注「\(cue.title)」")
        let baseline = InputArbiter.userActivityCount()
        let cueTime = ProcessInfo.processInfo.systemUptime
        try await visual(.guide(cue))
        records.append(
          ResultRecord(tool: c.tool, ok: true, message: "已标注，等待手动完成", ms: 0, simulated: true))
        // Wait for a real physical user action. No model requests are sent while waiting, so
        // a slow user or a re-rendered page can never trigger a request loop.
        let targeted = cue.target != nil
        var progressed = false
        while !progressed {
          try Task.checkCancellation()
          try await pauseGate()
          try await pause(120)
          let now = perception.snapshot(tree: false)
          let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
          let inputChanged =
            InputArbiter.userActivityCount() != baseline || lastPhysicalInputTime() > cueTime + 0.15
          if targeted {
            // For a specific control, only input inside the target app (or a page change in
            // that app) counts; unrelated typing in another app must not advance the guide.
            if inputChanged && frontPid == before.pid { progressed = true }
            if now.pid == before.pid && (now.title != before.title || now.page != before.page) {
              progressed = true
            }
          } else if inputChanged || now.pid != before.pid || now.title != before.title
            || now.page != before.page
          {
            progressed = true
          }
        }
        // Let the UI settle after the user's click/typing before observing again.
        try await pause(450)
        continue
      }
      if ![Tool.open_app, .activate_app, .get_active_window, .wait, .mark_screen, .clear_marks]
        .contains(c.tool), !AXIsProcessTrusted()
      {
        throw Failure("当前应用未获辅助功能权限，请到系统权限授权此副本")
      }
      if before.viewOnly && !c.tool.readOnly && mode == .drive && !Self.switchesAway(c, from: before) {
        throw Failure("「\(before.name)」仅支持查看与引导，不会自动修改此应用")
      }
      let candidate: VisualTarget?
      do {
        if c.tool == .click_coordinate {
          let current = try refresh(before)
          guard let x = Int(c["x"]), let y = Int(c["y"]), let bounds = originalBounds,
            let frame = decision.coordinateFrame, frame.bounds == bounds,
            bounds == current.window?.bounds, bounds.contains(CGPoint(x: x, y: y))
          else { throw Failure("目标窗口位置改变或坐标越界，未点击") }
          candidate = VisualTarget(point: CGPoint(x: x, y: y), frame: frame,
                                   source: "屏幕坐标")
        } else {
          candidate = try await prepare(c, state: before, metrics: &metrics)
        }
      } catch let error as LocatorError {
        failures += 1
        guard failures <= 3 else {
          throw Failure("连续多次未能定位目标，任务停止：\(error.localizedDescription)")
        }
        let detail = "尚未执行 · " + error.localizedDescription + "，请重新观察并换用明确的目标"
        records.append(ResultRecord(tool: c.tool, ok: false, message: detail, ms: 0))
        log(detail)
        try await visual(.status("正在重新定位", detail))
        continue
      } catch {
        try Task.checkCancellation()
        failures += 1
        let reason = (error as? Failure)?.localizedDescription ?? "目标状态发生变化"
        guard failures <= 3 else {
          throw Failure("连续多次未能完成操作，任务停止：\(reason)")
        }
        log("未执行 · \(reason)，重新观察后继续")
        try await visual(.status("正在重新观察", reason))
        continue
      }
      if let candidate {
        report(metrics)
        c = candidate.click
        try SafetyEngine.check(c)
        try await visual(.pointer(candidate.point, .find_element))
      }
      let requiresApproval = SafetyEngine.confirmation(c, in: before)
        || (candidate != nil && SafetyEngine.requiresReview(decision.call["target"]))
      if requiresApproval {
        let detail = c.args.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }.joined(
          separator: "\n")
        let prompt = candidate.map {
          let label = decision.call.tool == .click_coordinate ? decision.purpose : decision.call["target"]
          return "\($0.source) · \(label)\n\(before.summary)\n此操作涉及敏感内容，请确认后执行。"
        } ?? "\(before.summary)\n\(c.tool.rawValue)\n\(detail)\n此操作涉及敏感内容，请确认后执行。"
        guard await approve(prompt) else {
          if candidate != nil { throw Failure("未授权或等待超时，未执行坐标点击") }
          log("未授权或等待超时，已跳过 \(c.tool.rawValue)")
          records.append(ResultRecord(tool: c.tool, ok: false, message: "未授权或等待超时，已跳过", ms: 0, simulated: true))
          continue
        }
      }
      try Task.checkCancellation()
      try await pauseGate()
      var now = perception.snapshot()
      if before.pid != now.pid || before.window != now.window {
        if await restoreExpected(pid: before.pid, window: before.window) {
          now = perception.snapshot()
        } else if let app = NSRunningApplication(processIdentifier: before.pid), !app.isTerminated {
          throw Failure("无法将目标应用切回前台，任务停止")
        } else {
          throw Failure("目标应用已退出或被卸载，任务停止")
        }
      }
      guard !now.sensitive else { throw Failure("窗口出现敏感控件，已停止任务") }
      if before.pid != now.pid || before.window != now.window || before.page != now.page {
        log("未执行 · 界面在确认期间发生变化，重新观察后继续")
        continue
      }
      if !requiresApproval && c.tool == .type_text {
        guard let original = try? before.locate(c["target"], field: true),
          let current = try? now.locate(c["target"], field: true),
          original.ref == current.ref, SafetyEngine.routineInput(c, node: current, in: now)
        else {
          log("未执行 · 输入目标已变化，重新观察后继续")
          continue
        }
      }
      try await visual(.status(decision.purpose, decision.expected))
      log("执行 · " + c.tool.rawValue)
      let start = tick()
      func record(_ ok: Bool, _ message: String) {
        let ms = Int((tick() - start) * 1000)
        metrics.toolMS += ms
        records.append(ResultRecord(tool: c.tool, ok: ok, message: message, ms: ms))
        log("\(ok ? "✓":"×") \(message) · \(ms) ms")
        report(metrics)
      }
      do {
        if c.tool == .navigate_url { try await visual(.status("正在等待网页加载", "加载完成后再操作")) }
        let message = try await bounded(c.tool == .navigate_url ? 38 : 15) { () async throws -> String in
          switch c.tool {
          case .mark_screen:
            try await visual(.mark(c, window: now.window))
            return "已绘制 " + c["style"] + " · " + c["label"]
          case .clear_marks:
            try await visual(.clear)
            return "标记已清除"
          default: break
          }
          let point: CGPoint?
          switch c.tool {
          case .type_text, .click_element, .find_element:
            let node = try now.locate(
              c["target"], field: c.tool == .type_text, button: c.tool == .click_element)
            point = node.rect.map { CGPoint(x: $0.midX, y: $0.midY) }
          case .click_coordinate, .move_mouse: point = CGPoint(x: Int(c["x"])!, y: Int(c["y"])!)
          case .press_key, .scroll:
            point = now.nodes.first(where: { $0.focus })?.rect.map {
              CGPoint(x: $0.midX, y: $0.midY)
            }
          default: point = nil
          }
          if let point {
            try await visual(.pointer(point, c.tool))
            try Task.checkCancellation()
          }
          if let candidate {
            let latest = try refresh(now)
            let current = try await LocalOCR.frame(latest)
            guard current.unchanged(from: candidate.frame) else {
              throw Failure("确认期间窗口画面已变化，已取消旧坐标点击")
            }
            try await visual(.status("正在点击并核对结果", decision.expected))
            return try await actions.perform(c, latest, baseline: current)
          }
          return try await actions.perform(c, now)
        }
        try Task.checkCancellation()
        var after = perception.snapshot(tree: false)
        if [.open_app, .activate_app].contains(c.tool) {
          if after.bundle != Apps.id(c["app"]) {
            if let app = NSRunningApplication.runningApplications(
              withBundleIdentifier: Apps.id(c["app"]) ?? "").first
            {
              _ = app.activate(options: [])
              try? await pause(250)
              after = perception.snapshot(tree: false)
            }
            guard after.bundle == Apps.id(c["app"]) else {
              throw Failure("应用未能切换到前台，任务停止")
            }
          }
        } else if after.pid != now.pid {
          if await restoreExpected(pid: now.pid, window: now.window) {
            after = perception.snapshot(tree: false)
          } else if let app = NSRunningApplication(processIdentifier: now.pid), !app.isTerminated {
            throw Failure("无法将目标应用切回前台，任务停止")
          } else {
            throw Failure("目标应用已退出或被卸载，任务停止")
          }
        }
        if c.tool == .type_text, SafetyEngine.routineURL(c["text"]),
          let field = try? now.locate(c["target"], field: true), SafetyEngine.addressBar(field, in: now) {
          typedAddress = (field.ref, c["text"])
        }
        expected = after.pid
        expectedWindow = after.window
        record(true, message)
        failures = 0
        try await visual(.status("正在核对操作结果", c.tool == .capture_screen ? "本机识别完成" : message))
      } catch {
        try Task.checkCancellation()
        let reason = (error as? Failure)?.localizedDescription ?? "系统操作失败"
        record(false, reason)
        failures += 1
        guard failures <= 3 else {
          throw Failure("连续多次未能完成操作，任务停止：\(reason)")
        }
        log("操作未成功，重新观察后继续")
        try await visual(.status("正在重新判断", "上一步未成功，继续尝试"))
      }
    }
    throw Failure("超过 60 步上限")
  }
}
