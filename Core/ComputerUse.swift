// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation

// Computer-use local execution extracted from Skydive's DesktopControl layer:
// - InputPacingGate replays Skydive's "quiet period after real user input" idea and
//   detects physical takeover before/between synthetic commands.
// - PointerPathSampler builds smooth, timed straight/waypoint pointer paths.
// - LocalCommandExecutor executes small command batches (move, click, drag, scroll, press,
//   text, sleep, release) against one verified target PID through MouseInput/KeyboardInput,
//   checking cancellation and physical takeover between motion steps.

struct InputPacingPolicy: Equatable, Sendable {
  var pointerQuiet: TimeInterval
  var keyboardQuiet: TimeInterval
  var clickQuiet: TimeInterval
  var scrollQuiet: TimeInterval
  var maximumWait: TimeInterval

  static let standard = InputPacingPolicy(
    pointerQuiet: 0.18, keyboardQuiet: 0.24, clickQuiet: 0.16, scrollQuiet: 0.16,
    maximumWait: 1.2)
  static let off = InputPacingPolicy(
    pointerQuiet: 0, keyboardQuiet: 0, clickQuiet: 0, scrollQuiet: 0, maximumWait: 0)

  func quiet(for kind: InputActivityKind) -> TimeInterval {
    let value: TimeInterval
    switch kind {
    case .pointer: value = pointerQuiet
    case .keyboard: value = keyboardQuiet
    case .click: value = clickQuiet
    case .scroll: value = scrollQuiet
    }
    return value.isFinite ? max(0, value) : 0
  }
}

/// Coordinates a short quiet wait after physical user activity. The live gate reads real
/// user timestamps from InputArbiter; tests inject a deterministic clock and snapshot.
struct InputPacingGate: Sendable {
  var policy: InputPacingPolicy = .standard
  var snapshot: @Sendable () -> UserActivitySnapshot = { InputArbiter.userActivitySnapshot() }
  var now: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  var sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
    try await Task.sleep(for: .seconds(max(0, seconds)))
  }

  static let live = InputPacingGate()
  static let immediate = InputPacingGate(policy: .off, sleep: { _ in })

  /// Seconds still left in the quiet period for this kind of activity.
  func remainingQuietTime(for kind: InputActivityKind) -> TimeInterval {
    let quiet = policy.quiet(for: kind)
    guard quiet > 0, let last = snapshot().lastActivity(kind) else { return 0 }
    let elapsed = now() - last
    guard elapsed.isFinite else { return 0 }
    return max(0, quiet - elapsed)
  }

  /// Waits until the quiet period has elapsed. It never blocks longer than
  /// maximumWait + quiet, even if activity timestamps look stale or move forward.
  func waitUntilQuiet(_ kind: InputActivityKind) async throws {
    let quiet = policy.quiet(for: kind)
    guard quiet > 0 else { return }
    let cap = max(policy.maximumWait, quiet)
    let deadline = now() + cap
    while true {
      try Task.checkCancellation()
      let remaining = remainingQuietTime(for: kind)
      if remaining <= 0.001 { return }
      if now() >= deadline { return }
      try await sleep(min(remaining, 0.03))
    }
  }

  /// True when a keyboard/click/scroll event happened after the baseline snapshot.
  func isPreempted(since baseline: UserActivitySnapshot) -> Bool {
    snapshot().sequence != baseline.sequence
  }
}

enum PointerPathSampler {
  /// Smoothstep duration for a timed pointer/drag travel. Very small distances stay
  /// immediate; long distances are capped so a task cannot stall inside one move.
  static func travelDuration(
    distance: CGFloat, speed: CGFloat?, minimum: TimeInterval = 0.08,
    maximum: TimeInterval = 1.2
  ) -> TimeInterval {
    guard distance.isFinite, distance > 0.01 else { return 0 }
    let resolvedSpeed =
      (speed?.isFinite == true && (speed ?? 0) > 0)
      ? (speed ?? 1) : CursorSpeedPreset.balanced.pointsPerSecond
    let raw = TimeInterval(distance / resolvedSpeed)
    return min(max(raw, minimum), max(minimum, maximum))
  }

