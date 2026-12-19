// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

extension AXUIElement {
  func read(_ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(self, key as CFString, &value) == .success else {
      return nil
    }
    return value
  }
  func str(_ key: String) -> String { read(key) as? String ?? "" }
  var bounds: CGRect? {
    guard let p = read("AXPosition"), let s = read("AXSize"), CFGetTypeID(p) == AXValueGetTypeID(),
      CFGetTypeID(s) == AXValueGetTypeID()
    else { return nil }
    var rect = CGRect.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &rect.origin)
    AXValueGetValue(s as! AXValue, .cgSize, &rect.size)
    return rect
  }
}
struct Node {
  let ref: AXUIElement, role: String, label: String, web: Bool, focus: Bool, rect: CGRect?,
    depth: Int
  var domIdentifier = "", identifier = "", title = "", description = "", placeholder = ""
  var enabled = true, visible = true
  var locatorHint: String {
    let id = domIdentifier.isEmpty ? identifier : domIdentifier
    guard !id.isEmpty, id.utf16.count <= 80, !SafetyEngine.credentialField(id),
      !SafetyEngine.privateText(id)
    else { return "" }
    return " [" + (domIdentifier.isEmpty ? "AXIdentifier=" : "AXDOMIdentifier=") + id + "]"
  }
  var field: Bool { ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) }
  var summary: String { "\(role) \(label)" + (focus ? " • 焦点" : "") }
}
struct SceneState {
  var pid: pid_t = 0, bundle = "", name = "", title = "", page = "", nodes = [Node](),
    window: AXUIElement?, sensitive = false, sensitiveReason = ""
  var summary: String { [name, title].filter { !$0.isEmpty }.joined(separator: " · ") }
  var browser: Bool { Apps.browsers.contains(bundle) }
  static let clickableRoles: Set<String> = [
    "AXButton", "AXLink", "AXCheckBox", "AXMenuButton", "AXPopUpButton", "AXRadioButton",
    "AXTabButton", "AXMenuItem", "AXRow", "AXCell",
  ]
  func locate(_ target: String, field: Bool = false, button: Bool = false) throws -> Node {
    let query = target.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { throw Failure("目标名称为空") }
    let pool = nodes.filter {
      (!field || $0.field)
        && (!button || Self.clickableRoles.contains($0.role))
        && (!browser || $0.web)
    }
    // IDs are case-sensitive. Explicit role and ID selectors must never degrade to substring matching.
    let knownSelectors: Set<String> = [
      "AXDOMIdentifier", "AXIdentifier", "AXButton", "AXLink", "AXTextField", "AXTextArea",
      "AXComboBox", "AXSearchField", "AXCheckBox", "AXMenuButton", "AXStaticText",
      "AXPopUpButton", "AXTabButton", "AXMenuItem",
    ]
    var selector = ""
    var term = query
    if let sep = query.firstIndex(where: { $0 == ":" || $0 == "=" }) {
      let prefix = String(query[..<sep]).trimmingCharacters(in: .whitespaces)
      let rest = String(query[query.index(after: sep)...]).trimmingCharacters(in: .whitespaces)
      if knownSelectors.contains(prefix), !rest.isEmpty {
        selector = prefix
        term = rest
      }
    }
    guard !term.isEmpty else { throw Failure("目标名称为空") }
    func rank(_ node: Node) -> Int {
      if selector == "AXDOMIdentifier" { return node.domIdentifier == term ? 100 : 0 }
      if selector == "AXIdentifier" { return node.identifier == term ? 90 : 0 }
      if selector.isEmpty {
        if node.domIdentifier == term { return 100 }
        if node.identifier == term { return 90 }
        if term == "焦点" { return node.focus ? 80 : 0 }
        if term == "正文" { return node.role == "AXTextArea" ? 80 : 0 }
        if term == "搜索框" || term == "输入框" {
          guard node.field else { return 0 }
          if term == "搜索框"
            && (node.role == "AXSearchField"
              || [node.label, node.description, node.placeholder].contains(where: {
                $0.range(of: "搜索|search|查询", options: [.regularExpression, .caseInsensitive]) != nil
              }))
          {
            return 80
          }
          return 20
        }
      } else if selector != node.role {
        return 0
      }
      let names = [node.title, node.description, node.label, node.placeholder].filter {
        !$0.isEmpty
      }
      if names.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) { return 70 }
      if names.contains(where: { $0.localizedCaseInsensitiveContains(term) }) { return 40 }
      return 0
    }
    var best = 0
    var matches = [Node]()
    for node in pool {
      let tier = rank(node)
      guard tier > 0 else { continue }
      let score = tier * 10 + (node.enabled ? 4 : 0) + (node.visible ? 2 : 0)
      if score > best {
        best = score
        matches.removeAll()
      }
      if score == best && !matches.contains(where: { $0.ref == node.ref }) { matches.append(node) }
    }
    guard let found = matches.first else { throw Failure("未找到目标元素") }
    guard matches.count == 1 else {
      throw Failure("多个同名控件，请用 AXDOMIdentifier、AXIdentifier 或 AX角色:名称 指定目标")
    }
    if (field || button) && !found.enabled { throw Failure("目标控件已禁用") }
    return found
  }
  var observation: String {
    let controls = nodes.filter { !browser || $0.web }.sorted {
      ($0.field ? 0 : 1) < ($1.field ? 0 : 1)
    }
    return
      ([name]
      + controls.prefix(64).map { node in
        guard let r = node.rect else { return node.summary + node.locatorHint }
        return node.summary + node.locatorHint
          + " [x,y,w,h]=[\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))]"
      }).joined(separator: "\n")
  }
  var digest: String {
    let visible = nodes.filter { !browser || $0.web }
    return
      ([name]
      + visible.sorted { ($0.field ? 0 : 1) < ($1.field ? 0 : 1) }.prefix(24).map { $0.summary })
      .joined(separator: "\n")
  }
}
enum NodeSensitivity: Equatable {
  case allow
  case dropNode
  case blockWindow(String)
}

