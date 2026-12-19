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

enum VisualEvent {
  case status(String, String)
  case pointer(CGPoint, Tool)
  case mark(Call)
  case clear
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
  let perception = PerceptionEngine()

  init(
    planner: Planner,
    log: @escaping (String) -> Void,
    report: @escaping (Metrics) -> Void,
    approve: @escaping (String) async -> Bool,
    visual: @escaping (VisualEvent) async throws -> Void,
    mode: RunMode = .drive,
    instantRouting: Bool = false,
    telemetry: RunTelemetry? = nil
  ) {
    self.planner = planner
    self.log = log
    self.report = report
    self.approve = approve
    self.visual = visual
    self.mode = mode
    self.instantRouting = instantRouting
    self.telemetry = telemetry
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
          try await visual(.status("引导结束（未执行真实操作）", "已阻止 \(call.tool.rawValue)"))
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
        if SafetyEngine.confirmation(call) {
          let detail = call.args.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }.joined(
            separator: "\n")
          guard await approve("\(now.summary)\n快路径 · \(call.tool.rawValue)\n\(detail)\n请核对目标并确认执行。")
          else {
            log("未授权或等待超时，跳过快路径操作 \(call.tool.rawValue)")
            try await visual(.status("已跳过", "未授权或等待超时"))
            return
          }
        }
        let start = tick()
        let msg = try await bounded(10) { try await actions.perform(call, now) }
        let after = perception.snapshot(tree: false)
        if [.open_app, .activate_app].contains(call.tool) {
          guard after.bundle == Apps.id(call["app"]) else { throw Failure("前台应用已改变") }
        } else if !call.tool.readOnly && after.pid != now.pid {
          throw Failure("执行时前台已改变")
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
    var previous: Call?
    var repeats = 0
    var failures = 0
    var invalid = 0
    var expected: pid_t?
    var expectedWindow: AXUIElement?
    for turn in 1...60 {
      try Task.checkCancellation()
      let before = perception.snapshot()
      guard !before.sensitive else {
        let detail = before.sensitiveReason.isEmpty ? "可能敏感的控件" : before.sensitiveReason
        throw Failure("窗口包含\(detail)，未将其发送到云端")
      }
      if let expected, expected != before.pid { throw Failure("前台应用已改变，停止任务") }
      let title = "第 \(turn) 步 · \(planner.displayName)"
      log(title + " 正在决策")
      try await visual(.status(title, "正在分析当前状态"))
      let decision: Decision
      do {
        decision = try await planner.next(goal, before, records, &metrics)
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
      let c = decision.call
      try SafetyEngine.check(c)
      log("目的 · " + decision.purpose + "\n预期 · " + decision.expected)
      try await visual(
        .status(title + " · " + c.tool.rawValue, decision.purpose + " → " + decision.expected))
      if c.tool == .report_blocked { throw Failure("模型报告阻碍 · " + c["problem"]) }
      if c.tool == .finish_task {
        guard let step = Int(c["step"]), records.indices.contains(step - 1), records[step - 1].ok,
          records[step - 1].tool != .wait, records.last?.ok == true
        else { throw Failure("完成依据未指向成功步骤") }
        if mode == .drive && records[step - 1].simulated {
          throw Failure("完成依据不能引用未执行的预演步骤")
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == before.pid else {
          throw Failure("最终检查时前台已改变")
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
      repeats = c == previous ? repeats + 1 : 1
      previous = c
      guard repeats <= 3 else { throw Failure("检测到重复操作") }
      if mode == .dryRun && !c.tool.readOnly {
        log("预演模式 · 跳过执行 \(c.tool.rawValue)")
        records.append(ResultRecord(tool: c.tool, ok: true, message: "预演已跳过", ms: 0, simulated: true))
        continue
      }
      if mode == .guide && !c.tool.readOnly {
        log("仅引导模式 · 跳过执行 \(c.tool.rawValue)")
        records.append(ResultRecord(tool: c.tool, ok: true, message: "仅引导已跳过", ms: 0, simulated: true))
        continue
      }
      if ![Tool.open_app, .activate_app, .get_active_window, .wait, .mark_screen, .clear_marks]
        .contains(c.tool), !AXIsProcessTrusted()
      {
        throw Failure("当前应用未获辅助功能权限，请到系统权限授权此副本")
      }
      if SafetyEngine.confirmation(c) {
        let detail = c.args.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }.joined(
          separator: "\n")
        guard await approve("\(before.summary)\n\(c.tool.rawValue)\n\(detail)\n请核对目标，点击或回车可能提交数据。")
        else {
          log("未授权或等待超时，已跳过 \(c.tool.rawValue)")
          records.append(ResultRecord(tool: c.tool, ok: false, message: "未授权或等待超时，已跳过", ms: 0, simulated: true))
          continue
        }
      }
      try Task.checkCancellation()
      let now = perception.snapshot()
      guard before.pid == now.pid, before.window == now.window, !now.sensitive else {
        throw Failure("决策期间窗口或安全状态改变")
      }
      if !c.tool.readOnly && ![Tool.open_app, .activate_app].contains(c.tool) {
        guard before.page == now.page else {
          throw Failure("决策期间页面已改变，已停止操作")
        }
      }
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
        let message = try await bounded(10) { () async throws -> String in
          switch c.tool {
          case .mark_screen:
            try await visual(.mark(c))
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
          return try await actions.perform(c, now)
        }
        try Task.checkCancellation()
        let after = perception.snapshot(tree: false)
        if [.open_app, .activate_app].contains(c.tool) {
          guard after.bundle == Apps.id(c["app"]) else { throw Failure("前台应用已改变") }
        } else if after.pid != now.pid {
          throw Failure("执行时前台已改变")
        }
        expected = after.pid
        expectedWindow = after.window
        record(true, message)
        failures = 0
        try await visual(.status(title + " · 已执行", c.tool == .capture_screen ? "本机识别完成" : message))
      } catch {
        try Task.checkCancellation()
        record(false, (error as? Failure)?.localizedDescription ?? "系统操作失败")
        failures += 1
        guard failures <= 2, c.tool.readOnly else { throw error }
        log("交由 DeepSeek 根据失败结果重新判断")
      }
    }
    throw Failure("超过 60 步上限")
  }
}