  static func pathLength(_ points: [CGPoint]) -> CGFloat {
    guard points.count > 1 else { return 0 }
    var length: CGFloat = 0
    for index in 1..<points.count {
      let a = points[index - 1]
      let b = points[index]
      let segment = hypot(b.x - a.x, b.y - a.y)
      if segment.isFinite { length += segment }
    }
    return length
  }

  /// Samples a polyline with smoothstep easing. The first returned point is after the
  /// start (unless duration is zero) and the last point is always the destination.
  static func polyline(
    from: CGPoint, via: [CGPoint] = [], to: CGPoint, duration: TimeInterval, fps: Double = 90
  ) -> [CGPoint] {
    guard from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite else { return [] }
    let middle = via.filter { $0.x.isFinite && $0.y.isFinite }
    let points = [from] + middle + [to]
    var cumulative = [CGFloat](repeating: 0, count: points.count)
    for index in 1..<points.count {
      let a = points[index - 1]
      let b = points[index]
      cumulative[index] = cumulative[index - 1] + hypot(b.x - a.x, b.y - a.y)
    }
    let total = cumulative.last ?? 0
    guard total > 0.0001 else { return [to] }
    let usableFPS = fps.isFinite ? min(240, max(1, fps)) : 90
    let count = duration.isFinite && duration > 0 ? max(1, Int((duration * usableFPS).rounded(.up))) : 1
    return (1...count).map { step in
      let u = CGFloat(step) / CGFloat(count)
      let eased = u * u * (3 - 2 * u)
      let distance = eased * total
      var segment = 1
      while segment < cumulative.count - 1 && cumulative[segment] < distance { segment += 1 }
      let start = cumulative[segment - 1]
      let end = cumulative[segment]
      let fraction = end - start > 0.0001 ? (distance - start) / (end - start) : 0
      let a = points[segment - 1]
      let b = points[segment]
      return CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction)
    }
  }
}

enum LocalComputerUseError: Error, LocalizedError, Equatable {
  case physicalInputTookOver(step: Int)
  case invalidCommand(String)

  var errorDescription: String? {
    switch self {
    case .physicalInputTookOver: return "检测到物理键鼠介入，已释放按住的键鼠并停止本地执行"
    case .invalidCommand(let reason): return "本地命令无效：\(reason)"
    }
  }
}

/// A small command set corresponding to the local part of Skydive's computer-use DSL.
/// Coordinates are global desktop points. Every action is scoped to one target PID.
enum DesktopCommand: Equatable, Sendable {
  case move(to: CGPoint, speed: CGFloat?)
  case click(at: CGPoint, button: MouseButton, count: Int)
  case drag(from: CGPoint, to: CGPoint, via: [CGPoint], speed: CGFloat?)
  case scroll(vertical: Int32, horizontal: Int32, at: CGPoint?, unit: MouseScrollUnit)
  case press(key: KeyboardKey, modifiers: KeyboardModifiers)
  case text(String, characterDelay: TimeInterval)
  case sleep(milliseconds: Int)
  case releaseAll

  var pacingKind: InputActivityKind? {
    switch self {
    case .move: return .pointer
    case .click, .drag: return .click
    case .scroll: return .scroll
    case .press, .text: return .keyboard
    case .sleep, .releaseAll: return nil
    }
  }

  var label: String {
    switch self {
    case .move(let point, _): return "move(\(Int(point.x)),\(Int(point.y)))"
    case .click(let point, let button, let count):
      return "click(\(button.rawValue) x\(count) @\(Int(point.x)),\(Int(point.y)))"
    case .drag(let from, let to, _, _):
      return "drag(\(Int(from.x)),\(Int(from.y)) → \(Int(to.x)),\(Int(to.y)))"
    case .scroll(let vertical, let horizontal, _, _):
      return "scroll(\(vertical),\(horizontal))"
    case .press(let key, let modifiers): return "press(\(modifiers.symbols)\(key.displayName))"
    case .text(let text, _): return "text(\(min(32, text.count)) chars)"
    case .sleep(let milliseconds): return "sleep(\(milliseconds)ms)"
    case .releaseAll: return "releaseAll"
    }
  }
}

