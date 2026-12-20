// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

struct Failure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
enum Tool: String, CaseIterable, Codable {
  case open_app, activate_app, get_active_window, get_ui_tree, find_element, click_element,
    click_coordinate, type_text, press_key, scroll, move_mouse, navigate_url, capture_screen, wait,
    verify_state, mark_screen, clear_marks, reply, finish_task, report_blocked
  var fields: [String: Any] {
    func string(_ limit: Int) -> [String: Any] {
      ["type": "string", "minLength": 1, "maxLength": limit]
    }
    func number(_ min: Int, _ max: Int) -> [String: Any] {
      ["type": "integer", "minimum": min, "maximum": max]
    }
    switch self {
    case .open_app, .activate_app: return ["app": string(80)]
    case .find_element, .click_element, .verify_state: return ["target": string(128)]
    case .type_text: return ["target": string(128), "text": string(500)]
    case .press_key:
      return [
        "key": [
          "type": "string",
          "enum": ["cmd+n", "cmd+l", "cmd+f", "tab", "escape", "return", "cmd+a"],
        ]
      ]
    case .navigate_url: return ["url": string(1024)]
    case .scroll: return ["lines": number(-30, 30)]
    case .move_mouse, .click_coordinate: return ["x": number(-32000, 32000), "y": number(-32000, 32000)]
    case .mark_screen:
      return [
        "x": number(-32000, 32000), "y": number(-32000, 32000),
        "width": number(6, 16000), "height": number(6, 16000),
        "style": [
          "type": "string",
          "enum": ["ellipse", "rectangle", "arrow", "underline", "highlight", "label"],
        ],
        "color": string(7), "label": string(480), "stroke": number(1, 10), "seconds": number(2, 60),
      ]
    case .finish_task: return ["evidence": string(180), "step": number(1, 60)]
    case .reply: return ["text": string(600)]
    case .report_blocked: return ["problem": string(180)]
    case .wait: return ["ms": number(50, 5000)]
    default: return [:]
    }
  }
  var schema: [String: Any] {
    var parameters = fields
    parameters["purpose"] = ["type": "string", "maxLength": 120, "description": "简短的用户可见操作目的"]
    parameters["expected"] = ["type": "string", "maxLength": 120, "description": "可观察的成功条件"]
    return [
      "type": "function",
      "function": [
        "name": rawValue,
        "parameters": [
          "type": "object", "properties": parameters, "required": Array(parameters.keys),
          "additionalProperties": false,
        ] as [String: Any],
      ] as [String: Any],
    ]
  }
  var readOnly: Bool {
    [
      Tool.get_active_window, .get_ui_tree, .find_element, .verify_state, .wait, .reply,
      .finish_task, .report_blocked, .mark_screen, .clear_marks,
    ]
    .contains(self)
  }
}
struct Call: Equatable {
  let tool: Tool
  let args: [String: String]
  init(_ t: Tool, _ a: [String: String] = [:]) {
    tool = t
    args = a
  }
  subscript(_ key: String) -> String { args[key] ?? "" }
  static func decode(_ name: String, _ json: String) throws -> Call {
    guard let t = Tool(rawValue: name),
      let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
    else { throw Failure("工具格式错误") }
    var a = [String: String]()
    for (k, v) in obj {
      if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
        (t.fields[k] as? [String: Any])?["type"] as? String == "integer"
      {
        a[k] = n.stringValue
      } else if let s = v as? String,
        (t.fields[k] as? [String: Any])?["type"] as? String == "string"
      {
        a[k] = s
      } else {
        throw Failure("参数类型不符")
      }
    }
    let c = Call(t, a)
    try SafetyEngine.check(c)
    return c
  }
}
enum RunMode: String, CaseIterable, Codable {
  case drive = "代操"
  case guide = "仅引导"
  case dryRun = "预演"
}

enum SafetyGateLevel: Equatable {
  case hardDeny(String)
  case alwaysConfirm
  case confirmWithContext
  case fastPath
}

