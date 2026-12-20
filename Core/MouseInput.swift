// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

// Simulated mouse foundation module (D01).
//
// Coordinates are macOS global display points (Quartz): origin at the primary display's
// upper-left corner, +X right, +Y down. Secondary displays may have negative coordinates.
//
// Contract:
// - Events are delivered only to the explicit target PID through a MouseEventSink.
//   The default sink reuses InputArbiter (postToPid + eventTag + held-release ledger);
//   there is deliberately no global HID posting path.
// - This module does not approve or route actions. Callers must keep existing
//   SafetyEngine checks, target-window checks and display bounds checks in front of it.
// - Every generated event carries InputArbiter.eventTag so the observer ignores it.
// - Cancellation releases buttons that the cancelled gesture pressed before rethrowing.

/// Mouse buttons supported by the simulated mouse.
enum MouseButton: String, CaseIterable, Codable, Sendable {
  case left, right, middle

  var mouseButton: CGMouseButton {
    switch self {
    case .left: return .left
    case .right: return .right
    case .middle: return .center
    }
  }

  /// Value stored in the CGEvent mouseEventButtonNumber field (0 left, 1 right, 2 middle).
  var buttonNumber: Int64 {
    switch self {
    case .left: return 0
    case .right: return 1
    case .middle: return 2
    }
  }

  fileprivate var downType: CGEventType {
    switch self {
    case .left: return .leftMouseDown
    case .right: return .rightMouseDown
    case .middle: return .otherMouseDown
    }
  }

  fileprivate var upType: CGEventType {
    switch self {
    case .left: return .leftMouseUp
    case .right: return .rightMouseUp
    case .middle: return .otherMouseUp
    }
  }

  fileprivate var dragType: CGEventType {
    switch self {
    case .left: return .leftMouseDragged
    case .right: return .rightMouseDragged
    case .middle: return .otherMouseDragged
    }
  }
}

/// Scroll units. Line-based events carry whole lines; pixel-based events are continuous.
enum MouseScrollUnit: String, CaseIterable, Sendable {
  case line, pixel
}

enum MouseInputError: Error, LocalizedError, Equatable {
  case invalidTarget(pid_t)
  case invalidPoint(CGPoint)
  case invalidClickCount(Int)
  case invalidDuration(TimeInterval)
  case invalidStepCount(Int)
  case invalidScroll(vertical: Int32, horizontal: Int32)
  case invalidMultiClickDelay(TimeInterval)
  case buttonAlreadyPressed(MouseButton)
  case noActivePress(MouseButton)
  case pressTokenMismatch(MouseButton)
  case eventCreationFailed

  var errorDescription: String? {
    switch self {
    case .invalidTarget(let pid): return "无效的目标进程：\(pid)"
    case .invalidPoint: return "鼠标坐标无效"
    case .invalidClickCount(let count): return "连击次数无效：\(count)"
    case .invalidDuration(let duration): return "持续时间无效：\(duration)"
    case .invalidStepCount(let steps): return "拖拽步数无效：\(steps)"
    case .invalidScroll(let vertical, let horizontal):
      return "滚动参数无效：垂直 \(vertical)，水平 \(horizontal)"
    case .invalidMultiClickDelay(let delay): return "连击间隔无效：\(delay)"
    case .buttonAlreadyPressed(let button): return "\(button.rawValue) 键已处于按下状态"
    case .noActivePress(let button): return "\(button.rawValue) 键当前未按下"
    case .pressTokenMismatch(let button): return "\(button.rawValue) 键的按下令牌不匹配"
    case .eventCreationFailed: return "无法创建鼠标事件"
    }
  }
}

/// Opaque handle for a button pressed with press(at:button:). Release it with release(_:).
struct MousePressToken: Hashable, Sendable {
  let id: UUID
  let button: MouseButton
  /// Global point where the button was pressed.
  let point: CGPoint

  init(button: MouseButton, point: CGPoint) {
    self.id = UUID()
    self.button = button
    self.point = point
  }
}

/// Delivery boundary. Tests inject a recording sink; production uses ArbiterMouseSink.
protocol MouseEventSink: Sendable {
  /// Delivers one event to the target PID. Must never fall back to global HID posting.
  func post(_ event: CGEvent, to pid: pid_t)
  /// Delivers a down/up pair. Either posts both events or throws before pressing anything.
  func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws
  /// Releases anything the sink itself still tracks (emergency cleanup).
  func releaseAll()
}

/// Default sink: reuses InputArbiter's tag, ledger and per-PID delivery.
struct ArbiterMouseSink: MouseEventSink {
  func post(_ event: CGEvent, to pid: pid_t) { InputArbiter.post(event, to: pid) }
  func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws {
    try InputArbiter.postPair(down, up, to: pid)
  }
  func releaseAll() { InputArbiter.releaseAll() }
}