struct CommandReceipt: Equatable, Sendable {
  let index: Int
  let command: String
  let ok: Bool
  let milliseconds: Int
  let message: String
}

/// Executes local computer-use command batches with smooth pointer travel, quiet-period
/// pacing and physical-input takeover checks. Key/mouse events go through the injected
/// MouseInput/KeyboardInput sinks (InputArbiter-backed by default), so they stay tagged,
/// targeted to one PID and covered by the existing held-input release ledger.
final class LocalCommandExecutor: @unchecked Sendable {
  let target: pid_t
  let pacing: InputPacingGate
  let defaultSpeed: CGFloat
  let stepInterval: TimeInterval
  private let mouse: MouseInput
  private let keyboard: KeyboardInput
  private var pointer: CGPoint?

  init(
    target: pid_t, pacing: InputPacingGate = .live,
    defaultSpeed: CGFloat = CursorSpeedPreset.balanced.pointsPerSecond,
    initialPointer: CGPoint? = nil, stepInterval: TimeInterval = 1.0 / 90.0,
    mouseSink: (any MouseEventSink)? = nil, keyboardSink: (any KeyboardEventSink)? = nil
  ) throws {
    self.target = target
    self.pacing = pacing
    self.defaultSpeed =
      defaultSpeed.isFinite && defaultSpeed > 0 ? defaultSpeed : CursorSpeedPreset.balanced.pointsPerSecond
    let resolvedInterval = stepInterval.isFinite ? min(0.1, max(0.001, stepInterval)) : 1.0 / 90.0
    self.stepInterval = resolvedInterval
    self.mouse = try MouseInput(target: target, sink: mouseSink)
    self.keyboard = try KeyboardInput(target: target, sink: keyboardSink)
    self.pointer = initialPointer ?? CGEvent(source: nil)?.location
  }

