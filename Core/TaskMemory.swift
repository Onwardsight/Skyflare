// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

enum TaskOutcome: String, Codable, Sendable {
  case completed, stopped, failed, answered

  var title: String {
    switch self {
    case .completed: return "已完成"
    case .stopped: return "已停止"
    case .failed: return "未完成"
    case .answered: return "已回答"
    }
  }
}

/// One remembered task summary. Tool calls and raw steps are deliberately not stored, so
/// old tasks can be discussed but never replayed.
struct RecentTask: Identifiable, Equatable, Codable, Sendable {
  let id: UUID
  let goal: String
  let outcome: TaskOutcome
  let summary: String
  let finishedAt: Date

  init(
    id: UUID = UUID(), goal: String, outcome: TaskOutcome, summary: String,
    finishedAt: Date = Date()
  ) {
    self.id = id
    self.goal = goal
    self.outcome = outcome
    self.summary = summary
    self.finishedAt = finishedAt
  }
}

/// In-memory recent task memory helpers. Nothing is persisted to disk.
enum TaskMemory {
  static let maximumCount = 8
  static let maximumContextCount = 6
  static let goalLimit = 160
  static let summaryLimit = 240

  /// Collapses whitespace, redacts secret-like content, and drops the text entirely when
  /// it still looks sensitive after redaction.
  static func sanitize(_ text: String, limit: Int) -> String {
    let collapsed =
      text.replacingOccurrences(of: "\r\n", with: "\n")
      .components(separatedBy: .whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    let redacted = SafetyEngine.redactSensitive(collapsed)
    if SafetyEngine.privateText(redacted) { return "" }
    return String(redacted.prefix(max(1, limit)))
  }

  /// Creates a sanitized memory entry. Returns nil when the goal itself is sensitive or empty.
  static func make(
    goal: String, outcome: TaskOutcome, summary: String, at: Date = Date()
  ) -> RecentTask? {
    let cleanGoal = sanitize(goal, limit: goalLimit)
    guard !cleanGoal.isEmpty else { return nil }
    var cleanSummary = sanitize(summary, limit: summaryLimit)
    if cleanSummary.isEmpty { cleanSummary = outcome.title }
    return RecentTask(goal: cleanGoal, outcome: outcome, summary: cleanSummary, finishedAt: at)
  }

  static func appending(_ task: RecentTask, to tasks: [RecentTask]) -> [RecentTask] {
    var next = tasks.filter { $0.id != task.id }
    next.append(task)
    if next.count > maximumCount { next.removeFirst(next.count - maximumCount) }
    return next
  }

  /// JSON-safe context for the planner. Only the most recent goals/outcomes/summaries are
  /// exposed as background data; no tool arguments or executable steps are included.
  static func contextPayload(_ tasks: [RecentTask], limit: Int = maximumContextCount)
    -> [[String: String]]
  {
    tasks.suffix(max(0, limit)).map { task in
      [
        "goal": sanitize(task.goal, limit: goalLimit),
        "outcome": task.outcome.rawValue,
        "summary": sanitize(task.summary, limit: summaryLimit),
      ]
    }
  }
}
