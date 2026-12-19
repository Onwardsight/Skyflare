// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Decoupled state snapshot & action callbacks so HUDPanel can stay pure UI.
struct HUDStateSnapshot: Equatable {
  let input: String
  let status: String
  let running: Bool
  let listening: Bool
  let manualAnnotate: Bool
  let mode: RunMode
  let logs: [String]
}

@MainActor
struct HUDActions {
  let submit: () -> Void
  let stop: () -> Void
  let setMode: (RunMode) -> Void
  let toggleManualAnnotate: () -> Void
  let toggleVoice: () -> Void
  let clearMarks: () -> Void
  let openSettings: () -> Void
}