  /// Executes commands in order. Captures a user-activity baseline at the start and aborts
  /// (releasing held buttons/keys) when a physical click/key/scroll happens afterwards.
  func run(_ commands: [DesktopCommand]) async throws -> [CommandReceipt] {
    let baseline = pacing.snapshot()
    var receipts = [CommandReceipt]()
    receipts.reserveCapacity(commands.count)
    for (index, command) in commands.enumerated() {
      try Task.checkCancellation()
      if pacing.isPreempted(since: baseline) {
        releaseAll()
        throw LocalComputerUseError.physicalInputTookOver(step: index)
      }
      let start = ProcessInfo.processInfo.systemUptime
      do {
        let message = try await execute(command, index: index, baseline: baseline)
        let elapsed = Int(max(0, (ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
        receipts.append(
          CommandReceipt(
            index: index, command: command.label, ok: true, milliseconds: elapsed, message: message))
      } catch {
        releaseAll()
        throw error
      }
    }
    return receipts
  }

  func releaseAll() {
    _ = mouse.releaseAll()
    _ = keyboard.releaseAll()
  }

  private func checkPreemption(_ baseline: UserActivitySnapshot, step: Int) throws {
    try Task.checkCancellation()
    if pacing.isPreempted(since: baseline) {
      throw LocalComputerUseError.physicalInputTookOver(step: step)
    }
  }

  private func execute(_ command: DesktopCommand, index: Int, baseline: UserActivitySnapshot) async throws
    -> String
  {
    if let kind = command.pacingKind {
      try await pacing.waitUntilQuiet(kind)
    }
    switch command {
    case .move(let destination, let speed):
      guard destination.x.isFinite, destination.y.isFinite else {
        throw LocalComputerUseError.invalidCommand("坐标无效")
      }
      let start = pointer ?? destination
      let distance = hypot(destination.x - start.x, destination.y - start.y)
      if distance <= 0.01 {
        try mouse.movePointer(to: destination)
        pointer = destination
        return "指针已在目标位置"
      }
      let duration = PointerPathSampler.travelDuration(
        distance: distance, speed: speed, minimum: 0.08, maximum: 0.9)
      let samples = PointerPathSampler.polyline(
        from: start, to: destination, duration: duration, fps: 1 / stepInterval)
      for sample in samples {
        try checkPreemption(baseline, step: index)
        try mouse.movePointer(to: sample)
        try await pacing.sleep(stepInterval)
      }
      pointer = destination
      return "已移动指针到 \(Int(destination.x)),\(Int(destination.y))"
    case .click(let point, let button, let count):
      guard point.x.isFinite, point.y.isFinite else {
        throw LocalComputerUseError.invalidCommand("点击坐标无效")
      }
      try checkPreemption(baseline, step: index)
      try await mouse.click(at: point, button: button, clickCount: count)
      pointer = point
      return "已点击 \(button.rawValue) x\(count)"
    case .drag(let from, let to, let via, let speed):
      guard from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite else {
        throw LocalComputerUseError.invalidCommand("拖拽坐标无效")
      }
      let path = [from] + via.filter { $0.x.isFinite && $0.y.isFinite } + [to]
      let distance = PointerPathSampler.pathLength(path)
      let duration = PointerPathSampler.travelDuration(
        distance: distance, speed: speed, minimum: 0.18, maximum: 1.6)
      let samples = PointerPathSampler.polyline(
        from: from, via: via, to: to, duration: duration, fps: 1 / stepInterval)
      try checkPreemption(baseline, step: index)
      let token = try mouse.press(.left, at: from)
      do {
        for sample in samples {
          try checkPreemption(baseline, step: index)
          guard try mouse.moveHeld(token, to: sample) else {
            throw MouseInputError.noActivePress(.left)
          }
          try await pacing.sleep(stepInterval)
        }
        try Task.checkCancellation()
        if pacing.isPreempted(since: baseline) {
          throw LocalComputerUseError.physicalInputTookOver(step: index)
        }
        try mouse.release(token)
      } catch {
        _ = mouse.releaseAll()
        throw error
      }
      pointer = to
      return "已拖拽到 \(Int(to.x)),\(Int(to.y))"
    case .scroll(let vertical, let horizontal, let point, let unit):
      try checkPreemption(baseline, step: index)
      try mouse.scroll(vertical: vertical, horizontal: horizontal, at: point, unit: unit)
      if let point { pointer = point }
      return "已滚动 \(vertical),\(horizontal)"
    case .press(let key, let modifiers):
      try checkPreemption(baseline, step: index)
      try keyboard.press(key, modifiers: modifiers)
      return "已按键 \(modifiers.symbols)\(key.displayName)"
    case .text(let text, let delay):
      guard !text.isEmpty else { throw LocalComputerUseError.invalidCommand("文本为空") }
      guard delay.isFinite, delay >= 0, delay <= 2 else {
        throw LocalComputerUseError.invalidCommand("字符间隔无效")
      }
      try checkPreemption(baseline, step: index)
      try await keyboard.type(text, characterDelay: delay)
      return "已输入 \(text.count) 个字符"
    case .sleep(let milliseconds):
      guard (0...60_000).contains(milliseconds) else {
        throw LocalComputerUseError.invalidCommand("等待时间无效")
      }
      var remaining = milliseconds
      while remaining > 0 {
        try checkPreemption(baseline, step: index)
        let slice = min(remaining, 50)
        try await pacing.sleep(TimeInterval(slice) / 1000)
        remaining -= slice
      }
      return "已等待 \(milliseconds) ms"
    case .releaseAll:
      releaseAll()
      return "已释放所有按住的键鼠"
    }
  }
}
