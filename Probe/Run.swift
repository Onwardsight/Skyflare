// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

// Offline integration fixture, never compiled into the application.
final class Fixture: Planner {
  var plans: [Call]
  init(_ plans: [Call]) { self.plans = plans }
  func next(
    _ goal: String, _ state: SceneState, _ records: [ResultRecord], _ metrics: inout Metrics
  ) async throws -> Decision {
    guard !plans.isEmpty else { throw Failure("缺少测试步骤") }
    let c = plans.removeFirst()
    return Decision(call: c, purpose: "集成测试 · " + c.tool.rawValue, expected: "核对本机测试页面")
  }
}
@main struct Acceptance {
  @MainActor static func main() async {
    _ = NSApplication.shared
    let overlay = Overlay()
    let fixture = Fixture([
      Call(.open_app, ["app": "Safari"]),
      Call(.navigate_url, ["url": "http://127.0.0.1:8765/"]),
      Call(.find_element, ["target": "搜索框"]),
      Call(
        .mark_screen,
        [
          "x": "90", "y": "110", "width": "320", "height": "90", "style": "ellipse",
          "color": "#2277FF", "stroke": "4", "seconds": "10", "label": "屏幕标记测试",
        ]),
      Call(.type_text, ["target": "搜索框", "text": "人工智能"]),
      Call(.click_element, ["target": "显示结果"]),
      Call(.verify_state, ["target": "Lite Success"]),
      Call(.finish_task, ["step": "7", "evidence": "已匹配测试页标题"]),
    ])
    let agent = AgentCore(
      planner: fixture, log: { print($0) }, report: { _ in },
      approve: { message in
        let s = PerceptionEngine().snapshot()
        if message.contains("navigate_url") { return message.contains("http://127.0.0.1:8765/") }
        return s.page == "http://127.0.0.1:8765/" && s.title == "Lite Sandbox"
          && (message.contains("显示结果") || message.contains("人工智能"))
      }, visual: { e in try await overlay.show(e) })
    overlay.begin()
    defer { overlay.reset() }
    let started = ProcessInfo.processInfo.systemUptime
    func report(ok: Bool, reason: String) {
      let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
      let payload: [String: Any] = [
        "probe": "sandbox-integration", "ok": ok, "reason": reason, "elapsed_ms": elapsed,
      ]
      if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
        let line = String(data: data, encoding: .utf8)
      {
        print(line)
      }
      if !ok { exit(1) }
    }
    do {
      try await bounded(45) { try await agent.run("离线集成测试") }
      report(ok: true, reason: "ok")
    } catch {
      report(ok: false, reason: error.localizedDescription)
    }
  }
}
