// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Pause/resume gate checked by AgentCore between steps. Thread-safe and cancellation-aware.
final class PauseGate: @unchecked Sendable {
  private let lock = NSLock()
  private var paused = false
  private var waiters: [CheckedContinuation<Void, Error>] = []

  var isPaused: Bool {
    lock.lock()
    defer { lock.unlock() }
    return paused
  }

  /// Number of tasks currently waiting because the gate is paused (for checks/diagnostics).
  var waitingCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return waiters.count
  }

  func setPaused(_ value: Bool) {
    lock.lock()
    paused = value
    let pending = value ? [] : waiters
    if !value { waiters.removeAll() }
    lock.unlock()
    for continuation in pending { continuation.resume() }
  }

  func waitIfPaused() async throws {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        lock.lock()
        if paused && !Task.isCancelled {
          waiters.append(continuation)
          lock.unlock()
        } else {
          lock.unlock()
          continuation.resume()
        }
      }
    } onCancel: {
      lock.lock()
      let pending = waiters
      waiters.removeAll()
      lock.unlock()
      for continuation in pending { continuation.resume(throwing: CancellationError()) }
    }
  }

  func reset() { setPaused(false) }
}

/// Mid-task additional requirements. Thread-safe snapshot read by AgentCore each turn.
final class RequirementBox: @unchecked Sendable {
  static let maximumCount = 5
  private let lock = NSLock()
  private var items: [String] = []

  func reset() {
    lock.lock()
    items = []
    lock.unlock()
  }

  func append(_ text: String) {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    lock.lock()
    if items.count < Self.maximumCount, !items.contains(clean) { items.append(clean) }
    lock.unlock()
  }

  func snapshot() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    return items
  }
}
