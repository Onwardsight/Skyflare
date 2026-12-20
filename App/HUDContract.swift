// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Decoupled state snapshot & action callbacks so HUDPanel can stay pure UI.
struct HUDStateSnapshot: Equatable {
  let input: String
  let status: String
  let running: Bool
  let paused: Bool
  let listening: Bool
  let manualAnnotate: Bool
  let mode: RunMode
  let logs: [String]
  var awaitingApproval = false
}

@MainActor
struct HUDActions {
  let submit: () -> Void
  let stop: () -> Void
  let togglePause: () -> Void
  let addRequirement: (String) -> Bool
  let setMode: (RunMode) -> Void
  let toggleManualAnnotate: () -> Void
  let toggleVoice: () -> Void
  let clearMarks: () -> Void
  let openSettings: () -> Void
}

enum ComposerPhase: Equatable {
  case idle, composing, listening, thinking, observing, executing, awaitingApproval
  case paused, completed, interrupted, error

  static func resolve(_ value: HUDStateSnapshot) -> Self {
    if value.awaitingApproval { return .awaitingApproval }
    if value.paused { return .paused }
    if value.listening { return .listening }
    if value.running {
      switch value.status {
      case "正在思考", "正在重新判断": return .thinking
      case "正在观察屏幕", "正在重新观察", "正在核对操作结果", "等待界面变化", "正在等待网页加载": return .observing
      case "已让权", "正在停止": return .interrupted
      default: return .executing
      }
    }
    switch value.status {
    case "已完成": return .completed
    case "已停止", "已让权": return .interrupted
    case "未完成", "未配置", "需要权限", "语音不可用": return .error
    default: return value.input.isEmpty ? .idle : .composing
    }
  }
}
