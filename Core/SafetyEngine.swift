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
    verify_state, mark_screen, clear_marks, finish_task, report_blocked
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
    case .move_mouse, .click_coordinate: return ["x": number(0, 16000), "y": number(0, 16000)]
    case .mark_screen:
      return [
        "x": number(-32000, 32000), "y": number(-32000, 32000),
        "width": number(6, 16000), "height": number(6, 16000),
        "style": [
          "type": "string",
          "enum": ["ellipse", "rectangle", "arrow", "underline", "highlight", "label"],
        ],
        "color": string(7), "label": string(40), "stroke": number(1, 10), "seconds": number(2, 60),
      ]
    case .finish_task: return ["evidence": string(180), "step": number(1, 60)]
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
      Tool.get_active_window, .get_ui_tree, .find_element, .verify_state, .wait, .finish_task,
      .report_blocked, .mark_screen, .clear_marks,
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
  static func evaluate(_ c: Call, node: Node? = nil) -> SafetyGateLevel {
    do {
      try check(c)
    } catch {
      return .hardDeny((error as? Failure)?.localizedDescription ?? "安全拦截")
    }
    if c.tool.readOnly || [.open_app, .activate_app].contains(c.tool) {
      return .fastPath
    }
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
      guard let spec = fields[k] as? [String: Any],
        !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        v.rangeOfCharacter(from: .controlCharacters) == nil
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
  static func confirmation(_ c: Call) -> Bool {
    if c.tool.readOnly { return false }
    return [.click_coordinate, .click_element, .capture_screen, .navigate_url, .type_text].contains(
      c.tool)
      || (c.tool == .press_key && c["key"] != "cmd+n")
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