enum SafetyEngine {
  static func credentialField(_ s: String) -> Bool {
    s.range(
      of:
        #"密码|口令|验证码|密钥|助记词|私钥|动态码|password|passcode|one.?time|secret|api.?key|(?:access|auth|api|bearer|refresh|session)[_-]?token|\botp\b"#,
      options: [.regularExpression, .caseInsensitive]) != nil
  }
  static func privateText(_ s: String) -> Bool {
    if credentialField(s) { return true }
    return s.range(
      of:
        #"sk-[\w-]{8,}|gh[pousr]_[A-Za-z0-9]{20,}|AIza[A-Za-z0-9_-]{20,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}|\b\d{6,8}\b|(?=[A-Za-z0-9]*[a-z])(?=[A-Za-z0-9]*[A-Z])(?=[A-Za-z0-9]*\d)\b[A-Za-z0-9]{32,}\b"#,
      options: [.regularExpression]) != nil
  }
  static func redactSensitive(_ s: String) -> String {
    let patterns = [
      #"sk-[\w-]{8,}"#,
      #"gh[pousr]_[A-Za-z0-9]{20,}"#,
      #"AIza[A-Za-z0-9_-]{20,}"#,
      #"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#,
      #"(?i)(?:api[_-]?key|token|secret|password|passcode)\s*[:=]\s*\S+"#,
      #"(?=[A-Za-z0-9]*[a-z])(?=[A-Za-z0-9]*[A-Z])(?=[A-Za-z0-9]*\d)\b[A-Za-z0-9]{32,}\b"#,
    ]
    var out = s
    for p in patterns {
      out = out.replacingOccurrences(of: p, with: "[已脱敏]", options: .regularExpression)
    }
    return out
  }
  static func risky(_ s: String) -> Bool {
    s.range(
      of: "删除|移到废纸篓|支付|付款|购买|下单|发送|提交|转账|授权|发布|delete|trash|pay|purchase|send|submit|buy|transfer",
      options: [.regularExpression, .caseInsensitive]) != nil
  }
  // A URL carrying credentials or an action link must never inherit routine navigation consent.
  private static func needsReview(_ text: String) -> Bool {
    let value = text.removingPercentEncoding ?? text
    return privateText(value) || risky(value) || value.range(
      of: #"钥匙串|密碼|登录|登入|登出|付款|银行卡|口令|令牌|认证|签名|账户|重置|注销|keychain|login|log[-_]?out|sign[-_]?(in|out)|oauth|auth|token|secret|session|verify|confirm|reset|checkout|billing|wallet|unsubscribe|redeem|invite|signature|redirect|callback|passkey|credit.?card|\b(?:pin|cvv|cvc)\b"#,
      options: [.regularExpression, .caseInsensitive]) != nil
  }