/// Pure event construction. No event is posted from this namespace.
enum MouseEventFactory {
  /// Largest absolute scroll delta accepted by scroll(vertical:horizontal:...).
  static let maximumScrollMagnitude: Int64 = 10_000

  /// Applies InputArbiter's synthetic event tag.
  @discardableResult
  static func tag(_ event: CGEvent) -> CGEvent {
    event.setIntegerValueField(.eventSourceUserData, value: InputArbiter.eventTag)
    return event
  }

  /// Down or up event for a button at a global point. clickState is 1-based.
  static func buttonEvent(
    _ button: MouseButton, down: Bool, at point: CGPoint, clickState: Int = 1,
    flags: CGEventFlags = []
  ) -> CGEvent? {
    guard clickState >= 1,
      let event = CGEvent(
        mouseEventSource: nil, mouseType: down ? button.downType : button.upType,
        mouseCursorPosition: point, mouseButton: button.mouseButton)
    else { return nil }
    event.flags = flags
    event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
    return tag(event)
  }

  /// Drag event for a button at a global point.
  static func dragEvent(_ button: MouseButton, at point: CGPoint, flags: CGEventFlags = [])
    -> CGEvent?
  {
    guard
      let event = CGEvent(
        mouseEventSource: nil, mouseType: button.dragType, mouseCursorPosition: point,
        mouseButton: button.mouseButton)
    else { return nil }
    event.flags = flags
    return tag(event)
  }

  /// Mouse-move event at a global point (tagged with InputArbiter.eventTag).
  static func moveEvent(at point: CGPoint, flags: CGEventFlags = []) -> CGEvent? {
    guard
      let event = CGEvent(
        mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
        mouseButton: .left)
    else { return nil }
    event.flags = flags
    return tag(event)
  }

  /// Scroll wheel event. Positive vertical scrolls up, positive horizontal scrolls left
  /// (matching CGEvent's scroll wheel delta conventions). A point overrides the location.
  static func scrollEvent(
    vertical: Int32, horizontal: Int32, unit: MouseScrollUnit, at point: CGPoint? = nil,
    flags: CGEventFlags = []
  ) -> CGEvent? {
    guard vertical != 0 || horizontal != 0,
      abs(Int64(vertical)) <= maximumScrollMagnitude,
      abs(Int64(horizontal)) <= maximumScrollMagnitude,
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: unit == .line ? .line : .pixel, wheelCount: 2,
        wheel1: vertical, wheel2: horizontal, wheel3: 0)
    else { return nil }
    event.flags = flags
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: unit == .pixel ? 1 : 0)
    if let point { event.location = point }
    return tag(event)
  }
}

/// Simulated mouse. All operations are delivered to the explicit target PID only.
final class MouseInput: @unchecked Sendable {
  static let maximumDuration: TimeInterval = 60
  static let maximumSteps = 1000
  static let maximumClickCount = 3
  static let maximumMultiClickDelay: TimeInterval = 5

  let target: pid_t
  private let sink: any MouseEventSink
  private let multiClickDelay: TimeInterval
  private let lock = NSLock()
  private struct Record {
    let token: MousePressToken
    var point: CGPoint
  }
  private var held: [MouseButton: Record] = [:]

  /// - Parameters:
  ///   - target: destination PID (must be > 0). Events are never posted globally.
  ///   - sink: delivery boundary; defaults to InputArbiter-backed ArbiterMouseSink.
  ///   - multiClickDelay: pause between clicks of a double/triple click.
  init(target: pid_t, sink: (any MouseEventSink)? = nil, multiClickDelay: TimeInterval = 0.05)
    throws
  {
    guard target > 0 else { throw MouseInputError.invalidTarget(target) }
    guard multiClickDelay.isFinite, multiClickDelay >= 0, multiClickDelay <= Self.maximumMultiClickDelay
    else { throw MouseInputError.invalidMultiClickDelay(multiClickDelay) }
    self.target = target
    self.sink = sink ?? ArbiterMouseSink()
    self.multiClickDelay = multiClickDelay
  }

  deinit {
    // Abnormal release: never leave a synthetic button pressed after deallocation.
    releaseHeldButtons()
  }

  // MARK: - Public state

  /// Buttons currently held by press(at:button:) or an in-flight long press / drag.
  var heldButtons: [MouseButton] {
    lock.withLock { MouseButton.allCases.filter { held[$0] != nil } }
  }

  // MARK: - Click

