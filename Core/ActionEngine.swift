// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

func tick() -> Double { ProcessInfo.processInfo.systemUptime }
func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
struct ResultRecord: Codable {
  let tool: Tool, ok: Bool, message: String, ms: Int
  let simulated: Bool
  init(tool: Tool, ok: Bool, message: String, ms: Int, simulated: Bool = false) {
    self.tool = tool
    self.ok = ok
    self.message = message
    self.ms = ms
    self.simulated = simulated
  }
}

private func withAXTimeout<T>(_ element: AXUIElement, seconds: Float = 3.0, _ body: () throws -> T)
  rethrows -> T
{
  AXUIElementSetMessagingTimeout(element, seconds)
  defer { AXUIElementSetMessagingTimeout(element, 0) }
  return try body()
}
final class FocusManager {
  struct SavedFocus {
    let app: NSRunningApplication
    let window: AXUIElement?
    let element: AXUIElement?
  }
  func save() -> SavedFocus? {
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    let ref = AXUIElementCreateApplication(app.processIdentifier)
    func element(_ key: String) -> AXUIElement? {
      guard AXIsProcessTrusted() else { return nil }
      return withAXTimeout(ref) {
        guard let value = ref.read(key), CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
      }
    }
    return SavedFocus(
      app: app, window: element("AXFocusedWindow"), element: element("AXFocusedUIElement"))
  }
  func restore(_ saved: SavedFocus) async throws {
    try await activate(saved.app)
    try Task.checkCancellation()
    if let window = saved.window {
      AXUIElementPerformAction(window, "AXRaise" as CFString)
      guard
        try await until(
          timeout: 1,
          {
            guard
              let current = AXUIElementCreateApplication(saved.app.processIdentifier).read(
                "AXFocusedWindow")
            else { return false }
            return CFEqual(current, window)
          })
      else { throw Failure("原窗口已不可用") }
    }
    if let element = saved.element, saved.app.isActive {
      AXUIElementSetAttributeValue(element, "AXFocused" as CFString, kCFBooleanTrue)
    }
  }
  func activate(_ app: NSRunningApplication, timeout: TimeInterval = 1.0) async throws {
    defer { InputArbiter.releaseAll() }
    let rounds = max(1, Int((timeout / 0.1).rounded()))
    for round in 0..<rounds {
      try Task.checkCancellation()
      guard !app.isTerminated else { throw Failure("目标应用已退出") }
      if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
        return
      }
      if round % 3 == 0 { _ = app.activate(options: []) }
      try await pause(100)
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
      throw Failure("多次激活后前台 PID 仍不匹配")
    }
  }
  func until(timeout: TimeInterval, _ condition: () throws -> Bool) async throws -> Bool {
    let deadline = tick() + timeout
    repeat {
      try Task.checkCancellation()
      if try condition() { return true }
      if tick() >= deadline { return false }
      try await pause(40)
    } while true
  }
}
struct ActionEngine {
  let perception: PerceptionEngine
  let focus = FocusManager()
  static func verification(_ target: String, in state: SceneState) throws -> String {
    guard !state.sensitive else { throw Failure("窗口出现敏感控件，停止验证") }
    if state.title == target || state.name == target { return "已匹配窗口" }
    var scope = state
    if state.browser && !target.hasPrefix("AXTabButton:") && !target.hasPrefix("AXTabButton=") {
      // Safari exposes background tabs as radio buttons. Their names cannot prove page state.
      scope.nodes.removeAll { !$0.web && ["AXRadioButton", "AXTabButton"].contains($0.role) }
    }
    return try scope.locate(target).summary
  }
  static func mayUseClickFallback(_ status: AXError) -> Bool {
    status == .actionUnsupported || status == .notImplemented
  }

