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
  func front(_ s: SceneState) throws {
    try Task.checkCancellation()
    guard AXIsProcessTrusted() else { throw Failure("当前应用未获辅助功能权限") }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == s.pid else {
      throw Failure("前台进程已改变")
    }
    guard Apps.isControllable(s.bundle) else { throw Failure("当前应用不在可操作范围内") }
    guard let old = s.window else { throw Failure("当前窗口已改变或无法读取焦点") }
    let appRef = AXUIElementCreateApplication(s.pid)
    let matched = withAXTimeout(appRef) {
      guard let w = appRef.read("AXFocusedWindow") else { return false }
      return CFEqual(w, old)
    }
    guard matched else { throw Failure("当前窗口已改变或无法读取焦点") }
  }
  func poll(_ test: (SceneState) -> Bool) async throws {
    guard try await focus.until(timeout: 3.2, { test(perception.snapshot()) }) else {
      throw Failure("未能验证目标状态")
    }
  }
  private func ensureField(_ node: Node, _ s: SceneState) throws {
    try front(s)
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
  private func type(_ text: String, in node: Node, state s: SceneState) async throws -> String {
    try ensureField(node, s)
    let original = node.ref.read("AXValue") as? String
    if let original, !original.isEmpty, SafetyEngine.privateText(original) {
      throw Failure("输入框包含敏感内容，已阻止追加")
    }
    let expected = normalizedText((original ?? "") + text)
    let verified = "已回读验证 · 新增 \(text.count) 字"
    var writable = DarwinBoolean(false)
    if original == "",
      AXUIElementIsAttributeSettable(node.ref, "AXValue" as CFString, &writable) == .success,
      writable.boolValue
    {
      _ = AXUIElementSetAttributeValue(node.ref, "AXFocused" as CFString, kCFBooleanTrue)
      try ensureField(node, s)
      try Task.checkCancellation()
      if node.ref.read("AXValue") as? String == "",
        AXUIElementSetAttributeValue(node.ref, "AXValue" as CFString, text as CFString) == .success,
        try await focus.until(timeout: 0.6, { normalizedText(node.ref.read("AXValue") as? String) == expected })
      {
        return verified
      }
    }
    try ensureField(node, s)
    guard let r = node.ref.bounds, !r.isEmpty else { throw Failure("无法定位输入框，未发送按键") }
    let point = CGPoint(x: r.midX, y: r.midY)
    try click(point, s, node, field: true)
    try ensureField(node, s)
    _ = AXUIElementSetAttributeValue(node.ref, "AXFocused" as CFString, kCFBooleanTrue)
    guard try await focus.until(timeout: 1, { isFocused(node, s) }) else {
      throw Failure("点击后输入焦点未命中目标")
    }
    try ensureField(node, s)
    let current = node.ref.read("AXValue") as? String
    if original == "", current == text { return verified }
    // Never replay a full write over partially committed text or a concurrent user edit.
    let remaining: String
    if let current, !current.isEmpty, original == "" && text.hasPrefix(current) {
      remaining = String(text.dropFirst(current.count))
    } else if current == original {
      remaining = text
    } else {
      throw Failure("输入内容已改变，停止以避免重复写入")
    }
    if current?.isEmpty != true {
      var range = CFRange(location: current?.utf16.count ?? 0, length: 0)
      if current == nil || !setCaret(node, &range) {
        let endKey: CGKeyCode = node.role == "AXTextArea" ? 125 : 124
        try sendKey(endKey, flags: .maskCommand, to: s.pid)
        if let current {
          guard try await focus.until(timeout: 0.45, { caretAtEnd(node, current.utf16.count) })
          else { throw Failure("无法确认插入点，保留原文") }
        }
      }
    }
    // A composed character is never split across two Unicode key events.
    var chunks = [[UniChar]]()
    var buffer = [UniChar]()
    for ch in remaining {
      let units = Array(String(ch).utf16)
      guard units.count <= 20 else { throw Failure("单个字符超过按键长度") }
      if buffer.count + units.count > 20 {
        chunks.append(buffer)
        buffer = []
      }
      buffer += units
    }
    if !buffer.isEmpty { chunks.append(buffer) }
    for units in chunks {
      try ensureField(node, s)
      guard isFocused(node, s),
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
      else { throw Failure("输入焦点已移走") }
      for event in [down, up] {
        event.flags = []
        units.withUnsafeBufferPointer {
          event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress!)
        }
      }
      try InputArbiter.postPair(down, up, to: s.pid)
    }
    guard try await focus.until(timeout: 1.25, { normalizedText(node.ref.read("AXValue") as? String) == expected })
    else {
      throw Failure("已发送按键，无法验证完整结果，请勿重复输入")
    }
    return verified + " · 键盘"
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
  static func urlMatchesNavigation(target: URL, current: String) -> Bool {
    guard let cur = URL(string: current), let curHost = cur.host?.lowercased(),
      let targetHost = target.host?.lowercased()
    else { return false }
    let stripWWW: (String) -> String = { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
    let tBase = stripWWW(targetHost)
    let cBase = stripWWW(curHost)
    return cBase == tBase || cBase.hasSuffix("." + tBase)
  }

  func perform(_ c: Call, _ s: SceneState) async throws -> String {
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
    try front(s)
    let target = c["target"]
    switch c.tool {
    case .navigate_url:
      let rawURL = c["url"]
      let encoded = rawURL.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? rawURL
      guard s.browser, let app = workspace.frontmostApplication?.bundleURL,
        let url = URL(string: rawURL) ?? URL(string: encoded)
      else { throw Failure("请先打开浏览器") }
      _ = try await workspace.open([url], withApplicationAt: app, configuration: .init())
      guard
        try await focus.until(
          timeout: 8.0,
          {
            let state = perception.snapshot()
            return state.pid == s.pid && Self.urlMatchesNavigation(target: url, current: state.page)
          })
      else { throw Failure("未能验证目标网页") }
      return "已验证网页 · " + (url.host ?? "")
    case .get_ui_tree: return s.digest
    case .find_element, .verify_state:
      if c.tool == .verify_state && (s.title == target || s.name == target) { return "已匹配窗口" }
      let node = try s.locate(target)
      return node.summary
    case .type_text:
      guard !s.sensitive, Apps.isControllable(s.bundle) else {
        throw Failure("当前应用不可输入文字")
      }
      let node = try s.locate(target, field: true)
      return try await type(c["text"], in: node, state: s)
    case .click_element:
      let node = try s.locate(target, button: true)
      guard !s.sensitive, !SafetyEngine.risky(node.label), !SafetyEngine.risky(node.description)
      else { throw Failure("敏感操作已阻止") }
      let wasChecked = node.ref.read("AXValue") as? Bool
      let appRef = AXUIElementCreateApplication(s.pid)
      let oldFocus = withAXTimeout(appRef) { appRef.read("AXFocusedUIElement") }
      try front(s)
      try Task.checkCancellation()
      let status = AXUIElementPerformAction(node.ref, "AXPress" as CFString)
      if status != .success {
        if let r = node.rect, !r.isEmpty {
          try click(CGPoint(x: r.midX, y: r.midY), s, node)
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
            return now.pid == s.pid
              && (now.title != s.title || now.digest != s.digest || now.page != s.page
                || (node.ref.read("AXValue") as? Bool) != wasChecked || focusChanged)
          })
      else { throw Failure("已点击，未观察到变化，停止以免重复") }
      return "点击后观察到界面变化"
    case .press_key:
      let key = c["key"]
      let codes: [String: CGKeyCode] = [
        "cmd+n": 45, "cmd+l": 37, "cmd+f": 3, "cmd+a": 0, "tab": 48, "escape": 53, "return": 36,
      ]
      guard !s.sensitive, Apps.isControllable(s.bundle), let code = codes[key] else {
        throw Failure("快捷键不可用")
      }
      let app = AXUIElementCreateApplication(s.pid)
      let old = app.read("AXFocusedUIElement")
      try front(s)
      try sendKey(code, flags: key.hasPrefix("cmd+") ? .maskCommand : [], to: s.pid)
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
      guard
        let event = CGEvent(
          scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(c["lines"])!,
          wheel2: 0, wheel3: 0)
      else { throw Failure("无法滚动") }
      try front(s)
      try Task.checkCancellation()
      InputArbiter.post(event, to: s.pid)
      return "已投递滚动事件"
    case .move_mouse, .click_coordinate:
      let point = CGPoint(x: Int(c["x"])!, y: Int(c["y"])!)
      guard CGDisplayBounds(CGMainDisplayID()).contains(point) else { throw Failure("超出主屏幕") }
      if c.tool == .move_mouse {
        guard
          let move = CGEvent(
            mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
            mouseButton: .left)
        else { throw Failure("移动失败") }
        try Task.checkCancellation()
        InputArbiter.post(move)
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
      try click(point, s, nil)
      guard try await focus.until(timeout: 1.2, { perception.snapshot().digest != s.digest }) else {
        throw Failure("未观察到界面变化")
      }
      return "坐标点击后界面已变化"
    case .capture_screen: return try await LocalOCR.capture(s)
    default: throw Failure("工具不可用")
    }
  }
  private func click(_ point: CGPoint, _ state: SceneState, _ node: Node?, field: Bool = false)
    throws
  {
    var hit: AXUIElement?
    guard !state.sensitive, state.window?.bounds?.contains(point) == true,
      AXUIElementCopyElementAtPosition(
        AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success, let hit
    else { throw Failure("坐标未对应安全按钮") }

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
        : (node == nil || SceneState.clickableRoles.contains(found.role)),
      let down = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point,
        mouseButton: .left),
      let up = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point,
        mouseButton: .left)
    else { throw Failure("坐标未对应安全按钮") }
    try front(state)
    down.flags = []
    up.flags = []
    try InputArbiter.postPair(down, up, to: state.pid)
  }
}
