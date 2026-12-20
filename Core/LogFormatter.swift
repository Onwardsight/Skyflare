// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// One concise, user-facing operation entry shown in the main window.
struct ConciseLogEntry: Equatable {
  enum Level: String {
    case info, action, success, warning, failure, answer
  }

  let level: Level
  let title: String
  let detail: String?
}

/// Converts raw AgentCore / Control log lines into concise operation entries.
/// Technical lines (step markers, tool names, model info, timings) return nil and remain
/// available only in the raw technical log.
enum LogFormatter {
  static func concise(_ raw: String) -> ConciseLogEntry? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }

    if text.hasPrefix("目的 · ") {
      let lines = text.components(separatedBy: "\n")
      let purpose = String(lines[0].dropFirst("目的 · ".count))
      let expected = lines.first(where: { $0.hasPrefix("预期 · ") }).map {
        String($0.dropFirst("预期 · ".count))
      }
      let title = purpose.isEmpty ? "规划下一步" : purpose
      return ConciseLogEntry(
        level: .action, title: clip(title, 120), detail: expected.map { clip("预期：" + $0, 160) })
    }
    if text.hasPrefix("✓ ") {
      let message = stripTiming(String(text.dropFirst(2)))
      return ConciseLogEntry(level: .success, title: clip(message, 160), detail: nil)
    }
    if text.hasPrefix("× ") {
      let message = stripTiming(String(text.dropFirst(2)))
      return ConciseLogEntry(level: .failure, title: clip(message, 160), detail: nil)
    }
    if text.hasPrefix("回答 · ") {
      let answer = String(text.dropFirst("回答 · ".count))
      return ConciseLogEntry(level: .answer, title: "回答", detail: clip(answer, 260))
    }
    if text.hasPrefix("快路径 · ") {
      let detail = String(text.dropFirst("快路径 · ".count))
      return ConciseLogEntry(level: .info, title: "使用快捷指令", detail: clip(detail, 120))
    }
    if text.hasPrefix("追加要求 · ") {
      let detail = String(text.dropFirst("追加要求 · ".count))
      return ConciseLogEntry(level: .action, title: "追加要求", detail: clip(detail, 200))
    }
    if text.hasPrefix("未执行 · ") {
      let detail = String(text.dropFirst("未执行 · ".count))
        .replacingOccurrences(of: "，请模型重新决策", with: "")
        .replacingOccurrences(of: ", 请模型重新决策", with: "")
      return ConciseLogEntry(level: .warning, title: "尚未执行", detail: clip(detail, 160))
    }
    if text.contains("正在根据失败结果重新判断") {
      return ConciseLogEntry(level: .info, title: "正在重新判断下一步", detail: nil)
    }
    if text.hasPrefix("未授权或等待超时") || text.hasPrefix("跳过") {
      return ConciseLogEntry(level: .warning, title: "未获确认，已跳过这一步", detail: nil)
    }
    if text.hasPrefix("检测到物理键鼠介入") {
      return ConciseLogEntry(level: .warning, title: "检测到手动操作，已停止并让权", detail: nil)
    }
    if text.hasPrefix("收到 Esc×2") || text.hasPrefix("已急停") {
      return ConciseLogEntry(level: .warning, title: "已急停", detail: nil)
    }
    if text.hasPrefix("未能监听物理输入") {
      return ConciseLogEntry(level: .warning, title: "未能监听物理输入", detail: clip(text, 160))
    }
    // Technical-only lines: keep them out of the concise list.
    if text.hasPrefix("第 "), text.contains(" 步 ·") { return nil }
    if text.hasPrefix("执行 · ") { return nil }
    if text.hasPrefix("模式 · ") { return nil }
    if text.contains(" 正在决策") { return nil }
    if text.hasPrefix("正在查看 ") { return nil }
    if text.hasPrefix("正在等待网页加载") { return nil }
    if text.hasPrefix("正在核对操作结果") || text.hasPrefix("正在点击并核对结果") { return nil }

    // Fallback: keep meaningful messages such as permission, network or configuration errors.
    let single = text.replacingOccurrences(of: "\n", with: " · ")
    let lower = single.lowercased()
    let isProblem =
      single.hasPrefix("请") || single.hasPrefix("当前") || single.hasPrefix("未")
      || single.hasPrefix("无法") || single.hasPrefix("操作超时") || single.hasPrefix("系统")
      || single.contains("超时") || single.contains("失败") || single.contains("错误")
      || single.contains("不可用") || single.contains("已停止") || single.contains("已让权")
      || single.contains("未完成") || single.contains("未配置") || single.contains("语音")
      || lower.contains("error")
    return ConciseLogEntry(
      level: isProblem ? .warning : .info, title: clip(single, 160), detail: nil)
  }

  private static func stripTiming(_ text: String) -> String {
    text.replacingOccurrences(of: #" · \d+ ms$"#, with: "", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func clip(_ text: String, _ limit: Int) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.count > limit ? String(trimmed.prefix(limit)) + "…" : trimmed
  }
}