  /// Ensures the target app/window is in front. If the user switched away, it activates the
  /// app and raises the bound window automatically; it only fails when the app is gone or
  /// cannot be brought to the front at all.
  func front(_ s: SceneState) async throws {
    try Task.checkCancellation()
    guard AXIsProcessTrusted() else { throw Failure("当前应用未获辅助功能权限") }
    if AppCatalog.viewOnlyBundles.contains(s.bundle) {
      throw Failure("「\(s.name)」仅支持查看与引导，不会自动操作")
    }
    guard Apps.isControllable(s.bundle) else { throw Failure("当前应用不在可操作范围内") }
    guard let app = NSRunningApplication(processIdentifier: s.pid), !app.isTerminated else {
      throw Failure("目标应用已退出或被卸载，任务停止")
    }
    let appRef = AXUIElementCreateApplication(s.pid)
    for attempt in 0..<5 {
      try Task.checkCancellation()
      if NSWorkspace.shared.frontmostApplication?.processIdentifier != s.pid {
        _ = app.activate(options: [])
      }
      if let old = s.window {
        let matched = withAXTimeout(appRef) {
          guard let w = appRef.read("AXFocusedWindow") else { return false }
          return CFEqual(w, old)
        }
        if !matched {
          AXUIElementPerformAction(old, "AXRaise" as CFString)
          AXUIElementSetAttributeValue(appRef, "AXFocusedWindow" as CFString, old)
        }
      }
      try await pause(150 * (attempt + 1))
      if NSWorkspace.shared.frontmostApplication?.processIdentifier == s.pid { return }
    }
    throw Failure("无法将目标应用切回前台，任务停止")
  }
  func poll(_ test: (SceneState) -> Bool) async throws {
    guard try await focus.until(timeout: 3.2, { test(perception.snapshot()) }) else {
      throw Failure("未能验证目标状态")
    }
  }
  private func ensureField(_ node: Node, _ s: SceneState) async throws {
    try await front(s)
    guard node.field, !s.sensitive, node.ref.str("AXRole") == node.role,
      !node.ref.str("AXSubrole").contains("Secure"),
      !["AXTitle", "AXDescription", "AXPlaceholderValue", "AXIdentifier", "AXDOMIdentifier"]
        .contains(where: { SafetyEngine.credentialField(node.ref.str($0)) })
    else { throw Failure("输入目标已变化或含敏感信息") }
  }
  private func isFocused(_ node: Node, _ s: SceneState) -> Bool {
    let app = AXUIElementCreateApplication(s.pid)
    if let current = app.read("AXFocusedUIElement") { return CFEqual(current, node.ref) }
    return node.ref.read("AXFocused") as? Bool == true
  }
  private func sendKey(_ code: CGKeyCode, flags: CGEventFlags, to pid: pid_t) throws {
    try Task.checkCancellation()
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
    else { throw Failure("无法创建键盘事件") }
    down.flags = flags
    up.flags = flags
    try InputArbiter.postPair(down, up, to: pid)
  }
  private func normalizedText(_ s: String?) -> String? {
    s?.replacingOccurrences(of: "\r\n", with: "\n")
  }
  /// Basic press_key actions delivered through the shared simulated keyboard module.
  private func pressHotkey(_ key: String, to pid: pid_t) throws {
    let keyboard = try KeyboardInput(target: pid)
    switch key {
    case "cmd+n": try keyboard.shortcut(.n, modifiers: [.command])
    case "cmd+l": try keyboard.shortcut(.l, modifiers: [.command])
    case "cmd+f": try keyboard.shortcut(.f, modifiers: [.command])
    case "cmd+a": try keyboard.shortcut(.a, modifiers: [.command])
    case "tab": try keyboard.press(.tab)
    case "escape": try keyboard.press(.escape)
    case "return": try keyboard.press(.returnKey)
    default: throw Failure("快捷键不可用")
    }
  }