  static func routineURL(_ raw: String) -> Bool {
    guard let u = URLComponents(string: raw), u.scheme == "https",
      let host = u.host?.lowercased(), host.contains("."), !host.hasSuffix(".local"),
      !host.hasSuffix(".internal"), !host.hasSuffix(".localhost"),
      host.range(of: #"^[a-z0-9.-]+\.[a-z]{2,}$"#, options: .regularExpression) != nil,
      u.user == nil, u.password == nil, u.port == nil || u.port == 443,
      u.query == nil, u.fragment == nil, !raw.contains("\\"), !u.path.contains("%"),
      !needsReview(raw) else { return false }
    return true
  }

  static func routineField(_ node: Node, in scene: SceneState) -> Bool {
    guard node.field, node.visible, node.enabled, !scene.sensitive,
      Apps.isControllable(scene.bundle) else { return false }
    let labels = [node.label, node.title, node.description, node.placeholder, node.identifier, node.domIdentifier]
    return !labels.contains(where: needsReview)
  }

  static func addressBar(_ node: Node, in scene: SceneState) -> Bool {
    guard scene.browser, !node.web, routineField(node, in: scene) else { return false }
    return [node.label, node.title, node.description, node.placeholder, node.identifier].contains {
      $0.range(of: #"地址栏|网址|智能搜索|地址和搜索|address|location.?bar|urlbar|omnibox|smart.?search|enter.*url"#,
               options: [.regularExpression, .caseInsensitive]) != nil
    }
  }

  static func routineInput(_ call: Call, node: Node, in scene: SceneState) -> Bool {
    let text = call["text"]
    guard routineField(node, in: scene), !text.isEmpty, !needsReview(text),
      text.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
    if text.contains("://") {
      guard routineURL(text) else { return false }
      if [node.label, node.title, node.placeholder].contains(where: {
        $0.localizedCaseInsensitiveContains("URL") || $0.contains("网址")
      }) { return true }
    }
    return node.role == "AXSearchField" || addressBar(node, in: scene)
      || [node.label, node.description, node.placeholder].contains {
        $0.localizedCaseInsensitiveContains("search") || $0.contains("搜索") || $0.contains("查询")
      }
  }

  static func evaluate(_ c: Call, node: Node? = nil) -> SafetyGateLevel {
    do {
      try check(c)
    } catch {
      return .hardDeny((error as? Failure)?.localizedDescription ?? "安全拦截")
    }
    if c.tool.readOnly || [.open_app, .activate_app].contains(c.tool) {
      return .fastPath
    }
    if c.tool == .navigate_url && routineURL(c["url"]) { return .fastPath }
    if c.tool == .click_coordinate || c.tool == .capture_screen || c.tool == .navigate_url {
      return .alwaysConfirm
    }
    if c.tool == .press_key && ["return", "cmd+a"].contains(c["key"]) {
      return .alwaysConfirm
    }
    if let node, !risky(node.label), !privateText(node.label),
      c.tool == .click_element && ["AXButton", "AXLink", "AXCheckBox"].contains(node.role)
    {
      return .fastPath
    }
    return .confirmWithContext
  }
  static func check(_ c: Call) throws {
    let fields = c.tool.fields
    guard Set(c.args.keys) == Set(fields.keys) else { throw Failure("参数不完整或多余") }
    for (k, v) in c.args {
      // Free-text values may legitimately contain line breaks (multi-line input/replies).
      let freeText = ((c.tool == .type_text || c.tool == .reply) && k == "text")
        || (c.tool == .mark_screen && k == "label")
      let checked =
        freeText
        ? v.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\t", with: "")
        : v
      guard let spec = fields[k] as? [String: Any],
        !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        checked.rangeOfCharacter(from: .controlCharacters) == nil
      else { throw Failure("参数无效") }
      if let min = spec["minimum"] as? Int {
        guard let i = Int(v), i >= min, i <= spec["maximum"] as! Int, i != 0 || k != "lines" else {
          throw Failure("数值越界")
        }
      } else {
        guard v.utf16.count <= (spec["maxLength"] as? Int ?? 32),
          (spec["enum"] as? [String])?.contains(v) ?? true,
          !privateText(v) || (c.tool == .mark_screen && k == "color")
            || (k == "url"
              && v.range(of: #"^http://127\.0\.0\.1:[0-9]+/$"#, options: .regularExpression) != nil)
        else { throw Failure("已阻止敏感内容或非法参数") }
      }
    }
    if c.tool == .mark_screen
      && c["color"].range(of: #"^#[0-9a-fA-F]{6}$"#, options: .regularExpression) == nil
    {
      throw Failure("标记颜色无效")
    }
    if c.tool == .navigate_url {
      guard let u = URLComponents(string: c["url"]),
        u.scheme == "https" || (u.scheme == "http" && u.host == "127.0.0.1"),
        u.host?.isEmpty == false, u.user == nil, u.password == nil, u.url != nil
      else { throw Failure("仅允许 HTTPS 或本机测试页") }
    }
    if [.open_app, .activate_app].contains(c.tool), Apps.id(c["app"]) == nil {
      throw Failure("应用不在允许列表中")
    }
    if c.tool == .click_element && risky(c["target"]) { throw Failure("敏感按钮已拦截，请手动操作") }
  }
  static func requiresReview(_ s: String) -> Bool { needsReview(s) }

  /// Only actions that touch credentials or sensitive/irreversible targets ask for approval.
  /// Ordinary clicks (search, links, buttons, Return), typing into normal fields, scrolling,
  /// screenshots and ordinary navigation run without a prompt. A sensitive window itself is
  /// handled separately by AgentCore before any action is considered.
  static func confirmation(_ c: Call, in scene: SceneState? = nil) -> Bool {
    if c.tool.readOnly { return false }
    if let scene, scene.sensitive { return true }
    switch c.tool {
    case .navigate_url:
      let raw = c["url"]
      let local = raw.range(of: #"^http://127\.0\.0\.1:[0-9]+/$"#, options: .regularExpression) != nil
      return needsReview(raw) || !(routineURL(raw) || local)
    case .type_text:
      let target = c["target"]
      if let scene {
        let named = scene.nodes.filter {
          $0.field && ($0.label == target || $0.title == target)
        }
        if named.contains(where: { !routineField($0, in: scene) }) { return true }
        if let node = try? scene.locate(target, field: true) {
          return !routineField(node, in: scene) || needsReview(c["text"])
        }
      }
      return needsReview(target) || needsReview(c["text"])
    case .click_element:
      return needsReview(c["target"])
    case .open_app, .activate_app, .mark_screen, .clear_marks, .wait, .move_mouse, .scroll,
      .click_coordinate, .capture_screen, .press_key:
      return false
    default:
      return false
    }
  }
}
enum Apps {
  static let browsers = Array(AppCatalog.browsers)
  static let editor = AppCatalog.editor
  static let ids = AppCatalog.builtinAliases
  static func id(_ name: String) -> String? { AppCatalog.resolve(name) }
  static func resolveApp(_ name: String) -> ResolvedApp? { AppCatalog.resolveApp(name) }
  static func isControllable(_ bundle: String) -> Bool { AppCatalog.isControllable(bundle: bundle) }
}