final class PerceptionEngine {
  static func classifyNode(
    role: String,
    subrole: String,
    title: String,
    description: String,
    placeholder: String,
    domID: String,
    identifier: String,
    visible: Bool
  ) -> NodeSensitivity {
    if subrole.contains("Secure") {
      return visible ? .blockWindow("可见密码框 (\(role))") : .dropNode
    }
    let label = [title, description, placeholder].first(where: { !$0.isEmpty }) ?? ""
    let isField = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(role)
    if isField {
      if [title, description, placeholder, domID, identifier].contains(where: SafetyEngine.credentialField) {
        return visible ? .blockWindow("凭据输入框 (\(role))") : .dropNode
      }
      if SafetyEngine.privateText(label) {
        return .dropNode
      }
      return .allow
    }
    if SafetyEngine.privateText(label) {
      return .dropNode
    }
    return .allow
  }
  private var observer: AXObserver?, pid: pid_t = 0
  deinit {
    if let observer {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
  }
  private func observe(_ app: AXUIElement, _ id: pid_t) {
    guard id != pid else { return }
    if let observer {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
    pid = id
    guard
      AXObserverCreate(
        id, { _, _, _, _ in NotificationCenter.default.post(name: .axChanged, object: nil) },
        &observer) == .success, let observer
    else { return }
    for event in ["AXFocusedWindowChanged", "AXFocusedUIElementChanged"] {
      AXObserverAddNotification(observer, app, event as CFString, nil)
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
  }
  func snapshot(tree: Bool = true) -> SceneState {
    guard let front = NSWorkspace.shared.frontmostApplication else { return SceneState() }
    var state = SceneState(
      pid: front.processIdentifier, bundle: front.bundleIdentifier ?? "",
      name: front.localizedName ?? "")
    guard AXIsProcessTrusted(), Apps.isControllable(state.bundle) else { return state }
    let app = AXUIElementCreateApplication(state.pid)
    AXUIElementSetMessagingTimeout(app, 3.0)
    defer { AXUIElementSetMessagingTimeout(app, 0) }
    observe(app, state.pid)
    guard let w = app.read("AXFocusedWindow") else { return state }
    let win = w as! AXUIElement
    state.window = win
    AXUIElementSetMessagingTimeout(win, 3)
    defer { AXUIElementSetMessagingTimeout(win, 0) }
    let windowFrame = win.bounds
    let title = win.str("AXTitle")
    if !SafetyEngine.privateText(title) { state.title = String(title.prefix(90)) }
    guard tree else { return state }
    let start = ProcessInfo.processInfo.systemUptime
    var visited = 0
    func walk(_ e: AXUIElement, _ inside: Bool, _ depth: Int) {
      guard !Task.isCancelled, visited < 650, depth < 36,
        ProcessInfo.processInfo.systemUptime - start < 0.9
      else { return }
      visited += 1
      // A timeout is per AX reference, not inherited by descendants.
      if depth > 0 { AXUIElementSetMessagingTimeout(e, 3) }
      defer { if depth > 0 { AXUIElementSetMessagingTimeout(e, 0) } }
      let role = e.str("AXRole")
      let web = inside || role == "AXWebArea"
      if role == "AXWebArea", state.page.isEmpty {
        state.page = (e.read("AXURL") as? URL)?.absoluteString ?? ""
      }
      if [
        "AXTextArea", "AXTextField", "AXComboBox", "AXSearchField", "AXButton", "AXLink",
        "AXCheckBox", "AXMenuButton", "AXPopUpButton", "AXRadioButton", "AXTabButton",
        "AXMenuItem", "AXRow", "AXCell", "AXStaticText",
      ].contains(role), !state.browser || web {
        let subrole = e.str("AXSubrole")
        let title = e.str("AXTitle")
        let description = e.str("AXDescription")
        let placeholder = e.str("AXPlaceholderValue")
        let label = [title, description, placeholder].first(where: { !$0.isEmpty }) ?? ""
        let ids = [e.str("AXDOMIdentifier"), e.str("AXIdentifier")]
        let frame = e.bounds
        let visible = frame.map { !$0.isEmpty && (windowFrame?.intersects($0) ?? true) } ?? false
        switch Self.classifyNode(
          role: role, subrole: subrole, title: title, description: description,
          placeholder: placeholder, domID: ids[0], identifier: ids[1], visible: visible)
        {
        case .blockWindow(let reason):
          state.sensitive = true
          state.sensitiveReason = reason
          return
        case .dropNode:
          return
        case .allow:
          break
        }
        if role != "AXStaticText" || !label.isEmpty {
          state.nodes.append(
            Node(
              ref: e, role: role, label: String(label.prefix(64)), web: web,
              focus: e.read("AXFocused") as? Bool == true, rect: frame, depth: depth,
              domIdentifier: ids[0], identifier: ids[1], title: title, description: description,
              placeholder: placeholder, enabled: e.read("AXEnabled") as? Bool ?? true,
              visible: visible))
        }
      }
      if let children = e.read("AXChildren") as? [AXUIElement] {
        let ordered: [AXUIElement]
        if state.browser && !web {
          ordered = children.prefix(650).sorted { a, b in
            let aWeb = ["AXWebArea", "AXScrollArea", "AXSplitGroup", "AXGroup"].contains(a.str("AXRole"))
            let bWeb = ["AXWebArea", "AXScrollArea", "AXSplitGroup", "AXGroup"].contains(b.str("AXRole"))
            return aWeb && !bWeb
          }
        } else {
          ordered = Array(children.prefix(650))
        }
        for child in ordered { walk(child, web, depth + 1) }
      }
    }
    walk(win, false, 0)
    return state
  }
}
extension Notification.Name { static let axChanged = Notification.Name("LiteAXChanged") }
protocol VisionAdapter { func recognize(_ image: CGImage) throws -> [String] }
struct LocalOCR: VisionAdapter {
  func recognize(_ image: CGImage) throws -> [String] {
    let req = VNRecognizeTextRequest()
    req.recognitionLanguages = ["zh-Hans", "en-US"]
    try VNImageRequestHandler(cgImage: image).perform([req])
    return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.filter {
      !SafetyEngine.privateText($0)
    }
  }
  private static let queue = DispatchQueue(label: "Lite.LocalOCR", qos: .userInitiated)

  // Vision may compile its model synchronously. Cancellation ends the waiter even
  // if the OS is still finishing a local inference. Late results are discarded.
  private static func recognizeAsync(_ image: CGImage) async throws -> [String] {
    let stream = AsyncThrowingStream<[String], Error> { output in
      let item = DispatchWorkItem {
        do {
          output.yield(try LocalOCR().recognize(image))
          output.finish()
        } catch { output.finish(throwing: error) }
      }
      output.onTermination = { _ in item.cancel() }
      queue.async(execute: item)
    }
    for try await lines in stream {
      try Task.checkCancellation()
      return lines
    }
    throw CancellationError()
  }
  static func capture(_ state: SceneState) async throws -> String {
    guard !state.sensitive, CGPreflightScreenCaptureAccess(), let frame = state.window?.bounds
    else { throw Failure("需录屏授权和非敏感窗口") }
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    guard
      let win = content.windows.first(where: {
        $0.owningApplication?.processID == state.pid && $0.frame.equalTo(frame)
      }), NSWorkspace.shared.frontmostApplication?.processIdentifier == state.pid
    else { throw Failure("窗口已改变") }
    try Task.checkCancellation()
    let config = SCStreamConfiguration()
    config.width = Int(frame.width)
    config.height = Int(frame.height)
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: SCContentFilter(desktopIndependentWindow: win), configuration: config)
    try Task.checkCancellation()
    let lines = try await recognizeAsync(image)
    return "本机 OCR · \(lines.count) 行 · " + lines.prefix(4).joined(separator: " ").prefix(120)
  }

  static func captureWindowJPEG(
    _ state: SceneState, maxEdge: Int = 1280, quality: CGFloat = 0.65
  ) async -> String? {
    guard !state.sensitive, CGPreflightScreenCaptureAccess(), let frame = state.window?.bounds,
      !frame.isEmpty
    else { return nil }
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: true)
      guard
        let win = content.windows.first(where: {
          $0.owningApplication?.processID == state.pid && $0.frame.equalTo(frame)
        }), NSWorkspace.shared.frontmostApplication?.processIdentifier == state.pid
      else { return nil }
      try Task.checkCancellation()
      let scale = min(1.0, Double(maxEdge) / max(frame.width, frame.height))
      let config = SCStreamConfiguration()
      config.width = max(1, Int((frame.width * scale).rounded()))
      config.height = max(1, Int((frame.height * scale).rounded()))
      let image = try await SCScreenshotManager.captureImage(
        contentFilter: SCContentFilter(desktopIndependentWindow: win), configuration: config)
      try Task.checkCancellation()
      let data = NSMutableData()
      guard
        let dest = CGImageDestinationCreateWithData(
          data, UTType.jpeg.identifier as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(
        dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
      guard CGImageDestinationFinalize(dest) else { return nil }
      return "data:image/jpeg;base64," + (data as Data).base64EncodedString()
    } catch {
      return nil
    }
  }
}