  /// Clicks at a global point. clickCount 2 is a double click (click state 1 then 2),
  /// clickCount 3 is a triple click. Each click is an atomic down/up pair.
  func click(at point: CGPoint, button: MouseButton = .left, clickCount: Int = 1) async throws {
    try Self.validate(point)
    guard (1...Self.maximumClickCount).contains(clickCount) else {
      throw MouseInputError.invalidClickCount(clickCount)
    }
    let busy = lock.withLock { held[button] != nil }
    guard !busy else { throw MouseInputError.buttonAlreadyPressed(button) }
    for state in 1...clickCount {
      try Task.checkCancellation()
      if state > 1, multiClickDelay > 0 {
        try await Task.sleep(for: .seconds(multiClickDelay))
      }
      try Task.checkCancellation()
      guard
        let down = MouseEventFactory.buttonEvent(button, down: true, at: point, clickState: state),
        let up = MouseEventFactory.buttonEvent(button, down: false, at: point, clickState: state)
      else { throw MouseInputError.eventCreationFailed }
      try sink.postPair(down, up, to: target)
    }
  }

  /// Double click (click state 1 then 2) at a global point.
  func doubleClick(at point: CGPoint, button: MouseButton = .left) async throws {
    try await click(at: point, button: button, clickCount: 2)
  }

  /// Right-click convenience.
  func rightClick(at point: CGPoint) async throws {
    try await click(at: point, button: .right)
  }

  // MARK: - Pointer motion (smooth local execution)

  /// Posts one tagged mouseMoved event to the target PID. Callers that need timed,
  /// interruptible travel sample points and call this per step.
  func movePointer(to point: CGPoint, flags: CGEventFlags = []) throws {
    try Self.validate(point)
    guard let event = MouseEventFactory.moveEvent(at: point, flags: flags) else {
      throw MouseInputError.eventCreationFailed
    }
    sink.post(event, to: target)
  }

  /// Moves a button held by press(at:button:) to a new point. Returns false when the
  /// press token is no longer active (for example after releaseAll or cancellation).
  @discardableResult
  func moveHeld(_ token: MousePressToken, to point: CGPoint) throws -> Bool {
    try Self.validate(point)
    return try dragHeld(token, to: point)
  }

  // MARK: - Press / release

  /// Presses a button and leaves it held. Call release(_:) with the returned token,
  /// or releaseAll() to abort. Only one press per button is allowed at a time.
  @discardableResult
  func press(_ button: MouseButton = .left, at point: CGPoint) throws -> MousePressToken {
    try Self.validate(point)
    return try beginPress(button, at: point)
  }

  /// Releases a button pressed by press(at:button:), at its latest drag position.
  func release(_ token: MousePressToken) throws {
    lock.lock()
    defer { lock.unlock() }
    guard let record = held[token.button], record.token.id == token.id else {
      throw held[token.button] == nil
        ? MouseInputError.noActivePress(token.button)
        : MouseInputError.pressTokenMismatch(token.button)
    }
    held[token.button] = nil
    guard
      let up = MouseEventFactory.buttonEvent(
        token.button, down: false, at: record.point, clickState: 1)
    else { throw MouseInputError.eventCreationFailed }
    sink.post(up, to: target)
  }

  /// Abnormally releases every button still held by this instance and asks the sink to
  /// flush anything it still tracks. Returns the number of buttons released.
  @discardableResult
  func releaseAll() -> Int {
    let released = releaseHeldButtons()
    sink.releaseAll()
    return released
  }

  // MARK: - Long press

  /// Presses a button at a point, holds it for the given duration, then releases it.
  /// Cancellation or releaseAll() interrupts the hold and still releases the button.
  func longPress(at point: CGPoint, button: MouseButton = .left, duration: TimeInterval = 0.8)
    async throws
  {
    try Self.validate(point)
    guard duration.isFinite, duration > 0, duration <= Self.maximumDuration else {
      throw MouseInputError.invalidDuration(duration)
    }
    let token = try beginPress(button, at: point)
    do {
      try await sleepHolding(token, seconds: duration)
    } catch {
      _ = endPress(token)
      throw error
    }
    guard endPress(token) else { throw CancellationError() }
  }

  // MARK: - Drag

  /// Presses at the start point, moves through the given number of linear drag events to
  /// the end point, then releases. On cancellation or releaseAll() the button is released
  /// at the last emitted point.
  func drag(
    from start: CGPoint, to end: CGPoint, button: MouseButton = .left, duration: TimeInterval = 0.25,
    steps: Int = 8
  ) async throws {
    try Self.validate(start)
    try Self.validate(end)
    guard duration.isFinite, duration >= 0, duration <= Self.maximumDuration else {
      throw MouseInputError.invalidDuration(duration)
    }
    guard (1...Self.maximumSteps).contains(steps) else {
      throw MouseInputError.invalidStepCount(steps)
    }
    let token = try beginPress(button, at: start)
    let stepSeconds = duration / Double(steps)
    do {
      for index in 1...steps {
        try await sleepHolding(token, seconds: stepSeconds)
        let progress = CGFloat(index) / CGFloat(steps)
        let next = CGPoint(
          x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress)
        guard try dragHeld(token, to: next) else { throw CancellationError() }
      }
      try Task.checkCancellation()
      guard endPress(token) else { throw CancellationError() }
    } catch {
      _ = endPress(token)
      throw error
    }
  }

