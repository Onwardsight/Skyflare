// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Zero-LLM fast-path router for unambiguous single-step desktop commands.
enum InstantRouter {
  private static let multiStepMarkers = [
    "并", "然后", "接着", "再", "如果", "并且", "同时",
    "搜索", "输入", "点击", "点一下", "画", "标注", "圈出",
    " and ", " then ", " after ", " search ", " type ", " click ",
  ]

  static func match(_ goal: String) -> [Call]? {
    let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 80 else { return nil }

    let lower = trimmed.lowercased()
    if multiStepMarkers.contains(where: { lower.contains($0) }) {
      return nil
    }

    if ["浏览器", "默认浏览器", "browser", "default browser"].contains(where: lower.hasSuffix),
      !["safari", "chrome", "edge", "火狐", "谷歌"].contains(where: lower.contains) { return nil }
    if let openCall = matchOpenApp(trimmed) {
      return validated([openCall])
    }
    if let scrollCall = matchScroll(lower) {
      return validated([scrollCall])
    }
    if let keyCall = matchShortcut(lower) {
      return validated([keyCall])
    }
    if lower == "清除标记" || lower == "clear marks" {
      return validated([Call(.clear_marks)])
    }
    if let waitCall = matchWait(lower) {
      return validated([waitCall])
    }
    return nil
  }

  private static func validated(_ calls: [Call]) -> [Call]? {
    for call in calls {
      guard (try? SafetyEngine.check(call)) != nil else { return nil }
    }
    return calls
  }

  private static func matchOpenApp(_ text: String) -> Call? {
    let activatePrefixes = ["切换到 ", "切换 ", "switch to "]
    let openPrefixes = ["打开 ", "打开", "启动 ", "启动", "open ", "launch "]
    let lower = text.lowercased()
    for prefix in activatePrefixes where lower.hasPrefix(prefix) {
      let rawName = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !rawName.isEmpty, AppCatalog.resolve(rawName) != nil else { continue }
      return Call(.activate_app, ["app": rawName])
    }
    for prefix in openPrefixes where lower.hasPrefix(prefix) {
      let rawName = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !rawName.isEmpty, AppCatalog.resolve(rawName) != nil else { continue }
      return Call(.open_app, ["app": rawName])
    }
    return nil
  }

  private static func matchScroll(_ lower: String) -> Call? {
    if lower == "向下滚动" || lower == "scroll down" {
      return Call(.scroll, ["lines": "-5"])
    }
    if lower == "向上滚动" || lower == "scroll up" {
      return Call(.scroll, ["lines": "5"])
    }
    if lower == "下翻页" || lower == "下一页" || lower == "page down" {
      return Call(.scroll, ["lines": "-15"])
    }
    if lower == "上翻页" || lower == "上一页" || lower == "page up" {
      return Call(.scroll, ["lines": "15"])
    }
    let pattern = #"^(?:(向下滚动|scroll down)|(向上滚动|scroll up))\s*(\d+)\s*(?:行|lines?)?$"#
    if let regex = try? NSRegularExpression(pattern: pattern),
      let m = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
      let numRange = Range(m.range(at: 3), in: lower),
      let n = Int(lower[numRange]), n >= 1, n <= 30
    {
      let down = m.range(at: 1).location != NSNotFound
      return Call(.scroll, ["lines": String(down ? -n : n)])
    }
    return nil
  }

  private static func matchShortcut(_ lower: String) -> Call? {
    switch lower {
    case "新建", "新建文档", "new document":
      return Call(.press_key, ["key": "cmd+n"])
    case "全选", "select all":
      return Call(.press_key, ["key": "cmd+a"])
    case "查找", "find":
      return Call(.press_key, ["key": "cmd+f"])
    case "地址栏", "focus address bar":
      return Call(.press_key, ["key": "cmd+l"])
    default:
      return nil
    }
  }

  private static func matchWait(_ lower: String) -> Call? {
    let pattern = #"^(?:等待|wait)\s*(\d+)\s*(ms|毫秒|s|秒)?$"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
      let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
      let numRange = Range(match.range(at: 1), in: lower),
      let value = Int(lower[numRange])
    else { return nil }

    let unit: String
    if let unitRange = Range(match.range(at: 2), in: lower) {
      unit = String(lower[unitRange])
    } else {
      unit = "ms"
    }
    let ms = (unit == "s" || unit == "秒") ? value * 1000 : value
    guard ms >= 50, ms <= 5000 else { return nil }
    return Call(.wait, ["ms": String(ms)])
  }
}