  /// Types text into the verified field. Success is only reported after reading the live
  /// field (and fresh snapshots) back and matching the exact expected value. When the
  /// outcome cannot be confirmed, no keys are resent and the step fails explicitly.
  private func type(_ text: String, in node: Node, state s: SceneState, target: String) async throws
    -> String
  {
    try await ensureField(node, s)
    let original = normalizedText(node.ref.read("AXValue") as? String)
    if let original, !original.isEmpty, SafetyEngine.privateText(original) {
      throw Failure("输入框包含敏感内容，已阻止追加")
    }
    let requested = normalizedText(text) ?? text
    guard !requested.isEmpty else { throw Failure("输入内容为空") }
    if original == requested {
      return "输入框已有相同内容，已跳过重复输入"
    }
    let expected = (original ?? "") + requested
    let verified = "已回读验证 · 新增 \(text.count) 字"
    // Direct AXValue write is only used for empty, writable fields.
    var writable = DarwinBoolean(false)
    if original == "",
      AXUIElementIsAttributeSettable(node.ref, "AXValue" as CFString, &writable) == .success,
      writable.boolValue
    {
      _ = AXUIElementSetAttributeValue(node.ref, "AXFocused" as CFString, kCFBooleanTrue)
      try await ensureField(node, s)
      try Task.checkCancellation()
      if node.ref.read("AXValue") as? String == "",
        AXUIElementSetAttributeValue(node.ref, "AXValue" as CFString, text as CFString) == .success,
        try await focus.until(timeout: 0.6, { normalizedText(node.ref.read("AXValue") as? String) == expected })
      {
        return verified
      }
    }
    try await ensureField(node, s)
    guard let r = node.ref.bounds, !r.isEmpty else { throw Failure("无法定位输入框，未发送按键") }
    let point = CGPoint(x: r.midX, y: r.midY)
    try await click(point, s, node, field: true)
    try await ensureField(node, s)
    _ = AXUIElementSetAttributeValue(node.ref, "AXFocused" as CFString, kCFBooleanTrue)
    guard try await focus.until(timeout: 1.2, { isFocused(node, s) }) else {
      throw Failure("点击后输入焦点未命中目标，未发送按键")
    }
    try await ensureField(node, s)
    // Web fields: wait for the page to finish loading and stabilize, then confirm the
    // same field still owns keyboard focus right before typing.
    if s.browser && node.web {
      let stable = try await waitForPageStable(
        pid: s.pid, window: s.window, timeout: 12, stability: 0.55)
      guard !stable.sensitive else { throw Failure("页面可能包含敏感内容，已停止输入") }
      if stable.window != s.window {
        // The page may open a different window. Re-verify that this field still exists and
        // is focused in the same app before continuing instead of abandoning the task.
        if let app = NSRunningApplication(processIdentifier: s.pid), !app.isTerminated,
          let originalWindow = s.window
        {
          let appRef = AXUIElementCreateApplication(s.pid)
          AXUIElementPerformAction(originalWindow, "AXRaise" as CFString)
          AXUIElementSetAttributeValue(appRef, "AXFocusedWindow" as CFString, originalWindow)
          try? await pause(180)
        }
      }
      try await ensureField(node, s)
      guard try await focus.until(timeout: 1.2, { isFocused(node, s) }) else {
        throw Failure("页面更新后输入焦点已移走，未发送按键")
      }
    }
    let currentRaw = normalizedText(node.ref.read("AXValue") as? String)
    if original == "", currentRaw == requested { return verified }
    // Never replay a full write over partially committed text or a concurrent user edit.
    let remaining: String
    if let current = currentRaw, !current.isEmpty, original == "", requested.hasPrefix(current) {
      remaining = String(requested.dropFirst(current.count))
    } else if currentRaw == original {
      remaining = requested
    } else {
      throw Failure("输入内容已改变，停止以避免重复写入")
    }
    if currentRaw?.isEmpty != true {
      var range = CFRange(location: currentRaw?.utf16.count ?? 0, length: 0)
      if currentRaw == nil || !setCaret(node, &range) {
        let endKey: CGKeyCode = node.role == "AXTextArea" ? 125 : 124
        try sendKey(endKey, flags: .maskCommand, to: s.pid)
        if let current = currentRaw {
          guard try await focus.until(timeout: 0.45, { caretAtEnd(node, current.utf16.count) })
          else { throw Failure("无法确认插入点，保留原文") }
        }
      }
    }
    guard !remaining.isEmpty else { return verified }
    try await ensureField(node, s)
    guard isFocused(node, s) else { throw Failure("输入焦点已移走，未发送按键") }
    // The shared simulated keyboard sends one Unicode pair per extended grapheme cluster
    // with pacing, so web inputs are less likely to drop characters.
    let keyboard = try KeyboardInput(target: s.pid)
    do {
      try await keyboard.type(remaining, characterDelay: 0.012)
    } catch let error as KeyboardInputError {
      throw Failure(error.localizedDescription)
    }
    // Verification window. Keys were already sent: on timeout this throws and the caller
    // stops; the same text is never resent automatically.
    let deadline = tick() + 6.0
    var lastObserved = currentRaw
    var iteration = 0
    repeat {
      try Task.checkCancellation()
      if NSWorkspace.shared.frontmostApplication?.processIdentifier != s.pid {
        guard let app = NSRunningApplication(processIdentifier: s.pid), !app.isTerminated else {
          throw Failure("目标应用已退出或被卸载，任务停止")
        }
        _ = app.activate(options: [])
        try await pause(120)
        iteration += 1
        continue
      }
      iteration += 1
      if let value = normalizedText(node.ref.read("AXValue") as? String) {
        lastObserved = value
        if value == expected { return verified + " · 键盘" }
      }
      if iteration % 5 == 0 {
        let fresh = perception.snapshot()
        guard fresh.pid == s.pid, !fresh.sensitive, fresh.window == s.window else {
          try await pause(110)
          continue
        }
        if let located = try? fresh.locate(target, field: true) {
          if let value = normalizedText(located.ref.read("AXValue") as? String) {
            lastObserved = value
            if value == expected { return verified + " · 键盘" }
            if !value.hasPrefix(expected), value != (original ?? ""), !expected.hasPrefix(value) {
              throw Failure("输入过程中内容被改变，已停止且不会重发")
            }
          }
        }
      }
      try await pause(110)
    } while tick() < deadline
    let observed = SafetyEngine.redactSensitive(String((lastObserved ?? "未知").prefix(40)))
    throw Failure(
      "按键已发送，但未能确认完整输入（当前值：\(observed)）。为避免重复输入，本步不会重发")
  }