  // MARK: - Scroll

  /// Posts a scroll wheel event to the target PID. Positive vertical scrolls up;
  /// positive horizontal scrolls left. At least one axis must be non-zero and each
  /// magnitude must not exceed MouseEventFactory.maximumScrollMagnitude.
  func scroll(
    vertical: Int32, horizontal: Int32 = 0, at point: CGPoint? = nil,
    unit: MouseScrollUnit = .line
  ) throws {
    if let point { try Self.validate(point) }
    guard vertical != 0 || horizontal != 0 else {
      throw MouseInputError.invalidScroll(vertical: vertical, horizontal: horizontal)
    }
    guard
      abs(Int64(vertical)) <= MouseEventFactory.maximumScrollMagnitude,
      abs(Int64(horizontal)) <= MouseEventFactory.maximumScrollMagnitude
    else { throw MouseInputError.invalidScroll(vertical: vertical, horizontal: horizontal) }
    guard
      let event = MouseEventFactory.scrollEvent(
        vertical: vertical, horizontal: horizontal, unit: unit, at: point)
    else { throw MouseInputError.eventCreationFailed }
    sink.post(event, to: target)
  }

  // MARK: - Private

  private static func validate(_ point: CGPoint) throws {
    guard point.x.isFinite, point.y.isFinite else { throw MouseInputError.invalidPoint(point) }
  }

  private func isHeld(_ token: MousePressToken) -> Bool {
    lock.withLock { held[token.button]?.token.id == token.id }
  }

  /// Sleeps in short slices so task cancellation and releaseAll() interrupt a hold
  /// promptly. Throws CancellationError when cancelled or when the press is no longer held.
  private func sleepHolding(_ token: MousePressToken, seconds: TimeInterval) async throws {
    guard seconds > 0 else {
      try Task.checkCancellation()
      guard isHeld(token) else { throw CancellationError() }
      return
    }
    let slice: TimeInterval = 0.02
    var remaining = seconds
    while remaining > 0 {
      try Task.checkCancellation()
      guard isHeld(token) else { throw CancellationError() }
      let chunk = min(slice, remaining)
      try await Task.sleep(for: .seconds(chunk))
      remaining -= chunk
    }
    try Task.checkCancellation()
    guard isHeld(token) else { throw CancellationError() }
  }

  private func beginPress(_ button: MouseButton, at point: CGPoint) throws -> MousePressToken {
    lock.lock()
    defer { lock.unlock() }
    guard held[button] == nil else { throw MouseInputError.buttonAlreadyPressed(button) }
    guard let down = MouseEventFactory.buttonEvent(button, down: true, at: point) else {
      throw MouseInputError.eventCreationFailed
    }
    let token = MousePressToken(button: button, point: point)
    held[button] = Record(token: token, point: point)
    sink.post(down, to: target)
    return token
  }

  /// Releases the held button if the token is still active. Returns false when the press
  /// was already released (for example by releaseAll() or another task's release).
  private func endPress(_ token: MousePressToken) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard let record = held[token.button], record.token.id == token.id else { return false }
    held[token.button] = nil
    guard
      let up = MouseEventFactory.buttonEvent(
        token.button, down: false, at: record.point, clickState: 1)
    else { return false }
    sink.post(up, to: target)
    return true
  }

  /// Posts a drag event and advances the release point. Returns false if the token is no
  /// longer held; throws if the drag event cannot be created.
  private func dragHeld(_ token: MousePressToken, to point: CGPoint) throws -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard var record = held[token.button], record.token.id == token.id else { return false }
    guard let drag = MouseEventFactory.dragEvent(token.button, at: point) else {
      throw MouseInputError.eventCreationFailed
    }
    record.point = point
    held[token.button] = record
    sink.post(drag, to: target)
    return true
  }

  /// Releases all held buttons. Must not be called while the lock is held.
  @discardableResult
  private func releaseHeldButtons() -> Int {
    lock.lock()
    defer { lock.unlock() }
    var released = 0
    for button in MouseButton.allCases {
      guard let record = held.removeValue(forKey: button) else { continue }
      if let up = MouseEventFactory.buttonEvent(button, down: false, at: record.point) {
        sink.post(up, to: target)
        released += 1
      }
    }
    return released
  }
}