  private func setCaret(_ node: Node, _ range: inout CFRange) -> Bool {
    guard let value = AXValueCreate(.cfRange, &range),
      AXUIElementSetAttributeValue(node.ref, "AXSelectedTextRange" as CFString, value) == .success
    else { return false }
    return caretAtEnd(node, range.location)
  }
  private func caretAtEnd(_ node: Node, _ length: Int) -> Bool {
    var range = CFRange()
    guard let raw = node.ref.read("AXSelectedTextRange"), CFGetTypeID(raw) == AXValueGetTypeID(),
      AXValueGetValue(raw as! AXValue, .cfRange, &range)
    else { return false }
    return range.location == length && range.length == 0
  }
  /// Parses the current page URL. Safari's AXURL value is sometimes scheme-less
  /// (for example "127.0.0.1:8765/"), which URL(string:) cannot resolve to a host.
  static func parsedPageURL(_ current: String) -> URL? {
    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
      ["http", "https"].contains(scheme), url.host?.isEmpty == false
    {
      return url
    }
    for prefix in ["https://", "http://"] {
      if let url = URL(string: prefix + trimmed), url.host?.isEmpty == false { return url }
    }
    return nil
  }

  static func urlMatchesNavigation(target: URL, current: String) -> Bool {
    guard let cur = parsedPageURL(current), let curHost = cur.host?.lowercased(),
      let targetHost = target.host?.lowercased(), !targetHost.isEmpty
    else { return false }
    let stripWWW: (String) -> String = { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
    let tBase = stripWWW(targetHost)
    let cBase = stripWWW(curHost)
    guard cBase == tBase || cBase.hasSuffix("." + tBase) else { return false }
    // When the target names an explicit non-default port, the current page must use it.
    if let targetPort = target.port, targetPort != 80, targetPort != 443 {
      guard cur.port == targetPort else { return false }
    }
    return true
  }

  /// Snapshot-based page readiness wait. A page is ready when it is not loading, has at
  /// least one visible web control, optionally matches the requested URL, and its page,
  /// title and control digest stay unchanged for the stability window.
  func waitForPageStable(
    pid: pid_t, window: AXUIElement?, requireURL: URL? = nil, timeout: TimeInterval = 12,
    stability: TimeInterval = 0.6
  ) async throws -> SceneState {
    let deadline = tick() + timeout
    var lastSignature = "\u{0}"
    var stableSince = tick()
    try await pause(200)
    repeat {
      try Task.checkCancellation()
      var state = perception.snapshot()
      if state.pid != pid {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
          throw Failure("目标应用已退出或被卸载，任务停止")
        }
        _ = app.activate(options: [])
        try await pause(180)
        state = perception.snapshot()
        if state.pid != pid {
          lastSignature = "\u{0}"
          stableSince = tick()
          if tick() >= deadline { throw Failure("无法将目标应用切回前台，任务停止") }
          try await pause(150)
          continue
        }
      }
      if let window, let current = state.window, !CFEqual(current, window) {
        // Same app, different window: keep waiting and re-stabilize on the new window.
        lastSignature = "\u{0}"
        stableSince = tick()
      }
      guard !state.sensitive else { throw Failure("页面可能包含敏感内容，停止等待") }
      var ready = !state.loading && state.nodes.contains { $0.web && $0.visible }
      if let requireURL {
        ready = ready && Self.urlMatchesNavigation(target: requireURL, current: state.page)
      }
      let signature = state.page + "|" + state.title + "|" + state.digest
      if ready {
        if signature != lastSignature {
          lastSignature = signature
          stableSince = tick()
        }
        if tick() - stableSince >= stability { return state }
      } else {
        lastSignature = signature
        stableSince = tick()
      }
      if tick() >= deadline {
        if requireURL != nil {
          throw Failure("等待网页就绪超时（\(Int(timeout)) 秒），页面仍未加载完成或地址未匹配，未重试打开或输入")
        }
        throw Failure("页面仍在加载或内容持续变化，未执行输入或点击")
      }
      try await pause(150)
    } while true
  }

  func perform(_ c: Call, _ s: SceneState, baseline: WindowFrame? = nil) async throws -> String {
    try Task.checkCancellation()
    let workspace = NSWorkspace.shared
    switch c.tool {
    case .open_app, .activate_app:
      guard let resolved = Apps.resolveApp(c["app"]),
        let url = resolved.url ?? AppCatalog.url(for: resolved.bundleID)
      else { throw Failure("未安装指定应用") }
      let id = resolved.bundleID
      let app: NSRunningApplication
      if c.tool == .activate_app {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
          !$0.isTerminated
        }
        guard let existing = running.first(where: { $0.activationPolicy == .regular }) ?? running.first
        else { throw Failure("目标应用未运行") }
        app = existing
      } else {
        if let query = SpotlightLauncher.englishName(url, id: id) {
          do {
            return try await SpotlightLauncher.search(query, id: id)
          } catch is CancellationError {
            throw CancellationError()
          } catch SpotlightLaunchError.appNotActivated {
            throw SpotlightLaunchError.appNotActivated
          } catch {
            try Task.checkCancellation()
            // Fallback is explicit: it is never reported as a Spotlight success.
            let reason = (error as? LocalizedError)?.errorDescription ?? "聚焦未确认"
            app = try await workspace.openApplication(at: url, configuration: .init())
            guard app.bundleIdentifier == id else { throw Failure("启动目标与应用标识不符") }
            try await focus.activate(app, timeout: 4.0)
            return "聚焦未确认（\(reason)），已改用系统方式打开 \(resolved.displayName)"
          }
        }
        app = try await workspace.openApplication(at: url, configuration: .init())
      }
      guard app.bundleIdentifier == id else { throw Failure("启动目标与应用标识不符") }
      try await focus.activate(app, timeout: c.tool == .open_app ? 4.0 : 1.0)
      return "已切换至 " + c["app"]
    case .wait:
      try await pause(Int(c["ms"])!)
      return "等待结束"
    case .get_active_window: return s.summary
    case .finish_task: return "结束"
    default: break
    }
    if !AppCatalog.viewOnlyBundles.contains(s.bundle) || !c.tool.readOnly {
      try await front(s)
    }
    let target = c["target"]
    switch c.tool {
    case .navigate_url:
      let rawURL = c["url"]
      let encoded = rawURL.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? rawURL
      guard s.browser, let app = workspace.frontmostApplication?.bundleURL,
        let url = URL(string: rawURL) ?? URL(string: encoded)
      else { throw Failure("请先打开浏览器") }
      try Task.checkCancellation()
      _ = try await workspace.open([url], withApplicationAt: app, configuration: .init())
      _ = try await waitForPageStable(
        pid: s.pid, window: nil, requireURL: url, timeout: 35, stability: 0.8)
      return "已验证网页 · " + (url.host ?? "")
    case .get_ui_tree: return s.digest
    case .find_element:
      return try s.locate(target).summary
    case .verify_state:
      var state = s
      let activity = InputArbiter.userActivityCount()
      let deadline = tick() + 1.5
      while true {
        do { return try Self.verification(target, in: state) }
        catch LocatorError.missing {
          guard s.browser, s.window != nil, tick() < deadline else { throw LocatorError.missing }
          try await pause(180)
          try Task.checkCancellation()
          state = perception.snapshot()
          guard activity == InputArbiter.userActivityCount(), state.pid == s.pid,
            state.window == s.window, state.page == s.page
          else { throw Failure("验证期间目标已变化，停止核对") }
        }
      }
    case .type_text:
      guard !s.sensitive, Apps.isControllable(s.bundle) else {
        throw Failure("当前应用不可输入文字")
      }
      var typedState = s
      if s.browser {
        let initial = try s.locate(target, field: true)
        if initial.web {
          typedState = try await waitForPageStable(
            pid: s.pid, window: s.window, timeout: 12, stability: 0.55)
          guard typedState.pid == s.pid else {
            throw Failure("目标应用已退出或被卸载，任务停止")
          }
        }
      }
      let node = try typedState.locate(target, field: true)
      try await InputPacingGate.live.waitUntilQuiet(.keyboard)
      return try await type(c["text"], in: node, state: typedState, target: target)
    case .click_element:
      var clickState = s
      let initialNode = try s.locate(target, button: true)
      if s.browser && initialNode.web {
        clickState = try await waitForPageStable(
          pid: s.pid, window: s.window, timeout: 12, stability: 0.55)
        guard clickState.pid == s.pid else {
          throw Failure("目标应用已退出或被卸载，任务停止")
        }
      }
      let state = clickState
      let node = try state.locate(target, button: true)
      guard !state.sensitive, !SafetyEngine.risky(node.label), !SafetyEngine.risky(node.description)
      else { throw Failure("敏感操作已阻止") }
      let wasChecked = node.ref.read("AXValue") as? Bool
      let appRef = AXUIElementCreateApplication(state.pid)
      let oldFocus = withAXTimeout(appRef) { appRef.read("AXFocusedUIElement") }
      try await front(state)
      try await InputPacingGate.live.waitUntilQuiet(.click)
      try Task.checkCancellation()
      let status = AXUIElementPerformAction(node.ref, "AXPress" as CFString)
      if status != .success {
        guard Self.mayUseClickFallback(status) else {
          throw Failure("无法确认按钮是否已响应，已停止以免重复点击")
        }
        if let r = node.rect, !r.isEmpty {
          try await click(CGPoint(x: r.midX, y: r.midY), state, node)
        } else {
          throw Failure("按钮拒绝点击")
        }
      }
      guard
        try await focus.until(
          timeout: 3.0,
          {
            let now = perception.snapshot()
            let focusChanged = withAXTimeout(appRef) {
              guard let cur = appRef.read("AXFocusedUIElement") else { return false }
              return oldFocus == nil || !CFEqual(cur, oldFocus!)
            }
            return now.pid == state.pid
              && (now.title != state.title || now.digest != state.digest || now.page != state.page
                || (node.ref.read("AXValue") as? Bool) != wasChecked || focusChanged)
          })
      else { return "已点击，暂未观察到界面变化，可继续观察后重试" }
      return "点击后观察到界面变化"
    case .press_key:
      let key = c["key"]
      let allowed = ["cmd+n", "cmd+l", "cmd+f", "cmd+a", "tab", "escape", "return"]
      guard !s.sensitive, Apps.isControllable(s.bundle), allowed.contains(key) else {
        throw Failure("快捷键不可用")
      }
      let app = AXUIElementCreateApplication(s.pid)
      let old = app.read("AXFocusedUIElement")
      try await front(s)
      try await InputPacingGate.live.waitUntilQuiet(.keyboard)
      try pressHotkey(key, to: s.pid)
      if key == "cmd+n" {
        try await poll { new in
          new.pid == s.pid && new.window != s.window
            && (s.bundle != Apps.editor || new.nodes.contains { $0.role == "AXTextArea" })
        }
        return "已验证新窗口"
      }
      let oldTitle = s.title
      let oldPage = s.page
      _ = try await focus.until(
        timeout: 1.2,
        {
          let snap = perception.snapshot(tree: false)
          if snap.title != oldTitle || snap.page != oldPage { return true }
          if let current = app.read("AXFocusedUIElement"), let old, !CFEqual(current, old) {
            return true
          }
          if let win = app.read("AXFocusedWindow"), let previous = s.window, !CFEqual(win, previous)
          {
            return true
          }
          return false
        })
      return "已投递快捷键 · " + perception.snapshot(tree: false).summary
    case .scroll:
      guard let lines = Int32(c["lines"]) else { throw Failure("无法滚动") }
      try await front(s)
      try await InputPacingGate.live.waitUntilQuiet(.scroll)
      try Task.checkCancellation()
      let mouse = try MouseInput(target: s.pid)
      try mouse.scroll(vertical: lines, horizontal: 0, unit: .line)
      return "已投递滚动事件"
    case .move_mouse, .click_coordinate:
      let point = CGPoint(x: Int(c["x"])!, y: Int(c["y"])!)
      var matches: UInt32 = 0
      guard CGGetDisplaysWithPoint(point, 0, nil, &matches) == .success, matches > 0 else {
        throw Failure("位置不在任何显示器内")
      }
      if c.tool == .move_mouse {
        try await InputPacingGate.live.waitUntilQuiet(.pointer)
        let start = CGEvent(source: nil)?.location ?? point
        let trajectory = CursorTrajectory.plan(
          from: start, to: point, speed: CursorSpeedPreset.balanced.pointsPerSecond, curve: 0.08)
        if !trajectory.immediate {
          for sample in trajectory.samples(fps: 90) {
            try Task.checkCancellation()
            guard
              let move = CGEvent(
                mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: sample,
                mouseButton: .left)
            else { throw Failure("移动失败") }
            InputArbiter.post(move)
            try await pause(8)
          }
        } else {
          guard
            let move = CGEvent(
              mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
              mouseButton: .left)
          else { throw Failure("移动失败") }
          InputArbiter.post(move)
        }
        guard
          try await focus.until(
            timeout: 0.6,
            {
              guard let pos = CGEvent(source: nil)?.location else { return false }
              return abs(pos.x - point.x) < 2 && abs(pos.y - point.y) < 2
            })
        else { throw Failure("未验证指针位置") }
        return "已验证指针位置"
      }
      if let baseline, s.window?.bounds != baseline.bounds { throw Failure("窗口位置已改变，未点击") }
      try await click(point, s, nil)
      let deadline = tick() + 2.5
      repeat {
        try await pause(150)
        let current = perception.snapshot()
        if current.pid != s.pid {
          guard let app = NSRunningApplication(processIdentifier: s.pid), !app.isTerminated else {
            throw Failure("目标应用已退出或被卸载，任务停止")
          }
          _ = app.activate(options: [])
          try await pause(150)
          continue
        }
        guard !current.sensitive else { throw Failure("窗口包含敏感内容，停止操作") }
        if current.digest != s.digest || current.page != s.page || current.title != s.title {
          return "点击后界面已变化，请核对预期结果"
        }
        if let baseline, current.window == s.window {
          let next = try await LocalOCR.frame(current)
          if next.id == baseline.id, next.bounds == baseline.bounds, !next.unchanged(from: baseline) {
            try await pause(180)
            let settled = try await LocalOCR.frame(current)
            if settled.unchanged(from: next) { return "点击后画面变化并稳定，请核对实际结果" }
          }
        }
      } while tick() < deadline
      return "已点击，暂未观察到界面变化，可继续观察后重试"
    case .capture_screen: return try await LocalOCR.capture(s)
    default: throw Failure("工具不可用")
    }
  }
  private func click(_ point: CGPoint, _ state: SceneState, _ node: Node?, field: Bool = false)
    async throws
  {
    var hit: AXUIElement?
    guard !state.sensitive, state.window?.bounds?.contains(point) == true,
      AXUIElementCopyElementAtPosition(
        AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success, let hit
    else { throw Failure("坐标未对应安全按钮") }

    var hitPID: pid_t = 0
    guard AXUIElementGetPid(hit, &hitPID) == .success, hitPID == state.pid,
      let window = state.window, let owner = hit.read("AXWindow"), CFEqual(owner, window),
      hit.read("AXEnabled") as? Bool != false, !hit.str("AXSubrole").contains("Secure"),
      !["AXTitle", "AXDescription", "AXPlaceholderValue", "AXIdentifier", "AXDOMIdentifier"]
        .map({ hit.str($0) }).contains(where: {
          SafetyEngine.risky($0) || SafetyEngine.credentialField($0) || SafetyEngine.privateText($0)
        })
    else { throw Failure("目标被遮挡、不可用或无法安全核实，已取消点击") }
    let matchedNode: Node?
    if let exact = state.nodes.first(where: { $0.ref == hit }) {
      matchedNode = exact
    } else if let targetNode = node {
      var cursor: AXUIElement? = hit
      var isDescendant = false
      for _ in 0..<4 {
        guard let cur = cursor,
          let parent = withAXTimeout(cur, { cur.read("AXParent") }),
          CFGetTypeID(parent) == AXUIElementGetTypeID()
        else { break }
        let p = parent as! AXUIElement
        if CFEqual(p, targetNode.ref) {
          isDescendant = true
          break
        }
        cursor = p
      }
      matchedNode = isDescendant ? targetNode : nil
    } else {
      let hitRole = withAXTimeout(hit) { hit.str("AXRole") }
      let hitSubrole = withAXTimeout(hit) { hit.str("AXSubrole") }
      let hitLabel = withAXTimeout(hit) {
        [hit.str("AXTitle"), hit.str("AXDescription")].first(where: { !$0.isEmpty }) ?? ""
      }
      guard !hitSubrole.contains("Secure"), !SafetyEngine.risky(hitLabel),
        !SafetyEngine.credentialField(hitLabel), !SafetyEngine.privateText(hitLabel)
      else { throw Failure("坐标对应敏感控件，已阻止") }
      matchedNode = Node(
        ref: hit, role: hitRole, label: hitLabel, web: false, focus: false, rect: nil, depth: 0)
    }

    guard let found = matchedNode, node == nil || node?.ref == found.ref,
      !SafetyEngine.risky(found.label),
      field
        ? (node != nil && found.field)
        : (node == nil || SceneState.clickableRoles.contains(found.role))
    else { throw Failure("坐标未对应安全按钮") }
    try await front(state)
    // All hit-testing and safety checks above stay here; delivery goes through the local
    // computer-use executor (quiet-period pacing + physical takeover check) and the shared
    // simulated mouse module (InputArbiter-backed, tagged, targeted to the verified PID).
    let executor = try LocalCommandExecutor(
      target: state.pid, pacing: .live, initialPointer: point)
    _ = try await executor.run([.click(at: point, button: .left, count: 1)])
  }
}
